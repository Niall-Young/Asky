import Foundation
import LocalStore

/// Bidirectional sync adapter for the single whitelisted general settings record (`settings:general-whitelist`).
public struct SettingsSyncAdapter: Sendable {
    public static let entityID = "general-whitelist"

    private let metadata: CloudSyncMetadataStore
    private let bridge: (any CloudSyncSettingsBridge)?

    public init(metadata: CloudSyncMetadataStore, bridge: (any CloudSyncSettingsBridge)?) {
        self.metadata = metadata
        self.bridge = bridge
    }

    public func collectOutboundChanges() async throws -> CloudSyncBatchPush {
        guard let bridge, let exported = await bridge.exportWhitelistedSettings() else {
            return CloudSyncBatchPush()
        }
        let sanitized = exported.sanitized
        let contentHash = sanitized.canonicalContentHash()
        let existing = try metadata.record(entityType: CloudSyncDomain.settings.rawValue, entityID: Self.entityID)

        if let existing, !existing.dirty, existing.contentHash == contentHash {
            return CloudSyncBatchPush()
        }

        try metadata.markDirty(
            entityType: CloudSyncDomain.settings.rawValue,
            entityID: Self.entityID,
            contentHash: contentHash,
            localUpdatedAt: sanitized.updatedAt
        )
        let refreshed = try metadata.record(entityType: CloudSyncDomain.settings.rawValue, entityID: Self.entityID)
        let recordName = refreshed?.recordName
            ?? CloudSyncMetadataStore.recordName(entityType: CloudSyncDomain.settings.rawValue, entityID: Self.entityID)
        let data = try JSONEncoder().encode(sanitized)
        let record = CloudSyncRecord(
            recordName: recordName,
            recordType: CloudSyncDomain.settings.recordType,
            domain: .settings,
            entityID: Self.entityID,
            updatedAt: sanitized.updatedAt,
            payload: data,
            systemFields: refreshed?.systemFields,
            changeTag: CloudSyncSystemFields.changeTag(from: refreshed?.systemFields)
        )
        return CloudSyncBatchPush(saves: [record])
    }

    @discardableResult
    public func applyRemoteChanges(
        changed: [CloudSyncRecord]
    ) async throws -> (applied: Bool, needsFollowUpPush: Bool) {
        guard let bridge else { return (false, false) }

        var applied = false
        var needsFollowUp = false

        for record in changed where record.domain == .settings && record.entityID == Self.entityID {
            guard let decoded = try? JSONDecoder().decode(SyncedGeneralSettingsPayload.self, from: record.payload) else {
                continue
            }
            let remote = decoded.sanitized
            let remoteHash = remote.canonicalContentHash()
            let localMeta = try metadata.record(entityType: CloudSyncDomain.settings.rawValue, entityID: Self.entityID)
            if let localMeta, !localMeta.dirty, localMeta.localUpdatedAt > remote.updatedAt { continue }
            let localExport = await bridge.exportWhitelistedSettings()?.sanitized

            if let localExport,
               let remoteTag = record.changeTag ?? CloudSyncSystemFields.changeTag(from: record.systemFields),
               let localTag = CloudSyncSystemFields.changeTag(from: localMeta?.systemFields),
               remoteTag == localTag,
               (localMeta?.dirty == true || localMeta?.contentHash != localExport.canonicalContentHash()) {
                continue
            }

            if let localExport {
                let localHash = localExport.canonicalContentHash()
                if localHash == remoteHash {
                    try metadata.markClean(
                        entityType: CloudSyncDomain.settings.rawValue,
                        entityID: Self.entityID,
                        systemFields: record.systemFields,
                        contentHash: remoteHash,
                        localUpdatedAt: remote.updatedAt,
                        recordName: record.recordName
                    )
                    continue
                }

                let hasLocalUnsyncedChange = localMeta?.dirty == true || (localMeta != nil && localMeta?.contentHash != localHash)
                if hasLocalUnsyncedChange, Self.localWins(local: localExport, localHash: localHash, remote: remote, remoteHash: remoteHash) {
                    try adoptSystemFieldsAndKeepDirty(
                        contentHash: localHash,
                        localUpdatedAt: localExport.updatedAt,
                        remoteRecord: record
                    )
                    needsFollowUp = true
                    continue
                }
            }

            try await bridge.applyWhitelistedSettings(remote)
            try metadata.markClean(
                entityType: CloudSyncDomain.settings.rawValue,
                entityID: Self.entityID,
                systemFields: record.systemFields,
                contentHash: remoteHash,
                localUpdatedAt: remote.updatedAt,
                recordName: record.recordName
            )
            applied = true
        }

        return (applied, needsFollowUp)
    }

    public func handlePushResult(
        _ result: CloudSyncBatchPushResult
    ) async throws -> (applied: Bool, needsFollowUpPush: Bool) {
        var applied = false
        var needsFollowUp = false

        for saved in result.saved where saved.domain == .settings && saved.entityID == Self.entityID {
            let hash = (try? JSONDecoder().decode(SyncedGeneralSettingsPayload.self, from: saved.payload))?
                .sanitized.canonicalContentHash()
                ?? CloudSyncHasher.sha256Hex(saved.payload)
            try metadata.markClean(
                entityType: CloudSyncDomain.settings.rawValue,
                entityID: Self.entityID,
                systemFields: saved.systemFields,
                contentHash: hash,
                localUpdatedAt: saved.updatedAt,
                recordName: saved.recordName
            )
        }

        guard let bridge else { return (applied, needsFollowUp) }

        for conflict in result.conflicts where conflict.server.domain == .settings && conflict.server.entityID == Self.entityID {
            guard let serverDecoded = try? JSONDecoder().decode(SyncedGeneralSettingsPayload.self, from: conflict.server.payload) else {
                continue
            }
            let server = serverDecoded.sanitized
            let serverHash = server.canonicalContentHash()
            let local = await bridge.exportWhitelistedSettings()?.sanitized
                ?? (try? JSONDecoder().decode(SyncedGeneralSettingsPayload.self, from: conflict.local.payload))?.sanitized

            guard let local else {
                try await bridge.applyWhitelistedSettings(server)
                try metadata.markClean(
                    entityType: CloudSyncDomain.settings.rawValue,
                    entityID: Self.entityID,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: server.updatedAt,
                    recordName: conflict.server.recordName
                )
                applied = true
                continue
            }

            let localHash = local.canonicalContentHash()
            if localHash == serverHash {
                try metadata.markClean(
                    entityType: CloudSyncDomain.settings.rawValue,
                    entityID: Self.entityID,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: server.updatedAt,
                    recordName: conflict.server.recordName
                )
            } else if Self.localWins(local: local, localHash: localHash, remote: server, remoteHash: serverHash) {
                try adoptSystemFieldsAndKeepDirty(
                    contentHash: localHash,
                    localUpdatedAt: local.updatedAt,
                    remoteRecord: conflict.server
                )
                needsFollowUp = true
            } else {
                try await bridge.applyWhitelistedSettings(server)
                try metadata.markClean(
                    entityType: CloudSyncDomain.settings.rawValue,
                    entityID: Self.entityID,
                    systemFields: conflict.server.systemFields,
                    contentHash: serverHash,
                    localUpdatedAt: server.updatedAt,
                    recordName: conflict.server.recordName
                )
                applied = true
            }
        }

        return (applied, needsFollowUp)
    }

    private static func localWins(
        local: SyncedGeneralSettingsPayload,
        localHash: String,
        remote: SyncedGeneralSettingsPayload,
        remoteHash: String
    ) -> Bool {
        if local.updatedAt != remote.updatedAt {
            return local.updatedAt > remote.updatedAt
        }
        return localHash >= remoteHash
    }

    private func adoptSystemFieldsAndKeepDirty(
        contentHash: String,
        localUpdatedAt: Date,
        remoteRecord: CloudSyncRecord
    ) throws {
        try metadata.markClean(
            entityType: CloudSyncDomain.settings.rawValue,
            entityID: Self.entityID,
            systemFields: remoteRecord.systemFields,
            contentHash: contentHash,
            localUpdatedAt: localUpdatedAt,
            recordName: remoteRecord.recordName
        )
        try metadata.markDirty(
            entityType: CloudSyncDomain.settings.rawValue,
            entityID: Self.entityID,
            contentHash: contentHash,
            localUpdatedAt: localUpdatedAt,
            recordName: remoteRecord.recordName
        )
    }
}
