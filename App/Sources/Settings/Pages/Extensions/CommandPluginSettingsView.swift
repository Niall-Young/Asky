import SwiftUI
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
                    Toggle(L10n.text("启用"), isOn: app.pluginBinding(plugin))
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
                    Section(L10n.text("浏览器", table: .plugins)) {
                        ForEach(SearchBrowser.allCases, id: \.self) { browser in
                            LabeledContent(browser.name) {
                                let selected = app.browserSearch.enabled.contains(browser)
                                if selected {
                                    if browser == .dia || browser == .safari {
                                        SettingsButton(L10n.text("标签页扩展", table: .plugins)) {
                                            Task {
                                                do { try await BrowserExtension.configure(browser) }
                                                catch { app.settingsToast.showError(L10n.text("操作未完成", table: .plugins)) }
                                            }
                                        }
                                    }
                                    let authorized = app.browserBookmarkStates[browser] == .authorized
                                    SettingsButton(L10n.text(authorized ? "书签已授权" : "授权书签", table: .plugins)) {
                                        Task { await app.authorizeChromeBookmarkFolder(browser) }
                                    }
                                }
                                Toggle(browser.name, isOn: Binding(get: {
                                    app.browserSearch.enabled.contains(browser)
                                }, set: { value in
                                    if value { app.browserSearch.enabled.insert(browser) }
                                    else { app.browserSearch.enabled.remove(browser) }
                                }))
                                .labelsHidden().toggleStyle(.settingsSwitch(showsLabel: false))
                            }
                        }
                    }
                    .disabled(!app.chromeEnabled)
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
