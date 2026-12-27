import Contracts
import Darwin
import Foundation
import LocalStore
import Testing
@testable import ToolService

/// Each case owns a distinct group. Check the leader, intermediate shell and
/// TERM-resistant grandchild, including zombies still visible to kill(pid, 0).
struct ProcessStormTests {
    enum Runner: CaseIterable, Sendable { case plugin, script, skill, stdio }
    enum Stop: CaseIterable, Sendable { case timeout, cancel, crash }

    @Test func quitClosesAdmissionAndJoinsRunningCommands() async throws {
        let registry = CommandProcessRegistry()
        let control = PluginProcessControl(registry: registry)
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "trap '' TERM; sleep 30 & wait"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let identity = try #require(try control.launch(process))
        defer { control.cancel() }
        var descendants = [PluginProcessTree.Entry]()
        for _ in 0..<200 where descendants.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            descendants = PluginProcessTree.members(ofGroup: identity.pid, startedAfter: identity)
        }
        try #require(!descendants.isEmpty)
        await registry.shutdown()
        #expect(!process.isRunning)
        for child in descendants { #expect(kill(child.pid, 0) == -1) }
        let next = Process()
        next.executableURL = URL(filePath: "/usr/bin/true")
        #expect(throws: CancellationError.self) { try PluginProcessControl(registry: registry).launch(next) }
    }

    @Test func closedStreamsDoNotDisableTimeout() async throws {
        let start = ContinuousClock.now
        do {
            _ = try await PluginProcess.command("/bin/sh", ["-c", "exec 1>&- 2>&-; trap '' TERM; sleep 30"], seconds: 0.2)
            Issue.record("Closed pipes masked a hanging process")
        } catch let error as ToolError { #expect(error.code == .timeout) }
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test func workerCrashDoesNotWaitForInheritedPipes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let start = ContinuousClock.now
        let script = "read input; trap '' TERM; sleep 30 & echo $! > child; kill -KILL $$"
        do {
            _ = try await PluginWorker.run(executable: "/bin/sh", arguments: ["-c", script], directory: root,
                                           payload: [:], timeout: .seconds(8), saveState: { _ in })
            Issue.record("Crashed worker returned success")
        } catch let error as ToolError { #expect(error.code == .adapterFailure) }
        let raw = try String(contentsOf: root.appending(path: "child"), encoding: .utf8)
        let child = try #require(pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(child, 0) == -1 && errno == ESRCH)
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test func workerDeadlineInterruptsNestedExec() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = #"""
        read input
        echo '{"type":"rpc","id":"1","method":"exec","executable":"/bin/sleep","arguments":["30"]}'
        read output
        """#
        let start = ContinuousClock.now
        do {
            _ = try await PluginWorker.run(executable: "/bin/sh", arguments: ["-c", script], directory: root,
                                           payload: [:], timeout: .milliseconds(400), saveState: { _ in })
            Issue.record("Nested exec masked the worker deadline")
        } catch let error as ToolError { #expect(error.code == .timeout) }
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test(arguments: Runner.allCases, Stop.allCases)
    func inheritedDescriptors(_ runner: Runner, _ stop: Stop) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appending(path: "tree")
        let script = """
        trap '' TERM
        /bin/sh -c 'trap "" TERM; /bin/sleep 30 & echo "$$ $! $2" > "$1"; wait' sh "\(marker.path)" "$$" &
        if [ "\(stop)" = crash ]; then
            while [ ! -s "\(marker.path)" ]; do /bin/sleep 0.01; done
            kill -KILL $$
        fi
        wait
        """
        let timeout = stop == .timeout ? Double.random(in: 2.0...2.4) : 8.0
        let task = Task {
            switch runner {
            case .plugin:
                let result = try await PluginProcess.command("/bin/sh", ["-c", script], seconds: timeout)
                #expect(stop == .crash && result.exitCode != 0)
            case .script:
                let result = try await ScriptCommandRunner.run(
                    ScriptCommand(title: "Storm", script: "#!/bin/sh\n" + script), timeout: timeout)
                #expect(stop == .crash && result.exitCode != 0)
            case .skill:
                let dir = root.appending(path: "storm")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                try "Storm fixture".write(to: dir.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
                let service = ToolService(store: try LocalStore(inMemoryWithRoot: root),
                    policy: { PolicySnapshot(enabledSources: [.plugins, .terminal]) }, presenter: { _ in .rejected })
                await service.capabilities.update(.init(skillDirectories: [root.path]))
                let adapter = await service.capabilities.adapter(named: "skill_run", origin: .agent(sessionID: "storm"))
                _ = try await #require(adapter).execute(["name": "storm", "command": "sh",
                    "args": ["-c", .string(script)], "timeoutSeconds": .number(timeout)])
                Issue.record("A failing skill returned success")
            case .stdio:
                let config = ExternalMCPServerConfig(name: "mock", kind: .local, command: "/bin/sh", args: ["-c", script])
                let connection = try ExternalMCPConnection(.init(config: config), onExit: {})
                _ = try await withTimeout(.seconds(timeout)) { try await connection.discover() }
                Issue.record("An unresponsive MCP server initialized")
            }
        }
        defer { task.cancel() }
        var pids: [pid_t] = []
        let readyBy = ContinuousClock.now + .seconds(5)
        while pids.count < 3 && ContinuousClock.now < readyBy {
            try await Task.sleep(for: .milliseconds(10))
            pids = (try? String(contentsOf: marker, encoding: .utf8))?.split(whereSeparator: \.isWhitespace)
                .compactMap { pid_t($0) } ?? []
        }
        try #require(pids.count == 3 && Set(pids).count == 3 && pids.allSatisfy { $0 > 1 })
        let start = ContinuousClock.now
        if stop == .cancel {
            try await Task.sleep(for: .milliseconds(Int.random(in: 5...90)))
            task.cancel()
        }
        let result = await task.result
        if stop != .crash, case .success = result { Issue.record("Interrupted command returned success") }
        if stop == .timeout && runner != .stdio, case .failure(let error) = result {
            #expect((error as? ToolError)?.code == .timeout)
        }
        #expect(start.duration(to: .now) < .seconds(5))
        for _ in 0..<100 where pids.contains(where: { kill($0, 0) == 0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        for pid in pids {
            let gone = kill(pid, 0) == -1 && errno == ESRCH
            #expect(gone, "Surviving pid \(pid) in tree \(pids)")
        }
    }
}
