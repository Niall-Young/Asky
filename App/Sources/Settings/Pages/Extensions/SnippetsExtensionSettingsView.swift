import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Snippets and opt-in global keyword auto-expansion.
struct SnippetsExtensionSettingsView: View {
    @Bindable var app: AppModel

    @State private var query = ""
    @State private var accessibilityState: PermissionState?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedKeyword: String?
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool {
        app.systemPlugins.active(.snippets)
    }

    private var autoExpandEnabled: Bool {
        app.preferences.snippetAutoExpandEnabled
    }

    private var filteredSnippets: [Snippet] {
        SnippetSearch.search(query, in: app.snippets, includeDisabled: true, searchFields: app.systemPlugins.snippets?.interface?.searchFields ?? []).map(\.snippet)
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.snippets.title)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索片段名称、关键词或内容",
                    placeholderTable: .snippets,
                    searchIdentifier: "snippets-search"
                ) {
                    SettingsButton(L10n.text("新建片段", table: .snippets), systemImage: "plus") {
                        app.onEditSnippet?(nil)
                    }
                    .accessibilityIdentifier("snippets-create-button")
                }
            } content: {
                ForEach(sections, id: \.self) { section in
                    content(section)
                }
            }
        }
        .task {
            await refreshAccessibility()
        }
        .onChange(of: app.preferences.snippetAutoExpandEnabled) { _, _ in
            Task { await refreshAccessibility() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAccessibility() }
        }
    }

    private var sections: [SystemPlugin.SnippetInterface.Section] {
        app.systemPlugins.snippets?.interface?.settings ?? [.enabled, .commands, .expansion, .collection]
    }

    private var commands: [PanelCommand] {
        guard let ids = app.systemPlugins.snippets?.interface?.commands else { return PanelCommand.snippetCommands }
        return ids.compactMap { id in PanelCommand.snippetCommands.first { $0.id == id } }
    }

    @ViewBuilder private func content(_ section: SystemPlugin.SnippetInterface.Section) -> some View {
        switch section {
        case .enabled:
            Section {
                Toggle(L10n.text("启用文本片段"), isOn: app.pluginBinding(.snippets))
                ForEach(app.systemPlugins.snippets?.interface?.settingsFields ?? []) { field in
                    if app.showsSnippetField(field.visibleWhen) {
                        let value = Binding(get: { app.preferences.snippetLayoutSettings[field.id] ?? field.defaultValue },
                                            set: { app.preferences.snippetLayoutSettings[field.id] = $0 })
                        PluginPreferenceRow(field: field, value: value)
                            .settingsHighlightTarget("snippet-preference-" + field.id, router: app.settingsRouter)
                    }
                }
            }
        case .commands:
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section(L10n.text("指令与快捷键")) {
                    ForEach(commands) { panel in
                        PanelShortcutRow(app: app, panel: panel)
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
            }
        case .expansion:
            Section(L10n.text("全局自动展开", table: .snippets)) {
                Toggle(
                    L10n.text("全局关键词自动展开", table: .snippets),
                    isOn: $app.preferences.snippetAutoExpandEnabled
                )
                .accessibilityIdentifier("snippets-auto-expand-toggle")
                .settingsHighlightTarget("snippets-auto-expand", router: app.settingsRouter)

                if autoExpandEnabled, let state = accessibilityState, state != .authorized {
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        Text(L10n.text("需要辅助功能权限"))
                        Spacer(minLength: 12)
                        SettingsButton(L10n.text("去授权")) {
                            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                        }
                    }
                }

                SettingsNavigationRow(
                    L10n.text("排除的应用"),
                    value: L10n.format("%d 项", app.settings.clipboardExcludedApps.count)
                ) {
                    app.settingsRouter.extensionPath.append(.clipboardExcludedApps)
                }
            }
        case .collection:
            Section(L10n.text("文本片段")) {
                if filteredSnippets.isEmpty {
                    Text(
                        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? L10n.text("暂无文本片段", table: .snippets)
                            : L10n.text("没有匹配的文本片段")
                    )
                    .foregroundStyle(ThemeColor.kTextSubtle)
                } else {
                    ForEach(filteredSnippets) { snippet in
                        snippetRow(snippet)
                    }
                }
            }
        }
    }

    private func snippetRow(_ snippet: Snippet) -> some View {
        SettingsCommandRow(title: snippet.name, actions: snippetActions(snippet),
                           editing: focusedKeyword == snippet.id) {
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                Text(snippet.name)
                    .font(.system(size: SettingsMetrics.rowTitleSize))
                    .foregroundStyle(snippet.enabled ? ThemeColor.kText : ThemeColor.kTextSubtle)
                    .lineLimit(1)
                Text(snippet.previewLine.isEmpty ? " " : snippet.previewLine)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
            }
        } controls: {
            SettingsKeywordField(
                placeholder: L10n.text("关键词"),
                accessibilityLabel: snippet.name + " " + L10n.text("关键词"),
                identifier: "snippet-keyword-\(snippet.id)",
                initialValue: snippet.normalizedKeyword,
                width: SettingsMetrics.keywordInputWidth,
                focus: $focusedKeyword,
                focusValue: snippet.id,
                onCommit: { app.commandCoordinator.saveSnippetKeyword($0, for: snippet.id) }
            )

            HotKeyRecorder(
                label: app.preferences.snippetHotKeys[snippet.id]?.label ?? "",
                allowsPlainKey: false,
                onClear: { app.preferences.snippetHotKeys.removeValue(forKey: snippet.id) },
                onRecordingChange: { app.onHotKeyRecordingChange?($0) }
            ) { code, modifiers, label in
                if let message = app.shortcutCoordinator.conflictMessage(for: .snippet(snippet.id), code: code, modifiers: modifiers) {
                    return .rejected(message)
                }
                guard app.onHotKeyProbe?(code, modifiers) != false else {
                    return .rejected(L10n.text("组合键已被占用，请换一个"))
                }
                app.preferences.snippetHotKeys[snippet.id] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                return .accepted
            }
            .help(app.snippetHotKeyErrors[snippet.id] ?? L10n.text("快捷键"))

            Toggle(snippet.name, isOn: Binding(
                get: { snippet.enabled },
                set: { app.setSnippetEnabled(id: snippet.id, enabled: $0) }
            ))
            .toggleStyle(SettingsCheckboxStyle())
            .accessibilityIdentifier("snippet-enabled-\(snippet.id)")
        }
        .commandLinkMenu(app, .snippet, snippet.id)
        .settingsHighlightTarget("snippet-\(snippet.id)", router: app.settingsRouter)
    }

    private func snippetActions(_ snippet: Snippet) -> [SettingsMoreMenuItem] {
        [
            .action(L10n.text("编辑片段", table: .snippets), icon: "edit-3") {
                app.onEditSnippet?(snippet)
            },
            .action(L10n.text("清除快捷键", table: .windowManagement), icon: "delete-3",
                    disabled: app.preferences.snippetHotKeys[snippet.id] == nil) {
                app.preferences.snippetHotKeys.removeValue(forKey: snippet.id)
            },
            .divider,
            .action(L10n.text("删除片段", table: .snippets), icon: "trash", destructive: true) {
                let window = NSApp.keyWindow
                Task { @MainActor in
                    if await app.confirmSnippetDeletion(snippet, in: window) {
                        app.settingsToast.showSuccess(L10n.text("已删除文本片段", table: .snippets))
                    }
                }
            }
        ]
    }

    private func refreshAccessibility() async {
        let granted = await Task.detached(priority: .utility) {
            AXIsProcessTrusted()
        }.value
        accessibilityState = granted ? .authorized : .denied
    }
}

struct SnippetsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.snippets
    let titleKey = "文本片段"
    let subtitleKey = "快捷展开常用文本"
    let iconAsset = "Settings-snippets"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        var items = [
            SettingsSearchItem(
                id: "snippets-auto-expand",
                title: L10n.text("全局关键词自动展开", table: .snippets),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["snippets", "文本片段", "自动展开", "关键词", "占位符", "expand", "keyword", "placeholder"],
                destination: .extensionModule(.snippets, highlightID: "snippets-auto-expand")
            ),
        ]
        for field in app.systemPlugins.snippets?.interface?.settingsFields ?? [] where app.showsSnippetField(field.visibleWhen) {
            let id = "snippet-preference-" + field.id
            items.append(SettingsSearchItem(id: id, title: L10n.text(field.label, table: .snippets), breadcrumb: crumb,
                iconAsset: iconAsset, keywords: [field.label], destination: .extensionModule(.snippets, highlightID: id)))
        }
        for snippet in app.snippets {
            items.append(SettingsSearchItem(
                id: "snippet-\(snippet.id)",
                title: snippet.name,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: [snippet.normalizedKeyword, snippet.previewLine, "snippet", "文本片段"].filter { !$0.isEmpty } + (app.systemPlugins.snippets?.interface?.searchFields ?? []).compactMap { snippet.attributes?[$0] },
                destination: .extensionModule(.snippets, highlightID: "snippet-\(snippet.id)")
            ))
        }
        return items
    }
}
