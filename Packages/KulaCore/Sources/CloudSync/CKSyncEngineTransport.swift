import CloudKit
import Foundation
import os
import LocalStore

/// Production CloudKit transport backed by `CKSyncEngine` and a private custom record zone (`AskySyncZone`).
/// Strictly verifies CloudKit entitlements before ever touching `CKContainer` or `CKSyncEngine`.
public actor CKSyncEngineTransport: CloudSyncTransport {
    private enum FieldKey {
        static let domain = "domain"
        static let entityID = "entityID"
        static let updatedAt = "updatedAt"
        static let payload = "payload"
        static let assetNames = "assetNames"
        static let assetPrefix = "asset_"
    }

    private let containerID: String
    private let metadata: CloudSyncMetadataStore
    private let entitlementChecker: any CloudSyncEntitlementChecking
    private let zoneID = CKRecordZone.ID(zoneName: CloudSyncConstants.zoneName, ownerName: CKCurrentUserDefaultName)

    private var cachedContainer: CKContainer?
    private var zoneReady = false
    private var syncEngine: CKSyncEngine?
    private var engineDelegate: SyncEngineDelegateBridge?

    public init(
        containerID: String = CloudSyncConstants.defaultContainerID,
        metadata: CloudSyncMetadataStore,
        entitlementChecker: any CloudSyncEntitlementChecking = SystemCloudSyncEntitlementChecker()
    ) {
        self.containerID = containerID
        self.metadata = metadata
        self.entitlementChecker = entitlementChecker
    }

    public func checkAccountAvailability() async -> CloudSyncAvailability {
        guard entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID) else {
            return .entitlementUnavailable
        }
        guard let container = resolvedContainer() else {
            return .entitlementUnavailable
        }
        do {
            let status = try await container.accountStatus()
            switch status {
            case .available:
                return .available
            case .noAccount:
                return .accountUnavailable(reason: "noAccount")
            case .restricted:
                return .accountUnavailable(reason: "restricted")
            case .temporarilyUnavailable:
                return .accountUnavailable(reason: "temporarilyUnavailable")
            case .couldNotDetermine:
                return .accountUnavailable(reason: "couldNotDetermine")
            @unknown default:
                return .accountUnavailable(reason: "unknown")
            }
        } catch {
            return .accountUnavailable(reason: error.localizedDescription)
        }
    }

    public func startEngineIfSupported(onRemoteChange: @escaping @Sendable () -> Void) async {
        guard syncEngine == nil else { return }
        guard entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID),
              let container = resolvedContainer() else {
            return
        }
        let savedState: CKSyncEngine.State.Serialization? = (try? metadata.engineState(
            forKey: CloudSyncConstants.ckSyncEngineStateKey
        )).flatMap { data in
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }
        let delegate = SyncEngineDelegateBridge(
            metadata: metadata,
            onRemoteChange: onRemoteChange
        )
        let config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: delegate
        )
        self.engineDelegate = delegate
        self.syncEngine = CKSyncEngine(config)
    }

    public func stopEngine() async {
        syncEngine = nil
        engineDelegate?.invalidate()
        engineDelegate = nil
    }

    public func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        guard entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID),
              let container = resolvedContainer() else {
            throw CloudSyncTransportError.entitlementUnavailable
        }
        let db = container.privateCloudDatabase
        try await ensureZoneExists(in: db)

        let previousToken = token.flatMap { Self.decodeChangeToken($0) }
        let changes = try await db.recordZoneChanges(inZoneWith: zoneID, since: previousToken)

        var changedRecords: [CloudSyncRecord] = []
        for modification in changes.modificationResultsByID.values {
            if case .success(let modified) = modification,
               let decoded = Self.decodeCloudSyncRecord(from: modified.record) {
                changedRecords.append(decoded)
            }
        }

        var deletedRecords: [CloudSyncRecordDeletion] = []
        for deletion in changes.deletions {
            let recordName = deletion.recordID.recordName
            if let domain = CloudSyncDomain(recordType: deletion.recordType)
                ?? Self.inferDomain(fromRecordName: recordName) {
                let entityID = Self.inferEntityID(fromRecordName: recordName, domain: domain)
                deletedRecords.append(CloudSyncRecordDeletion(
                    recordName: recordName,
                    domain: domain,
                    entityID: entityID,
                    deletedAt: Date()
                ))
            }
        }

        let nextToken = Self.encodeChangeToken(changes.changeToken)
        return CloudSyncFetchResult(
            changedRecords: changedRecords,
            deletedRecords: deletedRecords,
            serverChangeToken: nextToken,
            moreComing: changes.moreComing
        )
    }

    public func pushChanges(_ batch: CloudSyncBatchPush) async throws -> CloudSyncBatchPushResult {
        guard entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID),
              let container = resolvedContainer() else {
            throw CloudSyncTransportError.entitlementUnavailable
        }
        guard !batch.isEmpty else { return CloudSyncBatchPushResult() }

        let db = container.privateCloudDatabase
        try await ensureZoneExists(in: db)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AskyCloudSyncAssets-\(UUID().uuidString)", isDirectory: true)
        var createdTempDir = false
        defer {
            if createdTempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        var recordsToSave: [CKRecord] = []
        var localByName: [String: CloudSyncRecord] = [:]
        recordsToSave.reserveCapacity(batch.saves.count)

        for item in batch.saves {
            localByName[item.recordName] = item
            let ckRecord = makeCKRecord(from: item)
            if !item.assets.isEmpty {
                if !createdTempDir {
                    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    createdTempDir = true
                }
                let sortedNames = item.assets.keys.sorted()
                ckRecord[FieldKey.assetNames] = sortedNames as CKRecordValue
                for (index, assetName) in sortedNames.enumerated() {
                    guard let assetData = item.assets[assetName] else { continue }
                    let fileURL = tempDir.appendingPathComponent("\(UUID().uuidString)-\(index).bin")
                    try assetData.write(to: fileURL, options: .atomic)
                    ckRecord["\(FieldKey.assetPrefix)\(index)"] = CKAsset(fileURL: fileURL)
                }
            } else {
                ckRecord[FieldKey.assetNames] = nil
            }
            recordsToSave.append(ckRecord)
        }

        let recordIDsToDelete = batch.deletions.map {
            CKRecord.ID(recordName: $0.recordName, zoneID: zoneID)
        }

        let response = try await db.modifyRecords(
            saving: recordsToSave,
            deleting: recordIDsToDelete,
            savePolicy: .ifServerRecordUnchanged,
            atomically: false
        )

        var saved: [CloudSyncRecord] = []
        var conflicts: [CloudSyncConflict] = []
        var failed: [String: String] = [:]

        for (recordID, result) in response.saveResults {
            switch result {
            case .success(let ckRecord):
                if let decoded = Self.decodeCloudSyncRecord(from: ckRecord, fallbackLocal: localByName[recordID.recordName]) {
                    saved.append(decoded)
                }
            case .failure(let error):
                if let ckError = error as? CKError,
                   ckError.code == .serverRecordChanged,
                   let serverCKRecord = ckError.serverRecord,
                   let local = localByName[recordID.recordName],
                   let server = Self.decodeCloudSyncRecord(from: serverCKRecord) {
                    conflicts.append(CloudSyncConflict(local: local, server: server))
                } else {
                    failed[recordID.recordName] = error.localizedDescription
                }
            }
        }

        var deletedNames: [String] = []
        for (recordID, result) in response.deleteResults {
            switch result {
            case .success:
                deletedNames.append(recordID.recordName)
            case .failure(let error):
                if let ckError = error as? CKError, ckError.code == .unknownItem {
                    deletedNames.append(recordID.recordName)
                } else {
                    failed[recordID.recordName] = error.localizedDescription
                }
            }
        }

        return CloudSyncBatchPushResult(
            saved: saved,
            deletedRecordNames: deletedNames,
            conflicts: conflicts,
            failedRecordNames: failed
        )
    }

    private func resolvedContainer() -> CKContainer? {
        if let cachedContainer { return cachedContainer }
        guard entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID) else {
            return nil
        }
        let container = CKContainer(identifier: containerID)
        cachedContainer = container
        return container
    }

    private func ensureZoneExists(in database: CKDatabase) async throws {
        guard !zoneReady else { return }
        let zone = CKRecordZone(zoneID: zoneID)
        _ = try await database.save(zone)
        zoneReady = true
    }

    private func makeCKRecord(from item: CloudSyncRecord) -> CKRecord {
        let record: CKRecord
        if let systemFields = item.systemFields,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) {
            unarchiver.requiresSecureCoding = true
            let restored = CKRecord(coder: unarchiver)
            unarchiver.finishDecoding()
            record = restored ?? CKRecord(
                recordType: item.recordType,
                recordID: CKRecord.ID(recordName: item.recordName, zoneID: zoneID)
            )
        } else {
            record = CKRecord(
                recordType: item.recordType,
                recordID: CKRecord.ID(recordName: item.recordName, zoneID: zoneID)
            )
        }
        record[FieldKey.domain] = item.domain.rawValue as CKRecordValue
        record[FieldKey.entityID] = item.entityID as CKRecordValue
        record[FieldKey.updatedAt] = item.updatedAt as CKRecordValue
        record[FieldKey.payload] = item.payload as CKRecordValue
        return record
    }

    private static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func encodeChangeToken(_ token: CKServerChangeToken) -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    private static func decodeChangeToken(_ data: Data) -> CKServerChangeToken? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    private static func decodeCloudSyncRecord(
        from record: CKRecord,
        fallbackLocal: CloudSyncRecord? = nil
    ) -> CloudSyncRecord? {
        let domainRaw = record[FieldKey.domain] as? String
        guard let domain = domainRaw.flatMap(CloudSyncDomain.init(rawValue:))
                ?? CloudSyncDomain(recordType: record.recordType)
                ?? fallbackLocal?.domain else {
            return nil
        }
        let entityID = (record[FieldKey.entityID] as? String)
            ?? fallbackLocal?.entityID
            ?? inferEntityID(fromRecordName: record.recordID.recordName, domain: domain)
        let updatedAt = (record[FieldKey.updatedAt] as? Date)
            ?? record.modificationDate
            ?? fallbackLocal?.updatedAt
            ?? Date()
        let payload = (record[FieldKey.payload] as? Data) ?? fallbackLocal?.payload ?? Data()

        var assets: [String: Data] = [:]
        if let names = record[FieldKey.assetNames] as? [String] {
            for (index, name) in names.enumerated() {
                if let asset = record["\(FieldKey.assetPrefix)\(index)"] as? CKAsset,
                   let fileURL = asset.fileURL,
                   let data = try? Data(contentsOf: fileURL) {
                    assets[name] = data
                }
            }
        } else if let fallbackAssets = fallbackLocal?.assets {
            assets = fallbackAssets
        }

        return CloudSyncRecord(
            recordName: record.recordID.recordName,
            recordType: record.recordType,
            domain: domain,
            entityID: entityID,
            updatedAt: updatedAt,
            payload: payload,
            assets: assets,
            systemFields: encodeSystemFields(of: record),
            changeTag: record.recordChangeTag
        )
    }

    private static func inferDomain(fromRecordName recordName: String) -> CloudSyncDomain? {
        guard let colon = recordName.firstIndex(of: ":") else { return nil }
        return CloudSyncDomain(rawValue: String(recordName[..<colon]))
    }

    private static func inferEntityID(fromRecordName recordName: String, domain: CloudSyncDomain) -> String {
        let prefix = "\(domain.rawValue):"
        guard recordName.hasPrefix(prefix) else { return recordName }
        let suffix = String(recordName.dropFirst(prefix.count))
        if suffix.hasPrefix("b64_") {
            var base64 = String(suffix.dropFirst(4))
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let remainder = base64.count % 4
            if remainder > 0 {
                base64 += String(repeating: "=", count: 4 - remainder)
            }
            if let data = Data(base64Encoded: base64),
               let decoded = String(data: data, encoding: .utf8) {
                return decoded
            }
        }
        return suffix
    }
}

/// Bridges `CKSyncEngineDelegate` callbacks to `CloudSyncMetadataStore` and the coordinator's remote-change hook.
private final class SyncEngineDelegateBridge: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    private let metadata: CloudSyncMetadataStore
    private let handlerLock: OSAllocatedUnfairLock<(@Sendable () -> Void)?>

    init(metadata: CloudSyncMetadataStore, onRemoteChange: @escaping @Sendable () -> Void) {
        self.metadata = metadata
        self.handlerLock = OSAllocatedUnfairLock(initialState: onRemoteChange)
    }

    func invalidate() {
        handlerLock.withLock { $0 = nil }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .stateUpdate(let stateUpdate):
            if let data = try? JSONEncoder().encode(stateUpdate.stateSerialization) {
                try? metadata.setEngineState(data, forKey: CloudSyncConstants.ckSyncEngineStateKey)
            }
        case .fetchedDatabaseChanges, .fetchedRecordZoneChanges:
            let handler = handlerLock.withLock { $0 }
            handler?()
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) -> CKSyncEngine.RecordZoneChangeBatch? {
        nil
    }
}

/// Extracts optimistic-concurrency `changeTag` values from either `InMemoryCloudServer`
/// or archived `CKRecord` system fields.
enum CloudSyncSystemFields {
    static func changeTag(from data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        if let simulated = InMemoryCloudServer.changeTag(fromSystemFields: data) {
            return simulated
        }
        if let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = true
            let record = CKRecord(coder: unarchiver)
            unarchiver.finishDecoding()
            return record?.recordChangeTag
        }
        return nil
    }
}
