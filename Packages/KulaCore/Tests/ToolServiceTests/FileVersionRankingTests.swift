import Foundation
import LocalStore
import Testing
@testable import ToolService

@Suite struct FileVersionRankingTests {
    @Test func parserRecognizesCommonDesignerAndDocumentVersionPatterns() throws {
        let html = try #require(FileVersionParser.parse("user-doc-v0.3.html"))
        #expect(html.stem == "user-doc")
        #expect(html.fileExtension == "html")
        #expect(html.versionTuple == [0, 3])

        let fig = try #require(FileVersionParser.parse("首页改版_V4.fig"))
        #expect(fig.stem == "首页改版")
        #expect(fig.fileExtension == "fig")
        #expect(fig.versionTuple == [4])

        let attached = try #require(FileVersionParser.parse("海报v12.psd"))
        #expect(attached.stem == "海报")
        #expect(attached.versionTuple == [12])

        let chinese = try #require(FileVersionParser.parse("方案第3版.pdf"))
        #expect(chinese.stem == "方案")
        #expect(chinese.versionTuple == [3])

        let finalTagged = try #require(FileVersionParser.parse("Banner_v2_final.png"))
        #expect(finalTagged.stem == "banner")
        #expect(finalTagged.versionTuple == [2])
        #expect(finalTagged.isFinalTag)

        let dated = try #require(FileVersionParser.parse("需求评审-2026-12-21.docx"))
        #expect(dated.stem == "需求评审")
        #expect(dated.versionTuple == [2026, 12, 21])

        let paren = try #require(FileVersionParser.parse("设计稿 (2).sketch"))
        #expect(paren.stem == "设计稿")
        #expect(paren.versionTuple == [2])

        #expect(!FileVersionParser.querySpecifiesBeyondStem("user-doc", stem: "user-doc"))
        #expect(FileVersionParser.querySpecifiesBeyondStem("user-doc-v0.1", stem: "user-doc"))
        #expect(FileVersionParser.querySpecifiesBeyondStem("首页改版 v2", stem: "首页改版"))
    }

    @Test func newlyCreatedV4BeatsHistoricallyHeavyV2WhileActivelyUsedV3StillWins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asky-ver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(inMemoryWithRoot: root)
        let usage = LauncherUsageStore(database: store.db)
        usage.loadSynchronously()

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let threeDaysAgo = now.addingTimeInterval(-3 * 86_400)
        let oneDayAgo = now.addingTimeInterval(-86_400)
        let fiveMinsAgo = now.addingTimeInterval(-300)

        // Scenario A: V2 was opened 15 times before V4 existed; V4 was just saved 5 minutes ago.
        for i in 0..<15 {
            usage.recordUse(
                kind: .file,
                targetID: "/Users/designer/Work/poster_v2.fig",
                title: "poster_v2.fig",
                query: "poster",
                at: threeDaysAgo.addingTimeInterval(Double(i * 120)),
                persistSynchronously: true
            )
        }

        let scenarioACandidates = [
            FileRankingCandidate(path: "/Users/designer/Work/poster_v1.fig", fileName: "poster_v1.fig",
                                 baseScore: 0.9, tier: 2, isDirectory: false,
                                 mtime: threeDaysAgo.addingTimeInterval(-86_400).timeIntervalSince1970, stableOrder: 0),
            FileRankingCandidate(path: "/Users/designer/Work/poster_v2.fig", fileName: "poster_v2.fig",
                                 baseScore: 0.9, tier: 2, isDirectory: false,
                                 mtime: threeDaysAgo.timeIntervalSince1970, stableOrder: 1),
            FileRankingCandidate(path: "/Users/designer/Work/poster_v4.fig", fileName: "poster_v4.fig",
                                 baseScore: 0.9, tier: 2, isDirectory: false,
                                 mtime: fiveMinsAgo.timeIntervalSince1970, stableOrder: 2),
        ]

        let rankedA = FileResultRanker.rank(candidates: scenarioACandidates, query: "poster", usageStore: usage, limit: 5, now: now)
        #expect(rankedA.first?.candidate.fileName == "poster_v4.fig")

        // Scenario B: V4 was created yesterday, but today (AFTER V4 mtime) the designer opened V3 6 times.
        let usageB = LauncherUsageStore(database: store.db)
        usageB.resetRanking(kind: .file, targetID: "/Users/designer/Work/poster_v2.fig", persistSynchronously: true)
        for i in 0..<6 {
            usageB.recordUse(
                kind: .file,
                targetID: "/Users/designer/Work/poster_v3.fig",
                title: "poster_v3.fig",
                query: "poster",
                at: now.addingTimeInterval(Double(-1800 + i * 180)),
                persistSynchronously: true
            )
        }

        let scenarioBCandidates = [
            FileRankingCandidate(path: "/Users/designer/Work/poster_v3.fig", fileName: "poster_v3.fig",
                                 baseScore: 0.9, tier: 2, isDirectory: false,
                                 mtime: threeDaysAgo.timeIntervalSince1970, stableOrder: 0),
            FileRankingCandidate(path: "/Users/designer/Work/poster_v4.fig", fileName: "poster_v4.fig",
                                 baseScore: 0.9, tier: 2, isDirectory: false,
                                 mtime: oneDayAgo.timeIntervalSince1970, stableOrder: 1),
        ]

        let rankedB = FileResultRanker.rank(candidates: scenarioBCandidates, query: "poster", usageStore: usageB, limit: 5, now: now)
        #expect(rankedB.first?.candidate.fileName == "poster_v3.fig")
    }

    @Test func issue71ScenariosSameDirCrossDirOldModifiedAndExactQuery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-issue71-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let shallow = root.appending(path: "Desktop")
        let deep = root.appending(path: "Projects/ClientA/2026/Q4/Deliverables")
        try FileManager.default.createDirectory(at: shallow, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)

        let v1 = shallow.appending(path: "user-doc-v0.1.html")
        let v2 = shallow.appending(path: "user-doc-v0.2.html")
        let v3Deep = deep.appending(path: "user-doc-v0.3.html")
        for file in [v1, v2, v3Deep] { try Data("<html></html>".utf8).write(to: file) }

        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: v1.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-1800)], ofItemAtPath: v2.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: v3Deep.path)

        let index = LocalFileIndex(cacheDirectory: nil)
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true)
        for _ in 0..<100 where !index.hasReadySnapshot { try await Task.sleep(for: .milliseconds(20)) }

        // 1 & 2. Cross-directory: deeper newest v0.3 beats shallower older v0.2 and v0.1.
        let crossDirHits = try #require(index.searchCached("user-doc", limit: 5, requireRootThreshold: true))
        #expect(crossDirHits.map(\.title) == ["user-doc-v0.3.html", "user-doc-v0.2.html", "user-doc-v0.1.html"])

        // 3. Explicit old version query directly finds v0.1 first.
        let exactOldHits = try #require(index.searchCached("user-doc-v0.1.html", limit: 5, requireRootThreshold: true))
        #expect(exactOldHits.first?.title == "user-doc-v0.1.html")
        #expect(exactOldHits.first?.score == 1.0)

        // 4. Old version v0.1 gets modified more recently than v0.3 -> v0.1 becomes first.
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(60)], ofItemAtPath: v1.path)
        index.syncDirectories([shallow.path])
        let oldModifiedHits = try #require(index.searchCached("user-doc", limit: 5, requireRootThreshold: true))
        #expect(oldModifiedHits.first?.title == "user-doc-v0.1.html")
    }

    @Test func cachedRecentlyModifiedFiltersNoiseAndStaysFastOnLargeIndex() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-recent-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = root.appending(path: "Docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)

        for i in 0..<1_200 {
            try Data().write(to: docs.appending(path: "archive-\(i).md"))
        }
        let noise = docs.appending(path: "~$temp.docx")
        let target = docs.appending(path: "design-spec-v4.fig")
        try Data().write(to: target)
        try Data().write(to: noise)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(30)], ofItemAtPath: target.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(60)], ofItemAtPath: noise.path)

        let index = LocalFileIndex(cacheDirectory: nil)
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true)
        for _ in 0..<150 where !index.hasReadySnapshot { try await Task.sleep(for: .milliseconds(20)) }

        let recent = try #require(index.cachedRecentlyModified(limit: 4, type: .file))
        #expect(recent.first?.title == "design-spec-v4.fig")
        #expect(!recent.contains(where: { $0.title == "~$temp.docx" }))

        // Second call hits the 10s memory TTL cache and stays sub-millisecond.
        let start = ContinuousClock.now
        for _ in 0..<100 {
            _ = index.cachedRecentlyModified(limit: 4, type: .file)
        }
        let cacheElapsed = start.duration(to: .now)
        #expect(cacheElapsed < .milliseconds(50))

        // Top-K search with version ranking over 1200+ files stays fast.
        let searchStart = ContinuousClock.now
        for _ in 0..<50 {
            let hits = index.searchCached("design-spec", limit: 8, requireRootThreshold: true)
            #expect(hits?.first?.title == "design-spec-v4.fig")
        }
        let searchElapsed = searchStart.duration(to: .now)
        #expect(searchElapsed < .milliseconds(250))
    }
}
