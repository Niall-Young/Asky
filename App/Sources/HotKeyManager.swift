import Carbon.HIToolbox
import Foundation
import ScreenshotCore
import ToolService

// Never log a shortcut's keys, user-defined names, paths, IDs or arguments.
extension ShortcutBindingID {
    var diagnosticName: String {
        switch self {
        case .global(let slot): slot.rawValue
        case .panel(.notepad): "notepad"
        case .panel(.command(let id, _)) where ScreenshotCommand(rawValue: id) != nil: "screenshot"
        case .panel: "panel"
        case .quickAction: "quickAction"
        case .settingsPage: "settings"
        default: "other"
        }
    }
}

/// Owns all system registrations. The delegate supplies the action for each stable binding ID.
@MainActor
final class HotKeyManager {
    private unowned let app: AppModel
    private let performRelease: ((ShortcutBindingID) -> Void)?
    private let perform: (ShortcutBindingID) -> Void
    private var registered: [ShortcutBindingID: HotKey] = [:]
    private(set) var isPaused = false

    init(app: AppModel, performRelease: ((ShortcutBindingID) -> Void)? = nil, perform: @escaping (ShortcutBindingID) -> Void) {
        self.app = app
        self.performRelease = performRelease
        self.perform = perform
    }

    var voicePressStart: TimeInterval? { registered[.global(.voiceInput)]?.pressedSince }

    func releaseVoicePress() { registered[.global(.voiceInput)]?.release() }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        WindowDiagnostics.shared.record(paused ? "hotkeys-paused" : "hotkeys-resumed")
        if paused { app.voiceInputController.forceTeardown(); unregisterAll() } else { syncAll() }
    }

    func unregisterAll() {
        for hotKey in registered.values { hotKey.unregister() }
        registered.removeAll()
    }

    /// A failed edit must leave the previous binding live. A move can reuse an owned key.
    func canRegister(code: UInt32, modifiers: UInt32) -> Bool {
        if registered.values.contains(where: { $0.keyCode == code && $0.modifiers == modifiers }) { return true }
        do {
            let probe = try HotKey(keyCode: code, modifiers: modifiers) {}
            probe.unregister()
            return true
        } catch {
            return false
        }
    }

    func syncAll() {
        guard !isPaused else { return }
        let coordinator = app.shortcutCoordinator
        let active = coordinator.activePreferences
        let bindings = Self.bindings(in: active)
        var errors: [ShortcutBindingID: String] = [:]
        for (id, key) in bindings {
            errors[id] = coordinator.localConflictMessage(code: key.code, modifiers: key.modifiers)
                ?? coordinator.conflictMessage(for: id, code: key.code, modifiers: key.modifiers, in: active)
        }
        // Release changed and conflicting keys before registering either side of a swap.
        for (id, hotKey) in registered {
            guard let key = bindings[id], errors[id] == nil,
                  hotKey.keyCode == key.code, hotKey.modifiers == key.modifiers else {
                registered.removeValue(forKey: id)?.unregister()
                continue
            }
        }
        for (id, key) in bindings where errors[id] == nil && registered[id] == nil {
            do {
                let release: (() -> Void)? = id == .global(.voiceInput) ? { [weak self] in
                    self?.performRelease?(id)
                } : nil
                registered[id] = try HotKey(keyCode: key.code, modifiers: key.modifiers, onRelease: release) { [weak self] in
                    self?.perform(id)
                }
            } catch {
                let status: String = switch error {
                case HotKey.Failure.alreadyInUse:
                    key.code == DoubleTapModifier.sentinelKeyCode ? "duplicate-modifier" : String(eventHotKeyExistsErr)
                case HotKey.Failure.failed(let code): String(code)
                case HotKey.Failure.monitorUnavailable: "monitor-unavailable"
                default: "unknown"
                }
                WindowDiagnostics.shared.record("hotkey-registration-failed", extra: [
                    ("binding", id.diagnosticName), ("status", status),
                ])
                errors[id] = (error as? HotKey.Failure) == .monitorUnavailable
                    ? L10n.text("不可用") : L10n.text("组合键已被占用，请换一个")
            }
        }
        WindowDiagnostics.shared.record("hotkeys-synced", extra: [
            ("requested", "\(bindings.count)"), ("registered", "\(registered.count)"), ("errors", "\(errors.count)"),
        ])
        publish(errors)
    }

    static func bindings(in active: SettingsPreferences) -> [ShortcutBindingID: LauncherActionShortcut] {
        var result: [ShortcutBindingID: LauncherActionShortcut] = [:]
        for slot in GlobalHotKeySlot.allCases {
            if slot == .voiceInput && !active.voiceInputEnabled { continue }
            let key = slot.shortcut(in: active)
            if key != .unassignedGlobal { result[.global(slot)] = key }
        }
        result[.menuSearch] = active.menuSearchHotKey
        for panel in PanelCommand.bindings(in: active) {
            if !active.notepadEnabled, NotepadCommand(rawValue: panel.id) != nil { continue }
            if ScreenshotCommand(rawValue: panel.id) != nil,
               (!active.screenshotEnabled || active.disabledSearchCommands.contains(panel.id)) {
                continue
            }
            result[.panel(panel)] = panel.hotKey(in: active)
        }
        if active.windowManagementEnabled {
            for command in WindowTilingCommandID.allCases { result[.windowCommand(command)] = active.windowHotKey(for: command) }
            for room in active.enabledWindowRooms {
                if let key = room.hotKey {
                    result[.windowRoom(room.id)] = .init(code: key.code, modifiers: key.modifiers, label: key.label)
                }
            }
        }
        for action in active.quickActions.actions { result[.quickAction(action.id)] = action.shortcut }
        for (id, key) in active.pluginHotKeys { result[.pluginCommand(id)] = key }
        for (id, key) in active.snippetHotKeys { result[.snippet(id)] = key }
        for (path, key) in active.applicationHotKeys { result[.applicationHotKey(path)] = key }
        for (id, key) in active.settingsPageHotKeys where id != SettingsTab.scriptCommands.rawValue {
            result[.settingsPage(id)] = key
        }
        for (id, key) in active.systemSettingHotKeys {
            if let pane = SystemSettingID(rawValue: id) { result[.systemSetting(pane)] = key }
        }
        return result
    }

    private func publish(_ errors: [ShortcutBindingID: String]) {
        func status(_ id: ShortcutBindingID) -> String {
            errors[id] ?? (registered[id] == nil ? "" : L10n.text("已注册"))
        }
        app.hotKeyStatus = status(.global(.launcher))
        app.windowSearchHotKeyStatus = status(.global(.windowSearch))
        app.clipboardHotKeyStatus = status(.global(.clipboard))
        app.agentHotKeyStatus = status(.global(.agent))
        app.voiceInputHotKeyStatus = status(.global(.voiceInput))
        app.menuSearchHotKeyStatus = status(.menuSearch)
        var panels: [PanelCommand: String] = [:]
        for case .panel(let panel) in registered.keys { panels[panel] = L10n.text("已注册") }
        // Build a complete snapshot before publishing. A command toggle must
        // never publish empty maps followed by a sequence of partial maps.
        var windowCommandHotKeyErrors: [WindowTilingCommandID: String] = [:]
        var windowRoomHotKeyErrors: [UUID: String] = [:]
        var quickActionHotKeyErrors: [String: String] = [:]
        var pluginHotKeyErrors: [String: String] = [:]
        var snippetHotKeyErrors: [String: String] = [:]
        var applicationHotKeyErrors: [String: String] = [:]
        var settingsPageHotKeyErrors: [String: String] = [:]
        var systemSettingHotKeyErrors: [SystemSettingID: String] = [:]
        for (id, error) in errors {
            switch id {
            case .panel(let panel): panels[panel] = error
            case .windowCommand(let command): windowCommandHotKeyErrors[command] = error
            case .windowRoom(let room): windowRoomHotKeyErrors[room] = error
            case .quickAction(let action): quickActionHotKeyErrors[action] = error
            case .pluginCommand(let command): pluginHotKeyErrors[command] = error
            case .snippet(let snippet): snippetHotKeyErrors[snippet] = error
            case .applicationHotKey(let path): applicationHotKeyErrors[path] = error
            case .settingsPage(let page): settingsPageHotKeyErrors[page] = error
            case .systemSetting(let pane): systemSettingHotKeyErrors[pane] = error
            case .global, .menuSearch, .local: break
            }
        }
        if app.windowCommandHotKeyErrors != windowCommandHotKeyErrors { app.windowCommandHotKeyErrors = windowCommandHotKeyErrors }
        if app.windowRoomHotKeyErrors != windowRoomHotKeyErrors { app.windowRoomHotKeyErrors = windowRoomHotKeyErrors }
        if app.quickActionHotKeyErrors != quickActionHotKeyErrors { app.quickActionHotKeyErrors = quickActionHotKeyErrors }
        if app.pluginHotKeyErrors != pluginHotKeyErrors { app.pluginHotKeyErrors = pluginHotKeyErrors }
        if app.snippetHotKeyErrors != snippetHotKeyErrors { app.snippetHotKeyErrors = snippetHotKeyErrors }
        if app.applicationHotKeyErrors != applicationHotKeyErrors { app.applicationHotKeyErrors = applicationHotKeyErrors }
        if app.settingsPageHotKeyErrors != settingsPageHotKeyErrors { app.settingsPageHotKeyErrors = settingsPageHotKeyErrors }
        if app.systemSettingHotKeyErrors != systemSettingHotKeyErrors { app.systemSettingHotKeyErrors = systemSettingHotKeyErrors }
        if app.panelHotKeyStatuses != panels { app.panelHotKeyStatuses = panels }
    }
}
