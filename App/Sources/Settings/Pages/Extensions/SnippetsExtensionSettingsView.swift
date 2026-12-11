import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Extension subpage for managing text Snippets and opt-in global keyword auto-expansion.
struct SnippetsExtensionSettingsView: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var query = ""
    @State private var accessibilityState: PermissionState?
    @State private var editingTarget: EditingTarget?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private enum EditingTarget: Identifiable, Equatable {
        case create
        case edit(Snippet)

        var id: String {
            switch self {
            case .create: "create"
            case .edit(let snippet): snippet.id
            }
        }

        var snippet: Snippet? {
            if case .edit(let snippet) = self { return snippet }
            return nil
        }
    }

    private var autoExpandEnabled: Bool {
        app.preferences.snippetAutoExpandEnabled
    }

    private var filteredSnippets: [Snippet] {
        SnippetSearch.search(query, in: app.snippets, includeDisabled: true).map(\.snippet)
    }

    var body: some View {
        SettingsPageScaffold {
            SettingsSubpageHeader(title: SettingsExtensionID.snippets.title, onBack: onBack)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索片段名称、关键词或内容",
                    placeholderTable: .snippets,
                    searchIdentifier: "snippets-search"
                ) {
                    SettingsButton(L10n.text("新建片段", table: .snippets), systemImage: "plus", isProminent: true) {
                        editingTarget = .create
                    }
                    .accessibilityIdentifier("snippets-create-button")
                }
            } content: {
                Section(L10n.text("全局自动展开", table: .snippets)) {
                    Toggle(isOn: $app.preferences.snippetAutoExpandEnabled) {
                        SettingsRowLabel(
                            title: L10n.text("全局关键词自动展开", table: .snippets),
                            subtitle: L10n.text("默认关闭，开启后在任意应用中输入完整关键词将自动替换为片段内容，仅在内存中保留有限后缀缓冲", table: .snippets)
                        )
                    }
                    .accessibilityIdentifier("snippets-auto-expand-toggle")
                    .settingsHighlightTarget("snippets-auto-expand", router: app.settingsRouter)

                    if autoExpandEnabled, let state = accessibilityState, state != .authorized {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            SettingsRowLabel(
                                title: L10n.text("需要辅助功能权限"),
                                subtitle: L10n.text("尚未授予辅助功能权限，全局关键词自动展开无法生效", table: .snippets)
                            )
                            Spacer(minLength: 12)
                            SettingsButton(L10n.text("去授权")) {
                                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                            }
                        }
                    }

                    SettingsNavigationRow(
                        L10n.text("排除的应用 Bundle ID"),
                        subtitle: L10n.text("密码管理器、系统密码输入框及已排除应用中不会触发自动展开", table: .snippets),
                        value: L10n.format("%d 项", app.settings.clipboardExcludedApps.count)
                    ) {
                        app.settingsRouter.extensionPath.append(.clipboardExcludedApps)
                    }
                }

                Section(L10n.text("文本片段")) {
                    if filteredSnippets.isEmpty {
                        Text(
                            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? L10n.text("暂无文本片段，点击右上角新建片段", table: .snippets)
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
        .settingsDialog(isPresented: editingTarget != nil) {
            if let editingTarget {
                SnippetEditorDialog(
                    app: app,
                    initialSnippet: editingTarget.snippet,
                    close: { self.editingTarget = nil }
                )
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
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityIdentifier("snippet-enabled-\(snippet.id)")

            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                HStack(spacing: 8) {
                    Text(snippet.name)
                        .font(.system(size: SettingsMetrics.rowTitleSize, weight: .medium))
                        .foregroundStyle(snippet.enabled ? ThemeColor.kText : ThemeColor.kTextSubtle)
                        .lineLimit(1)
                    if snippet.hasKeyword {
                        SettingsStatusBadge(title: snippet.normalizedKeyword)
                    }
                }
                Text(snippet.previewLine.isEmpty ? " " : snippet.previewLine)
                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    editingTarget = .edit(snippet)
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
                    app.deleteSnippet(id: snippet.id)
                    app.settingsToast.showSuccess(L10n.text("已删除文本片段", table: .snippets))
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
        .settingsHighlightTarget("snippet-\(snippet.id)", router: app.settingsRouter)
    }

    private func refreshAccessibility() async {
        let granted = await Task.detached(priority: .utility) {
            AXIsProcessTrusted()
        }.value
        accessibilityState = granted ? .authorized : .denied
    }
}

private struct SnippetEditorDialog: View {
    let app: AppModel
    let initialSnippet: Snippet?
    let close: () -> Void

    @State private var name: String
    @State private var keyword: String
    @State private var content: String
    @State private var enabled: Bool
    @State private var contentFocused = false
    @State private var errorMessage: String?

    init(app: AppModel, initialSnippet: Snippet?, close: @escaping () -> Void) {
        self.app = app
        self.initialSnippet = initialSnippet
        self.close = close
        _name = State(initialValue: initialSnippet?.name ?? "")
        _keyword = State(initialValue: initialSnippet?.keyword ?? "")
        _content = State(initialValue: initialSnippet?.content ?? "")
        _enabled = State(initialValue: initialSnippet?.enabled ?? true)
    }

    private var isNew: Bool { initialSnippet == nil }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !content.isEmpty
    }

    private var livePreview: String {
        let draft = Snippet(
            id: initialSnippet?.id ?? "__draft__",
            name: name,
            content: content,
            keyword: keyword,
            enabled: enabled
        )
        let rendered = SnippetPasteAction.render(draft, allSnippets: app.snippets)
        return rendered.text
    }

    var body: some View {
        SettingsDialogScaffold(
            title: L10n.text(isNew ? "新建片段" : "编辑片段", table: .snippets),
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: L10n.text("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: L10n.text("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsDialogCard {
                    SettingsDialogCardRow {
                        SettingsTextField(
                            L10n.text("名称"),
                            text: $name,
                            prompt: Text(L10n.text("例如：邮件签名", table: .snippets))
                        )
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        SettingsTextField(
                            L10n.text("关键词"),
                            text: $keyword,
                            prompt: Text(L10n.text("可选，例如 ;sig 或 //date", table: .snippets))
                        )
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        Toggle(L10n.text("启用此片段", table: .snippets), isOn: $enabled)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("片段内容", table: .snippets))
                        .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    SettingsDialogCard {
                        SettingsMultilineTextEditor(
                            text: $content,
                            isFocused: $contentFocused,
                            placeholder: L10n.text("支持 {clipboard}、{date}、{time}、{datetime}、{cursor}、{snippet:名称或关键词}", table: .snippets),
                            accessibilityLabel: L10n.text("片段内容", table: .snippets),
                            accessibilityIdentifier: "snippet-content-editor",
                            minHeight: 110
                        )
                    }
                    Text(L10n.text("可用占位符：{clipboard}、{date}、{date:yyyy-MM-dd}、{time}、{datetime}、{cursor}、{snippet:名称或关键词}", table: .snippets))
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !content.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.text("展开预览", table: .snippets))
                            .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        SettingsDialogCard {
                            ScrollView {
                                Text(livePreview.isEmpty ? " " : livePreview)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                            }
                            .frame(maxHeight: 80)
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = L10n.text("请输入片段名称", table: .snippets)
            return
        }
        guard !content.isEmpty else {
            errorMessage = L10n.text("请输入片段内容", table: .snippets)
            return
        }
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = app.snippetKeywordProblem(trimmedKeyword, excludingSnippetID: initialSnippet?.id) {
            errorMessage = problem
            return
        }
        let snippet = Snippet(
            id: initialSnippet?.id ?? UUID().uuidString,
            name: trimmedName,
            content: content,
            keyword: trimmedKeyword,
            enabled: enabled,
            createdAt: initialSnippet?.createdAt ?? Date(),
            updatedAt: Date()
        )
        app.upsertSnippet(snippet)
        app.settingsToast.showSuccess(L10n.text(isNew ? "已创建文本片段" : "已保存文本片段", table: .snippets))
        close()
    }
}

struct SnippetsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.snippets
    let titleKey = "文本片段"
    let subtitleKey = "文本片段模板、动态占位符与全局关键词自动展开"
    let iconAsset = "Settings-snippets"

    func hubSummary(app: AppModel, installedPluginCount: Int) -> String {
        L10n.format("%d 个片段", app.snippets.count)
    }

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

    func makeRootView(app: AppModel, onBack: @escaping () -> Void) -> AnyView {
        AnyView(SnippetsExtensionSettingsView(app: app, onBack: onBack))
    }
}
