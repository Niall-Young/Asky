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
    private var checkedIndex: (url: URL, modified: Date, bytes: Int)?

    func run(store: LocalStore, memory: MemoryFolder, memoryEnabled: Bool, now: Date = .now, force: Bool = false,
             completion: @MainActor @Sendable () async -> AppModel.BackgroundCompletionResolution) async {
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
            await extractor.run(now: now)
        }
        // Extraction can mark the folder dirty in this same pass.
        if extract || consolidate {
            await MemoryConsolidator(store: store, memory: memory) { try await complete($0, $1, 4096) }.run()
            if !extract && consolidate {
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
