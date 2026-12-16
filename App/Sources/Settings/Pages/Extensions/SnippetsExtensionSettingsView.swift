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
        SnippetSearch.search(query, in: app.snippets, includeDisabled: true).map(\.snippet)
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
                Section {
                    Toggle(L10n.text("启用文本片段"), isOn: app.pluginBinding(.snippets))
                    PanelShortcutRow(app: app, panel: .plugin(.snippets))
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
                }
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(NSLocalizedString("搜索指令", comment: "")) {
                        LauncherSearchCommandRow(app: app, commandID: "snippets")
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

    @ViewBuilder
    private func snippetRow(_ snippet: Snippet) -> some View {
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Toggle(snippet.name, isOn: Binding(
                get: { snippet.enabled },
                set: { app.setSnippetEnabled(id: snippet.id, enabled: $0) }
            ))
            .toggleStyle(SettingsCheckboxStyle())
            .accessibilityIdentifier("snippet-enabled-\(snippet.id)")

            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                Text(snippet.name)
                    .font(.system(size: SettingsMetrics.rowTitleSize, weight: .medium))
                    .foregroundStyle(snippet.enabled ? ThemeColor.kText : ThemeColor.kTextSubtle)
                    .lineLimit(1)
                Text(snippet.previewLine.isEmpty ? " " : snippet.previewLine)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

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
            .frame(width: SettingsMetrics.keywordInputWidth)

            HotKeyRecorder(
                label: app.preferences.snippetHotKeys[snippet.id]?.label ?? "",
                allowsPlainKey: false,
                placeholder: L10n.text("快捷键"),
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

            HStack(spacing: 6) {
                Button {
                    app.onEditSnippet?(snippet)
                } label: {
                    Image(mingCute: "pencil", size: 14)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .help(L10n.text("编辑片段", table: .snippets))
                .accessibilityLabel(L10n.text("编辑片段", table: .snippets))
                .accessibilityIdentifier("snippet-edit-\(snippet.id)")

                Button {
                    let window = NSApp.keyWindow
                    Task { @MainActor in
                        if await app.confirmSnippetDeletion(snippet, in: window) {
                            app.settingsToast.showSuccess(L10n.text("已删除文本片段", table: .snippets))
                        }
                    }
                } label: {
                    Image(mingCute: "trash", size: 14)
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .help(L10n.text("删除片段", table: .snippets))
                .accessibilityLabel(L10n.text("删除片段", table: .snippets))
                .accessibilityIdentifier("snippet-delete-\(snippet.id)")
            }
        }
        .commandLinkMenu(app, .snippet, snippet.id)
        .settingsHighlightTarget("snippet-\(snippet.id)", router: app.settingsRouter)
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
        for snippet in app.snippets {
            items.append(SettingsSearchItem(
                id: "snippet-\(snippet.id)",
                title: snippet.name,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: [snippet.normalizedKeyword, snippet.previewLine, "snippet", "文本片段"].filter { !$0.isEmpty },
                destination: .extensionModule(.snippets, highlightID: "snippet-\(snippet.id)")
            ))
        }
        return items
    }
}
