import Darwin
import Foundation
import Testing
import Contracts
import LocalStore
@testable import ToolService

private func fixture(_ version: String = "1", dependency: Bool = false) -> String {
    """
    {"id":"example","name":"Example","version":"\(version)","apiVersion":1,"entry":"index.mjs","instructions":"SKILL.md",
    "configuration":[{"key":"choice","label":"Choice","type":"enum","options":["one","two"],"required":true,"defaultValue":"one"}],
    "commands":[{"name":"run","title":"Run","tool":"run","mode":"action","queryArgument":"text"}],
    "tools":[{"name":"run","agentVisible":true,"description":"Run","effect":"write","confirmation":"explicitDirectOtherwiseConfirm","timeoutSeconds":20,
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
    "commands":[{"name":"hang","title":"Hang","tool":"hang","mode":"action","queryArgument":"text"},
    {"name":"quick","title":"Quick","tool":"quick","mode":"action","queryArgument":"text"}],
    "tools":[{"name":"hang","description":"Hang","effect":"write","confirmation":"explicitDirectOtherwiseConfirm","timeoutSeconds":2,
    "inputSchema":{"type":"object","required":["text"],"additionalProperties":false,"properties":{"text":{"type":"string","minLength":1}}}},
    {"name":"quick","description":"Quick","effect":"write","confirmation":"explicitDirectOtherwiseConfirm","timeoutSeconds":20,
    "inputSchema":{"type":"object","required":["text"],"additionalProperties":false,"properties":{"text":{"type":"string","minLength":1}}}}]}
    """.write(to: url.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
    try "Use example tools.".write(to: url.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    // The CLI exits at once and leaves a descendant holding both pipes open.
    try """
    export default {tools:{
    hang:{async execute(args,ctx){ await ctx.exec('/bin/sh',['-c','sleep 30 & echo $! > "$1"; echo ready; exit 0','sh',args.text],{timeoutSeconds:30}); return {text:'never'}; },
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
private func waitForMarker(_ marker: URL) async throws {
    for _ in 0..<200 {
        if let raw = try? String(contentsOf: marker, encoding: .utf8),
           let pid = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    _ = try descendantPID(marker)
}

private func waitUntilGone(_ pid: pid_t, attempts: Int = 60) async -> Bool {
    for _ in 0..<attempts {
        if kill(pid, 0) != 0 { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}
@Suite struct PluginTests {
    @Test func persistentFramesStartANewBudgetAfterLongIdle() async throws {
        try await blockingWork {
            var now: TimeInterval = 0
            let cli = try LocalAIProcess(URL(filePath: "/bin/cat"), timeout: 15,
                                         cancelled: .init(initialState: false), uptime: { now })
            defer { cli.cleanup() }
            try cli.start([])
            for turn in 1...2 {
                let frame: JSONValue = ["turn": .number(Double(turn))]
                try cli.send(frame)
                var descriptor = pollfd(fd: try #require(cli.outputDescriptor), events: Int16(POLLIN), revents: 0)
                try #require(poll(&descriptor, 1, 5000) == 1)
                now += 301
                #expect(throws: LocalAIError.timeout) { try cli.next(bufferedOnly: true) }
                #expect(try cli.availableFrames(readOutput: true) == [frame])
            }
        }
    }

    @Test func blockingReadsRetainAbsoluteDeadlineDespiteProgress() async throws {
        try await blockingWork {
            var now: TimeInterval = 0
            let cli = try LocalAIProcess(URL(filePath: "/bin/cat"), timeout: 60,
                                         cancelled: .init(initialState: false), uptime: { now })
            defer { cli.cleanup() }
            try cli.start([])
            for _ in 0..<5 {
                try cli.send(true)
                now += 50
                #expect(try cli.next() == .bool(true))
            }
            try cli.send(false)
            now += 50
            #expect(throws: LocalAIError.timeout) { try cli.next() }
        }
    }

    @Test func localAIProcessCleanupStopsTermIgnoringDescendant() async throws {
        let pid = try await blockingWork {
            let cli = try LocalAIProcess(URL(filePath: "/bin/sh"), timeout: 5, cancelled: .init(initialState: false))
            defer { cli.cleanup() }
            try cli.start(["-c", "trap '' TERM; sleep 12 & echo $!; wait"])
            let result = try cli.next()?.numberValue
            return try #require(result.flatMap { pid_t(exactly: $0) })
        }
        #expect(await waitUntilGone(pid))
    }

    @Test func repositoryAndManifestValidation() throws {
        #expect(try PluginManager.repositoryURL("https://github.com/niall-young/asky-plugin-color-picker.git/") == "https://github.com/niall-young/asky-plugin-color-picker")
        #expect(try PluginManager.repositoryURL("https://github.com/example/asky-plugin-demo.git") == "https://github.com/example/asky-plugin-demo")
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
        #expect(await manager.launcherCommands().isEmpty)
        #expect(await manager.adapter(named: "plugin_example__run", origin: .launcher) == nil)
        #expect(await PluginManager(store: store).installed().first?.enabled == false)
        await manager.setEnabled("example", true)
        #expect(await manager.launcherCommands().count == 1)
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
        #expect(await manager.launcherCommands().isEmpty)
        #expect(await manager.adapter(named: "plugin_example__run", origin: .launcher) == nil)
        await #expect(throws: Error.self) { try await manager.configure("example", values: ["choice": "invalid"]) }
        store.setCodableSetting("plugins.state.example", ["kept": true] as JSONValue)
        try await manager.uninstall("example")
        #expect(await manager.installed().isEmpty)
        #expect(store.codableSetting("plugins.state.example", as: JSONValue.self) == nil)
    }
    @Test func uninstallRequiresAnInstalledIdentifierAndConfinedDirectories() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let manager = PluginManager(store: store)
        await manager.setInstallationCommand(installer())
        try await manager.install(repository: "https://github.com/example/plugin")
        let sentinel = root.appending(path: "keep")
        let unknown = root.appending(path: "plugins/unknown")
        try Data("keep".utf8).write(to: sentinel)
        try fm.createDirectory(at: unknown, withIntermediateDirectories: false)
        for id in ["..", ".", "", "a/../..", "unknown", "example\n", "example.previous"] {
            await #expect(throws: Error.self) { try await manager.uninstall(id) }
            #expect(fm.fileExists(atPath: sentinel.path))
            #expect(fm.fileExists(atPath: unknown.path))
            #expect(fm.fileExists(atPath: root.appending(path: "plugins/example/index.mjs").path))
        }
        let previous = root.appending(path: "plugins/example.previous")
        try fm.createSymbolicLink(at: previous, withDestinationURL: root)
        await #expect(throws: Error.self) { try await manager.uninstall("example") }
        #expect(fm.fileExists(atPath: root.appending(path: "plugins/example/index.mjs").path))
        #expect(fm.fileExists(atPath: sentinel.path))
        #expect(await manager.installed().count == 1)
    }

    @Test func installRejectsUnconfinedLinksAndOversizedMetadata() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        let source = root.appending(path: "source")
        try prepareFixture(source)
        for name in ["asky-plugin.json", "package.json", "unused"] {
            let file = source.appending(path: name)
            let outside = root.appending(path: name)
            if name == "asky-plugin.json" { try fm.moveItem(at: file, to: outside) }
            else { try Data("{}".utf8).write(to: outside) }
            try fm.createSymbolicLink(at: file, withDestinationURL: outside)
            await #expect(throws: Error.self) { try await manager.install(localDirectory: source.path) }
            try fm.removeItem(at: file)
            if name == "asky-plugin.json" { try fm.moveItem(at: outside, to: file) }
        }
        let file = source.appending(path: "asky-plugin.json")
        try Data((fixture() + String(repeating: " ", count: 131072)).utf8).write(to: file)
        #expect(throws: Error.self) { try PluginManifest.boundedResource("asky-plugin.json", at: source) }
        await #expect(throws: Error.self) { try await manager.install(localDirectory: source.path) }
        #expect(await manager.installed().isEmpty)
    }

    @Test func invalidDefaultsAreRejectedAndLegacyValuesCanBeRepaired() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        try prepareFixture(root)
        var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(fixture().utf8))
        manifest.configuration?[0].defaultValue = false
        #expect(throws: Error.self) { try manifest.validate(at: root) }
        let old = InstalledPlugin(manifest: manifest, repository: root.path, commit: "old",
                                  enabled: false, configuration: ["choice":false])
        store.setCodableSetting("plugins.installed", [old])
        let manager = PluginManager(store: store)
        try await manager.configure("example", values: ["choice":false, "other":"ok"])
        await #expect(throws: Error.self) { try await manager.configure("example", values: ["choice":true]) }
        try await manager.configure("example", values: ["choice":"two"])
        #expect(await manager.installed().first?.configuration["choice"] == "two")
    }

    @Test func updatingOnePluginDoesNotBlockAnother() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        await manager.setInstallationCommand(installer())
        try await manager.install(repository: "https://github.com/example/plugin")
        let folder = root.appending(path: "other")
        try prepareFixture(folder)
        try Data(fixture().replacingOccurrences(of: "\"example\"", with: "\"other\"").utf8)
            .write(to: folder.appending(path: "asky-plugin.json"))
        try await manager.install(localDirectory: folder.path)
        await manager.setEnabled("other", true)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        await manager.setReleaseLookup { _ in
            signal.finish()
            for await _ in resume {}
            return nil
        }
        let update = Task { try await manager.update("example") }
        defer { release.finish() }
        for await _ in started {}
        await #expect(throws: Error.self) { try await manager.uninstall("example") }
        try await manager.acquire("other", requestID: "request")
        await manager.release("other", requestID: "request")
        release.finish()
        _ = try await update.value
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
        let request = ActionRequest(requestID: "stable-request", tool: "plugin_example__run", arguments: ["text": .string(text)], origin: .launcher, intent: .explicitRequest)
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
        defer { running.cancel() }
        try await waitForMarker(cancelledMarker)
        running.cancel()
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
    @Test func cancellationReclaimsSameGroupDescendantsSpawnedBeforeSIGKILL() async throws {
        let early = FileManager.default.temporaryDirectory.appending(path: "asky-early-\(UUID().uuidString).pid")
        let late = FileManager.default.temporaryDirectory.appending(path: "asky-late-\(UUID().uuidString).pid")
        let p = Process()
        defer {
            if let pid = try? descendantPID(early), pid > 1 { _ = kill(pid, SIGKILL) }
            if let pid = try? descendantPID(late), pid > 1 { _ = kill(pid, SIGKILL) }
            if p.processIdentifier > 1 { _ = kill(p.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(at: early); try? FileManager.default.removeItem(at: late)
        }
        // SIGTERM is ignored so the group survives until SIGKILL and spawns another member in the grace window.
        let script = "trap \"\" TERM; sleep 30 & echo $! > \(early.path); while [ ! -e \(late.path).go ]; do sleep 0.01; done; sleep 30 & echo $! > \(late.path); wait"
        p.executableURL = URL(filePath: "/bin/sh"); p.arguments = ["-c", script]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let control = PluginProcessControl()
        try control.launch(p)
        let release = URL(fileURLWithPath: late.path + ".go")
        defer { try? FileManager.default.removeItem(at: release) }
        try await waitForMarker(early)
        control.cancel()
        try Data().write(to: release)
        try await Task.sleep(for: .milliseconds(1000))
        let registered = try descendantPID(early), lateDescendant = try descendantPID(late)
        // Both initial members and same-group descendants spawned before SIGKILL are reclaimed by the identity-bound rescan.
        #expect(await waitUntilGone(registered, attempts: 20))
        #expect(await waitUntilGone(lateDescendant, attempts: 20))
        #expect(await waitUntilGone(p.processIdentifier, attempts: 20))
    }
    @Test func repeatedCancellationEscalatesOnceReclaimsLateDescendantsAndStillReportsTimeout() async throws {
        let early = FileManager.default.temporaryDirectory.appending(path: "asky-twice-early-\(UUID().uuidString).pid")
        let late = FileManager.default.temporaryDirectory.appending(path: "asky-twice-late-\(UUID().uuidString).pid")
        let p = Process()
        defer {
            if let pid = try? descendantPID(early), pid > 1 { _ = kill(pid, SIGKILL) }
            if let pid = try? descendantPID(late), pid > 1 { _ = kill(pid, SIGKILL) }
            if p.processIdentifier > 1 { _ = kill(p.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(at: early); try? FileManager.default.removeItem(at: late)
        }
        let script = "trap \"\" TERM; sleep 30 & echo $! > \(early.path); while [ ! -e \(late.path).go ]; do sleep 0.01; done; sleep 30 & echo $! > \(late.path); wait"
        p.executableURL = URL(filePath: "/bin/sh"); p.arguments = ["-c", script]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let control = PluginProcessControl()
        try control.launch(p)
        let release = URL(fileURLWithPath: late.path + ".go")
        defer { try? FileManager.default.removeItem(at: release) }
        try await waitForMarker(early)
        control.cancel()
        try Data().write(to: release)
        // Wait past the first cancellation's SIGKILL escalation before issuing a second cancel.
        try await Task.sleep(for: .milliseconds(800))
        control.cancel(timedOut: true)
        // The second call still refines the reported reason without re-signalling.
        #expect(throws: ToolError.self) { try control.check() }
        let registered = try descendantPID(early), lateDescendant = try descendantPID(late)
        #expect(await waitUntilGone(registered, attempts: 20))
        #expect(await waitUntilGone(lateDescendant, attempts: 20))
        #expect(await waitUntilGone(p.processIdentifier, attempts: 20))
    }
    @Test func alreadyReapedShellStillHasABoundedGroup() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "asky-reaped-\(UUID()).pid")
        defer { try? FileManager.default.removeItem(at: marker) }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", pipeHoldingScript(marker)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var before = timeval()
        gettimeofday(&before, nil)
        try process.run()
        // Force the lookup race deterministically instead of relying on a fast scheduler.
        for _ in 0..<100 where process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        let pid = process.processIdentifier
        let child = try descendantPID(marker)
        #expect(!process.isRunning && kill(pid, 0) == -1)
        #expect(getpgid(child) == pid)
        let bound = try #require(PluginProcessTree.launchBound(pid, before: before))
        try await blockingWork {
            PluginProcessTree.terminate(process, launched: bound, wait: true)
        }
        let result = kill(child, 0)
        let failure = errno
        #expect(result == -1)
        #expect(failure == ESRCH)
        #expect(PluginProcessTree.launchBound(pid, before: before) == nil)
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

        let marker = root.appending(path: "nested-exec.pid")
        let hanging = ActionRequest(requestID: "hang", tool: "plugin_example__hang", arguments: ["text": .string(marker.path)],
                                    origin: .launcher, intent: .explicitRequest)
        let first = try await withTimeout(.seconds(25)) { await service.submit(hanging) }
        // Unknown outcome stays unverified rather than being reported as done.
        #expect(first.status == .pendingVerification)
        #expect(await waitUntilGone(try descendantPID(marker)))

        let quick = ActionRequest(requestID: "quick", tool: "plugin_example__quick", arguments: ["text": .string("ok")],
                                  origin: .launcher, intent: .explicitRequest)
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
        #expect(await manager.launcherCommands().isEmpty)
        await manager.release("example", requestID: "lease")
        try await update.value
        #expect(await manager.installed().first?.commit == "commit-2")
        #expect(await manager.installed().first?.enabled == false)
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
            "commands":[{"name":"say","title":"Say","tool":"say","mode":"action"}],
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
        #expect(first.enabled == false)
        #expect(first.repository == sourceDir.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(!FileManager.default.fileExists(atPath: storeRoot.appending(path: "plugins/local_echo/.git").path))

        await service.plugins.setEnabled("local_echo", true)
        let r1 = await service.submit(ActionRequest(tool: "plugin_local_echo__say", arguments: [:], origin: .launcher, intent: .explicitRequest))
        #expect(r1.status == .completed)
        #expect(r1.output?["text"] == .string("v1"))

        // Update from the same local directory preserves enabled state and enables rollback.
        try writeLocalNativePlugin(at: sourceDir, version: "2.0.0", responseText: "v2")
        try await service.plugins.update("local_echo")
        let updated = try #require(await service.plugins.installed().first)
        #expect(updated.manifest.version == "2.0.0")
        #expect(updated.enabled == true)
        #expect(updated.previousCommit == first.commit)
        let r2 = await service.submit(ActionRequest(tool: "plugin_local_echo__say", arguments: [:], origin: .launcher, intent: .explicitRequest))
        #expect(r2.status == .completed)
        #expect(r2.output?["text"] == .string("v2"))

        // Rollback restores previous snapshot.
        try await service.plugins.rollback("local_echo")
        let rolled = try #require(await service.plugins.installed().first)
        #expect(rolled.manifest.version == "1.0.0")
        let r3 = await service.submit(ActionRequest(tool: "plugin_local_echo__say", arguments: [:], origin: .launcher, intent: .explicitRequest))
        #expect(r3.status == .completed)
        #expect(r3.output?["text"] == .string("v1"))

        // Another local folder with the same plugin ID is rejected.
        try writeLocalNativePlugin(at: otherDir, version: "3.0.0", responseText: "other")
        await #expect(throws: Error.self) { try await service.plugins.install(localDirectory: otherDir.path) }

        // Installing from inside Asky's own plugin install directory is rejected.
        let installedCopy = storeRoot.appending(path: "plugins/local_echo")
        await #expect(throws: Error.self) { try await service.plugins.install(localDirectory: installedCopy.path) }

        // Uninstalling removes Asky's copy without touching the user's source directory.
        store.setCodableSetting("plugins.state.local_echo", ["saved":true] as JSONValue)
        try await service.plugins.uninstall("local_echo")
        #expect(store.codableSetting("plugins.state.local_echo", as: JSONValue.self) == nil)
        #expect(await service.plugins.installed().isEmpty)
        #expect(FileManager.default.fileExists(atPath: sourceDir.appending(path: "asky-plugin.json").path))
    }

    @Test func legacyPluginsCannotPublishOrInvokeAgentTools() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        var legacy = try JSONDecoder().decode(PluginManifest.self, from: Data(fixture().utf8))
        legacy.commands = nil
        let record = InstalledPlugin(manifest: legacy, repository: "https://github.com/example/legacy",
                                     commit: "legacy", enabled: true, configuration: ["choice": "one"])
        store.setCodableSetting("plugins.installed", [record])
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.plugins]) },
                                  presenter: { _ in Issue.record("Unexpected plugin approval"); return .rejected })
        #expect(await service.plugins.installed().isEmpty)
        #expect(await service.plugins.checkForUpdates().checkedCount == 0)
        #expect(await service.plugins.launcherCommands().isEmpty)
        #expect(await service.plugins.adapter(named: "plugin_example__run", origin: .launcher) == nil)
        #expect(store.codableSetting("plugins.installed", as: [InstalledPlugin].self) == [record])

        await service.plugins.setInstallationCommand(installer(version: "2"))
        try await service.plugins.install(repository: record.repository)
        #expect(await service.plugins.launcherCommands().count == 1)
        #expect(await service.plugins.adapter(named: "plugin_example__run", origin: .launcher) != nil)
        #expect(await service.definitions(for: .agent(sessionID: "s")).isEmpty)
        for name in ["plugin_example__run", "plugin_guidance_read"] {
            let result = await service.submit(ActionRequest(tool: name, arguments: [:], origin: .agent(sessionID: "s"), intent: .explicitRequest))
            #expect(result.error?.code == .unknownTool)
        }
        // Unregistered MCP instance is rejected even though plugin tools can be opted into per MCP instance.
        #expect(await service.definitions(for: .mcp(instanceID: "m")).isEmpty)
        let unauthorizedMCP = await service.submit(ActionRequest(tool: "plugin_example__run", arguments: [:], origin: .mcp(instanceID: "m"), intent: .explicitRequest))
        #expect(unauthorizedMCP.error?.code == .permissionDenied)
        let missingGuidance = await service.submit(ActionRequest(tool: "plugin_guidance_read", arguments: [:], origin: .mcp(instanceID: "m"), intent: .explicitRequest))
        #expect(missingGuidance.error?.code == .unknownTool)
    }

    @Test func pluginStateEnforcesSizeCapWithoutBumpingSettingsRevision() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "asky-state-cap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let storeRoot = temp.appending(path: "store")
        let pluginDir = temp.appending(path: "stateful")
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)

        let manifest = """
        {"id":"stateful","name":"Stateful","version":"1.0.0","apiVersion":2,"entry":"run.sh",
        "commands":[{"name":"save","title":"Save","tool":"save","mode":"action","queryArgument":"blob"}],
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
            origin: .launcher,
            intent: .explicitRequest
        ))
        #expect(ok.status == .completed)
        #expect(store.settingsRevision == revBefore)
        #expect(store.codableSetting("plugins.state.stateful", as: JSONValue.self)?["blob"] == "small-checkpoint")

        let oversized = await service.submit(ActionRequest(
            tool: "plugin_stateful__save",
            arguments: ["blob": .string(String(repeating: "x", count: 2048))],
            origin: .launcher,
            intent: .explicitRequest
        ))
        #expect(oversized.status == .failed && oversized.error?.code == .invalidArguments)
        // Previous valid checkpoint remains intact and settingsRevision stays untouched.
        #expect(store.codableSetting("plugins.state.stateful", as: JSONValue.self)?["blob"] == "small-checkpoint")
        #expect(store.settingsRevision == revBefore)
    }

    private static func openFileDescriptorCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    @Test func pluginProcessCommandDoesNotLeakFileDescriptorsAcrossRepeatedCalls() async throws {
        // Warm up once before measuring baseline open FDs.
        let warmup = try await PluginProcess.command("/usr/bin/true", [], seconds: 60)
        #expect(warmup.exitCode == 0)

        let fdBefore = Self.openFileDescriptorCount()
        for _ in 0..<40 {
            let result = try await PluginProcess.command("/usr/bin/true", [], seconds: 60)
            #expect(result.exitCode == 0)
        }
        let fdAfter = Self.openFileDescriptorCount()
        #expect(fdAfter - fdBefore <= 4)
    }

    @Test func pluginProcessCommandNormalExitReapsBackgroundGrandchild() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "asky-proc-orphan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let marker = dir.appending(path: "grandchild.pid")
        var spawnedPID: pid_t?
        defer {
            if let pid = spawnedPID, pid > 1 { _ = kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: dir)
        }

        let result = try await PluginProcess.command(
            "/bin/zsh",
            ["-c", "/bin/sleep 15 >/dev/null 2>&1 & echo $! > '\(marker.path)'; exit 0"],
            seconds: 10
        )
        #expect(result.exitCode == 0)

        let pid = try descendantPID(marker)
        spawnedPID = pid
        #expect(await waitUntilGone(pid))
    }

    @Test func pluginProcessCommandCancelReapsTermTrapGrandchild() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "asky-proc-trap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ready = dir.appending(path: "ready")
        let trapMarker = dir.appending(path: "trap.pid")
        defer {
            if let raw = try? String(contentsOf: trapMarker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let pid = pid_t(raw), pid > 1 {
                _ = kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: dir)
        }

        let script = """
            trap '/bin/sleep 15 >/dev/null 2>&1 & echo $! > "\(trapMarker.path)"; exit 0' TERM
            echo ok > "\(ready.path)"
            /bin/sleep 15
            """
        let task = Task {
            try await PluginProcess.command("/bin/zsh", ["-c", script], seconds: 30)
        }
        for _ in 0..<80 {
            if FileManager.default.fileExists(atPath: ready.path) { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(FileManager.default.fileExists(atPath: ready.path))

        task.cancel()
        _ = await task.result

        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: trapMarker.path) { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let pid = try descendantPID(trapMarker)
        #expect(await waitUntilGone(pid))
    }

    @Test func pluginWorkerCapsStderrAtOneMiBWithoutDeadlocking() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "asky-worker-stderr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = dir.appending(path: "spam.py")
        let body = """
        #!/usr/bin/env python3
        import json, sys
        _ = sys.stdin.readline()
        chunk = "E" * 65536
        for _ in range(64):
            sys.stderr.write(chunk)
        sys.stderr.flush()
        sys.stdout.write(json.dumps({"type": "result", "value": {"ok": True}}) + "\\n")
        sys.stdout.flush()
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let result = try await PluginWorker.run(
            executable: script.path,
            arguments: [],
            directory: dir,
            payload: ["ping": true],
            saveState: { _ in }
        )
        #expect(result["ok"] == true)

        let logURL = dir.appending(path: "execution.log")
        let logData = try Data(contentsOf: logURL)
        #expect(logData.count >= 1024 * 1024)
        #expect(logData.count <= Int(1.1 * 1024 * 1024))
        let tail = String(decoding: logData.suffix(128), as: UTF8.self)
        #expect(tail.contains("[stderr truncated at 1 MiB]"))
    }

}
