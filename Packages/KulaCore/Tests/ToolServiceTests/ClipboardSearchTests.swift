import AppKit
import Testing
import LocalStore
import TextRecognition
@testable import ToolService

@Suite @MainActor struct ClipboardSearchTests {
    @Test func linksAndEmailsMatchWholeItemsBeforePaging() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        for value in ["https://example.org/report", " hello+news@example.org ", "See https://example.org",
                      "email me@example.org", "@example.org", "https://user@example.org"] {
            try store.insert(ClipboardItem(kind: .text, text: value, byteSize: 1, contentHash: value))
        }
        #expect(ClipboardAccess.search(in: store, query: "report", scope: .link, limit: 1).first?.text == "https://example.org/report")
        #expect(ClipboardAccess.search(in: store, query: "", scope: .link).count == 2)
        #expect(ClipboardAccess.search(in: store, query: "", scope: .email).compactMap(\.text) == [" hello+news@example.org "])
        #expect(ClipboardAccess.search(in: store, query: "", scope: .text).count == 6)
    }

    @Test(arguments: ClipboardRetention.allCases)
    func expiredRowsAreHiddenBeforeCleanup(retention: ClipboardRetention) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root), retention: retention)
        let cutoff = Date().addingTimeInterval(-retention.interval)
        for (hash, date) in [("expired", cutoff.addingTimeInterval(-1)), ("recent", cutoff.addingTimeInterval(60))] {
            try store.insert(ClipboardItem(kind: .text, text: "retention \(hash)", byteSize: 1,
                pinned: true, contentHash: hash, createdAt: date))
        }
        #expect(store.recent(limit: 10).count == 2)
        for query in ["", "retention"] {
            #expect(ClipboardAccess.search(in: store, query: query).map(\.contentHash) == ["recent"])
        }
    }
    @Test func defaultSearchMatchesNameContentAndOCRWhileScopesIsolateTypesAndSource() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))

        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let imagePath = root.appending(path: "fixture.tiff")
        try #require(bitmap.tiffRepresentation).write(to: imagePath)
        let image = ClipboardItem(kind: .image, filePath: imagePath.path, byteSize: 1,
            sourceApp: "微信", contentHash: "picture", createdAt: Date().addingTimeInterval(-300))
        try store.insert(image)

        let docPath = root.appending(path: "quarterly-report.pdf")
        try Data("pdf".utf8).write(to: docPath)
        let doc = ClipboardItem(kind: .file, filePaths: [docPath.path], byteSize: 3,
            sourceApp: "Finder", contentHash: "doc", createdAt: Date().addingTimeInterval(-250))
        try store.insert(doc)

        let videoPath = root.appending(path: "launch-demo.mp4")
        try Data("mp4".utf8).write(to: videoPath)
        let video = ClipboardItem(kind: .file, filePaths: [videoPath.path], byteSize: 3,
            sourceApp: "QuickTime", contentHash: "video", createdAt: Date().addingTimeInterval(-200))
        try store.insert(video)

        let note = ClipboardItem(kind: .text, text: "会议纪要 quarterly notes", byteSize: 1,
            sourceApp: "Notes", contentHash: "note", createdAt: Date().addingTimeInterval(-100))
        try store.insert(note)

        // Default search only matches names, text content, and OCR — not sourceApp or generic type labels.
        #expect(ClipboardAccess.search(in: store, query: image.imageTitle).map(\.id) == [image.id])
        #expect(ClipboardAccess.search(in: store, query: "quarterly").map(\.id) == [note.id, doc.id])
        #expect(ClipboardAccess.search(in: store, query: "launch-demo").map(\.id) == [video.id])
        #expect(ClipboardAccess.search(in: store, query: "微信").isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "图片").isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "TIFF").isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "64 × 36").isEmpty)

        // Scoped searches isolate each category; file excludes video.
        #expect(ClipboardAccess.search(in: store, query: "", scope: .text).map(\.id) == [note.id])
        #expect(ClipboardAccess.search(in: store, query: "会议", scope: .text).map(\.id) == [note.id])
        #expect(ClipboardAccess.search(in: store, query: "", scope: .image).map(\.id) == [image.id])
        #expect(ClipboardAccess.search(in: store, query: "", scope: .file).map(\.id) == [doc.id])
        #expect(ClipboardAccess.search(in: store, query: "launch", scope: .file).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "", scope: .video).map(\.id) == [video.id])
        #expect(ClipboardAccess.search(in: store, query: "demo", scope: .video).map(\.id) == [video.id])

        // Source scope only matches sourceApp (with pinyin support).
        #expect(ClipboardAccess.search(in: store, query: "微信", scope: .source).map(\.id) == [image.id])
        #expect(ClipboardAccess.search(in: store, query: "weixin", scope: .source).map(\.id) == [image.id])
        #expect(ClipboardAccess.search(in: store, query: "QuickTime", scope: .source).map(\.id) == [video.id])
        #expect(ClipboardAccess.search(in: store, query: "quarterly", scope: .source).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "微信", scope: .source, limit: 0).isEmpty)
    }

    @Test func searchSourcesAndSearchWithinSelectedSource() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))

        let now = Date()
        let missingFile = root.appending(path: "missing.pdf")
        let wxText1 = ClipboardItem(kind: .text, text: "项目排期讨论", byteSize: 18,
            sourceApp: "微信", sourceBundleID: "com.tencent.xinWeChat", contentHash: "wx1",
            createdAt: now.addingTimeInterval(-10))
        let wxText2 = ClipboardItem(kind: .text, text: "周末聚餐地址", byteSize: 18,
            sourceApp: "微信", sourceBundleID: nil, contentHash: "wx2",
            createdAt: now.addingTimeInterval(-40))
        let safariText = ClipboardItem(kind: .text, text: "SwiftUI 文档排期", byteSize: 20,
            sourceApp: "Safari", sourceBundleID: "com.apple.Safari", contentHash: "sf1",
            createdAt: now.addingTimeInterval(-20))
        let unavailableFinder = ClipboardItem(kind: .file, filePaths: [missingFile.path], byteSize: 10,
            sourceApp: "Finder", sourceBundleID: "com.apple.finder", contentHash: "fd1",
            createdAt: now.addingTimeInterval(-5))
        let noSource = ClipboardItem(kind: .text, text: "无来源记录", byteSize: 15,
            sourceApp: nil, contentHash: "ns1", createdAt: now.addingTimeInterval(-1))

        for item in [wxText1, wxText2, safariText, unavailableFinder, noSource] {
            try store.insert(item)
        }

        // Only sources with available items appear, ordered by recency, deduplicated across nil/non-nil bundleID.
        let sources = ClipboardAccess.searchSources(in: store)
        #expect(sources.map(\.name) == ["微信", "Safari"])
        #expect(sources.map(\.bundleID) == ["com.tencent.xinWeChat", "com.apple.Safari"])
        #expect(sources.map(\.count) == [2, 1])

        // Filtering sources supports substring and pinyin.
        #expect(ClipboardAccess.searchSources(in: store, query: "weixin").map(\.name) == ["微信"])
        #expect(ClipboardAccess.searchSources(in: store, query: "saf").map(\.name) == ["Safari"])
        #expect(ClipboardAccess.searchSources(in: store, query: "Finder").isEmpty)

        // Searching within a selected source returns all items from that source and filters by content (including pinyin).
        let wechat = try #require(sources.first)
        #expect(ClipboardAccess.search(in: store, query: "", scope: .source, source: wechat).map(\.id) == [wxText1.id, wxText2.id])
        #expect(ClipboardAccess.search(in: store, query: "排期", scope: .source, source: wechat).map(\.id) == [wxText1.id])
        #expect(ClipboardAccess.search(in: store, query: "jucan", scope: .source, source: wechat).map(\.id) == [wxText2.id])
        #expect(ClipboardAccess.search(in: store, query: "SwiftUI", scope: .source, source: wechat).isEmpty)
    }
    @Test func unavailableOriginalsAreHiddenBeforeLimitingAndRecoverWithoutDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let file = root.appending(path: "recover.txt")
        let valid = ClipboardItem(kind: .text, text: "fixture valid", byteSize: 1,
                                  contentHash: "valid", createdAt: Date().addingTimeInterval(-200))
        try store.insert(valid)
        for i in 0..<260 {
            try store.insert(ClipboardItem(kind: .file, text: "fixture missing", filePaths: [file.path],
                byteSize: 1, sourceApp: "Finder", contentHash: "missing-\(i)"))
        }
        #expect(ClipboardAccess.search(in: store, query: "", limit: 1).map(\.id) == [valid.id])
        #expect(ClipboardAccess.search(in: store, query: "fixture", limit: 1).map(\.id) == [valid.id])
        #expect(ClipboardAccess.search(in: store, query: "Finder", scope: .source, limit: 1).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "", scope: .file, limit: 1).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "", limit: 0).isEmpty)
        #expect(store.recent(limit: 300).count == 261)
        try Data("recovered".utf8).write(to: file)
        #expect(ClipboardAccess.search(in: store, query: "Finder", scope: .source, limit: 1).count == 1)
        let group = ClipboardItem(kind: .file, filePaths: [file.path, root.appending(path: "missing").path],
                                  byteSize: 1, contentHash: "group")
        #expect(!ClipboardAccess.isAvailable(group))
        #expect(!ClipboardAccess.isAvailable(ClipboardItem(kind: .text, text: "  ", byteSize: 1, contentHash: "empty")))
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let original = root.appending(path: "original.img")
        let thumb = root.appending(path: "thumb.png")
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: original)
        try png.write(to: thumb)
        let image = ClipboardItem(kind: .image, filePath: original.path, thumbPath: thumb.path,
                                  byteSize: png.count, contentHash: "image")
        try store.insert(image)
        #expect(ClipboardAccess.isAvailable(image))
        try Data("corrupt".utf8).write(to: original)
        #expect(!ClipboardAccess.isAvailable(image))
        #expect(ClipboardAccess.search(in: store, query: "", scope: .image).isEmpty)
        try FileManager.default.removeItem(at: original)
        #expect(!ClipboardAccess.isAvailable(image))
        #expect(FileManager.default.fileExists(atPath: thumb.path))
    }

    @Test func pagesPassOneHundredWithoutDuplicatesOrInsertionDrift() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let time = Date()
        for index in 0..<165 {
            try store.insert(ClipboardItem(id: String(format: "%04d", index), kind: .text,
                text: "page fixture \(index)", byteSize: 1, contentHash: "page-\(index)", createdAt: time))
        }
        var page = ClipboardAccess.searchPage(in: store, query: "fixture", limit: 40)
        #expect(page.items.count == 40)
        var ids = page.items.map(\.id)
        try store.insert(ClipboardItem(kind: .text, text: "fixture newly captured", byteSize: 1,
            contentHash: "new", createdAt: time.addingTimeInterval(1)))
        while page.hasMore {
            page = ClipboardAccess.searchPage(in: store, query: "fixture", limit: 40, before: page.cursor)
            ids += page.items.map(\.id)
        }
        #expect(ids.count == 165)
        #expect(Set(ids).count == 165)
        #expect(ids == (0..<165).reversed().map { String(format: "%04d", $0) })
    }

    @Test func cancelledSearchReturnsNoStalePage() async throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory))
        try store.insert(ClipboardItem(kind: .text, text: "cancel fixture", byteSize: 1, contentHash: "cancel"))
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ClipboardAccess.searchPage(in: store, query: "fixture")
        }
        let page = await worker.value
        #expect(page.items.isEmpty)
        #expect(!page.hasMore)
    }

    @Test func indexesCopiedImageTextWithVisionOCRForSearch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let imgDir = root.appending(path: "images")

        let posterPNG = try renderTextPNG("春季新品发布会\nHello Poster 9527")
        let blankPNG = try renderTextPNG("")

        ClipboardAccess.storeImage(posterPNG, in: imgDir, store: store,
                                   sourceApp: "Preview", sourceBundleID: "com.apple.Preview",
                                   contentHash: "poster-ocr")
        ClipboardAccess.storeImage(blankPNG, in: imgDir, store: store,
                                   sourceApp: "Preview", sourceBundleID: "com.apple.Preview",
                                   contentHash: "blank-ocr")

        #expect(store.imagesNeedingOCR().count == 2)
        let indexed = await ClipboardAccess.indexPendingImagesOCR(in: store)
        #expect(indexed == 2)
        #expect(store.imagesNeedingOCR().isEmpty)

        let poster = try #require(store.recent(limit: 10).first { $0.contentHash == "poster-ocr" })
        let blank = try #require(store.recent(limit: 10).first { $0.contentHash == "blank-ocr" })
        #expect(blank.ocrText == "")
        let recognized = try #require(poster.ocrText)
        #expect(!recognized.isEmpty)

        for query in ["春季", "发布会", "Hello", "poster", "9527", "春季 Poster", "chunji", "fabuhui"] {
            #expect(ClipboardAccess.search(in: store, query: query).map(\.id) == [poster.id],
                    "query=\(query) ocr=\(recognized)")
            #expect(ClipboardAccess.search(in: store, query: query, scope: .image).map(\.id) == [poster.id],
                    "image scope query=\(query) ocr=\(recognized)")
        }
        #expect(ClipboardAccess.search(in: store, query: "发布会", scope: .text).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "完全无关的关键词").isEmpty)
    }

    @Test func indexesImageTextThroughShortLivedOCRHelperProcess() async throws {
        let helper = try #require(Self.builtOCRHelper(), "asky-ocr must be built next to the test bundle")
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let imgDir = root.appending(path: "images")

        ClipboardAccess.storeImage(try renderTextPNG("Helper Poster 4321"), in: imgDir, store: store,
                                   sourceApp: "Preview", sourceBundleID: "com.apple.Preview",
                                   contentHash: "helper-poster")
        ClipboardAccess.storeImage(try renderTextPNG(""), in: imgDir, store: store,
                                   sourceApp: "Preview", sourceBundleID: "com.apple.Preview",
                                   contentHash: "helper-blank")

        let indexed = await ClipboardAccess.indexPendingImagesOCR(in: store, helper: helper)
        #expect(indexed == 2)
        #expect(store.imagesNeedingOCR().isEmpty)
        let poster = try #require(store.recent(limit: 10).first { $0.contentHash == "helper-poster" })
        let blank = try #require(store.recent(limit: 10).first { $0.contentHash == "helper-blank" })
        #expect(blank.ocrText == "")
        #expect(poster.ocrText?.contains("4321") == true, "ocr=\(poster.ocrText ?? "nil")")
        #expect(ClipboardAccess.search(in: store, query: "4321").map(\.id) == [poster.id])
    }

    @Test func ocrHelperOmitsUnreadableImagesAndReportsLaunchFailure() async throws {
        let helper = try #require(Self.builtOCRHelper())
        let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png").path
        let texts = try #require(await OCRHelperClient.recognize(paths: [missing], executable: helper))
        #expect(texts.isEmpty)

        let notExecutable = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(await OCRHelperClient.recognize(paths: [missing], executable: notExecutable) == nil)
    }

    @Test func ocrHelperWritesBoundedThumbnailInChildProcess() throws {
        let helper = try #require(Self.builtOCRHelper(), "asky-ocr must be built next to the test bundle")
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source.png")
        let dest = root.appending(path: "thumb.png")
        try renderTextPNG("Thumbnail Helper").write(to: source)

        #expect(OCRHelperClient.writeThumbnail(from: source, to: dest, maxPixelSize: 160, executable: helper))
        let image = try #require(NSImage(contentsOf: dest))
        let rep = try #require(image.representations.first)
        #expect(max(rep.pixelsWide, rep.pixelsHigh) <= 160)
        #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
    }

    @Test func ocrHelperTimeoutLeavesRoomForColdNeuralEngineCompile() {
        // A cold compile took up to ~30 s standalone; killing the helper mid-compile discards it.
        #expect(OCRHelperClient.timeoutSeconds(for: 1) >= 120)
        #expect(OCRHelperClient.timeoutSeconds(for: 50) > OCRHelperClient.timeoutSeconds(for: 1))
    }

    @Test func ocrHelperProtocolSkipsTruncatedLines() {
        var output = OCRHelperProtocol.encodeLine(.init(path: "/a.png", text: "hello"))
        output.append(OCRHelperProtocol.encodeLine(.init(path: "/b.png", text: nil)))
        output.append(Data("{\"path\":\"/c.png\",\"te".utf8))
        #expect(OCRHelperProtocol.decode(output) == [.init(path: "/a.png", text: "hello"), .init(path: "/b.png", text: nil)])
    }

    /// SwiftPM places executable products next to the `.xctest` bundle.
    private static func builtOCRHelper() -> URL? {
        let url = Bundle(for: TestBundleMarker.self).bundleURL.deletingLastPathComponent()
            .appending(path: OCRHelperProtocol.executableName)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private func renderTextPNG(_ text: String) throws -> Data {
        let width = 800
        let height = 320
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: width, height: height))
        if !text.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 14
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 48, weight: .semibold),
                .foregroundColor: NSColor.black,
                .paragraphStyle: paragraph,
            ]
            NSAttributedString(string: text, attributes: attributes)
                .draw(in: NSRect(x: 40, y: 40, width: width - 80, height: height - 80))
        }
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

}

private final class TestBundleMarker {}
