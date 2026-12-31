import AppKit
import Contracts
import SwiftUI
import ToolService

/// Snippets and opt-in global keyword auto-expansion.
struct SnippetsExtensionSettingsView: View {
    @Bindable var app: AppModel

    private struct SearchInput: Equatable {
        let query: String
        let snippets: [Snippet]
    }

    @State private var query = ""
    @State private var filteredSnippets: [Snippet] = []

    private var enabled: Bool {
        app.preferences.snippetsEnabled
    }

    private var autoExpandEnabled: Bool {
        app.preferences.snippetAutoExpandEnabled
    }

    var body: some View {
        let ids = PanelCommand.snippetCommands.map(\.id)
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        LauncherCatalogPage(app: app, tab: .snippets, commands: ids,
            search: .init(query: $query, prompt: L10n.text("搜索片段名称、别名或内容", table: .snippets),
                          identifier: "snippets-search"),
            extraChords: app.preferences.snippetHotKeys.values.map(\.label)) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用文本片段"), isOn: $app.preferences.snippetsEnabled)
                FeatureSwitchRow(title: L10n.text("全局别名自动展开", table: .snippets),
                                 isOn: $app.preferences.snippetAutoExpandEnabled)
                    .accessibilityIdentifier("snippets-auto-expand-toggle")
                    .settingsHighlightTarget("snippets-auto-expand", router: app.settingsRouter)
                    .disabled(!enabled)
            }
            if !searching { LauncherCatalogCommands(app: app, ids: ids) }
            ExcludedApplicationsBlock(app: app)
            .disabled(!enabled)
            if autoExpandEnabled {
                DSFormCardBlock(heading: L10n.text("系统权限")) {
                    FeaturePermissionCell(permission: .accessibility, toast: app.settingsToast)
                }
                .disabled(!enabled)
            }
            LauncherCatalogSection(title: L10n.text("文本片段")) {
                if !searching {
                    DSAddActionCell(title: L10n.text("新建文本片段")) {
                        app.onOpenLauncherForm?(.snippet(SnippetForm(editing: nil)))
                    }
                    .accessibilityIdentifier("snippets-create-button")
                }
            } content: {
                if filteredSnippets.isEmpty {
                    LauncherCatalogEmpty(message: searching ? L10n.text("没有匹配的文本片段")
                        : L10n.text("暂无文本片段", table: .snippets), symbol: .snippets)
                } else {
                    LazyVStack(spacing: DSSpacing.none) {
                        ForEach(filteredSnippets) { snippet in snippetRow(snippet) }
                    }
                }
            }
            .disabled(!enabled)
        }
        .onChange(of: SearchInput(query: query, snippets: app.snippets), initial: true) { _, input in
            filteredSnippets = SnippetSearch.search(input.query, in: input.snippets, includeDisabled: true, searchFields: SnippetCommand.searchFields).map(\.snippet)
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
    }

    private func snippetRow(_ snippet: Snippet) -> some View {
        let id = snippet.id
        let shortcut = LauncherCatalogShortcut(label: app.preferences.snippetHotKeys[id]?.label ?? "",
            error: app.snippetHotKeyErrors[id],
            clear: { app.preferences.snippetHotKeys.removeValue(forKey: id) },
            apply: { code, modifiers, label in
                guard app.snippets.contains(where: { $0.id == id }) else { return .rejected("") }
                let result = app.shortcutCoordinator.validateHotKey(.snippet(id), code: code, modifiers: modifiers)
                guard result == .accepted else { return result }
                app.preferences.snippetHotKeys[id] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                return .accepted
            })
        return LauncherCatalogRow(app: app, title: snippet.name, detail: snippet.previewLine, icon: .snippets,
            aliasID: "snippet-keyword-" + id, alias: snippet.normalizedKeyword,
            save: {
                guard app.snippets.contains(where: { $0.id == id }) else { return .success("") }
                return app.commandCoordinator.saveSnippetKeyword($0, for: id)
            }, shortcut: shortcut, record: snippetActions(snippet)) {
                DSCellGlyph(symbol: Snippet.listGlyph, size: LauncherIconTile.size)
                    .foregroundStyle(DSColor.Icon.secondary)
            }
        .commandLinkMenu(app, .snippet, snippet.id)
        .settingsHighlightTarget("snippet-\(snippet.id)", router: app.settingsRouter)
    }

    private func snippetActions(_ snippet: Snippet) -> SettingsRecordActions {
        SettingsRecordActions(edit: {
            app.onOpenLauncherForm?(.snippet(SnippetForm(editing: snippet)))
        }, enabled: app.recordEnabled(.snippet(snippet.id)), delete: {
            let window = NSApp.keyWindow
            Task { @MainActor in
                if await app.confirmSnippetDeletion(snippet, in: window) {
                    app.settingsToast.showSuccess(L10n.text("已删除文本片段", table: .snippets))
                }
            }
        })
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
                title: L10n.text("全局别名自动展开", table: .snippets),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["snippets", "文本片段", "自动展开", "别名", "占位符", "expand", "alias", "placeholder"],
                destination: .extensionModule(.snippets, highlightID: "snippets-auto-expand")
            ),
        ]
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
