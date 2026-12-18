import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

/// Native macOS system actions and toggles.
struct SystemActionsSettingsView: View {
    @Bindable var app: AppModel
    @State private var query = ""
    @State private var accessibilityState: PermissionState?
    @State private var configuringAction: SystemAction?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: SystemActionID?
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { app.systemPlugins.active(.systemActions) }

    private var filteredGroups: [(group: SystemActionGroup, actions: [SystemAction])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SystemActionCatalog.grouped(app.systemPlugins.systemActions) }
        return SystemActionCatalog.grouped(app.systemPlugins.systemActions).compactMap { section in
            let matches = section.actions.filter { action in
                let localized = L10n.text(action.titleKey, table: .systemActions)
                let alias = app.preferences.systemActionAlias(action.id)
                return action.titleKey.localizedStandardContains(term)
                    || localized.localizedStandardContains(term)
                    || action.englishTitle.localizedStandardContains(term)
                    || alias.localizedStandardContains(term)
                    || app.preferences.systemActionHotKeys?[action.id.rawValue]?.label.localizedStandardContains(term) == true
                    || action.defaultSearchAliases.contains(where: { $0.localizedStandardContains(term) })
                    || PinyinMatcher.matches(term, in: action.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.systemActions.title)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索系统动作或关键词",
                    placeholderTable: .systemActions,
                    searchIdentifier: "system-action-search"
                ) {
                    if !enabled {
                        SettingsStatusBadge(title: L10n.text("已停用"), tone: .warning)
                    }
                }
            } content: {
                Section {
                    Toggle(
                        L10n.text("启用系统动作", table: .systemActions),
                        isOn: app.pluginBinding(.systemActions)
                    )
                    .accessibilityIdentifier("system-actions-enabled")

                    Toggle(isOn: $app.preferences.systemActionsNowPlayingEnabled) {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            LauncherFunctionIcon(kind: .nowPlaying)
                                .accessibilityHidden(true)
                            SettingsRowLabel(
                                title: L10n.text("正在播放小组件", table: .systemActions),
                                subtitle: L10n.text("在系统动作面板与媒体搜索顶部显示当前播放曲目及控制按钮", table: .systemActions),
                                subtitleColor: .kTextSubtle
                            )
                        }
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                    .accessibilityIdentifier("system-actions-now-playing-enabled")

                    if enabled, let state = accessibilityState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(L10n.text("部分开关需要辅助功能权限", table: .systemActions))
                            Spacer(minLength: 12)
                            SettingsButton(L10n.text("去授权")) {
                                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                            }
                        }
                    }
                }

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(L10n.text("指令与快捷键")) {
                        PanelShortcutRow(app: app, panel: .plugin(.systemActions))
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                }

                let groups = filteredGroups
                if groups.isEmpty {
                    Section {
                        Text(L10n.text("未找到匹配的系统动作", table: .systemActions))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                } else {
                    ForEach(groups, id: \.group) { section in
                        Section(L10n.text(section.group.titleKey, table: .systemActions)) {
                            ForEach(section.actions) { action in
                                SystemActionSettingsRow(
                                    app: app,
                                    action: action,
                                    featureEnabled: enabled,
                                    aliasFocus: $focusedAlias,
                                    onConfigure: { configuringAction = action }
                                )
                                .commandLinkMenu(app, .systemAction, action.id.rawValue)
                                .settingsHighlightTarget("sys-action-\(action.id.rawValue)", router: app.settingsRouter)
                            }
                        }
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter)
        }
        .task {
            await refreshAccessibility()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAccessibility() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await refreshAccessibility() }
        }
        .settingsDialog(isPresented: configuringAction != nil) {
            if let action = configuringAction {
                SystemActionConfigDialog(app: app, action: action) { configuringAction = nil }
                    .id(action.id)
            }
        }
    }

    private func refreshAccessibility() async {
        accessibilityState = await SystemPermissions.state(.accessibility)
    }
}

extension AppModel {
    func setSystemActionVisible(
        _ id: SystemActionID, _ visible: Bool,
        onBluetoothEnabled: @MainActor () -> Void = {
            Task { await BluetoothActionAuthorization.ensureAccess() }
        }
    ) {
        guard visible else {
            preferences.disabledSystemActions.insert(id.rawValue)
            return
        }
        guard preferences.disabledSystemActions.remove(id.rawValue) != nil else { return }
        if id == .bluetoothHeadphones { onBluetoothEnabled() }
    }
}

struct SystemActionSettingsRow: View {
    @Bindable var app: AppModel
    let action: SystemAction
    let featureEnabled: Bool
    var aliasFocus: FocusState<SystemActionID?>.Binding
    var onConfigure: () -> Void

    private var isEnabled: Bool { app.preferences.isSystemActionEnabled(action.id) }

    static func hasConfigurableParameters(_ action: SystemAction) -> Bool {
        if action.supportsConfirmationToggle { return true }
        switch action.id {
        case .volumeUp, .volumeDown, .ejectDisks, .quitOtherApps, .quitAllApps:
            return true
        default:
            return false
        }
    }

    private func rowActions(for shortcut: CommandShortcut) -> [SettingsMoreMenuItem] {
        guard Self.hasConfigurableParameters(action) else { return [shortcut.menuItem] }
        return [
            .action(L10n.text("动作设置…", table: .systemActions), icon: "gearshape", onConfigure),
            shortcut.menuItem,
        ]
    }

    var body: some View {
        let title = L10n.text(action.titleKey, table: .systemActions)
        let detail = L10n.text(action.detailKey, table: .systemActions)
        let shortcut = CommandShortcut(app: app, panel: .systemAction(action.id))
        SettingsCommandRow(title: title, actions: rowActions(for: shortcut), editing: aliasFocus.wrappedValue == action.id) {
            HStack(spacing: 8) {
                LauncherFunctionIcon(kind: .systemAction(action))
                    .accessibilityHidden(true)
                Text(title).lineLimit(1)
            }
            .contentShape(Rectangle())
            .help(detail)
        } controls: {
            SystemActionAliasField(
                app: app,
                actionID: action.id,
                focus: aliasFocus
            )
            .disabled(!featureEnabled || !isEnabled)
            .opacity((featureEnabled && isEnabled) ? 1 : 0.45)
            shortcut.recorder(app)
                .disabled(!featureEnabled || !isEnabled)
                .opacity((featureEnabled && isEnabled) ? 1 : 0.45)
            Toggle(title, isOn: Binding(
                get: { isEnabled },
                set: { app.setSystemActionVisible(action.id, $0) }
            ))
            .toggleStyle(SettingsCheckboxStyle())
            .disabled(!featureEnabled)
            .help(L10n.text("在启动器中显示此系统动作", table: .systemActions))
            .accessibilityIdentifier("system-action-enabled-" + action.id.rawValue)
        }
        .compactCommandRow()
        shortcut.errorMessage
    }
}

struct SystemActionConfigDraft {
    var confirmation: Bool
    var volumeStep: Int
    var ejectScope: SystemActionEjectScope
    var excludedApps: Set<String>

    init(action: SystemAction, preferences: SettingsPreferences) {
        confirmation = preferences.systemActionRequiresConfirmation(action)
        volumeStep = preferences.systemActionVolumeStep
        ejectScope = preferences.systemActionEjectScope
        excludedApps = preferences.systemActionExcludedApps
    }

    func apply(to preferences: inout SettingsPreferences, for action: SystemAction) {
        if action.supportsConfirmationToggle {
            preferences.systemActionConfirmationOverrides[action.id.rawValue] =
                confirmation == action.needsConfirmation ? nil : confirmation
        }
        switch action.id {
        case .volumeUp, .volumeDown: preferences.systemActionVolumeStep = volumeStep
        case .ejectDisks: preferences.systemActionEjectScope = ejectScope
        case .quitOtherApps, .quitAllApps: preferences.systemActionExcludedApps = excludedApps
        default: break
        }
    }
}

struct SystemActionConfigDialog: View {
    let app: AppModel
    let action: SystemAction
    let close: () -> Void
    @State private var draft: SystemActionConfigDraft

    init(app: AppModel, action: SystemAction, close: @escaping () -> Void) {
        self.app = app
        self.action = action
        self.close = close
        _draft = State(initialValue: SystemActionConfigDraft(action: action, preferences: app.preferences))
    }

    var body: some View {
        SettingsDialogScaffold(
            title: L10n.text(action.titleKey, table: .systemActions),
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: L10n.text("保存"),
            primaryAction: {
                draft.apply(to: &app.preferences, for: action)
                close()
            },
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            SettingsDialogCard {
                if action.supportsConfirmationToggle {
                    Toggle(L10n.text("执行前弹出确认提醒", table: .systemActions), isOn: $draft.confirmation)
                        .toggleStyle(.settingsSwitch).settingsCardRow()
                }
                switch action.id {
                case .volumeUp, .volumeDown:
                    if action.supportsConfirmationToggle { SettingsCardDivider() }
                    LabeledContent(L10n.text("每次调整步长", table: .systemActions)) {
                        SettingsChoice(selection: $draft.volumeStep, options: [5, 6, 10, 15, 25].map { ($0, "\($0)%") })
                    }
                    .settingsCardRow()
                case .ejectDisks:
                    if action.supportsConfirmationToggle { SettingsCardDivider() }
                    LabeledContent(L10n.text("推出范围", table: .systemActions)) {
                        SettingsChoice(selection: $draft.ejectScope, options: [
                            (.allRemovable, L10n.text("所有外置磁盘与映像", table: .systemActions)),
                            (.diskImagesOnly, L10n.text("仅磁盘映像（DMG）", table: .systemActions))
                        ])
                    }
                    .settingsCardRow()
                case .quitOtherApps, .quitAllApps:
                    if action.supportsConfirmationToggle { SettingsCardDivider() }
                    exclusions
                default:
                    EmptyView()
                }
            }
            .labeledContentStyle(SettingsLabelStyle())
            .font(.system(size: SettingsMetrics.rowTitleSize))
        }
        .accessibilityIdentifier("system-action-config-dialog")
    }

    @ViewBuilder private var exclusions: some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            SettingsRowLabel(title: L10n.text("排除的应用", table: .systemActions),
                             subtitle: draft.excludedApps.isEmpty
                                ? L10n.text("未添加额外排除应用（默认保留访达与 Asky）", table: .systemActions)
                                : L10n.text("关闭或退出应用时始终保留以下应用", table: .systemActions))
            Spacer(minLength: 0)
            SettingsButton(L10n.text("添加应用…", table: .systemActions), action: pickExcludedApplication)
        }
        .settingsCardRow()
        if !draft.excludedApps.isEmpty {
            SettingsCardDivider()
            SettingsScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(draft.excludedApps.sorted().enumerated()), id: \.element) { index, bundleID in
                        if index > 0 { SettingsCardDivider() }
                        excludedAppRow(bundleID: bundleID).settingsCardRow(compact: true)
                    }
                }
            }
            .frame(height: min(150, CGFloat(draft.excludedApps.count) * 47))
        }
    }

    private func excludedAppRow(bundleID: String) -> some View {
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let displayName = appURL.map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID
        return HStack(spacing: 8) {
            if let appURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                    .resizable().scaledToFit().frame(width: 20, height: 20)
            }
            Text(displayName).fileNameLineLimit(1)
            Spacer()
            SettingsButton(L10n.text("移除", table: .systemActions)) {
                draft.excludedApps.remove(bundleID)
            }
        }
    }

    private func pickExcludedApplication() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty {
                draft.excludedApps.insert(bundleID)
            }
        }
    }
}

private struct SystemActionAliasField: View {
    @Bindable var app: AppModel
    let actionID: SystemActionID
    var focus: FocusState<SystemActionID?>.Binding
    @State private var draft = ""
    @Environment(\.colorScheme) private var scheme

    private var focused: Bool { focus.wrappedValue == actionID }

    var body: some View {
        TextField(NSLocalizedString("关键词", comment: ""), text: $draft)
            .labelsHidden()
            .accessibilityLabel(NSLocalizedString("关键词", comment: ""))
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, design: .monospaced))
            .focused(focus, equals: actionID)
            .settingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: 8)
            .frame(width: SettingsMetrics.keywordInputWidth)
            .onSubmit(commit)
            .onAppear { draft = app.preferences.systemActionAlias(actionID) }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            app.preferences.systemActionAliases.removeValue(forKey: actionID.rawValue)
        } else {
            app.preferences.systemActionAliases[actionID.rawValue] = trimmed
        }
        draft = trimmed
    }
}

struct SystemActionsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.systemActions
    let titleKey = "系统动作"
    let subtitleKey = "常用 macOS 系统开关与动作"
    let iconAsset = "Settings-systemActions"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return app.systemPlugins.systemActions.map { action in
            let localized = L10n.text(action.titleKey, table: .systemActions)
            let alias = app.preferences.systemActionAlias(action.id)
            return SettingsSearchItem(
                id: "sys-action-\(action.id.rawValue)",
                title: localized,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ([action.englishTitle, action.titleKey, alias, app.preferences.systemActionHotKeys?[action.id.rawValue]?.label ?? ""] + action.defaultSearchAliases).filter { !$0.isEmpty },
                destination: .extensionModule(.systemActions, highlightID: "sys-action-\(action.id.rawValue)")
            )
        }
    }
}
