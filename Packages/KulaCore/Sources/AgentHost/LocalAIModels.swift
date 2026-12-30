import Contracts
import ToolService
import Foundation

public struct LocalAIModel: Sendable, Identifiable, Hashable {
    public let id: String
    public let efforts: [ReasoningEffort]
    public let preferred: ReasoningEffort?
    public let images: Bool

    init(_ id: String, efforts: [String] = [], preferred: String? = nil, images: Bool = false) {
        self.id = id
        let supported = efforts.compactMap(ReasoningEffort.init(rawValue:))
        self.efforts = supported
        self.preferred = preferred.flatMap(ReasoningEffort.init(rawValue:)).flatMap { supported.contains($0) ? $0 : nil }
            ?? (supported.contains(.medium) ? .medium : supported.first)
        self.images = images
    }
}

public struct LocalAICatalog: Sendable {
    public let models: [LocalAIModel]
    public let plan: String?

    init(_ models: [LocalAIModel], plan: String? = nil) throws {
        var seen = Set<String>()
        self.models = models.filter {
            !$0.id.isEmpty && !$0.id.hasPrefix("-") && $0.id.count <= 200 &&
            !$0.id.contains(where: { $0.isWhitespace || $0.isNewline }) && seen.insert($0.id).inserted
        }
        guard !self.models.isEmpty else { throw LocalAIError.unavailable }
        self.plan = plan
    }

    public static func installed(_ provider: LocalAIProvider) -> Bool {
        LocalAIClient.locate(provider) != nil
    }

    public static func connect(_ provider: LocalAIProvider) async throws -> Self {
        await LocalAIProcess.loadLoginPath.value
        return try await LocalAIClient(provider).probe()
    }
}

extension LocalAIClient {
    static let claudeFlags = ["--safe-mode", "-p", "--input-format", "stream-json", "--output-format", "stream-json",
                              "--verbose", "--no-session-persistence", "--tools", "", "--strict-mcp-config",
                              "--disable-slash-commands", "--permission-mode", "dontAsk"]

    static let openCodeEnvironment = [
        "OPENCODE_CONFIG_CONTENT": #"{"agents":{"asky":{"mode":"primary","permissions":[{"action":"*","resource":"*","effect":"deny"}]}},"share":"disabled","snapshots":false}"#,
        "OPENCODE_DISABLE_PROJECT_CONFIG": "1", "OPENCODE_DISABLE_AUTOUPDATE": "1"
    ]

    func probe() async throws -> LocalAICatalog {
        try await run(timeout: 20) { cli in
            switch provider {
            case .antigravity:
                let status = try cli.exitStatus(["login", "--status"], inheriting: AntigravityModels.environment)
                if status == 1 { throw LocalAIError.signedOut }
                guard status == 0 else { throw LocalAIError.unavailable }
                return try AntigravityModels.catalog(cli.capture(["models"], inheriting: AntigravityModels.environment))
            case .codex:
                let server = try CodexSession(cli, forChat: false)
                return try server.catalog()
            case .claude:
                let status = try JSONDecoder().decode(JSONValue.self, from: cli.capture(["auth", "status", "--json"], accepted: [0, 1]))
                guard status["loggedIn"] == true else { throw LocalAIError.signedOut }
                try cli.start(Self.claudeFlags)
                try cli.send(["type": "control_request", "request_id": "asky", "request": ["subtype": "initialize"]])
                cli.finishInput()
                while let event = try cli.next() {
                    guard event["type"] == "control_response",
                          let models = event["response"]?["response"]?["models"]?.arrayValue else { continue }
                    return try LocalAICatalog(models.compactMap { entry in
                        guard let id = entry["resolvedModel"]?.stringValue ?? entry["value"]?.stringValue,
                              id != "default" else { return nil }
                        return LocalAIModel(id, efforts: entry["supportedEffortLevels"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                                            images: id.hasPrefix("claude-"))
                    }, plan: status["subscriptionType"]?.stringValue)
                }
                throw LocalAIError.unavailable
            case .cursor:
                let status = try JSONDecoder().decode(JSONValue.self, from: cli.capture(["status", "--format", "json"], accepted: [0, 1]))
                guard status["loggedIn"] == true || status["isLoggedIn"] == true || status["authenticated"] == true || status["isAuthenticated"] == true
                else { throw LocalAIError.signedOut }
                let list = try cli.capture(["--list-models"])
                return try LocalAICatalog(String(decoding: list, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap {
                    let parts = $0.components(separatedBy: " - ")
                    return parts.count > 1 ? LocalAIModel(parts[0].trimmingCharacters(in: .whitespaces)) : nil
                })
            case .opencode:
                let env = Self.openCodeEnvironment
                let version = try cli.capture(["--version"], environment: env)
                let versionText = String(decoding: version, as: UTF8.self)
                guard let major = Int(versionText.drop(while: { !$0.isNumber }).prefix(while: \.isNumber)),
                      major >= 2 else { throw LocalAIError.unavailable }
                let list = try cli.capture(["models"], environment: env)
                let models = String(decoding: list, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap {
                    let name = $0.trimmingCharacters(in: .whitespaces)
                    return name.contains("/") && !name.hasPrefix("/") ? LocalAIModel(name) : nil
                }
                guard !models.isEmpty else { throw LocalAIError.signedOut }
                return try LocalAICatalog(models)
            }
        }
    }
}
