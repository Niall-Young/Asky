import Foundation
import CryptoKit
import Contracts

/// Transport mechanism used to communicate with an external MCP server.
public enum MCPServerTransport: String, Codable, Sendable, CaseIterable, Hashable {
    case stdio
    case http
}

/// Optional OAuth 2.1 overrides for remote HTTP/SSE MCP servers.
/// Sensitive client secrets and OAuth tokens are never stored here; they live in Keychain.
public struct MCPOAuthConfig: Codable, Sendable, Hashable {
    /// Optional pre-registered OAuth client_id (or Client ID Metadata Document URL).
    /// Leave nil to use Dynamic Client Registration (RFC 7591) automatically.
    public var clientID: String?
    /// Indicates whether a manual client_secret is saved in Keychain for this server.
    public var hasClientSecret: Bool
    /// Optional explicit OAuth scopes. When empty, scopes are auto-discovered from WWW-Authenticate / PRM.
    public var scopes: [String]
    /// Optional fixed localhost loopback port (e.g. for pre-registered redirect URIs `http://127.0.0.1:<port>/callback`).
    public var callbackPort: Int?

    public init(
        clientID: String? = nil,
        hasClientSecret: Bool = false,
        scopes: [String] = [],
        callbackPort: Int? = nil
    ) {
        self.clientID = clientID
        self.hasClientSecret = hasClientSecret
        self.scopes = scopes
        self.callbackPort = callbackPort
    }

    public var isEmpty: Bool {
        (clientID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !hasClientSecret
            && scopes.isEmpty
            && callbackPort == nil
    }

    public func normalized() -> MCPOAuthConfig {
        let trimmedID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanedScopes = scopes
            .flatMap { $0.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let uniqueScopes = cleanedScopes.filter { seen.insert($0).inserted }
        let validPort: Int?
        if let port = callbackPort, (1024...65535).contains(port) {
            validPort = port
        } else {
            validPort = nil
        }
        return MCPOAuthConfig(
            clientID: trimmedID.isEmpty ? nil : trimmedID,
            hasClientSecret: hasClientSecret,
            scopes: uniqueScopes,
            callbackPort: validPort
        )
    }

    public func validate() throws {
        if let port = callbackPort, !(1024...65535).contains(port) {
            throw ToolError(.invalidArguments, CoreLocalization.text("OAuth 回调端口需在 1024 至 65535 之间"))
        }
    }
}

/// Lightweight authentication status derived from cached metadata (never prompts Keychain).
public enum MCPAuthStatus: Sendable, Equatable {
    case none
    case required
    case authorized
    case expired
}

/// Metadata for a single tool discovered from a remote or local MCP server via `tools/list`.
public struct MCPDiscoveredTool: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var title: String?
    public var description: String
    public var inputSchema: JSONValue
    public var readOnlyHint: Bool?
    public var destructiveHint: Bool?
    public var idempotentHint: Bool?
    public var openWorldHint: Bool?

    public var isReadOnly: Bool { readOnlyHint == true }

    public init(
        name: String,
        title: String? = nil,
        description: String,
        inputSchema: JSONValue = ["type": "object", "properties": [:]],
        readOnlyHint: Bool? = nil,
        destructiveHint: Bool? = nil,
        idempotentHint: Bool? = nil,
        openWorldHint: Bool? = nil
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.idempotentHint = idempotentHint
        self.openWorldHint = openWorldHint
    }
}

/// Metadata for a resource discovered from an MCP server via `resources/list`.
public struct MCPDiscoveredResource: Codable, Sendable, Hashable, Identifiable {
    public var id: String { uri }
    public var uri: String
    public var name: String
    public var description: String?
    public var mimeType: String?

    public init(uri: String, name: String, description: String? = nil, mimeType: String? = nil) {
        self.uri = uri
        self.name = name
        self.description = description
        self.mimeType = mimeType
    }
}

/// Persistent configuration and cached discovery/auth state for an MCP server used by Asky's AI.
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
    /// Hint to connect directly using legacy HTTP+SSE (2024-11-05) without a failing Streamable HTTP probe.
    public var preferLegacySSE: Bool
    /// Optional advanced OAuth 2.1 overrides (client_id, scopes, fixed callback port).
    public var oauthConfig: MCPOAuthConfig

    // Per-tool enable/disable filter (tool names in this set are hidden from the AI).
    public var disabledTools: Set<String>

    // Discovery cache & runtime diagnostics
    public var cachedTools: [MCPDiscoveredTool]
    public var supportsResources: Bool
    public var cachedResources: [MCPDiscoveredResource]
    public var lastSyncedAt: Date?
    public var lastError: String?
    public var serverInfoName: String?
    public var serverInfoVersion: String?
    public var instructions: String?

    // Lightweight OAuth display metadata (actual tokens live exclusively in Keychain)
    public var requiresAuth: Bool
    public var hasOAuthToken: Bool
    public var authIssuer: String?
    public var authScope: String?
    public var authExpiresAt: Date?
    public var authHasRefreshToken: Bool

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
        preferLegacySSE: Bool = false,
        oauthConfig: MCPOAuthConfig = .init(),
        disabledTools: Set<String> = [],
        cachedTools: [MCPDiscoveredTool] = [],
        supportsResources: Bool = false,
        cachedResources: [MCPDiscoveredResource] = [],
        lastSyncedAt: Date? = nil,
        lastError: String? = nil,
        serverInfoName: String? = nil,
        serverInfoVersion: String? = nil,
        instructions: String? = nil,
        requiresAuth: Bool = false,
        hasOAuthToken: Bool = false,
        authIssuer: String? = nil,
        authScope: String? = nil,
        authExpiresAt: Date? = nil,
        authHasRefreshToken: Bool = false,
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
        self.preferLegacySSE = preferLegacySSE
        self.oauthConfig = oauthConfig
        self.disabledTools = disabledTools
        self.cachedTools = cachedTools
        self.supportsResources = supportsResources
        self.cachedResources = cachedResources
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
        self.serverInfoName = serverInfoName
        self.serverInfoVersion = serverInfoVersion
        self.instructions = instructions
        self.requiresAuth = requiresAuth
        self.hasOAuthToken = hasOAuthToken
        self.authIssuer = authIssuer
        self.authScope = authScope
        self.authExpiresAt = authExpiresAt
        self.authHasRefreshToken = authHasRefreshToken
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, name, transport, enabled
        case command, arguments, environment, workingDirectory
        case url, headers, preferLegacySSE, oauthConfig
        case disabledTools
        case cachedTools, supportsResources, cachedResources
        case lastSyncedAt, lastError, serverInfoName, serverInfoVersion, instructions
        case requiresAuth, hasOAuthToken, authIssuer, authScope, authExpiresAt, authHasRefreshToken
        case createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decode(String.self, forKey: .name)
        transport = try c.decode(MCPServerTransport.self, forKey: .transport)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        command = try c.decodeIfPresent(String.self, forKey: .command)
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        preferLegacySSE = try c.decodeIfPresent(Bool.self, forKey: .preferLegacySSE) ?? false
        oauthConfig = try c.decodeIfPresent(MCPOAuthConfig.self, forKey: .oauthConfig) ?? .init()
        disabledTools = try c.decodeIfPresent(Set<String>.self, forKey: .disabledTools) ?? []
        cachedTools = try c.decodeIfPresent([MCPDiscoveredTool].self, forKey: .cachedTools) ?? []
        supportsResources = try c.decodeIfPresent(Bool.self, forKey: .supportsResources) ?? false
        cachedResources = try c.decodeIfPresent([MCPDiscoveredResource].self, forKey: .cachedResources) ?? []
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        serverInfoName = try c.decodeIfPresent(String.self, forKey: .serverInfoName)
        serverInfoVersion = try c.decodeIfPresent(String.self, forKey: .serverInfoVersion)
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions)
        requiresAuth = try c.decodeIfPresent(Bool.self, forKey: .requiresAuth) ?? false
        hasOAuthToken = try c.decodeIfPresent(Bool.self, forKey: .hasOAuthToken) ?? false
        authIssuer = try c.decodeIfPresent(String.self, forKey: .authIssuer)
        authScope = try c.decodeIfPresent(String.self, forKey: .authScope)
        authExpiresAt = try c.decodeIfPresent(Date.self, forKey: .authExpiresAt)
        authHasRefreshToken = try c.decodeIfPresent(Bool.self, forKey: .authHasRefreshToken) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    public var hasExplicitAuthorizationHeader: Bool {
        headers.keys.contains { $0.caseInsensitiveCompare("Authorization") == .orderedSame }
    }

    public var authStatus: MCPAuthStatus {
        guard transport == .http else { return .none }
        if requiresAuth {
            return hasOAuthToken ? .expired : .required
        }
        if hasOAuthToken {
            if let expiresAt = authExpiresAt, expiresAt <= Date(), !authHasRefreshToken {
                return .expired
            }
            return .authorized
        }
        return .none
    }

    public var enabledToolCount: Int {
        cachedTools.filter { !disabledTools.contains($0.name) }.count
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
            && preferLegacySSE == other.preferLegacySSE
            && oauthConfig == other.oauthConfig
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
            copy.preferLegacySSE = false
            copy.oauthConfig = .init()
            copy.requiresAuth = false
            copy.hasOAuthToken = false
            copy.authIssuer = nil
            copy.authScope = nil
            copy.authExpiresAt = nil
            copy.authHasRefreshToken = false
        case .http:
            let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            copy.url = trimmedURL.isEmpty ? nil : trimmedURL
            copy.headers = Dictionary(
                uniqueKeysWithValues: headers.compactMap { k, v -> (String, String)? in
                    let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                    return key.isEmpty ? nil : (key, v.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            )
            copy.oauthConfig = oauthConfig.normalized()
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
            try oauthConfig.validate()
        }
    }
}

/// Curated presets for quick one-click setup of popular MCP servers.
public struct MCPServerPreset: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let transport: MCPServerTransport
    public let url: String?
    public let command: String?
    public let arguments: [String]
    public let requiresOAuthHint: Bool

    public static let builtIn: [MCPServerPreset] = [
        MCPServerPreset(
            id: "figma",
            name: "Figma",
            transport: .http,
            url: "https://mcp.figma.com/mcp",
            command: nil,
            arguments: [],
            requiresOAuthHint: true
        ),
        MCPServerPreset(
            id: "figma-desktop",
            name: "Figma Desktop",
            transport: .http,
            url: "http://127.0.0.1:3845/mcp",
            command: nil,
            arguments: [],
            requiresOAuthHint: false
        ),
        MCPServerPreset(
            id: "linear",
            name: "Linear",
            transport: .http,
            url: "https://mcp.linear.app/mcp",
            command: nil,
            arguments: [],
            requiresOAuthHint: true
        ),
        MCPServerPreset(
            id: "notion",
            name: "Notion",
            transport: .http,
            url: "https://mcp.notion.com/mcp",
            command: nil,
            arguments: [],
            requiresOAuthHint: true
        ),
        MCPServerPreset(
            id: "context7",
            name: "Context7",
            transport: .http,
            url: "https://mcp.context7.com/mcp",
            command: nil,
            arguments: [],
            requiresOAuthHint: false
        ),
    ]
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

    public static func sanitizeToolSlug(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        var lastWasUnderscore = false
        for scalar in trimmed.unicodeScalars {
            let isAllowed = (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_" || scalar == "-"
            if isAllowed {
                out.unicodeScalars.append(scalar)
                lastWasUnderscore = (scalar == "_")
            } else if !lastWasUnderscore && !out.isEmpty {
                out.append("_")
                lastWasUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out.isEmpty ? "tool_\(shortHash(raw))" : out
    }

    public static func exposedToolName(serverKey: String, toolName: String) -> String {
        let safeServer = sanitizeKey(serverKey)
        let safeTool = sanitizeToolSlug(toolName)
        let candidate = "mcp_\(safeServer)__\(safeTool)"
        if candidate.count <= maxExposedLength {
            return candidate
        }
        let digest = shortHash("\(safeServer)::\(toolName)")
        let prefix = "mcp_\(safeServer)__"
        let remaining = max(8, maxExposedLength - prefix.count - 1 - digest.count)
        let clippedTool = String(safeTool.prefix(remaining)).trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        let body = clippedTool.isEmpty ? "tool" : clippedTool
        return "\(prefix)\(body)_\(digest)"
    }

    public static func normalizeInputSchema(_ raw: JSONValue) -> JSONValue {
        guard var obj = raw.objectValue else {
            return ["type": "object", "properties": [:]]
        }
        obj.removeValue(forKey: "$schema")
        if obj["type"] == nil {
            obj["type"] = "object"
        }
        if obj["type"]?.stringValue == "object", obj["properties"] == nil {
            obj["properties"] = [:]
        }
        return sanitizeSchemaNode(.object(obj))
    }

    /// Ensures nested schema nodes remain compatible with strict OpenAI/Anthropic/Gemini validators.
    private static func sanitizeSchemaNode(_ node: JSONValue) -> JSONValue {
        guard var obj = node.objectValue else { return node }
        obj.removeValue(forKey: "$schema")
        if let props = obj["properties"]?.objectValue {
            var sanitized: [String: JSONValue] = [:]
            for (k, v) in props {
                sanitized[k] = sanitizeSchemaNode(v)
            }
            obj["properties"] = .object(sanitized)
        }
        if let items = obj["items"] {
            obj["items"] = sanitizeSchemaNode(items)
        }
        for keyword in ["anyOf", "oneOf", "allOf"] {
            if let list = obj[keyword]?.arrayValue {
                obj[keyword] = .array(list.map(sanitizeSchemaNode))
            }
        }
        if obj["type"]?.stringValue == "array", obj["items"] == nil {
            obj["items"] = [:]
        }
        return .object(obj)
    }

    private static func shortHash(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

/// Result of importing a single MCP server entry, keeping any optional OAuth clientSecret separate for Keychain storage.
public struct MCPImportedServer: Sendable, Equatable {
    public var config: MCPServerConfig
    public var oauthClientSecret: String?

    public init(config: MCPServerConfig, oauthClientSecret: String? = nil) {
        self.config = config
        self.oauthClientSecret = oauthClientSecret
    }
}

/// Parses standard `mcpServers` / `servers` / single-server JSON blocks and form field helpers.
public enum MCPConfigImporter {
    /// Parses standard MCP JSON configuration snippets (Claude Desktop, Cursor, VS Code, Windsurf).
    public static func parse(_ rawInput: String) throws -> [MCPServerConfig] {
        try parseWithSecrets(rawInput).map(\.config)
    }

    /// Parses standard MCP JSON configuration snippets while extracting any OAuth client_secret for Keychain persistence.
    public static func parseWithSecrets(_ rawInput: String) throws -> [MCPImportedServer] {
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

    private static func parseServerMap(_ map: [String: JSONValue]) throws -> [MCPImportedServer] {
        guard !map.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("配置中未找到任何 MCP 服务"))
        }
        var results: [MCPImportedServer] = []
        var usedKeys: Set<String> = []
        for name in map.keys.sorted() {
            guard let object = map[name]?.objectValue else {
                throw ToolError(.invalidArguments, CoreLocalization.format("服务「%@」的配置必须是 JSON 对象", name))
            }
            var entry = try parseServerEntry(name: name, object: object)
            entry.config.key = MCPToolNaming.uniqueKey(for: name, existingKeys: usedKeys)
            usedKeys.insert(entry.config.key)
            results.append(entry)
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

    private static func parseServerEntry(name: String, object: [String: JSONValue]) throws -> MCPImportedServer {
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
        let preferLegacySSE: Bool
        if explicitType == "sse" {
            transport = .http
            preferLegacySSE = true
        } else if ["http", "streamable-http", "streamablehttp", "streamable_http", "remote"].contains(explicitType) {
            transport = .http
            preferLegacySSE = false
        } else if explicitType == "stdio" {
            transport = .stdio
            preferLegacySSE = false
        } else if let rawURL, !rawURL.isEmpty {
            transport = .http
            preferLegacySSE = URL(string: rawURL)?.path.lowercased().hasSuffix("/sse") == true
        } else if let rawCommand, !rawCommand.isEmpty {
            transport = .stdio
            preferLegacySSE = false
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
        if let rawArgs = (object["args"] ?? object["arguments"])?.arrayValue {
            for item in rawArgs {
                if let s = item.stringValue {
                    args.append(s)
                } else if let n = item.numberValue {
                    args.append(n.rounded() == n ? String(Int(n)) : String(n))
                } else if let b = item.boolValue {
                    args.append(b ? "true" : "false")
                }
            }
        } else if let rawArgString = (object["args"] ?? object["arguments"])?.stringValue {
            args = splitArguments(rawArgString)
        }

        let env = stringMap(from: object["env"] ?? object["environment"])
        let headers = stringMap(from: object["headers"] ?? object["httpHeaders"])
        let cwd = (object["cwd"]?.stringValue ?? object["workingDirectory"]?.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var oauthConfig = MCPOAuthConfig()
        var extractedSecret: String?
        if transport == .http, let authObj = (object["oauth"] ?? object["auth"])?.objectValue {
            let clientID = (authObj["clientId"]?.stringValue ?? authObj["client_id"]?.stringValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clientSecret = (authObj["clientSecret"]?.stringValue ?? authObj["client_secret"]?.stringValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var scopes: [String] = []
            if let arr = (authObj["scopes"] ?? authObj["scope"])?.arrayValue {
                scopes = arr.compactMap(\.stringValue)
            } else if let str = (authObj["scopes"] ?? authObj["scope"])?.stringValue {
                scopes = str.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
            }
            let callbackPort = (authObj["callbackPort"]?.numberValue ?? authObj["callback_port"]?.numberValue).map { Int($0) }
            if let clientSecret, !clientSecret.isEmpty {
                extractedSecret = clientSecret
            }
            oauthConfig = MCPOAuthConfig(
                clientID: clientID?.isEmpty == false ? clientID : nil,
                hasClientSecret: extractedSecret != nil,
                scopes: scopes,
                callbackPort: callbackPort
            ).normalized()
        }

        let config = MCPServerConfig(
            name: displayName,
            transport: transport,
            enabled: enabled,
            command: transport == .stdio ? rawCommand : nil,
            arguments: transport == .stdio ? args : [],
            environment: transport == .stdio ? env : [:],
            workingDirectory: transport == .stdio ? cwd : nil,
            url: transport == .http ? rawURL : nil,
            headers: transport == .http ? headers : [:],
            preferLegacySSE: transport == .http ? preferLegacySSE : false,
            oauthConfig: transport == .http ? oauthConfig : .init()
        ).normalized()

        try config.validate()
        return MCPImportedServer(config: config, oauthClientSecret: extractedSecret)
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
