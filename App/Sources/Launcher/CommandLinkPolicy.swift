import AppKit
import Contracts
import DirectActions
import Router
import ScreenshotCore
import ToolService

extension CommandLinkDispatcher {
    func denial(_ route: AskyURLRoute) -> OpenRouteOutcome? {
        if route.commandLink?.isRetiredScript == true { return .cancelled }
        if Task.isCancelled { return .cancelled }
        let prefs = app.preferences
        if let feature = route.feature, !prefs[keyPath: feature.enabledKey] {
            return .featureDisabled(feature)
        }
        if let denied = ToolAccess.denial(for: route.targetSource, feature: route.feature) { return denied }
        guard let link = route.commandLink else { return nil }
        let id = link.id
        func disabled(_ tab: String) -> OpenRouteOutcome { .commandDisabled(id, settingsTab: tab) }
        switch link.kind {
        case .command:
            if prefs.disabledBuiltInCommands.contains(id), KeywordCommand.builtIn.contains(where: { $0.keyword == id }) {
                return disabled("builtIn")
            }
            if CalendarCommand(rawValue: id) != nil && !app.calendarEnabled { return .sourceDisabled(.calendar) }
            if route.feature == .browserSearch && !app.chromeEnabled { return .sourceDisabled(.chrome) }
            if !app.isSearchCommandEnabled(id) {
                let tabs = ["clipboard": "clipboard", "windows": "windows", "newChat": "agent",
                            "quickLinks": "quicklinks", "quicklink-create": "quicklinks"]
                return disabled(route.feature?.settingsTab ?? tabs[id] ?? "commands")
            }
            if (id == "bookmark" && !model.canSearchBookmarks) || (id == "browserHistory" && !app.hasBrowserHistory) {
                return .permissionDenied(id)
            }
            if id == "windowPreviousDisplay" || id == "windowNextDisplay" {
                let direction: WindowTilingCommandID = id == "windowPreviousDisplay" ? .previousDisplay : .nextDisplay
                if prefs.disabledWindowCommands.contains(direction.rawValue) { return disabled("windows") }
                if !ToolService.launcherHasMultipleDisplays { return .failed(L10n.text("当前仅有一块屏幕，无法切换")) }
            }
        case .windowCommand:
            if let command = WindowTilingCatalog.command(rawValue: id),
               !prefs.isWindowCommandVisibleInLauncher(command.id) { return disabled("windows") }
        case .systemAction:
            if prefs.disabledSystemActions.contains(id) { return disabled("systemActions") }
        case .systemSetting:
            if prefs.disabledSystemSettings.contains(id) { return disabled("systemSettings") }
        case .quickAction:
            if prefs.quickActions.actions.contains(where: { $0.id == id && !$0.enabled }) { return disabled("quickActions") }
        case .contact:
            if !app.isSearchCommandEnabled("contacts") { return disabled("contacts") }
        case .snippet:
            if app.snippets.contains(where: { $0.id == id && !$0.enabled }) { return disabled("snippets") }
        case .fileSearch:
            if !app.isSearchCommandEnabled("files") { return disabled("search") }
        case .shortcut:
            if prefs.hiddenShortcutNames.contains(id) { return disabled("shortcutAliases") }
        case .shortcutID:
            if prefs.hiddenShortcutNames.contains(where: { AskyCommandLink.catalogID($0) == id }) { return disabled("shortcutAliases") }
        case .quicklink, .quicklinkSelection:
            if let uuid = UUID(uuidString: id), prefs.disabledRecords.contains(.quicklink(uuid)) { return disabled("quicklinks") }
        case .windowRoom:
            if let uuid = UUID(uuidString: id), let room = prefs.windowRoom(id: uuid), !room.isEnabled {
                return disabled("windows")
            }
        case .script, .application, .aiExtension, .plugin: break
        }
        return nil
    }

    func permissionDenial(_ link: AskyCommandLink) async -> OpenRouteOutcome? {
        let permission: SystemPermission
        switch link.kind {
        case .contact: permission = .contacts
        case .windowCommand, .windowRoom, .snippet, .quickAction: permission = .accessibility
        case .command:
            if let command = ScreenshotCommand(rawValue: link.id) {
                guard command != .pinFromClipboard else { return nil }
                permission = .screenRecording
            } else if CalendarCommand(rawValue: link.id) != nil { permission = .calendar }
            else if ["contacts", "contacts-create"].contains(link.id) { permission = .contacts }
            else if ["windows", "window-room-capture", "windowPreviousDisplay", "windowNextDisplay", "menuItems"].contains(link.id) {
                permission = .accessibility
            } else { return nil }
        default: return nil
        }
        return await SystemPermissions.state(permission) == .authorized ? nil : .permissionDenied(permission.rawValue)
    }

    func shown(_ visible: Bool) -> OpenRouteOutcome {
        visible ? .opened : .failed(CoreLocalization.text("无法打开目标界面"))
    }
}
