import Foundation

public enum VoiceModelSource: String, Codable, Sendable, CaseIterable {
    case system, existing, dedicated
}

public enum VoiceProvider: String, Codable, Sendable, CaseIterable {
    case volcengine, openAI, groq, siliconFlow, custom

    public var endpoint: String {
        switch self {
        case .volcengine: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash"
        case .openAI: "https://api.openai.com/v1/audio/transcriptions"
        case .groq: "https://api.groq.com/openai/v1/audio/transcriptions"
        case .siliconFlow: "https://api.siliconflow.cn/v1/audio/transcriptions"
        case .custom: ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .volcengine: "bigmodel"
        case .openAI: "gpt-4o-mini-transcribe"
        case .groq: "whisper-large-v3-turbo"
        case .siliconFlow: "FunAudioLLM/SenseVoiceSmall"
        case .custom: "whisper-1"
        }
    }

    public static func inferred(from url: URL) -> Self {
        switch url.host?.lowercased() {
        case "api.openai.com": .openAI
        case "api.groq.com": .groq
        case "api.siliconflow.cn", "api.siliconflow.com": .siliconFlow
        default: .custom
        }
    }
}

/// Only public routing information belongs in preferences, exports and iCloud.
public struct VoiceModelSettings: Codable, Equatable, Sendable {
    public var source: VoiceModelSource = .system
    public var profileID: String?
    public var existingModel = ""
    public var provider: VoiceProvider = .volcengine
    public var connections: [String: VoiceServiceProfile] = [:]

    public init() {}
    public var connection: VoiceServiceProfile? { connections[provider.rawValue] }
}

public enum TranscriptionError: Error, Equatable, Sendable {
    case configuration, credential, access, rateLimit, network, invalidResponse, noSpeech, audio
}

public struct VoiceServiceProfile: Codable, Equatable, Sendable {
    public let url: URL
    public let model: String
    public let appID: String
    public let resourceID: String
    public static let flashResource = "volc.bigasr.auc_turbo"

    public init(endpoint: String, model: String, appID: String = "", resourceID: String = "") throws {
        let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= 2048, let parts = URLComponents(string: address),
              let host = parts.host, !host.isEmpty,
              parts.scheme?.lowercased() == "https" ||
                (parts.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url,
              [model, appID, resourceID].allSatisfy({ $0.utf8.count <= 256 && $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw TranscriptionError.configuration }
        self.url = url
        self.model = model.trimmingCharacters(in: .whitespaces)
        self.appID = appID.trimmingCharacters(in: .whitespaces)
        self.resourceID = resourceID.trimmingCharacters(in: .whitespaces)
        guard !self.model.isEmpty else { throw TranscriptionError.configuration }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(endpoint: c.decode(String.self, forKey: .url), model: c.decode(String.self, forKey: .model),
                      appID: c.decode(String.self, forKey: .appID), resourceID: c.decode(String.self, forKey: .resourceID))
    }

    public static func existing(baseURL: URL, model: String) throws -> Self {
        var url = baseURL
        for suffix in ["/chat/completions", "/responses"] where url.path.hasSuffix(suffix) {
            for _ in suffix.split(separator: "/") { url.deleteLastPathComponent() }
        }
        if !url.path.hasSuffix("/audio/transcriptions") {
            if url.path.isEmpty || url.path == "/" { url.appendPathComponent("v1") }
            url.appendPathComponent("audio/transcriptions")
        }
        return try Self(endpoint: url.absoluteString, model: model)
    }
}
