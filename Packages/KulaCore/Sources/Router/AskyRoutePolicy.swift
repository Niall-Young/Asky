import Contracts

extension AskyURLRoute {
    /// Canonical command for aliases that bypass the Launcher catalog.
    public var commandLink: AskyCommandLink? {
        switch self {
        case .command(let link): link
        case .note: .init(.command, "notepad")
        case .colorPicker: .init(.command, "colorPicker")
        case .windows: .init(.command, "windows")
        case .clipboard: .init(.command, "clipboard")
        case .search, .chat, .settings: nil
        }
    }

    public var feature: AskyFeature? {
        guard let link = commandLink else { return nil }
        switch link.kind {
        case .command:
            return switch link.id {
            case "notepad", "notepad-create", "notepad-search": .notepad
            case "snippets", "snippet-create", "snippet-manage": .snippets
            case "windowManagement", "window-room-capture", "windowPreviousDisplay", "windowNextDisplay": .windowManagement
            case "systemActions": .systemActions
            case "systemSettings": .systemSettings
            case "tabs", "bookmark", "browserHistory": .browserSearch
            case "colorPicker", "colorHistory": .colorPicker
            case "contacts", "contacts-create", "contacts-manage": .contacts
            case "plugins": .plugins
            case let id where id.hasPrefix("screenshot"): .screenshot
            default: nil
            }
        case .windowCommand, .windowRoom: return .windowManagement
        case .systemAction: return .systemActions
        case .systemSetting: return .systemSettings
        case .quickAction: return .quickActions
        case .snippet: return .snippets
        case .contact: return .contacts
        case .plugin: return .plugins
        case .shortcut, .shortcutID, .application, .quicklink, .quicklinkSelection, .script, .aiExtension, .fileSearch: return nil
        }
    }

    public var targetSource: DataSourceID? {
        if case .chat = self { return .conversations }
        guard let link = commandLink else { return nil }
        if let source = feature?.source { return source }
        switch link.kind {
        case .shortcut, .shortcutID: return .shortcuts
        case .quicklink, .quicklinkSelection: return .quicklinks
        case .command:
            return switch link.id {
            case "calendar", "calendar-create", "calendar-search": .calendar
            case "quickLinks", "quicklink-create": .quicklinks
            case "shortcuts": .shortcuts
            case "newChat": .conversations
            case "clipboard", "screenshotPinFromClipboard": .clipboard
            default: nil
            }
        default: return nil
        }
    }
}
