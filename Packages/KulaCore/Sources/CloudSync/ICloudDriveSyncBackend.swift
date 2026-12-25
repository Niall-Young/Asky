import Foundation
import ToolService

/// Native iCloud Drive record-level incremental sync backend.
///
/// Works without CloudKit entitlements or provisioning profiles (e.g. Developer ID and local Debug builds).
/// Strictly stores only atomic per-record JSON envelopes, tombstones, and binary assets under
/// `~/Library/Mobile Documents/com~apple~CloudDocs/AskySync/`; never places `kulahere.sqlite` in iCloud Drive.
public actor ICloudDriveSyncBackend: CloudSyncTransport {
    private struct StoredRecordFile: Codable, Equatable, Sendable {
        let version: Int
        let recordName: String
        let recordType: String
        let domain: CloudSyncDomain
        let entityID: String
        let updatedAt: Date
        let payload: Data
        let assetNames: [String]
        let changeTag: String
        let writerDeviceID: String
        let modifiedAt: Date
    }

    private struct StoredTombstoneFile: Codable, Equatable, Sendable {
        let version: Int
        let recordName: String
        let domain: CloudSyncDomain
        let entityID: String
        let deletedAt: Date
        let writerDeviceID: String
    }

    private struct DriveChangeToken: Codable, Equatable, Sendable {
        var recordTags: [String: String]
        var tombstones: [String: Double]
    }

    private struct SystemFieldsEnvelope: Codable, Equatable, Sendable {
        let changeTag: String
    }

    public static let syncFolderName = "AskySync"

    public static var defaultCloudDocsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    public static var defaultSyncDirectoryURL: URL {
        defaultCloudDocsURL.appendingPathComponent(syncFolderName, isDirectory: true)
    }

    nonisolated public let requiresCloudKitEntitlement = false
    nonisolated public let backendKind: CloudSyncBackendKind = .iCloudDrive

    public let cloudDocsURL: URL
    public let syncRootURL: URL
    public let deviceID: String
    private let reconciliationIntervalNanoseconds: UInt64

    private var lastPermissionDeniedReason: String?
    private var watcher: LocalDirectoryWatcher?
    private var periodicTask: Task<Void, Never>?
    private var lastLocalWriteAt: Date?
    private let watcherQueue = DispatchQueue(label: "app.asky.icloud-drive-sync-watcher", qos: .utility)

    public init(
        cloudDocsURL: URL? = nil,
        syncRootURL: URL? = nil,
        deviceID: String = UUID().uuidString,
        reconciliationIntervalNanoseconds: UInt64 = 30_000_000_000
    ) {
        let resolvedCloudDocs = cloudDocsURL ?? (syncRootURL?.deletingLastPathComponent() ?? Self.defaultCloudDocsURL)
        let resolvedSyncRoot = syncRootURL ?? resolvedCloudDocs.appendingPathComponent(Self.syncFolderName, isDirectory: true)
        self.cloudDocsURL = resolvedCloudDocs
        self.syncRootURL = resolvedSyncRoot
        self.deviceID = deviceID
        self.reconciliationIntervalNanoseconds = reconciliationIntervalNanoseconds
    }

    /// Detects macOS TCC / filesystem permission denial errors (`NSCocoaErrorDomain` 257/513 or POSIX `EPERM`/`EACCES`).
    public static func isPermissionDeniedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain &&
            (nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError) {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain &&
            (nsError.code == Int(EPERM) || nsError.code == Int(EACCES)) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionDeniedError(underlying)
        }
        return false
    }

    public func checkAccountAvailability() async -> CloudSyncAvailability {
        await checkAccountAvailability(probeAccess: false)
    }

    public func checkAccountAvailability(probeAccess: Bool) async -> CloudSyncAvailability {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: cloudDocsURL.path, isDirectory: &isDir), isDir.boolValue else {
            lastPermissionDeniedReason = nil
            return .accountUnavailable(reason: "iCloudDriveUnavailable")
        }

        if probeAccess || lastPermissionDeniedReason != nil {
            do {
                let targetToProbe = fm.fileExists(atPath: syncRootURL.path) ? syncRootURL : cloudDocsURL
                _ = try fm.contentsOfDirectory(atPath: targetToProbe.path)
                lastPermissionDeniedReason = nil
                return .available
            } catch {
                if Self.isPermissionDeniedError(error) {
                    lastPermissionDeniedReason = error.localizedDescription
                    return .permissionDenied(reason: error.localizedDescription)
                }
                return .accountUnavailable(reason: error.localizedDescription)
            }
        }

        return .available
    }

    public func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        try ensureSyncDirectoryReady()

        let previous: DriveChangeToken
        if let token, let decoded = try? JSONDecoder().decode(DriveChangeToken.self, from: token) {
            previous = decoded
        } else {
            previous = DriveChangeToken(recordTags: [:], tombstones: [:])
        }

        var nextToken = previous
        var changedRecords: [CloudSyncRecord] = []
        var deletedRecords: [CloudSyncRecordDeletion] = []
        var conflictRecords: [CloudSyncRecord] = []

        // Trigger download for any placeholder assets so attachments arrive promptly.
        triggerDownloadsInDirectory(assetsDirectory)

        for domain in CloudSyncDomain.allCases {
            let recordDir = recordsDirectory(for: domain)
            let recordURLs = try listDirectoryURLs(recordDir)
            for url in recordURLs {
                if Self.isUbiquitousPlaceholder(url) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                    continue
                }
                guard url.pathExtension == "json" else { continue }

                // Resolve any iCloud Drive NSFileVersion conflicts without losing text.
                let resolvedConflicts = resolveFileVersionConflicts(at: url)
                conflictRecords.append(contentsOf: resolvedConflicts)

                guard let data = try? readDataCatchingPermission(from: url),
                      let stored = try? JSONDecoder().decode(StoredRecordFile.self, from: data) else {
                    continue
                }

                if previous.recordTags[stored.recordName] != stored.changeTag {
                    let assets = loadAssets(named: stored.assetNames)
                    changedRecords.append(makeCloudSyncRecord(from: stored, assets: assets))
                }
                nextToken.recordTags[stored.recordName] = stored.changeTag
                nextToken.tombstones.removeValue(forKey: stored.recordName)
            }

            let tombstoneDir = tombstonesDirectory(for: domain)
            let tombstoneURLs = try listDirectoryURLs(tombstoneDir)
            for url in tombstoneURLs {
                if Self.isUbiquitousPlaceholder(url) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                    continue
                }
                guard url.pathExtension == "json" else { continue }
                guard let data = try? readDataCatchingPermission(from: url),
                      let tombstone = try? JSONDecoder().decode(StoredTombstoneFile.self, from: data) else {
                    continue
                }

                let stamp = tombstone.deletedAt.timeIntervalSince1970
                if previous.tombstones[tombstone.recordName] != stamp {
                    deletedRecords.append(CloudSyncRecordDeletion(
                        recordName: tombstone.recordName,
                        domain: tombstone.domain,
                        entityID: tombstone.entityID,
                        deletedAt: tombstone.deletedAt
                    ))
                }
                nextToken.tombstones[tombstone.recordName] = stamp
                nextToken.recordTags.removeValue(forKey: tombstone.recordName)
            }
        }

        let encodedToken = try JSONEncoder().encode(nextToken)
        return CloudSyncFetchResult(
            changedRecords: changedRecords,
            deletedRecords: deletedRecords,
            conflictRecords: conflictRecords,
            serverChangeToken: encodedToken,
            moreComing: false
        )
    }

    public func pushChanges(_ batch: CloudSyncBatchPush) async throws -> CloudSyncBatchPushResult {
        try ensureSyncDirectoryReady()
        guard !batch.isEmpty else { return CloudSyncBatchPushResult() }

        var saved: [CloudSyncRecord] = []
        var deletedRecordNames: [String] = []
        var conflicts: [CloudSyncConflict] = []
        var failedRecordNames: [String: String] = [:]

        for incoming in batch.saves {
            do {
                let recordURL = recordFileURL(domain: incoming.domain, recordName: incoming.recordName)
                let tombstoneURL = tombstoneFileURL(domain: incoming.domain, recordName: incoming.recordName)

                let incomingTag = incoming.changeTag ?? CloudSyncSystemFields.changeTag(from: incoming.systemFields)
                if FileManager.default.fileExists(atPath: recordURL.path),
                   let existingData = try? readDataCatchingPermission(from: recordURL),
                   let existing = try? JSONDecoder().decode(StoredRecordFile.self, from: existingData),
                   incomingTag != existing.changeTag {
                    let existingAssets = loadAssets(named: existing.assetNames)
                    conflicts.append(CloudSyncConflict(
                        local: incoming,
                        server: makeCloudSyncRecord(from: existing, assets: existingAssets)
                    ))
                    continue
                }

                // Persist binary assets atomically before writing the referencing JSON envelope.
                let sortedAssetNames = incoming.assets.keys.sorted()
                var storedAssetNames: [String] = []
                for name in sortedAssetNames {
                    guard let assetData = incoming.assets[name],
                          let safeName = Self.validatedAssetFileName(name) else {
                        continue
                    }
                    let assetURL = assetsDirectory.appendingPathComponent(safeName, isDirectory: false)
                    try writeAtomically(assetData, to: assetURL)
                    storedAssetNames.append(safeName)
                }

                let nextTag = UUID().uuidString
                let stored = StoredRecordFile(
                    version: 1,
                    recordName: incoming.recordName,
                    recordType: incoming.recordType,
                    domain: incoming.domain,
                    entityID: incoming.entityID,
                    updatedAt: incoming.updatedAt,
                    payload: incoming.payload,
                    assetNames: storedAssetNames,
                    changeTag: nextTag,
                    writerDeviceID: deviceID,
                    modifiedAt: Date()
                )
                let encoded = try JSONEncoder().encode(stored)
                try writeAtomically(encoded, to: recordURL)
                try? FileManager.default.removeItem(at: tombstoneURL)
                lastLocalWriteAt = Date()

                saved.append(makeCloudSyncRecord(from: stored, assets: incoming.assets))
            } catch let error as CloudSyncTransportError {
                throw error
            } catch {
                if Self.isPermissionDeniedError(error) {
                    lastPermissionDeniedReason = error.localizedDescription
                    throw CloudSyncTransportError.permissionDenied(error.localizedDescription)
                }
                failedRecordNames[incoming.recordName] = error.localizedDescription
            }
        }

        for deletion in batch.deletions {
            do {
                let recordURL = recordFileURL(domain: deletion.domain, recordName: deletion.recordName)
                let tombstoneURL = tombstoneFileURL(domain: deletion.domain, recordName: deletion.recordName)
                let stored = StoredTombstoneFile(
                    version: 1,
                    recordName: deletion.recordName,
                    domain: deletion.domain,
                    entityID: deletion.entityID,
                    deletedAt: deletion.deletedAt,
                    writerDeviceID: deviceID
                )
                let encoded = try JSONEncoder().encode(stored)
                try writeAtomically(encoded, to: tombstoneURL)
                try? FileManager.default.removeItem(at: recordURL)
                lastLocalWriteAt = Date()
                deletedRecordNames.append(deletion.recordName)
            } catch let error as CloudSyncTransportError {
                throw error
            } catch {
                if Self.isPermissionDeniedError(error) {
                    lastPermissionDeniedReason = error.localizedDescription
                    throw CloudSyncTransportError.permissionDenied(error.localizedDescription)
                }
                failedRecordNames[deletion.recordName] = error.localizedDescription
            }
        }

        return CloudSyncBatchPushResult(
            saved: saved,
            deletedRecordNames: deletedRecordNames,
            conflicts: conflicts,
            failedRecordNames: failedRecordNames
        )
    }

    public func startEngineIfSupported(onRemoteChange: @escaping @Sendable () -> Void) async {
        guard watcher == nil else { return }
        do {
            try ensureSyncDirectoryReady()
        } catch {
            return
        }

        watcher = LocalDirectoryWatcher(
            paths: [syncRootURL.path],
            latency: 1.5,
            fileEvents: true,
            queue: watcherQueue
        ) { [weak self] _ in
            Task {
                await self?.handleDirectoryEvent(onRemoteChange: onRemoteChange)
            }
        }

        let interval = reconciliationIntervalNanoseconds
        if interval > 0 {
            periodicTask?.cancel()
            periodicTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: interval)
                    guard !Task.isCancelled, self != nil else { break }
                    onRemoteChange()
                }
            }
        }
    }

    public func stopEngine() async {
        watcher = nil
        periodicTask?.cancel()
        periodicTask = nil
    }

    // MARK: - Directory & File Helpers

    private func handleDirectoryEvent(onRemoteChange: @escaping @Sendable () -> Void) {
        if let lastWrite = lastLocalWriteAt, Date().timeIntervalSince(lastWrite) < 1.2 {
            return
        }
        onRemoteChange()
    }

    private var assetsDirectory: URL {
        syncRootURL.appendingPathComponent("assets", isDirectory: true)
    }

    private func recordsDirectory(for domain: CloudSyncDomain) -> URL {
        syncRootURL
            .appendingPathComponent("records", isDirectory: true)
            .appendingPathComponent(domain.recordType, isDirectory: true)
    }

    private func tombstonesDirectory(for domain: CloudSyncDomain) -> URL {
        syncRootURL
            .appendingPathComponent("tombstones", isDirectory: true)
            .appendingPathComponent(domain.recordType, isDirectory: true)
    }

    private func recordFileURL(domain: CloudSyncDomain, recordName: String) -> URL {
        recordsDirectory(for: domain)
            .appendingPathComponent("\(Self.safeFileStem(for: recordName)).json", isDirectory: false)
    }

    private func tombstoneFileURL(domain: CloudSyncDomain, recordName: String) -> URL {
        tombstonesDirectory(for: domain)
            .appendingPathComponent("\(Self.safeFileStem(for: recordName)).json", isDirectory: false)
    }

    private func ensureSyncDirectoryReady() throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: cloudDocsURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw CloudSyncTransportError.accountUnavailable("iCloudDriveUnavailable")
        }

        let requiredDirs = [
            syncRootURL,
            assetsDirectory,
        ] + CloudSyncDomain.allCases.flatMap { [recordsDirectory(for: $0), tombstonesDirectory(for: $0)] }

        do {
            for dir in requiredDirs {
                if !fm.fileExists(atPath: dir.path) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
            }
            lastPermissionDeniedReason = nil
        } catch {
            if Self.isPermissionDeniedError(error) {
                lastPermissionDeniedReason = error.localizedDescription
                throw CloudSyncTransportError.permissionDenied(error.localizedDescription)
            }
            throw CloudSyncTransportError.transportFailure(error.localizedDescription)
        }
    }

    private func listDirectoryURLs(_ directory: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: []
            )
        } catch {
            if Self.isPermissionDeniedError(error) {
                lastPermissionDeniedReason = error.localizedDescription
                throw CloudSyncTransportError.permissionDenied(error.localizedDescription)
            }
            throw CloudSyncTransportError.transportFailure(error.localizedDescription)
        }
    }

    private func readDataCatchingPermission(from url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            if Self.isPermissionDeniedError(error) {
                lastPermissionDeniedReason = error.localizedDescription
                throw CloudSyncTransportError.permissionDenied(error.localizedDescription)
            }
            throw error
        }
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            if Self.isPermissionDeniedError(error) {
                lastPermissionDeniedReason = error.localizedDescription
                throw CloudSyncTransportError.permissionDenied(error.localizedDescription)
            }
            throw error
        }
    }

    private func triggerDownloadsInDirectory(_ directory: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items where Self.isUbiquitousPlaceholder(url) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }

    private func loadAssets(named names: [String]) -> [String: Data] {
        guard !names.isEmpty else { return [:] }
        var result: [String: Data] = [:]
        for name in names {
            guard let safeName = Self.validatedAssetFileName(name) else { continue }
            let assetURL = assetsDirectory.appendingPathComponent(safeName, isDirectory: false)
            if let data = try? Data(contentsOf: assetURL) {
                result[safeName] = data
            } else {
                let placeholderURL = assetsDirectory.appendingPathComponent(".\(safeName).icloud", isDirectory: false)
                if FileManager.default.fileExists(atPath: placeholderURL.path) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: placeholderURL)
                }
            }
        }
        return result
    }

    private func resolveFileVersionConflicts(at url: URL) -> [CloudSyncRecord] {
        guard let unresolved = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !unresolved.isEmpty else {
            return []
        }
        var extracted: [CloudSyncRecord] = []
        for version in unresolved {
            if let data = try? Data(contentsOf: version.url),
               let stored = try? JSONDecoder().decode(StoredRecordFile.self, from: data) {
                let assets = loadAssets(named: stored.assetNames)
                extracted.append(makeCloudSyncRecord(from: stored, assets: assets))
            }
            version.isResolved = true
            try? version.remove()
        }
        return extracted
    }

    private func makeCloudSyncRecord(from stored: StoredRecordFile, assets: [String: Data]) -> CloudSyncRecord {
        CloudSyncRecord(
            recordName: stored.recordName,
            recordType: stored.recordType,
            domain: stored.domain,
            entityID: stored.entityID,
            updatedAt: stored.updatedAt,
            payload: stored.payload,
            assets: assets,
            systemFields: Self.encodeSystemFields(changeTag: stored.changeTag),
            changeTag: stored.changeTag
        )
    }

    private static func encodeSystemFields(changeTag: String) -> Data {
        (try? JSONEncoder().encode(SystemFieldsEnvelope(changeTag: changeTag))) ?? Data()
    }

    private static func isUbiquitousPlaceholder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(".") && name.hasSuffix(".icloud")
    }

    /// Encodes a recordName into a safe single-component filename stem.
    static func safeFileStem(for recordName: String) -> String {
        var output = ""
        output.reserveCapacity(recordName.utf8.count)
        for byte in recordName.utf8 {
            let isAllowed =
                (byte >= 0x30 && byte <= 0x39) || // 0-9
                (byte >= 0x41 && byte <= 0x5A) || // A-Z
                (byte >= 0x61 && byte <= 0x7A) || // a-z
                byte == 0x2D || byte == 0x5F      // - _
            if isAllowed {
                output.append(Character(UnicodeScalar(byte)))
            } else {
                output.append(String(format: "%%%02X", byte))
            }
        }
        return output.isEmpty ? "_empty" : output
    }

    private static func validatedAssetFileName(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.hasPrefix("."),
              !raw.contains("/"),
              !raw.contains("\\"),
              !raw.contains(".."),
              !raw.contains("\0") else {
            return nil
        }
        return raw
    }
}
