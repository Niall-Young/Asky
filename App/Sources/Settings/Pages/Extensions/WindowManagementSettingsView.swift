import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Level 1 subpage: Window Management master switches, options, shortcut presets, and entry to the tiling commands subpage.
struct WindowManagementSettingsView: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var chosenPreset = ""
    @State private var accessibilityState: PermissionState?
    @State private var captureDialogPresented = false
    @State private var editorDialogPresented = false
    @State private var editingRoom: WindowRoom?
    @State private var lastHandledCaptureNonce: UInt64 = 0
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { app.preferences.windowManagementEnabled }

    private var matchingPreset: WindowShortcutPreset? {
        WindowShortcutPreset.matching(app.preferences.windowShortcutSpecs)
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: SettingsExtensionID.windows.title, onBack: onBack)
        } content: {
            SettingsForm {
                Section {
                    Toggle(isOn: $app.preferences.windowManagementEnabled) {
                        SettingsRowLabel(
                            title: NSLocalizedString("启用窗口分屏", comment: ""),
                            subtitle: NSLocalizedString("操作当前活跃窗口，需要辅助功能权限", comment: "")
                        )
                    }
                    .accessibilityIdentifier("window-management-enabled")

                    if let state = accessibilityState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: NSLocalizedString("需要辅助功能权限", comment: ""),
                                subtitle: NSLocalizedString("尚未授予辅助功能权限，分屏操作无法生效", comment: "")
                            )
                            Spacer(minLength: 12)
                            SettingsButton(NSLocalizedString("去授权", comment: "")) {
                                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                            }
                        }
                    }

                    Toggle(isOn: $app.preferences.windowManagementShowInLauncher) {
                        SettingsRowLabel(
                            title: NSLocalizedString("在启动器中显示分屏与场景指令", comment: ""),
                            subtitle: NSLocalizedString("开启后可在快速搜索中按名称或拼音触发分屏操作与多窗口场景", comment: "")
                        )
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                }

                WindowRoomsSection(
                    app: app,
                    enabled: enabled,
                    onCaptureNew: { captureDialogPresented = true },
                    onCreateManual: {
                        editingRoom = nil
                        editorDialogPresented = true
                    },
                    onEdit: { room in
                        editingRoom = room
                        editorDialogPresented = true
                    },
                    onRestore: { room in
                        Task { await restoreRoomFromSettings(room) }
                    },
                    onDelete: { room in
                        Task { await confirmDeleteRoom(room) }
                    }
                )

                Section(NSLocalizedString("分屏指令与快捷键", comment: "")) {
                    SettingsNavigationRow(
                        NSLocalizedString("分屏指令与快捷键", comment: ""),
                        subtitle: NSLocalizedString("配置每项分屏指令的启用状态、别名与快捷键", comment: ""),
                        value: String(format: NSLocalizedString("已设 %d 项", comment: ""), app.preferences.windowCommandHotKeys.count)
                    ) {
                        app.settingsRouter.extensionPath.append(.windowTilingCommands)
                    }
                    .accessibilityIdentifier("window-management-commands-entry")

                    LabeledContent {
                        HStack(spacing: 8) {
                            SettingsChoice(
                                selection: $chosenPreset,
                                options: [("", NSLocalizedString("选择预设…", comment: ""))]
                                    + WindowShortcutPreset.allCases.map { ($0.rawValue, $0.title) }
                            )
                            SettingsButton(NSLocalizedString("套用", comment: "")) {
                                guard let preset = WindowShortcutPreset(rawValue: chosenPreset) else { return }
                                Task { await applyPreset(preset) }
                            }
                            .disabled(
                                chosenPreset.isEmpty
                                    || WindowShortcutPreset(rawValue: chosenPreset) == matchingPreset
                            )
                            if !app.preferences.windowCommandHotKeys.isEmpty {
                                SettingsButton(NSLocalizedString("清空", comment: "")) {
                                    Task { await confirmClearAllShortcuts() }
                                }
                            }
                        }
                    } label: {
                        SettingsRowLabel(
                            title: NSLocalizedString("快捷键预设", comment: ""),
                            subtitle: NSLocalizedString("填入常用窗口管理工具的默认快捷键，其余指令保持不变", comment: "")
                        )
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)

                Section(NSLocalizedString("选项", comment: "")) {
                    LabeledContent {
                        SettingsChoice(
                            selection: Binding(
                                get: { app.preferences.windowCycleMode.rawValue },
                                set: {
                                    if let mode = WindowCycleMode(rawValue: $0) {
                                        app.preferences.windowCycleMode = mode
                                    }
                                }
                            ),
                            options: WindowCycleMode.allCases.map { ($0.rawValue, NSLocalizedString($0.titleKey, comment: "")) }
                        ).fixedSize()
                    } label: {
                        SettingsRowLabel(
                            title: NSLocalizedString("重复触发循环", comment: ""),
                            subtitle: NSLocalizedString(app.preferences.windowCycleMode.detailKey, comment: "")
                        )
                    }
                    .settingsHighlightTarget("windows-options", router: app.settingsRouter)

                    LabeledContent {
                        HStack(spacing: 8) {
                            Text("\(app.preferences.windowGap) pt")
                                .monospacedDigit()
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            Stepper(
                                NSLocalizedString("窗口间距", comment: ""),
                                value: $app.preferences.windowGap,
                                in: WindowTilingEngine.gapRange,
                                step: 2
                            )
                            .labelsHidden()
                        }
                    } label: {
                        SettingsRowLabel(
                            title: NSLocalizedString("窗口间距", comment: ""),
                            subtitle: NSLocalizedString("分屏窗口之间与屏幕边缘的留白", comment: "")
                        )
                    }

                    Toggle(isOn: $app.preferences.windowWrapsDisplays) {
                        SettingsRowLabel(
                            title: NSLocalizedString("跨屏循环", comment: ""),
                            subtitle: NSLocalizedString("移动到最后一块屏幕后回到第一块", comment: "")
                        )
                    }

                    Toggle(isOn: $app.preferences.windowKeepsProportions) {
                        SettingsRowLabel(
                            title: NSLocalizedString("跨屏保持比例", comment: ""),
                            subtitle: NSLocalizedString("关闭后跨屏移动将保持窗口原有像素尺寸", comment: "")
                        )
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
            }
        }
        .settingsDialog(isPresented: captureDialogPresented) {
            WindowRoomCaptureDialog(
                app: app,
                onSave: { room in
                    app.preferences.upsertWindowRoom(room)
                    captureDialogPresented = false
                    app.settingsToast.showSuccess(
                        String(format: NSLocalizedString("已保存场景「%@」", comment: ""), room.name)
                    )
                },
                close: { captureDialogPresented = false }
            )
        }
        .settingsDialog(isPresented: editorDialogPresented) {
            WindowRoomEditorDialog(
                app: app,
                initial: editingRoom,
                onSave: { room in
                    app.preferences.upsertWindowRoom(room)
                    editorDialogPresented = false
                    app.settingsToast.showSuccess(
                        String(format: NSLocalizedString("已保存场景「%@」", comment: ""), room.name)
                    )
                },
                close: { editorDialogPresented = false }
            )
        }
        .task {
            if let current = matchingPreset { chosenPreset = current.rawValue }
            await refreshAccessibility()
            consumePendingCaptureIfNeeded()
        }
        .onChange(of: app.pendingWindowRoomCaptureNonce) { _, _ in
            consumePendingCaptureIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAccessibility() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await refreshAccessibility() }
        }
    }

    private func consumePendingCaptureIfNeeded() {
        let nonce = app.pendingWindowRoomCaptureNonce
        guard nonce != 0, nonce != lastHandledCaptureNonce else { return }
        lastHandledCaptureNonce = nonce
        if enabled {
            captureDialogPresented = true
        }
    }

    private func restoreRoomFromSettings(_ room: WindowRoom) async {
        do {
            let report = try await ToolService.restoreWindowRoom(room, options: app.preferences.windowTilingOptions)
            let message = WindowRoomHUD.summaryMessage(for: report)
            if report.hasWarnings {
                app.settingsToast.show(message, kind: .neutral)
            } else {
                app.settingsToast.showSuccess(message)
            }
        } catch WindowSearchError.accessibility {
            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
        } catch {
            app.settingsToast.showError(
                String(format: NSLocalizedString("无法恢复场景「%@」", comment: ""), room.name)
            )
        }
    }

    private func confirmDeleteRoom(_ room: WindowRoom) async {
        let alert = AppDialog.make()
        alert.messageText = String(format: NSLocalizedString("删除场景「%@」？", comment: ""), room.name)
        alert.informativeText = NSLocalizedString("删除后无法恢复，场景关联的全局快捷键也会同时解除", comment: "")
        let confirm = alert.addButton(withTitle: NSLocalizedString("删除", comment: ""))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = "\r"
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        app.preferences.removeWindowRoom(id: room.id)
        app.windowRoomHotKeyErrors.removeValue(forKey: room.id)
        app.settingsToast.showSuccess(
            String(format: NSLocalizedString("已删除场景「%@」", comment: ""), room.name)
        )
    }

    private func refreshAccessibility() async {
        accessibilityState = await SystemPermissions.state(.accessibility)
    }

    private func applyPreset(_ preset: WindowShortcutPreset) async {
        let plan = WindowShortcutPresetPlan(preset: preset, current: app.preferences.windowShortcutSpecs)
        guard !plan.assignments.isEmpty || !plan.displaced.isEmpty else { return }

        if !plan.overwritten.isEmpty {
            let alert = AppDialog.make()
            alert.messageText = String(format: NSLocalizedString("套用「%@」快捷键预设？", comment: ""), preset.title)
            alert.informativeText = String(
                format: NSLocalizedString("将替换 %d 项已设置的分屏快捷键，其余未包含的指令保持不变", comment: ""),
                plan.overwritten.count
            )
            let confirm = alert.addButton(withTitle: NSLocalizedString("套用", comment: ""))
            confirm.keyEquivalent = "\r"
            alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
            guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        }

        let skippedCount = app.shortcutCoordinator.applyWindowPresetPlan(plan)
        if skippedCount > 0 {
            app.settingsToast.showSuccess(
                String(format: NSLocalizedString("已套用预设，跳过 %d 项与主快捷键冲突的绑定", comment: ""), skippedCount)
            )
        } else {
            app.settingsToast.showSuccess(
                String(format: NSLocalizedString("已套用「%@」快捷键预设", comment: ""), preset.title)
            )
        }
    }

    private func confirmClearAllShortcuts() async {
        let alert = AppDialog.make()
        alert.messageText = NSLocalizedString("清空全部分屏快捷键？", comment: "")
        alert.informativeText = NSLocalizedString("清空后仍可在启动器中搜索并执行分屏指令", comment: "")
        let confirm = alert.addButton(withTitle: NSLocalizedString("清空", comment: ""))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = "\r"
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        app.shortcutCoordinator.clearAllWindowHotKeys()
        chosenPreset = ""
        app.settingsToast.showSuccess(NSLocalizedString("已清空全部分屏快捷键", comment: ""))
    }
}

/// Level 2 subpage: Dedicated searchable table of all 20+ window tiling commands, aliases, and global shortcuts.
struct WindowTilingCommandsSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: WindowTilingCommandID?

    private var enabled: Bool { app.preferences.windowManagementEnabled }

    private var filteredGroups: [(group: WindowTilingCommandGroup, commands: [WindowTilingCommand])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return WindowTilingCatalog.grouped() }
        return WindowTilingCatalog.grouped().compactMap { section in
            let matches = section.commands.filter { cmd in
                let localized = NSLocalizedString(cmd.titleKey, comment: "")
                let alias = app.preferences.windowCommandAlias(cmd.id)
                return cmd.titleKey.localizedStandardContains(term)
                    || localized.localizedStandardContains(term)
                    || cmd.englishTitle.localizedStandardContains(term)
                    || alias.localizedStandardContains(term)
                    || PinyinMatcher.matches(term, in: cmd.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: NSLocalizedString("分屏指令与快捷键", comment: ""), onBack: onBack)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm {
                    SettingsToolbarBar(
                        query: $query,
                        focus: $searchFocused,
                        placeholder: "搜索分屏指令或名称",
                        searchIdentifier: "window-command-search",
                        searchWidth: SettingsMetrics.searchFieldWidth
                    ) {
                        if !enabled {
                            SettingsStatusBadge(title: NSLocalizedString("窗口分屏已停用", comment: ""), tone: .warning)
                        }
                    }
                } content: {
                    if filteredGroups.isEmpty {
                        Section {
                            Text(NSLocalizedString("未找到匹配的分屏指令", comment: ""))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    } else {
                        ForEach(filteredGroups, id: \.group) { section in
                            Section(NSLocalizedString(section.group.titleKey, comment: "")) {
                                ForEach(section.commands) { command in
                                    WindowCommandSettingsRow(
                                        app: app,
                                        command: command,
                                        featureEnabled: enabled,
                                        showsInLauncher: app.preferences.windowManagementShowInLauncher,
                                        aliasFocus: $focusedAlias
                                    )
                                    .settingsHighlightTarget("window-cmd-\(command.id.rawValue)", router: app.settingsRouter)
                                }
                            }
                            .disabled(!enabled)
                            .opacity(enabled ? 1 : 0.5)
                        }
                    }
                }
                .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
                    if let target = app.settingsRouter.highlightTargetID {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }
}

struct WindowCommandSettingsRow: View {
    @Bindable var app: AppModel
    let command: WindowTilingCommand
    let featureEnabled: Bool
    let showsInLauncher: Bool
    var aliasFocus: FocusState<WindowTilingCommandID?>.Binding

    private var isVisible: Bool { app.preferences.isWindowCommandVisibleInLauncher(command.id) }
    private var shortcut: LauncherActionShortcut? { app.preferences.windowHotKey(for: command.id) }
    private var registrationError: String? { app.windowCommandHotKeyErrors[command.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle(NSLocalizedString(command.titleKey, comment: ""), isOn: Binding(
                    get: { isVisible },
                    set: { visible in
                        if visible { app.preferences.disabledWindowCommands.remove(command.id.rawValue) }
                        else { app.preferences.disabledWindowCommands.insert(command.id.rawValue) }
                    }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!featureEnabled || !showsInLauncher)
                .help(NSLocalizedString("在启动器中显示此指令", comment: ""))
                .accessibilityIdentifier("window-command-visible-" + command.id.rawValue)

                LauncherFunctionIcon(kind: .windowTiling(command.sfSymbol))
                    .accessibilityHidden(true)

                Text(NSLocalizedString(command.titleKey, comment: ""))
                    .lineLimit(1)

                Spacer(minLength: 12)

                WindowCommandAliasField(
                    app: app,
                    commandID: command.id,
                    focus: aliasFocus
                )
                .disabled(!featureEnabled || !showsInLauncher || !isVisible)
                .opacity((featureEnabled && showsInLauncher && isVisible) ? 1 : 0.45)

                HotKeyRecorder(
                    label: shortcut?.label ?? "",
                    allowsPlainKey: false,
                    allowsDoubleTapModifier: false,
                    placeholder: NSLocalizedString("未设置", comment: ""),
                    onClear: { app.shortcutCoordinator.clearWindowCommand(command.id) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applyWindowCommand(command.id, code: code, modifiers: modifiers, label: label)
                    }
                )
                .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)

                if shortcut != nil {
                    SettingsIconButton(systemImage: "xmark") {
                        app.shortcutCoordinator.clearWindowCommand(command.id)
                    }
                    .help(NSLocalizedString("清除快捷键", comment: ""))
                    .accessibilityLabel(NSLocalizedString("清除快捷键", comment: ""))
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
            }

            if let registrationError, !registrationError.isEmpty {
                Text(registrationError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .padding(.leading, 34)
            }
        }
    }
}

private struct WindowCommandAliasField: View {
    @Bindable var app: AppModel
    let commandID: WindowTilingCommandID
    var focus: FocusState<WindowTilingCommandID?>.Binding
    @State private var draft = ""
    @Environment(\.colorScheme) private var scheme

    private var focused: Bool { focus.wrappedValue == commandID }

    var body: some View {
        TextField(NSLocalizedString("别名", comment: ""), text: $draft)
            .labelsHidden()
            .accessibilityLabel(NSLocalizedString("别名", comment: ""))
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, design: .monospaced))
            .focused(focus, equals: commandID)
            .settingsInputSurface(scheme: scheme, focused: focused)
            .frame(width: SettingsMetrics.keywordInputWidth)
            .onSubmit(commit)
            .onAppear { draft = app.preferences.windowCommandAlias(commandID) }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            app.preferences.windowCommandAliases.removeValue(forKey: commandID.rawValue)
        } else {
            app.preferences.windowCommandAliases[commandID.rawValue] = trimmed
        }
        draft = trimmed
    }
}
