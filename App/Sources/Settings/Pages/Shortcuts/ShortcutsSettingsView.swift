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

                    Section(NSLocalizedString("AI 对话", comment: "")) {
                        localRows([.closeChat])
                    }
                }
            }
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
                if let id = slot.commandID {
                    LauncherSearchCommandRow(app: app, commandID: id, linkURL: URL(string: "asky://" + id))
                        .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
                }
            }
            LauncherSearchCommandRow(app: app, commandID: "menuItems")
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
        slot.commandID ?? (slot == .launcher ? "search" : "chat")
    }
}

private extension GlobalHotKeySlot {
    var commandID: String? {
        switch self {
        case .clipboard: "clipboard"
        case .windowSearch: "windows"
        case .launcher, .agent: nil
        }
    }
}

struct PanelShortcutRow: View {
    let app: AppModel
    let panel: PanelCommand

    var body: some View {
        LauncherSearchCommandRow(app: app, commandID: panel.id)
            .settingsHighlightTarget(panel.highlightID, router: app.settingsRouter)
    }
}

/// A command can use a required global shortcut or an optional panel/menu shortcut.
@MainActor
private struct CommandShortcut {
    let label: String
    let status: String
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    let clear: (() -> Void)?
    let menuItem: SettingsMoreMenuItem

    init?(app: AppModel, commandID: String) {
        let coordinator = app.shortcutCoordinator
        if let slot = GlobalHotKeySlot.allCases.first(where: { $0.commandID == commandID }) {
            label = slot.shortcut(in: app.preferences).label
            status = coordinator.status(for: slot)
            apply = { coordinator.applyGlobal(slot, code: $0, modifiers: $1, label: $2) }
            clear = nil
            menuItem = .action(L10n.text("恢复默认快捷键"), icon: "arrow.uturn.backward") {
                switch coordinator.resetGlobal(slot) {
                case .accepted: app.settingsToast.showSuccess(L10n.text("已恢复默认"))
                case .rejected(let message): app.settingsToast.showError(message)
                }
            }
            return
        }

        let clearShortcut: () -> Void
        if commandID == "menuItems" {
            label = app.preferences.menuSearchHotKey?.label ?? ""
            status = app.menuSearchHotKeyStatus
            apply = { coordinator.applyMenuSearchHotKey(code: $0, modifiers: $1, label: $2) }
            clearShortcut = coordinator.clearMenuSearchHotKey
        } else if let panel = PanelCommand.allCases.first(where: { $0.id == commandID }) {
            label = panel.hotKey(in: app.preferences)?.label ?? ""
            status = coordinator.status(for: panel)
            apply = { coordinator.applyPanelHotKey(panel, code: $0, modifiers: $1, label: $2) }
            clearShortcut = { coordinator.clearPanelHotKey(panel) }
        } else {
            return nil
        }
        clear = clearShortcut
        menuItem = .action(L10n.text("清除快捷键", table: .windowManagement), icon: "xmark",
                           disabled: label.isEmpty, clearShortcut)
    }
}

struct LauncherSearchCommandRow: View {
    @Bindable var app: AppModel
    let commandID: String
    var titleKey: String? = nil
    var builtIn = false
    var linkURL: URL? = nil
    var focus: FocusState<String?>.Binding? = nil
    @FocusState private var localFocus: String?
    @FocusState private var menuFocused: Bool
    @State private var keywordError: String?
    @State private var resetRequest = 0
    @State private var hovered = false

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

    private func menuItems(for shortcut: CommandShortcut?) -> [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = [
            .action(L10n.text("恢复默认指令"), icon: "arrow.uturn.backward") { resetRequest += 1 }
        ]
        if let shortcut { items.append(shortcut.menuItem) }
        return items
    }

    private var keywordField: some View {
        SettingsKeywordField(
            placeholder: L10n.text("触发指令"),
            accessibilityLabel: displayTitle + " " + L10n.text("触发指令"),
            identifier: commandID == "clipboard" ? "clipboard-launcher-command-keyword" : "command-keyword-" + commandID,
            initialValue: app.commandKeyword(commandID),
            width: SettingsMetrics.keywordInputWidth,
            onErrorChange: { keywordError = $0 },
            showsReset: false,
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
        let shortcut = builtIn ? nil : CommandShortcut(app: app, commandID: commandID)
        let checkboxID = builtIn ? "command-enabled-" : "search-command-enabled-"
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Group {
                    if builtIn {
                        CommandIcon(keyword: commandID)
                    } else {
                        LauncherFunctionIcon(kind: .searchCommand(commandID))
                    }
                }
                .accessibilityHidden(true)
                Text(displayTitle)
                    .lineLimit(1)
                    .help(displayTitle)
                    .padding(.leading, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SettingsMoreMenu(items: menuItems(for: shortcut))
                    .focused($menuFocused)
                    .accessibilityLabel(L10n.text("更多操作") + " " + displayTitle)
                    .help(L10n.text("更多操作"))
                    .opacity(hovered || menuFocused || (focus ?? $localFocus).wrappedValue == commandID ? 1 : 0)
                keywordField.modifier(CommandFieldHover())
                if let shortcut {
                    HotKeyRecorder(
                        label: shortcut.label,
                        allowsPlainKey: false,
                        allowsDoubleTapModifier: true,
                        inline: true,
                        placeholder: L10n.text("录制快捷键"),
                        onClear: shortcut.clear,
                        onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                        apply: shortcut.apply
                    )
                    .modifier(CommandFieldHover())
                } else {
                    Color.clear.frame(width: SettingsMetrics.commandShortcutWidth, height: 1)
                }
                Toggle(displayTitle, isOn: enabled)
                    .toggleStyle(CommandCheckboxStyle())
                    .accessibilityIdentifier(commandID == "clipboard" ? "clipboard-launcher-command-enabled" : checkboxID + commandID)
            }
            if let keywordError {
                Text(keywordError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status = shortcut?.status, !status.isEmpty, status != L10n.text("已注册") {
                Text(status)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
        .environment(\.settingsInputStyle, .borderlessSolid)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .commandLinkMenu(app, url: linkURL ?? AskyCommandLink(.command, commandID).url)
        .settingsHighlightTarget(commandID == "clipboard" ? "clipboard-launcher-command" : "command-" + commandID,
                                 router: app.settingsRouter)
        .task(id: router.pendingCommandEditToken) {
            guard focus == nil, router.pendingCommandEditID == commandID else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            localFocus = commandID
            router.pendingCommandEditID = nil
        }
        .compactCommandRow()
    }
}

private struct CommandFieldHover: ViewModifier {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .environment(\.settingsInputFill, hovered ? SolidWindowPalette.settingsInputBackground(scheme) : .clear)
            .onHover { hovered = $0 }
    }
}

private struct CommandCheckboxStyle: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
                .frame(width: 16, height: 16)
                .overlay {
                    if configuration.isOn {
                        Image(mingCute: "checkmark", size: 12).foregroundStyle(ThemeColor.kText)
                    }
                }
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .padding(.trailing, -6)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}
