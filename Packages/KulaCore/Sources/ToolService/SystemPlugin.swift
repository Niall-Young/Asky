import Contracts
import Foundation

/// Official declarative packages. No downloaded code runs in the app process.
public enum SystemPlugin: String, CaseIterable, Sendable {
    case snippets
    case windows = "window-management"
    case systemActions = "system-actions"
    case quickActions = "ai-quick-actions"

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
        case .snippets:
            let rules = try decoder.decode(SnippetRules.self, from: data)
            guard (1...40).contains(rules.resultLimit),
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
        case .quickActions:
            let rules = try decoder.decode(QuickRules.self, from: data)
            guard !rules.templates.isEmpty, Set(rules.templates.map(\.id)).count == rules.templates.count,
                  rules.templates.allSatisfy({ $0.isBuiltIn && $0.id.hasPrefix("builtin.") && !$0.title.isEmpty
                      && !$0.sfSymbol.isEmpty && $0.promptTemplate.contains(QuickActionCatalog.selectionPlaceholder) })
            else { throw Self.invalid }
            return .quickActions(rules)
        }
    }

    public struct SnippetRules: Decodable, Equatable, Sendable {
        public let formats: [String: String]
        public let resultLimit: Int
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

    public struct QuickRules: Decodable, Equatable, Sendable {
        public let templates: [QuickActionDefinition]
    }

    enum Rules: Equatable, Sendable {
        case snippets(SnippetRules)
        case windows(WindowRules)
        case systemActions(ActionRules)
        case quickActions(QuickRules)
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
    private var rules: [SystemPlugin: SystemPlugin.Rules] = [:]
    private var enabled: Set<SystemPlugin> = []

    init(_ records: [InstalledPlugin], root: URL) {
        for record in records {
            guard let plugin = record.systemPlugin,
                  let loaded = try? plugin.load(record.manifest, in: root.appending(path: record.id)) else { continue }
            rules[plugin] = loaded
            if record.enabled { enabled.insert(plugin) }
        }
    }

    public func installed(_ plugin: SystemPlugin) -> Bool { rules[plugin] != nil }
    public func active(_ plugin: SystemPlugin) -> Bool { enabled.contains(plugin) }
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
        return SystemActionCatalog.all.compactMap { action in
            guard let aliases = rules.actions[action.id.rawValue] else { return nil }
            var item = action
            item.defaultSearchAliases = aliases
            return item
        }
    }
    public var quickActions: [QuickActionDefinition] {
        if case .quickActions(let value) = rules[.quickActions] { return value.templates }
        return []
    }
}
