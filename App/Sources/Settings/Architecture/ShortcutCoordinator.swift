import Carbon.HIToolbox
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
    case quickActions
    case menuSearch
    case windowCommand(WindowTilingCommandID)
    case windowRoom(UUID)
    case local(LocalShortcutAction)
}

/// Unified shortcut validation, conflict detection, registration, and preset application engine.
@MainActor
struct ShortcutCoordinator {
    let app: AppModel

    /// Returns the localized title of a conflicting shortcut, if any.
    /// Single source of truth used by global hotkeys, window management hotkeys, and local shortcuts.
    static func conflictingTitle(
        in preferences: SettingsPreferences,
        for target: ShortcutBindingID,
        code: UInt32,
        modifiers: UInt32
    ) -> String? {
        let candidate = LauncherActionShortcut(code: code, modifiers: modifiers, label: "")

        // 1. Check all 4 global slots + optional AI Quick Actions global hotkey
        for slot in GlobalHotKeySlot.allCases {
            if case .global(let current) = target, current == slot { continue }
            if slot.shortcut(in: preferences).hasSameKeys(as: candidate) {
                return slot.localizedTitle
            }
        }
        if target != .quickActions,
           let quickActionsHotKey = preferences.quickActionsHotKey,
           quickActionsHotKey.hasSameKeys(as: candidate) {
            return NSLocalizedString("AI 快捷动作", comment: "")
        }
        if target != .menuSearch,
           let menuSearchHotKey = preferences.menuSearchHotKey,
           menuSearchHotKey.hasSameKeys(as: candidate) {
            return NSLocalizedString("搜索应用菜单", comment: "")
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

        // 3. Check local shortcuts
        switch target {
        case .local(let action):
            guard action.isConfigurable else { return nil }
            if let match = LocalShortcutAction.allCases.first(where: {
                $0 != action && action.overlaps($0) && preferences.shortcut($0).hasSameKeys(as: candidate)
            }) {
                return NSLocalizedString(match.title, comment: "")
            }
        case .global, .quickActions, .menuSearch, .windowCommand, .windowRoom:
            if let match = LocalShortcutAction.allCases.first(where: {
                preferences.shortcut($0).hasSameKeys(as: candidate)
            }) {
                return NSLocalizedString(match.title, comment: "")
            }
        }

        return nil
    }

    private var activePreferences: SettingsPreferences {
        var result = app.preferences
        result.windowManagementEnabled = app.systemPlugins.active(.windows)
        if !app.systemPlugins.active(.quickActions) { result.quickActionsHotKey = nil }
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
        let registered: Bool
        switch slot {
        case .launcher: registered = app.onHotKeyChange?(code, modifiers) == true
        case .windowSearch: registered = app.onWindowSearchHotKeyChange?(code, modifiers) == true
        case .clipboard: registered = app.onClipboardHotKeyChange?(code, modifiers) == true
        case .agent: registered = app.onAgentHotKeyChange?(code, modifiers) == true
        }
        guard registered else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        slot.write(.init(code: code, modifiers: modifiers, label: label), into: &app.preferences)
        return .accepted
    }

    @discardableResult
    func resetGlobal(_ slot: GlobalHotKeySlot) -> HotKeyApplyResult {
        let d = slot.defaultShortcut
        return applyGlobal(slot, code: d.code, modifiers: d.modifiers, label: d.label)
    }

    @discardableResult
    func applyQuickActionsHotKey(code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .quickActions, code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onQuickActionsHotKeyChange?(code, modifiers) == true else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.quickActionsHotKey = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
        return .accepted
    }

    func clearQuickActionsHotKey() {
        app.preferences.quickActionsHotKey = nil
        app.onQuickActionsHotKeyClear?()
        app.quickActionsHotKeyStatus = ""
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
        guard app.onWindowRoomHotKeyProbe?(code, modifiers) != false else {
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
        updated.quickActionsHotKey = app.preferences.quickActionsHotKey
        app.preferences = updated
        return .accepted
    }

    @discardableResult
    func resetLocal(_ action: LocalShortcutAction) -> HotKeyApplyResult {
        let target = action.defaultShortcut
        return applyLocal(action, code: target.code, modifiers: target.modifiers, label: target.label)
    }

    /// Applies a window shortcut preset while skipping assignments that collide with primary global hotkeys.
    func applyWindowPresetPlan(_ plan: WindowShortcutPresetPlan) -> Int {
        var updated = app.preferences.windowCommandHotKeys
        for displaced in plan.displaced {
            updated.removeValue(forKey: displaced.rawValue)
        }
        var skippedCount = 0
        for (command, spec) in plan.assignments {
            let collidesWithGlobal = GlobalHotKeySlot.allCases.contains { slot in
                let bound = slot.shortcut(in: app.preferences)
                return bound.code == spec.code && bound.modifiers == spec.modifiers
            }
                || (activePreferences.quickActionsHotKey.map { $0.code == spec.code && $0.modifiers == spec.modifiers } ?? false)
                || (app.preferences.menuSearchHotKey.map { $0.code == spec.code && $0.modifiers == spec.modifiers } ?? false)
                || app.preferences.windowRooms.contains { room in
                    guard let bound = room.hotKey else { return false }
                    return bound.code == spec.code && bound.modifiers == spec.modifiers
                }
            if collidesWithGlobal {
                skippedCount += 1
                continue
            }
            updated[command.rawValue] = LauncherActionShortcut(
                code: spec.code,
                modifiers: spec.modifiers,
                label: spec.label
            )
        }
        app.preferences.windowCommandHotKeys = updated
        return skippedCount
    }

    func clearAllWindowHotKeys() {
        app.preferences.windowCommandHotKeys = [:]
        app.windowCommandHotKeyErrors = [:]
    }
}
