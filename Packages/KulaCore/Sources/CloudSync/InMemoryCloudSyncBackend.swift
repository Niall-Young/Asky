import Foundation
import os

/// Shared in-memory cloud server for deterministic headless multi-device sync tests.
public actor InMemoryCloudServer {
    private struct StoredRecord {
        let revision: UInt64
        let record: CloudSyncRecord
    }

    private struct StoredDeletion {
        let revision: UInt64
        let deletion: CloudSyncRecordDeletion
    }

    private struct ChangeTokenPayload: Codable {
        let revision: UInt64
    }

    private struct SystemFieldsPayload: Codable {
        let changeTag: String
    }

    private var revision: UInt64 = 0
    private var records: [String: StoredRecord] = [:]
    private var deletions: [String: StoredDeletion] = [:]
    private var isOffline = false
    private var accountAvailability: CloudSyncAvailability = .available
    private var remoteChangeHandlers: [String: @Sendable () -> Void] = [:]

    public private(set) var pushCallCount: Int = 0
    public private(set) var fetchCallCount: Int = 0

    public init() {}

    public func makeTransport(deviceID: String) -> InMemoryCloudSyncTransport {
        InMemoryCloudSyncTransport(server: self, deviceID: deviceID)
    }

    public func setOffline(_ offline: Bool) {
        isOffline = offline
    }

    public func setAccountAvailability(_ availability: CloudSyncAvailability) {
        accountAvailability = availability
    }

    public func resetCounters() {
        pushCallCount = 0
        fetchCallCount = 0
    }

    public func snapshotRecords() -> [String: CloudSyncRecord] {
        records.mapValues(\.record)
    }

    public func snapshotDeletions() -> [String: CloudSyncRecordDeletion] {
        deletions.mapValues(\.deletion)
    }

    /// Extracts the simulated changeTag stored inside `systemFields` by `InMemoryCloudServer`.
    public static func changeTag(fromSystemFields data: Data?) -> String? {
        guard let data else { return nil }
        return (try? JSONDecoder().decode(SystemFieldsPayload.self, from: data))?.changeTag
    }

    private static func encodeSystemFields(changeTag: String) -> Data {
        (try? JSONEncoder().encode(SystemFieldsPayload(changeTag: changeTag))) ?? Data()
    }

    func checkAccountAvailability() -> CloudSyncAvailability {
        accountAvailability
    }

    func registerRemoteChangeHandler(deviceID: String, handler: @escaping @Sendable () -> Void) {
        remoteChangeHandlers[deviceID] = handler
    }

    func unregisterRemoteChangeHandler(deviceID: String) {
        remoteChangeHandlers.removeValue(forKey: deviceID)
    }

    func fetchChanges(since token: Data?) throws -> CloudSyncFetchResult {
        guard !isOffline else { throw CloudSyncTransportError.offline }
        guard accountAvailability.isAvailable else {
            throw CloudSyncTransportError.accountUnavailable(String(describing: accountAvailability))
        }
        fetchCallCount += 1

        let sinceRevision: UInt64
        if let token, let decoded = try? JSONDecoder().decode(ChangeTokenPayload.self, from: token) {
            sinceRevision = decoded.revision
        } else {
            sinceRevision = 0
        }

        let changed = records.values
            .filter { $0.revision > sinceRevision }
            .sorted { $0.revision < $1.revision }
            .map(\.record)

        let deleted = deletions.values
            .filter { $0.revision > sinceRevision }
            .sorted { $0.revision < $1.revision }
            .map(\.deletion)

        let nextToken = try JSONEncoder().encode(ChangeTokenPayload(revision: revision))
        return CloudSyncFetchResult(
            changedRecords: changed,
            deletedRecords: deleted,
            serverChangeToken: nextToken,
            moreComing: false
        )
    }

    func pushChanges(_ batch: CloudSyncBatchPush, fromDeviceID deviceID: String) throws -> CloudSyncBatchPushResult {
        guard !isOffline else { throw CloudSyncTransportError.offline }
        guard accountAvailability.isAvailable else {
            throw CloudSyncTransportError.accountUnavailable(String(describing: accountAvailability))
        }
        pushCallCount += 1

        var saved: [CloudSyncRecord] = []
        var conflicts: [CloudSyncConflict] = []
        var deletedNames: [String] = []
        var mutated = false

        for incoming in batch.saves {
            let incomingTag = incoming.changeTag ?? Self.changeTag(fromSystemFields: incoming.systemFields)
            if let existing = records[incoming.recordName] {
                if incomingTag != existing.record.changeTag {
                    conflicts.append(CloudSyncConflict(local: incoming, server: existing.record))
                    continue
                }
            }
            revision += 1
            let nextTag = "tag-\(revision)"
            let persisted = CloudSyncRecord(
                recordName: incoming.recordName,
                recordType: incoming.recordType,
                domain: incoming.domain,
                entityID: incoming.entityID,
                updatedAt: incoming.updatedAt,
                payload: incoming.payload,
                assets: incoming.assets,
                systemFields: Self.encodeSystemFields(changeTag: nextTag),
                changeTag: nextTag
            )
            records[incoming.recordName] = StoredRecord(revision: revision, record: persisted)
            deletions.removeValue(forKey: incoming.recordName)
            saved.append(persisted)
            mutated = true
        }

        for deletion in batch.deletions {
            revision += 1
            records.removeValue(forKey: deletion.recordName)
            deletions[deletion.recordName] = StoredDeletion(revision: revision, deletion: deletion)
            deletedNames.append(deletion.recordName)
            mutated = true
        }

        if mutated {
            let peers = remoteChangeHandlers.filter { $0.key != deviceID }.values
            for handler in peers {
                handler()
            }
        }

        return CloudSyncBatchPushResult(
            saved: saved,
            deletedRecordNames: deletedNames,
            conflicts: conflicts
        )
    }
}

/// Device-scoped `CloudSyncTransport` connected to a shared `InMemoryCloudServer`.
public final class InMemoryCloudSyncTransport: CloudSyncTransport {
    public let deviceID: String
    private let server: InMemoryCloudServer

    public init(server: InMemoryCloudServer, deviceID: String) {
        self.server = server
        self.deviceID = deviceID
    }

    public func checkAccountAvailability() async -> CloudSyncAvailability {
        await server.checkAccountAvailability()
    }

    public func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        try await server.fetchChanges(since: token)
    }

    public func pushChanges(_ batch: CloudSyncBatchPush) async throws -> CloudSyncBatchPushResult {
        try await server.pushChanges(batch, fromDeviceID: deviceID)
    }

    public func startEngineIfSupported(onRemoteChange: @escaping @Sendable () -> Void) async {
        await server.registerRemoteChangeHandler(deviceID: deviceID, handler: onRemoteChange)
    }

    public func stopEngine() async {
        await server.unregisterRemoteChangeHandler(deviceID: deviceID)
    }
}
