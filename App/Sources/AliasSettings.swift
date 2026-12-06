import SwiftUI
import DirectActions
import Contracts
import ToolService
import Theme

enum AliasKind: String, CaseIterable, Identifiable {
    case app
    case shortcut

    var id: String { rawValue }
    var title: String { label(self == .app ? "应用" : "快捷指令") }
    var emptyTitle: String { label(self == .app ? "暂无应用别名" : "暂无快捷指令别名") }
    var addDialogTitle: String { label(self == .app ? "添加应用别名" : "添加快捷指令别名") }
    var editDialogTitle: String { label(self == .app ? "编辑应用别名" : "编辑快捷指令别名") }
}

struct AliasSettings: View {
    @Bindable var app: AppModel
    @State private var selectedKind: AliasKind = .app
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var editor: AliasDraft?

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedKindIndex: Int? {
        AliasKind.allCases.firstIndex(of: selectedKind)
    }

    private var filteredAliases: [LauncherAlias] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.preferences.aliases.filter { item in
            guard item.kind == selectedKind.rawValue else { return false }
            guard !term.isEmpty else { return true }
            let displayName = AliasDraft.displayName(kind: item.kind, target: item.target)
            return displayName.localizedStandardContains(term)
                || item.alias.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: displayName)
                || PinyinMatcher.matches(term, in: item.alias)
        }
    }

    var body: some View {
        SettingsForm(slideIndex: selectedKindIndex) {
            HStack(spacing: 16) {
                SettingsSegmentedControl(
                    selection: $selectedKind,
                    options: AliasKind.allCases.map { ($0, $0.title) },
                    identifier: "alias-tabs",
                    accessibilityLabel: label("类型")
                )
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 16)
                SettingsSearchField(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索名称或别名",
                    identifier: "alias-search"
                )
            }
        } content: {
            Section {
                if filteredAliases.isEmpty {
                    Text(isSearching ? label("未找到匹配的别名") : selectedKind.emptyTitle)
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(filteredAliases) { item in
                    HStack(spacing: 12) {
                        AliasTargetIcon(kind: item.kind, target: item.target, size: 32)
                        Text(AliasDraft.displayName(kind: item.kind, target: item.target))
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        AliasChip(text: item.alias)
                        aliasMenu(item)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editor = AliasDraft(item) }
                }
                HStack {
                    Spacer()
                    SettingsButton(label("添加别名"), systemImage: "plus") {
                        editor = AliasDraft(kind: selectedKind.rawValue)
                    }
                }
            }
        }
        .settingsDialog(isPresented: editor != nil) {
            if let draft = editor {
                AliasEditor(app: app, draft: draft) { editor = nil }
                    .id(draft.id)
            }
        }
    }

    private func aliasMenu(_ item: LauncherAlias) -> some View {
        SettingsMoreMenu(items: [
            .action(label("编辑")) { editor = AliasDraft(item) },
            .divider,
            .action(label("删除"), destructive: true) { app.preferences.aliases.removeAll { $0.id == item.id } }
        ])
        .accessibilityLabel(label("更多操作") + " " + item.alias).help(label("更多操作"))
    }
}

private func label(_ key: String) -> String { NSLocalizedString(key, comment: "") }

private struct AliasDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var alias = ""
    var kind: String
    var target = ""

    init(kind: String) { id = UUID(); isNew = true; self.kind = kind }
    init(_ item: LauncherAlias) {
        id = item.id; isNew = false; alias = item.alias; kind = item.kind; target = item.target
    }

    static func displayName(kind: String, target: String) -> String {
        kind == "app" ? URL(filePath: target).deletingPathExtension().lastPathComponent : target
    }
}

private struct AliasTargetIcon: View {
    let kind: String
    let target: String
    let size: CGFloat
    var body: some View {
        Image(nsImage: ToolService.launcherIcon(filePath: kind == "app" ? target : "/System/Applications/Shortcuts.app"))
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct AliasChip: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(text)
            .font(.system(size: 14, design: .monospaced))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .settingsInputChrome(scheme: scheme, focused: false, cornerRadius: 5)
            .environment(\.settingsInputStyle, .solid)
            .help(label("别名"))
    }
}

private struct AliasEditor: View {
    @Bindable var app: AppModel
    @State var draft: AliasDraft
    let close: () -> Void
    @State private var shortcuts: [String] = []
    @State private var loadingShortcuts = false
    @Environment(\.colorScheme) private var scheme

    private var dialogTitle: String {
        let kind = AliasKind(rawValue: draft.kind) ?? .app
        return draft.isNew ? kind.addDialogTitle : kind.editDialogTitle
    }

    var body: some View {
        SettingsDialogScaffold(
            title: dialogTitle,
            width: 480,
            primaryTitle: label("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: label("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    cardRow {
                        if draft.kind == "app" { appPicker } else { shortcutPicker }
                    }
                    cardSeparator
                    cardRow {
                        SettingsTextField(label("别名"), text: $draft.alias,
                                          prompt: Text(verbatim: label("不能包含空格，不区分大小写。")))
                            .onSubmit(save)
                    }
                }
                .settingsCardSurface(cornerRadius: 12, style: .continuous)
                if let error = validationError {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative)
                        .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(AliasRowStyle())
        .task {
            if draft.kind == "shortcut" {
                await refreshShortcuts()
            }
        }
    }

    private var cardSeparator: some View {
        Rectangle().fill(SettingsPalette.separator(scheme)).frame(height: 1).padding(.horizontal, 16)
    }

    private func cardRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var appPicker: some View {
        LabeledContent(label("应用")) {
            HStack(spacing: 8) {
                if !draft.target.isEmpty {
                    AliasTargetIcon(kind: "app", target: draft.target, size: 22)
                    Text(AliasDraft.displayName(kind: "app", target: draft.target)).lineLimit(1)
                }
                SettingsButton(label(draft.target.isEmpty ? "选择应用…" : "更换…")) { chooseApp() }
            }
        }
    }

    private var shortcutPicker: some View {
        LabeledContent(label("快捷指令")) {
            HStack(spacing: 8) {
                if shortcutChoices.isEmpty && !loadingShortcuts {
                    Text(label("暂无快捷指令")).foregroundStyle(ThemeColor.kTextSubtle)
                } else {
                    SettingsChoice(selection: $draft.target, options:
                        [("", label("请选择"))] + shortcutChoices.map { ($0, $0) },
                        images: Dictionary(uniqueKeysWithValues: shortcutChoices.map {
                            ($0, ToolService.launcherIcon(filePath: "/System/Applications/Shortcuts.app"))
                        }))
                }
                SettingsButton("", systemImage: "arrow.clockwise", isLoading: loadingShortcuts) {
                    Task { await refreshShortcuts() }
                }
                .help(label("刷新快捷指令")).accessibilityLabel(label("刷新快捷指令"))
            }
        }
    }

    private var shortcutChoices: [String] {
        Array(Set(shortcuts + (draft.kind == "shortcut" && !draft.target.isEmpty ? [draft.target] : []))).sorted()
    }

    private var trimmedAlias: String { draft.alias.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var validationError: String? {
        let name = trimmedAlias
        guard !name.isEmpty else { return nil }
        let terminalKeyword = app.settings.terminalCommandKeyword
        if name.contains(where: \.isWhitespace) || name.caseInsensitiveCompare(terminalKeyword) == .orderedSame
            || AppModel.searchCommands.contains(where: { app.commandKeyword($0.0).caseInsensitiveCompare(name) == .orderedSame }) {
            return label("该指令与已有指令或别名重名。")
        }
        if app.preferences.aliases.contains(where: { $0.id != draft.id && $0.alias.caseInsensitiveCompare(name) == .orderedSame })
            || app.keywords.commands.contains(where: { $0.keyword.caseInsensitiveCompare(name) == .orderedSame }) {
            return label("这个别名或关键词已存在。")
        }
        return nil
    }

    private var canSave: Bool { !trimmedAlias.isEmpty && !draft.target.isEmpty && validationError == nil }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.target = url.path
        // Suggest a short alias from the app name so the common case needs no typing.
        if trimmedAlias.isEmpty {
            draft.alias = AliasDraft.displayName(kind: "app", target: url.path)
                .split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
        }
    }

    private func refreshShortcuts() async {
        loadingShortcuts = true
        shortcuts = await ToolService.listLauncherShortcuts()
        loadingShortcuts = false
    }

    private func save() {
        guard canSave else { return }
        let item = LauncherAlias(id: draft.id, alias: trimmedAlias, kind: draft.kind, target: draft.target)
        if let index = app.preferences.aliases.firstIndex(where: { $0.id == item.id }) {
            app.preferences.aliases[index] = item
        } else {
            app.preferences.aliases.append(item)
        }
        close()
    }
}

private struct AliasRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 24) {
            configuration.label
            Spacer(minLength: 24)
            configuration.content
        }
    }
}
