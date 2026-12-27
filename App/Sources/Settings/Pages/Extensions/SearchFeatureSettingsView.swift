import DirectActions
import ScreenshotCore
import SwiftUI
import Theme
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
        let active = app.preferences[keyPath: feature.enabledKey]
        SettingsPageScaffold(tab: feature.module.sidebarTab) {
            SettingsForm {
                if feature == .browserSearch {
                    Section {
                        Toggle(L10n.text("启用浏览器搜索", table: .plugins),
                               isOn: $app.preferences.browserSearchEnabled)
                            .settingsHighlightTarget("browser-enabled", router: app.settingsRouter)
                        LabeledContent(L10n.text("搜索打开方式", table: .plugins)) {
                            BrowserOpenChoice(app: app)
                        }
                        .settingsHighlightTarget("browser-open", router: app.settingsRouter)
                        webSearchEntry
                            .accessibilityIdentifier("built-in-web-search-entry")
                    }
                } else if feature == .colorPicker {
                    Section {
                        Toggle(L10n.text("启用"), isOn: $app.preferences[dynamicMember: feature.enabledKey])
                        LabeledContent(L10n.text("默认色值格式")) {
                            SettingsChoice(selection: $app.preferences.screenColorFormat,
                                           options: ScreenColorFormat.allCases.map { ($0, $0.rawValue) })
                                .fixedSize()
                        }
                        .settingsHighlightTarget("color-format", router: app.settingsRouter)
                        .disabled(!active)
                        LabeledContent(L10n.text("取色历史")) {
                            SettingsButton(L10n.text("清空历史"), role: .destructive) {
                                Task { await confirmClearHistory() }
                            }
                            .disabled(app.colorHistory.entries.isEmpty)
                        }
                    }
                }
                if feature == .browserSearch {
                    Section(L10n.text("浏览器", table: .plugins)) {
                        if active && !app.chromeEnabled {
                            SettingsNavigationRow(
                                L10n.format("「%@」已关闭", table: .plugins, L10n.text("Chrome 标签与书签")),
                                value: L10n.text("打开数据来源", table: .plugins)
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
                Section(L10n.text("指令与快捷键")) {
                    ForEach(feature.commandIDs, id: \.self) { id in
                        LauncherSearchCommandRow(app: app, commandID: id)
                            .settingsHighlightID("command-" + id)
                    }
                }
                .disabled(!active)
                .opacity(active ? 1 : 0.5)
            }
            .lazyCommandSections(router: feature == .browserSearch ? app.settingsRouter : nil, lazyRows: true)
        }
    }

    var webSearchEntry: SettingsNavigationRow<EmptyView> {
        SettingsNavigationRow(
            L10n.text("内置网页搜索", table: .plugins),
            value: L10n.format("已启用 %d 项", app.keywords.commands.count)
        ) {
            app.settingsRouter.extensionPath.append(.builtInWebSearch)
        }
    }

    private func confirmClearHistory() async {
        let alert = AppDialog.make()
        alert.messageText = L10n.text("清空取色历史？")
        alert.addButton(withTitle: L10n.text("清空")).hasDestructiveAction = true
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
    @FocusState private var focusedCommand: String?

    var body: some View {
        let entries = CommandsAndAliasesSettingsView.filteredWebCommands(app: app, query: query)
        SettingsPageScaffold(
            search: .init(query: $query, prompt: L10n.text("搜索指令或名称"), identifier: "command-search")
        ) {
            SettingsSubpageHeader(title: L10n.text("内置网页搜索", table: .plugins), onBack: onBack)
        } content: {
            SettingsForm {
                Section {
                    if entries.isEmpty {
                        Text(L10n.text("未找到匹配的指令", table: .commands)).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    ForEach(entries) { command in
                        LauncherSearchCommandRow(app: app, commandID: command.keyword, titleKey: command.name,
                                                 builtIn: true, focus: $focusedCommand)
                            .settingsHighlightID("command-" + command.keyword)
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter, lazyRows: true)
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
        SettingsChoice(selection: $app.webSearchBrowserID,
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requesting: BrowserSearchOption?
    @Environment(\.colorScheme) private var scheme

    private var disclosureAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.16)
    }

    private var selected: Bool { app.browserSearch.enabled.contains(browser) }
    private var expanded: Bool { selected && app.chromeEnabled && expandedBrowser == browser }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Button {
                    withAnimation(disclosureAnimation) {
                        expandedBrowser = expanded ? nil : browser
                    }
                } label: {
                    SettingsIconLabel {
                        Image("Browser-" + browser.rawValue)
                            .renderingMode(.original)
                            .resizable()
                            .settingsListIcon()
                        Text(browser == .chrome ? "Chrome" : browser.name).settingsRowTitle()
                        if selected && app.chromeEnabled {
                            Image(mingCute: "chevron.right", size: 13)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .disabled(!selected)
                .accessibilityIdentifier("browser-details-" + browser.rawValue)

                Toggle(browser.name, isOn: Binding(get: { selected }, set: { value in
                    if value { app.browserSearch.enabled.insert(browser) }
                    else {
                        withAnimation(expanded ? disclosureAnimation : nil) {
                            if expandedBrowser == browser { expandedBrowser = nil }
                            app.browserSearch.enabled.remove(browser)
                        }
                    }
                }))
                .toggleStyle(.settingsSwitch(showsLabel: false))
            }
            if expanded {
                VStack(spacing: SettingsMetrics.sectionSpacing) {
                    ForEach(BrowserSearchOption.allCases, id: \.self) { option in
                        Toggle(option.title, isOn: selection(for: option))
                            .toggleStyle(.settingsSwitch)
                            .frame(minHeight: SettingsMetrics.rowMinHeight)
                            .accessibilityIdentifier("browser-" + option.rawValue + "-" + browser.rawValue)
                    }
                }
                .disabled(requesting != nil)
                .padding(.leading, SettingsMetrics.listTextInset)
                .onPermissionRefresh(poll: false) { await refreshAccess() }
                .task(id: requesting) {
                    guard let option = requesting else { return }
                    defer { requesting = nil }
                    await BrowserSearchAuthorization(app: app, browser: browser, scheme: scheme).enable(option)
                }
                .transition(.opacity)
            }
        }
        .clipped()
    }

    private func selection(for option: BrowserSearchOption) -> Binding<Bool> {
        Binding(get: {
            guard app.browserSearch[keyPath: option.selection].contains(browser) else { return false }
            switch option {
            case .bookmarks: return app.browserBookmarkStates[browser] == .authorized
            case .history: return app.browserHistoryStates[browser] == .authorized
            case .tabs: return true
            }
        }, set: { enabled in
            guard requesting == nil else { return }
            if enabled {
                requesting = option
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
        if permission != .authorized { app.browserSearch.tabsEnabled.remove(browser) }
    }
}
