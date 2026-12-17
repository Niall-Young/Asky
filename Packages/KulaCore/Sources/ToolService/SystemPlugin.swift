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
            if manifest.apiVersion == 3 {
                guard matching(id: manifest.id) != nil else { throw invalid }
            }
            return
        }
        let expected = official(source)
        guard manifest.apiVersion == 3 ? expected?.id == manifest.id : expected == nil else {
            throw invalid
        }
    }

    static var invalid: ToolError {
        ToolError(.invalidArguments, CoreLocalization.text("插件清单无效或 API 版本不兼容"))
    }

    func load(_ manifest: PluginManifest, in directory: URL) throws -> Rules {
        guard manifest.apiVersion == 3, manifest.id == id, !manifest.name.isEmpty,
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
            let rules = try decoder.decode(CommandRules.self, from: data)
            let keywords = rules.commands.values.map { $0.keyword.lowercased() }
            guard Set(rules.commands.keys) == Set(commandIDs),
                  Set(keywords).count == keywords.count,
                  keywords.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }),
                  rules.commands.values.allSatisfy({ $0.aliases.allSatisfy { !$0.isEmpty } })
            else { throw Self.invalid }
            return .commands(rules)
        case .snippets:
            let rules = try decoder.decode(SnippetRules.self, from: data)
            guard rules.interface?.isValid != false, (1...40).contains(rules.resultLimit),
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
        case .colorPicker: ["colorPicker"]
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
        let commands: [String: CommandRule]
    }

    public struct SnippetRules: Decodable, Equatable, Sendable {
        public let formats: [String: String]
        public let resultLimit: Int
        public let interface: SnippetInterface?
    }

    /// Static bindings retain v3's no-code guarantee. A catalog cannot add system operations.
    public struct SnippetInterface: Decodable, Equatable, Sendable {
        public struct Placeholder: Decodable, Equatable, Sendable {
            public let token, label: String
        }
        public enum Section: String, Decodable, Sendable { case enabled, commands, expansion, collection }
        public enum Field: String, Decodable, Sendable { case name, keyword, enabled }
        public let version: Int
        public let commands, actions: [String]
        public let editor: [Field]
        public let settings: [Section]
        public let preview: Bool
        public let placeholders: [Placeholder]

        var isValid: Bool {
            version == 4 && commands.count == 3 && Set(commands) == ["snippets","snippet-create","snippet-manage"]
                && actions.count == 4 && Set(actions) == ["copy","edit","create","delete"]
                && editor.count == 3 && Set(editor).count == 3
                && settings.count == 4 && Set(settings).count == 4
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
        guard manifest.apiVersion == 3 else { return nil }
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
        uiPlugins = records.filter { $0.manifest.apiVersion == 4 }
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
