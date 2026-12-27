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

/// Only the two core documents are replicated. Legacy records are drained on receipt.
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
        raw == MarkdownMemoryFolder.soulName || raw == MarkdownMemoryFolder.indexName
    }

    private static func isLegacyFile(_ raw: String) -> Bool {
        guard !isProtectedCoreFile(raw) else { return false }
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

    public func scanLocalChanges() throws {
        try memoryFolder.migrateLegacyDocuments()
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
            if !Self.isLegacyFile(meta.entityID) {
                try metadata.removeRecord(entityType: CloudSyncDomain.memory.rawValue, entityID: meta.entityID)
            } else if !FileManager.default.fileExists(atPath: memoryFolder.root.appendingPathComponent(meta.entityID).path) {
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
            guard Self.isLegacyFile(tombstone.entityID) else { return nil }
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

        let domain = CloudSyncDomain.memory.rawValue
        // Retain acknowledged legacy deletions as a watermark across fetch batches.
        for deletion in deleted where deletion.domain == .memory && Self.isLegacyFile(deletion.entityID) {
            if let prior = try metadata.tombstone(entityType: domain, entityID: deletion.entityID),
               prior.deletedAt > deletion.deletedAt { continue }
            try metadata.recordDeletion(entityType: domain, entityID: deletion.entityID,
                                        deletedAt: deletion.deletedAt, recordName: deletion.recordName)
            try metadata.markTombstoneSynced(entityType: domain, entityID: deletion.entityID)
        }

        for record in changed where record.domain == .memory {
            guard let remote = try? JSONDecoder().decode(MemoryFileSyncPayload.self, from: record.payload),
                  remote.fileName == record.entityID else { continue }
            if Self.isLegacyFile(remote.fileName) {
                if let deletion = try metadata.tombstone(entityType: domain, entityID: remote.fileName),
                   deletion.deletedAt >= remote.updatedAt { continue }
                try memoryFolder.absorbLegacyCloudDocument(remote.content, name: remote.fileName)
                try metadata.recordDeletion(entityType: CloudSyncDomain.memory.rawValue, entityID: remote.fileName,
                                            recordName: record.recordName)
                try scanLocalChanges()
                applied = true
                needsFollowUp = true
                continue
            }
            guard Self.isValidSyncedFileName(remote.fileName) else { continue }

            let localFile = readDiskFile(named: remote.fileName)
            let localMeta = try metadata.record(entityType: CloudSyncDomain.memory.rawValue, entityID: remote.fileName)
            if let localMeta, !localMeta.dirty, localMeta.localUpdatedAt > remote.updatedAt { continue }
            let remoteHash = remote.contentHash()

            if localMeta?.dirty == true,
               let remoteTag = record.changeTag ?? CloudSyncSystemFields.changeTag(from: record.systemFields),
               let localTag = CloudSyncSystemFields.changeTag(from: localMeta?.systemFields),
               remoteTag == localTag {
                continue
            }

            if remote.fileName == MarkdownMemoryFolder.indexName {
                var content = MarkdownMemoryFolder.removingLegacyCatalog(remote.content)
                if let localFile, localMeta?.dirty == true, localFile.content != content {
                    // Concurrent migration on two Macs must not let a later timestamp discard either import.
                    let localWins = Self.localWins(localUpdatedAt: localMeta?.localUpdatedAt ?? localFile.updatedAt,
                                                   localHash: CloudSyncHasher.sha256Hex(localFile.content), remote: remote)
                    let newer = localWins ? localFile.content : content
                    let older = localWins ? content : localFile.content
                    content = MarkdownMemoryFolder.joiningConcurrentEdits(newer: newer, older: older)
                }
                if content != localFile?.content {
                    try memoryFolder.replaceFile(remote.fileName, content: content, ifMatching: localFile?.content ?? "")
                    applied = true
                }
                if content != remote.content {
                    try adoptSystemFieldsAndKeepDirty(fileName: remote.fileName, contentHash: CloudSyncHasher.sha256Hex(content),
                                                      localUpdatedAt: Date(), remoteRecord: record)
                    needsFollowUp = true
                } else {
                    try metadata.markClean(entityType: CloudSyncDomain.memory.rawValue, entityID: remote.fileName,
                                           systemFields: record.systemFields, contentHash: remoteHash,
                                           localUpdatedAt: remote.updatedAt, recordName: record.recordName)
                }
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

        return (applied, needsFollowUp)
    }

    public func handlePushResult(_ result: CloudSyncBatchPushResult) throws -> (applied: Bool, needsFollowUpPush: Bool) {
        var applied = false
        var needsFollowUp = false

        for saved in result.saved where saved.domain == .memory && Self.isValidSyncedFileName(saved.entityID) {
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

        if !result.conflicts.isEmpty {
            (applied, needsFollowUp) = try applyRemoteChanges(changed: result.conflicts.map(\.server), deleted: [])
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
