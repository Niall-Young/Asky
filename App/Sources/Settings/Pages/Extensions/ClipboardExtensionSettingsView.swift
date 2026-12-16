import LocalStore
import SwiftUI
import Theme
import ToolService

struct ClipboardExtensionSettingsView: View {
    @Bindable var app: AppModel
    @FocusState private var focusedCommand: String?

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsExtensionID.clipboard.title)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("剪贴板", comment: "")) {
                    GlobalShortcutRow(app: app, slot: .clipboard)
                    Toggle(NSLocalizedString("记录剪贴板历史", comment: ""), isOn: $app.settings.clipboardEnabled)
                    LabeledContent(NSLocalizedString("历史保留时间", comment: "")) {
                        HStack(spacing: 12) {
                            SettingsChoice(selection: $app.settings.clipboardRetention, options: [
                                (ClipboardRetention.eightHours, NSLocalizedString("8 小时", comment: "")),
                                (ClipboardRetention.oneDay, NSLocalizedString("1 天", comment: "")),
                                (ClipboardRetention.threeDays, NSLocalizedString("3 天", comment: "")),
                                (ClipboardRetention.sevenDays, NSLocalizedString("7 天", comment: "")),
                                (ClipboardRetention.thirtyDays, NSLocalizedString("30 天", comment: ""))
                            ]).fixedSize()
                            SettingsButton(NSLocalizedString("清空历史", comment: ""), role: .destructive) {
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

                Section(NSLocalizedString("搜索指令", comment: "")) {
                    LabeledContent {
                        SettingsKeywordField(
                            placeholder: NSLocalizedString("触发指令", comment: ""),
                            accessibilityLabel: NSLocalizedString("触发指令", comment: ""),
                            identifier: "clipboard-launcher-command-keyword",
                            initialValue: app.commandKeyword("clipboard"),
                            width: SettingsMetrics.keywordInputWidth,
                            focus: $focusedCommand,
                            focusValue: "launcher-clipboard",
                            onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: "clipboard") },
                            onReset: { app.commandCoordinator.resetLauncherKeyword(for: "clipboard") }
                        )
                    } label: {
                        HStack(spacing: 10) {
                            Toggle(NSLocalizedString("剪贴板历史", comment: ""), isOn: Binding(
                                get: { app.isSearchCommandEnabled("clipboard") },
                                set: { enabled in
                                    if enabled { app.preferences.disabledSearchCommands.remove("clipboard") }
                                    else { app.preferences.disabledSearchCommands.insert("clipboard") }
                                }
                            ))
                            .toggleStyle(SettingsCheckboxStyle())
                            .accessibilityIdentifier("clipboard-launcher-command-enabled")
                            LauncherFunctionIcon(kind: .searchCommand("clipboard"))
                                .accessibilityHidden(true)
                            Text(NSLocalizedString("剪贴板历史", comment: ""))
                        }
                    }
                    .commandLinkMenu(app, .command, "clipboard")
                    .settingsHighlightTarget("clipboard-launcher-command", router: app.settingsRouter)
                    .task(id: app.settingsRouter.pendingCommandEditToken) {
                        guard app.settingsRouter.pendingCommandEditID == "clipboard" else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        focusedCommand = "launcher-clipboard"
                        app.settingsRouter.pendingCommandEditID = nil
                    }

                    ForEach(AppModel.clipboardSearchCommands, id: \.id) { item in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: NSLocalizedString("触发指令", comment: ""),
                                accessibilityLabel: NSLocalizedString("触发指令", comment: ""),
                                identifier: "clipboard-command-keyword-" + item.id,
                                initialValue: app.clipboardCommandKeyword(item.id),
                                width: SettingsMetrics.keywordInputWidth,
                                focus: $focusedCommand,
                                focusValue: item.id,
                                onCommit: { app.commandCoordinator.saveClipboardKeyword($0, for: item.id) },
                                onReset: { app.commandCoordinator.resetClipboardKeyword(for: item.id) }
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Toggle(NSLocalizedString(item.title, tableName: "Clipboard", comment: ""), isOn: Binding(
                                    get: { app.isClipboardCommandEnabled(item.id) },
                                    set: { enabled in
                                        if enabled { app.preferences.disabledClipboardCommands.remove(item.id) }
                                        else { app.preferences.disabledClipboardCommands.insert(item.id) }
                                    }
                                ))
                                .toggleStyle(SettingsCheckboxStyle())
                                .accessibilityIdentifier("clipboard-command-enabled-" + item.id)
                                LauncherFunctionIcon(kind: .clipboardCommand(item.id))
                                    .accessibilityHidden(true)
                                Text(NSLocalizedString(item.title, tableName: "Clipboard", comment: ""))
                            }
                        }
                        .commandLinkMenu(app, .clipboardCommand, item.id)
                        .settingsHighlightTarget("clipboard-command-" + item.id, router: app.settingsRouter)
                    }
                }

                Section(NSLocalizedString("隐私保护", comment: "")) {
                    SettingsNavigationRow(
                        NSLocalizedString("排除的应用", comment: ""),
                        value: String(format: NSLocalizedString("%d 项", comment: ""), app.settings.clipboardExcludedApps.count)
                    ) {
                        app.settingsRouter.extensionPath.append(.clipboardExcludedApps)
                    }
                }
            }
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
        let commands = AppModel.clipboardSearchCommands.map { item in
            SettingsSearchItem(
                id: "clipboard-command-" + item.id,
                title: L10n.text(item.title, table: .clipboard),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: [item.id, app.clipboardCommandKeyword(item.id), item.defaultKeyword],
                destination: .extensionModule(.clipboard, highlightID: "clipboard-command-" + item.id)
            )
        }
        return [
            SettingsSearchItem(
                id: "clipboard-launcher-command",
                title: L10n.text("剪贴板历史"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["clipboard", "cb", app.commandKeyword("clipboard"), "剪贴板历史", "触发指令"],
                destination: .extensionModule(.clipboard, highlightID: "clipboard-launcher-command")
            ),
        ] + commands + [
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
                destination: .extensionPath([.module(.clipboard), .clipboardExcludedApps])
            ),
        ]
    }


    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView? {
        guard route == .clipboardExcludedApps else { return nil }
        @Bindable var app = app
        return AnyView(SettingsEditableListSubpage(
            title: L10n.text("排除的应用"),
            emptyText: L10n.text("暂无排除项"),
            systemImage: nil,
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
