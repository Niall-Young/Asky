import Testing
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

    // MARK: - 1. Bilingual Frontmatter Prompt Enforcement

    @Test func extractorAndConsolidatorPromptsMandateBilingualKeywords() {
        #expect(MemoryExtractor.systemPrompt.contains("4–8"))
        #expect(MemoryExtractor.systemPrompt.contains("colloquial Chinese"))
        #expect(MemoryExtractor.systemPrompt.contains("oat milk"))
        #expect(MemoryExtractor.systemPrompt.contains("燕麦奶"))
        #expect(MemoryExtractor.systemPrompt.contains("乳糖不耐"))
        #expect(MemoryExtractor.systemPrompt.contains("忌口"))

        #expect(MemoryConsolidator.systemPrompt.contains("4–8"))
        #expect(MemoryConsolidator.systemPrompt.contains("colloquial Chinese"))
        #expect(MemoryConsolidator.systemPrompt.contains("燕麦奶"))
        #expect(MemoryConsolidator.systemPrompt.contains("乳糖不耐"))
        #expect(MemoryConsolidator.singleTopicPrompt.contains("4–8"))
        #expect(MemoryConsolidator.singleTopicPrompt.contains("忌口"))
    }

    // MARK: - 2. Cross-Lingual Recall (Colloquial Chinese Query -> English Memory)

    @Test func colloquialChineseQueryRecallsEnglishMemoryWithBilingualKeywords() async throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        try memory.add(
            "User is lactose intolerant and prefers oat milk for coffee",
            file: "habits.md",
            description: "Dietary restrictions and daily beverage preferences",
            type: .user,
            keywords: ["coffee", "oat milk", "lactose", "咖啡", "燕麦奶", "乳糖不耐", "忌口", "牛奶"]
        )
        try memory.add(
            "User is building a native macOS launcher in Swift 6",
            file: "projects.md",
            description: "Ongoing software projects",
            type: .project,
            keywords: ["Swift", "macOS", "launcher", "启动器", "开发", "项目", "桌面应用"]
        )

        let recalled = memory.relevantTopics(for: "帮我点杯拿铁有什么忌口吗")
        #expect(recalled.first?.file == "habits.md")
        #expect(recalled.first?.text.contains("lactose intolerant") == true)

        let asyncRecalled = await memory.relevantTopicsAsync(for: "我喝咖啡能加牛奶吗")
        #expect(asyncRecalled.first?.file == "habits.md")

        let hits = memory.search(query: "乳糖不耐喝咖啡")
        #expect(hits.contains { $0.file == "habits.md" && $0.snippet.contains("oat milk") })

        let asyncHits = await memory.searchAsync("燕麦奶")
        #expect(asyncHits.contains { $0.file == "habits.md" })

        // Unrelated query must not produce false-positive topic pre-recall.
        #expect(memory.relevantTopics(for: "今天天气怎么样").isEmpty)
    }

    @Test func pureChineseQueryRecallsLegacyEnglishOnlyMemoryWithoutChineseKeywords() async throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        // Simulate legacy English-only topic files containing zero CJK characters.
        try memory.add(
            "User is lactose intolerant and prefers oat milk",
            file: "diet.md",
            description: "Food and drink preferences",
            type: .user,
            keywords: ["coffee", "oat milk", "lactose"]
        )
        try memory.add(
            "User prefers aisle seats on long-haul flights and quiet hotel rooms away from elevators",
            file: "travel.md",
            description: "Business travel preferences",
            type: .feedback,
            keywords: ["flight", "seat", "hotel", "aisle"]
        )
        try memory.add(
            "User prefers concise Swift 6 code refactoring examples",
            file: "coding.md",
            description: "Software engineering style",
            type: .feedback,
            keywords: ["swift", "refactor", "architecture"]
        )

        let drinkTopics = await memory.relevantTopicsAsync(for: "帮我点杯拿铁能加牛奶吗，有什么忌口")
        #expect(drinkTopics.first?.file == "diet.md")

        let travelTopics = await memory.relevantTopicsAsync(for: "下周出差订机票选座位和酒店有什么偏好")
        #expect(travelTopics.first?.file == "travel.md")

        let codingSearch = await memory.searchAsync("重构这段代码风格")
        #expect(codingSearch.contains { $0.file == "coding.md" })

        // Unrelated query stays empty.
        #expect(await memory.relevantTopicsAsync(for: "今天天气怎么样").isEmpty)
    }

    @Test @MainActor func mainThreadRecallDoesNotBlockAndStillRecallsCrossLingualMemory() throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        try memory.add(
            "User is lactose intolerant and prefers oat milk",
            file: "habits.md",
            description: "Dietary preferences",
            type: .user,
            keywords: ["coffee", "oat milk", "lactose", "咖啡", "燕麦奶", "乳糖不耐", "忌口", "牛奶"]
        )

        let recalled = memory.relevantTopics(for: "点咖啡有什么忌口")
        #expect(recalled.first?.file == "habits.md")

        let hits = memory.search(query: "牛奶忌口")
        #expect(hits.contains { $0.file == "habits.md" })
    }

    @Test func cooperativePoolSyncCallsNeverBlockAndAsyncBatchedSearchWarmsCache() async throws {
        let (_, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        for i in 1...12 {
            try memory.add("User preference item \(i) about daily routine", file: "habits.md")
        }
        try memory.add(
            "User is lactose intolerant and prefers oat milk for coffee",
            file: "habits.md",
            description: "Dietary preferences",
            type: .user,
            keywords: ["coffee", "oat milk", "lactose", "咖啡", "燕麦奶", "乳糖不耐", "忌口", "牛奶"]
        )

        // Sync calls from Swift's cooperative pool never block on NLEmbedding disk load and still hit via
        // lexical + cross-lingual bridge + cached vectors.
        let syncHits = memory.search("帮我点杯拿铁有什么忌口")
        #expect(syncHits.contains { $0.file == "habits.md" && $0.snippet.contains("oat milk") })

        // Async GCD-offloaded call computes batched per-file NLEmbedding vectors and populates the cache.
        let asyncHits = await memory.searchAsync("帮我点杯拿铁有什么忌口")
        #expect(asyncHits.contains { $0.file == "habits.md" && $0.snippet.contains("oat milk") })

        // Follow-up sync call immediately leverages the warmed cache without blocking.
        let warmTopics = memory.relevantTopics(for: "帮我点杯拿铁有什么忌口")
        #expect(warmTopics.first?.file == "habits.md")
    }

    // MARK: - 3. 30-Day .archive/YYYY-MM.md Soft Archiving & Restore

    @Test func consolidationSoftArchivesRetiredTopicsAndEntriesAndRestoresThem() async throws {
        let (store, memory, root) = try makeIsolatedMemoryEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let dec2026 = Date(timeIntervalSince1970: 1_798_156_800) // 2026-12-25T00:00:00Z
        try memory.add("User lives in Shanghai", section: "About Me", now: dec2026)
        try memory.add("User drinks oat milk lattes", section: "Preferences", now: dec2026)
        try memory.add(
            "User is migrating legacy service Alpha",
            file: "legacy.md",
            description: "Legacy migration notes",
            type: .project,
            keywords: ["Alpha", "migration", "旧服务", "迁移"],
            now: dec2026
        )
        try memory.add(
            "User is building Asky memory",
            file: "projects.md",
            description: "Active projects",
            type: .project,
            keywords: ["Asky", "memory", "记忆", "项目"],
            now: dec2026
        )

        MemoryConsolidator.markDirty(store)
        var consolidator = MemoryConsolidator(store: store, memory: memory) { _, _ in
            #"""
            {"files":[
              {"name":"MEMORY.md","content":"# Asky Memory\n\n## About Me\n- User lives in Hangzhou\n\n## Preferences\n- User drinks oat milk lattes\n\n## Topic Files\n- [projects.md](projects.md) — Active projects"},
              {"name":"projects.md","content":"---\ntype: project\ndescription: Active projects\nkeywords: Asky, memory, 记忆, 项目\nupdated_at: 2026-12-25\n---\n\n# projects\n\n- User is building Asky memory"}]}
            """#
        }
        consolidator.minInterval = 0
        #expect(await consolidator.run(now: dec2026))

        // Retired topic file is removed from active topics, but preserved in Memory/.archive/2026-12.md.
        #expect(memory.topicFiles() == ["projects.md"])
        let archiveFile = memory.archiveDirectoryURL.appendingPathComponent("2026-12.md")
        #expect(FileManager.default.fileExists(atPath: archiveFile.path))

        let archived = memory.listArchived(now: dec2026)
        let retiredTopic = try #require(archived.first { $0.kind == .topicFile && $0.originalFile == "legacy.md" })
        #expect(retiredTopic.content.contains("User is migrating legacy service Alpha"))

        let retiredEntry = try #require(archived.first { $0.kind == .entry && $0.originalFile == "MEMORY.md" })
        #expect(retiredEntry.content.contains("User lives in Shanghai"))
        #expect(retiredEntry.section == "About Me")

        // Archived items must never pollute active search or topic recall.
        #expect(memory.search("legacy service Alpha").isEmpty)

        // Restore retired topic file and verify active file + MEMORY.md index registration.
        try memory.restoreArchived(id: retiredTopic.id, now: dec2026)
        #expect(memory.topicFiles().contains("legacy.md"))
        #expect(memory.read("legacy.md").contains("User is migrating legacy service Alpha"))
        #expect(memory.read().contains("[legacy.md](legacy.md)"))

        // Restore retired entry back into MEMORY.md under About Me.
        try memory.restoreArchived(retiredEntry, now: dec2026)
        #expect(memory.read().contains("- User lives in Shanghai"))
        #expect(memory.listArchived(now: dec2026).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: archiveFile.path))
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

        // Exactly 30m00s after last active turn: MemoryConsolidator / flush applies the deferred SOUL.md update.
        let at30m = t0.addingTimeInterval(30 * 60)
        #expect(MemoryFolder.isSoulQuietPeriodSatisfied(in: store, now: at30m))
        let consolidator = MemoryConsolidator(store: store, memory: memory) { _, _ in "{}" }
        _ = await consolidator.run(now: at30m)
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
