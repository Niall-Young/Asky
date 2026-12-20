import AppKit
import Contracts
import Foundation
import LocalStore
import Observation
import ToolService

/// Manages multi-note state, lazy creation, debounced persistence, search, and editing session
/// for the built-in Notepad. Shared by the floating Notepad panel and Settings view.
@MainActor @Observable
final class NotepadModel {
    let store: NotepadStore

    private(set) var notes: [NoteItem] = []
    private(set) var selectedNoteID: String?
    var draftText: String = ""
    var isPreviewMode: Bool = false
    var isNoteListOpen: Bool = false
    var searchQuery: String = "" {
        didSet {
            if searchQuery != oldValue {
                listSelectionIndex = 0
            }
        }
    }
    var listSelectionIndex: Int = 0
    private(set) var showingPostDeleteEmptyState: Bool = false

    /// Incremented whenever the active document changes programmatically so the editor
    /// replaces its text, resets selection to the start, and resets scroll position.
    private(set) var editorDocumentNonce: UInt64 = 0
    private(set) var editorFocusNonce: UInt64 = 0
    private(set) var searchFocusNonce: UInt64 = 0
    private(set) var pendingFormatAction: (nonce: UInt64, action: NotepadMarkdownAction)?
    var isConfirmingDelete: Bool = false

    @ObservationIgnored private var activeDeleteAlert: NSAlert?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var frameSaveTask: Task<Void, Never>?
    @ObservationIgnored private var dirtyNoteID: String?
    @ObservationIgnored private var dirtyContent: String?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    private static let saveDebounceNanoseconds: UInt64 = 250_000_000
    private static let frameDebounceNanoseconds: UInt64 = 250_000_000

    init(store: LocalStore) {
        self.store = NotepadStore(store: store)
        let state = self.store.loadState()
        self.notes = state.notes
        self.selectedNoteID = state.lastSelectedNoteID.flatMap { id in
            state.notes.contains(where: { $0.id == id }) ? id : nil
        } ?? state.notes.first?.id
        if let active = selectedNote {
            self.draftText = active.content
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingSave()
            }
        }
    }

    isolated deinit {
        saveTask?.cancel()
        frameSaveTask?.cancel()
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
    }

    var noteCount: Int { notes.count }

    var selectedNote: NoteItem? {
        guard let selectedNoteID else { return nil }
        return notes.first { $0.id == selectedNoteID }
    }

    var filteredNotes: [NoteItem] {
        NotepadStore.search(searchQuery, in: notes)
    }

    var activeNoteTitle: String {
        if showingPostDeleteEmptyState {
            return L10n.text("记事本")
        }
        if let selectedNote {
            return selectedNote.derivedTitle ?? L10n.text("空白笔记", table: .notepad)
        }
        if !draftText.isEmpty {
            return NoteItem(content: draftText).derivedTitle ?? L10n.text("空白笔记", table: .notepad)
        }
        return L10n.text("新建笔记")
    }

    var characterCount: Int {
        draftText.count
    }

    // MARK: - Window Session Transitions

    func prepareForShow() {
        flushPendingSave()
        let state = store.loadState()
        notes = state.notes
        isNoteListOpen = false
        searchQuery = ""
        isPreviewMode = false
        showingPostDeleteEmptyState = false

        if notes.isEmpty {
            selectedNoteID = nil
            draftText = ""
        } else {
            let restoredID = state.lastSelectedNoteID.flatMap { id in
                notes.contains(where: { $0.id == id }) ? id : nil
            } ?? notes.first?.id
            selectedNoteID = restoredID
            draftText = selectedNote?.content ?? ""
        }
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
    }

    func prepareForNewNote() {
        flushPendingSave()
        selectedNoteID = nil
        draftText = ""
        isPreviewMode = false
        isNoteListOpen = false
        searchQuery = ""
        showingPostDeleteEmptyState = false
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
    }

    func prepareForSearch() {
        flushPendingSave()
        let state = store.loadState()
        notes = state.notes
        if selectedNoteID == nil || !notes.contains(where: { $0.id == selectedNoteID }) {
            let restoredID = state.lastSelectedNoteID.flatMap { id in
                notes.contains(where: { $0.id == id }) ? id : nil
            } ?? notes.first?.id
            selectedNoteID = restoredID
            draftText = selectedNote?.content ?? ""
            showingPostDeleteEmptyState = false
            editorDocumentNonce &+= 1
        }
        openNoteList()
    }

    func handleWindowWillHide() {
        flushPendingSave()
        frameSaveTask?.cancel()
        frameSaveTask = nil
        isNoteListOpen = false
        searchQuery = ""
    }

    // MARK: - Editing & Debounced Persistence

    func userDidEditText(_ newText: String) {
        guard newText != draftText else { return }
        draftText = newText
        showingPostDeleteEmptyState = false

        // Lazy creation on first non-empty input: never persist empty notes when opened with 0 notes.
        if selectedNoteID == nil {
            guard !newText.isEmpty else { return }
            do {
                let created = try store.createNote(content: newText)
                selectedNoteID = created.id
                notes = store.notes()
                dirtyNoteID = nil
                dirtyContent = nil
                saveTask?.cancel()
                saveTask = nil
            } catch {
                NSLog("Notepad createNote failed: %@", error.localizedDescription)
            }
            return
        }

        guard let id = selectedNoteID else { return }
        if let index = notes.firstIndex(where: { $0.id == id }) {
            notes[index].content = newText
            notes[index].updatedAt = Date()
        }
        dirtyNoteID = id
        dirtyContent = newText
        scheduleDebouncedSave()
    }

    private func scheduleDebouncedSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.saveDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.flushPendingSave()
        }
    }

    func flushPendingSave() {
        saveTask?.cancel()
        saveTask = nil
        guard let id = dirtyNoteID, let content = dirtyContent else { return }
        dirtyNoteID = nil
        dirtyContent = nil
        do {
            _ = try store.updateNote(id: id, content: content)
            notes = store.notes()
        } catch {
            NSLog("Notepad updateNote failed: %@", error.localizedDescription)
        }
    }

    // MARK: - Navigation, Search, Preview & Formatting

    func selectNote(id: String) {
        flushPendingSave()
        guard let note = notes.first(where: { $0.id == id }) else { return }
        selectedNoteID = note.id
        do {
            try store.setLastSelectedNoteID(note.id)
        } catch {
            NSLog("Notepad setLastSelectedNoteID failed: %@", error.localizedDescription)
        }
        draftText = note.content
        showingPostDeleteEmptyState = false
        isNoteListOpen = false
        searchQuery = ""
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
    }

    func openNoteList() {
        flushPendingSave()
        searchQuery = ""
        isNoteListOpen = true
        let list = filteredNotes
        if let selectedNoteID, let index = list.firstIndex(where: { $0.id == selectedNoteID }) {
            listSelectionIndex = index
        } else {
            listSelectionIndex = 0
        }
        searchFocusNonce &+= 1
    }

    func closeNoteList() {
        isNoteListOpen = false
        searchQuery = ""
        if !isPreviewMode && !showingPostDeleteEmptyState {
            editorFocusNonce &+= 1
        }
    }

    func toggleNoteList() {
        if isNoteListOpen {
            closeNoteList()
        } else {
            openNoteList()
        }
    }

    func moveListSelection(delta: Int) {
        let count = filteredNotes.count
        guard count > 0 else {
            listSelectionIndex = 0
            return
        }
        listSelectionIndex = min(max(0, listSelectionIndex + delta), count - 1)
    }

    func openHighlightedListNote() {
        let list = filteredNotes
        guard list.indices.contains(listSelectionIndex) else { return }
        selectNote(id: list[listSelectionIndex].id)
    }

    func togglePreviewMode() {
        guard !showingPostDeleteEmptyState else { return }
        flushPendingSave()
        isPreviewMode.toggle()
        if !isPreviewMode {
            editorFocusNonce &+= 1
        }
    }

    func requestFormat(_ action: NotepadMarkdownAction) {
        guard !isPreviewMode, !showingPostDeleteEmptyState, !isNoteListOpen else { return }
        let nextNonce = (pendingFormatAction?.nonce ?? 0) &+ 1
        pendingFormatAction = (nonce: nextNonce, action: action)
    }

    // MARK: - Deletion & Clear All

    func confirmAndDeleteNote(id: String, in window: NSWindow?) async {
        flushPendingSave()
        guard !isConfirmingDelete, let note = notes.first(where: { $0.id == id }) else { return }
        isConfirmingDelete = true
        defer {
            activeDeleteAlert = nil
            isConfirmingDelete = false
        }

        let displayTitle = note.derivedTitle ?? L10n.text("空白笔记", table: .notepad)
        let alert = AppDialog.make()
        alert.messageText = L10n.text("删除笔记", table: .notepad)
        alert.informativeText = L10n.format("确定要删除「%@」吗？此操作无法撤销", table: .notepad, displayTitle)
        alert.addButton(withTitle: L10n.text("删除")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        activeDeleteAlert = alert

        let response = await AppDialog.present(alert, for: window)
        guard response == .alertFirstButtonReturn else { return }
        performDelete(id: id)
    }

    func cancelPendingDeleteConfirmation() {
        if let alert = activeDeleteAlert {
            AppDialogPresenter.shared.dismiss(alert)
        }
    }

    func performDelete(id: String) {
        flushPendingSave()
        do {
            let wasSelected = (selectedNoteID == id || selectedNoteID == nil)
            let outcome = try store.deleteNote(id: id)
            notes = outcome.remaining
            if wasSelected {
                selectedNoteID = outcome.nextSelectedID
                if let nextID = outcome.nextSelectedID,
                   let nextNote = notes.first(where: { $0.id == nextID }) {
                    draftText = nextNote.content
                    showingPostDeleteEmptyState = false
                    editorDocumentNonce &+= 1
                    if !isNoteListOpen {
                        editorFocusNonce &+= 1
                    }
                } else {
                    draftText = ""
                    isPreviewMode = false
                    isNoteListOpen = false
                    searchQuery = ""
                    showingPostDeleteEmptyState = true
                    editorDocumentNonce &+= 1
                }
            } else if let selectedNoteID, notes.contains(where: { $0.id == selectedNoteID }) {
                try store.setLastSelectedNoteID(selectedNoteID)
            }
            let remainingFiltered = filteredNotes
            if remainingFiltered.isEmpty {
                listSelectionIndex = 0
            } else {
                listSelectionIndex = min(listSelectionIndex, remainingFiltered.count - 1)
            }
        } catch {
            NSLog("Notepad deleteNote failed: %@", error.localizedDescription)
        }
    }

    func clearAllNotes() {
        saveTask?.cancel()
        saveTask = nil
        dirtyNoteID = nil
        dirtyContent = nil
        do {
            try store.clearAllNotes()
        } catch {
            NSLog("Notepad clearAllNotes failed: %@", error.localizedDescription)
        }
        notes = []
        selectedNoteID = nil
        draftText = ""
        isPreviewMode = false
        isNoteListOpen = false
        searchQuery = ""
        listSelectionIndex = 0
        showingPostDeleteEmptyState = false
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
    }

    // MARK: - Window Frame Persistence

    func savedWindowFrame() -> NotepadWindowRect? {
        store.loadState().windowFrame
    }

    func scheduleSaveWindowFrame(_ frame: NSRect) {
        let rect = NotepadWindowRect(
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height)
        )
        frameSaveTask?.cancel()
        frameSaveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.frameDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.saveWindowFrameNow(rect)
        }
    }

    func saveWindowFrameNow(_ frame: NSRect) {
        frameSaveTask?.cancel()
        frameSaveTask = nil
        let rect = NotepadWindowRect(
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height)
        )
        saveWindowFrameNow(rect)
    }

    private func saveWindowFrameNow(_ rect: NotepadWindowRect) {
        do {
            try store.setWindowFrame(rect)
        } catch {
            NSLog("Notepad setWindowFrame failed: %@", error.localizedDescription)
        }
    }
}
