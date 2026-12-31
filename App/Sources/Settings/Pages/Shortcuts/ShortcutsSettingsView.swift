import Router
import SwiftUI
import Theme
import ToolService

enum ShortcutCategory: String, CaseIterable {
    case global, commands, apps, system, tiling, local

    var title: String {
        switch self {
        case .global: L10n.text("全局快捷键")
        case .commands: L10n.text("指令与快捷键")
        case .apps: L10n.text("应用启动与切换快捷键")
        case .system: SettingsTab.systemSettings.title
        case .tiling: L10n.text("分屏指令与快捷键")
        case .local: L10n.text("应用内快捷键")
        }
    }
}

struct ShortcutsSettingsView: View {
    @Bindable var app: AppModel

    private var coordinator: ShortcutCoordinator { app.shortcutCoordinator }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var query: String
    @State private var offerForThisVisit: Bool

    init(app: AppModel, query: String = "") {
        self.app = app
        _query = State(initialValue: query)
        // Freeze eligibility for this visit so editing a row never moves it out from under the pointer.
        _offerForThisVisit = State(initialValue: !app.shortcutBannerDismissed && !RecommendedShortcuts(in: app.preferences).isApplied)
    }

    @State private var categories = Set<String>()
    @State private var filter = SettingsListMenu(presentation: .morph)
    @State private var collapsed = Set(ShortcutCategory.allCases.map(\.rawValue)
        + SettingsTab.allCases.map { "command-" + $0.id })
    @State private var searchCollapsed = Set<String>()
    @State private var appCatalog = LauncherCatalogCache()
    @State private var applications: [LauncherCatalogItem] = []
    @State private var resolvedPaths: [String: String] = [:]

    private var showsRecommendations: Bool {
        #if DEBUG
        switch app.settingsRouter.shortcutBannerPreview {
        case .active: return true
        case .completed: return false
        case .off: break
        }
        #endif
        return offerForThisVisit
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        let showBanner = showsRecommendations
        SettingsPageScaffold(tab: .shortcuts,
            search: .init(query: $query, prompt: L10n.text("搜索指令或名称"), identifier: "shortcut-search"),
            iconAction: .init(image: Image(systemName: "line.3.horizontal.decrease"),
                              title: L10n.text("筛选类型"), identifier: "shortcut-filter",
                              menu: filter, followsSearch: true, selected: !categories.isEmpty, action: showFilter)) {
            ScrollViewReader { proxy in
                SettingsPageScrollView(horizontalPadding: DSSpacing.lg) {
                    let search = SettingsCommandSearch(query)
                    if showBanner && search.term.isEmpty && categories.isEmpty {
                        RecommendedShortcutsBanner(app: app) { offerForThisVisit = false }
                            .id("apply-recommended-shortcuts")
                            .transition(.opacity)
                    }
                    sections(search)
                }
                .animation(reduceMotion ? nil : DSSizing.disclosure, value: showBanner)
                .environment(\.settingsScrollProxy, proxy)
                .task(id: router.highlightNonce) {
                    guard let target = router.highlightTargetID else { return }
                    reveal(target)
                    do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
        .onChange(of: query) { _, _ in searchCollapsed.removeAll() }
        .environment(\.isShortcutsSettingsPage, true)
        .task(id: needsApps ? app.applicationIndexRevision : nil) {
            guard needsApps else { return }
            let provider = app.launcherApps
            let catalog = await Task.detached(priority: .utility) {
                provider.applicationCatalog().map { LauncherCatalogItem(kind: .app, target: $0.path, title: $0.name) }
            }.value
            if !Task.isCancelled { applications = catalog }
        }
        .task(id: needsApps ? app.preferences.savedApplicationPaths : nil) {
            guard needsApps else { return }
            let paths = app.preferences.savedApplicationPaths
            let resolved = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: paths.map { ($0, SettingsPreferences.normalizedApplicationPath($0)) })
            }.value
            if !Task.isCancelled { resolvedPaths = resolved }
        }
    }

    private var needsApps: Bool {
        includes(.apps) && (!query.isEmpty || !collapsed.contains("apps"))
    }

    private func showFilter() {
        var items = ShortcutCategory.allCases.map { SettingsListMenu.Item(id: $0.rawValue, title: $0.title) }
        items.append(.init(id: "reset", title: L10n.text("清除筛选")))
        filter.open(items, selected: categories) { id in
            guard let id else { categories.removeAll(); return }
            if !categories.insert(id).inserted { categories.remove(id) }
        }
    }

    private func includes(_ category: ShortcutCategory) -> Bool {
        categories.isEmpty || categories.contains(category.rawValue)
    }

    private func reveal(_ target: String) {
        query = ""
        categories.removeAll()
        filter.dismiss()
        if target.hasPrefix("hotkey-local-") {
            collapsed.remove("local")
            for group in localGroups(SettingsCommandSearch("")) where group.actions.contains(where: {
                target == "hotkey-local-" + $0.rawValue
            }) { collapsed.remove(group.id) }
        } else if target.hasPrefix("sys-setting-") {
            collapsed.remove("system")
        } else if target.hasPrefix("window-cmd-") {
            collapsed.remove("tiling")
        } else if target == "application-hotkeys-entry" || target.hasPrefix("alias-") {
            collapsed.remove("apps")
        } else {
            let slot = GlobalHotKeySlot.allCases.first { target == "hotkey-global-" + $0.rawValue }
            let id = slot?.commandID ?? (target == "hotkey-global-menuSearch" ? "menuItems" :
                String(target.dropFirst(target.hasPrefix("command-") ? 8 : 7)))
            if Self.commandIDs.contains(id) {
                collapsed.remove("commands")
                collapsed.remove("command-" + Self.module(id).id)
            }
        }
    }

    struct LocalGroup {
        let title: String
        let sidebar: SettingsTab
        var id: String { "local-" + sidebar.id }
        let actions: [LocalShortcutAction]

        static var chat: Self {
            Self(title: L10n.text("AI 对话"), sidebar: .agent, actions: [.increaseReasoningEffort, .decreaseReasoningEffort, .closeChat])
        }
    }

    private func localGroups(_ search: SettingsCommandSearch) -> [LocalGroup] {
        let groups: [LocalGroup] = [
            .init(title: L10n.text("通用"), sidebar: .general, actions: [.settings, .typeFilter]),
            .init(title: L10n.text("文件与应用"), sidebar: .search, actions: [.reveal, .copyPath, .copyFile, .copyName, .fileInfo, .launcherPreview]),
            .init(title: L10n.text("启动器"), sidebar: .apps, actions: [.execute, .launcherUp, .launcherDown, .enterFolder, .back, .launcherEscape, .askAI, .launcherMore, .copyCommandLink, .windowPreviousDisplay, .windowNextDisplay]),
            .init(title: L10n.text("剪贴板历史"), sidebar: .clipboard, actions: [.clipboardCopy, .clipboardPasteKeepingOpen, .delete, .clipboardPreview, .clipboardMore, .paste, .clipboardUp, .clipboardDown, .clipboardEscape]),
            .init(title: L10n.text("快速预览"), sidebar: .screenshot, actions: LocalShortcutAction.previewActions),
            .init(title: L10n.text("快速操作", table: .quickActions), sidebar: .quickActions, actions: [.quickInsert, .quickCopy, .quickRetry, .quickCompare, .quickEscape]),
            .init(title: LocalGroup.chat.title, sidebar: .agent, actions: LocalGroup.chat.actions + [.send, .newline, .agentEscape])
        ]
        guard !search.term.isEmpty else { return groups }
        return groups.compactMap { group in
            if search.matchesTitle(group.title) { return group }
            let actions = group.actions.filter {
                search.matchesTitle($0.title) || search.matchesTitle(NSLocalizedString($0.title, comment: ""))
                    || search.matchesShortcut(app.preferences.shortcut($0).label)
            }
            return actions.isEmpty ? nil : LocalGroup(title: group.title, sidebar: group.sidebar, actions: actions)
        }
    }

    func localSection(_ group: LocalGroup) -> some View {
        DSCommandTableBlock.Disclosure(title: group.title, sidebar: group.sidebar,
                                       expanded: expansion(group.id), nested: true) {
            localRows(group.actions)
        }
    }

    private var empty: some View {
        DSFormCardBlock {
            DSLabel(L10n.text("未找到匹配的功能或指令"))
                .dsTextStyle(.body, color: DSColor.Text.secondary)
                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
                .frame(height: DSSizing.cellSingleHeight)
                .accessibilityIdentifier("settings-command-search-empty")
        }
    }

    private func expansion(_ id: String) -> Binding<Bool> {
        let hidden = SettingsCommandSearch(query).term.isEmpty ? $collapsed : $searchCollapsed
        return Binding(get: { !hidden.wrappedValue.contains(id) }, set: { open in
            if open { hidden.wrappedValue.remove(id) } else { hidden.wrappedValue.insert(id) }
        })
    }

    static let panels = PanelCommand.searches + PanelCommand.standalone + PanelCommand.calendarCommands + PanelCommand.tools
    private static let tilingCommands = WindowTilingCatalog.grouped().flatMap(\.commands)
    static let commandIDs = GlobalHotKeySlot.allCases.compactMap(\.commandID) + ["menuItems", "terminal"] + panels.map(\.id)

    static func module(_ id: String) -> SettingsTab {
        if let owner = CommandsAndAliasesExtensionDescriptor.owner(id) { return owner }
        if let feature = BuiltInSearchFeature.owner(of: id) { return feature.module.sidebarTab }
        if AppModel.quicklinkCommandIDs.contains(id) { return .quicklinks }
        switch id {
        case "terminal": return .terminal
        case "clipboard": return .clipboard
        case "windows", "windowManagement": return .windows
        case "newChat": return .agent
        case "systemSettings": return .systemSettings
        case "systemActions": return .systemActions
        case "plugins": return .extensions
        case "shortcuts": return .shortcutAliases
        case "files": return .search
        case "snippets", "snippet-create", "snippet-manage": return .snippets
        case "contacts", "contacts-create", "contacts-manage": return .contacts
        case "notepad", "notepad-create", "notepad-search": return .notepad
        case "calculator", "conversion", "currency", "calculatorHistory": return .calculator
        default: return .apps
        }
    }

    static func applicationRows(_ installed: [LauncherCatalogItem], preferences: SettingsPreferences,
                                query: String, resolvedPaths: [String: String],
                                cache: LauncherCatalogCache = LauncherCatalogCache()) -> [LauncherCatalogItem] {
        guard !query.isEmpty else { return [] }
        var seen = Set<String>()
        return cache.rows(installed, kind: .app, preferences: preferences, query: query,
                          resolvedPaths: resolvedPaths).filter {
            seen.insert($0.key).inserted
        }
    }

    @ViewBuilder private func sections(_ search: SettingsCommandSearch) -> some View {
        let standalone = GlobalHotKeySlot.allCases.filter { slot in
            includes(.global) && slot.commandID == nil && (search.matchesTitle(ShortcutCategory.global.title)
                || search.matchesTitle(slot.localizedTitle) || search.matchesTitle(slot.titleKey)
                || search.matchesShortcut(slot.shortcut(in: app.preferences).label))
        }
        let ids = search.term.isEmpty && includes(.commands) ? Self.commandIDs : Self.commandIDs.filter { id in
            includes(.commands) && (search.matchesTitle(ShortcutCategory.commands.title)
                || search.matchesTitle(Self.module(id).title) || search.matchesCommand(id, app: app)
                || (id == "newChat" && "aichat".localizedStandardContains(search.term)))
        }
        let locals = includes(.local) ? localGroups(search.matchesTitle(ShortcutCategory.local.title) ? SettingsCommandSearch("") : search) : []
        let panes = includes(.system) ? (search.term.isEmpty ? SystemSettingCatalog.all : SystemSettingCatalog.all.filter { pane in
            search.matchesTitle(SettingsTab.systemSettings.title)
                || search.matchesTitle(L10n.text(pane.titleKey, table: .systemSettings))
                || search.matchesTitle(pane.englishTitle)
                || search.matchesTitle(app.preferences.systemSettingAlias(pane.id))
                || search.matchesShortcut(app.preferences.systemSettingHotKey(pane.id)?.label ?? "")
        }) : []
        let tiling = includes(.tiling) ? (search.term.isEmpty ? Self.tilingCommands : Self.tilingCommands.filter { command in
            search.matchesTitle(ShortcutCategory.tiling.title)
                || search.matchesTitle(L10n.text(command.titleKey, table: .windowManagement))
                || search.matchesTitle(command.englishTitle)
                || search.matchesTitle(app.preferences.windowCommandAlias(command.id))
                || search.matchesShortcut(app.preferences.windowHotKey(for: command.id)?.label ?? "")
        }) : []
        let matches = includes(.apps) ? Self.applicationRows(applications, preferences: app.preferences,
            query: search.term, resolvedPaths: resolvedPaths, cache: appCatalog) : []
        let showApps = includes(.apps) && (SettingsSearchIndex.appHotKeyKeywords.contains(where: search.matchesTitle)
            || search.matchesTitle(ShortcutCategory.apps.title) || !matches.isEmpty)
        if standalone.isEmpty && ids.isEmpty && panes.isEmpty && tiling.isEmpty && !showApps && locals.isEmpty { empty }
        if !standalone.isEmpty { DSFormCardBlock { globalRows(standalone) } }
        if !ids.isEmpty { commandGroup(ids) }
        if showApps {
            DSCommandTableBlock.Disclosure(title: L10n.text("应用启动与切换快捷键"), sidebar: .apps,
                                           expanded: expansion("apps")) {
                let rows = matches.isEmpty ? appCatalog.rows(applications, kind: .app, preferences: app.preferences,
                    query: "", resolvedPaths: resolvedPaths) : matches
                if rows.isEmpty { LauncherCatalogEmpty(message: L10n.text("暂无可用应用", table: .launcher)) }
                LazyVStack(spacing: DSSpacing.none) {
                    ForEach(rows) { item in
                        LauncherCatalogRow(app: app, title: item.title, middleTruncate: true, help: item.target,
                            icon: .applications, aliasID: "alias-keyword-" + item.id,
                            alias: item.alias?.alias ?? "", save: { item.saveAlias($0, in: app) },
                            shortcut: item.applicationShortcut(in: app),
                            visibility: Binding(get: { item.enabled }, set: { item.setEnabled($0, in: &app.preferences) }),
                            checkID: "alias-enabled-" + item.id) {
                                AliasTargetIcon(kind: "app", target: item.target)
                            }
                    }
                }
            }.accessibilityIdentifier("application-hotkeys-entry")
        }
        if !panes.isEmpty {
            DSCommandTableBlock.Disclosure(title: SettingsTab.systemSettings.title, sidebar: .systemSettings,
                                           expanded: expansion("system")) {
                LazyVStack(spacing: DSSpacing.none) {
                    ForEach(panes) { pane in
                        SystemSettingCommandRow(app: app, pane: pane)
                    }
                }.disabled(!app.preferences.systemSettingsEnabled)
            }
        }
        if !tiling.isEmpty {
            DSCommandTableBlock.Disclosure(title: ShortcutCategory.tiling.title, sidebar: .windows, expanded: expansion("tiling")) {
                WindowCommandRows(app: app, commands: tiling)
            }
        }
        if !locals.isEmpty {
            DSCommandTableBlock.Disclosure(title: ShortcutCategory.local.title, sidebar: .shortcuts,
                                           expanded: expansion("local")) {
                ForEach(locals, id: \.id) { group in localSection(group) }
            }
        }
    }

    private func commandGroup(_ ids: [String]) -> some View {
        let title = ShortcutCategory.commands.title
        let expanded = expansion("commands")
        let available = ids.filter { app.isCommandAvailable($0) }
        let selection = Binding<DSCheckboxValue>(get: {
            .aggregate(available.map { !app.preferences.disabledSearchCommands.contains($0) })
        }, set: { value in
            let current = available.filter { app.isCommandAvailable($0) }
            if value == .on { app.preferences.disabledSearchCommands.subtract(current) }
            else { app.preferences.disabledSearchCommands.formUnion(current) }
        })
        return DSCommandTableBlock.Disclosure(title: title, sidebar: .shortcuts, expanded: expanded,
                                              selection: selection, disabled: available.isEmpty) {
            let groups = Dictionary(grouping: ids) { Self.module($0) }
            let width = ids.reduce(DSSizing.shortcutColumn) { width, id in
                let shortcut = CommandShortcut.launcher(app, commandID: id)
                return max(width, shortcut.columnWidth)
            }
            Group {
                HStack(spacing: DSSpacing.sm) {
                    DSLabel(L10n.text("名称")).frame(maxWidth: .infinity, alignment: .leading)
                        .dsGeometrySample("nameHeader")
                    DSLabel(L10n.text("别名")).padding(.leading, DSSpacing.sm)
                        .frame(width: DSSizing.aliasColumn, alignment: .leading)
                    DSLabel(L10n.text("快捷键")).padding(.leading, DSSpacing.xs)
                        .frame(width: width, alignment: .leading)
                    DSColor.Border.none.frame(width: DSSizing.iconButtonSize)
                }
                .dsTextStyle(.caption, color: DSColor.Text.tertiary)
                .padding(.leading, DSSpacing.cardRowHorizontalPadding).padding(.trailing, DSSizing.checkInset)
                .frame(height: DSSizing.buttonHeight).dsRowBoundary()
                ForEach(SettingsTab.allCases.filter { groups[$0] != nil }) { tab in
                    DSCommandTableBlock.Disclosure(title: tab.title, sidebar: tab,
                        expanded: expansion("command-" + tab.id), nested: true) {
                        ForEach(groups[tab] ?? [], id: \.self) { id in
                            commandRow(id).disabled(!app.isCommandAvailable(id))
                        }
                    }
                }
            }
            .environment(\.shortcutTableWidth, width)
        }
    }

    @ViewBuilder private func commandRow(_ id: String) -> some View {
        if let slot = GlobalHotKeySlot.allCases.first(where: { $0.commandID == id }) {
            GlobalShortcutRow(app: app, slot: slot)
                .settingsHighlightTarget("hotkey-global-" + slot.rawValue, router: app.settingsRouter)
        } else if id == "terminal" {
            TerminalCommandRow(app: app)
        } else if id == "menuItems" {
            LauncherSearchCommandRow(app: app, commandID: id)
                .settingsHighlightTarget("hotkey-global-menuSearch", router: app.settingsRouter)
        } else if let panel = Self.panels.first(where: { $0.id == id }) {
            PanelShortcutRow(app: app, panel: panel)
        }
    }

    private func globalRows(_ slots: [GlobalHotKeySlot]) -> some View {
        ForEach(slots) { slot in
            GlobalShortcutRow(app: app, slot: slot)
                .settingsHighlightTarget("hotkey-global-\(slot.rawValue)", router: app.settingsRouter)
        }
    }

    private func localRows(_ actions: [LocalShortcutAction]) -> some View {
        ForEach(actions) { action in
            let title = NSLocalizedString(action.title, comment: "")
            DSCell(title: title) {
                if action.isConfigurable {
                    ShortcutBindingEditor(app: app, title: title, label: app.preferences.shortcut(action).label,
                        local: true, clear: { coordinator.clearLocal(action) },
                        apply: { coordinator.applyLocal(action, code: $0, modifiers: $1, label: $2) },
                        reset: { coordinator.resetLocal(action) },
                        isDefault: app.preferences.shortcut(action).hasSameKeys(as: action.defaultShortcut))
                } else {
                    DSKeycaps(shortcut: action.defaultShortcut.label)
                        .opacity(DSColor.Interaction.disabledOpacity)
                }
            }
            .settingsHighlightTarget("hotkey-local-\(action.rawValue)", router: app.settingsRouter)
        }
    }
}

struct GlobalShortcutRow: View {
    @Bindable var app: AppModel
    let slot: GlobalHotKeySlot
    var title: String? = nil

    var body: some View {
        if let id = slot.commandID {
            LauncherSearchCommandRow(app: app, commandID: id, linkURL: slot.linkURL)
        } else {
            let coordinator = app.shortcutCoordinator
            let name = title ?? slot.localizedTitle
            let value = slot.shortcut(in: app.preferences)
            DSCell(title: name) {
                ShortcutBindingEditor(app: app, title: name, label: value.label,
                    icon: .settingsPage(slot == .launcher ? SettingsTab.general.id : SettingsTab.voiceInput.id),
                    status: coordinator.status(for: slot), clear: { coordinator.clearGlobal(slot) },
                    apply: { coordinator.applyGlobal(slot, code: $0, modifiers: $1, label: $2) },
                    reset: { coordinator.resetGlobal(slot) }, isDefault: value.hasSameKeys(as: slot.defaultShortcut))
            }
            .commandLinkMenu(app, url: slot.linkURL)
        }
    }
}

extension GlobalHotKeySlot {
    var linkURL: URL? {
        if self == .voiceInput { return URL(string: "asky://settings/voiceInput") }
        return URL(string: "asky://" + (self == .agent ? "chat?new=1" : commandID ?? "search"))
    }

    var commandID: String? {
        switch self {
        case .clipboard: "clipboard"
        case .windowSearch: "windows"
        case .launcher, .voiceInput: nil
        case .agent: "newChat"
        }
    }
}

struct PanelShortcutRow: View {
    let app: AppModel
    let panel: PanelCommand
    var keywordWidth = SettingsMetrics.aliasInputWidth

    var body: some View {
        LauncherSearchCommandRow(app: app, commandID: panel.id, keywordWidth: keywordWidth)
            .settingsHighlightTarget(panel.highlightID, router: app.settingsRouter)
    }
}

/// Command rows always use optional keycaps. Only standalone global slots offer factory resets.
@MainActor
struct CommandShortcut {
    let label: String
    let status: String
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    let clear: () -> Void

    var columnWidth: CGFloat {
        DSKeycaps.width(for: label) + DSSizing.shortcutAccessory
    }

    init(app: AppModel, panel: PanelCommand) {
        let coordinator = app.shortcutCoordinator
        label = panel.hotKey(in: app.preferences)?.label ?? ""
        status = coordinator.status(for: panel)
        apply = { coordinator.applyPanelHotKey(panel, code: $0, modifiers: $1, label: $2) }
        clear = { coordinator.clearPanelHotKey(panel) }
    }

    var error: String? { status.isEmpty || status == L10n.text("已注册") ? nil : status }

    static func launcher(_ app: AppModel, commandID: String) -> CommandShortcut {
        if commandID == "terminal" { return CommandShortcut(app: app, panel: .terminal) }
        if let panel = PanelCommand.launcherCommands.first(where: { $0.id == commandID }) {
            return CommandShortcut(app: app, panel: panel)
        }
        return CommandShortcut(app: app, commandID: commandID)
    }

    private init(app: AppModel, commandID: String) {
        let coordinator = app.shortcutCoordinator
        if let slot = GlobalHotKeySlot.allCases.first(where: { $0.commandID == commandID }) {
            label = slot.shortcut(in: app.preferences).label
            status = coordinator.status(for: slot)
            apply = { coordinator.applyGlobal(slot, code: $0, modifiers: $1, label: $2) }
            clear = { coordinator.clearGlobal(slot) }
            return
        }

        precondition(commandID == "menuItems")
        label = app.preferences.menuSearchHotKey?.label ?? ""
        status = app.menuSearchHotKeyStatus
        apply = { coordinator.applyMenuSearchHotKey(code: $0, modifiers: $1, label: $2) }
        clear = coordinator.clearMenuSearchHotKey
    }
}

struct LauncherSearchCommandRow: View {
    @Bindable var app: AppModel
    let commandID: String
    var keywordWidth = SettingsMetrics.aliasInputWidth
    var titleKey: String? = nil
    var builtIn = false
    var linkURL: URL? = nil
    var focus: FocusState<String?>.Binding? = nil
    @FocusState private var localFocus: String?
    @State private var draft = ""
    @Environment(\.shortcutTableWidth) private var tableWidth
    @Environment(\.isShortcutsSettingsPage) private var shortcutsPage
    @Environment(\.settingsPreparation) private var preparation

    private var displayTitle: String {
        L10n.text(titleKey ?? AppModel.searchCommands.first(where: { $0.0 == commandID })?.1 ?? commandID)
    }

    private var enabled: Binding<Bool> {
        let key = builtIn ? \SettingsPreferences.disabledBuiltInCommands : \SettingsPreferences.disabledSearchCommands
        return Binding(
            get: { !app.preferences[keyPath: key].contains(commandID) },
            set: { value in
                if value { app.preferences[keyPath: key].remove(commandID) }
                else { app.preferences[keyPath: key].insert(commandID) }
            }
        )
    }

    private var editing: Bool { (focus ?? $localFocus).wrappedValue == commandID }
    private var keyword: String { app.commandKeyword(commandID) }

    private func commitAlias() {
        guard draft != keyword else { return }
        switch app.commandCoordinator.saveLauncherKeyword(draft, for: commandID) {
        case .success(let normalized): draft = normalized
        case .failure(let error):
            draft = keyword
            app.settingsToast.showError(error.message)
        }
    }

    private var fieldID: String {
        commandID == "clipboard" ? "clipboard-launcher-command-keyword" : "command-keyword-" + commandID
    }

    // Keep one native field mounted for IME, Tab and programmatic command edits.
    private var keywordField: some View {
        let placeholder = L10n.text("别名")
        return TextField("", text: $draft, prompt: Text(placeholder).foregroundColor(DSColor.Text.placeholder))
            .textFieldStyle(.plain).font(Font(DSTypography.Token.body.font))
            .foregroundStyle(DSColor.Text.primary).lineLimit(1)
            .offset(y: DSTypography.aliasEditorOffset)
            .focused(focus ?? $localFocus, equals: commandID).focusEffectDisabled()
            .padding(.horizontal, DSSpacing.sm)
            .frame(width: DSSizing.aliasColumn, height: DSSizing.inlineInputHeight)
            .dsAliasHover(editing: editing)
            .background {
                if editing { DSColor.Border.none.fieldChrome(.settings, focused: true, hovered: false) }
            }
            .settingsTooltip(editing && (draft as NSString).size(withAttributes: [.font: DSTypography.Token.body.font]).width
                > DSSizing.aliasColumn - DSSpacing.lg ? draft : nil)
            .accessibilityLabel(displayTitle + " " + placeholder)
            .accessibilityIdentifier(fieldID)
            .onChange(of: keyword, initial: true) { _, value in draft = value }
            .onChange(of: editing) { _, editing in if !editing { commitAlias() } }
            .onSubmit(commitAlias)
            .onExitCommand { draft = keyword; (focus ?? $localFocus).wrappedValue = nil }
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        let shortcut = CommandShortcut.launcher(app, commandID: commandID)
        let checkboxID = commandID == "clipboard" ? "clipboard-launcher-command-enabled"
            : (builtIn ? "command-enabled-" : "search-command-enabled-") + commandID
        Group {
            if shortcutsPage {
                tableRow(shortcut, checkboxID: checkboxID)
            } else {
                // Embedded rows are hosted by the individual feature pages.
                SettingsCommandRow(title: displayTitle, actions: [], editing: editing) {
                    commandIcon.settingsListIcon()
                    Text(displayTitle).lineLimit(1).help(displayTitle)
                } controls: {
                    SettingsAliasField(
                        placeholder: L10n.text("别名"), accessibilityLabel: displayTitle + " " + L10n.text("别名"),
                        identifier: fieldID, initialValue: keyword, width: keywordWidth,
                        focus: focus ?? $localFocus, focusValue: commandID,
                        onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: commandID) },
                        onReset: { app.commandCoordinator.resetLauncherKeyword(for: commandID) }
                    ).id(commandID)
                    shortcutEditor(shortcut)
                } checkbox: {
                    Toggle(displayTitle, isOn: enabled)
                        .toggleStyle(SettingsCheckboxStyle()).accessibilityIdentifier(checkboxID)
                }
            }
        }
        .dsCommandAppearance(enabled: enabled.wrappedValue)
        .commandLinkMenu(app, url: linkURL ?? AskyCommandLink(.command, commandID).url)
        .settingsHighlightTarget(commandID == "clipboard" ? "clipboard-launcher-command" : "command-" + commandID,
                                 router: app.settingsRouter)
        .task(id: router.pendingCommandEditToken) {
            // An offscreen editor can only accept focus after its row has mounted.
            guard preparation == .visible, router.pendingCommandEditID == commandID else { return }
            await Task.yield()
            guard !Task.isCancelled, router.pendingCommandEditID == commandID else { return }
            (focus ?? $localFocus).wrappedValue = commandID
            router.pendingCommandEditID = nil
        }
    }

    private var commandIcon: some View {
        Group {
            if builtIn { CommandIcon(keyword: commandID) }
            else { LauncherFunctionIcon(kind: .searchCommand(commandID)) }
        }
    }

    private func shortcutEditor(_ shortcut: CommandShortcut) -> some View {
        ShortcutBindingEditor(app: app, title: displayTitle, label: shortcut.label,
                              icon: .searchCommand(commandID), status: shortcut.status,
                              clear: shortcut.clear, apply: shortcut.apply)
            .frame(width: tableWidth ?? max(DSSizing.shortcutColumn, shortcut.columnWidth), alignment: .leading)
    }

    private func tableRow(_ shortcut: CommandShortcut, checkboxID: String) -> some View {
        HStack(spacing: DSSpacing.sm) {
            commandIcon.dsRowIcon()
            DSLabel(displayTitle).dsTextStyle(.body, color: DSColor.Text.primary)
                .lineLimit(1).help(displayTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            keywordField.id(commandID)
            shortcutEditor(shortcut)
            DSCheckbox(title: displayTitle, value: Binding(
                get: { enabled.wrappedValue ? .on : .off },
                set: { enabled.wrappedValue = $0 == .on }
            )).accessibilityIdentifier(checkboxID)
        }
        .padding(.leading, DSSpacing.cardRowHorizontalPadding).padding(.trailing, DSSizing.checkInset)
        .frame(height: DSSizing.commandRow)
        .contentShape(Rectangle())
        .dsRowBoundary()
    }
}

extension EnvironmentValues {
    @Entry var shortcutTableWidth: CGFloat?
}

/// Global bindings disallow plain keys, support double-tap modifiers and must
/// suspend registered shortcuts while the native recorder owns the keyboard.
struct ShortcutBindingEditor: View {
    let app: AppModel
    let title: String
    let label: String
    var icon: LauncherFunctionIcon.Kind = .shortcuts
    var status = ""
    var local = false
    let clear: () -> Void
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    var reset: (() -> HotKeyApplyResult)?
    var isDefault = false
    @Environment(\.dsCommandDimmed) private var rowDimmed
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glass
    @State private var reference = AppDialogWeakViewBox()
    @State private var hovered = false
    @State private var recording = false

    private var field: HotKeyRecorderField? { reference.view as? HotKeyRecorderField }
    private var reveal: Bool { reset == nil && enabled && hovered && !label.isEmpty }

    var body: some View {
        HStack(spacing: DSSpacing.accessoryGap) {
            slot
            if let reset {
                DSResetButton {
                    field?.cancelRecording()
                    switch reset() {
                    case .accepted: app.settingsToast.showSuccess(L10n.text("已恢复默认"))
                    case .rejected(let message):
                        app.settingsToast.showError(message.isEmpty ? L10n.text("组合键已被占用，请换一个") : message)
                    }
                }
                .disabled(isDefault)
                .dsGeometrySample(isDefault ? "resetDisabled" : "resetEnabled")
            }
        }
    }

    private var slot: some View {
        DSShortcutValue(label: label, placeholder: L10n.text("录制快捷键"), hasDefault: reset != nil,
                        hovered: enabled && hovered)
        .overlay {
            if enabled {
                HotKeyRecorderControl(label: label, allowsPlainKey: local, allowsDoubleTapModifier: !local,
                    onClear: clear, onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    onVisualStateChange: { active, _ in recording = active }, apply: apply,
                    destination: .init(title: title, icon: icon, scheme: scheme, showsClear: reveal, glassOverride: glass),
                    onHover: { hovered = $0 }, onMount: { reference.view = $0 })
            }
        }
        .focusable(enabled).dsControlFocus(visible: !recording)
        .onKeyPress(keys: [.space, .return]) { _ in
            field?.accessibilityPerformPress() == true ? .handled : .ignored
        }
        .overlay(alignment: .trailing) {
            if reveal {
                Button { field?.cancelRecording(); clear() } label: {
                    Image(systemName: "xmark").font(DSTypography.clearSymbol)
                        .foregroundStyle(DSColor.Icon.secondary)
                        .frame(width: DSSizing.keycap, height: DSSizing.keycap).contentShape(Rectangle())
                }
                .buttonStyle(.pressScale).dsControlFocus()
                .accessibilityLabel(L10n.text("清除快捷键", table: .windowManagement))
                .padding(.trailing, DSSpacing.xs)
            }
        }
        .onChange(of: scheme) { _, _ in field?.cancelRecording() }
        .onChange(of: glass) { _, _ in field?.cancelRecording() }
        .opacity(enabled || rowDimmed ? 1 : DSColor.Interaction.disabledOpacity)
        .help(status.isEmpty || status == L10n.text("已注册") ? L10n.text("快捷键") : status)
    }
}
