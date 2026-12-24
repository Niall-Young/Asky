import Contracts
import Foundation

public struct ParsedExternalMCPServer: Sendable, Hashable {
    public var config: ExternalMCPServerConfig
    public var secrets: ExternalMCPServerSecrets

    public init(config: ExternalMCPServerConfig, secrets: ExternalMCPServerSecrets = .init()) {
        self.config = config
        self.secrets = secrets
    }

    public func validated() throws -> Self {
        var result = self
        var c = config
        c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.command = c.command.trimmingCharacters(in: .whitespacesAndNewlines)
        c.url = c.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.name.isEmpty, c.name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ExternalMCPConfigJSON.invalid
        }
        switch c.kind {
        case .local:
            guard !c.command.isEmpty, !c.command.contains("\0"), !c.args.contains(where: { $0.contains("\0") }),
                  secrets.env.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=") &&
                      !$0.key.contains("\0") && !$0.value.contains("\0") }) else { throw ExternalMCPConfigJSON.invalid }
            c.url = ""
            c.oauth = nil
            result.secrets.oauth = nil
            result.secrets.oauthClientSecret = nil
            result.secrets.headers = [:]
        case .remote:
            guard let url = URL(string: c.url, encodingInvalidCharacters: false),
                  ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
                  url.user == nil, url.password == nil, url.fragment == nil else {
                throw ToolError(.invalidArguments, CoreLocalization.text("请输入有效的 HTTP 或 HTTPS 地址"))
            }
            var keys = Set<String>()
            for (key, value) in secrets.headers {
                guard keys.insert(key.lowercased()).inserted,
                      key.range(of: #"^[A-Za-z0-9!#$%&'*+.^_|~-]+$"#, options: .regularExpression) != nil,
                      key.rangeOfCharacter(from: .controlCharacters) == nil,
                      value.rangeOfCharacter(from: .controlCharacters) == nil else { throw ExternalMCPConfigJSON.invalid }
            }
            if secrets.oauth != nil || secrets.oauthClientSecret != nil {
                c.oauth = c.oauth ?? .init()
            }
            if secrets.oauthClientSecret != nil && c.oauth?.clientID?.isEmpty != false { throw ExternalMCPConfigJSON.invalid }
            c.command = ""
            c.args = []
            result.secrets.env = [:]
        }
        c.envKeys = result.secrets.env.keys.sorted()
        c.headerKeys = result.secrets.headers.keys.sorted()
        result.config = c
        return result
    }
}

public enum ExternalMCPConfigJSON {
    public static var invalid: ToolError {
        ToolError(.invalidArguments, CoreLocalization.text("MCP 配置无效，请检查名称、命令或地址以及键值对"))
    }
    static var duplicate: ToolError {
        ToolError(.invalidArguments, CoreLocalization.text("MCP 服务名称不能重复"))
    }

    private struct Entry: Codable {
        var name: String?
        var command: String?
        var args: [String]?
        var env: [String: String]?
        var url: String?
        var headers: [String: String]?
        var oauth: ExternalMCPOAuthConfig?
        var clientId: String?
        var scopes: [String]?
    }

    public static func parse(_ json: String) throws -> [ParsedExternalMCPServer] {
        guard let root = try? JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8)) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请检查 MCP 配置的 JSON 语法"))
        }
        let entries: [String: JSONValue]
        if let wrapper = root["mcpServers"] {
            guard let map = wrapper.objectValue else { throw invalid }
            entries = map
        } else if let name = root["name"]?.stringValue {
            entries = [name: .object(root)]
        } else {
            entries = root
        }
        guard !entries.isEmpty else { throw invalid }
        var names = Set<String>()
        return try entries.sorted { $0.key < $1.key }.map { name, raw in
            guard let entry = try? JSONDecoder().decode(Entry.self, from: raw.canonicalData()),
                  (entry.command != nil) != (entry.url != nil) else { throw invalid }
            let config = ExternalMCPServerConfig(name: name, kind: entry.url == nil ? .local : .remote,
                                                 command: entry.command ?? "", args: entry.args ?? [], url: entry.url ?? "",
                                                 oauth: entry.oauth ?? (entry.clientId != nil || entry.scopes != nil
                                                    ? .init(clientID: entry.clientId, scopes: entry.scopes ?? []) : nil))
            guard names.insert(config.name.lowercased()).inserted else { throw duplicate }
            let secrets = ExternalMCPServerSecrets(env: entry.env ?? [:], headers: entry.headers ?? [:],
                                                  oauthClientSecret: raw["oauth"]?["clientSecret"]?.stringValue ?? raw["clientSecret"]?.stringValue)
            return try ParsedExternalMCPServer(config: config, secrets: secrets).validated()
        }
    }

    // Also supports incomplete drafts when switching from the form to JSON.
    public static func serialize(_ servers: [ParsedExternalMCPServer]) throws -> String {
        var map: [String: Entry] = [:]
        for server in servers {
            let c = server.config, s = server.secrets
            guard map[c.name] == nil else { throw duplicate }
            if c.kind == .local {
                map[c.name] = Entry(command: c.command, args: c.args, env: s.env.isEmpty ? nil : s.env)
            } else {
                map[c.name] = Entry(url: c.url, headers: s.headers.isEmpty ? nil : s.headers, oauth: c.oauth)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(["mcpServers": map]), as: UTF8.self)
    }
}
