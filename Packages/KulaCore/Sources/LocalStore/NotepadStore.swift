import Foundation
import Contracts

/// Persists built-in Notepad notes and window state inside `LocalStore`'s `settings` table without schema migrations.
public final class NotepadStore: @unchecked Sendable {
    public static let storageKey = "notepad.v1"

    private let store: LocalStore
    private let lock = NSRecursiveLock()

    public init(store: LocalStore) {
        self.store = store
    }

    public convenience init(_ store: LocalStore) {
        self.init(store: store)
    }

    public func loadState() -> NotepadState {
        lock.withLock {
            loadStateUnlocked()
        }
    }

    public func saveState(_ state: NotepadState) throws {
        try lock.withLock {
            try saveStateUnlocked(state)
        }
    }

    public func notes() -> [NoteItem] {
        loadState().notes
    }

    public func createNote(content: String, now: Date = Date()) throws -> NoteItem {
        try lock.withLock {
            var state = loadStateUnlocked()
            var note = NoteItem(content: content, createdAt: now, updatedAt: now)
            note.lastOpenedAt = now
            state.notes.insert(note, at: 0)
            state.notes = Self.sortedNotes(state.notes)
            state.lastSelectedNoteID = note.id
            try saveStateUnlocked(state)
            return note
        }
    }

    public func updateNote(id: String, content: String, now: Date = Date()) throws -> NoteItem? {
        try lock.withLock {
            var state = loadStateUnlocked()
            guard let index = state.notes.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            var updated = state.notes[index]
            updated.content = content
            updated.updatedAt = now
            state.notes.remove(at: index)
            state.notes.insert(updated, at: 0)
            state.notes = Self.sortedNotes(state.notes)
            state.lastSelectedNoteID = id
            try saveStateUnlocked(state)
            return updated
        }
    }

    public func setPinned(_ pinned: Bool, id: String) throws {
        try lock.withLock {
            var state = loadStateUnlocked()
            guard let index = state.notes.firstIndex(where: { $0.id == id }) else { return }
            state.notes[index].isPinned = pinned
            try saveStateUnlocked(state)
        }
    }

    public func deleteNote(id: String) throws -> (remaining: [NoteItem], nextSelectedID: String?) {
        try lock.withLock {
            var state = loadStateUnlocked()
            guard let index = state.notes.firstIndex(where: { $0.id == id }) else {
                return (remaining: state.notes, nextSelectedID: state.lastSelectedNoteID)
            }
            state.notes.remove(at: index)
            let nextSelectedID: String?
            if let currentSelected = state.lastSelectedNoteID,
               currentSelected != id,
               state.notes.contains(where: { $0.id == currentSelected }) {
                nextSelectedID = currentSelected
            } else if state.notes.isEmpty {
                nextSelectedID = nil
            } else if index < state.notes.count {
                nextSelectedID = state.notes[index].id
            } else {
                nextSelectedID = state.notes[index - 1].id
            }
            state.lastSelectedNoteID = nextSelectedID
            try saveStateUnlocked(state)
            return (remaining: state.notes, nextSelectedID: nextSelectedID)
        }
    }

    public func clearAllNotes() throws {
        try lock.withLock {
            var state = loadStateUnlocked()
            state.notes = []
            state.lastSelectedNoteID = nil
            try saveStateUnlocked(state)
        }
    }

    public func setLastSelectedNoteID(_ id: String?, openedAt: Date? = nil) throws {
        try lock.withLock {
            var state = loadStateUnlocked()
            state.lastSelectedNoteID = id
            if let openedAt, let index = state.notes.firstIndex(where: { $0.id == id }) {
                state.notes[index].lastOpenedAt = openedAt
            }
            try saveStateUnlocked(state)
        }
    }

    public func setWindowFrame(_ frame: NotepadWindowRect?) throws {
        try lock.withLock {
            var state = loadStateUnlocked()
            state.windowFrame = frame
            try saveStateUnlocked(state)
        }
    }

    public static func search(_ query: String, in notes: [NoteItem]) -> [NoteItem] {
        let sorted = sortedNotes(notes)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sorted }
        return sorted.filter { note in
            if let title = note.derivedTitle, title.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            return note.content.localizedCaseInsensitiveContains(trimmed)
        }
    }

    // MARK: - Internal Helpers

    private func loadStateUnlocked() -> NotepadState {
        let raw = store.codableSetting(Self.storageKey, as: NotepadState.self) ?? NotepadState()
        return Self.normalized(raw)
    }

    private func saveStateUnlocked(_ state: NotepadState) throws {
        let normalized = Self.normalized(state)
        let data = try JSONEncoder().encode(normalized)
        let json = String(decoding: data, as: UTF8.self)
        try store.replaceSettings([(key: Self.storageKey, value: json)])
    }

    private static func normalized(_ state: NotepadState) -> NotepadState {
        NotepadState(
            notes: sortedNotes(state.notes),
            lastSelectedNoteID: state.lastSelectedNoteID,
            windowFrame: state.windowFrame
        )
    }

    private static func sortedNotes(_ notes: [NoteItem]) -> [NoteItem] {
        notes.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id < rhs.id
        }
    }
}
