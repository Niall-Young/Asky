import AppKit
import ImageIO
import Observation
import ScreenshotCore
import UniformTypeIdentifiers

@MainActor @Observable
final class ScreenshotBackdropStore {
    static let shared = ScreenshotBackdropStore()
    static let bundled = ["ShareCardBackdropLight", "ShareCardBackdropDark", "ScreenshotIris",
                          "ScreenshotEmber", "ScreenshotTide", "ScreenshotPearl"]
    nonisolated static let formats: [UTType] = [.png, .jpeg, .heic, .webP, .tiff]
    private let root: URL
    private(set) var ids: [String]
    private let cache = NSCache<NSString, CGImage>()

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Asky/ScreenshotBackdrops", directoryHint: .isDirectory)) {
        self.root = root
        cache.totalCostLimit = 96 * 1024 * 1024
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey],
                                                                 options: .skipsHiddenFiles)) ?? []
        ids = files.compactMap { file -> (String, Date)? in
            let id = file.lastPathComponent
            guard UUID(uuidString: id) != nil,
                  FileManager.default.fileExists(atPath: file.appending(path: "original").path) else { return nil }
            return (id, (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func importImage(_ url: URL) async throws -> String {
        let id = UUID().uuidString
        try await Self.copyImage(url, to: root, id: id)
        ids.insert(id, at: 0)
        return id
    }

    private nonisolated static func copyImage(_ url: URL, to root: URL, id: String) async throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let fm = FileManager.default
        let staging = root.appending(path: "." + id, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let original = staging.appending(path: "original")
            try fm.copyItem(at: url.resolvingSymlinksInPath(), to: original)
            guard let source = CGImageSourceCreateWithURL(original as CFURL, nil),
                  let type = CGImageSourceGetType(source), formats.contains(where: { $0.identifier == type as String }),
                  let thumb = decode(source, limit: 240) else { throw CocoaError(.fileReadCorruptFile) }
            try ScreenshotImageEncoder.encode(thumb, format: .png).write(to: staging.appending(path: "preview.png"))
            try fm.moveItem(at: staging, to: root.appending(path: id))
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    func remove(_ id: String) throws {
        guard ids.contains(id) else { return }
        try FileManager.default.removeItem(at: root.appending(path: id))
        ids.removeAll { $0 == id }
        cache.removeObject(forKey: id as NSString)
        cache.removeObject(forKey: (id + "-thumb") as NSString)
    }

    func image(for style: ScreenshotBackdropStyle, screen: NSScreen?, thumbnail: Bool = false) async -> CGImage? {
        let id: String
        var file: URL?
        switch style {
        case .bundledWallpaper(let name):
            guard Self.bundled.contains(name) else { return nil }
            id = name
        case .customImage(let name):
            guard ids.contains(name) else { return nil }
            id = name
            file = root.appending(path: name).appending(path: thumbnail ? "preview.png" : "original")
        case .desktopWallpaper:
            if let screen = screen ?? NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen),
               let image = await Self.load(file: url, data: nil, thumbnail: thumbnail) {
                return image
            }
            id = Self.bundled[0]
        default: return nil
        }
        let key = (id + (thumbnail ? "-thumb" : "")) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image: CGImage?
        if id.hasPrefix("ShareCardBackdrop") {
            image = NSImage(named: id)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else {
            let asset = file == nil ? NSDataAsset(name: id)?.data : nil
            image = await Self.load(file: file, data: asset, thumbnail: thumbnail)
        }
        if let image { cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }

    private nonisolated static func load(file: URL?, data: Data?, thumbnail: Bool) async -> CGImage? {
        let source: CGImageSource?
        if let file, file.isFileURL {
            source = CGImageSourceCreateWithURL(file as CFURL, nil)
        } else if let data {
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else { return nil }
        guard let source else { return nil }
        return decode(source, limit: thumbnail ? 240 : 8192)
    }

    private nonisolated static func decode(_ source: CGImageSource, limit: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
