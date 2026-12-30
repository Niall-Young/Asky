import AppKit
import Contracts
import DirectActions
import Foundation
import LocalStore
import ToolService

enum OperationRef: Sendable {
    case browser(BrowserHit)
    case record(String, String, String)
    case contact(ContactSnapshot)
    case command(DesktopCommand)
    case page(DesktopCommand, String, String?, String?)
}

extension DesktopTargets {
    func operation(_ ref: String) throws -> OperationRef {
        guard case .operation(let value) = try target(ref) else { throw staleTarget() }
        return value
    }
}

public struct DesktopOperations: DesktopOperationsBridge {
    let settings: @Sendable () -> BrowserSearchSettings
    let grant: @Sendable () -> Data?
    let terminal: @Sendable () -> LauncherTerminalApplication
    let enabled: @Sendable (String) -> Bool
    let clipRetention: @Sendable () -> ClipboardRetention
    let retention: @Sendable () -> CalculatorHistoryRetention
    let host: @MainActor @Sendable () -> (any LauncherOperationHost)?
    var runScript: @Sendable (ScriptCommandTool, JSONValue) async throws -> AdapterOutput = { try await $0.execute($1) }
    var event: @Sendable (String, Date?) async throws -> JSONValue = { id, occurrence in
        try await desktopIO {
            let bridge = EventKitBridge()
            guard bridge.calendarAuthorized else { throw permissionStop(.calendar) }
            return try bridge.eventJSON(bridge.event(id: id, occurrence: occurrence))
        }
    }
    var deliver: @MainActor @Sendable (ClipboardItem?, String, String, DesktopProcess?) async throws -> Bool = { item, text, format, process in
        let target = try process.map { ClipboardPasteTarget(application: try $0.live(), focusState: .unknown) }
        let copied: Bool
        if let item {
            copied = format == "plainText" ? ClipboardAccess.copyPlainText(item) : ClipboardAccess.copy(item)
        } else { copied = ClipboardAccess.copyText(text) }
        guard copied, let target else { return copied }
        return await target.paste(expectedChangeCount: NSPasteboard.general.changeCount) == .posted
    }
    var browser = BrowserRuntime()
    var people = ContactRuntime()
    var handoff: @Sendable (String, URL, LauncherTerminalApplication) async throws -> Void = {
        try await ToolService.openLauncherTerminal(command: $0, workingDirectory: $1, application: $2)
    }
    var copy: @MainActor @Sendable (String) -> Bool = {
        ClipboardAccess.copyText($0) && ClipboardAccess.currentPlainText() == $0
    }
    var open: @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var clipboard: @MainActor @Sendable () -> String = { ClipboardAccess.currentPlainText() }

    public init(settings: @escaping @Sendable () -> BrowserSearchSettings = { .init() },
                grant: @escaping @Sendable () -> Data? = { nil },
                terminal: @escaping @Sendable () -> LauncherTerminalApplication = { .system },
                enabled: @escaping @Sendable (String) -> Bool = { _ in true },
                clipRetention: @escaping @Sendable () -> ClipboardRetention = { .threeDays },
                retention: @escaping @Sendable () -> CalculatorHistoryRetention = { .unlimited },
                host: @escaping @MainActor @Sendable () -> (any LauncherOperationHost)? = { nil }) {
        self.settings = settings
        self.grant = grant
        self.terminal = terminal
        self.enabled = enabled
        self.clipRetention = clipRetention
        self.retention = retention
        self.host = host
    }
}

enum OperationDomain: String, CaseIterable {
    case browser, records, commands, terminal, contacts

    var source: DataSourceID {
        switch self {
        case .browser: .chrome
        case .contacts: .contacts
        case .terminal: .terminal
        default: .launcher
        }
    }

    var summary: String {
        switch self {
        case .browser: CoreLocalization.text("查找浏览器标签、书签和历史或打开网页")
        case .records: CoreLocalization.text("预览、复制和管理启动器记录")
        case .commands: CoreLocalization.text("查询、执行和配置启动器命令")
        case .terminal: CoreLocalization.text("将命令交给终端")
        case .contacts: CoreLocalization.text("查找和编辑联系人或打开联系草稿")
        }
    }

    var keys: [String: Set<String>] {
        switch self {
        case .browser:
            let search: Set<String> = ["browser", "query", "limit"]
            return ["tabs": search, "bookmarks": search, "history": search.union(["since"]),
                    "activate": ["resultRef", "tabRef"], "open": ["browser", "url", "resultRef"],
                    "keyword": ["browser", "query", "engineID"]]
        case .terminal: return ["handoff": ["command", "directoryRef", "preferredTerminal"]]
        case .records:
            let base: Set<String> = ["kind", "ref"]
            return ["preview": base.union(["id", "fields", "limit", "query"]), "copy": base.union(["format", "fields", "id", "occurrence"]),
                    "reveal": base.union(["fields"]), "paste": base.union(["targetRef", "fields"]),
                    "attach": base, "delete": base, "clear": ["kind"], "render": base.union(["fields", "id"]),
                    "open": base.union(["fields", "id", "occurrence"]), "edit": base, "rerun": base]
        case .commands:
            let base: Set<String> = ["kind", "commandRef", "revision"]
            return ["list": ["kind", "query", "limit"], "describe": base, "prepare": base.union(["args"]),
                    "run": base.union(["args"]), "select": base.union(["pageRef", "itemRef", "args"]),
                    "submitForm": base.union(["pageRef", "args"]), "copyLink": base, "pin": base,
                    "resetRank": base, "configure": base.union(["fields"]), "disable": base]
        case .contacts:
            return ["search": ["query", "limit"], "get": ["contactRef"], "create": ["fields", "revision"],
                    "update": ["contactRef", "fields", "revision"], "delete": ["contactRef", "revision"],
                    "copyField": ["contactRef", "field", "index"], "handoff": ["contactRef", "destination", "index"]]
        }
    }
}

struct OperationTool: DesktopWritePlanning {
    let domain: OperationDomain
    let config: AskyBuiltinToolsConfig
    let host: DesktopOperations
    var refs: DesktopTargets { config.windowBridge }
    var name: String { "asky_" + domain.rawValue }

    var entry: DesktopCapabilityEntry? {
        let feature = AskyFeature.allCases.first { $0.source == domain.source }
        guard ToolAccess.denial(for: domain.source, feature: feature) == nil else { return nil }
        var actions = domain.keys.keys.sorted()
        if domain == .browser {
            actions = actions.filter { !browserSources($0).isEmpty }
        }
        if domain == .terminal && !host.enabled("terminal-entry") { return nil }
        if domain == .records {
            actions = actions.filter { action in RecordKind.allCases.contains { $0.allowed && $0.actions.contains(action) } }
        }
        guard !actions.isEmpty else { return nil }
        return .init(domain: domain.rawValue, tool: name, summary: domain.summary, actions: actions,
                     permissions: domain == .contacts ? [.contacts] : [], interactive: true, batch: "D")
    }

    var definition: ToolDefinition {
        var schema: [String: JSONValue] = ["action": choices(domain.keys.keys.sorted())]
        for key in domain.keys.values.flatMap({ $0 }) {
            switch key {
            case "limit", "index": schema[key] = Args.intProp
            case "fields", "args": schema[key] = ["type": "object"]
            case "kind": schema[key] = choices(domain == .records ? RecordKind.allCases.map(\.rawValue) : CommandKind.allCases.map(\.rawValue))
            case "ref": schema[key] = ["type": "string", "description": "preview/render → ref, calculator_evaluate.history → recordRef"]
            case "id": schema[key] = ["type": "string", "description": "preview/render: existing record ID. calendar: calendar_search_events.id + occurrence"]
            case "targetRef": schema[key] = ["type": "string", "description": "asky_apps.running → instanceRef"]
            case "directoryRef": schema[key] = ["type": "string", "description": "asky_files → folder fileRef"]
            case "revision" where domain == .contacts:
                schema[key] = ["type": "string", "description": "create: search.createRevision. update/delete: get.revision"]
            case "destination": schema[key] = choices(["email", "message", "phone"])
            case "browser": schema[key] = choices(SearchBrowser.allCases.map(\.rawValue))
            case "engineID": schema[key] = choices(KeywordCommand.builtIn.map(\.keyword))
            default: schema[key] = Args.stringProp
            }
        }
        if domain == .contacts {
            schema["fields"] = ["type": "object", "properties": [
                "givenName": Args.stringProp, "familyName": Args.stringProp, "nickname": Args.stringProp, "organization": Args.stringProp,
                "phones": ["type": "array", "items": Args.stringProp], "emails": ["type": "array", "items": Args.stringProp]
            ], "additionalProperties": false]
        }
        if domain == .commands {
            schema["fields"] = ["type": "object", "description": "configure: alias (string), hidden (boolean), hotKey {key: a-z, modifiers: [cmd,ctrl,alt,shift]}"]
        }
        let required = domain == .terminal ? ["action", "command", "directoryRef"] :
            [.records, .commands].contains(domain) ? ["action", "kind"] : ["action"]
        return ToolDefinition(name: name, summary: domain.summary, inputSchema: Args.schema(schema, required: required),
                              source: domain.source, effect: .write, writeKind: .modify,
                              confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: false)
    }

    func definition(for origin: CallerOrigin) -> ToolDefinition {
        var def = definition
        guard case .agent = origin else { def.agentExposable = false; return def }
        guard let entry, var schema = def.inputSchema.objectValue,
              var properties = schema["properties"]?.objectValue else {
            def.agentExposable = false
            return def
        }
        properties["action"] = choices(entry.actions)
        if domain == .commands {
            properties["kind"] = choices(CommandKind.allCases.filter {
                ToolAccess.denial(for: $0.source, feature: $0.feature) == nil
            }.map(\.rawValue))
        } else if domain == .records {
            properties["kind"] = choices(RecordKind.allCases.filter(\.allowed).map(\.rawValue))
        } else if domain == .browser {
            properties["browser"] = choices(host.settings().enabled.map(\.rawValue).sorted())
            let engines = KeywordCommand.builtIn.filter { host.enabled($0.keyword) }.map(\.keyword)
            if engines.isEmpty { properties["engineID"] = nil }
            else { properties["engineID"] = choices(engines) }
        }
        schema["properties"] = .object(properties)
        def.inputSchema = .object(schema)
        return def
    }

    func resolvedDefinition(_ a: JSONValue, origin: CallerOrigin) -> ToolDefinition {
        var def = definition
        if domain == .records, let kind = RecordKind(rawValue: a.text("kind")) { def.source = kind.source }
        if domain == .commands, let kind = CommandKind(rawValue: a.text("kind")) { def.source = kind.source }
        let action = a.text("action")
        if ["tabs", "bookmarks", "history", "preview", "render", "list", "describe", "prepare", "search", "get"].contains(action) {
            def.effect = .read
            def.writeKind = nil
            def.confirmation = .never
        } else if ["delete", "clear"].contains(action) { def.writeKind = .delete }
        else if action == "create" { def.writeKind = .create }
        else if ["paste", "handoff", "run", "rerun"].contains(action) { def.writeKind = .handoff }
        return def
    }

    func requiresFreshApproval(_ a: JSONValue) async throws -> Bool {
        ["delete", "clear", "paste", "attach", "rerun", "run", "select", "submitForm", "configure",
         "pin", "resetRank", "disable", "handoff", "create", "update"].contains(a.text("action"))
    }

    func validate(_ a: JSONValue) throws -> String {
        guard ToolAccess.inChat, case .agent(let session) = ToolAccess.origin, !session.isEmpty else { throw staleTarget() }
        let action = a.text("action")
        guard let allowed = domain.keys[action] else { throw invalidTarget("action") }
        for (key, value) in a.objectValue ?? [:] where key != "action" {
            guard allowed.contains(key) else { throw invalidTarget(key) }
            switch key {
            case "limit", "index":
                guard let n = value.numberValue, n.rounded() == n, n >= (key == "index" ? 0 : 1), n <= 30 else { throw invalidTarget(key) }
            case "fields", "args":
                guard value.objectValue != nil else { throw invalidTarget(key) }
            default:
                guard let s = value.stringValue, !s.isEmpty, !s.contains("\0") else { throw invalidTarget(key) }
            }
        }
        if let denial = ToolAccess.denial(for: domain.source, feature: AskyFeature.allCases.first { $0.source == domain.source }) {
            throw DesktopStop(denial)
        }
        return action
    }

    func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try validate(a)
        switch domain {
        case .browser: return try await browserRead(action, a)
        case .contacts: return try await contactRead(action, a)
        case .records: return try await recordRead(action, a)
        case .commands: return try await commandRead(action, a)
        case .terminal: throw invalidTarget("action")
        }
    }

    func plan(_ a: JSONValue) async throws -> DesktopWrite {
        let action = try validate(a)
        switch domain {
        case .browser: return try await browserPlan(action, a)
        case .contacts: return try await contactPlan(action, a)
        case .records: return try await recordPlan(action, a)
        case .commands: return try await commandPlan(action, a)
        case .terminal: return try await terminalPlan(a)
        }
    }

    private func explicitlyProvided(_ command: String, in text: String) -> Bool {
        // Do not infer a command from part of another word, path or option.
        let delimiters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`'\"“”‘’：，。"))
        return text.ranges(of: command).contains { range in
            let before = text[..<range.lowerBound].unicodeScalars.last
            let after = text[range.upperBound...].unicodeScalars.first
            return before.map(delimiters.contains) != false && after.map(delimiters.contains) != false
        }
    }

    func terminalPlan(_ a: JSONValue) async throws -> DesktopWrite {
        let command = try Args.requiredString(a, "command")
        let directory = try Args.requiredString(a, "directoryRef")
        let terminal = host.terminal()
        guard host.enabled("terminal-entry"), command == a.text("command"),
              let text = MemoryWriteContext.current?.userText,
              explicitlyProvided(command, in: text),
              command.rangeOfCharacter(from: .controlCharacters) == nil,
              a["preferredTerminal"] == nil || [terminal.name, terminal.rawValue].contains(a.text("preferredTerminal"))
        else { throw invalidTarget("command") }
        let folder = try await directoryURL(directory)
        return DesktopWrite(definition, .init(target: terminal.name, changes: [folder.path],
                                              title: domain.summary, details: command), fresh: true) {
            guard host.enabled("terminal-entry"), terminal == host.terminal(),
                  try await directoryURL(directory) == folder else { throw staleTarget() }
            do { try await host.handoff(command, folder, terminal) }
            catch where (error as NSError).code == -1743 { throw permissionStop(.automation) }
            return desktopResult("handoff", "pending", ["submitted": true, "verification": "pendingVerification",
                                                        "terminal": .string(terminal.rawValue)])
        }
    }

    func directoryURL(_ ref: String) async throws -> URL {
        try refs.check(.files)
        guard case .file(let file) = try refs.target(ref), file.folder else { throw staleTarget() }
        return try await refs.validate(file).url
    }

    func copied(_ value: String, action: String) async -> AdapterOutput {
        let ok = await host.copy(value)
        return desktopResult(action, ok ? "completed" : "failed", ["copied": .bool(ok)])
    }
}

extension JSONValue {
    func text(_ key: String) -> String { self[key]?.stringValue ?? "" }
    var pageLimit: Int { Args.int(self["limit"], default: 10, max: 30) }
}

func permissionStop(_ permission: DesktopPermission) -> DesktopStop {
    DesktopStop(.missingPermission(permission), output: DesktopPermissionReceipt.denied(permission))
}
