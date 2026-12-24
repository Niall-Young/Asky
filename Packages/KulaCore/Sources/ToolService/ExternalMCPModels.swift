import Contracts
import Foundation
import LocalStore
import os

public enum ExternalMCPTransportKind: String, Codable, Sendable, CaseIterable {
    case local, remote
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

    public init(id: String = UUID().uuidString, name: String, enabled: Bool = true,
                kind: ExternalMCPTransportKind, command: String = "", args: [String] = [],
                envKeys: [String] = [], url: String = "", headerKeys: [String] = [], disabledTools: [String] = []) {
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
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        kind = try c.decode(ExternalMCPTransportKind.self, forKey: .kind)
        command = try c.decode(String.self, forKey: .command)
        args = try c.decode([String].self, forKey: .args)
        envKeys = try c.decode([String].self, forKey: .envKeys)
        url = try c.decode(String.self, forKey: .url)
        headerKeys = try c.decode([String].self, forKey: .headerKeys)
        disabledTools = try c.decodeIfPresent([String].self, forKey: .disabledTools) ?? []
    }
}

public struct ExternalMCPServerSecrets: Codable, Sendable, Hashable {
    public var env: [String: String]
    public var headers: [String: String]

    public init(env: [String: String] = [:], headers: [String: String] = [:]) {
        self.env = env
        self.headers = headers
    }

    // A server can echo credentials in a tool response, description or diagnostic.
    func redacting(_ text: String) -> String {
        (Array(env.values) + headers.values).filter { !$0.isEmpty }.sorted { $0.count > $1.count }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") }
    }

    func redacting(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): .string(redacting(text))
        case .array(let values): .array(values.map(redacting))
        case .object(let fields):
            .object(Dictionary(fields.map { (redacting($0.key), redacting($0.value)) },
                               uniquingKeysWith: { first, _ in first }))
        default: value
        }
    }
}

public protocol ExternalMCPSecretStore: Sendable {
    func load() throws -> [String: ExternalMCPServerSecrets]
    func save(_ secrets: [String: ExternalMCPServerSecrets]) throws
}

struct KeychainExternalMCPSecretStore: ExternalMCPSecretStore {
    private let account = "external-mcp.secrets.v1"
    func load() throws -> [String: ExternalMCPServerSecrets] {
        guard let json = try Keychain().read(account: account) else { return [:] }
        return try JSONDecoder().decode([String: ExternalMCPServerSecrets].self, from: Data(json.utf8))
    }
    func save(_ secrets: [String: ExternalMCPServerSecrets]) throws {
        try Keychain().set(String(decoding: JSONEncoder().encode(secrets), as: UTF8.self), account: account)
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
    case disabled, disconnected, connecting, connected(tools: [ExternalMCPTool], connectedAt: Date), failed(String)
}

public struct ExternalMCPSnapshot: Sendable {
    public var servers: [ExternalMCPServerConfig] = []
    public var statuses: [String: ExternalMCPServerStatus] = [:]
    public init() {}
}
