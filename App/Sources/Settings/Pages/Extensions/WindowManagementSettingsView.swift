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
        LauncherCatalogPage(tab: .windows, router: app.settingsRouter) {
            DSFormCardBlock { WindowManagementSwitches(app: app) }
            DSFormCardBlock(heading: L10n.text("系统权限")) {
                FeaturePermissionRow(permission: .accessibility, toast: app.settingsToast, model: app.permissionSettings)
            }
            if preparation != .firstRows {
                DSFormCardBlock(heading: L10n.text("选项")) {
                    WindowGapRow(title: L10n.text("窗口间距", table: .windowManagement),
                                 subtitle: L10n.text("相邻窗口之间的距离", table: .windowManagement),
                                 value: $app.preferences.windowGap)
                        .settingsHighlightTarget("windows-options", router: app.settingsRouter)
                    WindowGapRow(title: L10n.text("屏幕边距", table: .windowManagement),
                                 subtitle: L10n.text("窗口与屏幕边缘之间的距离", table: .windowManagement),
                                 value: $app.preferences.windowScreenGap)
                        .settingsHighlightTarget("window-screen-gap", router: app.settingsRouter)
                    WindowRepeatRow(app: app)
                    WindowShortcutPresetRow(app: app)
                        .settingsHighlightTarget("window-management-commands-entry", router: app.settingsRouter)
                }.disabled(!enabled)

                DSFormCardBlock(heading: L10n.text("指令与快捷键")) {
                    PanelShortcutRow(app: app, panel: .windowManagement).disabled(!enabled)
                    LauncherSearchCommandRow(app: app, commandID: "windows")
                }.environment(\.isShortcutsSettingsPage, true)

                DSFormCardBlock(heading: L10n.text("多显示器", table: .windowManagement)) {
                    FeatureSwitchRow(title: L10n.text("切换显示器时首尾环绕", table: .windowManagement),
                                     isOn: $app.preferences.windowWrapsDisplays).disabled(!enabled)
                    FeatureSwitchRow(title: L10n.text("跨屏保持比例", table: .windowManagement),
                                     isOn: $app.preferences.windowKeepsProportions).disabled(!enabled)
                    LauncherSearchCommandRow(app: app, commandID: "windowPreviousDisplay")
                    LauncherSearchCommandRow(app: app, commandID: "windowNextDisplay")
                }.environment(\.isShortcutsSettingsPage, true)
            }
            if preparation == .complete || preparation == .visible {
                WindowRoomsSection(app: app, query: .constant(""), inline: true)
                DSLabel(L10n.text("分屏指令与快捷键", table: .windowManagement))
                    .dsTextStyle(.sectionHeader).padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                    .padding(.top, DSSpacing.md)
                ForEach(WindowTilingCatalog.grouped(), id: \.group) { section in
                    DSCommandTableBlock.Module(title: L10n.text(section.group.titleKey, table: .windowManagement),
                                               followsHero: true) {
                        WindowCommandRows(app: app, commands: section.commands)
                    }
                }.disabled(!enabled)
            }
        }
    }
}

private struct WindowGapRow: View {
    let title: String
    let subtitle: String
    @Binding var value: Int

    var body: some View {
        DSCell(title: title, subtitle: subtitle) {
            let range = WindowTilingEngine.gapRange
            DSStepper(value: Binding(get: { value }, set: { next in
                value = min(range.upperBound, max(range.lowerBound, value + (next - value) * 2))
            }), range: range, unit: " pt").accessibilityLabel(title)
            DSResetButton { value = 0 }.disabled(value == 0)
        }
    }
}

struct WindowManagementSwitches: View {
    @Bindable var app: AppModel

    var body: some View {
        WindowManagementEnabledRow(isOn: $app.preferences.windowManagementEnabled)
        Group {
            FeatureSwitchRow(title: L10n.text("拖拽窗口贴边自动分屏", table: .windowManagement),
                   isOn: $app.preferences.windowDragSnapEnabled)
                .accessibilityIdentifier("window-drag-snap")
                .settingsHighlightTarget("window-drag-snap", router: app.settingsRouter)
            FeatureSwitchRow(
                title: NSLocalizedString("在启动器中显示分屏与场景指令", comment: ""),
                isOn: $app.preferences.windowManagementShowInLauncher
            )
        }
        .disabled(!app.preferences.windowManagementEnabled)
    }
}

private struct WindowManagementEnabledRow: View {
    @Binding var isOn: Bool

    var body: some View {
        FeatureSwitchRow(title: L10n.text("启用窗口分屏", table: .windowManagement), isOn: $isOn)
            .accessibilityIdentifier("window-management-enabled")
    }
}

private struct WindowRepeatRow: View {
    @Bindable var app: AppModel

    var body: some View {
        DSCell(title: L10n.text("重复触发循环", table: .windowManagement)) {
            DSSelect(selection: $app.preferences.windowCycleMode,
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
        DSCell(title: L10n.text("快捷键预设", table: .windowManagement)) {
            HStack(spacing: 8) {
                DSSelect(
                    selection: $chosenPreset,
                    options: [("", L10n.text("选择预设…", table: .windowManagement))]
                        + WindowShortcutPreset.allCases.map { ($0.rawValue, $0.title) }
                )
                DSButton(title: L10n.text("套用", table: .windowManagement)) {
                    guard let preset = WindowShortcutPreset(rawValue: chosenPreset) else { return }
                    Task { await applyPreset(preset) }
                }
                .disabled(
                    chosenPreset.isEmpty
                        || (WindowShortcutPreset(rawValue: chosenPreset) == matchingPreset
                        && app.preferences.windowCycleMode != .off && app.windowCommandHotKeyErrors.isEmpty)
                )
                if !app.preferences.windowCommandHotKeys.isEmpty {
                    DSButton(title: L10n.text("清空")) {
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
            alert.addDeliberateButton(L10n.text("套用", table: .windowManagement), risk: .destructive)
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
        alert.addDeliberateButton(L10n.text("清空"), risk: .destructive)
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
            ScrollViewReader { proxy in
                SettingsPageScrollView {
                    VStack(alignment: .leading, spacing: DSSpacing.sectionGap) {
                        DSFormCardBlock {
                            WindowManagementEnabledRow(isOn: $app.preferences.windowManagementEnabled)
                            WindowShortcutPresetRow(app: app).disabled(!enabled)
                            WindowRepeatRow(app: app).disabled(!enabled)
                        }
                        let groups = filteredGroups
                        let width = app.preferences.windowCommandColumnWidth
                        if groups.isEmpty {
                            LauncherCatalogEmpty(message: L10n.text("未找到匹配的分屏指令", table: .windowManagement))
                        }
                        ForEach(groups, id: \.group) { section in
                            DSFormCardBlock(heading: L10n.text(section.group.titleKey, table: .windowManagement),
                                            inset: DSSpacing.cardRowHorizontalPadding) {
                                ForEach(section.commands) { command in
                                    WindowCommandSettingsRow(app: app, command: command, shortcutWidth: width)
                                        .commandLinkMenu(app, .windowCommand, command.id.rawValue)
                                        .settingsHighlightTarget("window-cmd-\(command.id.rawValue)", router: app.settingsRouter)
                                }
                            }.disabled(!enabled)
                        }
                    }
                    .frame(maxWidth: DSSizing.readingWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .environment(\.settingsScrollProxy, proxy)
                }
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
    }
}

extension SettingsPreferences {
    @MainActor var windowCommandColumnWidth: CGFloat {
        let labels = windowCommandHotKeys.values.map(\.label) + windowRooms.compactMap { $0.hotKey?.label }
        return labels.reduce(DSSizing.shortcutColumn) {
            max($0, DSKeycaps.width(for: $1) + DSSizing.shortcutAccessory)
        }
    }
}

struct WindowCommandRows: View {
    let app: AppModel
    let commands: [WindowTilingCommand]

    var body: some View {
        let width = app.preferences.windowCommandColumnWidth
        ForEach(commands) { command in
            WindowCommandSettingsRow(app: app, command: command, shortcutWidth: width)
                .commandLinkMenu(app, .windowCommand, command.id.rawValue)
                .settingsHighlightTarget("window-cmd-\(command.id.rawValue)", router: app.settingsRouter)
        }
        .disabled(!app.preferences.windowManagementEnabled)
    }
}

struct WindowCommandSettingsRow: View {
    @Bindable var app: AppModel
    let command: WindowTilingCommand
    var shortcutWidth: CGFloat = DSSizing.shortcutColumn
    private var isVisible: Bool { app.preferences.isWindowCommandVisibleInLauncher(command.id) }

    var body: some View {
        let title = L10n.text(command.titleKey, table: .windowManagement)
        let showsInLauncher = app.preferences.windowManagementShowInLauncher
        let icon = LauncherFunctionIcon.Kind.windowTiling(command)
        HStack(spacing: DSSpacing.sm) {
            LauncherFunctionIcon(kind: icon).dsRowIcon()
            DSLabel(title).dsTextStyle(.body).lineLimit(1).help(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            WindowAliasField(title: title, identifier: "window-command-alias-" + command.id.rawValue,
                             value: app.preferences.windowCommandAlias(command.id), toast: app.settingsToast) {
                app.commandCoordinator.saveAlias($0, for: .windowCommand(command.id.rawValue))
            }.disabled(!showsInLauncher || !isVisible)
            // Hiding a tiling action in Launcher must not disable its direct shortcut.
            LauncherCatalogRecorder(app: app, title: title, icon: icon, shortcut: .init(
                label: app.preferences.windowHotKey(for: command.id)?.label ?? "",
                error: app.windowCommandHotKeyErrors[command.id],
                clear: { app.shortcutCoordinator.clearWindowCommand(command.id) },
                apply: { app.shortcutCoordinator.applyWindowCommand(command.id, code: $0, modifiers: $1, label: $2) }
            )).frame(width: shortcutWidth, alignment: .leading)
            DSCheckbox(title: title, value: Binding(
                get: { isVisible ? .on : .off },
                set: { value in
                    if value == .on { app.preferences.disabledWindowCommands.remove(command.id.rawValue) }
                    else { app.preferences.disabledWindowCommands.insert(command.id.rawValue) }
                }
            ), isDisabled: !showsInLauncher)
            .offset(x: DSSpacing.cardRowHorizontalPadding - DSSizing.checkInset)
            .help(L10n.text("在启动器中显示此指令", table: .windowManagement))
            .accessibilityIdentifier("window-command-visible-" + command.id.rawValue)
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.commandRow).dsRowBoundary()
        .dsCommandAppearance(enabled: showsInLauncher && isVisible)
    }
}

struct WindowAliasField: View {
    let title: String
    let identifier: String
    let value: String
    let toast: SettingsToastModel
    let save: (String) -> Result<String, CommandValidationError>
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.dsCommandDimmed) private var rowDimmed
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let alias = L10n.text("别名")
        TextField("", text: $draft, prompt: Text(alias).foregroundColor(DSColor.Text.placeholder))
            .textFieldStyle(.plain).font(Font(DSTypography.Token.body.font)).foregroundStyle(DSColor.Text.primary)
            .lineLimit(1).offset(y: DSTypography.aliasEditorOffset).focused($focused).focusEffectDisabled()
            .padding(.horizontal, DSSpacing.sm)
            .frame(width: DSSizing.aliasColumn, height: DSSizing.inlineInputHeight)
            .dsGeometrySample("windowAlias")
            .dsAliasHover(editing: focused)
            .background {
                if focused { DSColor.Border.none.fieldChrome(.settings, focused: true, hovered: false) }
            }
            .opacity(enabled || rowDimmed ? 1 : DSColor.Interaction.disabledOpacity)
            .accessibilityLabel(title + " " + alias).accessibilityIdentifier(identifier)
            .settingsTooltip(focused && (draft as NSString).size(withAttributes: [.font: DSTypography.Token.body.font]).width
                > DSSizing.aliasColumn - DSSpacing.lg ? draft : nil)
            .onChange(of: value, initial: true) { _, new in if !focused { draft = new } }
            .onSubmit { focused = false }
            .onExitCommand { draft = value; focused = false }
            .onChange(of: focused) { _, editing in
                guard !editing, draft != value else { return }
                switch save(draft) {
                case .success(let normalized): draft = normalized
                case .failure(let error):
                    draft = value
                    toast.showError(error.message)
                }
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
                id: "window-screen-gap", title: L10n.text("屏幕边距", table: .windowManagement),
                breadcrumb: crumb, iconAsset: iconAsset, keywords: ["screen gap", "margin", "边距"],
                destination: .extensionModule(.windows, highlightID: "window-screen-gap")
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
                destination: .extensionModule(.windows, highlightID: "window-management-commands-entry")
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
                destination: .extensionModule(.windows, highlightID: "window-cmd-\(cmd.id.rawValue)")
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
