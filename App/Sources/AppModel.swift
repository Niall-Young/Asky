import AppKit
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

@MainActor @Observable
final class AppModel {
    weak static var active: AppModel?

    let commandLinkGrants = CommandLinkGrants()
    let store: LocalStore
    let colorHistory: ColorHistory
    let notepadModel: NotepadModel
    let avatarLibrary: AgentAvatarLibrary
    let tools: ToolService
    var traceStore: AgentTraceStore { AgentTraceStore(store) }
    var memoryHealthStore: MemoryMaintenanceHealthStore { MemoryMaintenanceHealthStore(store) }
    var watermarkStore: ModelContextWatermarkStore { ModelContextWatermarkStore(store) }
    private(set) var memoryMaintenanceHealth: MemoryMaintenanceHealth
    private(set) var isRunningMemoryMaintenance = false

    // Share decoded images (including missing artwork) across settings and launcher rows.
    // Local reinstallations can change the commit without bumping the manifest version.
    private struct PluginLogo {
        let version, commit, path: String
        let image: NSImage?
    }
    private var pluginLogos: [String: PluginLogo] = [:]

    func pluginLogo(_ id: String) -> NSImage? { pluginLogos[id]?.image }

    private func reloadPluginLogos() async {
        var current: [String: PluginLogo] = [:]
        for plugin in await tools.plugins.installed() {
            guard let path = plugin.manifest.icon else { continue }
            let version = plugin.manifest.version
            if let cached = pluginLogos[plugin.id], cached.version == version,
               cached.commit == plugin.commit, cached.path == path {
                current[plugin.id] = cached
            } else {
                let data = await tools.plugins.iconData(for: plugin.id)
                let image = data.flatMap { NSImage(data: $0) }
                current[plugin.id] = PluginLogo(version: version, commit: plugin.commit, path: path,
                                                image: image?.isValid == true ? image : nil)
            }
        }
        pluginLogos = current
    }

    @ObservationIgnored var onLauncherFeaturesChange: (() -> Void)?
    // Tool authorization runs off the main actor. Keep the snapshot in sync with live switches.
    private let disabledModules: OSAllocatedUnfairLock<Set<AskyFeature>>
    private(set) var systemActionMatcher: SystemActionMatcher?
    private(set) var uiPlugins: [InstalledPlugin] {
        didSet {
            guard oldValue != uiPlugins else { return }
            let removed = Set(oldValue.map(\.id)).subtracting(uiPlugins.map(\.id))
            let live = Set(uiPlugins.flatMap { plugin in
                (plugin.manifest.commands ?? []).map { plugin.id + "/" + $0.name }
            })
            let updated = preferences.pluginHotKeys.filter { entry in
                let parts = entry.key.split(separator: "/", maxSplits: 1)
                guard let id = parts.first, !removed.contains(String(id)) else { return false }
                return parts.last?.contains(".") != true || live.contains(entry.key)
            }
            if updated != preferences.pluginHotKeys { preferences.pluginHotKeys = updated }
            else { syncHotKeys() }
            onLauncherFeaturesChange?()
        }
    }

    private static func matcher(for preferences: SettingsPreferences) -> SystemActionMatcher? {
        guard preferences.systemActionsEnabled else { return nil }
        return SystemActionMatcher(discovery: SystemActionCatalog.discovery) {
            L10n.text($0, table: .systemActions)
        }
    }

    private(set) var systemSettingMatcher: SystemSettingMatcher? = SystemSettingMatcher {
        L10n.text($0, table: .systemSettings)
    }

    private func rebuildSystemSettingMatcher() {
        systemSettingMatcher = preferences.systemSettingsEnabled
            ? SystemSettingMatcher { L10n.text($0, table: .systemSettings) }
            : nil
    }

    let native: NativeTools
    let memory: MemoryFolder
    let gateway: MCPGateway
    private let toolHostBox: BuiltinToolHostBox
    @ObservationIgnored var onOpenRouteFromTool: (@MainActor @Sendable (String) async -> OpenRouteOutcome)? {
        didSet { toolHostBox.setOpenRoute(onOpenRouteFromTool) }
    }
    @ObservationIgnored var onOpenChatFromTool: (@MainActor @Sendable (String?, String?, Bool) -> Bool)? {
        didSet { toolHostBox.setOpenChat(onOpenChatFromTool) }
    }
    @ObservationIgnored var onSearchAppsFromTool: (@MainActor @Sendable (String, Int) async -> [JSONValue])? {
        didSet { toolHostBox.setSearchApps(onSearchAppsFromTool) }
    }
    let keychain: Keychain
    let confirmations: ConfirmationCenter
    let exchange: ExchangeRateService
    let terminal: TerminalRunner
    private(set) var updater = AppUpdater()
    private(set) var agent: AgentHost?

    #if DEBUG
    func replaceAgentForTesting(_ host: AgentHost?) {
        agent = host
    }

    func replaceUpdaterForTesting(_ updater: AppUpdater) {
        self.updater = updater
    }
    #endif
    private var mcpServer: MCPLinkServer?
    private(set) var mcpServerError: String?

    let settingsRouter = SettingsRouter()
    @ObservationIgnored lazy var cloudSync = CloudSyncController(app: self)
    var shortcutCoordinator: ShortcutCoordinator { ShortcutCoordinator(app: self) }
    var commandCoordinator: CommandCoordinator { CommandCoordinator(app: self) }

    func searchCommandDestination(_ id: String) -> SettingsDestination {
        if Self.quicklinkCommandIDs.contains(id) {
            return .commands(tab: .quicklinks, editCommandID: id)
        }
        if CalendarCommand(rawValue: id) != nil {
            return .extensionModule(.calendar, highlightID: "command-\(id)")
        }
        if let owner = BuiltInSearchFeature.owner(of: id) {
            return .extensionModule(owner.module, highlightID: "command-\(id)")
        }
        switch id {
        case "newChat": return .tab(.agent, highlightID: "command-newChat")
        case "clipboard":
            return .extensionModule(.clipboard, highlightID: "clipboard-launcher-command")
        case "files":
            return .extensionModule(.search, highlightID: "command-files")
        case "calculator", "conversion", "currency", "calculatorHistory":
            return .tab(.calculator, highlightID: "command-\(id)")
        case "contacts", "contacts-create", "contacts-manage":
            return .tab(.contacts, highlightID: "command-\(id)")
        case "script-search", "script-history", Self.scriptCreate.0:
            return .tab(.scriptCommands, highlightID: "command-\(id)")
        case "snippets", "snippet-create", "snippet-manage":
            return .extensionModule(.snippets, highlightID: "command-\(id)")
        case "notepad", "notepad-create", "notepad-search":
            return .extensionModule(.notepad, highlightID: "command-\(id)")
        case "windowManagement":
            return .extensionModule(.windows, highlightID: "command-windowManagement")
        case "windows":
            return .extensionModule(.windows, highlightID: "command-windows")
        case "systemActions":
            return .extensionModule(.systemActions, highlightID: "command-systemActions")
        case "systemSettings":
            return .extensionModule(.systemSettings, highlightID: "command-systemSettings")
        case "plugins":
            return .extensionModule(.plugins, highlightID: "command-plugins")
        case "applications":
            return .commands(tab: .app, editCommandID: id)
        case "shortcuts":
            return .commands(tab: .shortcut, editCommandID: id)
        default:
            let tab: CommandsAndAliasesTab = Self.searchCommands.contains { $0.0 == id } ? .search : .builtIn
            return .commands(tab: tab, editCommandID: id)
        }
    }

    func isStandaloneSearchCommand(_ id: String) -> Bool {
        if Self.quicklinkCommandIDs.contains(id) || BuiltInSearchFeature.owner(of: id) != nil { return false }
        switch id {
        case "newChat", "clipboard", "files", "calculator", "conversion", "currency", "calculatorHistory", "snippets", "snippet-create", "snippet-manage", "notepad", "notepad-create", "notepad-search", "windowManagement", "systemActions", "systemSettings", "plugins",
             "applications", "shortcuts", "contacts", "contacts-create", "contacts-manage", "script-search", "script-history", Self.scriptCreate.0:
            return false
        case "windows": return false
        default:
            return true
        }
    }

    func editCommand(_ id: String) {
        settingsRouter.navigate(to: searchCommandDestination(id))
        if settingsRouter.pendingCommandEditID == nil {
            settingsRouter.pendingCommandEditID = id
            settingsRouter.pendingCommandEditToken = UUID()
        }
        openSettings()
    }

    func editApplicationAlias(path: String) {
        settingsRouter.navigate(to: .commands(tab: .app))
        settingsRouter.pendingAppAliasTarget = path
        settingsRouter.pendingAppAliasToken = UUID()
        openSettings()
    }

    func editApplicationHotKey(path: String) {
        settingsRouter.navigate(to: .commands(tab: .app))
        settingsRouter.pendingAppHotKeyTarget = path
        settingsRouter.pendingAppHotKeyToken = UUID()
        openSettings()
    }

    var settingsTab: String {
        get { settingsRouter.activeLegacyTabID }
        set { settingsRouter.navigate(legacyTabID: newValue) }
    }
    let settingsToast = SettingsToastModel()
    var settingsLoginItem = LaunchAtLoginModel.shared
    let permissionSettings: PermissionSettingsModel
    let credentialSession = ModelCredentialSession()
    var hotKeyStatus = ""
    var windowSearchHotKeyStatus = ""
    var clipboardHotKeyStatus = ""
    var agentHotKeyStatus = ""
    var voiceInputHotKeyStatus = ""
    let voiceInputController: VoiceInputController
    var menuSearchHotKeyStatus = ""
    var panelHotKeyStatuses: [PanelCommand: String] = [:]
    var windowCommandHotKeyErrors: [WindowTilingCommandID: String] = [:]
    var windowRoomHotKeyErrors: [UUID: String] = [:]
    @ObservationIgnored let capabilitySettingsWrites = CapabilitySettingsWrites()
    @ObservationIgnored var hotKeyManager: HotKeyManager?

    private func syncHotKeys() {
        guard !isApplyingImportedConfiguration else { return }
        hotKeyManager?.syncAll()
    }

    // Standalone regression harnesses inject fake registrations without starting AppDelegate.
    #if DEBUG
    @ObservationIgnored var onScriptOutput: ((ScriptPresentation) -> Void)?
    @ObservationIgnored var onHotKeyChange: ((UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onWindowSearchHotKeyChange: ((UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onClipboardHotKeyChange: ((UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onAgentHotKeyChange: ((UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onMenuSearchHotKeyChange: ((UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onMenuSearchHotKeyClear: (() -> Void)?
    @ObservationIgnored var onPanelHotKeyChange: ((PanelCommand, UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onPanelHotKeyClear: ((PanelCommand) -> Void)?
    @ObservationIgnored var onWindowCommandHotKeyChange: ((WindowTilingCommandID, UInt32, UInt32) -> Bool)?
    @ObservationIgnored var onApplicationHotKeysSync: (() -> Void)?
    @ObservationIgnored var onLocalShortcutChange: (() -> Void)?
    #endif
    @ObservationIgnored var onOpenScriptHistory: ((UUID?) -> Void)?
    @ObservationIgnored var onOpenLauncherForm: ((LauncherForm) -> Void)?
    @ObservationIgnored var onLauncherPopToRootBehaviorChange: (() -> Void)?
    @ObservationIgnored let quickActionRunner = QuickActionRunner()
    @ObservationIgnored var onQuickActionsChange: (() -> Void)?
    @ObservationIgnored var onScreenshotPreviewPositionChange: ((ScreenshotPreviewPosition) -> Void)?
    var quickActionHotKeyErrors: [String: String] = [:]
    var snippetHotKeyErrors: [String: String] = [:]
    var applicationHotKeyErrors: [String: String] = [:]
    var settingsPageHotKeyErrors: [String: String] = [:]
    var systemSettingHotKeyErrors: [SystemSettingID: String] = [:]
    @ObservationIgnored var onSystemSettingsEnabledChange: (() -> Void)?
    @ObservationIgnored lazy var launcherUsage = LauncherUsageStore(database: store.db)
    @ObservationIgnored lazy var launcherApps = AppsProvider(
        cacheURL: store.root.appendingPathComponent("Caches/app-index.json"),
        usageStore: launcherUsage
    )
    let launcherShortcuts = ShortcutsProvider()
    var applicationIndexRevision = 0
    @ObservationIgnored var onLauncherVisibilityChange: (() -> Void)?
    @ObservationIgnored var onSnippetsConfigChange: (() -> Void)?
    @ObservationIgnored var onRestoreWindowRoom: ((WindowRoom) -> Void)?
    @ObservationIgnored var onHotKeyRecordingChange: ((Bool) -> Void)?
    @ObservationIgnored var onMenuBarIconVisibilityChange: ((Bool) -> Void)?
    @ObservationIgnored var onNotepadMenuBarIconVisibilityChange: ((Bool) -> Void)?
    @ObservationIgnored var onSystemActionsMenuBarIconVisibilityChange: ((Bool) -> Void)?
    @ObservationIgnored var onDockIconVisibilityChange: ((Bool) -> Void)?
    @ObservationIgnored var onRebuildFileIndex: (() -> Void)?
    @ObservationIgnored var onConfigurationImported: (() -> Void)?
    @ObservationIgnored private var isApplyingImportedConfiguration = false
    var pluginHotKeyErrors: [String: String] = [:]
    var preferences: SettingsPreferences {
        didSet {
            if preferences.showMenuBarIcon != oldValue.showMenuBarIcon {
                onMenuBarIconVisibilityChange?(preferences.showMenuBarIcon)
            }
            if preferences.showNotepadMenuBarIcon != oldValue.showNotepadMenuBarIcon
                || preferences.notepadEnabled != oldValue.notepadEnabled {
                onNotepadMenuBarIconVisibilityChange?(isNotepadMenuBarIconVisible)
            }
            if preferences.showSystemActionsMenuBarIcon != oldValue.showSystemActionsMenuBarIcon
                || preferences.systemActionsEnabled != oldValue.systemActionsEnabled {
                onSystemActionsMenuBarIconVisibilityChange?(isSystemActionsMenuBarIconVisible)
            }
            if preferences.showDockIcon != oldValue.showDockIcon {
                onDockIconVisibilityChange?(preferences.showDockIcon)
            }
            if preferences.liquidGlass != oldValue.liquidGlass {
                SurfaceCompatibility.state.liquidGlassEnabled = preferences.liquidGlass
            }
            if preferences.brandColor != oldValue.brandColor {
                BrandTheme.shared.color = brandColor
            }
            if preferences.automaticUpdates != oldValue.automaticUpdates {
                updater.setAutomatic(preferences.automaticUpdates)
            }
            if preferences.language != oldValue.language {
                ToolService.setApplicationLanguage(preferences.language)
                rebuildSystemSettingMatcher()
            }
            if preferences.launcherPopToRootBehavior != oldValue.launcherPopToRootBehavior {
                onLauncherPopToRootBehaviorChange?()
            }
            if preferences.quickActions != oldValue.quickActions {
                onQuickActionsChange?()
            }
            if preferences.screenshotPreviewPosition != oldValue.screenshotPreviewPosition {
                onScreenshotPreviewPositionChange?(preferences.screenshotPreviewPosition)
            }
            let browserChanged = preferences.browserSearchEnabled != oldValue.browserSearchEnabled
            let featuresChanged = browserChanged || preferences.contactsEnabled != oldValue.contactsEnabled
                || preferences.colorPickerEnabled != oldValue.colorPickerEnabled
                || preferences.screenshotEnabled != oldValue.screenshotEnabled
                || preferences.snippetsEnabled != oldValue.snippetsEnabled
                || preferences.notepadEnabled != oldValue.notepadEnabled
                || preferences.windowManagementEnabled != oldValue.windowManagementEnabled
                || preferences.systemActionsEnabled != oldValue.systemActionsEnabled
                || preferences.pluginsEnabled != oldValue.pluginsEnabled
            if featuresChanged || preferences.systemSettingsEnabled != oldValue.systemSettingsEnabled
                || preferences.quickActions.enabled != oldValue.quickActions.enabled {
                let disabled = preferences.disabledFeatureSources
                let snapshot = preferences.disabledFeatures
                disabledModules.withLock { $0 = snapshot }
                for source in disabled.subtracting(oldValue.disabledFeatureSources) where source != .chrome {
                    Task { [tools] in await tools.cancelRequests(for: source) }
                }
            }
            if preferences.systemActionsEnabled != oldValue.systemActionsEnabled || preferences.language != oldValue.language {
                systemActionMatcher = Self.matcher(for: preferences)
                if oldValue.systemActionsEnabled && !preferences.systemActionsEnabled {
                    Task { await ToolService.shutdownSystemActions() }
                }
            }
            if !isApplyingImportedConfiguration, preferences.snippetAutoExpandEnabled != oldValue.snippetAutoExpandEnabled
                || preferences.snippetsEnabled != oldValue.snippetsEnabled {
                onSnippetsConfigChange?()
            }
            if preferences.systemSettingsEnabled != oldValue.systemSettingsEnabled {
                rebuildSystemSettingMatcher()
                onSystemSettingsEnabledChange?()
            }
            #if DEBUG
            if !isApplyingImportedConfiguration, preferences.applicationHotKeys != oldValue.applicationHotKeys
                || preferences.hiddenApplicationPaths != oldValue.hiddenApplicationPaths {
                onApplicationHotKeysSync?()
            }
            #endif
            if preferences.hiddenApplicationPaths != oldValue.hiddenApplicationPaths
                || preferences.hiddenShortcutNames != oldValue.hiddenShortcutNames {
                onLauncherVisibilityChange?()
            }
            if preferences.voiceGlowStyle != oldValue.voiceGlowStyle { voiceInputController.glowStyle = preferences.voiceGlowStyle }
            let voiceChanged = preferences.voiceInputHotKey != oldValue.voiceInputHotKey
                || preferences.voiceInputEnabled != oldValue.voiceInputEnabled
            if voiceChanged || preferences.voiceModel != oldValue.voiceModel { voiceInputController.forceTeardown() }
            if voiceChanged || featuresChanged || preferences.menuSearchHotKey != oldValue.menuSearchHotKey
                || preferences.launcherHotKey != oldValue.launcherHotKey
                || preferences.agentHotKey != oldValue.agentHotKey
                || preferences.windowSearchHotKey != oldValue.windowSearchHotKey
                || preferences.clipboardHotKey != oldValue.clipboardHotKey
                || preferences.windowCommandHotKeys != oldValue.windowCommandHotKeys
                || preferences.windowRooms != oldValue.windowRooms
                || preferences.quickActions != oldValue.quickActions
                || preferences.pluginHotKeys != oldValue.pluginHotKeys
                || preferences.pluginsHotKey != oldValue.pluginsHotKey
                || preferences.snippetHotKeys != oldValue.snippetHotKeys
                || preferences.applicationHotKeys != oldValue.applicationHotKeys
                || preferences.hiddenApplicationPaths != oldValue.hiddenApplicationPaths
                || preferences.settingsPageHotKeys != oldValue.settingsPageHotKeys
                || preferences.disabledSettingsPageCommands != oldValue.disabledSettingsPageCommands
                || preferences.systemSettingHotKeys != oldValue.systemSettingHotKeys
                || preferences.disabledSystemSettings != oldValue.disabledSystemSettings
                || preferences.localShortcuts != oldValue.localShortcuts
                || preferences.copyPathHotKey != oldValue.copyPathHotKey
                || preferences.revealInFinderHotKey != oldValue.revealInFinderHotKey
                || preferences.searchCommandHotKeys != oldValue.searchCommandHotKeys
                || preferences.disabledSearchCommands != oldValue.disabledSearchCommands
                || preferences.disabledBuiltInCommands != oldValue.disabledBuiltInCommands
                || preferences.terminalHotKey != oldValue.terminalHotKey
                || preferences.systemActionHotKeys != oldValue.systemActionHotKeys
                || preferences.disabledSystemActions != oldValue.disabledSystemActions
                || preferences.scriptHotKeys != oldValue.scriptHotKeys
                || preferences.quicklinkHotKeys != oldValue.quicklinkHotKeys
                || preferences.quicklinks != oldValue.quicklinks
                || preferences.aliases != oldValue.aliases
                || preferences.hiddenShortcutNames != oldValue.hiddenShortcutNames
                || preferences.calculationHotKeys != oldValue.calculationHotKeys
                || preferences.snippetsHotKey != oldValue.snippetsHotKey
                || preferences.notepadHotKey != oldValue.notepadHotKey
                || preferences.snippetCreateHotKey != oldValue.snippetCreateHotKey
                || preferences.snippetManageHotKey != oldValue.snippetManageHotKey
                || preferences.windowManagementHotKey != oldValue.windowManagementHotKey
                || preferences.systemActionsHotKey != oldValue.systemActionsHotKey
                || preferences.systemSettingsHotKey != oldValue.systemSettingsHotKey
                || preferences.systemSettingsEnabled != oldValue.systemSettingsEnabled {
                syncHotKeys()
            }
            if !isApplyingImportedConfiguration {
                store.setCodableSetting(SettingsPreferences.key, preferences); notifyCloudSyncSettingsChanged()
            }
            if featuresChanged { onLauncherFeaturesChange?() }
            if preferences.appearance != oldValue.appearance {
                AppAppearance.apply(preferences.appearance)
            }
            if browserChanged {
                chromeConfigurationChanged()
            } else if !preferences.disabledSearchCommands.symmetricDifference(oldValue.disabledSearchCommands)
                .isDisjoint(with: BuiltInSearchFeature.browserSearch.commandIDs) {
                onChromeConfigurationChange?()
            }
            if preferences.showFilesInRootSearch != oldValue.showFilesInRootSearch {
                onSettingsChange?()
            }
        }
    }
    let launchLanguage: ApplicationLanguage
    @ObservationIgnored var onOpenSettings: (() -> Void)?

    func openSettings(permissions: Bool = false) {
        if permissions { settingsRouter.navigate(to: .tab(.permissions)) }
        onOpenSettings?()
    }

    var brandColor: BrandColor {
        get { BrandColor(rawValue: preferences.brandColor) ?? .purple }
        set { preferences.brandColor = newValue.rawValue }
    }

    var agentAvatar: AgentAvatarSelection {
        get { AgentAvatarSelection(rawValue: preferences.agentAvatar, custom: preferences.customAgentAvatar) }
        set {
            var updated = preferences
            updated.agentAvatar = newValue.rawValue
            updated.customAgentAvatar = newValue.custom
            preferences = updated
        }
    }

    func openSettings(_ page: SettingsPage, agentRoute: AgentSettingsDeepLink? = nil) {
        if let agentRoute, page == .data {
            settingsRouter.navigate(to: .agent(agentRoute))
        } else {
            settingsRouter.navigate(to: page.destination)
            if let agentRoute {
                settingsRouter.pendingAgentRoute = agentRoute
            }
        }
        onOpenSettings?()
    }

    func openSettings(_ destination: SettingsDestination) {
        settingsRouter.navigate(to: destination)
        onOpenSettings?()
    }

    var webSearchBrowserID: String {
        didSet {
            if oldValue != webSearchBrowserID { WebSearchBrowser.save(webSearchBrowserID, in: store) }
        }
    }

    var browserSearch: BrowserSearchSettings {
        didSet {
            guard oldValue != browserSearch else { return }
            store.setCodableSetting(BrowserSearchSettings.key, browserSearch)
            chromeConfigurationChanged(previous: oldValue)
            syncHotKeys()
        }
    }
    private(set) var browserBookmarkStates: [SearchBrowser: ChromeBookmarkService.AccessState] = [:]
    private(set) var browserHistoryStates: [SearchBrowser: BrowserHistoryService.AccessState] = [:]
    var hasBrowserHistory: Bool {
        chromeEnabled && browserSearch.historySources.contains { browserHistoryStates[$0] == .authorized }
    }

    func refreshBrowserHistoryAccess() async {
        guard chromeEnabled, !browserSearch.historySources.isEmpty else { return }
        let revision = chromeRevision
        let sources = browserSearch
        let chromeAccess = settings.chromeBookmarkFolderAccess
        let states = await Task.detached(priority: .userInitiated) {
            var result: [SearchBrowser: BrowserHistoryService.AccessState] = [:]
            for browser in sources.historySources {
                result[browser] = sources.historyAccess(for: browser, chromeAccess: chromeAccess)
            }
            return result
        }.value
        guard !Task.isCancelled, revision == chromeRevision, states != browserHistoryStates else { return }
        BrowserHistoryService.clearCache()
        browserHistoryStates = states
        syncHotKeys()
        onChromeConfigurationChange?()
    }

    var hasBrowserBookmarks: Bool {
        chromeEnabled && browserSearch.bookmarkSources.contains { browserBookmarkStates[$0] == .authorized }
    }

    var chromeEnabled: Bool { preferences.browserSearchEnabled && settings.enabledSources.contains(.chrome) }
    @ObservationIgnored var onChromeConfigurationChange: (() -> Void)?
    @ObservationIgnored private(set) var chromeRevision = 0

    private func chromeConfigurationChanged(previous: BrowserSearchSettings? = nil) {
        chromeRevision += 1
        // A switch change must not clear other rows' verified access while providers rebuild.
        if let previous {
            browserBookmarkStates = browserBookmarkStates.filter { browser, _ in
                browserSearch.bookmarkSources.contains(browser) && previous.folders[browser] == browserSearch.folders[browser]
            }
            browserHistoryStates = browserHistoryStates.filter { browser, _ in
                browserSearch.historySources.contains(browser) &&
                    previous.historyGrant(for: browser, chromeAccess: settings.chromeBookmarkFolderAccess) ==
                    browserSearch.historyGrant(for: browser, chromeAccess: settings.chromeBookmarkFolderAccess)
            }
        } else {
            browserBookmarkStates = [:]
            browserHistoryStates = [:]
        }
        BrowserHistoryService.clearCache()
        if !chromeEnabled { Task { [tools] in await tools.cancelRequests(for: .chrome) } }
        registerLocalFaviconProvider()
        onChromeConfigurationChange?()
    }

    private struct LocalFaviconSource: Sendable {
        let browser: SearchBrowser
        let root: URL
        let grant: Data?
    }

    /// Let rows answer site icons from each browser's own favicon database before any network request.
    /// Safari has no readable icon database, so it keeps using the network path.
    func registerLocalFaviconProvider() {
        let sources = browserSearch
        let chromeAccess = settings.chromeBookmarkFolderAccess
        let entries = sources.enabled.filter { $0 != .safari }.map { browser in
            LocalFaviconSource(browser: browser, root: browser.bookmarkRoot,
                               grant: browser == .chrome ? chromeAccess : sources.folders[browser])
        }
        guard !entries.isEmpty else {
            ChatLinkService.shared.setLocalIconProvider(nil)
            return
        }
        ChatLinkService.shared.setLocalIconProvider { url in
            for entry in entries {
                let icons = ChromiumFaviconService.icons(for: [url], browser: entry.browser,
                                                         root: entry.root, accessBookmark: entry.grant)
                if let icon = icons[url.absoluteString] { return icon }
            }
            return nil
        }
    }

    var chromeBookmarkAccessState: ChromeBookmarkService.AccessState? { browserBookmarkStates[.chrome] }

    @discardableResult
    func refreshChromeBookmarkAccess() async -> ChromeBookmarkService.AccessState {
        guard chromeEnabled else { return .denied }
        let revision = chromeRevision
        let access = settings.chromeBookmarkFolderAccess
        let sources = browserSearch
        let states = await Task.detached(priority: .userInitiated) {
            var result: [SearchBrowser: ChromeBookmarkService.AccessState] = [:]
            for browser in sources.bookmarkSources {
                result[browser] = sources.bookmarkAccess(for: browser, chromeAccess: access)
            }
            return result
        }.value
        guard !Task.isCancelled, revision == chromeRevision, chromeEnabled, access == settings.chromeBookmarkFolderAccess else {
            return hasBrowserBookmarks ? .authorized : .denied
        }
        if browserBookmarkStates != states {
            browserBookmarkStates = states
            syncHotKeys()
        }
        return hasBrowserBookmarks ? .authorized : .denied
    }

    @ObservationIgnored private var readingSoul = false
    private(set) var memoryRevision = 0

    func refreshMemoryDocuments() {
        memoryRevision &+= 1
        guard let soul = try? String(contentsOf: memory.soulURL, encoding: .utf8) else { return }
        let custom = MemoryFolder.customInstructions(in: soul)
        guard settings.agentCustomInstructions != custom else { return }
        readingSoul = true
        defer { readingSoul = false }
        settings.agentCustomInstructions = custom
    }

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            if !isApplyingImportedConfiguration {
                store.setCodableSetting(AppSettings.key, settings); notifyCloudSyncSettingsChanged()
            }
            if settings.enabledSources.contains(.chrome) != oldValue.enabledSources.contains(.chrome)
                || settings.chromeBookmarkFolderAccess != oldValue.chromeBookmarkFolderAccess {
                chromeConfigurationChanged()
            }
            if settings.enabledSources != oldValue.enabledSources { syncHotKeys() }
            if settings.approvalMode != oldValue.approvalMode || settings.enabledSources != oldValue.enabledSources {
                Task { [agent] in await agent?.invalidateCodexThreads() }
            }
            if settings.calculatorHistoryRetention != oldValue.calculatorHistoryRetention {
                maintainCalculatorHistory(previous: oldValue.calculatorHistoryRetention)
            }
            if settings.clipboardRetention != oldValue.clipboardRetention {
                ClipboardMonitor.cleanup(clipboardStore)
            }
            if settings.conversationRetention != oldValue.conversationRetention {
                Task { await maintainConversationHistory() }
            }
            if !readingSoul && (settings.agentPromptStyle != oldValue.agentPromptStyle
                || settings.agentCustomInstructions != oldValue.agentCustomInstructions) {
                do {
                    let changed = settings.agentCustomInstructions != oldValue.agentCustomInstructions
                    let custom = changed ? settings.agentCustomInstructions : MemoryFolder.customInstructions(in: memory.readSoul())
                    try memory.syncSoulFromSettings(style: settings.agentPromptStyle.rawValue, customInstructions: custom)
                    memoryRevision &+= 1
                    cloudSync.notifyLocalChange(.memory)
                } catch {
                    settingsToast.showError(error.localizedDescription)
                }
            }
            if settings.memoryExtractionPaused != oldValue.memoryExtractionPaused {
                refreshMemoryMaintenanceHealth()
            }
            if !isApplyingImportedConfiguration, settings.clipboardExcludedApps != oldValue.clipboardExcludedApps {
                onSnippetsConfigChange?()
            }
            onSettingsChange?()
        }
    }

    /// Synchronizes in-memory model state and notifies runtime subsystems after an atomic configuration import.
    func applyImportedConfiguration(
        settings newSettings: AppSettings,
        preferences newPreferences: SettingsPreferences,
        activeModelChanged: Bool = false
    ) {
        isApplyingImportedConfiguration = true
        settings = newSettings
        preferences = newPreferences
        snippetsRevision &+= 1
        modelConfigurationRevision &+= 1
        isApplyingImportedConfiguration = false
        hotKeyManager?.unregisterAll()
        hotKeyManager?.syncAll()
        onSnippetsConfigChange?()
        onSettingsChange?()
        onConfigurationImported?()
        if activeModelChanged, let agent {
            Task {
                if await agent.state != .busy {
                    await agent.shutdown()
                }
            }
        }
    }
    @ObservationIgnored private var historyCleanupTask: Task<Void, Never>?
    private let memoryMaintenance = MemoryMaintenance()
    @ObservationIgnored private var memoryMaintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var activeMaintenance: Task<Void, Never>?
    @ObservationIgnored private var shuttingDown = false
    private var historyOperations = 0
    @ObservationIgnored private var activeHistoryMaintenance: Task<Void, Never>?
    @ObservationIgnored var activeConversationIDs: Set<String> = []
    @ObservationIgnored var conversationDraftPaths: (() -> Set<String>)?
    @ObservationIgnored var onConversationHistoryDeleted: ((Set<String>) -> Void)?
    private(set) var conversationCleanupError: String?
    var isCleaningConversationHistory: Bool { historyOperations > 0 }
    let conversationHistory: ConversationHistoryService

    private(set) var calculatorHistoryRevision = 0

    private func maintainCalculatorHistory(previous: CalculatorHistoryRetention = .unlimited) {
        // Extending the window must not bring back entries that expired since the last sweep.
        let current = settings.calculatorHistoryRetention
        let retention = previous != .unlimited && (current == .unlimited || previous.rawValue < current.rawValue)
            ? previous : current
        if (try? ToolService.cleanupCalculatorHistory(in: store, retention: retention)) == true {
            calculatorHistoryRevision &+= 1
        }
    }

    func clearCalculatorHistory() throws {
        try ToolService.clearCalculatorHistory(in: store)
        calculatorHistoryRevision &+= 1
    }

    func maintainConversationHistory(now: Date? = nil) async {
        if now == nil, let active = activeHistoryMaintenance {
            await active.value
            return
        }
        let targetNow = now ?? Date()
        let previous = activeHistoryMaintenance
        var box: Task<Void, Never>?
        let task = Task { @MainActor in
            await previous?.value
            historyOperations += 1
            defer {
                historyOperations -= 1
                if activeHistoryMaintenance == box { activeHistoryMaintenance = nil }
            }
            do {
                let protected = activeConversationIDs.union(await tools.activeAgentSessionIDs)
                guard protected.isEmpty else { return }
                let result = try await conversationHistory.cleanup(retention: settings.conversationRetention,
                    protecting: protected, draftPaths: conversationDraftPaths?() ?? [], now: targetNow)
                await historyDidDelete(result)
            } catch {
                conversationCleanupError = NSLocalizedString("对话历史清理失败，将自动重试。", comment: "")
            }
        }
        box = task
        activeHistoryMaintenance = task
        await task.value
    }

    @discardableResult func deleteConversationHistory(_ id: String) async -> Bool {
        historyOperations += 1
        defer { historyOperations -= 1 }
        do {
            let protected = activeConversationIDs.union(await tools.activeAgentSessionIDs)
            guard !protected.contains(id) else {
                conversationCleanupError = NSLocalizedString("对话仍有任务正在执行，请稍后重试。", comment: "")
                return false
            }
            let result = try await conversationHistory.delete(id, protecting: protected,
                draftPaths: conversationDraftPaths?() ?? [])
            await historyDidDelete(result)
            return result.pendingFiles == 0
        } catch {
            conversationCleanupError = NSLocalizedString("对话历史清理失败，将自动重试。", comment: "")
            return false
        }
    }

    func deleteConversationRound(_ message: StoredMessage) async {
        guard !isCleaningConversationHistory else { return }
        historyOperations += 1
        defer { historyOperations -= 1 }
        let protected = activeConversationIDs.union(await tools.activeAgentSessionIDs)
        guard protected.isEmpty else { return }
        do {
            await historyDidDelete(try await conversationHistory.deleteRound(message, protecting: protected,
                draftPaths: conversationDraftPaths?() ?? []))
        } catch { conversationCleanupError = NSLocalizedString("对话历史清理失败，将自动重试。", comment: "") }
    }

    @discardableResult func deleteConversationMessage(_ message: StoredMessage) async -> Bool {
        guard !isCleaningConversationHistory else { return false }
        historyOperations += 1
        defer { historyOperations -= 1 }
        let protected = activeConversationIDs.union(await tools.activeAgentSessionIDs)
        guard protected.isEmpty else {
            conversationCleanupError = NSLocalizedString("对话仍有任务正在执行，请稍后重试。", comment: "")
            return false
        }
        do {
            await historyDidDelete(try await conversationHistory.deleteMessage(message, protecting: protected,
                draftPaths: conversationDraftPaths?() ?? []))
            return true
        } catch {
            conversationCleanupError = NSLocalizedString("对话历史清理失败，将自动重试。", comment: "")
            return false
        }
    }

    enum ConversationClearOutcome: Equatable {
        case cancelled
        case cleared
        case failed(String)
    }

    @discardableResult
    func clearConversationHistory() async -> ConversationClearOutcome {
        guard !isCleaningConversationHistory else { return .cancelled }
        let alert = AppDialog.make()
        alert.messageText = NSLocalizedString("清空对话历史？", comment: "")
        alert.informativeText = NSLocalizedString("删除全部聊天和附件，保留已保存的长期记忆。", comment: "")
        let confirm = alert.addButton(withTitle: NSLocalizedString("清空", comment: ""))
        confirm.keyEquivalent = "\r"
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return .cancelled }
        historyOperations += 1
        defer { historyOperations -= 1 }
        let protected = activeConversationIDs.union(await tools.activeAgentSessionIDs)
        guard protected.isEmpty else {
            let message = NSLocalizedString("对话仍有任务正在执行，请稍后重试。", comment: "")
            conversationCleanupError = message
            return .failed(message)
        }
        do {
            let result = try await conversationHistory.clear(draftPaths: conversationDraftPaths?() ?? [])
            _ = try? traceStore.deleteAllTraces()
            await historyDidDelete(result)
            if let error = conversationCleanupError {
                return .failed(error)
            }
            return .cleared
        } catch {
            let message = NSLocalizedString("对话历史清理失败，将自动重试。", comment: "")
            conversationCleanupError = message
            return .failed(message)
        }
    }

    private func historyDidDelete(_ result: ConversationHistoryService.CleanupResult) async {
        conversationCleanupError = result.pendingFiles > 0
            ? NSLocalizedString("部分对话文件未能清理，将自动重试。", comment: "") : nil
        for id in result.deletedIDs {
            _ = try? traceStore.deleteTraces(conversationID: id)
        }
        await agent?.forgetSessions(result.deletedIDs)
        onConversationHistoryDeleted?(result.deletedIDs)
        refreshMemoryMaintenanceHealth()
    }

    var clipboardStore: ClipboardStore { ClipboardStore(store, retention: settings.clipboardRetention) }
    @ObservationIgnored var desktopScripts: [ScriptInvocation: ScriptActivity] = [:]
    @ObservationIgnored var scriptResultCopier: @MainActor (String) -> Bool = ToolService.copyPluginText
    var scriptStore: ScriptCommandStore { ScriptCommandStore(store) }
    private(set) var scriptCommands: [ScriptCommand] = [] { didSet { syncHotKeys() } }

    func reloadScriptCommands() {
        do { scriptCommands = try scriptStore.all() }
        catch { WindowRoomHUD.shared.show(error.localizedDescription, kind: .error) }
    }

    var snippetStore: SnippetStore { SnippetStore(store) }
    private(set) var snippetsRevision = 0 { didSet { syncHotKeys() } }

    var snippets: [Snippet] {
        _ = snippetsRevision
        return snippetStore.all()
    }

    func upsertSnippet(_ snippet: Snippet) {
        snippetStore.upsert(snippet); snippetsRevision &+= 1; onSnippetsConfigChange?(); notifyCloudSyncSnippetsChanged()
    }
    func deleteSnippet(id: String) {
        snippetStore.delete(id: id); preferences.snippetHotKeys.removeValue(forKey: id)
        snippetsRevision &+= 1; onSnippetsConfigChange?(); notifyCloudSyncSnippetsChanged()
    }
    func snippetKeywordProblem(_ value: String, excludingSnippetID id: String? = nil) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(where: \.isWhitespace) {
            return NSLocalizedString("别名不能包含空格", comment: "")
        }
        if trimmed.count > SnippetKeywordBuffer.maxAllowedLength {
            return String(format: NSLocalizedString("别名不能超过 %d 个字符", comment: ""), SnippetKeywordBuffer.maxAllowedLength)
        }
        return commandCoordinator.validateKeyword(trimmed, for: .snippet(id))
    }
    @ObservationIgnored var onSettingsChange: (() -> Void)?
    @ObservationIgnored var onModelAuthenticationFinished: (() -> Void)?
    @ObservationIgnored var onModelAuthenticationStarted: (() -> Void)?
    var isNotepadMenuBarIconVisible: Bool {
        preferences.notepadEnabled && preferences.showNotepadMenuBarIcon
    }

    var isSystemActionsMenuBarIconVisible: Bool {
        preferences.systemActionsEnabled && preferences.showSystemActionsMenuBarIcon
    }

    var quicklinks: QuicklinkRegistry {
        QuicklinkRegistry(quicklinks: preferences.quicklinks)
    }

    nonisolated static let standaloneCommands = [
        ("colorPicker", "屏幕取色", "co"),
        ("screenshotArea", "截图", "cap"),
        ("screenshotFullScreen", "全屏截图", "capf"),
        ("screenshotScroll", "滚动截长图", "capl"),
        ("screenshotOCR", "截图取字", "capo"),
        ("screenshotPin", "贴图", "capp"),
        ("screenshotAskAI", "截图问 AI", "capa"),
        ("windowPreviousDisplay", "切换到上一块屏幕", "prev"),
        ("windowNextDisplay", "切换到下一块屏幕", "next"),
        ("tabs", "搜索开启的标签页", "st"),
        ("bookmark", "搜索书签", "bm"),
        ("browserHistory", "搜索浏览器历史记录", LauncherInputState.browserHistoryKeyword),
        ("link", "打开链接", "link"),
        ("ai", "询问 AI", "ai"),
        NotepadCommand.create.entry,
    ]

    nonisolated static let scriptCreate = ("script-create", "新建快捷脚本", "scrc")
    nonisolated static let scriptCommandIDs = [LauncherFilter.scriptSearch.rawValue, scriptCreate.0, LauncherFilter.scriptHistory.rawValue]
    nonisolated static let quicklinkCreate = ("quicklink-create", "创建快速链接", "qlc")
    nonisolated static let quicklinkCommandIDs = ["quickLinks", quicklinkCreate.0]
    nonisolated static let quicklinkCreateAliases = ["新建快速链接", "Create Quicklink", "New Quicklink", "quicklinks"]

    static func commandAliases(for id: String) -> [String] {
        switch id {
        case "link": ["links", "open link", "search links", "搜索链接", L10n.text("搜索链接")]
        case "quickLinks": ["quicklink", "quicklinks", "search quicklinks", "快速链接", "搜索指令", L10n.text("搜索指令")]
        case quicklinkCreate.0: quicklinkCreateAliases
        case scriptCreate.0: ["新建脚本", "Create Script Command", "New Script Command"]
        default: []
        }
    }

    nonisolated static let searchCommands = [
        ("newChat", "打开 AI 对话", "newchat"),
        ("clipboard", "剪贴板历史", "cb"),
        NotepadCommand.open.entry,
    ] + standaloneCommands
        + LauncherFilter.commands + [quicklinkCreate, scriptCreate, SnippetCommand.create.entry, SnippetCommand.manage.entry,
                                     ContactsCommand.create.entry, ContactsCommand.manage.entry]
        + CalendarCommand.allCases.map(\.entry)

    func commandKeyword(_ id: String) -> String {
        preferences.commandKeywords[id]
            ?? commandCoordinator.defaultLauncherKeyword(for: id)
    }

    func isSearchCommandEnabled(_ id: String) -> Bool {
        guard !preferences.disabledSearchCommands.contains(id) else { return false }
        if id == "browserHistory" { return chromeEnabled && !browserSearch.historySources.isEmpty }
        if id == "tabs" { return chromeEnabled && !browserSearch.tabSources.isEmpty }
        if id == "bookmark" { return chromeEnabled && !browserSearch.bookmarkSources.isEmpty }
        return isCommandAvailable(id)
    }

    var calendarEnabled: Bool {
        get { settings.enabledSources.contains(.calendar) }
        set {
            if newValue { settings.enabledSources.insert(.calendar) }
            else { settings.enabledSources.remove(.calendar) }
        }
    }

    func isCommandAvailable(_ id: String) -> Bool {
        if CalendarCommand(rawValue: id) != nil { return calendarEnabled }
        if let feature = BuiltInSearchFeature.owner(of: id) { return preferences[keyPath: feature.enabledKey] }
        return switch id {
        case "contacts", "contacts-create", "contacts-manage": preferences.contactsEnabled
        case "snippets", "snippet-create", "snippet-manage": preferences.snippetsEnabled
        case "notepad", "notepad-create", "notepad-search": preferences.notepadEnabled
        case "windowManagement": preferences.windowManagementEnabled
        case "systemActions": preferences.systemActionsEnabled
        case "systemSettings": preferences.systemSettingsEnabled
        case "plugins": preferences.pluginsEnabled
        default: true
        }
    }

    var availableSearchCommands: [(String, String, String)] {
        Self.searchCommands.filter { isCommandAvailable($0.0) }
    }

    func commandKeywordProblem(_ value: String, id: String) -> String? {
        commandCoordinator.launcherKeywordProblem(value, excludingCommandID: id)
    }

    /// Apply the fresh-install default once; never re-enable a user's disabled login item.
    func initializeLaunchAtLogin(register: () throws -> Void = { try ToolService.enableDefaultLaunchAtLogin() }) throws {
        guard !preferences.hasInitializedLoginItem else { return }
        try register()
        preferences.hasInitializedLoginItem = true
    }

    init(root: URL = LocalStore.defaultRoot, voiceInputController: VoiceInputController = .init(),
         permissionSettings: PermissionSettingsModel = .init()) throws {
        self.permissionSettings = permissionSettings
        self.keychain = Keychain(root: root)
        self.voiceInputController = voiceInputController
        AppDialogPresenter.installIfNeeded()
        let store = try LocalStore(root: root)
        try SettingsPreferences.migrateBuiltInFeatures(in: store)
        self.store = store
        self.scriptCommands = try ScriptCommandStore(store).all()
        self.memoryMaintenanceHealth = MemoryMaintenanceHealthStore(store).snapshot()
        self.webSearchBrowserID = WebSearchBrowser.selection(in: store)
        if let saved = store.codableSetting(BrowserSearchSettings.key, as: BrowserSearchSettings.self) {
            self.browserSearch = saved
        } else {
            var initial = BrowserSearchSettings()
            // Older installations using only the default Chrome source never saved a browser record.
            if store.setting(AppSettings.key) != nil {
                initial.bookmarkEnabled = [.chrome]
                initial.tabsEnabled = [.chrome]
            }
            store.setCodableSetting(BrowserSearchSettings.key, initial)
            self.browserSearch = initial
        }
        colorHistory = ColorHistory(store: store)
        notepadModel = NotepadModel(store: store)
        avatarLibrary = AgentAvatarLibrary(store: store)
        conversationHistory = ConversationHistoryService(store: store)
        let reader = SettingsReader(store: store)
        var loadedSettings = reader.load()
        if store.setting("migration.excludedDirectories.v2") == nil {
            if loadedSettings.excludedDirectories == AppSettings.legacyDefaultExcludedDirectories {
                loadedSettings.excludedDirectories = AppSettings.defaultExcludedDirectories
                store.setCodableSetting(AppSettings.key, loadedSettings)
            }
            store.setSetting("migration.excludedDirectories.v2", "1")
        }
        if store.setting("migration.excludedDirectories.v3") == nil {
            if loadedSettings.excludedDirectories == AppSettings.legacyDefaultExcludedDirectories
                || loadedSettings.excludedDirectories == AppSettings.v2DefaultExcludedDirectories {
                loadedSettings.excludedDirectories = AppSettings.defaultExcludedDirectories
                store.setCodableSetting(AppSettings.key, loadedSettings)
            }
            store.setSetting("migration.excludedDirectories.v3", "1")
        }
        if store.setting("migration.builtinAISources.v1") == nil {
            loadedSettings.enabledSources.formUnion(AppSettings.defaultBuiltinAISources)
            store.setCodableSetting(AppSettings.key, loadedSettings)
            store.setSetting("migration.builtinAISources.v1", "1")
        }
        if store.setting("migration.builtinAISources.v2") == nil {
            loadedSettings.enabledSources.formUnion([.notepad, .conversations, .launcher])
            store.setCodableSetting(AppSettings.key, loadedSettings)
            store.setSetting("migration.builtinAISources.v2", "1")
        }
        settings = loadedSettings
        let savedPreferences = store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self) ?? SettingsPreferences()
        preferences = savedPreferences
        voiceInputController.glowStyle = savedPreferences.voiceGlowStyle
        SurfaceCompatibility.state.liquidGlassEnabled = savedPreferences.liquidGlass
        BrandTheme.shared.color = BrandColor(rawValue: savedPreferences.brandColor) ?? .purple
        launchLanguage = savedPreferences.language

        let confirmations = ConfirmationCenter()
        self.confirmations = confirmations
        memory = MemoryFolder(store)
        memory.migrateLegacy(store)
        let initialSettings = reader.load()
        try? memory.ensureSoulExists(style: initialSettings.agentPromptStyle.rawValue, customInstructions: initialSettings.agentCustomInstructions)
        let instances = MCPInstanceStore(store)
        let modules = OSAllocatedUnfairLock(initialState: savedPreferences.disabledFeatures)
        disabledModules = modules
        tools = ToolService(store: store, policy: {
            let s = reader.load()
            var sources = s.enabledSources.union([.plugins, .terminal])
            if s.webSearchEnabled != false { sources.insert(.web) }
            return PolicySnapshot(enabledSources: sources,
                                  mcpInstances: Dictionary(uniqueKeysWithValues: instances.all().map { ($0.id, $0) }),
                                  approvalMode: s.approvalMode ?? .autoReview,
                                  disabledFeatures: modules.withLock { $0 })
        }, presenter: { request in
            await MainActor.run {
                AgentReplyNotifications.current?.postPendingConfirmation(request: request)
            }
            return await confirmations.present(request)
        },
           pluginRuntime: .legacyCompatibility(bundleResources: Bundle.main.resourceURL),
           authorize: { source, origin in try await SystemPermissions.require(source, origin: origin) })
        tools.capabilities.seedDefaultsIfNeeded()
        uiPlugins = tools.plugins.initialUIPlugins
        systemActionMatcher = Self.matcher(for: savedPreferences)
        let exchangeService = ExchangeRateService(cacheURL: store.root.appending(path: "ecb-rates.json"))
        exchange = exchangeService
        let hostBox = BuiltinToolHostBox()
        toolHostBox = hostBox
        let builtinConfig = Self.makeBuiltinToolsConfig(
            store: store,
            reader: reader,
            exchange: exchangeService,
            tools: tools,
            host: hostBox
        )
        native = NativeTools(notesFolders: { reader.load().notesFolders },
                             messagesEnabled: {
                                 let s = reader.load()
                                 return s.advisorReadsMessages == true && s.enabledSources.contains(.messages)
                             },
                             messagesDays: { reader.load().messagesLookback },
                             contactsEnabled: { modules.withLock { !$0.contains(.contacts) } && reader.load().enabledSources.contains(.contacts) },
                             bookmarksLoader: {
                                 let settings = reader.load()
                                 guard modules.withLock({ !$0.contains(.browserSearch) }),
                                       settings.enabledSources.contains(.chrome) else { return [] }
                                 return try ChromeBookmarkService.read(accessBookmark: settings.chromeBookmarkFolderAccess)
                             },
                             builtin: builtinConfig)
        let resourceContext = MCPResourceContext(
            settingsSnapshot: builtinConfig.settingsSnapshot,
            quicklinks: {
                .array(builtinConfig.quicklinks().map { item in
                    var obj: [String: JSONValue] = [
                        "id": .string(item.id.uuidString),
                        "name": .string(item.name),
                        "template": .string(item.template),
                        "supportsQuery": .bool(item.supportsQuery),
                    ]
                    if let kw = item.normalizedKeyword { obj["keyword"] = .string(kw) }
                    return .object(obj)
                })
            },
            memoryIndex: { [memory] in memory.read() },
            runtimeStatus: builtinConfig.runtimeStatus ?? { .object([:]) }
        )
        gateway = MCPGateway(store: store, tools: tools, resources: resourceContext)
        terminal = TerminalRunner(spillDirectory: store.outputDirectory)
        hostBox.setOnNotepadChanged { [weak self] in
            Task { await self?.notepadModel.reloadFromStore(); self?.notifyCloudSyncNotepadChanged() }
        }
        hostBox.setOnPreferencesChanged { [weak self] updated in self?.preferences = updated }
        hostBox.setEnableFeature { [weak self] feature in
            try Task.checkCancellation()
            guard let self, !self.isApplyingImportedConfiguration else {
                throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
            }
            if !self.preferences[keyPath: feature.enabledKey] {
                self.preferences[keyPath: feature.enabledKey] = true
                guard self.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)?[keyPath: feature.enabledKey] == true else {
                    self.preferences[keyPath: feature.enabledKey] = false
                    throw ToolError(.adapterFailure, CoreLocalization.text("无法打开目标界面"))
                }
            }
        }
        hostBox.setIsMCPListening { [weak self] in self?.isMCPListening ?? false }
        Task { [weak self, changes = tools.plugins.uiPluginChanges] in
            await self?.reloadPluginLogos()
            for await snapshot in changes {
                guard let self else { break }
                self.uiPlugins = snapshot
                await self.reloadPluginLogos()
            }
        }
        configureVoiceRecognition()
        registerLocalFaviconProvider()
        refreshMemoryDocuments()
        Self.active = self
    }

    func start() async {
        permissionSettings.prewarmIfNeeded()
        Task { [exchange] in await ToolService.prefetchLauncherCurrency(service: exchange) }
        let settingsReader = SettingsReader(store: store)
        let notifyMemorySync: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                self?.refreshMemoryDocuments()
                self?.cloudSync.notifyLocalChange(.memory)
            }
        }
        await native.register(into: tools, memory: memory,
                              defaultSoulStyle: { settingsReader.load().agentPromptStyle.rawValue },
                              defaultCustomInstructions: { settingsReader.load().agentCustomInstructions },
                              onMemoryMutation: { [store] in
                                  MemoryConsolidator.markDirty(store)
                                  notifyMemorySync()
                              }, onSoulMutation: notifyMemorySync)
        await tools.register(HistoryTool(store: store))
        await tools.register(HistoryTool(store: store, reading: true))
        await tools.register(FileCreateTool(outputDirectory: {
            settingsReader.load().resolvedGeneratedFilesDirectory
        }))
        agent = makeAgentHost()
        Task(priority: .utility) { [tools] in await tools.externalMCP.connectAllEnabled() }
        refreshMCPServer()
        ClipboardMonitor.cleanup(clipboardStore)
        maintainCalculatorHistory()
        _ = try? ActivityStore(store).purgeExpired()
        await maintainConversationHistory()
        historyCleanupTask?.cancel()
        historyCleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(86400)) } catch { return }
                guard let self else { return }
                self.maintainCalculatorHistory()
                _ = try? ActivityStore(self.store).purgeExpired()
                Task.detached(priority: .utility) {
                    _ = ManagedStorageSweeper.sweepScreenshotBackdropStaging(in: ScreenshotBackdropStore.defaultRoot)
                }
                await self.maintainConversationHistory()
            }
        }
        memoryMaintenanceTask?.cancel()
        memoryMaintenanceTask = Task { [weak self] in
            // Initial check shortly after launch to drain any conversations left queued from the previous session.
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            while !Task.isCancelled {
                guard let self else { return }
                self.runMemoryMaintenance()
                do { try await Task.sleep(for: .seconds(300), tolerance: .seconds(30)) } catch { return }
            }
        }
        updater.setAutomatic(preferences.automaticUpdates)
    }

    func stopForTermination() {
        voiceInputController.forceTeardown()
        guard !shuttingDown else { return }
        shuttingDown = true
        terminal.stop()
        mcpServer?.stop()
        activeMaintenance?.cancel()
        chromeRevision += 1
        browserHistoryStates = [:]
        BrowserHistoryService.clearCache()
        historyCleanupTask?.cancel()
        historyCleanupTask = nil
        memoryMaintenanceTask?.cancel()
        memoryMaintenanceTask = nil
        updater.setAutomatic(false)
    }

    func shutdown() async {
        stopForTermination()
        let tools = self.tools
        let terminal = self.terminal
        let agent = self.agent
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await tools.externalMCP.disconnectAll(shutdown: true) }
            group.addTask { await ToolService.shutdownSystemActions() }
            group.addTask { await terminal.stopAndWait() }
            if let agent {
                group.addTask { await agent.shutdown(grace: .milliseconds(600)) }
            }
        }
        if !Task.isCancelled { updater.installOnQuit() }
    }

    func refreshMemoryMaintenanceHealth() {
        memoryMaintenanceHealth = memoryHealthStore.snapshot()
    }

    func openPendingConfirmation(_ request: ConfirmationRequest) {
        if case .agent(let sessionID) = request.origin {
            _ = onOpenChatFromTool?(nil, sessionID, false)
            return
        }
        if let modal = NSApp.windows.first(where: {
            $0.isVisible && ($0.level.rawValue >= NSWindow.Level.modalPanel.rawValue || $0 is NSPanel)
        }) {
            modal.makeKeyAndOrderFront(nil)
            return
        }
        _ = onOpenChatFromTool?(nil, nil, false)
    }

    /// Drains pending history rollover summaries, idle conversations in `ExtractionQueue`, and consolidates
    /// the memory folder when due. Shared by turn-end hooks and the periodic idle loop so concurrent runs never overlap.
    func runMemoryMaintenance(force: Bool = false) {
        let shouldRunMemory = !settings.memoryExtractionPaused && settings.enabledSources.contains(.memory)
        guard !shuttingDown, activeMaintenance == nil else { return }
        isRunningMemoryMaintenance = true
        activeMaintenance = Task { [weak self, store, memory, memoryMaintenance] in
            defer {
                self?.activeMaintenance = nil
                self?.isRunningMemoryMaintenance = false
                self?.refreshMemoryMaintenanceHealth()
            }
            guard !Task.isCancelled else { return }
            await memoryMaintenance.run(
                store: store,
                memory: memory,
                memoryEnabled: shouldRunMemory,
                force: force,
                onMemoryChange: { [weak self] in
                    self?.refreshMemoryDocuments()
                    self?.cloudSync.notifyLocalChange(.memory)
                }
            ) { @MainActor [weak self] in
                guard let self, let cfg = self.modelConfiguration else {
                    return .missingModelConfig
                }
                return await self.resolveBackgroundCompletion(for: cfg, fastModel: self.modelProfileCatalog.activeProfile?.fastModel(for: cfg))
            }
        }
    }

    func retryMemoryMaintenanceNow() {
        runMemoryMaintenance(force: true)
        Task { [weak self, activeMaintenance] in
            await activeMaintenance?.value
            guard let self else { return }
            if memoryMaintenanceHealth.lastReason != .healthy || memoryMaintenanceHealth.consecutiveFailures > 0 {
                settingsToast.show(NSLocalizedString("请求失败", comment: ""), kind: .error,
                                   actionTitle: NSLocalizedString("查看模型设置", comment: "")) { [weak self] in
                    self?.openSettings(.model)
                }
            } else {
                settingsToast.showSuccess(NSLocalizedString("已刷新", comment: ""))
            }
        }
    }

    // MARK: Agent runtime

    private func makeAgentHost() -> AgentHost? {
        let storage = AgentSessionStorage(root: store.root.appending(path: "runtime"), executions: ExecutionStore(store))
        let store = store, tools = tools
        let traces = AgentTraceStore(store)
        let watermarks = ModelContextWatermarkStore(store)
        let watermarkLookup: AgentHost.WatermarkLookup = { endpoint, model, defaultThreshold in
            watermarks.effectiveCompactionThreshold(
                endpoint: endpoint,
                model: model,
                defaultThreshold: defaultThreshold
            )
        }
        let watermarkPersist: AgentHost.WatermarkAdjustmentHandler = { adjustment in
            try? watermarks.recordRejection(
                endpoint: adjustment.baseURL,
                model: adjustment.model,
                promptTokens: adjustment.rejectedTokens
            )
        }
        return AgentHost(launcher: {
            NativeRuntime(
                storage: storage,
                onWatermarkAdjustment: watermarkPersist,
                watermarkLookup: watermarkLookup
            )
        }, configProvider: { [weak self] in
            guard let cfg = store.codableSetting(ModelSettings.configKey, as: ModelConfiguration.self) else { return nil }
            guard let self else { return nil }
            return try await self.launchConfiguration(for: cfg)
        }, toolsProvider: {
            await tools.definitions(for: .agent(sessionID: ""))
        }, guidanceProvider: {
            let guidance = await tools.capabilities.guidance()
            return guidance + (await tools.externalMCP.guidance())
        }, promptConfigProvider: { [memory] in
            var cfg = SettingsReader(store: store).load().agentPromptConfiguration
            cfg.soulContent = memory.soulContext()
            return cfg
        }, tracksWriteStart: true, mcpToolActivator: { name in
            await tools.externalMCP.activateToolIfEnabled(name)
        }, onStepMetric: { metric in
            let stepStatus: AgentStepTraceStatus = switch metric.status {
            case "cancelled": .cancelled
            case "failed", "error": .failed
            case "loop_aborted", "interrupted": .interrupted
            default: .succeeded
            }
            _ = try? traces.recordStep(
                turnID: metric.taskID,
                conversationID: metric.sessionID,
                stepIndex: metric.stepIndex,
                phase: .init(rawValue: metric.phase.rawValue) ?? .initial,
                durationMs: metric.durationMs,
                rawFinishReason: metric.rawFinishReason,
                promptTokens: metric.promptTokens ?? 0,
                cachedTokens: metric.cachedTokens ?? 0,
                outputTokens: metric.outputTokens ?? 0,
                cumulativePromptTokens: metric.cumulativePromptTokens,
                cumulativeCachedTokens: metric.cumulativeCachedTokens,
                cumulativeOutputTokens: metric.cumulativeOutputTokens,
                toolNames: metric.toolNames,
                status: stepStatus
            )
            if let promptTokens = metric.promptTokens, promptTokens > 0,
               metric.status == "completed" || metric.status == "tool_calls",
               let cfg = store.codableSetting(ModelSettings.configKey, as: ModelConfiguration.self) {
                try? watermarks.recordAcceptance(
                    endpoint: cfg.baseURL,
                    model: cfg.modelName,
                    promptTokens: promptTokens
                )
            }
        }, onTurnLifecycle: { event in
            switch event {
            case .started(let taskID, let sessionID, let model):
                let resolvedModel = model.isEmpty
                    ? (store.codableSetting(ModelSettings.configKey, as: ModelConfiguration.self)?.modelName ?? "")
                    : model
                _ = try? traces.startTurn(turnID: taskID, conversationID: sessionID, model: resolvedModel)
            case .finished(let taskID, let sessionID, let state, let errorCategory):
                let traceStatus: AgentTurnTraceStatus = switch state {
                case .completed, .awaitingInput, .awaitingConfirmation: .completed
                case .cancelled: .cancelled
                default: .failed
                }
                _ = try? traces.finalizeTurn(
                    turnID: taskID,
                    status: traceStatus,
                    endReason: state.rawValue,
                    errorCategory: errorCategory
                )
                if state == .awaitingInput || state == .awaitingConfirmation {
                    await MainActor.run {
                        AgentReplyNotifications.current?.postAwaitingInput(
                            taskID: taskID,
                            conversationID: sessionID
                        )
                    }
                }
            }
        }, watermarkLookup: watermarkLookup, onWatermarkAdjustment: watermarkPersist, toolHandler: { request in
            await tools.submit(request)
        })
    }

    func launchConfiguration(for cfg: ModelConfiguration, effort: ReasoningEffort? = nil) async throws -> RuntimeLaunchConfig {
        var key = ""
        if cfg.localProvider == nil {
            guard let value = try await readModelCredential(account: cfg.credentialRef), !value.isEmpty else {
                throw AgentHostError.credentialMissing
            }
            key = value
        }
        return RuntimeLaunchConfig(baseURL: cfg.baseURL.absoluteString, model: cfg.modelName, apiKey: key,
            reasoningEffort: cfg.localProvider == nil ? effort ?? cfg.reasoningEffort : cfg.resolvedEffort(effort),
            localProvider: cfg.localProvider, fastModel: modelProfileCatalog.activeProfile?.fastModel(for: cfg))
    }

    func readModelCredential(account: String) async throws -> String? {
        try await credentialSession.read(account: account, keychain: keychain,
            started: { [weak self] in await MainActor.run { self?.onModelAuthenticationStarted?() } },
            finished: { [weak self] in await MainActor.run { self?.onModelAuthenticationFinished?() } })
    }

    var localCatalogs: [LocalAIProvider: LocalAICatalog] = [:]
    @ObservationIgnored private var catalogLoads: [LocalAIProvider: Task<LocalAICatalog?, Never>] = [:]

    func loadLocalModels(for provider: LocalAIProvider) async {
        guard localCatalogs[provider] == nil else { return }
        let load = catalogLoads[provider] ?? Task { try? await LocalAICatalog.connect(provider) }
        catalogLoads[provider] = load
        let result = await load.value
        guard catalogLoads[provider] == load else { return }
        catalogLoads[provider] = nil
        if localCatalogs[provider] == nil { localCatalogs[provider] = result }
    }

    func loadConfiguredLocalModels() async {
        let providers = Set(modelProfileCatalog.profiles.compactMap(\.configuration.localProvider))
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTask { await self.loadLocalModels(for: provider) }
            }
        }
    }

    func configuration(for choice: ModelChoiceID) -> ModelConfiguration? {
        if choice.profileID.isEmpty { return modelConfiguration }
        var catalog = modelProfileCatalog
        return catalog.select(choice, localCatalogs: localCatalogs)?.configuration
    }

    private(set) var modelConfigurationRevision = 0

    var modelConfiguration: ModelConfiguration? {
        get {
            _ = modelConfigurationRevision
            return store.codableSetting(ModelSettings.configKey, as: ModelConfiguration.self)
        }
        set {
            if let newValue {
                store.setCodableSetting(ModelSettings.configKey, newValue)
                if var catalog = store.codableSetting(ModelSettings.profilesKey, as: ModelProfileCatalog.self),
                   let activeID = catalog.activeID,
                   let index = catalog.profiles.firstIndex(where: { $0.id == activeID }),
                   catalog.profiles[index].configuration.credentialRef == newValue.credentialRef {
                    catalog.profiles[index].configuration = newValue
                    store.setCodableSetting(ModelSettings.profilesKey, catalog)
                }
            } else {
                store.setSetting(ModelSettings.configKey, nil)
            }
            modelConfigurationRevision &+= 1
        }
    }

    var modelProfileCatalog: ModelProfileCatalog {
        get {
            _ = modelConfigurationRevision
            if let saved = store.codableSetting(ModelSettings.profilesKey, as: ModelProfileCatalog.self) {
                return saved
            }
            if let legacy = store.codableSetting(ModelSettings.configKey, as: ModelConfiguration.self) {
                let draft = ModelConfigurationDraft(
                    provider: preferences.provider,
                    baseURL: legacy.baseURL.absoluteString,
                    model: legacy.modelName,
                    reasoningEffortRaw: legacy.reasoningEffort?.rawValue
                )
                let migrated = ModelProfile(provider: draft.provider, configuration: legacy)
                let catalog = ModelProfileCatalog(profiles: [migrated], activeID: migrated.id)
                store.setCodableSetting(ModelSettings.profilesKey, catalog)
                return catalog
            }
            return ModelProfileCatalog()
        }
        set {
            var normalized = newValue
            if let activeID = normalized.activeID,
               !normalized.profiles.contains(where: { $0.id == activeID }) {
                normalized.activeID = normalized.profiles.first?.id
            }
            store.setCodableSetting(ModelSettings.profilesKey, normalized)
            if let active = normalized.activeProfile {
                preferences.provider = active.provider
                store.setCodableSetting(ModelSettings.configKey, active.configuration)
            } else {
                store.setSetting(ModelSettings.configKey, nil)
            }
            modelConfigurationRevision &+= 1; notifyCloudSyncSettingsChanged()
        }
    }

    func upsertModelProfile(_ profile: ModelProfile, activateIfNone: Bool = true) {
        var catalog = modelProfileCatalog
        if let index = catalog.profiles.firstIndex(where: { $0.id == profile.id }) {
            catalog.profiles[index] = profile
        } else {
            catalog.profiles.append(profile)
            if activateIfNone && catalog.activeID == nil {
                catalog.activeID = profile.id
            }
        }
        modelProfileCatalog = catalog
    }

    func selectModelProfile(id: String) {
        var catalog = modelProfileCatalog
        guard catalog.profiles.contains(where: { $0.id == id }), catalog.activeID != id else { return }
        catalog.activeID = id
        modelProfileCatalog = catalog
    }

    @discardableResult
    func deleteModelProfile(id: String) -> (wasActive: Bool, removedCredentialRef: String?) {
        var catalog = modelProfileCatalog
        guard let index = catalog.profiles.firstIndex(where: { $0.id == id }) else {
            return (false, nil)
        }
        let removed = catalog.profiles.remove(at: index)
        let wasActive = catalog.activeID == id
        if wasActive {
            catalog.activeID = catalog.profiles.first?.id
        }
        modelProfileCatalog = catalog
        let ref = removed.configuration.credentialRef
        let stillReferenced = catalog.profiles.contains { $0.configuration.credentialRef == ref }
        if removed.configuration.localProvider == nil && !stillReferenced {
            keychain.delete(account: ref)
            return (wasActive, ref)
        }
        return (wasActive, nil)
    }

    // MARK: External MCP

    /// The link socket only listens while at least one instance is enabled.
    func refreshMCPServer() {
        let allInstances = MCPInstanceStore(store).all()
        let shouldListen = (settings.mcpEnabled ?? true) && allInstances.contains { $0.enabled }
        if shouldListen, mcpServer == nil {
            let server = MCPLinkServer(gateway: gateway)
            do {
                try server.start()
                mcpServer = server
                mcpServerError = nil
            } catch {
                mcpServerError = String(format: NSLocalizedString("本地连接启动失败：%@", comment: ""), String(describing: error))
            }
        } else if !shouldListen {
            mcpServerError = nil
            mcpServer?.stop()
            mcpServer = nil
        }
    }

    func syncMCPInstancesWithSettings() {
        let store = MCPInstanceStore(self.store)
        let capabilities = Array(settings.resolvedMCPCapabilities)
        let masterEnabled = settings.mcpEnabled ?? true
        for var inst in store.all() {
            let needsUpdate = Set(inst.sources) != settings.resolvedMCPCapabilities || inst.enabled != masterEnabled
            if needsUpdate {
                inst.sources = capabilities
                inst.enabled = masterEnabled
                try? store.update(inst)
            }
        }
        refreshMCPServer()
    }

    var isMCPListening: Bool { mcpServer != nil }
    /// External MCP clients are mid-request, or were within the last two minutes.
    var isMCPBusy: Bool { mcpServer?.isBusy(within: 120) == true }

    func notifySnippetsChangedFromTool() {
        snippetsRevision &+= 1; onSnippetsConfigChange?(); notifyCloudSyncSnippetsChanged()
    }

    static var bridgeExecutablePath: String {
        Bundle.main.bundleURL.appending(path: "Contents/MacOS/asky-mcp").path
    }

    nonisolated private static func makeBuiltinToolsConfig(
        store: LocalStore,
        reader: SettingsReader,
        exchange: ExchangeRateService,
        tools: ToolService,
        host: BuiltinToolHostBox
    ) -> AskyBuiltinToolsConfig {
        let loadPrefs: @Sendable () -> SettingsPreferences = {
            store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self) ?? SettingsPreferences()
        }
        let mutatePrefs: @Sendable ((inout SettingsPreferences) -> Void) -> SettingsPreferences = { edit in
            var prefs = loadPrefs()
            edit(&prefs)
            store.setCodableSetting(SettingsPreferences.key, prefs)
            Task { @MainActor in
                host.onPreferencesChanged()?(prefs)
            }
            return prefs
        }
        return AskyBuiltinToolsConfig(
            store: store,
            exchange: exchange,
            quicklinks: { loadPrefs().quicklinks },
            windowRooms: { loadPrefs().windowRooms },
            windowTilingOptions: { loadPrefs().windowTilingOptions },
            enabledSystemActions: {
                let prefs = loadPrefs()
                let disabled = prefs.disabledSystemActions
                return Set(SystemActionID.allCases.filter { !disabled.contains($0.rawValue) })
            },
            snippetFormats: { SnippetRenderContext().formats },
            settingsSnapshot: {
                let s = reader.load()
                let p = loadPrefs()
                let shortcuts: [String: JSONValue] = [
                    "launcher": .string(p.hotKeyLabel),
                    "agentChat": .string(p.agentHotKeyLabel),
                    "clipboardHistory": .string(p.clipboardHotKeyLabel),
                    "windowSearch": .string(p.windowSearchHotKeyLabel),
                    "menuSearch": .string(p.menuSearchHotKey?.label ?? ""),
                    "snippets": .string(p.snippetsHotKey?.label ?? ""),
                    "notepad": .string(p.notepadHotKey?.label ?? ""),
                    "windowManagement": .string(p.windowManagementHotKey?.label ?? ""),
                    "systemActions": .string(p.systemActionsHotKey?.label ?? ""),
                    "systemSettings": .string(p.systemSettingsHotKey?.label ?? ""),
                ]
                var defaultKeywords: [String: String] = [
                    "clipboard": "cb",
                    "snippets": "sn",
                    "notepad": "note",
                    "notepad-create": "nc",
                    "notepad-search": "ns",
                    "windowSearch": "sw",
                    "windowManagement": "wm",
                    "systemActions": "sa",
                    "systemSettings": "ss",
                    "menuItems": "menu",
                    "files": "file",
                    "apps": "app",
                    "quicklinks": "ql",
                    "shortcuts": "sc",
                    "calculatorHistory": "calc",
                    "math": "math",
                    "unit": "unit",
                    "currency": "fx",
                    "terminal": s.terminalCommandKeyword,
                ]
                if p.contactsEnabled {
                    for command in ContactsCommand.allCases where !p.disabledSearchCommands.contains(command.rawValue) {
                        defaultKeywords[command.rawValue] = command.entry.2
                    }
                }
                for feature in BuiltInSearchFeature.allCases where p[keyPath: feature.enabledKey] {
                    if feature == .browserSearch && !s.enabledSources.contains(.chrome) { continue }
                    for id in feature.commandIDs {
                        defaultKeywords[id] = Self.searchCommands.first { $0.0 == id }?.2
                    }
                }
                var keywordsObj: [String: JSONValue] = [:]
                for (key, fallback) in defaultKeywords {
                    keywordsObj[key] = .string(p.commandKeywords[key] ?? fallback)
                }
                var general: [String: JSONValue] = [
                    "appearance": .string(p.appearance),
                    "brandColor": .string(p.brandColor),
                    "language": .string(p.language.rawValue),
                    "defaultCurrency": .string(p.defaultCurrencyCode),
                    "defaultTimeZone": .string(p.defaultTimeZoneIdentifier),
                    "useNumberGroupingSeparator": .bool(p.useNumberGroupingSeparator),
                    "clipboardRecordingEnabled": .bool(s.clipboardEnabled),
                    "clipboardRetentionHours": .number(Double(s.clipboardRetention.rawValue)),
                    "calculatorHistoryRetentionDays": .number(Double(s.calculatorHistoryRetention.rawValue)),
                    "snippetAutoExpandEnabled": .bool(p.snippetAutoExpandEnabled),
                ]
                if ToolAccess.denial(for: .quicklinks) == nil { general["quicklinksCount"] = .number(Double(p.quicklinks.count)) }
                if p.windowManagementEnabled && ToolAccess.denial(for: .windowManagement) == nil {
                    general["windowRoomsCount"] = .number(Double(p.windowRooms.count))
                }
                if p.snippetsEnabled && ToolAccess.denial(for: .snippets) == nil {
                    general["snippetsCount"] = .number(Double(SnippetStore(store).all().count))
                }
                if p.notepadEnabled && ToolAccess.denial(for: .notepad) == nil {
                    general["notepadCount"] = .number(Double(NotepadStore(store).notes().count))
                }
                let sources = p.activeSources(in: s.enabledSources).map(\.rawValue).sorted().map(JSONValue.string)
                return [
                    "shortcuts": .object(shortcuts),
                    "keywords": .object(keywordsObj),
                    "general": .object(general),
                    "sources": .array(sources),
                ]
            },
            onScriptsChanged: {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .askyScriptsDidChangeFromTool, object: nil)
                }
            },
            onSnippetsChanged: {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .askySnippetsDidChangeFromTool, object: nil)
                }
            },
            onNotepadChanged: {
                Task { @MainActor in
                    host.onNotepadChanged()?()
                }
            },
            saveQuicklink: { quicklink in
                _ = mutatePrefs { prefs in
                    if let idx = prefs.quicklinks.firstIndex(where: { $0.id == quicklink.id }) {
                        prefs.quicklinks[idx] = quicklink
                    } else {
                        prefs.quicklinks.append(quicklink)
                    }
                }
            },
            deleteQuicklink: { id in
                var removed = false
                _ = mutatePrefs { prefs in
                    let before = prefs.quicklinks.count
                    prefs.quicklinks.removeAll { $0.id == id }
                    removed = prefs.quicklinks.count < before
                }
                return removed
            },
            saveWindowRoom: { room in
                _ = mutatePrefs { prefs in
                    if let idx = prefs.windowRooms.firstIndex(where: { $0.id == room.id }) {
                        prefs.windowRooms[idx] = room
                    } else {
                        prefs.windowRooms.append(room)
                    }
                }
            },
            searchApps: { query, limit in
                guard let handler = host.searchApps() else { return [] }
                return await handler(query, limit)
            },
            enableFeature: { feature in
                guard let handler = host.enableFeature() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
                }
                try handler(feature)
            },
            openRoute: { rawURL in
                guard let handler = host.openRoute() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
                }
                return await handler(rawURL)
            },
            openChat: { prompt, convID, startNew in
                guard let handler = host.openChat() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持打开 AI 对话"))
                }
                let ok = await handler(prompt, convID, startNew)
                guard ok else {
                    throw ToolError(.adapterFailure, CoreLocalization.text("无法打开 AI 对话窗口"))
                }
                var out: [String: JSONValue] = ["opened": true, "newConversation": .bool(startNew)]
                if let convID { out["conversationID"] = .string(convID) }
                if let prompt { out["prompt"] = .string(prompt) }
                return .object(out)
            },
            runtimeStatus: {
                let s = reader.load()
                let p = loadPrefs()
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
                let listening = await MainActor.run { host.isMCPListening()?() ?? false }
                var status: [String: JSONValue] = [
                    "appVersion": .string(version),
                    "mcpListening": .bool(listening),
                    "enabledSources": .array(p.activeSources(in: s.enabledSources).map(\.rawValue).sorted().map(JSONValue.string)),
                ]
                if p.pluginsEnabled && ToolAccess.denial(for: .plugins) == nil {
                    status["pluginsCount"] = .number(Double(await tools.plugins.installed().count))
                    status["enabledSkillsCount"] = .number(Double(await tools.capabilities.skills().filter(\.enabled).count))
                }
                return .object(status)
            },
            pluginsCatalog: {
                let installedPlugins = await tools.plugins.installed()
                let skills = await tools.capabilities.skills()
                let pluginRows: [JSONValue] = installedPlugins.map { plugin in
                    let toolNames = plugin.manifest.tools.map { "plugin_\(plugin.id)__\($0.name)" }
                    return [
                        "id": .string(plugin.id),
                        "name": .string(plugin.manifest.name),
                        "version": .string(plugin.manifest.version),
                        "enabled": .bool(plugin.enabled),
                        "needsConfiguration": .bool(plugin.needsConfiguration),
                        "tools": .array(toolNames.map(JSONValue.string)),
                    ]
                }
                let skillRows: [JSONValue] = skills.map { skill in
                    [
                        "name": .string(skill.name),
                        "summary": .string(skill.summary),
                        "enabled": .bool(skill.enabled),
                    ]
                }
                return [
                    "plugins": .array(pluginRows),
                    "skills": .array(skillRows),
                ]
            }
        )
    }
}

private final class BuiltinToolHostBox: @unchecked Sendable {
    typealias EnableFeature = @MainActor @Sendable (AskyFeature) throws -> Void
    private var _enableFeature: EnableFeature?
    func setEnableFeature(_ f: @escaping EnableFeature) { lock.withLock { _enableFeature = f } }
    func enableFeature() -> EnableFeature? { lock.withLock { _enableFeature } }

    private let lock = NSLock()
    private var _openRoute: (@MainActor @Sendable (String) async -> OpenRouteOutcome)?
    private var _openChat: (@MainActor @Sendable (String?, String?, Bool) -> Bool)?
    private var _searchApps: (@MainActor @Sendable (String, Int) async -> [JSONValue])?
    private var _onNotepadChanged: (@MainActor @Sendable () -> Void)?
    private var _onPreferencesChanged: (@MainActor @Sendable (SettingsPreferences) -> Void)?
    private var _isMCPListening: (@MainActor @Sendable () -> Bool)?

    func setOpenRoute(_ f: (@MainActor @Sendable (String) async -> OpenRouteOutcome)?) { lock.withLock { _openRoute = f } }
    func openRoute() -> (@MainActor @Sendable (String) async -> OpenRouteOutcome)? { lock.withLock { _openRoute } }

    func setOpenChat(_ f: (@MainActor @Sendable (String?, String?, Bool) -> Bool)?) { lock.withLock { _openChat = f } }
    func openChat() -> (@MainActor @Sendable (String?, String?, Bool) -> Bool)? { lock.withLock { _openChat } }

    func setSearchApps(_ f: (@MainActor @Sendable (String, Int) async -> [JSONValue])?) { lock.withLock { _searchApps = f } }
    func searchApps() -> (@MainActor @Sendable (String, Int) async -> [JSONValue])? { lock.withLock { _searchApps } }

    func setOnNotepadChanged(_ f: (@MainActor @Sendable () -> Void)?) { lock.withLock { _onNotepadChanged = f } }
    func onNotepadChanged() -> (@MainActor @Sendable () -> Void)? { lock.withLock { _onNotepadChanged } }

    func setOnPreferencesChanged(_ f: (@MainActor @Sendable (SettingsPreferences) -> Void)?) { lock.withLock { _onPreferencesChanged = f } }
    func onPreferencesChanged() -> (@MainActor @Sendable (SettingsPreferences) -> Void)? { lock.withLock { _onPreferencesChanged } }

    func setIsMCPListening(_ f: (@MainActor @Sendable () -> Bool)?) { lock.withLock { _isMCPListening = f } }
    func isMCPListening() -> (@MainActor @Sendable () -> Bool)? { lock.withLock { _isMCPListening } }
}
