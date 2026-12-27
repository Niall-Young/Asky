import Foundation
import Contracts
import LocalStore

struct SnippetSyncPayload: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let content: String
    let keyword: String
    let enabled: Bool
    let createdAt: Date
    let updatedAt: Date
    let attributes: [String: String]?
    let textStyles: [SnippetTextStyleRun]?

    init(snippet: Snippet) {
        self.id = snippet.id
        self.name = snippet.name
        self.content = snippet.content
        self.keyword = snippet.keyword
        self.enabled = snippet.enabled
        self.createdAt = snippet.createdAt
        self.updatedAt = snippet.updatedAt
        self.attributes = snippet.attributes
        self.textStyles = snippet.textStyles
    }

    func toSnippet() -> Snippet {
        var snippet = Snippet(
            id: id,
            name: name,
            content: content,
            keyword: keyword,
            enabled: enabled,
            createdAt: createdAt,
            updatedAt: updatedAt,
            textStyles: textStyles
        )
        snippet.attributes = attributes
        return snippet
    }

    func contentHash() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let normalized = SnippetSyncPayload(
            id: id,
            name: name,
            content: content,
            keyword: keyword,
            enabled: enabled,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            attributes: attributes,
            textStyles: textStyles
        )
        let data = (try? encoder.encode(normalized)) ?? Data()
        return CloudSyncHasher.sha256Hex(data)
    }

    private init(
        id: String,
        name: String,
        content: String,
        keyword: String,
        enabled: Bool,
        createdAt: Date,
        updatedAt: Date,
        attributes: [String: String]?,
        textStyles: [SnippetTextStyleRun]?
    ) {
        self.id = id
        self.name = name
        self.content = content
        self.keyword = keyword
        self.enabled = enabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.attributes = attributes
        self.textStyles = textStyles
    }
}

/// Bidirectional incremental sync adapter for `SnippetStore` with deterministic conflict merging.
public struct SnippetSyncAdapter: Sendable {
    private let snippetStore: SnippetStore
    private let metadata: CloudSyncMetadataStore

    public init(store: LocalStore, metadata: CloudSyncMetadataStore) {
        self.snippetStore = SnippetStore(store)
        self.metadata = metadata
    }

    public func collectOutboundChanges() throws -> CloudSyncBatchPush {
        try seedUntrackedSnippets()

        let dirty = try metadata.dirtyRecords(entityType: CloudSyncDomain.snippets.rawValue)
        var saves: [CloudSyncRecord] = []
        saves.reserveCapacity(dirty.count)

        for meta in dirty {
            guard let snippet = snippetStore.snippet(id: meta.entityID) else {
                try metadata.removeRecord(entityType: CloudSyncDomain.snippets.rawValue, entityID: meta.entityID)
                continue
            }
            let payload = SnippetSyncPayload(snippet: snippet)
            let data = try JSONEncoder().encode(payload)
            saves.append(CloudSyncRecord(
                recordName: meta.recordName,
                recordType: CloudSyncDomain.snippets.recordType,
                domain: .snippets,
                entityID: snippet.id,
                updatedAt: snippet.updatedAt,
                payload: data,
                systemFields: meta.systemFields,
                changeTag: CloudSyncSystemFields.changeTag(from: meta.systemFields)
            ))
        }

        let tombstones = try metadata.pendingTombstones(entityType: CloudSyncDomain.snippets.rawValue)
        let deletions = tombstones.map {
            CloudSyncRecordDeletion(
                recordName: $0.recordName,
                domain: .snippets,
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

        for record in changed where record.domain == .snippets {
            guard let remote = try? JSONDecoder().decode(SnippetSyncPayload.self, from: record.payload),
                  remote.id == record.entityID else {
                continue
            }

            if let tombstone = try metadata.tombstone(entityType: CloudSyncDomain.snippets.rawValue, entityID: remote.id) {
                if tombstone.deletedAt >= remote.updatedAt {
                    continue
                }
                try metadata.clearTombstone(entityType: CloudSyncDomain.snippets.rawValue, entityID: remote.id)
            }

            let local = snippetStore.snippet(id: remote.id)
            let localMeta = try metadata.record(entityType: CloudSyncDomain.snippets.rawValue, entityID: remote.id)

            if let localMeta, !localMeta.dirty, localMeta.localUpdatedAt > remote.updatedAt { continue }
            if localMeta?.dirty == true,
               let remoteTag = record.changeTag ?? CloudSyncSystemFields.changeTag(from: record.systemFields),
               let localTag = CloudSyncSystemFields.changeTag(from: localMeta?.systemFields),
               remoteTag == localTag {
                continue
            }

            guard let local else {
                try snippetStore.upsertSyncedSnippet(remote.toSnippet())
                try metadata.markClean(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: remote.id,
                    systemFields: record.systemFields,
                    contentHash: remote.contentHash(),
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                applied = true
                continue
            }

            let localPayload = SnippetSyncPayload(snippet: local)
            let localHash = localPayload.contentHash()
            let remoteHash = remote.contentHash()

            if localHash == remoteHash {
                if local.updatedAt != remote.updatedAt {
                    try snippetStore.upsertSyncedSnippet(remote.toSnippet())
                }
                try metadata.markClean(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: remote.id,
                    systemFields: record.systemFields,
                    contentHash: remoteHash,
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                continue
            }

            if localMeta?.dirty == true, Self.localWins(local: localPayload, remote: remote) {
                try adoptSystemFieldsAndKeepDirty(
                    entityID: local.id,
                    contentHash: localHash,
                    localUpdatedAt: local.updatedAt,
                    remoteRecord: record
                )
                needsFollowUp = true
            } else {
                try snippetStore.upsertSyncedSnippet(remote.toSnippet())
                try metadata.markClean(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: remote.id,
                    systemFields: record.systemFields,
                    contentHash: remoteHash,
                    localUpdatedAt: remote.updatedAt,
                    recordName: record.recordName
                )
                applied = true
            }
        }

        for deletion in deleted where deletion.domain == .snippets {
            if let prior = try metadata.tombstone(entityType: CloudSyncDomain.snippets.rawValue, entityID: deletion.entityID),
               prior.deletedAt > deletion.deletedAt { continue }
            let local = snippetStore.snippet(id: deletion.entityID)
            if let local, local.updatedAt > deletion.deletedAt {
                continue
            }
            if local != nil {
                try snippetStore.deleteSyncedSnippet(id: deletion.entityID)
                applied = true
            }
            try metadata.recordDeletion(entityType: CloudSyncDomain.snippets.rawValue, entityID: deletion.entityID,
                                        deletedAt: deletion.deletedAt, recordName: deletion.recordName)
            try metadata.markTombstoneSynced(entityType: CloudSyncDomain.snippets.rawValue, entityID: deletion.entityID)
        }

        return (applied, needsFollowUp)
    }

    public func handlePushResult(_ result: CloudSyncBatchPushResult) throws -> (applied: Bool, needsFollowUpPush: Bool) {
        var applied = false
        var needsFollowUp = false

        for saved in result.saved where saved.domain == .snippets {
            let hash = (try? JSONDecoder().decode(SnippetSyncPayload.self, from: saved.payload))?.contentHash()
                ?? CloudSyncHasher.sha256Hex(saved.payload)
            try metadata.markClean(
                entityType: CloudSyncDomain.snippets.rawValue,
                entityID: saved.entityID,
                systemFields: saved.systemFields,
                contentHash: hash,
                localUpdatedAt: saved.updatedAt,
                recordName: saved.recordName
            )
        }

        let deletedSet = Set(result.deletedRecordNames)
        if !deletedSet.isEmpty {
            let pending = try metadata.pendingTombstones(entityType: CloudSyncDomain.snippets.rawValue)
            for tombstone in pending where deletedSet.contains(tombstone.recordName) {
                try metadata.markTombstoneSynced(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: tombstone.entityID
                )
            }
        }

        for conflict in result.conflicts where conflict.server.domain == .snippets {
            guard let serverPayload = try? JSONDecoder().decode(SnippetSyncPayload.self, from: conflict.server.payload) else {
                continue
            }
            let localSnippet = snippetStore.snippet(id: serverPayload.id)
                ?? (try? JSONDecoder().decode(SnippetSyncPayload.self, from: conflict.local.payload))?.toSnippet()

            guard let localSnippet else {
                try snippetStore.upsertSyncedSnippet(serverPayload.toSnippet())
                try metadata.markClean(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: serverPayload.id,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverPayload.contentHash(),
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
                applied = true
                continue
            }

            let localPayload = SnippetSyncPayload(snippet: localSnippet)
            let localHash = localPayload.contentHash()
            let serverHash = serverPayload.contentHash()

            if localHash == serverHash {
                try metadata.markClean(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: serverPayload.id,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: serverPayload.updatedAt,
                    recordName: conflict.server.recordName
                )
            } else if Self.localWins(local: localPayload, remote: serverPayload) {
                try adoptSystemFieldsAndKeepDirty(
                    entityID: localSnippet.id,
                    contentHash: localHash,
                    localUpdatedAt: localSnippet.updatedAt,
                    remoteRecord: conflict.server
                )
                needsFollowUp = true
            } else {
                try snippetStore.upsertSyncedSnippet(serverPayload.toSnippet())
                try metadata.markClean(
                    entityType: CloudSyncDomain.snippets.rawValue,
                    entityID: serverPayload.id,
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

    private static func localWins(local: SnippetSyncPayload, remote: SnippetSyncPayload) -> Bool {
        if local.updatedAt != remote.updatedAt {
            return local.updatedAt > remote.updatedAt
        }
        return local.contentHash() >= remote.contentHash()
    }

    private func adoptSystemFieldsAndKeepDirty(
        entityID: String,
        contentHash: String,
        localUpdatedAt: Date,
        remoteRecord: CloudSyncRecord
    ) throws {
        try metadata.markClean(
            entityType: CloudSyncDomain.snippets.rawValue,
            entityID: entityID,
            systemFields: remoteRecord.systemFields,
            contentHash: contentHash,
            localUpdatedAt: localUpdatedAt,
            recordName: remoteRecord.recordName
        )
        try metadata.markDirty(
            entityType: CloudSyncDomain.snippets.rawValue,
            entityID: entityID,
            contentHash: contentHash,
            localUpdatedAt: localUpdatedAt,
            recordName: remoteRecord.recordName
        )
    }

    private func seedUntrackedSnippets() throws {
        let existing = snippetStore.all()
        guard !existing.isEmpty else { return }
        let trackedIDs = Set(try metadata.allRecords(entityType: CloudSyncDomain.snippets.rawValue).map(\.entityID))
        let tombstonedIDs = Set(try metadata.pendingTombstones(entityType: CloudSyncDomain.snippets.rawValue).map(\.entityID))
        for snippet in existing where !trackedIDs.contains(snippet.id) && !tombstonedIDs.contains(snippet.id) {
            try metadata.markDirty(
                entityType: CloudSyncDomain.snippets.rawValue,
                entityID: snippet.id,
                contentHash: SnippetSyncPayload(snippet: snippet).contentHash(),
                localUpdatedAt: snippet.updatedAt
            )
        }
    }
}
