import Foundation
import LocalStore
import ToolService

/// Coordinates debounced bidirectional iCloud sync across Notepad, Snippets, Memory, and Whitelisted Settings.
/// Silently remains in local-only mode when disabled or when CloudKit entitlements are unavailable.
public actor CloudSyncCoordinator {
    public let store: LocalStore
    public let metadata: CloudSyncMetadataStore
    public let memoryFolder: MarkdownMemoryFolder
    public let containerID: String
    public let debounceNanoseconds: UInt64

    private let settingsBridge: (any CloudSyncSettingsBridge)?
    private let entitlementChecker: any CloudSyncEntitlementChecking
    private let transport: any CloudSyncTransport

    private let notepadAdapter: NotepadSyncAdapter
    private let snippetAdapter: SnippetSyncAdapter
    private let memoryAdapter: MemorySyncAdapter
    private let settingsAdapter: SettingsSyncAdapter

    private var preferences: CloudSyncPreferences
    private var availability: CloudSyncAvailability = .entitlementUnavailable
    private var phase: CloudSyncPhase = .disabled
    private var lastSyncedAt: Date?
    private var lastErrorMessage: String?

    private var isStarted = false
    private var isSyncing = false
    private var pendingResync = false
    private var debounceTask: Task<Void, Never>?

    private var statusHandler: (@Sendable (CloudSyncStatusSnapshot) -> Void)?
    private var remoteChangesAppliedHandler: (@Sendable (Set<CloudSyncDomain>) -> Void)?

    public init(
        store: LocalStore,
        metadata: CloudSyncMetadataStore? = nil,
        memoryFolder: MarkdownMemoryFolder? = nil,
        settingsBridge: (any CloudSyncSettingsBridge)? = nil,
        entitlementChecker: any CloudSyncEntitlementChecking = SystemCloudSyncEntitlementChecker(),
        transport: (any CloudSyncTransport)? = nil,
        allowICloudDriveFallback: Bool = false,
        iCloudDriveRootURL: URL? = nil,
        containerID: String = CloudSyncConstants.defaultContainerID,
        debounceNanoseconds: UInt64 = 2_500_000_000
    ) {
        let resolvedMetadata = metadata ?? CloudSyncMetadataStore(store: store)
        let resolvedMemory = memoryFolder ?? MarkdownMemoryFolder(store)
        let resolvedTransport: any CloudSyncTransport
        if let transport {
            resolvedTransport = transport
        } else if entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID) {
            resolvedTransport = CKSyncEngineTransport(
                containerID: containerID,
                metadata: resolvedMetadata,
                entitlementChecker: entitlementChecker
            )
        } else if allowICloudDriveFallback || iCloudDriveRootURL != nil {
            resolvedTransport = ICloudDriveSyncBackend(
                syncRootURL: iCloudDriveRootURL ?? ICloudDriveSyncBackend.defaultSyncDirectoryURL
            )
        } else {
            resolvedTransport = CKSyncEngineTransport(
                containerID: containerID,
                metadata: resolvedMetadata,
                entitlementChecker: entitlementChecker
            )
        }
        self.store = store
        self.metadata = resolvedMetadata
        self.memoryFolder = resolvedMemory
        self.settingsBridge = settingsBridge
        self.entitlementChecker = entitlementChecker
        self.transport = resolvedTransport
        self.containerID = containerID
        self.debounceNanoseconds = debounceNanoseconds

        self.notepadAdapter = NotepadSyncAdapter(store: store, metadata: resolvedMetadata)
        self.snippetAdapter = SnippetSyncAdapter(store: store, metadata: resolvedMetadata)
        self.memoryAdapter = MemorySyncAdapter(memoryFolder: resolvedMemory, metadata: resolvedMetadata)
        self.settingsAdapter = SettingsSyncAdapter(metadata: resolvedMetadata, bridge: settingsBridge)

        let loaded = store.codableSetting(CloudSyncPreferences.storageKey, as: CloudSyncPreferences.self)
            ?? CloudSyncPreferences()
        self.preferences = loaded
        self.phase = loaded.isEnabled ? .idle : .disabled
    }

    public var activeBackendKind: CloudSyncBackendKind {
        transport.backendKind
    }

    public var iCloudDriveSyncDirectoryURL: URL? {
        (transport as? ICloudDriveSyncBackend)?.syncRootURL
    }

    public func loadPreferences() -> CloudSyncPreferences {
        let loaded = store.codableSetting(CloudSyncPreferences.storageKey, as: CloudSyncPreferences.self)
            ?? preferences
        preferences = loaded
        return loaded
    }

    public func updatePreferences(_ updated: CloudSyncPreferences) async {
        preferences = updated
        store.setCodableSetting(CloudSyncPreferences.storageKey, updated)
        if !updated.isEnabled {
            debounceTask?.cancel()
            debounceTask = nil
            await transport.stopEngine()
            isStarted = false
            phase = .disabled
            lastErrorMessage = nil
            emitStatus()
            return
        }
        await start()
        if availability.isAvailable {
            await syncNow()
        }
    }

    public func currentStatus() -> CloudSyncStatusSnapshot {
        let pending = (try? metadata.pendingUploadCount()) ?? 0
        return CloudSyncStatusSnapshot(
            phase: phase,
            availability: availability,
            backendKind: transport.backendKind,
            lastSyncedAt: lastSyncedAt,
            pendingUploadCount: pending,
            lastErrorMessage: lastErrorMessage
        )
    }

    @discardableResult
    public func refreshAvailability(probeAccess: Bool = false) async -> CloudSyncAvailability {
        if transport.requiresCloudKitEntitlement,
           !entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID) {
            availability = .entitlementUnavailable
            if preferences.isEnabled {
                phase = .unavailable(.entitlementUnavailable)
            } else {
                phase = .disabled
            }
            emitStatus()
            return availability
        }

        let checked = await transport.checkAccountAvailability(probeAccess: probeAccess)
        availability = checked
        if !preferences.isEnabled {
            phase = .disabled
        } else if !checked.isAvailable {
            phase = .unavailable(checked)
        } else if case .unavailable = phase {
            phase = .idle
        }
        emitStatus()
        return checked
    }

    public func start() async {
        preferences = loadPreferences()
        guard preferences.isEnabled else {
            phase = .disabled
            emitStatus()
            return
        }
        let checked = await refreshAvailability()
        guard checked.isAvailable else { return }
        guard !isStarted else { return }
        isStarted = true
        await transport.startEngineIfSupported { [weak self] in
            Task {
                await self?.scheduleSync()
            }
        }
        phase = .idle
        emitStatus()
    }

    public func stop() async {
        debounceTask?.cancel()
        debounceTask = nil
        isStarted = false
        await transport.stopEngine()
        if !preferences.isEnabled {
            phase = .disabled
        } else if !availability.isAvailable {
            phase = .unavailable(availability)
        } else {
            phase = .idle
        }
        emitStatus()
    }

    public func scheduleSync(domains: Set<CloudSyncDomain> = Set(CloudSyncDomain.allCases)) {
        guard preferences.isEnabled else { return }
        guard !domains.intersection(preferences.enabledDomains).isEmpty else { return }
        if transport.requiresCloudKitEntitlement,
           !entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID) {
            availability = .entitlementUnavailable
            phase = .unavailable(.entitlementUnavailable)
            emitStatus()
            return
        }

        debounceTask?.cancel()
        let delay = debounceNanoseconds
        debounceTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    public func syncNow() async {
        debounceTask?.cancel()
        debounceTask = nil

        preferences = loadPreferences()
        guard preferences.isEnabled else {
            phase = .disabled
            emitStatus()
            return
        }

        if transport.requiresCloudKitEntitlement,
           !entitlementChecker.checkCloudKitEntitlement(expectedContainerID: containerID) {
            availability = .entitlementUnavailable
            phase = .unavailable(.entitlementUnavailable)
            emitStatus()
            return
        }

        if isSyncing {
            pendingResync = true
            return
        }

        isSyncing = true
        defer { isSyncing = false }

        repeat {
            pendingResync = false
            await performSyncPass()
        } while pendingResync && preferences.isEnabled
    }

    public func setStatusHandler(_ handler: (@Sendable (CloudSyncStatusSnapshot) -> Void)?) {
        statusHandler = handler
        emitStatus()
    }

    public func setRemoteChangesAppliedHandler(_ handler: (@Sendable (Set<CloudSyncDomain>) -> Void)?) {
        remoteChangesAppliedHandler = handler
    }

    private func performSyncPass() async {
        let checked = await transport.checkAccountAvailability()
        availability = checked
        guard checked.isAvailable else {
            phase = .unavailable(checked)
            emitStatus()
            return
        }

        phase = .syncing
        lastErrorMessage = nil
        emitStatus()

        let enabled = preferences.enabledDomains
        var appliedDomains: Set<CloudSyncDomain> = []

        do {
            // 1. Pull remote changes first so local conflict resolution has latest server state.
            let pullApplied = try await pullRemoteChanges(enabledDomains: enabled)
            appliedDomains.formUnion(pullApplied)

            // 2. Push local changes with up to 2 convergence rounds (for conflict copies / local wins).
            for _ in 0..<2 {
                let batch = try await collectOutboundBatch(enabledDomains: enabled)
                guard !batch.isEmpty else { break }

                let pushResult = try await transport.pushChanges(batch)
                let outcome = try await handlePushResult(pushResult, enabledDomains: enabled)
                appliedDomains.formUnion(outcome.appliedDomains)

                if !pushResult.failedRecordNames.isEmpty {
                    let message = pushResult.failedRecordNames
                        .sorted { $0.key < $1.key }
                        .map { "\($0.key): \($0.value)" }
                        .joined(separator: "; ")
                    throw CloudSyncTransportError.transportFailure(message)
                }

                if !outcome.needsFollowUp {
                    break
                }
            }

            lastSyncedAt = Date()
            lastErrorMessage = nil
            phase = .idle
            emitStatus()

            if !appliedDomains.isEmpty {
                remoteChangesAppliedHandler?(appliedDomains)
            }
        } catch CloudSyncTransportError.permissionDenied(let reason) {
            availability = .permissionDenied(reason: reason)
            lastErrorMessage = nil
            phase = .unavailable(.permissionDenied(reason: reason))
            emitStatus()
        } catch CloudSyncTransportError.accountUnavailable(let reason) {
            availability = .accountUnavailable(reason: reason)
            lastErrorMessage = nil
            phase = .unavailable(.accountUnavailable(reason: reason))
            emitStatus()
        } catch {
            lastErrorMessage = error.localizedDescription
            phase = .error(error.localizedDescription)
            emitStatus()
        }
    }

    private func pullRemoteChanges(enabledDomains: Set<CloudSyncDomain>) async throws -> Set<CloudSyncDomain> {
        var appliedDomains: Set<CloudSyncDomain> = []
        var token = try metadata.engineState(forKey: CloudSyncConstants.serverChangeTokenStateKey)

        for _ in 0..<20 {
            let fetched = try await transport.fetchChanges(since: token)

            if enabledDomains.contains(.notepad) {
                let res = try notepadAdapter.applyRemoteChanges(
                    changed: fetched.changedRecords,
                    deleted: fetched.deletedRecords
                )
                let preservedConflicts = try notepadAdapter.preserveExternalConflictCopies(fetched.conflictRecords)
                if res.applied || preservedConflicts { appliedDomains.insert(.notepad) }
            }
            if enabledDomains.contains(.snippets) {
                let res = try snippetAdapter.applyRemoteChanges(
                    changed: fetched.changedRecords,
                    deleted: fetched.deletedRecords
                )
                if res.applied { appliedDomains.insert(.snippets) }
            }
            if enabledDomains.contains(.memory) {
                let res = try memoryAdapter.applyRemoteChanges(
                    changed: fetched.changedRecords,
                    deleted: fetched.deletedRecords
                )
                if res.applied { appliedDomains.insert(.memory) }
            }
            if enabledDomains.contains(.settings) {
                let res = try await settingsAdapter.applyRemoteChanges(changed: fetched.changedRecords)
                if res.applied { appliedDomains.insert(.settings) }
            }

            if let nextToken = fetched.serverChangeToken {
                token = nextToken
                try metadata.setEngineState(nextToken, forKey: CloudSyncConstants.serverChangeTokenStateKey)
            }

            if !fetched.moreComing {
                break
            }
        }

        return appliedDomains
    }

    private func collectOutboundBatch(enabledDomains: Set<CloudSyncDomain>) async throws -> CloudSyncBatchPush {
        var saves: [CloudSyncRecord] = []
        var deletions: [CloudSyncRecordDeletion] = []

        if enabledDomains.contains(.notepad) {
            let part = try notepadAdapter.collectOutboundChanges()
            saves.append(contentsOf: part.saves)
            deletions.append(contentsOf: part.deletions)
        }
        if enabledDomains.contains(.snippets) {
            let part = try snippetAdapter.collectOutboundChanges()
            saves.append(contentsOf: part.saves)
            deletions.append(contentsOf: part.deletions)
        }
        if enabledDomains.contains(.memory) {
            let part = try memoryAdapter.collectOutboundChanges()
            saves.append(contentsOf: part.saves)
            deletions.append(contentsOf: part.deletions)
        }
        if enabledDomains.contains(.settings) {
            let part = try await settingsAdapter.collectOutboundChanges()
            saves.append(contentsOf: part.saves)
            deletions.append(contentsOf: part.deletions)
        }

        return CloudSyncBatchPush(saves: saves, deletions: deletions)
    }

    private func handlePushResult(
        _ result: CloudSyncBatchPushResult,
        enabledDomains: Set<CloudSyncDomain>
    ) async throws -> (appliedDomains: Set<CloudSyncDomain>, needsFollowUp: Bool) {
        var appliedDomains: Set<CloudSyncDomain> = []
        var needsFollowUp = false

        if enabledDomains.contains(.notepad) {
            let res = try notepadAdapter.handlePushResult(result)
            if res.applied { appliedDomains.insert(.notepad) }
            needsFollowUp = needsFollowUp || res.needsFollowUpPush
        }
        if enabledDomains.contains(.snippets) {
            let res = try snippetAdapter.handlePushResult(result)
            if res.applied { appliedDomains.insert(.snippets) }
            needsFollowUp = needsFollowUp || res.needsFollowUpPush
        }
        if enabledDomains.contains(.memory) {
            let res = try memoryAdapter.handlePushResult(result)
            if res.applied { appliedDomains.insert(.memory) }
            needsFollowUp = needsFollowUp || res.needsFollowUpPush
        }
        if enabledDomains.contains(.settings) {
            let res = try await settingsAdapter.handlePushResult(result)
            if res.applied { appliedDomains.insert(.settings) }
            needsFollowUp = needsFollowUp || res.needsFollowUpPush
        }

        return (appliedDomains, needsFollowUp)
    }

    private func emitStatus() {
        statusHandler?(currentStatus())
    }
}
