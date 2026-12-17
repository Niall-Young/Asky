import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Native macOS system actions and toggles.
struct SystemActionsSettingsView: View {
    @Bindable var app: AppModel
    @State private var query = ""
    @State private var accessibilityState: PermissionState?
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

                if filteredGroups.isEmpty {
                    Section {
                        Text(L10n.text("未找到匹配的系统动作", table: .systemActions))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                } else {
                    ForEach(filteredGroups, id: \.group) { section in
                        Section(L10n.text(section.group.titleKey, table: .systemActions)) {
                            ForEach(section.actions) { action in
                                SystemActionSettingsRow(
                                    app: app,
                                    action: action,
                                    featureEnabled: enabled,
                                    aliasFocus: $focusedAlias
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

    private var isEnabled: Bool { app.preferences.isSystemActionEnabled(action.id) }

    var body: some View {
        let title = L10n.text(action.titleKey, table: .systemActions)
        let shortcut = CommandShortcut(app: app, panel: .systemAction(action.id))
        SettingsCommandRow(title: title, actions: [shortcut.menuItem], editing: aliasFocus.wrappedValue == action.id) {
            LauncherFunctionIcon(kind: .systemAction(action))
                .accessibilityHidden(true)
            Text(title).lineLimit(1).help(title)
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
