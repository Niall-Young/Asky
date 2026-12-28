import CoreServices
import Foundation
import LocalStore
import Testing
@testable import ToolService

@Suite struct LocalFileIndexStormTests {
    // Keep the large fixture opt-in. The paths intentionally omit the default
    // **/tmp/** rule because the isolated test home may itself be under /tmp.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASKY_INDEX_STORM"] == "1"))
    func developerStorm() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let tree = root.appending(path: "repo")
        let leaf = tree.appending(path: "Sources/A/B/C/D/E/F/G/H")
        try fm.createDirectory(at: leaf, withIntermediateDirectories: true)
        try fm.createDirectory(at: tree.appending(path: ".git"), withIntermediateDirectories: true)
        let rules = (0..<25).map { "generated-\($0)/**/*.swift\n*.skip\($0)\nsecret\($0)" }.joined(separator: "\n")
        try Data(rules.utf8).write(to: tree.appending(path: ".gitignore"))
        try Data("*.ignored\n!keep.ignored\n".utf8).write(to: leaf.appending(path: ".gitignore"))
        try Data().write(to: leaf.appending(path: "skip.ignored"))
        try Data().write(to: leaf.appending(path: "keep.ignored"))
        let names = (0..<3000).map { "Source-\($0).swift" }
        for name in names { try Data().write(to: leaf.appending(path: name)) }
        let patterns = ["node_modules", ".git", "build", "DerivedData", "Pods", "*.tmp", "*.temp",
                        "**/[Cc]ache/**", "**/[Cc]aches/**", "**/conductor/workspaces/**"]
        let policy = LocalFileCrawlPolicy(scopes: [tree], excluded: patterns, allowProtectedFolders: true)
        let file = root.appending(path: LocalFileSnapshot.fileName)
        try #require(LocalFileCrawler.buildSnapshotFile(policy: policy, outputURL: file))
        let index = LocalFileIndex(cacheDirectory: root)
        index.configure(scopes: [tree], excluded: patterns, allowProtectedFolders: true)
        try #require(index.hasReadySnapshot)
        let base = try #require(policy.roots.first)
        let noise = ["Library", ".Trash", ".cache", "work/.git", "work/.build", "work/build",
                     "work/DerivedData", "work/node_modules", "work/Cache", "conductor/workspaces"]
        let storm = (0..<30_000).map { base + "/" + noise[$0 % noise.count] + "/objects/\($0)" }
        var paths = [base]
        for part in "Sources/A/B/C/D/E/F/G/H".split(separator: "/") {
            paths.append(paths.last! + "/" + part)
        }
        let matcher = GitignoreRuleSet(basePath: base, content: rules)
        let inputs = names.map { (name: $0[...], path: paths.last! + "/" + $0) }
        func measure(_ label: String, _ work: () -> Void) {
            let start = ContinuousClock.now
            work()
            print("INDEX_STORM", label, start.duration(to: .now))
        }
        var hits = 0
        measure("matcher-30000") {
            for _ in 0..<10 {
                for input in inputs {
                    if matcher.decision(for: input.path, name: input.name, isDirectory: false) != nil { hits += 1 }
                }
            }
        }
        #expect(hits == 0)
        measure("excluded-30000") { index.syncDirectories(storm, recursive: true) }
        measure("overlap-10") { index.syncDirectories(paths + paths.reversed(), recursive: true) }
        measure("vanished-12") { index.syncDirectories((0..<12).map { base + "/gone-\($0)/obj" }) }
        #expect(index.searchCached("Source-", limit: 3100)?.count == names.count)
        #expect(index.searchCached("skip.ignored", limit: 1)?.isEmpty == true)
        #expect(index.searchCached("keep.ignored", limit: 1)?.first?.title == "keep.ignored")
        #if DEBUG
        #expect(Keychain.systemOperationCount == 0)
        #endif
    }

    @Test func streamAcceptsEightExclusionsAndPolicyStillFiltersNestedWriters() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let names = ["Library", ".Trash", ".cache", ".git", ".build", "build", "DerivedData", "node_modules"]
        for name in names {
            try FileManager.default.createDirectory(at: home.appending(path: name), withIntermediateDirectories: true)
        }
        let policy = LocalFileCrawlPolicy(scopes: [home], excluded: ["build", "DerivedData", "node_modules"],
                                          allowProtectedFolders: true, homeDirectory: home)
        let root = try #require(policy.roots.first)
        let expected = names.map { root + "/" + $0 }
        #expect(policy.watcherExclusions == expected)
        let stream = LocalDirectoryWatcher(
            paths: [root], since: FSEventsGetCurrentEventId(), exclusionPaths: expected + [root + "/extra"],
            queue: DispatchQueue(label: "test.index.exclusions", qos: .utility), handler: { _ in }
        )
        let watcher = try #require(stream)
        #expect(watcher.appliedExclusions == expected)
        print("FSEventStreamSetExclusionPaths applied", watcher.appliedExclusions.count)
        let batch = LocalFileEventBatch()
        batch.append(names.map { .init(path: root + "/projects/" + $0 + "/obj/", flags: 1) }, policy: policy)
        #expect(batch.isEmpty)
        #expect(!policy.excludesEventPath(root + "/projects/building/LibraryBackup"))
        let optedIn = LocalFileCrawlPolicy(scopes: [home], excluded: [], allowProtectedFolders: true)
        #expect(!optedIn.excludesEventPath(root + "/projects/build/src"))
    }

    @Test func windowsFoldRecursiveAncestorsAndBoundHistoricalWork() throws {
        let policy = LocalFileCrawlPolicy(scopes: [], excluded: [], allowProtectedFolders: true)
        func event(_ path: String, _ flag: Int = 0) -> LocalDirectoryWatcher.Event {
            .init(path: path, flags: FSEventStreamEventFlags(flag))
        }
        let batch = LocalFileEventBatch(replayingCache: true)
        let dirty = (0..<600).map { event("/r/a/child-\($0)") }
        batch.append(dirty + [event("/r/a/"), event("/r/a-backup"), event("/r/b"), event("/r/b/c")], policy: policy)
        batch.append([event("/r/a", kFSEventStreamEventFlagKernelDropped), event("/r/a/"),
                      event("/r/b/c", kFSEventStreamEventFlagUserDropped)], policy: policy)
        let plan = try #require(batch.drain(entryCount: 3000))
        #expect(plan.map(\.path) == ["/r/a-backup", "/r/a", "/r/b", "/r/b/c"])
        #expect(plan.map(\.recursive) == [false, true, false, true])
        #expect(batch.isEmpty)
        batch.append(dirty + [event("", kFSEventStreamEventFlagHistoryDone)], policy: policy)
        #expect(batch.drain(entryCount: 3000) == nil)
        batch.append(dirty, policy: policy)
        #expect(batch.drain(entryCount: 3000)?.count == 600)
        batch.append([event("/r", kFSEventStreamEventFlagRootChanged)], policy: policy)
        #expect(batch.drain(entryCount: 3000) == nil)
    }

    @Test func globBacktrackingAnchoringAndLastRuleWin() {
        let rules = GitignoreRuleSet(basePath: "/repo", content: """
        /src/**/a/**/b/*.swift
        !src/**/keep.swift
        src/a/b/keep.swift
        /private/
        *.generated.???
        """)
        func decision(_ path: String, directory: Bool = false) -> Bool? {
            rules.decision(for: "/repo/" + path, name: path.split(separator: "/").last!, isDirectory: directory)
        }
        #expect(decision("src/a/b/a/x/b/File.swift") == true)
        #expect(decision("src/a/b/keep.swift") == true)
        #expect(decision("src/a/x/b/keep.swift") == false)
        #expect(decision("src/a/b/keep.swift/sub") == nil)
        #expect(decision("other/src/a/b/File.swift") == nil)
        #expect(decision("private") == nil)
        #expect(decision("private", directory: true) == true)
        #expect(decision("例.generated.中文件") == true)
        let matcher = LauncherFileExclusions(["**/repo/**/café/**", "/repo/*/file[0-9].txt"])
        #expect(matcher.shouldExcludeChild(name: "cafe\u{301}", fullPath: "/repo/x/cafe\u{301}", isDirectory: true))
        #expect(!matcher.shouldExcludeChild(name: "café", fullPath: "/repo/x/café", isDirectory: false))
        #expect(matcher.contains("/repo/x/café/descendant", isDirectory: false))
        #expect(matcher.shouldExcludeChild(name: "file2.txt", fullPath: "/repo/x/file2.txt", isDirectory: false))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASKY_INDEX_STORM"] == "1"))
    func wideReplayCost() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let scope = root.appending(path: "projects")
        let folders = (0..<600).map { scope.appending(path: "package-\($0)") }
        for folder in folders {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in 0..<5 { try Data().write(to: folder.appending(path: "test-\(file).swift")) }
        }
        let policy = LocalFileCrawlPolicy(scopes: [scope], excluded: [], allowProtectedFolders: true)
        let file = root.appending(path: LocalFileSnapshot.fileName)
        try #require(LocalFileCrawler.buildSnapshotFile(policy: policy, outputURL: file))
        let index = LocalFileIndex(cacheDirectory: root)
        index.configure(scopes: [scope], excluded: [], allowProtectedFolders: true)
        try #require(index.hasReadySnapshot)
        let paths = folders.map(\.path)
        let delta = ContinuousClock.now
        index.syncDirectories(paths, recursive: true)
        print("INDEX_STORM wide-delta-600", delta.duration(to: .now))
        let full = ContinuousClock.now
        try #require(LocalFileCrawler.buildSnapshotFile(policy: policy, outputURL: file))
        let mapped = try #require(LocalFileSnapshot(contentsOf: file))
        _ = SnapshotPinyin(mapped)
        print("INDEX_STORM wide-snapshot-600", full.duration(to: .now))
        #expect(mapped.entryCount == 3601)
    }
}
