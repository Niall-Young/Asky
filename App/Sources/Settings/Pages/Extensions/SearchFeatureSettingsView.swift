import SwiftUI
import Theme
import ToolService

enum BuiltInSearchFeature: CaseIterable, Sendable {
    case colorPicker, browserSearch

    var module: SettingsExtensionID { self == .colorPicker ? .colorPicker : .chrome }
    var enabledKey: WritableKeyPath<SettingsPreferences, Bool> {
        self == .colorPicker ? \.colorPickerEnabled : \.browserSearchEnabled
    }
    var commandIDs: [String] {
        self == .colorPicker ? ["colorPicker", "colorHistory"] : ["bookmark", "tabs", "browserHistory"]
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
    @State private var tabPermission: PermissionState?
    @State private var requestingBookmarks = false
    @State private var requestingTabs = false
    @Environment(\.colorScheme) private var scheme
    @State private var safariNeedsDiskAccess = false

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
                    BookmarkPermissionRow(app: app, browser: browser,
                                          title: L10n.text("书签搜索", table: .plugins),
                                          requesting: $requestingBookmarks, labelStyle: .subtitle)
                        .frame(minHeight: SettingsMetrics.rowMinHeight)
                    tabAccess
                    historyAccess
                }
                .padding(.leading, SettingsMetrics.listTextInset)
                .transition(.opacity)
            }
        }
        .clipped()
    }

    private var historyAccess: some View {
        let title = L10n.text("历史记录搜索", table: .plugins)
        let enabled = app.browserSearch.historyEnabled.contains(browser)
        let state = app.browserHistoryStates[browser]
        let access = enabled ? state : nil
        return HStack(spacing: SettingsMetrics.rowSpacing) {
            switch access {
            case .missing:
                SettingsRowLabel(title: title, subtitle: L10n.text("未找到历史记录文件", table: .plugins))
            case .unreadable:
                SettingsRowLabel(title: title, subtitle: L10n.text("无法读取历史记录", table: .plugins))
            default:
                PermissionSettingsLabel(title: title, state: access.map { $0 == .authorized ? .authorized : .denied },
                                        detail: access == .denied ? L10n.text("未授权") : nil, style: .subtitle)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
            if let access, access != .authorized {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { historyAccessActions }
                    VStack(alignment: .trailing, spacing: 6) { historyAccessActions }
                }
            }
            Toggle(title, isOn: Binding(get: { enabled }, set: { value in
                if value {
                    app.browserSearch.historyEnabled.insert(browser)
                    Task {
                        await app.refreshBrowserHistoryAccess()
                        guard selected, app.chromeEnabled, app.browserSearch.historySources.contains(browser),
                              app.browserHistoryStates[browser] != .authorized else { return }
                        await app.authorizeBrowserHistoryFolder(browser)
                    }
                } else {
                    app.browserSearch.historyEnabled.remove(browser)
                }
            }))
            .toggleStyle(.settingsSwitch(showsLabel: false))
            .accessibilityIdentifier("browser-history-" + browser.rawValue)
        }
        .frame(minHeight: SettingsMetrics.rowMinHeight)
        .task(id: state) {
            guard browser == .safari, enabled, state == .denied else { return }
            safariNeedsDiskAccess = await SystemPermissions.state(.fullDiskAccess) != .authorized
        }
    }

    @ViewBuilder private var historyAccessActions: some View {
        SettingsButton(L10n.text("去授权")) {
            Task { await app.authorizeBrowserHistoryFolder(browser) }
        }
        if browser == .safari && safariNeedsDiskAccess && app.browserHistoryStates[browser] == .denied {
            SettingsButton(L10n.text("完全磁盘访问")) {
                PermissionAuthorizationWindow.shared.show(.fullDiskAccess, colorScheme: scheme)
            }
        }
    }

    private var tabSwitch: WritableKeyPath<BrowserSearchSettings, Bool> {
        browser == .dia ? \.diaTabsEnabled : \.safariTabsEnabled
    }

    @ViewBuilder private var tabAccess: some View {
        let title = L10n.text("标签页搜索", table: .plugins)
        switch browser {
        case .chrome, .ego:
            PermissionSettingsLabel(title: title, state: .perTarget, style: .subtitle)
                .help(L10n.text("首次搜索时授权", table: .plugins))
                .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
        case .safari, .dia:
            HStack(spacing: SettingsMetrics.rowSpacing) {
                PermissionSettingsLabel(title: title, state: app.browserSearch[keyPath: tabSwitch] ? tabPermission : nil,
                                        style: .subtitle)
                Spacer(minLength: 0)
                if app.browserSearch[keyPath: tabSwitch], let permission = tabPermission, permission != .authorized {
                    SettingsButton(L10n.text(permission == .denied ? "重新授权" : "去授权")) {
                        Task { await authorizeTabs() }
                    }
                }
                Toggle(title, isOn: Binding(
                    get: { app.browserSearch[keyPath: tabSwitch] },
                    set: { enabled in
                        if enabled { Task { await confirmTabs() } }
                        else { app.browserSearch[keyPath: tabSwitch] = false }
                    }
                ))
                .toggleStyle(.settingsSwitch(showsLabel: false))
                .accessibilityIdentifier("browser-tabs-" + browser.rawValue)
            }
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .disabled(requestingTabs)
            .task {
                tabPermission = await browser.automationPermission()
                for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                    tabPermission = await browser.automationPermission()
                }
            }
        }
    }

    private func confirmTabs() async {
        guard !requestingTabs else { return }
        requestingTabs = true
        defer { requestingTabs = false }
        let alert = AppDialog.make()
        alert.messageText = L10n.format("开启 %@ 标签页搜索？", table: .plugins, browser.name)
        alert.informativeText = L10n.format("%@ 可能会将无痕浏览中的标签页一并提供给 Asky。标签页信息仅用于本机搜索，不会保存到历史记录或提供给 AI", table: .plugins, browser.name)
        alert.addButton(withTitle: L10n.text("开启", table: .launcher))
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn, selected, app.chromeEnabled else { return }
        app.browserSearch[keyPath: tabSwitch] = true
        if tabPermission != .denied { await authorizeTabs() }
    }

    private func authorizeTabs() async {
        guard browser.isRunning else {
            tabPermission = .notDetermined
            app.settingsToast.showError(L10n.format("请先打开 %@，再授权", table: .plugins, browser.name))
            return
        }
        if tabPermission == .denied {
            do { try SystemPermissions.openSettings(.automation) }
            catch { app.settingsToast.showError(L10n.text("操作未完成", table: .plugins)) }
            return
        }
        tabPermission = await browser.automationPermission(request: true)
    }
}
