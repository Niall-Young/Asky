import AppKit
import ImageIO
import LocalStore
import Testing
@testable import ToolService

@Suite @MainActor
struct ClipboardPinImageTests {
    private let board = NSPasteboard.withUniqueName()
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func cleanUp() {
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    private func bitmap(width: Int = 64, height: Int = 36) throws -> NSBitmapImageRep {
        try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    }

    private func png() throws -> Data {
        try #require(try bitmap().representation(using: .png, properties: [:]))
    }

    @Test func pinsFirstDecodableFlavorAcrossItemsAndDoesNotDiscardMixedFiles() async throws {
        defer { cleanUp() }
        let invalid = NSPasteboardItem()
        invalid.setData(Data("invalid".utf8), forType: .png)
        let valid = NSPasteboardItem()
        valid.setData(try png(), forType: .png)
        valid.setString("file:///missing/file.jpg", forType: .fileURL)
        #expect(board.writeObjects([invalid, valid]))
        let snapshot = ClipboardPinImage(from: board)
        board.clearContents()
        board.setString("newer copy", forType: .string)
        #expect(await snapshot.resolve()?.width == 64)
        #expect(board.string(forType: .string) == "newer copy")
        let textOnly = ClipboardPinImage(from: board)
        board.clearContents()
        board.setData(try png(), forType: .png)
        #expect(await textOnly.resolve() == nil)
    }

    @Test func fileReferenceLegacyPathsMultipleURLsAndExtensionlessFiles() async throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "无扩展名")
        try png().write(to: file)
        let link = folder.appending(path: "symlink")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let reference = try #require(CFURLCreateFileReferenceURL(nil, file as CFURL, nil)?.takeRetainedValue())
        let raw = CFURLGetString(reference)! as String
        #expect(board.setString(raw, forType: .fileURL))
        #expect(await ClipboardPinImage(from: board).resolve()?.width == 64)
        board.clearContents()
        let missing = folder.appending(path: "missing.jpg")
        #expect(board.setPropertyList([missing.path, link.path], forType: .init("NSFilenamesPboardType")))
        #expect(await ClipboardPinImage(from: board).resolve()?.height == 36)
        board.clearContents()
        #expect(board.writeObjects([missing as NSURL, file as NSURL]))
        #expect(await ClipboardPinImage(from: board).resolve()?.width == 64)
    }

    @Test func pinsWebPAndOtherRasterTypes() async throws {
        defer { cleanUp() }
        // A 16 x 16 solid red WebP and ICO.
        let webp = try #require(Data(base64Encoded: "UklGRjwAAABXRUJQVlA4IDAAAADQAQCdASoQABAAAUAmJaACdLoB+AADsAD+8ut//NgVzXPv9//S4P0uD9Lg/9KQAAA="))
        let ico = try #require(Data(base64Encoded: "AAABAAEAEBAAAAAAIABZAAAAFgAAAIlQTkcNChoKAAAADUlIRFIAAAAQAAAAEAgCAAAAkJFoNgAAACBJREFUeJxj/M9AGmAiUT3DqAZiABNRqpDAqAZiAMkaAEAuAR9Zta6gAAAAAElFTkSuQmCC"))
        let gif = try #require(try bitmap().representation(using: .gif, properties: [:]))
        let bmp = try #require(try bitmap().representation(using: .bmp, properties: [:]))
        for (type, data, width) in [("org.webmproject.webp", webp, 16), ("com.microsoft.ico", ico, 16),
                                    ("com.compuserve.gif", gif, 64), ("com.microsoft.bmp", bmp, 64)] {
            board.clearContents()
            #expect(board.setData(data, forType: .init(type)))
            #expect(await ClipboardPinImage(from: board).resolve()?.width == width, "Failed to pin \(type)")
        }
    }

    @Test func heicHEIFAndAVIFAsBytesAndFiles() async throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = try #require(try bitmap().cgImage)
        let encoders = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        for ext in ["heic", "heif", "avif"] {
            let type = "public." + ext
            let encoder = ext == "heif" ? "public.heic" : type
            guard encoders.contains(encoder) else { continue }
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, encoder as CFString, 1, nil))
            CGImageDestinationAddImage(destination, input, nil)
            try #require(CGImageDestinationFinalize(destination))
            board.clearContents()
            #expect(board.setData(data as Data, forType: .init(type)))
            #expect(await ClipboardPinImage(from: board).resolve()?.width == 64, "Failed to pin \(type)")
            let file = folder.appending(path: "example." + ext)
            try (data as Data).write(to: file)
            board.clearContents()
            #expect(board.writeObjects([file as NSURL]))
            #expect(await ClipboardPinImage(from: board).resolve()?.height == 36, "Failed to pin \(file.lastPathComponent)")
        }
    }

    @Test func pinsFirstPDFPage() async throws {
        defer { cleanUp() }
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 123, height: 75)
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.fill(box)
        pdf.endPDFPage()
        pdf.closePDF()
        #expect(board.setData(data as Data, forType: .pdf))
        let image = try #require(await ClipboardPinImage(from: board).resolve())
        #expect(image.width == 123 && image.height == 75)
    }

    @Test func htmlDataFileAndRTFDAttachments() async throws {
        defer { cleanUp() }
        let data = try png()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "图 1.png")
        try data.write(to: file)
        for source in ["data:image/png;base64," + data.base64EncodedString(), file.absoluteString] {
            let html = "<img src='https://example.invalid/image.png'><IMG alt='example' SRC=\"\(source)\">"
            board.clearContents()
            #expect(board.setString(html, forType: .html))
            #expect(await ClipboardPinImage(from: board).resolve()?.width == 64)
        }
        board.clearContents()
        board.setString("<img src='https://example.invalid/image.png'><img src='file://example.invalid/img.png'>", forType: .html)
        #expect(await ClipboardPinImage(from: board).resolve() == nil)
        let rich = NSAttributedString(attachment: NSTextAttachment(data: data, ofType: "public.png"))
        let rtfd = try rich.data(from: NSRange(location: 0, length: rich.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        for type in [NSPasteboard.PasteboardType.rtfd, .init("NSRTFDPboardType")] {
            board.clearContents()
            #expect(board.setData(rtfd, forType: type))
            #expect(await ClipboardPinImage(from: board).resolve()?.height == 36)
        }
    }

    @Test func pinsHistoryRestoresAndLargeTIFFWithoutRecordingTransientImages() async throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "original.img")
        let data = try png()
        try data.write(to: file)
        let item = ClipboardItem(kind: .image, filePath: file.path, byteSize: data.count, contentHash: "fixture")
        for format in ClipboardImageFormat.allCases {
            let prepared = try #require(await ClipboardAccess.prepareImage(item, as: format))
            #expect(prepared.write(to: board))
            #expect(ClipboardAccess.gate(from: board)?.restoredFromHistory == true)
            #expect(await ClipboardPinImage(from: board).resolve()?.width == 64)
        }
        let large = try bitmap(width: 3000, height: 1800)
        let tiff = try #require(large.representation(using: .tiff, properties: [.compressionMethod: NSNumber(value: 1)]))
        #expect(tiff.count > 20 * 1024 * 1024)
        board.clearContents()
        board.setData(tiff, forType: .tiff)
        board.setString("", forType: .init("org.nspasteboard.TransientType"))
        #expect(ClipboardAccess.gate(from: board)?.concealed == true)
        #expect(await ClipboardPinImage(from: board).resolve()?.width == 3000)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        #expect(await ClipboardPinImage(from: board).resolve() == nil)
    }
}
