import AppKit
import Foundation
import ImageIO
import Testing
@testable import ToolService
import UniformTypeIdentifiers

struct ComposerAttachmentTests {
    @Test func rejectsDatalessOrOversizedFilesBeforeCopy() throws {
        try ComposerAttachmentService.validateImport(size: 50 * 1024 * 1024, status: .current)
        #expect(throws: CocoaError(.fileReadNoSuchFile)) {
            try ComposerAttachmentService.validateImport(size: nil, status: .notDownloaded)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "large.txt"), destination = root.appending(path: "attachments")
        #expect(throws: CocoaError(.fileReadUnsupportedScheme)) {
            try ComposerAttachmentService.importFile(root, into: destination)
        }
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 50 * 1024 * 1024 + 1)
        try handle.close()
        #expect(throws: CocoaError(.fileReadTooLarge)) { try ComposerAttachmentService.importFile(file, into: destination) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func importPreservesNameAndRemovalKeepsOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("任务.txt")
        try Data("附件正文".utf8).write(to: original)
        let directory = root.appendingPathComponent("attachments")
        let preview = try ComposerAttachmentService.importFile(original, into: directory)
        #expect(URL(filePath: preview.reference.path).lastPathComponent == "任务.txt")
        #expect(preview.reference.kind == .text)
        #expect(preview.reference.byteSize == Data("附件正文".utf8).count)
        #expect(try Data(contentsOf: URL(filePath: preview.reference.path)) == Data("附件正文".utf8))
        ComposerAttachmentService.removeDraft(preview.reference, from: directory)
        #expect(!FileManager.default.fileExists(atPath: preview.reference.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
        var outside = preview.reference
        outside.path = original.path
        ComposerAttachmentService.removeDraft(outside, from: directory)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func imageImportNormalizesTIFFAndProducesBoundedPreview() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 900,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let tiff = try #require(bitmap.representation(using: .tiff, properties: [:]))
        let preview = try ComposerAttachmentService.importImage(tiff, into: directory)
        #expect(preview.reference.mimeType == "image/png")
        #expect(preview.reference.kind == .image)
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: URL(filePath: preview.reference.path))))
        #expect(image.pixelsWide == 1200)
        #expect(image.pixelsHigh == 900)
        let thumbnailData = try #require(preview.thumbnail)
        let thumbnail = try #require(NSBitmapImageRep(data: thumbnailData))
        let target = ComposerAttachmentService.defaultThumbnailTargetPixelSize
        #expect(thumbnail.pixelsWide >= Int(target.width))
        #expect(thumbnail.pixelsHigh >= Int(target.height))
        #expect(thumbnail.pixelsWide < 1200)
        #expect(thumbnail.pixelsHigh < 900)
    }

    @Test func aspectFillThumbnailPreservesShortAxisForHighAspectRatioImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let heroTarget = CGSize(width: 336, height: 252)

        // Wide banner whose height is already smaller than the target stays at full native resolution.
        let narrowBannerURL = directory.appendingPathComponent("narrow-banner.png")
        try writeSolidPNG(width: 2000, height: 160, to: narrowBannerURL)
        let narrowThumb = try #require(
            ComposerAttachmentService.thumbnailCGImage(at: narrowBannerURL, targetPixelSize: heroTarget)
        )
        #expect(narrowThumb.width == 2000)
        #expect(narrowThumb.height == 160)

        // Larger wide banner scales down only until its short axis matches the target height.
        let wideBannerURL = directory.appendingPathComponent("wide-banner.png")
        try writeSolidPNG(width: 4000, height: 500, to: wideBannerURL)
        let wideThumb = try #require(
            ComposerAttachmentService.thumbnailCGImage(at: wideBannerURL, targetPixelSize: heroTarget)
        )
        #expect(wideThumb.height >= 252)
        #expect(wideThumb.width <= 2020)

        // Tall scrolling screenshot keeps its width at least as wide as the target container.
        let tallURL = directory.appendingPathComponent("tall-screenshot.png")
        try writeSolidPNG(width: 1000, height: 6000, to: tallURL)
        let tallThumb = try #require(
            ComposerAttachmentService.thumbnailCGImage(at: tallURL, targetPixelSize: heroTarget)
        )
        #expect(tallThumb.width >= 336)
        #expect(tallThumb.height <= 2020)

        // Extreme aspect ratios stay capped to avoid unbounded allocations.
        let capped = ComposerAttachmentService.aspectFillMaxPixelSize(
            sourceSize: CGSize(width: 1000, height: 40000),
            targetPixelSize: heroTarget
        )
        #expect(capped == ComposerAttachmentService.maximumThumbnailPixelSize)
    }

    @Test func aspectFillThumbnailAccountsForExifOrientation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Raw 2000x500 with EXIF orientation 6 (90° CW) displays as 500x2000 (tall).
        let rotatedURL = directory.appendingPathComponent("rotated.jpg")
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2000,
            pixelsHigh: 500,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let cgImage = try #require(bitmap.cgImage)
        let destination = try #require(
            CGImageDestinationCreateWithURL(rotatedURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImagePropertyOrientation: 6
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let heroTarget = CGSize(width: 336, height: 252)
        let thumb = try #require(
            ComposerAttachmentService.thumbnailCGImage(at: rotatedURL, targetPixelSize: heroTarget)
        )
        #expect(thumb.width >= 336)
        #expect(thumb.height > thumb.width)
    }

    private func writeSolidPNG(width: Int, height: Int, to url: URL) throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    @Test func magicBytesSnifferOverridesMisleadingExtensionsAndDetectsExtensionlessText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent("attachments")

        // A real PDF disguised with a `.png` extension must be classified as PDF, not image.
        let disguisedPDF = root.appendingPathComponent("disguised.png")
        try Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n".utf8).write(to: disguisedPDF)
        let pdfImport = try ComposerAttachmentService.importFile(disguisedPDF, into: directory)
        #expect(pdfImport.reference.kind == .file)
        #expect(pdfImport.reference.mimeType == "application/pdf")

        // A real PNG saved with `.bin` extension must be classified as image/png.
        let disguisedPNG = root.appendingPathComponent("capture.bin")
        try writeSolidPNG(width: 64, height: 64, to: disguisedPNG)
        let pngImport = try ComposerAttachmentService.importFile(disguisedPNG, into: directory)
        #expect(pngImport.reference.kind == .image)
        #expect(pngImport.reference.mimeType == "image/png")

        // A Mach-O binary renamed to `.txt` must never be imported as text.
        let disguisedBin = root.appendingPathComponent("notes.txt")
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]).write(to: disguisedBin)
        let binImport = try ComposerAttachmentService.importFile(disguisedBin, into: directory)
        #expect(binImport.reference.kind == .file)
        #expect(binImport.reference.mimeType == "application/octet-stream")

        // An extensionless UTF-8 file (e.g. Makefile) must be classified as text/plain.
        let makefile = root.appendingPathComponent("Makefile")
        try Data("all:\n\techo hello\n".utf8).write(to: makefile)
        let textImport = try ComposerAttachmentService.importFile(makefile, into: directory)
        #expect(textImport.reference.kind == .text)
        #expect(textImport.reference.mimeType == "text/plain")

        // Plain text beginning with "BM" or "MZ" must not false-positive as BMP or PE binary.
        let bmText = root.appendingPathComponent("bm25.txt")
        try Data("BM25 ranking algorithm notes and MZ test string.".utf8).write(to: bmText)
        let bmImport = try ComposerAttachmentService.importFile(bmText, into: directory)
        #expect(bmImport.reference.kind == .text)

        // Office Open XML ZIP signature detects DOCX accurately even without extension.
        var docxHeader = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00])
        docxHeader.append(Data("word/document.xml".utf8))
        let sniffedDocx = FileContentSniffer.sniffBinary(docxHeader)
        #expect(sniffedDocx?.fileExtension == "docx")
        #expect(sniffedDocx?.kind == .file)
    }
}
