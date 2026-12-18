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
        app.preferences.snippetsEnabled
    }

    private var autoExpandEnabled: Bool {
        app.preferences.snippetAutoExpandEnabled
    }

    private var filteredSnippets: [Snippet] {
        SnippetSearch.search(query, in: app.snippets, includeDisabled: true, searchFields: SnippetCommand.searchFields).map(\.snippet)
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
                        app.onOpenLauncherForm?(.snippet(SnippetForm(editing: nil)))
                    }
                    .disabled(!enabled)
                    .accessibilityIdentifier("snippets-create-button")
                }
            } content: {
                Section {
                    Toggle(L10n.text("启用文本片段"), isOn: $app.preferences.snippetsEnabled)
                    Toggle(L10n.text("展开预览", table: .snippets), isOn: $app.preferences.snippetPreviewEnabled)
                        .disabled(!enabled)
                        .settingsHighlightTarget("snippet-preference-show_preview", router: app.settingsRouter)
                }
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(L10n.text("指令与快捷键")) {
                        ForEach(PanelCommand.snippetCommands) { panel in
                            PanelShortcutRow(app: app, panel: panel)
                        }
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.5)
                }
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
                .disabled(!enabled)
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
                .disabled(!enabled)
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
        .modifier(AccessibilityPermissionObserver(
            state: $accessibilityState,
            refreshOnChange: app.preferences.snippetAutoExpandEnabled
        ))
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
                let result = app.shortcutCoordinator.validateHotKey(.snippet(snippet.id), code: code, modifiers: modifiers)
                guard result == .accepted else { return result }
                app.preferences.snippetHotKeys[snippet.id] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                return .accepted
            }
            .help(app.snippetHotKeyErrors[snippet.id] ?? L10n.text("快捷键"))
        } checkbox: {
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
                app.onOpenLauncherForm?(.snippet(SnippetForm(editing: snippet)))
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
        let previewID = "snippet-preference-show_preview"
        items.append(SettingsSearchItem(id: previewID, title: L10n.text("展开预览", table: .snippets), breadcrumb: crumb,
            iconAsset: iconAsset, keywords: ["展开预览"], destination: .extensionModule(.snippets, highlightID: previewID)))
        for snippet in app.snippets {
            items.append(SettingsSearchItem(
                id: "snippet-\(snippet.id)",
                title: snippet.name,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: [snippet.normalizedKeyword, snippet.previewLine, "snippet", "文本片段"].filter { !$0.isEmpty } + SnippetCommand.searchFields.compactMap { snippet.attributes?[$0] },
                destination: .extensionModule(.snippets, highlightID: "snippet-\(snippet.id)")
            ))
        }
        return items
    }
}
