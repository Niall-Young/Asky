import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Window Management settings and entry to tiling commands.
struct WindowManagementSettingsView: View {
    @Bindable var app: AppModel
    @State private var chosenPreset = ""
    @State private var accessibilityState: PermissionState?
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { app.systemPlugins.active(.windows) }

    private var matchingPreset: WindowShortcutPreset? {
        WindowShortcutPreset.matching(app.preferences.windowShortcutSpecs)
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.windows.title)
        } content: {
            SettingsForm {
                Section {
                    Toggle(
                        L10n.text("启用窗口分屏", table: .windowManagement),
                        isOn: app.pluginBinding(.windows)
                    )
                    .accessibilityIdentifier("window-management-enabled")

                    PanelShortcutRow(app: app, panel: .plugin(.windows))
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)

                    GlobalShortcutRow(app: app, slot: .windowSearch)
                    if let state = accessibilityState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(L10n.text("需要辅助功能权限"))
                            Spacer(minLength: 12)
                            SettingsButton(L10n.text("去授权")) {
                                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                            }
                        }
                    }

                    Toggle(
                        NSLocalizedString("在启动器中显示分屏与场景指令", comment: ""),
                        isOn: $app.preferences.windowManagementShowInLauncher
                    )
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                }

                Section(NSLocalizedString("搜索指令", comment: "")) {
                    LauncherSearchCommandRow(app: app, commandID: "windowManagement")
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
                    LauncherSearchCommandRow(app: app, commandID: "windows")
                }

                Section {
                    SettingsNavigationRow(
                        L10n.text("多窗口场景"),
                        value: L10n.format("%d 项", app.preferences.windowRooms.count),
                        action: { app.settingsRouter.extensionPath.append(.windowRooms) }
                    ) {
                        LauncherFunctionIcon(kind: .windowRoom())
                            .accessibilityHidden(true)
                    }
                    .accessibilityIdentifier("window-management-rooms-entry")
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)

                Section(L10n.text("分屏指令与快捷键", table: .windowManagement)) {
                    SettingsNavigationRow(
                        L10n.text("分屏指令与快捷键", table: .windowManagement),
                        value: L10n.format("已设 %d 项", app.preferences.windowCommandHotKeys.count)
                    ) {
                        app.settingsRouter.extensionPath.append(.windowTilingCommands)
                    }
                    .accessibilityIdentifier("window-management-commands-entry")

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
                                    || WindowShortcutPreset(rawValue: chosenPreset) == matchingPreset
                            )
                            if !app.preferences.windowCommandHotKeys.isEmpty {
                                SettingsButton(L10n.text("清空")) {
                                    Task { await confirmClearAllShortcuts() }
                                }
                            }
                        }
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)

                Section(L10n.text("选项")) {
                    LabeledContent(L10n.text("重复触发循环", table: .windowManagement)) {
                        SettingsChoice(
                            selection: Binding(
                                get: { app.preferences.windowCycleMode.rawValue },
                                set: {
                                    if let mode = WindowCycleMode(rawValue: $0) {
                                        app.preferences.windowCycleMode = mode
                                    }
                                }
                            ),
                            options: WindowCycleMode.allCases.map { ($0.rawValue, L10n.text($0.titleKey, table: .windowManagement)) }
                        ).fixedSize()
                    }
                    .settingsHighlightTarget("windows-options", router: app.settingsRouter)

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

                    Toggle(L10n.text("跨屏循环", table: .windowManagement), isOn: $app.preferences.windowWrapsDisplays)

                    Toggle(L10n.text("跨屏保持比例", table: .windowManagement), isOn: $app.preferences.windowKeepsProportions)
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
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
        let plan = ShortcutCoordinator.windowPresetPlan(preset, in: app.preferences)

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
            await applyPreset(preset)
            return
        }
        if !plan.skipped.isEmpty {
            var message = L10n.format("已跳过 %d 项冲突的快捷键", table: .windowManagement, plan.skipped.count)
            if plan.skipped.count == 1, let command = plan.skipped.first, let spec = preset.bindings[command],
               let reason = app.shortcutCoordinator.conflictMessage(for: .windowCommand(command), code: spec.code, modifiers: spec.modifiers) {
                let title = L10n.text(WindowTilingCatalog.command(command).titleKey, table: .windowManagement)
                message += "\n\(title) \(spec.label) · \(reason)"
            }
            app.settingsToast.show(message, kind: plan.assignments.isEmpty ? .error : .warning, duration: SettingsToastModel.errorDuration)
        } else {
            app.settingsToast.showSuccess(
                L10n.format("已套用「%@」快捷键预设", table: .windowManagement, preset.title)
            )
        }
    }

    private func confirmClearAllShortcuts() async {
        let alert = AppDialog.make()
        alert.messageText = L10n.text("清空全部分屏快捷键？", table: .windowManagement)
        alert.informativeText = L10n.text("清空后仍可在启动器中搜索并执行分屏指令", table: .windowManagement)
        let confirm = alert.addButton(withTitle: L10n.text("清空"))
        confirm.hasDestructiveAction = true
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
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: WindowTilingCommandID?

    private var enabled: Bool { app.systemPlugins.active(.windows) }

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
                    || alias.localizedStandardContains(term)
                    || PinyinMatcher.matches(term, in: cmd.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: L10n.text("分屏指令与快捷键", table: .windowManagement), onBack: onBack)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索分屏指令或名称",
                    searchIdentifier: "window-command-search"
                ) {
                    if !enabled {
                        SettingsStatusBadge(title: L10n.text("窗口分屏已停用", table: .windowManagement), tone: .warning)
                    }
                }
            } content: {
                if filteredGroups.isEmpty {
                    Section {
                        Text(L10n.text("未找到匹配的分屏指令", table: .windowManagement))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                } else {
                    ForEach(filteredGroups, id: \.group) { section in
                        Section(L10n.text(section.group.titleKey, table: .windowManagement)) {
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
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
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
                Toggle(L10n.text(command.titleKey, table: .windowManagement), isOn: Binding(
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

                LauncherFunctionIcon(kind: .windowTiling(command))
                    .accessibilityHidden(true)

                Text(L10n.text(command.titleKey, table: .windowManagement))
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
                    placeholder: L10n.text("未设置"),
                    onClear: { app.shortcutCoordinator.clearWindowCommand(command.id) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applyWindowCommand(command.id, code: code, modifiers: modifiers, label: label)
                    }
                )
                .frame(width: SettingsMetrics.hotkeyRecorderWidth, height: SettingsMetrics.controlHeight)

                SettingsButton(L10n.text("清除")) {
                    app.shortcutCoordinator.clearWindowCommand(command.id)
                }
                .disabled(shortcut == nil)
                .help(L10n.text("清除快捷键", table: .windowManagement))
                .accessibilityLabel(L10n.text("清除快捷键", table: .windowManagement))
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
                keywords: ["左半", "右半", "居中", "最大化", "分屏快捷键", "window", "tile", "half", "maximize"],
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
                keywords: [cmd.englishTitle, cmd.titleKey, alias, shortcut].filter { !$0.isEmpty },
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
                keywords: ([shortcut, "room", "场景", "工作区"] + room.uniqueApplicationNames).filter { !$0.isEmpty },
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
