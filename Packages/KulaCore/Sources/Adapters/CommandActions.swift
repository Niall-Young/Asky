import Contracts
import DirectActions
import Foundation
import LocalStore
import Router
import ToolService

public enum CommandKind: String, CaseIterable, Sendable {
    case plugin, quickAction, shortcut, script, keyword, aiExtension, application, builtin

    var source: DataSourceID {
        switch self {
        case .plugin: .plugins
        case .shortcut: .shortcuts
        case .keyword: .chrome
        default: .launcher
        }
    }

    var feature: AskyFeature? {
        switch self {
        case .plugin: .plugins
        case .quickAction: .quickActions
        case .keyword: .browserSearch
        default: nil
        }
    }
}

public struct DesktopCommand: Sendable, Equatable {
    public let kind: CommandKind
    public let id: String
    public let title: String
    public let link: URL
    public let revision: String
    public let fields: [String]

    public init(kind: CommandKind, id: String, title: String, link: URL, revision: Data, fields: [String] = []) {
        self.kind = kind
        self.id = id
        self.title = title
        self.link = link
        self.revision = operationRevision(revision)
        self.fields = fields
    }
}

public struct CommandPage: Sendable {
    public var generation: String
    public var items: [(id: String, title: String)]
    public var fields: [JSONValue]
    public init(generation: String, items: [(String, String)], fields: [JSONValue]) {
        self.generation = generation
        self.items = items
        self.fields = fields
    }
}

public struct CommandResponse: Sendable {
    public let outcome: OpenRouteOutcome
    public let result: JSONValue
    public let page: CommandPage?
    public init(_ outcome: OpenRouteOutcome, result: JSONValue = .null, page: CommandPage? = nil) {
        self.outcome = outcome
        self.result = result
        self.page = page
    }
}

@MainActor public protocol LauncherOperationHost: AnyObject, Sendable {
    func catalog(_ kind: CommandKind) async throws -> [DesktopCommand]
    func generation(_ command: DesktopCommand, session: String) -> String?
    func perform(_ command: DesktopCommand, action: String, arguments: JSONValue,
                 session: String, generation: String?, item: String?) async throws -> CommandResponse
    func editScript(_ script: ScriptCommand) -> Bool
    func plainText(_ markdown: String) -> String
    func attachRecord(text: String, clip: ClipboardItem?, file: (name: String, data: Data)?, session: String) async throws -> Bool
}

extension OperationTool {
    private func commands(_ kind: CommandKind) async throws -> [DesktopCommand] {
        if let denial = ToolAccess.denial(for: kind.source, feature: kind.feature) { throw DesktopStop(denial) }
        switch kind {
        case .script:
            return try ScriptCommandStore(config.store).all().filter(\.isEnabled).compactMap { script in
                let id = script.id.uuidString
                guard let url = AskyCommandLink(.script, id).url else { return nil }
                return DesktopCommand(kind: kind, id: id, title: script.title, link: url,
                                      revision: Data(try snapshot(script).utf8), fields: script.requiresArgument ? ["argument"] : [])
            }
        case .keyword:
            return KeywordCommand.builtIn.filter { host.enabled($0.keyword) }.compactMap { engine in
                guard let url = AskyCommandLink(.command, engine.keyword).url else { return nil }
                return DesktopCommand(kind: kind, id: engine.keyword, title: engine.name, link: url,
                                      revision: Data(engine.urlTemplate.utf8), fields: ["query"])
            }
        default:
            guard let rows = try await host.host()?.catalog(kind) else { throw staleTarget() }
            return rows.filter { $0.kind == kind && (kind != .shortcut || !$0.id.hasPrefix("-")) }
        }
    }

    private func commandJSON(_ value: DesktopCommand) throws -> JSONValue {
        ["kind": .string(value.kind.rawValue), "title": .string(value.title), "id": .string(value.id),
         "commandRef": .string(try refs.issue(.operation(.command(value)))), "revision": .string(value.revision),
         "fields": .array(value.fields.map(JSONValue.string))]
    }

    private func currentCommand(_ a: JSONValue) async throws -> DesktopCommand {
        guard let kind = CommandKind(rawValue: a.text("kind")),
              case .command(let value) = try refs.operation(a.text("commandRef")), value.kind == kind,
              a["revision"] == nil || value.revision == a.text("revision"),
              try await commands(kind).contains(value) else { throw staleTarget() }
        return value
    }

    func commandRead(_ action: String, _ a: JSONValue) async throws -> AdapterOutput {
        if action == "list" {
            guard let kind = CommandKind(rawValue: a.text("kind")) else { throw invalidTarget("kind") }
            let query = a.text("query")
            let values = try await commands(kind).filter {
                query.isEmpty || $0.title.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
            }
            return desktopResult(action, "completed", ["items": .array(try values.prefix(a.pageLimit).map(commandJSON))])
        }
        guard ["prepare", "describe"].contains(action) else { throw invalidTarget("action") }
        let value = try await currentCommand(a)
        let args = a["args"]?.objectValue ?? [:]
        guard args.allSatisfy({ value.fields.contains($0.key) && $0.value.stringValue != nil }) else { throw invalidTarget("args") }
        return desktopResult(action, "completed", ["command": try commandJSON(value),
            "missing": .array(value.fields.filter { args[$0] == nil && ["script", "keyword"].contains(value.kind.rawValue) }.map(JSONValue.string))])
    }

    private func page(_ a: JSONValue, value: DesktopCommand, session: String) async throws -> (String?, String?, String?) {
        guard ["select", "submitForm"].contains(a.text("action")) else { return (nil, nil, nil) }
        guard value.kind == .plugin, case .page(value, let generation, nil, nil) = try refs.operation(a.text("pageRef")),
              await host.host()?.generation(value, session: session) == generation else { throw staleTarget() }
        if a.text("action") == "submitForm" { return (generation, nil, nil) }
        guard case .page(value, generation, let item?, let label?) = try refs.operation(a.text("itemRef")) else { throw staleTarget() }
        return (generation, item, label)
    }

    func commandPlan(_ action: String, _ a: JSONValue) async throws -> DesktopWrite {
        guard case .agent(let session) = ToolAccess.origin else { throw staleTarget() }
        let value = try await currentCommand(a)
        let (generation, item, label) = try await page(a, value: value, session: session)
        let args = a["fields"] ?? a["args"] ?? [:]
        let fields = args.objectValue ?? [:]
        if action == "configure" {
            guard fields.count == 1, let key = fields.keys.first, ["alias", "hotKey", "hidden"].contains(key) else { throw invalidTarget("fields") }
        } else if action == "run" {
            guard fields.allSatisfy({ value.fields.contains($0.key) && $0.value.stringValue != nil }) else { throw invalidTarget("args") }
        }
        let check: @Sendable () async throws -> Void = {
            guard try await currentCommand(a) == value, try await page(a, value: value, session: session).0 == generation else {
                throw staleTarget()
            }
        }
        if action == "run", value.kind == .script, let id = UUID(uuidString: value.id) {
            return try await scriptPlan(id: id, argument: args["argument"]?.stringValue, check: check)
        }
        if action == "copyLink", let denial = ToolAccess.denial(for: .clipboard) { throw DesktopStop(denial) }
        let details = String(decoding: args.canonicalData(), as: UTF8.self)
        return DesktopWrite(definition, .init(target: value.title, changes: [action, label ?? value.id], details: details)) {
            try await check()
            if action == "copyLink" {
                if let denial = ToolAccess.denial(for: .clipboard) { throw DesktopStop(denial) }
                return await copied(value.link.absoluteString, action: action)
            }
            if action == "run" && value.kind == .keyword {
                let request: JSONValue = ["action": "keyword", "engineID": .string(value.id), "query": .string(args.text("query"))]
                let tool = OperationTool(domain: .browser, config: config, host: host)
                return try await tool.browserPlan("keyword", request).execute(request)
            }
            if action == "run" && value.kind == .shortcut {
                let request: JSONValue = ["name": .string(value.id), "input": args["input"] ?? .null]
                return try await ShortcutsRunTool().execute(request)
            }
            guard let response = try await host.host()?.perform(value, action: action, arguments: args,
                session: session, generation: generation, item: item) else { throw staleTarget() }
            var result = AdapterOutput(route: response.outcome, url: nil)
            var out = result.output.objectValue ?? [:]
            if case .opened = response.outcome { out["opened"] = true }
            out["result"] = response.result
            if let next = response.page {
                out["pageRef"] = .string(try refs.issue(.operation(.page(value, next.generation, nil, nil))))
                out["fields"] = .array(next.fields)
                let items: [JSONValue] = try next.items.prefix(30).map { row in
                    let ref = try refs.issue(.operation(.page(value, next.generation, row.id, String(row.title.prefix(160)))))
                    return ["itemRef": .string(ref), "title": .string(String(row.title.prefix(160)))]
                }
                out["items"] = .array(items)
            }
            result.output = .object(out)
            return result
        }
    }
}
