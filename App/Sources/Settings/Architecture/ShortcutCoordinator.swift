import Carbon.HIToolbox
import DirectActions
import Foundation
import ToolService

/// Strongly typed global hotkey slots, shared by registration, conflict checks and settings.
enum GlobalHotKeySlot: String, CaseIterable, Identifiable, Hashable, Sendable {
    case launcher
    case windowSearch
    case clipboard
    case agent
    case voiceInput

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .launcher: "唤起启动器"
        case .windowSearch: "搜索窗口"
        case .clipboard: "打开剪贴板历史"
        case .agent: "打开 AI 对话"
        case .voiceInput: "语音输入"
        }
    }

    var localizedTitle: String {
        NSLocalizedString(titleKey, comment: "")
    }

    var defaultShortcut: LauncherActionShortcut {
        switch self {
        case .launcher:
            return .init(code: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥ Space")
        case .windowSearch:
            let d = SettingsPreferences.defaultWindowSearchHotKey
            return .init(code: d.code, modifiers: d.modifiers, label: d.label)
        case .clipboard:
            let d = SettingsPreferences.defaultClipboardHotKey
            return .init(code: d.code, modifiers: d.modifiers, label: d.label)
        case .voiceInput: return SettingsPreferences.defaultVoiceInputHotKey
        case .agent:
            let d = SettingsPreferences.defaultAgentHotKey
            return .init(code: d.code, modifiers: d.modifiers, label: d.label)
        }
    }

    func shortcut(in preferences: SettingsPreferences) -> LauncherActionShortcut {
        switch self {
        case .launcher: preferences.launcherHotKey
        case .windowSearch: preferences.windowSearchHotKey
        case .clipboard: preferences.clipboardHotKey
        case .agent: preferences.agentHotKey
        case .voiceInput: preferences.voiceInputHotKey
        }
    }

    func write(_ shortcut: LauncherActionShortcut, into preferences: inout SettingsPreferences) {
        switch self {
        case .launcher:
            preferences.hotKeyCode = shortcut.code
            preferences.hotKeyModifiers = shortcut.modifiers
            preferences.hotKeyLabel = shortcut.label
        case .windowSearch:
            preferences.windowSearchHotKeyCode = shortcut.code
            preferences.windowSearchHotKeyModifiers = shortcut.modifiers
            preferences.windowSearchHotKeyLabel = shortcut.label
        case .clipboard:
            preferences.clipboardHotKeyCode = shortcut.code
            preferences.clipboardHotKeyModifiers = shortcut.modifiers
            preferences.clipboardHotKeyLabel = shortcut.label
        case .voiceInput: preferences.voiceInputHotKey = shortcut
        case .agent:
            preferences.agentHotKeyCode = shortcut.code
            preferences.agentHotKeyModifiers = shortcut.modifiers
            preferences.agentHotKeyLabel = shortcut.label
        }
    }
}

/// Identifies any configurable shortcut across Global, Window Management, and Local scopes.
enum ShortcutBindingID: Hashable, Sendable {
    case global(GlobalHotKeySlot)
    case menuSearch
    case panel(PanelCommand)
    case windowCommand(WindowTilingCommandID)
    case windowRoom(UUID)
    case quickAction(String)
    case pluginCommand(String)
    case snippet(String)
    case applicationHotKey(String)
    case settingsPage(String)
    case systemSetting(SystemSettingID)
    case local(LocalShortcutAction)
}

/// Built-in tools and optional plugins share registration, recording and conflict checks.
enum PanelCommand: Hashable, Identifiable, Sendable {
    case command(id: String, titleKey: String)
    case terminal
    case systemAction(SystemActionID)
    case quicklink(UUID)
    case shortcutAlias(UUID, String)
    case applications, files, quickLinks, shortcuts, contacts
    case calculator, conversion, currency, calculatorHistory
    case snippets, notepad, windowManagement, systemActions, plugins
    case systemSettings
    case contactsCreate, contactsManage
    case snippetCreate, snippetManage

    static let contactsCommands: [Self] = [.contacts, .contactsCreate, .contactsManage]
    static let searches: [Self] = [.applications, .files, .quickLinks, .shortcuts] + contactsCommands
    static let calculations: [Self] = [.calculator, .conversion, .currency, .calculatorHistory]
    static let snippetCommands: [Self] = [.snippets, .snippetCreate, .snippetManage]
    static let notepadCommands: [Self] = [
        .notepad,
        .command(id: NotepadCommand.create.rawValue, titleKey: NotepadCommand.create.entry.1),
        .command(id: NotepadCommand.search.rawValue, titleKey: NotepadCommand.search.entry.1),
    ]
    static let featurePanels: [Self] = [.snippets, .notepad, .windowManagement, .systemActions, .plugins]
    static let tools = calculations + [.systemSettings] + featurePanels + [.snippetCreate, .snippetManage]
    static let standalone = (AppModel.standaloneCommands + [NotepadCommand.search.entry, AppModel.quicklinkCreate] + LauncherFilter.commands.filter {
        BuiltInSearchFeature.owner(of: $0.0) != nil
    }).map { Self.command(id: $0.0, titleKey: $0.1) }
    static let websites = KeywordCommand.builtIn.map { Self.command(id: $0.keyword, titleKey: $0.name) }
    static let calendarCommands = CalendarCommand.allCases.map { Self.command(id: $0.rawValue, titleKey: $0.entry.1) }
    static let keywordCommands = searches + standalone + calendarCommands + websites
    static let launcherCommands = keywordCommands + tools

    // User links and individual system actions only participate once bound.
    static func bindings(in preferences: SettingsPreferences) -> [Self] {
        var result = launcherCommands + [.terminal]
        if let actions = preferences.systemActionHotKeys {
            result += actions.keys.sorted().compactMap { SystemActionID(rawValue: $0).map(Self.systemAction) }
        }
        result += preferences.aliases.compactMap { $0.kind == "shortcut" && $0.hotKey != nil ? .shortcutAlias($0.id, $0.target) : nil }
        if let links = preferences.quicklinkHotKeys {
            result += preferences.quicklinks.compactMap { links[$0.id.uuidString] == nil ? nil : .quicklink($0.id) }
        }
        return result
    }

    @MainActor
    func isAvailable(in app: AppModel) -> Bool {
        switch self {
        case .command(let id, _):
            guard app.isSearchCommandEnabled(id), !app.preferences.disabledBuiltInCommands.contains(id) else { return false }
            if id == "browserHistory" { return app.hasBrowserHistory }
            if id == "bookmark" { return app.hasBrowserBookmarks }
            return true
        case .systemAction(let action):
            return app.preferences.systemActionsEnabled
                && app.preferences.isSystemActionEnabled(action)
        case .shortcutAlias(let uuid, let name):
            return app.settings.enabledSources.contains(.shortcuts)
                && !app.preferences.hiddenShortcutNames.contains(name)
                && app.preferences.aliases.contains { $0.id == uuid && $0.kind == "shortcut" && $0.target == name }
        case .quicklink(let uuid):
            return app.preferences.activeQuicklinks.contains { $0.id == uuid }
        default:
            return app.isSearchCommandEnabled(id)
        }
    }

    var filter: LauncherFilter {
        switch self {
        case .command, .terminal, .systemAction, .quicklink, .shortcutAlias, .notepad: .all
        case .applications: .applications
        case .files: .files
        case .quickLinks: .quickLinks
        case .contacts, .contactsCreate, .contactsManage: .contacts
        case .shortcuts: .shortcuts
        case .calculator: .calculator
        case .conversion: .conversion
        case .currency: .currency
        case .calculatorHistory: .calculatorHistory
        case .snippets, .snippetCreate, .snippetManage: .snippets
        case .windowManagement: .windowManagement
        case .systemActions: .systemActions
        case .plugins: .plugins
        case .systemSettings: .systemSettings
        }
    }

    var id: String {
        switch self {
        case .command(let id, _): id
        case .terminal: "terminal"
        case .notepad: "notepad"
        case .systemAction(let action): action.rawValue
        case .quicklink(let uuid), .shortcutAlias(let uuid, _): uuid.uuidString
        case .contactsCreate: ContactsCommand.create.rawValue
        case .contactsManage: ContactsCommand.manage.rawValue
        case .snippetCreate: SnippetCommand.create.rawValue
        case .snippetManage: SnippetCommand.manage.rawValue
        default: filter.rawValue
        }
    }

    var highlightID: String {
        return "hotkey-\(id)"
    }

    var localizedTitle: String {
        switch self {
        case .command(_, let titleKey): L10n.text(titleKey)
        case .terminal: L10n.text("终端指令")
        case .systemAction(let action): L10n.text(SystemActionCatalog.action(for: action).titleKey, table: .systemActions)
        case .quicklink: L10n.text("快速链接")
        case .shortcutAlias: L10n.text("快捷指令")
        case .snippets: L10n.text("打开文本片段")
        case .notepad: L10n.text("打开记事本")
        case .snippetCreate: L10n.text(SnippetCommand.create.entry.1)
        case .snippetManage: L10n.text(SnippetCommand.manage.entry.1)
        case .windowManagement: L10n.text("打开窗口分屏与场景")
        case .systemActions: L10n.text("打开系统动作")
        case .plugins: L10n.text("搜索插件")
        case .systemSettings: L10n.text("打开系统设置面板", table: .systemSettings)
        case .applications: L10n.text("搜索应用")
        case .files: L10n.text("搜索文件")
        case .quickLinks: L10n.text("搜索快速链接")
        case .contacts: L10n.text(ContactsCommand.search.entry.1)
        case .contactsCreate: L10n.text(ContactsCommand.create.entry.1)
        case .contactsManage: L10n.text(ContactsCommand.manage.entry.1)
        case .shortcuts: L10n.text("搜索快捷指令")
        case .calculator: L10n.text("打开计算")
        case .conversion: L10n.text("打开单位换算")
        case .currency: L10n.text("打开汇率")
        case .calculatorHistory: L10n.text("打开计算与换算历史")
        }
    }

    func hotKey(in preferences: SettingsPreferences) -> LauncherActionShortcut? {
        switch self {
        case .snippets: preferences.snippetsHotKey
        case .notepad: preferences.notepadHotKey
        case .snippetManage: preferences.snippetManageHotKey
        case .snippetCreate: preferences.snippetCreateHotKey
        case .windowManagement: preferences.windowManagementHotKey
        case .systemActions: preferences.systemActionsHotKey
        case .plugins: preferences.pluginsHotKey
        case .systemSettings: preferences.systemSettingsHotKey
        case .terminal: preferences.terminalHotKey
        case .systemAction: preferences.systemActionHotKeys?[id]
        case .quicklink: preferences.quicklinkHotKeys?[id]
        case .shortcutAlias(let uuid, _): preferences.aliases.first { $0.id == uuid }?.hotKey
        case .applications, .files, .quickLinks, .shortcuts, .contacts, .contactsCreate, .contactsManage, .command: preferences.searchCommandHotKeys?[id]
        default: preferences.calculationHotKeys[id]
        }
    }

    func writeHotKey(_ shortcut: LauncherActionShortcut?, into preferences: inout SettingsPreferences) {
        switch self {
        case .snippets: preferences.snippetsHotKey = shortcut
        case .notepad: preferences.notepadHotKey = shortcut
        case .snippetManage: preferences.snippetManageHotKey = shortcut
        case .snippetCreate: preferences.snippetCreateHotKey = shortcut
        case .windowManagement: preferences.windowManagementHotKey = shortcut
        case .systemActions: preferences.systemActionsHotKey = shortcut
        case .plugins: preferences.pluginsHotKey = shortcut
        case .systemSettings: preferences.systemSettingsHotKey = shortcut
        case .terminal: preferences.terminalHotKey = shortcut
        case .systemAction: update(&preferences.systemActionHotKeys)
        case .quicklink: update(&preferences.quicklinkHotKeys)
        case .shortcutAlias(let uuid, let name):
            if let index = preferences.aliases.firstIndex(where: { $0.id == uuid && $0.kind == "shortcut" }) {
                if shortcut == nil && preferences.aliases[index].alias.isEmpty {
                    preferences.aliases.remove(at: index)
                } else {
                    preferences.aliases[index].hotKey = shortcut
                }
            } else if let shortcut {
                preferences.aliases.append(LauncherAlias(id: uuid, alias: "", kind: "shortcut", target: name, hotKey: shortcut))
            }
        case .applications, .files, .quickLinks, .shortcuts, .contacts, .contactsCreate, .contactsManage, .command: update(&preferences.searchCommandHotKeys)
        default: preferences.calculationHotKeys[id] = shortcut
        }

        func update(_ map: inout [String: LauncherActionShortcut]?) {
            var bindings = map ?? [:]
            bindings[id] = shortcut
            map = bindings.isEmpty ? nil : bindings
        }
    }
}

/// Unified shortcut validation, conflict detection, registration, and preset application engine.
@MainActor
struct ShortcutCoordinator {
    let app: AppModel

    /// Returns the localized title of a conflicting shortcut, if any.
    /// Single source of truth used by global hotkeys, window management hotkeys, and local shortcuts.
    nonisolated static func conflictingTitle(
        in preferences: SettingsPreferences,
        for target: ShortcutBindingID,
        code: UInt32,
        modifiers: UInt32
    ) -> String? {
        let candidate = LauncherActionShortcut(code: code, modifiers: modifiers, label: "")

        if let title = conflict(in: preferences, for: target, candidate: candidate) { return title }
        // Restoring a default zoom key also restores its shifted form.
        if case .local(let action) = target, let shifted = action.shiftedZoomShortcut(for: candidate) {
            return conflict(in: preferences, for: target, candidate: shifted)
        }
        return nil
    }

    private nonisolated static func conflict(
        in preferences: SettingsPreferences, for target: ShortcutBindingID, candidate: LauncherActionShortcut
    ) -> String? {
        // 1. Check global shortcuts
        for slot in GlobalHotKeySlot.allCases {
            if case .global(let current) = target, current == slot { continue }
            let binding = slot.shortcut(in: preferences)
            if binding != .unassignedGlobal && binding.hasSameKeys(as: candidate) {
                return slot.localizedTitle
            }
        }
        if target != .menuSearch,
           let menuSearchHotKey = preferences.menuSearchHotKey,
           menuSearchHotKey.hasSameKeys(as: candidate) {
            return NSLocalizedString("搜索应用菜单", comment: "")
        }
        for panel in PanelCommand.bindings(in: preferences) {
            if target == .panel(panel) { continue }
            if !preferences.notepadEnabled, NotepadCommand(rawValue: panel.id) != nil { continue }
            if let bound = panel.hotKey(in: preferences), bound.hasSameKeys(as: candidate) {
                if case .quicklink(let uuid) = panel, let link = preferences.quicklinks.first(where: { $0.id == uuid }) {
                    return link.name
                }
                if case .shortcutAlias(_, let name) = panel { return name }
                return panel.localizedTitle
            }
        }

        // 2. Check window management global hotkeys & Rooms (always check when editing a window command/room;
        //    otherwise check while window management is enabled).
        let checkWindowCommands: Bool = {
            switch target {
            case .windowCommand, .windowRoom: return true
            default: return preferences.windowManagementEnabled
            }
        }()
        if checkWindowCommands {
            for command in WindowTilingCommandID.allCases {
                if case .windowCommand(let current) = target, current == command { continue }
                if let bound = preferences.windowHotKey(for: command), bound.hasSameKeys(as: candidate) {
                    return L10n.text(WindowTilingCatalog.command(command).titleKey, table: .windowManagement)
                }
            }
            for room in preferences.enabledWindowRooms {
                if case .windowRoom(let currentID) = target, currentID == room.id { continue }
                if let spec = room.hotKey,
                   LauncherActionShortcut(code: spec.code, modifiers: spec.modifiers, label: spec.label).hasSameKeys(as: candidate) {
                    return room.name
                }
            }
        }

        for item in preferences.quickActions.actions {
            if target != .quickAction(item.id), item.shortcut?.hasSameKeys(as: candidate) == true { return item.title }
        }
        if preferences.pluginsEnabled {
            for (id, shortcut) in preferences.pluginHotKeys {
                if target != .pluginCommand(id), shortcut.hasSameKeys(as: candidate) { return L10n.text("插件") }
            }
        }
        for (id, shortcut) in preferences.snippetHotKeys {
            if target != .snippet(id), shortcut.hasSameKeys(as: candidate) { return L10n.text("文本片段") }
        }
        for (path, shortcut) in preferences.applicationHotKeys {
            guard shortcut.hasSameKeys(as: candidate) else { continue }
            if case .applicationHotKey(let currentPath) = target,
               currentPath == path || SettingsPreferences.normalizedApplicationPath(currentPath) == SettingsPreferences.normalizedApplicationPath(path) {
                continue
            }
            return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        for (id, shortcut) in preferences.settingsPageHotKeys where id != SettingsTab.scriptCommands.rawValue {
            if target == .settingsPage(id) { continue }
            if shortcut.hasSameKeys(as: candidate) {
                return SettingsTab(rawValue: id)?.title ?? SettingsPageCommands.groupTitle
            }
        }
        let checkSystemSettings: Bool = {
            if case .systemSetting = target { return true }
            return preferences.systemSettingsEnabled
        }()
        if checkSystemSettings {
            for paneID in SystemSettingID.allCases {
                if case .systemSetting(let current) = target, current == paneID { continue }
                if let bound = preferences.systemSettingHotKey(paneID), bound.hasSameKeys(as: candidate) {
                    return L10n.text(SystemSettingCatalog.pane(for: paneID).titleKey, table: .systemSettings)
                }
            }
        }

        if case .local(let action) = target {
            return preferences.localShortcutConflict(for: candidate, editing: action)
        }
        return preferences.localShortcutConflict(for: candidate)
    }

    /// A restored binding or a re-enabled plugin can predate the current local shortcuts.
    func localConflictMessage(code: UInt32, modifiers: UInt32) -> String? {
        let candidate = LauncherActionShortcut(code: code, modifiers: modifiers, label: "")
        guard let title = app.preferences.localShortcutConflict(for: candidate) else { return nil }
        return String(format: NSLocalizedString("与「%@」冲突", comment: ""), title)
    }

    /// A temporary snapshot shared by recording, preset planning and registration.
    /// Never write the filtered collections back to the user's settings.
    var activePreferences: SettingsPreferences {
        var result = app.preferences
        if !result.voiceInputEnabled { result.voiceInputHotKey = .unassignedGlobal }
        for slot in GlobalHotKeySlot.allCases {
            if let command = slot.commandID, !app.isSearchCommandEnabled(command) {
                slot.write(.unassignedGlobal, into: &result)
            }
        }
        if !app.isSearchCommandEnabled("menuItems") { result.menuSearchHotKey = nil }
        for panel in PanelCommand.bindings(in: app.preferences) where panel.hotKey(in: app.preferences) != nil {
            if !panel.isAvailable(in: app) { panel.writeHotKey(nil, into: &result) }
        }
        func valid(_ key: LauncherActionShortcut) -> Bool {
            key.code <= 127 && !key.modifierFlags.isEmpty
        }
        result.quickActions.actions = result.quickActions.enabled ? result.quickActions.actions.filter {
            $0.enabled && $0.isValid && $0.shortcut.map(valid) == true
        } : []
        result.applicationHotKeys = result.applicationHotKeys.filter {
            valid($0.value) && !app.preferences.isApplicationHidden(path: $0.key)
        }
        if !result.pluginHotKeys.isEmpty {
            let commands = result.pluginsEnabled ? Set(app.uiPlugins.flatMap(\.availableCommands).map(\.id)) : []
            result.pluginHotKeys = result.pluginHotKeys.filter { commands.contains($0.key) && valid($0.value) }
        }
        if !result.snippetHotKeys.isEmpty {
            let snippets = app.preferences.snippetsEnabled ? Set(app.snippets.filter(\.enabled).map(\.id)) : []
            result.snippetHotKeys = result.snippetHotKeys.filter { snippets.contains($0.key) && valid($0.value) }
        }
        result.systemSettingHotKeys = result.systemSettingsEnabled ? result.systemSettingHotKeys.filter {
            guard let pane = SystemSettingID(rawValue: $0.key) else { return false }
            return app.preferences.isSystemSettingEnabled(pane) && valid($0.value)
        } : [:]
        result.settingsPageHotKeys = result.settingsPageHotKeys.filter {
            guard let tab = SettingsTab(rawValue: $0.key) else { return false }
            return app.preferences.isSettingsPageCommandVisible(tab) && valid($0.value)
        }
        return result
    }

    func conflictMessage(for target: ShortcutBindingID, code: UInt32, modifiers: UInt32) -> String? {
        conflictMessage(for: target, code: code, modifiers: modifiers, in: activePreferences)
    }

    func conflictMessage(for target: ShortcutBindingID, code: UInt32, modifiers: UInt32, in activePreferences: SettingsPreferences) -> String? {
        guard let title = Self.conflictingTitle(in: activePreferences, for: target, code: code, modifiers: modifiers) else {
            return nil
        }
        return String(format: NSLocalizedString("与「%@」冲突", comment: ""), title)
    }

    func status(for slot: GlobalHotKeySlot) -> String {
        switch slot {
        case .launcher: app.hotKeyStatus
        case .windowSearch: app.windowSearchHotKeyStatus
        case .clipboard: app.clipboardHotKeyStatus
        case .agent: app.agentHotKeyStatus
        case .voiceInput: app.voiceInputHotKeyStatus
        }
    }

    @discardableResult
    func applyGlobal(_ slot: GlobalHotKeySlot, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.global(slot), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        slot.write(.init(code: code, modifiers: modifiers, label: label), into: &app.preferences)
        return .accepted
    }

    private func canRegister(_ id: ShortcutBindingID, code: UInt32, modifiers: UInt32) -> Bool {
        if let manager = app.hotKeyManager { return manager.canRegister(code: code, modifiers: modifiers) }
        #if DEBUG
        switch id {
        case .global(.launcher): return app.onHotKeyChange?(code, modifiers) ?? true
        case .global(.windowSearch): return app.onWindowSearchHotKeyChange?(code, modifiers) ?? true
        case .global(.clipboard): return app.onClipboardHotKeyChange?(code, modifiers) ?? true
        case .global(.agent): return app.onAgentHotKeyChange?(code, modifiers) ?? true
        case .panel(let panel): return app.onPanelHotKeyChange?(panel, code, modifiers) ?? true
        case .menuSearch: return app.onMenuSearchHotKeyChange?(code, modifiers) ?? true
        case .windowCommand(let command): return app.onWindowCommandHotKeyChange?(command, code, modifiers) ?? true
        default: break
        }
        #endif
        return true
    }

    func validateHotKey(_ id: ShortcutBindingID, code: UInt32, modifiers: UInt32,
                        movingFrom original: String? = nil) -> HotKeyApplyResult {
        var active = activePreferences
        if let original { active.setApplicationHotKey(nil, forPath: original) }
        if let conflict = conflictMessage(for: id, code: code, modifiers: modifiers, in: active) {
            return .rejected(conflict)
        }
        guard canRegister(id, code: code, modifiers: modifiers) else {
            return .rejected(code == DoubleTapModifier.sentinelKeyCode
                ? L10n.text("不可用") : L10n.text("组合键已被占用，请换一个"))
        }
        return .accepted
    }

    func applyPluginHotKey(_ id: String, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.pluginCommand(id), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        app.preferences.pluginHotKeys[id] = .init(code: code, modifiers: modifiers, label: label)
        return .accepted
    }

    func clearPluginHotKey(_ id: String) {
        app.preferences.pluginHotKeys[id] = nil
        app.pluginHotKeyErrors[id] = nil
    }

    func clearGlobal(_ slot: GlobalHotKeySlot) {
        slot.write(.unassignedGlobal, into: &app.preferences)
    }

    @discardableResult
    func resetGlobal(_ slot: GlobalHotKeySlot) -> HotKeyApplyResult {
        let d = slot.defaultShortcut
        if d == .unassignedGlobal { clearGlobal(slot); return .accepted }
        return applyGlobal(slot, code: d.code, modifiers: d.modifiers, label: d.label)
    }

    @discardableResult
    func applyMenuSearchHotKey(code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.menuSearch, code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        app.preferences.menuSearchHotKey = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
        return .accepted
    }

    func clearMenuSearchHotKey() {
        app.preferences.menuSearchHotKey = nil
        app.menuSearchHotKeyStatus = ""
    }

    func status(for panel: PanelCommand) -> String {
        app.panelHotKeyStatuses[panel] ?? ""
    }

    @discardableResult
    func applyPanelHotKey(_ panel: PanelCommand, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.panel(panel), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        panel.writeHotKey(LauncherActionShortcut(code: code, modifiers: modifiers, label: label), into: &app.preferences)
        return .accepted
    }

    func clearPanelHotKey(_ panel: PanelCommand) {
        panel.writeHotKey(nil, into: &app.preferences)
        app.panelHotKeyStatuses.removeValue(forKey: panel)
    }

    @discardableResult
    func applyWindowCommand(_ command: WindowTilingCommandID, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.windowCommand(command), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        app.preferences.windowCommandHotKeys[command.rawValue] = LauncherActionShortcut(
            code: code,
            modifiers: modifiers,
            label: label
        )
        return .accepted
    }

    func clearWindowCommand(_ command: WindowTilingCommandID) {
        app.preferences.windowCommandHotKeys.removeValue(forKey: command.rawValue)
        app.windowCommandHotKeyErrors.removeValue(forKey: command)
    }

    @discardableResult
    func applyWindowRoomHotKey(_ roomID: UUID, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.windowRoom(roomID), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        if let index = app.preferences.windowRooms.firstIndex(where: { $0.id == roomID }) {
            app.preferences.windowRooms[index].hotKey = WindowShortcutSpec(code: code, modifiers: modifiers, label: label)
        }
        return .accepted
    }

    func validateWindowRoomDraftHotKey(_ roomID: UUID, code: UInt32, modifiers: UInt32) -> HotKeyApplyResult {
        validateHotKey(.windowRoom(roomID), code: code, modifiers: modifiers)
    }

    func clearWindowRoomHotKey(_ roomID: UUID) {
        if let index = app.preferences.windowRooms.firstIndex(where: { $0.id == roomID }) {
            app.preferences.windowRooms[index].hotKey = nil
        }
        app.windowRoomHotKeyErrors.removeValue(forKey: roomID)
    }

    @discardableResult
    func applySystemSettingHotKey(_ id: SystemSettingID, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let result = validateHotKey(.systemSetting(id), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
        app.preferences.systemSettingHotKeys[id.rawValue] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
        return .accepted
    }

    func clearSystemSettingHotKey(_ id: SystemSettingID) {
        app.preferences.systemSettingHotKeys.removeValue(forKey: id.rawValue)
        app.systemSettingHotKeyErrors.removeValue(forKey: id)
    }

    @discardableResult
    func applyLocal(_ action: LocalShortcutAction, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        let shortcut = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
        if let conflict = conflictMessage(for: .local(action), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        var updated = activePreferences
        guard updated.setShortcut(action, shortcut) else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        var stored = app.preferences
        stored.localShortcuts = updated.localShortcuts
        stored.revealInFinderHotKey = updated.revealInFinderHotKey
        stored.copyPathHotKey = updated.copyPathHotKey
        app.preferences = stored
        #if DEBUG
        app.onLocalShortcutChange?()
        #endif
        return .accepted
    }

    func clearLocal(_ action: LocalShortcutAction) {
        guard app.preferences.setShortcut(action, .unassignedGlobal) else { return }
        #if DEBUG
        app.onLocalShortcutChange?()
        #endif
    }

    @discardableResult
    func resetLocal(_ action: LocalShortcutAction) -> HotKeyApplyResult {
        let target = action.defaultShortcut
        return applyLocal(action, code: target.code, modifiers: target.modifiers, label: target.label)
    }

    func windowPresetPlan(_ preset: WindowShortcutPreset) -> WindowShortcutPresetPlan {
        // The plan handles swaps and confirmed displacements within the window commands.
        var otherBindings = activePreferences
        let current = otherBindings.windowShortcutSpecs
        otherBindings.windowCommandHotKeys = [:]
        return WindowShortcutPresetPlan(preset: preset, current: current, conflicts: { command, spec in
            Self.conflictingTitle(in: otherBindings, for: .windowCommand(command), code: spec.code, modifiers: spec.modifiers) != nil
        }, canRegister: { command, spec in
            canRegister(.windowCommand(command), code: spec.code, modifiers: spec.modifiers)
        })
    }

    /// A confirmation dialog can yield to other settings changes. Never commit a stale or unchecked plan.
    func applyWindowPreset(_ preset: WindowShortcutPreset, confirming plan: WindowShortcutPresetPlan) -> Bool {
        guard plan == windowPresetPlan(preset) else { return false }
        guard plan.skipped.count < preset.bindings.count else { return true }
        var preferences = app.preferences
        var updated = preferences.windowCommandHotKeys
        for displaced in plan.displaced {
            updated.removeValue(forKey: displaced.rawValue)
        }
        for (command, spec) in plan.assignments {
            updated[command.rawValue] = .init(code: spec.code, modifiers: spec.modifiers, label: spec.label)
        }
        preferences.windowCommandHotKeys = updated
        preferences.windowShortcutPreset = plan.skipped.isEmpty ? preset : nil
        preferences.windowCycleMode = preferences.windowCycleMode.afterApplyingPreset
        let retryRegistration = updated == app.preferences.windowCommandHotKeys && !app.windowCommandHotKeyErrors.isEmpty
        app.preferences = preferences
        if retryRegistration { app.hotKeyManager?.syncAll() }
        return true
    }

    func clearAllWindowHotKeys() {
        app.preferences.windowCommandHotKeys = [:]
        app.windowCommandHotKeyErrors = [:]
    }
}

/// Keep the preset opt-in. The launcher, local actions and module switches never participate.
struct RecommendedShortcuts: Equatable {
    static let globalSlots: [GlobalHotKeySlot] = [.windowSearch, .clipboard, .agent, .voiceInput]

    struct Change: Equatable {
        let target: ShortcutBindingID
        let current: LauncherActionShortcut?
        let recommended: LauncherActionShortcut
    }

    let changes: [Change]
    var isApplied: Bool { changes.isEmpty }
    var needsConfirmation: Bool { changes.contains { $0.current != nil } }

    init(in preferences: SettingsPreferences) {
        var bindings = Self.globalSlots.map { slot in
            let current = slot.shortcut(in: preferences)
            return Change(target: .global(slot), current: current == .unassignedGlobal ? nil : current,
                          recommended: slot.defaultShortcut)
        }
        bindings.append(Change(target: .panel(.notepad), current: preferences.notepadHotKey, recommended: .defaultNotepad))
        changes = bindings.filter { $0.current?.hasSameKeys(as: $0.recommended) != true }
    }

    func write(into preferences: inout SettingsPreferences) {
        for change in changes {
            switch change.target {
            case .global(let slot): slot.write(change.recommended, into: &preferences)
            case .panel(let panel): panel.writeHotKey(change.recommended, into: &preferences)
            default: preconditionFailure("Unsupported shortcut preset target")
            }
        }
    }

    enum Result: Equatable {
        case confirm(RecommendedShortcuts)
        case applied
        case rejected(String)
    }
}

extension ShortcutCoordinator {
    func applyRecommendedShortcuts(confirming confirmed: RecommendedShortcuts? = nil) -> RecommendedShortcuts.Result {
        let original = app.preferences
        let plan = RecommendedShortcuts(in: original)
        if let confirmed, confirmed != plan {
            return .rejected(L10n.text("快捷键已更改，请重新套用预设", table: .windowManagement))
        }
        guard !plan.isApplied else { return .applied }

        // Validate the final assignments together so a swap within the preset is safe.
        var candidates = activePreferences
        plan.write(into: &candidates)
        for change in plan.changes {
            let key = change.recommended
            if let message = conflictMessage(for: change.target, code: key.code, modifiers: key.modifiers, in: candidates) {
                return .rejected(key.label + " " + message)
            }
            guard canRegister(change.target, code: key.code, modifiers: key.modifiers) else {
                return .rejected(L10n.format("快捷键 %@ 已被占用", key.label))
            }
        }
        if plan.needsConfirmation && confirmed == nil { return .confirm(plan) }

        // One preferences mutation persists all five and synchronously refreshes HotKeyManager.
        var proposed = original
        plan.write(into: &proposed)
        app.setRecommendedShortcutPreferences(proposed)
        if let manager = app.hotKeyManager, !manager.isPaused {
            for change in plan.changes {
                let message: String
                switch change.target {
                case .global(let slot): message = status(for: slot)
                case .panel(let panel): message = status(for: panel)
                default: continue
                }
                if !message.isEmpty && message != L10n.text("已注册") {
                    app.setRecommendedShortcutPreferences(original)
                    return .rejected(message)
                }
            }
        }
        return .applied
    }
}
