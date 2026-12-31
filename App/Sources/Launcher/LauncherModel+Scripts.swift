import Contracts
import Foundation
import LocalStore
import Observation
import ToolService

extension Notification.Name {
    static let askyScriptsDidChangeFromTool = Notification.Name("asky.scriptsDidChangeFromTool")
}

enum ScriptPresentation: Equatable {
    case preview(title: String, text: String)
    case toast(String, success: Bool)
    case clipboard(String)
}

struct ScriptInvocation: Hashable {
    let id: UUID
    let argument: String?
}

@MainActor @Observable
final class ScriptActivity {
    private(set) var running = false
    private(set) var isSlow = false

    func start(_ item: ScriptCommand, argument: String?, in store: LocalStore,
               onSlow: (() -> Void)? = nil,
               completion: @escaping (ScriptCommandRunner.Run) -> Void) {
        guard !running else { return }
        running = true
        let delay = Task {
            try await Task.sleep(for: .milliseconds(180))
            try Task.checkCancellation()
            isSlow = true
            onSlow?()
        }
        Task {
            let run = await ScriptCommandRunner.runRecorded(item, argument: argument, in: store) {
                delay.cancel()
                self.isSlow = false
            }
            running = false
            completion(run)
        }
    }
}

extension ScriptCommandRunner.Run {
    var panelTitle: String {
        guard !record.succeeded else { return record.scriptTitle }
        let reason = record.errorMessage == nil ? L10n.format("脚本退出码 %d", Int(record.exitCode)) : L10n.text("失败")
        return record.scriptTitle + " (" + reason + ")"
    }

    var panelText: String {
        if case .success(let output) = result, !output.text.isEmpty { return output.text }
        if let error = record.errorMessage { return error }
        return record.succeeded ? L10n.text("执行成功，无终端输出") : L10n.format("脚本退出码 %d", Int(record.exitCode))
    }
}

extension AppModel {
    func openScriptEditor(editing item: ScriptCommand? = nil) {
        onOpenLauncherForm?(.script(ScriptForm(app: self, editing: item, direct: true)))
    }

    func openScriptRunHistory(selecting recordID: UUID) {
        onOpenScriptHistory?(recordID)
    }

    /// Desktop executions outlive the launcher. History and preview reruns have their own inline activities.
    @discardableResult
    func runScript(_ command: ScriptCommand, argument: String? = nil, completion: (() -> Void)? = nil,
                   onResult: ((OpenRouteOutcome) -> Void)? = nil) -> Bool {
        let key = ScriptInvocation(id: command.id, argument: argument)
        guard desktopScripts[key] == nil, !preferences.disabledRecords.contains(.script(command.id)) else { return false }
        let activity = ScriptActivity()
        desktopScripts[key] = activity
        let token = UUID()
        activity.start(command, argument: argument, in: store, onSlow: {
            WindowRoomHUD.shared.showLoading(L10n.format("正在运行：%@", command.title), token: token)
        }) { [self] run in
            desktopScripts[key] = nil
            defer {
                WindowRoomHUD.shared.dismissLoading(token: token)
                completion?()
                onResult?(run.record.succeeded ? .completed : .failed(run.panelText))
            }
            let presentation: ScriptPresentation
            switch run.result {
            case .failure(let error):
                presentation = .toast(error.localizedDescription, success: false)
            case .success(let output):
                if !run.record.succeeded {
                    let failure = L10n.format("脚本退出码 %d", Int(output.exitCode))
                    presentation = .toast(output.summary.map { failure + ": " + $0 } ?? failure, success: false)
                } else if command.outputMode == .previewPanel {
                    WindowRoomHUD.shared.dismissLoading(token: token, animated: false)
                    presentation = .preview(title: run.panelTitle, text: run.panelText)
                } else if command.outputMode == .clipboard && !output.stdout.isEmpty {
                    presentation = .clipboard(output.stdout)
                } else if command.outputMode == .silent {
                    if let error = run.persistenceError { WindowRoomHUD.shared.show(error, kind: .error) }
                    return
                } else {
                    presentation = .toast(output.summary ?? L10n.format("已执行：%@", command.title), success: true)
                }
            }
            presentScript(presentation, record: run.record)
            if let error = run.persistenceError { WindowRoomHUD.shared.show(error, kind: .error) }
        }
        return true
    }

    private func presentScript(_ presentation: ScriptPresentation, record: ScriptRunRecord) {
        #if DEBUG
        if let onScriptOutput { onScriptOutput(presentation); return }
        #endif
        switch presentation {
        case .clipboard(let text):
            let copied = scriptResultCopier(text)
            WindowRoomHUD.shared.show(copied ? L10n.text("复制成功") : L10n.text("复制失败，请重试"),
                                      kind: copied ? .success : .error)
        case let .preview(title, text):
            ContentPreviewWindow.quick.showScript(text: text, title: title, record: record, app: self)
        case let .toast(message, success):
            if success {
                WindowRoomHUD.shared.show(message, kind: .success)
            } else {
                WindowRoomHUD.shared.show(message, kind: .error, actionTitle: L10n.text("查看详情")) { [weak self, id = record.id] in
                    self?.openScriptRunHistory(selecting: id)
                }
            }
        }
    }
}

struct ScriptLauncherDomain: LauncherDomainHandler {
    nonisolated static let listGlyph = "brackets-angle"

    nonisolated static func owns(_ result: SearchResult) -> Bool {
        result.target.kind == "script"
    }

    nonisolated static func isSearchEntry(_ result: SearchResult) -> Bool {
        result.target.kind == "search-command" && AppModel.scriptCommandIDs.contains(result.target.identifier)
    }

    static func row(_ item: ScriptCommand) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: "script", identifier: item.id.uuidString),
                     title: item.title, actions: [.open], score: 100)
    }

    static func matches(_ query: String, in model: LauncherModel) -> [SearchResult] {
        let prefs = model.app.preferences
        return model.app.scriptCommands.compactMap { item -> SearchResult? in
            guard item.isEnabled else { return nil }
            let alias = prefs.scriptAlias(for: item.id.uuidString) ?? ""
            guard query.isEmpty || item.title.localizedStandardContains(query) || alias.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: item.title) else { return nil }
            return Self.row(item)
        }
    }

    func rootSearchResults(for query: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard !query.isEmpty else { return [] }
        return Self.matches(query, in: model)
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard Self.owns(result) else { return nil }
        return LauncherAction(title: "运行", icon: "play",
                              actionIcon: .glyph(Self.listGlyph),
                              shortcut: model.actionPreferences.shortcut(.execute).label,
                              kind: .result(action), table: .localizable)
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        if result.target.kind == "script-run" { return model.scriptRunOperations.map { $0.action() } }
        guard Self.owns(result) else { return nil }
        return model.scriptOperations.map(\.action)
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        if result.target.kind == "script-run" {
            if model.selectedActionResult == result { model.performScriptRunOperation(.rerun) }
            return true
        }
        guard Self.owns(result), action == .open else { return false }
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
            model.runDesktopScript(item, argument: argument)
        }
        return true
    }
}

extension LauncherModel {
    func runScriptHotKey(_ id: UUID, requestInput: () -> Void) {
        guard let item = app.scriptCommands.first(where: { $0.id == id && $0.isEnabled }) else { return }
        if item.requiresArgument {
            requestInput()
            enterScript(item, text: "")
        } else {
            runDesktopScript(item)
        }
    }

    func runDesktopScript(_ item: ScriptCommand, argument: String? = nil,
                          onResult: ((OpenRouteOutcome) -> Void)? = nil) {
        guard app.runScript(item, argument: argument, onResult: onResult) else { onResult?(.busy); return }
        guard isPresented else { return }
        (onHidePreservingState ?? onHide)()
        if filter == .scriptSearch, scriptScope == item { leaveCommand() }
    }

    func enterScriptCommand(_ value: String) -> Bool {
        guard !app.preferences.scriptAliases.isEmpty, let space = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<space])
        guard !token.isEmpty, let item = app.scriptCommands.first(where: {
            $0.isEnabled && $0.requiresArgument && app.preferences.scriptAlias(for: $0.id.uuidString)?.caseInsensitiveCompare(token) == .orderedSame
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
