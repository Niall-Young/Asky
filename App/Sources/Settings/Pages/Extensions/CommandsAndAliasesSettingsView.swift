import AppKit
import Contracts
import DirectActions
import Router
import SwiftUI
import Theme
import ToolService

enum AliasKind: String, CaseIterable, Identifiable {
    case app
    case shortcut

    var id: String { rawValue }
    var title: String { loc(self == .app ? "应用" : "快捷指令") }
    var emptyTitle: String { cmdLoc(self == .app ? "暂无应用别名" : "暂无快捷指令别名") }
    var addDialogTitle: String { cmdLoc(self == .app ? "添加应用别名" : "添加快捷指令别名") }
    var editDialogTitle: String { cmdLoc(self == .app ? "编辑应用别名" : "编辑快捷指令别名") }
}

/// Search spans all command and alias categories.
struct CommandsAndAliasesSettingsView: View {
    @Bindable var app: AppModel

    @State private var query = ""
    @State private var editor: AliasDraft?
    @State private var quicklinkEditor: QuicklinkDraft?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedCommand: String?

    private var selectedTab: CommandsAndAliasesTab {
        app.settingsRouter.commandsTab
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func belongsToLauncherCommandTabs(_ id: String) -> Bool {
        app.isStandaloneSearchCommand(id) || ["applications", "quickLinks", "shortcuts"].contains(id)
    }

    private var filteredSearchCommands: [(String, String, String)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = app.availableSearchCommands.filter {
            isSearching ? belongsToLauncherCommandTabs($0.0) : app.isStandaloneSearchCommand($0.0)
        }
        return pool.filter {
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

    private var filteredQuicklinks: [Quicklink] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return app.preferences.quicklinks }
        return app.preferences.quicklinks.filter { item in
            item.name.localizedStandardContains(term)
                || item.template.localizedStandardContains(term)
                || (item.normalizedKeyword?.localizedStandardContains(term) ?? false)
                || PinyinMatcher.matches(term, in: item.name)
        }
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsPageScaffold {
            SettingsPageHeader(title: selectedTab.title)
        } content: {
            ScrollViewReader { proxy in
                SettingsForm {
                    SettingsToolbarBar(
                        query: $query,
                        focus: $searchFocused,
                        placeholder: "搜索指令或名称",
                        searchIdentifier: "command-search"
                    ) {
                        EmptyView()
                    }
                } content: {
                    if isSearching && filteredSearchCommands.isEmpty && filteredBuiltInCommands.isEmpty
                        && filteredQuicklinks.isEmpty && filteredAliases(for: .app).isEmpty && filteredAliases(for: .shortcut).isEmpty {
                        Section {
                            Text(loc("未找到匹配的功能或指令")).foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }
                    if isSearching || selectedTab == .search {
                        searchCommandsSection
                    }
                    if isSearching || selectedTab == .builtIn {
                        builtInCommandsSection
                    }
                    if !isSearching && selectedTab == .quicklinks {
                        tabOwnedSearchCommandSection("quickLinks")
                    }
                    if isSearching || selectedTab == .quicklinks {
                        quicklinksSection
                    }
                    if !isSearching && selectedTab == .app {
                        tabOwnedSearchCommandSection("applications")
                    }
                    if isSearching || selectedTab == .app {
                        aliasSection(for: .app)
                    }
                    if !isSearching && selectedTab == .shortcut {
                        tabOwnedSearchCommandSection("shortcuts")
                    }
                    if isSearching || selectedTab == .shortcut {
                        aliasSection(for: .shortcut)
                    }
                }
                .onChange(of: router.highlightNonce) { _, _ in query = "" }
                .task(id: router.pendingCommandEditToken) {
                    guard let commandID = router.pendingCommandEditID else { return }
                    query = ""
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(commandID, anchor: .center)
                    focusedCommand = commandID
                    router.pendingCommandEditID = nil
                }
                .task(id: router.pendingQuicklinkEditToken) {
                    guard let quicklinkID = router.pendingQuicklinkEditID else { return }
                    query = ""
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let item = app.preferences.quicklinks.first(where: { $0.id == quicklinkID }) {
                        proxy.scrollTo("quicklink-\(quicklinkID.uuidString)", anchor: .center)
                        quicklinkEditor = QuicklinkDraft(item)
                    }
                    router.pendingQuicklinkEditID = nil
                }
            }
        }
        .settingsDialog(isPresented: editor != nil || quicklinkEditor != nil) {
            if let draft = editor {
                AliasEditor(app: app, draft: draft) { editor = nil }
                    .id(draft.id)
            } else if let draft = quicklinkEditor {
                QuicklinkEditor(app: app, draft: draft) { quicklinkEditor = nil }
                    .id(draft.id)
            }
        }
    }

    @ViewBuilder
    private func tabOwnedSearchCommandSection(_ commandID: String) -> some View {
        if let item = app.availableSearchCommands.first(where: { $0.0 == commandID }) {
            Section(loc("搜索指令")) {
                searchCommandRow(item)
            }
        }
    }

    @ViewBuilder
    private func searchCommandRow(_ item: (String, String, String)) -> some View {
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
                .toggleStyle(SettingsCheckboxStyle())
                .accessibilityIdentifier("search-command-enabled-" + item.0)
                LauncherFunctionIcon(kind: .searchCommand(item.0))
                    .accessibilityHidden(true)
                Text(loc(item.1))
            }
        }
        .commandLinkMenu(app, .command, item.0)
        .settingsHighlightTarget("command-\(item.0)", router: app.settingsRouter)
    }

    @ViewBuilder
    private var searchCommandsSection: some View {
        if !isSearching || !filteredSearchCommands.isEmpty {
            Section {
                if filteredSearchCommands.isEmpty {
                    Text(cmdLoc("未找到匹配的指令"))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(filteredSearchCommands, id: \.0) { item in
                    searchCommandRow(item)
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
                    Text(cmdLoc("未找到匹配的指令"))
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
                            .toggleStyle(SettingsCheckboxStyle())
                            .accessibilityIdentifier("command-enabled-" + command.keyword)
                            CommandIcon(keyword: command.keyword)
                                .accessibilityHidden(true)
                            Text(loc(command.name))
                        }
                    }
                    .commandLinkMenu(app, .command, command.keyword)
                    .settingsHighlightTarget("command-\(command.keyword)", router: app.settingsRouter)
                }
            } header: {
                if isSearching { Text(loc("内置指令")) }
            }
        }
    }

    @ViewBuilder
    private var quicklinksSection: some View {
        let items = filteredQuicklinks
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty {
                    Text(isSearching ? cmdLoc("未找到匹配的快速链接") : cmdLoc("暂无自定义快速链接"))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items) { item in
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        QuicklinkRowIcon(quicklink: item)
                        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                            Text(item.name)
                                .font(.system(size: SettingsMetrics.rowTitleSize))
                                .foregroundStyle(ThemeColor.kText)
                                .lineLimit(1)
                            Text(item.template)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .fileNameLineLimit(1)
                                .help(item.template)
                        }
                        Spacer(minLength: 12)
                        if let keyword = item.normalizedKeyword {
                            AliasChip(text: keyword)
                        }
                        quicklinkMenu(item)
                            .settingsTrailingIcon()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { quicklinkEditor = QuicklinkDraft(item) }
                    .commandLinkMenu(app, url: item.canOpenFromCommandLink ? AskyCommandLink(.quicklink, item.id.uuidString).url : nil)
                    .settingsHighlightTarget("quicklink-\(item.id.uuidString)", router: app.settingsRouter)
                }
                if !isSearching {
                    HStack {
                        Spacer()
                        SettingsButton(cmdLoc("添加快速链接"), systemImage: "plus") {
                            quicklinkEditor = QuicklinkDraft()
                        }
                        .accessibilityIdentifier("add-quicklink-button")
                    }
                }
            } header: {
                if isSearching { Text(loc("快速链接")) }
            }
        }
    }

    private func quicklinkMenu(_ item: Quicklink) -> some View {
        SettingsMoreMenu(items: [
            .action(loc("编辑")) { quicklinkEditor = QuicklinkDraft(item) },
            .divider,
            .action(loc("删除"), destructive: true) {
                app.preferences.quicklinks.removeAll { $0.id == item.id }
                app.settingsToast.showSuccess(loc("已删除"))
            },
        ])
        .accessibilityLabel(loc("更多操作") + " " + item.name)
        .help(loc("更多操作"))
    }

    @ViewBuilder
    private func aliasSection(for kind: AliasKind) -> some View {
        let items = filteredAliases(for: kind)
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty {
                    Text(isSearching ? cmdLoc("未找到匹配的别名") : kind.emptyTitle)
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items) { item in
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        AliasTargetIcon(kind: item.kind, target: item.target)
                        Text(AliasDraft.displayName(kind: item.kind, target: item.target))
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        AliasChip(text: item.alias)
                        aliasMenu(item)
                            .settingsTrailingIcon()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editor = AliasDraft(item) }
                    .commandLinkMenu(app, url: item.kind == "shortcut" ? AskyCommandLink(.shortcut, item.target).url : nil)
                    .settingsHighlightTarget("alias-" + item.id.uuidString, router: app.settingsRouter)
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

private func loc(_ key: String) -> String { L10n.text(key) }
private func cmdLoc(_ key: String) -> String { L10n.text(key, table: .commands) }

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
    // System application icons include a transparent border around the visible 24 pt tile.
    var size: CGFloat = 30
    var body: some View {
        Image(nsImage: ToolService.launcherIcon(filePath: kind == "app" ? target : "/System/Applications/Shortcuts.app"))
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .frame(width: min(size, LauncherLayout.rowIconSize), height: min(size, LauncherLayout.rowIconSize))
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
                    SettingsCardRow {
                        if draft.kind == "app" { appPicker } else { shortcutPicker }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        SettingsTextField(loc("别名"), text: $draft.alias,
                                          prompt: Text(verbatim: cmdLoc("不能包含空格，不区分大小写。")))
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
                emptyButtonTitle: cmdLoc("选择应用…"),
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
                    Text(cmdLoc("暂无快捷指令")).foregroundStyle(ThemeColor.kTextSubtle)
                } else {
                    SettingsChoice(selection: $draft.target, options:
                        [("", cmdLoc("请选择"))] + shortcutChoices.map { ($0, $0) },
                        images: Dictionary(uniqueKeysWithValues: shortcutChoices.map {
                            ($0, ToolService.launcherIcon(filePath: "/System/Applications/Shortcuts.app"))
                        }))
                }
                SettingsButton("", systemImage: "arrow.clockwise", isLoading: loadingShortcuts) {
                    Task { await refreshShortcuts(userInitiated: true) }
                }
                .help(cmdLoc("刷新快捷指令")).accessibilityLabel(cmdLoc("刷新快捷指令"))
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

    private func refreshShortcuts(userInitiated: Bool = false) async {
        guard !loadingShortcuts else { return }
        loadingShortcuts = true
        defer { loadingShortcuts = false }
        let feedback = userInitiated ? SettingsRefreshFeedback() : nil
        do {
            let updated = try await ToolService.refreshLauncherShortcuts()
            await feedback?.waitIfNeeded()
            guard !Task.isCancelled else { return }
            shortcuts = updated
            if userInitiated { app.settingsToast.showSuccess(loc("已刷新")) }
        } catch {
            await feedback?.waitIfNeeded()
            guard !Task.isCancelled else { return }
            app.settingsToast.showError(error.localizedDescription)
        }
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

private struct QuicklinkDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var name = ""
    var template = ""
    var keyword = ""
    var applicationPath = ""

    init() {
        id = UUID()
        isNew = true
    }

    init(_ item: Quicklink) {
        id = item.id
        isNew = false
        name = item.name
        template = item.template
        keyword = item.normalizedKeyword ?? ""
        applicationPath = item.normalizedApplicationPath ?? ""
    }
}

private struct QuicklinkRowIcon: View {
    let quicklink: Quicklink

    var body: some View {
        Group {
            if let appPath = quicklink.normalizedApplicationPath {
                AliasTargetIcon(kind: "app", target: appPath)
            } else if quicklink.targetKind == .localPath,
                      let resolved = try? quicklink.resolve().get() {
                Image(nsImage: ToolService.launcherIcon(filePath: resolved.displayTarget))
                    .resizable().scaledToFit()
            } else {
                LauncherFunctionIcon(kind: quicklink.targetKind == .localPath ? .files : .quickLinks)
            }
        }
        .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
        .accessibilityHidden(true)
    }
}

private struct QuicklinkPlaceholderChip: View {
    let token: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(verbatim: token)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(
                    hovered ? ThemeColor.kInteractionHover.color(for: scheme) : SolidWindowPalette.settingsButtonBackground(scheme),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme), lineWidth: 1)
                )
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
    }
}

private struct QuicklinkEditor: View {
    @Bindable var app: AppModel
    @State var draft: QuicklinkDraft
    let close: () -> Void

    private var dialogTitle: String {
        draft.isNew ? cmdLoc("添加快速链接") : loc("编辑快速链接")
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTemplate: String {
        draft.template.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKeyword: String {
        draft.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var templateError: String? {
        guard !trimmedTemplate.isEmpty else { return nil }
        if case .failure(let error) = Quicklink.validateTemplate(trimmedTemplate) {
            return CommandCoordinator.quicklinkErrorMessage(error)
        }
        return nil
    }

    private var keywordError: String? {
        app.commandCoordinator.quicklinkKeywordProblem(trimmedKeyword, excludingQuicklinkID: draft.id)
    }

    private var validationError: String? {
        templateError ?? keywordError
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !trimmedTemplate.isEmpty && validationError == nil
    }

    private var applicationDisplayName: String? {
        let trimmed = draft.applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(filePath: trimmed).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        SettingsDialogScaffold(
            title: dialogTitle,
            width: SettingsMetrics.dialogWidthStandard,
            primaryTitle: loc("保存"),
            primaryDisabled: !canSave,
            primaryAction: save,
            cancelTitle: loc("取消"),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsDialogCard {
                    SettingsCardRow {
                        quicklinkField(
                            loc("名称"),
                            text: $draft.name,
                            prompt: cmdLoc("例如：Linear 搜索、项目目录")
                        )
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        VStack(alignment: .leading, spacing: 8) {
                            quicklinkField(
                                cmdLoc("链接或路径"),
                                text: $draft.template,
                                prompt: "https://example.com/?q={query}",
                                choosePath: chooseLocalTarget
                            )
                            HStack(spacing: 6) {
                                ForEach(Quicklink.supportedPlaceholders, id: \.self) { token in
                                    QuicklinkPlaceholderChip(token: token) {
                                        draft.template += token
                                    }
                                }
                            }
                        }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        quicklinkField(
                            cmdLoc("关键词（可选）"),
                            text: $draft.keyword,
                            prompt: cmdLoc("不能包含空格，不区分大小写。")
                        )
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        LabeledContent(cmdLoc("打开方式")) {
                            SettingsFilePicker(
                                value: applicationDisplayName,
                                helpText: draft.applicationPath.isEmpty ? nil : draft.applicationPath,
                                emptyButtonTitle: cmdLoc("默认应用…"),
                                changeButtonTitle: loc("更换…"),
                                moreMenuItems: applicationDisplayName == nil ? [] : [
                                    .action(cmdLoc("使用默认应用")) { draft.applicationPath = "" },
                                ],
                                onChoose: chooseApplication
                            ) {
                                if !draft.applicationPath.isEmpty {
                                    AliasTargetIcon(kind: "app", target: draft.applicationPath, size: 22)
                                }
                            }
                        }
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
    }

    private func quicklinkField(
        _ title: String, text: Binding<String>, prompt: String, choosePath: (() -> Void)? = nil
    ) -> some View {
        let spacing: CGFloat = 8
        return HStack(spacing: spacing) {
            Text(title)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            HStack(spacing: spacing) {
                SettingsInputField(title, text: text, prompt: Text(verbatim: prompt))
                    .onSubmit(save)
                if let choosePath {
                    SettingsButton("", systemImage: "folder", action: choosePath)
                        .help(cmdLoc("选择路径…"))
                        .accessibilityLabel(cmdLoc("选择路径…"))
                }
            }
            .frame(maxWidth: SettingsMetrics.standardInputWidth + spacing + SettingsMetrics.controlHeight)
        }
    }

    private func chooseLocalTarget() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.template = url.path
        if trimmedName.isEmpty {
            draft.name = url.lastPathComponent
        }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.applicationPath = url.path
    }

    private func save() {
        guard canSave else { return }
        let normalizedKeyword = trimmedKeyword.isEmpty ? nil : trimmedKeyword.lowercased()
        let normalizedApp = draft.applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = Quicklink(
            id: draft.id,
            name: trimmedName,
            template: trimmedTemplate,
            keyword: normalizedKeyword,
            applicationPath: normalizedApp.isEmpty ? nil : normalizedApp
        )
        if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
            app.preferences.quicklinks[index] = item
        } else {
            app.preferences.quicklinks.append(item)
        }
        app.settingsToast.showSuccess(loc("已保存"))
        close()
    }
}

struct CommandsAndAliasesExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.commands
    let titleKey = "搜索指令"
    let subtitleKey = "搜索指令、内置网站指令、应用与快捷指令别名"
    var iconAsset: String { SettingsTab.commands.iconAsset }

    func legacyTabID(router: SettingsRouter) -> String {
        (router.commandsTab == .app || router.commandsTab == .shortcut)
            ? SettingsPage.aliases.rawValue
            : SettingsPage.keywords.rawValue
    }

    private func searchCommandPresentation(_ id: String, app: AppModel) -> (breadcrumb: String, iconAsset: String) {
        let launcherCrumb = SettingsSidebarGroup.launcher.title
        let featureCrumb = SettingsSidebarGroup.features.title
        switch id {
        case "clipboard":
            return ("\(featureCrumb) › \(SettingsTab.clipboard.title)", SettingsTab.clipboard.iconAsset)
        case "files":
            return ("\(featureCrumb) › \(SettingsTab.search.title)", SettingsTab.search.iconAsset)
        case "calculator", "conversion", "currency", "calculatorHistory":
            return ("\(featureCrumb) › \(SettingsTab.calculator.title)", SettingsTab.calculator.iconAsset)
        case "snippets", "snippet-create", "snippet-manage":
            return ("\(featureCrumb) › \(SettingsTab.snippets.title)", SettingsTab.snippets.iconAsset)
        case "windowManagement":
            return ("\(featureCrumb) › \(SettingsTab.windows.title)", SettingsTab.windows.iconAsset)
        case "windows":
            if app.systemPlugins.installed(.windows) {
                return ("\(featureCrumb) › \(SettingsTab.windows.title)", SettingsTab.windows.iconAsset)
            }
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.search.title)", iconAsset)
        case "systemActions":
            return ("\(featureCrumb) › \(SettingsTab.systemActions.title)", SettingsTab.systemActions.iconAsset)
        case "applications":
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.app.title)", SettingsTab.apps.iconAsset)
        case "quickLinks":
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.quicklinks.title)", SettingsTab.quicklinks.iconAsset)
        case "shortcuts":
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.shortcut.title)", SettingsTab.shortcutAliases.iconAsset)
        default:
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.search.title)", iconAsset)
        }
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = SettingsSidebarGroup.launcher.title
        var items: [SettingsSearchItem] = []
        for item in app.availableSearchCommands {
            let keyword = app.commandKeyword(item.0)
            let presentation = searchCommandPresentation(item.0, app: app)
            var keywords = [item.0, item.1, item.2, keyword]
            if item.0 == "calculatorHistory" { keywords += LauncherModel.legacyHistoryTitles }
            if let panel = PanelCommand.snippetCommands.first(where: { $0.id == item.0 }) {
                keywords += [panel.localizedTitle, "快捷键", "hotkey", "shortcut"]
                if let shortcut = panel.hotKey(in: app.preferences) { keywords.append(shortcut.label) }
            }
            items.append(SettingsSearchItem(
                id: "cmd-search-\(item.0)",
                title: L10n.text(item.1),
                breadcrumb: presentation.breadcrumb,
                iconAsset: presentation.iconAsset,
                keywords: keywords,
                destination: app.searchCommandDestination(item.0)
            ))
        }
        for cmd in KeywordCommand.builtIn {
            let keyword = app.commandKeyword(cmd.keyword)
            items.append(SettingsSearchItem(
                id: "cmd-builtin-\(cmd.keyword)",
                title: L10n.text(cmd.name),
                breadcrumb: "\(crumb) › \(CommandsAndAliasesTab.builtIn.title)",
                iconAsset: SettingsTab.builtIn.iconAsset,
                keywords: [cmd.keyword, cmd.name, keyword],
                destination: .commands(tab: .builtIn, editCommandID: cmd.keyword)
            ))
        }
        items.append(SettingsSearchItem(
            id: "cmd-quicklinks",
            title: L10n.text("快速链接"),
            breadcrumb: "\(crumb) › \(CommandsAndAliasesTab.quicklinks.title)",
            iconAsset: SettingsTab.quicklinks.iconAsset,
            keywords: ["quicklink", "quicklinks", "url", "deeplink", "链接", "路径", "模板", "{query}", "{clipboard}", "{date}"],
            destination: .commands(tab: .quicklinks)
        ))
        for quicklink in app.preferences.quicklinks {
            items.append(SettingsSearchItem(
                id: "quicklink-\(quicklink.id.uuidString)",
                title: quicklink.normalizedKeyword.map { "\(quicklink.name) (\($0))" } ?? quicklink.name,
                breadcrumb: "\(crumb) › \(CommandsAndAliasesTab.quicklinks.title)",
                iconAsset: SettingsTab.quicklinks.iconAsset,
                keywords: [quicklink.name, quicklink.normalizedKeyword ?? "", quicklink.template, "quicklink", "快速链接"].filter { !$0.isEmpty },
                destination: .commands(tab: .quicklinks, editQuicklinkID: quicklink.id)
            ))
        }
        for alias in app.preferences.aliases {
            let display = alias.kind == "app"
                ? URL(filePath: alias.target).deletingPathExtension().lastPathComponent
                : alias.target
            let tab: CommandsAndAliasesTab = alias.kind == "app" ? .app : .shortcut
            items.append(SettingsSearchItem(
                id: "alias-\(alias.id.uuidString)",
                title: "\(display) (\(alias.alias))",
                breadcrumb: "\(crumb) › \(tab.title)",
                iconAsset: tab.sidebarTab.iconAsset,
                keywords: [display, alias.alias, alias.kind],
                destination: .commands(tab: tab, highlightID: "alias-" + alias.id.uuidString)
            ))
        }
        return items
    }

}
