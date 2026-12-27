import Testing
import ToolService
import Foundation
import Contracts
import LocalStore
@testable import Memory

private func makeIsolatedMemoryEnv() throws -> (LocalStore, MemoryFolder, URL) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("asky-crosslingual-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try LocalStore(inMemoryWithRoot: root)
    let memory = MemoryFolder(store)
    return (store, memory, root)
}

@Suite struct AlmaCrossLingualMemoryTests {

    @Test func bilingualRecallDoesNotNeedTags() async throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        try memory.add("I prefer oat milk in coffee")
        try memory.add("My flight seat is always by the window")
        try memory.add("我住在上海")
        #expect(memory.search("拿铁有什么忌口").first?.snippet.contains("milk") == true)
        #expect(await memory.searchAsync("出差订机票选座位").first?.snippet.contains("flight") == true)
        #expect(memory.search("Shanghai").first?.snippet.contains("上海") == true)
        #expect(memory.search("今天天气怎么样").isEmpty)
    }

    @Test func restoreReturnsOnlyToCore() throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        try memory.add("Aurora", file: "work.md")
        try memory.remove("Aurora")
        #expect(memory.search("Aurora").isEmpty)
        let item = try #require(memory.listArchived().first)
        try memory.restoreArchived(item)
        #expect(memory.read().contains("Fact: Aurora"))
        #expect(memory.listArchived().isEmpty)
    }

    @Test func softArchiveAutoPurgesRecordsOlderThan30Days() throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let nov1 = Date(timeIntervalSince1970: 1_793_491_200) // 2026-11-01T00:00:00Z
        let nov25 = nov1.addingTimeInterval(24 * 86_400)     // 2026-11-25T00:00:00Z
        let dec10 = nov1.addingTimeInterval(39 * 86_400)     // 2026-12-10T00:00:00Z (>30d after Nov 1, <30d after Nov 25)
        let dec30 = nov1.addingTimeInterval(59 * 86_400)     // 2026-12-30T00:00:00Z (>30d after Nov 25)

        try memory.add("Old entry from Nov 1", file: "notes.md", now: nov1)
        try memory.add("Recent entry from Nov 25", file: "notes.md", now: nov25)

        try memory.remove("Old entry from Nov 1", file: "notes.md", now: nov1)
        try memory.remove("Recent entry from Nov 25", file: "notes.md", now: nov25)

        // On Dec 10: Nov 1 (39 days old) is auto-purged, Nov 25 (15 days old) remains.
        let onDec10 = memory.listArchived(now: dec10)
        #expect(onDec10.count == 1)
        #expect(onDec10.first?.content.contains("Recent entry from Nov 25") == true)

        // On Dec 30: Nov 25 (35 days old) is also purged and the empty monthly file is removed.
        let onDec30 = memory.listArchived(now: dec30)
        #expect(onDec30.isEmpty)
        let novArchive = memory.archiveDirectoryURL.appendingPathComponent("2026-11.md")
        #expect(!FileManager.default.fileExists(atPath: novArchive.path))
    }

    // MARK: - 4. SOUL.md 30-Minute Session Idle Quiet Gate

    @Test func backgroundSoulWriteIsDeferredDuringActiveSessionAndFlushedAfter30MinutesQuiet() async throws {
        let (store, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let t0 = Date(timeIntervalSince1970: 1_798_156_800)
        try memory.ensureSoulExists(style: "friendly", customInstructions: "Original instructions")
        let initialSoul = memory.readSoul()

        // Record an active conversation turn at t0.
        let conv = ConversationStore(store)
        let cid = try conv.create(title: "Active chat", now: t0)
        try conv.append(conversationID: cid, role: "user", text: "Let's keep working", now: t0)

        let evolvedSoul = "# Asky Soul (SOUL)\n\n## Communication Style\n- Evolved concise style\n"

        // 10 minutes after last active turn: must defer and NOT mutate SOUL.md on disk (protects KV cache).
        let at10m = t0.addingTimeInterval(10 * 60)
        #expect(!MemoryFolder.isSoulQuietPeriodSatisfied(in: store, now: at10m))
        let outcome = try memory.writeSoulAutomatically(evolvedSoul, in: store, now: at10m)
        #expect(outcome == .deferredUntilQuiet(lastActiveAt: t0))
        #expect(memory.readSoul() == initialSoul)

        // 29m59s after last active turn: still inside 30-minute quiet gate.
        let at29m59s = t0.addingTimeInterval(30 * 60 - 1)
        #expect(try !memory.flushPendingSoulIfQuiet(in: store, now: at29m59s))
        #expect(memory.readSoul() == initialSoul)

        // Exactly 30m00s after last active turn: only the dedicated flush may apply the deferred SOUL.md update.
        let at30m = t0.addingTimeInterval(30 * 60)
        #expect(MemoryFolder.isSoulQuietPeriodSatisfied(in: store, now: at30m))
        let consolidator = MemoryConsolidator(store: store, memory: memory) { _, _ in "{}" }
        _ = await consolidator.run(now: at30m)
        #expect(memory.readSoul() == initialSoul)
        #expect(try memory.flushPendingSoulIfQuiet(in: store, now: at30m))
        #expect(memory.readSoul() == evolvedSoul)
        #expect(store.setting(MemoryFolder.pendingSoulContentKey) == nil)
    }

    @Test func manualUserSoulEditPreventsStaleDeferredBackgroundOverwrite() throws {
        let (store, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let t0 = Date(timeIntervalSince1970: 1_798_156_800)
        try memory.writeSoul("# Asky Soul\n- Initial\n")
        let conv = ConversationStore(store)
        let cid = try conv.create(title: "Chat", now: t0)
        try conv.append(conversationID: cid, role: "user", text: "Hi", now: t0)

        // Background write is deferred at +5m.
        let deferred = try memory.writeSoulAutomatically("# Asky Soul\n- Background proposal\n", in: store, now: t0.addingTimeInterval(5 * 60))
        #expect(deferred == .deferredUntilQuiet(lastActiveAt: t0))

        // User edits SOUL.md manually in Settings at +10m.
        let manualContent = "# Asky Soul\n- My hand-crafted persona\n"
        try memory.writeSoul(manualContent)

        // After 35m quiet, flush must detect the user's edit and drop the stale deferred proposal.
        #expect(try !memory.flushPendingSoulIfQuiet(in: store, now: t0.addingTimeInterval(35 * 60)))
        #expect(memory.readSoul() == manualContent)
    }

    // MARK: - 5. MemoryExtractor Health Integration

    @Test func memoryExtractorRecordsMaintenanceHealthOnFailureAndRecovery() async throws {
        struct TransientFailure: Error, LocalizedError {
            var errorDescription: String? { "HTTP 503 upstream overloaded for sk-secret12345678" }
        }
        let (store, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let conv = ConversationStore(store)
        let cid = try conv.create(title: "Coffee")
        try conv.append(conversationID: cid, role: "user", text: "I prefer oat milk in my coffee")
        try SourceStore(store).upsert(SourceRecord(
            id: "conversation:\(cid)",
            kind: "conversation",
            title: "Coffee",
            permissions: [.read, .aiUse, .extraction]
        ))
        let t1 = Date(timeIntervalSince1970: 1_798_156_800)
        try ExtractionQueue(store).enqueue("conversation:\(cid)", now: t1)

        var failing = MemoryExtractor(store: store, memory: memory) { _, _ in throw TransientFailure() }
        failing.minIdle = 0
        #expect(await failing.run(now: t1).isEmpty)

        let healthStore = MemoryMaintenanceHealthStore(store)
        let failedSnap = healthStore.snapshot()
        #expect(failedSnap.consecutiveFailures == 1)
        #expect(failedSnap.pendingQueueCount == 1)
        if case .requestFailed(let msg) = failedSnap.lastReason {
            #expect(msg.contains("503"))
            #expect(!msg.contains("sk-secret12345678"))
        } else {
            Issue.record("Expected .requestFailed status, got \(failedSnap.lastReason)")
        }

        let t2 = t1.addingTimeInterval(60)
        var succeeding = MemoryExtractor(store: store, memory: memory) { _, _ in
            #"{"add":[{"file":"habits.md","description":"Beverage preferences","type":"user","keywords":["coffee","oat milk","咖啡","燕麦奶","牛奶","忌口"],"content":"User prefers oat milk in coffee"}]}"#
        }
        succeeding.minIdle = 0
        let written = await succeeding.run(now: t2)
        #expect(written == ["User prefers oat milk in coffee"])

        let okSnap = healthStore.snapshot()
        #expect(okSnap.lastReason == .healthy)
        #expect(okSnap.consecutiveFailures == 0)
        #expect(okSnap.pendingQueueCount == 0)
        #expect(okSnap.lastExtractionSucceededAt == t2)
    }
}
