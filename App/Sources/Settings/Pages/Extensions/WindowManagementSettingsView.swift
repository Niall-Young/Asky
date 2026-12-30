import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Window Management settings and entry to tiling commands.
struct WindowManagementSettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.settingsPreparation) private var preparation

    private var enabled: Bool { app.preferences.windowManagementEnabled }

    var body: some View {
        SettingsPageScaffold(tab: .windows) {
            SettingsForm {
                Section {
                    WindowManagementSwitches(app: app)
                }

                SettingsSection(L10n.text("系统权限")) {
                    FeaturePermissionRow(permission: .accessibility, toast: app.settingsToast,
                                         model: app.permissionSettings)
                }

                if preparation != .firstRows {
                    SettingsSection(L10n.text("指令与快捷键")) {
                        PanelShortcutRow(app: app, panel: .windowManagement)
                            .disabled(!enabled)
                            .opacity(enabled ? 1 : 0.5)
                        LauncherSearchCommandRow(app: app, commandID: "windows")
                    }
                }
                if preparation == .complete || preparation == .visible {
                    options
                }
            }
        }
    }

    @ViewBuilder private var options: some View {
        Section {
            SettingsNavigationRow(
                L10n.text("多窗口场景"),
                value: L10n.format("%d 项", app.preferences.windowRooms.count),
                action: { app.settingsRouter.extensionPath.append(.windowRooms) }
            ) {
                LauncherFunctionIcon(kind: .windowRoom())
                    .settingsListIcon()
            }
            .accessibilityIdentifier("window-management-rooms-entry")
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)

        SettingsSection(L10n.text("分屏指令与快捷键", table: .windowManagement), rowsEnabled: enabled) {
            SettingsNavigationRow(
                L10n.text("配置分屏指令与快捷键"),
                value: L10n.format("已设 %d 项", app.preferences.windowCommandHotKeys.count)
            ) {
                app.settingsRouter.extensionPath.append(.windowTilingCommands)
            }
            .accessibilityIdentifier("window-management-commands-entry")

            WindowShortcutPresetRow(app: app)
        }

        SettingsSection(L10n.text("选项"), rowsEnabled: enabled) {
            WindowRepeatRow(app: app)

            LabeledContent(L10n.text("窗口间距", table: .windowManagement)) {
                HStack(spacing: 8) {
                    Text("\(app.preferences.windowGap) pt")
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    Stepper(
                        L10n.text("窗口间距", table: .windowManagement),
                        value: $app.preferences.windowGap,
                        in: WindowTilingEngine.gapRange,
                        step: 2
                    )
                    .labelsHidden()
                }
            }
            .settingsHighlightTarget("windows-options", router: app.settingsRouter)

            Toggle(L10n.text("切换显示器时首尾环绕", table: .windowManagement), isOn: $app.preferences.windowWrapsDisplays)

            Toggle(L10n.text("跨屏保持比例", table: .windowManagement), isOn: $app.preferences.windowKeepsProportions)
        }
    }
}

struct WindowManagementSwitches: View {
    @Bindable var app: AppModel

    var body: some View {
        WindowManagementEnabledRow(isOn: $app.preferences.windowManagementEnabled)
        Group {
            Toggle(L10n.text("拖拽窗口贴边自动分屏", table: .windowManagement),
                   isOn: $app.preferences.windowDragSnapEnabled)
                .accessibilityIdentifier("window-drag-snap")
                .settingsHighlightTarget("window-drag-snap", router: app.settingsRouter)
            Toggle(
                NSLocalizedString("在启动器中显示分屏与场景指令", comment: ""),
                isOn: $app.preferences.windowManagementShowInLauncher
            )
        }
        .toggleStyle(.settingsSwitch)
        .disabled(!app.preferences.windowManagementEnabled)
        .opacity(app.preferences.windowManagementEnabled ? 1 : 0.5)
    }
}

private struct WindowManagementEnabledRow: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle(L10n.text("启用窗口分屏", table: .windowManagement), isOn: $isOn)
            .toggleStyle(.settingsSwitch)
            .accessibilityIdentifier("window-management-enabled")
    }
}

private struct WindowRepeatRow: View {
    @Bindable var app: AppModel

    var body: some View {
        LabeledContent(L10n.text("重复触发循环", table: .windowManagement)) {
            SettingsChoice(selection: $app.preferences.windowCycleMode,
                           options: WindowCycleMode.allCases.map { ($0, L10n.text($0.titleKey, table: .windowManagement)) })
                .accessibilityIdentifier("window-repeat-mode")
        }
    }
}

private struct WindowShortcutPresetRow: View {
    @Bindable var app: AppModel
    @State private var chosenPreset = ""

    private var matchingPreset: WindowShortcutPreset? {
        WindowShortcutPreset.matching(app.preferences.windowShortcutSpecs)
    }

    var body: some View {
        LabeledContent(L10n.text("快捷键预设", table: .windowManagement)) {
            HStack(spacing: 8) {
                SettingsChoice(
                    selection: $chosenPreset,
                    options: [("", L10n.text("选择预设…", table: .windowManagement))]
                        + WindowShortcutPreset.allCases.map { ($0.rawValue, $0.title) }
                )
                SettingsButton(L10n.text("套用", table: .windowManagement)) {
                    guard let preset = WindowShortcutPreset(rawValue: chosenPreset) else { return }
                    Task { await applyPreset(preset) }
                }
                .disabled(
                    chosenPreset.isEmpty
                        || (WindowShortcutPreset(rawValue: chosenPreset) == matchingPreset
                        && app.preferences.windowCycleMode != .off && app.windowCommandHotKeyErrors.isEmpty)
                )
                if !app.preferences.windowCommandHotKeys.isEmpty {
                    SettingsButton(L10n.text("清空")) {
                        Task { await confirmClearAllShortcuts() }
                    }
                }
            }
        }
        .accessibilityIdentifier("window-shortcut-preset")
        .onAppear { chosenPreset = matchingPreset?.rawValue ?? "" }
        .onChange(of: matchingPreset) { _, current in
            if let current { chosenPreset = current.rawValue }
        }
    }

    private func applyPreset(_ preset: WindowShortcutPreset) async {
        let plan = app.shortcutCoordinator.windowPresetPlan(preset)

        if !plan.overwritten.isEmpty {
            let alert = AppDialog.make()
            alert.messageText = L10n.format("套用「%@」快捷键预设？", table: .windowManagement, preset.title)
            alert.informativeText = L10n.format(
                "将替换 %d 项已设置的分屏快捷键，其余未包含的指令保持不变",
                table: .windowManagement,
                plan.overwritten.count
            )
            let confirm = alert.addButton(withTitle: L10n.text("套用", table: .windowManagement))
            confirm.keyEquivalent = "\r"
            alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
            guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        }

        guard app.shortcutCoordinator.applyWindowPreset(preset, confirming: plan) else {
            app.settingsToast.showError(L10n.text("快捷键已更改，请重新套用预设", table: .windowManagement))
            return
        }
        let failed = Set(app.windowCommandHotKeyErrors.keys).intersection(preset.bindings.keys).subtracting(plan.skipped)
        let external = failed.count + plan.unavailable.count
        let internalConflicts = plan.skipped.count - plan.unavailable.count
        let bound = preset.bindings.count - internalConflicts - external
        let message = L10n.format("已绑定 %d 项，内部冲突 %d 项，系统或其他应用占用 %d 项", table: .windowManagement,
                                  bound, internalConflicts, external)
        if internalConflicts + external > 0 {
            app.settingsToast.show(message, kind: bound == 0 ? .error : .warning, duration: SettingsToastModel.errorDuration)
        } else {
            app.settingsToast.showSuccess(message)
        }
    }

    private func confirmClearAllShortcuts() async {
        let alert = AppDialog.make()
        alert.messageText = L10n.text("清空全部分屏快捷键？", table: .windowManagement)
        alert.informativeText = L10n.text("清空后仍可在启动器中搜索并执行分屏指令", table: .windowManagement)
        let confirm = alert.addButton(withTitle: L10n.text("清空"))
        confirm.keyEquivalent = "\r"
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        app.shortcutCoordinator.clearAllWindowHotKeys()
        chosenPreset = ""
        app.settingsToast.showSuccess(L10n.text("已清空全部分屏快捷键", table: .windowManagement))
    }
}

/// Level 2 subpage: Dedicated searchable table of all 20+ window tiling commands, aliases, and global shortcuts.
struct WindowTilingCommandsSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""
    @FocusState private var focusedAlias: WindowTilingCommandID?

    private var enabled: Bool { app.preferences.windowManagementEnabled }

    private var filteredGroups: [(group: WindowTilingCommandGroup, commands: [WindowTilingCommand])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return WindowTilingCatalog.grouped() }
        return WindowTilingCatalog.grouped().compactMap { section in
            let matches = section.commands.filter { cmd in
                let localized = L10n.text(cmd.titleKey, table: .windowManagement)
                let alias = app.preferences.windowCommandAlias(cmd.id)
                return cmd.titleKey.localizedStandardContains(term)
                    || localized.localizedStandardContains(term)
                    || cmd.englishTitle.localizedStandardContains(term)
                    || cmd.matchesLayoutGroup(term)
                    || alias.localizedStandardContains(term)
                    || PinyinMatcher.matches(term, in: cmd.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        SettingsPageScaffold(
            search: .init(query: $query, prompt: L10n.text("搜索分屏指令或名称", table: .windowManagement),
                          identifier: "window-command-search")) {
            SettingsSubpageHeader(title: L10n.text("分屏指令与快捷键", table: .windowManagement), onBack: onBack)
        } content: {
            SettingsForm {
                Section {
                    WindowManagementEnabledRow(isOn: $app.preferences.windowManagementEnabled)
                    WindowShortcutPresetRow(app: app).disabled(!enabled)
                    WindowRepeatRow(app: app).disabled(!enabled)
                }
                let groups = filteredGroups
                if groups.isEmpty {
                    Section {
                        Text(L10n.text("未找到匹配的分屏指令", table: .windowManagement))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                } else {
                    ForEach(groups, id: \.group) { section in
                        SettingsSection(L10n.text(section.group.titleKey, table: .windowManagement), rowsEnabled: enabled) {
                            ForEach(section.commands) { command in
                                WindowCommandSettingsRow(
                                    app: app,
                                    command: command,
                                    featureEnabled: enabled,
                                    showsInLauncher: app.preferences.windowManagementShowInLauncher,
                                    aliasFocus: $focusedAlias
                                )
                                .commandLinkMenu(app, .windowCommand, command.id.rawValue)
                                .settingsHighlightTarget("window-cmd-\(command.id.rawValue)", router: app.settingsRouter)
                            }
                        }
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter)
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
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
        let title = L10n.text(command.titleKey, table: .windowManagement)
        SettingsCommandRow(title: title, editing: aliasFocus.wrappedValue == command.id) {
            LauncherFunctionIcon(kind: .windowTiling(command))
                .settingsListIcon()
            Text(title).lineLimit(1).help(title)
        } controls: {
            SettingsAliasField(
                placeholder: L10n.text("别名"), accessibilityLabel: L10n.text("别名"),
                identifier: "window-command-alias-" + command.id.rawValue,
                initialValue: app.preferences.windowCommandAlias(command.id),
                width: SettingsMetrics.aliasInputWidth, focus: aliasFocus, focusValue: command.id
            ) { app.commandCoordinator.saveAlias($0, for: .windowCommand(command.id.rawValue)) }
            .disabled(!featureEnabled || !showsInLauncher || !isVisible)
            .opacity((featureEnabled && showsInLauncher && isVisible) ? 1 : 0.45)

            HotKeyRecorder(
                label: shortcut?.label ?? "",
                allowsPlainKey: false,
                allowsDoubleTapModifier: false,
                onClear: { app.shortcutCoordinator.clearWindowCommand(command.id) },
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                apply: { code, modifiers, label in
                    app.shortcutCoordinator.applyWindowCommand(command.id, code: code, modifiers: modifiers, label: label)
                }
            )
            .help(registrationError ?? L10n.text("快捷键"))
        } checkbox: {
            Toggle(title, isOn: Binding(
                get: { isVisible },
                set: { visible in
                    if visible { app.preferences.disabledWindowCommands.remove(command.id.rawValue) }
                    else { app.preferences.disabledWindowCommands.insert(command.id.rawValue) }
                }
            ))
            .toggleStyle(SettingsCheckboxStyle())
            .disabled(!featureEnabled || !showsInLauncher)
            .help(L10n.text("在启动器中显示此指令", table: .windowManagement))
            .accessibilityIdentifier("window-command-visible-" + command.id.rawValue)
        }
    }
}


struct WindowManagementExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.windows
    let titleKey = "窗口管理"
    let subtitleKey = "窗口分屏与多窗口场景"
    let iconAsset = "Settings-windows"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        let commandsTitle = L10n.text("分屏指令与快捷键", table: .windowManagement)
        var items: [SettingsSearchItem] = [
            SettingsSearchItem(
                id: "window-drag-snap",
                title: L10n.text("拖拽窗口贴边自动分屏", table: .windowManagement),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["拖拽分屏", "贴边吸附", "拖曳分割", "貼邊吸附", "drag snap", "snap windows", "rectangle"],
                destination: .extensionModule(.windows, highlightID: "window-drag-snap")
            ),
            SettingsSearchItem(
                id: "windows-options",
                title: L10n.text("窗口间距", table: .windowManagement),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["分屏", "循环", "跨屏", "预设", "gap", "tiling", "preset", "rectangle", "raycast"],
                destination: .extensionModule(.windows, highlightID: "windows-options")
            ),
            SettingsSearchItem(
                id: "windows-rooms",
                title: L10n.text("多窗口场景"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["场景", "工作区", "布局", "多窗口", "room", "rooms", "workspace", "layout", "scene"],
                destination: .extensionPath([.module(.windows), .windowRooms])
            ),
            SettingsSearchItem(
                id: "windows-commands",
                title: commandsTitle,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: [L10n.text("配置分屏指令与快捷键"), "左半", "右半", "居中", "最大化", "分屏快捷键", "window", "tile", "half", "maximize"],
                destination: .extensionPath([.module(.windows), .windowTilingCommands])
            ),
        ]
        for cmd in WindowTilingCatalog.all {
            let localized = L10n.text(cmd.titleKey, table: .windowManagement)
            let alias = app.preferences.windowCommandAlias(cmd.id)
            let shortcut = app.preferences.windowHotKey(for: cmd.id)?.label ?? ""
            items.append(SettingsSearchItem(
                id: "win-cmd-\(cmd.id.rawValue)",
                title: localized,
                breadcrumb: "\(crumb) › \(commandsTitle)",
                iconAsset: iconAsset,
                keywords: [cmd.englishTitle, cmd.titleKey, cmd.group.titleKey, L10n.text(cmd.group.titleKey, table: .windowManagement), alias, shortcut].filter { !$0.isEmpty },
                destination: .extensionPath([.module(.windows), .windowTilingCommands], highlightID: "window-cmd-\(cmd.id.rawValue)")
            ))
        }
        for room in app.preferences.windowRooms {
            let shortcut = room.hotKey?.label ?? ""
            items.append(SettingsSearchItem(
                id: "win-room-\(room.id.uuidString)",
                title: room.name,
                breadcrumb: "\(crumb) › \(L10n.text("多窗口场景"))",
                iconAsset: iconAsset,
                keywords: ([shortcut, room.keyword ?? "", "room", "场景", "工作区"] + room.uniqueApplicationNames).filter { !$0.isEmpty },
                destination: .extensionPath([.module(.windows), .windowRooms], highlightID: "window-room-\(room.id.uuidString)")
            ))
        }
        return items
    }

    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView? {
        switch route {
        case .windowRooms: AnyView(WindowRoomsSubpage(app: app, onBack: onBack))
        case .windowTilingCommands: AnyView(WindowTilingCommandsSubpage(app: app, onBack: onBack))
        default: nil
        }
    }

    func subpageTitle(for route: SettingsExtensionRoute) -> String? {
        switch route {
        case .windowRooms: L10n.text("多窗口场景")
        case .windowTilingCommands: L10n.text("分屏指令与快捷键", table: .windowManagement)
        default: nil
        }
    }
}
