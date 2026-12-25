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
    private let desktopURL: (NSScreen?) -> URL?
    private let cache = NSCache<NSString, CGImage>()
    private let previewCache = NSCache<NSString, CGImage>()
    @ObservationIgnored private var loads: [String: Task<CGImage?, Never>] = [:]

    nonisolated static let defaultRoot = URL.applicationSupportDirectory.appending(path: "Asky/ScreenshotBackdrops", directoryHint: .isDirectory)

    init(root: URL = ScreenshotBackdropStore.defaultRoot,
         desktopURL: @escaping (NSScreen?) -> URL? = { screen in
             (screen ?? NSScreen.main).flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
         }) {
        self.desktopURL = desktopURL
        self.root = root
        cache.countLimit = 8
        cache.totalCostLimit = 64 * 1024 * 1024
        previewCache.countLimit = 24
        previewCache.totalCostLimit = 32 * 1024 * 1024
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey],
                                                                 options: .skipsHiddenFiles)) ?? []
        ids = files.compactMap { file -> (String, Date)? in
            let id = file.lastPathComponent
            guard UUID(uuidString: id) != nil,
                  FileManager.default.fileExists(atPath: file.appending(path: "original").path) else { return nil }
            return (id, (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.map(\.0)
        Task.detached(priority: .utility) {
            Self.purgeStaleStagingDirectories(in: root)
        }
    }

    func purge() {
        for task in loads.values { task.cancel() }
        loads.removeAll()
        cache.removeAllObjects()
        previewCache.removeAllObjects()
    }

    /// Removes orphaned hidden staging directories (`.<uuid>`) left by interrupted imports after a 24-hour grace period.
    @discardableResult
    nonisolated static func purgeStaleStagingDirectories(
        in root: URL = defaultRoot,
        now: Date = Date(),
        graceInterval: TimeInterval = 86_400
    ) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: []
        ) else { return 0 }
        let cutoff = now.addingTimeInterval(-graceInterval)
        var removed = 0
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("."), name != ".", name != "..", name != ".DS_Store" else { continue }
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            if (try? fm.removeItem(at: entry)) != nil {
                removed += 1
            }
        }
        return removed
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
        previewCache.removeObject(forKey: id as NSString)
        previewCache.removeObject(forKey: (id + "-thumb") as NSString)
    }

    private struct Resource {
        let id: String
        var file: URL?
    }

    private func resource(for style: ScreenshotBackdropStyle, screen: NSScreen?, thumbnail: Bool) -> Resource? {
        switch style {
        case .bundledWallpaper(let name):
            guard Self.bundled.contains(name) else { return nil }
            return Resource(id: name)
        case .systemWallpaper(let path):
            guard let url = Self.validatedSystemWallpaper(path: path) else { return nil }
            return Resource(id: url.path, file: url)
        case .customImage(let name):
            guard isAvailableCustomImage(id: name) else { return nil }
            let file = root.appending(path: name).appending(path: thumbnail ? "preview.png" : "original")
            return Resource(id: name, file: file)
        case .desktopWallpaper:
            guard let url = desktopURL(screen), url.isFileURL else { return nil }
            let file = url.resolvingSymlinksInPath().standardizedFileURL
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, let size = values.fileSize else { return nil }
            return Resource(id: "\(file.path):\(modified.timeIntervalSinceReferenceDate):\(size)", file: file)
        default: return nil
        }
    }

    func cachedImage(for style: ScreenshotBackdropStyle, screen: NSScreen?, preview: Bool) -> CGImage? {
        guard let resource = resource(for: style, screen: screen, thumbnail: false) else { return nil }
        return (preview ? previewCache : cache).object(forKey: resource.id as NSString)
    }

    func image(for style: ScreenshotBackdropStyle, screen: NSScreen?, thumbnail: Bool = false,
               preview: Bool = false) async -> CGImage? {
        guard let resource = resource(for: style, screen: screen, thumbnail: thumbnail) else { return nil }
        let storage = preview || thumbnail ? previewCache : cache
        let key = (resource.id + (thumbnail ? "-thumb" : "")) as NSString
        if let cached = storage.object(forKey: key) { return cached }
        let limit = thumbnail ? 240 : preview ? 2560 : 8192
        let request = "\(limit):\(resource.id)"
        if let load = loads[request] { return await load.value }
        let image: CGImage?
        if resource.id.hasPrefix("ShareCardBackdrop") {
            image = NSImage(named: resource.id)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else {
            let asset = resource.file == nil ? NSDataAsset(name: resource.id)?.data : nil
            let load = Task.detached(priority: thumbnail ? .utility : .userInitiated) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                return Self.load(file: resource.file, data: asset, limit: limit)
            }
            loads[request] = load
            image = await load.value
            if loads[request] == load { loads[request] = nil }
            if load.isCancelled { return nil }
        }
        if let image { storage.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }

    private nonisolated static func load(file: URL?, data: Data?, limit: Int) -> CGImage? {
        let source: CGImageSource?
        if let file, file.isFileURL {
            source = CGImageSourceCreateWithURL(file as CFURL, nil)
        } else if let data {
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else { return nil }
        guard let source else { return nil }
        return decode(source, limit: limit)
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
