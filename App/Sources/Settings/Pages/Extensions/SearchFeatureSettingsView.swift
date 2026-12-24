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

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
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
                Section {
                    Toggle(feature == .browserSearch ? L10n.text("启用浏览器搜索", table: .plugins) : L10n.text("启用"),
                           isOn: $app.preferences[dynamicMember: feature.enabledKey])
                    if feature == .colorPicker {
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
                    }
                }
                .disabled(!active)
                .opacity(active ? 1 : 0.5)
            }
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
                    HStack(spacing: SettingsMetrics.listIconSpacing) {
                        Image("Browser-" + browser.rawValue)
                            .renderingMode(.original)
                            .resizable()
                            .settingsListIcon()
                        Text(browser == .chrome ? "Chrome" : browser.name)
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
