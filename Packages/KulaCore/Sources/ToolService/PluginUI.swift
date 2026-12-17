import Contracts
import Foundation

/// UI packages have no tool adapter, process entry point or ambient host API.
extension PluginManifest {
    static var invalidUI: ToolError {
        ToolError(.invalidArguments, CoreLocalization.text("插件清单无效或 API 版本不兼容"))
    }

    func validateUI(at root: URL) throws {
        let valid: (String) -> Bool = { $0.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil }
        let fields = configuration ?? []
        guard valid(id), SystemPlugin.matching(id: id) == nil, !name.isEmpty, !version.isEmpty,
              (minimumHostAPI ?? 4) <= 4, tools.isEmpty, instructions == nil,
              Set(capabilities ?? []).isSubset(of: ["clipboard.read", "paste"]),
              let commands, (1...64).contains(commands.count), Set(commands.map(\.name)).count == commands.count,
              fields.count <= 64, Set(fields.map(\.key)).count == fields.count,
              commands.allSatisfy({ valid($0.name) && !$0.title.isEmpty && $0.mode == .view &&
                  $0.tool == "ui" && $0.queryArgument == nil && ($0.keyword.map(valid) ?? true) }),
              fields.allSatisfy({ valid($0.key) && !$0.label.isEmpty && ["text","boolean","enum"].contains($0.type) &&
                  ($0.type != "enum" || $0.options?.isEmpty == false) }),
              entry.hasSuffix(".js") || entry.hasSuffix(".json") else { throw Self.invalidUI }
        let data = try uiData(root)
        if entry.hasSuffix(".json") {
            let page = try PluginPage.decode(data)
            let actions = (page.actions ?? []) + (page.items ?? []).flatMap { $0.actions ?? [] }
            guard page.type != "form", page.state == nil, (page.depth ?? 0) == 0,
                  actions.allSatisfy({ ["open", "copy", "paste"].contains($0.type) }) else { throw Self.invalidUI }
        }
    }

    func uiData(_ root: URL) throws -> Data {
        let url = try Self.resource(entry, at: root)
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...2_097_152).contains(size) else { throw Self.invalidUI }
        let data = try Data(contentsOf: url)
        guard data.count <= 2_097_152, String(data: data, encoding: .utf8) != nil else { throw Self.invalidUI }
        return data
    }
}

public struct PluginPage: Decodable, Sendable {
    public struct Action: Decodable, Sendable {
        public let type: String
        public let title: String
        public let value: String
        public let confirm: String?
        public let shortcut: String?
    }
    public struct Item: Decodable, Sendable, Identifiable {
        public let id, title: String
        public let subtitle, detail, section: String?
        public let actions: [Action]?
    }
    public struct Field: Decodable, Sendable, Identifiable {
        public let id, label, type: String
        public let initial: String?
        public let options: [String]?
        public let required: Bool?
        public let tokens: [String]?
    }
    public let type: String
    public let title, text, empty, placeholder, error, toast: String?
    public let items: [Item]?
    public let fields: [Field]?
    public let actions: [Action]?
    public let state: JSONValue?
    public let depth: Int?
    public let query: String?
    public let selection: Int?

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 1_048_576 else { throw PluginManifest.invalidUI }
        let page = try JSONDecoder().decode(Self.self, from: data)
        let rows = page.items ?? [], fields = page.fields ?? []
        guard ["list", "detail", "form"].contains(page.type),
              (0...16).contains(page.depth ?? 0),
              rows.count <= 500, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }),
              fields.count <= 64, Set(fields.map(\.id)).count == fields.count,
              fields.allSatisfy({ !$0.id.isEmpty && ["text","number","editor","toggle","select"].contains($0.type)
                  && ($0.type != "select" || $0.options?.isEmpty == false) }),
              (page.state == nil || page.state?.objectValue != nil),
              (page.state?.canonicalData().count ?? 0) <= PluginManager.maxStateBytes
        else { throw PluginManifest.invalidUI }
        for actions in [page.actions ?? []] + rows.compactMap(\.actions) {
            guard actions.count <= 32 else { throw PluginManifest.invalidUI }
            for action in actions {
                guard ["copy", "open", "callback", "paste", "clipboard.read"].contains(action.type),
                      !action.title.isEmpty,
                      action.shortcut.map({ ["cmd+n", "cmd+e", "cmd+d"].contains($0) }) ?? true else { throw PluginManifest.invalidUI }
                if action.type == "open" {
                    guard let url = URL(string: action.value), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
                          url.host?.isEmpty == false, url.user == nil, url.password == nil else { throw PluginManifest.invalidUI }
                }
            }
        }
        return page
    }
}

public struct PluginUISource: Sendable {
    public let plugin: InstalledPlugin
    public let data: Data
    public let state: JSONValue
}

extension PluginManager {
    static func preserveEnabled(_ old: InstalledPlugin?, replacingWith new: PluginManifest) -> Bool {
        guard let old, old.enabled else { return false }
        if new.apiVersion == 4 || old.manifest.apiVersion == 4 {
            return old.manifest.apiVersion == new.apiVersion &&
                new.entry.hasSuffix(".js") == old.manifest.entry.hasSuffix(".js") &&
                Set(new.capabilities ?? []).isSubset(of: old.manifest.capabilities ?? [])
        }
        return true
    }

    public func uiSource(_ command: PluginLauncherCommand) throws -> PluginUISource {
        guard let plugin = records.first(where: { $0.id == command.pluginID && $0.enabled }),
              plugin.manifest.apiVersion == 4, !plugin.needsConfiguration, plugin.commit == command.revision,
              plugin.availableCommands.contains(command) else { throw PluginManifest.invalidUI }
        return PluginUISource(plugin: plugin, data: try plugin.manifest.uiData(root.appending(path: plugin.id)),
                              state: store.codableSetting("plugin.ui.\(plugin.id)", as: JSONValue.self) ?? [:])
    }

    public func validateSession(_ plugin: InstalledPlugin, saving state: JSONValue? = nil) throws {
        guard plugin.enabled, plugin.manifest.apiVersion == 4, records.contains(plugin) else { throw PluginManifest.invalidUI }
        if let state {
            guard state.canonicalData().count <= Self.maxStateBytes else { throw PluginManifest.invalidUI }
            store.setCodableSetting("plugin.ui.\(plugin.id)", state)
        }
    }
}

extension InstalledPlugin {
    public var availableCommands: [PluginLauncherCommand] {
        guard enabled, !needsConfiguration else { return [] }
        return (manifest.commands ?? []).compactMap { original in
            var command = original
            if manifest.apiVersion == 4 {
                if configuration["$disabled." + command.name]?.boolValue == true { return nil }
                if let keyword = configuration["$keyword." + command.name]?.stringValue {
                    command.keyword = keyword.isEmpty ? nil : keyword
                }
            }
            return PluginLauncherCommand(pluginID: id, pluginName: manifest.name, command: command,
                                         revision: manifest.apiVersion == 4 ? commit : nil,
                                         settingsRevision: manifest.apiVersion == 4 ? configuration : nil)
        }
    }
}
