import Foundation
import Testing
@testable import LocalStore

@Suite struct ClipboardImageSearchTests {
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
}
