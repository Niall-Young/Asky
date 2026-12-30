import Router
import SwiftUI
import Theme
import ToolService

enum ShortcutScope: Int, CaseIterable {
    case global, local

    var title: String {
        switch self {
        case .global: L10n.text("全局快捷键")
        case .local: L10n.text("应用内快捷键")
        }
    }
}

struct ShortcutsSettingsView: View {
    @Bindable var app: AppModel

    private var coordinator: ShortcutCoordinator { app.shortcutCoordinator }

    @State private var query = ""
    @State private var applications: [LauncherCatalogItem] = []
    @State private var resolvedPaths: [String: String] = [:]

    var body: some View {
        @Bindable var router = app.settingsRouter
        let search = SettingsCommandSearch(query)
        SettingsPageScaffold(tab: .shortcuts,
            search: .init(query: $query, prompt: L10n.text("搜索指令或名称"),
                          identifier: "shortcut-search")) {
            SettingsForm(slideIndex: router.shortcutScope.rawValue) {
                SettingsSegmentedControl(
                    selection: $router.shortcutScope,
                    options: ShortcutScope.allCases.map { ($0, $0.title) },
                    identifier: "shortcut-scope",
                    accessibilityLabel: SettingsTab.shortcuts.title
                )
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            } content: {
                if router.shortcutScope == .global {
                    globalSections(search)
                } else {
                    let groups = localGroups(search)
                    if groups.isEmpty {
                        Section { SettingsCommandSearch.emptyMessage }
                    }
                    ForEach(groups, id: \.title) { group in
                        localSection(group)
                    }
                }
            }
        }
        .onChange(of: router.highlightNonce) { _, _ in query = "" }
        .environment(\.isShortcutsSettingsPage, true)
        .task(id: app.applicationIndexRevision) {
            let provider = app.launcherApps
            let catalog = await Task.detached(priority: .utility) {
                provider.applicationCatalog().map { LauncherCatalogItem(kind: .app, target: $0.path, title: $0.name) }
            }.value
            if !Task.isCancelled { applications = catalog }
        }
        .task(id: app.preferences.savedApplicationPaths) {
            let paths = app.preferences.savedApplicationPaths
            let resolved = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: paths.map { ($0, SettingsPreferences.normalizedApplicationPath($0)) })
            }.value
            if !Task.isCancelled { resolvedPaths = resolved }
        }
    }

    struct LocalGroup {
        let title: String
        let actions: [LocalShortcutAction]

        static var chat: Self {
            Self(title: L10n.text("AI 对话"), actions: [.increaseReasoningEffort, .decreaseReasoningEffort, .closeChat])
        }
    }

    private func localGroups(_ search: SettingsCommandSearch) -> [LocalGroup] {
        let groups: [LocalGroup] = [
            .init(title: L10n.text("通用"), actions: [.settings, .typeFilter]),
            .init(title: L10n.text("文件与应用"), actions: [.reveal, .copyPath, .copyFile, .copyName, .fileInfo, .launcherPreview]),
            .init(title: L10n.text("启动器"), actions: [.askAI, .launcherMore, .copyCommandLink, .windowPreviousDisplay, .windowNextDisplay]),
            .init(title: L10n.text("剪贴板历史"), actions: [.clipboardCopy, .clipboardPasteKeepingOpen, .delete, .clipboardPreview, .clipboardMore]),
            .init(title: L10n.text("快速预览"), actions: LocalShortcutAction.previewActions),
            .init(title: L10n.text("快速操作", table: .quickActions), actions: [.quickInsert, .quickCopy, .quickRetry, .quickCompare]),
            .chat
        ]
        guard !search.term.isEmpty else { return groups }
        return groups.compactMap { group in
            let actions = group.actions.filter {
                search.matchesTitle($0.title) || search.matchesTitle(NSLocalizedString($0.title, comment: ""))
                    || search.matchesShortcut(app.preferences.shortcut($0).label)
            }
            return actions.isEmpty ? nil : LocalGroup(title: group.title, actions: actions)
        }
    }

    func localSection(_ group: LocalGroup) -> some View {
        SettingsSection(group.title) { localRows(group.actions) }
    }

    private static let panels = PanelCommand.calculations + [.systemSettings]
        + PanelCommand.featurePanels + PanelCommand.calendarCommands
        + PanelCommand.standalone.filter { BuiltInSearchFeature.owner(of: $0.id) != nil }

    static func applicationRows(_ installed: [LauncherCatalogItem], preferences: SettingsPreferences,
                                query: String, resolvedPaths: [String: String]) -> [LauncherCatalogItem] {
        guard !query.isEmpty else { return [] }
        var seen = Set<String>()
        return LauncherCatalogItem.rows(installed, kind: .app, preferences: preferences, query: query,
                                        resolvedPaths: resolvedPaths).filter {
            seen.insert($0.key).inserted
        }
    }

    @ViewBuilder private func globalSections(_ search: SettingsCommandSearch) -> some View {
        let slots = GlobalHotKeySlot.allCases.filter { slot in
            if let id = slot.commandID {
                return search.matchesCommand(id, app: app)
                    || (slot == .agent && "aichat".localizedStandardContains(search.term))
            }
            return search.matchesTitle(slot.localizedTitle) || search.matchesTitle(slot.titleKey)
                || search.matchesShortcut(slot.shortcut(in: app.preferences).label)
        }
        let standalone = slots.filter { $0.commandID == nil }
        let commands = slots.filter { $0.commandID != nil }
        let menu = search.matchesCommand("menuItems", app: app)
        let panels = Self.panels.filter { search.matchesCommand($0.id, app: app) }
        let settings = search.matchesTitle(SettingsTab.systemSettings.title)
        let tilingTitle = L10n.text("分屏指令与快捷键")
        let tiling = search.matchesTitle(tilingTitle)
        let hasCommands = !commands.isEmpty || menu || !panels.isEmpty

        let showApps = SettingsSearchIndex.appHotKeyKeywords.contains(where: search.matchesTitle)
        let matches = Self.applicationRows(applications, preferences: app.preferences, query: search.term, resolvedPaths: resolvedPaths)
        if standalone.isEmpty && !hasCommands && !settings && !tiling && !showApps && matches.isEmpty {
            Section { SettingsCommandSearch.emptyMessage }
        }
        if !standalone.isEmpty {
            Section { globalRows(standalone) }
        }
        if !matches.isEmpty {
            Section {
                ForEach(matches) { item in
                    SettingsNavigationRow(item.title, value: item.hotKey?.label,
                                          action: { app.settingsRouter.navigate(to: .applicationHotKey(item.target)) }) {
                        AliasTargetIcon(kind: "app", target: item.target).settingsListIcon()
                    }
                    .help(item.target)
                }
            }
        }
        if hasCommands {
            SettingsSection(L10n.text("指令与快捷键")) {
                globalRows(commands)
                if menu {
                    LauncherSearchCommandRow(app: app, commandID: "menuItems")
                        .settingsHighlightTarget("hotkey-global-menuSearch", router: app.settingsRouter)
                }
                ForEach(panels) { panel in
                    let active = app.isCommandAvailable(panel.id)
                    PanelShortcutRow(app: app, panel: panel)
                        .disabled(!active)
                        .opacity(active ? 1 : 0.5)
                }
            }
        }
        if showApps || settings || tiling {
            Section {
                if showApps {
                    SettingsNavigationRow(
                        L10n.text("应用启动与切换快捷键"),
                        value: L10n.format("已设 %d 项", app.preferences.applicationHotKeys.count)
                    ) { app.settingsRouter.navigate(to: .tab(.apps)) }
                    .accessibilityIdentifier("application-hotkeys-entry")
                }
                if settings {
                    SettingsNavigationRow(
                        SettingsTab.systemSettings.title,
                        value: app.preferences.systemSettingsEnabled
                            ? String(format: NSLocalizedString("已设 %d 项", comment: ""), app.preferences.systemSettingHotKeys.count)
                            : nil
                    ) { app.settingsRouter.navigate(to: .tab(.systemSettings)) }
                }
                if tiling {
                    SettingsNavigationRow(
                        tilingTitle,
                        value: app.preferences.windowManagementEnabled
                            ? String(format: NSLocalizedString("已设 %d 项", comment: ""), app.preferences.windowCommandHotKeys.count)
                            : nil
                    ) { app.settingsRouter.extensionPath.append(.windowTilingCommands) }
                }
            }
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
            SettingsShortcutRow(
                title: NSLocalizedString(action.title, comment: ""),
                label: app.preferences.shortcut(action).label,
                allowsPlainKey: true,
                onClear: { coordinator.clearLocal(action) },
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                apply: { code, modifiers, label in
                    coordinator.applyLocal(action, code: code, modifiers: modifiers, label: label)
                },
                reset: {
                    coordinator.resetLocal(action)
                }
            )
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
            SettingsShortcutRow(
                title: title ?? slot.localizedTitle,
                label: slot.shortcut(in: app.preferences).label,
                status: coordinator.status(for: slot),
                allowsDoubleTapModifier: true,
                onClear: { coordinator.clearGlobal(slot) },
                showsClearMenuItem: slot == .voiceInput,
                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                apply: { code, modifiers, label in
                    coordinator.applyGlobal(slot, code: code, modifiers: modifiers, label: label)
                },
                reset: {
                    coordinator.resetGlobal(slot)
                }
            )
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

/// Command shortcuts with factory bindings can be restored after clearing.
@MainActor
struct CommandShortcut {
    let label: String
    let status: String
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult
    let clear: () -> Void
    let menuItem: SettingsMoreMenuItem

    init(app: AppModel, panel: PanelCommand) {
        let coordinator = app.shortcutCoordinator
        label = panel.hotKey(in: app.preferences)?.label ?? ""
        status = coordinator.status(for: panel)
        apply = { coordinator.applyPanelHotKey(panel, code: $0, modifiers: $1, label: $2) }
        let clearShortcut = { coordinator.clearPanelHotKey(panel) }
        clear = clearShortcut
        menuItem = .action(L10n.text("清除快捷键", table: .windowManagement), icon: "delete-3",
                           disabled: label.isEmpty, clearShortcut)
    }

    func recorder(_ app: AppModel) -> some View {
        HotKeyRecorder(
            label: label, allowsPlainKey: false, allowsDoubleTapModifier: true,
            onClear: clear, onRecordingChange: { app.onHotKeyRecordingChange?($0) }, apply: apply
        )
        .help(error ?? L10n.text("快捷键"))
    }

    var error: String? { status.isEmpty || status == L10n.text("已注册") ? nil : status }

    static func launcher(_ app: AppModel, commandID: String) -> CommandShortcut {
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
            menuItem = .action(L10n.text("恢复默认快捷键"), icon: "arrow.counterclockwise") {
                switch coordinator.resetGlobal(slot) {
                case .accepted: app.settingsToast.showSuccess(L10n.text("已恢复默认"))
                case .rejected(let message): app.settingsToast.showError(message)
                }
            }
            return
        }

        precondition(commandID == "menuItems")
        label = app.preferences.menuSearchHotKey?.label ?? ""
        status = app.menuSearchHotKeyStatus
        apply = { coordinator.applyMenuSearchHotKey(code: $0, modifiers: $1, label: $2) }
        let clearShortcut = coordinator.clearMenuSearchHotKey
        clear = clearShortcut
        menuItem = .action(L10n.text("清除快捷键", table: .windowManagement), icon: "delete-3",
                           disabled: label.isEmpty, clearShortcut)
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
    @State private var resetRequest = 0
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

    private func menuItems(for shortcut: CommandShortcut) -> [SettingsMoreMenuItem] {
        [
            .action(L10n.text("恢复默认指令"), icon: "arrow.counterclockwise") { resetRequest += 1 },
            shortcut.menuItem
        ]
    }

    private var keywordField: some View {
        SettingsAliasField(
            placeholder: L10n.text("别名"),
            accessibilityLabel: displayTitle + " " + L10n.text("别名"),
            identifier: commandID == "clipboard" ? "clipboard-launcher-command-keyword" : "command-keyword-" + commandID,
            initialValue: app.commandKeyword(commandID),
            width: keywordWidth,
            resetRequest: resetRequest,
            focus: focus ?? $localFocus,
            focusValue: commandID,
            onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: commandID) },
            onReset: { app.commandCoordinator.resetLauncherKeyword(for: commandID) }
        )
        .id(commandID)
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        let shortcut = CommandShortcut.launcher(app, commandID: commandID)
        let checkboxID = builtIn ? "command-enabled-" : "search-command-enabled-"
        SettingsCommandRow(title: displayTitle, actions: shortcutsPage ? menuItems(for: shortcut) : [],
                           editing: (focus ?? $localFocus).wrappedValue == commandID) {
            Group {
                if builtIn {
                    CommandIcon(keyword: commandID)
                } else {
                    LauncherFunctionIcon(kind: .searchCommand(commandID))
                }
            }
            .settingsListIcon()
            Text(displayTitle)
                .lineLimit(1)
                .help(displayTitle)
        } controls: {
            keywordField
            shortcut.recorder(app)
        } checkbox: {
            Toggle(displayTitle, isOn: enabled)
                .toggleStyle(SettingsCheckboxStyle())
                .accessibilityIdentifier(commandID == "clipboard" ? "clipboard-launcher-command-enabled" : checkboxID + commandID)
        }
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
}
