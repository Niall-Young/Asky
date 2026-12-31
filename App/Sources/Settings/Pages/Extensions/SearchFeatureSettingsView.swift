import DirectActions
import ScreenshotCore
import SwiftUI
import ToolService

enum BuiltInSearchFeature: CaseIterable, Sendable {
    case colorPicker, screenshot, browserSearch

    var module: SettingsExtensionID {
        switch self {
        case .colorPicker: .colorPicker
        case .screenshot: .screenshot
        case .browserSearch: .chrome
        }
    }
    var enabledKey: WritableKeyPath<SettingsPreferences, Bool> {
        switch self {
        case .colorPicker: \.colorPickerEnabled
        case .screenshot: \.screenshotEnabled
        case .browserSearch: \.browserSearchEnabled
        }
    }
    var commandIDs: [String] {
        switch self {
        case .colorPicker: ["colorPicker", "colorHistory"]
        case .screenshot: ScreenshotCommand.allCommandIDs
        case .browserSearch: ["bookmark", "tabs", "browserHistory"]
        }
    }

    // The standalone link command shares this table, but does not require
    // browser search, a browser data source or a browser permission.
    var settingsCommandIDs: [String] {
        self == .browserSearch ? commandIDs + ["link"] : commandIDs
    }

    private static let owners = Dictionary(uniqueKeysWithValues: allCases.flatMap { feature in
        feature.commandIDs.map { ($0, feature) }
    })

    static func owner(of id: String) -> Self? { owners[id] }
}

struct SearchFeatureDescriptor: SettingsExtensionDescriptor {
    let id: SettingsExtensionID
    let titleKey: String
    let subtitleKey: String
    var iconAsset: String { id.sidebarTab.iconAsset }

    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView? {
        guard id == .chrome, route == .builtInWebSearch else { return nil }
        return AnyView(BuiltInWebSearchSubpage(app: app, onBack: onBack))
    }

    func subpageTitle(for route: SettingsExtensionRoute) -> String? {
        guard id == .chrome, route == .builtInWebSearch else { return nil }
        return L10n.text("内置网页搜索", table: .plugins)
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        if id == .chrome {
            return [
                SettingsSearchItem(id: "browser-enabled", title: L10n.text("启用浏览器搜索", table: .plugins),
                    breadcrumb: title, iconAsset: iconAsset, keywords: SearchBrowser.keywords,
                    destination: .tab(.chrome, highlightID: "browser-enabled")),
                SettingsSearchItem(id: "browser-open", title: L10n.text("搜索打开方式", table: .plugins),
                    breadcrumb: title, iconAsset: iconAsset,
                    keywords: [L10n.text("系统默认浏览器", table: .plugins), "默认浏览器", "default browser", "open with"],
                    destination: .tab(.chrome, highlightID: "browser-open")),
                SettingsSearchItem(id: "page-builtIn", title: L10n.text("内置网页搜索", table: .plugins),
                    breadcrumb: title, iconAsset: iconAsset,
                    keywords: [CommandsAndAliasesTab.builtIn.title, "内置指令", "builtIn", "web search"],
                    destination: .extensionPath([.module(.chrome), .builtInWebSearch]))
            ]
        }
        guard id == .colorPicker else { return [] }
        return [SettingsSearchItem(id: "color-format", title: L10n.text("默认色值格式"),
                                   breadcrumb: title, iconAsset: iconAsset,
                                   keywords: ScreenColorFormat.allCases.map(\.rawValue),
                                   destination: .extensionModule(id, highlightID: "color-format"))]
    }
}

struct SearchFeatureSettingsView: View {
    @Bindable var app: AppModel
    let feature: BuiltInSearchFeature
    @State private var expandedBrowser: SearchBrowser?

    var body: some View {
        let ids = feature.settingsCommandIDs
        LauncherCatalogPage(app: app, tab: feature.module.sidebarTab, commands: ids) {
            if feature == .browserSearch {
                browserSettings
            } else if feature == .colorPicker {
                DSFormCardBlock {
                    FeatureSwitchRow(title: L10n.text("启用"), isOn: $app.preferences.colorPickerEnabled)
                    DSCell(title: L10n.text("默认色值格式")) {
                        DSSelect(selection: $app.preferences.screenColorFormat,
                                 options: ScreenColorFormat.allCases.map { ($0, $0.rawValue) })
                            .fixedSize()
                    }
                    .settingsHighlightTarget("color-format", router: app.settingsRouter)
                    .disabled(!app.preferences.colorPickerEnabled)
                    DSCell(title: L10n.text("取色历史")) {
                        DSButton(title: L10n.text("清空")) {
                            Task { await confirmClearHistory() }
                        }
                        .disabled(app.colorHistory.entries.isEmpty)
                    }
                }
            }
            LauncherCatalogCommands(app: app, ids: ids)
        }
    }

    @ViewBuilder private var browserSettings: some View {
        DSFormCardBlock {
            FeatureSwitchRow(title: L10n.text("启用浏览器搜索", table: .plugins),
                             isOn: $app.preferences.browserSearchEnabled)
                .settingsHighlightTarget("browser-enabled", router: app.settingsRouter)
            DSCell(title: L10n.text("搜索打开方式", table: .plugins)) {
                BrowserOpenChoice(app: app)
            }
            .settingsHighlightTarget("browser-open", router: app.settingsRouter)
            let entry = webSearchEntry
            DSNavigationCell(title: L10n.text("内置网页搜索", table: .plugins),
                             detail: entry.value, action: entry.action)
                .accessibilityIdentifier("built-in-web-search-entry")
        }
        DSFormCardBlock(heading: L10n.text("系统权限")) {
            FeaturePermissionCell(permission: .automation, toast: app.settingsToast)
        }
        DSFormCardBlock(heading: L10n.text("浏览器", table: .plugins)) {
            if app.preferences.browserSearchEnabled && !app.chromeEnabled {
                DSNavigationCell(
                    title: L10n.format("「%@」已关闭", table: .plugins, L10n.text("Chrome 标签与书签")),
                    detail: L10n.text("打开数据来源", table: .plugins)
                ) {
                    app.settingsRouter.navigate(to: .dataAndMCP(.sources))
                }
            }
            ForEach(SearchBrowser.allCases, id: \.self) { browser in
                BrowserSearchRow(app: app, browser: browser, expandedBrowser: $expandedBrowser)
                    .disabled(!app.chromeEnabled)
            }
        }
    }

    var webSearchEntry: (value: String, action: () -> Void) {
        (L10n.format("已启用 %d 项", app.keywords.commands.count),
         { app.settingsRouter.extensionPath.append(.builtInWebSearch) })
    }

    private func confirmClearHistory() async {
        let alert = AppDialog.make()
        alert.messageText = L10n.text("清空取色历史？")
        alert.addDeliberateButton(L10n.text("清空"), risk: .deletionWithWarning)
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        do {
            try app.colorHistory.clear()
            app.settingsToast.showSuccess(L10n.text("已清空"))
        } catch {
            app.settingsToast.showError(L10n.text("无法更新取色历史"))
        }
    }
}

private struct BuiltInWebSearchSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""

    var body: some View {
        let entries = CommandsAndAliasesSettingsView.filteredWebCommands(app: app, query: query)
        SettingsPageScaffold(
            documentation: SettingsTab.builtIn.documentation,
            search: .init(query: $query, prompt: L10n.text("搜索指令或名称"), identifier: "command-search")
        ) {
            SettingsSubpageHeader(title: L10n.text("内置网页搜索", table: .plugins), onBack: onBack)
        } content: {
            ScrollViewReader { proxy in
                SettingsPageScrollView {
                    Group {
                        if entries.isEmpty {
                            DSFormCardBlock {
                                LauncherCatalogEmpty(message: L10n.text("未找到匹配的指令", table: .commands))
                            }
                        } else {
                            DSFormCardBlock(inset: DSSpacing.cardRowHorizontalPadding) {
                                ForEach(entries) { command in
                                    LauncherSearchCommandRow(app: app, commandID: command.keyword,
                                                             titleKey: command.name, builtIn: true)
                                }
                            }
                            .environment(\.isShortcutsSettingsPage, true)
                        }
                    }
                    .frame(maxWidth: DSSizing.readingWidth)
                    .frame(maxWidth: .infinity)
                    .environment(\.settingsScrollProxy, proxy)
                }
            }
            .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
        }
    }
}

/// Reuse the last menu while refreshing registrations after activation. The
/// shared launcher worker rasterizes cold artwork off the main actor.
@MainActor
private struct BrowserOpenCatalog {
    private(set) static var cached = Self()
    private var loadedAt: ContinuousClock.Instant?
    private(set) var browsers: [WebSearchBrowser] = []
    private(set) var icons: [String: NSImage] = [:]

    static func load(force: Bool) async -> Self? {
        if !force, let loadedAt = cached.loadedAt, loadedAt.duration(to: .now) < .seconds(30) {
            return nil
        }
        let installed = await WebSearchBrowser.installed()
        var icons: [String: NSImage] = [:]
        for browser in installed {
            guard !Task.isCancelled else { return nil }
            let request = LauncherArtworkRequest.file(path: browser.url.path)
            icons[browser.bundleID] = await ToolService.loadLauncherPresentation(for: request)?.icon
        }
        guard !Task.isCancelled else { return nil }
        cached = Self(loadedAt: .now, browsers: installed, icons: icons)
        return cached
    }
}

private struct BrowserOpenChoice: View {
    @Bindable var app: AppModel
    @State private var catalog = BrowserOpenCatalog.cached
    @State private var refresh = 0

    var body: some View {
        // SettingsChoice displays the first option if a saved application has disappeared.
        FeatureChoice(selection: $app.webSearchBrowserID,
                       options: [("", L10n.text("系统默认浏览器", table: .plugins))] + catalog.browsers.map { ($0.bundleID, $0.name) },
                       images: catalog.icons)
            .accessibilityIdentifier("browser-open-choice")
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh += 1
            }
            .task(id: refresh) {
                if let updated = await BrowserOpenCatalog.load(force: refresh > 0) {
                    catalog = updated
                }
            }
    }
}

private struct BrowserSearchRow: View {
    let app: AppModel
    let browser: SearchBrowser
    @Binding var expandedBrowser: SearchBrowser?
    @State private var requesting: BrowserSearchOption?
    @State private var needsAutomationGrant = false
    @Environment(\.colorScheme) private var scheme

    private var selected: Bool { app.browserSearch.enabled.contains(browser) }
    private var expanded: Bool { selected && app.chromeEnabled && expandedBrowser == browser }

    var body: some View {
        let name = browser == .chrome ? "Chrome" : browser.name
        VStack(alignment: .leading, spacing: DSSpacing.none) {
            HStack(spacing: DSSpacing.sm) {
                Image("Browser-" + browser.rawValue)
                    .renderingMode(.original).resizable()
                    .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                    .clipShape(DSRadius.shape(DSRadius.xs))
                if selected && app.chromeEnabled {
                    DSDisclosureTitle(title: name, expanded: Binding(
                        get: { expanded }, set: { expandedBrowser = $0 ? browser : nil }
                    ), fillsRow: true)
                    .accessibilityIdentifier("browser-details-" + browser.rawValue)
                } else {
                    DSLabel(name).dsTextStyle(.cellTitle).lineLimit(1)
                    Spacer(minLength: DSSpacing.none)
                }
                DSSwitch(title: browser.name, isOn: Binding(get: { selected }, set: { value in
                    if value { app.browserSearch.enabled.insert(browser) }
                    else {
                        if expandedBrowser == browser { expandedBrowser = nil }
                        app.browserSearch.enabled.remove(browser)
                    }
                }))
            }
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
            .frame(height: DSSizing.cellSingleHeight)
            DSDisclosureContent(expanded: expanded) {
                VStack(spacing: DSSpacing.none) {
                    ForEach(BrowserSearchOption.allCases, id: \.self) { option in
                        DSCell(title: option.title) {
                            DSActivitySlot(busy: requesting == option)
                            DSSwitch(title: option.title, isOn: selection(for: option))
                        }
                            .accessibilityIdentifier("browser-" + option.rawValue + "-" + browser.rawValue)
                    }
                }
                .dsInteractionLocked(requesting != nil).disabled(!expanded)
                .padding(.leading, DSSizing.cellIconSize + DSSpacing.sm)
                .onPermissionRefresh(poll: false) { await refreshAccess() }
            }
            .transformPreference(DSRowBounds.self) { $0.removeAll() }
        }
        .dsRowBoundary()
    }

    private func selection(for option: BrowserSearchOption) -> Binding<Bool> {
        Binding(get: {
            guard app.browserSearch[keyPath: option.selection].contains(browser) else { return false }
            switch option {
            case .bookmarks: return app.browserBookmarkStates[browser] == .authorized
            case .history: return app.browserHistoryStates[browser] == .authorized
            case .tabs: return !needsAutomationGrant
            }
        }, set: { enabled in
            guard requesting == nil else { return }
            if enabled {
                requesting = option
                BrowserSearchAuthorization(app: app, browser: browser, scheme: scheme).start(option) {
                    if option == .tabs { needsAutomationGrant = false }
                    requesting = nil
                }
            } else {
                app.browserSearch[keyPath: option.selection].remove(browser)
            }
        })
    }

    private func refreshAccess() async {
        guard requesting == nil, expanded else { return }
        if app.browserSearch.bookmarkSources.contains(browser) { await app.refreshChromeBookmarkAccess() }
        if app.browserSearch.historySources.contains(browser) { await app.refreshBrowserHistoryAccess() }
        guard requesting == nil, expanded, app.browserSearch.tabSources.contains(browser), browser.isRunning else { return }
        let revision = app.chromeRevision
        let permission = await browser.automationPermission()
        guard !Task.isCancelled, revision == app.chromeRevision, requesting == nil, browser.isRunning else { return }
        // A passive preflight can race a grant or a browser restart. Keep the explicit opt-in.
        needsAutomationGrant = permission != .authorized
    }
}
