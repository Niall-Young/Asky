import AppKit
import ImageIO
import Observation
import ScreenshotCore
import UniformTypeIdentifiers

struct SystemWallpaper: Identifiable, Hashable, Sendable {
    let id: String
    let path: String
    let title: String

    private var rank: Int {
        let name = title.lowercased()
        if ["sonoma", "sequoia", "tahoe", "radial sky blue"].contains(where: name.hasPrefix) { return 0 }
        if name.hasPrefix("mac ") { return 1 }
        if name.hasPrefix("imac ") { return 2 }
        return 3
    }

    static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
}

@MainActor @Observable
final class ScreenshotBackdropStore {
    static let shared = ScreenshotBackdropStore()
    static let bundled = ["ShareCardBackdropLight", "ShareCardBackdropDark", "ScreenshotIris",
                          "ScreenshotEmber", "ScreenshotTide", "ScreenshotPearl"]
    nonisolated static let formats: [UTType] = [.png, .jpeg, .heic, .webP, .tiff]
    private(set) var systemWallpapers: [SystemWallpaper] = []
    private nonisolated static let systemDirectories = [
        (path: "/System/Library/Desktop Pictures", recursive: false),
        (path: "/System/Library/Desktop Pictures/.wallpapers", recursive: true),
        (path: "/Library/Desktop Pictures", recursive: true),
        (path: "/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture", recursive: true)
    ]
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

    func refreshSystemWallpapers() async {
        let wallpapers = await Task.detached(priority: .utility) { Self.discoverSystemWallpapers() }.value
        if !Task.isCancelled { systemWallpapers = wallpapers }
    }

    private nonisolated static func discoverSystemWallpapers() -> [SystemWallpaper] {
        var paths = Set<String>()
        var names = Set<String>()
        var result: [SystemWallpaper] = []
        for directory in systemDirectories {
            let root = URL(fileURLWithPath: directory.path, isDirectory: true)
            var options: FileManager.DirectoryEnumerationOptions = .skipsHiddenFiles
            if !directory.recursive { options.insert(.skipsSubdirectoryDescendants) }
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                            options: options) else { continue }
            for case let file as URL in files {
                if file.lastPathComponent == "Solid Colors" {
                    files.skipDescendants()
                    continue
                }
                guard let url = validatedSystemWallpaper(path: file.path) else { continue }
                let title = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty, paths.insert(url.path).inserted, names.insert(title.lowercased()).inserted else { continue }
                result.append(SystemWallpaper(id: url.path, path: url.path, title: title))
            }
        }
        return result.sorted(by: SystemWallpaper.ordered)
    }

    // A backup can supply an arbitrary path. Validate the resolved file even on cache hits.
    private nonisolated static func validatedSystemWallpaper(path: String) -> URL? {
        func allowed(_ file: URL) -> Bool {
            guard ["heic", "jpg", "jpeg", "png", "tiff"].contains(file.pathExtension.lowercased()),
                  !file.lastPathComponent.localizedCaseInsensitiveContains("thumbnail") else { return false }
            return systemDirectories.contains { directory in
                guard file.path.hasPrefix(directory.path + "/") else { return false }
                let parts = file.path.dropFirst(directory.path.count + 1).split(separator: "/")
                return (directory.recursive || parts.count == 1)
                    && !parts.contains { $0.hasPrefix(".") || $0 == "Solid Colors" }
            }
        }
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard allowed(url) else { return nil }
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        guard allowed(file), (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    func isAvailableSystemWallpaper(path: String) -> Bool {
        Self.validatedSystemWallpaper(path: path) != nil
    }

    func isAvailableCustomImage(id: String) -> Bool {
        ids.contains(id) && FileManager.default.fileExists(atPath: root.appending(path: id).appending(path: "original").path)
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
        case .systemWallpaper(let path):
            guard let url = Self.validatedSystemWallpaper(path: path) else { return nil }
            id = url.path
            file = url
        case .customImage(let name):
            guard isAvailableCustomImage(id: name) else { return nil }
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
