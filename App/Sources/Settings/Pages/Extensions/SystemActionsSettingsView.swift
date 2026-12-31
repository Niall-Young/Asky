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
    private var enabled: Bool { app.preferences.systemActionsEnabled }

    private static let groups = SystemActionCatalog.grouped(SystemActionCatalog.all)

    private var filteredGroups: [(group: SystemActionGroup, actions: [SystemAction])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return Self.groups }
        return Self.groups.compactMap { section in
            if L10n.text(section.group.titleKey, table: .systemActions).localizedStandardContains(term) { return section }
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
        let groups = filteredGroups
        let search = SettingsCommandSearch(query)
        let command = search.matchesCommand("systemActions", app: app)
        let chords = (app.preferences.systemActionHotKeys?.values.map(\.label) ?? [])
            + [CommandShortcut.launcher(app, commandID: "systemActions").label]
        LauncherCatalogPage(tab: .systemActions, router: app.settingsRouter,
            search: .init(query: $query, prompt: L10n.text("搜索系统动作或别名", table: .systemActions),
                          identifier: "system-action-search"), chords: chords) {
            DSFormCardBlock {
                let title = L10n.text("启用系统动作", table: .systemActions)
                DSCell(title: title) {
                    DSSwitch(title: title, isOn: $app.preferences.systemActionsEnabled)
                        .accessibilityIdentifier("system-actions-enabled")
                }
                .settingsHighlightTarget("system-actions-enabled", router: app.settingsRouter)
                SystemActionsNowPlayingToggle(isOn: $app.preferences.systemActionsNowPlayingEnabled)
                    .disabled(!enabled)
                    .accessibilityIdentifier("system-actions-now-playing-enabled")
            }
            DSSectionCard {
                SystemActionsMenuBarSettingsRow(app: app, featureEnabled: enabled)
                if app.isSystemActionsMenuBarIconVisible {
                    SystemActionsMenuBarList(app: app)
                        .settingsHighlightTarget("system-actions-menubar-items", router: app.settingsRouter)
                }
            }
            if enabled { permission }
            if command { LauncherCatalogCommands(app: app, ids: ["systemActions"]) }
            if groups.isEmpty && !command {
                LauncherCatalogEmpty(message: L10n.text("未找到匹配的系统动作", table: .systemActions))
            }
            ForEach(groups, id: \.group) { section in
                DSCommandTableBlock.Module(title: L10n.text(section.group.titleKey, table: .systemActions)) {
                    ForEach(section.actions) { action in
                        SystemActionSettingsRow(app: app, action: action, featureEnabled: enabled)
                            .commandLinkMenu(app, .systemAction, action.id.rawValue)
                            .settingsHighlightTarget("sys-action-" + action.id.rawValue, router: app.settingsRouter)
                            .id("sys-action-" + action.id.rawValue)
                    }
                }.disabled(!enabled)
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce, initial: true) { _, _ in
            query = ""
        }
    }

    private var permission: some View {
        DSFormCardBlock(heading: L10n.text("系统权限")) {
            FeaturePermissionRow(permission: .accessibility, toast: app.settingsToast, model: app.permissionSettings)
                .help(L10n.text("部分开关需要辅助功能权限", table: .systemActions))
        }
    }

}

struct SystemActionsNowPlayingToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        let title = L10n.text("正在播放小组件", table: .systemActions)
        DSCell(title: title, subtitle: L10n.text("在系统动作面板与媒体搜索顶部显示当前播放曲目及控制按钮", table: .systemActions)) {
            DSSwitch(title: title, isOn: $isOn)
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
    @State private var expanded = false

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

    var body: some View {
        #if ASKY_UI_STRESS
        let _ = UIBodyCounts.record(action.id.rawValue)
        #endif
        let title = L10n.text(action.titleKey, table: .systemActions)
        let detail = L10n.text(action.detailKey, table: .systemActions)
        let shortcut = CommandShortcut(app: app, panel: .systemAction(action.id))
        let id = action.id.rawValue
        let configurable = Self.hasConfigurableParameters(action)
        VStack(spacing: DSSpacing.none) {
            LauncherCatalogRow(app: app, title: title, help: detail, icon: .systemAction(action),
                aliasID: "system-action-alias-" + id, alias: app.preferences.systemActionAlias(action.id),
                save: { app.commandCoordinator.saveAlias($0, for: .systemAction(id)) }, shortcut: .command(shortcut),
                visibility: Binding(get: { isEnabled }, set: { app.setSystemActionVisible(action.id, $0) }),
                checkID: "system-action-enabled-" + id,
                checkHelp: L10n.text("在启动器中显示此系统动作", table: .systemActions), disclosure: configurable ? $expanded : nil,
                nested: true, editable: featureEnabled && isEnabled) {
                    LauncherFunctionIcon(kind: .systemAction(action))
                }
            if configurable {
                DSDisclosureContent(expanded: expanded) {
                    SystemActionInlineSettings(app: app, action: action)
                        .padding(.leading, DSSizing.cellIconSize + DSSpacing.sm)
                        .disabled(!isEnabled)
                }
            }
        }
        .disabled(!featureEnabled)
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

struct SystemActionInlineSettings: View {
    let app: AppModel
    let action: SystemAction
    // Related commands share volume and exclusion settings. Always read the latest values.
    private var draft: Binding<SystemActionConfigDraft> {
        Binding(get: { SystemActionConfigDraft(action: action, preferences: app.preferences) },
                set: { $0.apply(to: &app.preferences, for: action) })
    }
    @State private var hoveredBundle: String?
    @State private var excludedAppInfo: [String: (name: String, icon: NSImage)] = [:]

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            if action.supportsConfirmationToggle {
                let title = L10n.text("执行前弹出确认提醒", table: .systemActions)
                DSCell(title: title) { DSSwitch(title: title, isOn: draft.confirmation) }
            }
            switch action.id {
            case .volumeUp, .volumeDown:
                DSCell(title: L10n.text("每次调整步长", table: .systemActions)) {
                    DSSelect(selection: draft.volumeStep, options: [5, 6, 10, 15, 25].map { ($0, "\($0)%") })
                }
            case .ejectDisks:
                DSCell(title: L10n.text("推出范围", table: .systemActions)) {
                    DSSelect(selection: draft.ejectScope, options: [
                        (.allRemovable, L10n.text("所有外置磁盘与映像", table: .systemActions)),
                        (.diskImagesOnly, L10n.text("仅磁盘映像（DMG）", table: .systemActions))
                    ])
                }
            case .quitOtherApps, .quitAllApps:
                exclusions
            default:
                EmptyView()
            }
        }
        .accessibilityIdentifier("system-action-inline-" + action.id.rawValue)
    }

    @ViewBuilder private var exclusions: some View {
        DSCell(title: L10n.text("排除的应用", table: .systemActions),
               subtitle: draft.wrappedValue.excludedApps.isEmpty
                   ? L10n.text("未添加额外排除应用（默认保留访达与 Asky）", table: .systemActions)
                   : L10n.text("关闭或退出应用时始终保留以下应用", table: .systemActions)) {
            DSButton(title: L10n.text("添加应用…", table: .systemActions), action: pickExcludedApplication)
        }
        if !draft.wrappedValue.excludedApps.isEmpty {
            SettingsScrollView {
                VStack(spacing: DSSpacing.none) {
                    ForEach(draft.wrappedValue.excludedApps.sorted(), id: \.self) { bundleID in
                        excludedAppRow(bundleID: bundleID)
                    }
                }
            }
            .frame(height: CGFloat(min(4, draft.wrappedValue.excludedApps.count)) * DSSizing.cellCompactRowHeight)
            .padding(.bottom, DSSpacing.accessoryGap)
        }
    }

    private func excludedAppRow(bundleID: String) -> some View {
        let info = excludedAppInfo[bundleID]
        return HStack(spacing: DSSpacing.sm) {
            if let info {
                Image(nsImage: info.icon).resizable().scaledToFit()
                    .frame(width: DSSizing.compactIcon, height: DSSizing.compactIcon)
            }
            DSLabel(info?.name ?? bundleID).dsTextStyle(.compactRow).fileNameLineLimit(1)
            Spacer()
            DSRemoveButton(revealed: hoveredBundle == bundleID, title: bundleID) {
                draft.wrappedValue.excludedApps.remove(bundleID)
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellCompactRowHeight)
        .contentShape(Rectangle()).onHover { inside in
            if inside { hoveredBundle = bundleID }
            else if hoveredBundle == bundleID { hoveredBundle = nil }
        }
        .task(id: bundleID) {
            guard excludedAppInfo[bundleID] == nil else { return }
            let resolved = await Task.detached(priority: .utility) { () -> (String, String)? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
                return (FileManager.default.displayName(atPath: url.path), url.path)
            }.value
            guard let (name, path) = resolved, !Task.isCancelled else { return }
            guard let icon = await ToolService.loadLauncherPresentation(for: .file(path: path))?.icon,
                  !Task.isCancelled else { return }
            excludedAppInfo[bundleID] = (name, icon)
        }
    }

    private func pickExcludedApplication() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            for url in panel.urls {
                if let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty {
                    draft.wrappedValue.excludedApps.insert(bundleID)
                }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }
}


private struct SystemActionsMenuBarSettingsRow: View {
    @Bindable var app: AppModel
    let featureEnabled: Bool

    var body: some View {
        let title = L10n.text("显示菜单栏图标")
        DSCell(title: title) {
            DSSwitch(title: title, isOn: $app.preferences.showSystemActionsMenuBarIcon)
                .accessibilityIdentifier("system-actions-menubar-icon-toggle")
        }
        .disabled(!featureEnabled)
        .settingsHighlightTarget("system-actions-menubar-icon", router: app.settingsRouter)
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

struct SystemActionsMenuBarList: View {
    @Bindable var app: AppModel

    private var draft: SystemActionsMenuBarDraft {
        SystemActionsMenuBarDraft(preferences: app.preferences)
    }

    var body: some View {
        let choices = SettingsPreferences.menuBarEligibleSystemActions
        let rows = choices.map { action in
            DSReorderableListBlock.Item(id: action.id.rawValue,
                title: L10n.text(action.titleKey, table: .systemActions), icon: .systemAction(action), category: "")
        }
        let order = Binding<[DSReorderableListBlock.Item]>(get: {
            draft.selectedIDs.compactMap { id in rows.first { $0.id == id.rawValue } }
        }, set: { sorted in
            var current = draft
            current.selectedIDs = sorted.compactMap { SystemActionID(rawValue: $0.id) }
            current.apply(to: &app.preferences)
        })
        let title = L10n.text("菜单栏开关项", table: .systemActions)
        DSReorderableListBlock(title: title, addTitle: title, items: order, candidates: rows, inline: true)
    }
}

struct SystemActionsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.systemActions
    let titleKey = "系统动作"
    let subtitleKey = "常用 macOS 系统开关与动作"
    let iconAsset = "Settings-systemActions"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        let menuBarIconTarget = app.preferences.systemActionsEnabled ? "system-actions-menubar-icon" : "system-actions-enabled"
        let menuBarItems: [SettingsSearchItem] = [
            SettingsSearchItem(
                id: "system-actions-menubar-icon",
                title: L10n.text("显示菜单栏图标"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["system", "switch", "menu bar", "status bar", "icon", "one switch", "ghostcook",
                           "系统动作", "开关", "菜单栏", "图标", "浮层"],
                destination: .extensionModule(.systemActions, highlightID: menuBarIconTarget)
            ),
            SettingsSearchItem(
                id: "system-actions-menubar-items",
                title: L10n.text("菜单栏开关项", table: .systemActions),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["system", "switch", "menu bar", "customize", "order",
                           "系统动作", "菜单栏", "开关项", "自定义", "排序"],
                destination: .extensionModule(.systemActions, highlightID: app.isSystemActionsMenuBarIconVisible
                    ? "system-actions-menubar-items" : menuBarIconTarget)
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
