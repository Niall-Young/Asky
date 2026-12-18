import Contracts
import Foundation

/// UI packages have no tool adapter, process entry point or ambient host API.
extension PluginManifest {
    static var invalidUI: ToolError {
        ToolError(.invalidArguments, CoreLocalization.text("插件清单无效或 API 版本不兼容"))
    }

    func validateUI(at root: URL) throws {
        let valid: (String) -> Bool = { $0.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil }
        func validFields(_ fields: [PluginConfigurationField]) -> Bool {
            fields.count <= 64 && Set(fields.map(\.key)).count == fields.count &&
                fields.allSatisfy { field in
                    valid(field.key) && !field.label.isEmpty && ["text", "boolean", "enum"].contains(field.type) &&
                    (field.type != "enum" || field.options?.isEmpty == false) &&
                    (field.visibleWhen.map { key in fields.contains { $0.key == key && $0.type == "boolean" && $0.visibleWhen == nil } } ?? true)
                }
        }
        guard binding == nil, valid(id), SystemPlugin.matching(id: id) == nil, !name.isEmpty, !version.isEmpty,
              (minimumHostAPI ?? 4) <= 4, tools.isEmpty, instructions == nil,
              Set(capabilities ?? []).isSubset(of: ["clipboard.read", "paste", "selection.read", "clipboard.history", "application.read"]),
              let commands, (1...64).contains(commands.count), Set(commands.map(\.name)).count == commands.count,
              validFields(configuration ?? []),
              commands.allSatisfy({ valid($0.name) && !$0.title.isEmpty && [.view, .noView, .menuBar].contains($0.mode) && $0.validSchedule &&
                  $0.tool == "ui" && $0.queryArgument == nil &&
                  ($0.indexKey == nil || ($0.mode == .view && entry.hasSuffix(".js") && valid($0.indexKey ?? ""))) && ($0.keyword.map(valid) ?? true) }),
              entry.hasSuffix(".js") || entry.hasSuffix(".json") else { throw Self.invalidUI }
        if let list = settingsList {
            let initial = list.initialItems ?? []
            guard let key = commands.first(where: { $0.name == list.command })?.indexKey,
                  commands.filter({ $0.indexKey == key }).count == 1,
                  !list.title.isEmpty, !list.createTitle.isEmpty, !list.editTitle.isEmpty,
                  validFields(list.fields), !list.fields.contains(where: { $0.key == "id" }),
                  list.fields.contains(where: { $0.key == "title" && $0.type == "text" && $0.visibleWhen == nil }),
                  initial.count <= 500, Set(initial.compactMap { $0["id"]?.stringValue }).count == initial.count,
                  initial.allSatisfy({ item in
                      item["id"]?.stringValue?.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil
                          && list.accepts(item.objectValue ?? [:])
                  }) else { throw Self.invalidUI }
        }
        let data = try uiData(root)
        if entry.hasSuffix(".json") {
            let page = try PluginPage.decode(data)
            let actions = (page.actions ?? []) + (page.items ?? []).flatMap { $0.actions ?? [] }
            guard commands.allSatisfy({ $0.mode == .view }), page.type != "form", page.state == nil, (page.depth ?? 0) == 0,
                  actions.allSatisfy({ ["open", "copy"].contains($0.type) ||
                      ($0.type == "paste" && capabilities?.contains("paste") == true) }) else { throw Self.invalidUI }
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

extension PluginCommand {
    var validSchedule: Bool {
        guard let interval else { return true }
        return mode != .view && (60...86400).contains(interval)
    }
    public var supportsBackground: Bool { mode == .menuBar || (mode == .noView && interval != nil) }
}

public struct PluginPage: Decodable, Sendable {
    public struct Metadata: Codable, Sendable, Equatable {
        public let label: String
        public let value, source: String?
        public var visibleWhen: String?
        public let keycap: Bool?
        public init(label: String, value: String? = nil, source: String? = nil, keycap: Bool = false) {
            self.label = label
            self.value = value
            self.source = source
            self.keycap = keycap
        }
    }
    public struct Action: Decodable, Sendable {
        public let cursor, offset: Int?
        public let section: String?
        public let type: String
        public let title: String
        public let value: String
        public let confirm: String?
        public let shortcut: String?
    }
    public struct Item: Decodable, Sendable, Identifiable {
        public let id, title: String
        public let subtitle, detail, section: String?
        public let icon: PluginIcon?
        public let metadata: [Metadata]?
        public let actions: [Action]?
    }
    public struct Field: Codable, Sendable, Identifiable, Equatable {
        public var children: [Field]?
        public var prompt, text, value, onChange: String?
        public var components: [String]?
        public var visibleWhen: String?
        public var autoFocus: Bool?
        public var inputs: [Field] {
            if let children { return children.flatMap(\.inputs) }
            return ["preview","divider","description"].contains(type) ? [] : [self]
        }
        public var defaultValue: String {
            value ?? initial ?? (type == "tags" ? "" : options?.first) ?? (type == "toggle" ? "false" : "")
        }
        public init(_ id: String, _ type: String, _ label: String, prompt: String? = nil,
                    options: [String]? = nil, children: [Field]? = nil) {
            self.id = id
            self.type = type
            self.label = label
            self.prompt = prompt
            self.options = options
            self.children = children
            initial = nil
            required = nil
            tokens = nil
        }
        public let id, type: String
        public var label: String
        public let initial: String?
        public let options: [String]?
        public let required: Bool?
        public let tokens: [String]?
    }
    public let metadata: [Metadata]?
    public let columns: Int?
    public let focus: String?
    public var inputs: [Field] { (fields ?? []).flatMap(\.inputs) }
    public let type: String
    public let title, text, empty, placeholder, error, toast: String?
    public let items: [Item]?
    public let fields: [Field]?
    public let actions: [Action]?
    public let state: JSONValue?
    public let depth: Int?
    public let query: String?
    public let selection: Int?

    public static func validShortcut(_ shortcut: String) -> Bool {
        let parts = shortcut.components(separatedBy: "+")
        guard parts.count >= 2, let key = parts.last, Set(parts).count == parts.count,
              parts.dropLast().allSatisfy({ ["cmd","ctrl","alt","shift"].contains($0) }),
              parts.contains("cmd") || parts.contains("ctrl") else { return false }
        return ["enter","space","backspace"].contains(key) || (key.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789.,-/".contains(key))
    }

    public static func validFields(_ fields: [Field]) -> Bool {
        var ids = Set<String>()
        func valid(_ field: Field, depth: Int) -> Bool {
            guard depth <= 6, !field.id.isEmpty, field.id.count <= 128,
                  ids.insert(field.id).inserted, ids.count <= 64 else { return false }
            if let units = field.components {
                let clocks = [["hour", "minute"], ["hour", "minute", "second"]]
                let durations = clocks + [["minute", "second"], ["hour"], ["minute"], ["second"]]
                guard field.type == "duration" ? durations.contains(units)
                        : ["time", "datetime", "time_range", "datetime_range"].contains(field.type) && clocks.contains(units)
                else { return false }
            }
            if ["columns", "group"].contains(field.type) {
                guard let children = field.children, !children.isEmpty,
                      field.type != "columns" || (depth == 0 && fields.count == 1 && children.count == 2)
                else { return false }
                return children.allSatisfy { valid($0, depth: depth + 1) }
            }
            guard field.children == nil,
                  ["text","number","editor","toggle","select","password","choices","description","divider","preview","tags","file","folder",
                   "date","time","datetime","duration","date_range","time_range","datetime_range"].contains(field.type),
                  (field.tokens?.count ?? 0) <= 200, Set(field.tokens ?? []).count == (field.tokens?.count ?? 0), (field.options?.count ?? 0) <= 500 else { return false }
            if field.type == "tags", field.options?.contains(where: { $0.isEmpty || $0.contains("\n") }) == true { return false }
            if ["choices","select","tags"].contains(field.type) {
                guard let options = field.options, !options.isEmpty, Set(options).count == options.count else { return false }
            }
            return true
        }
        return fields.allSatisfy { valid($0, depth: 0) }
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 1_048_576 else { throw PluginManifest.invalidUI }
        let page = try JSONDecoder().decode(Self.self, from: data)
        let rows = page.items ?? [], fields = page.fields ?? []
        guard ["list", "detail", "form", "grid"].contains(page.type),
              (1...8).contains(page.columns ?? 4), (page.metadata?.count ?? 0) <= 24,
              rows.allSatisfy({ ($0.metadata?.count ?? 0) <= 24 }),
              (0...16).contains(page.depth ?? 0),
              rows.count <= 500, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }),
              validFields(fields),
              (page.state == nil || page.state?.objectValue != nil),
              (page.state?.canonicalData().count ?? 0) <= PluginManager.maxStateBytes
        else { throw PluginManifest.invalidUI }
        for actions in [page.actions ?? []] + rows.compactMap(\.actions) {
            guard actions.count <= 32 else { throw PluginManifest.invalidUI }
            for action in actions {
                guard ["copy", "open", "callback", "paste", "clipboard.read", "selection.read", "clipboard.history", "application.read"].contains(action.type),
                      !action.title.isEmpty,
                      action.shortcut.map(validShortcut) ?? true,
                      action.type != "clipboard.history" || (1...20).contains(action.offset ?? 0),
                      action.cursor.map({ (0...action.value.count).contains($0) }) ?? true else { throw PluginManifest.invalidUI }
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
        if new.isBoundCatalog && old.manifest.isBoundCatalog && new.id == old.id { return true }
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
              !plugin.manifest.isBoundCatalog, projected(plugin).availableCommands.contains(command) else { throw PluginManifest.invalidUI }
        return PluginUISource(plugin: plugin, data: try plugin.manifest.uiData(root.appending(path: plugin.id)),
                              state: Self.uiState(plugin, store: store))
    }

    public func validateSession(_ plugin: InstalledPlugin, saving state: JSONValue? = nil, expectedState: JSONValue? = nil) throws {
        guard plugin.enabled, plugin.manifest.apiVersion == 4, records.contains(plugin) else { throw PluginManifest.invalidUI }
        if let state {
            guard state.canonicalData().count <= Self.maxStateBytes else { throw PluginManifest.invalidUI }
            if let expectedState {
                let current = Self.uiState(plugin, store: store)
                guard current == expectedState else { throw PluginManifest.invalidUI }
            }
            let before = projected(plugin)
            store.setCodableSetting("plugin.ui.\(plugin.id)", state)
            if before != projected(plugin) { publishCatalog() }
        }
    }
}

extension InstalledPlugin {
    public var availableCommands: [PluginLauncherCommand] {
        guard enabled, !needsConfiguration else { return [] }
        return (manifest.commands ?? []).compactMap { original in
            var command = original
            if manifest.apiVersion == 4 {
                if configuration["$disabled." + command.entryName]?.boolValue == true { return nil }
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
