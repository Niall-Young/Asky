import Carbon.HIToolbox
import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

enum ScriptRunOperation: CaseIterable {
    case rerun, edit, copy, delete, clear

    var shortcut: LauncherActionShortcut? {
        switch self {
        case .rerun: .init(code: UInt32(kVK_ANSI_R), modifiers: UInt32(cmdKey), label: "⌘ R")
        case .edit: ScriptOperation.edit.shortcut
        case .copy: .init(code: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey), label: "⌘ C")
        case .delete: .init(code: UInt32(kVK_Delete), modifiers: UInt32(controlKey), label: "⌃ ⌫")
        case .clear: nil
        }
    }

    func action(primary: String? = nil) -> LauncherAction {
        let (title, icon) = switch self {
        case .rerun: ("重新运行", "arrow.clockwise")
        case .edit: ("编辑脚本", "edit-3")
        case .copy: ("复制输出", "copy")
        case .delete: ("删除记录", "trash")
        case .clear: ("清空运行历史", "delete-3")
        }
        return LauncherAction(title: title, icon: icon, shortcut: primary ?? shortcut?.label,
                              kind: .scriptRun(self), table: .localizable)
    }
}

extension ScriptRunRecord {
    var statusText: String {
        if errorMessage != nil { return L10n.text("失败") }
        return succeeded ? L10n.text("成功") : L10n.format("退出码 %d", Int(exitCode))
    }

    var logText: String { errorMessage ?? output }

    var durationText: String {
        if durationMs < 1000 { return "\(durationMs) ms" }
        return (Double(durationMs) / 1000).formatted(.number.precision(.fractionLength(2))) + " s"
    }
}

extension LauncherModel {
    var selectedRun: ScriptRunRecord? {
        guard filter == .scriptHistory, scriptHistoryRows.indices.contains(selection) else { return nil }
        return scriptHistoryRows[selection]
    }

    var selectedRunScript: ScriptCommand? {
        guard let record = selectedRun else { return nil }
        return app.scriptCommands.first { $0.id == record.scriptID && $0.isEnabled }
    }

    var scriptRunOperations: [ScriptRunOperation] {
        ScriptRunOperation.allCases.filter {
            switch $0 {
            case .rerun, .edit: selectedRunScript != nil
            case .copy: selectedRun?.logText.isEmpty == false
            case .delete, .clear: true
            }
        }
    }

    func observeScriptHistory() async {
        do {
            for await records in try await app.store.scriptRunHistory.snapshots() {
                guard !Task.isCancelled, filter == .scriptHistory else { return }
                scriptHistoryRecords = records
                searchScriptHistory()
            }
        } catch { showToast(error.localizedDescription, kind: .error) }
    }

    func searchScriptHistory() {
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        let query = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        scriptHistoryRows = scriptHistoryRecords.filter {
            query.isEmpty || $0.scriptTitle.localizedStandardContains(query)
                || $0.argument?.localizedStandardContains(query) == true || $0.logText.localizedStandardContains(query)
        }
        direct = scriptHistoryRows.map {
            SearchResult(source: .keyword, target: TargetRef(kind: "script-run", identifier: $0.id.uuidString),
                         title: $0.scriptTitle, actions: [.open], score: 100)
        }
        publish()
    }

    func performScriptRunOperation(_ operation: ScriptRunOperation) {
        closeActionsMenu()
        guard let record = selectedRun else { return }
        switch operation {
        case .rerun, .edit:
            guard let script = selectedRunScript else { showToast(L10n.text("原脚本已删除"), kind: .warning); return }
            if operation == .edit {
                activeForm = .script(ScriptForm(app: app, editing: script, direct: false))
                return
            }
            let revision = inputRevision
            scriptActivity.start(script, argument: record.argument, in: app.store) { [weak self] run in
                guard let self, filter == .scriptHistory, inputRevision == revision else { return }
                if let error = run.persistenceError { showToast(error, kind: .error); return }
                // A changed script can produce output that no longer matches the old search.
                if !filterText.isEmpty { inputText = "" }
                selection = 0
            }
        case .copy:
            guard !record.logText.isEmpty else { return }
            let copied = resultCopier(record.logText)
            showToast(copied ? L10n.text("复制成功") : L10n.text("复制失败，请重试"), kind: copied ? .success : .error)
        case .delete, .clear:
            Task {
                do {
                    if operation == .clear { try await app.store.scriptRunHistory.clear() }
                    else { try await app.store.scriptRunHistory.delete(record.id) }
                } catch { showToast(error.localizedDescription, kind: .error) }
            }
        }
    }
}

struct ScriptRunHistoryBrowser: View {
    @Bindable var model: LauncherModel

    private struct Row: PluginListRow {
        let record: ScriptRunRecord
        var id: String { record.id.uuidString }
        var listIcon: PluginIcon? { nil }
        var listTitle: String { record.scriptTitle }
        var listGroup: String? { nil }
        var listSubtitle: String? {
            record.startedAt.formatted(date: Calendar.current.isDateInToday(record.startedAt) ? .omitted : .numeric,
                                       time: .shortened)
        }
    }

    var body: some View {
        Group {
            if model.scriptHistoryRows.isEmpty {
                VStack(spacing: 14) {
                    Image(mingCute: "brackets-angle", size: 42).foregroundStyle(ThemeColor.kIconSubtle)
                    Text(model.inputText.isEmpty ? L10n.text("暂无脚本运行历史") : L10n.text("无匹配的运行记录"))
                        .font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtle)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, LauncherLayout.actionBarHeight)
            } else {
                LauncherListDetail {
                    PluginList(selection: $model.selection, query: model.inputText, submit: { model.submit(.executeSelection) },
                               rows: model.scriptHistoryRows.map(Row.init),
                               iconBox: { $0.record.succeeded ? ScriptLauncherDomain.listGlyph : "octagon.exclamationmark" },
                               failed: { !$0.record.succeeded }) { row in
                        ForEach(ScriptRunOperation.allCases, id: \.self) { operation in
                            let missing = !model.app.scriptCommands.contains { $0.id == row.record.scriptID }
                            Button {
                                guard let index = model.scriptHistoryRows.firstIndex(where: { $0.id == row.record.id }) else { return }
                                model.selection = index
                                model.performScriptRunOperation(operation)
                            } label: { Text(operation.action().localizedTitle) }
                            .disabled((missing && (operation == .edit || operation == .rerun))
                                      || (operation == .copy && row.record.logText.isEmpty))
                        }
                    }
                } detail: {
                    if let record = model.selectedRun {
                        ScriptRunDetail(record: record, deleted: model.selectedRunScript == nil).id(record.id)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
        .task { await model.observeScriptHistory() }
    }
}

struct ScriptRunDetail: View {
    let record: ScriptRunRecord
    let deleted: Bool

    var body: some View {
        PreviewDetailPane {
            LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
                VStack(alignment: .leading, spacing: 8) {
                    if !record.succeeded {
                        Text(record.statusText).foregroundStyle(ThemeColor.kTextNegative)
                    }
                    if record.succeeded && record.logText.isEmpty {
                        Text(L10n.text("执行成功，无终端输出")).foregroundStyle(ThemeColor.kTextSubtle)
                    } else {
                        Text(verbatim: record.logText).foregroundStyle(ThemeColor.kText)
                    }
                }
                .font(.system(size: 13, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, GlassWindowLayout.contentInset)
            }
        } metadata: {
            VStack(spacing: 10) {
                field(L10n.text("脚本"), record.scriptTitle, deleted: deleted)
                if let argument = record.argument { field(L10n.text("参数"), argument) }
                field(L10n.text("状态"), record.statusText, failed: !record.succeeded)
                field(L10n.text("耗时"), record.durationText)
                field(L10n.text("时间"), record.startedAt.formatted(date: .abbreviated, time: .standard))
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
        }
        .padding(.bottom, LauncherLayout.actionBarHeight)
    }

    private func field(_ label: String, _ value: String, failed: Bool = false, deleted: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(ThemeColor.kTextSubtle).fixedSize()
            Spacer(minLength: 4)
            Text(verbatim: value).monospaced().foregroundStyle(failed ? ThemeColor.kTextNegative : ThemeColor.kText)
                .multilineTextAlignment(.trailing).textSelection(.enabled)
            if deleted { Text(L10n.text("已删除")).foregroundStyle(ThemeColor.kTextSubtlest) }
        }
        .font(.system(size: 13))
    }
}
