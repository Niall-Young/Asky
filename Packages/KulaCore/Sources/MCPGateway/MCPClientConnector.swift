import Foundation
import Contracts

/// Built-in external Agent clients that Asky can configure automatically with one click.
public enum MCPClientPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case claudeCode
    case claudeDesktop
    case cursor
    case codex
    case opencode

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .cursor: "Cursor"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        }
    }

    /// Asset name matching `App/Assets.xcassets/ModelProvider-*.imageset`.
    public var providerAssetID: String {
        switch self {
        case .claudeCode, .claudeDesktop: "claude"
        case .cursor: "cursor"
        case .codex: "codex"
        case .opencode: "opencode"
        }
    }

    public func configURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        switch self {
        case .claudeCode:
            return homeDirectory.appending(path: ".claude.json")
        case .claudeDesktop:
            return homeDirectory.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
        case .cursor:
            return homeDirectory.appending(path: ".cursor/mcp.json")
        case .codex:
            return homeDirectory.appending(path: ".codex/config.toml")
        case .opencode:
            return homeDirectory.appending(path: ".config/opencode/opencode.json")
        }
    }

    public var displayConfigPath: String {
        switch self {
        case .claudeCode: "~/.claude.json"
        case .claudeDesktop: "~/Library/Application Support/Claude/claude_desktop_config.json"
        case .cursor: "~/.cursor/mcp.json"
        case .codex: "~/.codex/config.toml"
        case .opencode: "~/.config/opencode/opencode.json"
        }
    }

    /// Best-effort local presence check to help users spot already-installed clients.
    public func isLikelyInstalled(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: configURL(homeDirectory: homeDirectory).path) { return true }
        switch self {
        case .claudeCode:
            return fm.fileExists(atPath: homeDirectory.appending(path: ".claude").path)
                || fm.isExecutableFile(atPath: "/opt/homebrew/bin/claude")
                || fm.isExecutableFile(atPath: "/usr/local/bin/claude")
                || fm.isExecutableFile(atPath: homeDirectory.appending(path: ".local/bin/claude").path)
        case .claudeDesktop:
            return fm.fileExists(atPath: "/Applications/Claude.app")
                || fm.fileExists(atPath: homeDirectory.appending(path: "Applications/Claude.app").path)
        case .cursor:
            return fm.fileExists(atPath: "/Applications/Cursor.app")
                || fm.fileExists(atPath: homeDirectory.appending(path: ".cursor").path)
        case .codex:
            return fm.fileExists(atPath: homeDirectory.appending(path: ".codex").path)
                || fm.isExecutableFile(atPath: "/opt/homebrew/bin/codex")
                || fm.isExecutableFile(atPath: "/usr/local/bin/codex")
        case .opencode:
            return fm.fileExists(atPath: homeDirectory.appending(path: ".config/opencode").path)
                || fm.isExecutableFile(atPath: "/opt/homebrew/bin/opencode")
                || fm.isExecutableFile(atPath: "/usr/local/bin/opencode")
        }
    }

    public static func match(instanceName: String) -> MCPClientPreset? {
        let trimmed = instanceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return allCases.first { $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

/// Safely installs or removes the `asky` MCP server entry in supported client configuration files
/// without clobbering unrelated user settings or other MCP servers.
public enum MCPClientConnector {
    public static let serverKey = "asky"
    public static let credentialEnvKey = "ASKY_MCP_CREDENTIAL"

    private enum Configuration {
        case json(containerKey: String, entry: [String: Any])
        case toml(String)

        var snippet: String {
            switch self {
            case let .json(key, entry):
                guard let data = try? jsonData([key: [serverKey: entry]]) else { return "" }
                return String(decoding: data, as: UTF8.self)
            case let .toml(block):
                return block
            }
        }
    }

    private static func configuration(
        for preset: MCPClientPreset?, bridgePath: String, credential: String
    ) -> Configuration {
        let env = [credentialEnvKey: credential]
        switch preset {
        case .codex:
            return .toml(tomlConfigSnippet(bridgePath: bridgePath, credential: credential))
        case .opencode:
            return .json(containerKey: "mcp", entry: [
                "type": "local", "command": [bridgePath], "enabled": true, "environment": env
            ])
        case .claudeCode:
            return .json(containerKey: "mcpServers", entry: [
                "type": "stdio", "command": bridgePath, "args": [String](), "env": env
            ])
        case .claudeDesktop, .cursor, nil:
            return .json(containerKey: "mcpServers", entry: ["command": bridgePath, "env": env])
        }
    }

    public static func configSnippet(for preset: MCPClientPreset, bridgePath: String, credential: String) -> String {
        configuration(for: preset, bridgePath: bridgePath, credential: credential).snippet
    }

    public static func jsonConfigSnippet(bridgePath: String, credential: String) -> String {
        configuration(for: nil, bridgePath: bridgePath, credential: credential).snippet
    }

    public static func tomlConfigSnippet(bridgePath: String, credential: String) -> String {
        """
        [mcp_servers.\(serverKey)]
        command = "\(tomlEscape(bridgePath))"

        [mcp_servers.\(serverKey).env]
        \(credentialEnvKey) = "\(tomlEscape(credential))"
        """
    }

    /// Writes or updates the `asky` MCP server block in the preset's local configuration file.
    @discardableResult
    public static func install(
        preset: MCPClientPreset,
        bridgePath: String,
        credential: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL {
        let url = preset.configURL(homeDirectory: homeDirectory)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        switch configuration(for: preset, bridgePath: bridgePath, credential: credential) {
        case let .json(key, entry):
            try upsertJSONServer(at: url, containerKey: key, entry: entry)
        case let .toml(block):
            try upsertCodexTOML(at: url, block: block)
        }
        return url
    }

    /// Removes the `asky` MCP server entry from the preset's configuration file if present.
    public static func uninstall(
        preset: MCPClientPreset,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let url = preset.configURL(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        switch preset {
        case .claudeCode, .claudeDesktop, .cursor:
            try removeJSONServer(at: url, containerKey: "mcpServers")
        case .opencode:
            try removeJSONServer(at: url, containerKey: "mcp")
        case .codex:
            try removeCodexTOML(at: url)
        }
    }

    // MARK: - JSON config helpers

    private static func upsertJSONServer(at url: URL, containerKey: String, entry: [String: Any]) throws {
        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let raw = try Data(contentsOf: url)
            if !raw.isEmpty {
                guard let parsed = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
                    throw ToolError(.adapterFailure, CoreLocalization.format("配置文件不是有效的 JSON：%@", url.lastPathComponent))
                }
                root = parsed
            }
        }
        var servers = (root[containerKey] as? [String: Any]) ?? [:]
        servers[serverKey] = entry
        root[containerKey] = servers
        try writeJSON(root, to: url)
    }

    private static func removeJSONServer(at url: URL, containerKey: String) throws {
        let raw = try Data(contentsOf: url)
        guard !raw.isEmpty, var root = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return
        }
        guard var servers = root[containerKey] as? [String: Any], servers.removeValue(forKey: serverKey) != nil else {
            return
        }
        root[containerKey] = servers
        try writeJSON(root, to: url)
    }

    private static func jsonData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        var data = try jsonData(object)
        data.append(0x0A)
        try writeProtected(data, to: url)
    }

    // MARK: - Codex TOML helpers

    private static func upsertCodexTOML(at url: URL, block: String) throws {
        let existing = FileManager.default.fileExists(atPath: url.path)
            ? (try String(contentsOf: url, encoding: .utf8))
            : ""
        let stripped = stripCodexAskySections(existing).trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = stripped.isEmpty ? block + "\n" : stripped + "\n\n" + block + "\n"
        try writeProtected(Data(combined.utf8), to: url)
    }

    private static func removeCodexTOML(at url: URL) throws {
        let existing = try String(contentsOf: url, encoding: .utf8)
        let stripped = stripCodexAskySections(existing)
        guard stripped != existing else { return }
        let normalized = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = normalized.isEmpty ? "" : normalized + "\n"
        try writeProtected(Data(output.utf8), to: url)
    }

    private static func withoutTOMLComment(_ line: String) -> Substring {
        var quote: Character?
        var escaped = false
        for index in line.indices {
            let char = line[index]
            if escaped { escaped = false; continue }
            if let open = quote {
                if open == "\"", char == "\\" { escaped = true }
                else if char == open { quote = nil }
            } else if char == "'" || char == "\"" {
                quote = char
            } else if char == "#" {
                return line[..<index]
            }
        }
        return line[...]
    }

    private static func stripCodexAskySections(_ content: String) -> String {
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var kept: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = withoutTOMLComment(line).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let header = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if header == "mcp_servers.\(serverKey)" || header.hasPrefix("mcp_servers.\(serverKey).") {
                    skipping = true
                    continue
                } else {
                    skipping = false
                }
            }
            if !skipping {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    private static func tomlEscape(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: escaped += "\\\""
            case 0x5C: escaped += "\\\\"
            case 0x0A: escaped += "\\n"
            case 0x0D: escaped += "\\r"
            case 0x09: escaped += "\\t"
            case 0...0x1F, 0x7F: escaped += String(format: "\\u%04X", scalar.value)
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    private static func writeProtected(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
