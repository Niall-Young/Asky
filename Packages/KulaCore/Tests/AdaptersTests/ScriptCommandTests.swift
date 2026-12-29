import Adapters
import Contracts
import Foundation
import LocalStore
import Testing
import ToolService
import os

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

    @Test func perCallApproval() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        let store = ScriptCommandStore(db)
        let seen = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let service = ToolService(store: db, policy: { PolicySnapshot(enabledSources: [.launcher], approvalMode: .fullAccess) },
            presenter: { request in
                seen.withLock {
                    $0.append(request)
                    return $0.count.isMultiple(of: 2) ? .approvedForSession : .rejected
                }
            })
        for adapter in AskyBuiltinToolsConfig(store: db).adapters() { await service.register(adapter) }
        let origin = CallerOrigin.agent(sessionID: "script-test")
        let marker = root.appending(path: "ran")
        let source = "touch '\(marker.path)'\necho confirmed"
        let args: JSONValue = ["title": "Hello", "script": .string(source)]
        func submit(_ tool: String, _ arguments: JSONValue, caller: CallerOrigin = .agent(sessionID: "script-test")) async -> ExecutionResult {
            await service.submit(ActionRequest(tool: tool, arguments: arguments, origin: caller, intent: .explicitRequest))
        }
        for caller in [CallerOrigin.launcher, .mcp(instanceID: "external")] {
            let definitions = await service.definitions(for: caller)
            #expect(!definitions.contains { ScriptTool(rawValue: $0.name) != nil })
            #expect(await submit("scripts_create", args, caller: caller).status == .rejected)
        }
        let rejected = await submit("scripts_create", args)
        #expect(rejected.status == .rejected && seen.withLock { $0.count } == 1)
        #expect(try store.all().isEmpty)
        let approved = await submit("scripts_create", args)
        #expect(approved.status == .completed)
        let saved = try #require(store.all().first)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let preview = try #require(seen.withLock { $0.first })
        #expect(preview.target == "Hello" && preview.changes.contains("/bin/zsh") && preview.details == source)
        let start = DispatchTime.now().uptimeNanoseconds
        let output = try await ScriptCommandRunner.run(saved)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        #expect(output.exitCode == 0 && output.stdout == "confirmed\n")
        #expect(FileManager.default.fileExists(atPath: marker.path))
        if acceptance { #expect(ms < 80) }
        let repeated = await submit("scripts_create", args)
        #expect(repeated.status == .rejected)
        let update: JSONValue = ["id": .string(saved.id.uuidString), "title": "Changed"]
        #expect(await submit("scripts_update", update).status == .completed)
        #expect(await submit("scripts_update", update).status == .rejected)
        #expect(try store.command(id: saved.id)?.title == "Changed")
        #expect(await submit("scripts_list", [:], caller: origin).status == .completed)
        #expect(seen.withLock { $0.count } == 5)
        print("fullAccess create=\(rejected.status),\(approved.status),\(repeated.status) callbacks=\(seen.withLock { $0.count }) run=\(ms) ms exit=\(output.exitCode) stdout=\(output.stdout)")
    }

    @Test func staleApprovalCannotReplaceANewerScript() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        let store = ScriptCommandStore(db)
        let item = ScriptCommand(title: "Test", script: "echo old")
        try store.upsert(item)
        let service = ToolService(store: db, policy: { PolicySnapshot(enabledSources: [.launcher]) },
            presenter: { _ in
                var changed = item
                changed.script = "echo newer"
                try? store.upsert(changed)
                return .approved
            })
        for adapter in AskyBuiltinToolsConfig(store: db).adapters() { await service.register(adapter) }
        let result = await service.submit(ActionRequest(tool: "scripts_update",
            arguments: ["id": .string(item.id.uuidString), "title": "New Title"],
            origin: .agent(sessionID: "script-test"), intent: .aiSuggested))
        #expect(result.error?.code == .conflict)
        let remaining = try #require(try store.command(id: item.id))
        #expect(remaining.title == item.title && remaining.script == "echo newer")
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
    @Test func runRequiresFreshConsentAndUsesSharedHistory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root)
        let item = ScriptCommand(title: "Echo", script: #"printf %s "$1""#, argumentPlaceholder: "Text")
        try ScriptCommandStore(db).upsert(item)
        let argument = "a b $(false)"
        let requests = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let service = ToolService(store: db, policy: { PolicySnapshot(enabledSources: [.launcher], approvalMode: .fullAccess) },
            presenter: { request in
                let count = requests.withLock { $0.append(request); return $0.count }
                if count == 3 {
                    var updated = item
                    updated.script = "echo changed"
                    try? ScriptCommandStore(db).upsert(updated)
                }
                return count == 2 ? .rejected : .approvedForSession
            })
        for adapter in AskyBuiltinToolsConfig(store: db).adapters() { await service.register(adapter) }
        func submit() async -> ExecutionResult {
            await service.submit(ActionRequest(tool: "scripts_run",
                arguments: ["id": .string(item.id.uuidString), "argument": .string(argument)],
                origin: .agent(sessionID: "local"), intent: .explicitRequest))
        }
        #expect(await submit().status == .completed)
        #expect(await submit().status == .rejected)
        #expect(await submit().error?.code == .conflict)
        let prompts = requests.withLock { $0 }
        #expect(prompts.count == 3 && prompts.first?.details == item.script && prompts.first?.note == argument)
        let rows = try await db.scriptRunHistory.records()
        #expect(rows.count == 1 && rows.first?.output == argument && rows.first?.argument == argument)
    }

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
