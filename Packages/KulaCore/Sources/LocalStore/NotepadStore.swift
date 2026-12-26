import Darwin
import Foundation
import Contracts

/// Notes are independent rows. The two small window settings never contain Markdown.
public final class NotepadStore: Sendable {
    public static let storageKey = "notepad.v1"
    public static let cloudSyncEntityType = "notepad"
    private static let frameKey = "notepad.windowFrame.v1"
    private static let selectionKey = "notepad.lastSelectedNoteID.v1"
    private let store: LocalStore
    private let syncMetadata: CloudSyncMetadataStore

    public init(store: LocalStore) {
        self.store = store
        self.syncMetadata = CloudSyncMetadataStore(store: store)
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
            let existingIDs = try store.db.query("SELECT id FROM notepad_notes").compactMap { $0.string("id") }
            let newIDs = Set(state.notes.map(\.id))
            try store.db.run("DELETE FROM notepad_notes_fts")
            try store.db.run("DELETE FROM notepad_notes")
            try importState(state)
            for oldID in existingIDs where !newIDs.contains(oldID) {
                try syncMetadata.recordDeletion(entityType: Self.cloudSyncEntityType, entityID: oldID)
            }
            for note in state.notes {
                try syncMetadata.markDirty(
                    entityType: Self.cloudSyncEntityType,
                    entityID: note.id,
                    localUpdatedAt: note.updatedAt
                )
            }
        }
    }

    public func notes() -> [NoteItem] {
        loadState().notes
    }

    public func note(id: String) -> NoteItem? {
        _ = try? migrateIfNeeded()
        guard let row = (try? store.db.query("SELECT * FROM notepad_notes WHERE id = ? LIMIT 1", [id]))?.first,
              let noteID = row.string("id"),
              let content = row.data("content"),
              let updated = row.double("updated_at") else {
            return nil
        }
        return try? Self.note(
            row,
            id: noteID,
            content: String(decoding: content, as: UTF8.self),
            updatedAt: Date(timeIntervalSinceReferenceDate: updated)
        )
    }

    public func createNote(content: String, now: Date = Date()) throws -> NoteItem {
        try migrateIfNeeded()
        return try store.db.transaction {
            var note = NoteItem(content: content, createdAt: now, updatedAt: now)
            note.lastOpenedAt = now
            try insert(note)
            try syncMetadata.markDirty(
                entityType: Self.cloudSyncEntityType,
                entityID: note.id,
                localUpdatedAt: now
            )
            try select(note.id)
            return note
        }
    }

    public func updateNote(id: String, content: String, now: Date = Date()) throws -> NoteItem? {
        try migrateIfNeeded()
        return try store.db.transaction {
            let rows = try store.db.query("""
                UPDATE notepad_notes SET content = ?, updated_at = ? WHERE id = ?
                RETURNING rowid, created_at, last_opened_at, pinned
                """, [Data(content.utf8), now.timeIntervalSinceReferenceDate, id])
            guard let row = rows.first else { return nil }
            if let rowid = row.int("rowid") {
                try store.db.run("DELETE FROM notepad_notes_fts WHERE rowid = ?", [rowid])
                try store.db.run("INSERT INTO notepad_notes_fts(rowid, content) VALUES (?, ?)", [rowid, Self.ftsIndexText(for: content)])
            }
            try syncMetadata.markDirty(
                entityType: Self.cloudSyncEntityType,
                entityID: id,
                localUpdatedAt: now
            )
            try select(id)
            return try Self.note(row, id: id, content: content, updatedAt: now)
        }
    }

    public func setPinned(_ pinned: Bool, id: String) throws {
        try migrateIfNeeded()
        try store.db.transaction {
            let changed = try store.db.run(
                "UPDATE notepad_notes SET pinned = ? WHERE id = ? AND pinned != ?",
                [pinned, id, pinned]
            )
            if changed > 0 {
                try syncMetadata.markDirty(
                    entityType: Self.cloudSyncEntityType,
                    entityID: id,
                    localUpdatedAt: Date()
                )
            }
        }
    }

    /// Lightweight single-note deletion that queries only ordered note IDs (never reading note bodies)
    /// to determine the next selected note ID.
    @discardableResult
    public func removeNote(id: String) throws -> String? {
        try migrateIfNeeded()
        return try store.db.transaction {
            let rows = try store.db.query(
                "SELECT rowid, id FROM notepad_notes ORDER BY pinned DESC, updated_at DESC, created_at DESC, id"
            )
            let ids = rows.compactMap { $0.string("id") }
            let selected = store.setting(Self.selectionKey)
            guard let index = ids.firstIndex(of: id) else { return selected }
            if let rowid = rows[index].int("rowid") {
                try store.db.run("DELETE FROM notepad_notes_fts WHERE rowid = ?", [rowid])
            }
            try store.db.run("DELETE FROM notepad_notes WHERE id = ?", [id])
            try syncMetadata.recordDeletion(entityType: Self.cloudSyncEntityType, entityID: id)
            var remainingIDs = ids
            remainingIDs.remove(at: index)
            if let selected, remainingIDs.contains(selected) { return selected }
            let next = remainingIDs.indices.contains(index) ? remainingIDs[index] : remainingIDs.last
            try select(next)
            return next
        }
    }

    public func deleteNote(id: String) throws -> (remaining: [NoteItem], nextSelectedID: String?) {
        let next = try removeNote(id: id)
        return (try readNotes(), next)
    }

    public func clearAllNotes() throws {
        try migrateIfNeeded()
        try store.db.transaction {
            let existingIDs = try store.db.query("SELECT id FROM notepad_notes").compactMap { $0.string("id") }
            try store.db.run("DELETE FROM notepad_notes_fts")
            try store.db.run("DELETE FROM notepad_notes")
            for existingID in existingIDs {
                try syncMetadata.recordDeletion(entityType: Self.cloudSyncEntityType, entityID: existingID)
            }
            try select(nil)
        }
    }

    /// Inserts or updates a note received from CloudSync without marking it dirty.
    public func upsertSyncedNote(_ note: NoteItem) throws {
        try migrateIfNeeded()
        try store.db.transaction {
            if let existingRowID = try store.db.query(
                "SELECT rowid FROM notepad_notes WHERE id = ? LIMIT 1",
                [note.id]
            ).first?.int("rowid") {
                try store.db.run("""
                    UPDATE notepad_notes
                    SET content = ?, created_at = ?, updated_at = ?, last_opened_at = ?, pinned = ?
                    WHERE id = ?
                    """, [
                        Data(note.content.utf8),
                        note.createdAt.timeIntervalSinceReferenceDate,
                        note.updatedAt.timeIntervalSinceReferenceDate,
                        note.lastOpenedAt?.timeIntervalSinceReferenceDate,
                        note.isPinned,
                        note.id
                    ])
                try store.db.run("DELETE FROM notepad_notes_fts WHERE rowid = ?", [existingRowID])
                try store.db.run(
                    "INSERT INTO notepad_notes_fts(rowid, content) VALUES (?, ?)",
                    [existingRowID, Self.ftsIndexText(for: note.content)]
                )
            } else {
                try insert(note)
            }
        }
    }

    /// Deletes a note received from CloudSync without recording a local deletion tombstone.
    public func deleteSyncedNote(id: String) throws {
        try migrateIfNeeded()
        try store.db.transaction {
            let rows = try store.db.query(
                "SELECT rowid, id FROM notepad_notes ORDER BY pinned DESC, updated_at DESC, created_at DESC, id"
            )
            let ids = rows.compactMap { $0.string("id") }
            guard let index = ids.firstIndex(of: id) else { return }
            if let rowid = rows[index].int("rowid") {
                try store.db.run("DELETE FROM notepad_notes_fts WHERE rowid = ?", [rowid])
            }
            try store.db.run("DELETE FROM notepad_notes WHERE id = ?", [id])
            let selected = store.setting(Self.selectionKey)
            var remainingIDs = ids
            remainingIDs.remove(at: index)
            if selected == id {
                let next = remainingIDs.indices.contains(index) ? remainingIDs[index] : remainingIDs.last
                try select(next)
            }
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
        let rows = try store.db.query("""
            INSERT INTO notepad_notes(id, content, created_at, updated_at, last_opened_at, pinned)
            VALUES (?, ?, ?, ?, ?, ?)
            RETURNING rowid
            """, [note.id, Data(note.content.utf8), note.createdAt.timeIntervalSinceReferenceDate,
                  note.updatedAt.timeIntervalSinceReferenceDate, note.lastOpenedAt?.timeIntervalSinceReferenceDate, note.isPinned])
        if let rowid = rows.first?.int("rowid") {
            try store.db.run("INSERT INTO notepad_notes_fts(rowid, content) VALUES (?, ?)", [rowid, Self.ftsIndexText(for: note.content)])
        }
    }

    private static func ftsIndexText(for content: String) -> String {
        let probe = NoteItem(id: "", content: content)
        // MATCH only filters candidates by whitespace-separated tokens. Duplicate lines
        // add no tokens. Verify phrases and ordering against the unmodified note below.
        var indexed = content
        if content.utf8.count >= 64 * 1024 {
            var seen = Set<ArraySlice<UInt8>>()
            let lines = Array(content.utf8).split(separator: 10)
            let distinct = lines.filter { seen.insert($0).inserted }
            if distinct.count < lines.count {
                indexed = String(decoding: Array(distinct.joined(separator: [10])), as: UTF8.self)
            }
        }
        if let title = probe.derivedTitle, !indexed.contains(title) {
            return indexed + "\n" + title
        }
        return indexed
    }

    private static func note(_ row: Row, id: String, content: String, updatedAt: Date) throws -> NoteItem {
        guard let created = row.double("created_at") else { throw CocoaError(.fileReadCorruptFile) }
        var note = NoteItem(id: id, content: content,
                            createdAt: Date(timeIntervalSinceReferenceDate: created), updatedAt: updatedAt)
        note.lastOpenedAt = row.double("last_opened_at").map(Date.init(timeIntervalSinceReferenceDate:))
        note.isPinned = row.bool("pinned")
        return note
    }

    private func readNotes(using db: Database? = nil) throws -> [NoteItem] {
        let connection = db ?? store.db
        let rows = try connection.query("SELECT * FROM notepad_notes ORDER BY pinned DESC, updated_at DESC, created_at DESC, id")
        return try rows.map { row in
            guard let id = row.string("id"), let content = row.data("content"), let updated = row.double("updated_at") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try Self.note(row, id: id, content: String(decoding: content, as: UTF8.self),
                                 updatedAt: Date(timeIntervalSinceReferenceDate: updated))
        }
    }

    /// Searches persisted notes via an isolated SQLite reader (using trigram FTS5 for 3+ char queries
    /// and fast exact/Unicode matching for short or special-character queries) without taking the primary write lock.
    public func searchNotes(_ query: String) -> [NoteItem] {
        _ = try? migrateIfNeeded()
        let reader = store.db.isolatedReader() ?? store.db
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (try? readNotes(using: reader)) ?? []
        }
        let matcher = QueryMatcher(trimmed)
        let tokens = FTSQuery.tokens(trimmed)
        if matcher.canUseTrigramFTS, FTSQuery.canUseIndex(tokens),
           let rows = try? reader.query("""
               SELECT n.* FROM notepad_notes n
               INNER JOIN notepad_notes_fts f ON f.rowid = n.rowid
               WHERE notepad_notes_fts MATCH ?
               ORDER BY n.pinned DESC, n.updated_at DESC, n.created_at DESC, n.id
               """, [FTSQuery.match(tokens)]) {
            let candidates: [NoteItem] = rows.compactMap { row in
                guard let id = row.string("id"), let content = row.data("content"), let updated = row.double("updated_at") else {
                    return nil
                }
                return try? Self.note(row, id: id, content: String(decoding: content, as: UTF8.self),
                                      updatedAt: Date(timeIntervalSinceReferenceDate: updated))
            }
            // Verify exact substring semantics (including Markdown-stripped titles).
            if !candidates.isEmpty {
                return candidates.filter { matcher.matches($0) }
            }
        }
        let all = (try? readNotes(using: reader)) ?? []
        return all.filter { matcher.matches($0) }
    }

    private struct QueryMatcher {
        enum Mode {
            case asciiLower([UInt8])
            case exactUTF8([UInt8])
            case unicode(String)
        }
        let raw: String
        let mode: Mode

        /// SQLite's built-in `trigram` tokenizer only folds ASCII case, so non-ASCII case-folding
        /// or canonical-equivalence queries must fall back to full Unicode matching to avoid partial recall.
        var canUseTrigramFTS: Bool {
            switch mode {
            case .asciiLower, .exactUTF8: return true
            case .unicode: return false
            }
        }

        init(_ query: String) {
            self.raw = query
            let bytes = Array(query.utf8)
            if bytes.allSatisfy({ $0 < 0x80 }) {
                self.mode = .asciiLower(bytes.map { ($0 >= 0x41 && $0 <= 0x5A) ? ($0 | 0x20) : $0 })
            } else if query == query.precomposedStringWithCanonicalMapping,
                      query.unicodeScalars.allSatisfy({
                          let s = String($0)
                          return s.lowercased() == s && s.uppercased() == s
                      }) {
                self.mode = .exactUTF8(bytes)
            } else {
                self.mode = .unicode(query)
            }
        }

        func matches(_ note: NoteItem) -> Bool {
            if matchesString(note.content) { return true }
            if let title = note.derivedTitle, matchesString(title) { return true }
            return false
        }

        private func matchesString(_ text: String) -> Bool {
            switch mode {
            case .exactUTF8(let needle):
                guard !needle.isEmpty else { return true }
                var copy = text
                return copy.withUTF8 { haystack in
                    guard haystack.count >= needle.count, let hBase = haystack.baseAddress else { return false }
                    return needle.withUnsafeBufferPointer { nBuf in
                        guard let nBase = nBuf.baseAddress else { return false }
                        return Darwin.memmem(hBase, haystack.count, nBase, needle.count) != nil
                    }
                }
            case .asciiLower(let needle):
                guard !needle.isEmpty else { return true }
                var copy = text
                return copy.withUTF8 { haystack in
                    let hCount = haystack.count
                    let nCount = needle.count
                    guard hCount >= nCount, let base = haystack.baseAddress else { return false }
                    let firstLower = needle[0]
                    let firstUpper: UInt8 = (firstLower >= 0x61 && firstLower <= 0x7A) ? (firstLower & ~0x20) : firstLower
                    let lastStart = hCount - nCount
                    var pos = 0
                    while pos <= lastStart {
                        let cur = base.advanced(by: pos)
                        let rem = lastStart - pos + 1
                        let p1 = Darwin.memchr(cur, Int32(firstLower), rem)
                        let rem2 = p1.map { UnsafeRawPointer($0) - UnsafeRawPointer(cur) } ?? rem
                        let p2 = (firstUpper != firstLower && rem2 > 0) ? Darwin.memchr(cur, Int32(firstUpper), rem2) : nil
                        guard let found = p2 ?? p1 else { return false }
                        let idx = UnsafeRawPointer(found) - UnsafeRawPointer(base)
                        var matched = true
                        var j = 1
                        while j < nCount {
                            var hb = base[idx + j]
                            if hb >= 0x41 && hb <= 0x5A { hb |= 0x20 }
                            if hb != needle[j] { matched = false; break }
                            j += 1
                        }
                        if matched { return true }
                        pos = idx + 1
                    }
                    return false
                }
            case .unicode(let needle):
                return text.range(of: needle, options: .caseInsensitive) != nil
            }
        }
    }

    public static func search(_ query: String, in notes: [NoteItem]) -> [NoteItem] {
        let sorted = isSorted(notes) ? notes : sortedNotes(notes)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sorted }
        let matcher = QueryMatcher(trimmed)
        return sorted.filter { matcher.matches($0) }
    }

    private static func isSorted(_ notes: [NoteItem]) -> Bool {
        guard notes.count > 1 else { return true }
        for i in 1..<notes.count {
            if comesBefore(notes[i], notes[i - 1]) { return false }
        }
        return true
    }

    private static func comesBefore(_ lhs: NoteItem, _ rhs: NoteItem) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id < rhs.id
    }

    public static func sortedNotes(_ notes: [NoteItem]) -> [NoteItem] {
        notes.sorted(by: comesBefore)
    }
}
