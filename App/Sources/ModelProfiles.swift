import Foundation
import Contracts
import AgentHost
import ToolService

/// A saved model service profile with its own Keychain credential reference.
struct ModelProfile: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var provider: String
    var configuration: ModelConfiguration
    /// Model IDs saved by the provider editor. Older profiles use the preset or their custom model.
    var selectedModels: [String]?

    init(id: String = UUID().uuidString, provider: String, configuration: ModelConfiguration, selectedModels: [String]? = nil) {
        self.id = id
        self.provider = provider
        self.configuration = configuration
        self.selectedModels = selectedModels
    }

    func fastModel(for parent: ModelConfiguration) -> String? {
        guard parent.localProvider == nil, configuration.localProvider == nil,
              configuration.baseURL == parent.baseURL, configuration.credentialRef == parent.credentialRef,
              let selectedModels, selectedModels.contains(parent.modelName) else { return nil }
        return SubagentModelRouter.fastModel(for: parent.modelName, selectedModels: selectedModels)
    }

    var resolvedProviderID: String {
        if selectedModels?.contains(configuration.modelName) == true,
           let preset = ModelProviderPreset.find(provider),
           ModelProviderPreset.normalizedURL(preset.baseURL) == ModelProviderPreset.normalizedURL(configuration.baseURL.absoluteString) {
            return provider
        }
        return ModelConfigurationDraft(
            provider: provider,
            baseURL: configuration.baseURL.absoluteString,
            model: configuration.modelName,
            reasoningEffortRaw: configuration.reasoningEffort?.rawValue
        ).provider
    }

    var modelDisplayName: String {
        configuration.localProvider == .antigravity
            ? AntigravityModels.displayName(for: configuration.modelName) : configuration.modelName
    }

    /// Only the composer shortens model IDs. Keep routing, settings and custom names intact.
    var menuTitle: String {
        let id = configuration.modelName
        if configuration.localProvider == .antigravity { return modelDisplayName }
        guard configuration.localProvider != nil || resolvedProviderID != "custom" else { return id }
        // OpenCode routes models as provider/model. Only shorten recognized families.
        let model = configuration.localProvider == .opencode ? String(id.split(separator: "/").last ?? "") : id
        var parts = model.split(whereSeparator: { $0 == "-" || $0 == " " }).map(String.init)
        guard let first = parts.first?.lowercased() else { return id }
        if first == "claude", parts.count > 1 { parts.removeFirst() }
        let family = parts.removeFirst().lowercased()
        let name: String
        switch family {
        case "opus", "sonnet", "haiku":
            name = family.capitalized
            // Claude IDs use both 5-5 and 5.5 for versions. Leave date suffixes separate.
            if parts.count >= 2, parts[0].count == 1, parts[1].count <= 2,
               Int(parts[0]) != nil, Int(parts[1]) != nil {
                let minor = parts.remove(at: 1)
                parts[0] += "." + minor
            }
        case "gpt": name = "GPT"
        case "glm": name = "GLM"
        case "deepseek": name = "DeepSeek"
        case "minimax":
            name = "MiniMax"
            if let version = parts.first, version.lowercased().hasPrefix("m"),
               version.dropFirst().first?.isNumber == true {
                parts[0] = String(version.dropFirst())
            }
        case "kimi": name = "Kimi"
        case "qwen": name = "Qwen"
        default:
            guard family.hasPrefix("qwen"), family.dropFirst(4).first?.isNumber == true else { return id }
            name = "Qwen " + family.dropFirst(4)
        }
        return ([name] + parts.map { $0.capitalized }).joined(separator: " ")
    }

    var menuDetails: String { modelDisplayName + "\n" + providerTitle }

    var providerTitle: String {
        if configuration.localProvider == nil, resolvedProviderID == "custom",
           let host = configuration.baseURL.host { return host }
        return providerDisplayName
    }

    var choiceID: ModelChoiceID {
        ModelChoiceID(profileID: id, modelName: configuration.modelName)
    }

    var providerDisplayName: String {
        if let local = configuration.localProvider { return local.title }
        if let preset = ModelProviderPreset.find(resolvedProviderID) {
            return NSLocalizedString(preset.name, comment: "")
        }
        return NSLocalizedString("完全自定义", comment: "")
    }
}

/// A model is scoped to its saved connection, even when two accounts list the same name.
struct ModelChoiceID: Hashable, Sendable {
    var profileID: String
    var modelName: String?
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

    func modelNames(for profile: ModelProfile, localModels: [LocalAIModel]) -> [String] {
        guard let provider = profile.configuration.localProvider else {
            return profile.selectedModels ?? ModelProviderPreset.find(profile.resolvedProviderID)?.models ?? []
        }
        let taken = Set(profiles.filter { $0.id != profile.id && $0.configuration.localProvider == provider }
            .map(\.configuration.modelName))
        let current = profile.configuration.modelName
        let names = localModels.map(\.id).filter { !taken.contains($0) }
        // Keep showing the saved model even if a CLI refresh no longer returns it.
        return names.contains(current) ? names : [current] + names
    }

    func modelChoices(localCatalogs: [LocalAIProvider: LocalAICatalog]) -> [ModelProfile] {
        profiles.flatMap { profile in
            let local = profile.configuration.localProvider.flatMap { localCatalogs[$0] }
            let names = modelNames(for: profile, localModels: local?.models ?? [])
            var seen = Set<String>()
            return (names.isEmpty ? [profile.configuration.modelName] : names).compactMap { name -> ModelProfile? in
                guard !name.isEmpty, seen.insert(name).inserted else { return nil }
                if profile.configuration.localProvider == .antigravity,
                   let model = local?.models.first(where: { $0.id == name }) {
                    var choice = ModelProfile.local(.antigravity, model: model, existing: profile)
                    choice.configuration.capabilities.checkedAt = profile.configuration.capabilities.checkedAt
                    return choice
                }
                var choice = profile
                choice.configuration.modelName = name
                return choice
            }
        }
    }

    /// Resolve against the current catalog, never the capabilities of a menu snapshot.
    mutating func select(_ choice: ModelChoiceID, localCatalogs: [LocalAIProvider: LocalAICatalog]) -> ModelProfile? {
        guard let profile = profiles.first(where: { $0.id == choice.profileID }) else { return nil }
        let local = profile.configuration.localProvider.flatMap { localCatalogs[$0] }
        let name = choice.modelName ?? profile.configuration.modelName
        guard name == profile.configuration.modelName ||
              modelNames(for: profile, localModels: local?.models ?? []).contains(name) else { return nil }
        return switchModel(in: profile, to: name, localModels: local?.models ?? [])
    }

    /// Switch in place so quick actions and Keychain references keep their profile ID.
    mutating func switchModel(in profile: ModelProfile, to name: String, localModels: [LocalAIModel]) -> ModelProfile? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = profiles.firstIndex(where: { $0.id == profile.id }),
              profiles[index].matchesModel(of: profile) else { return nil }
        var updated = profiles[index]
        if name != updated.configuration.modelName {
            let choices = modelNames(for: updated, localModels: localModels)
            guard choices.isEmpty || choices.contains(name) else { return nil }
            if let provider = updated.configuration.localProvider {
                guard let model = localModels.first(where: { $0.id == name }) else { return nil }
                updated = .local(provider, model: model, existing: updated)
            } else {
                updated.configuration.modelName = name
                updated.configuration.capabilities = .init()
                updated.configuration.reasoningEffort = updated.configuration.resolvedEffort(updated.configuration.reasoningEffort)
            }
            profiles[index] = updated
        }
        activeID = updated.id
        return updated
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
    func matchesModel(of other: ModelProfile) -> Bool {
        id == other.id && provider == other.provider &&
        configuration.baseURL == other.configuration.baseURL &&
        configuration.credentialRef == other.configuration.credentialRef &&
        configuration.modelName == other.configuration.modelName
    }

    static func local(_ provider: LocalAIProvider, model: LocalAIModel, existing: ModelProfile? = nil) -> ModelProfile {
        let id = existing?.id ?? UUID().uuidString
        let capabilities = ModelCapabilities(text: .available, image: model.images ? .available : .unavailable,
            tools: provider == .codex || provider == .claude || provider == .antigravity ? .available : .unavailable, checkedAt: Date())
        var cfg = ModelConfiguration(baseURL: URL(string: "asky-local://" + provider.rawValue)!,
                                     modelName: model.id, credentialRef: "local-" + id,
                                     capabilities: capabilities, reasoningEffort: model.preferred)
        cfg.localProvider = provider
        cfg.localEfforts = model.efforts
        cfg.reasoningEffort = cfg.resolvedEffort(existing?.configuration.reasoningEffort)
        return ModelProfile(id: id, provider: provider.rawValue, configuration: cfg)
    }
}
