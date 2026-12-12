import Contracts
import Foundation
import ToolService

struct SnippetsLauncherDomain: LauncherDomainHandler {
    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard model.app.systemPlugins.active(.snippets), let rules = model.app.systemPlugins.snippets, !trimmedQuery.isEmpty else { return [] }
        let snippetMatches = SnippetSearch.search(trimmedQuery, in: model.app.snippets)
        return snippetMatches.prefix(rules.resultLimit).map(LauncherModel.snippetSearchResult)
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard model.app.systemPlugins.active(.snippets), result.target.kind == "snippet" else { return false }
        guard let snippet = model.app.snippets.first(where: { $0.id == result.target.identifier }) else { return true }
        model.pasteSnippet(snippet)
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard model.app.systemPlugins.active(.snippets), result.target.kind == "snippet" else { return nil }
        return LauncherAction(
            title: model.snippetPasteTarget.canPaste ? "粘贴片段" : "复制片段",
            icon: "doc.on.clipboard",
            shortcut: model.actionPreferences.shortcut(.execute).label,
            kind: .result(action)
        )
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard model.app.systemPlugins.active(.snippets), result.target.kind == "snippet" else { return nil }
        return [
            LauncherAction(
                title: "仅复制展开文本",
                icon: "doc.on.clipboard",
                shortcut: LauncherModel.copySnippetShortcut.label,
                kind: .copySnippet(result.target.identifier)
            ),
            LauncherAction(
                title: "编辑文本片段",
                icon: "pencil",
                shortcut: nil,
                kind: .editSnippet(result.target.identifier)
            ),
        ]
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        guard model.app.systemPlugins.active(.snippets), let rules = model.app.systemPlugins.snippets else { return false }
        switch action.kind {
        case .copySnippet(let id):
            guard let snippet = model.app.snippets.first(where: { $0.id == id }) else { return true }
            _ = SnippetPasteAction.copyOnly(snippet, allSnippets: model.app.snippets, formats: rules.formats)
            model.onHide()
            return true
        case .editSnippet(let id):
            model.onHide()
            model.app.openSettings(.extensionModule(.snippets, highlightID: "snippet-\(id)"))
            return true
        default:
            return false
        }
    }
}

extension LauncherModel {
    func capturePasteTarget(_ target: ClipboardPasteTarget) {
        snippetPasteTarget = target
    }

    func searchSnippets() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.systemPlugins.active(.snippets) else { setFilter(.all, query: ""); return }
        let matches = SnippetSearch.search(inputText, in: app.snippets)
        direct = matches.map(Self.snippetSearchResult)
        if direct.isEmpty {
            status = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? L10n.text("暂无文本片段", table: .launcher)
                : L10n.text("没有匹配的文本片段", table: .launcher)
        } else {
            status = nil
        }
        publish()
    }

    var selectedSnippet: Snippet? {
        guard app.systemPlugins.active(.snippets), let result = selectedActionResult, result.target.kind == "snippet" else { return nil }
        return app.snippets.first { $0.id == result.target.identifier }
    }

    var selectedSnippetPreview: String? {
        guard let snippet = selectedSnippet, let rules = app.systemPlugins.snippets else { return nil }
        return SnippetPasteAction.render(snippet, allSnippets: app.snippets, formats: rules.formats).text
    }

    static func snippetSearchResult(_ match: SnippetSearch.RankedMatch) -> SearchResult {
        SearchResult(
            source: .keyword,
            target: TargetRef(kind: "snippet", identifier: match.snippet.id),
            title: match.snippet.name,
            subtitle: match.snippet.previewLine,
            actions: [.open],
            score: match.score
        )
    }

    func pasteSnippet(_ snippet: Snippet) {
        guard app.systemPlugins.active(.snippets), let rules = app.systemPlugins.snippets else { return }
        let allSnippets = app.snippets
        let target = snippetPasteTarget
        let prepared = target.prepare()
        if prepared == .posted {
            onWillHide()
            onHide()
            Task { @MainActor in
                let outcome = await SnippetPasteAction.paste(snippet, allSnippets: allSnippets, formats: rules.formats, into: target)
                if outcome != .posted {
                    _ = SnippetPasteAction.copyOnly(snippet, allSnippets: allSnippets, formats: rules.formats)
                }
            }
        } else {
            _ = SnippetPasteAction.copyOnly(snippet, allSnippets: allSnippets, formats: rules.formats)
            if prepared == .accessibilityRequired {
                showToast(L10n.text("需要辅助功能权限，已复制片段", table: .launcher))
            } else {
                showToast(L10n.text("已复制片段", table: .launcher))
            }
        }
    }
}
