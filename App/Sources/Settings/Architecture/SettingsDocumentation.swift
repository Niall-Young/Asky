import AppKit
import SwiftUI

enum SettingsDocumentation: String {
    case search, settings, clipboard, screenshot, snippets, notepad, models, ai, memory, mcp, plugins, shortcuts
    case webAndTerminal = "web-and-terminal"
    case quickActions = "quick-actions"
    case systemIntegrations = "system-integrations"
    case scriptCommands = "script-commands"

    var url: URL { URL(string: "https://asky.work/docs/\(rawValue)")! }

    // German is not an app-wide localization. Keep the supplemental translation
    // outside de.lproj so it cannot change the fallback for other controls.
    static func label(language: String? = Locale.preferredLanguages.first) -> String {
        let title = L10n.text("查看文档教程")
        guard let language, Locale.Language(identifier: language).languageCode == .german else { return title }
        return Bundle.main.localizedString(forKey: "查看文档教程", value: title, table: "SettingsDocumentation-de")
    }

    @MainActor
    func button(open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) -> SettingsPageIconAction {
        SettingsPageIconAction(image: Image(mingCute: "info.circle"), title: Self.label(),
                               identifier: "settings-documentation", action: { open(url) })
    }
}

extension SettingsTab {
    var documentation: SettingsDocumentation? {
        switch self {
        case .general, .shortcuts, .permissions, .usage, .about: nil
        case .iCloudSync, .settingsPages, .backup: .settings
        case .apps, .commands, .systemActions, .systemSettings, .shortcutAliases,
             .calendar, .contacts, .chrome, .search, .windows: .search
        case .builtIn, .quicklinks, .calculator, .colorPicker, .terminal: .webAndTerminal
        case .scriptCommands: .scriptCommands
        case .clipboard: .clipboard
        case .screenshot: .screenshot
        case .snippets: .snippets
        case .notepad: .notepad
        case .model: .models
        case .quickActions: .quickActions
        case .voiceInput: .shortcuts
        case .agent: .ai
        case .aiCapabilities, .dataAndMCP: .systemIntegrations
        case .mcp: .mcp
        case .extensions: .plugins
        }
    }
}

extension EnvironmentValues {
    @Entry var settingsDocumentation: SettingsDocumentation? = nil
}
