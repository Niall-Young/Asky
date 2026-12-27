import AgentHost
import Scheduler
import Security
import Foundation
import Contracts
import LocalStore
import Memory
import ToolService

extension Notification.Name {
    static let askySnippetsDidChangeFromTool = Notification.Name("asky.snippetsDidChangeFromTool")
}

/// Keep database and file probes off the main actor. The completion provider may access Keychain.
actor MemoryMaintenance {
    private var journalCheck: (url: URL, modified: Date, bytes: Int)?
    private var checkedIndex: (url: URL, modified: Date, bytes: Int)?

    func run(store: LocalStore, memory: MemoryFolder, memoryEnabled: Bool, now: Date = .now, force: Bool = false,
             onMemoryChange: @MainActor @Sendable () -> Void = {},
             completion: @MainActor @Sendable () async -> AppModel.BackgroundCompletionResolution) async {
        // The local journal sweep needs neither a model nor Keychain. Inspect changed indexes only.
        if memoryEnabled, let values = try? memory.indexURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
           let modified = values.contentModificationDate, let bytes = values.fileSize {
            let stamp = (url: memory.indexURL, modified: modified, bytes: bytes)
            if journalCheck.map({ $0 != stamp }) ?? true,
               let moved = try? memory.evictEphemeralProgressToJournal(in: store, now: now) {
                journalCheck = stamp
                if moved > 0 { await onMemoryChange() }
            }
        }
        // These probes use the same idle interval and due checks as the corresponding workers.
        let probe: MemoryExtractor.Complete = { _, _ in throw CancellationError() }
        let rollover = RollingContextSummarizer(store: store, complete: probe).isDue
        let idle = MemoryExtractor(store: store, memory: memory, complete: probe).minIdle
        let extract = memoryEnabled && hasEligibleExtraction(store, before: force ? now : now.addingTimeInterval(-idle))
        let consolidate = memoryEnabled && !extract && consolidationDue(store, memory: memory, now: now, probe: probe)
        let needsWork = rollover || extract || consolidate || (force && memoryEnabled)
        guard needsWork else { return }

        let health = MemoryMaintenanceHealthStore(store)
        let resolution = await completion()
        let complete: AppModel.BackgroundCompletion
        switch resolution {
        case .ready(let fn):
            complete = fn
        case .missingModelConfig:
            if memoryEnabled && (extract || consolidate || force) {
                try? health.recordStatus(.missingModelConfig, now: now)
            }
            return
        case .keychainInteractionBlocked:
            if memoryEnabled && (extract || consolidate || force) {
                try? health.recordStatus(.keychainInteractionBlocked, now: now)
            }
            return
        case .requestFailed(let message):
            if memoryEnabled && (extract || consolidate || force) {
                try? health.recordStatus(.requestFailed(message), now: now)
            }
            return
        }

        if rollover {
            await RollingContextSummarizer(store: store) { try await complete($0, $1, 1024) }.run()
        }
        if extract {
            var extractor = MemoryExtractor(store: store, memory: memory) { try await complete($0, $1, 2048) }
            if force { extractor.minIdle = 0 }
            if !(await extractor.run(now: now)).isEmpty { await onMemoryChange() }
        }
        // Extraction can mark the folder dirty in this same pass.
        if extract || consolidate {
            let succeeded = await MemoryConsolidator(store: store, memory: memory) { try await complete($0, $1, 4096) }.run()
            if succeeded { await onMemoryChange() }
            if !extract && consolidate && succeeded {
                try? health.recordSuccess(now: now)
            }
        } else if force && memoryEnabled {
            try? health.recordStatus(.healthy, now: now)
        }
    }

    private func hasEligibleExtraction(_ store: LocalStore, before: Date) -> Bool {
        // ExtractionQueue.takeBatch is destructive. Leave the queue intact until credentials are available.
        (try? store.db.scalarInt("""
            SELECT EXISTS(
                SELECT 1 FROM extraction_queue q JOIN sources s ON s.id = q.source_id
                WHERE q.enqueued_at <= ? AND (s.permissions & ?) != 0
                  AND NOT EXISTS(SELECT 1 FROM deletion_markers WHERE source_id = q.source_id)
            )
            """, [before, SourcePermissions.extraction.rawValue])) == 1
    }

    private func consolidationDue(_ store: LocalStore, memory: MemoryFolder, now: Date,
                                  probe: @escaping MemoryExtractor.Complete) -> Bool {
        let consolidator = MemoryConsolidator(store: store, memory: memory, complete: probe)
        if store.setting("memory.consolidate.dirty") == "1" { return consolidator.isDue(now: now) }

        // A clean index can still grow through external edits. UTF-8 byte size is an upper bound
        // on character count. Remember unchanged multibyte files that fit the character limit.
        let url = memory.indexURL
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let bytes = values.fileSize, bytes > MemoryFolder.maxIndexCharacters else { return false }
        if let modified = values.contentModificationDate, let checkedIndex,
           checkedIndex == (url, modified, bytes) { return false }
        // Only cache a negative size check once the time gate is open.
        if let last = store.setting("memory.consolidate.last").flatMap(Double.init),
           now.timeIntervalSince1970 - last < consolidator.minInterval { return false }
        if consolidator.isDue(now: now) { return true }
        if let modified = values.contentModificationDate { checkedIndex = (url, modified, bytes) }
        return false
    }
}

extension AppModel {
    typealias BackgroundCompletion = @Sendable (String, String, Int) async throws -> String

    enum BackgroundCompletionResolution: Sendable {
        case ready(BackgroundCompletion)
        case missingModelConfig
        case keychainInteractionBlocked
        case requestFailed(String)
    }

    // File-based login Keychain ACLs can still prompt despite a noninteractive LAContext.
    // Check the running process, since a rebuild can replace the bundle on disk.
    private nonisolated static let canReadBackgroundCredential: Bool = {
        #if DEBUG
        let expectedID = ToolService.debugBundleID
        #else
        let expectedID = ToolService.releaseBundleID
        #endif
        let rule = #"identifier "\#(expectedID)" and anchor apple generic and certificate leaf[subject.OU] = "V8GVW783CK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }()

    func resolveBackgroundCompletion(for cfg: ModelConfiguration, fastModel: String? = nil) async -> BackgroundCompletionResolution {
        if cfg.localProvider != nil {
            do {
                let config = try await launchConfiguration(for: cfg)
                return .ready { system, user, _ in
                    try await NativeModelClient().backgroundReply(config: config, system: system, user: user)
                }
            } catch {
                return .requestFailed(error.localizedDescription)
            }
        }
        let keychain = keychain
        enum KeyReadOutcome: Sendable {
            case found(String)
            case missing
            case interactionBlocked
            case failed(String)
        }
        let outcome = await Task.detached(operation: { () -> KeyReadOutcome in
            guard Self.canReadBackgroundCredential else { return .interactionBlocked }
            do {
                guard let key = try keychain.read(account: cfg.credentialRef, allowInteraction: false),
                      !key.isEmpty else {
                    return .missing
                }
                return .found(key)
            } catch let error as Keychain.KeychainError where error.requiresAuthentication {
                return .interactionBlocked
            } catch {
                return .failed(error.localizedDescription)
            }
        }).value
        switch outcome {
        case .found(let key):
            let client = ChatCompletionClient(baseURL: cfg.baseURL, model: fastModel ?? cfg.modelName, apiKey: key, idleTimeout: 30, maxRetries: 0)
            return .ready { system, user, limit in
                try await client.complete(system: system, user: user, maxTokens: limit)
            }
        case .missing:
            return .missingModelConfig
        case .interactionBlocked:
            return .keychainInteractionBlocked
        case .failed(let message):
            return .requestFailed(message)
        }
    }

    func backgroundCompletion(for cfg: ModelConfiguration) async -> BackgroundCompletion? {
        let shouldRecord = !settings.memoryExtractionPaused && settings.enabledSources.contains(.memory)
        let resolution = await resolveBackgroundCompletion(for: cfg)
        switch resolution {
        case .ready(let completion):
            return completion
        case .keychainInteractionBlocked:
            if shouldRecord {
                try? memoryHealthStore.recordStatus(.keychainInteractionBlocked)
                refreshMemoryMaintenanceHealth()
            }
            return nil
        case .missingModelConfig:
            if shouldRecord {
                try? memoryHealthStore.recordStatus(.missingModelConfig)
                refreshMemoryMaintenanceHealth()
            }
            return nil
        case .requestFailed(let message):
            if shouldRecord {
                try? memoryHealthStore.recordStatus(.requestFailed(message))
                refreshMemoryMaintenanceHealth()
            }
            return nil
        }
    }
}
