import Carbon.HIToolbox
import Contracts
import LocalStore
import SwiftUI
import ToolService

enum ScriptOperation: CaseIterable {
    case edit, copy, create, history

    var shortcut: LauncherActionShortcut {
        switch self {
        case .history: .init(code: UInt32(kVK_ANSI_H), modifiers: UInt32(cmdKey), label: "⌘ H")
        case .create: .init(code: UInt32(kVK_ANSI_N), modifiers: UInt32(cmdKey), label: "⌘ N")
        case .edit: .init(code: UInt32(kVK_ANSI_E), modifiers: UInt32(cmdKey), label: "⌘ E")
        case .copy: .init(code: UInt32(kVK_Return), modifiers: UInt32(cmdKey), label: "⌘ ↵")
        }
    }

    var action: LauncherAction {
        if self == .history {
            return LauncherAction(title: "查看运行历史", icon: "arrow.counterclockwise", actionIcon: .glyph("arrow.counterclockwise"),
                                  shortcut: shortcut.label, kind: .script(self), table: .localizable)
        }
        if self == .create {
            return LauncherAction(title: AppModel.scriptCreate.1, icon: "plus", actionIcon: .command(.scriptCreate),
                                  shortcut: shortcut.label, kind: .script(self), table: .localizable)
        }
        let icon = self == .edit ? "edit-3" : "copy"
        return LauncherAction(title: self == .edit ? "编辑快捷脚本" : "复制代码", icon: icon, actionIcon: .glyph(icon),
                              shortcut: shortcut.label, kind: .script(self), table: .localizable)
    }
}

extension LauncherModel {
    func searchScripts() {
        guard app.isSearchCommandEnabled(filter.rawValue) else { setFilter(.all, query: ""); return }
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        direct = ScriptLauncherDomain.matches(inputText.trimmingCharacters(in: .whitespacesAndNewlines), in: self)
        publish()
    }

    var selectedScript: ScriptCommand? {
        guard let result = selectedActionResult, result.target.kind == "script" else { return nil }
        return app.scriptCommands.first { $0.id.uuidString == result.target.identifier && $0.isEnabled }
    }

    var scriptOperations: [ScriptOperation] {
        ScriptOperation.allCases.filter {
            if $0 == .history { return filter == .scriptSearch && scriptScope == nil && app.isSearchCommandEnabled("script-history") }
            return $0 != .create || app.isSearchCommandEnabled(AppModel.scriptCreate.0)
        }
    }

    func performScriptOperation(_ operation: ScriptOperation) {
        closeActionsMenu()
        switch operation {
        case .history:
            guard scriptOperations.contains(.history) else { return }
            scriptHistoryReturn = (inputText, selection, filterOpenedDirectly)
            setFilter(.scriptHistory, query: "")
        case .create:
            guard app.isSearchCommandEnabled(AppModel.scriptCreate.0) else { return }
            let form = ScriptForm(app: app, direct: false)
            if let query = emptyCreationQuery { form.draft.title = query }
            activeForm = .script(form)
        case .edit:
            guard let script = selectedScript else { return }
            activeForm = .script(ScriptForm(app: app, editing: script, direct: false))
        case .copy:
            guard let script = selectedScript, let result = selectedActionResult else { return }
            copyLauncherResult(script.script, for: result)
        }
    }
}

struct ScriptCommandBrowser: View {
    @Bindable var model: LauncherModel

    struct Row: PluginListRow {
        let result: SearchResult
        var id: String { result.target.identifier }
        var listIcon: PluginIcon? { nil }
        var listTitle: String { result.title }
        let listSubtitle: String?
        var listGroup: String? { nil }
    }

    var rows: [Row] {
        model.results.map { Row(result: $0, listSubtitle: model.app.preferences.scriptAlias(for: $0.target.identifier)) }
    }

    var emptyTitle: String {
        model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L10n.text("暂无快捷脚本") : L10n.text("无匹配结果")
    }

    var body: some View {
        Group {
            if model.results.isEmpty {
                SearchEmptyState(title: emptyTitle, symbol: .scripts)
                    .padding(.bottom, LauncherLayout.actionBarHeight)
            } else {
                LauncherListDetail {
                    PluginList(selection: $model.selection, query: model.inputText, submit: { model.submit(.executeSelection) },
                               rows: rows, iconBox: { _ in ScriptLauncherDomain.listGlyph }) { row in
                        ForEach(model.scriptOperations, id: \.self) { operation in
                            Button {
                                guard let index = model.results.firstIndex(of: row.result) else { return }
                                model.selection = index
                                model.performLauncherAction(operation.action)
                            } label: { Text(operation.action.localizedTitle) }
                        }
                    }
                } detail: {
                    if let script = model.selectedScript {
                        PluginDetail(text: script.script, metadata: metadata(script), monospaced: true,
                                     tagSources: ["alias"]).id(script.id)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
        .onChange(of: model.app.scriptCommands) { _, _ in model.update() }
    }

    func metadata(_ script: ScriptCommand) -> [PluginPage.Metadata] {
        let id = script.id.uuidString
        let mode = script.outputMode.displayName
        var rows: [PluginPage.Metadata] = [
            .init(label: L10n.text("解释器"), value: ScriptForm.interpreterName(script.effectiveInterpreter)),
            .init(label: L10n.text("输出模式"), value: mode)
        ]
        if script.requiresArgument {
            rows.append(.init(label: L10n.text("参数提示"), value: script.argumentPlaceholder))
        }
        if let alias = model.app.preferences.scriptAlias(for: id) {
            rows.append(.init(label: L10n.text("别名"), value: alias, source: "alias"))
        }
        if let shortcut = model.app.preferences.scriptHotKeys[id] {
            rows.append(.init(label: L10n.text("快捷键"), value: shortcut.label, keycap: true))
        }
        return rows
    }
}
