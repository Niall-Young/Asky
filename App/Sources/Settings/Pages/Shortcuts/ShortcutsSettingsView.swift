import SwiftUI
import Theme
import ToolService

enum ShortcutScope: Int, CaseIterable {
    case global, local

    var title: String {
        switch self {
        case .global: L10n.text("全局快捷键")
        case .local: L10n.text("应用内快捷键")
        }
    }
}

struct ShortcutsSettingsView: View {
    @Bindable var app: AppModel

    private var coordinator: ShortcutCoordinator { app.shortcutCoordinator }

    private var boundWindowShortcutCount: Int {
        app.preferences.windowCommandHotKeys.count
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.shortcuts.title)
        } content: {
            @Bindable var router = app.settingsRouter
            SettingsForm(slideIndex: router.shortcutScope.rawValue) {
                SettingsSegmentedControl(
                    selection: $router.shortcutScope,
                    options: ShortcutScope.allCases.map { ($0, $0.title) },
                    identifier: "shortcut-scope",
                    accessibilityLabel: SettingsTab.shortcuts.title
                )
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            } content: {
                if router.shortcutScope == .global {
                    globalSection
                } else {
                    Section(NSLocalizedString("通用", comment: "")) {
                        localRows([.settings])
                    }

                    Section(NSLocalizedString("文件与应用", comment: "")) {
                        localRows([.reveal, .copyPath, .copyFile, .copyName, .fileInfo, .launcherPreview])
                    }

                    Section(NSLocalizedString("启动器", comment: "")) {
                        localRows([.askAI, .launcherMore, .copyCommandLink, .windowPreviousDisplay, .windowNextDisplay])
                    }

                    Section(NSLocalizedString("剪贴板历史", comment: "")) {
                        localRows([.clipboardCopy, .clipboardPasteKeepingOpen, .delete, .clipboardPreview, .clipboardMore])
                    }

                    Section(NSLocalizedString("快速预览", comment: "")) {
                        localRows(LocalShortcutAction.previewActions)
                    }

                    Section(L10n.text("快速操作", table: .quickActions)) {
                        localRows([.quickInsert, .quickCopy, .quickRetry, .quickCompare])
                    }

                    Section(NSLocalizedString("AI 对话", comment: "")) {
                        localRows([.closeChat])
                    }
                }
            }
        }
    }

    private var globalSection: some View {
        Section {
            ForEach(GlobalHotKeySlot.allCases) { slot in
                GlobalShortcutRow(app: app, slot: slot)
                    .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    Text(NSLocalizedString("搜索应用菜单", comment: ""))
                    Spacer(minLength: 12)
                    HotKeyRecorder(
                        label: app.preferences.menuSearchHotKey?.label ?? "",
                        allowsPlainKey: false,
                        allowsDoubleTapModifier: true,
                        placeholder: NSLocalizedString("未设置", comment: ""),
                        onClear: { coordinator.clearMenuSearchHotKey() },
                        onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                        apply: { code, modifiers, label in
                            coordinator.applyMenuSearchHotKey(code: code, modifiers: modifiers, label: label)
                        }
                    )
                    .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)
                    SettingsButton(L10n.text("清除"), minimumWidth: SettingsShortcutRow.actionWidth) {
                        coordinator.clearMenuSearchHotKey()
                    }
                    .disabled(app.preferences.menuSearchHotKey == nil)
                }
                if !app.menuSearchHotKeyStatus.isEmpty,
                   app.menuSearchHotKeyStatus != NSLocalizedString("已注册", comment: "") {
                    Text(app.menuSearchHotKeyStatus)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
            }
            .commandLinkMenu(app, .command, "menuItems")
            .settingsHighlightTarget("hotkey-global-menuSearch", router: app.settingsRouter)

            ForEach(PanelCommand.calculations) { panel in
                PanelShortcutRow(app: app, panel: panel)
            }

            ForEach(SystemPlugin.allCases.filter { app.systemPlugins.installed($0) }, id: \.rawValue) { plugin in
                let active = app.systemPlugins.active(plugin)
                PanelShortcutRow(app: app, panel: .plugin(plugin))
                    .disabled(!active)
                    .opacity(active ? 1 : 0.5)
            }

            if app.systemPlugins.installed(.windows) {
                SettingsNavigationRow(
                    NSLocalizedString("分屏指令与快捷键", comment: ""),
                    value: app.systemPlugins.active(.windows)
                        ? String(format: NSLocalizedString("已设 %d 项", comment: ""), boundWindowShortcutCount)
                        : NSLocalizedString("已停用", comment: "")
                ) {
                    app.settingsRouter.extensionPath.append(.windowTilingCommands)
                }
            }
        }
    }

    private func localRows(_ actions: [LocalShortcutAction]) -> some View {
        ForEach(actions) { action in
            SettingsShortcutRow(
                title: NSLocalizedString(action.title, comment: ""),
                label: app.preferences.shortcut(action).label,
                allowsPlainKey: true,
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                apply: { code, modifiers, label in
                    coordinator.applyLocal(action, code: code, modifiers: modifiers, label: label)
                },
                reset: {
                    coordinator.resetLocal(action)
                }
            )
            .settingsHighlightTarget("hotkey-local-\(action.rawValue)", router: app.settingsRouter)
        }
    }
}

struct GlobalShortcutRow: View {
    @Bindable var app: AppModel
    let slot: GlobalHotKeySlot

    var body: some View {
        let coordinator = app.shortcutCoordinator
        SettingsShortcutRow(
            title: slot.localizedTitle,
            label: slot.shortcut(in: app.preferences).label,
            status: coordinator.status(for: slot),
            allowsDoubleTapModifier: true,
            onRecordingChange: { app.onHotKeyRecordingChange?($0) },
            apply: { code, modifiers, label in
                coordinator.applyGlobal(slot, code: code, modifiers: modifiers, label: label)
            },
            reset: {
                coordinator.resetGlobal(slot)
            }
        )
        .commandLinkMenu(app, url: URL(string: "asky://" + linkHost))
    }

    private var linkHost: String {
        switch slot {
        case .launcher: "search"
        case .windowSearch: "windows"
        case .clipboard: "clipboard"
        case .agent: "chat"
        }
    }
}

struct PanelShortcutRow: View {
    @Bindable var app: AppModel
    let panel: PanelCommand

    var body: some View {
        let coordinator = app.shortcutCoordinator
        let status = coordinator.status(for: panel)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Text(panel.localizedTitle)
                Spacer(minLength: 12)
                HotKeyRecorder(
                    label: panel.hotKey(in: app.preferences)?.label ?? "",
                    allowsPlainKey: false,
                    allowsDoubleTapModifier: true,
                    placeholder: NSLocalizedString("未设置", comment: ""),
                    onClear: { coordinator.clearPanelHotKey(panel) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        coordinator.applyPanelHotKey(panel, code: code, modifiers: modifiers, label: label)
                    }
                )
                .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)
                SettingsButton(L10n.text("清除"), minimumWidth: SettingsShortcutRow.actionWidth) {
                    coordinator.clearPanelHotKey(panel)
                }
                .disabled(panel.hotKey(in: app.preferences) == nil)
            }
            if !status.isEmpty, status != NSLocalizedString("已注册", comment: "") {
                Text(status)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
        .commandLinkMenu(app, .command, panel.id)
        .settingsHighlightTarget(panel.highlightID, router: app.settingsRouter)
    }
}

struct LauncherSearchCommandRow: View {
    @Bindable var app: AppModel
    let commandID: String
    var titleKey: String? = nil
    @FocusState private var focusedCommand: String?

    private var displayTitle: String {
        let raw = titleKey ?? AppModel.searchCommands.first(where: { $0.0 == commandID })?.1 ?? commandID
        return NSLocalizedString(raw, comment: "")
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        LabeledContent {
            SettingsKeywordField(
                placeholder: NSLocalizedString("触发指令", comment: ""),
                accessibilityLabel: NSLocalizedString("触发指令", comment: ""),
                identifier: "command-keyword-" + commandID,
                initialValue: app.commandKeyword(commandID),
                width: SettingsMetrics.keywordInputWidth,
                focus: $focusedCommand,
                focusValue: commandID,
                onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: commandID) },
                onReset: { app.commandCoordinator.resetLauncherKeyword(for: commandID) }
            )
            .id(commandID)
        } label: {
            HStack(spacing: 10) {
                Toggle(displayTitle, isOn: Binding(
                    get: { !app.preferences.disabledSearchCommands.contains(commandID) },
                    set: { enabled in
                        if enabled { app.preferences.disabledSearchCommands.remove(commandID) }
                        else { app.preferences.disabledSearchCommands.insert(commandID) }
                    }
                ))
                .toggleStyle(SettingsCheckboxStyle())
                .accessibilityIdentifier("search-command-enabled-" + commandID)
                LauncherFunctionIcon(kind: .searchCommand(commandID))
                    .accessibilityHidden(true)
                Text(displayTitle)
            }
        }
        .commandLinkMenu(app, .command, commandID)
        .settingsHighlightTarget("command-\(commandID)", router: app.settingsRouter)
        .task(id: router.pendingCommandEditToken) {
            guard router.pendingCommandEditID == commandID else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            focusedCommand = commandID
            router.pendingCommandEditID = nil
        }
    }
}
