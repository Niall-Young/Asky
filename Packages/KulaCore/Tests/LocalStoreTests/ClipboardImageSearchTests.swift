import Foundation
import Testing
@testable import LocalStore

@Suite struct ClipboardImageSearchTests {
    @Test func clipboardIndexMigratesAndConnectionsUseBoundedJournal() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try LocalStore(root: root).db
        try db.execute("DROP INDEX clipboard_thumb_path")
        // Migration v15 creates `clipboard_thumb_path`; rewind to v14 so re-running Schema.migrate exercises v15+.
        try db.execute("PRAGMA user_version = 14")
        try Schema.migrate(db)
        let reader = try #require(db.isolatedReader())
        for connection in [db, reader] {
            #expect(try connection.scalarInt("PRAGMA journal_size_limit") == 8_388_608)
            #expect(try connection.scalarInt("PRAGMA temp_store") == 2)
            #expect(try connection.query("PRAGMA index_info(clipboard_thumb_path)").compactMap { $0.string("name") } == ["thumb_path"])
        }
    }

    @Test func searchFiltersExpiredTextOCRAndImageTitlesBeforeCleanup() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()), retention: .eightHours)
        let expired = Date().addingTimeInterval(-9 * 3600)
        try store.insert(ClipboardItem(kind: .image, ocrText: "old", byteSize: 1, contentHash: "a", createdAt: expired))
        try store.insert(ClipboardItem(kind: .text, text: "old", byteSize: 1, contentHash: "b", createdAt: expired))
        try store.insert(ClipboardItem(kind: .text, text: "current", byteSize: 1, contentHash: "c"))
        for query in ["o", "old", "图", "image"] {
            #expect(store.search(query).isEmpty)
        }
        #expect(store.search("").map(\.contentHash) == ["c"])
        #expect(store.search("c", limit: -1).isEmpty)
        #expect(store.search("c", limit: 1).map(\.contentHash) == ["c"])
    }

    @Test func matchesVisibleImageTitleAlongsideLiteralTextBeforeLimiting() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        let now = Date()
        let image = ClipboardItem(kind: .image, filePath: "/missing/fixture.png", byteSize: 1,
                                  contentHash: "image", createdAt: now)
        try store.insert(image)
        for i in 1...105 {
            try store.insert(ClipboardItem(kind: .text, text: "unrelated \(i)", byteSize: 1,
                contentHash: "text-\(i)", createdAt: now.addingTimeInterval(Double(i))))
        }
        for query in ["图片", "图", "Image", "IMAGE", "im", " 图片 \n", image.imageTitle,
                      String(image.imageTitle.prefix(4)), String(image.imageTitle.prefix(10))] {
            #expect(store.search(query, limit: 100).map(\.id) == [image.id])
        }
        let literal = ClipboardItem(kind: .text, text: "图片 image caption", byteSize: 1,
                                    contentHash: "caption", createdAt: now.addingTimeInterval(200))
        try store.insert(literal)
        for query in ["图片", "image"] {
            #expect(store.search(query).map(\.id) == [literal.id, image.id])
            #expect(store.search(query, limit: 1).map(\.id) == [literal.id])
        }
        #expect(store.search("图片 caption").map(\.id) == [literal.id])
        #expect(store.search("image caption").map(\.id) == [literal.id])
        #expect(store.search("img").isEmpty)
        #expect(store.search("100%").isEmpty)
        #expect(store.search("_").map(\.id) == [image.id])
        #expect(store.search(image.imageTitle + "_missing").isEmpty)
    }

    @Test func indexesAndSearchesImageOCRTextAcrossFTSAndShortTokens() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        let now = Date()
        let poster = ClipboardItem(kind: .image, filePath: "/missing/poster.png", byteSize: 10,
                                   contentHash: "poster", createdAt: now)
        let photo = ClipboardItem(kind: .image, filePath: "/missing/photo.png", byteSize: 10,
                                  contentHash: "photo", createdAt: now.addingTimeInterval(1))
        try store.insert(poster)
        try store.insert(photo)
        #expect(Set(store.imagesNeedingOCR().map(\.id)) == Set([poster.id, photo.id]))

        try store.updateOCRText("春季新品发布会\nAsky Launch 2026", for: poster.id)
        try store.updateOCRText("", for: photo.id)
        #expect(store.imagesNeedingOCR().isEmpty)
        #expect(store.item(id: poster.id)?.ocrText == "春季新品发布会\nAsky Launch 2026")
        #expect(store.item(id: photo.id)?.ocrText == "")

        // Short tokens (<3 chars, LIKE path) and long tokens (>=3 chars, FTS path).
        for query in ["春季", "发布会", "Asky", "Launch", "launch 2026", "春季 Launch"] {
            #expect(store.search(query).map(\.id) == [poster.id])
        }
        #expect(store.search("不存在的文案").isEmpty)

        // Re-copying the same image bumps timestamp without erasing existing OCR text.
        try store.insert(ClipboardItem(kind: .image, filePath: "/missing/poster-dup.png", byteSize: 10,
                                       contentHash: "poster", createdAt: now.addingTimeInterval(60)))
        #expect(store.item(id: poster.id)?.ocrText == "春季新品发布会\nAsky Launch 2026")
        #expect(store.imagesNeedingOCR().isEmpty)
    }

    @Test func searchIsolatedAndPageIsolatedMatchPrimarySearchWithoutHoldingWriteLock() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try LocalStore(root: root)
        let store = ClipboardStore(local)
        let now = Date()
        let first = ClipboardItem(kind: .text, text: "会议纪要：季度复盘", byteSize: 27, contentHash: "iso-1", createdAt: now)
        let second = ClipboardItem(kind: .text, text: "Swift Concurrency Notes", byteSize: 23, contentHash: "iso-2", createdAt: now.addingTimeInterval(1))
        try store.insert(first)
        try store.insert(second)

        #expect(store.pageIsolated(limit: 10).map(\.id) == [second.id, first.id])
        // Short 2-char CJK (LIKE path) and 3+ char FTS path must match identically via isolated reader.
        #expect(store.searchIsolated("会议").map(\.id) == [first.id])
        #expect(store.searchIsolated("Concurrency").map(\.id) == [second.id])
        #expect(store.searchIsolated("").map(\.id) == [second.id, first.id])
    }
}
