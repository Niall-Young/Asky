import Foundation
import Contracts

/// Notes are independent rows. The two small window settings never contain Markdown.
public final class NotepadStore: Sendable {
    public static let storageKey = "notepad.v1"
    private static let frameKey = "notepad.windowFrame.v1"
    private static let selectionKey = "notepad.lastSelectedNoteID.v1"
    private let store: LocalStore

    public init(store: LocalStore) {
        self.store = store
    }

    public convenience init(_ store: LocalStore) {
        self.init(store: store)
    }

    public func loadState() -> NotepadState {
        do {
            try migrateIfNeeded()
            return try store.db.transaction {
                NotepadState(notes: try readNotes(), lastSelectedNoteID: store.setting(Self.selectionKey),
                             windowFrame: store.codableSetting(Self.frameKey, as: NotepadWindowRect.self))
            }
        } catch {
            NSLog("Notepad load failed: %@", error.localizedDescription)
            var state = store.codableSetting(Self.storageKey, as: NotepadState.self) ?? NotepadState()
            state.notes = Self.sortedNotes(state.notes)
            return state
        }
    }

    public func saveState(_ state: NotepadState) throws {
        try store.db.transaction {
            try store.db.run("DELETE FROM notepad_notes")
            try importState(state)
        }
    }

    public func notes() -> [NoteItem] {
        loadState().notes
    }

    public func createNote(content: String, now: Date = Date()) throws -> NoteItem {
        try migrateIfNeeded()
        return try store.db.transaction {
            var note = NoteItem(content: content, createdAt: now, updatedAt: now)
            note.lastOpenedAt = now
            try insert(note)
            try select(note.id)
            return note
        }
    }

    public func updateNote(id: String, content: String, now: Date = Date()) throws -> NoteItem? {
        try migrateIfNeeded()
        return try store.db.transaction {
            let rows = try store.db.query("""
                UPDATE notepad_notes SET content = ?, updated_at = ? WHERE id = ?
                RETURNING created_at, last_opened_at, pinned
                """, [Data(content.utf8), now.timeIntervalSinceReferenceDate, id])
            guard let row = rows.first else { return nil }
            try select(id)
            return try Self.note(row, id: id, content: content, updatedAt: now)
        }
    }

    public func setPinned(_ pinned: Bool, id: String) throws {
        try migrateIfNeeded()
        try store.db.run("UPDATE notepad_notes SET pinned = ? WHERE id = ? AND pinned != ?", [pinned, id, pinned])
    }

    public func deleteNote(id: String) throws -> (remaining: [NoteItem], nextSelectedID: String?) {
        try migrateIfNeeded()
        return try store.db.transaction {
            var notes = try readNotes()
            let selected = store.setting(Self.selectionKey)
            guard let index = notes.firstIndex(where: { $0.id == id }) else { return (notes, selected) }
            try store.db.run("DELETE FROM notepad_notes WHERE id = ?", [id])
            notes.remove(at: index)
            if let selected, notes.contains(where: { $0.id == selected }) { return (notes, selected) }
            let next = notes.indices.contains(index) ? notes[index].id : notes.last?.id
            try select(next)
            return (notes, next)
        }
    }

    public func clearAllNotes() throws {
        try migrateIfNeeded()
        try store.db.transaction {
            try store.db.run("DELETE FROM notepad_notes")
            try select(nil)
        }
    }

    public func setLastSelectedNoteID(_ id: String?, openedAt: Date? = nil) throws {
        try migrateIfNeeded()
        try store.db.transaction {
            try select(id)
            if let id, let openedAt {
                try store.db.run("UPDATE notepad_notes SET last_opened_at = ? WHERE id = ?",
                                 [openedAt.timeIntervalSinceReferenceDate, id])
            }
        }
    }

    public func setWindowFrame(_ frame: NotepadWindowRect?) throws {
        try migrateIfNeeded()
        guard store.codableSetting(Self.frameKey, as: NotepadWindowRect.self) != frame else { return }
        try store.replaceSettings([(Self.frameKey, try Self.encode(frame))])
    }

    private func select(_ id: String?) throws {
        guard store.setting(Self.selectionKey) != id else { return }
        try store.replaceSettings([(Self.selectionKey, id)])
    }

    private static func encode(_ frame: NotepadWindowRect?) throws -> String? {
        try frame.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
    }

    // Recheck under BEGIN IMMEDIATE in case another connection finished the import.
    // Corrupt legacy JSON is quarantined into `notepad.v1.corrupt.<unix_ms>` and removed from
    // `notepad.v1` in the same transaction so `notepad_notes` is never permanently deadlocked.
    private func migrateIfNeeded() throws {
        guard try store.db.scalarInt("SELECT EXISTS(SELECT 1 FROM settings WHERE key = ?)", [Self.storageKey]) != 0 else { return }
        try store.db.transaction {
            guard let json = store.setting(Self.storageKey) else { return }
            let decoded: NotepadState
            do {
                decoded = try JSONDecoder().decode(NotepadState.self, from: Data(json.utf8))
            } catch {
                let unixMs = Int64((Date().timeIntervalSince1970 * 1000).rounded(.towardZero))
                let baseKey = "\(Self.storageKey).corrupt.\(unixMs)"
                var backupKey = baseKey
                var suffix = 1
                while store.setting(backupKey) != nil {
                    backupKey = "\(baseKey).\(suffix)"
                    suffix += 1
                }
                NSLog("Notepad legacy payload corrupt; backing up to %@: %@", backupKey, error.localizedDescription)
                try store.replaceSettings([(backupKey, json), (Self.storageKey, nil)])
                return
            }
            try importState(decoded)
        }
    }

    private func importState(_ state: NotepadState) throws {
        for note in state.notes { try insert(note) }
        try store.replaceSettings([(Self.selectionKey, state.lastSelectedNoteID),
                                   (Self.frameKey, try Self.encode(state.windowFrame)), (Self.storageKey, nil)])
    }

    // Bind Markdown as UTF-8 bytes so embedded NULs survive the database wrapper's C-string conversion.
    // Reference-date seconds preserve the exact Date precision used by the legacy JSON encoder.
    private func insert(_ note: NoteItem) throws {
        try store.db.run("""
            INSERT INTO notepad_notes(id, content, created_at, updated_at, last_opened_at, pinned)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [note.id, Data(note.content.utf8), note.createdAt.timeIntervalSinceReferenceDate,
                  note.updatedAt.timeIntervalSinceReferenceDate, note.lastOpenedAt?.timeIntervalSinceReferenceDate, note.isPinned])
    }

    private static func note(_ row: Row, id: String, content: String, updatedAt: Date) throws -> NoteItem {
        guard let created = row.double("created_at") else { throw CocoaError(.fileReadCorruptFile) }
        var note = NoteItem(id: id, content: content,
                            createdAt: Date(timeIntervalSinceReferenceDate: created), updatedAt: updatedAt)
        note.lastOpenedAt = row.double("last_opened_at").map(Date.init(timeIntervalSinceReferenceDate:))
        note.isPinned = row.bool("pinned")
        return note
    }

    private func readNotes() throws -> [NoteItem] {
        let rows = try store.db.query("SELECT * FROM notepad_notes ORDER BY pinned DESC, updated_at DESC, created_at DESC, id")
        return try rows.map { row in
            guard let id = row.string("id"), let content = row.data("content"), let updated = row.double("updated_at") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try Self.note(row, id: id, content: String(decoding: content, as: UTF8.self),
                                 updatedAt: Date(timeIntervalSinceReferenceDate: updated))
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

    public static func sortedNotes(_ notes: [NoteItem]) -> [NoteItem] {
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
