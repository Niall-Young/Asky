import Foundation
import Testing
@testable import LocalStore

/// The insert/dedupe protocol must tell callers whether the database adopted the item's owned files,
/// and repointing an image row must never hand back an asset another row still references.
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

    @Test func replaceImageAssetsRepointsOwnedPathsAndReturnsSupersededOnes() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: "/owned/old.img",
                                       thumbPath: "/owned/old-thumb.png", byteSize: 1, contentHash: "same"))
        let superseded = try store.replaceImageAssets(id: "img", filePath: "/owned/new.img",
                                                     thumbPath: "/owned/new-thumb.png", byteSize: 42)
        #expect(superseded == ["/owned/old.img", "/owned/old-thumb.png"])
        let row = try #require(store.item(id: "img"))
        #expect(row.filePath == "/owned/new.img")
        #expect(row.thumbPath == "/owned/new-thumb.png")
        #expect(row.byteSize == 42)
    }

    @Test func replaceImageAssetsNeverReturnsAPathAnotherRowStillReferences() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        try store.insert(ClipboardItem(id: "img", kind: .image, filePath: "/owned/shared.img",
                                       thumbPath: "/owned/only.img", byteSize: 1, contentHash: "same"))
        try store.insert(ClipboardItem(id: "other", kind: .image, filePath: "/owned/shared.img",
                                       byteSize: 1, contentHash: "other"))
        let superseded = try store.replaceImageAssets(id: "img", filePath: "/owned/new.img", thumbPath: nil, byteSize: 1)
        #expect(superseded == ["/owned/only.img"])
    }

    @Test func replaceImageAssetsLeavesNonImageAndMissingRowsAlone() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        try store.insert(ClipboardItem(id: "t", kind: .text, text: "hi", byteSize: 2, contentHash: "text"))
        #expect(try store.replaceImageAssets(id: "t", filePath: "/owned/x.img", thumbPath: nil, byteSize: 1).isEmpty)
        #expect(try store.replaceImageAssets(id: "missing", filePath: "/owned/y.img", thumbPath: nil, byteSize: 1).isEmpty)
        #expect(store.item(id: "t")?.filePath == nil)
    }
}
