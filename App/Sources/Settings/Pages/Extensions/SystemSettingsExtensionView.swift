import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Built-in macOS System Settings panes with configurable aliases, global hotkeys, and Launcher visibility.
struct SystemSettingsExtensionView: View {
    @Bindable var app: AppModel
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: SystemSettingID?

    private var enabled: Bool { app.preferences.systemSettingsEnabled }

    private var filteredGroups: [(group: SystemSettingGroup, panes: [SystemSettingPane])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SystemSettingCatalog.grouped() }
        return SystemSettingCatalog.grouped().compactMap { section in
            let matches = section.panes.filter { pane in
                let localized = L10n.text(pane.titleKey, table: .systemSettings)
                let alias = app.preferences.systemSettingAlias(pane.id)
                let shortcut = app.preferences.systemSettingHotKey(pane.id)?.label ?? ""
                return pane.titleKey.localizedStandardContains(term)
                    || localized.localizedStandardContains(term)
                    || pane.englishTitle.localizedStandardContains(term)
                    || alias.localizedStandardContains(term)
                    || shortcut.localizedStandardContains(term)
                    || pane.defaultSearchAliases.contains(where: { $0.localizedStandardContains(term) })
                    || PinyinMatcher.matches(term, in: pane.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.systemSettings.title)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索系统设置项或关键词",
                    placeholderTable: .systemSettings,
                    searchIdentifier: "system-setting-search"
                ) {
                    if !enabled {
                        SettingsStatusBadge(title: L10n.text("已停用"), tone: .warning)
                    }
                }
            } content: {
                Section {
                    Toggle(
                        L10n.text("启用系统设置", table: .systemSettings),
                        isOn: $app.preferences.systemSettingsEnabled
                    )
                    .accessibilityIdentifier("system-settings-enabled")
                }

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(L10n.text("指令与快捷键")) {
                        PanelShortcutRow(app: app, panel: .systemSettings)
                        LauncherSearchCommandRow(app: app, commandID: "systemSettings")
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                }

                let groups = filteredGroups
                if groups.isEmpty {
                    Section {
                        Text(L10n.text("未找到匹配的系统设置项", table: .systemSettings))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                } else {
                    ForEach(groups, id: \.group) { section in
                        Section(L10n.text(section.group.titleKey, table: .systemSettings)) {
                            ForEach(section.panes) { pane in
                                SystemSettingCommandRow(
                                    app: app,
                                    pane: pane,
                                    featureEnabled: enabled,
                                    aliasFocus: $focusedAlias
                                )
                                .commandLinkMenu(app, .systemSetting, pane.id.rawValue)
                                .settingsHighlightTarget("sys-setting-\(pane.id.rawValue)", router: app.settingsRouter)
                            }
                        }
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter)
        }
    }
}

struct SystemSettingCommandRow: View {
    @Bindable var app: AppModel
    let pane: SystemSettingPane
    let featureEnabled: Bool
    var aliasFocus: FocusState<SystemSettingID?>.Binding

    private var isEnabled: Bool { app.preferences.isSystemSettingEnabled(pane.id) }
    private var shortcut: LauncherActionShortcut? { app.preferences.systemSettingHotKey(pane.id) }
    private var registrationError: String? { app.systemSettingHotKeyErrors[pane.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let title = L10n.text(pane.titleKey, table: .systemSettings)
            SettingsCommandRow(title: title, actions: [
                .action(L10n.text("打开系统设置"), icon: "arrow.up.right") {
                    if !ToolService.openSystemSetting(pane.id) {
                        WindowRoomHUD.shared.show(L10n.text("无法打开此系统设置项", table: .systemSettings), kind: .error)
                    }
                },
                .action(L10n.text("清除快捷键", table: .systemSettings), icon: "xmark", disabled: shortcut == nil) {
                    app.shortcutCoordinator.clearSystemSettingHotKey(pane.id)
                },
            ], editing: aliasFocus.wrappedValue == pane.id) {
                LauncherFunctionIcon(kind: .systemSetting(pane))
                    .accessibilityHidden(true)
                Text(title).lineLimit(1).help(title)
            } controls: {
                SystemSettingAliasField(
                    app: app,
                    paneID: pane.id,
                    focus: aliasFocus
                )
                .disabled(!featureEnabled || !isEnabled)
                .opacity((featureEnabled && isEnabled) ? 1 : 0.45)

                HotKeyRecorder(
                    label: shortcut?.label ?? "",
                    allowsPlainKey: false,
                    allowsDoubleTapModifier: false,
                    onClear: { app.shortcutCoordinator.clearSystemSettingHotKey(pane.id) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applySystemSettingHotKey(pane.id, code: code, modifiers: modifiers, label: label)
                    }
                )
                .accessibilityIdentifier("system-setting-hotkey-" + pane.id.rawValue)

                Toggle(title, isOn: Binding(
                    get: { isEnabled },
                    set: { visible in
                        if visible {
                            app.preferences.disabledSystemSettings.remove(pane.id.rawValue)
                        } else {
                            app.preferences.disabledSystemSettings.insert(pane.id.rawValue)
                        }
                    }
                ))
                .toggleStyle(SettingsCheckboxStyle())
                .disabled(!featureEnabled)
                .help(L10n.text("在启动器中显示此系统设置项", table: .systemSettings))
                .accessibilityIdentifier("system-setting-enabled-" + pane.id.rawValue)
            }

            if let registrationError, !registrationError.isEmpty {
                Text(registrationError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .padding(.leading, 34)
            }
        }
        .compactCommandRow()
    }
}

private struct SystemSettingAliasField: View {
    @Bindable var app: AppModel
    let paneID: SystemSettingID
    var focus: FocusState<SystemSettingID?>.Binding
    @State private var draft = ""
    @State private var problem: String?
    @Environment(\.colorScheme) private var scheme

    private var focused: Bool { focus.wrappedValue == paneID }

    var body: some View {
        TextField(NSLocalizedString("关键词", comment: ""), text: $draft)
            .labelsHidden()
            .accessibilityLabel(NSLocalizedString("关键词", comment: ""))
            .accessibilityIdentifier("system-setting-alias-" + paneID.rawValue)
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, design: .monospaced))
            .focused(focus, equals: paneID)
            .settingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: 8)
            .frame(width: SettingsMetrics.keywordInputWidth)
            .help(problem ?? NSLocalizedString("关键词", comment: ""))
            .onSubmit(commit)
            .onAppear { draft = app.preferences.systemSettingAlias(paneID) }
            .onChange(of: draft) { _, _ in problem = nil }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = app.preferences.systemSettingAlias(paneID)
        guard trimmed != current else {
            draft = trimmed
            return
        }
        if trimmed.isEmpty {
            app.preferences.systemSettingAliases.removeValue(forKey: paneID.rawValue)
            draft = ""
            return
        }
        if let message = app.commandCoordinator.systemSettingAliasProblem(trimmed, excluding: paneID) {
            problem = message
            draft = current
            WindowRoomHUD.shared.show(message, kind: .error)
        } else {
            app.preferences.systemSettingAliases[paneID.rawValue] = trimmed
            draft = trimmed
        }
    }
}

struct SystemSettingsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.systemSettings
    let titleKey = "系统设置"
    let subtitleKey = "macOS 系统设置面板直达与全局快捷键"
    let localizationTable = AppStringsTable.systemSettings
    let iconAsset = "MingCute-tool"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return SystemSettingCatalog.all.map { pane in
            let localized = L10n.text(pane.titleKey, table: .systemSettings)
            let alias = app.preferences.systemSettingAlias(pane.id)
            let shortcut = app.preferences.systemSettingHotKey(pane.id)?.label ?? ""
            return SettingsSearchItem(
                id: "sys-setting-\(pane.id.rawValue)",
                title: localized,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ([pane.englishTitle, pane.titleKey, alias, shortcut] + pane.defaultSearchAliases).filter { !$0.isEmpty },
                destination: .extensionModule(.systemSettings, highlightID: "sys-setting-\(pane.id.rawValue)")
            )
        }
    }
}
