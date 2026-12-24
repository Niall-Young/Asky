import AppKit
import Testing
import LocalStore
import TextRecognition
@testable import ToolService

@Suite @MainActor struct ClipboardSearchTests {
    @Test func longTextSearchKeepsSuffixUnicodeAndWholeItemSemantics() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let prefix = String(repeating: "q", count: 131072)
        let values = [prefix + " LaTePrObE", "重庆银行 " + prefix + " 末尾📝",
                      "  HTTPS://example.org/" + prefix + "\n", prefix + "\nfoo@example.org",
                      " \t用户+one@域名.公司\n", "foo@example.org " + prefix]
        for (index, value) in values.enumerated() {
            try store.insert(.init(kind: .text, text: value, byteSize: value.utf8.count, contentHash: "large-\(index)"))
        }
        func matches(_ query: String, _ scope: ClipboardAccess.SearchScope = .all) -> [String] {
            ClipboardAccess.search(in: store, query: query, scope: scope).compactMap(\.text)
        }
        #expect(matches("lateprobe") == [values[0]])
        #expect(matches("cqyh 末尾") == [values[1]])
        #expect(matches("chongqing 末尾") == [values[1]])
        #expect(matches("", .link) == [values[2]])
        #expect(matches("", .email) == [values[4]])
        #expect(matches("unrelated").isEmpty)
        #expect(ClipboardAccess.searchPage(in: store, query: "", isCancelled: { true }).items.isEmpty)
    }

    @Test func previewCannotEscapeAsPayloadOrResolveAfterDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let item = ClipboardItem(kind: .text, text: "whole text", byteSize: 10, contentHash: "whole")
        try store.insert(item)
        let row = item.previewingText("whole…")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(!ClipboardAccess.copy(row, to: board))
        #expect(!ClipboardAccess.copyPlainText(row, to: board))
        #expect(ClipboardAccess.dragItem(for: row) == nil)
        let full = try #require(row.original(in: store))
        #expect(ClipboardAccess.copyPlainText(full, to: board))
        #expect(board.string(forType: .string) == item.text)
        #expect(ClipboardAccess.dragItem(for: full)?.string(forType: .string) == item.text)
        try store.delete(ids: [item.id])
        #expect(row.original(in: store) == nil)
        try store.insert(.init(id: item.id, kind: .text, text: "other", byteSize: 5, contentHash: "different"))
        #expect(row.original(in: store) == nil)
    }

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

    @Test func linkURLClassifiesSingleWebLinksOnly() {
        let cases: [(String, String?)] = [
            ("https://x.com/biggernyabela/status/1", "https://x.com/biggernyabela/status/1"),
            ("  https://www.douyin.com/?recommend=1\n", "https://www.douyin.com/?recommend=1"),
            ("www.example.org/path", "https://www.example.org/path"),
            ("http://example.org", "http://example.org"),
            ("See https://example.org", nil),
            ("https://example.org\nsecond line", nil),
            ("https://example.org/a b", nil),
            ("mailto:someone@example.org", nil),
            ("someone@example.org", nil),
            ("#FF8800", nil),
            ("", nil)
        ]
        for (input, expected) in cases {
            #expect(ClipboardAccess.linkURL(from: input)?.absoluteString == expected, "\(input)")
            let item = ClipboardItem(kind: .text, text: input, byteSize: 1, contentHash: "link-\(input)")
            #expect(ClipboardAccess.linkURL(for: item)?.absoluteString == expected, "\(input)")
        }
        let fileWithLinkText = ClipboardItem(kind: .file, text: "https://example.org", filePath: "/tmp/a",
                                             byteSize: 1, contentHash: "file-link")
        #expect(ClipboardAccess.linkURL(for: fileWithLinkText) == nil)
        let imageWithLinkText = ClipboardItem(kind: .image, text: "https://example.org", filePath: "/tmp/a.png",
                                              byteSize: 1, contentHash: "image-link")
        #expect(ClipboardAccess.linkURL(for: imageWithLinkText) == nil)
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
    @Test func defaultSearchMatchesNameContentAndOCRWhileScopesIsolateTypes() throws {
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
        #expect(ClipboardAccess.search(in: store, query: "weixin", scope: .image).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "Finder", scope: .file).isEmpty)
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
        #expect(ClipboardAccess.search(in: store, query: "recover", scope: .file, limit: 1).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "", scope: .file, limit: 1).isEmpty)
        #expect(ClipboardAccess.search(in: store, query: "", limit: 0).isEmpty)
        #expect(store.recent(limit: 300).count == 261)
        try Data("recovered".utf8).write(to: file)
        #expect(ClipboardAccess.search(in: store, query: "recover", scope: .file, limit: 1).count == 1)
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

        // Vision's accurate model can fail to initialize in a cold child under load
        // (TextRecognition E5RT code 13). Exercise the real helper with Vision's fast
        // English model here. The bilingual test above covers the default accurate model.
        let indexed = await OCRHelperClient.$fastEnglishOCR.withValue(true) {
            await ClipboardAccess.indexPendingImagesOCR(in: store, helper: helper)
        }
        #expect(indexed == 2)
        #expect(store.imagesNeedingOCR().isEmpty)
        let poster = try #require(store.recent(limit: 10).first { $0.contentHash == "helper-poster" })
        let blank = try #require(store.recent(limit: 10).first { $0.contentHash == "helper-blank" })
        #expect(blank.ocrText == "")
        #expect(poster.ocrText?.contains("Helper Poster") == true)
        #expect(poster.ocrText?.contains("4321") == true, "ocr=\(poster.ocrText ?? "nil")")
        #expect(ClipboardAccess.search(in: store, query: "4321").map(\.id) == [poster.id])
    }

    @Test func corruptImagesAndFailedHelperDoNotRepeat() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: root))
        let file = root.appending(path: "bad.png")
        try Data("not an image".utf8).write(to: file)
        try store.insert(ClipboardItem(kind: .image, filePath: file.path, byteSize: 12, contentHash: "bad"))
        for name in ["one", "two"] {
            ClipboardAccess.storeImage(try renderTextPNG(name), in: root, store: store, sourceApp: nil, sourceBundleID: nil, contentHash: name)
        }
        let log = root.appending(path: "attempts")
        let helper = root.appending(path: "failed-helper")
        try "#!/bin/sh\necho $# >> \"\(log.path)\"\nexit 1\n"
            .write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        _ = await ClipboardAccess.indexPendingImagesOCR(in: store, helper: helper)
        #expect(store.imagesNeedingOCR().isEmpty)
        #expect(store.recent(limit: 3).map(\.ocrText) == ["", "", ""])
        #expect(await ClipboardAccess.indexPendingImagesOCR(in: store, helper: helper) == 0)
        #expect(try String(contentsOf: log, encoding: .utf8) == "2\n1\n1\n")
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

    @Test func structuredOCRWireFormatAndReadingOrder() {
        let blocks: [OCRHelperProtocol.TextBlock] = [
            .init(text: "third", x: 0.1, y: 0.1, width: 0.2, height: 0.1),
            .init(text: "right", x: 0.6, y: 0.8, width: 0.2, height: 0.1),
            .init(text: "左", x: 0.1, y: 0.78, width: 0.2, height: 0.1),
            .init(text: "middle", x: 0.6, y: 0.5, width: 0.2, height: 0.1),
        ]
        let data = OCRHelperProtocol.encodeBlocksLine(blocks)
        #expect(data.last == 0x0A)
        #expect(OCRHelperProtocol.decodeBlocks(data) == blocks)
        #expect(OCRHelperProtocol.decodeBlocks(Data(data.prefix(10))) == nil)
        #expect(OCRHelperProtocol.sortBlocksReadingOrder(blocks) == [blocks[2], blocks[1], blocks[3], blocks[0]])
        let selection = ScreenshotOCRSelection(blocks)
        #expect(selection.text() == "左 right\nmiddle\nthird")
        let hits = selection.indices(intersecting: CGRect(x: 0.22, y: 0.15, width: 0.5, height: 0.3))
        #expect(hits == [2, 1, 3])
        #expect(selection.text(indices: Set(hits)) == "左 right\nmiddle")
        #expect(selection.text(indices: [2, 0]) == "左\nthird")
        #expect(selection.indices(intersecting: CGRect(x: 0, y: 0, width: 0.05, height: 1)).isEmpty)
    }

    @Test func structuredOCRHelperRecognizesTextAndDistinguishesBlankFromFailure() async throws {
        let helper = try #require(Self.builtOCRHelper())
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(OCRHelperProtocol.blocksFlag == "--blocks")
        #expect(OCRHelperProtocol.runHelper(paths: ["--blocks"]) == 64)
        #expect(await OCRHelperClient.recognizeBlocks(at: url, executable: helper) == nil)
        try renderTextPNG("").write(to: url)
        #expect(await OCRHelperClient.recognizeBlocks(at: url, executable: helper) == [])
        try renderTextPNG("Hello Poster 4321").write(to: url)
        let blocks = try #require(await OCRHelperClient.recognizeBlocks(at: url, executable: helper))
        #expect(blocks.contains { $0.text.contains("4321") })
        #expect(blocks.allSatisfy { $0.width > 0 && $0.height > 0 && !$0.text.isEmpty })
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
