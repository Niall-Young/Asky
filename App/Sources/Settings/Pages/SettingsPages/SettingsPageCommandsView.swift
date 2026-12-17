import SwiftUI
import Contracts
import Theme

/// Sidebar page "Asky 设置" (Raycast's "Raycast Settings" equivalent): every Settings page can get a
/// Launcher alias, a global hotkey, and be shown or hidden in Launcher root search.
struct SettingsPageCommandsView: View {
    @Bindable var app: AppModel

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedAlias: SettingsTab?

    private var groups: [(group: SettingsSidebarGroup, tabs: [SettingsTab])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = Set(SettingsPageCommands.availableTabs(in: app))
        return SettingsSidebarGroup.allCases.compactMap { group in
            let tabs = group.tabs.filter { tab in
                guard available.contains(tab) else { return false }
                guard !term.isEmpty else { return true }
                let alias = app.preferences.settingsPageAlias(tab)
                return tab.title.localizedStandardContains(term)
                    || alias.localizedStandardContains(term)
                    || group.title.localizedStandardContains(term)
                    || PinyinMatcher.matches(term, in: tab.title)
            }
            return tabs.isEmpty ? nil : (group, tabs)
        }
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.settingsPages.title)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索设置页面或别名",
                    searchIdentifier: "settings-page-search"
                ) {
                    EmptyView()
                }
            } content: {
                let sections = groups
                if sections.isEmpty {
                    Section {
                        Text(L10n.text("未找到匹配的功能或指令")).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
                ForEach(Array(sections.enumerated()), id: \.element.group) { index, section in
                    Section {
                        ForEach(section.tabs) { tab in
                            SettingsPageCommandRow(app: app, tab: tab, aliasFocus: $focusedAlias)
                                .settingsHighlightTarget("settings-page-\(tab.rawValue)", router: app.settingsRouter)
                        }
                    } header: {
                        Text(section.group.title)
                    } footer: {
                        if index == sections.count - 1 {
                            Text(L10n.text("在启动器中输入页面名称或别名即可直接打开对应设置页，也可绑定全局快捷键"))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                        }
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter)
        }
    }
}

private struct SettingsPageCommandRow: View {
    @Bindable var app: AppModel
    let tab: SettingsTab
    var aliasFocus: FocusState<SettingsTab?>.Binding

    private var isVisible: Bool { app.preferences.isSettingsPageCommandVisible(tab) }
    private var shortcut: LauncherActionShortcut? { app.preferences.settingsPageHotKey(tab) }
    private var registrationError: String? { app.settingsPageHotKeyErrors[tab.rawValue] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let title = tab.title
            SettingsCommandRow(title: title, actions: [
                .action(L10n.text("打开"), icon: "arrow.up.right") {
                    SettingsPageCommands.open(tab, in: app)
                },
                .action(L10n.text("清除快捷键"), icon: "xmark", disabled: shortcut == nil) {
                    app.shortcutCoordinator.clearSettingsPageHotKey(tab)
                },
            ], editing: aliasFocus.wrappedValue == tab) {
                Image(tab.iconAsset)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text(title).lineLimit(1).help(title)
            } controls: {
                SettingsPageAliasField(app: app, tab: tab, focus: aliasFocus)
                    .disabled(!isVisible)
                    .opacity(isVisible ? 1 : 0.45)

                HotKeyRecorder(
                    label: shortcut?.label ?? "",
                    allowsPlainKey: false,
                    allowsDoubleTapModifier: false,
                    onClear: { app.shortcutCoordinator.clearSettingsPageHotKey(tab) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applySettingsPageHotKey(tab, code: code, modifiers: modifiers, label: label)
                    }
                )
                .accessibilityIdentifier("settings-page-hotkey-" + tab.rawValue)

                Toggle(title, isOn: Binding(
                    get: { isVisible },
                    set: { app.setSettingsPageCommandVisible(tab, $0) }
                ))
                .toggleStyle(SettingsCheckboxStyle())
                .help(L10n.text("在启动器中显示此设置入口"))
                .accessibilityIdentifier("settings-page-visible-" + tab.rawValue)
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

private struct SettingsPageAliasField: View {
    @Bindable var app: AppModel
    let tab: SettingsTab
    var focus: FocusState<SettingsTab?>.Binding
    @State private var draft = ""
    @State private var problem: String?
    @Environment(\.colorScheme) private var scheme

    private var focused: Bool { focus.wrappedValue == tab }

    var body: some View {
        TextField(NSLocalizedString("别名", comment: ""), text: $draft)
            .labelsHidden()
            .accessibilityLabel(NSLocalizedString("别名", comment: ""))
            .accessibilityIdentifier("settings-page-alias-" + tab.rawValue)
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, design: .monospaced))
            .focused(focus, equals: tab)
            .settingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: 8)
            .frame(width: SettingsMetrics.keywordInputWidth)
            .help(problem ?? NSLocalizedString("别名", comment: ""))
            .onSubmit(commit)
            .onAppear { draft = app.preferences.settingsPageAlias(tab) }
            .onChange(of: draft) { _, _ in problem = nil }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != app.preferences.settingsPageAlias(tab) else {
            draft = trimmed
            return
        }
        if let message = app.setSettingsPageAlias(trimmed, for: tab) {
            problem = message
            draft = app.preferences.settingsPageAlias(tab)
            WindowRoomHUD.shared.show(message, kind: .error)
        } else {
            draft = trimmed
        }
    }
}
