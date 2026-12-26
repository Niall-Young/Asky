import Foundation
import ToolService

extension VoiceModelSource {
    var title: String {
        switch self {
        case .system: L10n.text("系统原生")
        case .existing: L10n.text("已有模型供应商")
        case .dedicated: L10n.text("专用语音供应商")
        }
    }
}

extension VoiceProvider {
    var title: String {
        switch self {
        case .volcengine: L10n.text("火山引擎（豆包语音）")
        case .openAI: L10n.text("OpenAI 语音")
        case .groq: "Groq Whisper"
        case .siliconFlow: L10n.text("硅基流动")
        case .custom: L10n.text("完全自定义")
        }
    }
}

extension ModelProfile {
    var voiceProvider: VoiceProvider? {
        let provider = VoiceProvider.inferred(from: configuration.baseURL)
        // A built-in chat service without an ASR endpoint is not a custom transcription service.
        return provider == .custom && resolvedProviderID != "custom" ? nil : provider
    }
}

extension VoiceModelSettings {
    mutating func select(_ profile: ModelProfile) {
        let previous = profileID
        profileID = profile.id
        guard let provider = profile.voiceProvider else { existingModel = ""; return }
        existingModel = previous == profile.id ? provider.resolvedModel(existingModel) : provider.defaultModel
    }
}

/// Unsaved credentials live only in the editor. Never place them in SettingsPreferences.
struct VoiceProviderDraft: Equatable {
    var endpoint: String
    var model: String
    var appID: String
    var resourceID: String
    var key = ""

    init(settings: VoiceModelSettings = .init()) {
        let saved = settings.connection
        endpoint = saved?.url.absoluteString ?? settings.provider.endpoint
        model = saved?.model ?? settings.provider.defaultModel
        appID = saved?.appID ?? ""
        resourceID = saved?.resourceID ?? VoiceServiceProfile.flashResource
    }

    func matchesSaved(_ settings: VoiceModelSettings) -> Bool {
        guard let saved = settings.connection else { return false }
        return saved.url.absoluteString == endpoint && saved.appID == appID
    }

    func profile(for provider: VoiceProvider) throws -> VoiceServiceProfile {
        let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .volcengine {
            guard !resourceID.trimmingCharacters(in: .whitespaces).isEmpty else { throw TranscriptionError.configuration }
            return try VoiceServiceProfile(endpoint: address.isEmpty ? provider.endpoint : address,
                                           model: provider.defaultModel, appID: appID, resourceID: resourceID)
        }
        return try VoiceServiceProfile(endpoint: provider == .custom ? address : provider.endpoint,
                                       model: provider.resolvedModel(model))
    }
}
