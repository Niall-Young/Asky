import Contracts
import Foundation
import ToolService

struct QuickActionsLauncherDomain: LauncherDomainHandler {
    func rootSearchResults(for query: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        let settings = model.app.preferences.quickActions
        guard settings.enabled, !query.isEmpty else { return [] }
        let group = L10n.text("快速操作", table: .quickActions)
        let showAll = group.hasPrefix(query) || ["快捷 AI", "快捷AI", "AI", "quick actions"].contains { $0.caseInsensitiveCompare(query) == .orderedSame }
        return settings.actions.compactMap { item in
            guard item.enabled, item.isValid else { return nil }
            let exact = [item.title, item.alias].contains { $0.caseInsensitiveCompare(query) == .orderedSame }
            guard exact || showAll || item.title.localizedStandardContains(query)
                    || item.alias.localizedStandardContains(query)
                    || PinyinMatcher.matchesCommandName(query, in: item.title) else { return nil }
            return SearchResult(source: .keyword, target: TargetRef(kind: "quick-action", identifier: item.id),
                                title: item.title, subtitle: group, actions: [.open], score: exact ? 1000 : 75)
        }
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard result.target.kind == "quick-action", action == .open else { return false }
        model.runQuickAction(id: result.target.identifier, target: model.snippetPasteTarget)
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard result.target.kind == "quick-action",
              let item = model.app.preferences.quickActions.active(result.target.identifier) else { return nil }
        return LauncherAction(title: item.replacesSelection ? "替换" : "预览", icon: "sparkles",
                              actionIcon: .command(.quickAction(QuickAction.Preset(rawValue: result.target.identifier))),
                              shortcut: model.actionPreferences.shortcut(.execute).label, kind: .result(action), table: item.replacesSelection ? .quickActions : .localizable)
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        result.target.kind == "quick-action" ? [] : nil
    }
}

extension LauncherModel {
    func runQuickAction(id: String, target: ClipboardPasteTarget) {
        guard let item = app.preferences.quickActions.active(id) else { return }
        onHide()
        app.quickActionRunner.run(item, target: target, app: app)
    }
}
