import Adapters
import AgentHost
import Contracts
import DirectActions
import Foundation
import LocalStore
import MCPGateway
import Router
import ToolService

/// Portable, non-secret projection of `AppSettings`.
/// Intentionally omits machine-bound security-scoped bookmarks (`chromeBookmarkFolderAccess`).
struct BackupAppSettings: Codable, Equatable, Sendable {
    var enabledSources: Set<DataSourceID>
    var fileScopes: [String]
    var excludedDirectories: [String]
    var respectGitignore: Bool?
    var fileIndexProtection: FileIndexProtection?
    var notesFolders: [NotesFolder]
    var clipboardEnabled: Bool
    var conversationRetentionDays: Int?
    var calculatorHistoryRetentionDays: Int?
    var clipboardRetentionHours: Int?
    var clipboardExcludedApps: [String]
    var terminalApplicationID: String?
    var terminalWorkingDirectory: String
    var terminalKeyword: String?
    var memoryExtractionPaused: Bool
    var backgroundAI: Bool
    var webSearchEnabled: Bool?
    var proactiveReminders: Bool
    var agentReplyNotifications: Bool?
    var advisorReadsMessages: Bool?
    var messagesLookbackDays: Int?
    var approvalMode: ApprovalMode?
    var agentPromptStyleID: String?
    var agentCustomInstructions: String?
    var agentSystemPrompt: String?
    var generatedFilesDirectory: String?

    init(from settings: AppSettings) {
        enabledSources = settings.enabledSources
        fileScopes = settings.fileScopes
        excludedDirectories = settings.excludedDirectories
        fileIndexProtection = settings.fileIndexProtection
        respectGitignore = settings.respectGitignore
        notesFolders = settings.notesFolders
        clipboardEnabled = settings.clipboardEnabled
        conversationRetentionDays = settings.conversationRetentionDays
        calculatorHistoryRetentionDays = settings.calculatorHistoryRetentionDays
        clipboardRetentionHours = settings.clipboardRetentionHours
        clipboardExcludedApps = settings.clipboardExcludedApps
        terminalApplicationID = settings.terminalApplicationID
        terminalWorkingDirectory = settings.terminalWorkingDirectory
        terminalKeyword = settings.terminalKeyword
        memoryExtractionPaused = settings.memoryExtractionPaused
        backgroundAI = settings.backgroundAI
        webSearchEnabled = settings.webSearchEnabled
        proactiveReminders = settings.proactiveReminders
        agentReplyNotifications = settings.agentReplyNotifications
        advisorReadsMessages = settings.advisorReadsMessages
        messagesLookbackDays = settings.messagesLookbackDays
        approvalMode = settings.approvalMode
        agentPromptStyleID = settings.agentPromptStyleID
        agentCustomInstructions = settings.agentCustomInstructions
        agentSystemPrompt = settings.agentSystemPrompt
        generatedFilesDirectory = settings.generatedFilesDirectory
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        enabledSources = try c.decodeIfPresent(Set<DataSourceID>.self, forKey: .enabledSources) ?? d.enabledSources
        fileScopes = try c.decodeIfPresent([String].self, forKey: .fileScopes) ?? d.fileScopes
        excludedDirectories = try c.decodeIfPresent([String].self, forKey: .excludedDirectories) ?? d.excludedDirectories
        fileIndexProtection = try c.decodeIfPresent(FileIndexProtection.self, forKey: .fileIndexProtection)
        respectGitignore = try c.decodeIfPresent(Bool.self, forKey: .respectGitignore)
        notesFolders = try c.decodeIfPresent([NotesFolder].self, forKey: .notesFolders) ?? d.notesFolders
        clipboardEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardEnabled) ?? d.clipboardEnabled
        conversationRetentionDays = try c.decodeIfPresent(Int.self, forKey: .conversationRetentionDays)
        calculatorHistoryRetentionDays = try c.decodeIfPresent(Int.self, forKey: .calculatorHistoryRetentionDays)
        clipboardRetentionHours = try c.decodeIfPresent(Int.self, forKey: .clipboardRetentionHours)
        clipboardExcludedApps = try c.decodeIfPresent([String].self, forKey: .clipboardExcludedApps) ?? d.clipboardExcludedApps
        terminalApplicationID = try c.decodeIfPresent(String.self, forKey: .terminalApplicationID)
        terminalWorkingDirectory = try c.decodeIfPresent(String.self, forKey: .terminalWorkingDirectory) ?? d.terminalWorkingDirectory
        terminalKeyword = try c.decodeIfPresent(String.self, forKey: .terminalKeyword)
        memoryExtractionPaused = try c.decodeIfPresent(Bool.self, forKey: .memoryExtractionPaused) ?? d.memoryExtractionPaused
        backgroundAI = try c.decodeIfPresent(Bool.self, forKey: .backgroundAI) ?? d.backgroundAI
        webSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .webSearchEnabled)
        proactiveReminders = try c.decodeIfPresent(Bool.self, forKey: .proactiveReminders) ?? d.proactiveReminders
        agentReplyNotifications = try c.decodeIfPresent(Bool.self, forKey: .agentReplyNotifications)
        advisorReadsMessages = try c.decodeIfPresent(Bool.self, forKey: .advisorReadsMessages)
        messagesLookbackDays = try c.decodeIfPresent(Int.self, forKey: .messagesLookbackDays)
        approvalMode = try c.decodeIfPresent(ApprovalMode.self, forKey: .approvalMode)
        agentPromptStyleID = try c.decodeIfPresent(String.self, forKey: .agentPromptStyleID)
        agentCustomInstructions = try c.decodeIfPresent(String.self, forKey: .agentCustomInstructions)
        agentSystemPrompt = try c.decodeIfPresent(String.self, forKey: .agentSystemPrompt)
        generatedFilesDirectory = try c.decodeIfPresent(String.self, forKey: .generatedFilesDirectory)
    }

    func toAppSettings(preservingLocalBookmarkAccess localBookmarkAccess: Data?) -> AppSettings {
        var result = AppSettings()
        result.enabledSources = enabledSources
        result.fileScopes = fileScopes
        result.excludedDirectories = excludedDirectories
        result.fileIndexProtection = fileIndexProtection
        result.respectGitignore = respectGitignore
        result.notesFolders = notesFolders
        result.chromeBookmarkFolderAccess = localBookmarkAccess
        result.clipboardEnabled = clipboardEnabled
        result.conversationRetentionDays = conversationRetentionDays
        result.calculatorHistoryRetentionDays = calculatorHistoryRetentionDays
        result.clipboardRetentionHours = clipboardRetentionHours
        result.clipboardExcludedApps = clipboardExcludedApps
        result.terminalApplicationID = terminalApplicationID
        result.terminalWorkingDirectory = terminalWorkingDirectory
        result.terminalKeyword = terminalKeyword
        result.memoryExtractionPaused = memoryExtractionPaused
        result.backgroundAI = backgroundAI
        result.webSearchEnabled = webSearchEnabled
        result.proactiveReminders = proactiveReminders
        result.agentReplyNotifications = agentReplyNotifications
        result.advisorReadsMessages = advisorReadsMessages
        result.messagesLookbackDays = messagesLookbackDays
        result.approvalMode = approvalMode
        result.agentPromptStyleID = agentPromptStyleID
        result.agentCustomInstructions = agentCustomInstructions
        result.agentSystemPrompt = agentSystemPrompt
        result.generatedFilesDirectory = generatedFilesDirectory
        return result
    }
}

/// Non-secret model service metadata. Never contains Keychain API keys or credential account tokens.
struct BackupModelProfile: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var provider: String
    var baseURL: String
    var modelName: String
    var selectedModels: [String]?
    var reasoningEffort: ReasoningEffort?
    var capabilities: ModelCapabilities

    init(
        id: String,
        provider: String,
        baseURL: String,
        modelName: String,
        reasoningEffort: ReasoningEffort? = nil,
        capabilities: ModelCapabilities = .init()
    ) {
        self.id = id
        self.provider = provider
        self.baseURL = baseURL
        self.modelName = modelName
        self.reasoningEffort = reasoningEffort
        self.capabilities = capabilities
    }

    init(from profile: ModelProfile) {
        id = profile.id
        provider = profile.provider
        baseURL = Self.sanitizedURLString(profile.configuration.baseURL)
        modelName = profile.configuration.modelName
        selectedModels = profile.selectedModels
        reasoningEffort = profile.configuration.reasoningEffort
        capabilities = profile.configuration.capabilities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decode(String.self, forKey: .provider)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        modelName = try c.decode(String.self, forKey: .modelName)
        selectedModels = try c.decodeIfPresent([String].self, forKey: .selectedModels)
        reasoningEffort = try c.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort)
        capabilities = try c.decodeIfPresent(ModelCapabilities.self, forKey: .capabilities) ?? .init()
    }

    /// Strips any accidental userinfo credentials from a base URL before writing to disk.
    static func sanitizedURLString(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.user = nil
        components.password = nil
        components.fragment = nil
        let credentials: Set<String> = ["key", "api_key", "apikey", "api-key", "access_token", "token", "password", "auth"]
        if let items = components.queryItems {
            let safe = items.filter { !credentials.contains($0.name.lowercased()) }
            components.queryItems = safe.isEmpty ? nil : safe
        }
        return components.string ?? url.absoluteString
    }
}

struct BackupModelProfileCatalog: Codable, Equatable, Sendable {
    var profiles: [BackupModelProfile]
    var activeID: String?

    init(profiles: [BackupModelProfile] = [], activeID: String? = nil) {
        self.profiles = profiles
        self.activeID = activeID
    }

    init(from catalog: ModelProfileCatalog) {
        profiles = catalog.profiles.filter { $0.configuration.localProvider == nil }.map(BackupModelProfile.init(from:))
        activeID = catalog.activeProfile?.configuration.localProvider == nil ? catalog.activeID : nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([BackupModelProfile].self, forKey: .profiles) ?? []
        activeID = try c.decodeIfPresent(String.self, forKey: .activeID)
    }
}

/// A single field map controls both what leaves the Mac and what a restore may change.
enum BackupSection: String, Codable, CaseIterable, Identifiable, Sendable {
    case general, clipboard, snippets, quicklinks, scriptCommands, commands, windows
    case search, calculator, terminal, sources, agent, models, mcp

    static let all = Set(allCases)
    /// Script Commands retired in #180 / PR #199. Backups written by older builds still decode and
    /// import it, and rollback snapshots still carry it, but the export picker must not offer a
    /// section the app can no longer show.
    static let retired: Set<BackupSection> = [.scriptCommands]
    /// Every section a user may tick when exporting, in `allCases` order.
    static let exportable: [BackupSection] = allCases.filter { !retired.contains($0) }
    static let exportableAll = Set(exportable)
    var id: Self { self }

    var tab: SettingsTab {
        switch self {
        case .general: .general
        case .clipboard: .clipboard
        case .snippets: .snippets
        case .scriptCommands: .scriptCommands
        case .quicklinks: .quicklinks
        case .commands: .builtIn
        case .windows: .windows
        case .search: .search
        case .calculator: .calculator
        case .terminal: .terminal
        case .sources: .dataAndMCP
        case .mcp: .mcp
        case .agent: .agent
        case .models: .model
        }
    }

    var title: String {
        switch self {
        case .general: L10n.text("设置与快捷键")
        case .clipboard: L10n.text("剪贴板设置")
        case .commands: L10n.text("指令与别名")
        default: tab.title
        }
    }

    var settingsKeys: Set<String> {
        switch self {
        case .calculator: ["calculatorHistoryRetentionDays"]
        case .clipboard: ["clipboardEnabled", "clipboardRetentionHours", "clipboardExcludedApps"]
        case .search: ["fileScopes", "excludedDirectories", "respectGitignore", "fileIndexProtection"]
        case .terminal: ["terminalApplicationID", "terminalWorkingDirectory", "terminalKeyword"]
        case .sources: ["enabledSources", "notesFolders", "webSearchEnabled", "advisorReadsMessages", "messagesLookbackDays"]
        case .agent: ["conversationRetentionDays", "memoryExtractionPaused", "backgroundAI", "proactiveReminders",
                      "agentReplyNotifications", "approvalMode", "agentPromptStyleID", "agentCustomInstructions", "agentSystemPrompt", "generatedFilesDirectory"]
        default: []
        }
    }

    var preferenceKeys: Set<String> {
        switch self {
        case .general:
            ["launcherWindowMode", "launcherPopToRootBehavior", "launcherInputSourceID", "brandColor", "appearance", "showMenuBarIcon", "showDockIcon", "liquidGlass",
             "automaticUpdates", "language", "hotKeyCode", "hotKeyModifiers", "hotKeyLabel", "windowSearchHotKeyCode",
             "windowSearchHotKeyModifiers", "windowSearchHotKeyLabel", "clipboardHotKeyCode", "clipboardHotKeyModifiers",
             "clipboardHotKeyLabel", "agentHotKeyCode", "agentHotKeyModifiers", "agentHotKeyLabel", "revealInFinderHotKey",
             "voiceModel", "voiceInputEnabled", "voiceInputHotKey", "voiceGlowStyle", "copyPathHotKey", "localShortcuts", "menuSearchHotKey"]
        case .commands:
            ["aliases", "contactsEnabled", "pluginHotKeys", "pluginsEnabled", "pluginsHotKey", "applicationHotKeys", "applicationHotKeyMode", "addedApplicationPaths", "hiddenApplicationPaths", "hiddenShortcutNames", "commandKeywords", "searchCommandHotKeys",
             "disabledBuiltInCommands", "disabledSearchCommands", "disabledRecords", "screenColorFormat", "colorPickerEnabled", "browserSearchEnabled",
             "screenshotBeautifySettings", "screenshotEnabled", "screenshotExportFormat", "screenshotSaveDirectoryPath", "screenshotDefaultAction",
             "screenshotIncludeWindowShadow", "screenshotIncludeCursor", "screenshotShowPreviewOverlay",
             "screenshotPreviewPosition", "screenshotPreviewAutoDismissSeconds",
             "systemActionsEnabled", "showSystemActionsMenuBarIcon", "systemActionsMenuBarItems", "disabledSystemActions", "systemActionAliases", "systemActionsHotKey", "systemActionHotKeys",
             "systemActionConfirmationOverrides", "systemActionVolumeStep", "systemActionExcludedApps", "systemActionEjectScope", "systemActionsNowPlayingEnabled",
             "systemSettingsEnabled", "disabledSystemSettings", "systemSettingAliases", "systemSettingHotKeys", "systemSettingsHotKey",
             "settingsPageAliases", "settingsPageHotKeys", "disabledSettingsPageCommands",
             "notepadEnabled", "showNotepadMenuBarIcon", "notepadHotKey"]
        case .windows:
            ["windowManagementEnabled", "windowDragSnapEnabled", "windowManagementShowInLauncher", "windowGap", "windowScreenGap", "windowCycleMode",
             "windowWrapsDisplays", "windowKeepsProportions", "windowMoveCreatesSpace", "windowCommandHotKeys", "windowShortcutPreset", "disabledWindowCommands",
             "windowCommandAliases", "windowRooms", "windowManagementHotKey"]
        case .scriptCommands: ["scriptAliases", "scriptHotKeys"]
        case .quicklinks: ["quicklinks", "quicklinkHotKeys"]
        case .terminal: ["terminalEnabled", "terminalHotKey"]
        case .snippets: ["snippetsEnabled", "snippetLayoutSettings", "snippetHotKeys", "snippetAutoExpandEnabled", "snippetsHotKey", "snippetCreateHotKey", "snippetManageHotKey"]
        case .clipboard: []
        case .search: ["fileSearchEnabled", "folderBackspaceBehavior", "showFilesInRootSearch"]
        case .calculator: ["defaultCurrencyCode", "defaultTimeZoneIdentifier", "useNumberGroupingSeparator", "calculationHotKeys"]
        case .agent: ["quickActions", "agentAvatar", "customAgentAvatar"]
        case .models: ["provider"]
        default: []
        }
    }
}

private extension Set where Element == BackupSection {
    var settingsKeys: Set<String> { Set<String>(flatMap(\.settingsKeys)) }
    var preferenceKeys: Set<String> { Set<String>(flatMap(\.preferenceKeys)) }
}

/// Only portable application metadata. No credentials, capabilities or write grants.
struct BackupMCPApplication: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let appPath: String?
    let bundleIdentifier: String?

    init?(_ instance: MCPInstance) {
        guard MCPClientPreset.match(instanceName: instance.name) == nil else { return nil }
        id = instance.id
        name = instance.name
        appPath = instance.appPath
        bundleIdentifier = instance.bundleIdentifier
    }
}

/// Versioned, readable JSON configuration backup covering all portable non-secret Asky settings.
struct AskyConfigurationBackup: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2
    static let maxImportFileBytes = 10 * 1024 * 1024

    var schemaVersion: Int
    // In older exports the window and action flags were dormant plugin-era preferences.
    var includesBuiltInSwitches: Bool? = true
    var includesSearchFeatureSwitches: Bool? = true
    var includesContactsFeatureSwitch: Bool? = true
    var includesPluginFeatureSwitch: Bool? = true
    var includesNotepadFeatureSwitch: Bool? = true
    // Version 1 is the original complete backup. Older builds must reject partial files.
    var sections: Set<BackupSection>?
    var availableSections: Set<BackupSection> {
        sections ?? (mcpApplications == nil ? BackupSection.all.subtracting([.mcp]) : BackupSection.all)
    }
    var webSearchBrowserID: String?
    var mcpApplications: [BackupMCPApplication]?
    var exportedAt: Date
    var appVersion: String
    var appSettings: BackupAppSettings
    var preferences: SettingsPreferences
    var snippets: [Snippet]
    var scriptCommands: [ScriptCommand]?
    var modelProfiles: BackupModelProfileCatalog
    var aiCapabilities: AICapabilitySettings?

    init(
        schemaVersion: Int = 1,
        exportedAt: Date = Date(),
        appVersion: String,
        appSettings: BackupAppSettings,
        preferences: SettingsPreferences,
        snippets: [Snippet],
        scriptCommands: [ScriptCommand]? = [],
        modelProfiles: BackupModelProfileCatalog,
        aiCapabilities: AICapabilitySettings? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.appSettings = appSettings
        self.preferences = preferences
        self.snippets = snippets
        self.scriptCommands = scriptCommands
        self.modelProfiles = modelProfiles
        self.aiCapabilities = aiCapabilities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        includesSearchFeatureSwitches = try c.decodeIfPresent(Bool.self, forKey: .includesSearchFeatureSwitches)
        includesBuiltInSwitches = try c.decodeIfPresent(Bool.self, forKey: .includesBuiltInSwitches)
        includesContactsFeatureSwitch = try c.decodeIfPresent(Bool.self, forKey: .includesContactsFeatureSwitch)
        includesPluginFeatureSwitch = try c.decodeIfPresent(Bool.self, forKey: .includesPluginFeatureSwitch)
        includesNotepadFeatureSwitch = try c.decodeIfPresent(Bool.self, forKey: .includesNotepadFeatureSwitch)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        if schemaVersion == 2 {
            let list = try c.decode([BackupSection].self, forKey: .sections)
            sections = Set(list)
            guard !list.isEmpty, sections?.count == list.count else {
                throw ConfigurationBackupError.invalidValue("sections")
            }
        }
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date(timeIntervalSince1970: 0)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        appSettings = try c.decode(BackupAppSettings.self, forKey: .appSettings)
        preferences = try c.decode(SettingsPreferences.self, forKey: .preferences)
        webSearchBrowserID = try c.decodeIfPresent(String.self, forKey: .webSearchBrowserID)
        mcpApplications = try c.decodeIfPresent([BackupMCPApplication].self, forKey: .mcpApplications)
        scriptCommands = try c.decodeIfPresent([ScriptCommand].self, forKey: .scriptCommands)
        snippets = try c.decodeIfPresent([Snippet].self, forKey: .snippets) ?? []
        enum LegacyKey: String, CodingKey { case capabilities = "ai.capabilities" }
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
        aiCapabilities = try c.decodeIfPresent(AICapabilitySettings.self, forKey: .aiCapabilities)
            ?? legacy.decodeIfPresent(AICapabilitySettings.self, forKey: .capabilities)
        modelProfiles = try c.decodeIfPresent(BackupModelProfileCatalog.self, forKey: .modelProfiles) ?? BackupModelProfileCatalog()
    }
}

enum ConfigurationImportMode: String, CaseIterable, Identifiable, Sendable {
    case replace
    case merge

    var id: String { rawValue }
}

struct ConfigurationBackupSummaryItem: Identifiable, Equatable, Sendable {
    let id: BackupSection
    let detail: String
}

struct ConfigurationImportPreview: Equatable, Sendable {
    let sourceFileName: String
    let backup: AskyConfigurationBackup
    let summaryItems: [ConfigurationBackupSummaryItem]
    let languageWillChange: Bool
}

struct ConfigurationImportResult: Equatable, Sendable {
    let mode: ConfigurationImportMode
    let languageChanged: Bool
    let rollbackSnapshotURL: URL?
}

enum ConfigurationBackupError: LocalizedError, Equatable, Sendable {
    case emptyFile
    case fileTooLarge(maxMegabytes: Int)
    case malformedJSON
    case missingRequiredField(String)
    case invalidSchemaVersion(Int)
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case invalidValue(String)
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return NSLocalizedString("所选配置文件为空，无法导入", comment: "")
        case .fileTooLarge(let maxMB):
            return String(format: NSLocalizedString("配置文件体积超过上限（%d MB），无法导入", comment: ""), maxMB)
        case .malformedJSON:
            return NSLocalizedString("配置文件格式损坏，无法解析为有效 JSON", comment: "")
        case .missingRequiredField(let field):
            return String(format: NSLocalizedString("配置文件缺少必要字段「%@」或类型不正确", comment: ""), field)
        case .invalidSchemaVersion(let version):
            return String(format: NSLocalizedString("配置文件版本号无效（%d）", comment: ""), version)
        case .unsupportedSchemaVersion(let found, let supported):
            return String(
                format: NSLocalizedString("配置文件版本（v%d）高于当前 Asky 支持的最高版本（v%d），请先更新 Asky", comment: ""),
                found,
                supported
            )
        case .invalidValue(let detail):
            return String(format: NSLocalizedString("配置文件内容校验未通过：%@", comment: ""), detail)
        case .persistenceFailed(let detail):
            return String(format: NSLocalizedString("写入配置失败，已自动回滚至导入前状态：%@", comment: ""), detail)
        }
    }
}

enum ConfigurationBackupCodec {
    private static let maxShortStringLength = 512
    static let maxPathLength = 2_048
    private static let maxContentLength = 65_536
    private static let allowedAppearances: Set<String> = ["system", "light", "dark"]

    static func defaultExportFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return "Asky-Settings-\(formatter.string(from: date)).json"
    }

    static func encode(_ backup: AskyConfigurationBackup, sections selection: Set<BackupSection>? = nil) throws -> Data {
        let sections = selection ?? backup.availableSections
        guard !sections.isEmpty, sections.isSubset(of: backup.availableSections) else {
            throw ConfigurationBackupError.invalidValue("sections")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)
        guard sections != BackupSection.all else { return data }
        var root = try object(data)
        root["schemaVersion"] = AskyConfigurationBackup.currentSchemaVersion
        root["sections"] = sections.map(\.rawValue).sorted()
        let settingsKeys = sections.settingsKeys
        let preferenceKeys = sections.preferenceKeys
        root["appSettings"] = (root["appSettings"] as? [String: Any])?.filter { settingsKeys.contains($0.key) }
        root["preferences"] = (root["preferences"] as? [String: Any])?.filter { preferenceKeys.contains($0.key) }
        if !sections.contains(.commands) { root.removeValue(forKey: "webSearchBrowserID") }
        if !sections.contains(.mcp) { root.removeValue(forKey: "mcpApplications") }
        if !sections.contains(.scriptCommands) { root.removeValue(forKey: "scriptCommands") }
        if !sections.contains(.snippets) { root.removeValue(forKey: "snippets") }
        if !sections.contains(.agent) { root.removeValue(forKey: "aiCapabilities") }
        if !sections.contains(.models) { root.removeValue(forKey: "modelProfiles") }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConfigurationBackupError.malformedJSON
        }
        return object
    }

    /// Replace selected keys even when an optional value was nil and therefore absent on disk.
    static func overlay<T: Codable>(_ incoming: T, onto local: T, keys: Set<String>) throws -> T {
        guard !keys.isEmpty else { return local }
        let encoder = JSONEncoder()
        let source = try object(encoder.encode(incoming))
        var target = try object(encoder.encode(local))
        for key in keys { target[key] = source[key] }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: target))
    }

    static func decodeAndValidate(_ data: Data) throws -> AskyConfigurationBackup {
        guard !data.isEmpty else { throw ConfigurationBackupError.emptyFile }
        guard data.count <= AskyConfigurationBackup.maxImportFileBytes else {
            throw ConfigurationBackupError.fileTooLarge(maxMegabytes: AskyConfigurationBackup.maxImportFileBytes / (1024 * 1024))
        }

        guard let root = try? object(data) else {
            throw ConfigurationBackupError.malformedJSON
        }

        guard let versionNumber = root["schemaVersion"] as? NSNumber,
              CFGetTypeID(versionNumber) != CFBooleanGetTypeID(),
              versionNumber.doubleValue.rounded() == versionNumber.doubleValue else {
            throw ConfigurationBackupError.missingRequiredField("schemaVersion")
        }
        let schemaVersion = versionNumber.intValue
        guard schemaVersion >= 1 else {
            throw ConfigurationBackupError.invalidSchemaVersion(schemaVersion)
        }
        guard schemaVersion <= AskyConfigurationBackup.currentSchemaVersion else {
            throw ConfigurationBackupError.unsupportedSchemaVersion(
                found: schemaVersion,
                supported: AskyConfigurationBackup.currentSchemaVersion
            )
        }

        guard root["appSettings"] is [String: Any] else {
            throw ConfigurationBackupError.missingRequiredField("appSettings")
        }
        guard root["preferences"] is [String: Any] else {
            throw ConfigurationBackupError.missingRequiredField("preferences")
        }
        if schemaVersion == 1, root["sections"] != nil {
            throw ConfigurationBackupError.invalidValue("sections")
        }
        if let snippetsRaw = root["snippets"], !(snippetsRaw is [Any]) {
            throw ConfigurationBackupError.missingRequiredField("snippets")
        }
        if let modelsRaw = root["modelProfiles"], !(modelsRaw is [String: Any]) {
            throw ConfigurationBackupError.missingRequiredField("modelProfiles")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup: AskyConfigurationBackup
        do {
            backup = try decoder.decode(AskyConfigurationBackup.self, from: data)
        } catch {
            throw ConfigurationBackupError.malformedJSON
        }

        if schemaVersion == 2 {
            let sections = backup.availableSections
            let settings = root["appSettings"] as? [String: Any] ?? [:]
            let preferences = root["preferences"] as? [String: Any] ?? [:]
            // Codable supplies defaults for old files. A truncated selective backup must not
            // silently turn into a request to clear the corresponding local collections.
            let encoder = JSONEncoder()
            let requiredSettings = try object(encoder.encode(BackupAppSettings(from: AppSettings()))).keys
            // Early v2 command exports omitted plugin shortcuts.
            var requiredPrefs = Set(try object(encoder.encode(SettingsPreferences())).keys)
                .subtracting(["voiceModel", "voiceGlowStyle", "voiceInputEnabled", "voiceInputHotKey", "pluginHotKeys", "pluginsHotKey", "notepadHotKey", "showNotepadMenuBarIcon",
                              "showSystemActionsMenuBarIcon", "systemActionsMenuBarItems",
                              "screenshotBeautifySettings", "screenshotEnabled", "screenshotExportFormat", "screenshotSaveDirectoryPath",
                              "screenshotDefaultAction", "screenshotIncludeWindowShadow", "screenshotIncludeCursor",
                              "screenshotShowPreviewOverlay", "screenshotPreviewPosition", "screenshotPreviewAutoDismissSeconds"])
            if backup.includesSearchFeatureSwitches != true { requiredPrefs.subtract(["colorPickerEnabled", "browserSearchEnabled"]) }
            if backup.includesBuiltInSwitches != true { requiredPrefs.remove("snippetsEnabled") }
            if backup.includesContactsFeatureSwitch != true { requiredPrefs.remove("contactsEnabled") }
            if backup.includesPluginFeatureSwitch != true { requiredPrefs.remove("pluginsEnabled") }
            if backup.includesNotepadFeatureSwitch != true { requiredPrefs.remove("notepadEnabled") }
            for key in sections.settingsKeys.intersection(requiredSettings) where settings[key] == nil || settings[key] is NSNull {
                throw ConfigurationBackupError.missingRequiredField("appSettings." + key)
            }
            for key in sections.preferenceKeys.intersection(requiredPrefs) where preferences[key] == nil || preferences[key] is NSNull {
                throw ConfigurationBackupError.missingRequiredField("preferences." + key)
            }
            if sections.contains(.scriptCommands), backup.scriptCommands == nil {
                throw ConfigurationBackupError.missingRequiredField("scriptCommands")
            }
            if sections.contains(.snippets), root["snippets"] == nil {
                throw ConfigurationBackupError.missingRequiredField("snippets")
            }
            if sections.contains(.models), (root["modelProfiles"] as? [String: Any])?["profiles"] as? [Any] == nil {
                throw ConfigurationBackupError.missingRequiredField("modelProfiles.profiles")
            }
        }
        try validate(backup)
        return backup
    }

    static func validate(_ backup: AskyConfigurationBackup) throws {
        try validateShortString(backup.appVersion, field: "appVersion", allowEmpty: true)
        try validateAppSettings(backup.appSettings)
        try validatePreferences(backup.preferences)
        try validateSnippets(backup.snippets)
        try validateApplicationSelections(backup)
        if let scripts = backup.scriptCommands {
            try validateCollectionCount(scripts.count, field: "scriptCommands")
            let ids = Set(scripts.map { $0.id.uuidString })
            guard ids.count == scripts.count, scripts.allSatisfy(\.isValid),
                  Set(backup.preferences.scriptAliases.keys).isSubset(of: ids),
                  Set(backup.preferences.scriptHotKeys.keys).isSubset(of: ids) else {
                throw ConfigurationBackupError.invalidValue("scriptCommands")
            }
            for item in scripts {
                try validateShortString(item.title, field: "scriptCommands.title", allowEmpty: false)
                try validateContentString(item.script, field: "scriptCommands.script")
            }
            for shortcut in backup.preferences.scriptHotKeys.values {
                try validateCommandShortcut(shortcut, "preferences.scriptHotKeys")
            }
        }
        try validateModelProfiles(backup.modelProfiles)
        if let skills = backup.aiCapabilities {
            try validateCollectionCount(skills.skillDirectories.count, field: "aiCapabilities.skillDirectories")
            for path in skills.skillDirectories {
                try validateSafePath(path, field: "aiCapabilities.skillDirectories")
            }
            try validateStringSet(Set(skills.disabledSkills), field: "aiCapabilities.disabledSkills")
        }
    }

    private static func validateAppSettings(_ settings: BackupAppSettings) throws {
        try validateCollectionCount(settings.fileScopes.count, field: "appSettings.fileScopes")
        for scope in settings.fileScopes {
            try validateSafePath(scope, field: "appSettings.fileScopes")
        }

        try validateCollectionCount(settings.excludedDirectories.count, field: "appSettings.excludedDirectories")
        for dir in settings.excludedDirectories {
            try validateShortString(dir, field: "appSettings.excludedDirectories", allowEmpty: false)
        }

        try validateCollectionCount(settings.notesFolders.count, field: "appSettings.notesFolders")
        for folder in settings.notesFolders {
            try validateShortString(folder.account, field: "appSettings.notesFolders.account", allowEmpty: false)
            try validateShortString(folder.folder, field: "appSettings.notesFolders.folder", allowEmpty: false)
            if let folderID = folder.folderID {
                try validateShortString(folderID, field: "appSettings.notesFolders.folderID", allowEmpty: true)
            }
        }

        try validateCollectionCount(settings.clipboardExcludedApps.count, field: "appSettings.clipboardExcludedApps")
        for bundleID in settings.clipboardExcludedApps {
            try validateShortString(bundleID, field: "appSettings.clipboardExcludedApps", allowEmpty: false)
        }

        if let terminalID = settings.terminalApplicationID {
            try validateShortString(terminalID, field: "appSettings.terminalApplicationID", allowEmpty: true)
        }
        try validateSafePath(settings.terminalWorkingDirectory, field: "appSettings.terminalWorkingDirectory")

        if let keyword = settings.terminalKeyword {
            try validateShortString(keyword, field: "appSettings.terminalKeyword", allowEmpty: false)
            guard LauncherInputState.isValidTerminalKeyword(keyword) else {
                throw ConfigurationBackupError.invalidValue("appSettings.terminalKeyword")
            }
        }

        if let days = settings.conversationRetentionDays, ConversationRetention(rawValue: days) == nil {
            throw ConfigurationBackupError.invalidValue("appSettings.conversationRetentionDays")
        }
        if let days = settings.calculatorHistoryRetentionDays, CalculatorHistoryRetention(rawValue: days) == nil {
            throw ConfigurationBackupError.invalidValue("appSettings.calculatorHistoryRetentionDays")
        }
        if let hours = settings.clipboardRetentionHours, ClipboardRetention(rawValue: hours) == nil {
            throw ConfigurationBackupError.invalidValue("appSettings.clipboardRetentionHours")
        }
        if let lookback = settings.messagesLookbackDays, !AppSettings.messagesLookbackChoices.contains(lookback) {
            throw ConfigurationBackupError.invalidValue("appSettings.messagesLookbackDays")
        }
        if let styleID = settings.agentPromptStyleID, AgentPromptStyle(rawValue: styleID) == nil {
            throw ConfigurationBackupError.invalidValue("appSettings.agentPromptStyleID")
        }
        if let customInstructions = settings.agentCustomInstructions {
            try validateContentString(customInstructions, field: "appSettings.agentCustomInstructions")
        }
        if let legacyPrompt = settings.agentSystemPrompt {
            try validateContentString(legacyPrompt, field: "appSettings.agentSystemPrompt")
        }
        if let outputDir = settings.generatedFilesDirectory,
           !outputDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try validateSafePath(outputDir, field: "appSettings.generatedFilesDirectory")
        }
    }

    static func validatePreferences(_ preferences: SettingsPreferences) throws {
        guard allowedAppearances.contains(preferences.appearance) else {
            throw ConfigurationBackupError.invalidValue("preferences.appearance")
        }
        guard BrandColor(rawValue: preferences.brandColor) != nil else {
            throw ConfigurationBackupError.invalidValue("preferences.brandColor")
        }
        guard AgentAvatar(rawValue: preferences.agentAvatar) != nil ||
              (preferences.agentAvatar == AgentAvatarSelection.customID && preferences.customAgentAvatar != nil) else {
            throw ConfigurationBackupError.invalidValue("preferences.agentAvatar")
        }
        if let id = preferences.launcherInputSourceID {
            try validateShortString(id, field: "preferences.launcherInputSourceID", allowEmpty: false)
        }
        try validateShortString(preferences.provider, field: "preferences.provider", allowEmpty: false)
        try validateShortcutPreferences(preferences)

        try validateCollectionCount(preferences.aliases.count, field: "preferences.aliases")
        for alias in preferences.aliases {
            if let shortcut = alias.hotKey {
                guard alias.kind == "shortcut" else { throw ConfigurationBackupError.invalidValue("preferences.aliases.hotKey") }
                try validateCommandShortcut(shortcut, "preferences.aliases.hotKey")
            }
            try validateShortString(alias.alias, field: "preferences.aliases.alias", allowEmpty: alias.hotKey != nil)
            try validateShortString(alias.kind, field: "preferences.aliases.kind", allowEmpty: false)
            try validateBoundedSingleLine(alias.target, field: "preferences.aliases.target", maxLength: maxPathLength, allowEmpty: false)
            if ["app", "folder", "file"].contains(alias.kind) {
                try validateSafePath(alias.target, field: "preferences.aliases.target")
            }
        }

        try validateCollectionCount(preferences.addedApplicationPaths.count, field: "preferences.addedApplicationPaths")
        for path in preferences.addedApplicationPaths {
            try validateBoundedSingleLine(path, field: "preferences.addedApplicationPaths", maxLength: maxPathLength, allowEmpty: false)
            try validateSafePath(path, field: "preferences.addedApplicationPaths")
        }
        try validateCollectionCount(preferences.applicationHotKeys.count, field: "preferences.applicationHotKeys")
        for (path, shortcut) in preferences.applicationHotKeys {
            try validateBoundedSingleLine(path, field: "preferences.applicationHotKeys.path", maxLength: maxPathLength, allowEmpty: false)
            try validateSafePath(path, field: "preferences.applicationHotKeys.path")
            guard shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else {
                throw ConfigurationBackupError.invalidValue("preferences.applicationHotKeys.shortcut")
            }
            try validateShortString(shortcut.label, field: "preferences.applicationHotKeys.label", allowEmpty: false)
        }

        try validateCollectionCount(preferences.hiddenShortcutNames.count, field: "preferences.hiddenShortcutNames")
        for name in preferences.hiddenShortcutNames {
            try validateBoundedSingleLine(name, field: "preferences.hiddenShortcutNames", maxLength: maxPathLength, allowEmpty: false)
        }

        try validateCollectionCount(preferences.hiddenApplicationPaths.count, field: "preferences.hiddenApplicationPaths")
        for path in preferences.hiddenApplicationPaths {
            try validateBoundedSingleLine(path, field: "preferences.hiddenApplicationPaths", maxLength: maxPathLength, allowEmpty: false)
            try validateSafePath(path, field: "preferences.hiddenApplicationPaths")
        }

        try validateQuicklinks(preferences.quicklinks)

        try validateStringMap(preferences.commandKeywords, field: "preferences.commandKeywords")
        try validateStringMap(preferences.windowCommandAliases, field: "preferences.windowCommandAliases")
        try validateStringMap(preferences.systemActionAliases, field: "preferences.systemActionAliases")
        try validateStringMap(preferences.systemSettingAliases, field: "preferences.systemSettingAliases")
        try validateStringSet(preferences.disabledSystemSettings, field: "preferences.disabledSystemSettings")
        try validateCollectionCount(preferences.systemSettingHotKeys.count, field: "preferences.systemSettingHotKeys")
        for (id, shortcut) in preferences.systemSettingHotKeys {
            guard SystemSettingID(rawValue: id) != nil else {
                throw ConfigurationBackupError.invalidValue("preferences.systemSettingHotKeys.key")
            }
            guard shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else {
                throw ConfigurationBackupError.invalidValue("preferences.systemSettingHotKeys.shortcut")
            }
            try validateShortString(shortcut.label, field: "preferences.systemSettingHotKeys.label", allowEmpty: false)
        }
        try validateStringMap(preferences.settingsPageAliases, field: "preferences.settingsPageAliases")
        try validateStringSet(preferences.disabledSettingsPageCommands, field: "preferences.disabledSettingsPageCommands")
        try validateCollectionCount(preferences.settingsPageHotKeys.count, field: "preferences.settingsPageHotKeys")
        for (id, shortcut) in preferences.settingsPageHotKeys {
            guard SettingsTab(rawValue: id) != nil else {
                throw ConfigurationBackupError.invalidValue("preferences.settingsPageHotKeys.key")
            }
            guard shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else {
                throw ConfigurationBackupError.invalidValue("preferences.settingsPageHotKeys.shortcut")
            }
            try validateShortString(shortcut.label, field: "preferences.settingsPageHotKeys.label", allowEmpty: false)
        }

        try validateStringSet(preferences.disabledBuiltInCommands, field: "preferences.disabledBuiltInCommands")
        try validateCollectionCount(preferences.disabledRecords.count, field: "preferences.disabledRecords")
        for record in preferences.disabledRecords {
            switch record {
            case .snippet(let id), .quickAction(let id):
                try validateShortString(id, field: "preferences.disabledRecords", allowEmpty: false)
            case .script, .quicklink: break
            }
        }
        try validateStringSet(preferences.disabledSearchCommands, field: "preferences.disabledSearchCommands")
        try validateStringSet(preferences.disabledWindowCommands, field: "preferences.disabledWindowCommands")
        try validateStringSet(preferences.disabledSystemActions, field: "preferences.disabledSystemActions")

        try validateCollectionCount(preferences.windowCommandHotKeys.count, field: "preferences.windowCommandHotKeys")
        for (key, shortcut) in preferences.windowCommandHotKeys {
            try validateShortString(key, field: "preferences.windowCommandHotKeys.key", allowEmpty: false)
            try validateShortString(shortcut.label, field: "preferences.windowCommandHotKeys.label", allowEmpty: false)
        }

        let actions = preferences.quickActions.actions
        try validateCollectionCount(actions.count, field: "preferences.quickActions")
        let deleted = preferences.quickActions.deletedIDs ?? []
        try validateStringSet(deleted, field: "preferences.quickActions.deletedIDs")
        guard Set(actions.map(\.id)).count == actions.count, deleted.isDisjoint(with: actions.map(\.id)) else {
            throw ConfigurationBackupError.invalidValue("preferences.quickActions.id")
        }
        for action in actions {
            guard action.isValid else { throw ConfigurationBackupError.invalidValue("preferences.quickActions") }
            try validateShortString(action.id, field: "preferences.quickActions.id", allowEmpty: false)
            try validateShortString(action.name, field: "preferences.quickActions.name", allowEmpty: true)
            try validateShortString(action.alias, field: "preferences.quickActions.alias", allowEmpty: true)
            try validateContentString(action.prompt, field: "preferences.quickActions.prompt")
            if let shortcut = action.shortcut {
                guard shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else {
                    throw ConfigurationBackupError.invalidValue("preferences.quickActions.shortcut")
                }
                try validateShortString(shortcut.label, field: "preferences.quickActions.shortcut", allowEmpty: false)
            }
        }

        try validateCollectionCount(preferences.snippetHotKeys.count, field: "preferences.snippetHotKeys")
        for (key, shortcut) in preferences.snippetHotKeys {
            try validateShortString(key, field: "preferences.snippetHotKeys.key", allowEmpty: false)
            try validateShortString(shortcut.label, field: "preferences.snippetHotKeys.label", allowEmpty: false)
        }

        try validateCollectionCount(preferences.windowRooms.count, field: "preferences.windowRooms")
        for room in preferences.windowRooms {
            if let keyword = room.keyword {
                try validateShortString(keyword, field: "preferences.windowRooms.keyword", allowEmpty: false)
            }
            try validateShortString(room.name, field: "preferences.windowRooms.name", allowEmpty: false)
            try validateShortString(room.iconSymbol, field: "preferences.windowRooms.iconSymbol", allowEmpty: false)
            if let hotKey = room.hotKey {
                try validateShortString(hotKey.label, field: "preferences.windowRooms.hotKey.label", allowEmpty: false)
            }
            guard room.items.count <= 200 else {
                throw ConfigurationBackupError.invalidValue("preferences.windowRooms.items")
            }
            for item in room.items {
                try validateShortString(item.bundleIdentifier, field: "preferences.windowRooms.items.bundleIdentifier", allowEmpty: true)
                try validateShortString(item.applicationName, field: "preferences.windowRooms.items.applicationName", allowEmpty: true)
                if let titleHint = item.windowTitleHint {
                    try validateShortString(titleHint, field: "preferences.windowRooms.items.windowTitleHint", allowEmpty: true)
                }
                if let appPath = item.applicationPath,
                   !appPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try validateSafePath(appPath, field: "preferences.windowRooms.items.applicationPath")
                }
            }
        }
    }

    private static func validateModelProfiles(_ catalog: BackupModelProfileCatalog) throws {
        try validateCollectionCount(catalog.profiles.count, field: "modelProfiles.profiles")
        var seenIDs: Set<String> = []
        for profile in catalog.profiles {
            try validateShortString(profile.id, field: "modelProfiles.id", allowEmpty: false)
            guard seenIDs.insert(profile.id).inserted else {
                throw ConfigurationBackupError.invalidValue("modelProfiles.id")
            }
            try validateShortString(profile.provider, field: "modelProfiles.provider", allowEmpty: false)
            try validateShortString(profile.modelName, field: "modelProfiles.modelName", allowEmpty: false)
            if let names = profile.selectedModels {
                let field = "modelProfiles.selectedModels"
                try validateCollectionCount(names.count, field: field)
                for name in names { try validateShortString(name, field: field, allowEmpty: false) }
                guard names.contains(profile.modelName), names == ModelSelection.unique(names) else {
                    throw ConfigurationBackupError.invalidValue(field)
                }
            }
            try validateBoundedSingleLine(profile.baseURL, field: "modelProfiles.baseURL", maxLength: maxPathLength, allowEmpty: false)
            guard let components = URLComponents(string: profile.baseURL),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil,
                  URL(string: profile.baseURL) != nil else {
                throw ConfigurationBackupError.invalidValue("modelProfiles.baseURL")
            }
        }
        if let activeID = catalog.activeID, !seenIDs.contains(activeID) {
            throw ConfigurationBackupError.invalidValue("modelProfiles.activeID")
        }
    }

    private static func validateStringMap(_ map: [String: String], field: String) throws {
        try validateCollectionCount(map.count, field: field)
        for (key, value) in map {
            try validateShortString(key, field: field, allowEmpty: false)
            try validateShortString(value, field: field, allowEmpty: true)
        }
    }

    static func validateStringSet(_ values: Set<String>, field: String) throws {
        try validateCollectionCount(values.count, field: field)
        for value in values {
            try validateShortString(value, field: field, allowEmpty: false)
        }
    }

    static func validateShortString(_ value: String, field: String, allowEmpty: Bool) throws {
        try validateBoundedSingleLine(value, field: field, maxLength: maxShortStringLength, allowEmpty: allowEmpty)
    }

    static func validateBoundedSingleLine(_ value: String, field: String, maxLength: Int, allowEmpty: Bool) throws {
        if !allowEmpty && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ConfigurationBackupError.invalidValue(field)
        }
        guard value.count <= maxLength else {
            throw ConfigurationBackupError.invalidValue(field)
        }
        guard !containsDisallowedControlCharacters(value, allowNewlines: false) else {
            throw ConfigurationBackupError.invalidValue(field)
        }
    }

    static func validateSafePath(_ path: String, field: String) throws {
        try validateBoundedSingleLine(path, field: field, maxLength: maxPathLength, allowEmpty: false)
        let components = (path as NSString).pathComponents
        guard !components.contains("..") else {
            throw ConfigurationBackupError.invalidValue(field)
        }
    }

    static func validateContentString(_ value: String, field: String) throws {
        guard value.count <= maxContentLength else {
            throw ConfigurationBackupError.invalidValue(field)
        }
        guard !containsDisallowedControlCharacters(value, allowNewlines: true) else {
            throw ConfigurationBackupError.invalidValue(field)
        }
    }

    private static func containsDisallowedControlCharacters(_ string: String, allowNewlines: Bool) -> Bool {
        for scalar in string.unicodeScalars {
            if scalar.value == 0 { return true }
            if scalar.value < 0x20 || scalar.value == 0x7F {
                if allowNewlines && (scalar == "\n" || scalar == "\r" || scalar == "\t") {
                    continue
                }
                return true
            }
        }
        return false
    }
}

@MainActor
enum ConfigurationBackupService {
    static let rollbackSnapshotFileName = "configuration-rollback-snapshot.json"

    static var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    /// Creates a sanitized, non-secret configuration backup from the current `AppModel`.
    /// Never accesses Keychain and never includes machine-bound security bookmarks.
    static func makeBackup(
        from app: AppModel,
        exportedAt: Date = Date(),
        appVersion: String = currentAppVersion
    ) -> AskyConfigurationBackup {
        var backup = AskyConfigurationBackup(
            schemaVersion: 1,
            exportedAt: exportedAt,
            appVersion: appVersion,
            appSettings: BackupAppSettings(from: app.settings),
            preferences: app.preferences,
            snippets: app.snippets,
            scriptCommands: app.scriptCommands,
            modelProfiles: BackupModelProfileCatalog(from: app.modelProfileCatalog),
            aiCapabilities: app.store.codableSetting(AICapabilityManager.settingsKey, as: AICapabilitySettings.self)
        )
        backup.webSearchBrowserID = app.webSearchBrowserID
        backup.mcpApplications = MCPInstanceStore(app.store).all().compactMap(BackupMCPApplication.init)
        return backup
    }

    static func exportData(
        from app: AppModel,
        exportedAt: Date = Date(),
        appVersion: String = currentAppVersion,
        sections: Set<BackupSection> = BackupSection.all
    ) throws -> Data {
        let backup = makeBackup(from: app, exportedAt: exportedAt, appVersion: appVersion)
        return try validatedData(backup, sections: sections)
    }

    nonisolated private static func validatedData(_ backup: AskyConfigurationBackup, sections: Set<BackupSection>) throws -> Data {
        let data = try ConfigurationBackupCodec.encode(backup, sections: sections)
        _ = try ConfigurationBackupCodec.decodeAndValidate(data)
        return data
    }

    static func exportToFile(
        url: URL,
        from app: AppModel,
        sections: Set<BackupSection> = BackupSection.all
    ) throws {
        try writeBackup(makeBackup(from: app), to: url, sections: sections)
    }

    nonisolated static func writeBackup(_ backup: AskyConfigurationBackup, to url: URL, sections: Set<BackupSection>) throws {
        let data = try validatedData(backup, sections: sections)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func previewImport(
        fromFileAt url: URL,
        currentApp app: AppModel
    ) throws -> ConfigurationImportPreview {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values.fileSize, size > AskyConfigurationBackup.maxImportFileBytes {
            throw ConfigurationBackupError.fileTooLarge(
                maxMegabytes: AskyConfigurationBackup.maxImportFileBytes / (1024 * 1024)
            )
        }
        let data = try Data(contentsOf: url)
        return try previewImport(
            from: data,
            sourceFileName: url.lastPathComponent,
            currentApp: app
        )
    }

    /// Parses and strictly validates backup JSON offline without modifying any app state,
    /// returning a structured preview summary for the confirmation dialog.
    static func previewImport(
        from data: Data,
        sourceFileName: String,
        currentApp app: AppModel
    ) throws -> ConfigurationImportPreview {
        try previewImport(backup: ConfigurationBackupCodec.decodeAndValidate(data),
                          sourceFileName: sourceFileName, currentApp: app)
    }

    static func previewImport(backup: AskyConfigurationBackup, sourceFileName: String,
                              currentApp app: AppModel) -> ConfigurationImportPreview {
        let summary = buildSummary(for: backup)
        return ConfigurationImportPreview(
            sourceFileName: sourceFileName,
            backup: backup,
            summaryItems: summary,
            languageWillChange: backup.availableSections.contains(.general) && backup.preferences.language != app.launchLanguage
        )
    }

    static func buildSummary(for backup: AskyConfigurationBackup) -> [ConfigurationBackupSummaryItem] {
        let prefs = backup.preferences
        let settings = backup.appSettings
        return BackupSection.allCases.filter(backup.availableSections.contains).map { section in
            let detail: String
            switch section {
            case .general:
                let count = prefs.localShortcuts.count + (prefs.menuSearchHotKey == nil ? 0 : 1)
                detail = L10n.format("启动器 %@\n附加自定义快捷键 %d 项", prefs.hotKeyLabel, count)
            case .commands:
                detail = L10n.format("自定义指令 %d 项\n别名 %d 项", prefs.commandKeywords.count,
                                     prefs.aliases.count + prefs.systemActionAliases.count)
            case .quicklinks: detail = L10n.format("%d 项快速链接", prefs.quicklinks.count)
            case .scriptCommands: detail = L10n.format("%d 项", backup.scriptCommands?.count ?? 0)
            case .snippets: detail = L10n.format("%d 项文本片段", backup.snippets.count)
            case .windows: detail = L10n.format("%d 个场景布局", prefs.windowRooms.count)
            case .mcp: detail = L10n.format("%d 项", backup.mcpApplications?.count ?? 0)
            case .sources: detail = L10n.format("已启用 %d 项", settings.enabledSources.count)
            case .models: detail = L10n.format("%d 项（不含 API Key）", backup.modelProfiles.profiles.count)
            case .search: detail = L10n.format("%d 个文件夹", settings.fileScopes.count)
            case .calculator: detail = prefs.defaultCurrencyCode + "\n" + prefs.defaultTimeZoneIdentifier
            case .terminal: detail = settings.terminalApplicationID ?? L10n.text("跟随系统")
            case .clipboard: detail = L10n.text(settings.clipboardEnabled ? "已开启" : "已关闭")
            case .agent: detail = L10n.format("%@：%@", L10n.text("执行权限"), L10n.text(settings.approvalMode == .fullAccess ? "完全访问权限" : "自动审批"))
            }
            return ConfigurationBackupSummaryItem(id: section, detail: detail)
        }
    }

    /// Applies a validated backup atomically to `LocalStore` and refreshes `AppModel` runtime state.
    /// Captures an automatic sanitized local rollback snapshot first and rolls back completely on failure.
    @discardableResult
    static func applyImport(
        _ backup: AskyConfigurationBackup,
        mode: ConfigurationImportMode,
        into app: AppModel,
        selection: Set<BackupSection>? = nil,
        preparedRollback: PreparedRollback? = nil,
        beforeCommit: (() throws -> Void)? = nil
    ) throws -> ConfigurationImportResult {
        try ConfigurationBackupCodec.validate(backup)

        let sections = selection ?? backup.availableSections
        guard !sections.isEmpty, sections.isSubset(of: backup.availableSections) else {
            throw ConfigurationBackupError.invalidValue("sections")
        }
        let previousSettings = app.settings
        let previousPreferences = app.preferences
        let previousSnippets = app.snippets
        let previousCatalog = app.modelProfileCatalog
        let previousActiveModel = app.modelConfiguration

        let target = try computeTargetState(
            sections: sections,
            backup: backup,
            mode: mode,
            currentSettings: previousSettings,
            currentPreferences: previousPreferences,
            currentSnippets: previousSnippets,
            currentCatalog: previousCatalog
        )

        let encoder = JSONEncoder()
        var updates: [(String, String?)] = []
        func write<T: Encodable>(_ value: T, for key: String) throws {
            updates.append((key, String(decoding: try encoder.encode(value), as: UTF8.self)))
        }
        do {
            if sections.contains(.commands), let browser = backup.webSearchBrowserID {
                // WebSearchBrowser.selection reads this raw value, not a JSON string.
                updates.append(("browser.webSearchBundleID", browser.isEmpty ? nil : browser))
            }
            if !sections.settingsKeys.isEmpty { try write(target.settings, for: AppSettings.key) }
            if !sections.preferenceKeys.isEmpty { try write(target.preferences, for: SettingsPreferences.key) }
            if sections.contains(.agent), var skills = backup.aiCapabilities {
                let key = AICapabilityManager.settingsKey
                if mode == .merge, let current = app.store.codableSetting(key, as: AICapabilitySettings.self) {
                    skills.skillDirectories = mergeUnique(current.skillDirectories, with: skills.skillDirectories)
                    skills.disabledSkills = mergeUnique(current.disabledSkills, with: skills.disabledSkills)
                }
                try write(skills, for: key)
            }
            if sections.contains(.models) {
                try write(target.modelCatalog, for: ModelSettings.profilesKey)
                if let config = target.modelCatalog.activeProfile?.configuration {
                    try write(config, for: ModelSettings.configKey)
                } else {
                    updates.append((ModelSettings.configKey, nil))
                }
            }
        } catch {
            throw ConfigurationBackupError.persistenceFailed(error.localizedDescription)
        }

        let rollbackURL = writeRollbackSnapshotIfPossible(from: app, prepared: preparedRollback)

        do {
            try app.store.replaceSettings(updates, beforeCommit: {
                if sections.contains(.mcp), let clients = backup.mcpApplications {
                    let store = MCPInstanceStore(app.store)
                    let existing = Set(store.all().map(\.id))
                    // Never overwrite a local identity or transfer authentication. A non-hash
                    // placeholder cannot authenticate. Reissuing the config creates a fresh key.
                    for client in clients where !existing.contains(client.id) {
                        let instance = MCPInstance(id: client.id, name: client.name,
                                                   appPath: client.appPath, bundleIdentifier: client.bundleIdentifier)
                        try store.save(instance, credentialHash: "unpaired-" + UUID().uuidString)
                    }
                }
                if sections.contains(.scriptCommands), let incoming = backup.scriptCommands {
                    let scripts = mode == .replace ? incoming : mergeByKey(try app.scriptStore.all(), with: incoming, key: \.id)
                    try app.scriptStore.replaceAll(scripts)
                }
                if sections.contains(.snippets) {
                    try app.snippetStore.replaceAll(target.snippets)
                }
                try beforeCommit?()
            })
        } catch {
            throw ConfigurationBackupError.persistenceFailed(error.localizedDescription)
        }

        if sections.contains(.commands), backup.webSearchBrowserID != nil {
            app.webSearchBrowserID = WebSearchBrowser.selection(in: app.store)
        }
        if sections.contains(.scriptCommands), backup.scriptCommands != nil { app.reloadScriptCommands() }
        let nextActiveModel = target.modelCatalog.activeProfile?.configuration
        app.applyImportedConfiguration(
            settings: target.settings,
            preferences: target.preferences,
            activeModelChanged: previousActiveModel != nextActiveModel
        )

        return ConfigurationImportResult(
            mode: mode,
            languageChanged: sections.contains(.general) && target.preferences.language != app.launchLanguage,
            rollbackSnapshotURL: rollbackURL
        )
    }

    private struct ResolvedImportState {
        let settings: AppSettings
        let preferences: SettingsPreferences
        let snippets: [Snippet]
        let modelCatalog: ModelProfileCatalog
    }

    private static func computeTargetState(
        sections: Set<BackupSection>,
        backup: AskyConfigurationBackup,
        mode: ConfigurationImportMode,
        currentSettings: AppSettings,
        currentPreferences: SettingsPreferences,
        currentSnippets: [Snippet],
        currentCatalog: ModelProfileCatalog
    ) throws -> ResolvedImportState {
        // Always preserve local machine-bound security-scoped bookmark & login-item init flag.
        var targetSettings = backup.appSettings.toAppSettings(
            preservingLocalBookmarkAccess: currentSettings.chromeBookmarkFolderAccess
        )
        var targetPreferences = backup.preferences
        if backup.scriptCommands == nil {
            targetPreferences.scriptAliases = currentPreferences.scriptAliases
            targetPreferences.scriptHotKeys = currentPreferences.scriptHotKeys
        }
        if backup.includesSearchFeatureSwitches != true {
            targetPreferences.colorPickerEnabled = currentPreferences.colorPickerEnabled
            targetPreferences.browserSearchEnabled = currentPreferences.browserSearchEnabled
        }
        if backup.includesBuiltInSwitches != true {
            targetPreferences.snippetsEnabled = currentPreferences.snippetsEnabled
            targetPreferences.windowManagementEnabled = currentPreferences.windowManagementEnabled
            targetPreferences.systemActionsEnabled = currentPreferences.systemActionsEnabled
        }
        if backup.includesContactsFeatureSwitch != true {
            targetPreferences.contactsEnabled = currentPreferences.contactsEnabled
        }
        if backup.includesPluginFeatureSwitch != true {
            targetPreferences.pluginsEnabled = currentPreferences.pluginsEnabled
        }
        if backup.includesNotepadFeatureSwitch != true {
            targetPreferences.notepadEnabled = currentPreferences.notepadEnabled
            targetPreferences.showNotepadMenuBarIcon = currentPreferences.showNotepadMenuBarIcon
            targetPreferences.notepadHotKey = currentPreferences.notepadHotKey
        }
        targetPreferences.hasInitializedLoginItem = currentPreferences.hasInitializedLoginItem

        let targetSnippets: [Snippet]
        let targetCatalog: ModelProfileCatalog

        switch mode {
        case .replace:
            targetSnippets = backup.snippets
            targetCatalog = materializeModelCatalog(
                backup.modelProfiles,
                existingCatalog: currentCatalog,
                mergeExisting: false
            )
        case .merge:
            targetSettings.enabledSources = currentSettings.enabledSources.union(targetSettings.enabledSources)
            targetSettings.fileScopes = mergeUnique(currentSettings.fileScopes, with: targetSettings.fileScopes)
            targetSettings.excludedDirectories = mergeUnique(currentSettings.excludedDirectories, with: targetSettings.excludedDirectories)
            targetSettings.notesFolders = mergeUnique(currentSettings.notesFolders, with: targetSettings.notesFolders)
            targetSettings.clipboardExcludedApps = mergeUnique(currentSettings.clipboardExcludedApps, with: targetSettings.clipboardExcludedApps)

            targetPreferences.terminalHotKey = targetPreferences.terminalHotKey ?? currentPreferences.terminalHotKey
            targetPreferences.menuSearchHotKey = targetPreferences.menuSearchHotKey ?? currentPreferences.menuSearchHotKey
            targetPreferences.snippetsHotKey = targetPreferences.snippetsHotKey ?? currentPreferences.snippetsHotKey
            targetPreferences.notepadHotKey = targetPreferences.notepadHotKey ?? currentPreferences.notepadHotKey
            targetPreferences.snippetCreateHotKey = targetPreferences.snippetCreateHotKey ?? currentPreferences.snippetCreateHotKey
            targetPreferences.snippetManageHotKey = targetPreferences.snippetManageHotKey ?? currentPreferences.snippetManageHotKey
            targetPreferences.windowManagementHotKey = targetPreferences.windowManagementHotKey ?? currentPreferences.windowManagementHotKey
            targetPreferences.systemActionsHotKey = targetPreferences.systemActionsHotKey ?? currentPreferences.systemActionsHotKey
            targetPreferences.systemSettingsHotKey = targetPreferences.systemSettingsHotKey ?? currentPreferences.systemSettingsHotKey
            targetPreferences.pluginsHotKey = targetPreferences.pluginsHotKey ?? currentPreferences.pluginsHotKey
            targetPreferences.disabledBuiltInCommands.formUnion(currentPreferences.disabledBuiltInCommands)
            targetPreferences.disabledRecords.formUnion(currentPreferences.disabledRecords)
            targetPreferences.disabledSearchCommands.formUnion(currentPreferences.disabledSearchCommands)
            targetPreferences.disabledWindowCommands.formUnion(currentPreferences.disabledWindowCommands)
            targetPreferences.disabledSystemActions.formUnion(currentPreferences.disabledSystemActions)
            targetPreferences.disabledSystemSettings.formUnion(currentPreferences.disabledSystemSettings)
            targetPreferences.disabledSettingsPageCommands.formUnion(currentPreferences.disabledSettingsPageCommands)
            targetPreferences.pluginHotKeys = currentPreferences.pluginHotKeys.merging(targetPreferences.pluginHotKeys) { _, new in new }
            targetPreferences.snippetLayoutSettings = currentPreferences.snippetLayoutSettings.merging(targetPreferences.snippetLayoutSettings) { _, new in new }
            if let existing = currentPreferences.quicklinkHotKeys {
                targetPreferences.quicklinkHotKeys = existing.merging(targetPreferences.quicklinkHotKeys ?? [:]) { _, new in new }
            }
            if let existing = currentPreferences.systemActionHotKeys {
                targetPreferences.systemActionHotKeys = existing.merging(targetPreferences.systemActionHotKeys ?? [:]) { _, new in new }
            }
            targetPreferences.systemActionConfirmationOverrides = currentPreferences.systemActionConfirmationOverrides
                .merging(targetPreferences.systemActionConfirmationOverrides) { _, new in new }
            targetPreferences.systemActionExcludedApps = currentPreferences.systemActionExcludedApps
                .union(targetPreferences.systemActionExcludedApps)
            if let existing = currentPreferences.searchCommandHotKeys {
                targetPreferences.searchCommandHotKeys = existing.merging(targetPreferences.searchCommandHotKeys ?? [:]) { _, new in new }
            }
            targetPreferences.calculationHotKeys = currentPreferences.calculationHotKeys.merging(targetPreferences.calculationHotKeys) { _, new in new }
            targetPreferences.localShortcuts = currentPreferences.localShortcuts.merging(targetPreferences.localShortcuts) { _, new in new }
            targetPreferences.aliases = mergeByKey(currentPreferences.aliases, with: targetPreferences.aliases, key: \.id)
            targetPreferences.addedApplicationPaths.formUnion(currentPreferences.addedApplicationPaths)
            targetPreferences.applicationHotKeys = currentPreferences.applicationHotKeys.merging(targetPreferences.applicationHotKeys) { _, new in new }
            targetPreferences.hiddenShortcutNames.formUnion(currentPreferences.hiddenShortcutNames)
            targetPreferences.hiddenApplicationPaths = currentPreferences.hiddenApplicationPaths.union(targetPreferences.hiddenApplicationPaths)
            targetPreferences.quickActions.actions = mergeByKey(
                currentPreferences.quickActions.actions, with: targetPreferences.quickActions.actions, key: \.id
            )
            targetPreferences.quickActions.applyDeletions(currentPreferences.quickActions.deletedIDs ?? [])
            targetPreferences.quicklinks = mergeByKey(currentPreferences.quicklinks, with: targetPreferences.quicklinks, key: \.id)
            targetPreferences.commandKeywords = currentPreferences.commandKeywords.merging(targetPreferences.commandKeywords) { _, new in new }
            targetPreferences.windowCommandHotKeys = currentPreferences.windowCommandHotKeys.merging(targetPreferences.windowCommandHotKeys) { _, new in new }
            targetPreferences.windowCommandAliases = currentPreferences.windowCommandAliases.merging(targetPreferences.windowCommandAliases) { _, new in new }
            targetPreferences.windowRooms = mergeByKey(currentPreferences.windowRooms, with: targetPreferences.windowRooms, key: \.id)
            targetPreferences.systemActionAliases = currentPreferences.systemActionAliases.merging(targetPreferences.systemActionAliases) { _, new in new }
            targetPreferences.systemSettingAliases = currentPreferences.systemSettingAliases.merging(targetPreferences.systemSettingAliases) { _, new in new }
            targetPreferences.systemSettingHotKeys = currentPreferences.systemSettingHotKeys.merging(targetPreferences.systemSettingHotKeys) { _, new in new }
            targetPreferences.settingsPageAliases = currentPreferences.settingsPageAliases.merging(targetPreferences.settingsPageAliases) { _, new in new }
            targetPreferences.settingsPageHotKeys = currentPreferences.settingsPageHotKeys.merging(targetPreferences.settingsPageHotKeys) { _, new in new }

            targetPreferences.scriptAliases = currentPreferences.scriptAliases.merging(targetPreferences.scriptAliases) { _, new in new }
            targetPreferences.scriptHotKeys = currentPreferences.scriptHotKeys.merging(targetPreferences.scriptHotKeys) { _, new in new }
            targetPreferences.snippetHotKeys = currentPreferences.snippetHotKeys.merging(targetPreferences.snippetHotKeys) { _, new in new }
            targetSnippets = mergeSnippets(currentSnippets, with: backup.snippets)
            targetCatalog = materializeModelCatalog(
                backup.modelProfiles,
                existingCatalog: currentCatalog,
                mergeExisting: true
            )
        }

        if let active = targetCatalog.activeProfile {
            targetPreferences.provider = active.provider
        }

        return ResolvedImportState(
            settings: try ConfigurationBackupCodec.overlay(targetSettings, onto: currentSettings, keys: sections.settingsKeys),
            preferences: try ConfigurationBackupCodec.overlay(targetPreferences, onto: currentPreferences, keys: sections.preferenceKeys),
            snippets: sections.contains(.snippets) ? targetSnippets : currentSnippets,
            modelCatalog: sections.contains(.models) ? targetCatalog : currentCatalog
        )
    }

    private static func materializeModelCatalog(
        _ backupCatalog: BackupModelProfileCatalog,
        existingCatalog: ModelProfileCatalog,
        mergeExisting: Bool
    ) -> ModelProfileCatalog {
        let existingByID = Dictionary(uniqueKeysWithValues: existingCatalog.profiles.map { ($0.id, $0) })
        var remappedActiveID = backupCatalog.activeID
        let importedProfiles: [ModelProfile] = backupCatalog.profiles.compactMap { item in
            guard let url = URL(string: item.baseURL), url.scheme != "asky-local",
                  existingByID[item.id]?.configuration.localProvider == nil else { return nil }
            let existing = existingByID[item.id]
            let isLoopbackHost = ["localhost", "127.0.0.1", "::1"].contains(url.host?.lowercased() ?? "")
            let downgradesHTTPS = existing?.configuration.baseURL.scheme?.lowercased() == "https"
                && url.scheme?.lowercased() == "http"
                && !isLoopbackHost
            // Never re-bind an existing HTTPS Keychain credential to a downgraded plaintext remote HTTP endpoint.
            let resolvedID = downgradesHTTPS ? UUID().uuidString : item.id
            if downgradesHTTPS, remappedActiveID == item.id {
                remappedActiveID = resolvedID
            }
            let credentialRef = downgradesHTTPS
                ? ModelSettings.keyAccount(forProfileID: resolvedID)
                : (existing?.configuration.credentialRef ?? ModelSettings.keyAccount(forProfileID: resolvedID))
            let config = ModelConfiguration(
                baseURL: url,
                modelName: item.modelName,
                credentialRef: credentialRef,
                capabilities: item.capabilities,
                reasoningEffort: item.reasoningEffort
            )
            return ModelProfile(id: resolvedID, provider: item.provider, configuration: config, selectedModels: item.selectedModels)
        }

        let finalProfiles: [ModelProfile]
        let finalActiveID: String?
        if mergeExisting {
            finalProfiles = mergeByKey(existingCatalog.profiles, with: importedProfiles, key: \.id)
            if let existingActive = existingCatalog.activeID,
               finalProfiles.contains(where: { $0.id == existingActive }) {
                finalActiveID = existingActive
            } else if let backupActive = remappedActiveID,
                      finalProfiles.contains(where: { $0.id == backupActive }) {
                finalActiveID = backupActive
            } else {
                finalActiveID = finalProfiles.first?.id
            }
        } else {
            finalProfiles = importedProfiles + existingCatalog.profiles.filter { $0.configuration.localProvider != nil }
            if let backupActive = remappedActiveID,
               finalProfiles.contains(where: { $0.id == backupActive }) {
                finalActiveID = backupActive
            } else {
                finalActiveID = finalProfiles.first?.id
            }
        }

        return ModelProfileCatalog(profiles: finalProfiles, activeID: finalActiveID)
    }

    private static func mergeUnique<T: Hashable>(_ base: [T], with incoming: [T]) -> [T] {
        var seen = Set(base)
        var result = base
        for item in incoming where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func mergeByKey<T, K: Hashable>(_ base: [T], with incoming: [T], key: KeyPath<T, K>) -> [T] {
        var result = base
        var indexByKey: [K: Int] = [:]
        for (index, item) in result.enumerated() {
            indexByKey[item[keyPath: key]] = index
        }
        for item in incoming {
            let itemKey = item[keyPath: key]
            if let existingIndex = indexByKey[itemKey] {
                result[existingIndex] = item
            } else {
                indexByKey[itemKey] = result.count
                result.append(item)
            }
        }
        return result
    }

    private static func mergeSnippets(_ base: [Snippet], with incoming: [Snippet]) -> [Snippet] {
        var merged = mergeByKey(base, with: incoming, key: \.id)
        // Avoid duplicate expansion keywords across merged snippets by clearing older colliding keyword.
        let incomingKeywords: [String: String] = Dictionary(
            uniqueKeysWithValues: incoming.compactMap { snippet in
                let kw = snippet.normalizedKeyword
                return kw.isEmpty ? nil : (kw, snippet.id)
            }
        )
        for index in merged.indices {
            let kw = merged[index].normalizedKeyword
            if !kw.isEmpty, let ownerID = incomingKeywords[kw], ownerID != merged[index].id {
                merged[index].keyword = ""
            }
        }
        return merged
    }

    struct PreparedRollback: Sendable {
        fileprivate let snapshot: AskyConfigurationBackup
        fileprivate let data: Data
    }

    static func prepareRollback(from app: AppModel) async -> PreparedRollback? {
        let snapshot = makeBackup(from: app)
        return await Task.detached(priority: .userInitiated) { () -> PreparedRollback? in
            guard let data = try? validatedData(snapshot, sections: BackupSection.all) else { return nil }
            return PreparedRollback(snapshot: snapshot, data: data)
        }.value
    }

    static func writeRollbackSnapshotIfPossible(from app: AppModel, prepared: PreparedRollback? = nil) -> URL? {
        let root = app.store.root
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        let targetURL = root.appendingPathComponent(rollbackSnapshotFileName)
        do {
            // Sync or another settings window may have changed the source during encoding.
            let snapshotData: Data
            if let prepared, prepared.snapshot == makeBackup(from: app, exportedAt: prepared.snapshot.exportedAt) {
                snapshotData = prepared.data
            } else {
                snapshotData = try exportData(from: app)
            }
            try snapshotData.write(to: targetURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
            return targetURL
        } catch {
            return nil
        }
    }
}
