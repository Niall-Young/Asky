import SwiftUI
import Theme
import ToolService

struct CommandPluginDescriptor: SettingsExtensionDescriptor {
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

struct CommandPluginSettingsView: View {
    @Bindable var app: AppModel
    let plugin: SystemPlugin

    var body: some View {
        let active = app.systemPlugins.active(plugin)
        SettingsPageScaffold {
            SettingsPageHeader(title: plugin.module.title)
        } content: {
            SettingsForm {
                Section {
                    Toggle(plugin == .chrome ? L10n.text("启用浏览器搜索", table: .plugins) : L10n.text("启用"),
                           isOn: app.pluginBinding(plugin))
                    if plugin == .colorPicker {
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
                if plugin == .chrome {
                    Section {
                        if active && !app.chromeEnabled {
                            LabeledContent(L10n.format("「%@」已关闭", table: .plugins, L10n.text("Chrome 标签与书签"))) {
                                SettingsButton(L10n.text("打开数据来源", table: .plugins)) {
                                    app.settingsRouter.navigate(to: .dataAndMCP(.sources))
                                }
                            }
                        }
                        BrowserSearchSources(app: app)
                            .disabled(!app.chromeEnabled)
                    }
                }
                Section(L10n.text("指令与快捷键")) {
                    ForEach(plugin.commandIDs, id: \.self) { id in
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

private struct BrowserSearchSources: View {
    let app: AppModel

    var body: some View {
        Grid(horizontalSpacing: SettingsMetrics.rowSpacing, verticalSpacing: 10) {
            GridRow {
                Text(L10n.text("浏览器", table: .plugins))
                    .gridColumnAlignment(.leading)
                Text(L10n.text("书签搜索", table: .plugins))
                    .frame(minWidth: 140)
                Text(L10n.text("标签页搜索", table: .plugins))
                    .frame(minWidth: 154)
                Text(L10n.text("启用"))
            }
            .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
            .foregroundStyle(ThemeColor.kTextSubtle)

            ForEach(SearchBrowser.allCases, id: \.self) { browser in
                SettingsCardDivider()
                    .padding(.horizontal, -SettingsMetrics.rowHorizontalPadding)
                    .gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text(browser == .chrome ? "Chrome" : browser.name)
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if app.browserSearch.enabled.contains(browser) {
                        bookmarkButton(browser)
                        tabAccess(browser)
                    } else {
                        Text("—").foregroundStyle(ThemeColor.kTextSubtlest)
                        Text("—").foregroundStyle(ThemeColor.kTextSubtlest)
                    }
                    Toggle(browser.name, isOn: Binding(get: {
                        app.browserSearch.enabled.contains(browser)
                    }, set: { value in
                        if value { app.browserSearch.enabled.insert(browser) }
                        else { app.browserSearch.enabled.remove(browser) }
                    }))
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                }
                .frame(minHeight: SettingsMetrics.rowMinHeight)
            }
        }
    }

    private func bookmarkButton(_ browser: SearchBrowser) -> some View {
        let authorized = app.browserBookmarkStates[browser] == .authorized
        let action = L10n.text(authorized ? "更改文件夹…" : "允许读取书签…", table: .plugins)
        return SettingsButton(action, systemImage: authorized ? "checkmark" : nil) {
            Task { await app.authorizeChromeBookmarkFolder(browser) }
        }
        .accessibilityLabel(browser.name + " · " + action)
        .accessibilityValue(authorized ? L10n.text("书签已授权", table: .plugins) : L10n.text("未授权"))
    }

    @ViewBuilder private func tabAccess(_ browser: SearchBrowser) -> some View {
        switch browser {
        case .chrome, .ego:
            Text(L10n.text("首次搜索时授权", table: .plugins))
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
        case .safari, .dia:
            let safari = browser == .safari
            let action = L10n.text(safari ? "打开扩展设置…" : "显示扩展文件夹…", table: .plugins)
            SettingsButton(action) {
                Task {
                    do { try await BrowserExtension.configure(browser) }
                    catch { app.settingsToast.showError(L10n.text("操作未完成", table: .plugins)) }
                }
            }
            .accessibilityLabel(browser.name + " · " + action)
            .help(L10n.text(safari ? "在 Safari 扩展设置中启用 Asky Browser Search" : "在 Dia 扩展管理页打开开发者模式，加载此文件夹", table: .plugins))
        }
    }
}
