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
    let images: NotepadImages

    private(set) var notes: [NoteItem] = [] {
        didSet {
            notesRevision &+= 1
        }
    }
    private(set) var selectedNoteID: String?
    var draftText: String = ""
    enum Picker { case notes, actions }
    var picker: Picker?
    var isNoteListOpen: Bool { picker == .notes }
    @ObservationIgnored weak var editor: NotepadTextView?
    @ObservationIgnored var onAddToChat: ((String) -> Void)?
    @ObservationIgnored var onLocalMutation: (() -> Void)?
    private(set) var backStack: [String] = []
    private(set) var forwardStack: [String] = []
    var searchQuery: String = "" {
        didSet {
            if searchQuery != oldValue {
                listSelectionIndex = picker == .actions ? (filteredActions.firstIndex(where: { canPerform($0) }) ?? 0) : 0
            }
        }
    }
    var listSelectionIndex: Int = 0
    // Hover changes the highlight only. Explicit navigation can reveal even an unchanged index.
    private(set) var listScrollRevision: UInt64 = 0
    private(set) var showingPostDeleteEmptyState: Bool = false

    /// Incremented whenever the active document changes programmatically so the editor
    /// replaces its text, resets selection to the start, and resets scroll position.
    private(set) var editorDocumentNonce: UInt64 = 0 {
        didSet {
            revision &+= 1
            images.removeUnused(in: notes)
        }
    }
    private(set) var editorFocusNonce: UInt64 = 0
    private(set) var searchFocusNonce: UInt64 = 0
    private(set) var pendingFormatAction: (nonce: UInt64, action: NotepadMarkdownAction)?

    static let toastDuration: Duration = .seconds(2.4)
    static let errorToastDuration: Duration = .seconds(3.6)
    private(set) var toast: StatusToast?

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var frameSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPins: [String: Bool] = [:]
    @ObservationIgnored private var pendingNote: NoteItem?
    @ObservationIgnored private var pendingNoteVersion: UInt64 = 0
    @ObservationIgnored private var inFlightNoteVersion: UInt64?
    @ObservationIgnored private var lastSavedFrame: NotepadWindowRect?
    @ObservationIgnored private var notesRevision: UInt64 = 0
    @ObservationIgnored private var cachedFilterKey: (query: String, revision: UInt64)?
    @ObservationIgnored private var cachedFilteredNotes: [NoteItem] = []
    private let saveQueue = DispatchQueue(label: "app.asky.notepad.saves", qos: .utility)

    private static let saveDebounceNanoseconds: UInt64 = 1_000_000_000
    private static let frameDebounceNanoseconds: UInt64 = 250_000_000

    init(store: LocalStore) {
        self.store = NotepadStore(store: store)
        self.images = NotepadImages(root: store.root)
        let state = self.store.loadState()
        self.lastSavedFrame = state.windowFrame
        self.notes = state.notes
        self.selectedNoteID = state.lastSelectedNoteID.flatMap { id in
            state.notes.contains(where: { $0.id == id }) ? id : nil
        } ?? state.notes.first?.id
        if let active = selectedNote {
            self.draftText = active.content
        }
    }

    isolated deinit {
        toastTask?.cancel()
        saveTask?.cancel()
        frameSaveTask?.cancel()
    }

    var noteCount: Int { notes.count }

    var selectedNote: NoteItem? {
        guard let selectedNoteID else { return nil }
        return notes.first { $0.id == selectedNoteID }
    }

    var filteredNotes: [NoteItem] {
        let key = (query: searchQuery, revision: notesRevision)
        if let cached = cachedFilterKey, cached.query == key.query, cached.revision == key.revision {
            return cachedFilteredNotes
        }
        let result = NotepadStore.search(searchQuery, in: notes)
        cachedFilterKey = key
        cachedFilteredNotes = result
        return result
    }

    var activeNoteTitle: String {
        if showingPostDeleteEmptyState {
            return L10n.text("记事本")
        }
        if let selectedNote { return NotepadMarkdown.title(of: selectedNote) }
        if !draftText.isEmpty {
            return NoteItem(content: draftText).derivedTitle ?? L10n.text("空白笔记", table: .notepad)
        }
        return L10n.text("新建笔记")
    }

    // MARK: - Window Session Transitions

    // Read on the same serial queue as writes. A suspended read must never
    // replace a newer selection or text entered while the database was busy.
    @ObservationIgnored private var revision: UInt64 = 0

    private func loadAfterSaving() async -> NotepadState? {
        flushPendingSave()
        revision &+= 1
        let expected = revision
        let state = await withCheckedContinuation { continuation in
            saveQueue.async { [store] in continuation.resume(returning: store.loadState()) }
        }
        guard !Task.isCancelled, expected == revision, editor?.hasPendingEdit != true else { return nil }
        return state
    }

    func prepareForShow() async {
        guard let state = await loadAfterSaving() else { return }
        clearToast()
        lastSavedFrame = state.windowFrame
        notes = state.notes
        picker = nil
        searchQuery = ""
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
            if let restoredID { recordOpen(id: restoredID) }
        }
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
    }

    func reloadFromStore() async {
        guard let state = await loadAfterSaving() else { return }
        images.purgePreviews()
        notes = state.notes
        if let selectedNoteID, let updated = notes.first(where: { $0.id == selectedNoteID }) {
            if draftText != updated.content {
                draftText = updated.content
                editorDocumentNonce &+= 1
            }
        } else if let fallback = state.lastSelectedNoteID.flatMap({ id in notes.first(where: { $0.id == id }) }) ?? notes.first {
            selectedNoteID = fallback.id
            draftText = fallback.content
            showingPostDeleteEmptyState = false
            editorDocumentNonce &+= 1
        } else {
            selectedNoteID = nil
            draftText = ""
            editorDocumentNonce &+= 1
        }
    }

    func prepareForNewNote() {
        flushPendingSave()
        recordDeparture()
        selectedNoteID = nil
        draftText = ""
        picker = nil
        searchQuery = ""
        showingPostDeleteEmptyState = false
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
        onLocalMutation?()
    }

    func prepareForSearch() async {
        guard let state = await loadAfterSaving() else { return }
        lastSavedFrame = state.windowFrame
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
        clearToast()
        frameSaveTask?.cancel()
        frameSaveTask = nil
        picker = nil
        searchQuery = ""
    }

    // MARK: - Editing & Debounced Persistence

    func userDidEditText(_ newText: String) {
        guard newText != draftText else { return }
        revision &+= 1
        images.trackReferences(in: draftText)
        draftText = newText
        showingPostDeleteEmptyState = false

        // Lazy creation on first non-empty input: never persist empty notes when opened with 0 notes.
        if selectedNoteID == nil {
            guard !newText.isEmpty else { return }
            do {
                let created = try store.createNote(content: newText)
                forwardStack.removeAll()
                selectedNoteID = created.id
                // Older queued saves also select their note. Restore creation order.
                saveQueue.async { [store] in try? store.setLastSelectedNoteID(created.id) }
                notes.insert(created, at: notes.firstIndex(where: { !$0.isPinned }) ?? notes.endIndex)
                onLocalMutation?()
            } catch {
                NSLog("Notepad createNote failed: %@", error.localizedDescription)
            }
            return
        }

        guard let id = selectedNoteID, let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].content = newText
        notes[index].updatedAt = Date()
        pendingNoteVersion &+= 1
        pendingNote = notes[index]
        // Move only on the first edit after switching to an older note.
        if index > 0, notes[index - 1].isPinned == notes[index].isPinned {
            let edited = notes.remove(at: index)
            let target = edited.isPinned ? 0 : notes.firstIndex(where: { !$0.isPinned }) ?? notes.endIndex
            notes.insert(edited, at: target)
        }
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
            self?.submitPendingSave(wait: false)
        }
    }

    func flushPendingSave(wait: Bool = false) {
        editor?.flushPendingEdit(force: true)
        saveTask?.cancel()
        submitPendingSave(wait: wait)
    }

    // Only termination needs a synchronous barrier. UI transitions use the
    // in-memory snapshot immediately and enqueue writes in selection order.
    // Pending dirty state is cleared only after the matching write succeeds on disk.
    private func submitPendingSave(wait: Bool) {
        saveTask = nil
        let shouldSubmitNote = pendingNote != nil && inFlightNoteVersion != pendingNoteVersion
        guard wait || shouldSubmitNote || !pendingPins.isEmpty else { return }
        let pinsSnapshot = pendingPins
        let noteSnapshot = shouldSubmitNote ? pendingNote : nil
        let noteVersion = pendingNoteVersion
        if noteSnapshot != nil {
            inFlightNoteVersion = noteVersion
        }
        let perform: @Sendable () -> (succeededPins: [String: Bool], noteSaved: Bool) = { [store] in
            var succeededPins: [String: Bool] = [:]
            for (id, pinned) in pinsSnapshot {
                do {
                    try store.setPinned(pinned, id: id)
                    succeededPins[id] = pinned
                } catch {
                    NSLog("Notepad setPinned failed: %@", error.localizedDescription)
                }
            }
            var noteSaved = false
            if let noteSnapshot {
                do {
                    _ = try store.updateNote(id: noteSnapshot.id, content: noteSnapshot.content, now: noteSnapshot.updatedAt)
                    noteSaved = true
                } catch {
                    NSLog("Notepad updateNote failed: %@", error.localizedDescription)
                }
            }
            return (succeededPins, noteSaved)
        }
        let applyOutcome: @MainActor ([String: Bool], Bool) -> Void = { [weak self] succeededPins, noteSaved in
            guard let self else { return }
            for (id, pinned) in succeededPins where self.pendingPins[id] == pinned {
                self.pendingPins.removeValue(forKey: id)
            }
            if noteSnapshot != nil {
                if self.inFlightNoteVersion == noteVersion {
                    self.inFlightNoteVersion = nil
                }
                if noteSaved {
                    if self.pendingNoteVersion == noteVersion {
                        self.pendingNote = nil
                    }
                } else {
                    NSLog("Notepad preserving unsaved draft in memory after disk write failure")
                }
            }
            if noteSaved || !succeededPins.isEmpty {
                self.onLocalMutation?()
            }
        }
        if wait {
            let outcome = saveQueue.sync(execute: perform)
            applyOutcome(outcome.succeededPins, outcome.noteSaved)
        } else {
            saveQueue.async {
                let outcome = perform()
                Task { @MainActor in
                    applyOutcome(outcome.succeededPins, outcome.noteSaved)
                }
            }
        }
    }

    // MARK: - Navigation, Search & Formatting

    private func recordDeparture() {
        if let selectedNoteID { backStack.append(selectedNoteID) }
        forwardStack.removeAll()
    }

    func navigate(back: Bool) {
        let target = back ? backStack.popLast() : forwardStack.popLast()
        guard let target else { return }
        if let current = selectedNoteID {
            if back { forwardStack.append(current) } else { backStack.append(current) }
        }
        selectNote(id: target, recordHistory: false)
    }

    func selectNote(id: String, recordHistory: Bool = true) {
        flushPendingSave()
        guard let note = notes.first(where: { $0.id == id }) else { return }
        if recordHistory && selectedNoteID != note.id { recordDeparture() }
        selectedNoteID = note.id
        recordOpen(id: note.id)
        draftText = note.content
        showingPostDeleteEmptyState = false
        picker = nil
        searchQuery = ""
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
    }

    private func recordOpen(id: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let now = Date()
        notes[index].lastOpenedAt = now
        saveQueue.async { [store] in
            do { try store.setLastSelectedNoteID(id, openedAt: now) }
            catch { NSLog("Notepad recordOpen failed: %@", error.localizedDescription) }
        }
    }

    func openActions() {
        flushPendingSave()
        searchQuery = ""
        picker = .actions
        listSelectionIndex = 0
        searchFocusNonce &+= 1
    }

    func openNoteList() {
        flushPendingSave()
        searchQuery = ""
        picker = .notes
        let list = filteredNotes
        if let selectedNoteID, let index = list.firstIndex(where: { $0.id == selectedNoteID }) {
            listSelectionIndex = index
        } else {
            listSelectionIndex = 0
        }
        searchFocusNonce &+= 1
    }

    func closePicker(restoreFocus: Bool = true) {
        picker = nil
        searchQuery = ""
        if restoreFocus && !showingPostDeleteEmptyState {
            editorFocusNonce &+= 1
        }
    }

    func toggleNoteList() {
        if isNoteListOpen {
            closePicker()
        } else {
            openNoteList()
        }
    }

    func moveListSelection(delta: Int) {
        let count = picker == .actions ? filteredActions.count : filteredNotes.count
        guard count > 0 else {
            listSelectionIndex = 0
            return
        }
        guard var target = MenuSelectionNavigation.clampedIndex(current: listSelectionIndex, count: count, delta: delta) else { return }
        if picker == .actions {
            let actions = filteredActions
            while actions.indices.contains(target), !canPerform(actions[target]) {
                target += delta > 0 ? 1 : -1
            }
            guard actions.indices.contains(target) else { return }
        }
        guard target != listSelectionIndex else { return }
        listSelectionIndex = target
        listScrollRevision &+= 1
    }

    func openHighlightedListNote() {
        let list = filteredNotes
        guard list.indices.contains(listSelectionIndex) else { return }
        selectNote(id: list[listSelectionIndex].id)
    }

    func togglePin(id: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        revision &+= 1
        // Coalesce repeated clicks on the same row.
        notes[index].isPinned.toggle()
        pendingPins[id] = notes[index].isPinned
        notes = NotepadStore.sortedNotes(notes)
        listSelectionIndex = filteredNotes.firstIndex { $0.id == id } ?? 0
        listScrollRevision &+= 1
        scheduleDebouncedSave()
    }

    func requestFormat(_ action: NotepadMarkdownAction) {
        guard !showingPostDeleteEmptyState, picker == nil else { return }
        let nextNonce = (pendingFormatAction?.nonce ?? 0) &+ 1
        pendingFormatAction = (nonce: nextNonce, action: action)
        if let editor {
            editor.lastAppliedFormatNonce = nextNonce
            editor.applyMarkdownAction(action)
        }
    }

    // MARK: - Toast Feedback

    func showToast(_ message: String, kind: StatusToastKind, duration: Duration? = nil) {
        toastTask?.cancel()
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast = nil
            toastTask = nil
            return
        }
        toast = StatusToast(message: trimmed, kind: kind)
        let resolved = duration ?? (kind == .error || kind == .warning ? Self.errorToastDuration : Self.toastDuration)
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resolved)
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.toastTask = nil
        }
    }

    func clearToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
    }

    // MARK: - Deletion & Clear All

    @discardableResult
    func performDelete(id: String, showFeedback: Bool = true) -> Bool {
        flushPendingSave()
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return false }
        do {
            let wasSelected = (selectedNoteID == id || selectedNoteID == nil)
            _ = try store.removeNote(id: id)
            if let deleted = notes.first(where: { $0.id == id }) { images.trackReferences(in: deleted.content) }
            // A queued write may still be pending for a different note.
            notes.removeAll { $0.id == id }
            revision &+= 1
            backStack.removeAll { $0 == id }
            forwardStack.removeAll { $0 == id }
            if wasSelected {
                selectedNoteID = notes.indices.contains(index) ? notes[index].id : notes.last?.id
                if let nextNote = selectedNote {
                    let nextID = nextNote.id
                    if backStack.last == nextID { backStack.removeLast() }
                    if forwardStack.last == nextID { forwardStack.removeLast() }
                    recordOpen(id: nextID)
                    draftText = nextNote.content
                    showingPostDeleteEmptyState = false
                    editorDocumentNonce &+= 1
                    if !isNoteListOpen {
                        editorFocusNonce &+= 1
                    }
                } else {
                    saveQueue.async { [store] in try? store.setLastSelectedNoteID(nil) }
                    draftText = ""
                    picker = nil
                    searchQuery = ""
                    showingPostDeleteEmptyState = true
                    editorDocumentNonce &+= 1
                }
            } else if let selectedNoteID, notes.contains(where: { $0.id == selectedNoteID }) {
                saveQueue.async { [store] in try? store.setLastSelectedNoteID(selectedNoteID) }
                images.removeUnused(in: notes)
            } else {
                images.removeUnused(in: notes)
            }
            let remainingFiltered = filteredNotes
            if remainingFiltered.isEmpty {
                listSelectionIndex = 0
            } else {
                listSelectionIndex = min(listSelectionIndex, remainingFiltered.count - 1)
            }
            if showFeedback {
                showToast(L10n.text("已删除笔记", table: .notepad), kind: .success)
            }
            onLocalMutation?()
            return true
        } catch {
            NSLog("Notepad deleteNote failed: %@", error.localizedDescription)
            if showFeedback {
                showToast(L10n.text("无法删除笔记", table: .notepad), kind: .error)
            }
            return false
        }
    }

    @discardableResult
    func clearAllNotes() -> Bool {
        clearToast()
        do {
            try store.clearAllNotes()
            saveQueue.async { [store] in try? store.setLastSelectedNoteID(nil) }
            images.clear()
        } catch {
            NSLog("Notepad clearAllNotes failed: %@", error.localizedDescription)
            return false
        }
        // Retain dirty text and pending pins until the deletion transaction commits.
        pendingPins.removeAll()
        saveTask?.cancel()
        saveTask = nil
        pendingNote = nil
        editor?.discardPendingEdit()
        notes = []
        backStack.removeAll()
        forwardStack.removeAll()
        selectedNoteID = nil
        draftText = ""
        picker = nil
        searchQuery = ""
        listSelectionIndex = 0
        showingPostDeleteEmptyState = false
        editorDocumentNonce &+= 1
        editorFocusNonce &+= 1
        onLocalMutation?()
        return true
    }

    // MARK: - Window Frame Persistence

    func savedWindowFrame() -> NotepadWindowRect? {
        lastSavedFrame
    }

    func scheduleSaveWindowFrame(_ frame: NSRect) {
        let rect = NotepadWindowRect(
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height)
        )
        frameSaveTask?.cancel()
        guard rect != lastSavedFrame else { return }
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
        guard rect != lastSavedFrame else { return }
        lastSavedFrame = rect
        saveQueue.async { [store] in
            do { try store.setWindowFrame(rect) }
            catch { NSLog("Notepad setWindowFrame failed: %@", error.localizedDescription) }
        }
    }
}
