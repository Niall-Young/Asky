import Foundation
import Contracts
import AgentHost
import ToolService

/// A saved model service profile with its own Keychain credential reference.
struct ModelProfile: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var provider: String
    var configuration: ModelConfiguration

    init(id: String = UUID().uuidString, provider: String, configuration: ModelConfiguration) {
        self.id = id
        self.provider = provider
        self.configuration = configuration
    }

    var resolvedProviderID: String {
        ModelConfigurationDraft(
            provider: provider,
            baseURL: configuration.baseURL.absoluteString,
            model: configuration.modelName,
            reasoningEffortRaw: configuration.reasoningEffort?.rawValue
        ).provider
    }

    var providerDisplayName: String {
        if let local = configuration.localProvider { return local.title }
        if let preset = ModelProviderPreset.find(resolvedProviderID) {
            return NSLocalizedString(preset.name, comment: "")
        }
        return NSLocalizedString("完全自定义", comment: "")
    }
}

/// Persisted list of configured model profiles and the currently selected (active) profile ID.
struct ModelProfileCatalog: Hashable, Codable, Sendable {
    var profiles: [ModelProfile]
    var activeID: String?

    init(profiles: [ModelProfile] = [], activeID: String? = nil) {
        self.profiles = profiles
        self.activeID = activeID
    }

    var activeProfile: ModelProfile? {
        guard let activeID else { return nil }
        return profiles.first { $0.id == activeID }
    }
}

extension ModelConfiguration {
    var availableEfforts: [ReasoningEffort] {
        if localProvider != nil { return localEfforts ?? [] }
        return ModelHTTPConnection.reasoningControl(endpoint: baseURL, model: modelName).supportedEfforts
    }

    func resolvedEffort(_ requested: ReasoningEffort?) -> ReasoningEffort? {
        if localProvider != nil {
            if let requested, availableEfforts.contains(requested) { return requested }
            return reasoningEffort.flatMap { availableEfforts.contains($0) ? $0 : nil } ?? availableEfforts.first
        }
        return ModelHTTPConnection.reasoningControl(endpoint: baseURL, model: modelName).resolvedEffort(requested)
    }
}

extension ModelProfile {
    static func local(_ provider: LocalAIProvider, model: LocalAIModel, existing: ModelProfile? = nil) -> ModelProfile {
        let id = existing?.id ?? UUID().uuidString
        let capabilities = ModelCapabilities(text: .available, image: model.images ? .available : .unavailable,
            tools: provider == .codex || provider == .claude ? .available : .unavailable, checkedAt: Date())
        var cfg = ModelConfiguration(baseURL: URL(string: "asky-local://" + provider.rawValue)!,
                                     modelName: model.id, credentialRef: "local-" + id,
                                     capabilities: capabilities, reasoningEffort: model.preferred)
        cfg.localProvider = provider
        cfg.localEfforts = model.efforts
        cfg.reasoningEffort = cfg.resolvedEffort(existing?.configuration.reasoningEffort)
        return ModelProfile(id: id, provider: provider.rawValue, configuration: cfg)
    }
}
