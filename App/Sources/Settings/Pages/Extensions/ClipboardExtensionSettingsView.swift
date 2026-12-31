import LocalStore
import SwiftUI
import ToolService

struct ClipboardExtensionSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            DSSettingsPageTemplate(tab: .clipboard) {
                DSFormCardBlock(heading: NSLocalizedString("剪贴板", comment: ""), followsHero: true) {
                    FeatureSwitchRow(title: NSLocalizedString("记录剪贴板历史", comment: ""), isOn: $app.settings.clipboardEnabled)
                    DSCell(title: NSLocalizedString("历史保留时间", comment: "")) {
                        HStack(spacing: DSSpacing.md) {
                            DSSelect(selection: $app.settings.clipboardRetention, options: [
                                (ClipboardRetention.eightHours, NSLocalizedString("8 小时", comment: "")),
                                (ClipboardRetention.oneDay, NSLocalizedString("1 天", comment: "")),
                                (ClipboardRetention.threeDays, NSLocalizedString("3 天", comment: "")),
                                (ClipboardRetention.sevenDays, NSLocalizedString("7 天", comment: "")),
                                (ClipboardRetention.thirtyDays, NSLocalizedString("30 天", comment: ""))
                            ]).fixedSize()
                            DSButton(title: L10n.text("清空")) {
                                do {
                                    let files = try app.clipboardStore.clearAll()
                                    ClipboardMonitor.removeFiles(files)
                                    app.settingsToast.showSuccess(NSLocalizedString("已清空剪贴板历史", comment: ""))
                                } catch {
                                    app.settingsToast.showError(NSLocalizedString("无法清空剪贴板历史", tableName: "Clipboard", comment: ""))
                                }
                            }
                        }
                    }
                    .settingsHighlightTarget("clipboard-history", router: app.settingsRouter)
                }

                DSFormCardBlock(heading: L10n.text("指令与快捷键")) {
                    LauncherSearchCommandRow(app: app, commandID: "clipboard")
                        .environment(\.isShortcutsSettingsPage, true)
                }

                ExcludedApplicationsBlock(app: app)
                    .settingsHighlightTarget("settings-clipboardExcludedApps", router: app.settingsRouter)
            }
            .environment(\.settingsScrollProxy, proxy)
        }
    }
}

struct ExcludedApplicationsBlock: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsEditableListSubpage(title: L10n.text("排除的应用"), emptyText: L10n.text("暂无排除项"),
                                    items: $app.settings.clipboardExcludedApps, addTitle: L10n.text("添加排除应用")) {
            await ToolService.chooseSettingsExclusion(.application)
        }
    }
}

struct ClipboardExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.clipboard
    let titleKey = "剪贴板"
    let subtitleKey = "剪贴板历史保留、隐私排除与搜索指令"
    let iconAsset = "Settings-clipboard"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return [
            SettingsSearchItem(
                id: "clipboard-retention",
                title: L10n.text("历史保留时间"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["剪贴板", "清空历史", "clipboard", "retention", "history"],
                destination: .extensionModule(.clipboard, highlightID: "clipboard-history")
            ),
            SettingsSearchItem(
                id: "clipboard-excluded",
                title: L10n.text("排除的应用"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["隐私保护", "排除", "Bundle ID", "1password", "privacy", "exclude"],
                destination: .extensionModule(.clipboard, highlightID: "settings-clipboardExcludedApps")
            ),
        ]
    }


    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView? {
        guard route == .clipboardExcludedApps else { return nil }
        @Bindable var app = app
        return AnyView(SettingsEditableListSubpage(
            title: L10n.text("排除的应用"),
            emptyText: L10n.text("暂无排除项"),
            items: $app.settings.clipboardExcludedApps,
            onBack: onBack
        ) {
            await ToolService.chooseSettingsExclusion(.application)
        })
    }

    func subpageTitle(for route: SettingsExtensionRoute) -> String? {
        route == .clipboardExcludedApps ? L10n.text("排除的应用") : nil
    }
}
