import Foundation
import ToolService

/// Whitelisted, secret-free custom model provider configuration eligible for iCloud sync.
/// Never contains API keys or local-only provider descriptors.
public struct SyncedModelProvider: Codable, Equatable, Hashable, Identifiable, Sendable {
    private static let sensitiveQueryKeys: Set<String> = [
        "key", "api_key", "apikey", "api-key", "access_token", "token", "password", "auth"
    ]

    public var id: String
    public var provider: String
    public var baseURL: String
    public var modelName: String
    public var selectedModels: [String]
    public var reasoningEffortRaw: String?

    public init(
        id: String,
        provider: String,
        baseURL: String,
        modelName: String,
        selectedModels: [String] = [],
        reasoningEffortRaw: String? = nil
    ) {
        self.id = id
        self.provider = provider
        self.baseURL = Self.sanitizedURLString(baseURL)
        self.modelName = modelName
        self.selectedModels = selectedModels
        self.reasoningEffortRaw = reasoningEffortRaw
    }

    public var sanitized: SyncedModelProvider {
        var copy = self
        copy.baseURL = Self.sanitizedURLString(baseURL)
        return copy
    }

    /// Strips embedded credentials (`user:password@`) and sensitive query parameters from a URL string.
    public static func sanitizedURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        components.user = nil
        components.password = nil
        if let items = components.queryItems {
            let filtered = items.filter { item in
                !sensitiveQueryKeys.contains(item.name.lowercased())
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        return components.string ?? trimmed
    }
}

/// Only the output preference and removal of a known record travel between devices.
public enum SyncedQuickActionState: String, Codable, Sendable {
    case preview, replace, deleted
}

/// Strictly whitelisted general preferences eligible for cross-device iCloud sync.
/// Machine-local paths (`terminalWorkingDirectory`, `fileScopes`, `excludedDirectories`,
/// `generatedFilesDirectory`, `screenshotSaveDirectoryPath`, `notesFolders`,
/// `chromeBookmarkFolderAccess`), window geometry, OS permissions, clipboard history,
/// and Keychain secrets are intentionally excluded.
public struct SyncedGeneralSettingsPayload: Codable, Equatable, Sendable {
    // Appearance & language
    public var appearance: String?
    public var brandColor: String?
    public var voiceModel: VoiceModelSettings?
    public var voiceGlowStyleRaw: String?
    public var liquidGlass: Bool?
    public var languageRaw: String?
    public var agentAvatar: String?

    // Launcher general behavior
    public var launcherWindowModeRaw: String?
    public var launcherPopToRootBehaviorRaw: String?
    public var showFilesInRootSearch: Bool?
    public var folderBackspaceBehaviorRaw: String?
    public var defaultCurrencyCode: String?
    public var defaultTimeZoneIdentifier: String?
    public var useNumberGroupingSeparator: Bool?
    public var screenColorFormatRaw: String?
    public var browserSearchEnabled: Bool?
    public var colorPickerEnabled: Bool?
    public var contactsEnabled: Bool?

    // AI general switches & prompt preferences
    public var memoryExtractionPaused: Bool?
    public var backgroundAI: Bool?
    public var webSearchEnabled: Bool?
    public var proactiveReminders: Bool?
    public var agentReplyNotifications: Bool?
    public var approvalModeRaw: String?
    public var agentPromptStyleID: String?
    public var agentCustomInstructions: String?
    public var quickActionStates: [String: SyncedQuickActionState]?

    // Retention settings
    public var conversationRetentionDays: Int?
    public var calculatorHistoryRetentionDays: Int?
    public var clipboardRetentionHours: Int?

    // Clipboard switches & exclusion list (never clipboard history)
    public var clipboardEnabled: Bool?
    public var clipboardExcludedApps: [String]?

    // Snippets & Notepad feature switches
    public var snippetsEnabled: Bool?
    public var snippetAutoExpandEnabled: Bool?
    public var snippetLayoutSettings: [String: String]?
    public var notepadEnabled: Bool?
    public var showNotepadMenuBarIcon: Bool?

    // Secret-free custom model providers
    public var modelProviders: [SyncedModelProvider]
    public var activeModelProviderID: String?

    public var updatedAt: Date

    public init(
        appearance: String? = nil,
        brandColor: String? = nil,
        voiceModel: VoiceModelSettings? = nil,
        voiceGlowStyleRaw: String? = nil,
        liquidGlass: Bool? = nil,
        languageRaw: String? = nil,
        agentAvatar: String? = nil,
        launcherWindowModeRaw: String? = nil,
        launcherPopToRootBehaviorRaw: String? = nil,
        showFilesInRootSearch: Bool? = nil,
        folderBackspaceBehaviorRaw: String? = nil,
        defaultCurrencyCode: String? = nil,
        defaultTimeZoneIdentifier: String? = nil,
        useNumberGroupingSeparator: Bool? = nil,
        screenColorFormatRaw: String? = nil,
        browserSearchEnabled: Bool? = nil,
        colorPickerEnabled: Bool? = nil,
        contactsEnabled: Bool? = nil,
        memoryExtractionPaused: Bool? = nil,
        backgroundAI: Bool? = nil,
        webSearchEnabled: Bool? = nil,
        proactiveReminders: Bool? = nil,
        agentReplyNotifications: Bool? = nil,
        approvalModeRaw: String? = nil,
        agentPromptStyleID: String? = nil,
        agentCustomInstructions: String? = nil,
        quickActionStates: [String: SyncedQuickActionState]? = nil,
        conversationRetentionDays: Int? = nil,
        calculatorHistoryRetentionDays: Int? = nil,
        clipboardRetentionHours: Int? = nil,
        clipboardEnabled: Bool? = nil,
        clipboardExcludedApps: [String]? = nil,
        snippetsEnabled: Bool? = nil,
        snippetAutoExpandEnabled: Bool? = nil,
        snippetLayoutSettings: [String: String]? = nil,
        notepadEnabled: Bool? = nil,
        showNotepadMenuBarIcon: Bool? = nil,
        modelProviders: [SyncedModelProvider] = [],
        activeModelProviderID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.appearance = appearance
        self.brandColor = brandColor
        self.voiceModel = voiceModel
        self.voiceGlowStyleRaw = voiceGlowStyleRaw
        self.liquidGlass = liquidGlass
        self.languageRaw = languageRaw
        self.agentAvatar = agentAvatar
        self.launcherWindowModeRaw = launcherWindowModeRaw
        self.launcherPopToRootBehaviorRaw = launcherPopToRootBehaviorRaw
        self.showFilesInRootSearch = showFilesInRootSearch
        self.folderBackspaceBehaviorRaw = folderBackspaceBehaviorRaw
        self.defaultCurrencyCode = defaultCurrencyCode
        self.defaultTimeZoneIdentifier = defaultTimeZoneIdentifier
        self.useNumberGroupingSeparator = useNumberGroupingSeparator
        self.screenColorFormatRaw = screenColorFormatRaw
        self.browserSearchEnabled = browserSearchEnabled
        self.colorPickerEnabled = colorPickerEnabled
        self.contactsEnabled = contactsEnabled
        self.memoryExtractionPaused = memoryExtractionPaused
        self.backgroundAI = backgroundAI
        self.webSearchEnabled = webSearchEnabled
        self.proactiveReminders = proactiveReminders
        self.agentReplyNotifications = agentReplyNotifications
        self.approvalModeRaw = approvalModeRaw
        self.agentPromptStyleID = agentPromptStyleID
        self.agentCustomInstructions = agentCustomInstructions
        self.quickActionStates = quickActionStates
        self.conversationRetentionDays = conversationRetentionDays
        self.calculatorHistoryRetentionDays = calculatorHistoryRetentionDays
        self.clipboardRetentionHours = clipboardRetentionHours
        self.clipboardEnabled = clipboardEnabled
        self.clipboardExcludedApps = clipboardExcludedApps
        self.snippetsEnabled = snippetsEnabled
        self.snippetAutoExpandEnabled = snippetAutoExpandEnabled
        self.snippetLayoutSettings = snippetLayoutSettings
        self.notepadEnabled = notepadEnabled
        self.showNotepadMenuBarIcon = showNotepadMenuBarIcon
        self.modelProviders = modelProviders.map(\.sanitized)
        self.activeModelProviderID = activeModelProviderID
        self.updatedAt = updatedAt
    }

    public var sanitized: SyncedGeneralSettingsPayload {
        var copy = self
        copy.modelProviders = modelProviders.map(\.sanitized)
        return copy
    }

    /// Deterministic SHA-256 hash over all whitelisted setting values (excluding `updatedAt`).
    public func canonicalContentHash() -> String {
        var normalized = self.sanitized
        normalized.updatedAt = Date(timeIntervalSince1970: 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(normalized)) ?? Data()
        return CloudSyncHasher.sha256Hex(data)
    }
}

/// Host bridge implemented by the App layer to export and apply whitelisted general settings.
public protocol CloudSyncSettingsBridge: Sendable {
    func exportWhitelistedSettings() async -> SyncedGeneralSettingsPayload?
    func applyWhitelistedSettings(_ payload: SyncedGeneralSettingsPayload) async throws
}
