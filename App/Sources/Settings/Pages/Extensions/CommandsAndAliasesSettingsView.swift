import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

enum AliasKind: String, CaseIterable, Identifiable {
    case app
    case shortcut

    var id: String { rawValue }
    var title: String { loc(self == .app ? "应用" : "快捷指令") }
    var emptyTitle: String { loc(self == .app ? "暂无应用别名" : "暂无快捷指令别名") }
    var addDialogTitle: String { loc(self == .app ? "添加应用别名" : "添加快捷指令别名") }
    var editDialogTitle: String { loc(self == .app ? "编辑应用别名" : "编辑快捷指令别名") }
}

/// Unified Commands & Aliases subpage: combines Launcher Search Commands, Built-in Website Commands,
/// App Aliases, and Shortcut Aliases under one consistent toolbar (search left, tabs right).
struct CommandsAndAliasesSettingsView: View {
    @Bindable var app: AppModel
    let onBack: () -> Void

    @State private var query = ""
    @State private var editor: AliasDraft?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedCommand: String?

    private var selectedTab: CommandsAndAliasesTab {
        app.settingsRouter.commandsTab
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedTabIndex: Int? {
        isSearching ? nil : CommandsAndAliasesTab.allCases.firstIndex(of: selectedTab)
    }

    private var filteredSearchCommands: [(String, String, String)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppModel.searchCommands.filter {
            let localized = loc($0.1)
            return term.isEmpty
                || app.commandKeyword($0.0).localizedStandardContains(term)
                || $0.0.localizedStandardContains(term)
                || $0.1.localizedStandardContains(term)
                || localized.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: $0.1)
                || PinyinMatcher.matches(term, in: localized)
        }
    }

    private var filteredBuiltInCommands: [KeywordCommand] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return KeywordCommand.builtIn.filter {
            let localized = loc($0.name)
            return term.isEmpty
                || app.commandKeyword($0.keyword).localizedStandardContains(term)
                || $0.keyword.localizedStandardContains(term)
                || $0.name.localizedStandardContains(term)
                || localized.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: $0.name)
                || PinyinMatcher.matches(term, in: localized)
        }
    }

    private func filteredAliases(for kind: AliasKind) -> [LauncherAlias] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.preferences.aliases.filter { item in
            guard item.kind == kind.rawValue else { return false }
            guard !term.isEmpty else { return true }
            let displayName = AliasDraft.displayName(kind: item.kind, target: item.target)
            return displayName.localizedStandardContains(term)
                || item.alias.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: displayName)
                || PinyinMatcher.matches(term, in: item.alias)
        }
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsPageScaffold {
            SettingsSubpageHeader(title: SettingsExtensionID.commands.title, onBack: onBack)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm(slideIndex: selectedTabIndex) {
                    SettingsToolbarBar(
                        query: $query,
                        focus: $searchFocused,
                        placeholder: "搜索指令或名称",
                        searchIdentifier: "command-search"
                    ) {
                        SettingsSegmentedControl(
                            selection: $router.commandsTab,
                            options: CommandsAndAliasesTab.allCases.map { ($0, $0.title) },
                            identifier: "command-tabs",
                            accessibilityLabel: SettingsExtensionID.commands.title
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                } content: {
                    if isSearching || selectedTab == .search {
                        searchCommandsSection
                    }
                    if isSearching || selectedTab == .builtIn {
                        builtInCommandsSection
                    }
                    if isSearching || selectedTab == .app {
                        aliasSection(for: .app)
                    }
                    if isSearching || selectedTab == .shortcut {
                        aliasSection(for: .shortcut)
                    }
                }
                .task(id: router.pendingCommandEditToken) {
                    guard let commandID = router.pendingCommandEditID else { return }
                    query = ""
                    router.commandsTab = AppModel.searchCommands.contains { $0.0 == commandID } ? .search : .builtIn
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(commandID, anchor: .center)
                    focusedCommand = commandID
                    router.pendingCommandEditID = nil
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

    @ViewBuilder
    private var searchCommandsSection: some View {
        if !isSearching || !filteredSearchCommands.isEmpty {
            Section {
                if filteredSearchCommands.isEmpty {
                    Text(loc("未找到匹配的指令"))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(filteredSearchCommands, id: \.0) { item in
                    LabeledContent {
                        SettingsKeywordField(
                            placeholder: loc("触发指令"),
                            accessibilityLabel: loc("触发指令"),
                            identifier: "command-keyword-" + item.0,
                            initialValue: app.commandKeyword(item.0),
                            width: SettingsMetrics.keywordInputWidth,
                            focus: $focusedCommand,
                            focusValue: item.0,
                            onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: item.0) },
                            onReset: { app.commandCoordinator.resetLauncherKeyword(for: item.0) }
                        )
                        .id(item.0)
                    } label: {
                        HStack(spacing: 10) {
                            Toggle(loc(item.1), isOn: Binding(
                                get: { app.isSearchCommandEnabled(item.0) },
                                set: { enabled in
                                    if enabled { app.preferences.disabledSearchCommands.remove(item.0) }
                                    else { app.preferences.disabledSearchCommands.insert(item.0) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .accessibilityIdentifier("search-command-enabled-" + item.0)
                            LauncherFunctionIcon(kind: .searchCommand(item.0))
                                .accessibilityHidden(true)
                            Text(loc(item.1))
                        }
                    }
                    .settingsHighlightTarget("command-\(item.0)", router: app.settingsRouter)
                }
            } header: {
                if isSearching { Text(loc("搜索指令")) }
            }
        }
    }

    @ViewBuilder
    private var builtInCommandsSection: some View {
        if !isSearching || !filteredBuiltInCommands.isEmpty {
            Section {
                if filteredBuiltInCommands.isEmpty {
                    Text(loc("未找到匹配的指令"))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(filteredBuiltInCommands) { command in
                    LabeledContent {
                        SettingsKeywordField(
                            placeholder: loc("触发指令"),
                            accessibilityLabel: loc("触发指令"),
                            identifier: "command-keyword-" + command.keyword,
                            initialValue: app.commandKeyword(command.keyword),
                            width: SettingsMetrics.keywordInputWidth,
                            focus: $focusedCommand,
                            focusValue: command.keyword,
                            onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: command.keyword) },
                            onReset: { app.commandCoordinator.resetLauncherKeyword(for: command.keyword) }
                        )
                        .id(command.keyword)
                    } label: {
                        HStack(spacing: 10) {
                            Toggle(loc(command.name), isOn: Binding(
                                get: { !app.preferences.disabledBuiltInCommands.contains(command.keyword) },
                                set: { enabled in
                                    if enabled { app.preferences.disabledBuiltInCommands.remove(command.keyword) }
                                    else { app.preferences.disabledBuiltInCommands.insert(command.keyword) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .accessibilityIdentifier("command-enabled-" + command.keyword)
                            CommandIcon(keyword: command.keyword)
                                .accessibilityHidden(true)
                            Text(loc(command.name))
                        }
                    }
                    .settingsHighlightTarget("command-\(command.keyword)", router: app.settingsRouter)
                }
            } header: {
                if isSearching { Text(loc("内置指令")) }
            }
        }
    }

    @ViewBuilder
    private func aliasSection(for kind: AliasKind) -> some View {
        let items = filteredAliases(for: kind)
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty {
                    Text(isSearching ? loc("未找到匹配的别名") : kind.emptyTitle)
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items) { item in
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        AliasTargetIcon(kind: item.kind, target: item.target, size: 30)
                        Text(AliasDraft.displayName(kind: item.kind, target: item.target))
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        AliasChip(text: item.alias)
                        aliasMenu(item)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editor = AliasDraft(item) }
                }
                if !isSearching {
                    HStack {
                        Spacer()
                        SettingsButton(loc("添加别名"), systemImage: "plus") {
                            editor = AliasDraft(kind: kind.rawValue)
                        }
                    }
                }
            } header: {
                if isSearching { Text(kind.title) }
            }
        }
    }

    private func aliasMenu(_ item: LauncherAlias) -> some View {
        SettingsMoreMenu(items: [
            .action(loc("编辑")) { editor = AliasDraft(item) },
            .divider,
            .action(loc("删除"), destructive: true) {
                app.preferences.aliases.removeAll { $0.id == item.id }
                app.settingsToast.showSuccess(loc("已删除"))
            }
        ])
        .accessibilityLabel(loc("更多操作") + " " + item.alias)
        .help(loc("更多操作"))
    }
}

private func loc(_ key: String) -> String { NSLocalizedString(key, comment: "") }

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
            .font(.system(size: 13.5, design: .monospaced))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .settingsInputChrome(scheme: scheme, focused: false, cornerRadius: 5)
            .environment(\.settingsInputStyle, .solid)
            .help(loc("别名"))
    }
}

private struct AliasEditor: View {
    @Bindable var app: AppModel
    @State var draft: AliasDraft
    let close: () -> Void
    @State private var shortcuts: [String] = []
    @State private var loadingShortcuts = false

    private var dialogTitle: String {
        let kind = AliasKind(rawValue: draft.kind) ?? .app
        return draft.isNew ? kind.addDialogTitle : kind.editDialogTitle
    }

    var body: some View {
        SettingsDialogScaffold(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthCompact,
            primaryTitle: loc("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: loc("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsDialogCard {
                    SettingsDialogCardRow {
                        if draft.kind == "app" { appPicker } else { shortcutPicker }
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        SettingsTextField(loc("别名"), text: $draft.alias,
                                          prompt: Text(verbatim: loc("不能包含空格，不区分大小写。")))
                            .onSubmit(save)
                    }
                }
                if let error = validationError {
                    Text(error)
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
        .task {
            if draft.kind == "shortcut" {
                await refreshShortcuts()
            }
        }
    }

    private var appPicker: some View {
        LabeledContent(loc("应用")) {
            SettingsFilePicker(
                value: draft.target.isEmpty ? nil : AliasDraft.displayName(kind: "app", target: draft.target),
                emptyButtonTitle: loc("选择应用…"),
                changeButtonTitle: loc("更换…"),
                onChoose: chooseApp
            ) {
                if !draft.target.isEmpty {
                    AliasTargetIcon(kind: "app", target: draft.target, size: 22)
                }
            }
        }
    }

    private var shortcutPicker: some View {
        LabeledContent(loc("快捷指令")) {
            HStack(spacing: 8) {
                if shortcutChoices.isEmpty && !loadingShortcuts {
                    Text(loc("暂无快捷指令")).foregroundStyle(ThemeColor.kTextSubtle)
                } else {
                    SettingsChoice(selection: $draft.target, options:
                        [("", loc("请选择"))] + shortcutChoices.map { ($0, $0) },
                        images: Dictionary(uniqueKeysWithValues: shortcutChoices.map {
                            ($0, ToolService.launcherIcon(filePath: "/System/Applications/Shortcuts.app"))
                        }))
                }
                SettingsButton("", systemImage: "arrow.clockwise", isLoading: loadingShortcuts) {
                    Task { await refreshShortcuts() }
                }
                .help(loc("刷新快捷指令")).accessibilityLabel(loc("刷新快捷指令"))
            }
        }
    }

    private var shortcutChoices: [String] {
        Array(Set(shortcuts + (draft.kind == "shortcut" && !draft.target.isEmpty ? [draft.target] : []))).sorted()
    }

    private var trimmedAlias: String { draft.alias.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var validationError: String? {
        app.commandCoordinator.aliasProblem(trimmedAlias, excludingAliasID: draft.id)
    }

    private var canSave: Bool { !trimmedAlias.isEmpty && !draft.target.isEmpty && validationError == nil }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.target = url.path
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
        app.settingsToast.showSuccess(loc("已保存"))
        close()
    }
}
