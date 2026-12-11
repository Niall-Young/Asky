import AppKit
import Contracts
import Router
import Search
import DirectActions
import LocalStore
import Adapters
import ToolService

/// Shortcut names with a 60s TTL and pre-normalized fuzzy candidates (the `shortcuts` CLI is slow to spawn).
final class ShortcutsProvider: SearchProvider, @unchecked Sendable {
    let source = SearchSource.shortcut
    private let lock = NSLock()
    private var entries: [(name: String, prepared: FuzzyMatch.PreparedCandidate)]?
    private var loadedAt: ContinuousClock.Instant?
    private static let ttl: Duration = .seconds(60)

    func invalidate() {
        lock.withLock {
            entries = nil
            loadedAt = nil
        }
    }

    /// Pure in-memory search when shortcuts are already cached and within TTL; never spawns `shortcuts`.
    func searchCached(_ query: String, limit: Int) -> [SearchResult]? {
        let normalizedQuery = FuzzyMatch.normalize(query)
        guard !normalizedQuery.isEmpty, limit > 0 else { return [] }
        let cached = lock.withLock { () -> [(name: String, prepared: FuzzyMatch.PreparedCandidate)]? in
            guard let entries, let loadedAt, loadedAt.duration(to: .now) < Self.ttl else { return nil }
            return entries
        }
        guard let cached else { return nil }
        return rank(cached, query: query, normalizedQuery: normalizedQuery, limit: limit)
    }

    func search(_ query: String, limit: Int) async -> [SearchResult] {
        let normalizedQuery = FuzzyMatch.normalize(query)
        guard !normalizedQuery.isEmpty, limit > 0 else { return [] }
        var all = lock.withLock { () -> [(name: String, prepared: FuzzyMatch.PreparedCandidate)]? in
            guard let entries, let loadedAt, loadedAt.duration(to: .now) < Self.ttl else { return nil }
            return entries
        }
        if all == nil {
            let names = await ToolService.listLauncherShortcuts()
            let prepared = names.map { ($0, FuzzyMatch.PreparedCandidate($0)) }
            lock.withLock {
                entries = prepared
                loadedAt = .now
            }
            all = prepared
        }
        return rank(all ?? [], query: query, normalizedQuery: normalizedQuery, limit: limit)
    }

    private func rank(_ entries: [(name: String, prepared: FuzzyMatch.PreparedCandidate)],
                      query: String, normalizedQuery: String, limit: Int) -> [SearchResult] {
        let pinyinQuery = PinyinMatcher.normalizeQuery(query)
        return entries.compactMap { entry -> SearchResult? in
            guard let s = FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: entry.prepared) else { return nil }
            return SearchResult(source: .shortcut, target: TargetRef(kind: "shortcut", identifier: entry.name), title: entry.name,
                                subtitle: NSLocalizedString("快捷指令", comment: ""), actions: [.runShortcut(name: entry.name)], score: s * 0.9)
        }.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }
}

enum LauncherFilter: String, CaseIterable, Identifiable {
    case all, applications, files, quickLinks, shortcuts, calculatorHistory, windows, snippets
    static let commands: [(String, String, String)] = [
        ("windows", "搜索窗口", "sw"), ("snippets", "搜索文本片段", "sn"), ("calculatorHistory", "计算历史", "calc"), ("files", "搜索文件", "file"), ("applications", "搜索应用", "app"),
        ("quickLinks", "搜索指令", "ql"), ("shortcuts", "搜索快捷指令", "sc")
    ]
    init?(commandID: String) {
        guard commandID != "all", let value = Self(rawValue: commandID) else { return nil }
        self = value
    }
    var id: String { rawValue }
    /// All sources stay compact; choosing a category requests a larger searchable list.
    var providerLimit: Int { self == .all ? 8 : 200 }
    var displayLimit: Int { self == .all ? 40 : 200 }
    var title: String {
        switch self {
        case .windows: "窗口"
        case .snippets: "文本片段"
        case .calculatorHistory: "计算历史"
        case .all: "全部"
        case .applications: "应用"
        case .files: "文件"
        case .quickLinks: "快捷方式"
        case .shortcuts: "快捷指令"
        }
    }
    func includes(_ source: SearchSource) -> Bool {
        switch self {
        case .windows: source == .app
        case .snippets: source == .keyword
        case .calculatorHistory: source == .calculator
        case .all: true
        case .applications: source == .app
        case .files: source == .file
        case .quickLinks: source == .keyword
        case .shortcuts: source == .shortcut
        }
    }
}

struct TerminalSession: Identifiable {
    let id = UUID()
    let command: String
    var output = ""
    var exitCode: Int32?
    var spilled: URL?
}

@MainActor @Observable
final class LauncherModel {
    private let applicationOpener: @MainActor (URL) async throws -> Void
    private let urlOpener: @MainActor (URL) -> Bool
    private let quicklinkTargetOpener: @MainActor (URL, URL) async throws -> Void
    private let clipboardTextProvider: @MainActor () -> String
    private(set) var filter = LauncherFilter.all
    private var filterText = ""
    private(set) var quicklinkScope: Quicklink?
    private var quicklinkText = ""
    private var pluginCommands: [PluginLauncherCommand] = []
    private var preparedPluginCommands: [(entry: PluginLauncherCommand, candidate: FuzzyMatch.PreparedCandidate)] = []
    private static let preparedSearchCommands: [(id: String, rawTitle: String, localizedTitle: String, rawPinyin: PinyinCandidate?, localizedPinyin: PinyinCandidate?)] = AppModel.searchCommands.map { command in
        let localized = NSLocalizedString(command.1, comment: "")
        return (command.0, command.1, localized, PinyinCandidate(command.1), localized == command.1 ? nil : PinyinCandidate(localized))
    }
    private static let preparedWindowCommands: [(command: WindowTilingCommand, localizedTitle: String, rawPinyin: PinyinCandidate?, localizedPinyin: PinyinCandidate?)] = WindowTilingCatalog.all.map { command in
        let localized = NSLocalizedString(command.titleKey, comment: "")
        return (command, localized, PinyinCandidate(command.titleKey), localized == command.titleKey ? nil : PinyinCandidate(localized))
    }
    private static let systemActionMatcher = SystemActionMatcher(localize: { NSLocalizedString($0, comment: "") })
    private var systemActionStates: [SystemActionID: SystemActionState] = [:]
    private var systemActionProbeTask: Task<Void, Never>?
    private(set) var pluginScope: PluginLauncherCommand?
    private var pluginText = ""
    private var pluginCatalogTask: Task<Void, Never>?
    private var pluginTask: Task<Void, Never>?
    private var pluginRunID: UUID?
    var isConfirmingPluginCommand: Bool {
        pluginRunID != nil && app.confirmations.queue.contains {
            $0.request.origin == .launcher && $0.request.tool.hasPrefix("plugin_")
        }
    }
    private var windowSnapshot: LauncherWindowSnapshot?
    private var windowTerminationObserver: NSObjectProtocol?
    private var windowSpaceObserver: NSObjectProtocol?
    private var windowRefreshTask: Task<Void, Never>?
    private weak var behindLauncherOwnWindow: NSWindow?
    private var behindLauncherExternalPID: pid_t?
    private var snippetPasteTarget: ClipboardPasteTarget = .unavailable
    var windowActionFullScreen: Bool? = false
    var windowActionCanMoveDisplay = ToolService.launcherHasMultipleDisplays

    @ObservationIgnored var onOpenQuickActions: ((pid_t?) -> Void)?

    func recordBehindLauncherTarget(ownWindow: NSWindow?, externalPID: pid_t?) {
        behindLauncherOwnWindow = ownWindow
        behindLauncherExternalPID = externalPID
    }

    func capturePasteTarget(_ target: ClipboardPasteTarget) {
        snippetPasteTarget = target
    }

    var behindLauncherTarget: (ownWindow: NSWindow?, externalPID: pid_t?) {
        (behindLauncherOwnWindow, behindLauncherExternalPID)
    }

    /// Tiles the currently highlighted window when Window Search (`sw` / `⌃⇧W`) is active.
    @discardableResult
    func tileSelectedSearchWindow(_ command: WindowTilingCommandID) -> Bool {
        guard filter == .windows,
              let result = selectedActionResult,
              result.target.kind == "application-window",
              windowSnapshot != nil else { return false }
        performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .tileWindow(command)))
        return true
    }

    private func observeWindowTerminations() {
        if windowTerminationObserver == nil {
            windowTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: NSWorkspace.shared,
                queue: .main
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self, let snapshot = self.windowSnapshot else { return }
                    let updated = snapshot.removing(processIdentifier: pid)
                    guard updated.entries.count != snapshot.entries.count else { return }
                    self.windowSnapshot = updated
                    if self.filter == .windows {
                        self.direct = self.windowSearchResults(from: updated.entries, query: self.inputText)
                        self.status = self.direct.isEmpty ? NSLocalizedString("没有匹配的窗口", comment: "") : nil
                        self.publish()
                    }
                }
            }
        }
        if windowSpaceObserver == nil {
            windowSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: NSWorkspace.shared,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleSilentWindowSnapshotRefresh()
                }
            }
        }
    }

    private func scheduleSilentWindowSnapshotRefresh(delay: Duration = .milliseconds(150)) {
        guard filter == .windows else { return }
        windowRefreshTask?.cancel()
        windowRefreshTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.filter == .windows else { return }
            do {
                let snapshot = try await ToolService.launcherWindows()
                guard !Task.isCancelled, self.filter == .windows else { return }
                self.windowSnapshot = snapshot
                self.direct = self.windowSearchResults(from: snapshot.entries, query: self.inputText)
                self.status = self.direct.isEmpty ? NSLocalizedString("没有匹配的窗口", comment: "") : nil
                self.publish()
            } catch {
                // Keep existing list on transient refresh failure.
            }
        }
    }

    private func stopObservingWindowTerminations() {
        windowRefreshTask?.cancel()
        windowRefreshTask = nil
        if let token = windowTerminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            windowTerminationObserver = nil
        }
        if let token = windowSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            windowSpaceObserver = nil
        }
    }
    private var folderStack: [(url: URL, previousText: String)] = []
    private var folderText = ""
    private var lastSearchedFolder: URL?
    var folderScope: URL? { folderStack.last?.url }

    func setFilter(_ value: LauncherFilter, query: String? = nil) {
        let text = query ?? inputText
        quicklinkScope = nil
        quicklinkText = ""
        pluginScope = nil
        folderStack = []
        folderText = ""
        lastSearchedFolder = nil
        windowSnapshot = nil
        filter = value
        filterText = text
        if value == .all { inputState.replaceRawQuery(text, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks) }
        if value != .all { inputState.leaveCommand() }
        rebuildProviders()
        batches = []
        update()
    }

    /// Category prefixes are parsed only at the root, never inside another mode or folder.
    private func enterCategoryCommand(_ value: String) -> Bool {
        guard quicklinkScope == nil, pluginScope == nil, filter == .all, folderScope == nil, !inputState.hasScope,
              let separator = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<separator])
        guard let command = LauncherFilter.commands.first(where: {
            app.isSearchCommandEnabled($0.0) && app.commandKeyword($0.0).caseInsensitiveCompare(token) == .orderedSame
        }), let category = LauncherFilter(commandID: command.0) else { return false }
        setFilter(category, query: String(value[value.index(after: separator)...]))
        return true
    }

    private var storedInputState = LauncherInputState()
    /// Always parse with the current terminal keyword from settings.
    private var inputState: LauncherInputState {
        get {
            var state = storedInputState
            state.terminalKeyword = app.settings.terminalCommandKeyword
            state.tabToken = app.isSearchCommandEnabled("tabs") ? app.commandKeyword("tabs") : ""
            state.bookmarkToken = app.isSearchCommandEnabled("bookmark") ? app.commandKeyword("bookmark") : ""
            state.linkToken = app.isSearchCommandEnabled("link") ? app.commandKeyword("link") : ""
            state.aiToken = app.isSearchCommandEnabled("ai") ? app.commandKeyword("ai") : ""
            return state
        }
        set { storedInputState = newValue }
    }
    var query: String {
        get { quicklinkScope != nil ? quicklinkText : pluginScope != nil ? pluginText : folderScope != nil ? folderText : filter == .all ? inputState.rawQuery : filterText }
        set {
            if enterQuicklinkCommand(newValue) || enterPluginCommand(newValue) || enterCategoryCommand(newValue) { return }
            if quicklinkScope != nil { quicklinkText = newValue }
            else if pluginScope != nil { pluginText = newValue }
            else if folderScope != nil { folderText = newValue }
            else if filter == .all { inputState.replaceRawQuery(newValue, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks) }
            else { filterText = newValue }
            update()
        }
    }
    private(set) var results: [SearchResult] = []
    private(set) var isSearching = false
    /// Bumped on every input change. Rows published for an older revision belong to a
    /// superseded query, so they must neither stay on screen nor be executed.
    private var inputRevision = 0
    /// Revision the rows currently held in `results` were published for.
    private var publishedRevision = 0
    private(set) var currencyConversion: CurrencyResult?
    private(set) var currencyConversions: [CurrencyResult] = []
    private(set) var currencyShowsAll = false
    private(set) var timeZoneConversion: TimeZoneConversionResult?
    private(set) var timeZoneConversions: [TimeZoneConversionResult] = []
    var selection = 0 {
        didSet { if selection != oldValue { closeActionsMenu() } }
    }
    @ObservationIgnored var actionsMenuFrame = CGRect.zero
    private(set) var isActionsMenuPresented = false
    var actionSelection = 0
    private var actionMenuTarget: SearchResult?
    private(set) var terminal: TerminalSession?
    private(set) var status: String?
    /// Transient feedback shown above the shell, like the clipboard panel's toast.
    private(set) var toast: String?
    private var toastTask: Task<Void, Never>?

    var actionPreferences: SettingsPreferences { app.preferences }
    var launcherWindowMode: LauncherWindowMode { app.preferences.launcherWindowMode }
    private let app: AppModel
    private let apps: AppsProvider
    private let files: SpotlightProvider
    private let chrome = ChromeTabsProvider()
    private let shortcuts = ShortcutsProvider()
    private var coordinator: SearchCoordinator
    private var tabCoordinator: SearchCoordinator?
    /// Bookmarks are searched only inside the `bm` scope, never in default search.
    private var bookmarkCoordinator: SearchCoordinator?
    private let searchProviders: [any SearchProvider]?
    private var searchProviderCount = 0
    private var searchSources: Set<SearchSource> = []
    private var remainingSearchProviders = 0
    private var batches: [SearchBatch] = []
    private var direct: [SearchResult] = []
    private var builtInCommandIDs: [String: String] = [:]
    private var isShowingDefaultExpandedResults = false
    private var chromeAccessTask: Task<Void, Never>?
    private let chromeAccessOverride: Bool?
    private(set) var chromeBookmarkAccessAllowed = false
    private var searchTask: Task<Void, Never>?
    private var defaultAppsTask: Task<Void, Never>?
    private var currencyTask: Task<Void, Never>?
    private var terminalTask: Task<Void, Never>?
    private var pendingApplicationLaunch = false
    private(set) var isConfirmingQuit = false
    var onQuit: () -> Void = { NSApp.terminate(nil) }
    var onWillHide: () -> Void = {}
    var onHide: () -> Void = {}
    var onPreviewFile: (PreviewFile) -> Void = { _ in }
    var onAskAI: (String) -> Void = { _ in }

    init(app: AppModel, searchProviders: [any SearchProvider]? = nil, chromeBookmarkAccessAllowed: Bool? = nil,
         applicationOpener: @escaping @MainActor (URL) async throws -> Void = { try await ToolService.openLauncherApplication($0) },
         urlOpener: @escaping @MainActor (URL) -> Bool = { ToolService.openLauncherURL($0) },
         quicklinkTargetOpener: @escaping @MainActor (URL, URL) async throws -> Void = { try await ToolService.openLauncherTarget($0, withApplicationAt: $1) },
         clipboardTextProvider: @escaping @MainActor () -> String = { ClipboardAccess.currentText() }) {
        self.app = app
        self.applicationOpener = applicationOpener
        self.urlOpener = urlOpener
        self.quicklinkTargetOpener = quicklinkTargetOpener
        self.clipboardTextProvider = clipboardTextProvider
        self.searchProviders = searchProviders
        self.chromeAccessOverride = chromeBookmarkAccessAllowed
        apps = AppsProvider(cacheURL: searchProviders == nil
            ? app.store.root.appendingPathComponent("Caches/app-index.json") : nil)
        let reader = SettingsReader(store: app.store)
        files = SpotlightProvider(settings: {
            let s = reader.load()
            return (s.fileScopes.map { URL(filePath: $0) }, s.excludedDirectories)
        })
        coordinator = SearchCoordinator(providers: [])
        rebuildProviders()
        if searchProviders == nil { prewarm() }
    }

    /// Pays every per-process first-use cost in the background so the first search after
    /// launch is as fast as later ones. Chrome is skipped: it may raise an automation prompt.
    private func prewarm() {
        apps.prewarm()
        files.prewarm()
        Task.detached(priority: .userInitiated) {
            PinyinMatcher.prewarm()
            CurrencyQuery.prewarm()
            TimeZoneConverter.prewarm()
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
            let commands = await self.app.tools.plugins.launcherCommands()
            guard !Task.isCancelled else { return }
            guard commands != self.pluginCommands else { return }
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
            if self.pluginRunID == nil, !self.enterPluginCommand(self.query) { self.update() }
        }
        if searchProviders == nil { apps.prewarm() }
        chromeAccessTask?.cancel()
        chromeBookmarkAccessAllowed = chromeAccessOverride ?? (searchProviders != nil ? true : (app.chromeBookmarkAccessState == .authorized))
        configureProviders()
        guard searchProviders == nil, chromeAccessOverride == nil else { return }
        chromeAccessTask = Task { [weak self] in
            guard let self else { return }
            let state = await self.app.refreshChromeBookmarkAccess()
            guard !Task.isCancelled else { return }
            let allowed = state == .authorized
            guard allowed != self.chromeBookmarkAccessAllowed else { return }
            self.chromeBookmarkAccessAllowed = allowed
            self.configureProviders()
            guard self.quicklinkScope == nil, self.pluginScope == nil else { return }
            let rawQuery = self.query
            if self.filter == .all, self.folderScope == nil {
                self.inputState.replaceRawQuery(rawQuery, keywords: self.app.keywords,
                                                bookmarksEnabled: self.canSearchBookmarks)
            }
            self.update()
        }
    }

    private func configureProviders() {
        coordinator.cancel()
        bookmarkCoordinator?.cancel()
        tabCoordinator?.cancel()
        if let searchProviders {
            let general = searchProviders.filter { $0.source != .bookmark &&
                ($0.source != .link || chromeBookmarkAccessAllowed) && filter.includes($0.source) }
            let tabs = searchProviders.filter { $0.source == .chromeTab && app.settings.enabledSources.contains(.chrome) }
            tabCoordinator = tabs.isEmpty ? nil : SearchCoordinator(providers: tabs)
            let marks = searchProviders.filter { $0.source == .bookmark && chromeBookmarkAccessAllowed }
            searchProviderCount = general.count
            searchSources = Set(general.map(\.source))
            coordinator = SearchCoordinator(providers: general, perProviderLimit: filter.providerLimit)
            bookmarkCoordinator = marks.isEmpty ? nil : SearchCoordinator(providers: marks)
            return
        }
        let reader = SettingsReader(store: app.store)
        let useChrome = app.settings.enabledSources.contains(.chrome)
        let links = LinksProvider(knownSites: { [chrome] in
            useChrome ? ((try? ChromeBookmarkService.read(accessBookmark: reader.load().chromeBookmarkFolderAccess)) ?? []).map(\.url) + chrome.cachedURLs : []
        })
        var providers: [any SearchProvider] = [apps, shortcuts, files]
        tabCoordinator = useChrome ? SearchCoordinator(providers: [chrome]) : nil
        if useChrome { providers.append(chrome) }
        if useChrome && chromeBookmarkAccessAllowed {
            providers.append(links)
            bookmarkCoordinator = SearchCoordinator(providers: [ChromeBookmarksProvider(load: {
                try ChromeBookmarkService.read(accessBookmark: reader.load().chromeBookmarkFolderAccess)
            }, onFailure: { [weak self] query, _ in
                Task { @MainActor in
                    guard let self, self.isBookmarkScope, self.inputText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                    self.chromeBookmarkAccessAllowed = false
                    self.configureProviders()
                    self.inputState.replaceRawQuery(self.query, keywords: self.app.keywords, bookmarksEnabled: false)
                    self.update()
                }
            })])
        } else {
            bookmarkCoordinator = nil
        }
        providers = providers.filter { filter.includes($0.source) }
        searchProviderCount = providers.count
        searchSources = Set(providers.map(\.source))
        coordinator = SearchCoordinator(providers: providers, perProviderLimit: filter.providerLimit)
    }

    /// Panel hidden: cancel work and drop result payloads (resource scope = panel).
    func reset() {
        inputRevision += 1
        quicklinkScope = nil
        quicklinkText = ""
        pluginCatalogTask?.cancel()
        pluginTask?.cancel()
        systemActionProbeTask?.cancel()
        systemActionProbeTask = nil
        systemActionStates = [:]
        pluginRunID = nil
        pluginScope = nil
        pluginText = ""
        windowSnapshot = nil
        stopObservingWindowTerminations()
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
        bookmarkCoordinator?.cancel()
        tabCoordinator?.cancel()
        searchTask?.cancel()
        defaultAppsTask?.cancel()
        defaultAppsTask = nil
        currencyTask?.cancel()
        batches = []
        direct = []
        results = []
        currencyConversion = nil
        currencyConversions = []
        currencyShowsAll = false
        timeZoneConversion = nil
        timeZoneConversions = []
        isShowingDefaultExpandedResults = false
        pendingApplicationLaunch = false
        snippetPasteTarget = .unavailable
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

    func prepareForPresentation() {
        guard launcherWindowMode == .expanded else { return }
        update()
    }

    func refreshForWindowModeChange() {
        guard filter == .all, !hasScope,
              query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        update()
    }

    var defaultCurrencyCode: String { app.preferences.defaultCurrencyCode }
    var defaultTimeZoneIdentifier: String { app.preferences.defaultTimeZoneIdentifier }
    var useNumberGroupingSeparator: Bool { app.preferences.useNumberGroupingSeparator }

    func refreshConversionDefaults() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch router.route(query) {
        case .currency, .timeZone:
            update()
        default:
            break
        }
    }

    func refreshNumberFormatting() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch router.route(query) {
        case .calculation, .conversion:
            update()
        case .currency:
            if !currencyConversions.isEmpty {
                let grouping = useNumberGroupingSeparator
                direct = currencyConversions.compactMap { Self.currencyRow($0, groupingSeparator: grouping) }
                publish()
            } else {
                update()
            }
        default:
            break
        }
    }

    private var router: IntentRouter {
        IntentRouter(
            keywords: app.keywords,
            terminalKeyword: app.settings.terminalCommandKeyword,
            defaultCurrencyCode: app.preferences.defaultCurrencyCode,
            defaultTimeZoneIdentifier: app.preferences.defaultTimeZoneIdentifier,
            useNumberGroupingSeparator: app.preferences.useNumberGroupingSeparator
        )
    }

    var commandInput: (command: KeywordCommand, text: String)? {
        inputState.command.map { (command: $0, text: inputState.text) }
    }

    private var cachedRoute: Route = .empty

    var calculation: (expression: String, result: String)? {
        guard filter == .all, !hasScope, case .calculation(_, let value) = cachedRoute else { return nil }
        return (query, Calculator.format(value, groupingSeparator: useNumberGroupingSeparator))
    }

    var unitConversion: ConversionResult? {
        guard filter == .all, !hasScope, case .conversion(let value) = cachedRoute else { return nil }
        return value
    }

    var explicitCurrencyConversion: (query: CurrencyQuery, value: Double)? {
        guard !currencyShowsAll, currencyConversions.count == 1,
              case .converted(let value, _, _, _, let query) = currencyConversion else { return nil }
        return (query, value)
    }

    var explicitTimeZoneConversion: TimeZoneConversionResult? {
        guard timeZoneConversions.count == 1, let conversion = timeZoneConversion,
              !conversion.showsAllTimeZones else { return nil }
        return conversion
    }

    var isCardOnlyConversion: Bool {
        unitConversion != nil || explicitCurrencyConversion != nil || explicitTimeZoneConversion != nil
    }

    var calculationCompletion: String? { calculation.map { "= " + $0.result } }

    var terminalApplication: LauncherTerminalApplication {
        app.settings.terminalApplicationID.flatMap(LauncherTerminalApplication.init(rawValue:)) ?? .system
    }

    var terminalIcon: NSImage? { ToolService.launcherTerminalIcon(terminalApplication) }

    var isTerminalScope: Bool { inputState.terminal }
    private var canSearchBookmarks: Bool { chromeBookmarkAccessAllowed && app.settings.enabledSources.contains(.chrome) }
    /// One rule for both display and execution: bookmarks, and links completed from Chrome
    /// bookmark/tab data, need the Chrome grant. The standalone `link` command only opens the
    /// URL the user typed, so it stays usable with the Chrome source off or unauthorized.
    private func isPermitted(_ result: SearchResult) -> Bool {
        switch result.source {
        case .bookmark: return canSearchBookmarks
        case .link: return canSearchBookmarks || inputState.links
        default: return true
        }
    }
    var isTabScope: Bool { inputState.tabs }
    var isBookmarkScope: Bool { inputState.bookmarks }
    var isLinkScope: Bool { inputState.links }
    var isAIScope: Bool { inputState.ai }
    var isWindowSearch: Bool { filter == .windows }
    var hasScope: Bool { quicklinkScope != nil || pluginScope != nil || filter != .all || folderScope != nil || inputState.hasScope }
    var showsScopeIcon: Bool { hasScope && !isWindowSearch }

    func enterWindowSearch() {
        reset()
        setFilter(.windows, query: "")
    }

    var inputText: String {
        get { quicklinkScope != nil ? quicklinkText : pluginScope != nil ? pluginText : folderScope != nil ? folderText : filter == .all ? inputState.text : filterText }
        set {
            if enterQuicklinkCommand(newValue) || enterPluginCommand(newValue) || enterCategoryCommand(newValue) { return }
            if quicklinkScope != nil { quicklinkText = newValue }
            else if pluginScope != nil { pluginText = newValue }
            else if folderScope != nil { folderText = newValue }
            else if filter == .all { inputState.edit(newValue, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks) }
            else { filterText = newValue }
            update()
        }
    }

    func leaveCommand() {
        guard hasScope else { return }
        if quicklinkScope != nil {
            let text = quicklinkText
            quicklinkScope = nil
            quicklinkText = ""
            inputState.replaceRawQuery(text, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            update()
            return
        }
        if pluginScope != nil {
            let text = pluginText
            pluginScope = nil
            pluginText = ""
            inputState.replaceRawQuery(text, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            update()
            return
        }
        if let previous = folderStack.popLast() {
            folderText = folderStack.isEmpty ? "" : previous.previousText
            update()
            return
        }
        if filter != .all {
            setFilter(.all)
            return
        }
        inputState.leaveCommand()
        update()
    }

    func backspaceOnEmptyInput() -> Bool {
        if quicklinkScope != nil {
            guard quicklinkText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        if pluginScope != nil {
            guard pluginText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        if folderScope != nil {
            guard folderText.isEmpty else { return false }
            if app.preferences.folderBackspaceBehavior == .exitNavigation {
                folderStack = []
                folderText = ""
                filterText = ""
                inputState.replaceRawQuery("", keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
                update()
            } else {
                leaveCommand()
            }
            return true
        }
        if filter == .windows {
            return false
        }
        if filter != .all {
            guard inputText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        guard inputState.backspaceOnEmptyText() else { return false }
        update()
        return true
    }

    @discardableResult
    func enterSelectedFolder() -> Bool {
        guard !isActionsMenuPresented, results.indices.contains(selection) else { return false }
        let result = results[selection]
        guard result.source == .file,
              let folder = ToolService.launcherFolder(at: result.target.identifier) else { return false }
        folderStack.append((folder, inputText))
        folderText = ""
        update()
        return true
    }

    var canEnterSelectedFolder: Bool {
        guard results.indices.contains(selection), results[selection].source == .file else { return false }
        return ToolService.launcherFolder(at: results[selection].target.identifier) != nil
    }

    func windowCommandShortcutLabel(for result: SearchResult) -> String? {
        if result.target.kind == "window-command",
           let command = WindowTilingCommandID(rawValue: result.target.identifier) {
            return app.preferences.windowHotKey(for: command)?.label
        }
        if result.target.kind == "window-room",
           let roomID = UUID(uuidString: result.target.identifier) {
            return app.preferences.windowRoomHotKey(for: roomID)?.label
        }
        return nil
    }

    func windowRoomIconSymbol(for result: SearchResult) -> String? {
        if result.target.kind == "window-room",
           let roomID = UUID(uuidString: result.target.identifier) {
            return app.preferences.windowRoom(id: roomID)?.iconSymbol ?? WindowRoom.defaultIconSymbol
        }
        if result.target.kind == "window-room-capture" {
            return "plus.rectangle.on.rectangle"
        }
        return nil
    }

    func quicklink(for result: SearchResult) -> Quicklink? {
        guard Self.isQuicklinkKind(result.target.kind),
              let id = UUID(uuidString: result.target.identifier) else { return nil }
        return quicklink(id: id)
    }

    private func quicklink(id: UUID) -> Quicklink? {
        if let scope = quicklinkScope, scope.id == id { return scope }
        return app.preferences.quicklinks.first { $0.id == id }
    }

    private static func isQuicklinkKind(_ kind: String) -> Bool {
        kind == "quicklink" || kind == "quicklink-keyword-match" || kind == "quicklink-expanded"
    }

    func keyword(for result: SearchResult) -> String? {
        guard result.source == .keyword else { return nil }
        if result.target.kind == "snippet" {
            let keyword = app.snippets.first(where: { $0.id == result.target.identifier })?.normalizedKeyword ?? ""
            return keyword.isEmpty ? nil : keyword
        }
        if Self.isQuicklinkKind(result.target.kind) {
            return quicklink(for: result)?.normalizedKeyword
        }
        if result.target.kind == "window-command",
           let command = WindowTilingCommandID(rawValue: result.target.identifier) {
            let alias = app.preferences.windowCommandAlias(command)
            return alias.isEmpty ? nil : alias
        }
        if result.target.kind == "system-action",
           let actionID = SystemActionID(rawValue: result.target.identifier) {
            let alias = app.preferences.systemActionAlias(actionID)
            return alias.isEmpty ? nil : alias
        }
        if result.target.kind == "keyword-match" {
            return KeywordCommand.builtIn.first { $0.url(for: "")?.absoluteString == result.target.identifier }?.keyword
        }
        if let command = commandInput?.command {
            return KeywordCommand.builtIn.first { $0.urlTemplate == command.urlTemplate }?.keyword
        }
        return KeywordCommand.builtIn.first {
            $0.url(for: query.trimmingCharacters(in: .whitespacesAndNewlines))?.absoluteString == result.target.identifier
        }?.keyword
    }

    private func update() {
        inputRevision += 1
        pluginTask?.cancel()
        systemActionProbeTask?.cancel()
        systemActionProbeTask = nil
        pluginRunID = nil
        cachedRoute = .empty
        closeActionsMenu()
        builtInCommandIDs = [:]
        if inputState.bookmarks && !canSearchBookmarks {
            let rawQuery = inputState.rawQuery
            inputState.replaceRawQuery(rawQuery, keywords: app.keywords, bookmarksEnabled: false)
        }
        let previousCurrencyConversion = currencyConversion
        let previousCurrencyConversions = currencyConversions
        let previousCurrencyShowsAll = currencyShowsAll
        let previousCurrencyDirect = direct.filter { $0.source == .currency }
        currencyConversion = nil
        currencyConversions = []
        currencyShowsAll = false
        timeZoneConversion = nil
        timeZoneConversions = []
        status = nil
        selection = 0
        searchTask?.cancel()
        defaultAppsTask?.cancel()
        defaultAppsTask = nil
        isShowingDefaultExpandedResults = false
        coordinator.cancel()
        bookmarkCoordinator?.cancel()
        tabCoordinator?.cancel()
        currencyTask?.cancel()
        if let scope = quicklinkScope {
            updateQuicklinkScope(scope)
            return
        }
        if let scope = pluginScope {
            updatePluginScope(scope)
            return
        }
        if let folder = folderScope {
            searchFolder(folder)
            return
        }
        if filter == .windows {
            searchWindows()
            return
        }
        if filter == .snippets {
            batches = []
            isSearching = false
            remainingSearchProviders = 0
            let matches = SnippetSearch.search(inputText, in: app.snippets)
            direct = matches.map(Self.snippetSearchResult)
            if direct.isEmpty {
                status = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? NSLocalizedString("暂无文本片段", tableName: "Launcher", comment: "")
                    : NSLocalizedString("没有匹配的文本片段", tableName: "Launcher", comment: "")
            } else {
                status = nil
            }
            publish()
            return
        }
        if filter == .calculatorHistory {
            batches = []
            isSearching = false
            remainingSearchProviders = 0
            direct = ToolService.calculatorHistory(in: app.store, query: inputText).map { record in
                SearchResult(source: .calculator,
                             target: TargetRef(kind: "calculator-history", identifier: record.id),
                             title: "\(record.expression) = \(record.result)",
                             actions: [.copy(record.result)], score: 100)
            }
            status = direct.isEmpty ? NSLocalizedString("暂无计算记录", tableName: "Launcher", comment: "") : nil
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
                    result.title = String(format: NSLocalizedString("询问 AI：%@", comment: ""), inputState.text)
                    return [result]
                } ?? []
            } else if let url = LauncherWebURL.parse(inputState.text) {
                direct = [SearchResult(source: .link, target: TargetRef(kind: "url", identifier: url.absoluteString),
                                       title: NSLocalizedString("打开链接", comment: ""), subtitle: url.absoluteString,
                                       actions: [.openURL(url), .copy(url.absoluteString)], score: 100)]
            }
            publish()
            return
        }
        if inputState.tabs || inputState.bookmarks {
            searchScopedBrowser(inputState.text)
            return
        }
        if filter == .all, !hasScope, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           launcherWindowMode == .expanded {
            populateDefaultExpandedResults()
            return
        }
        let route: Route = filter != .all
            ? (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .search(query: query))
            : isTerminalScope && inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Route.empty
            : commandInput.map { Route.keyword($0.command, query: $0.text) } ?? router.route(query)
        cachedRoute = route
        isSearching = router.includesSearch(route) && searchProviderCount > 0
        remainingSearchProviders = isSearching ? searchProviderCount : 0
        direct = router.directResults(for: route)
        // Core routing keeps stable command names; presentation uses the app's bundle.
        if case .keyword(let command, let text) = route {
            let name = NSLocalizedString(command.name, comment: "Built-in website command")
            direct = direct.map { result in
                var result = result
                if let preset = KeywordCommand.builtIn.first(where: { $0.urlTemplate == command.urlTemplate }) {
                    builtInCommandIDs[result.id] = preset.keyword
                }
                result.title = command.supportsQuery
                    ? String(format: NSLocalizedString("%@：%@", comment: "Website search result"), name, text)
                    : String(format: NSLocalizedString("打开 %@", comment: "Open website"), name)
                if !command.supportsQuery {
                    result.subtitle = NSLocalizedString("仅打开网页，问题不会传递到网站", comment: "Website command limitation")
                }
                return result
            }
        }
        if case .conversation(let prompt) = route {
            direct = direct.map { result in
                var result = result
                result.title = String(format: NSLocalizedString("询问 AI：%@", comment: ""), prompt)
                return result
            }
        }
        if case .terminal(let command) = route {
            direct = direct.map { result in
                var result = result
                result.title = String(format: NSLocalizedString("运行：%@", comment: ""), command)
                result.subtitle = NSLocalizedString("↩ 在终端中运行", comment: "")
                return result
            }
        }
        if filter == .quickLinks, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            direct += quicklinkSearchResults(for: "", includeAllWhenEmpty: true)
        }
        if case .search(let text) = route {
            if filter == .all, QuitAskyCommand.matches(text) { direct.append(QuitAskyCommand.result) }
            if filter == .all || filter == .quickLinks {
                direct += quicklinkSearchResults(for: text, includeAllWhenEmpty: false)
            }
            direct += app.keywords.commands.compactMap { command in
                let exact = command.keyword.caseInsensitiveCompare(text.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                guard exact || command.urlTemplate.contains("{query}"),
                      let url = command.url(for: exact ? "" : text) else { return nil }
                let result = SearchResult(source: .keyword, target: TargetRef(kind: exact ? "keyword-match" : "url", identifier: url.absoluteString),
                                          title: NSLocalizedString(command.name, comment: "Built-in website command"), actions: exact ? [.open] : [.openURL(url)], score: 0)
                if let preset = KeywordCommand.builtIn.first(where: { $0.urlTemplate == command.urlTemplate }) {
                    builtInCommandIDs[result.id] = preset.keyword
                }
                return result
            }
            let aliasQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
            direct += app.preferences.aliases.compactMap { item in
                guard item.alias.caseInsensitiveCompare(aliasQuery) == .orderedSame else { return nil }
                let actions: [ResultAction] = item.kind == "shortcut" ? [.runShortcut(name: item.target)] : [.open, .revealInFinder]
                return SearchResult(source: .keyword, target: TargetRef(kind: "launcher-alias", identifier: item.target),
                                    title: item.alias, subtitle: item.kind == "app" ? URL(filePath: item.target).deletingPathExtension().lastPathComponent : item.target,
                                    actions: actions, score: 100)
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if filter == .all {
                // An exact trigger must outrank a command whose name merely contains the query.
                let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
                let windowMgmtInLauncher = app.preferences.windowManagementEnabled && app.preferences.windowManagementShowInLauncher
                var nameMatches: [SearchResult] = []
                for command in Self.preparedSearchCommands where app.isSearchCommandEnabled(command.id) {
                    // When Window Management is visible in Launcher, its upgraded display-move commands supersede the legacy pair.
                    if windowMgmtInLauncher,
                       (command.id == "windowPreviousDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.previousDisplay))
                        || (command.id == "windowNextDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.nextDisplay)) {
                        continue
                    }
                    let exact = app.commandKeyword(command.id).caseInsensitiveCompare(trimmed) == .orderedSame
                    let isCategory = LauncherFilter(commandID: command.id) != nil
                        || ["colorPicker", "windowPreviousDisplay", "windowNextDisplay"].contains(command.id)
                    var categoryName = false
                    if isCategory && !trimmed.isEmpty {
                        if command.rawTitle.localizedStandardContains(trimmed)
                            || command.localizedTitle.localizedStandardContains(trimmed) {
                            categoryName = true
                        } else if let pinyinQuery {
                            if let rawPinyin = command.rawPinyin,
                               PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: rawPinyin) {
                                categoryName = true
                            } else if let localizedPinyin = command.localizedPinyin,
                                      PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: localizedPinyin) {
                                categoryName = true
                            }
                        }
                    }
                    guard exact || categoryName,
                          command.id != "bookmark" || canSearchBookmarks,
                          command.id != "tabs" || tabCoordinator != nil else { continue }
                    let result = SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: command.id),
                                              title: command.localizedTitle, actions: [.open], score: 100)
                    if exact { direct.append(result) } else { nameMatches.append(result) }
                }
                direct += nameMatches

                if windowMgmtInLauncher && !trimmed.isEmpty {
                    let lowered = trimmed.lowercased()
                    let isSplitDiscovery = ["分屏", "窗口分屏", "fenping", "fp", "split", "tile"].contains(lowered)
                    var exactWindowMatches: [SearchResult] = []
                    var fuzzyWindowMatches: [SearchResult] = []
                    for item in Self.preparedWindowCommands {
                        let cmd = item.command
                        guard app.preferences.isWindowCommandVisibleInLauncher(cmd.id) else { continue }
                        let customAlias = app.preferences.windowCommandAlias(cmd.id)
                        let exactCustomAlias = !customAlias.isEmpty && customAlias.caseInsensitiveCompare(trimmed) == .orderedSame
                        let exactDefaultAlias = customAlias.isEmpty && cmd.defaultSearchAliases.contains {
                            $0.caseInsensitiveCompare(trimmed) == .orderedSame
                        }
                        var matched = exactCustomAlias || exactDefaultAlias
                        if !matched {
                            if cmd.titleKey.localizedStandardContains(trimmed)
                                || item.localizedTitle.localizedStandardContains(trimmed)
                                || cmd.englishTitle.localizedStandardContains(trimmed)
                                || (!customAlias.isEmpty && customAlias.localizedStandardContains(trimmed))
                                || (isSplitDiscovery && WindowTilingEngine.isTileCommand(cmd.id)) {
                                matched = true
                            } else if let pinyinQuery {
                                if let rawPinyin = item.rawPinyin,
                                   PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: rawPinyin) {
                                    matched = true
                                } else if let localizedPinyin = item.localizedPinyin,
                                          PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: localizedPinyin) {
                                    matched = true
                                }
                            }
                        }
                        guard matched else { continue }
                        let result = SearchResult(
                            source: .keyword,
                            target: TargetRef(kind: "window-command", identifier: cmd.id.rawValue),
                            title: item.localizedTitle,
                            subtitle: cmd.englishTitle,
                            actions: [.open],
                            score: exactCustomAlias ? 110 : (exactDefaultAlias ? 100 : 80)
                        )
                        if exactCustomAlias || exactDefaultAlias {
                            exactWindowMatches.append(result)
                        } else {
                            fuzzyWindowMatches.append(result)
                        }
                    }
                    direct += exactWindowMatches + fuzzyWindowMatches

                    let roomMatches = WindowRoomMatcher.match(query: trimmed, in: app.preferences.windowRooms)
                    for match in roomMatches {
                        let room = match.room
                        let countLabel = String(format: NSLocalizedString("%d 个窗口", comment: ""), room.items.count)
                        let appSummary = room.uniqueApplicationNames.prefix(3).joined(separator: "、")
                        let subtitle = appSummary.isEmpty ? countLabel : "\(countLabel) · \(appSummary)"
                        direct.append(SearchResult(
                            source: .keyword,
                            target: TargetRef(kind: "window-room", identifier: room.id.uuidString),
                            title: room.name,
                            subtitle: subtitle,
                            actions: [.open],
                            score: Double(match.score)
                        ))
                    }
                    if WindowRoomMatcher.matchesCaptureCommand(trimmed) {
                        direct.append(SearchResult(
                            source: .keyword,
                            target: TargetRef(kind: "window-room-capture", identifier: "capture"),
                            title: NSLocalizedString("捕获当前窗口为场景", comment: ""),
                            subtitle: NSLocalizedString("将当前桌面多个应用窗口保存为新场景", comment: ""),
                            actions: [.open],
                            score: 78
                        ))
                    }
                }

                if !trimmed.isEmpty {
                    let snippetMatches = SnippetSearch.search(trimmed, in: app.snippets)
                    direct += snippetMatches.prefix(8).map(Self.snippetSearchResult)
                }

                if app.preferences.systemActionsEnabled && !trimmed.isEmpty {
                    let matches = Self.systemActionMatcher.match(
                        query: trimmed,
                        disabledIDs: app.preferences.disabledSystemActionIDs,
                        customAliases: app.preferences.systemActionAliasMap
                    )
                    if !matches.isEmpty {
                        direct += matches.map { match in
                            SearchResult(
                                source: .keyword,
                                target: TargetRef(kind: "system-action", identifier: match.action.id.rawValue),
                                title: NSLocalizedString(match.action.titleKey, comment: ""),
                                subtitle: systemActionRowStatus(for: match.action),
                                actions: [.open],
                                score: match.score
                            )
                        }
                        let missingToggleIDs = matches
                            .map(\.action)
                            .filter { $0.isToggle && systemActionStates[$0.id] == nil }
                            .map(\.id)
                        if !missingToggleIDs.isEmpty {
                            let revision = inputRevision
                            systemActionProbeTask = Task { @MainActor [weak self] in
                                let probed = await ToolService.probeSystemActionStates(for: missingToggleIDs)
                                guard !Task.isCancelled, let self, revision == self.inputRevision else { return }
                                for (id, state) in probed {
                                    self.systemActionStates[id] = state
                                }
                                self.refreshSystemActionResultSubtitles()
                                self.publish()
                            }
                        }
                    }
                }
            }
            let hasExactSearchCommand = direct.contains { $0.target.kind == "search-command" }
            if filter == .all, !hasExactSearchCommand, tabCoordinator != nil, !trimmed.isEmpty {
                direct.append(SearchResult(source: .chromeTab, target: TargetRef(kind: "tab-search", identifier: trimmed),
                                           title: NSLocalizedString("搜索开启的标签页", comment: ""), subtitle: trimmed, actions: [.open], score: 0))
            }
            if filter == .all, !hasExactSearchCommand, bookmarkCoordinator != nil, !trimmed.isEmpty {
                direct.append(SearchResult(source: .bookmark, target: TargetRef(kind: Self.bookmarkSearchKind, identifier: trimmed),
                                           title: NSLocalizedString("搜索书签", comment: ""), subtitle: trimmed, actions: [.open], score: 0))
            }
        }
        batches = router.includesSearch(route) ? retainedBatches(for: query) : []
        var excludedSources: Set<SearchSource> = []
        if router.includesSearch(route), searchProviders == nil {
            if filter.includes(.app), let warmApps = apps.searchCached(query, limit: filter.providerLimit) {
                batches.removeAll { $0.provider == .app }
                batches.append(SearchBatch(queryID: QueryID(0), provider: .app, results: warmApps))
                excludedSources.insert(.app)
            }
            if filter.includes(.shortcut), searchSources.contains(.shortcut),
               let warmShortcuts = shortcuts.searchCached(query, limit: filter.providerLimit) {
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
        }
        if case .timeZone(let q) = route {
            let conversions = TimeZoneConverter.conversions(q, preferredTarget: app.preferences.defaultTimeZoneIdentifier)
            timeZoneConversions = conversions
            timeZoneConversion = conversions.first
            direct = conversions.map(Self.timeZoneRow)
        }
        if case .currency(let q) = route {
            status = nil
            let exchange = app.exchange
            let preferredCurrency = app.preferences.defaultCurrencyCode
            if let cached = ToolService.cachedLauncherCurrencyResults(q, preferredTarget: preferredCurrency, service: exchange) {
                applyCurrencyResults(cached.results, showsAll: q.showsAllCurrencies)
                isSearching = false
                if cached.needsRefresh {
                    let expectedQuery = query
                    currencyTask = Task { [weak self] in
                        let rows = await ToolService.launcherCurrencyResults(q, preferredTarget: preferredCurrency, service: exchange)
                        guard !Task.isCancelled, let self, self.query == expectedQuery else { return }
                        self.applyCurrencyResults(rows, showsAll: q.showsAllCurrencies)
                        self.publish()
                    }
                }
            } else {
                isSearching = true
                // Keep the previous currency cards/rows on screen while a refresh runs so editing
                // an existing currency query never flashes empty.
                if !previousCurrencyConversions.isEmpty {
                    currencyShowsAll = previousCurrencyShowsAll
                    currencyConversions = previousCurrencyConversions
                    currencyConversion = previousCurrencyConversion
                    direct = previousCurrencyDirect
                }
                currencyTask = Task { [weak self] in
                    let loadingHint = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        self?.status = NSLocalizedString("正在获取汇率…", comment: "")
                    }
                    defer { loadingHint.cancel() }
                    let rows = await withTaskCancellationHandler {
                        await ToolService.launcherCurrencyResults(q, preferredTarget: preferredCurrency, service: exchange)
                    } onCancel: {
                        loadingHint.cancel()
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.isSearching = false
                    self.status = nil
                    self.applyCurrencyResults(rows, showsAll: q.showsAllCurrencies)
                    self.publish()
                }
            }
        }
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
                searchTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(60)) }
                    catch { return }
                    guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
                    self.coordinator.query(text, excluding: excludedSources) { [weak self] batch in
                        guard let self, revision == self.inputRevision else { return }
                        self.batches.removeAll { $0.provider == batch.provider }
                        self.batches.append(batch)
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

    private func applyCurrencyResults(_ rows: [CurrencyResult], showsAll: Bool) {
        let converted = rows.filter {
            if case .converted = $0 { return true }
            return false
        }
        currencyShowsAll = showsAll
        currencyConversions = converted
        currencyConversion = converted.first
        let grouping = useNumberGroupingSeparator
        direct = converted.compactMap { Self.currencyRow($0, groupingSeparator: grouping) }
    }

    private static let defaultExpandedAppLimit = 8

    private func defaultBuiltInSearchCommands() -> [SearchResult] {
        let windowMgmtInLauncher = app.preferences.windowManagementEnabled && app.preferences.windowManagementShowInLauncher
        return AppModel.searchCommands.compactMap { command in
            guard app.isSearchCommandEnabled(command.0),
                  command.0 != "quickActions" || app.preferences.quickActionsEnabled,
                  command.0 != "bookmark" || canSearchBookmarks,
                  command.0 != "tabs" || tabCoordinator != nil else { return nil }
            if windowMgmtInLauncher,
               (command.0 == "windowPreviousDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.previousDisplay))
                || (command.0 == "windowNextDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.nextDisplay)) {
                return nil
            }
            return SearchResult(
                source: .keyword,
                target: TargetRef(kind: "search-command", identifier: command.0),
                title: NSLocalizedString(command.1, comment: ""),
                actions: [.open],
                score: 50
            )
        }
    }

    private func populateDefaultExpandedResults() {
        isShowingDefaultExpandedResults = true
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        let commands = defaultBuiltInSearchCommands()
        if searchProviders == nil {
            if let cachedApps = apps.cachedDefaultResults(limit: Self.defaultExpandedAppLimit) {
                direct = cachedApps + commands
                publish()
            } else {
                direct = commands
                publish()
                let appsProvider = apps
                let revision = inputRevision
                defaultAppsTask = Task { [weak self] in
                    let loadedApps = await appsProvider.defaultResults(limit: Self.defaultExpandedAppLimit)
                    guard !Task.isCancelled, let self,
                          revision == self.inputRevision,
                          self.isShowingDefaultExpandedResults,
                          self.launcherWindowMode == .expanded,
                          self.filter == .all, !self.hasScope,
                          self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    self.direct = loadedApps + self.defaultBuiltInSearchCommands()
                    self.publish()
                }
            }
        } else {
            direct = commands
            publish()
        }
    }

    private func pluginEntry(_ entry: PluginLauncherCommand, kind: String) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: kind, identifier: entry.id),
                     title: entry.command.title, subtitle: entry.command.subtitle ?? entry.pluginName,
                     actions: [.open], score: 100)
    }

    private func enterQuicklinkCommand(_ value: String) -> Bool {
        guard quicklinkScope == nil, pluginScope == nil, filter == .all, folderScope == nil, !inputState.hasScope,
              let separator = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<separator])
        guard token != app.settings.terminalCommandKeyword,
              !app.keywords.commands.contains(where: { $0.keyword.caseInsensitiveCompare(token) == .orderedSame }),
              !AppModel.searchCommands.contains(where: { app.isSearchCommandEnabled($0.0) && app.commandKeyword($0.0).caseInsensitiveCompare(token) == .orderedSame }),
              let (quicklink, rest) = app.quicklinks.matchInput(value) else { return false }
        enterQuicklink(quicklink, text: rest)
        return true
    }

    private func enterQuicklink(_ quicklink: Quicklink, text: String) {
        quicklinkScope = quicklink
        quicklinkText = text
        pluginScope = nil
        pluginText = ""
        filter = .all
        filterText = ""
        inputState.leaveCommand()
        update()
    }

    private func updateQuicklinkScope(_ quicklink: Quicklink) {
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        let context = QuicklinkContext(query: quicklinkText, clipboard: clipboardTextProvider())
        switch quicklink.resolve(with: context) {
        case .success(let resolution):
            let title = quicklinkText.isEmpty
                ? quicklink.name
                : String(format: NSLocalizedString("%@：%@", comment: "Website search result"), quicklink.name, quicklinkText)
            direct = [SearchResult(
                source: .keyword,
                target: TargetRef(kind: "quicklink-expanded", identifier: quicklink.id.uuidString),
                title: title,
                subtitle: resolution.displayTarget,
                actions: [.open],
                score: 100
            )]
            status = nil
        case .failure(let error):
            direct = []
            status = CommandCoordinator.quicklinkErrorMessage(error)
        }
        publish()
    }

    private func quicklinkSearchResults(for text: String, includeAllWhenEmpty: Bool) -> [SearchResult] {
        let hits = app.quicklinks.search(text, includeAllWhenEmpty: includeAllWhenEmpty)
        guard !hits.isEmpty else { return [] }
        let clipboard = hits.contains(where: { !$0.quicklink.supportsQuery && $0.quicklink.usesClipboard })
            ? clipboardTextProvider()
            : ""
        let context = QuicklinkContext(query: "", clipboard: clipboard)
        return hits.map { hit in
            let item = hit.quicklink
            let preview: String
            if item.supportsQuery {
                preview = item.template
            } else if case .success(let resolution) = item.resolve(with: context) {
                preview = resolution.displayTarget
            } else {
                preview = item.template
            }
            return SearchResult(
                source: .keyword,
                target: TargetRef(
                    kind: hit.isExactKeyword ? "quicklink-keyword-match" : "quicklink",
                    identifier: item.id.uuidString
                ),
                title: item.name,
                subtitle: preview,
                actions: [.open],
                score: hit.score
            )
        }
    }

    private func openQuicklink(_ quicklink: Quicklink, query: String) {
        let context = QuicklinkContext(query: query, clipboard: clipboardTextProvider())
        switch quicklink.resolve(with: context) {
        case .failure(let error):
            status = CommandCoordinator.quicklinkErrorMessage(error)
        case .success(let resolution):
            try? ActivityStore(app.store).append(kind: "launcher", sourceID: "launcher", text: quicklink.name)
            if let appPath = quicklink.normalizedApplicationPath {
                let appURL = URL(fileURLWithPath: appPath)
                let opener = quicklinkTargetOpener
                Task { @MainActor [weak self] in
                    do {
                        try await opener(resolution.url, appURL)
                        self?.onHide()
                    } catch {
                        self?.status = NSLocalizedString("无法使用指定应用打开快速链接，请检查应用或链接是否有效", comment: "")
                    }
                }
            } else if urlOpener(resolution.url) {
                onHide()
            } else {
                status = NSLocalizedString("无法打开快速链接，请检查目标地址或应用是否可用", comment: "")
            }
        }
    }

    private func enterPluginCommand(_ value: String) -> Bool {
        guard quicklinkScope == nil, pluginScope == nil, filter == .all, folderScope == nil, !inputState.hasScope,
              let separator = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<separator])
        // Existing user-defined and built-in triggers always keep their meaning.
        guard token != app.settings.terminalCommandKeyword,
              !app.keywords.commands.contains(where: { $0.keyword.caseInsensitiveCompare(token) == .orderedSame }),
              !AppModel.searchCommands.contains(where: { app.isSearchCommandEnabled($0.0) && app.commandKeyword($0.0).caseInsensitiveCompare(token) == .orderedSame }),
              !app.preferences.quicklinks.contains(where: { $0.normalizedKeyword?.caseInsensitiveCompare(token) == .orderedSame }),
              !app.preferences.aliases.contains(where: { $0.alias.caseInsensitiveCompare(token) == .orderedSame }) else { return false }
        let matches = pluginCommands.filter { $0.command.keyword?.caseInsensitiveCompare(token) == .orderedSame }
        guard matches.count == 1, let entry = matches.first else { return false }
        enterPlugin(entry, text: String(value[value.index(after: separator)...]))
        return true
    }

    private func enterPlugin(_ entry: PluginLauncherCommand, text: String) {
        pluginScope = entry
        pluginText = text
        inputState.leaveCommand()
        update()
    }

    private func updatePluginScope(_ entry: PluginLauncherCommand) {
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        if entry.command.mode == .search {
            runPlugin(entry, debounce: true)
        } else {
            direct = [pluginEntry(entry, kind: "plugin-run")]
            publish()
        }
    }

    private func runPlugin(_ entry: PluginLauncherCommand, debounce: Bool = false) {
        guard pluginRunID == nil else { return }
        let text = pluginText
        let runID = UUID()
        let revision = inputRevision
        pluginRunID = runID
        isSearching = true
        // A debounced run must not leave the previous query's rows actionable either.
        direct = []
        publish()
        pluginTask = Task { [weak self] in
            guard let self else { return }
            if debounce {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
            let result = await self.app.tools.runPluginCommand(id: entry.id, query: text)
            guard !Task.isCancelled, revision == self.inputRevision, self.pluginRunID == runID,
                  self.pluginScope == entry, self.pluginText == text else { return }
            self.pluginRunID = nil
            self.isSearching = false
            if result.status == .completed, let output = result.output ?? result.readback {
                do {
                    self.direct = try PluginLauncherOutput.results(output, commandID: entry.id)
                    self.status = self.direct.isEmpty ? NSLocalizedString(entry.command.mode == .action ? "已完成" : "没有匹配结果", tableName: "Plugins", comment: "") : nil
                } catch { self.status = error.localizedDescription }
            } else {
                self.status = result.error?.message ?? NSLocalizedString(result.status == .pendingVerification ? "操作结果尚未核实" : "操作未完成", tableName: "Plugins", comment: "")
            }
            self.publish()
        }
    }

    func windowApplicationPath(for result: SearchResult) -> String? {
        guard result.target.kind == "application-window" else { return nil }
        return windowSnapshot?.entries.first { $0.id == result.target.identifier }?.applicationPath
    }

    private func searchWindows() {
        let text = inputText
        let revision = inputRevision
        batches = []
        if let cached = windowSnapshot {
            isSearching = false
            remainingSearchProviders = 0
            direct = windowSearchResults(from: cached.entries, query: text)
            status = direct.isEmpty ? NSLocalizedString("没有匹配的窗口", comment: "") : nil
            publish()
            return
        }
        isSearching = true
        remainingSearchProviders = 1
        // The first snapshot needs accessibility access and takes time; drop the previous
        // query's rows so Return cannot switch to a window that no longer matches the input.
        direct = []
        publish()
        searchTask = Task { [weak self] in
            do {
                guard let self else { return }
                let snapshot = try await ToolService.launcherWindows()
                guard !Task.isCancelled, revision == self.inputRevision,
                      self.filter == .windows, self.inputText == text else { return }
                self.windowSnapshot = snapshot
                self.observeWindowTerminations()
                self.direct = self.windowSearchResults(from: snapshot.entries, query: text)
                self.status = self.direct.isEmpty ? NSLocalizedString("没有匹配的窗口", comment: "") : nil
            } catch {
                guard let self, !Task.isCancelled, revision == self.inputRevision, self.filter == .windows else { return }
                self.status = NSLocalizedString("请在系统设置中授予 Asky 辅助功能权限后重新搜索窗口", comment: "")
            }
            guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
            self.isSearching = false
            self.remainingSearchProviders = 0
            self.publish()
        }
    }

    private static let bookmarkSearchKind = "bookmark-search"

    private func searchFolder(_ folder: URL) {
        let text = folderText
        let excluded = app.settings.excludedDirectories
        let revision = inputRevision
        lastSearchedFolder = folder
        batches = []
        isSearching = true
        remainingSearchProviders = 1
        // Same rule as scoped browser search: rows from the previous query must not stay
        // actionable while the replacement folder query is still debouncing.
        direct = []
        publish()
        searchTask = Task { [weak self] in
            do {
                if !text.isEmpty { try await Task.sleep(for: .milliseconds(60)) }
                let rows = try await ToolService.searchLauncherFolder(folder, query: text, excluded: excluded)
                guard let self, !Task.isCancelled, revision == self.inputRevision,
                      self.folderScope == folder, self.folderText == text else { return }
                self.direct = rows
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.status = rows.isEmpty ? NSLocalizedString("文件夹中没有匹配项目", comment: "") : nil
                self.publish()
            } catch {
                guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.status = NSLocalizedString("无法读取文件夹，请检查访问权限或文件夹是否已移动。", comment: "")
                self.publish()
            }
        }
    }

    private func searchScopedBrowser(_ text: String) {
        let searchingTabs = inputState.tabs
        let scopedCoordinator = searchingTabs ? tabCoordinator : bookmarkCoordinator
        let revision = inputRevision
        direct = []
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searchingTabs, hasText, searchProviders == nil, scopedCoordinator != nil,
           let warmTabs = chrome.searchCached(text, limit: filter.providerLimit) {
            batches = [SearchBatch(queryID: QueryID(0), provider: .chromeTab, results: warmTabs)]
            remainingSearchProviders = 0
            isSearching = false
            publish()
            return
        }
        isSearching = hasText && scopedCoordinator != nil
        remainingSearchProviders = isSearching ? 1 : 0
        // Bookmarks and cache-missed tabs resolve asynchronously. Publish the empty state
        // right away so the previous query's rows cannot be read as the new query's answer,
        // and cannot be opened with Return while the debounce or the provider is still running.
        batches = []
        publish()
        guard isSearching, let coordinator = scopedCoordinator else { return }
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(60)) }
            catch { return }
            guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
            coordinator.query(text) { [weak self] batch in
                // A batch that arrives after the query moved on belongs to a superseded
                // search and must never replace the newer query's rows.
                guard let self, revision == self.inputRevision,
                      searchingTabs ? self.inputState.tabs : self.inputState.bookmarks,
                      self.inputState.text == text else { return }
                self.batches = [batch]
                self.remainingSearchProviders = 0
                self.isSearching = false
                self.publish()
            }
        }
    }

    private func retainedBatches(for query: String) -> [SearchBatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedQuery = FuzzyMatch.normalize(text)
        guard !normalizedQuery.isEmpty else { return [] }
        let pinyinQuery = PinyinMatcher.normalizeQuery(text)
        // Reuse concrete targets that still match the new input. Query-dependent
        // actions (links, keyword URLs, AI prompts) are always rebuilt separately.
        return batches.compactMap { previous in
            guard searchSources.contains(previous.provider),
                  [.app, .file, .bookmark, .chromeTab, .shortcut].contains(previous.provider) else { return nil }
            var batch = previous
            batch.results = batch.results.filter { result in
                FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: result.title) != nil ||
                    ([.bookmark, .chromeTab].contains(result.source) &&
                     FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: result.subtitle) != nil)
            }
            return batch
        }
    }

    private static func currencyRow(_ r: CurrencyResult, groupingSeparator: Bool) -> SearchResult? {
        guard case .converted(let value, _, _, _, let q) = r else { return nil }
        let v = currencyAmountText(value, groupingSeparator: groupingSeparator)
        return SearchResult(source: .currency, target: TargetRef(kind: "fx", identifier: q.to),
                            title: "\(CurrencyPresentation.name(for: q.to)) \(q.to) \(v)",
                            subtitle: "",
                            actions: [.copy(v)], score: 100)
    }

    private static func timeZoneRow(_ r: TimeZoneConversionResult) -> SearchResult {
        let offset = r.target.offsetText == r.target.name ? "" : " \(r.target.offsetText)"
        let badge = r.target.badgeText.map { " \($0)" } ?? ""
        return SearchResult(
            source: .timeZone,
            target: TargetRef(kind: "tz", identifier: r.target.identifier),
            title: "\(r.target.name)\(offset) \(r.target.formattedTime)\(badge)",
            subtitle: "",
            actions: [.copy(r.target.formattedTime)],
            score: 100
        )
    }

    private func publish() {
        publishedRevision = inputRevision
        var merged = direct + ResultMerger.merge(batches, limit: filter.displayLimit)
        if filter == .all, !hasScope, case .search(let text) = cachedRoute {
            let normalizedText = FuzzyMatch.normalize(text)
            let pinyinText = PinyinMatcher.normalizeQuery(text)
            merged += preparedPluginCommands.compactMap { prepared in
                guard FuzzyMatch.score(normalizedQuery: normalizedText, pinyinQuery: pinyinText, in: prepared.candidate) != nil else { return nil }
                return pluginEntry(prepared.entry, kind: "plugin-command")
            }
            // Generic search shortcuts are not local matches. Plain text with no
            // concrete target falls back to AI regardless of its wording.
            let hasLocalMatch = merged.contains {
                if ["search-command", "plugin-command", "snippet"].contains($0.target.kind) || Self.isQuicklinkKind($0.target.kind) { return true }
                return ($0.source != .keyword || ($0.target.kind == "keyword-match" || $0.target.kind == "launcher-alias" || QuitAskyCommand.isResult($0))) && $0.source != .askAI && $0.target.kind != "bookmark-search" && $0.target.kind != "tab-search"
            }
            if !hasLocalMatch { merged = [] }
        }
        // An empty result is not a confirmed no-match while search or currency work is pending.
        // Defer the AI-only fallback so the list never briefly opens with just AI.
        if filter == .all, !hasScope, !merged.contains(where: { $0.source == .askAI }),
           (!isSearching || !merged.isEmpty),
           var ask = router.askAIResult(for: query) {
            ask.title = String(format: NSLocalizedString("询问 AI：%@", comment: ""), query)
            merged.append(ask)
        }
        merged = merged.filter { filter.includes($0.source) && isPermitted($0) }
        let order: [SearchSource] = [.app, .link, .bookmark, .file, .chromeTab, .shortcut, .keyword, .calculator, .conversion, .currency, .timeZone, .terminal, .askAI]
        let isPrioritySnippet: (SearchResult) -> Bool = { $0.target.kind == "snippet" && $0.score >= 1000 }
        let isPriorityEntry: (SearchResult) -> Bool = {
            ["keyword-match", "quicklink-keyword-match", "launcher-alias"].contains($0.target.kind) || isPrioritySnippet($0)
        }
        let priority = merged.filter { isPriorityEntry($0) || $0.source == .shortcut }
        let remaining = merged.filter { !isPriorityEntry($0) && $0.source != .shortcut }
        merged = priority.filter(isPriorityEntry)
            + priority.filter { $0.source == .shortcut }
            + order.flatMap { source in remaining.filter { $0.source == source } }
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
        // Exact command triggers must remain visible ahead of fuzzy app/shortcut matches,
        // except in the expanded empty-input default list where recent/common apps come first.
        if !isShowingDefaultExpandedResults {
            let exactEntries = merged.filter { ["search-command", "plugin-command"].contains($0.target.kind) }
            merged = exactEntries + merged.filter { !["search-command", "plugin-command"].contains($0.target.kind) }
        }
        merged = merged.filter(QuitAskyCommand.isResult) + merged.filter { !QuitAskyCommand.isResult($0) }
        if isActionsMenuPresented, merged.indices.contains(selection), merged[selection] != actionMenuTarget {
            closeActionsMenu()
        }
        if merged.isEmpty { closeActionsMenu() }
        if filter != .all && filter != .windows { merged = Array(merged.prefix(filter.displayLimit)) }
        if results != merged { results = merged }
        selection = min(selection, max(0, results.count - 1))
    }

    func move(_ delta: Int) {
        if isActionsMenuPresented {
            actionSelection = min(max(actionSelection + delta, 0), max(0, secondaryActions.count - 1))
            return
        }
        // Card-only conversion results have no visible rows to move through.
        guard !isCardOnlyConversion, !results.isEmpty else { return }
        selection = min(max(selection + delta, 0), results.count - 1)
    }

    /// ⌥⌘C copies the selected file/app path, like Finder's "Copy as Pathname".
    func copySelectedPath() -> Bool {
        guard currencyConversion == nil, timeZoneConversion == nil, unitConversion == nil, results.indices.contains(selection),
              results[selection].actions.contains(.revealInFinder) else { return false }
        guard ToolService.copyPluginText(results[selection].target.identifier) else { return false }
        showToast(NSLocalizedString("已拷贝路径", comment: ""))
        return true
    }

    /// Copy the selected file or app bundle as a Finder-pasteable file URL.
    @discardableResult
    func copySelectedFile() -> Bool {
        guard let result = selectedActionResult, [.file, .app].contains(result.source),
              result.actions.contains(.revealInFinder) else { return false }
        closeActionsMenu()
        if ClipboardAccess.copyFile(at: URL(fileURLWithPath: result.target.identifier)) {
            showToast(NSLocalizedString("已拷贝", comment: ""))
        } else {
            showToast(NSLocalizedString("无法拷贝文件", comment: ""))
        }
        return true
    }

    @discardableResult
    func copySelectedFileName() -> Bool {
        guard let result = selectedActionResult, [.file, .app].contains(result.source),
              result.actions.contains(.revealInFinder) else { return false }
        closeActionsMenu()
        if ClipboardAccess.copyFileName(at: URL(fileURLWithPath: result.target.identifier)) {
            showToast(NSLocalizedString("已复制文件名", comment: ""))
        }
        return true
    }

    @discardableResult
    func showSelectedFileInfo() -> Bool {
        guard let result = selectedActionResult, [.file, .app].contains(result.source),
              result.actions.contains(.revealInFinder) else { return false }
        closeActionsMenu()
        Task { @MainActor [weak self] in
            do {
                try await ToolService.showLauncherFileInfo(at: URL(fileURLWithPath: result.target.identifier))
                self?.onHide()
            } catch {
                self?.status = error.localizedDescription
            }
        }
        return true
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func systemActionRowStatus(for action: SystemAction) -> String {
        guard action.isToggle else {
            return NSLocalizedString("系统动作", tableName: "Launcher", comment: "Result type")
        }
        guard let state = systemActionStates[action.id] else {
            return NSLocalizedString("系统开关", tableName: "Launcher", comment: "Result type")
        }
        if !state.available {
            return NSLocalizedString("不可用", tableName: "Launcher", comment: "System action state")
        }
        if !state.known {
            return NSLocalizedString("系统开关", tableName: "Launcher", comment: "Result type")
        }
        if action.id == .bluetoothHeadphones, let device = state.detail, !device.isEmpty {
            let statusWord = state.enabled
                ? NSLocalizedString("已连接", tableName: "Launcher", comment: "System action state")
                : NSLocalizedString("未连接", tableName: "Launcher", comment: "System action state")
            return "\(device) · \(statusWord)"
        }
        return state.enabled
            ? NSLocalizedString("已开启", tableName: "Launcher", comment: "System action state")
            : NSLocalizedString("已关闭", tableName: "Launcher", comment: "System action state")
    }

    private func refreshSystemActionResultSubtitles() {
        for index in direct.indices {
            guard direct[index].target.kind == "system-action",
                  let action = SystemActionCatalog.action(rawValue: direct[index].target.identifier) else {
                continue
            }
            let updatedSubtitle = systemActionRowStatus(for: action)
            if direct[index].subtitle != updatedSubtitle {
                let item = direct[index]
                direct[index] = SearchResult(
                    source: item.source,
                    target: item.target,
                    title: item.title,
                    subtitle: updatedSubtitle,
                    actions: item.actions,
                    score: item.score
                )
            }
        }
    }

    /// ⌘F reveals the selected file/app in Finder.
    func revealSelectionInFinder() -> Bool {
        guard currencyConversion == nil, timeZoneConversion == nil, unitConversion == nil, results.indices.contains(selection),
              results[selection].actions.contains(.revealInFinder) else { return false }
        execute(results[selection], action: .revealInFinder)
        return true
    }

    /// Return executes the selection; ⌘Return explicitly submits to AI.
    func submit(_ kind: SubmitKind) {
        if isActionsMenuPresented { performHighlightedAction(); return }
        switch kind {
        case .submitToAI:
            let text = (isAIScope ? inputText : query).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            onAskAI(text)
        case .executeSelection:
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
        if Self.isQuicklinkKind(r.target.kind), action == .open {
            guard let item = quicklink(for: r) else { return }
            if r.target.kind != "quicklink-expanded", item.supportsQuery {
                enterQuicklink(item, text: "")
                return
            }
            openQuicklink(item, query: quicklinkScope?.id == item.id ? quicklinkText : "")
            return
        }
        if r.target.kind == "keyword-match", action == .open {
            guard let command = app.keywords.commands.first(where: {
                $0.keyword.caseInsensitiveCompare(query.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame &&
                    $0.url(for: "")?.absoluteString == r.target.identifier
            }) else { return }
            setFilter(.all, query: command.keyword + " ")
            return
        }
        if r.target.kind == "plugin-command" {
            guard let entry = pluginCommands.first(where: { $0.id == r.target.identifier }) else { return }
            enterPlugin(entry, text: "")
            if entry.command.mode == .action && entry.command.queryArgument == nil { runPlugin(entry) }
            return
        }
        if r.target.kind == "plugin-run", let entry = pluginScope {
            runPlugin(entry)
            return
        }
        if r.target.kind == "plugin-result" {
            guard let scope = pluginScope else { return }
            Task { [weak self] in
                guard let self, await self.app.tools.plugins.launcherCommands().contains(scope), self.pluginScope == scope else { return }
                switch action {
                case .copy(let text):
                    if ToolService.copyPluginText(text) { self.onHide() }
                    else { self.status = NSLocalizedString("复制失败", tableName: "Plugins", comment: "") }
                case .openURL(let url):
                    if ToolService.openLauncherURL(url) { self.onHide() }
                    else { self.status = NSLocalizedString("无法打开链接", tableName: "Plugins", comment: "") }
                default: break
                }
            }
            return
        }
        if r.target.kind == "snippet" {
            guard let snippet = app.snippets.first(where: { $0.id == r.target.identifier }) else { return }
            pasteSnippet(snippet)
            return
        }
        if r.target.kind == "system-action" {
            guard app.preferences.systemActionsEnabled,
                  let action = SystemActionCatalog.action(rawValue: r.target.identifier),
                  app.preferences.isSystemActionEnabled(action.id) else { return }
            let currentState = systemActionStates[action.id]
            let frontPID = behindLauncherExternalPID
            let localizedTitle = NSLocalizedString(action.titleKey, comment: "")
            Task { @MainActor [weak self] in
                if action.needsConfirmation {
                    let alert = AppDialog.make()
                    alert.messageText = NSLocalizedString(action.confirmTitleKey ?? action.titleKey, comment: "")
                    alert.informativeText = NSLocalizedString(action.confirmMessageKey ?? action.detailKey, comment: "")
                    let confirm = alert.addButton(withTitle: NSLocalizedString(action.confirmActionKey ?? "确定", comment: ""))
                    confirm.hasDestructiveAction = action.isDestructiveConfirmation
                    confirm.keyEquivalent = "\r"
                    alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
                    guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
                }
                if action.hidesLauncherBeforeExecution {
                    self?.onHide()
                    try? await Task.sleep(for: .milliseconds(80))
                }
                do {
                    let execution = try await ToolService.executeSystemAction(
                        action.id,
                        currentState: currentState,
                        frontApplicationPID: frontPID,
                        localizedTitle: localizedTitle
                    )
                    if !action.hidesLauncherBeforeExecution, let self {
                        self.systemActionStates[action.id] = execution.state
                        self.refreshSystemActionResultSubtitles()
                        self.publish()
                        self.showToast(execution.feedbackMessage)
                    }
                } catch {
                    if let sysError = error as? SystemActionError, sysError.code == .unavailable, let self {
                        self.systemActionStates[action.id] = SystemActionState(enabled: false, available: false, known: true)
                        self.refreshSystemActionResultSubtitles()
                        self.publish()
                    }
                    if action.hidesLauncherBeforeExecution {
                        let alert = AppDialog.make()
                        alert.messageText = localizedTitle
                        alert.informativeText = error.localizedDescription
                        alert.addButton(withTitle: NSLocalizedString("好", comment: ""))
                        _ = await AppDialog.present(alert)
                    } else {
                        self?.showToast(error.localizedDescription)
                    }
                }
            }
            return
        }
        if r.target.kind == "window-room" {
            guard app.preferences.windowManagementEnabled,
                  let roomID = UUID(uuidString: r.target.identifier),
                  let room = app.preferences.windowRoom(id: roomID) else { return }
            onHide()
            if let restore = app.onRestoreWindowRoom {
                restore(room)
            } else {
                let options = app.preferences.windowTilingOptions
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(50))
                    do {
                        let report = try await ToolService.restoreWindowRoom(room, options: options)
                        let message = WindowRoomHUD.summaryMessage(for: report)
                        WindowRoomHUD.shared.show(message, kind: report.hasWarnings ? .neutral : .success)
                    } catch WindowSearchError.accessibility {
                        let alert = AppDialog.make()
                        alert.messageText = NSLocalizedString("窗口操作需要辅助功能权限，请在系统设置中允许 Asky", comment: "")
                        alert.addButton(withTitle: NSLocalizedString("前往系统权限", comment: ""))
                        alert.addButton(withTitle: NSLocalizedString("好", comment: "")).keyEquivalent = "\u{1b}"
                        NSApp.activate()
                        if await AppDialog.present(alert) == .alertFirstButtonReturn {
                            app.openSettings(.permissions)
                        }
                    } catch {
                        WindowRoomHUD.shared.show(
                            String(format: NSLocalizedString("无法恢复场景「%@」", comment: ""), room.name),
                            kind: .error
                        )
                    }
                }
            }
            return
        }
        if r.target.kind == "window-room-capture" {
            guard app.preferences.windowManagementEnabled else { return }
            onHide()
            app.pendingWindowRoomCaptureNonce &+= 1
            app.openSettings(.extensionModule(.windows))
            return
        }
        if r.target.kind == "window-command" {
            guard app.preferences.windowManagementEnabled,
                  let command = WindowTilingCommandID(rawValue: r.target.identifier) else { return }
            if (command == .previousDisplay || command == .nextDisplay) && !ToolService.launcherHasMultipleDisplays {
                status = NSLocalizedString("当前仅有一块屏幕，无法切换", comment: "")
                return
            }
            let ownWindow = behindLauncherOwnWindow
            let externalPID = behindLauncherExternalPID
            let options = app.preferences.windowTilingOptions
            onHide()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                do {
                    try await ToolService.applyWindowTilingCommand(
                        command,
                        options: options,
                        ownWindow: ownWindow,
                        externalPID: externalPID
                    )
                } catch WindowSearchError.accessibility {
                    let alert = AppDialog.make()
                    alert.messageText = NSLocalizedString("窗口操作需要辅助功能权限，请在系统设置中允许 Asky", comment: "")
                    alert.addButton(withTitle: NSLocalizedString("好", comment: ""))
                    _ = await AppDialog.present(alert)
                } catch {
                    // Ignore when no movable/resizable window is available behind the launcher.
                }
            }
            return
        }
        if r.target.kind == "search-command" {
            guard AppModel.searchCommands.contains(where: { $0.0 == r.target.identifier }),
                  app.isSearchCommandEnabled(r.target.identifier) else { return }
            if r.target.identifier == "quickActions" {
                let externalPID = behindLauncherExternalPID
                onHide()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(60))
                    self?.onOpenQuickActions?(externalPID)
                }
                return
            }
            if r.target.identifier == "colorPicker" {
                onHide()
                Task { @MainActor in
                    // Let the launcher finish disappearing before sampling the screen.
                    try? await Task.sleep(for: .milliseconds(250))
                    ToolService.pickScreenColor { copied in
                        guard copied == false else { return }
                        Task { @MainActor in
                            let alert = AppDialog.make()
                            alert.messageText = NSLocalizedString("无法复制所选颜色，请重试。", comment: "")
                            alert.addButton(withTitle: NSLocalizedString("好", comment: ""))
                            _ = await AppDialog.present(alert)
                        }
                    }
                }
                return
            }
            if r.target.identifier == "windowPreviousDisplay" || r.target.identifier == "windowNextDisplay" {
                guard ToolService.launcherHasMultipleDisplays else {
                    status = NSLocalizedString("当前仅有一块屏幕，无法切换", comment: "")
                    return
                }
                let direction = r.target.identifier == "windowPreviousDisplay" ? -1 : 1
                let ownWindow = behindLauncherOwnWindow
                let externalPID = behindLauncherExternalPID
                onHide()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(50))
                    do {
                        if let ownWindow, ownWindow.isVisible {
                            try await ToolService.moveOwnWindowDisplay(direction, window: ownWindow)
                        } else if let pid = externalPID ?? ToolService.frontmostExternalApplicationPID() {
                            try await ToolService.moveApplicationWindowDisplay(direction, for: pid)
                        }
                    } catch WindowSearchError.accessibility {
                        let alert = AppDialog.make()
                        alert.messageText = NSLocalizedString("窗口操作需要辅助功能权限，请在系统设置中允许 Asky", comment: "")
                        alert.addButton(withTitle: NSLocalizedString("好", comment: ""))
                        _ = await AppDialog.present(alert)
                    } catch {
                        // Ignore when no movable window is available behind the launcher.
                    }
                }
                return
            }
            if let category = LauncherFilter(commandID: r.target.identifier) {
                setFilter(category, query: "")
                return
            }
            inputState.replaceRawQuery(app.commandKeyword(r.target.identifier) + " ", keywords: app.keywords,
                                       bookmarksEnabled: canSearchBookmarks)
            update()
            return
        }
        if r.target.kind == "tab-search" {
            guard tabCoordinator != nil else { return }
            inputState.enterTabs(r.target.identifier.caseInsensitiveCompare(app.commandKeyword("tabs")) == .orderedSame ? "" : r.target.identifier)
            update()
            return
        }
        if r.target.kind == Self.bookmarkSearchKind {
            guard chromeBookmarkAccessAllowed, bookmarkCoordinator != nil else { return }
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
        try? ActivityStore(app.store).append(kind: "launcher", sourceID: "launcher", text: r.title)
        switch action {
        case .open:
            if r.source == .clipboard {
                if let item = app.clipboardStore.item(id: r.target.identifier) {
                    _ = ClipboardAccess.copy(item)
                }
                onHide()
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
                Task {
                    do {
                        try await ToolService.activateLauncherWindow(r.target.identifier, in: snapshot)
                        onHide()
                    } catch WindowSearchError.accessibility {
                        windowSnapshot = nil
                        status = NSLocalizedString("窗口操作需要辅助功能权限，请在系统设置中允许 Asky", comment: "")
                    } catch {
                        windowSnapshot = nil
                        status = NSLocalizedString("窗口已关闭或无法切换，请重新搜索", comment: "")
                    }
                }
            } else { switchChromeTab(r) }
        case .copy(let s):
            if r.source == .calculator, r.target.kind != "calculator-history", let calculation {
                ToolService.saveCalculatorHistory(expression: calculation.expression, result: calculation.result, in: app.store)
            }
            _ = ToolService.copyCalculatorResult(s)
            onHide()
        case .openURL(let url):
            if urlOpener(url) { onHide() }
            else { status = NSLocalizedString("无法打开链接，请检查网址或默认浏览器。", comment: "") }
        case .runTerminal(let command):
            runTerminal(command)
        case .runShortcut(let name):
            runShortcut(name)
        case .askAI(let prompt):
            onAskAI(prompt)
        }
    }

    private func openApplication(_ result: SearchResult) {
        guard !pendingApplicationLaunch else { return }
        pendingApplicationLaunch = true
        searchTask?.cancel()
        coordinator.cancel()
        onWillHide()
        let url = URL(filePath: result.target.identifier)
        let apps = self.apps
        let store = app.store
        // Let the field-editor / SwiftUI action finish before tearing down its
        // view tree. The launch must survive reset(), and never write into a
        // later search session if Launch Services reports a delayed failure.
        Task { [onHide, applicationOpener] in
            onHide()
            Task.detached(priority: .userInitiated) {
                apps.recordLaunch(path: url.path)
                try? ActivityStore(store).append(kind: "launcher", sourceID: "launcher", text: result.title)
            }
            await Task.yield()
            do {
                try await applicationOpener(url)
            } catch {
                let alert = AppDialog.make()
                alert.messageText = String(format: NSLocalizedString("无法打开应用“%@”", comment: ""), result.title)
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: NSLocalizedString("好", comment: ""))
                NSApp.activate()
                _ = await AppDialog.present(alert)
            }
        }
    }

    private func confirmQuit() {
        guard !isConfirmingQuit else { return }
        isConfirmingQuit = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isConfirmingQuit = false }
            let alert = QuitAskyCommand.makeAlert()
            NSApp.activate()
            let response = await AppDialog.present(alert)
            alert.window.orderOut(nil)
            if response == .alertFirstButtonReturn { self.onQuit() }
        }
    }

    private func switchChromeTab(_ r: SearchResult) {
        let parts = r.target.identifier.split(separator: ":").map(String.init)
        guard parts.count == 2 else { return }
        let expected = r.subtitle
        Task {
            do {
                _ = try await LauncherChromeBridge().activate(windowID: parts[0], tabID: parts[1], expectedURL: expected)
                onHide()
            } catch {
                status = NSLocalizedString("标签已变化或已关闭，请重新搜索。", comment: "")
                chrome.invalidate()
            }
        }
    }

    private func runShortcut(_ name: String) {
        status = String(format: NSLocalizedString("正在运行快捷指令：%@…", comment: ""), name)
        Task {
            for await state in ToolService.runLauncherShortcut(name: name) {
                switch state {
                case .started:
                    status = String(format: NSLocalizedString("正在运行快捷指令：%@…", comment: ""), name)
                case .completed(let output):
                    status = output.isEmpty
                        ? String(format: NSLocalizedString("快捷指令 %@ 已完成", comment: ""), name)
                        : String(format: NSLocalizedString("快捷指令 %@：%@", comment: ""), name, output)
                case .failed(let message):
                    status = String(format: NSLocalizedString("快捷指令 %@ 失败：%@", comment: ""), name, message)
                }
            }
        }
    }

    // MARK: Terminal (explicit `>` only)

    private func runTerminal(_ command: String) {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        terminalTask?.cancel()
        let cwd = URL(filePath: app.settings.terminalWorkingDirectory)
        let application = terminalApplication
        terminalTask = Task {
            do {
                try await ToolService.openLauncherTerminal(command: command, workingDirectory: cwd, application: application)
                onHide()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func stopTerminal() { app.terminal.stop() }
}

extension LauncherModel {
    /// Intercept before the field editor, including while a child surface is open.
    func handleActionKey(_ event: NSEvent) -> Bool {
        if isActionsMenuPresented {
            if event.type == .leftMouseDown, !actionsMenuFrame.contains(event.locationInWindow) {
                closeActionsMenu()
            }
        }
        guard event.type == .keyDown,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        func matches(_ action: LocalShortcutAction) -> Bool { actionPreferences.shortcut(action).matches(event) }
        if matches(.launcherEscape) {
            guard isActionsMenuPresented else { return false }
            closeActionsMenu(); return true
        }
        if matches(.launcherMore) {
            if !event.isARepeat { toggleActionsMenu() }
            return true
        }
        if let result = selectedActionResult, result.target.kind == "application-window" {
            if ToolService.launcherHasMultipleDisplays,
               matches(.windowPreviousDisplay) || matches(.windowNextDisplay) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil,
                        kind: .moveWindowDisplay(matches(.windowPreviousDisplay) ? -1 : 1)))
                }
                return true
            }
            if Self.minimizeWindowShortcut.matches(event) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .minimizeWindow))
                }
                return true
            }
            if Self.hideWindowAppShortcut.matches(event) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .hideWindowApplication))
                }
                return true
            }
            if Self.quitWindowAppShortcut.matches(event) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .quitWindowApplication))
                }
                return true
            }
        }
        if matches(.copyFile),
           ((NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().length ?? 0) == 0,
           copySelectedFile() { return true }
        if matches(.copyName), copySelectedFileName() { return true }
        if matches(.fileInfo), showSelectedFileInfo() { return true }
        if matches(.reveal), revealSelectionInFinder() { return true }
        if matches(.copyPath), copySelectedPath() { return true }
        if matches(.launcherUp) { move(-1); return true }
        if matches(.launcherDown) { move(1); return true }
        // Answer shortcuts take precedence over Ask AI on calculation-style results.
        if !isActionsMenuPresented, let answer = selectedCalculationAnswer {
            if Self.fillAnswerShortcut.matches(event) {
                if !event.isARepeat { performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .fillAnswer(answer.answer))) }
                return true
            }
            if Self.copyCalculationShortcut.matches(event) {
                if !event.isARepeat { performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .copyCalculation(answer.expression))) }
                return true
            }
        }
        // ⌘Return copies expanded snippet text instead of submitting to AI.
        if !isActionsMenuPresented, let snippet = selectedSnippet, Self.copySnippetShortcut.matches(event) {
            if !event.isARepeat {
                performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .copySnippet(snippet.id)))
            }
            return true
        }
        if matches(.execute) {
            if !event.isARepeat {
                if isActionsMenuPresented { performHighlightedAction() }
                else { submit(.executeSelection) }
            }
            return true
        }
        if matches(.askAI) { if !event.isARepeat { submit(.submitToAI) }; return true }
        if matches(.enterFolder), enterSelectedFolder() { return true }
        if matches(.back), inputText.isEmpty, backspaceOnEmptyInput() { return true }
        guard isActionsMenuPresented else { return false }
        // Typing resumes search; editing is still handled by the native field editor.
        if event.characters?.isEmpty == false { closeActionsMenu() }
        return false
    }

    /// True while a debounced or provider search for a newer query has not published yet,
    /// so the rows still on screen describe an older query.
    var hasStaleResults: Bool { publishedRevision != inputRevision }

    var selectedActionResult: SearchResult? {
        guard !hasStaleResults, terminal == nil, results.indices.contains(selection) else { return nil }
        return results[selection]
    }

    var primaryLauncherAction: LauncherAction? {
        guard let result = selectedActionResult, let action = result.primaryAction else { return nil }
        if QuitAskyCommand.isResult(result) {
            return LauncherAction(title: "退出 Asky", icon: "xmark", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if ["plugin-command", "plugin-run"].contains(result.target.kind) {
            return LauncherAction(title: result.title, icon: "tool", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "application-window" {
            return LauncherAction(title: "切换窗口", icon: "web", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "snippet" {
            return LauncherAction(
                title: snippetPasteTarget.canPaste ? "粘贴片段" : "复制片段",
                icon: "doc.on.clipboard",
                shortcut: actionPreferences.shortcut(.execute).label,
                kind: .result(action)
            )
        }
        if result.target.kind == "window-command" {
            return LauncherAction(title: result.title, icon: "layout_4_line", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if Self.isQuicklinkKind(result.target.kind), let item = quicklink(for: result) {
            if result.target.kind != "quicklink-expanded", item.supportsQuery {
                return LauncherAction(title: item.name, icon: "magnifyingglass", shortcut: actionPreferences.shortcut(.execute).label, kind: .openQuicklink(item.id))
            }
            return LauncherAction(title: "打开", icon: "arrow.up.right", shortcut: actionPreferences.shortcut(.execute).label, kind: .openQuicklink(item.id))
        }
        if result.target.kind == "window-room" {
            return LauncherAction(title: NSLocalizedString("恢复场景", comment: ""), icon: "layout_4_line", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "window-room-capture" {
            return LauncherAction(title: NSLocalizedString("新建场景", comment: ""), icon: "layout_4_line", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "system-action",
           let sysAction = SystemActionCatalog.action(rawValue: result.target.identifier) {
            let label: String
            if sysAction.isToggle {
                if let state = systemActionStates[sysAction.id], state.known && state.available {
                    label = state.enabled ? "关闭" : "开启"
                } else {
                    label = "切换"
                }
            } else {
                label = "执行"
            }
            return LauncherAction(title: label, icon: "sparkles", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if ["search-command", "keyword-match"].contains(result.target.kind) {
            return LauncherAction(title: result.title, icon: "magnifyingglass", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "tab-search" {
            return LauncherAction(title: "搜索开启的标签页", icon: "globe", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == Self.bookmarkSearchKind {
            return LauncherAction(title: "搜索书签", icon: "bookmark", shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        return LauncherAction(action: action, source: result.source, shortcut: actionPreferences.shortcut(.execute).label)
    }

    var finderLauncherAction: LauncherAction? {
        guard let result = selectedActionResult, [.file, .app].contains(result.source),
              result.primaryAction != .revealInFinder,
              result.actions.contains(.revealInFinder) else { return nil }
        return LauncherAction(action: .revealInFinder, source: result.source,
                              shortcut: actionPreferences.revealInFinderHotKey.label)
    }

    private var selectedPreviewFile: PreviewFile? {
        guard let result = selectedActionResult, result.source == .file else { return nil }
        guard !canEnterSelectedFolder, let file = PreviewFile(url: URL(filePath: result.target.identifier)), file.isRegularFile else { return nil }
        return file
    }

    var previewLauncherAction: LauncherAction? {
        guard selectedPreviewFile != nil else { return nil }
        return LauncherAction(title: "快速预览", icon: "eye",
                              shortcut: actionPreferences.shortcut(.launcherPreview).label, kind: .previewFile)
    }

    /// Calculator, unit, currency and timezone results share the same answer actions.
    struct CalculationAnswer: Equatable {
        /// Re-enterable answer for ⌘↵, e.g. `0.04 CNY`.
        let answer: String
        /// Whole calculation for ⇧⌘↵, e.g. `1 JPY = 0.04 CNY`.
        let expression: String
    }

    static let fillAnswerShortcut = LauncherActionShortcut(code: 36, modifiers: 256, label: "⌘ ↵")
    static let copySnippetShortcut = LauncherActionShortcut(code: 36, modifiers: 256, label: "⌘ ↵")
    static let copyCalculationShortcut = LauncherActionShortcut(code: 36, modifiers: 768, label: "⇧⌘ ↵")
    static let minimizeWindowShortcut = LauncherActionShortcut(code: 46, modifiers: 4608, label: "⌃⇧ M")
    static let hideWindowAppShortcut = LauncherActionShortcut(code: 4, modifiers: 4608, label: "⌃⇧ H")
    static let quitWindowAppShortcut = LauncherActionShortcut(code: 12, modifiers: 4608, label: "⌃⇧ Q")

    private func windowSearchResults(from entries: [LauncherWindowSnapshot.Entry], query: String) -> [SearchResult] {
        LauncherWindowSnapshot.results(
            from: entries,
            query: query,
            minimizedLabel: NSLocalizedString("已最小化", tableName: "Launcher", comment: "Minimized window badge")
        )
    }

    var selectedCalculationAnswer: CalculationAnswer? {
        guard let result = selectedActionResult else { return nil }
        switch result.source {
        case .calculator:
            guard result.target.kind == "calc", let calculation else { return nil }
            return CalculationAnswer(answer: calculation.result,
                                     expression: "\(calculation.expression) = \(calculation.result)")
        case .conversion:
            guard let conversion = unitConversion else { return nil }
            let grouping = useNumberGroupingSeparator
            return CalculationAnswer(answer: "\(conversion.formattedValue(groupingSeparator: grouping)) \(conversion.toSymbol)",
                                     expression: conversion.display(groupingSeparator: grouping))
        case .currency:
            let grouping = useNumberGroupingSeparator
            for entry in currencyConversions {
                guard case .converted(let value, _, _, _, let query) = entry, query.to == result.target.identifier else { continue }
                let amount = Self.currencyAmountText(value, groupingSeparator: grouping)
                return CalculationAnswer(answer: "\(amount) \(query.to)",
                                         expression: "\(Calculator.format(query.amount, groupingSeparator: grouping)) \(query.from) = \(amount) \(query.to)")
            }
            return nil
        case .timeZone:
            guard let conversion = timeZoneConversions.first(where: { $0.target.identifier == result.target.identifier }) else { return nil }
            let source = conversion.source, target = conversion.target
            let badge = target.badgeText.map { " \($0)" } ?? ""
            return CalculationAnswer(answer: "\(target.name) \(target.formattedTime)",
                                     expression: "\(source.name) \(source.formattedTime) = \(target.name) \(target.formattedTime)\(badge)")
        default:
            return nil
        }
    }

    static func currencyAmountText(_ value: Double, groupingSeparator: Bool = false) -> String {
        Calculator.format(value, fractionDigits: 2, groupingSeparator: groupingSeparator)
    }

    var selectedSnippet: Snippet? {
        guard let result = selectedActionResult, result.target.kind == "snippet" else { return nil }
        return app.snippets.first { $0.id == result.target.identifier }
    }

    var selectedSnippetPreview: String? {
        guard let snippet = selectedSnippet else { return nil }
        return SnippetPasteAction.render(snippet, allSnippets: app.snippets).text
    }

    private static func snippetSearchResult(_ match: SnippetSearch.RankedMatch) -> SearchResult {
        SearchResult(
            source: .keyword,
            target: TargetRef(kind: "snippet", identifier: match.snippet.id),
            title: match.snippet.name,
            subtitle: match.snippet.previewLine,
            actions: [.open],
            score: match.score
        )
    }

    private func pasteSnippet(_ snippet: Snippet) {
        let allSnippets = app.snippets
        let target = snippetPasteTarget
        let prepared = target.prepare()
        if prepared == .posted {
            onWillHide()
            onHide()
            Task { @MainActor in
                let outcome = await SnippetPasteAction.paste(snippet, allSnippets: allSnippets, into: target)
                if outcome != .posted {
                    _ = SnippetPasteAction.copyOnly(snippet, allSnippets: allSnippets)
                }
            }
        } else {
            _ = SnippetPasteAction.copyOnly(snippet, allSnippets: allSnippets)
            if prepared == .accessibilityRequired {
                showToast(NSLocalizedString("需要辅助功能权限，已复制片段", tableName: "Launcher", comment: ""))
            } else {
                showToast(NSLocalizedString("已复制片段", tableName: "Launcher", comment: ""))
            }
        }
    }

    var secondaryActions: [LauncherAction] {
        guard let result = selectedActionResult, result.primaryAction != nil else { return [] }
        if result.target.kind == "snippet" {
            return [
                LauncherAction(
                    title: "仅复制展开文本",
                    icon: "doc.on.clipboard",
                    shortcut: Self.copySnippetShortcut.label,
                    kind: .copySnippet(result.target.identifier)
                ),
                LauncherAction(
                    title: "编辑文本片段",
                    icon: "pencil",
                    shortcut: nil,
                    kind: .editSnippet(result.target.identifier)
                )
            ]
        }
        if let answer = selectedCalculationAnswer {
            return [LauncherAction(title: "将答案放入搜索栏", icon: "text.cursor",
                                   shortcut: Self.fillAnswerShortcut.label, kind: .fillAnswer(answer.answer)),
                    LauncherAction(title: "拷贝计算", icon: "doc.on.clipboard",
                                   shortcut: Self.copyCalculationShortcut.label, kind: .copyCalculation(answer.expression))]
        }
        if result.target.kind == "application-window" {
            var actions: [LauncherAction] = []
            if app.preferences.windowManagementEnabled {
                for id in WindowTilingCatalog.quickWindowSearchCommands {
                    let cmd = WindowTilingCatalog.command(id)
                    actions.append(LauncherAction(
                        title: cmd.titleKey,
                        icon: cmd.sfSymbol,
                        shortcut: app.preferences.windowHotKey(for: id)?.label,
                        kind: .tileWindow(id)
                    ))
                }
            }
            if windowActionCanMoveDisplay {
                actions.append(LauncherAction(title: "切换到上一块屏幕", icon: "arrow.left.to.line",
                    shortcut: actionPreferences.shortcut(.windowPreviousDisplay).label, kind: .moveWindowDisplay(-1)))
                actions.append(LauncherAction(title: "切换到下一块屏幕", icon: "arrow.right.to.line",
                    shortcut: actionPreferences.shortcut(.windowNextDisplay).label, kind: .moveWindowDisplay(1)))
            }
            let isMinimized = windowSnapshot?.isMinimized(result.target.identifier) == true
            if !isMinimized && windowActionFullScreen != true {
                actions.append(LauncherAction(title: "最小化窗口", icon: "minus.rectangle",
                    shortcut: Self.minimizeWindowShortcut.label, kind: .minimizeWindow))
            }
            actions.append(LauncherAction(title: "隐藏 App", icon: "eye.slash",
                shortcut: Self.hideWindowAppShortcut.label, kind: .hideWindowApplication))
            actions.append(LauncherAction(title: "关闭窗口", icon: "xmark", shortcut: nil, kind: .closeWindow))
            actions.append(LauncherAction(title: "退出 App", icon: "power",
                shortcut: Self.quitWindowAppShortcut.label, kind: .quitWindowApplication))
            return actions
        }
        if Self.isQuicklinkKind(result.target.kind), let item = quicklink(for: result) {
            var actions = [
                LauncherAction(
                    title: "打开",
                    icon: "arrow.up.right",
                    shortcut: actionPreferences.shortcut(.execute).label,
                    kind: .openQuicklink(item.id)
                ),
                LauncherAction(
                    title: item.targetKind == .localPath ? "复制展开后的路径" : "复制展开后的链接",
                    icon: "doc.on.clipboard",
                    shortcut: nil,
                    kind: .copyQuicklinkTarget(item.id)
                ),
            ]
            if item.targetKind == .localPath, (!item.supportsQuery || result.target.kind == "quicklink-expanded") {
                actions.append(LauncherAction(
                    title: "在访达中显示",
                    icon: "folder",
                    shortcut: actionPreferences.revealInFinderHotKey.label,
                    kind: .revealQuicklinkInFinder(item.id)
                ))
            }
            actions.append(LauncherAction(
                title: "编辑快速链接",
                icon: "pencil",
                shortcut: nil,
                kind: .editQuicklink(item.id)
            ))
            return actions
        }
        if result.target.kind == "calculator-history" {
            return [LauncherAction(title: "基于此继续计算", icon: "equal.square", shortcut: nil, kind: .continueCalculation),
                    LauncherAction(title: "删除记录", icon: "trash", shortcut: nil, kind: .deleteCalculation)]
        }
        var actions = result.actions.dropFirst().filter {
            finderLauncherAction == nil || $0 != .revealInFinder
        }.map {
            LauncherAction(action: $0, source: result.source,
                           shortcut: $0 == .revealInFinder ? actionPreferences.revealInFinderHotKey.label : nil)
        }
        if canEnterSelectedFolder {
            actions.append(LauncherAction(title: "搜索文件夹", icon: "folder",
                                          shortcut: actionPreferences.shortcut(.enterFolder).label, kind: .enterFolder))
        } else if let preview = previewLauncherAction {
            actions.insert(preview, at: 0)
        }
        if result.actions.contains(.revealInFinder) {
            if [.file, .app].contains(result.source) {
                actions.append(LauncherAction(title: "拷贝", icon: "doc.on.clipboard",
                                              shortcut: actionPreferences.shortcut(.copyFile).label, kind: .copyFile))
            }
            actions.append(LauncherAction(title: "复制路径", icon: "doc.on.clipboard",
                                          shortcut: actionPreferences.copyPathHotKey.label, kind: .copyPath))
        }
        if [.file, .app].contains(result.source), result.actions.contains(.revealInFinder) {
            actions.append(LauncherAction(title: "复制文件名", icon: "doc.on.clipboard",
                                          shortcut: actionPreferences.shortcut(.copyName).label, kind: .copyFileName))
            actions.append(LauncherAction(title: "展示文件信息", icon: "info.circle",
                                          shortcut: actionPreferences.shortcut(.fileInfo).label, kind: .showFileInfo))
        }
        let link = result.source == .chromeTab ? result.subtitle : result.target.identifier
        if [.link, .bookmark, .chromeTab].contains(result.source), LauncherWebURL.parse(link) != nil {
            actions.append(LauncherAction(title: "复制链接", icon: "link", shortcut: nil, kind: .result(.copy(link))))
        }
        if let id = builtInCommandIDs[result.id] {
            actions.append(LauncherAction(title: "编辑快捷指令", icon: "pencil", shortcut: nil, kind: .editCommand(id)))
            actions.append(LauncherAction(title: "停用", icon: "xmark", shortcut: nil, kind: .disableCommand(id)))
        }
        return actions
    }

    @discardableResult
    func toggleActionsMenu() -> Bool {
        if isActionsMenuPresented { closeActionsMenu(); return true }
        windowActionCanMoveDisplay = ToolService.launcherHasMultipleDisplays
        if let result = selectedActionResult,
           result.target.kind == "application-window", let snapshot = windowSnapshot {
            windowActionFullScreen = try? ToolService.launcherWindowFullScreenState(result.target.identifier, in: snapshot)
        } else {
            windowActionFullScreen = nil
        }
        guard !secondaryActions.isEmpty else { return false }
        actionSelection = 0
        actionMenuTarget = selectedActionResult
        isActionsMenuPresented = true
        return true
    }

    func closeActionsMenu() {
        isActionsMenuPresented = false
        actionMenuTarget = nil
        actionSelection = 0
    }

    func performHighlightedAction() {
        guard isActionsMenuPresented, selectedActionResult == actionMenuTarget,
              secondaryActions.indices.contains(actionSelection) else { closeActionsMenu(); return }
        performLauncherAction(secondaryActions[actionSelection])
    }

    func performLauncherAction(_ action: LauncherAction) {
        let result = selectedActionResult
        closeActionsMenu()
        switch action.kind {
        case .tileWindow, .closeWindow, .moveWindowDisplay, .minimizeWindow, .hideWindowApplication, .quitWindowApplication:
            guard let result, result.target.kind == "application-window", let snapshot = windowSnapshot else { return }
            let tilingOptions = app.preferences.windowTilingOptions
            Task { @MainActor in
                do {
                    switch action.kind {
                    case .tileWindow(let command):
                        try await ToolService.applyWindowTilingCommand(
                            command,
                            options: tilingOptions,
                            forWindowID: result.target.identifier,
                            in: snapshot
                        )
                        windowSnapshot = nil
                        onHide()
                    case .closeWindow:
                        let closedID = result.target.identifier
                        try ToolService.closeLauncherWindow(closedID, in: snapshot)
                        let updated = snapshot.removing(id: closedID)
                        windowSnapshot = updated
                        if filter == .windows {
                            direct = windowSearchResults(from: updated.entries, query: inputText)
                            status = direct.isEmpty ? NSLocalizedString("没有匹配的窗口", comment: "") : nil
                            publish()
                        }
                        Task { @MainActor [weak self] in
                            let disappeared = await ToolService.waitForLauncherWindowClosed(closedID, in: snapshot)
                            guard let self, self.filter == .windows else { return }
                            if !disappeared {
                                self.scheduleSilentWindowSnapshotRefresh(delay: .zero)
                            }
                        }
                    case .moveWindowDisplay(let direction):
                        try await ToolService.moveLauncherWindowDisplay(direction, for: result.target.identifier, in: snapshot)
                        windowSnapshot = nil
                        onHide()
                    case .minimizeWindow:
                        let updated = try ToolService.minimizeLauncherWindow(result.target.identifier, in: snapshot)
                        windowSnapshot = updated
                        if filter == .windows {
                            direct = windowSearchResults(from: updated.entries, query: inputText)
                            status = direct.isEmpty ? NSLocalizedString("没有匹配的窗口", comment: "") : nil
                            publish()
                        }
                    case .hideWindowApplication:
                        try ToolService.hideLauncherWindowApplication(result.target.identifier, in: snapshot)
                        windowSnapshot = nil
                        onHide()
                    case .quitWindowApplication:
                        try ToolService.quitLauncherWindowApplication(result.target.identifier, in: snapshot)
                    default:
                        break
                    }
                } catch WindowSearchError.targetDisplayFullScreen {
                    status = NSLocalizedString("目标屏幕当前处于全屏状态，无法移入", comment: "")
                } catch WindowSearchError.fullScreenDisplayMove {
                    status = NSLocalizedString("请先退出全屏，再切换屏幕", comment: "")
                } catch WindowSearchError.accessibility {
                    windowSnapshot = nil
                    status = NSLocalizedString("窗口操作需要辅助功能权限，请在系统设置中允许 Asky", comment: "")
                } catch {
                    windowSnapshot = nil
                    status = NSLocalizedString("窗口已关闭或无法操作，请重新搜索", comment: "")
                }
            }
        case .editCommand(let id):
            guard let result, builtInCommandIDs[result.id] == id else { return }
            onHide()
            app.editCommand(id)
        case .disableCommand(let id):
            guard let result, builtInCommandIDs[result.id] == id else { return }
            app.preferences.disabledBuiltInCommands.insert(id)
            inputState.replaceRawQuery(inputState.rawQuery, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            update()
        case .copySnippet(let id):
            guard let snippet = app.snippets.first(where: { $0.id == id }) else { return }
            _ = SnippetPasteAction.copyOnly(snippet, allSnippets: app.snippets)
            onHide()
        case .editSnippet(let id):
            onHide()
            app.openSettings(.extensionModule(.snippets, highlightID: "snippet-\(id)"))
        case .openQuicklink(let id):
            guard let item = quicklink(id: id) else { return }
            if item.supportsQuery, quicklinkScope?.id != id {
                enterQuicklink(item, text: "")
            } else {
                openQuicklink(item, query: quicklinkScope?.id == id ? quicklinkText : "")
            }
        case .copyQuicklinkTarget(let id):
            guard let item = quicklink(id: id) else { return }
            let query = quicklinkScope?.id == id ? quicklinkText : ""
            switch item.resolve(with: QuicklinkContext(query: query, clipboard: clipboardTextProvider())) {
            case .success(let resolution):
                if ToolService.copyPluginText(resolution.displayTarget) {
                    showToast(resolution.kind == .localPath
                        ? NSLocalizedString("已拷贝路径", comment: "")
                        : NSLocalizedString("已复制链接", comment: ""))
                }
            case .failure(let error):
                status = CommandCoordinator.quicklinkErrorMessage(error)
            }
        case .revealQuicklinkInFinder(let id):
            guard let item = quicklink(id: id) else { return }
            let query = quicklinkScope?.id == id ? quicklinkText : ""
            switch item.resolve(with: QuicklinkContext(query: query, clipboard: clipboardTextProvider())) {
            case .success(let resolution) where resolution.kind == .localPath:
                ToolService.revealInFinder(resolution.url)
                onHide()
            case .success:
                break
            case .failure(let error):
                status = CommandCoordinator.quicklinkErrorMessage(error)
            }
        case .editQuicklink(let id):
            guard quicklink(id: id) != nil else { return }
            onHide()
            app.editQuicklink(id)
        case .continueCalculation:
            guard let result, result.target.kind == "calculator-history",
                  let record = ToolService.calculatorHistory(in: app.store).first(where: { $0.id == result.target.identifier }) else { return }
            setFilter(.all, query: record.expression)
        case .deleteCalculation:
            guard let result, result.target.kind == "calculator-history" else { return }
            let previousSelection = selection
            ToolService.deleteCalculatorHistory(id: result.target.identifier, in: app.store)
            update()
            selection = min(previousSelection, max(0, results.count - 1))
        case .enterFolder: _ = enterSelectedFolder()
        case .previewFile:
            if let file = selectedPreviewFile { onPreviewFile(file) }
        case .copyFile: _ = copySelectedFile()
        case .copyPath: _ = copySelectedPath()
        case .copyFileName: _ = copySelectedFileName()
        case .showFileInfo: _ = showSelectedFileInfo()
        case .fillAnswer(let answer):
            setFilter(.all, query: answer)
        case .copyCalculation(let expression):
            if result?.source == .calculator, result?.target.kind == "calc", let calculation {
                ToolService.saveCalculatorHistory(expression: calculation.expression, result: calculation.result, in: app.store)
            }
            _ = ToolService.copyCalculatorResult(expression)
            onHide()
        case .result(let value):
            if let result { execute(result, action: value) }
        }
    }
}
