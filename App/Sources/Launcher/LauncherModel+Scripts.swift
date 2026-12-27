import Contracts
import Foundation
import LocalStore
import ToolService

extension Notification.Name {
    static let askyScriptsDidChangeFromTool = Notification.Name("asky.scriptsDidChangeFromTool")
}

enum ScriptPresentation: Equatable {
    case preview(title: String, text: String)
    case toast(String, success: Bool)
}

extension AppModel {
    func openScriptEditor(editing id: UUID? = nil) {
        settingsRouter.editScriptID = id
        settingsRouter.createScript = id == nil
        openSettings(.tab(.scriptCommands))
    }

    func runScript(_ command: ScriptCommand, argument: String? = nil, completion: (() -> Void)? = nil) {
        Task {
            defer { completion?() }
            do {
                let result = try await ScriptCommandRunner.run(command, argument: argument)
                let failure = L10n.format("脚本退出码 %d", Int(result.exitCode))
                let success = L10n.format("已执行：%@", command.title)
                let ok = result.exitCode == 0
                if command.outputMode == .previewPanel {
                    presentScript(.preview(title: ok ? command.title : command.title + " (" + failure + ")",
                                           text: result.text.isEmpty ? (ok ? success : failure) : result.text))
                } else {
                    let message = ok ? result.summary ?? success : result.summary.map { failure + ": " + $0 } ?? failure
                    presentScript(.toast(message, success: ok))
                }
            } catch {
                presentScript(.toast(error.localizedDescription, success: false))
            }
        }
    }

    private func presentScript(_ presentation: ScriptPresentation) {
        #if DEBUG
        if let onScriptOutput { onScriptOutput(presentation); return }
        #endif
        switch presentation {
        case let .preview(title, text):
            ContentPreviewWindow.quick.showCode(text: text, language: nil, title: title)
        case let .toast(message, success):
            WindowRoomHUD.shared.show(message, kind: success ? .success : .error)
        }
    }
}

struct ScriptLauncherDomain: LauncherDomainHandler {
    nonisolated static let listGlyph = "brackets-angle"

    nonisolated static func owns(_ result: SearchResult) -> Bool {
        result.target.kind == "script" || result.target.kind == "script-create"
    }

    nonisolated static func isSearchEntry(_ result: SearchResult) -> Bool {
        result.target.kind == "search-command" && result.target.identifier == LauncherFilter.scriptSearch.rawValue
    }

    static func row(_ item: ScriptCommand) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: "script", identifier: item.id.uuidString),
                     title: item.title, actions: [.open], score: 100)
    }

    static func matches(_ query: String, in model: LauncherModel) -> [SearchResult] {
        let prefs = model.app.preferences
        return model.app.scriptCommands.compactMap { item -> SearchResult? in
            guard item.isEnabled else { return nil }
            let alias = prefs.scriptAliases[item.id.uuidString] ?? ""
            guard query.isEmpty || item.title.localizedStandardContains(query) || alias.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: item.title) else { return nil }
            return Self.row(item)
        }
    }

    func rootSearchResults(for query: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard !query.isEmpty else { return [] }
        var rows = Self.matches(query, in: model)
        let title = L10n.text("新建快捷脚本")
        if title.localizedStandardContains(query) || "New Script Command".localizedStandardContains(query)
            || PinyinMatcher.matches(query, in: title) {
            rows.append(SearchResult(source: .keyword, target: TargetRef(kind: "script-create", identifier: "script-create"),
                                     title: title, actions: [.open], score: 90))
        }
        return rows
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard Self.owns(result) else { return nil }
        return LauncherAction(title: result.target.kind == "script" ? "运行" : "新建快捷脚本", icon: "play",
                              actionIcon: result.target.kind == "script" ? .glyph(Self.listGlyph) : .command(.scriptCreate),
                              shortcut: model.actionPreferences.shortcut(.execute).label,
                              kind: .result(action), table: .localizable)
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard Self.owns(result) else { return nil }
        return result.target.kind == "script" ? ScriptOperation.allCases.map(\.action) : []
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard Self.owns(result), action == .open else { return false }
        if result.target.kind == "script-create" {
            model.onHide()
            model.app.openScriptEditor()
            return true
        }
        guard let item = model.app.scriptCommands.first(where: { $0.id.uuidString == result.target.identifier && $0.isEnabled })
        else { model.update(); return true }
        if let scoped = model.scriptScope, scoped != item {
            model.leaveCommand()
            return true
        }
        if item.requiresArgument && model.scriptScope == nil {
            model.enterScript(item, text: model.pendingCommandArgument)
        } else {
            let argument = item.requiresArgument ? model.scriptArgument : nil
            guard argument != "" else { return true }
            model.onHide()
            model.app.runScript(item, argument: argument)
        }
        return true
    }
}

extension LauncherModel {
    func enterScriptCommand(_ value: String) -> Bool {
        guard !app.preferences.scriptAliases.isEmpty, let space = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<space])
        guard !token.isEmpty, let item = app.scriptCommands.first(where: {
            $0.isEnabled && $0.requiresArgument && app.preferences.scriptAliases[$0.id.uuidString]?.caseInsensitiveCompare(token) == .orderedSame
        }) else { return false }
        enterScript(item, text: String(value[value.index(after: space)...]))
        return true
    }

    func enterScript(_ item: ScriptCommand, text: String) {
        tagMenu.close()
        selectedTags.removeAll()
        inputState.leaveCommand()
        scriptScope = item
        scriptArgument = text
        update()
    }

    func updateScriptScope(_ item: ScriptCommand) {
        guard app.scriptCommands.contains(item), item.isEnabled else { leaveCommand(); return }
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        status = nil
        direct = [ScriptLauncherDomain.row(item)]
        publish()
    }
}
