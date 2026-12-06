import Foundation
import Contracts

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
