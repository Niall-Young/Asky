import CoreServices
import Foundation
import os
import Testing
@testable import ToolService

@Suite struct LocalFileIndexIOTests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func waitForIndex(_ index: LocalFileIndex) async throws {
        for _ in 0..<1800 where !index.hasReadySnapshot { try await Task.sleep(for: .milliseconds(25)) }
        try #require(index.hasReadySnapshot)
    }

    @Test func rebuildPublishesCountsCompletionFailureAndRetry() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appending(path: "files")
        let cache = root.appending(path: "cache")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        for n in 0..<600 { try Data().write(to: files.appending(path: "note-\(n).txt")) }
        let index = LocalFileIndex(cacheDirectory: cache)
        let events = OSAllocatedUnfairLock(initialState: [LocalFileIndex.BuildStatus]())
        index.onBuildStatusChanged = { [weak index] in
            guard let status = index?.buildStatus else { return }
            events.withLock { $0.append(status) }
        }
        #expect(index.buildStatus == .idle)
        index.configure(scopes: [files], excluded: [], allowProtectedFolders: true)
        try await waitForIndex(index)
        guard case .completed(600, let first) = index.buildStatus else {
            Issue.record("Expected first completed snapshot"); return
        }
        #expect(events.withLock { $0.contains(.indexing(indexedCount: 600, progress: 0)) })
        try FileManager.default.removeItem(at: cache)
        try Data().write(to: cache)
        index.rebuild()
        for _ in 0..<400 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed(let message) = index.buildStatus else {
            Issue.record("Expected a failed write"); return
        }
        #expect(!message.isEmpty && index.hasReadySnapshot)
        try FileManager.default.removeItem(at: cache)
        index.rebuild()
        for _ in 0..<400 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(10)) }
        guard case .completed(600, let second) = index.buildStatus else {
            Issue.record("Expected recovery"); return
        }
        #expect(second > first)
        index.configure(scopes: [], excluded: [], allowProtectedFolders: true)
        guard case .completed(0, _) = index.buildStatus else { Issue.record("Stuck on empty scope"); return }
    }

    @Test func cancelRebuildPreservesLiveAndDiskSnapshotsAndAllowsRetry() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appending(path: "files"), cache = root.appending(path: "cache")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        for n in 0..<600 { try Data().write(to: files.appending(path: "note-\(n).txt")) }
        let index = LocalFileIndex(cacheDirectory: cache)
        index.configure(scopes: [files], excluded: [], allowProtectedFolders: true)
        try await waitForIndex(index)
        let original = index.buildStatus
        let url = cache.appending(path: LocalFileSnapshot.fileName)
        let bytes = try Data(contentsOf: url)
        for names in [false, true] {
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            index.onBuildStatusChanged = { [weak index] in
                guard let index, case .indexing(let count, let fraction) = index.buildStatus,
                      count >= 256, (fraction != nil) == names else { return }
                index.cancelRebuild()
                cancelled.withLock { $0 = Task.isCancelled }
            }
            index.rebuild()
            for _ in 0..<400 where !cancelled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(cancelled.withLock { $0 })
            #expect(index.buildStatus == original)
            #expect(index.searchCached("note-119", limit: 1)?.first?.title == "note-119.txt")
            #expect(try Data(contentsOf: url) == bytes)
        }
        index.onBuildStatusChanged = nil
        try Data().write(to: files.appending(path: "watcher-alive.txt"))
        index.syncDirectories([files.path])
        #expect(index.searchCached("watcher-alive", limit: 1)?.first?.title == "watcher-alive.txt")
        index.rebuild()
        for _ in 0..<400 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(10)) }
        guard case .completed(601, _) = index.buildStatus else { Issue.record("Retry failed"); return }
        #expect(try Data(contentsOf: url) != bytes)
    }

    @Test func corruptedSnapshotTablesAreRejected() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "snapshot")
        func load(offsets: [UInt32] = [0, 1, 2, 3], nameID: UInt32 = 2,
                  parent: UInt32 = 0, childCount: UInt32 = 2) throws -> LocalFileSnapshot? {
            let written = LocalFileSnapshot.write(
                to: file, configFingerprint: 0, allowProtectedFolders: true, eventID: 1, builtAt: 0,
                roots: [root.path], uniqueMasks: [0, 0, 0], nameOffsets: offsets, nameBytes: Array("abc".utf8),
                parentIndex: [.max, 0, parent], nameAndFlags: [0xc0000000, 1, nameID], mtime: [0, 0, 0],
                childStart: [1, 0, 0], childCount: [childCount, 0, 0], tiers: [0, 0, 0]
            )
            try #require(written)
            return LocalFileSnapshot(contentsOf: file)
        }
        let good = try #require(try load())
        #expect(good.nameString(at: 2) == "c")
        #expect(good.nameString(forNameID: 3).isEmpty)
        #expect(good.nameString(at: -1).isEmpty)
        #expect(good.fullPath(at: 3).isEmpty)
        #expect(good.isDirectory(at: 0))
        #expect(good.isTraverseableDirectory(at: 0))
        for invalid in [-1, good.entryCount] {
            #expect(!good.isDirectory(at: invalid))
            #expect(!good.isTraverseableDirectory(at: invalid))
        }
        #expect(try load(offsets: [0, 2, 1, 3]) == nil)
        #expect(try load(offsets: [0, 1, .max, 3]) == nil)
        #expect(try load(nameID: 3) == nil)
        #expect(try load(nameID: .max) == nil)
        #expect(try load(parent: 3) == nil)
        #expect(try load(parent: 2) == nil)
        #expect(try load(childCount: .max) == nil)

        // Row 1 is a second root. Although it follows row 0, it cannot be its child.
        let written = LocalFileSnapshot.write(
            to: file, configFingerprint: 0, allowProtectedFolders: true, eventID: 1, builtAt: 0,
            roots: ["/a", "/b"], uniqueMasks: [0, 0], nameOffsets: [0, 1, 2], nameBytes: Array("ab".utf8),
            parentIndex: [.max, .max], nameAndFlags: [0xc0000000, 0xc0000001], mtime: [0, 0],
            childStart: [1, 0], childCount: [1, 0], tiers: [0, 0]
        )
        try #require(written)
        #expect(LocalFileSnapshot(contentsOf: file) == nil)
    }

    @Test func streamExclusionsAndLexicalFilterAgreeWithCrawlPolicy() throws {
        let home = try workspace()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = (0..<12).map { "~/private-\($0)" }
        let policy = LocalFileCrawlPolicy(scopes: [home], excluded: paths + ["node_modules", "**/[Cc]ache/**"],
                                          allowProtectedFolders: true, homeDirectory: home)
        let root = try #require(policy.roots.first)
        let exclusions = policy.watcherExclusions
        #expect(exclusions.count == 8)
        #expect(exclusions.starts(with: [root + "/Library", root + "/.Trash"]))
        #expect(exclusions.contains(root + "/private-0"))
        for path in ["Library/Caches/", ".Trash", "repo/.hidden/nested", "repo/node_modules/x",
                     "repo/Cache/x", "private-9/x", "sub/Library"] {
            #expect(policy.excludesEventPath(root + "/" + path))
        }
        for path in ["LibraryBackup", "my.private", "private-9-copy/x", "repo/sources"] {
            #expect(!policy.excludesEventPath(root + "/" + path))
        }
        let protected = LocalFileCrawlPolicy(scopes: [home], excluded: [], allowProtectedFolders: false,
                                             homeDirectory: home)
        #expect(protected.excludesEventPath(root + "/Documents/notes"))
        #expect(!policy.excludesEventPath(root + "/Documents/notes"))
    }

    @Test func ignoreCacheReusesRulesThenInvalidatesOnSizeMtimeRemovalAndEviction() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: ".gitignore")
        let other = root.appending(path: ".ignore")
        let cache = GitignoreRuleCache(capacity: 1)
        func rules(_ url: URL) throws -> GitignoreRuleSet {
            try #require(cache.rules(basePath: root.path, filePath: url.path))
        }
        func sharesStorage(_ lhs: GitignoreRuleSet, _ rhs: GitignoreRuleSet) -> Bool {
            lhs.rules.withUnsafeBufferPointer { a in rhs.rules.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } }
        }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ text: String, _ time: Date) throws {
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        }
        try write("*.txt", date)
        let original = try rules(file)
        #expect(try sharesStorage(original, rules(file)))
        try write("*.pdf", date.addingTimeInterval(1))
        #expect(try rules(file).rules.first?.singleSegmentWildcard == "*.pdf")
        try write("*.md", date.addingTimeInterval(1))
        let next = try rules(file)
        #expect(next.rules.first?.singleSegmentWildcard == "*.md")
        try Data("*.png".utf8).write(to: other)
        _ = try rules(other)
        #expect(try !sharesStorage(next, rules(file)))
        try FileManager.default.removeItem(at: file)
        #expect(cache.rules(basePath: root.path, filePath: file.path) == nil)
    }

    @Test func mainThreadRecentsWarmEachFilterIndependently() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appending(path: "recent.pdf"))
        let index = LocalFileIndex(cacheDirectory: nil)
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true)
        try await waitForIndex(index)
        await MainActor.run {
            #expect(index.cachedRecentlyModified(limit: 1, type: .file) == nil)
            #expect(index.cachedRecentlyModified(limit: 1, type: .pdf) == nil)
        }
        for _ in 0..<200 {
            if await MainActor.run(body: {
                index.cachedRecentlyModified(limit: 1, type: .file)?.first?.title == "recent.pdf" &&
                index.cachedRecentlyModified(limit: 1, type: .pdf)?.first?.title == "recent.pdf"
            }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Recent file caches did not warm")
    }

    @Test func incrementalIgnoreRulesAndStaleRecentsRefresh() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = root.appending(path: "repo/sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let ignore = root.appending(path: ".ignore")
        try Data("new.txt".utf8).write(to: ignore)
        try Data().write(to: sub.appending(path: "old.txt"))
        try Data().write(to: sub.appending(path: "new.txt"))
        let index = LocalFileIndex(cacheDirectory: nil)
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true)
        try await waitForIndex(index)
        func recent() -> String? { index.cachedRecentlyModified(limit: 1)?.first?.title }
        #expect(recent() == "old.txt")
        try Data("old.txt\n".utf8).write(to: ignore)
        index.syncDirectories([sub.path])
        #expect(index.searchCached("old.txt", limit: 1)?.isEmpty == true)
        #expect(index.searchCached("new.txt", limit: 1)?.first?.title == "new.txt")
        #expect(recent() == "old.txt")
        for _ in 0..<100 where recent() != "new.txt" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(recent() == "new.txt")
        #expect(LocalFileIndex.compactionDelay(sinceInstall: .seconds(10)) == .seconds(290))
        #expect(LocalFileIndex.compactionDelay(sinceInstall: .seconds(400)) == .seconds(2))
        let before = index.currentStatus
        index.rebuild()
        for _ in 0..<100 where before == index.currentStatus { try await Task.sleep(for: .milliseconds(20)) }
        #expect(before != index.currentStatus)
    }

    @Test func cachedScopeSwitchDoesNotBlockAutomaticCompaction() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: LocalFileSnapshot.fileName)
        let scheduled = OSAllocatedUnfairLock(initialState: 0)
        let index = LocalFileIndex(cacheDirectory: root, compactionThreshold: 1) { _ in
            scheduled.withLock { count in
                count += 1
                return count == 1 ? .seconds(300) : .milliseconds(10)
            }
        }

        // Seed both configurations through the synchronous ASCII cache path.
        // Switching scopes must retire the first sleeping compaction.
        for (offset, name) in ["First", "Second"].enumerated() {
            let scope = root.appending(path: name)
            try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
            let policy = LocalFileCrawlPolicy(scopes: [scope], excluded: [], allowProtectedFolders: true)
            try #require(LocalFileCrawler.buildSnapshotFile(policy: policy, outputURL: file))
            index.configure(scopes: [scope], excluded: [], allowProtectedFolders: true)
            try #require(index.hasReadySnapshot)
            try Data().write(to: scope.appending(path: name + ".txt"))
            index.syncDirectories([scope.path])
            try #require(scheduled.withLock { $0 } == offset + 1)
        }

        // Verify the new automatic build actually reached disk without rebuild().
        for _ in 0..<200 where LocalFileSnapshot(contentsOf: file)?.entryCount != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let compacted = try #require(LocalFileSnapshot(contentsOf: file))
        try #require(compacted.entryCount == 2)
        #expect(compacted.nameString(at: 1) == "Second.txt")
    }

    @Test func largeChineseSnapshotRejectsAndMatchesOnMainActor() async throws {
        // Write a real mmap fixture without creating 50k files or waking their watchers.
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appending(path: "Files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let policy = LocalFileCrawlPolicy(scopes: [files], excluded: [], allowProtectedFolders: true)
        var bytes = [UInt8]()
        var offsets: [UInt32] = [0]
        var masks = [UInt64]()
        func append(_ name: String) {
            bytes.append(contentsOf: name.utf8)
            offsets.append(UInt32(bytes.count))
            masks.append(LocalFileNameMask.compute(name))
        }
        append("Files")
        let labels = ["项目报告", "设计方案", "年度总结", "测试文档", "会议记录", "旅行计划", "应用程序", "文件索引"]
        for i in 0..<50_000 { append("\(labels[i % labels.count])-\(i).txt") }
        append("重庆银行音乐.md")
        let count = masks.count
        let zeros = [UInt32](repeating: 0, count: count - 1)
        let written = LocalFileSnapshot.write(
            to: root.appending(path: LocalFileSnapshot.fileName), configFingerprint: policy.configFingerprint,
            allowProtectedFolders: true, eventID: FSEventsGetCurrentEventId(), builtAt: 0, roots: policy.roots,
            uniqueMasks: masks, nameOffsets: offsets, nameBytes: bytes, parentIndex: [.max] + zeros,
            nameAndFlags: [0xc0000000] + (1..<count).map(UInt32.init), mtime: [0] + zeros,
            childStart: [1] + zeros, childCount: [UInt32(count - 1)] + zeros, tiers: Array(repeating: 1, count: count)
        )
        try #require(written)
        let index = LocalFileIndex(cacheDirectory: root)
        index.configure(scopes: [files], excluded: [], allowProtectedFolders: true)
        try await waitForIndex(index)
        try await MainActor.run {
            for query in ["zzqqvv", "cqyh", "chongqingyinhang", "zqyxyy", "xmgb", "xmbg", "txt"] {
                let start = ContinuousClock.now
                let hits = try #require(index.searchCached(query, limit: 5))
                let elapsed = start.duration(to: .now)
                print("LocalFileIndex 50k \(query) \(elapsed)")
                switch query {
                case "zzqqvv", "xmgb": #expect(hits.isEmpty)
                case "xmbg", "txt": #expect(hits.count == 5)
                default: #expect(hits.first?.title == "重庆银行音乐.md")
                }
                // Allow for debug builds and concurrent suites on busy CI hosts.
                #if DEBUG
                #expect(elapsed < .milliseconds(150))
                #else
                #expect(elapsed < .milliseconds(5))
                #endif
            }
        }
        let asyncHit = await Task.detached { index.searchCached("yinyue", limit: 1)?.first?.title }.value
        #expect(asyncHit == "重庆银行音乐.md")
        #expect(index.searchCached("xiangmubaogao42784", limit: 1)?.first?.title == "项目报告-42784.txt")
    }
}
