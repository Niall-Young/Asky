import DirectActions
import Foundation
import Router
import ToolService

enum KeywordOwner: Equatable {
    case launcher(String), terminal, alias(UUID), quicklink(UUID), room(UUID), quickAction(String)
    case windowCommand(String), systemAction(String), systemSetting(String), settingsPage(String)
    case script(String), plugin(String), snippet(String?)
}

@MainActor
struct CommandCoordinator {
    let app: AppModel

    func validateKeyword(_ value: String, for owner: KeywordOwner) -> String? {
        if owner == .terminal, !LauncherInputState.isValidTerminalKeyword(value) {
            return NSLocalizedString("指令不能为空或包含空格。", comment: "")
        }
        if value.isEmpty {
            if case .launcher = owner { return NSLocalizedString("指令不能为空或包含空格。", comment: "") }
            return nil
        }
        guard !value.contains(where: \.isWhitespace) else {
            return NSLocalizedString("指令不能为空或包含空格。", comment: "")
        }
        // Text expansion runs without a result picker, so only snippets compete with each other.
        if case .snippet(let id) = owner, app.snippets.contains(where: {
            $0.id != id && $0.normalizedKeyword.caseInsensitiveCompare(value) == .orderedSame
        }) {
            return NSLocalizedString("该关键词已被其他文本片段使用", comment: "")
        }
        return nil
    }

    func saveAlias(_ raw: String, for owner: KeywordOwner) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = validateKeyword(value, for: owner) { return .failure(.invalid(problem)) }
        let alias = value.isEmpty ? nil : value
        switch owner {
        case .script(let id): app.preferences.scriptAliases[id] = alias
        case .windowCommand(let id): app.preferences.windowCommandAliases[id] = alias
        case .systemAction(let id): app.preferences.systemActionAliases[id] = alias
        case .systemSetting(let id): app.preferences.systemSettingAliases[id] = alias
        case .settingsPage(let id): app.preferences.settingsPageAliases[id] = alias
        default: preconditionFailure("Expected a command alias")
        }
        return .success(value)
    }

    func quickActionAliasProblem(_ value: String, excluding id: String) -> String? {
        validateKeyword(value, for: .quickAction(id))
    }

    func systemSettingAliasProblem(_ value: String, excluding id: SystemSettingID) -> String? {
        validateKeyword(value, for: .systemSetting(id.rawValue))
    }

    func saveWindowRoomKeyword(_ raw: String, for roomID: UUID) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = app.preferences.windowRooms.firstIndex(where: { $0.id == roomID }) else {
            return .success("")
        }
        if let error = validateKeyword(value, for: .room(roomID)) { return .failure(.invalid(error)) }
        app.preferences.windowRooms[index].keyword = value.isEmpty ? nil : value
        return .success(value)
    }

    func launcherKeywordProblem(_ value: String, excludingCommandID id: String) -> String? {
        validateKeyword(value, for: .launcher(id))
    }

    func terminalKeywordProblem(_ value: String) -> String? {
        validateKeyword(value, for: .terminal)
    }

    func aliasProblem(_ name: String, excludingAliasID id: UUID) -> String? {
        validateKeyword(name, for: .alias(id))
    }

    func quicklinkKeywordProblem(_ name: String, excludingQuicklinkID id: UUID) -> String? {
        validateKeyword(name.trimmingCharacters(in: .whitespacesAndNewlines), for: .quicklink(id))
    }

    // The launcher disambiguates shared triggers in the results list.
    func isSharedQuicklinkKeyword(_ raw: String, excluding id: UUID) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return false }
        func matches(_ keyword: String?) -> Bool { keyword?.caseInsensitiveCompare(value) == .orderedSame }
        return app.preferences.quicklinks.contains { $0.id != id && matches($0.normalizedKeyword) }
            || AppModel.searchCommands.contains { matches(app.commandKeyword($0.0)) && app.isSearchCommandEnabled($0.0) }
            || app.keywords.commands.contains { matches($0.keyword) }
            || app.preferences.aliases.contains { matches($0.alias) && app.preferences.isAliasEnabled($0) }
            || matches(app.settings.terminalCommandKeyword)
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
        AppModel.searchCommands.first { $0.0 == id }?.2 ?? id
    }

    @discardableResult
    func saveLauncherKeyword(_ raw: String, for id: String) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // An explicit empty string unbinds the trigger. Removing the override restores it.
        if value.isEmpty, id == "menuItems" || GlobalHotKeySlot.allCases.contains(where: { $0.commandID == id })
            || ContactsCommand(rawValue: id) != nil
            || PanelCommand.tools.contains(where: { $0.id == id }) || BuiltInSearchFeature.owner(of: id) != nil {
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
