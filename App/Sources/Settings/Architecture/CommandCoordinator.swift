import DirectActions
import Foundation
import Router
import ToolService

/// Unified trigger-keyword and alias validation across Launcher commands, built-in website commands,
/// the terminal trigger keyword, and app/shortcut aliases.
@MainActor
struct CommandCoordinator {
    let app: AppModel

    private func usesQuickActionAlias(_ value: String, excluding id: String? = nil) -> Bool {
        app.preferences.quickActions.actions.contains {
            $0.id != id && !$0.alias.isEmpty && $0.alias.caseInsensitiveCompare(value) == .orderedSame
        }
    }

    func quickActionAliasProblem(_ value: String, excluding id: String) -> String? {
        if app.preferences.windowCommandAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.systemActionAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.systemSettingAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.settingsPageAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            return NSLocalizedString("这个别名或关键词已存在。", comment: "")
        }
        return launcherKeywordProblem(value, excludingCommandID: "", excludingQuickActionID: id)
    }

    func systemSettingAliasProblem(_ value: String, excluding id: SystemSettingID) -> String? {
        guard !value.isEmpty else { return nil }
        if value.contains(where: \.isWhitespace) {
            return NSLocalizedString("指令不能为空或包含空格。", comment: "")
        }
        let clashesWithSetting = app.preferences.systemSettingAliases.contains {
            $0.key != id.rawValue && $0.value.caseInsensitiveCompare(value) == .orderedSame
        }
        if clashesWithSetting
            || app.preferences.windowCommandAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.systemActionAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.settingsPageAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            return NSLocalizedString("这个别名或关键词已存在。", comment: "")
        }
        return launcherKeywordProblem(value, excludingCommandID: "")
    }

    func saveWindowRoomKeyword(_ raw: String, for roomID: UUID) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = app.preferences.windowRooms.firstIndex(where: { $0.id == roomID }) else {
            return .success("")
        }
        if !value.isEmpty, let error = launcherKeywordProblem(value, excludingCommandID: "", excludingRoom: roomID) {
            return .failure(.invalid(error))
        }
        app.preferences.windowRooms[index].keyword = value.isEmpty ? nil : value
        return .success(value)
    }

    private func usesRoomKeyword(_ value: String, excluding roomID: UUID? = nil) -> Bool {
        app.preferences.windowRooms.contains { $0.id != roomID && $0.keyword?.caseInsensitiveCompare(value) == .orderedSame }
    }

    func launcherKeywordProblem(_ value: String, excludingCommandID id: String,
                                excludingQuickActionID: String? = nil, excludingRoom: UUID? = nil) -> String? {
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else {
            return NSLocalizedString("指令不能为空或包含空格。", comment: "")
        }
        let ids = KeywordCommand.builtIn.map(\.keyword) + app.availableSearchCommands.map { $0.0 }
        if usesRoomKeyword(value, excluding: excludingRoom) || usesQuickActionAlias(value, excluding: excludingQuickActionID)
            || value.caseInsensitiveCompare(app.settings.terminalCommandKeyword) == .orderedSame
            || ids.contains(where: { $0 != id && app.commandKeyword($0).caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.aliases.contains(where: { $0.alias.caseInsensitiveCompare(value) == .orderedSame })
            || app.preferences.quicklinks.contains(where: { $0.normalizedKeyword?.caseInsensitiveCompare(value) == .orderedSame }) {
            return NSLocalizedString("该指令与已有指令或别名重名。", comment: "")
        }
        return nil
    }

    func terminalKeywordProblem(_ rawValue: String) -> String? {
        guard LauncherInputState.isValidTerminalKeyword(rawValue) else {
            return String(
                format: NSLocalizedString("指令不能为空、包含空格或使用 bm，当前仍使用 %@。", comment: ""),
                LauncherInputState.defaultTerminalKeyword
            )
        }
        let clashes = usesRoomKeyword(rawValue) || usesQuickActionAlias(rawValue) || app.availableSearchCommands.contains {
            app.commandKeyword($0.0).caseInsensitiveCompare(rawValue) == .orderedSame
        } || app.keywords.commands.contains {
            $0.keyword.caseInsensitiveCompare(rawValue) == .orderedSame
        } || app.preferences.aliases.contains {
            $0.alias.caseInsensitiveCompare(rawValue) == .orderedSame
        } || app.preferences.quicklinks.contains {
            $0.normalizedKeyword?.caseInsensitiveCompare(rawValue) == .orderedSame
        }
        return clashes ? NSLocalizedString("该指令与已有指令或别名重名，输入时将优先进入终端。", comment: "") : nil
    }

    func aliasProblem(_ name: String, excludingAliasID id: UUID) -> String? {
        guard !name.isEmpty else { return nil }
        let terminalKeyword = app.settings.terminalCommandKeyword
        if usesRoomKeyword(name) || usesQuickActionAlias(name) || name.contains(where: \.isWhitespace)
            || name.caseInsensitiveCompare(terminalKeyword) == .orderedSame
            || app.availableSearchCommands.contains(where: { app.commandKeyword($0.0).caseInsensitiveCompare(name) == .orderedSame }) {
            return NSLocalizedString("该指令与已有指令或别名重名。", comment: "")
        }
        if app.preferences.aliases.contains(where: { $0.id != id && $0.alias.caseInsensitiveCompare(name) == .orderedSame })
            || app.preferences.quicklinks.contains(where: { $0.normalizedKeyword?.caseInsensitiveCompare(name) == .orderedSame })
            || app.keywords.commands.contains(where: { $0.keyword.caseInsensitiveCompare(name) == .orderedSame }) {
            return NSLocalizedString("这个别名或关键词已存在。", comment: "")
        }
        return nil
    }

    func quicklinkKeywordProblem(_ name: String, excludingQuicklinkID id: UUID) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(where: \.isWhitespace) {
            return NSLocalizedString("指令不能为空或包含空格。", comment: "")
        }
        let terminalKeyword = app.settings.terminalCommandKeyword
        let reservedIDs = KeywordCommand.builtIn.map(\.keyword) + app.availableSearchCommands.map { $0.0 }
        if usesRoomKeyword(trimmed) || usesQuickActionAlias(trimmed) || trimmed.caseInsensitiveCompare(terminalKeyword) == .orderedSame
            || reservedIDs.contains(where: { app.commandKeyword($0).caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return NSLocalizedString("该指令与已有指令或别名重名。", comment: "")
        }
        if app.preferences.aliases.contains(where: { $0.alias.caseInsensitiveCompare(trimmed) == .orderedSame })
            || app.preferences.quicklinks.contains(where: {
                $0.id != id && $0.normalizedKeyword?.caseInsensitiveCompare(trimmed) == .orderedSame
            }) {
            return NSLocalizedString("这个别名或关键词已存在。", comment: "")
        }
        return nil
    }

    static func quicklinkErrorMessage(_ error: QuicklinkError) -> String {
        switch error {
        case .emptyTemplate:
            NSLocalizedString("请输入链接地址、应用 Deeplink 或本地路径", comment: "")
        case .whitespaceInURL:
            NSLocalizedString("链接地址不能包含空格", comment: "")
        case .unsafeScheme(let scheme):
            String(format: NSLocalizedString("出于安全原因，不支持 %@: 协议", comment: ""), scheme)
        case .invalidURL:
            NSLocalizedString("请输入有效的网页链接、应用 Deeplink 或本地路径", comment: "")
        case .invalidLocalPath:
            NSLocalizedString("请输入以 / 或 ~/ 开头的有效本地路径", comment: "")
        case .pathTraversal:
            NSLocalizedString("本地路径不允许包含上级目录跳转（..）", comment: "")
        }
    }

    func defaultLauncherKeyword(for id: String) -> String {
        app.systemPlugins.commandRule(id)?.keyword ?? AppModel.searchCommands.first { $0.0 == id }?.2 ?? id
    }

    @discardableResult
    func saveLauncherKeyword(_ raw: String, for id: String) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // An explicit empty string unbinds the trigger. Removing the override restores it.
        if value.isEmpty, id == "menuItems" || GlobalHotKeySlot.allCases.contains(where: { $0.commandID == id })
            || PanelCommand.tools.contains(where: { $0.id == id }) || SystemPlugin.owner(of: id) != nil {
            app.preferences.commandKeywords[id] = ""
            return .success("")
        }
        if let problem = launcherKeywordProblem(value, excludingCommandID: id) {
            return .failure(.invalid(problem))
        }
        if value == defaultLauncherKeyword(for: id) {
            app.preferences.commandKeywords.removeValue(forKey: id)
        } else {
            app.preferences.commandKeywords[id] = value
        }
        return .success(value)
    }

    @discardableResult
    func resetLauncherKeyword(for id: String) -> Result<(value: String, changed: Bool), CommandValidationError> {
        let defaultValue = defaultLauncherKeyword(for: id)
        if let problem = launcherKeywordProblem(defaultValue, excludingCommandID: id) {
            return .failure(.invalid(problem))
        }
        let changed = app.preferences.commandKeywords[id] != nil
        app.preferences.commandKeywords.removeValue(forKey: id)
        return .success((defaultValue, changed))
    }

    func saveSnippetKeyword(_ raw: String, for id: String) -> Result<String, CommandValidationError> {
        guard var snippet = app.snippetStore.snippet(id: id) else {
            return .failure(.invalid(L10n.text("片段已更改，请重新打开", table: .snippets)))
        }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != snippet.normalizedKeyword else { return .success(value) }
        if let problem = app.snippetKeywordProblem(value, excludingSnippetID: id) {
            return .failure(.invalid(problem))
        }
        snippet.keyword = value
        app.upsertSnippet(snippet)
        return .success(value)
    }
}

enum CommandValidationError: Error, Equatable {
    case invalid(String)

    var message: String {
        switch self {
        case .invalid(let text): return text
        }
    }
}
