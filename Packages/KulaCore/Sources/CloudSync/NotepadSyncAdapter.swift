import Foundation
import Contracts
import LocalStore

struct NotepadSyncPayload: Codable, Equatable, Sendable {
    let id: String
    let content: String
    let createdAt: Date
    let updatedAt: Date
    let lastOpenedAt: Date?
    let isPinned: Bool

    init(note: NoteItem) {
        self.id = note.id
        self.content = note.content
        self.createdAt = note.createdAt
        self.updatedAt = note.updatedAt
        self.lastOpenedAt = note.lastOpenedAt
        self.isPinned = note.isPinned
    }

    func toNoteItem() -> NoteItem {
        var item = NoteItem(id: id, content: content, createdAt: createdAt, updatedAt: updatedAt)
        item.lastOpenedAt = lastOpenedAt
        item.isPinned = isPinned
        return item
    }

    func contentHash() -> String {
        CloudSyncHasher.sha256Hex("\(isPinned ? "1" : "0")\n\(content)")
    }
}

/// Bidirectional sync adapter for Notepad notes and `NotepadImages/` attachments
/// with zero-data-loss conflict copy preservation.
public struct NotepadSyncAdapter: Sendable {
    public static let imagesDirectoryName = "NotepadImages"

    private let store: LocalStore
    private let notepadStore: NotepadStore
    private let metadata: CloudSyncMetadataStore

    public init(store: LocalStore, metadata: CloudSyncMetadataStore) {
        self.store = store
        self.notepadStore = NotepadStore(store: store)
        self.metadata = metadata
    }

    private var imagesDirectory: URL {
        store.root.appendingPathComponent(Self.imagesDirectoryName, isDirectory: true)
    }

    /// Extracts validated `NotepadImages/<UUID>.<ext>` filenames referenced in Markdown.
    public static func referencedImageFileNames(in content: String) -> [String] {
        let pattern = /!\[[^\]\n]*\]\(NotepadImages\/([0-9A-Fa-f-]{36}\.[A-Za-z0-9]{1,8})\)/
        var seen: Set<String> = []
        var names: [String] = []
        for match in content.matches(of: pattern) {
            let candidate = String(match.output.1)
            if let valid = validatedImageFileName(candidate), seen.insert(valid).inserted {
                names.append(valid)
            }
        }
        return names
    }

    /// Rejects any path traversal or malformed image filename.
    public static func validatedImageFileName(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.contains("/"),
              !raw.contains("\\"),
              !raw.contains(".."),
              !raw.contains("\0") else {
            return nil
        }
        let exact = /^[0-9A-Fa-f-]{36}\.[A-Za-z0-9]{1,8}$/
        guard raw.wholeMatch(of: exact) != nil else { return nil }
        return raw
    }

    /// Builds a conflict copy body that preserves 100% of the losing version's text.
    public static func conflictCopyContent(
        originalContent: String,
        originalTitle: String?,
        conflictDate: Date = Date()
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let stamp = formatter.string(from: conflictDate)
        let label = CoreLocalization.text("冲突副本")
        let titlePart = originalTitle.flatMap { title -> String? in
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let header = titlePart.map { "# [\(label) \(stamp)] \($0)" } ?? "# [\(label) \(stamp)]"
        return "\(header)\n\n\(originalContent)"
    }

    public func collectOutboundChanges() throws -> CloudSyncBatchPush {
        try seedUntrackedNotes()

        let dirty = try metadata.dirtyRecords(entityType: CloudSyncDomain.notepad.rawValue)
        var saves: [CloudSyncRecord] = []
        saves.reserveCapacity(dirty.count)

        for meta in dirty {
            guard let note = notepadStore.note(id: meta.entityID) else {
                try metadata.removeRecord(entityType: CloudSyncDomain.notepad.rawValue, entityID: meta.entityID)
                continue
            }
            let payload = NotepadSyncPayload(note: note)
            let data = try JSONEncoder().encode(payload)
            let assets = loadImageAssets(for: note.content)
            saves.append(CloudSyncRecord(
                recordName: meta.recordName,
                recordType: CloudSyncDomain.notepad.recordType,
                domain: .notepad,
                entityID: note.id,
                updatedAt: note.updatedAt,
                payload: data,
                assets: assets,
                systemFields: meta.systemFields,
                changeTag: CloudSyncSystemFields.changeTag(from: meta.systemFields)
            ))
        }

        let tombstones = try metadata.pendingTombstones(entityType: CloudSyncDomain.notepad.rawValue)
        let deletions = tombstones.map {
            CloudSyncRecordDeletion(
                recordName: $0.recordName,
                domain: .notepad,
                entityID: $0.entityID,
                deletedAt: $0.deletedAt
            )
        }
        return CloudSyncBatchPush(saves: saves, deletions: deletions)
    }

    @discardableResult
    public func applyRemoteChanges(
        changed: [CloudSyncRecord],
        deleted: [CloudSyncRecordDeletion]
    ) throws -> (applied: Bool, needsFollowUpPush: Bool) {
        var applied = false
        var needsFollowUp = false

        for record in changed where record.domain == .notepad {
            guard let remote = try? JSONDecoder().decode(NotepadSyncPayload.self, from: record.payload),
                  remote.id == record.entityID else {
                continue
            }
            if let tombstone = try metadata.tombstone(entityType: CloudSyncDomain.notepad.rawValue, entityID: remote.id) {
                if tombstone.deletedAt >= remote.updatedAt {
                    continue
                }
                try metadata.clearTombstone(entityType: CloudSyncDomain.notepad.rawValue, entityID: remote.id)
            }

            let localNote = notepadStore.note(id: remote.id)
            let localMeta = try metadata.record(entityType: CloudSyncDomain.notepad.rawValue, entityID: remote.id)

            if let localMeta, !localMeta.dirty, localMeta.localUpdatedAt > remote.updatedAt { continue }
            if localMeta?.dirty == true,
               let remoteTag = record.changeTag ?? CloudSyncSystemFields.changeTag(from: record.systemFields),
               let localTag = CloudSyncSystemFields.changeTag(from: localMeta?.systemFields),
               remoteTag == localTag {
                continue
            }

            writeImageAssets(record.assets)
            guard let localNote else {
                try notepadStore.upsertSyncedNote(remote.toNoteItem())
                try metadata.markClean(
                    entityType: CloudSyncDomain.notepad.rawValue,
                    entityID: remote.id,
                    systemFields: record.systemFields,
                    contentHash: remote.contentHash(),
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                applied = true
                continue
            }

            let localPayload = NotepadSyncPayload(note: localNote)
            if localPayload.content == remote.content && localPayload.isPinned == remote.isPinned {
                if localNote.updatedAt != remote.updatedAt {
                    try notepadStore.upsertSyncedNote(remote.toNoteItem())
                }
                try metadata.markClean(
                    entityType: CloudSyncDomain.notepad.rawValue,
                    entityID: remote.id,
                    systemFields: record.systemFields,
                    contentHash: remote.contentHash(),
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                continue
            }

            if localMeta?.dirty == true {
                let conflictApplied = try resolveConflict(
                    localNote: localNote,
                    remotePayload: remote,
                    remoteRecord: record
                )
                applied = applied || conflictApplied
                needsFollowUp = true
            } else {
                try notepadStore.upsertSyncedNote(remote.toNoteItem())
                try metadata.markClean(
                    entityType: CloudSyncDomain.notepad.rawValue,
                    entityID: remote.id,
                    systemFields: record.systemFields,
                    contentHash: remote.contentHash(),
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                applied = true
            }
        }

        for deletion in deleted where deletion.domain == .notepad {
            if let prior = try metadata.tombstone(entityType: CloudSyncDomain.notepad.rawValue, entityID: deletion.entityID),
               prior.deletedAt > deletion.deletedAt { continue }
            let localNote = notepadStore.note(id: deletion.entityID)
            if let localNote, localNote.updatedAt > deletion.deletedAt {
                continue
            }
            if localNote != nil {
                try notepadStore.deleteSyncedNote(id: deletion.entityID)
                applied = true
            }
            try metadata.recordDeletion(entityType: CloudSyncDomain.notepad.rawValue, entityID: deletion.entityID,
                                        deletedAt: deletion.deletedAt, recordName: deletion.recordName)
            try metadata.markTombstoneSynced(entityType: CloudSyncDomain.notepad.rawValue, entityID: deletion.entityID)
        }

        return (applied, needsFollowUp)
    }

    /// Preserves unresolved file-provider conflict versions (e.g. iCloud Drive `NSFileVersion`)
    /// as standalone conflict copy notes so zero text is ever lost.
    @discardableResult
    public func preserveExternalConflictCopies(_ records: [CloudSyncRecord]) throws -> Bool {
        var applied = false
        for record in records where record.domain == .notepad {
            guard let conflictPayload = try? JSONDecoder().decode(NotepadSyncPayload.self, from: record.payload) else {
                continue
            }
            writeImageAssets(record.assets)
            let conflictNote = conflictPayload.toNoteItem()
            if let existing = notepadStore.note(id: conflictNote.id),
               existing.content == conflictNote.content {
                continue
            }
            let copyText = Self.conflictCopyContent(
                originalContent: conflictNote.content,
                originalTitle: conflictNote.derivedTitle
            )
            _ = try notepadStore.createNote(content: copyText)
            applied = true
        }
        return applied
    }

    public func handlePushResult(_ result: CloudSyncBatchPushResult) throws -> (applied: Bool, needsFollowUpPush: Bool) {
        var applied = false
        var needsFollowUp = false

        for saved in result.saved where saved.domain == .notepad {
            let hash = (try? JSONDecoder().decode(NotepadSyncPayload.self, from: saved.payload))?.contentHash()
                ?? CloudSyncHasher.sha256Hex(saved.payload)
            try metadata.markClean(
                entityType: CloudSyncDomain.notepad.rawValue,
                entityID: saved.entityID,
                systemFields: saved.systemFields,
                contentHash: hash,
                localUpdatedAt: saved.updatedAt,
                recordName: saved.recordName
            )
        }

        let deletedSet = Set(result.deletedRecordNames)
        if !deletedSet.isEmpty {
            let pending = try metadata.pendingTombstones(entityType: CloudSyncDomain.notepad.rawValue)
            for tombstone in pending where deletedSet.contains(tombstone.recordName) {
                try metadata.markTombstoneSynced(
                    entityType: CloudSyncDomain.notepad.rawValue,
                    entityID: tombstone.entityID
                )
            }
        }

        for conflict in result.conflicts where conflict.server.domain == .notepad {
            guard let serverPayload = try? JSONDecoder().decode(NotepadSyncPayload.self, from: conflict.server.payload) else {
                continue
            }
            writeImageAssets(conflict.server.assets)

            let localNote = notepadStore.note(id: serverPayload.id)
                ?? (try? JSONDecoder().decode(NotepadSyncPayload.self, from: conflict.local.payload))?.toNoteItem()

            guard let localNote else {
                try notepadStore.upsertSyncedNote(serverPayload.toNoteItem())
                try metadata.markClean(
                    entityType: CloudSyncDomain.notepad.rawValue,
                    entityID: serverPayload.id,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverPayload.contentHash(),
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
                applied = true
                continue
            }

            if localNote.content == serverPayload.content && localNote.isPinned == serverPayload.isPinned {
                try metadata.markClean(
                    entityType: CloudSyncDomain.notepad.rawValue,
                    entityID: serverPayload.id,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverPayload.contentHash(),
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
                continue
            }

            let conflictApplied = try resolveConflict(
                localNote: localNote,
                remotePayload: serverPayload,
                remoteRecord: conflict.server
            )
            applied = applied || conflictApplied
            needsFollowUp = true
        }

        return (applied, needsFollowUp)
    }

    private func resolveConflict(
        localNote: NoteItem,
        remotePayload: NotepadSyncPayload,
        remoteRecord: CloudSyncRecord
    ) throws -> Bool {
        let localPayload = NotepadSyncPayload(note: localNote)
        let localWins: Bool
        if localNote.updatedAt != remotePayload.updatedAt {
            localWins = localNote.updatedAt > remotePayload.updatedAt
        } else {
            localWins = localPayload.contentHash() >= remotePayload.contentHash()
        }

        if localWins {
            let remoteNote = remotePayload.toNoteItem()
            let copyText = Self.conflictCopyContent(
                originalContent: remoteNote.content,
                originalTitle: remoteNote.derivedTitle
            )
            _ = try notepadStore.createNote(content: copyText)
            try metadata.markClean(
                entityType: CloudSyncDomain.notepad.rawValue,
                entityID: localNote.id,
                systemFields: remoteRecord.systemFields,
                contentHash: localPayload.contentHash(),
                localUpdatedAt: localNote.updatedAt,
                recordName: remoteRecord.recordName
            )
            try metadata.markDirty(
                entityType: CloudSyncDomain.notepad.rawValue,
                entityID: localNote.id,
                contentHash: localPayload.contentHash(),
                localUpdatedAt: localNote.updatedAt,
                recordName: remoteRecord.recordName
            )
            return true
        } else {
            let copyText = Self.conflictCopyContent(
                originalContent: localNote.content,
                originalTitle: localNote.derivedTitle
            )
            _ = try notepadStore.createNote(content: copyText)
            try notepadStore.upsertSyncedNote(remotePayload.toNoteItem())
            try metadata.markClean(
                entityType: CloudSyncDomain.notepad.rawValue,
                entityID: remotePayload.id,
                systemFields: remoteRecord.systemFields,
                contentHash: remotePayload.contentHash(),
                localUpdatedAt: remotePayload.updatedAt,
                recordName: remoteRecord.recordName
            )
            return true
        }
    }

    private func seedUntrackedNotes() throws {
        let existing = notepadStore.notes()
        guard !existing.isEmpty else { return }
        let trackedIDs = Set(try metadata.allRecords(entityType: CloudSyncDomain.notepad.rawValue).map(\.entityID))
        let tombstonedIDs = Set(try metadata.pendingTombstones(entityType: CloudSyncDomain.notepad.rawValue).map(\.entityID))
        for note in existing where !trackedIDs.contains(note.id) && !tombstonedIDs.contains(note.id) {
            try metadata.markDirty(
                entityType: CloudSyncDomain.notepad.rawValue,
                entityID: note.id,
                contentHash: NotepadSyncPayload(note: note).contentHash(),
                localUpdatedAt: note.updatedAt
            )
        }
    }

    private func loadImageAssets(for content: String) -> [String: Data] {
        let names = Self.referencedImageFileNames(in: content)
        guard !names.isEmpty else { return [:] }
        let baseDir = imagesDirectory.standardizedFileURL
        var assets: [String: Data] = [:]
        for name in names {
            let url = baseDir.appendingPathComponent(name).standardizedFileURL
            guard url.deletingLastPathComponent() == baseDir,
                  let data = try? Data(contentsOf: url) else {
                continue
            }
            assets[name] = data
        }
        return assets
    }

    private func writeImageAssets(_ assets: [String: Data]) {
        guard !assets.isEmpty else { return }
        let baseDir = imagesDirectory.standardizedFileURL
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        for (rawName, data) in assets {
            guard let name = Self.validatedImageFileName(rawName) else { continue }
            let target = baseDir.appendingPathComponent(name).standardizedFileURL
            guard target.deletingLastPathComponent() == baseDir else { continue }
            try? data.write(to: target, options: .atomic)
        }
    }
}
