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
        self == .colorPicker ? ["colorPicker", "colorHistory"] : ["bookmark", "tabs"]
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
        SettingsPageScaffold {
            SettingsPageHeader(title: feature.module.title)
        } content: {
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
    @State private var safariEnabled: Bool?

    private var disclosureAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.16)
    }

    private var selected: Bool { app.browserSearch.enabled.contains(browser) }
    private var expanded: Bool { selected && app.chromeEnabled && expandedBrowser == browser }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Button {
                    withAnimation(disclosureAnimation) {
                        expandedBrowser = expanded ? nil : browser
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image("Browser-" + browser.rawValue)
                            .renderingMode(.original)
                            .resizable()
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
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
                VStack(spacing: 6) {
                    let authorized = app.browserBookmarkStates[browser] == .authorized
                    SettingsNavigationRow(
                        L10n.text("书签搜索", table: .plugins),
                        value: L10n.text(authorized ? "更改文件夹…" : "允许读取书签…", table: .plugins)
                    ) {
                        Task { await app.authorizeChromeBookmarkFolder(browser) }
                    }
                    .accessibilityValue(authorized ? L10n.text("书签已授权", table: .plugins) : L10n.text("未授权"))
                    .accessibilityIdentifier("browser-bookmarks-" + browser.rawValue)
                    tabAccess
                }
                .padding(.leading, 32)
                .transition(.opacity)
            }
        }
        .clipped()
    }

    private var safariAction: String {
        switch safariEnabled {
        case true: L10n.text("已启用")
        case false: L10n.text("前往 Safari 启用…", table: .plugins)
        case nil: L10n.text("打开扩展设置…", table: .plugins)
        }
    }

    @ViewBuilder private var tabAccess: some View {
        let title = L10n.text("标签页搜索", table: .plugins)
        switch browser {
        case .chrome, .ego:
            LabeledContent(title) {
                Text(L10n.text("首次搜索时授权", table: .plugins))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            .frame(minHeight: 29)
        case .safari:
            SettingsNavigationRow(title, value: safariAction, action: configureExtension)
                .help(L10n.text("在 Safari 扩展设置中启用 Asky Browser Search", table: .plugins))
                .task {
                    safariEnabled = await BrowserExtension.safariEnabled()
                    for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                        safariEnabled = await BrowserExtension.safariEnabled()
                    }
                }
        case .dia:
            SettingsNavigationRow(title, value: L10n.text("显示扩展文件夹…", table: .plugins), action: configureExtension)
                .help(L10n.text("在 Dia 扩展管理页打开开发者模式，加载此文件夹", table: .plugins))
        }
    }

    private func configureExtension() {
        Task {
            do { try await BrowserExtension.configure(browser) }
            catch { app.settingsToast.showError(L10n.text("操作未完成", table: .plugins)) }
        }
    }
}
