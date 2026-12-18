import Contracts
import Foundation

/// Official declarative packages. No downloaded code runs in the app process.
public enum SystemPlugin: String, CaseIterable, Sendable {
    case snippets
    case colorPicker = "color-picker"
    case chrome
    case windows = "window-management"
    case systemActions = "system-actions"

    public var id: String { "asky-" + rawValue }
    public var repository: String { "https://github.com/Niall-Young/asky-plugin-" + rawValue }

    public static func official(_ source: String) -> Self? {
        allCases.first { $0.repository == source }
    }

    public static func matching(id: String) -> Self? {
        allCases.first { $0.id == id }
    }

    static func checkSource(_ source: String, manifest: PluginManifest) throws {
        if source.hasPrefix("/") {
            if manifest.isBoundCatalog {
                guard matching(id: manifest.id) != nil else { throw invalid }
            }
            return
        }
        let expected = official(source)
        guard manifest.isBoundCatalog ? expected?.id == manifest.id : expected == nil else {
            throw invalid
        }
    }

    static var invalid: ToolError {
        ToolError(.invalidArguments, CoreLocalization.text("插件清单无效或 API 版本不兼容"))
    }

    func load(_ manifest: PluginManifest, in directory: URL) throws -> Rules {
        guard manifest.isBoundCatalog, manifest.id == id,
              manifest.apiVersion == 3 || (manifest.entry == "rules.json" && manifest.capabilities == nil &&
                  (manifest.minimumHostAPI ?? 4) <= 4), !manifest.name.isEmpty,
              !manifest.version.isEmpty, manifest.tools.isEmpty, manifest.commands == nil,
              manifest.configuration == nil, manifest.instructions == nil else { throw Self.invalid }
        let file = try PluginManifest.resource(manifest.entry, at: directory)
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 128 * 1024 else {
            throw Self.invalid
        }
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        switch self {
        case .chrome, .colorPicker:
            var rules = try decoder.decode(CommandRules.self, from: data)
            // Existing v3 packages only declare the sampler. History is provided by the host.
            if self == .colorPicker, rules.commands["colorHistory"] == nil {
                let keyword = rules.commands["colorPicker"]?.keyword.lowercased() == "coh" ? "colors" : "coh"
                rules.commands["colorHistory"] = CommandRule(keyword: keyword, aliases: ["color history", "颜色历史"])
            }
            let keywords = rules.commands.values.map { $0.keyword.lowercased() }
            guard Set(rules.commands.keys) == Set(commandIDs),
                  Set(keywords).count == keywords.count,
                  keywords.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }),
                  rules.commands.values.allSatisfy({ $0.aliases.allSatisfy { !$0.isEmpty } })
            else { throw Self.invalid }
            return .commands(rules)
        case .snippets:
            let rules = try decoder.decode(SnippetRules.self, from: data)
            guard rules.interface?.isValid != false,
                  manifest.apiVersion == 3 || rules.interface?.form != nil, (1...40).contains(rules.resultLimit),
                  Set(rules.formats.keys) == ["date", "time", "datetime"],
                  rules.formats.values.allSatisfy({ (1...80).contains($0.count) }) else { throw Self.invalid }
            return .snippets(rules)
        case .windows:
            let rules = try decoder.decode(WindowRules.self, from: data)
            guard Set(rules.actions.keys) == Set(WindowTilingCommandID.allCases.map(\.rawValue)),
                  Set(rules.menu).count == rules.menu.count else { throw Self.invalid }
            return .windows(rules)
        case .systemActions:
            let rules = try decoder.decode(ActionRules.self, from: data)
            guard !rules.actions.isEmpty, rules.actions.keys.allSatisfy({ SystemActionID(rawValue: $0) != nil })
            else { throw Self.invalid }
            return .systemActions(rules)
        }
    }

    /// Standalone commands keep their existing host IDs and shortcut bindings.
    public var commandIDs: [String] {
        switch self {
        case .colorPicker: ["colorPicker", "colorHistory"]
        case .chrome: ["bookmark", "tabs"]
        default: []
        }
    }

    private static let commandOwners = Dictionary(uniqueKeysWithValues: allCases.flatMap { plugin in
        plugin.commandIDs.map { ($0, plugin) }
    })

    public static func owner(of command: String) -> Self? { commandOwners[command] }

    public struct CommandRule: Decodable, Equatable, Sendable {
        public let keyword: String
        public let aliases: [String]
    }

    struct CommandRules: Decodable, Equatable, Sendable {
        var commands: [String: CommandRule]
    }

    public struct SnippetRules: Decodable, Equatable, Sendable {
        public let formats: [String: String]
        public let resultLimit: Int
        public let interface: SnippetInterface?
    }

    /// Static bindings retain v3's no-code guarantee. A catalog cannot add system operations.
    public struct SnippetInterface: Decodable, Equatable, Sendable {
        public let form: [PluginPage.Field]?
        public let metadata: [PluginPage.Metadata]?
        public let settingsFields: [PluginPage.Field]?
        public let searchFields: [String]?
        public let promptStyle: String?
        public let subtitle: String?
        public let gridColumns: Int?
        public let shortcuts: [String: String]?

        private var validBindings: Bool {
            let nodes = form ?? []
            let preferences = settingsFields ?? []
            guard PluginPage.validFields(nodes), PluginPage.validFields(preferences),
                  preferences.allSatisfy({ ["toggle","select","text"].contains($0.type) }),
                  (1...8).contains(gridColumns ?? 1), (metadata?.count ?? 0) <= 12,
                  metadata?.allSatisfy({ $0.source != nil }) != false,
                  shortcuts?.allSatisfy({ actions.contains($0.key) && PluginPage.validShortcut($0.value) }) != false
            else { return false }
            guard form != nil else { return true }
            let fields = nodes.flatMap(\.inputs)
            let keys = Set(preferences.filter { $0.type == "toggle" }.map(\.id))
            func valid(_ node: PluginPage.Field) -> Bool {
                if node.type == "columns", node.children?.allSatisfy({ $0.visibleWhen == nil }) != true { return false }
                if let condition = node.visibleWhen {
                    guard keys.contains(condition),
                          node.id.hasPrefix("extra.") || ["preview","description","divider"].contains(node.type) else { return false }
                }
                return node.children?.allSatisfy(valid) ?? true
            }
            guard nodes.allSatisfy(valid),
                  preferences.allSatisfy({ field in
                      guard let key = field.visibleWhen else { return true }
                      return preferences.contains { $0.id == key && $0.type == "toggle" && $0.visibleWhen == nil }
                  }),
                  metadata?.allSatisfy({ $0.visibleWhen.map(keys.contains) ?? true }) != false,
                  promptStyle == nil || ["choices", "select"].contains(promptStyle ?? ""),
                  fields.allSatisfy({ $0.type != "password" && $0.onChange == nil && $0.value == nil }) else { return false }
            let required = ["content": "editor", "name": "text", "keyword": "text", "enabled": "toggle"]
            return required.allSatisfy { key, type in fields.contains { $0.id == key && $0.type == type } }
                && fields.allSatisfy { required[$0.id] != nil || $0.id.hasPrefix("extra.") }
        }
        public struct Placeholder: Decodable, Equatable, Sendable {
            public let token, label: String
        }
        public enum Section: String, Decodable, Sendable { case enabled, commands, expansion, collection }
        public enum Field: String, Decodable, Sendable { case name, keyword, enabled }
        public let version: Int
        public let commands, actions: [String]
        public let editor: [Field]?
        public let settings: [Section]
        public let preview: Bool
        public let placeholders: [Placeholder]

        var isValid: Bool {
            version == 4 && validBindings && !commands.isEmpty && Set(commands).count == commands.count && Set(commands).isSubset(of: ["snippets","snippet-create","snippet-manage"])
                && Set(actions).count == actions.count && Set(actions).isSubset(of: ["copy","edit","create","delete"])
                && (form != nil || (editor?.count == 3 && Set(editor ?? []).count == 3))
                && Set(settings).count == settings.count && settings.contains(.enabled)
                && placeholders.count <= 100 && Set(placeholders.map(\.token)).count == placeholders.count
                && placeholders.allSatisfy { !$0.label.isEmpty && $0.token.hasPrefix("{") && $0.token.hasSuffix("}") }
        }
    }

    public struct WindowRules: Decodable, Equatable, Sendable {
        public let actions: [String: [String]]
        public let discovery: Set<String>
        public let menu: [WindowTilingCommandID]
    }

    public struct ActionRules: Decodable, Equatable, Sendable {
        public let actions: [String: [String]]
        public let discovery: Set<String>
    }

    enum Rules: Equatable, Sendable {
        case commands(CommandRules)
        case snippets(SnippetRules)
        case windows(WindowRules)
        case systemActions(ActionRules)
    }
}

public extension InstalledPlugin {
    var systemPlugin: SystemPlugin? {
        guard manifest.isBoundCatalog else { return nil }
        if isLocal {
            return SystemPlugin.matching(id: id)
        }
        guard let plugin = SystemPlugin.official(repository), plugin.id == id else { return nil }
        return plugin
    }
}

/// Rebuilt at startup and on plugin changes, never on a keystroke.
public struct SystemPluginState: Equatable, Sendable {
    public let uiPlugins: [InstalledPlugin]
    private var rules: [SystemPlugin: SystemPlugin.Rules] = [:]
    private var enabled: Set<SystemPlugin> = []

    init(_ records: [InstalledPlugin], root: URL) {
        uiPlugins = records.filter { $0.manifest.apiVersion == 4 && !$0.manifest.isBoundCatalog }
        for record in records {
            guard let plugin = record.systemPlugin,
                  let loaded = try? plugin.load(record.manifest, in: root.appending(path: record.id)) else { continue }
            rules[plugin] = loaded
            if record.enabled { enabled.insert(plugin) }
        }
    }

    public func installed(_ plugin: SystemPlugin) -> Bool { rules[plugin] != nil }
    public func active(_ plugin: SystemPlugin) -> Bool { enabled.contains(plugin) }
    /// Keep the saved source switches independent of the effective tool permissions.
    public func activeSources(in enabledSources: Set<DataSourceID>) -> Set<DataSourceID> {
        var sources = enabledSources
        if !active(.chrome) { sources.remove(.chrome) }
        if !active(.snippets) { sources.remove(.snippets) }
        if !active(.windows) { sources.remove(.windowManagement) }
        if !active(.systemActions) { sources.remove(.systemActions) }
        return sources
    }

    public func commandRule(_ id: String) -> SystemPlugin.CommandRule? {
        guard let owner = SystemPlugin.owner(of: id), case .commands(let value) = rules[owner] else { return nil }
        return value.commands[id]
    }

    public var snippets: SystemPlugin.SnippetRules? {
        if case .snippets(let value) = rules[.snippets] { return value }
        return nil
    }
    public var windows: SystemPlugin.WindowRules? {
        if case .windows(let value) = rules[.windows] { return value }
        return nil
    }
    public var actions: SystemPlugin.ActionRules? {
        if case .systemActions(let value) = rules[.systemActions] { return value }
        return nil
    }
    public var systemActions: [SystemAction] {
        guard let rules = actions else { return [] }
        let includesPostV1Catalog = SystemActionCatalog.v1BaselineIDs.isSubset(of: Set(rules.actions.keys))
        return SystemActionCatalog.all.compactMap { action in
            if let aliases = rules.actions[action.id.rawValue] {
                var item = action
                item.defaultSearchAliases = aliases
                return item
            }
            guard includesPostV1Catalog else { return nil }
            return action
        }
    }
}
