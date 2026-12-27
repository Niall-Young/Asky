import Contracts
import Foundation
import LocalStore
import os

public enum ExternalMCPTransportKind: String, Codable, Sendable, CaseIterable {
    case local, remote
}

public struct ExternalMCPOAuthConfig: Codable, Sendable, Hashable {
    public var clientID: String?
    public var scopes: [String]

    public init(clientID: String? = nil, scopes: [String] = []) {
        self.clientID = clientID
        self.scopes = scopes
    }

    enum CodingKeys: String, CodingKey { case clientID = "clientId", scopes }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        clientID = try fields.decodeIfPresent(String.self, forKey: .clientID)
        scopes = try fields.decodeIfPresent([String].self, forKey: .scopes) ?? []
    }
}

public struct ExternalMCPOAuthCredential: Codable, Sendable, Hashable {
    public var accessToken: String
    public var refreshToken: String?
    public var tokenType: String
    public var expiresAt: Date?
    public var scope: String?
    public var clientID: String
    public var clientSecret: String?
    var useBasicAuth: Bool?
    public var tokenEndpoint: URL
    public var authorizationServer: URL
    public var resource: URL
}

public struct ExternalMCPServerConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var kind: ExternalMCPTransportKind
    public var command: String
    public var args: [String]
    public var envKeys: [String]
    public var url: String
    public var headerKeys: [String]
    public var disabledTools: [String]
    public var oauth: ExternalMCPOAuthConfig?

    public init(id: String = UUID().uuidString, name: String, enabled: Bool = true,
                kind: ExternalMCPTransportKind, command: String = "", args: [String] = [],
                envKeys: [String] = [], url: String = "", headerKeys: [String] = [],
                disabledTools: [String] = [], oauth: ExternalMCPOAuthConfig? = nil) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled
        self.kind = kind
        self.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        self.args = args
        self.envKeys = envKeys
        self.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.headerKeys = headerKeys
        self.disabledTools = disabledTools
        self.oauth = oauth
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        enabled = try fields.decode(Bool.self, forKey: .enabled)
        kind = try fields.decode(ExternalMCPTransportKind.self, forKey: .kind)
        command = try fields.decode(String.self, forKey: .command)
        args = try fields.decode([String].self, forKey: .args)
        envKeys = try fields.decode([String].self, forKey: .envKeys)
        url = try fields.decode(String.self, forKey: .url)
        headerKeys = try fields.decode([String].self, forKey: .headerKeys)
        disabledTools = try fields.decodeIfPresent([String].self, forKey: .disabledTools) ?? []
        oauth = try fields.decodeIfPresent(ExternalMCPOAuthConfig.self, forKey: .oauth)
    }
}

public struct ExternalMCPServerSecrets: Codable, Sendable, Hashable {
    public var env: [String: String]
    public var headers: [String: String]
    public var oauth: ExternalMCPOAuthCredential?
    public var oauthClientSecret: String?

    var isEmpty: Bool { env.isEmpty && headers.isEmpty && oauth == nil && oauthClientSecret == nil }

    public init(env: [String: String] = [:], headers: [String: String] = [:],
                oauth: ExternalMCPOAuthCredential? = nil, oauthClientSecret: String? = nil) {
        self.env = env
        self.headers = headers
        self.oauth = oauth
        self.oauthClientSecret = oauthClientSecret
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        env = try fields.decode([String: String].self, forKey: .env)
        headers = try fields.decode([String: String].self, forKey: .headers)
        oauth = try fields.decodeIfPresent(ExternalMCPOAuthCredential.self, forKey: .oauth)
        oauthClientSecret = try fields.decodeIfPresent(String.self, forKey: .oauthClientSecret)
    }

    // A server can echo credentials in a tool response, description or diagnostic.
    var redactionValues: [String] {
        let tokens = [oauth?.accessToken, oauth?.refreshToken, oauth?.clientSecret, oauthClientSecret].compactMap { $0 }
        let credentials = env.compactMap { key, value -> String? in
            let name = key.lowercased()
            let secretKeys = ["token", "secret", "password", "passwd", "key", "credential", "auth", "apikey"]
            if secretKeys.contains(where: { name == $0 || name.hasSuffix("_" + $0) }) {
                return value
            }
            guard value.count >= 6, !value.hasPrefix("/"), Double(value) == nil,
                  !["true", "false", "development", "production", "utf-8", "staging"].contains(value.lowercased())
            else { return nil }
            return value
        }
        return (credentials + headers.values.filter { $0.count >= 6 } + tokens)
            .filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    }

    func redacting(_ text: String) -> String {
        redactionValues.reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") }
    }

    func redacting(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): .string(redacting(text))
        case .array(let values): .array(values.map(redacting))
        case .object(let fields):
            .object(fields.mapValues(redacting))
        default: value
        }
    }
}

public protocol ExternalMCPSecretStore: Sendable {
    func load() throws -> [String: ExternalMCPServerSecrets]
    func save(_ secrets: [String: ExternalMCPServerSecrets]) throws
}

struct KeychainExternalMCPSecretStore: ExternalMCPSecretStore {
    let keychain: Keychain
    private let account = "external-mcp.secrets.v1"
    func load() throws -> [String: ExternalMCPServerSecrets] {
        guard let json = try keychain.read(account: account, allowInteraction: false) else { return [:] }
        return try JSONDecoder().decode([String: ExternalMCPServerSecrets].self, from: Data(json.utf8))
    }
    func save(_ secrets: [String: ExternalMCPServerSecrets]) throws {
        try keychain.set(String(decoding: JSONEncoder().encode(secrets), as: UTF8.self), account: account)
    }
}

public final class InMemoryExternalMCPSecretStore: ExternalMCPSecretStore {
    private let values = OSAllocatedUnfairLock(initialState: [String: ExternalMCPServerSecrets]())
    public init() {}
    public func load() -> [String: ExternalMCPServerSecrets] { values.withLock { $0 } }
    public func save(_ secrets: [String: ExternalMCPServerSecrets]) { values.withLock { $0 = secrets } }
}

public struct ExternalMCPTool: Sendable, Hashable, Codable {
    public let serverID: String
    public let serverName: String
    public let remoteName: String
    public let exposedToolName: String
    public let description: String
    public let inputSchema: JSONValue
    public let readOnlyHint: Bool?
    public let destructiveHint: Bool?

    var definition: ToolDefinition {
        let destructive = destructiveHint == true
        let read = readOnlyHint == true && !destructive
        return ToolDefinition(name: exposedToolName, summary: compactSummary,
                              inputSchema: inputSchema, source: .plugins, effect: read ? .read : .write,
                              writeKind: read ? nil : (destructive ? .delete : .handoff),
                              confirmation: read ? .never : (destructive ? .always : .explicitDirectOtherwiseConfirm),
                              externallyExposable: false, agentExposable: true)
    }
}

public enum ExternalMCPServerStatus: Sendable, Hashable {
    case needsAuthorization(String)
    case disabled, disconnected, connecting, connected(tools: [ExternalMCPTool], connectedAt: Date), failed(String)
}

public struct ExternalMCPSnapshot: Sendable {
    public var servers: [ExternalMCPServerConfig] = []
    public internal(set) var authorizingIDs: Set<String> = []
    public internal(set) var challengedIDs: Set<String> = []
    public internal(set) var deferredToolLoading = false
    public var statuses: [String: ExternalMCPServerStatus] = [:]
    public init() {}
}
