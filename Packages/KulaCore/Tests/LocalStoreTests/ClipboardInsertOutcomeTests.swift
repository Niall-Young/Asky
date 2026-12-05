import Foundation
import Testing
@testable import LocalStore

/// The insert/dedupe protocol must tell callers whether the database adopted the item's owned files,
/// and adopting assets for a deduplicated image row must decide and repoint in one transaction.
@Suite struct ClipboardInsertOutcomeTests {
    @Test func insertReportsWhetherTheRowWasCreatedOrDeduplicated() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        let first = ClipboardItem(kind: .image, filePath: "/owned/a.img", thumbPath: "/owned/a-thumb.png",
                                  byteSize: 10, contentHash: "same")
        #expect(try store.insert(first) == .inserted)
        let second = ClipboardItem(kind: .image, filePath: "/owned/b.img", thumbPath: "/owned/b-thumb.png",
                                   byteSize: 10, contentHash: "same", createdAt: Date().addingTimeInterval(60))
        #expect(try store.insert(second) == .deduplicated(existingID: first.id))
        #expect(store.recent(limit: 10).count == 1)
        // The surviving row keeps its own assets; the deduplicated item's paths were never adopted.
        let row = try #require(store.item(id: first.id))
        #expect(row.filePath == "/owned/a.img")
        #expect(row.thumbPath == "/owned/a-thumb.png")
    }

    @Test func deduplicationBumpsTheNewestRowWhenDuplicatesAlreadyExist() throws {
        let local = try LocalStore(inMemoryWithRoot: tempRoot())
        let store = ClipboardStore(local)
        let now = Date()
        try store.insert(ClipboardItem(id: "stale", kind: .image, filePath: "/owned/stale.img", byteSize: 1,
                                      contentHash: "same", createdAt: now.addingTimeInterval(-600)))
        // `insert` never creates a second row for one hash, so a duplicate can only come from
        // legacy data or another process writing the same database.
        try local.db.run("INSERT INTO clipboard(id, kind, byte_size, content_hash, created_at) VALUES(?,?,?,?,?)",
                         ["newest", "image", 1, "same", now.addingTimeInterval(-60)])
        #expect(store.recent(limit: 10).count == 2)
        let again = ClipboardItem(id: "again", kind: .image, filePath: "/owned/again.img", byteSize: 1,
                                  contentHash: "same", createdAt: now)
        #expect(try store.insert(again) == .deduplicated(existingID: "newest"))
        #expect(store.recent(limit: 10).count == 2)
    }
}

/// Adoption reads the row and repoints it in one transaction, so a row that a concurrent clear,
/// expiry or re-copy removed or repointed can never orphan the caller's freshly written files.
@Suite struct ClipboardAssetAdoptionTests {
    private func makeDirectory() throws -> URL {
        let root = tempRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ name: String, in root: URL) throws -> String {
        let url = root.appending(path: name)
        try Data([1]).write(to: url)
        return url.path
    }

    @Test func adoptsFreshAssetsWhenTheStoredOnesAreUnreadable() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let goneOriginal = root.appending(path: "gone.img").path
        let goneThumb = root.appending(path: "gone-thumb.png").path
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: goneOriginal, thumbPath: goneThumb,
                                       byteSize: 1, contentHash: "same"))
        let original = try write("new.img", in: root)
        let thumb = try write("new-thumb.png", in: root)

        let adoption = try store.adoptImageAssets(id: "img", original: original, thumb: thumb, byteSize: 42)
        #expect(adoption == .adopted(filePath: original, thumbPath: thumb, superseded: [goneOriginal, goneThumb]))
        let row = try #require(store.item(id: "img"))
        #expect(row.filePath == original)
        #expect(row.thumbPath == thumb)
        #expect(row.byteSize == 42)
    }

    @Test func keepsUsableStoredAssetsAndAdoptsNothing() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let storedOriginal = try write("old.img", in: root)
        let storedThumb = try write("old-thumb.png", in: root)
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: storedOriginal, thumbPath: storedThumb,
                                       byteSize: 1, contentHash: "same"))
        let original = try write("new.img", in: root)
        let thumb = try write("new-thumb.png", in: root)

        #expect(try store.adoptImageAssets(id: "img", original: original, thumb: thumb, byteSize: 42) == .none)
        let row = try #require(store.item(id: "img"))
        #expect(row.filePath == storedOriginal)
        #expect(row.thumbPath == storedThumb)
        #expect(row.byteSize == 1)
    }

    @Test func adoptsOnlyTheMissingThumbnailAndKeepsTheStoredOriginal() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let storedOriginal = try write("old.img", in: root)
        let goneThumb = root.appending(path: "gone-thumb.png").path
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: storedOriginal, thumbPath: goneThumb,
                                       byteSize: 1, contentHash: "same"))
        let original = try write("new.img", in: root)
        let thumb = try write("new-thumb.png", in: root)

        let adoption = try store.adoptImageAssets(id: "img", original: original, thumb: thumb, byteSize: 42)
        #expect(adoption == .adopted(filePath: storedOriginal, thumbPath: thumb, superseded: [goneThumb]))
        #expect(store.item(id: "img")?.filePath == storedOriginal)
    }

    @Test func neverReportsASupersededPathAnotherRowStillReferences() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let shared = root.appending(path: "shared.img").path
        let goneThumb = root.appending(path: "gone-thumb.png").path
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: shared, thumbPath: goneThumb,
                                       byteSize: 1, contentHash: "same"))
        try store.insert(ClipboardItem(id: "other", kind: .image, filePath: shared, byteSize: 1, contentHash: "other"))
        let original = try write("new.img", in: root)
        let thumb = try write("new-thumb.png", in: root)

        let adoption = try store.adoptImageAssets(id: "img", original: original, thumb: thumb, byteSize: 42)
        #expect(adoption == .adopted(filePath: original, thumbPath: thumb, superseded: [goneThumb]))
    }

    @Test func adoptsNothingWhenTheRowDisappearedOrIsNotAnImage() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        try store.insert(ClipboardItem(id: "t", kind: .text, text: "hi", byteSize: 2, contentHash: "text"))
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: root.appending(path: "gone.img").path,
                                       byteSize: 1, contentHash: "same"))
        let original = try write("new.img", in: root)
        let thumb = try write("new-thumb.png", in: root)

        #expect(try store.adoptImageAssets(id: "t", original: original, thumb: thumb, byteSize: 1) == .none)
        #expect(try store.adoptImageAssets(id: "missing", original: original, thumb: thumb, byteSize: 1) == .none)
        // A row deleted between the deduplicating insert and this call must report `.none`,
        // never an adoption that would leave the caller's files orphaned.
        try store.delete(ids: ["img"])
        #expect(try store.adoptImageAssets(id: "img", original: original, thumb: thumb, byteSize: 1) == .none)
        #expect(store.item(id: "t")?.filePath == nil)
        #expect(store.item(id: "img") == nil)
    }
}
