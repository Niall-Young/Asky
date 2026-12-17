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
    @State private var appHotKeyEditor: AppHotKeyDraft?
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
                || CommandShortcut.launcher(app, commandID: $0.0).label.localizedStandardContains(term)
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
                || app.preferences.searchCommandHotKeys?[$0.keyword]?.label.localizedStandardContains(term) == true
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
                || aliasShortcutLabel(item).localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: displayName)
                || PinyinMatcher.matches(term, in: item.alias)
        }
    }

    private var filteredQuicklinks: [Quicklink] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return app.preferences.quicklinks }
        return app.preferences.quicklinks.filter { item in
            item.name.localizedStandardContains(term)
                || app.preferences.quicklinkHotKeys?[item.id.uuidString]?.label.localizedStandardContains(term) == true
                || item.template.localizedStandardContains(term)
                || (item.normalizedKeyword?.localizedStandardContains(term) ?? false)
                || PinyinMatcher.matches(term, in: item.name)
        }
    }

    private func aliasShortcutLabel(_ item: LauncherAlias) -> String {
        (item.kind == "app" ? app.preferences.applicationHotKey(forPath: item.target) : item.hotKey)?.label ?? ""
    }

    private var filteredApplicationHotKeys: [(path: String, shortcut: LauncherActionShortcut)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = app.preferences.applicationHotKeys
            .filter { !app.preferences.hasApplicationAlias(forPath: $0.key) }
            .map { (path: $0.key, shortcut: $0.value) }
            .sorted {
                let lhs = AliasDraft.displayName(kind: "app", target: $0.path)
                let rhs = AliasDraft.displayName(kind: "app", target: $1.path)
                let cmp = lhs.localizedStandardCompare(rhs)
                return cmp == .orderedSame ? $0.path < $1.path : cmp == .orderedAscending
            }
        guard !term.isEmpty else { return sorted }
        return sorted.filter { item in
            let displayName = AliasDraft.displayName(kind: "app", target: item.path)
            return displayName.localizedStandardContains(term)
                || item.shortcut.label.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: displayName)
        }
    }

    private var filteredHiddenApplications: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = app.preferences.hiddenApplicationPaths.sorted {
            let lhs = AliasDraft.displayName(kind: "app", target: $0)
            let rhs = AliasDraft.displayName(kind: "app", target: $1)
            let cmp = lhs.localizedStandardCompare(rhs)
            return cmp == .orderedSame ? $0 < $1 : cmp == .orderedAscending
        }
        guard !term.isEmpty else { return sorted }
        return sorted.filter { path in
            let displayName = AliasDraft.displayName(kind: "app", target: path)
            return displayName.localizedStandardContains(term)
                || path.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: displayName)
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
                        && filteredQuicklinks.isEmpty && filteredAliases(for: .app).isEmpty && filteredAliases(for: .shortcut).isEmpty
                        && filteredApplicationHotKeys.isEmpty && filteredHiddenApplications.isEmpty {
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
                        applicationHotKeysSection
                        hiddenApplicationsSection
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
                .task(id: router.pendingAppAliasToken) {
                    guard let target = router.pendingAppAliasTarget else { return }
                    query = ""
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    let normalized = SettingsPreferences.normalizedApplicationPath(target)
                    if let existing = app.preferences.aliases.first(where: {
                        $0.kind == "app" && ($0.target == target || SettingsPreferences.normalizedApplicationPath($0.target) == normalized)
                    }) {
                        editor = AliasDraft(existing)
                    } else {
                        editor = AliasDraft(kind: "app", target: target)
                    }
                    router.pendingAppAliasTarget = nil
                }
                .task(id: router.pendingAppHotKeyToken) {
                    guard let target = router.pendingAppHotKeyTarget else { return }
                    query = ""
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    appHotKeyEditor = AppHotKeyDraft(
                        target: target,
                        shortcut: app.preferences.applicationHotKey(forPath: target)
                    )
                    router.pendingAppHotKeyTarget = nil
                }
            }
        }
        .settingsDialog(isPresented: editor != nil || appHotKeyEditor != nil || quicklinkEditor != nil) {
            if let draft = editor {
                AliasEditor(app: app, draft: draft) { editor = nil }
                    .id(draft.id)
            } else if let draft = appHotKeyEditor {
                AppHotKeyEditor(app: app, draft: draft) { appHotKeyEditor = nil }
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

    private func searchCommandRow(_ item: (String, String, String)) -> some View {
        LauncherSearchCommandRow(app: app, commandID: item.0, titleKey: item.1, focus: $focusedCommand)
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
                    LauncherSearchCommandRow(app: app, commandID: command.keyword, titleKey: command.name,
                                             builtIn: true, focus: $focusedCommand)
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
                    let shortcut = CommandShortcut(app: app, panel: .quicklink(item.id))
                    SettingsCommandRow(title: item.name, actions: quicklinkActions(item, shortcut: shortcut)) {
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
                    } controls: {
                        SettingsKeywordField(
                            placeholder: loc("关键词"), accessibilityLabel: item.name + " " + loc("关键词"),
                            identifier: "quicklink-keyword-" + item.id.uuidString, initialValue: item.normalizedKeyword ?? "",
                            width: SettingsMetrics.keywordInputWidth, focus: $focusedCommand, focusValue: item.id.uuidString
                        ) { raw in
                            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let problem = app.commandCoordinator.quicklinkKeywordProblem(value, excludingQuicklinkID: item.id) {
                                return .failure(.invalid(problem))
                            }
                            if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
                                app.preferences.quicklinks[index].keyword = value.isEmpty ? nil : value
                            }
                            return .success(value)
                        }
                        shortcut.recorder(app)
                    }
                    .onTapGesture(count: 2) { quicklinkEditor = QuicklinkDraft(item) }
                    .commandLinkMenu(app, url: item.canOpenFromCommandLink ? AskyCommandLink(.quicklink, item.id.uuidString).url : nil)
                    .settingsHighlightTarget("quicklink-\(item.id.uuidString)", router: app.settingsRouter)
                    shortcut.errorMessage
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

    private func quicklinkActions(_ item: Quicklink, shortcut: CommandShortcut) -> [SettingsMoreMenuItem] {
        [
            .action(loc("编辑"), icon: "edit-3") { quicklinkEditor = QuicklinkDraft(item) },
            shortcut.menuItem,
            .divider,
            .action(loc("删除"), icon: "trash", destructive: true) {
                shortcut.clear?()
                app.preferences.quicklinks.removeAll { $0.id == item.id }
                app.settingsToast.showSuccess(loc("已删除"))
            },
        ]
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
                    SettingsCommandRow(title: item.alias, actions: aliasActions(item)) {
                        AliasTargetIcon(kind: item.kind, target: item.target)
                        Text(AliasDraft.displayName(kind: item.kind, target: item.target))
                            .lineLimit(1)
                    } controls: {
                        aliasField(item, target: item.target)
                        if kind == .app {
                            applicationRecorder(path: item.target)
                        } else {
                            CommandShortcut(app: app, panel: .shortcutAlias(item.id)).recorder(app)
                        }
                    }
                    .compactCommandRow()
                    .onTapGesture(count: 2) { editor = AliasDraft(item) }
                    .commandLinkMenu(app, url: item.kind == "shortcut" ? AskyCommandLink(.shortcut, item.target).url : nil)
                    .settingsHighlightTarget("alias-" + item.id.uuidString, router: app.settingsRouter)
                    if kind == .shortcut {
                        CommandShortcut(app: app, panel: .shortcutAlias(item.id)).errorMessage
                    } else if let error = app.applicationHotKeyErrors[item.target] {
                        Text(error).font(.system(size: SettingsMetrics.errorTextSize)).foregroundStyle(ThemeColor.kTextNegative)
                    }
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
                if isSearching {
                    Text(kind.title)
                } else if kind == .app {
                    Text(cmdLoc("应用别名"))
                }
            }
        }
    }

    @ViewBuilder
    private var applicationHotKeysSection: some View {
        let items = filteredApplicationHotKeys
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty && app.preferences.applicationHotKeys.isEmpty {
                    Text(cmdLoc("暂无应用快捷键"))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items, id: \.path) { item in
                    let title = AliasDraft.displayName(kind: "app", target: item.path)
                    SettingsCommandRow(title: title, actions: appHotKeyActions(path: item.path, shortcut: item.shortcut)) {
                        AliasTargetIcon(kind: "app", target: item.path)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .fileNameLineLimit(1)
                            if let error = app.applicationHotKeyErrors[item.path] {
                                Text(error)
                                    .font(.system(size: SettingsMetrics.errorTextSize))
                                    .foregroundStyle(ThemeColor.kTextNegative)
                                    .lineLimit(1)
                            }
                        }
                    } controls: {
                        aliasField(nil, target: item.path)
                        applicationRecorder(path: item.path)
                    }
                    .compactCommandRow()
                    .onTapGesture(count: 2) {
                        appHotKeyEditor = AppHotKeyDraft(target: item.path, shortcut: item.shortcut)
                    }
                }
                if !isSearching {
                    HStack {
                        Spacer()
                        SettingsButton(cmdLoc("添加应用快捷键"), systemImage: "plus") {
                            appHotKeyEditor = AppHotKeyDraft()
                        }
                    }
                }
            } header: {
                Text(cmdLoc("应用快捷键"))
            }
        }
    }

    private func aliasField(_ item: LauncherAlias?, target: String) -> some View {
        let id = item?.id.uuidString ?? target
        let name = AliasDraft.displayName(kind: item?.kind ?? "app", target: target)
        return SettingsKeywordField(
            placeholder: loc("别名"), accessibilityLabel: name + " " + loc("别名"),
            identifier: "alias-keyword-" + id, initialValue: item?.alias ?? "",
            width: SettingsMetrics.keywordInputWidth, focus: $focusedCommand, focusValue: id
        ) { raw in
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return .success(item?.alias ?? "") }
            let aliasID = item?.id ?? UUID()
            if let problem = app.commandCoordinator.aliasProblem(value, excludingAliasID: aliasID) {
                return .failure(.invalid(problem))
            }
            if let index = app.preferences.aliases.firstIndex(where: { $0.id == aliasID }) {
                app.preferences.aliases[index].alias = value
            } else if item == nil && !app.preferences.hasApplicationAlias(forPath: target) {
                app.preferences.aliases.append(LauncherAlias(id: aliasID, alias: value, kind: "app", target: target))
            }
            return .success(value)
        }
    }

    private func applicationRecorder(path: String) -> some View {
        HotKeyRecorder(
            label: app.preferences.applicationHotKey(forPath: path)?.label ?? "",
            allowsPlainKey: false,
            onClear: {
                app.preferences.setApplicationHotKey(nil, forPath: path)
            },
            onRecordingChange: { app.onHotKeyRecordingChange?($0) }
        ) { code, modifiers, label in
            if let message = app.shortcutCoordinator.conflictMessage(
                for: .applicationHotKey(path),
                code: code,
                modifiers: modifiers
            ) {
                return .rejected(message)
            }
            guard app.onHotKeyProbe?(code, modifiers) != false else {
                return .rejected(loc("组合键已被占用，请换一个"))
            }
            app.preferences.setApplicationHotKey(
                LauncherActionShortcut(code: code, modifiers: modifiers, label: label),
                forPath: path
            )
            return .accepted
        }
        .help(app.applicationHotKeyErrors[path] ?? loc("快捷键"))
    }

    private func appHotKeyActions(path: String, shortcut: LauncherActionShortcut) -> [SettingsMoreMenuItem] {
        [
            .action(loc("编辑"), icon: "edit-3") {
                appHotKeyEditor = AppHotKeyDraft(target: path, shortcut: shortcut)
            },
            .divider,
            .action(loc("删除"), icon: "trash", destructive: true) {
                app.preferences.setApplicationHotKey(nil, forPath: path)
                app.settingsToast.showSuccess(loc("已删除"))
            }
        ]
    }

    @ViewBuilder
    private var hiddenApplicationsSection: some View {
        let items = filteredHiddenApplications
        if !items.isEmpty {
            Section {
                ForEach(items, id: \.self) { path in
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        AliasTargetIcon(kind: "app", target: path, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AliasDraft.displayName(kind: "app", target: path))
                                .fileNameLineLimit(1)
                            Text(path)
                                .font(.system(size: 11.5))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .fileNameLineLimit(1)
                        }
                        Spacer(minLength: 12)
                        SettingsButton(cmdLoc("恢复显示")) {
                            app.preferences.unhideApplication(path: path)
                            app.settingsToast.showSuccess(cmdLoc("已恢复显示"))
                        }
                    }
                }
            } header: {
                Text(cmdLoc("已隐藏的应用"))
            }
        }
    }

    private func aliasActions(_ item: LauncherAlias) -> [SettingsMoreMenuItem] {
        [
            .action(loc("编辑"), icon: "edit-3") { editor = AliasDraft(item) },
            .action(L10n.text("清除快捷键", table: .windowManagement), icon: "xmark", disabled: aliasShortcutLabel(item).isEmpty) {
                if item.kind == "app" { app.preferences.setApplicationHotKey(nil, forPath: item.target) }
                else { app.shortcutCoordinator.clearPanelHotKey(.shortcutAlias(item.id)) }
            },
            .divider,
            .action(loc("删除"), icon: "trash", destructive: true) {
                app.preferences.aliases.removeAll { $0.id == item.id }
                app.settingsToast.showSuccess(loc("已删除"))
            }
        ]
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
    init(kind: String, target: String) {
        id = UUID()
        isNew = true
        self.kind = kind
        self.target = target
        if kind == "app", !target.isEmpty {
            self.alias = Self.displayName(kind: "app", target: target)
                .split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
        }
    }
    init(_ item: LauncherAlias) {
        id = item.id; isNew = false; alias = item.alias; kind = item.kind; target = item.target
    }

    static func displayName(kind: String, target: String) -> String {
        kind == "app" ? URL(filePath: target).deletingPathExtension().lastPathComponent : target
    }
}

private struct AppHotKeyDraft: Identifiable {
    let id = UUID()
    let isNew: Bool
    var originalTarget: String?
    var target: String
    var shortcut: LauncherActionShortcut?

    init() {
        isNew = true
        originalTarget = nil
        target = ""
        shortcut = nil
    }

    init(target: String, shortcut: LauncherActionShortcut?) {
        self.isNew = shortcut == nil
        self.originalTarget = shortcut == nil ? nil : target
        self.target = target
        self.shortcut = shortcut
    }
}

private struct AppHotKeyEditor: View {
    @Bindable var app: AppModel
    @State var draft: AppHotKeyDraft
    let close: () -> Void

    private var dialogTitle: String {
        draft.isNew ? cmdLoc("添加应用快捷键") : cmdLoc("编辑应用快捷键")
    }

    private var canSave: Bool {
        !draft.target.isEmpty && draft.shortcut != nil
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
                    SettingsCardDivider()
                    SettingsCardRow {
                        LabeledContent(loc("快捷键")) {
                            HStack(spacing: 8) {
                                HotKeyRecorder(
                                    label: draft.shortcut?.label ?? "",
                                    allowsPlainKey: false,
                                    onClear: { draft.shortcut = nil },
                                    onRecordingChange: { app.onHotKeyRecordingChange?($0) }
                                ) { code, modifiers, label in
                                    let bindingTarget = draft.originalTarget ?? draft.target
                                    if let message = app.shortcutCoordinator.conflictMessage(
                                        for: .applicationHotKey(bindingTarget),
                                        code: code,
                                        modifiers: modifiers
                                    ) {
                                        return .rejected(message)
                                    }
                                    guard app.onHotKeyProbe?(code, modifiers) != false else {
                                        return .rejected(loc("组合键已被占用，请换一个"))
                                    }
                                    draft.shortcut = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                                    return .accepted
                                }
                                if draft.shortcut != nil {
                                    SettingsButton(loc("清除")) {
                                        draft.shortcut = nil
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.target = url.path
        if draft.shortcut == nil, let existing = app.preferences.applicationHotKey(forPath: url.path) {
            draft.shortcut = existing
        }
    }

    private func save() {
        guard canSave, let shortcut = draft.shortcut else { return }
        if let original = draft.originalTarget, original != draft.target {
            app.preferences.setApplicationHotKey(nil, forPath: original)
        }
        app.preferences.setApplicationHotKey(shortcut, forPath: draft.target)
        close()
    }
}

private struct AliasTargetIcon: View {
    let kind: String
    let target: String
    // System application icons include a transparent border around the visible 24 pt tile.
    var size: CGFloat = LauncherLayout.rowIconSize
    var body: some View {
        Image(nsImage: ToolService.launcherIcon(filePath: kind == "app" ? target : "/System/Applications/Shortcuts.app"))
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .frame(width: min(size, LauncherLayout.rowIconSize), height: min(size, LauncherLayout.rowIconSize))
            .accessibilityHidden(true)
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
            var updated = item
            updated.hotKey = app.preferences.aliases[index].hotKey
            app.preferences.aliases[index] = updated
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
                                    .action(cmdLoc("使用默认应用"), icon: "arrow.uturn.backward") { draft.applicationPath = "" },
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
        case "newChat": return (SettingsTab.agent.title, SettingsTab.agent.iconAsset)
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
        case "systemSettings":
            return ("\(launcherCrumb) › \(SettingsTab.systemSettings.title)", SettingsTab.systemSettings.iconAsset)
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
            if let panel = (PanelCommand.snippetCommands + PanelCommand.searches + PanelCommand.standalone).first(where: { $0.id == item.0 }) {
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
                keywords: [cmd.keyword, cmd.name, keyword, "快捷键", "hotkey", "shortcut", app.preferences.searchCommandHotKeys?[cmd.keyword]?.label ?? ""],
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
                keywords: [quicklink.name, quicklink.normalizedKeyword ?? "", app.preferences.quicklinkHotKeys?[quicklink.id.uuidString]?.label ?? "", quicklink.template, "quicklink", "快速链接"].filter { !$0.isEmpty },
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
                keywords: [display, alias.alias, alias.kind, alias.kind == "app"
                           ? app.preferences.applicationHotKey(forPath: alias.target)?.label ?? "" : alias.hotKey?.label ?? ""],
                destination: .commands(tab: tab, highlightID: "alias-" + alias.id.uuidString)
            ))
        }
        return items
    }

}
