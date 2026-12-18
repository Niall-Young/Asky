import Contracts
import Foundation

/// Official declarative packages. No downloaded code runs in the app process.
public enum SystemPlugin: String, CaseIterable, Sendable {
    case colorPicker = "color-picker"
    case chrome

    /// No longer installable, including from local directories or via older APIs.
    public static let retiredIDs: Set<String> = ["asky-snippets", "asky-window-management", "asky-system-actions"]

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

    func load(_ manifest: PluginManifest, in directory: URL) throws -> CommandRules {
        guard manifest.isBoundCatalog, manifest.id == id, !manifest.name.isEmpty,
              !manifest.version.isEmpty, manifest.tools.isEmpty, manifest.commands == nil,
              manifest.configuration == nil, manifest.instructions == nil else { throw Self.invalid }
        let data = try PluginManifest.read(manifest.entry, at: directory)
        let decoder = JSONDecoder()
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
        return rules
    }

    /// Standalone commands keep their existing host IDs and shortcut bindings.
    public var commandIDs: [String] {
        switch self {
        case .colorPicker: ["colorPicker", "colorHistory"]
        case .chrome: ["bookmark", "tabs"]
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
    private var rules: [SystemPlugin: SystemPlugin.CommandRules] = [:]
    private var enabled: Set<SystemPlugin> = []

    init(_ records: [InstalledPlugin], root: URL) {
        uiPlugins = records.filter { $0.manifest.apiVersion == 4 && !SystemPlugin.retiredIDs.contains($0.id) }
        for record in records {
            guard let plugin = record.systemPlugin,
                  let loaded = try? plugin.load(record.manifest, in: PluginManager.directory(record.id, in: root)) else { continue }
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
        return sources
    }

    public func commandRule(_ id: String) -> SystemPlugin.CommandRule? {
        guard let owner = SystemPlugin.owner(of: id), let value = rules[owner] else { return nil }
        return value.commands[id]
    }
}
