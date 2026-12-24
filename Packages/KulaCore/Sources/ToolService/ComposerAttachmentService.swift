import AppKit
import Contracts
import ImageIO
import UniformTypeIdentifiers

/// Explicit composer imports stay local until the user submits the task.
public enum ComposerAttachmentService {
    public struct Preview: Sendable {
        public let reference: AttachmentRef
        public let thumbnail: Data?
    }

    static let maxFileBytes = 50 * 1024 * 1024

    static func validateImport(size: Int?, status: URLUbiquitousItemDownloadingStatus?) throws {
        guard status != .notDownloaded else { throw CocoaError(.fileReadNoSuchFile) }
        guard let size, (0...maxFileBytes).contains(size) else { throw CocoaError(.fileReadTooLarge) }
    }

    public static func importFile(_ source: URL, into directory: URL) throws -> Preview {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey])
        try validateImport(size: values.fileSize, status: values.ubiquitousItemDownloadingStatus)
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            let classified = FileContentSniffer.classify(url: destination)
            return preview(AttachmentRef(kind: classified.kind, path: destination.path,
                mimeType: classified.mimeType,
                byteSize: values.fileSize ?? 0, temporary: false))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static let maxImportImageSidePixels = 16_384
    private static let maxImportImageTotalPixels = 64_000_000

    public static func importImage(_ data: Data, into directory: URL) throws -> Preview {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue {
            guard w > 0, h > 0, w <= maxImportImageSidePixels, h <= maxImportImageSidePixels,
                  Int64(w) * Int64(h) <= Int64(maxImportImageTotalPixels) else {
                throw CocoaError(.fileReadTooLarge)
            }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let url = folder.appendingPathComponent(CoreLocalization.text("粘贴图片.png"))
            guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return preview(AttachmentRef(kind: .image, path: url.path, mimeType: "image/png", byteSize: size, temporary: false))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    public static let defaultThumbnailTargetPixelSize = CGSize(width: 252, height: 228)
    public static let maximumThumbnailPixelSize = 4096

    /// Computes the ImageIO `maxPixelSize` (longest edge) needed so an aspect-fill container of
    /// `targetPixelSize` receives at least 1:1 physical pixels on its constrained axis without
    /// upscaling smaller sources or exceeding `maximumAllowedPixels`.
    public static func aspectFillMaxPixelSize(
        sourceSize: CGSize,
        targetPixelSize: CGSize,
        maximumAllowedPixels: Int = maximumThumbnailPixelSize
    ) -> Int {
        let cap = max(1, maximumAllowedPixels)
        let targetWidth = max(1, targetPixelSize.width)
        let targetHeight = max(1, targetPixelSize.height)
        let fallback = min(cap, Int(ceil(max(targetWidth, targetHeight))))
        guard sourceSize.width > 0, sourceSize.height > 0 else { return fallback }
        let scale = min(1.0, max(targetWidth / sourceSize.width, targetHeight / sourceSize.height))
        let longEdge = max(sourceSize.width, sourceSize.height)
        let needed = Int(ceil(longEdge * scale))
        return max(1, min(needed, cap))
    }

    public static func thumbnailCGImage(
        for reference: AttachmentRef,
        targetPixelSize: CGSize = defaultThumbnailTargetPixelSize,
        maximumAllowedPixels: Int = maximumThumbnailPixelSize
    ) -> CGImage? {
        guard reference.kind == .image else { return nil }
        return thumbnailCGImage(
            at: URL(filePath: reference.path),
            targetPixelSize: targetPixelSize,
            maximumAllowedPixels: maximumAllowedPixels
        )
    }

    public static func thumbnailCGImage(
        at url: URL,
        targetPixelSize: CGSize = defaultThumbnailTargetPixelSize,
        maximumAllowedPixels: Int = maximumThumbnailPixelSize
    ) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let sourceSize = orientedPixelSize(of: source) ?? .zero
        let maxPixelSize = aspectFillMaxPixelSize(
            sourceSize: sourceSize,
            targetPixelSize: targetPixelSize,
            maximumAllowedPixels: maximumAllowedPixels
        )
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }

    public static func preview(
        _ reference: AttachmentRef,
        targetPixelSize: CGSize = defaultThumbnailTargetPixelSize
    ) -> Preview {
        var thumbnail: Data?
        if let image = thumbnailCGImage(for: reference, targetPixelSize: targetPixelSize) {
            let data = NSMutableData()
            if let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(output, image, nil)
                if CGImageDestinationFinalize(output) { thumbnail = data as Data }
            }
        }
        return Preview(reference: reference, thumbnail: thumbnail)
    }

    private static func orientedPixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else {
            return nil
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
            ?? ((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue
            ?? 1
        if (5...8).contains(orientation) {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }

    public static func removeDraft(_ reference: AttachmentRef, from directory: URL) {
        let url = URL(filePath: reference.path).standardizedFileURL
        let root = directory.standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { return }
        try? FileManager.default.removeItem(at: url)
        let folder = url.deletingLastPathComponent()
        if folder != root, (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @MainActor public static func pastedFiles(from pasteboard: NSPasteboard = .general) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    @MainActor public static func pastedImage(from pasteboard: NSPasteboard = .general) -> Data? {
        pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    }
}
