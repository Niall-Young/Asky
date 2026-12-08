import Foundation
import CryptoKit
import Contracts

/// Transport mechanism used to communicate with an external MCP server.
public enum MCPServerTransport: String, Codable, Sendable, CaseIterable, Hashable {
    case stdio
    case http
}

/// Metadata for a single tool discovered from a remote or local MCP server via `tools/list`.
public struct MCPDiscoveredTool: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var description: String
    public var inputSchema: JSONValue
    public var readOnlyHint: Bool?
    public var destructiveHint: Bool?
    public var idempotentHint: Bool?
    public var openWorldHint: Bool?

    public var isReadOnly: Bool { readOnlyHint == true }

    public init(
        name: String,
        description: String,
        inputSchema: JSONValue = ["type": "object", "properties": [:]],
        readOnlyHint: Bool? = nil,
        destructiveHint: Bool? = nil,
        idempotentHint: Bool? = nil,
        openWorldHint: Bool? = nil
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.idempotentHint = idempotentHint
        self.openWorldHint = openWorldHint
    }
}

/// Persistent configuration and cached tool discovery state for an MCP server used by Asky's AI.
public struct MCPServerConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Sanitized slug used to build unique `mcp_<key>__<tool>` identifiers.
    public var key: String
    public var name: String
    public var transport: MCPServerTransport
    public var enabled: Bool

    // stdio settings
    public var command: String?
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: String?

    // HTTP / SSE settings
    public var url: String?
    public var headers: [String: String]

    // Discovery cache & runtime diagnostics
    public var cachedTools: [MCPDiscoveredTool]
    public var lastSyncedAt: Date?
    public var lastError: String?
    public var serverInfoName: String?
    public var serverInfoVersion: String?
    public var instructions: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        key: String = "",
        name: String,
        transport: MCPServerTransport,
        enabled: Bool = true,
        command: String? = nil,
        arguments: [String] = [],
        environment: [String: String] = [:],
        workingDirectory: String? = nil,
        url: String? = nil,
        headers: [String: String] = [:],
        cachedTools: [MCPDiscoveredTool] = [],
        lastSyncedAt: Date? = nil,
        lastError: String? = nil,
        serverInfoName: String? = nil,
        serverInfoVersion: String? = nil,
        instructions: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.key = key.isEmpty ? MCPToolNaming.sanitizeKey(name) : key
        self.name = name
        self.transport = transport
        self.enabled = enabled
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.url = url
        self.headers = headers
        self.cachedTools = cachedTools
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
        self.serverInfoName = serverInfoName
        self.serverInfoVersion = serverInfoVersion
        self.instructions = instructions
        self.createdAt = createdAt
    }

    public var connectionSummary: String {
        switch transport {
        case .stdio:
            let cmd = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return "" }
            if arguments.isEmpty { return cmd }
            return ([cmd] + arguments).joined(separator: " ")
        case .http:
            return (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public func connectionIdentityMatches(_ other: MCPServerConfig) -> Bool {
        transport == other.transport
            && command == other.command
            && arguments == other.arguments
            && environment == other.environment
            && workingDirectory == other.workingDirectory
            && url == other.url
            && headers == other.headers
    }

    public func normalized() -> MCPServerConfig {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch transport {
        case .stdio:
            let trimmedCommand = command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            copy.command = trimmedCommand.isEmpty ? nil : trimmedCommand
            copy.arguments = arguments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            copy.environment = Dictionary(
                uniqueKeysWithValues: environment.compactMap { k, v -> (String, String)? in
                    let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                    return key.isEmpty ? nil : (key, v)
                }
            )
            let trimmedCwd = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            copy.workingDirectory = trimmedCwd.isEmpty ? nil : trimmedCwd
            copy.url = nil
            copy.headers = [:]
        case .http:
            let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            copy.url = trimmedURL.isEmpty ? nil : trimmedURL
            copy.headers = Dictionary(
                uniqueKeysWithValues: headers.compactMap { k, v -> (String, String)? in
                    let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                    return key.isEmpty ? nil : (key, v.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            )
            copy.command = nil
            copy.arguments = []
            copy.environment = [:]
            copy.workingDirectory = nil
        }
        return copy
    }

    public func validate() throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请填写 MCP 服务名称"))
        }
        switch transport {
        case .stdio:
            let cmd = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else {
                throw ToolError(.invalidArguments, CoreLocalization.text("请填写本地启动命令"))
            }
        case .http:
            let rawURL = (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: rawURL),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  let host = components.host, !host.isEmpty else {
                throw ToolError(.invalidArguments, CoreLocalization.text("请填写有效的 http 或 https 服务地址"))
            }
        }
    }
}

/// Deterministic, LLM-safe naming and JSON Schema normalization for MCP tools.
public enum MCPToolNaming {
    public static let maxExposedLength = 64

    public static func sanitizeKey(_ raw: String, fallback: String = "server") -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var lastWasUnderscore = false
        for scalar in lower.unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == "-" {
                out.unicodeScalars.append(scalar)
                lastWasUnderscore = false
            } else if !lastWasUnderscore && !out.isEmpty {
                out.append("_")
                lastWasUnderscore = true
            }
        }
        while out.hasSuffix("_") || out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty {
            let digest = shortHash(raw)
            return "\(fallback)_\(digest)"
        }
        if out.count > 24 {
            out = String(out.prefix(24))
            while out.hasSuffix("_") || out.hasSuffix("-") { out.removeLast() }
        }
        return out.isEmpty ? fallback : out
    }

    public static func uniqueKey(for name: String, existingKeys: Set<String>) -> String {
        let base = sanitizeKey(name)
        if !existingKeys.contains(base) { return base }
        for suffix in 2...999 {
            let candidate = "\(base)_\(suffix)"
            if !existingKeys.contains(candidate) { return candidate }
        }
        return "\(base)_\(shortHash(UUID().uuidString))"
    }

    public static func exposedToolName(serverKey: String, toolName: String) -> String {
        let cleanServer = sanitizeKey(serverKey)
        let cleanTool = sanitizeToolSegment(toolName)
        let full = "mcp_\(cleanServer)__\(cleanTool)"
        if full.count <= maxExposedLength {
            return full
        }
        let hash = shortHash("\(cleanServer)::\(toolName)")
        let budget = max(1, maxExposedLength - 1 - hash.count)
        var prefix = String(full.prefix(budget))
        while prefix.hasSuffix("_") || prefix.hasSuffix("-") { prefix.removeLast() }
        return "\(prefix)_\(hash)"
    }

    public static func normalizeInputSchema(_ schema: JSONValue) -> JSONValue {
        guard var object = schema.objectValue else {
            return ["type": "object", "properties": [:]]
        }
        if object["type"] == nil {
            object["type"] = "object"
        }
        if object["type"] == "object" && object["properties"] == nil {
            object["properties"] = [:]
        }
        return .object(object)
    }

    private static func sanitizeToolSegment(_ raw: String) -> String {
        var out = ""
        for scalar in raw.unicodeScalars {
            if (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_" || scalar == "-" {
                out.unicodeScalars.append(scalar)
            } else {
                out.append("_")
            }
        }
        if out.isEmpty { return "tool_\(shortHash(raw))" }
        return out
    }

    private static func shortHash(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

/// Parses standard `mcpServers` / `servers` / single-server JSON blocks and form field helpers.
public enum MCPConfigImporter {
    /// Parses standard MCP JSON configuration snippets (Claude Desktop, Cursor, VS Code, Windsurf).
    public static func parse(_ rawInput: String) throws -> [MCPServerConfig] {
        let stripped = stripMarkdownFences(rawInput)
        guard !stripped.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请粘贴有效的 MCP JSON 配置"))
        }
        let decoded: JSONValue
        do {
            decoded = try JSONDecoder().decode(JSONValue.self, from: Data(stripped.utf8))
        } catch {
            throw ToolError(.invalidArguments, CoreLocalization.text("JSON 格式无效，请检查括号与引号"))
        }
        guard let root = decoded.objectValue else {
            throw ToolError(.invalidArguments, CoreLocalization.text("JSON 顶层必须是对象"))
        }

        if let servers = root["mcpServers"]?.objectValue {
            return try parseServerMap(servers)
        }
        if let servers = root["servers"]?.objectValue {
            return try parseServerMap(servers)
        }
        if looksLikeServerDefinition(root) {
            let name = root["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let server = try parseServerEntry(name: (name?.isEmpty == false ? name! : "MCP Server"), object: root)
            return [server]
        }
        return try parseServerMap(root)
    }

    private static func parseServerMap(_ map: [String: JSONValue]) throws -> [MCPServerConfig] {
        guard !map.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("配置中未找到任何 MCP 服务"))
        }
        var results: [MCPServerConfig] = []
        var usedKeys: Set<String> = []
        for name in map.keys.sorted() {
            guard let object = map[name]?.objectValue else {
                throw ToolError(.invalidArguments, CoreLocalization.format("服务「%@」的配置必须是 JSON 对象", name))
            }
            var server = try parseServerEntry(name: name, object: object)
            server.key = MCPToolNaming.uniqueKey(for: name, existingKeys: usedKeys)
            usedKeys.insert(server.key)
            results.append(server)
        }
        return results
    }

    private static func looksLikeServerDefinition(_ object: [String: JSONValue]) -> Bool {
        object["command"]?.stringValue != nil
            || object["url"]?.stringValue != nil
            || object["serverUrl"]?.stringValue != nil
            || object["httpUrl"]?.stringValue != nil
            || object["endpoint"]?.stringValue != nil
    }

    private static func parseServerEntry(name: String, object: [String: JSONValue]) throws -> MCPServerConfig {
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !displayName.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请填写 MCP 服务名称"))
        }

        let explicitType = (object["type"]?.stringValue ?? object["transport"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let rawURL = (object["url"]?.stringValue
            ?? object["serverUrl"]?.stringValue
            ?? object["httpUrl"]?.stringValue
            ?? object["endpoint"]?.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawCommand = object["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        let transport: MCPServerTransport
        if ["http", "sse", "streamable-http", "streamablehttp", "streamable_http"].contains(explicitType) {
            transport = .http
        } else if explicitType == "stdio" {
            transport = .stdio
        } else if let rawURL, !rawURL.isEmpty {
            transport = .http
        } else if let rawCommand, !rawCommand.isEmpty {
            transport = .stdio
        } else {
            throw ToolError(.invalidArguments, CoreLocalization.format("服务「%@」缺少 command 或 url 配置", displayName))
        }

        let enabled: Bool
        if let disabled = object["disabled"]?.boolValue {
            enabled = !disabled
        } else if let flag = object["enabled"]?.boolValue {
            enabled = flag
        } else {
            enabled = true
        }

        var args: [String] = []
        if let rawArgs = object["args"]?.arrayValue {
            for item in rawArgs {
                if let s = item.stringValue {
                    args.append(s)
                } else if let n = item.numberValue {
                    args.append(n.rounded() == n ? String(Int(n)) : String(n))
                } else if let b = item.boolValue {
                    args.append(b ? "true" : "false")
                }
            }
        }

        let env = stringMap(from: object["env"])
        let headers = stringMap(from: object["headers"])
        let cwd = (object["cwd"]?.stringValue ?? object["workingDirectory"]?.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let config = MCPServerConfig(
            name: displayName,
            transport: transport,
            enabled: enabled,
            command: transport == .stdio ? rawCommand : nil,
            arguments: transport == .stdio ? args : [],
            environment: transport == .stdio ? env : [:],
            workingDirectory: transport == .stdio ? cwd : nil,
            url: transport == .http ? rawURL : nil,
            headers: transport == .http ? headers : [:]
        ).normalized()

        try config.validate()
        return config
    }

    private static func stringMap(from value: JSONValue?) -> [String: String] {
        guard let obj = value?.objectValue else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in obj {
            let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let s = v.stringValue {
                out[key] = s
            } else if let n = v.numberValue {
                out[key] = n.rounded() == n ? String(Int(n)) : String(n)
            } else if let b = v.boolValue {
                out[key] = b ? "true" : "false"
            }
        }
        return out
    }

    private static func stripMarkdownFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let closing = text.range(of: "```", options: .backwards) {
                text = String(text[..<closing.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// Splits a shell-style argument string supporting single/double quotes and backslash escapes.
    public static func splitArguments(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        for ch in text {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\", quote != "'" {
                escaping = true
                continue
            }
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if escaping { current.append("\\") }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// Formats arguments back into a single editable line, quoting values containing spaces or quotes.
    public static func formatArguments(_ arguments: [String]) -> String {
        arguments.map { arg in
            guard arg.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\" }) else {
                return arg
            }
            let escaped = arg
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }.joined(separator: " ")
    }

    /// Parses multiline `KEY=VALUE` (for env) or `Header: Value` / `Header=Value` (for HTTP headers).
    public static func parseKeyValueLines(_ text: String, preferredSeparator: Character) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let splitIndex: String.Index?
            if let idx = line.firstIndex(of: preferredSeparator) {
                splitIndex = idx
            } else if preferredSeparator == ":", let idx = line.firstIndex(of: "=") {
                splitIndex = idx
            } else {
                splitIndex = nil
            }
            guard let idx = splitIndex else { continue }
            let key = String(line[..<idx]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    public static func formatKeyValueLines(_ map: [String: String], separator: String) -> String {
        map.keys.sorted().map { "\($0)\(separator)\(map[$0] ?? "")" }.joined(separator: "\n")
    }
}
