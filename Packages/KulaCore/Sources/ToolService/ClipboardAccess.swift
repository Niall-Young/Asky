import AppKit
import LocalStore
import UniformTypeIdentifiers
import ImageIO
import os
import Resources

/// Native clipboard boundary. History never requires an agent or paste permission.
@MainActor
public enum ClipboardAccess {
    @discardableResult
    public static func copyText(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    public static func currentText(from pasteboard: NSPasteboard = .general) -> String {
        pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    @discardableResult
    public static func copyConcealed(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
              item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    private static let thumbnails = ThumbnailService()
    public static func cachedThumbnail(at path: String, maxPixelSize: Int) -> CGImage? {
        thumbnails.cachedThumbnail(for: URL(fileURLWithPath: path), maxPixelSize: maxPixelSize)
    }

    public static func thumbnail(at path: String, maxPixelSize: Int) async -> CGImage? {
        await thumbnails.thumbnail(for: URL(fileURLWithPath: path), maxPixelSize: maxPixelSize)
    }

    /// Releases multi-MB preview bitmaps when the clipboard window hides while keeping row thumbnails warm.
    public static func purgePreviewCaches() {
        thumbnails.purgePreviews()
    }

    /// Releases every rebuildable clipboard image and icon cache under memory pressure.
    public static func purgeAllCaches() {
        thumbnails.purgeAll()
        fileIconCache.removeAllObjects()
        sourceIconCache.removeAllObjects()
    }

    public nonisolated static func storeImage(_ data: Data, in dir: URL, store: ClipboardStore,
                                               sourceApp: String?, sourceBundleID: String?, contentHash: String,
                                               sourceFilePaths: [String] = []) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let file = dir.appending(path: "\(id).img")
        let thumb = dir.appending(path: "\(id)-thumb.png")
        guard (try? data.write(to: file)) != nil else { return }
        let hasThumb = OCRHelperClient.writeThumbnail(from: file, to: thumb, maxPixelSize: 160)
            || ThumbnailService.writeThumbnail(from: file, to: thumb, maxPixelSize: 160)
        if !hasThumb { try? FileManager.default.removeItem(at: thumb) }
        let thumbPath = hasThumb ? thumb.path : nil
        // Every owned path this call wrote; anything the database does not adopt must not stay on disk.
        let written = [file.path] + [thumbPath].compactMap { $0 }
        let outcome: ClipboardInsertOutcome
        do {
            outcome = try store.insert(ClipboardItem(id: id, kind: .image, filePath: file.path, thumbPath: thumbPath,
                                                     filePaths: sourceFilePaths,
                                                     byteSize: data.count, sourceApp: sourceApp, sourceBundleID: sourceBundleID,
                                                     contentHash: contentHash))
        } catch {
            // A rolled-back transaction owns nothing, so this write would otherwise leak forever.
            removeFiles(written)
            return
        }
        guard case .deduplicated(let existingID) = outcome else { return }
        reconcileDuplicateImage(written: written, original: file.path, thumb: thumbPath,
                                byteSize: data.count, existingID: existingID, store: store)
    }

    /// Deduplication keeps the stored row, so this call's files are surplus — unless that row lost its own
    /// assets, in which case the row is repointed at the fresh write instead of pointing at a missing
    /// resource. The store decides and repoints in one transaction and reports exactly what it adopted,
    /// so a row that was cleared, expired or repointed in the meantime can never orphan this write.
    nonisolated private static func reconcileDuplicateImage(written: [String], original: String, thumb: String?,
                                                            byteSize: Int, existingID: String, store: ClipboardStore) {
        guard let adoption = try? store.adoptImageAssets(id: existingID, original: original, thumb: thumb, byteSize: byteSize),
              case .adopted(let filePath, let thumbPath, let superseded) = adoption else {
            // Nothing was adopted (or the repoint failed), so the whole write must go.
            removeFiles(written)
            return
        }
        let adopted = Set([filePath, thumbPath].compactMap { $0 })
        removeFiles(written.filter { !adopted.contains($0) })
        removeFiles(superseded)
    }

    public nonisolated static func removeFiles(_ paths: [String]) {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
    }

    public static func cleanExpiredDragFiles(now: Date) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "AskyDrag")
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        for url in urls where url.pathExtension == "png" {
            if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
               let date = values.contentModificationDate, now.timeIntervalSince(date) > 86400 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    public struct Snapshot {
        public let changeCount: Int
        public let text: String?
        public let image: Data?
        public let fileURLs: [URL]
        /// Original local file URLs from the pasteboard, including single local image files promoted to `.image`.
        public let sourceFileURLs: [URL]
        public let sourceName: String?
        public let sourceBundleID: String?
        public let concealed: Bool
        public let restoredFromHistory: Bool
    }

    public static var changeCount: Int { NSPasteboard.general.changeCount }

    private static let excludedTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                                         "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]

    /// Metadata-only pasteboard probe. Reads declared types, the history-restore marker and the frontmost
    /// app, but never image data, file URLs or file contents. Callers that already know they will not
    /// record this change must stop here so skipped clipboard content is never materialised on the main thread.
    public struct Gate: Sendable {
        public let changeCount: Int
        public let concealed: Bool
        public let restoredFromHistory: Bool
        public let sourceName: String?
        public let sourceBundleID: String?
    }

    /// Returns nil when the pasteboard moves on while probing, so the caller discards the round and
    /// re-screens the newer change instead of screening one version and reading another.
    public static func gate(from pb: NSPasteboard = .general) -> Gate? {
        let changeCount = pb.changeCount
        let types = pb.types ?? []
        let concealed = !types.filter { excludedTypes.contains($0.rawValue) }.isEmpty
        // Only ask for the marker when the pasteboard declares it, so nothing else is materialised.
        let restored = types.contains(historyRestoreType) && pb.string(forType: historyRestoreType) != nil
        let app = NSWorkspace.shared.frontmostApplication
        guard pb.changeCount == changeCount else { return nil }
        return Gate(changeCount: changeCount, concealed: concealed, restoredFromHistory: restored,
                    sourceName: app?.localizedName, sourceBundleID: app?.bundleIdentifier)
    }

    /// Content read bound to the screened change. It never starts on a newer pasteboard version, and every
    /// step re-checks the version so a change arriving mid-read stops the read instead of being recorded
    /// against the older screening decision.
    public static func snapshot(from pb: NSPasteboard, matching gate: Gate) -> Snapshot? {
        guard pb.changeCount == gate.changeCount else { return nil }
        let urls = gate.concealed ? [] : fileURLs(from: pb)
        guard pb.changeCount == gate.changeCount else { return nil }
        // Chat apps can publish a temporary image file plus its filename instead of bitmap data.
        // File selections can also advertise a bitmap of their icon or video preview.
        // Only promote an actual image file; never let that bitmap replace a document/movie URL.
        // Keep multi-file selections intact; snapshot a single image before the source removes it.
        let image = gate.concealed || urls.count > 1 ? nil :
            (urls.isEmpty ? imageData(from: pb, expecting: gate.changeCount) : imageFileData(from: urls))
        guard pb.changeCount == gate.changeCount else { return nil }
        let text = gate.concealed ? nil : pb.string(forType: .string)
        guard pb.changeCount == gate.changeCount else { return nil }
        return Snapshot(changeCount: gate.changeCount, text: text, image: image,
                        fileURLs: image == nil ? urls : [],
                        sourceFileURLs: urls,
                        sourceName: gate.sourceName, sourceBundleID: gate.sourceBundleID,
                        concealed: gate.concealed, restoredFromHistory: gate.restoredFromHistory)
    }

    /// Whole-pasteboard read for callers that already decided to read and do not record history.
    public static func snapshot(from pb: NSPasteboard = .general) -> Snapshot {
        let changeCount = pb.changeCount
        let types = pb.types ?? []
        let concealed = !types.filter { excludedTypes.contains($0.rawValue) }.isEmpty
        let restored = types.contains(historyRestoreType) && pb.string(forType: historyRestoreType) != nil
        let app = NSWorkspace.shared.frontmostApplication
        return readSnapshot(from: pb, changeCount: changeCount, concealed: concealed, restoredFromHistory: restored,
                            sourceName: app?.localizedName, sourceBundleID: app?.bundleIdentifier)
    }

    private static func readSnapshot(from pb: NSPasteboard, changeCount: Int, concealed: Bool,
                                     restoredFromHistory: Bool, sourceName: String?, sourceBundleID: String?) -> Snapshot {
        let urls = concealed ? [] : fileURLs(from: pb)
        // Chat apps can publish a temporary image file plus its filename instead of bitmap data.
        // File selections can also advertise a bitmap of their icon or video preview.
        // Only promote an actual image file; never let that bitmap replace a document/movie URL.
        // Keep multi-file selections intact; snapshot a single image before the source removes it.
        let image = concealed || urls.count > 1 ? nil :
            (urls.isEmpty ? imageData(from: pb) : imageFileData(from: urls))
        return Snapshot(changeCount: changeCount, text: concealed ? nil : pb.string(forType: .string),
                        image: image,
                        fileURLs: image == nil ? urls : [],
                        sourceFileURLs: urls,
                        sourceName: sourceName, sourceBundleID: sourceBundleID,
                        concealed: concealed, restoredFromHistory: restoredFromHistory)
    }

    private static func imageData(from pasteboard: NSPasteboard, expecting changeCount: Int? = nil) -> Data? {
        // Some chat clients publish JPEG/HEIC instead of the usual PNG/TIFF flavors.
        let types = [.png, .tiff] + (pasteboard.types ?? []).filter {
            $0 != .png && $0 != .tiff && UTType($0.rawValue)?.conforms(to: .image) == true
        }
        for type in types {
            // Stop before touching content that belongs to a newer change than the one being read.
            if let changeCount, pasteboard.changeCount != changeCount { return nil }
            guard let data = pasteboard.data(forType: type), isImageData(data) else { continue }
            return data
        }
        return nil
    }

    private static func isImageData(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { return false }
        return true
    }

    private static func imageFileData(from urls: [URL]) -> Data? {
        guard urls.count == 1, let url = urls.first,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true, values.contentType?.conforms(to: .image) == true,
              let size = values.fileSize, size > 0, size <= 20 * 1024 * 1024,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              isImageData(data) else { return nil }
        return data
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let hasFileURLs = pasteboard.pasteboardItems?.contains { $0.types.contains(.fileURL) } == true
        let urls = hasFileURLs ? ((pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []) : []
        if !urls.isEmpty { return urls.filter(\.isFileURL) }
        // Older file managers publish a filename list instead of public.file-url.
        let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] ?? []
        return paths.filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
    }

    nonisolated private static func availableFiles(for item: ClipboardItem) -> [URL]? {
        let urls = item.filePaths.map { URL(filePath: $0) }
        guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }) else { return nil }
        return urls
    }

    /// Original local file URLs that still exist on disk and can be revealed in Finder.
    /// Never reveals owned clipboard storage files (`item.filePath` for `.image`).
    nonisolated public static func revealableFiles(for item: ClipboardItem) -> [URL]? {
        guard item.kind == .file || item.kind == .image else { return nil }
        let urls = item.filePaths
            .filter { $0.hasPrefix("/") }
            .map { URL(filePath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return urls.isEmpty ? nil : urls
    }

    private struct ImageAvailability: Sendable {
        let modified: Date
        let size: Int
        let available: Bool
    }
    nonisolated private static let imageAvailability = OSAllocatedUnfairLock<[String: ImageAvailability]>(initialState: [:])

    /// Check original content, never a surviving thumbnail. Keep unavailable rows in storage so
    /// file references can reappear when a removable volume or temporarily unavailable file returns.
    nonisolated public static func isAvailable(_ item: ClipboardItem) -> Bool {
        switch item.kind {
        case .text:
            return item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        case .file:
            return availableFiles(for: item) != nil
        case .image:
            guard let path = item.filePath,
                  FileManager.default.isReadableFile(atPath: path),
                  let values = try? URL(filePath: path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, let size = values.fileSize else { return false }
            if let cached = imageAvailability.withLock({ $0[path] }), cached.modified == modified, cached.size == size {
                return cached.available
            }
            let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil)
            let available = source.map { CGImageSourceGetCount($0) > 0 && CGImageSourceCopyPropertiesAtIndex($0, 0, nil) != nil } ?? false
            imageAvailability.withLock {
                if $0.count >= 256 { $0.removeAll() }
                $0[path] = ImageAvailability(modified: modified, size: size, available: available)
            }
            return available
        }
    }

    /// Resolve one readable movie for native preview without loading the video into history.
    public static func videoPreviewURL(for item: ClipboardItem) -> URL? {
        guard item.kind == .file, item.filePaths.count == 1,
              let url = availableFiles(for: item)?.first,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]),
              values.isRegularFile == true,
              values.contentType?.conforms(to: .movie) == true else { return nil }
        return url
    }

    public struct Information: Sendable {
        public let typeName: String?
        public let pixelDimensions: String?
        public let byteSize: Int?
    }

    /// Read original metadata, never thumbnail point sizes or serialized file-path bytes.
    nonisolated public static func information(for item: ClipboardItem) -> Information {
        if item.kind == .text {
            return Information(typeName: nil, pixelDimensions: nil, byteSize: item.byteSize)
        }
        let paths = item.kind == .file ? item.filePaths : [item.filePath].compactMap { $0 }
        var total = 0
        var complete = !paths.isEmpty
        for path in paths {
            if let values = try? URL(filePath: path).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true, let size = values.fileSize {
                total += size
            } else { complete = false }
        }
        var typeName: String?
        var dimensions: String?
        if paths.count == 1, let path = paths.first {
            let url = URL(filePath: path)
            typeName = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.localizedDescription
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                if let identifier = CGImageSourceGetType(source) { typeName = UTType(identifier as String)?.localizedDescription }
                if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                   let width = properties[kCGImagePropertyPixelWidth] as? Int,
                   let height = properties[kCGImagePropertyPixelHeight] as? Int {
                    dimensions = "\(width) × \(height) px"
                }
            }
        }
        return Information(typeName: typeName, pixelDimensions: dimensions,
                           byteSize: complete ? total : (item.kind == .image ? item.byteSize : nil))
    }

    private final class SourceIconEntry {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    private static let cachedIconPixels = 64

    private static let fileIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    public static func fileIcon(for item: ClipboardItem) -> NSImage? {
        guard item.kind == .file, let path = item.filePaths.first else { return nil }
        let key = path as NSString
        if let cached = fileIconCache.object(forKey: key) { return cached }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let icon = ToolService.rasterizedIcon(raw, pixelSize: cachedIconPixels)
        fileIconCache.setObject(icon, forKey: key, cost: cachedIconPixels * cachedIconPixels * 4)
        return icon
    }

    private static let sourceIconCache: NSCache<NSString, SourceIconEntry> = {
        let cache = NSCache<NSString, SourceIconEntry>()
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    /// Prefers the bundle ID; legacy rows only stored the (possibly localized) app name.
    public static func sourceIcon(bundleID: String?, name: String?) -> NSImage? {
        let key = ((bundleID ?? "") + "|" + (name ?? "")) as NSString
        if let cached = sourceIconCache.object(forKey: key) { return cached.image }
        let icon = resolveIcon(bundleID: bundleID, name: name).map {
            ToolService.rasterizedIcon($0, pixelSize: cachedIconPixels)
        }
        sourceIconCache.setObject(SourceIconEntry(icon), forKey: key,
                                  cost: icon == nil ? 1 : cachedIconPixels * cachedIconPixels * 4)
        return icon
    }

    private static func resolveIcon(bundleID: String?, name: String?) -> NSImage? {
        let workspace = NSWorkspace.shared
        if let bundleID, let url = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            return workspace.icon(forFile: url.path)
        }
        guard let name, !name.isEmpty else { return nil }
        if let icon = workspace.runningApplications.first(where: { $0.localizedName == name })?.icon { return icon }
        if let url = workspace.urlForApplication(withBundleIdentifier: name) { return workspace.icon(forFile: url.path) }
        let fm = FileManager.default
        for directory in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                          "/Applications/Utilities", fm.homeDirectoryForCurrentUser.appending(path: "Applications").path] {
            let direct = URL(filePath: directory).appendingPathComponent(name + ".app").path
            if fm.fileExists(atPath: direct) { return workspace.icon(forFile: direct) }
            // Localized names (备忘录 → Notes.app) only match the display name.
            for entry in (try? fm.contentsOfDirectory(atPath: directory)) ?? [] where entry.hasSuffix(".app") {
                let path = URL(filePath: directory).appendingPathComponent(entry).path
                let display = (fm.displayName(atPath: path) as NSString).deletingPathExtension
                if display == name { return workspace.icon(forFile: path) }
            }
        }
        return nil
    }

    /// Copy the actual filename, including its extension, as plain text.
    public static func copyFileName(at url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        guard url.isFileURL, !url.lastPathComponent.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(url.lastPathComponent, forType: .string)
    }

    /// Copy the actual file reference, including directories and app bundles, for Finder paste.
    /// Check availability first so stale search results leave the clipboard intact.
    @discardableResult
    public static func copyFile(at url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([url as NSURL])
    }

    private static let historyRestoreType = NSPasteboard.PasteboardType("app.asky.clipboard-history-restore")

    private static func markRestored(_ item: ClipboardItem, on pasteboard: NSPasteboard, success: Bool) -> Bool {
        if success { pasteboard.setString(item.id, forType: historyRestoreType) }
        return success
    }

    /// Validate before clearing, so unavailable originals cannot erase the user's clipboard.
    @discardableResult
    public static func copy(_ item: ClipboardItem, to pasteboard: NSPasteboard = .general) -> Bool {
        guard isAvailable(item) else { return false }
        if item.kind == .file {
            guard let urls = availableFiles(for: item) else { return false }
            pasteboard.clearContents()
            return markRestored(item, on: pasteboard, success: pasteboard.writeObjects(urls.map { $0 as NSURL }))
        }
        if item.kind == .text, let text = item.text {
            pasteboard.clearContents()
            return markRestored(item, on: pasteboard, success: pasteboard.setString(text, forType: .string))
        }
        guard let path = item.filePath, let image = NSImage(contentsOfFile: path), let data = image.tiffRepresentation else { return false }
        pasteboard.clearContents()
        return markRestored(item, on: pasteboard, success: pasteboard.setData(data, forType: .tiff))
    }

    /// Eager pasteboard data for an AppKit drag. Chromium/Electron targets (Feishu, browsers) ignore lazy
    /// NSItemProvider promises and only accept plain text or a real file URL, so both are written up front.
    public static func dragItem(for item: ClipboardItem,
                                exportDirectory: URL = FileManager.default.temporaryDirectory.appending(path: "AskyDrag")) -> NSPasteboardItem? {
        guard isAvailable(item) else { return nil }
        // Files require NSURL writers; use dragItems to retain access grants and all selected files.
        guard item.kind != .file else { return nil }
        let pbItem = NSPasteboardItem()
        if item.kind == .text, let text = item.text {
            return pbItem.setString(text, forType: .string) ? pbItem : nil
        }
        guard let png = item.filePath.flatMap(pngData(atPath:)) else { return nil }
        // Stored originals use a typeless ".img" name; targets need a real extension to recognise the image.
        let file = exportDirectory.appending(path: "\(item.id).png")
        do {
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            try png.write(to: file, options: .atomic)
        } catch { return nil }
        pbItem.setString(file.absoluteString, forType: .fileURL)
        pbItem.setData(png, forType: .png)
        return pbItem
    }

    /// One dragging item per file keeps multi-file selections intact at native destinations.
    public static func dragItems(for item: ClipboardItem) -> [any NSPasteboardWriting]? {
        if item.kind == .image {
            guard let writer = dragItem(for: item), let address = writer.string(forType: .fileURL),
                  let url = URL(string: address), url.isFileURL else { return nil }
            // Image exports need the same native URL writer as files to convey sandbox access.
            return [url as NSURL]
        }
        guard item.kind == .file else { return dragItem(for: item).map { [$0] } }
        guard let urls = availableFiles(for: item) else { return nil }
        // AppKit recognizes NSURL writers and attaches sandbox extensions for receiving apps.
        // A hand-written public.file-url works in Finder but cannot grant a sandboxed target access.
        return urls.map { $0 as NSURL }
    }

    private static func pngData(atPath path: String) -> Data? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }
}
