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
    #if DEBUG
    // Whole-window regressions must never query the user's Shortcuts library.
    static var shortcutNamesForTesting: [String]?
    #endif
    var loadShortcutNames: @MainActor () async throws -> [String] = {
        #if DEBUG
        if let fixture = CommandsAndAliasesSettingsView.shortcutNamesForTesting { return fixture }
        #endif
        return try await ToolService.refreshLauncherShortcuts()
    }
    @State private var resolvedPaths: [String: String] = [:]
    @State private var appCatalog = LauncherCatalogCache()
    @State private var shortcutCatalog = LauncherCatalogCache()
    @State private var applications: [LauncherCatalogItem] = []
    @State private var shortcuts: [LauncherCatalogItem] = []
    @State private var shortcutRefresh = 0
    @State private var manualRefresh = false
    @State private var loadingShortcuts = true
    @State private var query = ""
    @State private var editor: AliasDraft?
    @State private var appHotKeyEditor: AppHotKeyDraft?
    @State private var dialogAnchor = AppDialogWeakViewBox()
    @State private var loadedShortcuts = false
    @State private var loadingApplications = true

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func belongsToLauncherCommandTabs(_ id: String) -> Bool {
        app.isStandaloneSearchCommand(id) || ["applications", "shortcuts"].contains(id) || AppModel.quicklinkCommandIDs.contains(id)
    }

    private var filteredSearchCommands: [(String, String, String)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = app.availableSearchCommands.filter {
            belongsToLauncherCommandTabs($0.0)
        }
        guard !term.isEmpty else { return pool }
        let search = SettingsCommandSearch(term)
        return pool.filter { search.matchesCommand($0.0, titleKey: $0.1, app: app) }
    }

    static func filteredWebCommands(app: AppModel, query: String) -> [KeywordCommand] {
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
                || item.tag?.localizedStandardContains(term) == true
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
        return app.preferences.savedApplicationPaths
    }

    private func reloadApplications() async {
        guard showsApplications else { return }
        loadingApplications = true
        defer { if !Task.isCancelled { loadingApplications = false } }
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
        // Page entry and app activation refresh the catalog silently. Keep the last good list.
        let manual = manualRefresh
        manualRefresh = false
        let names: [String]
        do { names = try await loadShortcutNames() }
        catch {
            if manual && !Task.isCancelled { app.settingsToast.showError(error.localizedDescription) }
            return
        }
        guard !Task.isCancelled else { return }
        if manual { app.settingsToast.showSuccess(L10n.text("已刷新")) }
        loadedShortcuts = true
        let entries = app.launcherShortcuts.replaceNames(names)
        if entries.map(\.name) != shortcuts.map(\.target) {
            shortcuts = entries.map { LauncherCatalogItem(kind: .shortcut, target: $0.name) }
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

    private var refresh: SettingsPageIconAction? {
        guard selectedTab == .shortcut else { return nil }
        return SettingsPageIconAction(image: Image(mingCute: "arrow.clockwise"), title: L10n.text("刷新"),
            identifier: "shortcut-refresh", isLoading: loadingShortcuts, action: {
                guard !loadingShortcuts else { return }
                manualRefresh = true
                loadingShortcuts = true
                shortcutRefresh &+= 1
            })
    }

    private var commandIDs: [String] {
        if isSearching { return filteredSearchCommands.map(\.0) }
        switch selectedTab {
        case .app: return ["applications", "menuItems"]
        case .quicklinks: return AppModel.quicklinkCommandIDs
        case .shortcut: return ["shortcuts"]
        case .search, .builtIn: return []
        }
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        let apps = showsApplications ? appCatalog.rows(applications, kind: .app, preferences: app.preferences,
            query: query, resolvedPaths: resolvedPaths) : []
        let actions = showsShortcuts ? shortcutCatalog.rows(shortcuts, kind: .shortcut, preferences: app.preferences,
            query: query) : []
        let ids = commandIDs
        let links = isSearching || selectedTab == .quicklinks ? filteredQuicklinks : []
        let sites = isSearching ? Self.filteredWebCommands(app: app, query: query).map(\.keyword) : []
        let chords = (ids + sites).map { CommandShortcut.launcher(app, commandID: $0).label }
            + (apps + actions).compactMap { $0.hotKey?.label }
            + links.compactMap { app.preferences.quicklinkHotKeys?[$0.id.uuidString]?.label }
        LauncherCatalogPage(tab: selectedTab.sidebarTab, router: router,
            search: .init(query: $query, prompt: L10n.text("搜索指令或名称"), identifier: "command-search"),
            action: refresh, chords: chords) {
            if !isSearching && selectedTab == .app {
                DSFormCardBlock {
                    DSCell(title: L10n.text("应用快捷键行为")) {
                        DSSelect(selection: $app.preferences.applicationHotKeyMode, options: [
                            (.toggleVisibility, L10n.text("切换显隐")),
                            (.alwaysShow, L10n.text("始终唤出窗口"))
                        ]).accessibilityIdentifier("application-hotkey-mode")
                    }
                }
            }
            LauncherCatalogCommands(app: app, ids: ids,
                heading: selectedTab == .quicklinks && !isSearching ? L10n.text("指令与快捷键") : L10n.text("搜索指令"),
                followsHero: selectedTab != .app || isSearching)
            LauncherCatalogCommands(app: app, ids: sites, heading: L10n.text("内置指令"))
            if !links.isEmpty || (!isSearching && selectedTab == .quicklinks) { quicklinksSection(links) }
            if showsApplications { catalogSection(apps, kind: .app) }
            if showsShortcuts { catalogSection(actions, kind: .shortcut) }
            if isSearching && ids.isEmpty && sites.isEmpty && links.isEmpty && apps.isEmpty && actions.isEmpty {
                LauncherCatalogEmpty().dsActivityOverlay(loadingShortcuts || loadingApplications)
            }
        }
        .background(AppDialogViewReader(box: dialogAnchor))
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
            if showsShortcuts && !loadingShortcuts { shortcutRefresh &+= 1 }
        }
        .onChange(of: router.highlightNonce) { _, _ in query = "" }
        .task(id: router.pendingQuicklinkEditToken) {
            guard let quicklinkID = router.pendingQuicklinkEditID else { return }
            query = ""
            await Task.yield()
            guard !Task.isCancelled else { return }
            if let item = app.preferences.quicklinks.first(where: { $0.id == quicklinkID }) {
                app.onOpenLauncherForm?(.quicklink(QuicklinkForm(item)))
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
        .settingsDialog(isPresented: editor != nil || appHotKeyEditor != nil) {
            if let draft = editor {
                AliasEditor(app: app, draft: draft) { editor = nil }
                    .id(draft.id)
            } else if let draft = appHotKeyEditor {
                AppHotKeyEditor(app: app, draft: draft) { appHotKeyEditor = nil }
                    .id(draft.id)
            }
        }
    }

    private func quicklinksSection(_ items: [Quicklink]) -> some View {
        LauncherCatalogSection(title: L10n.text("快速链接")) {
            if !isSearching {
                DSAddActionCell(title: L10n.text("创建快速链接")) {
                    app.onOpenLauncherForm?(.quicklink(QuicklinkForm()))
                }.accessibilityIdentifier("add-quicklink-button")
            }
        } content: {
            if items.isEmpty { LauncherCatalogEmpty(message: L10n.text("暂无自定义快速链接", table: .commands), symbol: .quicklinks) }
            LazyVStack(spacing: DSSpacing.none) {
                ForEach(items) { item in quicklinkRow(item).id("quicklink-" + item.id.uuidString) }
            }
        }
    }

    private func quicklinkRow(_ item: Quicklink) -> some View {
        let shortcut = CommandShortcut(app: app, panel: .quicklink(item.id))
        let actions = quicklinkActions(item, shortcut: shortcut)
        let record = SettingsRecordActions(edit: actions.edit, enabled: actions.enabled, delete: {
            guard let window = dialogAnchor.view?.window else { return }
            let alert = AppDialog.make()
            alert.messageText = L10n.text("删除快速链接")
            alert.informativeText = item.name
            alert.addDeliberateButton(L10n.text("删除"), risk: .deletionWithWarning)
            alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
            Task {
                guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
                      app.preferences.quicklinks.contains(where: { $0.id == item.id }) else { return }
                actions.delete()
            }
        })
        let local = item.template.hasPrefix("/") || item.template.hasPrefix("~/") || item.template.hasPrefix("file:")
        return LauncherCatalogRow(app: app, title: item.name, detail: local ? item.template : nil, help: item.template,
            icon: .quickLinks, aliasID: "quicklink-keyword-" + item.id.uuidString,
            alias: item.normalizedKeyword ?? "", save: { raw in
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if let problem = app.commandCoordinator.quicklinkKeywordProblem(value, excludingQuicklinkID: item.id) {
                    return .failure(.invalid(problem))
                }
                if let index = app.preferences.quicklinks.firstIndex(where: { $0.id == item.id }) {
                    app.preferences.quicklinks[index].keyword = value.isEmpty ? nil : value
                }
                return .success(value)
            }, shortcut: .command(shortcut), record: record) {
                QuicklinkArtwork(item: item)
            }
            .environment(\.settingsMoreMenuMotion, .quick)
            .commandLinkMenu(app, url: item.canOpenFromCommandLink ? AskyCommandLink(.quicklink, item.id.uuidString).url : nil)
            .settingsHighlightTarget("quicklink-" + item.id.uuidString, router: app.settingsRouter)
    }

    func quicklinkActions(_ item: Quicklink, shortcut: CommandShortcut) -> SettingsRecordActions {
        SettingsRecordActions(edit: {
            app.onOpenLauncherForm?(.quicklink(QuicklinkForm(item)))
        }, enabled: app.recordEnabled(.quicklink(item.id)), delete: {
            shortcut.clear()
            app.preferences.disabledRecords.remove(.quicklink(item.id))
            app.preferences.quicklinks.removeAll { $0.id == item.id }
            app.settingsToast.showSuccess(L10n.text("已删除"))
        })
    }

    @ViewBuilder
    private func catalogSection(_ items: [LauncherCatalogItem], kind: AliasKind) -> some View {
        let waiting = kind == .app ? loadingApplications : loadingShortcuts
        if !items.isEmpty || !isSearching {
            LauncherCatalogSection(title: kind.title) {
                if !isSearching {
                    if kind == .app {
                        DSAddActionCell(title: L10n.text("选择其他位置应用…"), checkboxColumn: true, action: pickApplication)
                            .accessibilityIdentifier("add-application-button")
                    } else {
                        DSAddActionCell(title: L10n.text("添加"), checkboxColumn: true) { openShortcutEditor() }
                            .accessibilityIdentifier("add-shortcut-button")
                    }
                }
            } content: {
                if items.isEmpty {
                    LauncherCatalogEmpty(message: kind == .app ? L10n.text("暂无可用应用", table: .launcher)
                        : L10n.text("暂无快捷指令", table: .commands))
                        .dsActivityOverlay(waiting)
                } else {
                    let duplicates = Set(Dictionary(grouping: items, by: \.title).filter { $0.value.count > 1 }.keys)
                    let known = Set(shortcuts.map(\.target))
                    LazyVStack(spacing: DSSpacing.none) {
                        ForEach(items) { item in
                            catalogRow(item, duplicate: duplicates.contains(item.title),
                                missing: kind == .shortcut && loadedShortcuts && !waiting && !known.contains(item.target))
                                .id(item.highlightID)
                                .overlay(alignment: .bottom) {
                                    if item.id != items.last?.id { DSDivider(inset: DSSpacing.cardRowHorizontalPadding) }
                                }
                        }
                    }
                    .transformPreference(DSRowBounds.self) { $0.removeAll() }.dsRowBoundary()
                }
            }
        }
    }

    private func pickApplication() {
        AppHotKeyEditor.pickApplication { url in
            let path = SettingsPreferences.normalizedApplicationPath(url.path)
            var draft = AppHotKeyDraft(target: "", shortcut: nil)
            draft.target = path
            draft.shortcut = app.preferences.applicationHotKey(forPath: path)
            appHotKeyEditor = draft
        }
    }

    private func catalogRow(_ item: LauncherCatalogItem, duplicate: Bool, missing: Bool) -> some View {
        let isApp = item.kind == .app
        let shortcut: LauncherCatalogShortcut = isApp ? item.applicationShortcut(in: app) :
            .command(CommandShortcut(app: app, panel: .shortcutAlias(item.aliasID, item.target)))
        let visibility = Binding(get: { item.enabled }, set: { item.setEnabled($0, in: &app.preferences) })
        let cleanup: [SettingsMoreMenuItem] = missing ? [
            .action(L10n.text("移除", table: .systemActions), icon: "trash") {
                removeMapping(item)
            }
        ] : []
        return LauncherCatalogRow(app: app, title: item.title, detail: isApp && duplicate ? item.target : nil,
            middleTruncate: isApp, help: item.target, icon: isApp ? .applications : .shortcuts, aliasID: "alias-keyword-" + item.id,
            alias: item.alias?.alias ?? "", save: { item.saveAlias($0, in: app) }, shortcut: shortcut,
            visibility: visibility, checkID: "alias-enabled-" + item.id, actions: cleanup,
            edit: isApp || missing ? nil : { openShortcutEditor(item.target) }) {
                AliasTargetIcon(kind: item.kind.rawValue, target: item.target)
            }
            .commandLinkMenu(app, url: isApp ? nil : AskyCommandLink(.shortcut, item.target).url)
            .settingsHighlightTarget(item.highlightID, router: app.settingsRouter)
    }

    private func removeMapping(_ item: LauncherCatalogItem) {
        guard let window = dialogAnchor.view?.window else { return }
        let alert = AppDialog.make()
        alert.messageText = L10n.text("移除", table: .systemActions)
        alert.informativeText = item.title
        alert.addDeliberateButton(L10n.text("移除", table: .systemActions), risk: .destructive)
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        Task {
            guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
                  !shortcuts.contains(where: { $0.target == item.target }) else { return }
            var prefs = app.preferences
            prefs.aliases.removeAll { $0.id == item.aliasID && $0.kind == "shortcut" && $0.target == item.target }
            if !prefs.aliases.contains(where: { $0.kind == "shortcut" && $0.target == item.target }) {
                prefs.hiddenShortcutNames.remove(item.target)
            }
            app.preferences = prefs
        }
    }

}

extension LauncherCatalogItem {
    @MainActor func applicationShortcut(in app: AppModel) -> LauncherCatalogShortcut {
        let path = target
        return LauncherCatalogShortcut(label: hotKey?.label ?? "", error: app.applicationHotKeyErrors[path],
            clear: { app.preferences.setApplicationHotKey(nil, forPath: path) }) { code, modifiers, label in
                let result = app.shortcutCoordinator.validateHotKey(.applicationHotKey(path), code: code, modifiers: modifiers)
                guard result == .accepted else { return result }
                app.preferences.setApplicationHotKey(.init(code: code, modifiers: modifiers, label: label), forPath: path)
                return .accepted
            }
    }
}
