import AppKit
import Foundation
import Testing
import LocalStore
@testable import ToolService

/// Deduplicated, concurrent and failed clipboard image writes must leave the database pointing at a
/// real asset and must never keep the surplus files that call wrote.
@Suite struct ClipboardImageDedupeTests {
    private struct Fixture {
        let root: URL
        let dir: URL
        let local: LocalStore
        let store: ClipboardStore
        let png: Data
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-clipboard-dedupe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let local = try LocalStore(inMemoryWithRoot: root)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 54,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        return Fixture(root: root, dir: root.appending(path: "clipboard-images"),
                       local: local, store: ClipboardStore(local), png: png)
    }

    private func files(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    /// Owned paths the stored row references, as file names inside the clipboard image directory.
    private func referencedFileNames(_ item: ClipboardItem) -> [String] {
        [item.filePath, item.thumbPath].compactMap { $0 }.map { URL(filePath: $0).lastPathComponent }.sorted()
    }

    private func store(_ png: Data, in dir: URL, store: ClipboardStore, hash: String = "same-image") {
        ClipboardAccess.storeImage(png, in: dir, store: store, sourceApp: "截屏",
                                   sourceBundleID: "com.apple.screencapture", contentHash: hash)
    }

    @Test func copyingTheSameImageTwiceKeepsOneRowAndNoSurplusFiles() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        store(fixture.png, in: fixture.dir, store: fixture.store)
        store(fixture.png, in: fixture.dir, store: fixture.store)

        #expect(fixture.store.recent(limit: 10).count == 1)
        let row = try #require(fixture.store.recent(limit: 1).first)
        #expect(row.thumbPath != nil)
        #expect(ClipboardAccess.isAvailable(row))
        // Exactly the assets the single row references: one original plus one thumbnail, no orphans.
        #expect(files(in: fixture.dir) == referencedFileNames(row))
        #expect(files(in: fixture.dir).count == 2)
    }

    @Test func duplicateSkipsStagingDirectoryAndThumbnailWork() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        store(fixture.png, in: fixture.dir, store: fixture.store)
        let first = try #require(fixture.store.recent(limit: 1).first)
        try fixture.store.updateOCRText("indexed", for: first.id)
        // Even a write immediately followed by unlink would leave this directory behind.
        let unused = fixture.root.appending(path: "must-not-stage")
        let candidate = ClipboardItem(kind: .image, filePaths: ["/copy.png"], byteSize: fixture.png.count,
                                      sourceApp: "Files", contentHash: first.contentHash,
                                      createdAt: first.createdAt.addingTimeInterval(1))
        let staged = await ClipboardAccess.stageImage(fixture.png, candidate: candidate, in: unused, store: fixture.store)
        #expect(staged == nil)
        #expect(!FileManager.default.fileExists(atPath: unused.path))
        let bumped = try #require(fixture.store.item(id: first.id))
        #expect(bumped.createdAt > first.createdAt)
        #expect(bumped.sourceApp == "Files")
        #expect(bumped.filePaths == candidate.filePaths)
        #expect(bumped.ocrText == "indexed")
        #expect(bumped.filePath == first.filePath && bumped.thumbPath == first.thumbPath)
        store(fixture.png, in: unused, store: fixture.store)
        #expect(!FileManager.default.fileExists(atPath: unused.path))
    }

    @Test func clearingHistoryAfterDuplicateCopiesLeavesNoRowsAndNoFiles() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        store(fixture.png, in: fixture.dir, store: fixture.store)
        store(fixture.png, in: fixture.dir, store: fixture.store)
        #expect(files(in: fixture.dir).count == 2)

        let owned = try fixture.store.clearAll()
        #expect(owned.count == 2)
        ClipboardAccess.removeFiles(owned)
        #expect(fixture.store.recent(limit: 10).isEmpty)
        #expect(files(in: fixture.dir).isEmpty)
    }

    @Test func concurrentCopiesOfOneImageKeepOneRowAndNoSurplusFiles() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let png = fixture.png, dir = fixture.dir, store = fixture.store
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    ClipboardAccess.storeImage(png, in: dir, store: store, sourceApp: "截屏",
                                               sourceBundleID: nil, contentHash: "same-image")
                }
            }
        }

        #expect(store.recent(limit: 10).count == 1)
        let row = try #require(store.recent(limit: 1).first)
        #expect(ClipboardAccess.isAvailable(row))
        #expect(files(in: dir) == referencedFileNames(row))
        #expect(files(in: dir).count == 2)
    }

    @Test func failedInsertReleasesTheFilesThisCallWrote() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // Force every clipboard statement to fail so the insert transaction rolls back.
        try fixture.local.db.execute("DROP TABLE clipboard")
        store(fixture.png, in: fixture.dir, store: fixture.store)

        #expect(fixture.store.recent(limit: 10).isEmpty)
        #expect(files(in: fixture.dir).isEmpty)
    }

    @Test func duplicateCopyRepointsTheRowWhenTheStoredOriginalIsGone() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        store(fixture.png, in: fixture.dir, store: fixture.store)
        let first = try #require(fixture.store.recent(limit: 1).first)
        try FileManager.default.removeItem(atPath: try #require(first.filePath))
        #expect(!ClipboardAccess.isAvailable(first))

        store(fixture.png, in: fixture.dir, store: fixture.store)
        let row = try #require(fixture.store.recent(limit: 1).first)
        #expect(row.id == first.id)
        #expect(row.filePath != first.filePath)
        #expect(ClipboardAccess.isAvailable(row))
        #expect(files(in: fixture.dir) == referencedFileNames(row))
        #expect(files(in: fixture.dir).count == 2)
    }

    @Test func duplicateCopyRestoresAMissingThumbnailWithoutReplacingTheOriginal() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        store(fixture.png, in: fixture.dir, store: fixture.store)
        let first = try #require(fixture.store.recent(limit: 1).first)
        try FileManager.default.removeItem(atPath: try #require(first.thumbPath))

        store(fixture.png, in: fixture.dir, store: fixture.store)
        let row = try #require(fixture.store.recent(limit: 1).first)
        #expect(row.id == first.id)
        #expect(row.filePath == first.filePath)
        #expect(row.thumbPath != first.thumbPath)
        #expect(FileManager.default.fileExists(atPath: try #require(row.thumbPath)))
        #expect(files(in: fixture.dir) == referencedFileNames(row))
        #expect(files(in: fixture.dir).count == 2)
    }

    @Test func distinctImagesKeepTheirOwnRowsAndAssets() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        store(fixture.png, in: fixture.dir, store: fixture.store, hash: "first-image")
        store(fixture.png, in: fixture.dir, store: fixture.store, hash: "second-image")

        #expect(fixture.store.recent(limit: 10).count == 2)
        #expect(files(in: fixture.dir).count == 4)
        for row in fixture.store.recent(limit: 10) {
            #expect(ClipboardAccess.isAvailable(row))
        }
    }

    /// 复制与清空交错：去重命中的行若在改指向之前被清空或过期删除，本次写入必须整体释放，
    /// 数据库也不得停在已被删除的资源上。
    @Test func duplicateCopiesRacingWithClearLeaveNoOrphanFilesAndNoDanglingRows() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let png = fixture.png, dir = fixture.dir, store = fixture.store
        // Seed one row so later copies deduplicate onto it while the clear removes it.
        ClipboardAccess.storeImage(png, in: dir, store: store, sourceApp: "截屏",
                                   sourceBundleID: nil, contentHash: "same-image")
        for round in 0..<25 {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<2 {
                    group.addTask {
                        ClipboardAccess.storeImage(png, in: dir, store: store, sourceApp: "截屏",
                                                   sourceBundleID: nil, contentHash: "same-image")
                    }
                }
                group.addTask {
                    let owned = (try? store.clearAll()) ?? []
                    ClipboardAccess.removeFiles(owned)
                }
            }
            let rows = store.recent(limit: 50)
            let referenced = Set(rows.flatMap { [$0.filePath, $0.thumbPath].compactMap { $0 } }
                .map { URL(filePath: $0).lastPathComponent })
            #expect(Set(files(in: dir)) == referenced, "round \(round)")
            for row in rows { #expect(ClipboardAccess.isAvailable(row), "round \(round)") }
        }
    }
}
