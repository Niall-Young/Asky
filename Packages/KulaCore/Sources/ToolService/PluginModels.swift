import Foundation
import Contracts

public struct PluginRuntimeConfiguration: Sendable {
    public var nodePath: String?
    public var runnerPath: String?
    public var maxStateBytes: Int
    public init(nodePath: String? = nil, runnerPath: String? = nil,
                maxStateBytes: Int = PluginManager.maxStateBytes) {
        self.nodePath = nodePath
        self.runnerPath = runnerPath
        self.maxStateBytes = max(1024, maxStateBytes)
    }
    /// API v1 compatibility uses the user's Node installation, never a bundled runtime.
    public static func legacyCompatibility(bundleResources: URL?) -> Self {
        let node = try? PluginProcess.executable("node")
        let bundled = bundleResources?.appending(path: "PluginSupport/plugin-runner.mjs")
        return .init(nodePath: node, runnerPath: bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.path : nil })
    }
}
public struct PluginConfigurationField: Codable, Sendable, Hashable, Identifiable {
    public var key: String
    public var label: String
    public var type: String
    public var group: String?
    public var visibleWhen: String?
    public var required: Bool?
    public var defaultValue: JSONValue?
    public var options: [String]?
    public var id: String { key }

    public func isValid(_ value: JSONValue) -> Bool {
        switch type {
        case "boolean": return value.boolValue != nil
        case "enum": return value.stringValue.map { options?.contains($0) == true } ?? false
        case "text", "path": return value.stringValue != nil
        default: return false
        }
    }
}
/// An editable collection backed by the command's existing local index.
public struct PluginSettingsList: Codable, Sendable, Hashable {
    public let command: String
    public let title: String
    public let createTitle: String
    public let editTitle: String
    public let fields: [PluginConfigurationField]
    public let initialItems: [JSONValue]?
}

public struct PluginTool: Codable, Sendable, Hashable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue
    public var effect: ToolEffect
    public var confirmation: ConfirmationRule
    public var timeoutSeconds: Int?
}
// Future icon names and colors are presentation hints. Ignore each independently
// when decoding both installed records and incoming manifests/pages.
extension KeyedDecodingContainer {
    func decodeIfPresent(_ type: PluginIcon.Type, forKey key: Key) throws -> PluginIcon? {
        try? decode(type, forKey: key)
    }

    func decodeIfPresent(_ type: PluginIconColor.Type, forKey key: Key) throws -> PluginIconColor? {
        try? decode(type, forKey: key)
    }
}

public struct PluginCommand: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable { case action, search, view, noView = "no-view", menuBar = "menu-bar" }
    public var name: String
    public var title: String
    public var subtitle: String?
    public var icon: PluginIcon?
    public var iconColor: PluginIconColor?
    public var keyword: String?
    public var tool: String
    public var mode: Mode
    /// The string property receiving launcher input; nil means no arguments.
    public var queryArgument: String?
    /// Only the launcher projection appends a dot. Declared v4 command names cannot contain one.
    public var indexKey: String?
    public var interval: Int?
    public var indexedID: String? {
        guard indexKey != nil, let dot = name.firstIndex(of: ".") else { return nil }
        return String(name[name.index(after: dot)...])
    }
    public var entryName: String { indexedID == nil ? name : String(name.prefix { $0 != "." }) }
}

public struct PluginLauncherCommand: Sendable, Hashable, Identifiable {
    public var id: String { pluginID + "/" + command.name }
    public let pluginID: String
    public let pluginName: String
    public let command: PluginCommand
    public var revision: String? = nil
    public var settingsRevision: [String: JSONValue]? = nil
}
public struct PluginManifest: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var version: String
    public var apiVersion: Int
    public var capabilities: [String]?
    public var binding: String?
    public var isBoundCatalog: Bool {
        apiVersion == 3 || (apiVersion == 4 && id == SystemPlugin.snippets.id && binding == "snippets")
    }
    public var minimumHostAPI: Int?
    public var entry: String
    /// Retained to reject legacy instruction fields on rules-only v3 packages.
    public var instructions: String?
    /// Optional artwork relative to the plugin directory. Unreadable artwork uses the host fallback.
    public var icon: String?
    public var configuration: [PluginConfigurationField]?
    public var settingsList: PluginSettingsList?
    public var tools: [PluginTool]
    public var commands: [PluginCommand]?

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil
    }

    public func validate(at root: URL) throws {
        guard Self.validID(id) else { throw Self.invalidUI }
        if apiVersion == 4 && !isBoundCatalog {
            try validateUI(at: root)
            return
        }
        guard settingsList == nil else { throw Self.invalidUI }
        if isBoundCatalog {
            guard let plugin = SystemPlugin.allCases.first(where: { $0.id == id }) else { throw SystemPlugin.invalid }
            _ = try plugin.load(self, in: root)
            return
        }
        let valid = Self.validID
        guard [1, 2].contains(apiVersion), valid(id), !name.isEmpty, !version.isEmpty, !tools.isEmpty,
              Set(tools.map(\.name)).count == tools.count,
              Set((configuration ?? []).map(\.key)).count == (configuration ?? []).count else {
            throw ToolError(.invalidArguments, CoreLocalization.text("插件清单无效或 API 版本不兼容"))
        }
        let executable = try Self.resource(entry, at: root)
        if apiVersion == 2, !FileManager.default.isExecutableFile(atPath: executable.path) {
            throw ToolError(.invalidArguments, CoreLocalization.text("API v2 插件入口必须是可执行文件"))
        }
        for field in configuration ?? [] {
            guard field.defaultValue.map(field.isValid) ?? true, valid(field.key), ["text", "path", "boolean", "enum"].contains(field.type),
                  field.type != "enum" || !(field.options ?? []).isEmpty else { throw ToolError(.invalidArguments, CoreLocalization.text("插件配置字段无效")) }
        }
        for tool in tools {
            guard valid(tool.name), tool.inputSchema["type"]?.stringValue == "object",
                  (1...240).contains(tool.timeoutSeconds ?? 20),
                  tool.effect != .write || tool.confirmation != .never else {
                throw ToolError(.invalidArguments, CoreLocalization.format("插件工具定义无效：%@", String(describing: tool.name)))
            }
        }
        let commands = commands ?? []
        guard !commands.isEmpty, Set(commands.map(\.name)).count == commands.count, commands.count <= 64 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("插件命令定义无效"))
        }
        for command in commands {
            guard [.action, .search].contains(command.mode), command.indexKey == nil, command.interval == nil, valid(command.name), !command.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  command.keyword.map({ valid($0) }) ?? true,
                  let tool = tools.first(where: { $0.name == command.tool }),
                  command.mode != .search || tool.effect == .read,
                  command.queryArgument.map({ !ActionRequest.untrustedKeys.contains($0) && tool.inputSchema["properties"]?[$0]?["type"]?.stringValue == "string" }) ?? true,
                  (tool.inputSchema["required"]?.arrayValue ?? []).allSatisfy({ $0.stringValue != nil && $0.stringValue == command.queryArgument }) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("插件命令定义无效：%@", command.name))
            }
        }
    }
    static func boundedResource(_ path: String, at root: URL, limit: Int = 128 * 1024) throws -> URL {
        let file = try resource(path, at: root)
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...limit).contains(size) else { throw Self.invalidUI }
        return file
    }

    static func read(_ path: String, at root: URL, limit: Int = 128 * 1024) throws -> Data {
        let handle = try FileHandle(forReadingFrom: boundedResource(path, at: root, limit: limit))
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw Self.invalidUI
        }
        return data
    }

    public static func resource(_ path: String, at root: URL) throws -> URL {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let file = root.appending(path: path).resolvingSymlinksInPath().standardizedFileURL
        guard !path.hasPrefix("/"), file.path.hasPrefix(base.path + "/"),
              FileManager.default.fileExists(atPath: file.path),
              (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw ToolError(.invalidArguments, CoreLocalization.format("插件文件不存在或路径无效：%@", String(describing: path)))
        }
        return file
    }
}
public struct InstalledPlugin: Codable, Sendable, Hashable, Identifiable {
    public var id: String { manifest.id }
    public var manifest: PluginManifest
    public var repository: String
    public var commit: String
    public var enabled: Bool
    public var configuration: [String: JSONValue]
    public var previousCommit: String?
    public var releaseTag: String?
    public var releasePageURL: URL?
    public var previousReleaseTag: String?
    public var previousReleasePageURL: URL?

    public init(manifest: PluginManifest, repository: String, commit: String, enabled: Bool,
                configuration: [String: JSONValue], previousCommit: String? = nil,
                releaseTag: String? = nil, releasePageURL: URL? = nil,
                previousReleaseTag: String? = nil, previousReleasePageURL: URL? = nil) {
        self.manifest = manifest
        self.repository = repository
        self.commit = commit
        self.enabled = enabled
        self.configuration = configuration
        self.previousCommit = previousCommit
        self.releaseTag = releaseTag
        self.releasePageURL = releasePageURL
        self.previousReleaseTag = previousReleaseTag
        self.previousReleasePageURL = previousReleasePageURL
    }

    public var isOfficial: Bool { PluginManager.officialRepositories.contains(repository) }
    public var isLocal: Bool { repository.hasPrefix("/") }
    public var installedVersion: String {
        releaseTag.map(AppUpdate.normalizedVersion) ?? manifest.version
    }
    public var needsConfiguration: Bool {
        (manifest.configuration ?? []).contains { field in
            field.required == true && (field.visibleWhen.map { configuration[$0]?.boolValue == true } ?? true) && (configuration[field.key] == nil || configuration[field.key]?.stringValue == "")
        }
    }
}
