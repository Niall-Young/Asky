import AppKit
import Security
import os
import Contracts
import LocalStore
import Search
import ScreenshotCore
import ToolService
import AgentHost
import Adapters
import Memory
import Scheduler
import MCPGateway
import MCPLink
import DirectActions
import Router

/// Persisted user settings (non-secret). Secrets stay in Keychain.
struct AppSettings: Codable, Equatable, Sendable {
    static let defaultBuiltinAISources: Set<DataSourceID> = [
        .snippets, .quicklinks, .windowManagement, .systemActions, .askySettings,
        .notepad, .conversations, .launcher
    ]
    static let defaultSafeMCPCapabilities: Set<DataSourceID> = [
        .notepad, .snippets, .quicklinks, .windowManagement, .systemActions, .launcher, .askySettings
    ]
    var mcpEnabled: Bool?
    var mcpCapabilities: Set<DataSourceID>?

    var isMCPEnabled: Bool { mcpEnabled ?? false }
    var resolvedMCPCapabilities: Set<DataSourceID> { mcpCapabilities ?? Self.defaultSafeMCPCapabilities }

    var enabledSources: Set<DataSourceID> = [
        .calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages, .memory,
        .snippets, .quicklinks, .windowManagement, .systemActions, .askySettings,
        .notepad, .conversations, .launcher
    ]
    var fileScopes: [String] = [FileManager.default.homeDirectoryForCurrentUser.path]
    static let legacyDefaultExcludedDirectories = ["Library", ".Trash", "node_modules", ".git"]
    static let v2DefaultExcludedDirectories = [
        "Library", ".Trash", "node_modules", ".git",
        "build", "DerivedData", "dist", "target", "Pods"
    ]
    static let defaultExcludedDirectories = [
        "Library", ".Trash", "node_modules", ".git",
        "build", "DerivedData", "dist", "target", "Pods", "__pycache__",
        "*.tmp", "*.temp",
        "**/tmp/**", "**/temp/**",
        "**/[Cc]ache/**", "**/[Cc]aches/**",
        "**/conductor/workspaces/**"
    ]
    var excludedDirectories: [String] = Self.defaultExcludedDirectories
    /// Excludes files and folders matched by `.gitignore`, `.ignore`, and `.git/info/exclude`; nil (settings saved before this option) means true.
    var respectGitignore: Bool?
    var fileIndexProtection: FileIndexProtection?
    var indexProtection: FileIndexProtection {
        get { fileIndexProtection ?? .init() }
        set { fileIndexProtection = newValue }
    }

    mutating func resetFileSearch() {
        let defaults = AppSettings()
        fileScopes = defaults.fileScopes
        excludedDirectories = defaults.excludedDirectories
        respectGitignore = defaults.respectGitignore
        fileIndexProtection = nil
    }

    var respectsGitignore: Bool {
        get { respectGitignore ?? true }
        set { respectGitignore = newValue }
    }
    var notesFolders: [NotesFolder] = []
    var chromeBookmarkFolderAccess: Data?
    var clipboardEnabled = true
    var conversationRetentionDays: Int?
    var conversationRetention: ConversationRetention {
        get { conversationRetentionDays.flatMap(ConversationRetention.init(rawValue:)) ?? .thirtyDays }
        set { conversationRetentionDays = newValue.rawValue }
    }
    var calculatorHistoryRetentionDays: Int?
    var calculatorHistoryRetention: CalculatorHistoryRetention {
        get { calculatorHistoryRetentionDays.flatMap(CalculatorHistoryRetention.init(rawValue:)) ?? .unlimited }
        set { calculatorHistoryRetentionDays = newValue.rawValue }
    }
    var clipboardRetentionHours: Int?
    var clipboardRetention: ClipboardRetention {
        get { clipboardRetentionHours.flatMap(ClipboardRetention.init(rawValue:)) ?? .threeDays }
        set { clipboardRetentionHours = newValue.rawValue }
    }
    var clipboardExcludedApps: [String] = ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
                                            "com.apple.keychainaccess", "com.apple.Passwords"]
    /// Optional so settings written before terminal selection still decode without resetting.
    var terminalApplicationID: String?
    var terminalWorkingDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    /// Token that enters terminal mode; nil (settings saved before this option) means `>`.
    var terminalKeyword: String?
    var memoryExtractionPaused = false
    var backgroundAI = false
    /// Older settings enable public web search without resetting other source choices.
    var webSearchEnabled: Bool?
    var proactiveReminders = false
    /// Missing in older settings. Only an explicit opt-in enables reply alerts.
    var agentReplyNotifications: Bool?
    /// Lets background AI read recent SMS/iMessage; nil (settings saved before this option) means off.
    /// Optional so older settings still decode. Also needs Full Disk Access.
    var advisorReadsMessages: Bool?
    /// How many recent days of messages AI may read (3, 7 or 30); nil means the 3-day default.
    var messagesLookbackDays: Int?
    /// Global AI-conversation approval mode; nil (settings saved before this option) means auto review.
    var approvalMode: ApprovalMode?
    /// Stored raw value of `AgentPromptStyle`; nil or unrecognized values default to `.friendly`.
    var agentPromptStyleID: String?
    /// Optional user-written custom instructions layered on top of the selected style.
    var agentCustomInstructions: String?
    /// Preserved v0.3.9 custom system prompt for read-only viewing/copying; never auto-applied.
    var agentSystemPrompt: String?
    /// Custom folder where AI-generated files are saved; nil defaults to `~/Documents/Asky`.
    var generatedFilesDirectory: String?

    static let key = "app.settings"
    static let messagesLookbackChoices = [3, 7, 30]

    var messagesLookback: Int {
        messagesLookbackDays.flatMap { Self.messagesLookbackChoices.contains($0) ? $0 : nil } ?? 3
    }

    var terminalCommandKeyword: String {
        terminalKeyword.flatMap { LauncherInputState.isValidTerminalKeyword($0) ? $0 : nil }
            ?? LauncherInputState.defaultTerminalKeyword
    }

    var agentPromptStyle: AgentPromptStyle {
        get { agentPromptStyleID.flatMap(AgentPromptStyle.init(rawValue:)) ?? .friendly }
        set { agentPromptStyleID = newValue.rawValue }
    }

    var agentPromptConfiguration: AgentPromptConfiguration {
        AgentPromptConfiguration(style: agentPromptStyle, customInstructions: agentCustomInstructions)
    }

    var hasCustomAgentInstructions: Bool {
        agentPromptConfiguration.hasCustomInstructions
    }

    /// Non-empty legacy v0.3.9 system prompt retained across setting edits for manual copy only.
    var preservedLegacySystemPrompt: String? {
        guard let raw = agentSystemPrompt,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    var resolvedGeneratedFilesDirectory: URL {
        guard let raw = generatedFilesDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return FileCreateTool.defaultOutputDirectory
        }
        return URL(filePath: (raw as NSString).expandingTildeInPath, directoryHint: .isDirectory).standardizedFileURL
    }

    var hasCustomGeneratedFilesDirectory: Bool {
        guard let raw = generatedFilesDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return false }
        return resolvedGeneratedFilesDirectory.path != FileCreateTool.defaultOutputDirectory.standardizedFileURL.path
    }
}

/// Reads settings with a lock-protected revision cache so `@Sendable` policy closures need no main-actor hop or repeated SQLite/JSON work.
struct SettingsReader: Sendable {
    // Allocator reuse can give a newly opened store the address of a closed one.
    private struct Entry: Sendable {
        weak var store: LocalStore?
        let revision: UInt64
        let value: AppSettings
    }
    private static let cache = OSAllocatedUnfairLock<[ObjectIdentifier: Entry]>(initialState: [:])
    let store: LocalStore
    func load() -> AppSettings {
        let key = ObjectIdentifier(store)
        let revision = store.settingsRevision
        if let hit = Self.cache.withLock({ $0[key] }), hit.store === store, hit.revision == revision {
            return hit.value
        }
        let decoded = store.codableSetting(AppSettings.key, as: AppSettings.self) ?? AppSettings()
        Self.cache.withLock {
            if $0.count >= 16 { $0.removeAll() }
            $0[key] = Entry(store: store, revision: revision, value: decoded)
        }
        return decoded
    }
}

enum ModelSettings {
    static let configKey = "model.config"
    static let profilesKey = "model.profiles"
    static let keyAccount = "model-api-key"

    static func keyAccount(forProfileID id: String) -> String {
        "\(keyAccount).\(id)"
    }
}
