import AppKit
import Contracts
import UniformTypeIdentifiers

extension ToolService {
    /// Rows, tiles and settings badges never draw this artwork above 32 pt, so a 64 px canvas
    /// stays crisp at 2x while costing under half of the former 96 px bitmap.
    public static let launcherArtworkPixels = 64

    /// Byte cost of one cached bitmap, measured from the bitmap itself so a changed canvas
    /// size can never leave the cache accounting stale.
    static func artworkCost(of icon: NSImage?) -> Int {
        guard let rep = icon?.representations.first as? NSBitmapImageRep else { return 1 }
        return max(1, rep.pixelsWide * rep.pixelsHigh * max(1, rep.bitsPerPixel / 8))
    }

    /// Rasterizes a multi-representation system icon to a single bounded bitmap so
    /// caches never retain 512px/1024px ICNS representations in memory.
    public nonisolated static func rasterizedIcon(_ source: NSImage, pixelSize: Int) -> NSImage {
        rasterizedIconIfPossible(source, pixelSize: pixelSize) ?? source
    }

    /// Returns nil when the bounded bitmap cannot be created, so callers can keep the
    /// unrasterized source out of every cache.
    public nonisolated static func rasterizedIconIfPossible(_ source: NSImage, pixelSize: Int) -> NSImage? {
        autoreleasepool {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelSize, pixelsHigh: pixelSize,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            source.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
            NSGraphicsContext.restoreGraphicsState()
            let pointSize = CGFloat(pixelSize) / 2
            rep.size = NSSize(width: pointSize, height: pointSize)
            let image = NSImage(size: rep.size)
            image.addRepresentation(rep)
            return image
        }
    }

    @MainActor public static func purgeIconCaches() {
        purgeLauncherPresentationCache()
        purgeLauncherFileDetailCache()
    }

    @MainActor public static func openLauncherURL(_ url: URL) -> Bool {
        return NSWorkspace.shared.open(url)
    }
    @MainActor public static func revealInFinder(_ url: URL) {
        revealInFinder([url])
    }

    @MainActor public static func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Presentation-only system reads stay in the native service boundary.
    /// Shares the row presentation cache, so the same artwork is never held in two caches.
    @MainActor public static func launcherIcon(filePath: String) -> NSImage {
        let request = LauncherArtworkRequest.file(path: filePath)
        if let cached = cachedLauncherPresentation(for: request)?.icon { return cached }
        let source = NSWorkspace.shared.icon(forFile: filePath)
        guard let icon = rasterizedIconIfPossible(source, pixelSize: launcherArtworkPixels) else { return source }
        storeLauncherPresentation(LauncherRowPresentation(icon: icon, fileType: nil), for: request)
        return icon
    }

    /// File metadata is read here, alongside the launcher's system icon lookup.
    @MainActor public static func launcherFileType(filePath: String) -> String? {
        let url = URL(fileURLWithPath: filePath)
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
        let type = values?.contentType
        if values?.isDirectory == true {
            return (type ?? .folder).localizedDescription
        }
        let ext = url.pathExtension
        if !ext.isEmpty { return ext.uppercased() }
        return type?.localizedDescription
    }

    /// Seed the same small, decoded artwork cache used by visible result rows.
    public static func prewarmLauncherIcons(filePaths: [String]) {
        Task.detached(priority: .utility) {
            for path in filePaths {
                guard !Task.isCancelled else { return }
                _ = await loadLauncherPresentation(for: .file(path: path))
            }
        }
    }

    /// Resolve the actual app artwork for each configurable data source.
    @MainActor public static func dataSourceApplicationIcon(_ source: DataSourceID) -> NSImage? {
        let bundleID: String
        switch source {
        case .calendar: bundleID = "com.apple.iCal"
        case .reminders: bundleID = "com.apple.reminders"
        case .notes: bundleID = "com.apple.Notes"
        case .contacts: bundleID = "com.apple.AddressBook"
        case .chrome: bundleID = "com.google.Chrome"
        case .shortcuts: bundleID = "com.apple.shortcuts"
        case .messages: bundleID = "com.apple.MobileSMS"
        case .maps: bundleID = "com.apple.Maps"
        case .terminal: bundleID = "com.apple.Terminal"
        case .clipboard, .plugins, .web, .snippets, .quicklinks, .windowManagement, .systemActions, .notepad: return nil
        case .memory, .askySettings, .conversations, .launcher: return launcherIcon(filePath: Bundle.main.bundlePath)
        }
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return launcherIcon(filePath: application.path)
    }
}
