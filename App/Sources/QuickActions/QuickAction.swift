import Contracts
import Foundation

struct QuickAction: Codable, Equatable, Identifiable, Sendable {
    enum Preset: String, Codable, CaseIterable, Sendable {
        case grammar, rewrite, translate, summarize

        var title: String {
            switch self {
            case .grammar: L10n.text("修正语法", table: .quickActions)
            case .rewrite: L10n.text("改写", table: .quickActions)
            case .translate: L10n.text("翻译", table: .quickActions)
            case .summarize: L10n.text("总结", table: .quickActions)
            }
        }

        var prompt: String {
            switch self {
            case .grammar: L10n.text("只修正拼写、语法和标点错误，保留原文的语言、语气和排版", table: .quickActions)
            case .rewrite: L10n.text("改写原文，让表达更清晰自然，保持原意、语言和语气，不添加新信息", table: .quickActions)
            case .summarize: L10n.text("用原文的语言简明概括核心结论和关键事实", table: .quickActions)
            case .translate: ""
            }
        }
    }

    var id = UUID().uuidString
    var preset: Preset?
    var name = ""
    var prompt = ""
    var alias = ""
    var shortcut: LauncherActionShortcut?
    // Kept in the serialized record for older clients. Only the feature switch gates execution.
    var enabled = true
    var replace = false
    var profileID = ""
    var modelName: String?
    var modelChoice: ModelChoiceID {
        get { ModelChoiceID(profileID: profileID, modelName: modelName) }
        set { profileID = newValue.profileID; modelName = newValue.modelName }
    }

    var title: String { preset?.title ?? name }
    var instructions: String { prompt.isEmpty ? preset?.prompt ?? "" : prompt }
    var replacesSelection: Bool { replace && preset != .summarize }
    var isValid: Bool {
        !id.isEmpty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (preset == .translate || !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

struct QuickActionSettings: Codable, Equatable, Sendable {
    var enabled = true
    var actions = QuickAction.Preset.allCases.map {
        QuickAction(id: $0.rawValue, preset: $0, replace: $0 == .grammar)
    }
    private(set) var deletedIDs: Set<String>?
    var profileID = ""
    var modelName: String?
    var modelChoice: ModelChoiceID {
        get { ModelChoiceID(profileID: profileID, modelName: modelName) }
        set { profileID = newValue.profileID; modelName = newValue.modelName }
    }
    var effort: ReasoningEffort?
    var language = ""
    var useAppleTranslation: Bool = {
        if #available(macOS 26, *) { return true }
        return false
    }()

    func active(_ id: String) -> QuickAction? {
        guard enabled else { return nil }
        return actions.first { $0.id == id && $0.isValid }
    }

    mutating func update(_ id: String, _ change: (inout QuickAction) -> Void) {
        guard let index = actions.firstIndex(where: { $0.id == id }) else { return }
        change(&actions[index])
    }

    mutating func delete(_ id: String) {
        guard actions.contains(where: { $0.id == id }) else { return }
        applyDeletions([id])
    }

    /// Deletion wins over older copies during a merge. A full restore replaces the whole snapshot.
    mutating func applyDeletions(_ ids: Set<String>) {
        let removed = (deletedIDs ?? []).union(ids)
        guard !removed.isEmpty else { return }
        deletedIDs = removed
        actions.removeAll { removed.contains($0.id) }
    }

    func modelChoice(for action: QuickAction) -> ModelChoiceID {
        action.profileID.isEmpty ? modelChoice : action.modelChoice
    }

    /// Older explicit choices only stored a profile ID, when each profile had one model.
    mutating func preserveLegacyChoices(for profile: ModelProfile) {
        if profileID == profile.id, modelName == nil { modelName = profile.configuration.modelName }
        for index in actions.indices where actions[index].profileID == profile.id && actions[index].modelName == nil {
            actions[index].modelName = profile.configuration.modelName
        }
    }

    var targetLanguage: String {
        language.isEmpty ? Locale.current.language.minimalIdentifier : language
    }
}
