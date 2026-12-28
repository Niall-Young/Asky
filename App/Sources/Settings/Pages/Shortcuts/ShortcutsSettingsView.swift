import Router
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
            SettingsTitlebarDragArea()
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
                        localRows([.settings, .typeFilter])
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

                    agentSection
                }
            }
        }
        .environment(\.isShortcutsSettingsPage, true)
    }

    var agentSection: some View {
        Section(NSLocalizedString("AI 对话", comment: "")) {
            localRows([.increaseReasoningEffort, .decreaseReasoningEffort, .closeChat])
        }
    }

    @ViewBuilder private var globalSection: some View {
        Section {
            ForEach(GlobalHotKeySlot.allCases.filter { $0.commandID == nil }) { slot in
                GlobalShortcutRow(app: app, slot: slot)
                    .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
            }
        }

        Section(L10n.text("指令与快捷键")) {
            ForEach(GlobalHotKeySlot.allCases.filter { $0.commandID != nil }) { slot in
                GlobalShortcutRow(app: app, slot: slot)
                    .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
            }
            LauncherSearchCommandRow(app: app, commandID: "menuItems")
                .settingsHighlightTarget("hotkey-global-menuSearch", router: app.settingsRouter)

            ForEach(PanelCommand.calculations) { panel in
                PanelShortcutRow(app: app, panel: panel)
            }

            let systemSettingsEnabled = app.preferences.systemSettingsEnabled
            PanelShortcutRow(app: app, panel: .systemSettings)
                .disabled(!systemSettingsEnabled)
                .opacity(systemSettingsEnabled ? 1 : 0.5)

            ForEach(PanelCommand.featurePanels + PanelCommand.calendarCommands) { panel in
                let active = app.isCommandAvailable(panel.id)
                PanelShortcutRow(app: app, panel: panel)
                    .disabled(!active)
                    .opacity(active ? 1 : 0.5)
            }
            ForEach(PanelCommand.standalone.filter { BuiltInSearchFeature.owner(of: $0.id) != nil }) { command in
                let active = app.isCommandAvailable(command.id)
                PanelShortcutRow(app: app, panel: command)
                    .disabled(!active)
                    .opacity(active ? 1 : 0.5)
            }
        }

        Section {
            SettingsNavigationRow(
                SettingsTab.systemSettings.title,
                value: app.preferences.systemSettingsEnabled
                    ? String(format: NSLocalizedString("已设 %d 项", comment: ""), app.preferences.systemSettingHotKeys.count)
                    : NSLocalizedString("已停用", comment: "")
            ) {
                app.settingsRouter.navigate(to: .tab(.systemSettings))
            }

            SettingsNavigationRow(
                NSLocalizedString("分屏指令与快捷键", comment: ""),
                value: app.preferences.windowManagementEnabled
                    ? String(format: NSLocalizedString("已设 %d 项", comment: ""), boundWindowShortcutCount)
                    : NSLocalizedString("已停用", comment: "")
            ) {
                app.settingsRouter.extensionPath.append(.windowTilingCommands)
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
    var title: String? = nil

    var body: some View {
        if let id = slot.commandID {
            LauncherSearchCommandRow(app: app, commandID: id, linkURL: slot.linkURL)
        } else {
            let coordinator = app.shortcutCoordinator
            SettingsShortcutRow(
                title: title ?? slot.localizedTitle,
                label: slot.shortcut(in: app.preferences).label,
                status: coordinator.status(for: slot),
                allowsDoubleTapModifier: true,
                onClear: slot == .voiceInput ? { coordinator.clearGlobal(slot) } : nil,
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                apply: { code, modifiers, label in
                    coordinator.applyGlobal(slot, code: code, modifiers: modifiers, label: label)
                },
                reset: {
                    coordinator.resetGlobal(slot)
                }
            )
            .commandLinkMenu(app, url: slot.linkURL)
        }
    }
}

extension GlobalHotKeySlot {
    var linkURL: URL? {
        if self == .voiceInput { return URL(string: "asky://settings/voiceInput") }
        return URL(string: "asky://" + (self == .agent ? "chat?new=1" : commandID ?? "search"))
    }

    var commandID: String? {
        switch self {
        case .clipboard: "clipboard"
        case .windowSearch: "windows"
        case .launcher, .voiceInput: nil
        case .agent: "newChat"
        }
    }
}

struct PanelShortcutRow: View {
    let app: AppModel
    let panel: PanelCommand
    var keywordWidth = SettingsMetrics.aliasInputWidth

    var body: some View {
        LauncherSearchCommandRow(app: app, commandID: panel.id, keywordWidth: keywordWidth)
            .settingsHighlightTarget(panel.highlightID, router: app.settingsRouter)
    }
}

/// Command shortcuts with factory bindings can be restored after clearing.
@MainActor
struct CommandShortcut {
    let label: String
    let status: String
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    let clear: () -> Void
    let menuItem: SettingsMoreMenuItem

    init(app: AppModel, panel: PanelCommand) {
        let coordinator = app.shortcutCoordinator
        label = panel.hotKey(in: app.preferences)?.label ?? ""
        status = coordinator.status(for: panel)
        apply = { coordinator.applyPanelHotKey(panel, code: $0, modifiers: $1, label: $2) }
        let clearShortcut = { coordinator.clearPanelHotKey(panel) }
        clear = clearShortcut
        menuItem = .action(L10n.text("清除快捷键", table: .windowManagement), icon: "delete-3",
                           disabled: label.isEmpty, clearShortcut)
    }

    func recorder(_ app: AppModel) -> some View {
        HotKeyRecorder(
            label: label, allowsPlainKey: false, allowsDoubleTapModifier: true,
            onClear: clear, onRecordingChange: { app.onHotKeyRecordingChange?($0) }, apply: apply
        )
    }

    var error: String? { status.isEmpty || status == L10n.text("已注册") ? nil : status }

    @ViewBuilder var errorMessage: some View {
        if let error {
            Text(error)
                .font(.system(size: SettingsMetrics.errorTextSize))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }

    static func launcher(_ app: AppModel, commandID: String) -> CommandShortcut {
        if let panel = PanelCommand.launcherCommands.first(where: { $0.id == commandID }) {
            return CommandShortcut(app: app, panel: panel)
        }
        return CommandShortcut(app: app, commandID: commandID)
    }

    private init(app: AppModel, commandID: String) {
        let coordinator = app.shortcutCoordinator
        if let slot = GlobalHotKeySlot.allCases.first(where: { $0.commandID == commandID }) {
            label = slot.shortcut(in: app.preferences).label
            status = coordinator.status(for: slot)
            apply = { coordinator.applyGlobal(slot, code: $0, modifiers: $1, label: $2) }
            clear = { coordinator.clearGlobal(slot) }
            menuItem = .action(L10n.text("恢复默认快捷键"), icon: "arrow.counterclockwise") {
                switch coordinator.resetGlobal(slot) {
                case .accepted: app.settingsToast.showSuccess(L10n.text("已恢复默认"))
                case .rejected(let message): app.settingsToast.showError(message)
                }
            }
            return
        }

        precondition(commandID == "menuItems")
        label = app.preferences.menuSearchHotKey?.label ?? ""
        status = app.menuSearchHotKeyStatus
        apply = { coordinator.applyMenuSearchHotKey(code: $0, modifiers: $1, label: $2) }
        let clearShortcut = coordinator.clearMenuSearchHotKey
        clear = clearShortcut
        menuItem = .action(L10n.text("清除快捷键", table: .windowManagement), icon: "delete-3",
                           disabled: label.isEmpty, clearShortcut)
    }
}

struct LauncherSearchCommandRow: View {
    @Bindable var app: AppModel
    let commandID: String
    var keywordWidth = SettingsMetrics.aliasInputWidth
    var titleKey: String? = nil
    var builtIn = false
    var linkURL: URL? = nil
    var focus: FocusState<String?>.Binding? = nil
    @FocusState private var localFocus: String?
    @State private var keywordError: String?
    @State private var resetRequest = 0
    @Environment(\.isShortcutsSettingsPage) private var shortcutsPage
    @Environment(\.settingsPreparation) private var preparation

    private var displayTitle: String {
        L10n.text(titleKey ?? AppModel.searchCommands.first(where: { $0.0 == commandID })?.1 ?? commandID)
    }

    private var enabled: Binding<Bool> {
        let key = builtIn ? \SettingsPreferences.disabledBuiltInCommands : \SettingsPreferences.disabledSearchCommands
        return Binding(
            get: { !app.preferences[keyPath: key].contains(commandID) },
            set: { value in
                if value { app.preferences[keyPath: key].remove(commandID) }
                else { app.preferences[keyPath: key].insert(commandID) }
            }
        )
    }

    private func menuItems(for shortcut: CommandShortcut) -> [SettingsMoreMenuItem] {
        [
            .action(L10n.text("恢复默认指令"), icon: "arrow.counterclockwise") { resetRequest += 1 },
            shortcut.menuItem
        ]
    }

    private var keywordField: some View {
        SettingsAliasField(
            placeholder: L10n.text("别名"),
            accessibilityLabel: displayTitle + " " + L10n.text("别名"),
            identifier: commandID == "clipboard" ? "clipboard-launcher-command-keyword" : "command-keyword-" + commandID,
            initialValue: app.commandKeyword(commandID),
            width: keywordWidth,
            onErrorChange: { keywordError = $0 },
            resetRequest: resetRequest,
            focus: focus ?? $localFocus,
            focusValue: commandID,
            onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: commandID) },
            onReset: { app.commandCoordinator.resetLauncherKeyword(for: commandID) }
        )
        .id(commandID)
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        let shortcut = CommandShortcut.launcher(app, commandID: commandID)
        let checkboxID = builtIn ? "command-enabled-" : "search-command-enabled-"
        VStack(alignment: .leading, spacing: 4) {
            SettingsCommandRow(title: displayTitle, actions: shortcutsPage ? menuItems(for: shortcut) : [],
                               editing: (focus ?? $localFocus).wrappedValue == commandID) {
                Group {
                    if builtIn {
                        CommandIcon(keyword: commandID)
                    } else {
                        LauncherFunctionIcon(kind: .searchCommand(commandID))
                    }
                }
                .settingsListIcon()
                Text(displayTitle)
                    .lineLimit(1)
                    .help(displayTitle)
            } controls: {
                keywordField
                shortcut.recorder(app)
            } checkbox: {
                Toggle(displayTitle, isOn: enabled)
                    .toggleStyle(SettingsCheckboxStyle())
                    .accessibilityIdentifier(commandID == "clipboard" ? "clipboard-launcher-command-enabled" : checkboxID + commandID)
            }
            if let keywordError {
                Text(keywordError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .fixedSize(horizontal: false, vertical: true)
            }
            shortcut.errorMessage
        }
        .commandLinkMenu(app, url: linkURL ?? AskyCommandLink(.command, commandID).url)
        .settingsHighlightTarget(commandID == "clipboard" ? "clipboard-launcher-command" : "command-" + commandID,
                                 router: app.settingsRouter)
        .task(id: router.pendingCommandEditToken) {
            // An offscreen editor can only accept focus after its row has mounted.
            guard preparation == .visible, router.pendingCommandEditID == commandID else { return }
            await Task.yield()
            guard !Task.isCancelled, router.pendingCommandEditID == commandID else { return }
            (focus ?? $localFocus).wrappedValue = commandID
            router.pendingCommandEditID = nil
        }
    }
}
