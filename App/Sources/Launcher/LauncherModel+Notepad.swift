import AppKit
import Carbon.HIToolbox
import Contracts
import Foundation
import LocalStore
import Router
import ToolService

/// Built-in Launcher commands for the Notepad feature.
enum NotepadCommand: String, CaseIterable, Sendable {
    case open = "notepad"
    case create = "notepad-create"
    case search = "notepad-search"

    var entry: (String, String, String) {
        switch self {
        case .open: (rawValue, "记事本", "note")
        case .create: (rawValue, "新建笔记", "nc")
        case .search: (rawValue, "搜索笔记", "ns")
        }
    }

    func matchesAlias(_ query: String) -> Bool {
        let aliases: [String] = switch self {
        case .open:
            ["note", "notes", "notepad", "记事本", "笔记", "便签"]
        case .create:
            ["新建笔记", "创建笔记", "new note", "create note", "notes", "notepad"]
        case .search:
            ["搜索笔记", "查找笔记", "search notes", "find note", "notepad"]
        }
        return BuiltInCommandMatcher.matches(query: query, in: aliases)
    }
}

enum NotepadSearchGroup: Equatable, Sendable {
    case pinned
    case today
    case yesterday
    case thisWeek
    case thisMonth
    case earlier

    @MainActor var title: String {
        switch self {
        case .pinned: L10n.text("置顶", table: .notepad)
        case .today: L10n.text("今天", table: .notepad)
        case .yesterday: L10n.text("昨天", table: .notepad)
        case .thisWeek: L10n.text("本周", table: .notepad)
        case .thisMonth: L10n.text("本月", table: .notepad)
        case .earlier: L10n.text("更早", table: .notepad)
        }
    }

    static func group(for note: NoteItem, now: Date = Date(), calendar: Calendar = .current) -> Self {
        if note.isPinned { return .pinned }
        let date = note.updatedAt
        if calendar.isDateInToday(date) { return .today }
        if calendar.isDateInYesterday(date) { return .yesterday }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return .thisWeek }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return .thisMonth }
        return .earlier
    }
}

enum NotepadSearchOperation: String, CaseIterable {
    case create, pin, copyMarkdown, copyText, copyLink, addToChat, delete

    var shortcut: LauncherActionShortcut {
        switch self {
        case .create: .init(code: UInt32(kVK_ANSI_N), modifiers: UInt32(cmdKey), label: "⌘ N")
        case .pin: .init(code: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | shiftKey), label: "⇧⌘ P")
        case .copyMarkdown: .init(code: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey), label: "⇧⌘ C")
        case .copyText: .init(code: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey | optionKey), label: "⌥⌘ T")
        case .copyLink: .init(code: UInt32(kVK_ANSI_D), modifiers: UInt32(cmdKey | shiftKey), label: "⇧⌘ D")
        case .addToChat: .init(code: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey), label: "⌘ J")
        case .delete: .init(code: UInt32(kVK_ANSI_X), modifiers: UInt32(controlKey), label: "⌃ X")
        }
    }

    func action(pinned: Bool, primary: Bool = false, executeShortcut: String? = nil) -> LauncherAction {
        let title: String
        let icon: String
        let table: AppStringsTable
        let group: LauncherActionGroup
        switch self {
        case .create:
            title = "新建笔记"; icon = "plus"; table = .localizable; group = .primary
        case .pin:
            title = pinned ? "取消置顶" : "置顶笔记"; icon = "pin"
            table = pinned ? .localizable : .notepad; group = .primary
        case .copyMarkdown:
            title = "复制 Markdown"; icon = "doc.on.clipboard"; table = .notepad; group = .copy
        case .copyText:
            title = "复制纯文本"; icon = "doc.text"; table = .notepad; group = .copy
        case .copyLink:
            title = "复制笔记链接"; icon = "link"; table = .notepad; group = .copy
        case .addToChat:
            title = "添加到 AI 对话"; icon = "sparkles"; table = .notepad; group = .configure
        case .delete:
            title = "删除笔记"; icon = "trash"; table = .notepad; group = .destructive
        }
        return LauncherAction(
            title: title,
            icon: icon,
            actionIcon: self == .create ? .command(.notepadCreate) : .glyph(icon),
            shortcut: primary ? (executeShortcut ?? shortcut.label) : shortcut.label,
            kind: .notepad(self),
            table: table,
            group: group
        )
    }
}

struct NotepadLauncherDomain: LauncherDomainHandler {
    static let targetKind = "notepad-note"

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard model.app.preferences.notepadEnabled, result.target.kind == Self.targetKind else { return false }
        model.openNotepadNote(id: result.target.identifier)
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard model.app.preferences.notepadEnabled, result.target.kind == Self.targetKind else { return nil }
        return LauncherAction(
            title: "打开笔记",
            icon: "arrow.up.right",
            actionIcon: .command(.notepad),
            shortcut: model.actionPreferences.shortcut(.execute).label,
            kind: .result(action),
            table: .notepad
        )
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard result.target.kind == Self.targetKind, let note = model.selectedNotepadNote else { return nil }
        return model.notepadSearchOperations(for: note).map { $0.action(pinned: note.isPinned) }
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        guard case .notepad(let operation) = action.kind else { return false }
        model.performNotepadSearchOperation(operation)
        return true
    }
}

extension LauncherModel {
    func searchNotes() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.preferences.notepadEnabled else { setFilter(.all, query: ""); return }
        app.notepadModel.flushPendingSave()
        let matches = NotepadStore.search(inputText, in: app.notepadModel.notes)
        notepadSearchRows = matches
        direct = matches.map(Self.notepadSearchResult)
        publish()
    }

    var selectedNotepadNote: NoteItem? {
        guard filter == .notepadSearch, app.preferences.notepadEnabled else { return nil }
        if notepadSearchRows.indices.contains(selection) {
            return notepadSearchRows[selection]
        }
        guard let result = selectedActionResult, result.target.kind == NotepadLauncherDomain.targetKind else { return nil }
        return app.notepadModel.notes.first { $0.id == result.target.identifier }
    }

    func notepadSearchOperations(for note: NoteItem) -> [NotepadSearchOperation] {
        var operations: [NotepadSearchOperation] = [.create, .pin]
        if !note.content.isEmpty {
            operations += [.copyMarkdown, .copyText]
        }
        operations.append(.copyLink)
        if !note.content.isEmpty {
            operations.append(.addToChat)
        }
        operations.append(.delete)
        return operations
    }

    func openNotepadNote(id: String) {
        guard app.preferences.notepadEnabled,
              app.notepadModel.notes.contains(where: { $0.id == id }) else { return }
        onHide()
        onOpenNotepadNote?(id)
    }

    func performNotepadSearchOperation(_ operation: NotepadSearchOperation) {
        guard app.preferences.notepadEnabled else { return }
        if operation == .create {
            onHide()
            onOpenNotepad?(.create)
            return
        }
        guard let note = selectedNotepadNote else { return }
        switch operation {
        case .create:
            break
        case .pin:
            app.notepadModel.togglePin(id: note.id)
            app.notepadModel.flushPendingSave()
            refreshNotepadSearch(select: note.id)
        case .copyMarkdown:
            guard !note.content.isEmpty else { return }
            if transientCopier(note.content) {
                onHide()
                showToast(L10n.text("已复制"), kind: .success)
            }
        case .copyText:
            guard !note.content.isEmpty else { return }
            let plain = NotepadMarkdown.plainText(note.content)
            if transientCopier(plain) {
                onHide()
                showToast(L10n.text("已复制"), kind: .success)
            }
        case .copyLink:
            guard let url = AskyURLRoute.noteURL(id: note.id) else { return }
            if transientCopier(url.absoluteString) {
                onHide()
                showToast(L10n.text("已复制链接"), kind: .success)
            }
        case .addToChat:
            guard !note.content.isEmpty else { return }
            onHide()
            if let handler = app.notepadModel.onAddToChat {
                handler(note.content)
            } else {
                onAskAI(note.content)
            }
        case .delete:
            let noteID = note.id
            let window = NSApp.keyWindow as? LauncherPanel
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConfirmingAction = true
                defer { self.isConfirmingAction = false }
                let previousSelection = self.selection
                await self.app.notepadModel.confirmAndDeleteNote(id: noteID, in: window)
                if !self.app.notepadModel.notes.contains(where: { $0.id == noteID }) {
                    self.refreshNotepadSearch(select: nil, fallbackSelection: previousSelection)
                }
            }
        }
    }

    func refreshNotepadSearch(select id: String?, fallbackSelection: Int? = nil) {
        let previous = fallbackSelection ?? selection
        update()
        if filter == .notepadSearch {
            selection = id.flatMap { targetID in notepadSearchRows.firstIndex { $0.id == targetID } }
                ?? min(previous, max(0, notepadSearchRows.count - 1))
        }
    }

    static func notepadSearchResult(_ note: NoteItem) -> SearchResult {
        SearchResult(
            source: .keyword,
            target: TargetRef(kind: NotepadLauncherDomain.targetKind, identifier: note.id),
            title: NotepadMarkdown.title(of: note),
            subtitle: note.derivedExcerpt,
            actions: [.open],
            score: 100
        )
    }
}
