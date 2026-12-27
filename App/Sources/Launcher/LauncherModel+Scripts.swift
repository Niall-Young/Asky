import Contracts
import Foundation
import LocalStore
import ToolService

extension Notification.Name {
    static let askyScriptsDidChangeFromTool = Notification.Name("asky.scriptsDidChangeFromTool")
}

extension AppModel {
    func openScriptEditor() {
        settingsRouter.createScript = true
        openSettings(.tab(.scriptCommands))
    }

    func runScript(_ command: ScriptCommand, argument: String? = nil) {
        Task {
            do {
                let result = try await ScriptCommandRunner.run(command, argument: argument)
                #if DEBUG
                if let onScriptOutput { onScriptOutput(command, result); return }
                #endif
                let failure = L10n.format("脚本退出码 %d", Int(result.exitCode))
                let success = L10n.format("已执行：%@", command.title)
                let ok = result.exitCode == 0
                if command.outputMode == .previewPanel {
                    ContentPreviewWindow.quick.showCode(text: result.text.isEmpty ? (ok ? success : failure) : result.text,
                                                        language: nil, title: ok ? command.title : command.title + " (" + failure + ")")
                } else {
                    let message = ok ? result.summary ?? success : result.summary.map { failure + ": " + $0 } ?? failure
                    WindowRoomHUD.shared.show(message, kind: ok ? .success : .error)
                }
            } catch {
                #if DEBUG
                if onScriptOutput != nil { assertionFailure(error.localizedDescription); return }
                #endif
                WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
            }
        }
    }
}

struct ScriptLauncherDomain: LauncherDomainHandler {
    nonisolated static func owns(_ result: SearchResult) -> Bool {
        result.target.kind == "script" || result.target.kind == "script-create"
    }

    static func row(_ item: ScriptCommand) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: "script", identifier: item.id.uuidString),
                     title: item.title, actions: [.open], score: 100)
    }

    func rootSearchResults(for query: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard !query.isEmpty else { return [] }
        let prefs = model.app.preferences
        var rows = model.app.scriptCommands.compactMap { item -> SearchResult? in
            guard item.isEnabled else { return nil }
            let alias = prefs.scriptAliases[item.id.uuidString] ?? ""
            guard item.title.localizedStandardContains(query) || alias.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: item.title) else { return nil }
            return Self.row(item)
        }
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
                              actionIcon: .command(.script), shortcut: model.actionPreferences.shortcut(.execute).label,
                              kind: .result(action), table: .localizable)
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        Self.owns(result) ? [] : nil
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
