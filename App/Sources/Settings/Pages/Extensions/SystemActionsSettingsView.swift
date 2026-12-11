import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Extension subpage for built-in native macOS system actions and toggles.
struct SystemActionsSettingsView: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""
    @State private var accessibilityState: PermissionState?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: SystemActionID?
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { app.preferences.systemActionsEnabled }

    private var filteredGroups: [(group: SystemActionGroup, actions: [SystemAction])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SystemActionCatalog.grouped() }
        return SystemActionCatalog.grouped().compactMap { section in
            let matches = section.actions.filter { action in
                let localized = L10n.text(action.titleKey, table: .systemActions)
                let alias = app.preferences.systemActionAlias(action.id)
                return action.titleKey.localizedStandardContains(term)
                    || localized.localizedStandardContains(term)
                    || action.englishTitle.localizedStandardContains(term)
                    || alias.localizedStandardContains(term)
                    || action.defaultSearchAliases.contains(where: { $0.localizedStandardContains(term) })
                    || PinyinMatcher.matches(term, in: action.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: SettingsExtensionID.systemActions.title, onBack: onBack)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm {
                    SettingsToolbarBar(
                        query: $query,
                        focus: $searchFocused,
                        placeholder: "搜索系统动作或关键词",
                        placeholderTable: .systemActions,
                        searchIdentifier: "system-action-search",
                        searchWidth: SettingsMetrics.searchFieldWidth
                    ) {
                        if !enabled {
                            SettingsStatusBadge(title: L10n.text("已停用"), tone: .warning)
                        }
                    }
                } content: {
                    Section {
                        Toggle(isOn: $app.preferences.systemActionsEnabled) {
                            SettingsRowLabel(
                                title: L10n.text("启用系统动作", table: .systemActions),
                                subtitle: L10n.text("在启动器中按需搜索并执行 macOS 系统开关与动作，未搜索时无后台开销", table: .systemActions)
                            )
                        }
                        .accessibilityIdentifier("system-actions-enabled")

                        if enabled, let state = accessibilityState, state != .authorized {
                            HStack(spacing: SettingsMetrics.rowSpacing) {
                                SettingsRowLabel(
                                    title: L10n.text("部分开关需要辅助功能权限", table: .systemActions),
                                    subtitle: L10n.text("专注模式、低电量/高能耗模式与键盘清洁依赖辅助功能权限", table: .systemActions)
                                )
                                Spacer(minLength: 12)
                                SettingsButton(L10n.text("去授权")) {
                                    PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                                }
                            }
                        }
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
                                    .settingsHighlightTarget("sys-action-\(action.id.rawValue)", router: app.settingsRouter)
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

struct SystemActionSettingsRow: View {
    @Bindable var app: AppModel
    let action: SystemAction
    let featureEnabled: Bool
    var aliasFocus: FocusState<SystemActionID?>.Binding

    private var isEnabled: Bool { app.preferences.isSystemActionEnabled(action.id) }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(L10n.text(action.titleKey, table: .systemActions), isOn: Binding(
                get: { isEnabled },
                set: { visible in
                    if visible { app.preferences.disabledSystemActions.remove(action.id.rawValue) }
                    else { app.preferences.disabledSystemActions.insert(action.id.rawValue) }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!featureEnabled)
            .help(L10n.text("在启动器中显示此系统动作", table: .systemActions))
            .accessibilityIdentifier("system-action-enabled-" + action.id.rawValue)

            LauncherFunctionIcon(kind: .systemAction(action.sfSymbol, action.group))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: 6) {
                    Text(L10n.text(action.titleKey, table: .systemActions))
                        .lineLimit(1)
                    if action.needsConfirmation {
                        SettingsStatusBadge(title: L10n.text("需确认", table: .systemActions), tone: .warning)
                    }
                }
                Text(L10n.text(action.detailKey, table: .systemActions))
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            SystemActionAliasField(
                app: app,
                actionID: action.id,
                focus: aliasFocus
            )
            .disabled(!featureEnabled || !isEnabled)
            .opacity((featureEnabled && isEnabled) ? 1 : 0.45)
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
            .settingsInputSurface(scheme: scheme, focused: focused)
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
    let subtitleKey = "锁屏、深色模式、保持唤醒、清理与常用 macOS 系统开关"
    let iconAsset = "Settings-systemActions"

    func hubSummary(app: AppModel, installedPluginCount: Int) -> String {
        guard app.preferences.systemActionsEnabled else { return L10n.text("已停用") }
        let enabledCount = SystemActionCatalog.all.count - app.preferences.disabledSystemActionIDs.count
        return L10n.format("已启用 %d 项", enabledCount)
    }

    func hubToggleBinding(app: AppModel) -> Binding<Bool>? {
        Binding(
            get: { app.preferences.systemActionsEnabled },
            set: { app.preferences.systemActionsEnabled = $0 }
        )
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return SystemActionCatalog.all.map { action in
            let localized = L10n.text(action.titleKey, table: .systemActions)
            let alias = app.preferences.systemActionAlias(action.id)
            return SettingsSearchItem(
                id: "sys-action-\(action.id.rawValue)",
                title: localized,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ([action.englishTitle, action.titleKey, alias] + action.defaultSearchAliases).filter { !$0.isEmpty },
                destination: .extensionModule(.systemActions, highlightID: "sys-action-\(action.id.rawValue)")
            )
        }
    }

    func makeRootView(app: AppModel, onBack: @escaping () -> Void) -> AnyView {
        AnyView(SystemActionsSettingsView(app: app, onBack: onBack))
    }
}
