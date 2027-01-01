import Foundation
import Testing
@testable import LocalStore

@Suite struct LauncherUsageStoreTests {
    @Test func persistsFrecencyQueryAffinityAndPinsAcrossRestarts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asky-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        do {
            let localStore = try LocalStore(root: root)
            let usage = LauncherUsageStore(database: localStore.db)
            usage.loadSynchronously()

            usage.recordUse(kind: .app, targetID: "/Applications/Figma.app", title: "Figma", query: "fig", at: now, persistSynchronously: true)
            usage.recordUse(kind: .app, targetID: "/Applications/Figma.app", title: "Figma", query: "fig", at: now.addingTimeInterval(60), persistSynchronously: true)
            usage.setPinned(true, kind: .app, targetID: "/Applications/Safari.app", title: "Safari", at: now, persistSynchronously: true)
            usage.setPinned(true, kind: .searchCommand, targetID: "files", title: "搜索文件", at: now.addingTimeInterval(10), persistSynchronously: true)
        }

        // Re-open database in a fresh store instance to prove persistence survives restart.
        let reopenedStore = try LocalStore(root: root)
        let reopened = LauncherUsageStore(database: reopenedStore.db)
        reopened.loadSynchronously()

        let checkTime = now.addingTimeInterval(120)
        #expect(reopened.effectiveScore(kind: .app, targetID: "/Applications/Figma.app", at: checkTime) > 1.9)
        #expect(reopened.queryAffinityScore(query: "FIG", kind: .app, targetID: "/Applications/Figma.app", at: checkTime) > 1.9)
        #expect(reopened.pinnedItems().map(\.targetID) == ["/Applications/Safari.app", "files"])
        #expect(reopened.isPinned(kind: .app, targetID: "/Applications/Safari.app"))
        #expect(reopened.suggestedItems(limit: 5, excludingPinned: true, at: checkTime).map(\.targetID) == ["/Applications/Figma.app"])
    }

    @Test func usagePruningKeepsPinsAndRecentEntries() throws {
        let local = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        try local.db.execute("""
            WITH RECURSIVE items(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM items WHERE n<4001)
            INSERT INTO launcher_item_usage(item_key,item_kind,target_id,last_used_at,pinned)
            SELECT 'app:' || n,'app',n,n,n=1 FROM items
            """)
        let usage = LauncherUsageStore(database: local.db)
        usage.recordUse(kind: .app, targetID: "/Applications/New.app", title: "New", query: nil, persistSynchronously: true)
        #expect(try local.db.scalarInt("SELECT COUNT(*) FROM launcher_item_usage") == 4000)
        #expect(try local.db.scalarInt("SELECT pinned FROM launcher_item_usage WHERE item_key = 'app:1'") == 1)
        #expect(try local.db.scalarInt("SELECT COUNT(*) FROM launcher_item_usage WHERE item_key IN ('app:2', 'app:3')") == 0)
    }

    @Test func filesDecayMuchFasterThanApplications() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asky-decay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(inMemoryWithRoot: root)
        let usage = LauncherUsageStore(database: store.db)
        usage.loadSynchronously()

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<5 {
            let t = start.addingTimeInterval(Double(i * 60))
            usage.recordUse(kind: .app, targetID: "/Applications/Figma.app", title: "Figma", at: t, persistSynchronously: true)
            usage.recordUse(kind: .file, targetID: "/Users/test/poster_v2.fig", title: "poster_v2.fig", at: t, persistSynchronously: true)
        }

        // After 7 days (168h): file (36h half-life) decays by ~25x while app (14d half-life) keeps >70%.
        let sevenDaysLater = start.addingTimeInterval(7 * 86_400)
        let appScore = usage.effectiveScore(kind: .app, targetID: "/Applications/Figma.app", at: sevenDaysLater)
        let fileScore = usage.effectiveScore(kind: .file, targetID: "/Users/test/poster_v2.fig", at: sevenDaysLater)
        #expect(appScore > 3.0)
        #expect(fileScore < 0.3)
        #expect(appScore > fileScore * 10)
    }

    @Test func resetRankingClearsScoreAndQueryAffinityWhilePreservingPin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asky-reset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let usage = LauncherUsageStore(database: store.db)
        usage.loadSynchronously()

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        usage.recordUse(kind: .app, targetID: "/Applications/WeChat.app", title: "微信", query: "wx", at: now, persistSynchronously: true)
        usage.setPinned(true, kind: .app, targetID: "/Applications/WeChat.app", title: "微信", at: now, persistSynchronously: true)
        usage.recordUse(kind: .file, targetID: "/Users/test/old_v2.fig", title: "old_v2.fig", query: "old", at: now, persistSynchronously: true)

        #expect(usage.hasRankingHistory(kind: .app, targetID: "/Applications/WeChat.app"))
        #expect(usage.hasRankingHistory(kind: .file, targetID: "/Users/test/old_v2.fig"))

        usage.resetRanking(kind: .app, targetID: "/Applications/WeChat.app", persistSynchronously: true)
        usage.resetRanking(kind: .file, targetID: "/Users/test/old_v2.fig", persistSynchronously: true)

        #expect(!usage.hasRankingHistory(kind: .app, targetID: "/Applications/WeChat.app"))
        #expect(!usage.hasRankingHistory(kind: .file, targetID: "/Users/test/old_v2.fig"))
        #expect(usage.isPinned(kind: .app, targetID: "/Applications/WeChat.app"))
        #expect(usage.queryAffinityScore(query: "wx", kind: .app, targetID: "/Applications/WeChat.app", at: now) == 0)
        #expect(usage.suggestedItems(limit: 5, excludingPinned: false, at: now).isEmpty)

        // Verify reset persisted to SQLite.
        let reloaded = LauncherUsageStore(database: try LocalStore(root: root).db)
        reloaded.loadSynchronously()
        #expect(reloaded.isPinned(kind: .app, targetID: "/Applications/WeChat.app"))
        #expect(!reloaded.hasRankingHistory(kind: .app, targetID: "/Applications/WeChat.app"))
        #expect(!reloaded.hasRankingHistory(kind: .file, targetID: "/Users/test/old_v2.fig"))
    }

    @Test func inMemoryBatchReadsStaySubMillisecond() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asky-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(inMemoryWithRoot: root)
        let usage = LauncherUsageStore(database: store.db)
        usage.loadSynchronously()

        let now = Date()
        var paths: [String] = []
        for i in 0..<500 {
            let path = "/Users/test/Design/project-\(i)/banner_v\(i % 5).fig"
            paths.append(path)
            usage.recordUse(kind: .file, targetID: path, title: "banner_v\(i % 5).fig", query: "banner", at: now, persistSynchronously: true)
        }

        let probeBatch = Array(paths.prefix(48))
        let start = ContinuousClock.now
        for _ in 0..<200 {
            let signals = usage.fileSignals(for: probeBatch, query: "banner", at: now)
            #expect(signals.count == 48)
        }
        let elapsed = start.duration(to: .now)
        // 200 lookups of 48 items should easily stay well under 250ms (< 1.25ms per search).
        #expect(elapsed < .milliseconds(250))
    }

    @Test func inMemoryCacheCapsItemsAndQueryAffinitiesBeyondFiveThousandWrites() {
        let usage = LauncherUsageStore(database: nil)
        usage.loadSynchronously()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 0..<5 {
            usage.setPinned(true, kind: .app, targetID: "/Applications/Pinned\(i).app", title: "Pinned\(i)", at: base)
        }
        for i in 0..<5_200 {
            let ts = base.addingTimeInterval(Double(i))
            usage.recordUse(
                kind: .file,
                targetID: "/Users/test/file-\(i).md",
                title: "file-\(i).md",
                query: "q\(i)",
                at: ts
            )
        }

        #expect(usage.cachedItemCount <= LauncherUsageStore.maxItemUsageRows + 256)
        #expect(usage.cachedAffinityCount <= LauncherUsageStore.maxQueryAffinityRows + 256)
        // Pinned items are never evicted by unpinned usage pressure.
        for i in 0..<5 {
            #expect(usage.isPinned(kind: .app, targetID: "/Applications/Pinned\(i).app"))
        }
        // Most recently used item survives; oldest low-score item was evicted.
        #expect(usage.record(kind: .file, targetID: "/Users/test/file-5199.md") != nil)
        #expect(usage.record(kind: .file, targetID: "/Users/test/file-0.md") == nil)
    }

    @Test func warmupReplaysOrderedMutationsOverPersistedScores() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let seed = LauncherUsageStore(database: store.db)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let now = start.addingTimeInterval(3600)
        let file = "/tmp/high", reset = "/tmp/reset", removed = "/tmp/removed"
        for path in [file, reset, removed] {
            for _ in 0..<10 {
                seed.recordUse(kind: .file, targetID: path, title: path, query: "work", at: start, persistSynchronously: true)
            }
            seed.setPinned(true, kind: .file, targetID: path, title: path, at: start, persistSynchronously: true)
        }
        let ready = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let usage = LauncherUsageStore(database: store.db) {
            ready.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        usage.prewarm()
        try #require(ready.wait(timeout: .now() + 5) == .success)
        usage.recordUse(kind: .file, targetID: file, title: "New", query: "WORK", at: now)
        usage.setPinned(false, kind: .file, targetID: reset, title: "R", at: now)
        usage.setPinned(true, kind: .file, targetID: reset, title: "R", at: now)
        usage.resetRanking(kind: .file, targetID: reset)
        usage.recordUse(kind: .file, targetID: reset, title: "R", query: "fresh", at: now)
        usage.resetRanking(kind: .file, targetID: removed)
        usage.setPinned(false, kind: .file, targetID: removed, title: "X", at: now)
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM launcher_item_usage WHERE pinned = 1 AND decayed_score = 10") == 3)
        release.signal()
        usage.loadSynchronously()
        let reopened = LauncherUsageStore(database: try LocalStore(root: root).db)
        reopened.loadSynchronously()
        let expected = seed.effectiveScore(kind: .file, targetID: file, at: now) + 1
        let affinity = seed.queryAffinityScore(query: "work", kind: .file, targetID: file, at: now) + 1
        for cache in [usage, reopened] {
            #expect(cache.effectiveScore(kind: .file, targetID: file, at: now) == expected)
            #expect(cache.queryAffinityScore(query: "work", kind: .file, targetID: file, at: now) == affinity)
            #expect(cache.record(kind: .file, targetID: file)?.pinnedAt == start)
            #expect(cache.record(kind: .file, targetID: reset)?.pinnedAt == now)
            #expect(cache.effectiveScore(kind: .file, targetID: reset, at: now) == 1)
            #expect(cache.queryAffinityScore(query: "work", kind: .file, targetID: reset, at: now) == 0)
            #expect(cache.queryAffinityScore(query: "fresh", kind: .file, targetID: reset, at: now) == 1)
            #expect(cache.record(kind: .file, targetID: removed) == nil)
        }
        #expect(usage.pinnedItems() == reopened.pinnedItems())
    }

    @Test func failedWarmupRetainsUnpublishedMutationsForRetry() throws {
        let local = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let db = local.db
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try db.run("""
            INSERT INTO launcher_item_usage(item_key,item_kind,target_id,decayed_score,last_used_at,pinned,pinned_at)
            VALUES('file:/tmp/f','file','/tmp/f',80,?,1,?)
            """, [now, now])
        try db.execute("ALTER TABLE launcher_query_affinity RENAME TO unavailable")
        let usage = LauncherUsageStore(database: db)
        usage.loadSynchronously()
        usage.recordUse(kind: .file, targetID: "/tmp/f", title: "F", query: "x", at: now, persistSynchronously: true)
        #expect(try db.query("SELECT decayed_score FROM launcher_item_usage").first?.double("decayed_score") == 80)
        try db.execute("ALTER TABLE unavailable RENAME TO launcher_query_affinity")
        usage.loadSynchronously()
        #expect(usage.isPinned(kind: .file, targetID: "/tmp/f"))
        #expect(usage.effectiveScore(kind: .file, targetID: "/tmp/f", at: now) == 81)
        #expect(try db.query("SELECT decayed_score FROM launcher_item_usage").first?.double("decayed_score") == 81)
    }
}
