import AppKit
import Contracts
import DirectActions
import Router
import SwiftUI
import Theme
import ToolService

/// Search spans all command and alias categories.
struct CommandsAndAliasesSettingsView: View {
    @Bindable var app: AppModel

    // The outgoing page must not rebuild its catalog for the next sidebar selection.
    let selectedTab: CommandsAndAliasesTab
    var loadShortcutNames: () async throws -> [String] = { try await ToolService.refreshLauncherShortcuts() }
    @State private var resolvedPaths: [String: String] = [:]
    @State private var applications: [LauncherCatalogItem] = []
    @State private var shortcuts: [LauncherCatalogItem] = []
    @State private var shortcutRefresh = 0
    @State private var loadingShortcuts = true
    @State private var query = ""
    @State private var editor: AliasDraft?
    @State private var appHotKeyEditor: AppHotKeyDraft?
    @State private var quicklinkEditor: QuicklinkDraft?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedCommand: String?

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func belongsToLauncherCommandTabs(_ id: String) -> Bool {
        app.isStandaloneSearchCommand(id) || ["applications", "quickLinks", "shortcuts"].contains(id)
    }

    private var filteredSearchCommands: [(String, String, String)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = app.availableSearchCommands.filter {
            term.isEmpty ? app.isStandaloneSearchCommand($0.0) : belongsToLauncherCommandTabs($0.0)
        }
        guard !term.isEmpty else { return pool }
        return pool.filter {
            let localized = L10n.text($0.1)
            return app.commandKeyword($0.0).localizedStandardContains(term)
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
        guard !term.isEmpty else { return KeywordCommand.builtIn }
        return KeywordCommand.builtIn.filter {
            let localized = L10n.text($0.name)
            return app.commandKeyword($0.keyword).localizedStandardContains(term)
                || app.preferences.searchCommandHotKeys?[$0.keyword]?.label.localizedStandardContains(term) == true
                || $0.keyword.localizedStandardContains(term)
                || $0.name.localizedStandardContains(term)
                || localized.localizedStandardContains(term)
                || PinyinMatcher.matches(term, in: $0.name)
                || PinyinMatcher.matches(term, in: localized)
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

    private var showsApplications: Bool { isSearching || selectedTab == .app }
    private var showsShortcuts: Bool { isSearching || selectedTab == .shortcut }

    private var savedApplicationPaths: Set<String> {
        guard showsApplications else { return [] }
        let preferences = app.preferences
        return preferences.hiddenApplicationPaths.union(preferences.applicationHotKeys.keys)
            .union(preferences.aliases.compactMap { $0.kind == "app" ? $0.target : nil })
    }

    private func reloadApplications() async {
        guard showsApplications else { return }
        let provider = app.launcherApps
        let items = await Task.detached(priority: .userInitiated) {
            provider.applicationCatalog().map { LauncherCatalogItem(kind: .app, target: $0.path, title: $0.name) }
        }.value
        if !Task.isCancelled { applications = items }
    }

    private func reloadShortcuts() async {
        guard showsShortcuts else { return }
        loadingShortcuts = true
        defer { if !Task.isCancelled { loadingShortcuts = false } }
        do {
            let names = try await loadShortcutNames()
            guard !Task.isCancelled else { return }
            let entries = app.launcherShortcuts.replaceNames(names)
            if entries.map(\.name) != shortcuts.map(\.target) {
                shortcuts = entries.map { LauncherCatalogItem(kind: .shortcut, target: $0.name) }
            }
        } catch {
            if !Task.isCancelled && selectedTab == .shortcut { app.settingsToast.showError(error.localizedDescription) }
        }
    }

    static func shortcutEditorURL(for name: String? = nil) -> URL? {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = name == nil ? "create-shortcut" : "open-shortcut"
        if let name { parts.queryItems = [URLQueryItem(name: "name", value: name)] }
        return parts.url
    }

    private func openShortcutEditor(_ name: String? = nil) {
        guard let url = Self.shortcutEditorURL(for: name), NSWorkspace.shared.open(url) else {
            app.settingsToast.showError(L10n.format("无法打开应用“%@”", L10n.text("快捷指令")))
            return
        }
        if name == nil { query = "" }
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        let apps = showsApplications ? LauncherCatalogItem.rows(applications, kind: .app, preferences: app.preferences, query: query, resolvedPaths: resolvedPaths) : []
        let actions = showsShortcuts ? LauncherCatalogItem.rows(shortcuts, kind: .shortcut, preferences: app.preferences, query: query) : []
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
                        if selectedTab == .shortcut {
                            SettingsButton(L10n.text("创建快捷指令", table: .commands), systemImage: "plus") { openShortcutEditor() }
                        }
                    }
                } content: {
                    let searches = isSearching || selectedTab == .search ? filteredSearchCommands : []
                    let builtIns = isSearching || selectedTab == .builtIn ? filteredBuiltInCommands : []
                    let links = isSearching || selectedTab == .quicklinks ? filteredQuicklinks : []
                    if isSearching && searches.isEmpty && builtIns.isEmpty
                        && links.isEmpty && apps.isEmpty && actions.isEmpty && !loadingShortcuts {
                        Section {
                            Text(L10n.text("未找到匹配的功能或指令")).foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }
                    if isSearching || selectedTab == .search {
                        searchCommandsSection(searches)
                    }
                    if isSearching || selectedTab == .builtIn {
                        builtInCommandsSection(builtIns)
                    }
                    if !isSearching && selectedTab == .quicklinks {
                        tabOwnedSearchCommandSection("quickLinks")
                    }
                    if isSearching || selectedTab == .quicklinks {
                        quicklinksSection(links)
                    }
                    if !isSearching && selectedTab == .app {
                        tabOwnedSearchCommandSection("applications")
                    }
                    if showsApplications { catalogSection(apps, kind: .app) }
                    if !isSearching && selectedTab == .shortcut {
                        tabOwnedSearchCommandSection("shortcuts")
                    }
                    if showsShortcuts { catalogSection(actions, kind: .shortcut) }
                }
                .lazyCommandSections(router: router, lazyRows: true)
                .task(id: savedApplicationPaths) {
                    let paths = savedApplicationPaths
                    let resolved = await Task.detached(priority: .userInitiated) {
                        Dictionary(uniqueKeysWithValues: paths.map { ($0, SettingsPreferences.normalizedApplicationPath($0)) })
                    }.value
                    if !Task.isCancelled { resolvedPaths = resolved }
                }
                .task(id: showsApplications ? app.applicationIndexRevision : nil) { await reloadApplications() }
                .task(id: showsShortcuts ? shortcutRefresh : nil) { await reloadShortcuts() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if showsShortcuts { shortcutRefresh &+= 1 }
                }
                .onChange(of: router.highlightNonce) { _, _ in query = "" }
                .task(id: router.pendingCommandEditToken) {
                    // The grouped Form on macOS 14 doesn't use the lazy stack's scroll targets.
                    if #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility { return }
                    guard let commandID = router.pendingCommandEditID else { return }
                    query = ""
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(commandID, anchor: .center)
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
            Section(L10n.text("搜索指令")) {
                searchCommandRow(item)
            }
        }
    }

    private func searchCommandRow(_ item: (String, String, String)) -> some View {
        LauncherSearchCommandRow(app: app, commandID: item.0, titleKey: item.1, focus: $focusedCommand)
            .settingsHighlightID("command-" + item.0)
    }

    @ViewBuilder
    private func searchCommandsSection(_ items: [(String, String, String)]) -> some View {
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty {
                    Text(L10n.text("未找到匹配的指令", table: .commands))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items, id: \.0) { item in
                    searchCommandRow(item)
                }
            } header: {
                if isSearching { Text(L10n.text("搜索指令")) }
            }
        }
    }

    @ViewBuilder
    private func builtInCommandsSection(_ items: [KeywordCommand]) -> some View {
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty {
                    Text(L10n.text("未找到匹配的指令", table: .commands))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items) { command in
                    LauncherSearchCommandRow(app: app, commandID: command.keyword, titleKey: command.name,
                                             builtIn: true, focus: $focusedCommand)
                        .settingsHighlightID("command-" + command.keyword)
                }
            } header: {
                if isSearching { Text(L10n.text("内置指令")) }
            }
        }
    }

    @ViewBuilder
    private func quicklinksSection(_ items: [Quicklink]) -> some View {
        if !isSearching || !items.isEmpty {
            Section {
                if items.isEmpty {
                    Text(isSearching ? L10n.text("未找到匹配的快速链接", table: .commands) : L10n.text("暂无自定义快速链接", table: .commands))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                ForEach(items) { item in
                    let shortcut = CommandShortcut(app: app, panel: .quicklink(item.id))
                    SettingsCommandRow(title: item.name, actions: quicklinkActions(item, shortcut: shortcut), error: shortcut.error) {
                        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                            Text(item.name)
                                .font(.system(size: SettingsMetrics.rowTitleSize))
                                .foregroundStyle(item.enabled ? ThemeColor.kText : ThemeColor.kTextSubtle)
                                .lineLimit(1)
                            Text(item.template)
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .fileNameLineLimit(1)
                                .help(item.template)
                        }
                    } controls: {
                        SettingsKeywordField(
                            placeholder: L10n.text("关键词"), accessibilityLabel: item.name + " " + L10n.text("关键词"),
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
                        Toggle(item.name, isOn: Binding(
                            get: { app.preferences.quicklinks.first { $0.id == item.id }?.enabled ?? item.enabled },
                            set: { value in
                                guard let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) else { return }
                                app.preferences.quicklinks[index].enabled = value
                            }
                        ))
                        .toggleStyle(SettingsCheckboxStyle())
                        .accessibilityIdentifier("quicklink-enabled-" + item.id.uuidString)
                    }
                    .onTapGesture(count: 2) { quicklinkEditor = QuicklinkDraft(item) }
                    .commandLinkMenu(app, url: item.canOpenFromCommandLink ? AskyCommandLink(.quicklink, item.id.uuidString).url : nil)
                    .settingsHighlightTarget("quicklink-\(item.id.uuidString)", router: app.settingsRouter)
                }
                if !isSearching {
                    HStack {
                        Spacer()
                        SettingsButton(L10n.text("添加快速链接", table: .commands), systemImage: "plus") {
                            quicklinkEditor = QuicklinkDraft()
                        }
                        .accessibilityIdentifier("add-quicklink-button")
                    }
                }
            } header: {
                if isSearching { Text(L10n.text("快速链接")) }
            }
        }
    }

    private func quicklinkActions(_ item: Quicklink, shortcut: CommandShortcut) -> [SettingsMoreMenuItem] {
        [
            .action(L10n.text("编辑"), icon: "edit-3") { quicklinkEditor = QuicklinkDraft(item) },
            .divider,
            .action(L10n.text("删除"), icon: "trash", destructive: true) {
                shortcut.clear()
                app.preferences.quicklinks.removeAll { $0.id == item.id }
                app.settingsToast.showSuccess(L10n.text("已删除"))
            },
        ]
    }

    @ViewBuilder
    private func catalogSection(_ items: [LauncherCatalogItem], kind: AliasKind) -> some View {
        if !items.isEmpty || (!isSearching && kind == .shortcut && !loadingShortcuts) {
            Section {
                if items.isEmpty { Text(L10n.text("暂无快捷指令", table: .commands)).foregroundStyle(ThemeColor.kTextSubtle) }
                ForEach(items) { item in
                    catalogRow(item).compactCommandRow()
                }
            } header: {
                Text(kind.title)
            }
        }
    }

    private func catalogRow(_ item: LauncherCatalogItem) -> some View {
        let shortcut = item.kind == .shortcut ? CommandShortcut(app: app, panel: .shortcutAlias(item.aliasID, item.target)) : nil
        let enabled = Binding(get: { item.enabled }, set: { item.setEnabled($0, in: &app.preferences) })
        return VStack(alignment: .leading, spacing: 4) {
            SettingsCommandRow(title: item.title,
                               editing: focusedCommand == item.id) {
                AliasTargetIcon(kind: item.kind.rawValue, target: item.target)
                Text(item.title).fileNameLineLimit(1).help(item.target)
            } controls: {
                SettingsKeywordField(
                    placeholder: L10n.text("别名"), accessibilityLabel: item.title + " " + L10n.text("别名"),
                    identifier: "alias-keyword-" + item.id, initialValue: item.alias?.alias ?? "",
                    width: SettingsMetrics.keywordInputWidth, focus: $focusedCommand, focusValue: item.id
                ) { item.saveAlias($0, in: app) }
                if let shortcut { shortcut.recorder(app) }
                else { applicationRecorder(path: item.target, label: item.hotKey?.label ?? "") }
                Toggle(item.title, isOn: enabled)
                    .toggleStyle(SettingsCheckboxStyle())
                    .accessibilityIdentifier("alias-enabled-" + item.id)
            }
            if let shortcut { shortcut.errorMessage }
            else if let error = app.applicationHotKeyErrors[item.target] {
                Text(error).font(.system(size: SettingsMetrics.errorTextSize)).foregroundStyle(ThemeColor.kTextNegative)
            }
        }
        .commandLinkMenu(app, url: item.kind == .shortcut ? AskyCommandLink(.shortcut, item.target).url : nil)
        .settingsHighlightTarget("alias-" + item.aliasID.uuidString, router: app.settingsRouter)
    }

    private func applicationRecorder(path: String, label: String) -> some View {
        HotKeyRecorder(
            label: label,
            allowsPlainKey: false,
            onClear: {
                app.preferences.setApplicationHotKey(nil, forPath: path)
            },
            onRecordingChange: { app.onHotKeyRecordingChange?($0) }
        ) { code, modifiers, label in
            let result = app.shortcutCoordinator.validateHotKey(.applicationHotKey(path), code: code, modifiers: modifiers)
            guard result == .accepted else { return result }
            app.preferences.setApplicationHotKey(
                LauncherActionShortcut(code: code, modifiers: modifiers, label: label),
                forPath: path
            )
            return .accepted
        }
        .help(app.applicationHotKeyErrors[path] ?? L10n.text("快捷键"))
    }

}
