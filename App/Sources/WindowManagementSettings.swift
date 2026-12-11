import AppKit
import SwiftUI
import Contracts
import Theme
import ToolService

struct WindowManagementSettings: View {
    @Bindable var app: AppModel
    @State private var query = ""
    @State private var chosenPreset = ""
    @State private var accessibilityState: PermissionState?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: WindowTilingCommandID?
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { app.preferences.windowManagementEnabled }

    private var matchingPreset: WindowShortcutPreset? {
        WindowShortcutPreset.matching(app.preferences.windowShortcutSpecs)
    }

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
        SettingsForm {
            Section {
                Toggle(isOn: $app.preferences.windowManagementEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("启用窗口分屏", comment: ""))
                        Text(NSLocalizedString("操作当前活跃窗口，需要辅助功能权限", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("window-management-enabled")

                if let state = accessibilityState, state != .authorized {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(NSLocalizedString("需要辅助功能权限", comment: ""))
                            Text(NSLocalizedString("尚未授予辅助功能权限，分屏操作无法生效", comment: ""))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        SettingsButton(NSLocalizedString("去授权", comment: "")) {
                            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                        }
                    }
                }

                Toggle(isOn: $app.preferences.windowManagementShowInLauncher) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("在启动器中显示分屏指令", comment: ""))
                        Text(NSLocalizedString("开启后可在快速搜索中按名称或拼音触发分屏操作", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
            }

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
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("重复触发循环", comment: ""))
                        Text(NSLocalizedString(app.preferences.windowCycleMode.detailKey, comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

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
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("窗口间距", comment: ""))
                        Text(NSLocalizedString("分屏窗口之间与屏幕边缘的留白", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle(isOn: $app.preferences.windowWrapsDisplays) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("跨屏循环", comment: ""))
                        Text(NSLocalizedString("移动到最后一块屏幕后回到第一块", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle(isOn: $app.preferences.windowKeepsProportions) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("跨屏保持比例", comment: ""))
                        Text(NSLocalizedString("关闭后跨屏移动将保持窗口原有像素尺寸", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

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
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NSLocalizedString("快捷键预设", comment: ""))
                        Text(NSLocalizedString("填入常用窗口管理工具的默认快捷键，其余指令保持不变", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)

            Section {
                SettingsSearchField(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索分屏指令或名称",
                    identifier: "window-command-search"
                )
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)

            if filteredGroups.isEmpty {
                Section {
                    Text(NSLocalizedString("未找到匹配的分屏指令", comment: ""))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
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
                        }
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                }
            }
        }
        .task {
            if let current = matchingPreset { chosenPreset = current.rawValue }
            await refreshAccessibility()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAccessibility() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await refreshAccessibility() }
        }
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

        let mainGlobals: [(UInt32, UInt32)] = [
            (app.preferences.hotKeyCode, app.preferences.hotKeyModifiers),
            (app.preferences.windowSearchHotKeyCode, app.preferences.windowSearchHotKeyModifiers),
            (app.preferences.clipboardHotKeyCode, app.preferences.clipboardHotKeyModifiers),
            (app.preferences.agentHotKeyCode, app.preferences.agentHotKeyModifiers),
        ]

        var updated = app.preferences.windowCommandHotKeys
        for displaced in plan.displaced {
            updated.removeValue(forKey: displaced.rawValue)
        }
        var skippedCount = 0
        for (command, spec) in plan.assignments {
            if mainGlobals.contains(where: { $0.0 == spec.code && $0.1 == spec.modifiers }) {
                skippedCount += 1
                continue
            }
            updated[command.rawValue] = LauncherActionShortcut(code: spec.code, modifiers: spec.modifiers, label: spec.label)
        }
        app.preferences.windowCommandHotKeys = updated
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
        app.preferences.windowCommandHotKeys = [:]
        chosenPreset = ""
        app.settingsToast.showSuccess(NSLocalizedString("已清空全部分屏快捷键", comment: ""))
    }
}

private struct WindowCommandSettingsRow: View {
    @Bindable var app: AppModel
    let command: WindowTilingCommand
    let featureEnabled: Bool
    let showsInLauncher: Bool
    var aliasFocus: FocusState<WindowTilingCommandID?>.Binding
    @State private var clearHovered = false
    @Environment(\.colorScheme) private var scheme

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
                    onClear: { clearShortcut() },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        applyShortcut(code: code, modifiers: modifiers, label: label)
                    }
                )
                .frame(width: 172, height: 32)

                if shortcut != nil {
                    Button {
                        clearShortcut()
                    } label: {
                        Image(mingCute: "xmark", size: 12)
                            .foregroundStyle(ThemeColor.kIconSubtle)
                            .frame(width: 24, height: 24)
                            .background(
                                Circle().fill(
                                    clearHovered ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear
                                )
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.pressless)
                    .onHover { clearHovered = $0 }
                    .help(NSLocalizedString("清除快捷键", comment: ""))
                    .accessibilityLabel(NSLocalizedString("清除快捷键", comment: ""))
                } else {
                    Color.clear.frame(width: 24, height: 24)
                }
            }

            if let registrationError, !registrationError.isEmpty {
                Text(registrationError)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .padding(.leading, 34)
            }
        }
    }

    private func applyShortcut(code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = app.preferences.conflictingTitle(forWindowCommand: command.id, code: code, modifiers: modifiers) {
            return .rejected(String(format: NSLocalizedString("与「%@」冲突", comment: ""), conflict))
        }
        guard app.onWindowCommandHotKeyChange?(command.id, code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.windowCommandHotKeys[command.id.rawValue] = LauncherActionShortcut(
            code: code,
            modifiers: modifiers,
            label: label
        )
        return .accepted
    }

    private func clearShortcut() {
        app.preferences.windowCommandHotKeys.removeValue(forKey: command.id.rawValue)
        app.windowCommandHotKeyErrors.removeValue(forKey: command.id)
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
            .font(.system(size: 13, design: .monospaced))
            .focused(focus, equals: commandID)
            .settingsInputSurface(scheme: scheme, focused: focused)
            .frame(width: 72)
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
