import Foundation
import LocalStore
import os
import Testing
@testable import ToolService

@Suite struct FileIndexProtectionTests {
    private final class Capacity: FileIndexCapacityProvider {
        let passes = OSAllocatedUnfairLock(initialState: 100)
        func availableBytes(at directory: URL) -> Int64? {
            passes.withLock { count in
                defer { count -= 1 }
                return count > 0 ? Int64.max : 0
            }
        }
    }

    private func wait(_ index: LocalFileIndex) async throws {
        for _ in 0..<400 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!index.buildStatus.isIndexing)
    }

    @Test func volumeClassificationAndDefaults() throws {
        #expect(IndexVolumes.restricted(local: false, internalDrive: true, removable: false, ejectable: false, remount: nil, format: "SMB"))
        #expect(IndexVolumes.restricted(local: true, internalDrive: false, removable: false, ejectable: false, remount: nil, format: "APFS"))
        #expect(IndexVolumes.restricted(local: true, internalDrive: true, removable: false, ejectable: false, remount: nil, format: "macFUSE"))
        #expect(!IndexVolumes.restricted(local: true, internalDrive: true, removable: false, ejectable: false, remount: nil, format: "APFS"))
        var options = FileIndexProtection()
        options.indexNetworkAndRemovableDrives = true
        options.keepFilesFromRemovedVolumes = false
        options.enforceLowDiskSpaceBlock = true
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(FileIndexProtection.self, from: data) == options)
        options = .init()
        #expect(!options.indexNetworkAndRemovableDrives && options.keepFilesFromRemovedVolumes && !options.enforceLowDiskSpaceBlock)
    }

    @Test func nestedMountAndOfflineRetention() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appending(path: "scope/share")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "example.txt"))
        let path = try #require(LocalFileCrawlPolicy.canonicalPath(folder.path))
        let root = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent, isDirectory: true)
        let mounted = OSAllocatedUnfairLock(initialState: Set([path]))
        func makeIndex() -> LocalFileIndex {
            LocalFileIndex(cacheDirectory: base.appending(path: "cache"), compactionThreshold: 500,
                           mounts: { _ in mounted.withLock { $0 } }, delayForCompaction: { _ in .zero })
        }
        var options = FileIndexProtection()
        let index = makeIndex()
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true)
        try await wait(index)
        index.syncDirectories([path, root.path], recursive: true)
        #expect(index.statistics().total == 0)
        options.indexNetworkAndRemovableDrives = true
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true, protection: options)
        try await wait(index)
        #expect(index.statistics().files == 1)
        mounted.withLock { $0.removeAll() }
        try FileManager.default.removeItem(at: folder)
        index.syncDirectories([root.path], recursive: true)
        try await wait(index)
        index.syncDirectories([root.path], recursive: true)
        #expect(index.statistics().invalid == 2)
        let restored = makeIndex()
        restored.configure(scopes: [root], excluded: [], allowProtectedFolders: true, protection: options)
        try await wait(restored)
        #expect(restored.statistics().invalid == 2)
        restored.rebuild()
        try await wait(restored)
        #expect(restored.statistics().files == 1 && restored.statistics().invalid == 2)
        options.keepFilesFromRemovedVolumes = false
        restored.configure(scopes: [root], excluded: [], allowProtectedFolders: true, protection: options)
        try await wait(restored)
        #expect(restored.statistics().total == 0)
    }

    @Test func statisticsAndAtomicLowSpaceFailures() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "scope"), cache = base.appending(path: "cache")
        try FileManager.default.createDirectory(at: root.appending(path: "directory"), withIntermediateDirectories: true)
        try Data().write(to: root.appending(path: "entry.txt"))
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "broken").path, withDestinationPath: "missing")
        let capacity = Capacity()
        let index = LocalFileIndex(cacheDirectory: cache, capacity: capacity)
        var options = FileIndexProtection()
        options.enforceLowDiskSpaceBlock = true
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true, protection: options)
        try await wait(index)
        let stats = index.statistics()
        #expect(stats.files == 1 && stats.directories == 1 && stats.symlinks == 1)
        #expect(stats.total == 3 && stats.invalid == 1 && stats.durationMS != nil)
        let db = try Database(path: cache.appending(path: IndexManifest.filename).path)
        try db.execute("CREATE TABLE test_usage(id INTEGER)")
        let files = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        #expect(index.statistics().diskBytes == Int64(bytes) && bytes > 0)
        let snapshot = cache.appending(path: LocalFileSnapshot.fileName)
        let original = try Data(contentsOf: snapshot)
        for allowed in [0, 2, 3] {
            capacity.passes.withLock { $0 = allowed }
            index.rebuild()
            try await wait(index)
            #expect(index.buildStatus == .failed(message: "磁盘空间不足，索引已停止"))
            #expect(try Data(contentsOf: snapshot) == original)
            #expect(index.searchCached("entry", limit: 1)?.first?.title == "entry.txt")
            #expect(try db.scalarInt("SELECT COUNT(*) FROM builds") == 1)
        }
        options.enforceLowDiskSpaceBlock = false
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true, protection: options)
        try await wait(index)
        guard case .completed = index.buildStatus else { Issue.record("Disabled preflight blocked a valid build"); return }
        #expect(IndexWriteBudget.isFull(POSIXError(.ENOSPC)))
        #expect(IndexWriteBudget.isFull(CocoaError(.fileWriteOutOfSpace)))
        try db.execute("PRAGMA max_page_count = 16")
        do {
            try db.transaction { try db.execute("INSERT INTO test_usage VALUES (zeroblob(1048576))") }
            Issue.record("Expected SQLITE_FULL")
        } catch { #expect(IndexWriteBudget.isFull(error)) }
        #expect(try db.scalarInt("SELECT COUNT(*) FROM test_usage") == 0)
    }
}
