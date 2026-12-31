import AppKit
import Testing
import LocalStore
@testable import ToolService

@Suite @MainActor
struct ClipboardAccessTests {
    @Test func concealedConfigurationIsPasteableAndSkippedByHistory() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(ClipboardAccess.copyConcealed("fixture", to: pasteboard))
        let snapshot = ClipboardAccess.snapshot(from: pasteboard)
        #expect(pasteboard.string(forType: .string) == "fixture")
        #expect(snapshot.concealed && snapshot.text == nil)
    }

    @Test func filenameCopyPreservesUnicodeAndExtension() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let url = URL(fileURLWithPath: "/tmp/资料/设计 \"终稿\".tar.gz")
        #expect(ClipboardAccess.copyFileName(at: url, to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "设计 \"终稿\".tar.gz")
        #expect(pasteboard.string(forType: .fileURL) == nil)
        #expect(!ClipboardAccess.copyFileName(at: URL(string: "https://example.com/file")!, to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "设计 \"终稿\".tar.gz")
    }

    @Test func informationUsesOriginalPixelsAndFileBytes() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = NSSize(width: 32, height: 18)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: url)
        let image = ClipboardItem(kind: .image, filePath: url.path, byteSize: data.count, contentHash: "image")
        #expect(ClipboardAccess.information(for: image).pixelDimensions == "64 × 36 px")
        let file = ClipboardItem(kind: .file, filePaths: [url.path], byteSize: 1, contentHash: "file")
        #expect(ClipboardAccess.information(for: file).byteSize == data.count)
        try FileManager.default.removeItem(at: url)
        #expect(ClipboardAccess.information(for: file).byteSize == nil)
        #expect(ClipboardAccess.information(for: image).pixelDimensions == nil)
        #expect(ClipboardAccess.information(for: image).byteSize == data.count)
    }

    @Test func fileIconsAndMovieThumbnailsDoNotReplaceFileSelections() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        for name in ["说明.md", "文档.pdf", "视频.mp4", "视频.mov", "文件夹", "已删除.mp4"] {
            let file = root.appending(path: name)
            if name == "文件夹" {
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            } else if name != "已删除.mp4" {
                try Data("contents".utf8).write(to: file)
            }
            for (type, data) in [(NSPasteboard.PasteboardType.png, try #require(bitmap.representation(using: .png, properties: [:]))),
                                 (.tiff, try #require(bitmap.tiffRepresentation))] {
                pb.clearContents()
                #expect(pb.writeObjects([file as NSURL]))
                #expect(pb.setData(data, forType: type))
                let snapshot = ClipboardAccess.snapshot(from: pb)
                #expect(snapshot.fileURLs == [file])
                #expect(snapshot.image == nil)
            }
        }
    }

    @Test func chatImageFlavorsSurviveFilenameTextAndTemporaryFileRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        for (type, data) in [(NSPasteboard.PasteboardType.png, png), (.tiff, try #require(bitmap.tiffRepresentation)),
                             (NSPasteboard.PasteboardType("public.jpeg"), jpeg)] {
            pb.clearContents()
            pb.setString("img_v3_02167_827d327e.jpg", forType: .string)
            pb.setData(data, forType: type)
            let snapshot = ClipboardAccess.snapshot(from: pb)
            let image = try #require(snapshot.image)
            #expect(NSBitmapImageRep(data: image)?.pixelsWide == 64)
            #expect(snapshot.fileURLs.isEmpty)
        }
        let file = root.appending(path: "img_v3_02167.jpg")
        try jpeg.write(to: file)
        pb.clearContents()
        pb.writeObjects([file as NSURL])
        pb.setString(file.lastPathComponent, forType: .string)
        let snapshot = ClipboardAccess.snapshot(from: pb)
        #expect(snapshot.fileURLs.isEmpty)
        try FileManager.default.removeItem(at: file)
        let captured = try #require(snapshot.image)
        #expect(NSBitmapImageRep(data: captured)?.pixelsHigh == 36)
        // Multiple files must remain a file selection, even when a preview image is advertised.
        pb.clearContents()
        pb.writeObjects([file as NSURL, root.appending(path: "second.jpg") as NSURL])
        pb.setData(png, forType: .png)
        #expect(ClipboardAccess.snapshot(from: pb).fileURLs.count == 2)
        #expect(ClipboardAccess.snapshot(from: pb).image == nil)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        #expect(ClipboardAccess.snapshot(from: pb).image == nil)
        #expect(ClipboardAccess.snapshot(from: pb).text == nil)
    }

    @Test func moviePreviewRejectsMissingFilesFoldersAndMultipleSelections() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appending(path: "视频.mp4")
        try Data([0]).write(to: movie)
        func item(_ paths: [String], kind: ClipboardKind = .file) -> ClipboardItem {
            ClipboardItem(kind: kind, filePath: paths.first, filePaths: paths, byteSize: 1, contentHash: UUID().uuidString)
        }
        #expect(ClipboardAccess.videoPreviewURL(for: item([movie.path])) == movie)
        #expect(ClipboardAccess.videoPreviewURL(for: item([movie.path, movie.path])) == nil)
        #expect(ClipboardAccess.videoPreviewURL(for: item([movie.path], kind: .text)) == nil)
        let folder = root.appending(path: "folder.mov")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(ClipboardAccess.videoPreviewURL(for: item([folder.path])) == nil)
        let text = root.appending(path: "file.txt")
        try Data("text".utf8).write(to: text)
        #expect(ClipboardAccess.videoPreviewURL(for: item([text.path])) == nil)
        try FileManager.default.removeItem(at: movie)
        #expect(ClipboardAccess.videoPreviewURL(for: item([movie.path])) == nil)
    }

    @Test func fileSelectionRoundTripsWithoutDeletingOriginals() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = [root.appending(path: "中文 file.txt"), root.appending(path: "Folder")]
        try Data("actual contents".utf8).write(to: urls[0])
        try FileManager.default.createDirectory(at: urls[1], withIntermediateDirectories: true)
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.writeObjects(urls.map { $0 as NSURL })
        pb.setString("中文 file.txt\nFolder", forType: .string)
        let snapshot = ClipboardAccess.snapshot(from: pb)
        #expect(snapshot.fileURLs == urls)
        let store = ClipboardStore(try LocalStore(root: root.appending(path: "history")))
        let item = ClipboardItem(kind: .file, text: snapshot.text, filePath: urls[0].path,
            filePaths: snapshot.fileURLs.map(\.path), byteSize: 100, contentHash: "files")
        try store.insert(item)
        let restored = try #require(store.recent(limit: 1).first)
        #expect(ClipboardAccess.copy(restored, to: pb))
        #expect(ClipboardAccess.snapshot(from: pb).fileURLs == urls)
        #expect(pb.string(forType: .string) == nil)
        let writers = try #require(ClipboardAccess.dragItems(for: restored))
        #expect(writers.allSatisfy { $0 is NSURL })
        let dragPB = NSPasteboard.withUniqueName()
        defer { dragPB.releaseGlobally() }
        #expect(dragPB.writeObjects(writers))
        #expect(ClipboardAccess.snapshot(from: dragPB).fileURLs == urls)
        #expect(ClipboardAccess.snapshot(from: pb).restoredFromHistory)
        #expect(try store.delete(ids: [restored.id]).isEmpty)
        #expect(FileManager.default.fileExists(atPath: urls[0].path))
        #expect(FileManager.default.fileExists(atPath: urls[1].path))
        try FileManager.default.removeItem(at: urls[0])
        pb.clearContents()
        pb.setString("keep", forType: .string)
        #expect(!ClipboardAccess.copy(restored, to: pb))
        #expect(ClipboardAccess.dragItems(for: restored) == nil)
        #expect(pb.string(forType: .string) == "keep")
    }

    @Test func legacyAndConcealedFilePasteboards() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setPropertyList(["/tmp/a", "/tmp/b"], forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        #expect(ClipboardAccess.snapshot(from: pb).fileURLs.map(\.path) == ["/tmp/a", "/tmp/b"])
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        #expect(ClipboardAccess.snapshot(from: pb).fileURLs.isEmpty)
    }

    @Test func textCopyAndDragPreserveFullContents() {
        let text = "完整文字\nsecond line 🐈"
        let item = ClipboardItem(kind: .text, text: text, byteSize: text.utf8.count, contentHash: "text")
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        #expect(ClipboardAccess.copy(item, to: pb))
        #expect(pb.string(forType: .string) == text)
        #expect(ClipboardAccess.snapshot(from: pb).restoredFromHistory)
        pb.clearContents()
        pb.setString("file:///tmp/example.txt", forType: .string)
        #expect(!ClipboardAccess.snapshot(from: pb).restoredFromHistory)
        #expect(ClipboardAccess.snapshot(from: pb).fileURLs.isEmpty)
        #expect(ClipboardAccess.dragItem(for: item)?.string(forType: .string) == text)
    }

    @Test func missingImageDoesNotClearExistingClipboard() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("keep", forType: .string)
        let item = ClipboardItem(kind: .image, filePath: "/missing/clipboard-image", byteSize: 12, contentHash: "missing")
        #expect(!ClipboardAccess.copy(item, to: pb))
        #expect(pb.string(forType: .string) == "keep")
        #expect(ClipboardAccess.dragItem(for: item) == nil)
    }

    @Test func imageCopyAndDragRetainOriginalDimensions() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 360,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let path = root.appending(path: "original.png")
        try data.write(to: path)
        let item = ClipboardItem(kind: .image, filePath: path.path, byteSize: data.count, contentHash: "image")
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        #expect(ClipboardAccess.copy(item, to: pb))
        let restored = try #require(pb.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0) })
        #expect(restored.pixelsWide == 640)
        #expect(restored.pixelsHigh == 360)
        // Stored originals have no extension; the drag exports a real .png file URL plus PNG data.
        let typeless = root.appending(path: "original.img")
        try FileManager.default.moveItem(at: path, to: typeless)
        let stored = ClipboardItem(kind: .image, filePath: typeless.path, byteSize: data.count, contentHash: "image")
        let dragged = try #require(ClipboardAccess.dragItem(for: stored, exportDirectory: root.appending(path: "drag")))
        let url = try #require(dragged.string(forType: .fileURL).flatMap(URL.init(string:)))
        #expect(url.pathExtension == "png")
        #expect(NSBitmapImageRep(data: try Data(contentsOf: url))?.pixelsWide == 640)
        #expect(dragged.data(forType: .png) != nil)
        let native = try #require(ClipboardAccess.dragItems(for: stored))
        let nativeURL = try #require(native.first as? NSURL) as URL
        defer { try? FileManager.default.removeItem(at: nativeURL) }
        #expect(nativeURL.pathExtension == "png")
        #expect(NSBitmapImageRep(data: try Data(contentsOf: nativeURL))?.pixelsWide == 640)
    }

    @Test func copyAsImageFormatsWriteOnlyTheRequestedEncoding() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        for (name, data) in [("original.png", png), ("original.jpeg", jpeg)] {
            let file = root.appending(path: name)
            try data.write(to: file)
            let item = ClipboardItem(kind: .image, filePath: file.path, byteSize: data.count,
                                     contentHash: "image-\(name)")
            for format in ClipboardImageFormat.allCases {
                #expect(ClipboardAccess.copy(item, as: format, to: pb))
                let type: NSPasteboard.PasteboardType = format == .png ? .png : .tiff
                let restoreType = NSPasteboard.PasteboardType("app.asky.clipboard-history-restore")
                #expect(Set(pb.pasteboardItems?.first?.types ?? []) == [type, restoreType])
                let copied = try #require(pb.data(forType: type))
                #expect(NSBitmapImageRep(data: copied)?.pixelsWide == 64)
                #expect(NSBitmapImageRep(data: copied)?.pixelsHigh == 36)
                #expect(ClipboardAccess.snapshot(from: pb).restoredFromHistory)
                let before = pb.changeCount
                let prepared = try #require(await ClipboardAccess.prepareImage(item, as: format))
                #expect(pb.changeCount == before)
                #expect(prepared.write(to: pb))
                let asyncCopy = try #require(pb.data(forType: type))
                #expect(NSBitmapImageRep(data: asyncCopy)?.pixelsWide == 64)
                #expect(ClipboardAccess.snapshot(from: pb).restoredFromHistory)
            }
            let original = try #require(await ClipboardAccess.prepareImage(item))
            #expect(original.write(to: pb))
            #expect(pb.data(forType: name.hasSuffix(".png") ? .png : .tiff) != nil)
            try Data([0x89, 0x50, 0x4e, 0x47]).write(to: file)
            #expect(await ClipboardAccess.prepareImage(item) == nil)
        }
        let missing = ClipboardItem(kind: .image, filePath: root.appending(path: "missing.img").path,
                                    byteSize: 12, contentHash: "missing")
        pb.clearContents()
        pb.setString("keep", forType: .string)
        #expect(await ClipboardAccess.prepareImage(missing) == nil)
        #expect(!ClipboardAccess.copy(missing, as: .png, to: pb))
        #expect(pb.string(forType: .string) == "keep")
        let text = ClipboardItem(kind: .text, text: "plain", byteSize: 5, contentHash: "text")
        #expect(!ClipboardAccess.copy(text, as: .png, to: pb))
        #expect(pb.string(forType: .string) == "keep")
    }

    @Test func copyAsTextWritesPlainStringAndRestoreMarker() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let item = ClipboardItem(kind: .text, text: "#8257F3", byteSize: 7, contentHash: "color")
        #expect(ClipboardAccess.copyText("#8257F3", from: item, to: pb))
        #expect(pb.string(forType: .string) == "#8257F3")
        let types = Set(pb.pasteboardItems?.first?.types ?? [])
        #expect(types == [.string, NSPasteboard.PasteboardType("app.asky.clipboard-history-restore")])
        #expect(ClipboardAccess.snapshot(from: pb).restoredFromHistory)
        #expect(!ClipboardAccess.copyText("", from: item, to: pb))
        #expect(pb.string(forType: .string) == "#8257F3")
        #expect(ClipboardAccess.copyPlainText(item, to: pb))
        #expect(pb.string(forType: .string) == "#8257F3")
        let image = ClipboardItem(kind: .image, filePath: "/missing/image.img", byteSize: 12, contentHash: "image")
        #expect(!ClipboardAccess.copyPlainText(image, to: pb))
        #expect(!ClipboardAccess.copyText("#000000", from: image, to: pb))
        #expect(pb.string(forType: .string) == "#8257F3")
    }

    @Test func revealableFilesRequiresExistingOriginalFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let doc = root.appending(path: "notes.md")
        let folder = root.appending(path: "Folder")
        try Data("hello".utf8).write(to: doc)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let fileItem = ClipboardItem(kind: .file, text: "notes.md\nFolder", filePath: doc.path,
                                     filePaths: [doc.path, folder.path], byteSize: 5, contentHash: "files")
        #expect(ClipboardAccess.revealableFiles(for: fileItem) == [doc, folder])

        try FileManager.default.removeItem(at: doc)
        #expect(ClipboardAccess.revealableFiles(for: fileItem) == [folder])

        try FileManager.default.removeItem(at: folder)
        #expect(ClipboardAccess.revealableFiles(for: fileItem) == nil)

        let textItem = ClipboardItem(kind: .text, text: root.path, filePaths: [root.path], byteSize: 10, contentHash: "text")
        #expect(ClipboardAccess.revealableFiles(for: textItem) == nil)

        // Single local image file copied from disk retains sourceFileURLs on snapshot and filePaths in storage.
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let localImage = root.appending(path: "photo.png")
        try png.write(to: localImage)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.writeObjects([localImage as NSURL])
        let snapshot = ClipboardAccess.snapshot(from: pb)
        #expect(snapshot.image != nil)
        #expect(snapshot.fileURLs.isEmpty)
        #expect(snapshot.sourceFileURLs == [localImage])

        let store = ClipboardStore(try LocalStore(root: root.appending(path: "history")))
        let imgDir = root.appending(path: "clipboard-images")
        ClipboardAccess.storeImage(try #require(snapshot.image), in: imgDir, store: store,
                                   sourceApp: "Finder", sourceBundleID: "com.apple.finder",
                                   contentHash: "local-image", sourceFilePaths: snapshot.sourceFileURLs.map(\.path))
        let storedLocalImage = try #require(store.recent(limit: 1).first)
        #expect(ClipboardAccess.revealableFiles(for: storedLocalImage) == [localImage])

        // Once original local image is deleted, revealableFiles must return nil and never reveal owned .img storage.
        try FileManager.default.removeItem(at: localImage)
        #expect(ClipboardAccess.revealableFiles(for: storedLocalImage) == nil)

        // Pure bitmap/screenshot image without sourceFilePaths is never revealable.
        ClipboardAccess.storeImage(png, in: imgDir, store: store,
                                   sourceApp: "Screenshot", sourceBundleID: nil,
                                   contentHash: "screenshot-image")
        let storedScreenshot = try #require(store.recent(limit: 5).first { $0.contentHash == "screenshot-image" })
        #expect(ClipboardAccess.revealableFiles(for: storedScreenshot) == nil)
    }

    @Test func gateReadsMetadataWithoutMaterialisingContent() throws {
        let png = try fixturePNG()
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let probe = LazyPasteboardProbe(image: png)
        let item = NSPasteboardItem()
        item.setDataProvider(probe, forTypes: [.png, .string])
        pb.clearContents()
        #expect(pb.writeObjects([item]))

        let gate = try #require(ClipboardAccess.gate(from: pb))
        #expect(gate.changeCount == pb.changeCount)
        #expect(!gate.concealed && !gate.restoredFromHistory)
        #expect(probe.requestedTypes.isEmpty, "the gate must never read image data, text or file URLs")

        // A snapshot bound to the gate still reads exactly the content the recorder needs.
        let snapshot = try #require(ClipboardAccess.snapshot(from: pb, matching: gate))
        #expect(snapshot.changeCount == gate.changeCount)
        #expect(NSBitmapImageRep(data: try #require(snapshot.image))?.pixelsWide == 64)
        #expect(snapshot.sourceBundleID == gate.sourceBundleID)
        #expect(probe.requestedTypes.contains(NSPasteboard.PasteboardType.png.rawValue))
    }

    @Test func gateSkipsConcealedAndHistoryRestoreWithoutReadingContent() throws {
        let png = try fixturePNG()
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let restoreType = NSPasteboard.PasteboardType("app.asky.clipboard-history-restore")

        let concealedBoard = NSPasteboard.withUniqueName()
        defer { concealedBoard.releaseGlobally() }
        let concealedProbe = LazyPasteboardProbe(image: png)
        let concealedItem = NSPasteboardItem()
        concealedItem.setDataProvider(concealedProbe, forTypes: [.png, .string, concealedType])
        concealedBoard.clearContents()
        #expect(concealedBoard.writeObjects([concealedItem]))
        let concealedGate = try #require(ClipboardAccess.gate(from: concealedBoard))
        #expect(concealedGate.concealed && !concealedGate.restoredFromHistory)
        #expect(concealedProbe.requestedTypes.isEmpty, "concealed content must stay unread")
        let concealedSnapshot = try #require(ClipboardAccess.snapshot(from: concealedBoard, matching: concealedGate))
        #expect(concealedSnapshot.image == nil && concealedSnapshot.text == nil)
        #expect(concealedProbe.requestedTypes.isEmpty, "a concealed snapshot must read no content either")

        let restoredBoard = NSPasteboard.withUniqueName()
        defer { restoredBoard.releaseGlobally() }
        let restoredProbe = LazyPasteboardProbe(image: png)
        let restoredItem = NSPasteboardItem()
        restoredItem.setDataProvider(restoredProbe, forTypes: [.png, .string, restoreType])
        restoredBoard.clearContents()
        #expect(restoredBoard.writeObjects([restoredItem]))
        let restoredGate = try #require(ClipboardAccess.gate(from: restoredBoard))
        #expect(restoredGate.restoredFromHistory && !restoredGate.concealed)
        #expect(!restoredProbe.requestedTypes.contains(NSPasteboard.PasteboardType.png.rawValue),
                "a history restore must be detected before any image data is read")
    }

    @Test func snapshotBoundToGateNeverReadsANewerPasteboardVersion() throws {
        let png = try fixturePNG()
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let screened = LazyPasteboardProbe(image: png, text: "screened change")
        let item = NSPasteboardItem()
        item.setDataProvider(screened, forTypes: [.png, .string])
        pb.clearContents()
        #expect(pb.writeObjects([item]))
        let gate = try #require(ClipboardAccess.gate(from: pb))

        // Another app publishes a newer, unscreened change between screening and reading.
        let newer = LazyPasteboardProbe(image: png, text: "unscreened change")
        let next = NSPasteboardItem()
        next.setDataProvider(newer, forTypes: [.png, .string])
        pb.clearContents()
        #expect(pb.writeObjects([next]))

        #expect(ClipboardAccess.snapshot(from: pb, matching: gate) == nil,
                "a stale gate must never read or return a newer pasteboard version")
        #expect(newer.requestedTypes.isEmpty, "the newer version must stay unread")
        #expect(screened.requestedTypes.isEmpty, "the superseded version must not be read either")
        // The unbound read does see the newer version, which is why the recorder must never use it.
        #expect(ClipboardAccess.snapshot(from: pb).text == "unscreened change")
    }

    @Test func gateAndSnapshotDiscardAPasteboardThatChangesMidRead() throws {
        let png = try fixturePNG()
        let restoreType = NSPasteboard.PasteboardType("app.asky.clipboard-history-restore")

        // The pasteboard moves on while the gate probes the history marker.
        let probingBoard = NSPasteboard.withUniqueName()
        defer { probingBoard.releaseGlobally() }
        let probingFollowUp = LazyPasteboardProbe(image: png, text: "unscreened change")
        let probingRace = LazyPasteboardRaceProbe(board: probingBoard, text: "screened change",
                                                  followUp: probingFollowUp, followUpTypes: [.png, .string])
        let probingItem = NSPasteboardItem()
        probingItem.setDataProvider(probingRace, forTypes: [.string, restoreType])
        probingBoard.clearContents()
        #expect(probingBoard.writeObjects([probingItem]))
        #expect(ClipboardAccess.gate(from: probingBoard) == nil,
                "a gate must not describe a change the pasteboard already left behind")
        #expect(probingFollowUp.requestedTypes.isEmpty, "the newer version must stay unread")

        // The pasteboard moves on while the screened content is being read.
        let readingBoard = NSPasteboard.withUniqueName()
        defer { readingBoard.releaseGlobally() }
        let readingFollowUp = LazyPasteboardProbe(image: png, text: "unscreened change")
        let readingRace = LazyPasteboardRaceProbe(board: readingBoard, text: "screened change",
                                                  followUp: readingFollowUp, followUpTypes: [.png, .string])
        let readingItem = NSPasteboardItem()
        readingItem.setDataProvider(readingRace, forTypes: [.png, .string])
        readingBoard.clearContents()
        #expect(readingBoard.writeObjects([readingItem]))
        let gate = try #require(ClipboardAccess.gate(from: readingBoard))
        #expect(ClipboardAccess.snapshot(from: readingBoard, matching: gate) == nil,
                "content read across a pasteboard change must be discarded instead of recorded")
        #expect(readingFollowUp.requestedTypes.isEmpty, "the newer version must stay unread")
    }

    @Test func pinReadsBitmapsAndLocalImageFilesWithoutReplacingClipboardContents() async throws {
        let board = NSPasteboard.withUniqueName()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        let png = try fixturePNG()
        let bitmap = try #require(NSBitmapImageRep(data: png))
        let jpg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let tiff = try #require(bitmap.tiffRepresentation)
        for (type, data) in [(NSPasteboard.PasteboardType.png, png), (.tiff, tiff), (.init("public.jpeg"), jpg)] {
            board.clearContents()
            #expect(board.setData(data, forType: type))
            let revision = board.changeCount
            // AppKit also supplies a synthesized TIFF for JPEG. Verify the decoded image and original flavor.
            let pinned = try #require(await ClipboardAccess.pinImageData(from: board))
            let decoded = try #require(NSBitmapImageRep(data: pinned))
            #expect(decoded.pixelsWide == bitmap.pixelsWide && decoded.pixelsHigh == bitmap.pixelsHigh)
            #expect(board.data(forType: type) == data)
            #expect(board.changeCount == revision)
        }
        board.clearContents()
        #expect(board.writeObjects([try #require(NSImage(data: png))]))
        #expect(await ClipboardAccess.pinImageData(from: board) != nil)
        for (name, data) in [("photo.PNG", png), ("photo.jpg", jpg), ("photo.tif", tiff)] {
            let file = folder.appending(path: name)
            try data.write(to: file)
            board.clearContents()
            #expect(board.writeObjects([file as NSURL]))
            #expect(await ClipboardAccess.pinImageData(from: board) == data)
            try Data("invalid".utf8).write(to: file, options: .atomic)
            #expect(await ClipboardAccess.pinImageData(from: board) == nil)
            try FileManager.default.removeItem(at: file)
            #expect(await ClipboardAccess.pinImageData(from: board) == nil)
        }
        board.clearContents()
        #expect(board.setString("https://example.com/image.png", forType: .string))
        #expect(await ClipboardAccess.pinImageData(from: board) == nil)
    }

    private func fixturePNG() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}

/// Publishes pasteboard data lazily and records every type a reader materialises.
final class LazyPasteboardProbe: NSObject, NSPasteboardItemDataProvider {
    private(set) var requestedTypes: [String] = []
    private let image: Data
    private let text: String

    init(image: Data, text: String = "provider text") {
        self.image = image
        self.text = text
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        requestedTypes.append(type.rawValue)
        if type == .png || type == .tiff {
            item.setData(image, forType: type)
        } else {
            item.setString(text, forType: type)
        }
    }
}

/// Publishes a newer pasteboard change while one of its own reads is still in flight,
/// simulating another app writing between screening, reading and recording.
final class LazyPasteboardRaceProbe: NSObject, NSPasteboardItemDataProvider {
    private(set) var requestedTypes: [String] = []
    private let board: NSPasteboard
    private let text: String
    private let followUp: LazyPasteboardProbe
    private let followUpTypes: [NSPasteboard.PasteboardType]

    init(board: NSPasteboard, text: String, followUp: LazyPasteboardProbe,
         followUpTypes: [NSPasteboard.PasteboardType]) {
        self.board = board
        self.text = text
        self.followUp = followUp
        self.followUpTypes = followUpTypes
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        requestedTypes.append(type.rawValue)
        let next = NSPasteboardItem()
        next.setDataProvider(followUp, forTypes: followUpTypes)
        board.clearContents()
        _ = board.writeObjects([next])
        item.setString(text, forType: type)
    }
}
