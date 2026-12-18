import AppKit
import Carbon.HIToolbox
import Contracts
import LocalStore
import ToolService

enum SnippetCommand: String, CaseIterable {
    case search = "snippets"
    case create = "snippet-create"
    case manage = "snippet-manage"

    var entry: (String, String, String) {
        switch self {
        case .search: (rawValue, "搜索文本片段", "sn")
        case .create: (rawValue, "新建文本片段", "snc")
        case .manage: (rawValue, "管理文本片段", "snm")
        }
    }

    func matchesAlias(_ query: String) -> Bool {
        guard query.count >= 2 else { return false }
        let lowercased = query.lowercased()
        if lowercased.count >= 3 && "snippets".hasPrefix(lowercased) { return true }
        let aliases: [String] = switch self {
        case .search: ["搜索片段", "Search Snippets"]
        case .create: ["新建片段", "创建片段", "创建文本片段", "Create Snippet", "New Snippet", L10n.text("新建片段", table: .snippets)]
        case .manage: ["管理片段", "Manage Snippets"]
        }
        return aliases.contains { $0.lowercased().hasPrefix(lowercased) }
    }
}

enum SnippetOperation: String, CaseIterable {
    case copy, edit, create, delete

    var shortcut: LauncherActionShortcut {
        switch self {
        case .copy: .init(code: UInt32(kVK_Return), modifiers: UInt32(cmdKey), label: "⌘ ↵")
        case .edit: .init(code: UInt32(kVK_ANSI_E), modifiers: UInt32(cmdKey), label: "⌘ E")
        case .create: .init(code: UInt32(kVK_ANSI_N), modifiers: UInt32(cmdKey), label: "⌘ N")
        case .delete: .init(code: UInt32(kVK_ANSI_X), modifiers: UInt32(controlKey), label: "⌃ X")
        }
    }

    var action: LauncherAction { action(chord: nil) }
    func action(chord: String?) -> LauncherAction {
        let (title, icon): (String, String) = switch self {
        case .copy: ("仅复制展开文本", "copy")
        case .edit: ("编辑片段", "edit-3")
        case .create: ("新建片段", "plus")
        case .delete: ("删除片段", "trash")
        }
        return LauncherAction(title: title, icon: icon, shortcut: chord.map(PluginShortcut.label) ?? shortcut.label,
                              kind: .snippet(self), table: self == .copy ? .launcher : .snippets)
    }
}

struct SnippetsLauncherDomain: LauncherDomainHandler {
    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard model.app.systemPlugins.active(.snippets), let rules = model.app.systemPlugins.snippets, !trimmedQuery.isEmpty else { return [] }
        return SnippetSearch.search(trimmedQuery, in: model.app.snippets, searchFields: rules.interface?.searchFields ?? [])
            .prefix(rules.resultLimit).map(LauncherModel.snippetSearchResult)
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard model.app.systemPlugins.active(.snippets), result.target.kind == "snippet" else { return false }
        if let snippet = model.app.snippets.first(where: { $0.id == result.target.identifier && $0.enabled }) {
            model.runSnippet(snippet)
        }
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard model.app.systemPlugins.active(.snippets) else { return nil }
        let shortcut = model.actionPreferences.shortcut(.execute).label
        guard result.target.kind == "snippet" else { return nil }
        let canPaste = model.snippetPasteTarget.canPaste
        let icon = canPaste ? "paste" : "copy"
        let actionIcon: LauncherActionIcon = if canPaste, let appIcon = model.snippetPasteTarget.destination?.icon {
            .appImage(appIcon, fallback: "paste")
        } else {
            .mingCute(icon)
        }
        return LauncherAction(title: canPaste ? "粘贴片段" : "复制片段",
                              icon: icon, actionIcon: actionIcon, shortcut: shortcut, kind: .result(action))
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard model.selectedSnippet != nil else { return nil }
        return model.snippetOperations.map { $0.action(chord: model.app.systemPlugins.snippets?.interface?.shortcuts?[$0.rawValue]) }
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        guard case .snippet(let operation) = action.kind else { return false }
        model.performSnippetOperation(operation)
        return true
    }
}

extension AppModel {
    func showsSnippetField(_ condition: String?) -> Bool {
        guard let condition else { return true }
        let field = systemPlugins.snippets?.interface?.settingsFields?.first { $0.id == condition }
        return (preferences.snippetLayoutSettings[condition] ?? field?.defaultValue) == "true"
    }

    func snippetContext(_ snippet: Snippet, library: [Snippet], target: ClipboardPasteTarget = .unavailable) -> SnippetRenderContext {
        var context = SnippetRenderContext(formats: systemPlugins.snippets?.formats ?? [:])
        // Resolve dependencies through the renderer so unrelated snippets cannot trigger AX or history reads.
        let inputs = SnippetRenderer.render(snippet, allSnippets: library, context: context)
        if inputs.readsSelection { context.selection = target.selectedText() }
        if inputs.readsClipboard || !inputs.historyOffsets.isEmpty {
            let current = ClipboardAccess.currentPlainText()
            context.clipboardText = { current }
            if !inputs.historyOffsets.isEmpty {
                let store = clipboardStore
                let latest = store.textClip(at: 0)
                let skip = latest == current ? 1 : 0
                for offset in inputs.historyOffsets {
                    let index = offset - 1 + skip
                    context.history[offset] = index == 0 ? latest : store.textClip(at: index)
                }
            }
        }
        return context
    }

    func confirmSnippetDeletion(_ snippet: Snippet, in window: NSWindow?) async -> Bool {
        let alert = AppDialog.make()
        alert.messageText = L10n.text("删除片段", table: .snippets)
        alert.informativeText = snippet.name
        alert.addButton(withTitle: L10n.text("删除")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        guard let window, await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
              snippets.contains(snippet) else { return false }
        deleteSnippet(id: snippet.id)
        return true
    }
}

extension LauncherModel {
    func capturePasteTarget(_ target: ClipboardPasteTarget) { snippetPasteTarget = target }

    var snippetOperations: [SnippetOperation] {
        app.systemPlugins.snippets?.interface?.actions.compactMap(SnippetOperation.init(rawValue:)) ?? SnippetOperation.allCases
    }

    func manageSnippets() {
        onHide()
        app.openSettings(.extensionModule(.snippets))
    }

    func searchSnippets() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.systemPlugins.active(.snippets) else { setFilter(.all, query: ""); return }
        let matches = SnippetSearch.search(inputText, in: app.snippets, searchFields: app.systemPlugins.snippets?.interface?.searchFields ?? [])
        snippetRows = matches.map(\.snippet)
        direct = matches.map(Self.snippetSearchResult)
        publish()
    }

    var selectedSnippet: Snippet? {
        guard let result = selectedActionResult, result.target.kind == "snippet", app.systemPlugins.active(.snippets) else { return nil }
        if filter == .snippets, snippetRows.indices.contains(selection) { return snippetRows[selection] }
        return app.snippets.first { $0.id == result.target.identifier }
    }

    var selectedSnippetPreview: String? { selectedSnippet?.content }

    static func snippetSearchResult(_ match: SnippetSearch.RankedMatch) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: "snippet", identifier: match.snippet.id),
                     title: match.snippet.name, subtitle: match.snippet.previewLine, actions: [.open], score: match.score)
    }

    func refreshSnippets(select id: String?) {
        let previous = selection
        update()
        if filter == .snippets {
            selection = snippetRows.firstIndex { $0.id == id } ?? min(previous, max(0, snippetRows.count - 1))
        }
    }

    func performSnippetOperation(_ operation: SnippetOperation) {
        closeActionsMenu()
        guard app.systemPlugins.active(.snippets) else { return }
        if operation == .create { editSnippet(nil); return }
        guard let snippet = selectedSnippet, app.snippets.contains(snippet) else { return }
        switch operation {
        case .copy: runSnippet(snippet, copy: true)
        case .edit: editSnippet(snippet)
        case .delete:
            guard !isConfirmingAction else { return }
            isConfirmingAction = true
            let revision = inputRevision
            let window = NSApp.keyWindow
            Task { @MainActor in
                defer { isConfirmingAction = false }
                guard isCurrentAction(revision) else { return }
                if await app.confirmSnippetDeletion(snippet, in: window), isCurrentAction(revision), window?.isVisible == true {
                    refreshSnippets(select: nil)
                    showToast(L10n.text("已删除文本片段", table: .snippets), kind: .success)
                }
            }
        case .create: break
        }
    }

    func editSnippet(_ snippet: Snippet?, text: String = "", direct: Bool = false) {
        closeActionsMenu()
        snippetForm = SnippetForm(draft: snippet ?? Snippet(name: "", content: text), original: snippet, direct: direct)
    }

    func runSnippet(_ snippet: Snippet, copy: Bool = false, direct: Bool = false) {
        let library = app.snippets
        let target = snippetPasteTarget
        let context = app.snippetContext(snippet, library: library, target: target)
        let result = SnippetRenderer.render(snippet, allSnippets: library, context: context)
        if result.missingArguments.isEmpty {
            deliver(result, to: target, copy: copy)
        } else {
            snippetForm = SnippetForm(name: snippet.name, arguments: result.missingArguments, direct: direct) { [weak self] values in
                var filled = context
                filled.arguments = values
                self?.deliver(SnippetRenderer.render(snippet, allSnippets: library, context: filled), to: target, copy: copy)
            }
        }
    }

    func deliver(_ rendered: SnippetRenderResult, to target: ClipboardPasteTarget, copy: Bool) {
        if copy {
            _ = ClipboardAccess.copyText(rendered.text)
            onHide()
            showToast(L10n.text("已复制片段", table: .launcher), kind: .success)
            return
        }
        let prepared = target.prepare()
        if prepared == .posted {
            onWillHide()
            onHide()
            Task { @MainActor in
                if await SnippetPasteAction.paste(rendered, into: target) != .posted {
                    _ = ClipboardAccess.copyText(rendered.text)
                    WindowRoomHUD.shared.show(L10n.text("已复制片段", table: .launcher), kind: .warning)
                }
            }
        } else {
            _ = ClipboardAccess.copyText(rendered.text)
            let requiresPermission = prepared == .accessibilityRequired
            onHide()
            showToast(L10n.text(requiresPermission ? "需要辅助功能权限，已复制片段" : "已复制片段", table: .launcher),
                      kind: requiresPermission ? .warning : .success)
        }
    }
}
