import AppKit
import Contracts
import ImageIO
import UniformTypeIdentifiers

/// Note bodies remain Markdown. Only assets copied into this library can be
/// previewed, never arbitrary paths or remote URLs embedded in pasted text.
@MainActor
final class NotepadImages {
    private let directory: URL
    private let previews = NSCache<NSString, NSImage>()
    private var pendingRemoval = Set<String>()
    private static let prefix = "NotepadImages/"
    private static let reference = /!\[[^\]\n]*\]\((NotepadImages\/[0-9A-F-]{36}\.[a-z0-9]+)\)/

    init(root: URL) {
        directory = root.appendingPathComponent(Self.prefix, isDirectory: true)
        previews.totalCostLimit = 32 * 1024 * 1024
    }

    static func characterCount(_ text: String) -> Int {
        guard text.contains(prefix) else { return text.count }
        return text.replacing(reference, with: "").count
    }

    private func file(for path: String) -> URL? {
        guard path.hasPrefix(Self.prefix) else { return nil }
        let name = String(path.dropFirst(Self.prefix.count))
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil,
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return directory.appendingPathComponent(name)
    }

    func save(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let ext = type.preferredFilenameExtension,
              let preview = thumbnail(source) else { throw CocoaError(.fileReadCorruptFile) }
        let path = Self.prefix + UUID().uuidString + "." + ext
        guard let url = file(for: path) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        pendingRemoval.insert(path)
        cache(preview, path: path)
        return "![\(L10n.text("图片"))](\(path))"
    }

    func preview(for path: String) -> NSImage? {
        if let image = previews.object(forKey: path as NSString) { return image }
        guard let url = file(for: path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = thumbnail(source) else { return nil }
        return cache(image, path: path)
    }

    @discardableResult private func cache(_ image: CGImage, path: String) -> NSImage {
        let preview = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        previews.setObject(preview, forKey: path as NSString, cost: image.bytesPerRow * image.height)
        return preview
    }

    private func thumbnail(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1280
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // Only consider images from edits and explicit deletions. An empty or
    // unreadable note library on launch must never trigger a directory purge.
    func trackReferences(in text: String) {
        guard text.contains(Self.prefix) else { return }
        pendingRemoval.formUnion(text.matches(of: Self.reference).map { String($0.1) })
    }

    // Wait for the document switch that clears undo. Other notes (including
    // duplicates and manually edited Markdown) can still share the same file.
    func removeUnused(in notes: [NoteItem]) {
        guard !pendingRemoval.isEmpty else { return }
        for path in pendingRemoval where !notes.contains(where: { $0.content.contains(path) }) {
            guard let url = file(for: path) else { continue }
            previews.removeObject(forKey: path as NSString)
            try? FileManager.default.removeItem(at: url)
        }
        pendingRemoval.removeAll()
    }

    func clear() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        pendingRemoval.formUnion(names.map { Self.prefix + $0 })
        removeUnused(in: [])
    }
}
