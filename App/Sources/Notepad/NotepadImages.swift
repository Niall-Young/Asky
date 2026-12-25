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
    // Text storage can still hold a preview after NSCache evicts it. Reuse that
    // image so a large note cannot trigger an endless decode / eviction cycle.
    private let displayed = NSMapTable<NSString, NSImage>.strongToWeakObjects()
    private let decoder = DispatchQueue(label: "app.asky.notepad.thumbnails", qos: .userInitiated)
    private var loading: [String: NSHashTable<NotepadTextView>] = [:]
    nonisolated static let loadingPlaceholder = NSImage(size: NSSize(width: 160, height: 96))
    nonisolated static let brokenPlaceholder = NSImage(size: NSSize(width: 160, height: 96))
    private let placeholder = NotepadImages.loadingPlaceholder
    private let unavailable = NotepadImages.brokenPlaceholder
    private var pendingRemoval = Set<String>()
    private nonisolated static let prefix = "NotepadImages/"
    private static let reference = /!\[[^\]\n]*\]\((NotepadImages\/[0-9A-F-]{36}\.[a-z0-9]+)\)/

    init(root: URL) {
        directory = root.appendingPathComponent(Self.prefix, isDirectory: true)
        previews.countLimit = 256
        previews.totalCostLimit = 32 * 1024 * 1024
    }

    nonisolated static func readData(from url: URL) -> Data? {
        try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    nonisolated static func isValidManagedPath(_ path: String) -> Bool {
        guard path.hasPrefix(Self.prefix) else { return false }
        let name = String(path.dropFirst(Self.prefix.count))
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil &&
            !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    func isManagedPath(_ path: String) -> Bool {
        file(for: path) != nil
    }

    private func file(for path: String) -> URL? {
        guard Self.isValidManagedPath(path) else { return nil }
        let name = String(path.dropFirst(Self.prefix.count))
        return directory.appendingPathComponent(name)
    }

    func savePath(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let ext = type.preferredFilenameExtension,
              let preview = Self.thumbnail(source) else { throw CocoaError(.fileReadCorruptFile) }
        let path = Self.prefix + UUID().uuidString + "." + ext
        guard let url = file(for: path) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        pendingRemoval.insert(path)
        cache(preview, path: path)
        return path
    }

    func save(_ data: Data) throws -> String {
        let path = try savePath(data)
        return "![\(L10n.text("图片"))](\(path))"
    }

    func preview(for path: String, in editor: NotepadTextView? = nil) -> NSImage? {
        guard let url = file(for: path) else { return nil }
        if let image = displayed.object(forKey: path as NSString) ?? previews.object(forKey: path as NSString) {
            return image
        }
        guard let editor else { return nil }
        if let waiting = loading[path] {
            waiting.add(editor)
            return placeholder
        }
        let waiting = NSHashTable<NotepadTextView>.weakObjects()
        waiting.add(editor)
        loading[path] = waiting
        decoder.async { [weak self] in
            let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(Self.thumbnail)
            DispatchQueue.main.async { [weak self] in
                guard let self, let waiting = self.loading.removeValue(forKey: path) else { return }
                let resolved: NSImage
                if let image {
                    resolved = self.cache(image, path: path)
                } else {
                    self.previews.setObject(self.unavailable, forKey: path as NSString)
                    resolved = self.unavailable
                }
                for view in waiting.allObjects where view.images === self {
                    view.refreshImageAttachments(for: path, image: resolved)
                }
            }
        }
        return placeholder
    }

    @discardableResult private func cache(_ image: CGImage, path: String) -> NSImage {
        let preview = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        displayed.setObject(preview, forKey: path as NSString)
        previews.setObject(preview, forKey: path as NSString, cost: image.bytesPerRow * image.height)
        return preview
    }

    nonisolated private static func thumbnail(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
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
            loading.removeValue(forKey: path)
            displayed.removeObject(forKey: path as NSString)
            previews.removeObject(forKey: path as NSString)
            try? FileManager.default.removeItem(at: url)
        }
        pendingRemoval.removeAll()
    }

    func purgePreviews() {
        loading.removeAll()
        displayed.removeAllObjects()
        previews.removeAllObjects()
    }

    func clear() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        pendingRemoval.formUnion(names.map { Self.prefix + $0 })
        removeUnused(in: [])
    }
}
