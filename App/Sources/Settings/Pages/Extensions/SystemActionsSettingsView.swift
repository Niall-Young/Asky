import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

/// Native macOS system actions and toggles.
struct SystemActionsSettingsView: View {
    private enum ActiveDialog: Equatable {
        case actionConfig(SystemAction)
        case menuBarItems
    }

    @Bindable var app: AppModel
    @State private var query = ""
    @State private var activeDialog: ActiveDialog?
    @State private var isMenuBarExpanded = false
    @FocusState private var focusedAlias: SystemActionID?

    private var enabled: Bool { app.preferences.systemActionsEnabled }

    private var filteredGroups: [(group: SystemActionGroup, actions: [SystemAction])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SystemActionCatalog.grouped(SystemActionCatalog.all) }
        return SystemActionCatalog.grouped(SystemActionCatalog.all).compactMap { section in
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
        SettingsPageScaffold(tab: .systemActions,
            search: .init(query: $query, prompt: L10n.text("搜索系统动作或关键词", table: .systemActions),
                          identifier: "system-action-search")) {
            SettingsForm {
                if !enabled {
                    SettingsStatusBadge(title: L10n.text("已停用"), tone: .warning)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } content: {
                Section {
                    Toggle(
                        L10n.text("启用系统动作", table: .systemActions),
                        isOn: $app.preferences.systemActionsEnabled
                    )
                    .accessibilityIdentifier("system-actions-enabled")

                    SystemActionsMenuBarSettingsRow(
                        app: app,
                        featureEnabled: enabled,
                        isExpanded: $isMenuBarExpanded,
                        onCustomize: { activeDialog = .menuBarItems }
                    )

                    Toggle(isOn: $app.preferences.systemActionsNowPlayingEnabled) {
                        HStack(spacing: SettingsMetrics.listIconSpacing) {
                            LauncherFunctionIcon(kind: .nowPlaying)
                                .settingsListIcon()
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
                }

                if enabled {
                    Section(L10n.text("系统权限")) {
                        FeaturePermissionRow(permission: .accessibility, toast: app.settingsToast)
                            .help(L10n.text("部分开关需要辅助功能权限", table: .systemActions))
                    }
                }

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(L10n.text("指令与快捷键")) {
                        PanelShortcutRow(app: app, panel: .systemActions)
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
                                    onConfigure: { activeDialog = .actionConfig(action) }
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
        .onAppear {
            if app.settingsRouter.highlightTargetID == "system-actions-menubar-items",
               enabled, app.preferences.showSystemActionsMenuBarIcon {
                isMenuBarExpanded = true
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in
            query = ""
            if app.settingsRouter.highlightTargetID == "system-actions-menubar-items",
               enabled, app.preferences.showSystemActionsMenuBarIcon {
                isMenuBarExpanded = true
            }
        }
        .onChange(of: enabled) { _, isNowEnabled in
            if !isNowEnabled { isMenuBarExpanded = false }
        }
        .settingsDialog(isPresented: activeDialog != nil) {
            switch activeDialog {
            case .actionConfig(let action):
                SystemActionConfigDialog(app: app, action: action) { activeDialog = nil }
                    .id(action.id)
            case .menuBarItems:
                SystemActionsMenuBarConfigDialog(app: app) { activeDialog = nil }
            case nil:
                EmptyView()
            }
        }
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

    private var rowActions: [SettingsMoreMenuItem] {
        guard Self.hasConfigurableParameters(action) else { return [] }
        return [
            .action(L10n.text("动作设置…", table: .systemActions), icon: "gearshape", onConfigure),
        ]
    }

    var body: some View {
        let title = L10n.text(action.titleKey, table: .systemActions)
        let detail = L10n.text(action.detailKey, table: .systemActions)
        let shortcut = CommandShortcut(app: app, panel: .systemAction(action.id))
        SettingsCommandRow(title: title, actions: rowActions, editing: aliasFocus.wrappedValue == action.id, error: shortcut.error) {
            HStack(spacing: SettingsMetrics.listIconSpacing) {
                LauncherFunctionIcon(kind: .systemAction(action))
                    .settingsListIcon()
                Text(title).lineLimit(1)
            }
            .contentShape(Rectangle())
            .help(detail)
        } controls: {
            SettingsKeywordField(
                placeholder: L10n.text("关键词"), accessibilityLabel: L10n.text("关键词"),
                identifier: "system-action-alias-" + action.id.rawValue,
                initialValue: app.preferences.systemActionAlias(action.id),
                width: SettingsMetrics.keywordInputWidth, focus: aliasFocus, focusValue: action.id
            ) { app.commandCoordinator.saveAlias($0, for: .systemAction(action.id.rawValue)) }
            .disabled(!featureEnabled || !isEnabled)
            .opacity((featureEnabled && isEnabled) ? 1 : 0.45)
            shortcut.recorder(app)
                .disabled(!featureEnabled || !isEnabled)
                .opacity((featureEnabled && isEnabled) ? 1 : 0.45)
        } checkbox: {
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


private struct SystemActionsMenuBarSettingsRow: View {
    @Bindable var app: AppModel
    let featureEnabled: Bool
    @Binding var isExpanded: Bool
    let onCustomize: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var disclosureAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.16)
    }

    private var menuBarEnabled: Bool {
        app.preferences.showSystemActionsMenuBarIcon
    }

    private var canExpand: Bool {
        featureEnabled && menuBarEnabled
    }

    private var expanded: Bool {
        canExpand && isExpanded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Button {
                    withAnimation(disclosureAnimation) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: SettingsMetrics.listIconSpacing) {
                        Text(L10n.text("显示菜单栏图标"))
                        if canExpand {
                            Image(mingCute: "chevron.right", size: 13)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .disabled(!canExpand)
                .accessibilityIdentifier("system-actions-menubar-disclosure")

                Toggle(L10n.text("显示菜单栏图标"), isOn: Binding(
                    get: { menuBarEnabled },
                    set: { value in
                        if value {
                            app.preferences.showSystemActionsMenuBarIcon = true
                        } else {
                            withAnimation(expanded ? disclosureAnimation : nil) {
                                isExpanded = false
                                app.preferences.showSystemActionsMenuBarIcon = false
                            }
                        }
                    }
                ))
                .toggleStyle(.settingsSwitch(showsLabel: false))
                .accessibilityIdentifier("system-actions-menubar-icon-toggle")
            }
            .settingsHighlightTarget("system-actions-menubar-icon", router: app.settingsRouter)

            if expanded {
                SettingsNavigationRow(
                    L10n.text("菜单栏开关项", table: .systemActions),
                    value: L10n.format("已选 %d 项", table: .systemActions,
                                       app.preferences.resolvedSystemActionsMenuBarIDs.count),
                    action: onCustomize
                )
                .padding(.leading, 16)
                .accessibilityIdentifier("system-actions-menubar-customize-button")
                .settingsHighlightTarget("system-actions-menubar-items", router: app.settingsRouter)
                .transition(.opacity)
            }
        }
        .clipped()
        .disabled(!featureEnabled)
        .opacity(featureEnabled ? 1 : 0.5)
    }
}

struct SystemActionsMenuBarDraft: Equatable {
    var selectedIDs: [SystemActionID]

    init(preferences: SettingsPreferences) {
        selectedIDs = preferences.resolvedSystemActionsMenuBarIDs
    }

    var isDefault: Bool {
        selectedIDs == SettingsPreferences.defaultSystemActionsMenuBarIDs
    }

    func contains(_ id: SystemActionID) -> Bool {
        selectedIDs.contains(id)
    }

    mutating func setSelected(_ id: SystemActionID, _ selected: Bool) {
        if selected {
            if !selectedIDs.contains(id) {
                selectedIDs.append(id)
            }
        } else {
            selectedIDs.removeAll { $0 == id }
        }
    }

    mutating func move(_ id: SystemActionID, to destinationID: SystemActionID) {
        guard id != destinationID,
              let fromIndex = selectedIDs.firstIndex(of: id),
              let toIndex = selectedIDs.firstIndex(of: destinationID) else { return }
        selectedIDs.move(
            fromOffsets: IndexSet(integer: fromIndex),
            toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
        )
    }

    mutating func resetToDefault() {
        selectedIDs = SettingsPreferences.defaultSystemActionsMenuBarIDs
    }

    func apply(to preferences: inout SettingsPreferences) {
        preferences.systemActionsMenuBarItems = isDefault ? nil : selectedIDs.map(\.rawValue)
    }
}

private struct SystemActionsMenuBarReorderDropDelegate: DropDelegate {
    let targetID: SystemActionID
    @Binding var draggingID: SystemActionID?
    @Binding var draft: SystemActionsMenuBarDraft
    let reduceMotion: Bool

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingID, dragged != targetID else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            draft.move(dragged, to: targetID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

struct SystemActionsMenuBarConfigDialog: View {
    let app: AppModel
    let close: () -> Void
    @State private var draft: SystemActionsMenuBarDraft
    @State private var query = ""
    @State private var draggingID: SystemActionID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(app: AppModel, close: @escaping () -> Void) {
        self.app = app
        self.close = close
        _draft = State(initialValue: SystemActionsMenuBarDraft(preferences: app.preferences))
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedActions: [SystemAction] {
        draft.selectedIDs.map(SystemActionCatalog.action(for:))
    }

    private var unselectedActions: [SystemAction] {
        let selected = Set(draft.selectedIDs)
        return SettingsPreferences.menuBarEligibleSystemActions.filter { !selected.contains($0.id) }
    }

    private var filteredActions: [SystemAction] {
        let term = trimmedQuery
        guard !term.isEmpty else { return [] }
        return SettingsPreferences.menuBarEligibleSystemActions.filter { action in
            let localized = L10n.text(action.titleKey, table: .systemActions)
            return action.titleKey.localizedStandardContains(term)
                || localized.localizedStandardContains(term)
                || action.englishTitle.localizedStandardContains(term)
                || action.defaultSearchAliases.contains(where: { $0.localizedStandardContains(term) })
                || PinyinMatcher.matches(term, in: action.titleKey)
                || PinyinMatcher.matches(term, in: localized)
        }
    }

    var body: some View {
        SettingsDialogScaffold(
            title: L10n.text("自定义菜单栏开关项", table: .systemActions),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: L10n.text("保存"),
            primaryAction: {
                draft.apply(to: &app.preferences)
                close()
            },
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    SettingsInputField(
                        L10n.text("搜索系统动作或关键词", table: .systemActions),
                        text: $query
                    )
                    .accessibilityIdentifier("system-actions-menubar-dialog-search")

                    SettingsButton(L10n.text("恢复默认", table: .systemActions)) {
                        draft.resetToDefault()
                    }
                    .disabled(draft.isDefault)
                    .accessibilityIdentifier("system-actions-menubar-dialog-reset")
                }

                SettingsDialogCard {
                    if !trimmedQuery.isEmpty {
                        filteredList
                    } else {
                        orderedList
                    }
                }
            }
            .font(.system(size: SettingsMetrics.rowTitleSize))
        }
        .accessibilityIdentifier("system-actions-menubar-config-dialog")
    }

    @ViewBuilder
    private var orderedList: some View {
        SettingsScrollView {
            VStack(spacing: 0) {
                if !selectedActions.isEmpty {
                    ForEach(Array(selectedActions.enumerated()), id: \.element.id) { index, action in
                        if index > 0 { SettingsCardDivider() }
                        draggableSelectedRow(action)
                    }
                }
                if !selectedActions.isEmpty && !unselectedActions.isEmpty {
                    SettingsCardDivider()
                }
                ForEach(Array(unselectedActions.enumerated()), id: \.element.id) { index, action in
                    if index > 0 { SettingsCardDivider() }
                    itemRow(action, showsDragGrip: false, reservesDragGripSpace: !selectedActions.isEmpty)
                }
            }
        }
        .frame(height: 320)
        .onHover { hovering in
            if hovering && NSEvent.pressedMouseButtons == 0 && draggingID != nil {
                draggingID = nil
            }
        }
    }

    @ViewBuilder
    private var filteredList: some View {
        let items = filteredActions
        if items.isEmpty {
            Text(L10n.text("未找到匹配的系统动作", table: .systemActions))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(height: 120)
        } else {
            SettingsScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, action in
                        if index > 0 { SettingsCardDivider() }
                        itemRow(action, showsDragGrip: false, reservesDragGripSpace: false)
                    }
                }
            }
            .frame(height: min(320, CGFloat(items.count) * 44))
        }
    }

    private func draggableSelectedRow(_ action: SystemAction) -> some View {
        itemRow(action, showsDragGrip: true, reservesDragGripSpace: true)
            .opacity(draggingID == action.id ? 0.45 : 1)
            .contentShape(Rectangle())
            .onDrag {
                draggingID = action.id
                return NSItemProvider(object: action.id.rawValue as NSString)
            }
            .onDrop(
                of: [.text],
                delegate: SystemActionsMenuBarReorderDropDelegate(
                    targetID: action.id,
                    draggingID: $draggingID,
                    draft: $draft,
                    reduceMotion: reduceMotion
                )
            )
    }

    private func itemRow(_ action: SystemAction, showsDragGrip: Bool, reservesDragGripSpace: Bool) -> some View {
        let title = L10n.text(action.titleKey, table: .systemActions)
        let selected = draft.contains(action.id)
        return HStack(spacing: SettingsMetrics.listIconSpacing) {
            if reservesDragGripSpace {
                Group {
                    if showsDragGrip {
                        Image(mingCute: "line.2.horizontal", size: 13)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            }
            LauncherFunctionIcon(kind: .systemAction(action))
                .settingsListIcon()
            Text(title)
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
            Spacer(minLength: 8)
            Toggle(title, isOn: Binding(
                get: { selected },
                set: { draft.setSelected(action.id, $0) }
            ))
            .toggleStyle(SettingsCheckboxStyle())
            .accessibilityIdentifier("system-actions-menubar-pick-" + action.id.rawValue)
        }
        .settingsCardRow(compact: true)
    }
}

struct SystemActionsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.systemActions
    let titleKey = "系统动作"
    let subtitleKey = "常用 macOS 系统开关与动作"
    let iconAsset = "Settings-systemActions"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        let menuBarItems: [SettingsSearchItem] = [
            SettingsSearchItem(
                id: "system-actions-menubar-icon",
                title: L10n.text("显示菜单栏图标"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["system", "switch", "menu bar", "status bar", "icon", "one switch", "ghostcook",
                           "系统动作", "开关", "菜单栏", "图标", "浮层"],
                destination: .extensionModule(.systemActions, highlightID: "system-actions-menubar-icon")
            ),
            SettingsSearchItem(
                id: "system-actions-menubar-items",
                title: L10n.text("菜单栏开关项", table: .systemActions),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["system", "switch", "menu bar", "customize", "order",
                           "系统动作", "菜单栏", "开关项", "自定义", "排序"],
                destination: .extensionModule(.systemActions, highlightID: "system-actions-menubar-items")
            ),
        ]
        return menuBarItems + SystemActionCatalog.all.map { action in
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
