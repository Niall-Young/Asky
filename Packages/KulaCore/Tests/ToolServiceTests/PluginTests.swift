import Foundation
import Testing
import Contracts
import LocalStore
@testable import ToolService

private func fixture(_ version: String = "1", dependency: Bool = false) -> String {
    """
    {"id":"example","name":"Example","version":"\(version)","apiVersion":1,"entry":"index.mjs","instructions":"SKILL.md",
    "configuration":[{"key":"choice","label":"Choice","type":"enum","options":["one","two"],"required":true,"defaultValue":"one"}],
    "tools":[{"name":"run","description":"Run","effect":"write","confirmation":"explicitDirectOtherwiseConfirm","timeoutSeconds":20,
    "inputSchema":{"type":"object","required":["text"],"additionalProperties":false,"properties":{"text":{"type":"string","minLength":1}}}}]}
    """
}
private func prepareFixture(_ url: URL, version: String = "1", dependency: Bool = false) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try fixture(version).write(to: url.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
    try "Use example tools.".write(to: url.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    try """
    export default {tools:{run:{async execute(args,ctx){
    console.log('diagnostic only');
    const r=await ctx.exec('/usr/bin/printf',['%s',args.text]);
    await ctx.saveState({[ctx.requestID]:r.stdout});return {text:r.stdout};
    },async readback(args,ctx){return ctx.state[ctx.requestID]===args.text?{text:ctx.state[ctx.requestID]}:null;}}}};
    """.write(to: url.appending(path: "index.mjs"), atomically: true, encoding: .utf8)
    if dependency { try "{\"dependencies\":{\"example\":\"1\"}}".write(to: url.appending(path: "package.json"), atomically: true, encoding: .utf8) }
}
private func installer(version: String = "1", dependency: Bool = false, failure: Bool = false) -> @Sendable (String, [String], URL?, Double) async throws -> PluginCommandResult {
    { _, args, _, _ in
        if failure { throw ToolError(.adapterFailure, "simulated download failure") }
        if args.first == "clone" { try prepareFixture(URL(filePath: args.last!), version: version, dependency: dependency) }
        return PluginCommandResult(stdout: "commit-\(version)", stderr: "", exitCode: 0)
    }
}
private func prepareHangingFixture(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try """
    {"id":"example","name":"Example","version":"1","apiVersion":1,"entry":"index.mjs","instructions":"SKILL.md",
    "tools":[{"name":"hang","description":"Hang","effect":"write","confirmation":"explicitDirectOtherwiseConfirm","timeoutSeconds":2,
    "inputSchema":{"type":"object","required":["text"],"additionalProperties":false,"properties":{"text":{"type":"string","minLength":1}}}},
    {"name":"quick","description":"Quick","effect":"write","confirmation":"explicitDirectOtherwiseConfirm","timeoutSeconds":20,
    "inputSchema":{"type":"object","required":["text"],"additionalProperties":false,"properties":{"text":{"type":"string","minLength":1}}}}]}
    """.write(to: url.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
    try "Use example tools.".write(to: url.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    // The CLI exits at once and leaves a descendant holding both pipes open.
    try """
    export default {tools:{
    hang:{async execute(args,ctx){ await ctx.exec('/bin/sh',['-c','sleep 30 & echo ready; exit 0'],{timeoutSeconds:30}); return {text:'never'}; },
          async readback(args,ctx){ return null; }},
    quick:{async execute(args,ctx){ const r=await ctx.exec('/usr/bin/printf',['%s',args.text]); return {text:r.stdout}; },
           async readback(args,ctx){ return {text:args.text}; }}}};
    """.write(to: url.appending(path: "index.mjs"), atomically: true, encoding: .utf8)
}
/// The direct child exits immediately while a background descendant inherits stdout and stderr,
/// so no signal to the child alone can close the pipes we are draining.
private func pipeHoldingScript(_ marker: URL) -> String {
    "sleep 30 & echo $! > \(marker.path); echo ready; exit 0"
}
private func descendantPID(_ marker: URL) throws -> pid_t {
    let raw = try String(decoding: Data(contentsOf: marker), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return try #require(pid_t(raw))
}
private func waitUntilGone(_ pid: pid_t, attempts: Int = 60) async -> Bool {
    for _ in 0..<attempts {
        if kill(pid, 0) != 0 { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}
@Suite struct PluginTests {
    @Test func repositoryAndManifestValidation() throws {
        #expect(try PluginManager.repositoryURL("https://github.com/niall-young/asky-plugin-orca.git/") == PluginManager.officialRepositories[0])
        #expect(try PluginManager.repositoryURL("https://github.com/niall-young/asky-plugin-lark.git") == "https://github.com/Niall-Young/asky-plugin-lark")
        for url in ["file:///tmp/repo", "https://user:token@github.com/a/b", "https://github.com/a/b/tree/main", "https://github.com/a/b?token=x"] {
            #expect(throws: Error.self) { try PluginManager.repositoryURL(url) }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try prepareFixture(root)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(fixture().utf8))
        try manifest.validate(at: root)
        #expect(throws: Error.self) { try PluginManifest.resource("../escape", at: root) }
    }
    @Test func installUpdateFailureRollbackDisableAndUninstall() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root), manager = PluginManager(store: store)
        #expect(await manager.installed().isEmpty)
        await manager.setInstallationCommand(installer())
        try await manager.install(repository: "https://github.com/example/plugin")
        #expect(await manager.installed().first?.enabled == false)
        #expect(await manager.definitions().isEmpty)
        #expect(await manager.guidance().isEmpty)
        #expect(await manager.adapter(named: "plugin_example__run") == nil)
        #expect(await PluginManager(store: store).installed().first?.enabled == false)
        await manager.setEnabled("example", true)
        #expect(await manager.definitions().count == 1)
        #expect(await manager.guidance().first?.contains("example") == true)
        await manager.setInstallationCommand(installer(version: "2"))
        try await manager.install(repository: "https://github.com/example/plugin")
        #expect(await manager.installed().first?.commit == "commit-2")
        #expect(await manager.installed().first?.enabled == true)
        await manager.setInstallationCommand(installer(failure: true))
        await #expect(throws: Error.self) { try await manager.install(repository: "https://github.com/example/plugin") }
        #expect(await manager.installed().first?.commit == "commit-2")
        try await manager.rollback("example")
        #expect(await manager.installed().first?.commit == "commit-1")
        await manager.setInstallationCommand(installer())
        await #expect(throws: Error.self) { try await manager.install(repository: "https://github.com/other/plugin") }
        await manager.setEnabled("example", false)
        #expect(await manager.definitions().isEmpty)
        #expect(await manager.adapter(named: "plugin_example__run") == nil)
        await #expect(throws: Error.self) { try await manager.configure("example", values: ["choice": "invalid"]) }
        store.setCodableSetting("plugins.state.example", ["kept": true] as JSONValue)
        try await manager.uninstall("example")
        #expect(await manager.installed().isEmpty)
        #expect(store.codableSetting("plugins.state.example", as: JSONValue.self)?["kept"] == true)
    }
    @Test func missingLockfileLeavesNoInstallation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        await manager.setInstallationCommand(installer(dependency: true))
        await #expect(throws: Error.self) { try await manager.install(repository: "https://github.com/example/plugin") }
        #expect(await manager.installed().isEmpty)
    }
    @Test func nativeWorkerRoundTripAndPolicy() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var repository = URL(filePath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let runner = repository.appending(path: "PluginSupport/plugin-runner.mjs")
        let node = try PluginProcess.executable("node")
        #expect(FileManager.default.fileExists(atPath: runner.path))
        let store = try LocalStore(root: root)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.plugins]) },
            presenter: { _ in Issue.record("Explicit plugin requests should not confirm"); return .rejected },
            pluginRuntime: .init(nodePath: node, runnerPath: runner.path))
        await service.plugins.setInstallationCommand(installer())
        try await service.plugins.install(repository: "https://github.com/example/plugin")
        await service.plugins.setEnabled("example", true)
        let text = "line one\n\"quotes\" `literal` $(literal) 中文"
        let request = ActionRequest(requestID: "stable-request", tool: "plugin_example__run", arguments: ["text": .string(text)], origin: .agent(sessionID: "s"), intent: .explicitRequest)
        let result = await service.submit(request)
        #expect(result.status == .completed)
        #expect(result.output?["text"] == .string(text))
        #expect(result.readback?["text"] == .string(text))
        #expect(await service.submit(request) == result)
        let suggestion = await service.submit(ActionRequest(tool: request.tool, arguments: request.arguments, origin: request.origin, intent: .aiSuggested))
        #expect(suggestion.status == .suggestion)
        #expect(await service.definitions(for: .mcp(instanceID: "unknown")).isEmpty)
        await service.plugins.setEnabled("example", false)
        let disabled = await service.submit(ActionRequest(tool: request.tool, arguments: request.arguments, origin: request.origin, intent: .explicitRequest))
        #expect(disabled.status == .failed || disabled.status == .rejected)
    }
    @Test func processCancellationAndOutputLimit() async throws {
        let start = ContinuousClock.now
        let task = Task { try await PluginProcess.command("/bin/sleep", ["30"]) }
        try await Task.sleep(for: .milliseconds(100)); task.cancel()
        await #expect(throws: Error.self) { _ = try await task.value }
        #expect(start.duration(to: .now) < .seconds(3))
        await #expect(throws: ToolError.self) { _ = try await PluginProcess.command("/usr/bin/yes", [], seconds: 3) }
        let parent = PluginProcessControl()
        #expect(throws: ToolError.self) {
            try parent.withChild { child in
                _ = try PluginProcess.commandSync("/bin/sleep", ["10"], cwd: nil, seconds: 0.05, control: child)
            }
        }
        try parent.check()
    }
    @Test func descendantHoldingPipesCannotBlockTimeoutCancelOrNextCall() async throws {
        let timedOutMarker = FileManager.default.temporaryDirectory.appending(path: "asky-timeout-\(UUID().uuidString).pid")
        let cancelledMarker = FileManager.default.temporaryDirectory.appending(path: "asky-cancel-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: timedOutMarker); try? FileManager.default.removeItem(at: cancelledMarker) }

        let started = ContinuousClock.now
        await #expect(throws: ToolError.self) {
            _ = try await PluginProcess.command("/bin/sh", ["-c", pipeHoldingScript(timedOutMarker)], seconds: 0.5)
        }
        #expect(started.duration(to: .now) < .seconds(5))
        #expect(await waitUntilGone(try descendantPID(timedOutMarker)))

        let running = Task { try await PluginProcess.command("/bin/sh", ["-c", pipeHoldingScript(cancelledMarker)], seconds: 30) }
        try await Task.sleep(for: .milliseconds(200)); running.cancel()
        await #expect(throws: Error.self) { _ = try await running.value }
        #expect(await waitUntilGone(try descendantPID(cancelledMarker)))

        // Nothing may stay parked on the previous pipes: the next call has to run.
        let next = try await PluginProcess.command("/bin/echo", ["next"], seconds: 5)
        #expect(next.exitCode == 0)
        #expect(next.stdout == "next\n")
    }
    @Test func closedPipeReadEndFailsTheWriteInsteadOfKillingTheProcess() throws {
        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        let control = PluginProcessControl()
        // Without per-descriptor SIGPIPE suppression this write terminates the whole test process.
        #expect(throws: ToolError.self) {
            try PluginPipe.write(Data("payload".utf8), to: pipe.fileHandleForWriting, control: control)
        }
        try? pipe.fileHandleForWriting.close()
    }
    @Test func blockedWriteEndsOnCancellation() async throws {
        let pipe = Pipe()
        let control = PluginProcessControl()
        let writing = Task.detached {
            try PluginPipe.write(Data(repeating: 65, count: 4 * 1024 * 1024), to: pipe.fileHandleForWriting, control: control)
        }
        try await Task.sleep(for: .milliseconds(200))
        control.cancel()
        await #expect(throws: Error.self) { _ = try await writing.value }
        try? pipe.fileHandleForWriting.close()
    }
    @Test func workerPayloadToAClosedStdinFailsInsteadOfKillingTheProcess() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Larger than a pipe buffer, so the write cannot finish before the plugin drops stdin.
        let payload: JSONValue = ["tool": .string("run"), "padding": .string(String(repeating: "x", count: 4 * 1024 * 1024))]
        await #expect(throws: Error.self) {
            _ = try await PluginWorker.run(executable: "/bin/sh", arguments: ["-c", "exec 0<&-; sleep 5"],
                                           directory: directory, payload: payload, saveState: { _ in })
        }
    }
    @Test func cancellationNeverSignalsProcessesThatAppearedAfterIt() async throws {
        let early = FileManager.default.temporaryDirectory.appending(path: "asky-early-\(UUID().uuidString).pid")
        let late = FileManager.default.temporaryDirectory.appending(path: "asky-late-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: early); try? FileManager.default.removeItem(at: late) }
        // SIGTERM is ignored so the group survives cancellation and can still start a new process.
        let script = "trap \"\" TERM; sleep 30 & echo $! > \(early.path); sleep 0.6; sleep 30 & echo $! > \(late.path); wait"
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh"); p.arguments = ["-c", script]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let control = PluginProcessControl()
        try control.launch(p)
        try await Task.sleep(for: .milliseconds(300))
        control.cancel()
        try await Task.sleep(for: .milliseconds(1500))
        let registered = try descendantPID(early), unregistered = try descendantPID(late)
        // Registered at cancellation: reclaimed. Started afterwards: never signalled.
        #expect(await waitUntilGone(registered, attempts: 20))
        #expect(kill(unregistered, 0) == 0)
        kill(unregistered, SIGKILL); kill(p.processIdentifier, SIGKILL)
    }
    @Test func repeatedCancellationKeepsOneSnapshotAndStillReportsTimeout() async throws {
        let early = FileManager.default.temporaryDirectory.appending(path: "asky-twice-early-\(UUID().uuidString).pid")
        let late = FileManager.default.temporaryDirectory.appending(path: "asky-twice-late-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: early); try? FileManager.default.removeItem(at: late) }
        let script = "trap \"\" TERM; sleep 30 & echo $! > \(early.path); sleep 0.6; sleep 30 & echo $! > \(late.path); wait"
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh"); p.arguments = ["-c", script]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let control = PluginProcessControl()
        try control.launch(p)
        try await Task.sleep(for: .milliseconds(300))
        control.cancel()
        // The late starter exists by now, so a second call would see it if it snapshotted again.
        try await Task.sleep(for: .milliseconds(800))
        control.cancel(timedOut: true)
        // The second call still refines the reported reason.
        #expect(throws: ToolError.self) { try control.check() }
        try await Task.sleep(for: .milliseconds(1200))
        let registered = try descendantPID(early), unregistered = try descendantPID(late)
        // Only the first call snapshotted: the late starter is still untouched.
        #expect(await waitUntilGone(registered, attempts: 20))
        #expect(kill(unregistered, 0) == 0)
        kill(unregistered, SIGKILL); kill(p.processIdentifier, SIGKILL)
    }
    @Test func aGroupWhoseLeaderIsNoLongerOursIsSkippedEntirely() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "asky-leader-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: marker) }
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh"); p.arguments = ["-c", "sleep 30 & echo $! > \(marker.path); wait"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        try await Task.sleep(for: .milliseconds(300))
        let leader = try #require(PluginProcessTree.identity(of: p.processIdentifier))
        let member = try descendantPID(marker)
        #expect(PluginProcessTree.members(ofGroup: p.processIdentifier, startedAfter: leader).map(\.pid).contains(member))
        // Same id, different start time: the group id was recycled, so nothing in it is ours.
        let foreign = PluginProcessTree.Entry(pid: leader.pid, parent: leader.parent, group: leader.group,
                                               startSeconds: leader.startSeconds - 1, startMicroseconds: leader.startMicroseconds)
        #expect(PluginProcessTree.members(ofGroup: p.processIdentifier, startedAfter: foreign).isEmpty)
        p.terminate(); kill(member, SIGKILL)
    }
    @Test func pluginTimeoutStillReleasesTheWriteLock() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var repository = URL(filePath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let runner = repository.appending(path: "PluginSupport/plugin-runner.mjs")
        let node = try PluginProcess.executable("node")
        #expect(FileManager.default.fileExists(atPath: runner.path))
        let store = try LocalStore(root: root)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.plugins]) },
            presenter: { _ in Issue.record("Explicit plugin requests should not confirm"); return .rejected },
            pluginRuntime: .init(nodePath: node, runnerPath: runner.path))
        await service.plugins.setInstallationCommand { _, args, _, _ in
            if args.first == "clone" { try prepareHangingFixture(URL(filePath: args.last!)) }
            return PluginCommandResult(stdout: "commit-1", stderr: "", exitCode: 0)
        }
        try await service.plugins.install(repository: "https://github.com/example/plugin")
        await service.plugins.setEnabled("example", true)

        let hanging = ActionRequest(requestID: "hang", tool: "plugin_example__hang", arguments: ["text": .string("x")],
                                    origin: .agent(sessionID: "s"), intent: .explicitRequest)
        let first = try await withTimeout(.seconds(25)) { await service.submit(hanging) }
        // Unknown outcome stays unverified rather than being reported as done.
        #expect(first.status == .pendingVerification)

        let quick = ActionRequest(requestID: "quick", tool: "plugin_example__quick", arguments: ["text": .string("ok")],
                                  origin: .agent(sessionID: "s"), intent: .explicitRequest)
        let second = try await withTimeout(.seconds(25)) { await service.submit(quick) }
        #expect(second.status == .completed)
        #expect(second.output?["text"] == .string("ok"))
        #expect(second.readback?["text"] == .string("ok"))
    }
    @Test func updateWaitsForExecutionLeaseAndDisableBlocksNewCalls() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        await manager.setInstallationCommand(installer())
        try await manager.install(repository: "https://github.com/example/plugin")
        await manager.setEnabled("example", true)
        try await manager.acquire("example", requestID: "lease")
        await manager.setInstallationCommand(installer(version: "2"))
        let update = Task { try await manager.install(repository: "https://github.com/example/plugin") }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await manager.installed().first?.commit == "commit-1")
        await manager.setEnabled("example", false)
        #expect(await manager.definitions().isEmpty)
        await manager.release("example", requestID: "lease")
        try await update.value
        #expect(await manager.installed().first?.commit == "commit-2")
        #expect(await manager.installed().first?.enabled == false)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASKY_ORCA_LIVE_TEST"] == "1"))
    func liveOrcaCLISkillAndProjectDiscovery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-orca-discovery-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var repository = URL(filePath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let service = ToolService(store: try LocalStore(root: root),
            policy: { PolicySnapshot(enabledSources: [.plugins]) }, presenter: { _ in .rejected },
            pluginRuntime: .init(nodePath: try PluginProcess.executable("node"), runnerPath: repository.appending(path: "PluginSupport/plugin-runner.mjs").path))
        // Validate optional unpublished source through ToolService and its worker,
        // without changing the user's installed plugin or sending Agent prompts.
        if let source = ProcessInfo.processInfo.environment["ASKY_ORCA_PLUGIN_SOURCE"] {
            await service.plugins.setInstallationCommand { _, args, _, _ in
                if args.first == "clone" {
                    try FileManager.default.copyItem(at: URL(filePath: source), to: URL(filePath: args.last!))
                }
                return PluginCommandResult(stdout: "local-validation", stderr: "", exitCode: 0)
            }
        }
        try await service.plugins.install(repository: PluginManager.officialRepositories[0])
        await service.plugins.setEnabled("orca", true)
        let guide = await service.submit(ActionRequest(tool: "plugin_orca__cli_query",
            arguments: ["arguments": ["skills", "get", "orca-cli"]],
            origin: .agent(sessionID: "live-discovery"), intent: .explicitRequest))
        #expect(guide.status == .completed)
        #expect(guide.output?["stdout"]?.stringValue?.contains("repo list") == true)
        let inventory = await service.submit(ActionRequest(tool: "plugin_orca__cli_query",
            arguments: ["arguments": ["repo", "list"]],
            origin: .agent(sessionID: "live-discovery"), intent: .explicitRequest))
        #expect(inventory.status == .completed)
        let repos = try #require(inventory.output?["result"]?["repos"]?.arrayValue)
        #expect(repos.allSatisfy { $0["id"]?.stringValue != nil && $0["path"]?.stringValue != nil })
        print("Live Orca discovery: \(repos.count) projects; AGUI found: \(repos.contains { $0["displayName"]?.stringValue == "AGUI project" })")
    }
    @Test func localDirectoryValidation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-local-validate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let missingManifest = root.appending(path: "empty-dir")
        try FileManager.default.createDirectory(at: missingManifest, withIntermediateDirectories: true)
        let plainFile = root.appending(path: "not-a-dir")
        try "hello".write(to: plainFile, atomically: true, encoding: .utf8)
        for bad in ["", "   ", "relative/path", root.appending(path: "does-not-exist").path, plainFile.path, missingManifest.path] {
            #expect(throws: Error.self) { _ = try PluginManager.localDirectoryPath(bad) }
        }
        let validDir = root.appending(path: "valid-plugin")
        try prepareFixture(validDir)
        let resolved = try PluginManager.localDirectoryPath(validDir.path)
        #expect(resolved == validDir.resolvingSymlinksInPath().standardizedFileURL.path)
    }
    @Test func installUpdateRollbackAndUninstallFromLocalDirectory() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "asky-local-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let storeRoot = temp.appending(path: "store")
        let sourceDir = temp.appending(path: "my-local-plugin")
        let otherDir = temp.appending(path: "other-local-plugin")
        func writeLocalNativePlugin(at dir: URL, version: String, responseText: String) throws {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifest = """
            {"id":"local_echo","name":"Local Echo","version":"\(version)","apiVersion":2,"entry":"run.sh",
            "tools":[{"name":"say","description":"Say","effect":"read","confirmation":"never","timeoutSeconds":10,
            "inputSchema":{"type":"object","properties":{},"additionalProperties":false}}]}
            """
            try manifest.write(to: dir.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
            let script = dir.appending(path: "run.sh")
            try "#!/bin/sh\nread -r _line\nprintf '%s\\n' '{\"type\":\"result\",\"value\":{\"text\":\"\(responseText)\"}}'\n"
                .write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        try writeLocalNativePlugin(at: sourceDir, version: "1.0.0", responseText: "v1")
        try FileManager.default.createDirectory(at: sourceDir.appending(path: ".git"), withIntermediateDirectories: true)
        try "secret".write(to: sourceDir.appending(path: ".git/config"), atomically: true, encoding: .utf8)

        let store = try LocalStore(root: storeRoot)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.plugins]) }, presenter: { _ in .rejected })
        // Local folder install must not invoke git or any external installer command.
        await service.plugins.setInstallationCommand { executable, _, _, _ in
            throw ToolError(.adapterFailure, "unexpected command: \(executable)")
        }

        try await service.plugins.install(localDirectory: sourceDir.path)
        let first = try #require(await service.plugins.installed().first)
        #expect(first.id == "local_echo")
        #expect(first.isLocal == true)
        #expect(first.isOfficial == false)
        #expect(first.enabled == false)
        #expect(first.repository == sourceDir.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(!FileManager.default.fileExists(atPath: storeRoot.appending(path: "plugins/local_echo/.git").path))

        await service.plugins.setEnabled("local_echo", true)
        let r1 = await service.submit(ActionRequest(tool: "plugin_local_echo__say", arguments: [:], origin: .agent(sessionID: "s"), intent: .explicitRequest))
        #expect(r1.status == .completed)
        #expect(r1.output?["text"] == .string("v1"))

        // Update from the same local directory preserves enabled state and enables rollback.
        try writeLocalNativePlugin(at: sourceDir, version: "2.0.0", responseText: "v2")
        try await service.plugins.update("local_echo")
        let updated = try #require(await service.plugins.installed().first)
        #expect(updated.manifest.version == "2.0.0")
        #expect(updated.enabled == true)
        #expect(updated.previousCommit == first.commit)
        let r2 = await service.submit(ActionRequest(tool: "plugin_local_echo__say", arguments: [:], origin: .agent(sessionID: "s"), intent: .explicitRequest))
        #expect(r2.status == .completed)
        #expect(r2.output?["text"] == .string("v2"))

        // Rollback restores previous snapshot.
        try await service.plugins.rollback("local_echo")
        let rolled = try #require(await service.plugins.installed().first)
        #expect(rolled.manifest.version == "1.0.0")
        let r3 = await service.submit(ActionRequest(tool: "plugin_local_echo__say", arguments: [:], origin: .agent(sessionID: "s"), intent: .explicitRequest))
        #expect(r3.status == .completed)
        #expect(r3.output?["text"] == .string("v1"))

        // Another local folder with the same plugin ID is rejected.
        try writeLocalNativePlugin(at: otherDir, version: "3.0.0", responseText: "other")
        await #expect(throws: Error.self) { try await service.plugins.install(localDirectory: otherDir.path) }

        // Installing from inside Asky's own plugin install directory is rejected.
        let installedCopy = storeRoot.appending(path: "plugins/local_echo")
        await #expect(throws: Error.self) { try await service.plugins.install(localDirectory: installedCopy.path) }

        // Uninstalling removes Asky's copy without touching the user's source directory.
        try await service.plugins.uninstall("local_echo")
        #expect(await service.plugins.installed().isEmpty)
        #expect(FileManager.default.fileExists(atPath: sourceDir.appending(path: "asky-plugin.json").path))
    }

    @Test func adaptiveGuidanceSwitchesBetweenInlineAndOnDemandDirectory() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "asky-adaptive-guidance-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let storeRoot = temp.appending(path: "store")
        let alphaDir = temp.appending(path: "alpha")
        let betaDir = temp.appending(path: "beta")

        func writePlugin(at dir: URL, id: String, name: String, tool: String, skill: String) throws {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifest = """
            {"id":"\(id)","name":"\(name)","version":"1.0.0","apiVersion":2,"entry":"run.sh","instructions":"SKILL.md",
            "tools":[{"name":"\(tool)","description":"Execute \(name) work","effect":"read","confirmation":"never","timeoutSeconds":10,
            "inputSchema":{"type":"object","properties":{},"additionalProperties":false}}]}
            """
            try manifest.write(to: dir.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
            try skill.write(to: dir.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
            let script = dir.appending(path: "run.sh")
            try "#!/bin/sh\nread -r _line\nprintf '%s\\n' '{\"type\":\"result\",\"value\":{\"ok\":true}}'\n"
                .write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }

        let alphaSkill = "# Alpha\n\n通过 Alpha CLI 查询文档与待办事项。\n\n详细步骤 A1 / A2 / A3。"
        let betaSkill = "---\ntitle: Beta\n---\n# Beta\n\n在独立工作区派发任务并跟踪状态。\n\n" + String(repeating: "详细规范章节内容。", count: 30)
        try writePlugin(at: alphaDir, id: "alpha", name: "Alpha", tool: "query", skill: alphaSkill)
        try writePlugin(at: betaDir, id: "beta", name: "Beta", tool: "dispatch", skill: betaSkill)

        let store = try LocalStore(root: storeRoot)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.plugins]) },
            presenter: { _ in .rejected },
            pluginRuntime: .init(inlineGuidanceBudgetBytes: 256)
        )
        try await service.plugins.install(localDirectory: alphaDir.path)
        try await service.plugins.install(localDirectory: betaDir.path)

        // Single small plugin stays below the 256-byte inline budget: full SKILL.md is inlined, no extra lookup tool.
        await service.plugins.setEnabled("alpha", true)
        let inlineGuidance = await service.plugins.guidance()
        #expect(inlineGuidance == ["插件 alpha：\n" + alphaSkill])
        let inlineDefs = await service.definitions(for: .agent(sessionID: "s"))
        #expect(inlineDefs.map(\.name) == ["plugin_alpha__query"])

        // Enabling the second larger plugin exceeds the budget: switches to directory + on-demand reader tool.
        await service.plugins.setEnabled("beta", true)
        let directoryGuidance = await service.plugins.guidance()
        #expect(directoryGuidance.count == 1)
        let directoryText = try #require(directoryGuidance.first)
        #expect(directoryText.contains(PluginManager.guidanceReadToolName))
        #expect(directoryText.contains("- alpha（Alpha）：通过 Alpha CLI 查询文档与待办事项。"))
        #expect(directoryText.contains("- beta（Beta）：在独立工作区派发任务并跟踪状态。"))
        #expect(!directoryText.contains("详细步骤 A1 / A2 / A3。"))

        let agentDefs = await service.definitions(for: .agent(sessionID: "s"))
        #expect(agentDefs.map(\.name).contains(PluginManager.guidanceReadToolName))
        #expect(await service.definitions(for: .launcher).map(\.name).contains(PluginManager.guidanceReadToolName) == false)
        #expect(await service.definitions(for: .mcp(instanceID: "m")).isEmpty)

        // Agent can read full SKILL.md on demand (both exact ID and `plugin_` prefixed ID), while Launcher/MCP cannot.
        let readAlpha = await service.submit(ActionRequest(
            tool: PluginManager.guidanceReadToolName,
            arguments: ["plugin": "alpha"],
            origin: .agent(sessionID: "s"),
            intent: .aiSuggested
        ))
        #expect(readAlpha.status == .completed)
        #expect(readAlpha.output?["plugin"] == "alpha")
        #expect(readAlpha.output?["guidance"] == .string(alphaSkill))

        let readPrefixed = await service.submit(ActionRequest(
            tool: PluginManager.guidanceReadToolName,
            arguments: ["plugin": "plugin_beta"],
            origin: .agent(sessionID: "s"),
            intent: .aiSuggested
        ))
        #expect(readPrefixed.status == .completed)
        #expect(readPrefixed.output?["guidance"] == .string(betaSkill))

        let missing = await service.submit(ActionRequest(
            tool: PluginManager.guidanceReadToolName,
            arguments: ["plugin": "unknown"],
            origin: .agent(sessionID: "s"),
            intent: .aiSuggested
        ))
        #expect(missing.status == .failed && missing.error?.code == .targetNotFound)

        let launcherBlocked = await service.submit(ActionRequest(
            tool: PluginManager.guidanceReadToolName,
            arguments: ["plugin": "alpha"],
            origin: .launcher,
            intent: .explicitRequest
        ))
        #expect(launcherBlocked.status == .failed && launcherBlocked.error?.code == .unknownTool)
    }

    @Test func pluginStateEnforcesSizeCapWithoutBumpingSettingsRevision() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "asky-state-cap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let storeRoot = temp.appending(path: "store")
        let pluginDir = temp.appending(path: "stateful")
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)

        let manifest = """
        {"id":"stateful","name":"Stateful","version":"1.0.0","apiVersion":2,"entry":"run.sh",
        "tools":[{"name":"save","description":"Save","effect":"read","confirmation":"never","timeoutSeconds":10,
        "inputSchema":{"type":"object","required":["blob"],"properties":{"blob":{"type":"string"}},"additionalProperties":false}}]}
        """
        try manifest.write(to: pluginDir.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        let script = pluginDir.appending(path: "run.sh")
        // Extract `blob` from arguments via python3 or pure shell? Python3 is standard in test suite (`scripts/check.sh`).
        let workerScript = """
        #!/usr/bin/env python3
        import json, sys
        req = json.loads(sys.stdin.readline())
        blob = req["arguments"]["blob"]
        sys.stdout.write(json.dumps({"type": "rpc", "id": 1, "method": "state", "value": {"blob": blob}}) + "\\n")
        sys.stdout.flush()
        resp = json.loads(sys.stdin.readline())
        if "error" in resp and resp["error"]:
            sys.stdout.write(json.dumps({"type": "result", "error": resp["error"], "errorCode": "invalidArguments"}) + "\\n")
        else:
            sys.stdout.write(json.dumps({"type": "result", "value": {"saved": True}}) + "\\n")
        sys.stdout.flush()
        """
        try workerScript.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let store = try LocalStore(root: storeRoot)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.plugins]) },
            presenter: { _ in .rejected },
            pluginRuntime: .init(maxStateBytes: 1024)
        )
        try await service.plugins.install(localDirectory: pluginDir.path)
        await service.plugins.setEnabled("stateful", true)

        let revBefore = store.settingsRevision
        let ok = await service.submit(ActionRequest(
            tool: "plugin_stateful__save",
            arguments: ["blob": "small-checkpoint"],
            origin: .agent(sessionID: "s"),
            intent: .explicitRequest
        ))
        #expect(ok.status == .completed)
        #expect(store.settingsRevision == revBefore)
        #expect(store.codableSetting("plugins.state.stateful", as: JSONValue.self)?["blob"] == "small-checkpoint")

        let oversized = await service.submit(ActionRequest(
            tool: "plugin_stateful__save",
            arguments: ["blob": .string(String(repeating: "x", count: 2048))],
            origin: .agent(sessionID: "s"),
            intent: .explicitRequest
        ))
        #expect(oversized.status == .failed && oversized.error?.code == .invalidArguments)
        // Previous valid checkpoint remains intact and settingsRevision stays untouched.
        #expect(store.codableSetting("plugins.state.stateful", as: JSONValue.self)?["blob"] == "small-checkpoint")
        #expect(store.settingsRevision == revBefore)
    }

}
