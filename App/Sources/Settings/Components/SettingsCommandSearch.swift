import Contracts
import SwiftUI
import Theme

/// Shared by command catalogs and the unified Shortcuts page.
@MainActor
struct SettingsCommandSearch {
    let term: String
    private let chord: String

    init(_ query: String) {
        term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        chord = Self.normalizedChord(term)
    }

    private static func normalizedChord(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "+" }).map {
            switch $0 {
            case "cmd", "command": "⌘"
            case "opt", "option", "alt": "⌥"
            case "ctrl", "control": "⌃"
            case "shift": "⇧"
            case "space": "␣"
            case "enter", "return": "↵"
            case "backspace", "delete": "⌫"
            default: String($0)
            }
        }.joined()
    }

    func matchesTitle(_ title: String) -> Bool {
        term.isEmpty || title.localizedStandardContains(term) || PinyinMatcher.matches(term, in: title)
    }

    func matchesShortcut(_ label: String) -> Bool {
        label.localizedStandardContains(term) || (!chord.isEmpty && Self.normalizedChord(label).contains(chord))
    }

    func matchesCommand(_ id: String, titleKey: String? = nil, app: AppModel) -> Bool {
        guard !term.isEmpty else { return true }
        if id == "terminal" {
            return matchesTitle(L10n.text("触发指令")) || matchesTitle(SettingsTab.terminal.title)
                || matchesTitle(id) || matchesTitle(app.settings.terminalCommandKeyword)
                || matchesShortcut(app.preferences.terminalHotKey?.label ?? "")
        }
        let key = titleKey ?? AppModel.searchCommands.first { $0.0 == id }?.1 ?? id
        return app.commandKeyword(id).localizedStandardContains(term)
            || matchesShortcut(CommandShortcut.launcher(app, commandID: id).label)
            || AppModel.commandAliases(for: id).contains { $0.localizedStandardContains(term) }
            || CalendarCommand(rawValue: id)?.matchesAlias(term) == true
            || id.localizedStandardContains(term)
            || matchesTitle(key) || matchesTitle(L10n.text(key))
    }

    static var emptyMessage: some View {
        Text(L10n.text("未找到匹配的功能或指令")).foregroundStyle(ThemeColor.kTextSubtle)
            .accessibilityIdentifier("settings-command-search-empty")
    }
}
