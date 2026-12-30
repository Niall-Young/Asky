import Foundation
import Testing
import os
@testable import Adapters
import Contracts
import DirectActions
import LocalStore
@testable import ToolService

@Suite(.serialized)
struct BatchDDesktopOperationsTests {
    @MainActor private final class Launcher: LauncherOperationHost {
        var version = "1"
        var generationID = "page1"
        var performed = [String]()
        func catalog(_ kind: CommandKind) async throws -> [DesktopCommand] {
            let id = kind == .builtin ? "quit-asky" : "fake"
            return [DesktopCommand(kind: kind, id: id, title: id, link: URL(string: "asky://command/" + id)!,
                                   revision: Data(version.utf8))]
        }
        func generation(_ command: DesktopCommand, session: String) -> String? { generationID }
        func perform(_ command: DesktopCommand, action: String, arguments: JSONValue, session: String,
                     generation: String?, item: String?) async throws -> CommandResponse {
            performed.append(action)
            if command.id == "quit-asky" { return .init(.pending, result: ["scheduled": true]) }
            return .init(.completed, page: CommandPage(generation: generationID, items: [("one", "One")], fields: [["id": "x"]]))
        }
        func editScript(_ script: ScriptCommand) -> Bool { true }
        func plainText(_ markdown: String) -> String { markdown.replacingOccurrences(of: "# ", with: "") }
        func attachRecord(text: String, clip: ClipboardItem?, file: (name: String, data: Data)?, session: String) async throws -> Bool { session == "one" }
    }

    private final class Fixture: Sendable {
        let store: LocalStore
        let root: URL
        let service: ToolService
        let approvals = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let denied = OSAllocatedUnfairLock(initialState: Set<AskyFeature>())
        let permission = OSAllocatedUnfairLock(initialState: true)
        let person = OSAllocatedUnfairLock(initialState: JSONValue.object(["givenName": "Sam", "phones": ["123456"], "emails": ["a@example.org"]]))
        let launcher: Launcher
        let link = Quicklink(name: "Example", template: "https://example.org/?q={query}")

        @MainActor init(lifetime: Duration = .seconds(300), changeScript: Bool = false, reject: Bool = false) async throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = try LocalStore(inMemoryWithRoot: root)
            #expect(Keychain(root: root).isIsolated)
            launcher = Launcher()
            service = ToolService(store: store, policy: { [denied] in
                PolicySnapshot(enabledSources: Set(DataSourceID.allCases), approvalMode: .fullAccess,
                               disabledFeatures: denied.withLock { $0 })
            }, presenter: { [approvals, store] request in
                approvals.withLock { $0.append(request) }
                if changeScript, var script = try? ScriptCommandStore(store).all().first {
                    script.script = "replacement"
                    try? ScriptCommandStore(store).upsert(script)
                }
                return reject ? .rejected : .approvedForSession
            }, authorize: { source, _ in
                if source == .contacts || source == .calendar { #expect(!SystemPermissions.allowPrompts) }
            })
            let process = DesktopProcess(name: "Fake", bundleID: "test", pid: 42, launchTime: .distantPast,
                                         path: "/fake", hidden: false, active: true)
            let bridge = DesktopTargets(files: { [root] in
                DesktopFileSettings(scopes: [root], excluded: [], respectGitignore: false, allowProtected: true, index: nil)
            }, runtime: DesktopRuntime(trusted: { true }, running: { [process] }), lifetime: lifetime)
            var ops = DesktopOperations(settings: {
                var s = BrowserSearchSettings()
                s.enabled = Set(SearchBrowser.allCases)
                s.tabsEnabled = s.enabled
                s.bookmarkEnabled = [.dia, .safari]
                s.historyEnabled = [.ego]
                return s
            }, host: { [launcher] in launcher })
            ops.browser.load = { browser, action, _, _ in
                [BrowserHit(source: browser, action: action, title: "Search",
                            url: URL(string: "https://example.org/path?token=secret#secret")!,
                            visited: Date(timeIntervalSince1970: 100), tab: action == "tabs" ? BrowserTabTarget("1:2") : nil)]
            }
            ops.browser.activate = { [events] _, _ in events.withLock { $0.append("activate") } }
            ops.browser.open = { [events] _, url in events.withLock { $0.append(url.absoluteString) }; return true }
            ops.handoff = { [events] command, _, _ in events.withLock { $0.append(command) } }
            ops.people.authorized = { [permission] in permission.withLock { $0 } }
            ops.people.search = { _, _ in ["person"] }
            ops.people.snapshot = { [person] id in ContactSnapshot(id: id, fields: id.isEmpty ? [:] : person.withLock { $0 }, token: Data()) }
            ops.people.save = { [person] _, fields, deleting in
                person.withLock { current in
                    current = deleting ? [:] : .object((current.objectValue ?? [:]).merging(fields.objectValue ?? [:]) { _, new in new })
                }
                return "person"
            }
            ops.deliver = { [events] _, value, _, _ in events.withLock { $0.append(value) }; return true }
            ops.copy = { [events] value in events.withLock { $0.append(value) }; return true }
            ops.open = { [events] url in events.withLock { $0.append(url.absoluteString) }; return true }
            ops.clipboard = { "fake" }
            ops.event = { _, _ in ["title": "Meeting"] }
            ops.runScript = { [events] _, args in
                events.withLock { $0.append(args.text("argument")) }
                return AdapterOutput(output: ["exitCode": 0])
            }
            let config = AskyBuiltinToolsConfig(store: store, quicklinks: { [link] in [link] },
                desktopBridges: DesktopBridges(target: bridge, operations: ops),
                settingsSnapshot: { ["general": ["defaultTimeZone": "Asia/Shanghai", "useNumberGroupingSeparator": true]] })
            for adapter in config.adapters() { await service.register(adapter) }
            let browser = OperationTool(domain: .browser, config: config, host: ops)
            await service.register(LegacyBrowserOperation(original: ChromeListTabsTool(), browser: browser))
        }

        deinit {
            #expect(Keychain.systemOperationCount == 0)
            try? FileManager.default.removeItem(at: root)
        }

        func call(_ name: String, _ a: JSONValue, session: String = "one", text: String = "",
                  intent: UserIntent = .explicitRequest) async -> ExecutionResult {
            let context = MemoryWriteContext(request: .init(sessionID: session, text: text))
            return await MemoryWriteContext.$current.withValue(context) {
                await service.submit(.init(tool: name, arguments: a, origin: .agent(sessionID: session), intent: intent))
            }
        }

        func firstCommand(_ kind: String) async throws -> JSONValue {
            let result = await call("asky_commands", ["action": "list", "kind": .string(kind)])
            return try #require(result.output?["items"]?.arrayValue?.first?["commandRef"])
        }
    }

    @Test func exposureDiscoveryAndGates() async throws {
        let f = try await Fixture()
        let visible = await f.service.definitions(for: .agent(sessionID: "one")).map(\.name)
        #expect(!visible.contains("chrome_list_tabs"))
        for name in DesktopToolNames.operations {
            #expect(visible.contains(name))
            let discovery = await f.call("asky_search", ["query": .string(name), "scopes": ["capabilities"]])
            #expect(discovery.output?["results"]?.arrayValue?.first?["tool"] == .string(name))
            for caller in [CallerOrigin.launcher, .mcp(instanceID: "external")] {
                let result = await f.service.submit(.init(tool: name, arguments: ["action": "list"], origin: caller, intent: .explicitRequest))
                #expect(result.error?.code == .notExposed)
            }
        }
        f.denied.withLock { $0 = [.browserSearch, .contacts, .plugins] }
        let filtered = await f.service.definitions(for: .agent(sessionID: "one"))
        let commands = try #require(filtered.first { $0.name == "asky_commands" })
        let kinds = try #require(commands.inputSchema["properties"]?["kind"]?["enum"]?.arrayValue)
        #expect(!kinds.contains("plugin") && !kinds.contains("keyword"))
        for name in ["asky_browser", "asky_contacts"] {
            let discovery = await f.call("asky_search", ["query": .string(name), "scopes": ["capabilities"]])
            #expect(discovery.output?["results"]?.arrayValue?.isEmpty == true)
            #expect(await f.call(name, ["action": "search"]).output?["status"] == "featureDisabled")
        }
        #expect(f.approvals.withLock { $0.isEmpty })
    }

    @Test func browserPrivacyAndIdentity() async throws {
        let f = try await Fixture()
        let list = await f.call("asky_browser", ["action": "tabs"])
        #expect(list.output?["results"]?.arrayValue?.count == 2)
        #expect(!String(decoding: list.output!.canonicalData(), as: UTF8.self).contains("secret"))
        let ref = try #require(list.output?["results"]?.arrayValue?.first?["tabRef"])
        let legacy = await f.call("chrome_list_tabs", [:])
        #expect(legacy.output?.arrayValue?.first?["url"] == "https://example.org/path")
        let activate: JSONValue = ["action": "activate", "tabRef": ref]
        #expect(await f.call("asky_browser", activate, session: "two").error?.code == .conflict)
        #expect(await f.call("asky_browser", activate).status == .completed)
        for source in ["safari", "dia"] {
            #expect(await f.call("asky_browser", ["action": "tabs", "browser": .string(source)]).output?["status"] == "sourceDisabled")
            #expect(await f.call("asky_browser", ["action": "bookmarks", "browser": .string(source)]).status == .completed)
        }
        #expect(await f.call("asky_browser", ["action": "history", "browser": "ego"]).status == .completed)
        #expect(await f.call("asky_browser", ["action": "open", "url": "file:///tmp/demo"]).status != .completed)
        #expect(KeywordCommand.builtIn.count == 15)
        for engine in KeywordCommand.builtIn {
            let result = await f.call("asky_browser", ["action": "keyword", "engineID": .string(engine.keyword), "query": "coffee"])
            #expect(result.status == .completed)
        }
        let expired = try await Fixture(lifetime: .zero)
        let old = await expired.call("asky_browser", ["action": "tabs"])
        let tab = try #require(old.output?["results"]?.arrayValue?.first?["tabRef"])
        #expect(await expired.call("asky_browser", ["action": "activate", "tabRef": tab]).error?.code == .conflict)
    }

    @Test func contactReceiptsRevisionAndDraft() async throws {
        let f = try await Fixture()
        f.permission.withLock { $0 = false }
        let denied = await f.call("asky_contacts", ["action": "search"])
        #expect(denied.output == DesktopPermissionReceipt.denied(.contacts))
        f.permission.withLock { $0 = true }
        let results = await f.call("asky_contacts", ["action": "search", "query": "Sam"])
        let contact = try #require(results.output?["matches"]?.arrayValue?.first)
        let ref = try #require(contact["contactRef"])
        let rev = try #require(contact["revision"])
        #expect(await f.call("asky_contacts", ["action": "get", "contactRef": ref]).status == .completed)
        #expect(await f.call("asky_contacts", ["action": "copyField", "contactRef": ref, "field": "phones"]).status == .completed)
        for destination in ["phone", "email", "message"] {
            let receipt = await f.call("asky_contacts", ["action": "handoff", "contactRef": ref, "destination": .string(destination)])
            #expect(receipt.output?["draftOpened"] == true && receipt.output?["sent"] == false)
        }
        #expect(await f.call("asky_contacts", ["action": "delete", "contactRef": ref, "revision": "wrong"]).error?.code == .conflict)
        let changed = await f.call("asky_contacts", ["action": "update", "contactRef": ref, "revision": rev, "fields": ["nickname": "A"]])
        #expect(changed.output?["diff"]?["after"]?["nickname"] == "A")
        #expect(await f.call("asky_contacts", ["action": "get", "contactRef": ref]).error?.code == .conflict)
        let deleted = await f.call("asky_contacts", ["action": "delete", "contactRef": changed.output?["contactRef"] ?? .null,
                                                  "revision": changed.output?["revision"] ?? .null])
        #expect(deleted.status == .completed)
        let foreign: JSONValue = ["action": "create", "fields": ["givenName": "Test"],
                                  "revision": results.output?["createRevision"] ?? .null]
        #expect(await f.call("asky_contacts", foreign, session: "two").error?.code == .conflict)
        let created = await f.call("asky_contacts", ["action": "create", "fields": ["givenName": "Test"],
                                                      "revision": results.output?["createRevision"] ?? .null])
        #expect(created.status == .completed)
        #expect(f.approvals.withLock { $0.count == 6 && $0.allSatisfy(\.requiresFreshApproval) })
    }

    @Test func terminalExplicitCommandOnly() async throws {
        let f = try await Fixture()
        let dir = f.root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let found = await f.call("asky_files", ["action": "stat", "path": .string(dir.path)], text: dir.path)
        let ref = try #require(found.output?["fileRef"])
        let args: JSONValue = ["action": "handoff", "command": "demo", "directoryRef": ref]
        #expect(await f.call("asky_terminal", args, text: "demo", intent: .aiSuggested).status == .rejected)
        #expect(await f.call("asky_terminal", args, text: "demo2").error?.code == .invalidArguments)
        #expect(await f.call("asky_terminal", args, text: "other").status != .completed)
        #expect(await f.call("asky_terminal", args, session: "two", text: "demo").error?.code == .conflict)
        for _ in 0..<2 {
            let receipt = await f.call("asky_terminal", args, text: "demo")
            #expect(receipt.status == .pendingVerification)
            #expect(receipt.output?["submitted"] == true)
        }
        #expect(f.events.withLock { $0 } == ["demo", "demo"])
        #expect(f.approvals.withLock { $0.count == 2 && $0.allSatisfy(\.requiresFreshApproval) })
    }

    @Test func calculatorModesAndDST() async throws {
        let f = try await Fixture()
        let tool = "calculator_evaluate"
        #expect(await f.call(tool, ["expression": "2+3"]).output?["result"] == "5")
        #expect(await f.call(tool, ["mode": "math", "expression": "1000+1"]).output?["result"] == "1,001")
        #expect(await f.call(tool, ["mode": "unit", "expression": "1 km to m"]).output?["kind"] == "unit")
        let overlap = await f.call(tool, ["mode": "timeZone", "fromZone": "America/New_York", "instant": "2026-11-01 01:30:00"])
        #expect(overlap.output?["ambiguity"] == "overlap")
        #expect(overlap.output?["alternatives"]?.arrayValue?.count == 2)
        let gap = await f.call(tool, ["mode": "timeZone", "fromZone": "America/New_York", "instant": "2026-03-08 02:30:00"])
        #expect(gap.output?["ambiguity"] == "gap")
        let timestamp = await f.call(tool, ["mode": "timestamp", "instant": "1704067200000"])
        #expect(timestamp.output?["result"] == "2024-01-01 08:00:00")
        ToolService.saveCalculatorHistory(expression: "2+3", result: "5", in: f.store)
        let rows = await f.call(tool, ["mode": "history"])
        let ref = try #require(rows.output?["records"]?.arrayValue?.first?["recordRef"])
        #expect(await f.call(tool, ["mode": "math", "expression": "*2", "recordRef": ref]).output?["result"] == "10")
        #expect(await f.call("asky_records", ["kind": "calculation", "action": "rerun", "ref": ref]).output?["result"] == "5")
        #expect(await f.call("asky_records", ["kind": "calculation", "action": "delete", "ref": ref]).status == .completed)
        #expect(await f.call(tool, ["mode": "math", "recordRef": ref]).error?.code == .conflict)
        let external = await f.service.submit(.init(tool: tool, arguments: ["mode": "timestamp", "instant": "0"], origin: .launcher, intent: .explicitRequest))
        #expect(external.status != .completed)
    }

    @Test @MainActor func pluginPagesAndConfiguration() async throws {
        let f = try await Fixture()
        let ref = try await f.firstCommand("plugin")
        let result = await f.call("asky_commands", ["action": "run", "kind": "plugin", "commandRef": ref])
        let page = try #require(result.output?["pageRef"])
        let item = try #require(result.output?["items"]?.arrayValue?.first?["itemRef"])
        let select: JSONValue = ["action": "select", "kind": "plugin", "pageRef": page, "itemRef": item, "commandRef": ref]
        #expect(await f.call("asky_commands", select).status == .completed)
        #expect(await f.call("asky_commands", ["action": "submitForm", "kind": "plugin", "pageRef": page,
                                            "commandRef": ref, "args": ["x": "foo"]]).status == .completed)
        f.launcher.generationID = "page2"
        #expect(await f.call("asky_commands", select).error?.code == .conflict)
        f.launcher.version = "2"
        #expect(await f.call("asky_commands", ["action": "describe", "kind": "plugin", "commandRef": ref]).error?.code == .conflict)
        let builtin = try await f.firstCommand("builtin")
        let quit = await f.call("asky_commands", ["action": "run", "kind": "builtin", "commandRef": builtin])
        #expect(quit.status == .pendingVerification && quit.output?["result"]?["scheduled"] == true)
        let app = try await f.firstCommand("application")
        #expect(await f.call("asky_commands", ["action": "configure", "kind": "application", "commandRef": app,
                                            "fields": ["security": false]]).status != .completed)
        for action in ["configure", "pin", "resetRank", "disable"] {
            var fields: [String: JSONValue] = ["action": .string(action), "kind": "application", "commandRef": app]
            if action == "configure" { fields["fields"] = ["hidden": true] }
            #expect(await f.call("asky_commands", .object(fields)).status == .completed)
        }
        #expect(f.approvals.withLock { $0.count == 8 && $0.allSatisfy(\.requiresFreshApproval) })
    }

    @Test func recordsWhitelistRevisionAndDelivery() async throws {
        let f = try await Fixture()
        let tool = "asky_records"
        for kind in RecordKind.allCases {
            for action in OperationDomain.records.keys.keys where !kind.actions.contains(action) {
                let result = await f.call(tool, ["action": .string(action), "kind": .string(kind.rawValue)])
                #expect(result.error?.code == .invalidArguments)
            }
        }
        let note = try NotepadStore(f.store).createNote(content: "# Example")
        let row = await f.call(tool, ["action": "preview", "kind": "notepad", "id": .string(note.id)])
        let ref = try #require(row.output?["ref"])
        let draft = await f.call(tool, ["action": "attach", "kind": "notepad", "ref": ref])
        #expect(draft.output?["attached"] == true && draft.output?["sent"] == false)
        for format in ["plainText", "link", "markdown"] {
            #expect(await f.call(tool, ["action": "copy", "kind": "notepad", "ref": ref, "format": .string(format)]).status == .completed)
        }
        _ = try NotepadStore(f.store).updateNote(id: note.id, content: "changed")
        #expect(await f.call(tool, ["action": "copy", "kind": "notepad", "ref": ref]).error?.code == .conflict)
        let snippet = Snippet(name: "Hello", content: "Hi {argument:name}")
        SnippetStore(f.store).upsert(snippet)
        let unfilled = await f.call(tool, ["action": "render", "kind": "snippet", "id": .string(snippet.id)])
        let snippetRef = try #require(unfilled.output?["ref"])
        #expect(unfilled.output?["missing"] == ["name"])
        let rendered = await f.call(tool, ["action": "render", "kind": "snippet", "ref": snippetRef, "fields": ["name": "Sam"]])
        #expect(rendered.output?["preview"] == "Hi Sam")
        let running = await f.call("asky_apps", ["action": "running"])
        let target = try #require(running.output?["items"]?.arrayValue?.first?["instanceRef"])
        let posted = await f.call(tool, ["action": "paste", "kind": "snippet", "ref": snippetRef,
                                         "fields": ["name": "Sam"], "targetRef": target])
        #expect(posted.status == .pendingVerification)
        let resolved = await f.call(tool, ["action": "preview", "kind": "quicklink", "id": .string(f.link.id.uuidString),
                                           "fields": ["query": "hello"]])
        #expect(resolved.output?["preview"] == "https://example.org/?q=hello")
        let link = try #require(resolved.output?["ref"])
        #expect(await f.call(tool, ["action": "open", "kind": "quicklink", "ref": link, "fields": ["query": "hello"]]).status == .completed)
        #expect(await f.call(tool, ["action": "copy", "kind": "calendar", "id": "fake"]).status == .completed)
        let clip = ClipboardItem(kind: .text, text: "private", byteSize: 7, contentHash: "example")
        _ = try ClipboardStore(f.store).insert(clip)
        let result = await f.call(tool, ["action": "preview", "kind": "clipboard", "id": .string(clip.id)])
        let clipRef = try #require(result.output?["ref"])
        #expect(await f.call(tool, ["action": "paste", "kind": "clipboard", "ref": clipRef, "targetRef": target]).status == .pendingVerification)
        #expect(await f.call(tool, ["action": "delete", "kind": "clipboard", "ref": clipRef]).status == .completed)
        #expect(await f.call(tool, ["action": "clear", "kind": "clipboard"]).status == .completed)
        #expect(f.approvals.withLock { $0.count == 5 && $0.allSatisfy(\.requiresFreshApproval) })
    }

    @Test func clipboardFileAttachmentIsScopedToAnOrdinaryDocument() async throws {
        let f = try await Fixture()
        let file = f.root.appending(path: "sample.txt")
        try Data("sample".utf8).write(to: file)
        let clip = ClipboardItem(kind: .file, filePath: file.path, byteSize: 6, contentHash: "document")
        _ = try ClipboardStore(f.store).insert(clip)
        let row = await f.call("asky_records", ["action": "preview", "kind": "clipboard", "id": .string(clip.id)])
        let ref = try #require(row.output?["ref"])
        let attach: JSONValue = ["action": "attach", "kind": "clipboard", "ref": ref]
        #expect(await f.call("asky_records", attach).output?["attached"] == true)
        try FileManager.default.removeItem(at: file)
        #expect(await f.call("asky_records", attach).error?.code == .conflict)
    }

    @Test func scriptRerunsBindCurrentCodeAndOriginalArgument() async throws {
        for changed in [false, true] {
            let f = try await Fixture(changeScript: changed)
            var command = ScriptCommand(title: "Example", script: "old", argumentPlaceholder: "name")
            try ScriptCommandStore(f.store).upsert(command)
            let run = ScriptRunRecord(command: command, argument: "original", exitCode: 0, errorMessage: nil,
                                      durationMs: 1, startedAt: Date(), output: "result")
            try await f.store.scriptRunHistory.append(run)
            command.script = "latest"
            try ScriptCommandStore(f.store).upsert(command)
            let list = await f.call("asky_records", ["action": "preview", "kind": "scriptRun"])
            let ref = try #require(list.output?["items"]?.arrayValue?.first?["ref"])
            let rerun = await f.call("asky_records", ["action": "rerun", "kind": "scriptRun", "ref": ref])
            let approval = try #require(f.approvals.withLock { $0.first })
            #expect(approval.requiresFreshApproval && approval.details == "latest" && approval.note == "original")
            #expect(f.events.withLock { $0 } == (changed ? [] : ["original"]))
            if changed { #expect(rerun.error?.code == .conflict) }
            else { #expect(rerun.status == .completed) }
        }
    }

    @Test func deniedFreshApprovalLeavesHistoryUntouched() async throws {
        let f = try await Fixture(reject: true)
        let clip = ClipboardItem(kind: .text, text: "private", byteSize: 7, contentHash: "hash")
        _ = try ClipboardStore(f.store).insert(clip)
        let persisted = try #require(ClipboardStore(f.store).item(id: clip.id))
        let result = await f.call("asky_records", ["action": "clear", "kind": "clipboard"])
        #expect(result.status == .rejected)
        #expect(ClipboardStore(f.store).item(id: clip.id) == persisted)
    }
}
