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
                let localized = NSLocalizedString(action.titleKey, comment: "")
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
                        searchIdentifier: "system-action-search",
                        searchWidth: SettingsMetrics.searchFieldWidth
                    ) {
                        if !enabled {
                            SettingsStatusBadge(title: NSLocalizedString("已停用", comment: ""), tone: .warning)
                        }
                    }
                } content: {
                    Section {
                        Toggle(isOn: $app.preferences.systemActionsEnabled) {
                            SettingsRowLabel(
                                title: NSLocalizedString("启用系统动作", comment: ""),
                                subtitle: NSLocalizedString("在启动器中按需搜索并执行 macOS 系统开关与动作，未搜索时无后台开销", comment: "")
                            )
                        }
                        .accessibilityIdentifier("system-actions-enabled")

                        if enabled, let state = accessibilityState, state != .authorized {
                            HStack(spacing: SettingsMetrics.rowSpacing) {
                                SettingsRowLabel(
                                    title: NSLocalizedString("部分开关需要辅助功能权限", comment: ""),
                                    subtitle: NSLocalizedString("专注模式、低电量/高能耗模式与键盘清洁依赖辅助功能权限", comment: "")
                                )
                                Spacer(minLength: 12)
                                SettingsButton(NSLocalizedString("去授权", comment: "")) {
                                    PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                                }
                            }
                        }
                    }

                    if filteredGroups.isEmpty {
                        Section {
                            Text(NSLocalizedString("未找到匹配的系统动作", comment: ""))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    } else {
                        ForEach(filteredGroups, id: \.group) { section in
                            Section(NSLocalizedString(section.group.titleKey, comment: "")) {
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
            Toggle(NSLocalizedString(action.titleKey, comment: ""), isOn: Binding(
                get: { isEnabled },
                set: { visible in
                    if visible { app.preferences.disabledSystemActions.remove(action.id.rawValue) }
                    else { app.preferences.disabledSystemActions.insert(action.id.rawValue) }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!featureEnabled)
            .help(NSLocalizedString("在启动器中显示此系统动作", comment: ""))
            .accessibilityIdentifier("system-action-enabled-" + action.id.rawValue)

            LauncherFunctionIcon(kind: .systemAction(action.sfSymbol, action.group))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: 6) {
                    Text(NSLocalizedString(action.titleKey, comment: ""))
                        .lineLimit(1)
                    if action.needsConfirmation {
                        SettingsStatusBadge(title: NSLocalizedString("需确认", comment: ""), tone: .warning)
                    }
                }
                Text(NSLocalizedString(action.detailKey, comment: ""))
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
