import Adapters
import AppKit
import Contracts
import DirectActions
import LocalStore
import Router
import ScreenshotCore
import Search
import ToolService

/// Core Launcher coordinator. Domain-specific search, presentation helpers, and actions live in
/// `App/Sources/Launcher/LauncherModel+<Domain>.swift` and plug into `domainHandlers`.
@MainActor @Observable
final class LauncherModel {
    static let domainHandlers: [any LauncherDomainHandler] = [
        ApplicationsLauncherDomain(),
        QuickActionsLauncherDomain(),
        QuicklinksLauncherDomain(),
        PluginsLauncherDomain(),
        WindowManagementLauncherDomain(),
        MenuSearchLauncherDomain(),
        ContactsLauncherDomain(),
        SnippetsLauncherDomain(),
        NotepadLauncherDomain(),
        SystemActionsLauncherDomain(),
        SystemSettingsLauncherDomain(),
        SettingsPagesLauncherDomain(),
        AICapabilitiesLauncherDomain(),
    ]

    static let browserHistorySearchKind = "browser-history-search"
    static let bookmarkSearchKind = "bookmark-search"
    static let fileSearchKind = "file-search"

    let applicationOpener: @MainActor (URL) async throws -> Void
    let terminalOpener: @MainActor (String, URL, LauncherTerminalApplication) async throws -> Void
    #if DEBUG
    @ObservationIgnored var onCopyCommandLink: ((URL) -> Void)?
    #endif
    let transientCopier: @MainActor (String) -> Bool
    let resultCopier: @MainActor (String) -> Bool
    let urlOpener: @MainActor (URL) -> Bool
    let resolveWebBrowser: @Sendable (String) async -> URL?
    let quicklinkTargetOpener: @MainActor (URL, URL) async throws -> Void
    let clipboardTextProvider: @MainActor () -> String

    let typeMenu = LauncherTypeMenu<LauncherFileType>()
    var fileType: LauncherFileType = .all
    var showsFileTypeFilter: Bool { filter == .files || folderScope != nil }
    var filter = LauncherFilter.all
    var filterText = ""
    var quicklinkScope: Quicklink?
    var quicklinkText = ""

    var pluginCommands: [PluginLauncherCommand] = []
    var preparedPluginCommands: [(entry: PluginLauncherCommand, candidate: FuzzyMatch.PreparedCandidate)] = []
    var pluginUI: PluginUISession?
    var headlessPlugin: PluginUISession?
    var pluginScope: PluginLauncherCommand? {
        didSet {
            if oldValue != pluginScope {
                pluginUI?.close()
                pluginUI = nil
            }
        }
    }
    var pluginText = ""
    @ObservationIgnored var pluginCatalogTask: Task<Void, Never>?
    @ObservationIgnored var pluginTask: Task<Void, Never>?
    var pluginRunID: UUID?

    var systemActionStates: [SystemActionID: SystemActionState] = [:]
    @ObservationIgnored var systemActionProbeTask: Task<Void, Never>?
    @ObservationIgnored var lastNowPlayingProbe: ContinuousClock.Instant?
    @ObservationIgnored var quicklinkClipboard: (count: Int, text: String)?
    @ObservationIgnored private var appliedHiddenPaths: Set<String> = []
    var nowPlayingSnapshot: NowPlayingSnapshot?
    @ObservationIgnored var nowPlayingTransportTask: Task<Void, Never>?
    @ObservationIgnored var windowActionTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var isPresented = false
    @ObservationIgnored private var needsProviderRefresh = false
    /// Last browser-row icon batch handed to the shared favicon cache.
    @ObservationIgnored private var prefetchedSiteIconKey: String?
    var isConfirmingAction = false
    @ObservationIgnored var nowPlayingProbeTask: Task<Void, Never>?

    @ObservationIgnored var ownSearchWindows: @MainActor () -> [LauncherWindowSnapshot.OwnWindow] = { [] }
    var windowSnapshot: LauncherWindowSnapshot?
    @ObservationIgnored private var browserTerminationObserver: NSObjectProtocol?
    var windowTerminationObserver: NSObjectProtocol?
    var windowSpaceObserver: NSObjectProtocol?
    @ObservationIgnored var windowRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var contactStatusOverride: (@MainActor () -> PermissionState)?
    var contactsPermission: @MainActor () -> PermissionState {
        get { contactStatusOverride ?? { SystemPermissions.contactsState } }
        set { contactStatusOverride = newValue }
    }

    private func rootContactStatus() async -> PermissionState {
        if let contactStatusOverride { return contactStatusOverride() }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: SystemPermissions.contactsState)
            }
        }
    }
    var requestContactsPermission: @MainActor () async -> PermissionState = {
        (try? await SystemPermissions.request(.contacts)) ?? SystemPermissions.contactsState
    }
    var saveContact: @Sendable (ContactsBridge, ContactsBridge.NewContact) async throws -> Void = { bridge, input in
        _ = try await Task.detached(priority: .userInitiated) { try bridge.createContact(input) }.value
    }
    var supportsFaceTimeAudio = URL(string: "facetime-audio:").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil
    var loadContactEdit: @MainActor (ContactsBridge, String) async throws -> ContactsBridge.Edit = { bridge, id in
        try await Task.detached(priority: .userInitiated) { try bridge.beginEdit(id: id) }.value
    }
    var saveContactEdit: @MainActor (ContactsBridge, ContactsBridge.Edit, ContactsBridge.NewContact) async throws -> Void = { bridge, edit, input in
        try await Task.detached(priority: .userInitiated) { try bridge.saveEdit(edit, input: input) }.value
    }
    var confirmContactDeletion: @MainActor (String) async -> Bool = { name in
        guard let window = NSApp.keyWindow as? LauncherPanel else { return false }
        let alert = AppDialog.make()
        alert.messageText = L10n.text("删除联系人", table: .launcher)
        alert.informativeText = L10n.format("从通讯录中删除「%@」？", table: .launcher, name)
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        alert.addDeliberateButton(L10n.text("删除"), risk: .destructive)
        return await AppDialog.present(alert, for: window) == .alertSecondButtonReturn
    }
    var removeContact: @MainActor (ContactsBridge, String, String) async throws -> Void = { bridge, id, name in
        try await Task.detached(priority: .userInitiated) { try bridge.deleteContact(id: id, expectedName: name) }.value
    }
    @ObservationIgnored var contactsPermissionTask: Task<Void, Never>?
    var menuSnapshot: ApplicationMenuSnapshot?
    @ObservationIgnored var menuSnapshotTask: Task<Void, Never>?
    var menuSnapshotTargetPID: pid_t?
    var menuSearchOpenedDirectly = false
    var filterOpenedDirectly = false
    @ObservationIgnored var menuAccessibilityChecker: @MainActor () -> Bool = { ToolService.isAccessibilityTrusted }
    @ObservationIgnored var menuSnapshotLoader: @Sendable (pid_t) async throws -> ApplicationMenuSnapshot = { pid in
        try await ToolService.applicationMenuSnapshot(for: pid)
    }
    @ObservationIgnored var menuItemExecutor: @MainActor (String, ApplicationMenuSnapshot) async throws -> Void = { id, snapshot in
        try await ToolService.performApplicationMenuItem(id, in: snapshot)
    }
    weak var behindLauncherOwnWindow: NSWindow?
    var behindLauncherExternalPID: pid_t?
    var onFormChange: (Bool) -> Void = { _ in }
    var activeForm: LauncherForm? {
        didSet { onFormChange(activeForm != nil) }
    }
    var snippetForm: SnippetForm? {
        get {
            guard case .snippet(let form) = activeForm else { return nil }
            return form
        }
        set { activeForm = newValue.map(LauncherForm.snippet) }
    }
    var snippetRows: [Snippet] = []
    var notepadSearchRows: [NoteItem] = []
    let tagMenu = LauncherTagMenu()
    /// Tag selections belong to the current browser and reset when switching scopes.
    var selectedTags: Set<String> = []
    var snippetPasteTarget: ClipboardPasteTarget = .unavailable
    var isClipboardScope = false
    var clipboardScopeText = ""
    var windowActionFullScreen: Bool? = false
    var windowActionCanMoveDisplay = ToolService.launcherHasMultipleDisplays

    var folderStack: [(url: URL, previousText: String)] = []
    var folderText = ""
    var lastSearchedFolder: URL?
    var folderScope: URL? { folderStack.last?.url }

    var storedInputState = LauncherInputState()
    /// Always parse with the current terminal keyword from settings.
    var inputState: LauncherInputState {
        get {
            var state = storedInputState
            state.terminalKeyword = terminalTrigger
            if state.terminal && terminalTrigger.isEmpty {
                state = LauncherInputState()
                state.terminalKeyword = ""
            }
            state.tabToken = app.isSearchCommandEnabled("tabs") ? app.commandKeyword("tabs") : ""
            state.browserHistoryToken = canSearchBrowserHistory ? app.commandKeyword("browserHistory") : ""
            state.bookmarkToken = app.isSearchCommandEnabled("bookmark") ? app.commandKeyword("bookmark") : ""
            state.linkToken = app.isSearchCommandEnabled("link") ? app.commandKeyword("link") : ""
            state.aiToken = app.isSearchCommandEnabled("ai") ? app.commandKeyword("ai") : ""
            return state
        }
        set {
            // A fresh tab scope must recheck Automation even if root search cached a denial.
            if newValue.tabs && !storedInputState.tabs { chrome.invalidate() }
            storedInputState = newValue
        }
    }

    /// A space may enter a unique scope. Shared triggers stay in the result list until selected.
    private func enterRootCommand(_ value: String) -> Bool {
        guard !hasScope else { return false }
        if prepareCommandChoices(value) {
            update()
            return true
        }
        return enterQuicklinkCommand(value) || enterPluginCommand(value) || enterCategoryCommand(value)
    }

    private func prepareCommandChoices(_ value: String) -> Bool {
        let input = value.drop(while: \.isWhitespace)
        guard let separator = input.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(input[..<separator])
        // Reuse the rows already displayed when the user presses Space. Pasted input
        // needs a fresh lookup, but ordinary typing after the first space does not.
        if inputState.pendingKeyword != token {
            if !hasScope, !hasStaleResults, case .search = cachedRoute {
                if inputState.text == token {
                    guard results.lazy.filter({ self.isExactTrigger($0, query: token) }).prefix(2).count == 2 else { return false }
                } else if inputState.text.hasPrefix(token + " ") {
                    return false
                } else if commandChoices(for: token).count < 2 { return false }
            } else if commandChoices(for: token).count < 2 { return false }
        }
        inputState.showChoices(for: token, input: String(input))
        return true
    }

    private func commandChoices(for token: String) -> [SearchResult] {
        let matches = commandResults(for: token).filter { isExactTrigger($0, query: token) && isPermitted($0) }
        return matches + pluginCommands.compactMap {
            $0.command.keyword?.caseInsensitiveCompare(token) == .orderedSame ? pluginEntry($0, kind: "plugin-command") : nil
        }
    }

    var pendingCommandArgument: String {
        guard let token = inputState.pendingKeyword else { return "" }
        return String(inputState.text.dropFirst(token.count + 1))
    }

    var query: String {
        get {
            return isClipboardScope ? clipboardScopeText : quicklinkScope != nil ? quicklinkText : pluginScope != nil ? pluginText : folderScope != nil ? folderText : filter == .all ? inputState.rawQuery : filterText
        }
        set {
            let newValue = CompletionTextField.searchText(newValue)
            if inputState.hasScope { inputState.leaveCommand() }
            if enterRootCommand(newValue) { return }
            if isClipboardScope { clipboardScopeText = newValue }
            else if quicklinkScope != nil { quicklinkText = newValue }
            else if pluginScope != nil { pluginText = newValue }
            else if folderScope != nil { folderText = newValue }
            else if filter == .all { inputState.replaceRawQuery(newValue, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks) }
            else { filterText = newValue }
            update()
        }
    }

    var results: [SearchResult] = []
    var isSearching = false
    /// Bumped on every input change. Rows published for an older revision belong to a
    /// superseded query, so they must neither stay on screen nor be executed.
    var inputRevision = 0
    /// Revision the rows currently held in `results` were published for.
    var publishedRevision = 0

    var currencyConversion: CurrencyResult?
    var timeZoneConversion: TimeZoneConversionResult? { timeZoneConversions.first }
    var timeZoneConversions: [TimeZoneConversionResult] = []

    var selection = 0 {
        didSet { if selection != oldValue { closeActionsMenu() } }
    }
    @ObservationIgnored var actionsMenuFrame = CGRect.zero
    var isActionsMenuPresented = false
    @ObservationIgnored var appMenuFrame = CGRect.zero
    var isAppMenuPresented = false {
        didSet {
            guard oldValue != isAppMenuPresented else { return }
            // The logo can open the menu from a compact, empty root. Load and
            // retire the same feed as the expanded preset without changing it.
            if launcherWindowMode == .compact, activeForm == nil, terminal == nil {
                refreshForWindowModeChange()
            }
            if !isAppMenuPresented, activeForm == nil, !isActionsMenuPresented, !typeMenu.isPresented, !tagMenu.isPresented,
               let mainField = calendarBrowser?.filter.mainField ?? typeMenu.mainField,
               let window = mainField.window, window.isKeyWindow {
                window.makeFirstResponder(mainField)
                if let editor = mainField.currentEditor() as? NSTextView, !editor.hasMarkedText() {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                }
            }
        }
    }
    var actionSelection = 0
    var actionNavigation = MoreActionsNavigation()
    var actionSearchQuery = "" {
        didSet {
            if actionSearchQuery != oldValue {
                actionSelection = 0
            }
        }
    }
    var applicationStateRevision: UInt64 = 0
    var actionMenuTarget: SearchResult?
    var terminal: TerminalSession?
    var status: String?
    /// Transient feedback shown above the shell, like the clipboard panel's toast.
    var toast: StatusToast?
    @ObservationIgnored var toastTask: Task<Void, Never>?

    var actionPreferences: SettingsPreferences { app.preferences }
    var launcherWindowMode: LauncherWindowMode { app.preferences.launcherWindowMode }
    var showsExpandedHome: Bool { launcherWindowMode == .expanded || isAppMenuPresented }

    let app: AppModel
    let apps: AppsProvider
    let files: SpotlightProvider
    var chrome = ChromeTabsProvider()
    let shortcuts: ShortcutsProvider
    var coordinator: SearchCoordinator
    var tabCoordinator: SearchCoordinator?
    /// History and bookmarks are searched exclusively in their own scopes.
    var historyCoordinator: SearchCoordinator?
    var bookmarkCoordinator: SearchCoordinator?
    let searchProviders: [any SearchProvider]?
    var searchProviderCount = 0
    var searchSources: Set<SearchSource> = []
    private var configuredShowFilesInRootSearch = false
    private var configuredFileSearch = true
    var remainingSearchProviders = 0
    var batches: [SearchBatch] = []
    var direct: [SearchResult] = []
    var builtInCommandIDs: [String: String] = [:]
    var isShowingDefaultExpandedResults = false
    var defaultExpandedSectionOverrides: [String: String] = [:]
    @ObservationIgnored var chromeSwitchTask: Task<Void, Never>?
    @ObservationIgnored var chromeAccessTask: Task<Void, Never>?
    private var chromeRevision = 0
    let chromeAccessOverride: Bool?
    var chromeBookmarkAccessAllowed = false
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var fileIndexRefreshTask: Task<Void, Never>?
    @ObservationIgnored var defaultAppsTask: Task<Void, Never>?
    @ObservationIgnored var currencyTask: Task<Void, Never>?
    @ObservationIgnored var terminalTask: Task<Void, Never>?
    var pendingApplicationLaunch = false
    var isConfirmingQuit = false
    var cachedRoute: Route = .empty
    var calculatorSnapshot: CalculatorHistorySnapshot?
    @ObservationIgnored var calculatorHistoryTask: Task<Void, Never>?
    @ObservationIgnored var historySelectionAfterDelete: Int?
    @ObservationIgnored var fileAvailability: [String: Bool] = [:]
    @ObservationIgnored var fileAvailabilityTask: Task<Void, Never>?

    var onQuit: () -> Void = { NSApp.terminate(nil) }
    var onWillHide: () -> Void = {}
    var onHide: () -> Void = {}
    var onHidePreservingState: (() -> Void)?
    var onQuickPreview: (LauncherQuickPreview) -> Void = { _ in }
    var onAskAI: (String) -> Void = { _ in }
    var onOpenNewChat: (() -> Void)?
    var onOpenNotepad: ((NotepadCommand) -> Void)?
    var onOpenNotepadNote: ((String) -> Void)?
    var onExecuteScreenshot: ((ScreenshotCommand, Bool, pid_t?) -> Void)?
    var onAskAIHandoff: ((AgentDraftHandoff) -> Void)?
    var onEnterClipboard: (String) -> Void = { _ in }
    var onLeaveClipboard: () -> Void = {}

    init(app: AppModel, searchProviders: [any SearchProvider]? = nil, chromeBookmarkAccessAllowed: Bool? = nil,
         applicationOpener: @escaping @MainActor (URL) async throws -> Void = { try await ToolService.openLauncherApplication($0) },
         terminalOpener: @escaping @MainActor (String, URL, LauncherTerminalApplication) async throws -> Void = {
             try await ToolService.openLauncherTerminal(command: $0, workingDirectory: $1, application: $2)
         },
         transientCopier: @escaping @MainActor (String) -> Bool = { ClipboardAccess.copyTransient($0) },
         resultCopier: @escaping @MainActor (String) -> Bool = { ToolService.copyCalculatorResult($0) },
         urlOpener: @escaping @MainActor (URL) -> Bool = { ToolService.openLauncherURL($0) },
         resolveWebBrowser: @escaping @Sendable (String) async -> URL? = { id in
             WebSearchBrowser.resolve(id, in: await WebSearchBrowser.installed())
         },
         quicklinkTargetOpener: @escaping @MainActor (URL, URL) async throws -> Void = { try await ToolService.openLauncherTarget($0, withApplicationAt: $1) },
         clipboardTextProvider: @escaping @MainActor () -> String = { ClipboardAccess.currentText() }) {
        self.app = app
        self.applicationOpener = applicationOpener
        self.terminalOpener = terminalOpener
        self.urlOpener = urlOpener
        self.resolveWebBrowser = resolveWebBrowser
        self.transientCopier = transientCopier
        self.resultCopier = resultCopier
        self.quicklinkTargetOpener = quicklinkTargetOpener
        self.clipboardTextProvider = clipboardTextProvider
        self.searchProviders = searchProviders
        self.chromeAccessOverride = chromeBookmarkAccessAllowed
        apps = searchProviders == nil ? app.launcherApps : AppsProvider()
        shortcuts = searchProviders == nil ? app.launcherShortcuts : ShortcutsProvider()
        appliedHiddenPaths = app.preferences.hiddenApplicationPaths
        apps.setHiddenPaths(appliedHiddenPaths)
        shortcuts.setHiddenNames(app.preferences.hiddenShortcutNames)
        let reader = SettingsReader(store: app.store)
        files = SpotlightProvider(
            cacheDirectory: searchProviders == nil
                ? app.store.root.appendingPathComponent("Caches/FileIndex", isDirectory: true)
                : nil,
            usageStore: searchProviders == nil ? app.launcherUsage : nil,
            indexProtection: { reader.load().indexProtection },
            respectGitignore: { reader.load().respectsGitignore },
            settings: {
                let s = reader.load()
                return (s.fileScopes.map { URL(filePath: $0) }, s.excludedDirectories)
            }
        )
        coordinator = SearchCoordinator(providers: [])
        if searchProviders == nil {
            app.launcherUsage.onChanged = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isPresented, self.isShowingDefaultExpandedResults else { return }
                    self.populateDefaultExpandedResults()
                }
            }
            apps.onIndexChanged = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.app.applicationIndexRevision &+= 1
                    let hasQuery = !self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    guard hasQuery || self.isShowingDefaultExpandedResults || self.filter == .applications else { return }
                    self.refreshProvidersIfPresented()
                }
            }
            files.onIndexChanged = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Folder browsing reads the folder directly, not the index.
                    if self.folderScope != nil { return }
                    let hasQuery = !self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    // A stream of filesystem events must not restart a pending recents query or
                    // pull selection back to the first row while the user browses it.
                    if self.filter == .files, !hasQuery {
                        if self.isSearching || !self.results.isEmpty { return }
                        self.refreshProvidersIfPresented()
                        return
                    }
                    guard self.filter == .files
                        || (self.filter == .all && self.app.preferences.includesRootFiles && hasQuery) else {
                        return
                    }
                    // Replacing cached file rows in place keeps the selection, scroll position
                    // and running search; update() would snap the list back to the first row.
                    self.scheduleFileIndexRefresh()
                }
            }
        }
        rebuildProviders()
        if searchProviders == nil { prewarm() }
        // Locale tables are independent of provider indexing. A simultaneous read of
        // a Swift static would block the main thread until initialization finishes.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            TimeZoneConverter.prewarm()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.timeZonesReady = true
                guard self.deferredZoneRevision == self.inputRevision,
                      TimeZoneConverter.parse(self.query, defaultTarget: self.app.preferences.defaultTimeZoneIdentifier) != nil
                else { return }
                self.update()
            }
        }
    }

    isolated deinit {
        stopObservingWindowTerminations()
        if let browserTerminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(browserTerminationObserver) }
    }

    /// Pays every per-process first-use cost in the background so the first search after
    /// launch is as fast as later ones. Chrome is skipped: it may raise an automation prompt.
    private func prewarm() {
        app.launcherUsage.prewarm()
        apps.prewarm()
        files.prewarm()
        Task.detached(priority: .userInitiated) {
            PinyinMatcher.prewarm()
            CurrencyQuery.prewarm()
        }
        let apps = apps
        Task.detached(priority: .utility) {
            ToolService.prewarmLauncherIcons(filePaths: Array(apps.applicationPaths().prefix(12)))
        }
    }

    func rebuildProviders() {
        pluginCatalogTask?.cancel()
        pluginCatalogTask = Task { [weak self] in
            guard let self else { return }
            let loaded = await self.app.tools.plugins.launcherCommands()
            let commands = self.app.preferences.pluginsEnabled ? loaded : []
            guard !Task.isCancelled, commands != self.pluginCommands else { return }
            self.pluginCommands = commands
            self.preparedPluginCommands = commands.map { entry in
                let text = [entry.command.title, entry.command.keyword ?? "", entry.pluginName].joined(separator: " ")
                return (entry, FuzzyMatch.PreparedCandidate(text))
            }
            if let scope = self.pluginScope, !commands.contains(where: { $0 == scope }) {
                self.pluginTask?.cancel()
                self.pluginRunID = nil
                self.pluginScope = nil
                self.pluginText = ""
            }
            guard self.isPresented else { self.needsProviderRefresh = true; return }
            if self.pluginUI != nil { return }
            if self.pluginRunID == nil, !self.enterRootCommand(self.query) { self.update() }
        }
        if searchProviders == nil {
            apps.prewarm()
            if app.preferences.fileSearchEnabled {
                let files = files
                Task.detached(priority: .userInitiated) { files.refreshIndex() }
            }
        }
        rebuildChromeProviders()
    }

    func chromeConfigurationChanged(commandsOnly: Bool = false) {
        chromeRevision += 1
        chromeSwitchTask?.cancel()
        if commandsOnly {
            // st is a command preference. Leave the provider, verified grants
            // and any in-flight access check intact.
            configureProviders()
        } else {
            chrome.invalidate()
            rebuildChromeProviders()
            BrowserHistoryService.clearCache()
        }
        if let target = actionMenuTarget, [.chromeTab, .bookmark, .browserHistory, .link].contains(target.source) { closeActionsMenu() }
        if isBrowserHistoryScope || (isTabScope && !canSearchTabs) || (isBookmarkScope && !canSearchBookmarks) {
            searchTask?.cancel()
            inputRevision += 1
            inputState.replaceRawQuery("", keywords: app.keywords)
            isSearching = false
        }
        let keepTypedLinks = isLinkScope
        results.removeAll {
            [.chromeTab, .bookmark, .browserHistory].contains($0.source) || ($0.source == .link && !keepTypedLinks) ||
                ($0.target.kind == "search-command" && BuiltInSearchFeature.browserSearch.commandIDs.contains($0.target.identifier))
        }
        batches.removeAll { [.chromeTab, .bookmark, .browserHistory, .link].contains($0.provider) }
        // The user may already have typed the trigger and a space during a permission check.
        if !hasScope, inputState.pendingKeyword == nil, query.contains(where: \.isWhitespace) {
            var state = inputState
            state.edit(query, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            if state.tabs || state.bookmarks || state.browserHistory { inputState = state }
        }
        refreshProvidersIfPresented()
    }

    private func refreshProvidersIfPresented() {
        guard isPresented else { needsProviderRefresh = true; return }
        update()
    }

    /// FSEvents deliver bursts when the index catches up at launch and updates while the user
    /// is scrolling. Coalesce them into an in-place refresh of cached file rows.
    private func scheduleFileIndexRefresh() {
        guard isPresented else { needsProviderRefresh = true; return }
        fileIndexRefreshTask?.cancel()
        let revision = inputRevision
        fileIndexRefreshTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, self.isCurrentAction(revision), self.isPresented else { return }
            self.refreshFileRowsInPlace()
        }
    }

    private func refreshFileRowsInPlace() {
        guard filter == .all || filter == .files,
              folderScope == nil, quicklinkScope == nil, pluginScope == nil, !isClipboardScope,
              !inputState.hasScope, inputState.pendingKeyword == nil,
              filter.includes(.file), searchSources.contains(.file),
              !isShowingDefaultExpandedResults else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let activeType = filter == .files ? fileType : .all
        let fileLimit = filter == .all ? 5 : filter.providerLimit
        guard let warmFiles = files.searchCached(trimmed, limit: fileLimit, type: activeType,
                                                 requireRootThreshold: filter == .all) else { return }
        // Without full-disk coverage Spotlight supplements the file rows; leave those
        // rows to the running query instead of replacing them with cache-only matches.
        let cacheOwnsFileRows = files.isAuthoritativeCache || warmFiles.count >= fileLimit
            || (filter == .all && !LocalFileIndex.satisfiesRootSearchThreshold(trimmed))
        guard cacheOwnsFileRows else { return }
        let currentFiles = batches.first { $0.provider == .file }?.results ?? []
        guard currentFiles != warmFiles else { return }
        batches.removeAll { $0.provider == .file }
        batches.append(SearchBatch(queryID: QueryID(0), provider: .file, results: warmFiles))
        publish()
    }

    private func rebuildChromeProviders() {
        chromeAccessTask?.cancel()
        chrome = ChromeTabsProvider(bridge: .init(browsers: app.browserSearch.tabSources))
        if browserTerminationObserver == nil, searchProviders == nil, app.browserSearch.tabSources.contains(where: \.mayIncludePrivateTabs) {
            browserTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: NSWorkspace.shared, queue: .main
            ) { [weak self] note in
                let running = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let browser = SearchBrowser.allCases.first(where: {
                    $0.mayIncludePrivateTabs && $0.bundleID == running?.bundleIdentifier
                }) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.app.browserSearch.tabSources.contains(browser) else { return }
                    self.chromeConfigurationChanged()
                }
            }
        }
        chromeBookmarkAccessAllowed = app.chromeEnabled && (chromeAccessOverride ?? (searchProviders != nil || app.hasBrowserBookmarks))
        configureProviders()
        guard searchProviders == nil else { return }
        chromeAccessTask = Task { [weak self] in
            guard let self else { return }
            await self.app.refreshBrowserHistoryAccess()
            guard !Task.isCancelled, self.app.chromeEnabled, self.chromeAccessOverride == nil else { return }
            let state = await self.app.refreshChromeBookmarkAccess()
            // Standalone launchers may have no AppDelegate to forward the access change.
            if !Task.isCancelled, (state == .authorized) != self.chromeBookmarkAccessAllowed {
                self.chromeConfigurationChanged()
            }
        }
    }

    func configureProviders() {
        configuredFileSearch = app.preferences.fileSearchEnabled
        coordinator.cancel()
        historyCoordinator?.cancel()
        bookmarkCoordinator?.cancel()
        tabCoordinator?.cancel()
        if let searchProviders {
            let history = searchProviders.filter { $0.source == .browserHistory && canSearchBrowserHistory }
            historyCoordinator = history.isEmpty ? nil : SearchCoordinator(providers: history, perProviderLimit: LauncherFilter.categoryLimit)
            let general = searchProviders.filter { ($0.source != .file || configuredFileSearch) && $0.source != .bookmark && $0.source != .browserHistory &&
                ($0.source != .chromeTab || canSearchTabs) && ($0.source != .link || canSearchBookmarks) && filter.includes($0.source) }
            let tabs = searchProviders.filter { $0.source == .chromeTab && canSearchTabs }
            tabCoordinator = tabs.isEmpty ? nil : SearchCoordinator(providers: tabs, perProviderLimit: LauncherFilter.categoryLimit)
            let marks = searchProviders.filter { $0.source == .bookmark && canSearchBookmarks }
            searchProviderCount = general.count
            searchSources = Set(general.map(\.source))
            coordinator = SearchCoordinator(providers: general, perProviderLimit: filter.providerLimit)
            bookmarkCoordinator = marks.isEmpty ? nil : SearchCoordinator(providers: marks, perProviderLimit: LauncherFilter.categoryLimit)
            return
        }
        let reader = SettingsReader(store: app.store)
        let sources = app.browserSearch
        let useTabs = canSearchTabs
        let revision = chromeRevision
        let snapshots = BrowserSearchSnapshots()
        historyCoordinator = nil
        if canSearchBrowserHistory {
            var authorized = sources
            authorized.historyEnabled = sources.historySources.filter { app.browserHistoryStates[$0] == .authorized }
            let history = authorized
            let access = app.settings.chromeBookmarkFolderAccess
            let provider = BrowserHistoryProvider(load: {
                try history.history(chromeAccess: access, snapshots: snapshots)
            }, onFailure: { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.chromeRevision == revision, self.isBrowserHistoryScope else { return }
                    await self.app.refreshBrowserHistoryAccess()
                }
            })
            historyCoordinator = SearchCoordinator(providers: [provider], perProviderLimit: LauncherFilter.categoryLimit)
        }
        let links = LinksProvider(knownSites: { [chrome] in
            guard !Task.isCancelled else { return [] }
            let settings = reader.load()
            guard settings.enabledSources.contains(.chrome) else { return [] }
            return ((try? sources.bookmarks(chromeAccess: settings.chromeBookmarkFolderAccess, snapshots: snapshots)) ?? []).map(\.url)
                + (useTabs ? chrome.cachedURLs : [])
        })
        configuredShowFilesInRootSearch = app.preferences.includesRootFiles
        var providers: [any SearchProvider] = [apps, shortcuts]
        if filter.includes(.contact), app.preferences.contactsEnabled {
            providers.append(ContactsSearchProvider(contacts: app.native.contacts, category: filter == .contacts))
        }
        if configuredFileSearch && (filter == .files || configuredShowFilesInRootSearch) {
            providers.append(filter == .files ? files.filtered(by: fileType) : files)
        }
        tabCoordinator = useTabs ? SearchCoordinator(providers: [chrome], perProviderLimit: LauncherFilter.categoryLimit) : nil
        if useTabs { providers.append(chrome) }
        if canSearchBookmarks {
            providers.append(links)
            bookmarkCoordinator = SearchCoordinator(providers: [ChromeBookmarksProvider(load: {
                try Task.checkCancellation()
                let settings = reader.load()
                guard settings.enabledSources.contains(.chrome) else { return [] }
                return try sources.bookmarks(chromeAccess: settings.chromeBookmarkFolderAccess, snapshots: snapshots)
            }, onFailure: { [weak self] query, _ in
                Task { @MainActor in
                    guard let self, revision == self.chromeRevision, self.isBookmarkScope, self.inputText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                    self.chromeBookmarkAccessAllowed = false
                    self.configureProviders()
                    self.inputState.replaceRawQuery(self.query, keywords: self.app.keywords, bookmarksEnabled: false)
                    self.refreshProvidersIfPresented()
                }
            })], perProviderLimit: LauncherFilter.categoryLimit)
        } else {
            bookmarkCoordinator = nil
        }
        providers = providers.filter { filter.includes($0.source) }
        searchProviderCount = providers.count
        searchSources = Set(providers.map(\.source))
        coordinator = SearchCoordinator(providers: providers, perProviderLimit: filter.providerLimit)
    }

    func suspendActions() {
        isPresented = false
        chromeSwitchTask?.cancel()
        chromeSwitchTask = nil
        terminalTask?.cancel()
        terminalTask = nil
        nowPlayingTransportTask?.cancel()
        nowPlayingTransportTask = nil
        for task in windowActionTasks.values { task.cancel() }
        windowActionTasks.removeAll()
    }

    var hasRetainableState: Bool {
        activeForm != nil || pluginUI != nil || hasScope
            || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || terminal != nil || status != nil
    }

    /// Suspends transient overlays and background tasks while keeping the current query, scope, or form intact across a passive hide.
    func suspendForHide() {
        deferredZoneRevision = nil
        suspendActions()
        isPresented = false
        closeActionsMenu()
        closeAppMenu()
        typeMenu.close()
        tagMenu.close()
        calendarBrowser?.filter.close()
        if isSearching || searchTask != nil {
            searchTask?.cancel()
            searchTask = nil
            coordinator.cancel()
            historyCoordinator?.cancel()
            bookmarkCoordinator?.cancel()
            tabCoordinator?.cancel()
            isSearching = false
            remainingSearchProviders = 0
            if activeForm == nil { needsProviderRefresh = true }
        }
        fileAvailabilityTask?.cancel()
        fileAvailabilityTask = nil
        chromeAccessTask?.cancel()
        behindLauncherOwnWindow = nil
        behindLauncherExternalPID = nil
        snippetPasteTarget = .unavailable
        toastTask?.cancel()
        toast = nil
    }

    /// Switching scopes also clears transient state, but keeps the visible panel active.
    func reset(preservingPresentation: Bool = false) {
        let wasPresented = isPresented
        closeAppMenu()
        suspendActions()
        isPresented = preservingPresentation && wasPresented
        needsProviderRefresh = false
        typeMenu.close()
        fileType = .all
        inputRevision += 1
        quicklinkScope = nil
        quicklinkText = ""
        pluginCatalogTask?.cancel()
        pluginTask?.cancel()
        systemActionProbeTask?.cancel()
        systemActionProbeTask = nil
        systemActionStates = [:]
        nowPlayingProbeTask?.cancel()
        nowPlayingProbeTask = nil
        lastNowPlayingProbe = nil
        quicklinkClipboard = nil
        fileAvailability = [:]
        fileAvailabilityTask?.cancel()
        fileAvailabilityTask = nil
        nowPlayingSnapshot = nil
        pluginRunID = nil
        pluginScope = nil
        pluginText = ""
        windowSnapshot = nil
        stopObservingWindowTerminations()
        cancelContactsPermission()
        cancelMenuSearchTask()
        menuSnapshot = nil
        menuSearchOpenedDirectly = false
        filterOpenedDirectly = false
        behindLauncherOwnWindow = nil
        behindLauncherExternalPID = nil
        folderStack = []
        folderText = ""
        lastSearchedFolder = nil
        closeActionsMenu()
        filter = .all
        filterText = ""
        chromeAccessTask?.cancel()
        coordinator.cancel()
        historyCoordinator?.cancel()
        bookmarkCoordinator?.cancel()
        tabCoordinator?.cancel()
        searchTask?.cancel()
        fileIndexRefreshTask?.cancel()
        fileIndexRefreshTask = nil
        defaultAppsTask?.cancel()
        defaultAppsTask = nil
        currencyTask?.cancel()
        batches = []
        direct = []
        results = []
        currencyConversion = nil
        timeZoneConversions = []
        isShowingDefaultExpandedResults = false
        defaultExpandedSectionOverrides = [:]
        pendingApplicationLaunch = false
        activeForm = nil
        snippetRows = []
        tagMenu.close()
        selectedTags.removeAll()
        snippetPasteTarget = .unavailable
        isClipboardScope = false
        clipboardScopeText = ""
        isSearching = false
        remainingSearchProviders = 0
        status = nil
        toastTask?.cancel()
        toast = nil
        if terminal?.exitCode != nil || terminal == nil { terminal = nil }
        chrome.invalidate()
        cachedRoute = .empty
        inputState.replaceRawQuery("", keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
    }

    func isCurrentAction(_ revision: Int) -> Bool {
        !Task.isCancelled && inputRevision == revision
    }

    func prepareForPresentation(resuming: Bool = false) {
        isPresented = true
        let refresh = needsProviderRefresh
        needsProviderRefresh = false
        guard !(resuming && activeForm != nil) else { return }
        if refresh, pluginUI == nil, pluginRunID == nil, enterRootCommand(query) { return }
        if refresh || (!resuming && launcherWindowMode == .expanded) { update() }
    }

    func refreshForWindowModeChange() {
        guard filter == .all, !hasScope,
              query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        update()
    }

    var canSearchTabs: Bool { app.isSearchCommandEnabled("tabs") }
    var browserHistoryAccessAllowed: Bool { app.hasBrowserHistory }
    var canSearchBrowserHistory: Bool { browserHistoryAccessAllowed && app.isSearchCommandEnabled("browserHistory") }
    var canSearchBookmarks: Bool { chromeBookmarkAccessAllowed && app.isSearchCommandEnabled("bookmark") }

    /// One rule for both display and execution: bookmarks, and links completed from Chrome
    /// bookmark/tab data, need the Chrome grant. The standalone `link` command only opens the
    /// URL the user typed, so it stays usable with the Chrome source off or unauthorized.
    func isPermitted(_ result: SearchResult) -> Bool {
        // Old feed and usage entries can outlive their provider.
        switch result.target.kind {
        case "script", "script-run": return false
        case "search-command" where AskyCommandLink.retiredScriptCommandIDs.contains(result.target.identifier): return false
        case SettingsPageCommands.resultKind where result.target.identifier == SettingsTab.scriptCommands.rawValue: return false
        default: break
        }
        if result.target.kind == "window-room" {
            guard let id = UUID(uuidString: result.target.identifier) else { return false }
            return app.preferences.windowManagementEnabled && app.preferences.enabledWindowRoom(id: id) != nil
        }
        if result.target.kind == "window-room-capture" { return app.preferences.windowManagementEnabled }
        if result.target.kind == "window-command" {
            guard let id = WindowTilingCommandID(rawValue: result.target.identifier) else { return false }
            return app.preferences.windowManagementEnabled && app.preferences.isWindowCommandVisibleInLauncher(id)
        }
        if result.target.kind == "terminal-command" || result.source == .terminal {
            return app.isSearchCommandEnabled("terminal")
        }
        if result.source == .file && !app.preferences.fileSearchEnabled { return false }
        if result.target.kind == Self.browserHistorySearchKind ||
            (result.target.kind == "search-command" && result.target.identifier == "browserHistory") {
            return canSearchBrowserHistory
        }
        if result.target.kind == "color-history" {
            return app.isSearchCommandEnabled("colorHistory") && colorEntry(for: result) != nil
        }
        if result.target.kind == "launcher-alias" {
            return app.preferences.aliases.contains {
                $0.target == result.target.identifier && $0.alias == result.title && app.preferences.isAliasEnabled($0)
            }
        }
        switch result.source {
        case .shortcut: return !app.preferences.hiddenShortcutNames.contains(result.target.identifier)
        case .app:
            if app.preferences.hiddenApplicationPaths.isEmpty { return true }
            if appliedHiddenPaths == app.preferences.hiddenApplicationPaths,
               let visible = apps.cachedVisibility(forPath: result.target.identifier) { return visible }
            return !app.preferences.isApplicationHidden(path: result.target.identifier)
        case .chromeTab:
            guard let browser = SearchBrowser.source(for: result) else { return canSearchTabs }
            return canSearchTabs && app.browserSearch.tabSources.contains(browser)
        case .browserHistory:
            guard isBrowserHistoryScope, canSearchBrowserHistory, let browser = SearchBrowser.source(for: result) else { return false }
            return app.browserSearch.historySources.contains(browser) && app.browserHistoryStates[browser] == .authorized
        case .bookmark:
            guard let browser = SearchBrowser.source(for: result) else { return canSearchBookmarks }
            return canSearchBookmarks && app.browserSearch.bookmarkSources.contains(browser)
        case .link: return canSearchBookmarks || inputState.links
        default: return true
        }
    }

    var isTabScope: Bool { inputState.tabs }
    var isBrowserHistoryScope: Bool { inputState.browserHistory }
    var isBookmarkScope: Bool { inputState.bookmarks }
    var isLinkScope: Bool { inputState.links }
    var isAIScope: Bool { inputState.ai }
    var isWindowSearch: Bool { filter == .windows }
    var isDirectFilterSession: Bool {
        (isMenuSearch && menuSearchOpenedDirectly)
            || filterOpenedDirectly
    }
    var hasScope: Bool { isClipboardScope || quicklinkScope != nil || pluginScope != nil || filter != .all || folderScope != nil || inputState.hasScope }
    var showsBackButton: Bool {
        isClipboardScope || filter != .all || folderScope != nil || isTabScope || isBookmarkScope || isBrowserHistoryScope || pluginScope != nil
    }
    var showsScopeIcon: Bool { hasScope && !showsBackButton }
    var usesSplitResultLayout: Bool {
        if filter == .contacts { return results.first?.contact != nil }
        if filter == .windowManagement { return results.first?.source == .keyword }
        return folderScope != nil || filter == .files || filter == .calculatorHistory || filter == .colorHistory || filter == .quickLinks
    }
    var selectedSplitResult: SearchResult? {
        guard usesSplitResultLayout, results.indices.contains(selection) else { return nil }
        return results[selection]
    }

    func calculatorHistoryRecord(for result: SearchResult) -> CalculatorHistoryRecord? {
        guard result.target.kind == "calculator-history" else { return nil }
        return calculatorSnapshot?.record(id: result.target.identifier)
    }

    func configuredAlias(for result: SearchResult) -> String? {
        if result.target.kind == "launcher-alias" { return result.title }
        switch result.source {
        case .app:
            return app.preferences.aliases.first { $0.kind == "app" && $0.target == result.target.identifier }?.alias
        case .shortcut:
            return app.preferences.aliases.first { $0.kind == "shortcut" && !$0.alias.isEmpty && $0.target == result.target.identifier }?.alias
        default:
            return nil
        }
    }

    var inputText: String {
        get {
            return isClipboardScope ? clipboardScopeText : quicklinkScope != nil ? quicklinkText : pluginScope != nil ? pluginText : folderScope != nil ? folderText : filter == .all ? inputState.text : filterText
        }
        set {
            let newValue = CompletionTextField.searchText(newValue)
            if enterRootCommand(newValue) { return }
            if isClipboardScope { clipboardScopeText = newValue }
            else if quicklinkScope != nil { quicklinkText = newValue }
            else if pluginScope != nil { pluginText = newValue }
            else if folderScope != nil { folderText = newValue }
            else if filter == .all { inputState.edit(newValue, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks) }
            else { filterText = newValue }
            update()
        }
    }

    @ObservationIgnored private var timeZonesReady = false
    @ObservationIgnored private var deferredZoneRevision: Int?

    func update() {
        if appliedHiddenPaths != app.preferences.hiddenApplicationPaths {
            appliedHiddenPaths = app.preferences.hiddenApplicationPaths
            apps.setHiddenPaths(appliedHiddenPaths)
        }
        shortcuts.setHiddenNames(app.preferences.hiddenShortcutNames)
        if configuredFileSearch != app.preferences.fileSearchEnabled
            || (searchProviders == nil && configuredShowFilesInRootSearch != app.preferences.includesRootFiles) {
            configureProviders()
        }
        inputRevision += 1
        historySelectionAfterDelete = nil
        pluginTask?.cancel()
        systemActionProbeTask?.cancel()
        systemActionProbeTask = nil
        nowPlayingProbeTask?.cancel()
        nowPlayingProbeTask = nil
        pluginRunID = nil
        cachedRoute = .empty
        closeActionsMenu()
        builtInCommandIDs = [:]
        if inputState.tabs && !canSearchTabs { inputState.leaveCommand() }
        if isBrowserHistoryScope && !canSearchBrowserHistory { inputState.replaceRawQuery("", keywords: app.keywords) }
        if inputState.bookmarks && !canSearchBookmarks {
            let rawQuery = inputState.rawQuery
            inputState.replaceRawQuery(rawQuery, keywords: app.keywords, bookmarksEnabled: false)
        }
        currencyConversion = nil
        timeZoneConversions = []
        status = nil
        selection = 0
        searchTask?.cancel()
        fileIndexRefreshTask?.cancel()
        fileIndexRefreshTask = nil
        defaultAppsTask?.cancel()
        defaultAppsTask = nil
        isShowingDefaultExpandedResults = false
        defaultExpandedSectionOverrides = [:]
        coordinator.cancel()
        historyCoordinator?.cancel()
        bookmarkCoordinator?.cancel()
        tabCoordinator?.cancel()
        currencyTask?.cancel()

        if isClipboardScope {
            batches = []
            direct = []
            isSearching = false
            remainingSearchProviders = 0
            publish()
            return
        }
        if let scope = quicklinkScope { updateQuicklinkScope(scope); return }
        if let scope = pluginScope { updatePluginScope(scope); return }
        if let folder = folderScope { searchFolder(folder); return }
        if filter != .contacts, contactsPermissionTask != nil { cancelContactsPermission() }
        if filter == .contacts, !app.isSearchCommandEnabled(ContactsCommand.search.rawValue) {
            setFilter(.all, query: "")
            return
        }
        if filter == .contacts, !prepareContactsSearch() { return }
        if filter == .windows { searchWindows(); return }
        if filter == .menuItems { searchMenuItems(); return }
        if filter == .colorHistory { searchColorHistory(); return }
        if filter == .snippets { searchSnippets(); return }
        if filter == .notepadSearch { searchNotes(); return }
        if filter == .quickLinks { searchQuicklinks(); return }
        if filter == .windowManagement { searchWindowManagement(); return }
        if filter == .systemActions { searchSystemActions(); return }
        if filter == .systemSettings { searchSystemSettings(); return }
        if filter == .plugins { searchPlugins(); return }
        let emptyInput = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if filter == .calculatorHistory || (emptyInput && [.calculator, .conversion, .currency].contains(filter)) {
            searchCalculatorHistory()
            return
        }

        if filter == .all, let token = inputState.pendingKeyword {
            batches = []
            isSearching = false
            remainingSearchProviders = 0
            direct = commandChoices(for: token)
            publish()
            return
        }

        if inputState.ai || inputState.links {
            batches = []
            isSearching = false
            remainingSearchProviders = 0
            direct = []
            if inputState.ai {
                direct = router.askAIResult(for: inputState.text).map { result in
                    var result = result
                    result.title = L10n.format("询问 AI：%@", inputState.text)
                    return [result]
                } ?? []
            } else if let url = LauncherWebURL.parse(inputState.text) {
                direct = [SearchResult(source: .link, target: TargetRef(kind: "url", identifier: url.absoluteString),
                                       title: L10n.text("打开链接"), subtitle: url.absoluteString,
                                       actions: [.openURL(url), .copy(url.absoluteString)], score: 100)]
            }
            publish()
            return
        }
        if inputState.tabs || inputState.bookmarks || isBrowserHistoryScope {
            searchScopedBrowser(inputState.text)
            return
        }
        if filter == .all, !hasScope, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           showsExpandedHome {
            populateDefaultExpandedResults()
            return
        }

        let browsing = emptyInput && [.applications, .files, .shortcuts, .contacts].contains(filter)
        let route: Route
        if browsing {
            route = .search(query: "")
        } else if let scopedCalculationRoute {
            route = scopedCalculationRoute
        } else if filter != .all {
            route = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .search(query: query)
        } else if isTerminalScope && inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            route = .empty
        } else {
            // During cold start even ordinary mixed text may hit the locale tables.
            // Entry commands stay immediate. Recheck only the current revision.
            let raw = query
            let deferZone = !timeZonesReady && commandInput == nil && !raw.isEmpty
                && !TimeZoneConverter.isEntryKeyword(raw)
            if deferZone { deferredZoneRevision = inputRevision }
            route = commandInput.map { .keyword($0.command, query: $0.text) }
                ?? router.route(raw, includeTimeZone: !deferZone)
        }
        cachedRoute = route
        isSearching = router.includesSearch(route) && searchProviderCount > 0
        remainingSearchProviders = isSearching ? searchProviderCount : 0
        if case .timeZone(let q) = route {
            handleTimeZoneRoute(q)
        } else {
            direct = router.directResults(for: route)
        }

        // Core routing keeps stable command names; presentation uses the app's bundle.
        if case .keyword(let command, let text) = route {
            let name = L10n.text(command.name, comment: "Built-in website command")
            direct = direct.map { result in
                var result = result
                if let preset = KeywordCommand.builtIn.first(where: { $0.urlTemplate == command.urlTemplate }) {
                    builtInCommandIDs[result.id] = preset.keyword
                }
                result.title = command.supportsQuery
                    ? L10n.format("%@：%@", comment: "Website search result", name, text)
                    : L10n.format("打开 %@", comment: "Open website", name)
                if !command.supportsQuery {
                    result.subtitle = L10n.text("仅打开网页，问题不会传递到网站", comment: "Website command limitation")
                }
                return result
            }
        }
        if case .conversation(let prompt) = route {
            direct = direct.map { result in
                var result = result
                result.title = L10n.format("询问 AI：%@", prompt)
                return result
            }
        }
        if case .terminal(let command) = route {
            direct = direct.map { result in
                var result = result
                result.title = L10n.format("运行：%@", command)
                result.subtitle = L10n.text("↩ 在终端中运行")
                return result
            }
        }
        if case .search(let text) = route, !browsing {
            populateSearchRouteDirectResults(for: text)
        }

        batches = router.includesSearch(route) ? retainedBatches(for: query) : []
        var excludedSources: Set<SearchSource> = []
        if filter == .all, router.includesSearch(route), searchSources.contains(.contact),
           !app.isSearchCommandEnabled("contacts") || query.hasPrefix("@") {
            excludedSources.insert(.contact)
        }
        if router.includesSearch(route), searchProviders == nil {
            if filter.includes(.app), let warmApps = browsing
                ? apps.cachedDefaultResults(limit: filter.providerLimit)
                : apps.searchCached(query, limit: filter.providerLimit) {
                batches.removeAll { $0.provider == .app }
                batches.append(SearchBatch(queryID: QueryID(0), provider: .app, results: warmApps))
                excludedSources.insert(.app)
            }
            if filter.includes(.shortcut), searchSources.contains(.shortcut),
               let warmShortcuts = shortcuts.searchCached(browsing ? "" : query, limit: filter.providerLimit) {
                batches.removeAll { $0.provider == .shortcut }
                batches.append(SearchBatch(queryID: QueryID(0), provider: .shortcut, results: warmShortcuts))
                excludedSources.insert(.shortcut)
            }
            if filter.includes(.chromeTab), searchSources.contains(.chromeTab),
               let warmTabs = chrome.searchCached(query, limit: filter.providerLimit) {
                batches.removeAll { $0.provider == .chromeTab }
                batches.append(SearchBatch(queryID: QueryID(0), provider: .chromeTab, results: warmTabs))
                excludedSources.insert(.chromeTab)
            }
            if !browsing, filter.includes(.file), searchSources.contains(.file) {
                let activeType = filter == .files ? fileType : .all
                let fileLimit = filter == .all ? 5 : filter.providerLimit
                if let warmFiles = files.searchCached(
                    query,
                    limit: fileLimit,
                    type: activeType,
                    requireRootThreshold: filter == .all
                ) {
                    batches.removeAll { $0.provider == .file }
                    batches.append(SearchBatch(queryID: QueryID(0), provider: .file, results: warmFiles))
                    if files.isAuthoritativeCache
                        || warmFiles.count >= fileLimit
                        || (filter == .all && !LocalFileIndex.satisfiesRootSearchThreshold(query)) {
                        excludedSources.insert(.file)
                    }
                }
            }
        }
        if case .currency(let q) = route { handleCurrencyRoute(q) }
        if router.includesSearch(route) {
            let pendingCount = searchProviderCount - excludedSources.intersection(searchSources).count
            if pendingCount <= 0 {
                isSearching = false
                remainingSearchProviders = 0
                coordinator.cancel()
            } else {
                remainingSearchProviders = pendingCount
                let text = query
                let revision = inputRevision
                let debounce: Duration = searchProviders == nil ? .milliseconds(25) : .milliseconds(60)
                searchTask = Task { [weak self] in
                    do { if !browsing { try await Task.sleep(for: debounce) } }
                    catch { return }
                    guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
                    // Authorization can involve synchronous IPC. Check only surviving
                    // root queries, before the contact provider can see any input.
                    if self.filter == .all, self.searchSources.contains(.contact),
                       !excludedSources.contains(.contact), await self.rootContactStatus() != .authorized {
                        guard !Task.isCancelled, revision == self.inputRevision else { return }
                        excludedSources.insert(.contact)
                        self.remainingSearchProviders -= 1
                        if self.remainingSearchProviders == 0 {
                            self.isSearching = false
                            self.publish()
                            return
                        }
                    }
                    guard !Task.isCancelled, revision == self.inputRevision else { return }
                    self.coordinator.query(text, excluding: excludedSources, allowEmpty: browsing, onPreview: { [weak self] previewBatch in
                        guard let self, revision == self.inputRevision else { return }
                        self.batches.removeAll { $0.provider == previewBatch.provider }
                        self.batches.append(previewBatch)
                        self.publish()
                    }) { [weak self] batch in
                        guard let self, revision == self.inputRevision else { return }
                        self.batches.removeAll { $0.provider == batch.provider }
                        if batch.provider == .contact, self.contactsPermission() != .authorized {
                            if self.filter == .contacts { self.update(); return }
                        } else {
                            var visible = batch
                            if batch.provider == .contact, self.filter == .all {
                                visible.results = Array(batch.results.prefix(ContactsSearchProvider.rootLimit))
                            }
                            self.batches.append(visible)
                        }
                        self.remainingSearchProviders = max(0, self.remainingSearchProviders - 1)
                        self.isSearching = self.remainingSearchProviders > 0
                        self.publish()
                    }
                }
            }
        } else {
            coordinator.cancel()
        }
        publish()
    }

    private func websiteResults(for text: String, allowExactMatch: Bool) -> [SearchResult] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.keywords.commands.compactMap { command in
            let exact = allowExactMatch && command.keyword.caseInsensitiveCompare(trimmed) == .orderedSame
            guard exact || command.urlTemplate.contains("{query}"),
                  let url = command.url(for: exact ? "" : text) else { return nil }
            let result = SearchResult(source: .keyword, target: TargetRef(kind: exact ? "keyword-match" : "url", identifier: url.absoluteString),
                                      title: L10n.text(command.name, comment: "Built-in website command"), actions: exact ? [.open] : [.openURL(url)], score: 0)
            if let preset = KeywordCommand.builtIn.first(where: { $0.urlTemplate == command.urlTemplate }) {
                builtInCommandIDs[result.id] = preset.keyword
            }
            return result
        }
    }

    private func commandResults(for text: String) -> [SearchResult] {
        var direct: [SearchResult] = []
        if filter == .all, QuitAskyCommand.matches(text) { direct.append(QuitAskyCommand.result) }
        if filter == .all {
            direct += quicklinkSearchResults(for: text, includeAllWhenEmpty: false)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        direct += websiteResults(for: text, allowExactMatch: true)
        direct += app.preferences.aliases.compactMap { item in
            guard item.alias.caseInsensitiveCompare(trimmed) == .orderedSame, app.preferences.isAliasEnabled(item) else { return nil }
            let actions: [ResultAction] = item.kind == "shortcut" ? [.runShortcut(name: item.target)] : [.open, .revealInFinder]
            return SearchResult(source: .keyword, target: TargetRef(kind: "launcher-alias", identifier: item.target),
                                title: item.alias, subtitle: item.kind == "app" ? URL(filePath: item.target).deletingPathExtension().lastPathComponent : item.target,
                                actions: actions, score: 100)
        }
        if filter == .all {
            let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
            direct += matchSearchCommands(for: trimmed, pinyinQuery: pinyinQuery)
            for handler in Self.domainHandlers {
                direct += handler.rootSearchResults(for: trimmed, pinyinQuery: pinyinQuery, in: self)
            }
        }
        if filter == .all, !terminalTrigger.isEmpty, terminalTrigger.caseInsensitiveCompare(trimmed) == .orderedSame,
           direct.contains(where: { isExactTrigger($0, query: trimmed) }) || pluginCommands.contains(where: {
               $0.command.keyword?.caseInsensitiveCompare(trimmed) == .orderedSame
           }) {
            direct.append(SearchResult(source: .keyword, target: TargetRef(kind: "terminal-command", identifier: trimmed),
                                       title: L10n.text("终端指令"), actions: [.open], score: 100))
        }
        return direct
    }

    private func populateSearchRouteDirectResults(for text: String) {
        direct += commandResults(for: text)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExactSearchCommand = direct.contains { $0.target.kind == "search-command" }
        if filter == .all, !hasExactSearchCommand, !trimmed.isEmpty,
           searchProviders == nil, !searchSources.contains(.file),
           app.isSearchCommandEnabled("files"), !app.settings.fileScopes.isEmpty {
            direct.append(SearchResult(source: .file, target: TargetRef(kind: Self.fileSearchKind, identifier: trimmed),
                                       title: L10n.text("搜索文件"), subtitle: trimmed, actions: [.open], score: 0))
        }
        if filter == .all, !hasExactSearchCommand, tabCoordinator != nil, !trimmed.isEmpty {
            direct.append(SearchResult(source: .chromeTab, target: TargetRef(kind: "tab-search", identifier: trimmed),
                                       title: L10n.text("搜索开启的标签页"), subtitle: trimmed, actions: [.open], score: 0))
        }
        if filter == .all, !hasExactSearchCommand, bookmarkCoordinator != nil, !trimmed.isEmpty {
            direct.append(SearchResult(source: .bookmark, target: TargetRef(kind: Self.bookmarkSearchKind, identifier: trimmed),
                                       title: L10n.text("搜索书签"), subtitle: trimmed, actions: [.open], score: 0))
        }
    }

    /// These rows offer to search elsewhere for any input. Every other root result
    /// represents a match, including commands added by new launcher domains.
    private static func isGenericSearch(_ result: SearchResult) -> Bool {
        switch (result.source, result.target.kind) {
        case (.keyword, "url"), (.bookmark, bookmarkSearchKind), (.chromeTab, "tab-search"), (.file, fileSearchKind):
            true
        default:
            false
        }
    }

    private func isPriorityMatch(_ result: SearchResult, query: String) -> Bool {
        switch result.target.kind {
        case "keyword-match", "quicklink-keyword-match", "launcher-alias": true
        case "snippet", "quick-action": filter == .all && result.score >= 1000
        case "window-room": keyword(for: result)?.caseInsensitiveCompare(query) == .orderedSame
        case "system-action": result.score >= 100
        case "window-command", SystemSettingsLauncherDomain.resultKind: filter == .all && result.score >= 100
        default: false
        }
    }

    func publish() {
        publishedRevision = inputRevision
        let limit = isTabScope || isBookmarkScope || isBrowserHistoryScope ? LauncherFilter.categoryLimit : filter.displayLimit
        var merged = direct + ResultMerger.merge(batches, limit: limit)
        // The unit converter also accepts timestamps, whose copy and history actions are calculator actions.
        let resultFilter: LauncherFilter = filter == .conversion && timestampConversion != nil ? .calculator : filter
        merged.removeAll { !resultFilter.includes($0.source) || !isPermitted($0) }
        var preferAI = false
        var rootSearch = false
        if filter == .all, !hasScope, case .search(let text) = cachedRoute {
            let normalizedText = FuzzyMatch.normalize(text)
            let pinyinText = PinyinMatcher.normalizeQuery(text)
            merged += preparedPluginCommands.compactMap { prepared in
                guard FuzzyMatch.score(normalizedQuery: normalizedText, pinyinQuery: pinyinText, in: prepared.candidate) != nil else { return nil }
                return pluginEntry(prepared.entry, kind: "plugin-command")
            }
            rootSearch = true
            preferAI = !merged.contains { $0.source != .askAI && !Self.isGenericSearch($0) }
            if preferAI && isSearching { merged = [] }
        }
        // An empty result is not a confirmed no-match while search or currency work is pending.
        if filter == .all, !hasScope, inputState.pendingKeyword == nil, !merged.contains(where: { $0.source == .askAI }),
           (!isSearching || !merged.isEmpty),
           var ask = router.askAIResult(for: query) {
            ask.title = L10n.format("询问 AI：%@", query)
            merged.append(ask)
        } else if hasScope, !isAIScope, filter != .snippets, filter != .quickLinks, merged.isEmpty, !isSearching,
                  quicklinkScope == nil || status == nil,
                  currentAICapabilityTag(includingSelection: false) != nil,
                  !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            merged.append(SearchResult(
                source: .askAI,
                target: TargetRef(kind: "scoped-ask-ai", identifier: trimmed),
                title: L10n.format("询问 AI：%@", trimmed),
                actions: [.askAI(prompt: trimmed)],
                score: 1
            ))
        }
        if isShowingDefaultExpandedResults {
            let expanded = direct.filter { filter.includes($0.source) && isPermitted($0) }
            if expanded.isEmpty { closeActionsMenu() }
            if results != expanded { results = expanded }
            selection = min(selection, max(0, results.count - 1))
            return
        }
        let order: [SearchSource] = [.shortcut, .app, .link, .bookmark, .browserHistory, .file, .chromeTab, .keyword, .calculator, .conversion, .currency, .timeZone, .terminal, .contact]
        let explicitAIQuery = AICapabilitiesLauncherDomain.isExplicitAIQuery(query)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserve the order within each group. In particular, exact triggers own
        // Return even if a built-in command or AI extension also matches by prefix.
        var triggers: [SearchResult] = []
        var commands: [SearchResult] = []
        var priority: [SearchResult] = []
        var generic: [SearchSource: [SearchResult]] = [:]
        var bySource: [SearchSource: [SearchResult]] = [:]
        for result in merged {
            let kind = result.target.kind
            if rootSearch && Self.isGenericSearch(result) {
                generic[result.source, default: []].append(result)
            } else if rootSearch && !explicitAIQuery && isExactTrigger(result, query: trimmed) {
                triggers.append(result)
            } else if !isShowingDefaultExpandedResults && (kind == "search-command" || kind == "plugin-command"
                        || (explicitAIQuery && kind == AICapabilitiesLauncherDomain.targetKind)) {
                commands.append(result)
            } else if isPriorityMatch(result, query: trimmed) {
                priority.append(result)
            } else {
                bySource[result.source, default: []].append(result)
            }
        }
        if rootSearch && !trimmed.isEmpty {
            commands = rankWithPersistentUsage(commands, query: trimmed)
            if let keywordRows = bySource[.keyword], keywordRows.count > 1 {
                bySource[.keyword] = rankWithPersistentUsage(keywordRows, query: trimmed)
            }
            if let shortcutRows = bySource[.shortcut], shortcutRows.count > 1 {
                bySource[.shortcut] = rankWithPersistentUsage(shortcutRows, query: trimmed)
            }
        }
        merged = triggers + commands + priority + order.flatMap { bySource[$0] ?? [] }
        let searches = order.flatMap { generic[$0] ?? [] }
        let ai = bySource[.askAI] ?? []
        merged += preferAI ? ai + searches : searches + ai
        // An alias and its provider result open the same target. Keep the alias
        // in its priority position instead of listing that application/shortcut twice.
        let aliases = merged.filter { $0.target.kind == "launcher-alias" }
        merged.removeAll { result in
            guard [.app, .shortcut].contains(result.source) else { return false }
            return aliases.contains { alias in
                alias.target.identifier == result.target.identifier &&
                    (result.source == .app ? alias.primaryAction == .open : alias.primaryAction == result.primaryAction)
            }
        }
        if !isShowingDefaultExpandedResults {
            merged = AICapabilitiesLauncherDomain.arrangeResults(
                merged, explicitAIQuery: explicitAIQuery, exactTriggerCount: triggers.count
            )
        }
        merged = merged.filter(QuitAskyCommand.isResult) + merged.filter { !QuitAskyCommand.isResult($0) }
        // Keep the answer first and Ask AI immediately below it, ahead of website searches.
        if filter == .all, hasAnswerCard {
            merged += websiteResults(for: query.trimmingCharacters(in: .whitespacesAndNewlines), allowExactMatch: false)
        }
        #if DEBUG
        if rootSearch, !hasScope, StorybookWindow.matches(trimmed) {
            // A partial gallery match (e.g. "st" in "storybook") must not take Return from an exact trigger.
            merged.insert(StorybookWindow.launcherResult, at: min(triggers.count, merged.count))
        }
        #endif
        if isActionsMenuPresented, merged.indices.contains(selection), merged[selection] != actionMenuTarget {
            closeActionsMenu()
        }
        if merged.isEmpty { closeActionsMenu() }
        if filter != .all && filter != .windows && filter != .menuItems && filter != .snippets { merged = Array(merged.prefix(filter.displayLimit)) }
        if results != merged { results = merged }
        selection = min(selection, max(0, results.count - 1))
        prefetchSiteIcons()
    }

    func historyGrant(for result: SearchResult) -> Data? {
        guard result.source == .browserHistory, let browser = SearchBrowser.source(for: result), isPermitted(result) else { return nil }
        return app.browserSearch.historyGrant(for: browser, chromeAccess: app.settings.chromeBookmarkFolderAccess)
    }

    /// Site icon prefetch candidates for browser rows. Tabs that may belong to a private window
    /// (Safari and Dia) are excluded so they never enter the shared favicon cache or trigger network requests.
    static func siteIconPrefetchTargets(for results: [SearchResult]) -> (urls: [URL], byBrowser: [SearchBrowser: [URL]]) {
        var urls: [URL] = []
        var byBrowser: [SearchBrowser: [URL]] = [:]
        for result in results.prefix(24) {
            guard [.bookmark, .chromeTab].contains(result.source),
                  !result.mayBePrivateTab,
                  let url = URL(string: result.subtitle),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil,
                  CommandIcon.siteKeyword(for: url) == nil else { continue }
            urls.append(url)
            if let browser = SearchBrowser.source(for: result), browser != .safari {
                byBrowser[browser, default: []].append(url)
            }
        }
        return (urls, byBrowser)
    }

    /// Warm site icons for browser rows so they draw from the shared cache on first paint
    /// instead of flashing the bookmark placeholder. Chromium browsers answer from their own
    /// favicon database; only what that cannot resolve falls back to the network.
    private func prefetchSiteIcons() {
        guard isBookmarkScope || isTabScope else { return }
        let (urls, byBrowser) = Self.siteIconPrefetchTargets(for: results)
        guard !urls.isEmpty else { return }
        let key = urls.map(\.absoluteString).joined(separator: "\n")
        guard key != prefetchedSiteIconKey else { return }
        prefetchedSiteIconKey = key
        let sources = app.browserSearch
        let chromeAccess = app.settings.chromeBookmarkFolderAccess
        Task {
            var pending = Set(urls.map(\.absoluteString))
            for (browser, browserURLs) in byBrowser {
                let grant = browser == .chrome ? chromeAccess : sources.folders[browser]
                let icons = await ChromiumFaviconService.loadIcons(for: browserURLs, browser: browser,
                                                                   root: browser.bookmarkRoot, accessBookmark: grant)
                for (raw, data) in icons {
                    guard let url = URL(string: raw) else { continue }
                    ChatLinkService.shared.seedFavicon(data, for: url)
                    pending.remove(raw)
                }
            }
            let remaining = urls.filter { pending.contains($0.absoluteString) }
            guard !remaining.isEmpty else { return }
            ChatLinkService.shared.prefetchFavicons(for: remaining)
        }
    }

    var groupedResultSections: LauncherResultSections? {
        guard !hasScope, !hasAnswerCard, results.first?.source != .askAI else { return nil }
        return LauncherResultSections(
            results,
            sectionOverrides: isShowingDefaultExpandedResults ? defaultExpandedSectionOverrides : [:]
        )
    }

    /// Return executes the selection; ⌘Return explicitly submits to AI.
    func submit(_ kind: SubmitKind) {
        if isActionsMenuPresented { performHighlightedAction(); return }
        switch kind {
        case .submitToAI:
            guard !isBrowserHistoryScope, filter != .contacts else { return }
            let text = (isAIScope ? inputText : query).trimmingCharacters(in: .whitespacesAndNewlines)
            if hasScope, !isAIScope, let tag = currentAICapabilityTag(includingSelection: text.isEmpty) {
                submitScopedAskAI(prompt: text, tag: tag)
                return
            }
            guard !text.isEmpty else { return }
            onAskAI(text)
        case .executeSelection:
            if let pluginUI { pluginUI.invoke(0); return }
            if results.isEmpty, !hasStaleResults, !isSearching, activeForm == nil,
               filter == .quickLinks || filter == .notepadSearch || emptyCreationQuery != nil,
               let action = primaryLauncherAction {
                performLauncherAction(action)
                return
            }
            // A row that belongs to a superseded query must never be opened, even if the
            // replacement search is still debouncing or waiting on its provider.
            guard !hasStaleResults, results.indices.contains(selection) else { return }
            execute(results[selection], action: results[selection].primaryAction)
        }
    }

    func execute(_ r: SearchResult, action: ResultAction?) {
        closeActionsMenu()
        guard let action else { return }
        guard isPermitted(r) else { return }
        #if DEBUG
        if r.target == StorybookWindow.launcherResult.target, action == .open {
            StorybookWindow.shared.openGallery()
            return
        }
        #endif
        if r.target.kind == "terminal-command", action == .open {
            guard !terminalTrigger.isEmpty, r.target.identifier.caseInsensitiveCompare(terminalTrigger) == .orderedSame else { return }
            inputState.replaceRawQuery(app.settings.terminalCommandKeyword + " " + pendingCommandArgument, keywords: app.keywords)
            update()
            return
        }
        if r.target.kind == "keyword-match", action == .open {
            guard let command = app.keywords.commands.first(where: {
                $0.keyword.caseInsensitiveCompare(inputState.pendingKeyword ?? query.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame &&
                    $0.url(for: "")?.absoluteString == r.target.identifier
            }) else { return }
            inputState.enterWebsite(command, query: pendingCommandArgument)
            update()
            return
        }
        for handler in Self.domainHandlers {
            if handler.execute(r, action: action, in: self) {
                return
            }
        }
        if r.target.kind == "search-command" {
            executeSearchCommand(r)
            return
        }
        if r.target.kind == Self.fileSearchKind {
            guard app.isSearchCommandEnabled("files") else { return }
            guard app.isSearchCommandEnabled("files") else { return }
            recordSearchCommandUsage(commandID: "files", title: L10n.text("搜索文件"))
            let initial = r.target.identifier.caseInsensitiveCompare(app.commandKeyword("files")) == .orderedSame ? "" : r.target.identifier
            setFilter(.files, query: initial)
            return
        }
        if r.target.kind == "tab-search" {
            guard canSearchTabs, tabCoordinator != nil else { return }
            recordSearchCommandUsage(commandID: "tabs", title: L10n.text("搜索开启的标签页"))
            inputState.enterTabs(r.target.identifier.caseInsensitiveCompare(app.commandKeyword("tabs")) == .orderedSame ? "" : r.target.identifier)
            update()
            return
        }
        if r.target.kind == Self.browserHistorySearchKind {
            recordSearchCommandUsage(commandID: "browserHistory", title: L10n.text("搜索浏览器历史记录"))
            enterBrowserSearch("browserHistory", query: r.target.identifier)
            return
        }
        if r.source == .browserHistory {
            executeHistoryResult(r, action: action)
            return
        }
        if r.target.kind == Self.bookmarkSearchKind {
            guard canSearchBookmarks, bookmarkCoordinator != nil else { return }
            recordSearchCommandUsage(commandID: "bookmark", title: L10n.text("搜索书签"))
            inputState.enterBookmarks(r.target.identifier)
            update()
            return
        }
        if QuitAskyCommand.isResult(r) {
            confirmQuit()
            return
        }
        if action == .open, r.source == .app || r.target.kind == "launcher-alias" {
            openApplication(r)
            return
        }
        if r.source == .file, action == .open || action == .revealInFinder {
            recordUsage(for: r)
        }
        try? ActivityStore(app.store).append(kind: "launcher", sourceID: "launcher", text: r.title)
        switch action {
        case .open:
            if r.source == .clipboard {
                if let item = app.clipboardStore.item(id: r.target.identifier), ClipboardAccess.copy(item) {
                    onHide()
                    showToast(NSLocalizedString("已复制", comment: ""), kind: .success)
                } else {
                    showToast(NSLocalizedString("无法复制：原始内容已不可用", comment: ""), kind: .error)
                }
                return
            }
            let url = URL(filePath: r.target.identifier)
            _ = ToolService.openLauncherURL(url)
            onHide()
        case .revealInFinder:
            ToolService.revealInFinder(URL(filePath: r.target.identifier))
            onHide()
        case .switchTo:
            if r.target.kind == "application-window", let snapshot = windowSnapshot {
                runWindowAction { model, revision in
                    do {
                        try await ToolService.activateLauncherWindow(r.target.identifier, in: snapshot)
                        guard model.isCurrentAction(revision) else { return }
                        model.onHide()
                    } catch {
                        guard model.isCurrentAction(revision) else { return }
                        model.windowSnapshot = nil
                        if case WindowSearchError.accessibility = error {
                            model.status = L10n.text("窗口操作需要辅助功能权限，请在系统设置中允许 Asky")
                        } else {
                            model.status = L10n.text("窗口已关闭或无法切换，请重新搜索")
                        }
                    }
                }
            } else { switchChromeTab(r) }
        case .copy(let s):
            copyLauncherResult(s, for: r)
        case .openURL(let url):
            if r.source == .bookmark, let browser = SearchBrowser.source(for: r) {
                guard app.browserSearch.bookmarkSources.contains(browser), canSearchBookmarks else { return }
            }
            openSearchURL(url, result: r.source == .bookmark ? r : nil)
        case .runTerminal(let command):
            runTerminal(command)
        case .runShortcut(let name):
            runShortcut(name)
        case .askAI(let prompt):
            if r.target.kind == "scoped-ask-ai", let tag = currentAICapabilityTag(includingSelection: false) {
                submitScopedAskAI(prompt: prompt, tag: tag)
                return
            }
            onAskAI(prompt)
        }
    }

    // Re-probe before acting on a previously displayed URL. Neither action goes through ActivityStore.
    private func executeHistoryResult(_ result: SearchResult, action: ResultAction) {
        guard SearchBrowser.source(for: result) != nil, let url = LauncherWebURL.parse(result.target.identifier),
              result.actions.contains(action), results.contains(result), !hasStaleResults else { return }
        let revision = inputRevision
        Task {
            await app.refreshBrowserHistoryAccess()
            guard isCurrentAction(revision), isPermitted(result), results.contains(result) else { return }
            switch action {
            case .copy(let text) where text == url.absoluteString:
                copyLauncherResult(text, for: result)
            case .openURL(let target) where target == url:
                openSearchURL(url, result: result)
            default: break
            }
        }
    }

    func submitScopedAskAI(prompt: String, tag: MessageCapabilityTag) {
        let handoff = AgentDraftHandoff(prompt: prompt, capabilityTags: [tag])
        if let onAskAIHandoff {
            onAskAIHandoff(handoff)
        } else if !prompt.isEmpty {
            onAskAI(prompt)
        }
    }

    var canAskAboutSnippets: Bool {
        app.preferences.snippetsEnabled && app.settings.enabledSources.contains(.snippets)
    }

    func askAIFromSnippetForm(_ form: SnippetForm) {
        guard canAskAboutSnippets else { return }
        let draftName = form.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftKeyword = form.draft.normalizedKeyword
        let draftContent = form.draft.content.trimmingCharacters(in: .whitespacesAndNewlines)
        var payloadLines: [String] = []
        if !draftName.isEmpty { payloadLines.append("当前草稿名称：\(draftName)") }
        if !draftKeyword.isEmpty { payloadLines.append("当前草稿别名：\(draftKeyword)") }
        if !draftContent.isEmpty { payloadLines.append("当前草稿内容：\n\(String(draftContent.prefix(1_500)))") }
        let contextTitle: String? = !draftName.isEmpty
            ? draftName
            : (form.original == nil ? L10n.text("新建片段", table: .snippets) : L10n.text("编辑片段", table: .snippets))
        let tag = AgentCapabilityCatalog.tag(
            for: .snippets,
            contextTitle: payloadLines.isEmpty ? nil : contextTitle,
            contextPayload: payloadLines.isEmpty ? nil : payloadLines.joined(separator: "\n")
        )
        activeForm = nil
        submitScopedAskAI(prompt: "", tag: tag)
    }

    func currentAICapabilityTag(includingSelection: Bool) -> MessageCapabilityTag? {
        guard pluginScope == nil, !isBrowserHistoryScope, selectedActionResult?.source != .browserHistory else { return nil }
        // Never attach a potentially private browser tab to AI.
        if selectedActionResult?.mayBePrivateTab == true { return nil }
        if isBookmarkScope || isTabScope {
            let capability: ChromeCapability = isBookmarkScope ? .bookmarks : .tabs
            if includingSelection, let r = selectedActionResult, [.bookmark, .chromeTab].contains(r.source) {
                let url = r.subtitle.isEmpty ? r.target.identifier : r.subtitle
                return capability.option.makeTag(
                    contextTitle: String(r.title.prefix(32)),
                    contextPayload: "标题：\(r.title)\n网址：\(url)"
                )
            }
            return capability.option.makeTag()
        }
        if isClipboardScope {
            return AgentCapabilityCatalog.tag(for: .clipboard)
        }
        if let ql = quicklinkScope {
            guard app.settings.enabledSources.contains(.quicklinks) else { return nil }
            return AgentCapabilityCatalog.tag(
                for: .quicklinks,
                contextTitle: ql.name,
                contextPayload: "名称：\(ql.name)\n模板：\(ql.template)"
            )
        }
        switch filter {
        case .snippets:
            guard canAskAboutSnippets else { return nil }
            if includingSelection, let snippet = selectedSnippet {
                return AgentCapabilityCatalog.tag(
                    for: .snippets,
                    contextTitle: String(snippet.name.prefix(32)),
                    contextPayload: "名称：\(snippet.name)\n别名：\(snippet.normalizedKeyword)\n内容：\n\(String(snippet.content.prefix(1_500)))"
                )
            }
            return AgentCapabilityCatalog.tag(for: .snippets)
        case .quickLinks:
            guard app.settings.enabledSources.contains(.quicklinks) else { return nil }
            if includingSelection, let r = selectedActionResult, Self.isQuicklinkKind(r.target.kind),
               let item = app.preferences.activeQuicklinks.first(where: { $0.id.uuidString == r.target.identifier }) {
                return AgentCapabilityCatalog.tag(
                    for: .quicklinks,
                    contextTitle: String(item.name.prefix(32)),
                    contextPayload: "名称：\(item.name)\n模板：\(item.template)"
                )
            }
            return AgentCapabilityCatalog.tag(for: .quicklinks)
        case .windows, .windowManagement:
            guard app.preferences.windowManagementEnabled, app.settings.enabledSources.contains(.windowManagement) else { return nil }
            if includingSelection, let r = selectedActionResult {
                return AgentCapabilityCatalog.tag(
                    for: .windowManagement,
                    contextTitle: String(r.title.prefix(32)),
                    contextPayload: "当前选中项：\(r.title)" + (r.subtitle.isEmpty ? "" : "（\(r.subtitle)）")
                )
            }
            return AgentCapabilityCatalog.tag(for: .windowManagement)
        case .systemActions:
            guard app.preferences.systemActionsEnabled, app.settings.enabledSources.contains(.systemActions) else { return nil }
            if includingSelection, let r = selectedActionResult {
                return AgentCapabilityCatalog.tag(
                    for: .systemActions,
                    contextTitle: String(r.title.prefix(32)),
                    contextPayload: "当前选中系统动作：\(r.title) (\(r.target.identifier))"
                )
            }
            return AgentCapabilityCatalog.tag(for: .systemActions)
        case .colorHistory: return nil
        case .calculator, .conversion, .currency, .calculatorHistory:
            if includingSelection, let r = selectedActionResult, let rec = calculatorHistoryRecord(for: r) {
                return AgentCapabilityCatalog.tag(
                    for: .askySettings,
                    contextTitle: String(rec.expression.prefix(24)),
                    contextPayload: "算式：\(rec.expression)\n结果：\(rec.result)" + (rec.equation.map { "\n完整换算：\($0)" } ?? "")
                )
            }
            return AgentCapabilityCatalog.tag(for: .askySettings)
        case .shortcuts:
            if includingSelection, let r = selectedActionResult, r.source == .shortcut {
                return AgentCapabilityCatalog.tag(
                    for: .shortcuts,
                    contextTitle: String(r.title.prefix(32)),
                    contextPayload: "快捷指令名称：\(r.title)"
                )
            }
            return AgentCapabilityCatalog.tag(for: .shortcuts)
        case .all:
            guard let r = selectedActionResult else { return nil }
            switch r.source {
            case .bookmark, .chromeTab:
                let url = r.subtitle.isEmpty ? r.target.identifier : r.subtitle
                let capability: ChromeCapability = r.source == .bookmark ? .bookmarks : .tabs
                return capability.option.makeTag(
                    contextTitle: String(r.title.prefix(32)),
                    contextPayload: "标题：\(r.title)\n网址：\(url)"
                )
            case .calculator, .conversion, .currency, .timeZone:
                return AgentCapabilityCatalog.tag(for: .askySettings)
            case .shortcut:
                return AgentCapabilityCatalog.tag(
                    for: .shortcuts,
                    contextTitle: String(r.title.prefix(32)),
                    contextPayload: "快捷指令名称：\(r.title)"
                )
            default:
                if r.target.kind == "snippet", canAskAboutSnippets, let snippet = app.snippets.first(where: { $0.id == r.target.identifier }) {
                    return AgentCapabilityCatalog.tag(
                        for: .snippets,
                        contextTitle: String(snippet.name.prefix(32)),
                        contextPayload: "名称：\(snippet.name)\n别名：\(snippet.normalizedKeyword)\n内容：\n\(String(snippet.content.prefix(1_500)))"
                    )
                }
                if Self.isQuicklinkKind(r.target.kind), app.settings.enabledSources.contains(.quicklinks),
                   let item = app.preferences.activeQuicklinks.first(where: { $0.id.uuidString == r.target.identifier }) {
                    return AgentCapabilityCatalog.tag(
                        for: .quicklinks,
                        contextTitle: String(item.name.prefix(32)),
                        contextPayload: "名称：\(item.name)\n模板：\(item.template)"
                    )
                }
                if r.target.kind == "system-action", app.preferences.systemActionsEnabled, app.settings.enabledSources.contains(.systemActions) {
                    return AgentCapabilityCatalog.tag(for: .systemActions, contextTitle: String(r.title.prefix(32)))
                }
                return nil
            }
        case .applications, .files, .contacts, .menuItems, .systemSettings, .plugins, .notepadSearch:
            return nil
        }
    }
}
