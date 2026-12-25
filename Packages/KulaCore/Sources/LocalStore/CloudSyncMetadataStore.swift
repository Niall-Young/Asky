import CryptoKit
import Foundation

/// Persisted sync metadata for a single local entity tracked by CloudSync.
public struct CloudSyncRecordMeta: Equatable, Hashable, Sendable {
    public let entityType: String
    public let entityID: String
    public let recordName: String
    public let systemFields: Data?
    public let contentHash: String
    public let localUpdatedAt: Date
    public let dirty: Bool

    public init(
        entityType: String,
        entityID: String,
        recordName: String,
        systemFields: Data? = nil,
        contentHash: String = "",
        localUpdatedAt: Date = Date(),
        dirty: Bool = true
    ) {
        self.entityType = entityType
        self.entityID = entityID
        self.recordName = recordName
        self.systemFields = systemFields
        self.contentHash = contentHash
        self.localUpdatedAt = localUpdatedAt
        self.dirty = dirty
    }
}

/// Persisted deletion marker for a locally deleted entity awaiting propagation to iCloud.
public struct CloudSyncTombstoneMeta: Equatable, Hashable, Sendable {
    public let entityType: String
    public let entityID: String
    public let recordName: String
    public let deletedAt: Date
    public let synced: Bool

    public init(
        entityType: String,
        entityID: String,
        recordName: String,
        deletedAt: Date = Date(),
        synced: Bool = false
    ) {
        self.entityType = entityType
        self.entityID = entityID
        self.recordName = recordName
        self.deletedAt = deletedAt
        self.synced = synced
    }
}

/// Thread-safe persistence layer for `cloud_sync_records`, `cloud_sync_tombstones`,
/// and `cloud_sync_engine_state`.
public final class CloudSyncMetadataStore: Sendable {
    private let store: LocalStore

    public init(store: LocalStore) {
        self.store = store
    }

    public convenience init(_ store: LocalStore) {
        self.init(store: store)
    }

    /// Deterministically encodes `(entityType, entityID)` into a CloudKit-safe `recordName`.
    /// ASCII-safe identifiers (such as UUIDs and standard `.md` filenames) remain readable, while
    /// special or non-ASCII identifiers use URL-safe Base64 (or a SHA-256 fallback if overly long).
    public static func recordName(entityType: String, entityID: String) -> String {
        let prefix = "\(entityType):"
        let isSimpleASCII = !entityID.isEmpty
            && !entityID.hasPrefix("b64_")
            && !entityID.hasPrefix("sha_")
            && entityID.unicodeScalars.allSatisfy { scalar in
                (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                    || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                    || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                    || scalar.value == 0x2D // -
                    || scalar.value == 0x2E // .
                    || scalar.value == 0x5F // _
            }
        if isSimpleASCII, prefix.utf8.count + entityID.utf8.count <= 240 {
            return prefix + entityID
        }
        let encoded = Data(entityID.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let b64Candidate = "\(prefix)b64_\(encoded)"
        if b64Candidate.utf8.count <= 240 {
            return b64Candidate
        }
        let digest = SHA256.hash(data: Data(entityID.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(prefix)sha_\(digest)"
    }

    /// Marks an entity as needing upload and clears any tombstone for the same entity.
    public func markDirty(
        entityType: String,
        entityID: String,
        contentHash: String = "",
        localUpdatedAt: Date = Date(),
        recordName: String? = nil
    ) throws {
        let resolvedName = recordName ?? Self.recordName(entityType: entityType, entityID: entityID)
        try store.db.transaction {
            try store.db.run(
                "DELETE FROM cloud_sync_tombstones WHERE entity_type = ? AND entity_id = ?",
                [entityType, entityID]
            )
            try store.db.run("""
                INSERT INTO cloud_sync_records(
                    entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
                ) VALUES (?, ?, ?, NULL, ?, ?, 1)
                ON CONFLICT(entity_type, entity_id) DO UPDATE SET
                    record_name = excluded.record_name,
                    content_hash = CASE
                        WHEN excluded.content_hash != '' THEN excluded.content_hash
                        ELSE cloud_sync_records.content_hash
                    END,
                    local_updated_at = excluded.local_updated_at,
                    dirty = 1
                """, [entityType, entityID, resolvedName, contentHash, localUpdatedAt])
        }
    }

    /// Marks an entity as synced with the cloud and updates its cached hash/system fields.
    public func markClean(
        entityType: String,
        entityID: String,
        systemFields: Data? = nil,
        contentHash: String,
        localUpdatedAt: Date = Date(),
        recordName: String? = nil
    ) throws {
        let resolvedName = recordName ?? Self.recordName(entityType: entityType, entityID: entityID)
        try store.db.transaction {
            try store.db.run(
                "DELETE FROM cloud_sync_tombstones WHERE entity_type = ? AND entity_id = ?",
                [entityType, entityID]
            )
            try store.db.run("""
                INSERT INTO cloud_sync_records(
                    entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
                ) VALUES (?, ?, ?, ?, ?, ?, 0)
                ON CONFLICT(entity_type, entity_id) DO UPDATE SET
                    record_name = excluded.record_name,
                    system_fields = COALESCE(excluded.system_fields, cloud_sync_records.system_fields),
                    content_hash = excluded.content_hash,
                    local_updated_at = excluded.local_updated_at,
                    dirty = 0
                """, [entityType, entityID, resolvedName, systemFields, contentHash, localUpdatedAt])
        }
    }

    /// Records a local deletion tombstone and removes the entity from `cloud_sync_records`.
    public func recordDeletion(
        entityType: String,
        entityID: String,
        deletedAt: Date = Date(),
        recordName: String? = nil
    ) throws {
        let resolvedName = recordName ?? Self.recordName(entityType: entityType, entityID: entityID)
        try store.db.transaction {
            try store.db.run(
                "DELETE FROM cloud_sync_records WHERE entity_type = ? AND entity_id = ?",
                [entityType, entityID]
            )
            try store.db.run("""
                INSERT INTO cloud_sync_tombstones(
                    entity_type, entity_id, record_name, deleted_at, synced
                ) VALUES (?, ?, ?, ?, 0)
                ON CONFLICT(entity_type, entity_id) DO UPDATE SET
                    record_name = excluded.record_name,
                    deleted_at = excluded.deleted_at,
                    synced = 0
                """, [entityType, entityID, resolvedName, deletedAt])
        }
    }

    /// Removes a metadata row without creating a local deletion tombstone (used when applying remote deletions).
    public func removeRecord(entityType: String, entityID: String) throws {
        try store.db.run(
            "DELETE FROM cloud_sync_records WHERE entity_type = ? AND entity_id = ?",
            [entityType, entityID]
        )
    }

    public func clearTombstone(entityType: String, entityID: String) throws {
        try store.db.run(
            "DELETE FROM cloud_sync_tombstones WHERE entity_type = ? AND entity_id = ?",
            [entityType, entityID]
        )
    }

    public func markTombstoneSynced(entityType: String, entityID: String) throws {
        try store.db.run(
            "UPDATE cloud_sync_tombstones SET synced = 1 WHERE entity_type = ? AND entity_id = ?",
            [entityType, entityID]
        )
    }

    public func dirtyRecords(entityType: String? = nil) throws -> [CloudSyncRecordMeta] {
        let rows: [Row]
        if let entityType {
            rows = try store.db.query("""
                SELECT entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
                FROM cloud_sync_records
                WHERE dirty = 1 AND entity_type = ?
                ORDER BY local_updated_at ASC, entity_id ASC
                """, [entityType])
        } else {
            rows = try store.db.query("""
                SELECT entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
                FROM cloud_sync_records
                WHERE dirty = 1
                ORDER BY local_updated_at ASC, entity_type ASC, entity_id ASC
                """)
        }
        return rows.compactMap(Self.decodeRecord)
    }

    public func allRecords(entityType: String? = nil) throws -> [CloudSyncRecordMeta] {
        let rows: [Row]
        if let entityType {
            rows = try store.db.query("""
                SELECT entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
                FROM cloud_sync_records
                WHERE entity_type = ?
                ORDER BY entity_id ASC
                """, [entityType])
        } else {
            rows = try store.db.query("""
                SELECT entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
                FROM cloud_sync_records
                ORDER BY entity_type ASC, entity_id ASC
                """)
        }
        return rows.compactMap(Self.decodeRecord)
    }

    public func record(entityType: String, entityID: String) throws -> CloudSyncRecordMeta? {
        let rows = try store.db.query("""
            SELECT entity_type, entity_id, record_name, system_fields, content_hash, local_updated_at, dirty
            FROM cloud_sync_records
            WHERE entity_type = ? AND entity_id = ?
            LIMIT 1
            """, [entityType, entityID])
        return rows.first.flatMap(Self.decodeRecord)
    }

    public func pendingTombstones(entityType: String? = nil) throws -> [CloudSyncTombstoneMeta] {
        let rows: [Row]
        if let entityType {
            rows = try store.db.query("""
                SELECT entity_type, entity_id, record_name, deleted_at, synced
                FROM cloud_sync_tombstones
                WHERE synced = 0 AND entity_type = ?
                ORDER BY deleted_at ASC, entity_id ASC
                """, [entityType])
        } else {
            rows = try store.db.query("""
                SELECT entity_type, entity_id, record_name, deleted_at, synced
                FROM cloud_sync_tombstones
                WHERE synced = 0
                ORDER BY deleted_at ASC, entity_type ASC, entity_id ASC
                """)
        }
        return rows.compactMap(Self.decodeTombstone)
    }

    public func tombstone(entityType: String, entityID: String) throws -> CloudSyncTombstoneMeta? {
        let rows = try store.db.query("""
            SELECT entity_type, entity_id, record_name, deleted_at, synced
            FROM cloud_sync_tombstones
            WHERE entity_type = ? AND entity_id = ?
            LIMIT 1
            """, [entityType, entityID])
        return rows.first.flatMap(Self.decodeTombstone)
    }

    public func engineState(forKey key: String) throws -> Data? {
        try store.db.query(
            "SELECT data FROM cloud_sync_engine_state WHERE key = ? LIMIT 1",
            [key]
        ).first?.data("data")
    }

    public func setEngineState(_ data: Data?, forKey key: String, updatedAt: Date = Date()) throws {
        if let data {
            try store.db.run("""
                INSERT INTO cloud_sync_engine_state(key, data, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    data = excluded.data,
                    updated_at = excluded.updated_at
                """, [key, data, updatedAt])
        } else {
            try store.db.run("DELETE FROM cloud_sync_engine_state WHERE key = ?", [key])
        }
    }

    public func pendingUploadCount() throws -> Int {
        let dirtyCount = try store.db.scalarInt("SELECT COUNT(*) FROM cloud_sync_records WHERE dirty = 1")
        let tombstoneCount = try store.db.scalarInt("SELECT COUNT(*) FROM cloud_sync_tombstones WHERE synced = 0")
        return dirtyCount + tombstoneCount
    }

    private static func decodeRecord(_ row: Row) -> CloudSyncRecordMeta? {
        guard let entityType = row.string("entity_type"),
              let entityID = row.string("entity_id"),
              let recordName = row.string("record_name") else {
            return nil
        }
        return CloudSyncRecordMeta(
            entityType: entityType,
            entityID: entityID,
            recordName: recordName,
            systemFields: row.data("system_fields"),
            contentHash: row.string("content_hash") ?? "",
            localUpdatedAt: row.date("local_updated_at") ?? Date(timeIntervalSince1970: 0),
            dirty: row.bool("dirty")
        )
    }

    private static func decodeTombstone(_ row: Row) -> CloudSyncTombstoneMeta? {
        guard let entityType = row.string("entity_type"),
              let entityID = row.string("entity_id"),
              let recordName = row.string("record_name") else {
            return nil
        }
        return CloudSyncTombstoneMeta(
            entityType: entityType,
            entityID: entityID,
            recordName: recordName,
            deletedAt: row.date("deleted_at") ?? Date(timeIntervalSince1970: 0),
            synced: row.bool("synced")
        )
    }
}
