import Foundation
import LocalStore
import ToolService

struct MemoryFileSyncPayload: Codable, Equatable, Sendable {
    let fileName: String
    let content: String
    let updatedAt: Date

    func contentHash() -> String {
        CloudSyncHasher.sha256Hex(content)
    }
}

/// Bidirectional sync adapter for `MarkdownMemoryFolder` (`SOUL.md`, `MEMORY.md`, and root `*.md` topic files).
/// Strictly excludes `.previous/` and hidden files/subdirectories, never deletes `SOUL.md`/`MEMORY.md`
/// via remote tombstones, and atomically archives overwritten local files to `.previous/<fileName>`.
public struct MemorySyncAdapter: Sendable {
    private let memoryFolder: MarkdownMemoryFolder
    private let metadata: CloudSyncMetadataStore

    public init(memoryFolder: MarkdownMemoryFolder, metadata: CloudSyncMetadataStore) {
        self.memoryFolder = memoryFolder
        self.metadata = metadata
    }

    public static func isProtectedCoreFile(_ fileName: String) -> Bool {
        fileName.caseInsensitiveCompare(MarkdownMemoryFolder.soulName) == .orderedSame
            || fileName.caseInsensitiveCompare(MarkdownMemoryFolder.indexName) == .orderedSame
    }

    public static func isValidSyncedFileName(_ raw: String) -> Bool {
        guard !raw.isEmpty,
              !raw.hasPrefix("."),
              !raw.contains("/"),
              !raw.contains("\\"),
              !raw.contains(".."),
              !raw.contains("\0"),
              raw.lowercased().hasSuffix(".md") else {
            return false
        }
        return true
    }

    /// Scans `memoryFolder.root` to detect local additions, edits, and topic deletions.
    public func scanLocalChanges() throws {
        let diskFiles = listEligibleDiskFiles()
        let diskByName = Dictionary(uniqueKeysWithValues: diskFiles.map { ($0.name, $0) })

        for file in diskFiles {
            let hash = CloudSyncHasher.sha256Hex(file.content)
            let existing = try metadata.record(entityType: CloudSyncDomain.memory.rawValue, entityID: file.name)
            if existing == nil || existing?.contentHash != hash {
                try metadata.markDirty(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: file.name,
                    contentHash: hash,
                    localUpdatedAt: file.updatedAt
                )
            }
        }

        let tracked = try metadata.allRecords(entityType: CloudSyncDomain.memory.rawValue)
        for meta in tracked where diskByName[meta.entityID] == nil {
            if Self.isProtectedCoreFile(meta.entityID) {
                try metadata.removeRecord(entityType: CloudSyncDomain.memory.rawValue, entityID: meta.entityID)
            } else {
                try metadata.recordDeletion(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: meta.entityID,
                    deletedAt: Date(),
                    recordName: meta.recordName
                )
            }
        }
    }

    public func collectOutboundChanges() throws -> CloudSyncBatchPush {
        try scanLocalChanges()

        let dirty = try metadata.dirtyRecords(entityType: CloudSyncDomain.memory.rawValue)
        var saves: [CloudSyncRecord] = []
        saves.reserveCapacity(dirty.count)

        for meta in dirty {
            guard Self.isValidSyncedFileName(meta.entityID),
                  let file = readDiskFile(named: meta.entityID) else {
                continue
            }
            let payload = MemoryFileSyncPayload(
                fileName: file.name,
                content: file.content,
                updatedAt: max(file.updatedAt, meta.localUpdatedAt)
            )
            let data = try JSONEncoder().encode(payload)
            saves.append(CloudSyncRecord(
                recordName: meta.recordName,
                recordType: CloudSyncDomain.memory.recordType,
                domain: .memory,
                entityID: file.name,
                updatedAt: payload.updatedAt,
                payload: data,
                systemFields: meta.systemFields,
                changeTag: CloudSyncSystemFields.changeTag(from: meta.systemFields)
            ))
        }

        let tombstones = try metadata.pendingTombstones(entityType: CloudSyncDomain.memory.rawValue)
        let deletions = tombstones.compactMap { tombstone -> CloudSyncRecordDeletion? in
            guard !Self.isProtectedCoreFile(tombstone.entityID) else { return nil }
            return CloudSyncRecordDeletion(
                recordName: tombstone.recordName,
                domain: .memory,
                entityID: tombstone.entityID,
                deletedAt: tombstone.deletedAt
            )
        }

        return CloudSyncBatchPush(saves: saves, deletions: deletions)
    }

    @discardableResult
    public func applyRemoteChanges(
        changed: [CloudSyncRecord],
        deleted: [CloudSyncRecordDeletion]
    ) throws -> (applied: Bool, needsFollowUpPush: Bool) {
        try scanLocalChanges()

        var applied = false
        var needsFollowUp = false

        for record in changed where record.domain == .memory {
            guard let remote = try? JSONDecoder().decode(MemoryFileSyncPayload.self, from: record.payload),
                  Self.isValidSyncedFileName(remote.fileName) else {
                continue
            }

            if let tombstone = try metadata.tombstone(entityType: CloudSyncDomain.memory.rawValue, entityID: remote.fileName),
               !tombstone.synced {
                if !Self.isProtectedCoreFile(remote.fileName), tombstone.deletedAt >= remote.updatedAt {
                    continue
                }
                try metadata.clearTombstone(entityType: CloudSyncDomain.memory.rawValue, entityID: remote.fileName)
            }

            let localFile = readDiskFile(named: remote.fileName)
            let localMeta = try metadata.record(entityType: CloudSyncDomain.memory.rawValue, entityID: remote.fileName)
            let remoteHash = remote.contentHash()

            if localMeta?.dirty == true,
               let remoteTag = record.changeTag ?? CloudSyncSystemFields.changeTag(from: record.systemFields),
               let localTag = CloudSyncSystemFields.changeTag(from: localMeta?.systemFields),
               remoteTag == localTag {
                continue
            }

            guard let localFile else {
                try writeDiskFile(named: remote.fileName, content: remote.content, backupPrevious: nil)
                try metadata.markClean(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: remote.fileName,
                    systemFields: record.systemFields,
                    contentHash: remoteHash,
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                applied = true
                continue
            }

            let localHash = CloudSyncHasher.sha256Hex(localFile.content)
            if localHash == remoteHash {
                try metadata.markClean(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: remote.fileName,
                    systemFields: record.systemFields,
                    contentHash: remoteHash,
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                continue
            }

            let localTime = localMeta?.localUpdatedAt ?? localFile.updatedAt
            if localMeta?.dirty == true, Self.localWins(localUpdatedAt: localTime, localHash: localHash, remote: remote) {
                try adoptSystemFieldsAndKeepDirty(
                    fileName: remote.fileName,
                    contentHash: localHash,
                    localUpdatedAt: localTime,
                    remoteRecord: record
                )
                needsFollowUp = true
            } else {
                try writeDiskFile(named: remote.fileName, content: remote.content, backupPrevious: localFile.content)
                try metadata.markClean(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: remote.fileName,
                    systemFields: record.systemFields,
                    contentHash: remoteHash,
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                applied = true
            }
        }

        for deletion in deleted where deletion.domain == .memory {
            guard Self.isValidSyncedFileName(deletion.entityID),
                  !Self.isProtectedCoreFile(deletion.entityID) else {
                continue
            }
            let localFile = readDiskFile(named: deletion.entityID)
            let localMeta = try metadata.record(entityType: CloudSyncDomain.memory.rawValue, entityID: deletion.entityID)
            if let localFile, localMeta?.dirty == true,
               (localMeta?.localUpdatedAt ?? localFile.updatedAt) > deletion.deletedAt {
                continue
            }
            if let localFile {
                try archivePreviousContent(localFile.content, fileName: deletion.entityID)
                let url = memoryFolder.root.appendingPathComponent(deletion.entityID)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                applied = true
            }
            try metadata.removeRecord(entityType: CloudSyncDomain.memory.rawValue, entityID: deletion.entityID)
            try metadata.clearTombstone(entityType: CloudSyncDomain.memory.rawValue, entityID: deletion.entityID)
        }

        return (applied, needsFollowUp)
    }

    public func handlePushResult(_ result: CloudSyncBatchPushResult) throws -> (applied: Bool, needsFollowUpPush: Bool) {
        var applied = false
        var needsFollowUp = false

        for saved in result.saved where saved.domain == .memory {
            let hash = (try? JSONDecoder().decode(MemoryFileSyncPayload.self, from: saved.payload))?.contentHash()
                ?? CloudSyncHasher.sha256Hex(saved.payload)
            try metadata.markClean(
                entityType: CloudSyncDomain.memory.rawValue,
                entityID: saved.entityID,
                systemFields: saved.systemFields,
                contentHash: hash,
                localUpdatedAt: saved.updatedAt,
                recordName: saved.recordName
            )
        }

        let deletedSet = Set(result.deletedRecordNames)
        if !deletedSet.isEmpty {
            let pending = try metadata.pendingTombstones(entityType: CloudSyncDomain.memory.rawValue)
            for tombstone in pending where deletedSet.contains(tombstone.recordName) {
                try metadata.markTombstoneSynced(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: tombstone.entityID
                )
            }
        }

        for conflict in result.conflicts where conflict.server.domain == .memory {
            guard let serverPayload = try? JSONDecoder().decode(MemoryFileSyncPayload.self, from: conflict.server.payload),
                  Self.isValidSyncedFileName(serverPayload.fileName) else {
                continue
            }
            let localFile = readDiskFile(named: serverPayload.fileName)
            let localMeta = try metadata.record(entityType: CloudSyncDomain.memory.rawValue, entityID: serverPayload.fileName)
            let serverHash = serverPayload.contentHash()

            guard let localFile else {
                try writeDiskFile(named: serverPayload.fileName, content: serverPayload.content, backupPrevious: nil)
                try metadata.markClean(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: serverPayload.fileName,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
                applied = true
                continue
            }

            let localHash = CloudSyncHasher.sha256Hex(localFile.content)
            if localHash == serverHash {
                try metadata.markClean(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: serverPayload.fileName,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
                continue
            }

            let localTime = localMeta?.localUpdatedAt ?? localFile.updatedAt
            if Self.localWins(localUpdatedAt: localTime, localHash: localHash, remote: serverPayload) {
                try adoptSystemFieldsAndKeepDirty(
                    fileName: serverPayload.fileName,
                    contentHash: localHash,
                    localUpdatedAt: localTime,
                    remoteRecord: conflict.server
                )
                needsFollowUp = true
            } else {
                try writeDiskFile(named: serverPayload.fileName, content: serverPayload.content, backupPrevious: localFile.content)
                try metadata.markClean(
                    entityType: CloudSyncDomain.memory.rawValue,
                    entityID: serverPayload.fileName,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
                applied = true
            }
        }

        return (applied, needsFollowUp)
    }

    private struct DiskMemoryFile {
        let name: String
        let content: String
        let updatedAt: Date
    }

    private func listEligibleDiskFiles() -> [DiskMemoryFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: memoryFolder.root,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [DiskMemoryFile] = []
        for url in urls {
            let name = url.lastPathComponent
            guard Self.isValidSyncedFileName(name) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory != true, values?.isRegularFile != false else { continue }
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let mtime = values?.contentModificationDate ?? Date()
            files.append(DiskMemoryFile(name: name, content: content, updatedAt: mtime))
        }
        return files.sorted { $0.name < $1.name }
    }

    private func readDiskFile(named name: String) -> DiskMemoryFile? {
        guard Self.isValidSyncedFileName(name) else { return nil }
        let rootURL = memoryFolder.root.standardizedFileURL
        let fileURL = rootURL.appendingPathComponent(name).standardizedFileURL
        guard fileURL.deletingLastPathComponent() == rootURL,
              FileManager.default.fileExists(atPath: fileURL.path),
              let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return nil
        }
        let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
        return DiskMemoryFile(name: name, content: content, updatedAt: values?.contentModificationDate ?? Date())
    }

    private func archivePreviousContent(_ previous: String, fileName: String) throws {
        guard !previous.isEmpty, Self.isValidSyncedFileName(fileName) else { return }
        let backupDir = memoryFolder.root.appendingPathComponent(".previous", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let target = backupDir.appendingPathComponent(fileName).standardizedFileURL
        guard target.deletingLastPathComponent() == backupDir else { return }
        try previous.write(to: target, atomically: true, encoding: .utf8)
    }

    private func writeDiskFile(named name: String, content: String, backupPrevious: String?) throws {
        guard Self.isValidSyncedFileName(name) else { return }
        let rootURL = memoryFolder.root.standardizedFileURL
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        if let backupPrevious, backupPrevious != content {
            try archivePreviousContent(backupPrevious, fileName: name)
        }
        let target = rootURL.appendingPathComponent(name).standardizedFileURL
        guard target.deletingLastPathComponent() == rootURL else { return }
        try content.write(to: target, atomically: true, encoding: .utf8)
    }

    private static func localWins(
        localUpdatedAt: Date,
        localHash: String,
        remote: MemoryFileSyncPayload
    ) -> Bool {
        if localUpdatedAt != remote.updatedAt {
            return localUpdatedAt > remote.updatedAt
        }
        return localHash >= remote.contentHash()
    }

    private func adoptSystemFieldsAndKeepDirty(
        fileName: String,
        contentHash: String,
        localUpdatedAt: Date,
        remoteRecord: CloudSyncRecord
    ) throws {
        try metadata.markClean(
            entityType: CloudSyncDomain.memory.rawValue,
            entityID: fileName,
            systemFields: remoteRecord.systemFields,
            contentHash: contentHash,
            localUpdatedAt: localUpdatedAt,
            recordName: remoteRecord.recordName
        )
        try metadata.markDirty(
            entityType: CloudSyncDomain.memory.rawValue,
            entityID: fileName,
            contentHash: contentHash,
            localUpdatedAt: localUpdatedAt,
            recordName: remoteRecord.recordName
        )
    }
}
