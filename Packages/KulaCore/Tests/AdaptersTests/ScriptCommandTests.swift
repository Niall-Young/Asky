import Adapters
import Contracts
import Foundation
import LocalStore
import Testing
import ToolService

@Suite(.serialized) struct ScriptCommandTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var acceptance: Bool { ProcessInfo.processInfo.environment["ASKY_SCRIPT_ACCEPTANCE"] == "1" }

    @Test func importAndRun() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        let store = ScriptCommandStore(db)
        if acceptance {
            let path = ProcessInfo.processInfo.environment["PATH"]
            #expect(path == "/usr/bin:/bin:/usr/sbin:/sbin")
            let cli = ScriptCommand(title: "CLI", script: """
                set -e
                command -v aily-cli
                command -v orca
                aily-cli --help
                orca --version
                """)
            try store.upsert(cli)
            let run = try await ScriptCommandRunner.run(try #require(store.command(id: cli.id)))
            print("CLI initial PATH=\(path ?? "") exit=\(run.exitCode)\n\(run.text)")
            #expect(run.exitCode == 0)
            #expect(run.text.contains("aily-cli") && run.text.contains("/.local/bin/orca"))
            #expect(run.text.range(of: #"[0-9]+\.[0-9]+\.[0-9]+"#, options: .regularExpression) != nil)
        }
        let python = ScriptCommand(title: "Python", script: "import sys; print(sys.argv[1])", interpreter: .python,
                                   argumentPlaceholder: "Text")
        try store.upsert(python)
        let argument = #"hello $USER; echo INJECTED "quote""#
        let output = try await ScriptCommandRunner.run(try #require(store.command(id: python.id)), argument: argument)
        #expect(output.exitCode == 0 && output.stdout == argument + "\n" && output.stderr.isEmpty)
        let file = root.appending(path: "raycast.sh")
        try """
            #!/bin/sh
            # @raycast.title Echo Argument
            # @raycast.mode fullOutput
            # @raycast.argument1 {"type":"text","placeholder":"Message"}
            # @raycast.currentDirectoryPath ~
            printf 'Raycast: %s' "$1"
            # @raycast.title Ignored
            """.write(to: file, atomically: true, encoding: .utf8)
        let parsed = try ScriptCommand.importing(file)
        try store.upsert(parsed)
        let loaded = try #require(ScriptCommandStore(try LocalStore(root: root)).command(id: parsed.id))
        #expect(loaded.title == "Echo Argument" && loaded.argumentPlaceholder == "Message")
        #expect(loaded.outputMode == .previewPanel && loaded.workingDirectory == "~" && loaded.interpreter == .sh)
        let value = #"$(echo INJECTED); 'ok'"#
        let run = try await ScriptCommandRunner.run(loaded, argument: value)
        #expect(run.exitCode == 0 && run.stdout == "Raycast: " + value)
        print("Python exit=\(output.exitCode) stdout=\(output.stdout)Raycast \(loaded.title) \(loaded.outputMode.rawValue) \(loaded.argumentPlaceholder ?? "") \(loaded.effectiveInterpreter) cwd=\(loaded.workingDirectory ?? "") exit=\(run.exitCode) stdout=\(run.stdout)")
        try store.delete(id: loaded.id)
        #expect(try store.command(id: loaded.id) == nil)
    }

    @Test func retiredToolsAreAbsentForAgentLauncherAndMCP() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        #expect(Keychain(root: root).isIsolated)
        let instance = MCPInstance(id: "external", name: "external", enabled: true, readOnly: false, sources: [.launcher])
        let service = ToolService(store: db, policy: {
            PolicySnapshot(enabledSources: [.launcher], mcpInstances: [instance.id: instance], approvalMode: .fullAccess)
        }, presenter: { _ in Issue.record("Unexpected confirmation"); return .rejected })
        for adapter in AskyBuiltinToolsConfig(store: db).adapters() { await service.register(adapter) }
        let saved = ScriptCommand(title: "Archived", script: "exit 1")
        try ScriptCommandStore(db).upsert(saved)
        for caller in [CallerOrigin.agent(sessionID: "test"), .launcher, .mcp(instanceID: "external")] {
            let definitions = await service.definitions(for: caller)
            #expect(definitions.contains { $0.name == "asky_open" })
            for name in ["scripts_list", "scripts_create", "scripts_update", "scripts_run"] {
                #expect(!definitions.contains { $0.name == name })
                let result = await service.submit(ActionRequest(tool: name, arguments: ["id": .string(saved.id.uuidString)],
                                                                origin: caller, intent: .explicitRequest))
                #expect(result.error?.code == .unknownTool)
            }
        }
        #expect(try ScriptCommandStore(db).all() == [saved])
        #expect(try await db.scriptRunHistory.records().isEmpty)
        #expect(Keychain.systemOperationCount == 0)
    }

    @Test func drainsAndTimesOut() async throws {
        var item = ScriptCommand(title: "pipes", script: "head -c 100000 /dev/zero >&2; echo done; exit 7")
        let output = try await ScriptCommandRunner.run(item)
        #expect(output.stderr.utf8.count == 100000 && output.exitCode == 7 && output.stdout == "done\n")
        item.script = "sleep 10 & wait"
        await #expect(throws: ToolError.self) { _ = try await ScriptCommandRunner.run(item, timeout: 0.15) }
        item.isEnabled = false
        await #expect(throws: ToolError.self) { _ = try await ScriptCommandRunner.run(item) }
    }
}

extension ScriptCommandTests {
    @Test func recordedRunsPublishCompleteOutputAcrossModes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        var updates = try await db.scriptRunHistory.snapshots().makeAsyncIterator()
        #expect(await updates.next() == [])
        var expected: [ScriptRunRecord] = []
        for mode in ScriptCommand.OutputMode.allCases {
            let fail = mode == .previewPanel
            let source = fail ? "sleep 0.38; echo trace; echo timeout >&2; exit 2" : "sleep 0.015; echo done"
            let item = ScriptCommand(title: mode.rawValue, script: source, interpreter: .sh, outputMode: mode)
            let run = await ScriptCommandRunner.runRecorded(item, argument: nil, in: db)
            #expect(run.persistenceError == nil)
            #expect(run.record.exitCode == (fail ? 2 : 0))
            #expect(run.record.output == (fail ? "trace\ntimeout\n" : "done\n"))
            if fail { #expect(run.record.durationMs >= 380) }
            expected.insert(run.record, at: 0)
            #expect(await updates.next() == expected)
            #expect(try await ScriptRunHistoryStore(root: root).records() == expected)
        }
    }

    @Test func localHistoryBoundsAndErrors() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        let item = ScriptCommand(title: "Timeout", script: "sleep 3")
        let timeout = await ScriptCommandRunner.runRecorded(item, argument: nil, in: db, timeout: 0.1)
        #expect(!timeout.record.succeeded && timeout.record.errorMessage != nil)
        var invalid = item
        invalid.workingDirectory = root.appending(path: "absent").path
        let failed = await ScriptCommandRunner.runRecorded(invalid, argument: "", in: db)
        #expect(!failed.record.succeeded && failed.record.argument == nil)
        let saved = try await ScriptRunHistoryStore(root: root).records()
        #expect(saved == [failed.record, timeout.record])
        let history = db.scriptRunHistory
        let prefix = String(repeating: "a", count: 65535)
        let date = Date()
        for n in (0...200).reversed() {
            let record = ScriptRunRecord(command: item, argument: nil, exitCode: 0, errorMessage: nil, durationMs: n,
                                         startedAt: date.addingTimeInterval(Double(n)), output: n == 0 ? "" : "ok")
            try await history.append(record)
        }
        let large = ScriptRunRecord(command: item, argument: nil, exitCode: 0, errorMessage: nil, durationMs: 201,
                                    startedAt: date.addingTimeInterval(201), output: prefix + "字")
        try await history.append(large)
        let latest = try await ScriptRunHistoryStore(root: root).records()
        #expect(latest.count == 200 && latest.first?.output == prefix && latest.last?.durationMs == 2)
        try await history.delete(large.id)
        #expect(try await history.records().count == 199)
        try await history.clear()
        #expect(try await ScriptRunHistoryStore(root: root).records().isEmpty)
    }
}
