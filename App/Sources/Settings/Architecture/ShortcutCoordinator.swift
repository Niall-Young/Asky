import Carbon.HIToolbox
import DirectActions
import Foundation
import ToolService

/// Strongly typed global hotkey slots, replacing 4 parallel sets of code/modifiers/label/status properties.
enum GlobalHotKeySlot: String, CaseIterable, Identifiable, Hashable, Sendable {
    case launcher
    case windowSearch
    case clipboard
    case agent

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .launcher: "唤起启动器"
        case .windowSearch: "搜索窗口"
        case .clipboard: "打开剪贴板历史"
        case .agent: "打开 AI 对话"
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
    case applications, files, quickLinks, shortcuts
    case calculator, conversion, currency, calculatorHistory
    // Only plugins with a dedicated launcher panel need a synthetic panel shortcut.
    enum PluginPanel: CaseIterable, Sendable {
        case snippets, windows, systemActions

        var plugin: SystemPlugin {
            switch self {
            case .snippets: .snippets
            case .windows: .windows
            case .systemActions: .systemActions
            }
        }
    }
    case plugin(PluginPanel)
    case systemSettings
    case snippetCreate, snippetManage

    static let searches: [Self] = [.applications, .files, .quickLinks, .shortcuts]
    static let calculations: [Self] = [.calculator, .conversion, .currency, .calculatorHistory]
    static let snippetCommands: [Self] = [.plugin(.snippets), .snippetCreate, .snippetManage]
    static let tools = calculations + [.systemSettings] + PluginPanel.allCases.map(Self.plugin) + [.snippetCreate, .snippetManage]
    static let standalone = (AppModel.standaloneCommands + LauncherFilter.commands.filter {
        SystemPlugin.owner(of: $0.0) != nil
    }).map { Self.command(id: $0.0, titleKey: $0.1) }
    static let websites = KeywordCommand.builtIn.map { Self.command(id: $0.keyword, titleKey: $0.name) }
    static let keywordCommands = searches + standalone + websites
    static let launcherCommands = keywordCommands + tools

    // User links and individual plugin actions only participate once bound.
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
            if id == "bookmark" { return app.chromeBookmarkAccessState == .authorized }
            return true
        case .systemAction(let action):
            return app.systemPlugins.active(.systemActions)
                && app.systemPlugins.systemActions.contains(where: { $0.id == action })
                && app.preferences.isSystemActionEnabled(action)
        case .shortcutAlias(let uuid, let name):
            return app.settings.enabledSources.contains(.shortcuts)
                && !app.preferences.hiddenShortcutNames.contains(name)
                && app.preferences.aliases.contains { $0.id == uuid && $0.kind == "shortcut" && $0.target == name }
        case .quicklink(let uuid):
            return app.preferences.quicklinks.contains { $0.id == uuid && $0.enabled }
        default:
            return app.isCommandAvailable(id)
        }
    }

    var systemPlugin: SystemPlugin? {
        switch self {
        case .systemAction: .systemActions
        case .plugin(let panel): panel.plugin
        case .command(let id, _): SystemPlugin.owner(of: id)
        case .snippetCreate, .snippetManage: .snippets
        default: nil
        }
    }

    var filter: LauncherFilter {
        switch self {
        case .command, .terminal, .systemAction, .quicklink, .shortcutAlias: .all
        case .applications: .applications
        case .files: .files
        case .quickLinks: .quickLinks
        case .shortcuts: .shortcuts
        case .calculator: .calculator
        case .conversion: .conversion
        case .currency: .currency
        case .calculatorHistory: .calculatorHistory
        case .plugin(.snippets), .snippetCreate, .snippetManage: .snippets
        case .plugin(.windows): .windowManagement
        case .plugin(.systemActions): .systemActions
        case .systemSettings: .systemSettings
        }
    }

    var id: String {
        switch self {
        case .command(let id, _): id
        case .terminal: "terminal"
        case .systemAction(let action): action.rawValue
        case .quicklink(let uuid), .shortcutAlias(let uuid, _): uuid.uuidString
        case .snippetCreate: SnippetCommand.create.rawValue
        case .snippetManage: SnippetCommand.manage.rawValue
        default: filter.rawValue
        }
    }

    var highlightID: String {
        if case .plugin(let plugin) = self { return "hotkey-plugin-\(plugin.plugin.rawValue)" }
        return "hotkey-\(id)"
    }

    var localizedTitle: String {
        switch self {
        case .command(_, let titleKey): L10n.text(titleKey)
        case .terminal: L10n.text("终端指令")
        case .systemAction(let action): L10n.text(SystemActionCatalog.action(for: action).titleKey, table: .systemActions)
        case .quicklink: L10n.text("快速链接")
        case .shortcutAlias: L10n.text("快捷指令")
        case .plugin(.snippets): L10n.text("打开文本片段")
        case .snippetCreate: L10n.text(SnippetCommand.create.entry.1)
        case .snippetManage: L10n.text(SnippetCommand.manage.entry.1)
        case .plugin(.windows): L10n.text("打开窗口分屏与场景")
        case .plugin(.systemActions): L10n.text("打开系统动作")
        case .systemSettings: L10n.text("打开系统设置面板", table: .systemSettings)
        case .applications: L10n.text("搜索应用")
        case .files: L10n.text("搜索文件")
        case .quickLinks: L10n.text("搜索指令")
        case .shortcuts: L10n.text("搜索快捷指令")
        case .calculator: L10n.text("打开计算")
        case .conversion: L10n.text("打开单位换算")
        case .currency: L10n.text("打开汇率")
        case .calculatorHistory: L10n.text("打开计算与换算历史")
        }
    }

    func hotKey(in preferences: SettingsPreferences) -> LauncherActionShortcut? {
        switch self {
        case .plugin(.snippets): preferences.snippetsHotKey
        case .snippetManage: preferences.snippetManageHotKey
        case .snippetCreate: preferences.snippetCreateHotKey
        case .plugin(.windows): preferences.windowManagementHotKey
        case .plugin(.systemActions): preferences.systemActionsHotKey
        case .systemSettings: preferences.systemSettingsHotKey
        case .terminal: preferences.terminalHotKey
        case .systemAction: preferences.systemActionHotKeys?[id]
        case .quicklink: preferences.quicklinkHotKeys?[id]
        case .shortcutAlias(let uuid, _): preferences.aliases.first { $0.id == uuid }?.hotKey
        case .applications, .files, .quickLinks, .shortcuts, .command: preferences.searchCommandHotKeys?[id]
        default: preferences.calculationHotKeys[id]
        }
    }

    func writeHotKey(_ shortcut: LauncherActionShortcut?, into preferences: inout SettingsPreferences) {
        switch self {
        case .plugin(.snippets): preferences.snippetsHotKey = shortcut
        case .snippetManage: preferences.snippetManageHotKey = shortcut
        case .snippetCreate: preferences.snippetCreateHotKey = shortcut
        case .plugin(.windows): preferences.windowManagementHotKey = shortcut
        case .plugin(.systemActions): preferences.systemActionsHotKey = shortcut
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
        case .applications, .files, .quickLinks, .shortcuts, .command: update(&preferences.searchCommandHotKeys)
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
            for room in preferences.windowRooms {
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
        for (id, shortcut) in preferences.pluginHotKeys {
            if target != .pluginCommand(id), shortcut.hasSameKeys(as: candidate) { return L10n.text("插件") }
        }
        for (id, shortcut) in preferences.snippetHotKeys {
            if target != .snippet(id), shortcut.hasSameKeys(as: candidate) { return L10n.text("文本片段") }
        }
        for (path, shortcut) in preferences.applicationHotKeys {
            if case .applicationHotKey(let currentPath) = target,
               currentPath == path || SettingsPreferences.normalizedApplicationPath(currentPath) == SettingsPreferences.normalizedApplicationPath(path) {
                continue
            }
            if shortcut.hasSameKeys(as: candidate) {
                return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            }
        }
        for (id, shortcut) in preferences.settingsPageHotKeys {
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

    private var activePreferences: SettingsPreferences {
        var result = app.preferences
        result.windowManagementEnabled = app.systemPlugins.active(.windows)
        if !app.preferences.systemSettingsEnabled {
            result.systemSettingsHotKey = nil
        }
        for panel in PanelCommand.bindings(in: app.preferences) {
            guard let plugin = panel.systemPlugin, !app.systemPlugins.active(plugin) else { continue }
            panel.writeHotKey(nil, into: &result)
        }
        return result
    }

    func conflictMessage(for target: ShortcutBindingID, code: UInt32, modifiers: UInt32) -> String? {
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
        }
    }

    @discardableResult
    func applyGlobal(_ slot: GlobalHotKeySlot, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .global(slot), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard registerGlobal(slot, code: code, modifiers: modifiers) else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        slot.write(.init(code: code, modifiers: modifiers, label: label), into: &app.preferences)
        return .accepted
    }

    private func registerGlobal(_ slot: GlobalHotKeySlot, code: UInt32, modifiers: UInt32) -> Bool {
        switch slot {
        case .launcher: app.onHotKeyChange?(code, modifiers) == true
        case .windowSearch: app.onWindowSearchHotKeyChange?(code, modifiers) == true
        case .clipboard: app.onClipboardHotKeyChange?(code, modifiers) == true
        case .agent: app.onAgentHotKeyChange?(code, modifiers) == true
        }
    }

    func clearGlobal(_ slot: GlobalHotKeySlot) {
        guard slot != .launcher else { return }
        let empty = LauncherActionShortcut.unassignedGlobal
        _ = registerGlobal(slot, code: empty.code, modifiers: empty.modifiers)
        slot.write(empty, into: &app.preferences)
    }

    @discardableResult
    func resetGlobal(_ slot: GlobalHotKeySlot) -> HotKeyApplyResult {
        let d = slot.defaultShortcut
        return applyGlobal(slot, code: d.code, modifiers: d.modifiers, label: d.label)
    }

    @discardableResult
    func applyMenuSearchHotKey(code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .menuSearch, code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onMenuSearchHotKeyChange?(code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.menuSearchHotKey = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
        return .accepted
    }

    func clearMenuSearchHotKey() {
        app.preferences.menuSearchHotKey = nil
        app.onMenuSearchHotKeyClear?()
        app.menuSearchHotKeyStatus = ""
    }

    func status(for panel: PanelCommand) -> String {
        app.panelHotKeyStatuses[panel] ?? ""
    }

    @discardableResult
    func applyPanelHotKey(_ panel: PanelCommand, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .panel(panel), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onPanelHotKeyChange?(panel, code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        panel.writeHotKey(LauncherActionShortcut(code: code, modifiers: modifiers, label: label), into: &app.preferences)
        return .accepted
    }

    func clearPanelHotKey(_ panel: PanelCommand) {
        panel.writeHotKey(nil, into: &app.preferences)
        app.onPanelHotKeyClear?(panel)
        app.panelHotKeyStatuses.removeValue(forKey: panel)
    }

    @discardableResult
    func applyWindowCommand(_ command: WindowTilingCommandID, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .windowCommand(command), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onWindowCommandHotKeyChange?(command, code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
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
        if let conflict = conflictMessage(for: .windowRoom(roomID), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onWindowRoomHotKeyChange?(roomID, code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        if let index = app.preferences.windowRooms.firstIndex(where: { $0.id == roomID }) {
            app.preferences.windowRooms[index].hotKey = WindowShortcutSpec(code: code, modifiers: modifiers, label: label)
        }
        return .accepted
    }

    func validateWindowRoomDraftHotKey(_ roomID: UUID, code: UInt32, modifiers: UInt32) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .windowRoom(roomID), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onHotKeyProbe?(code, modifiers) != false else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        return .accepted
    }

    func clearWindowRoomHotKey(_ roomID: UUID) {
        if let index = app.preferences.windowRooms.firstIndex(where: { $0.id == roomID }) {
            app.preferences.windowRooms[index].hotKey = nil
        }
        app.windowRoomHotKeyErrors.removeValue(forKey: roomID)
    }

    @discardableResult
    func applySystemSettingHotKey(_ id: SystemSettingID, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .systemSetting(id), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onHotKeyProbe?(code, modifiers) != false else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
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
        updated.windowManagementEnabled = app.preferences.windowManagementEnabled
        updated.systemSettingsHotKey = app.preferences.systemSettingsHotKey
        for panel in PanelCommand.bindings(in: app.preferences) where panel.systemPlugin != nil {
            panel.writeHotKey(panel.hotKey(in: app.preferences), into: &updated)
        }
        app.preferences = updated
        app.onLocalShortcutChange?()
        return .accepted
    }

    @discardableResult
    func resetLocal(_ action: LocalShortcutAction) -> HotKeyApplyResult {
        let target = action.defaultShortcut
        return applyLocal(action, code: target.code, modifiers: target.modifiers, label: target.label)
    }

    static func windowPresetPlan(_ preset: WindowShortcutPreset, in preferences: SettingsPreferences) -> WindowShortcutPresetPlan {
        // The plan handles swaps and confirmed displacements within the window commands.
        var otherBindings = preferences
        otherBindings.windowCommandHotKeys = [:]
        return WindowShortcutPresetPlan(preset: preset, current: preferences.windowShortcutSpecs) { command, spec in
            conflictingTitle(in: otherBindings, for: .windowCommand(command), code: spec.code, modifiers: spec.modifiers) != nil
        }
    }

    /// A confirmation dialog can yield to other settings changes. Never commit a stale or unchecked plan.
    func applyWindowPreset(_ preset: WindowShortcutPreset, confirming plan: WindowShortcutPresetPlan) -> Bool {
        guard plan == Self.windowPresetPlan(preset, in: app.preferences) else { return false }
        guard !plan.assignments.isEmpty else { return true }
        var updated = app.preferences.windowCommandHotKeys
        for displaced in plan.displaced {
            updated.removeValue(forKey: displaced.rawValue)
        }
        for (command, spec) in plan.assignments {
            updated[command.rawValue] = .init(code: spec.code, modifiers: spec.modifiers, label: spec.label)
        }
        app.preferences.windowCommandHotKeys = updated
        return true
    }

    func clearAllWindowHotKeys() {
        app.preferences.windowCommandHotKeys = [:]
        app.windowCommandHotKeyErrors = [:]
    }
}
