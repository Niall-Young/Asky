import AppKit
import Foundation
import ImageIO
import Testing
import ToolService
import UniformTypeIdentifiers

struct ComposerAttachmentTests {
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
}
