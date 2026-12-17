import AppKit
import Contracts
import UniformTypeIdentifiers

extension ToolService {
    @MainActor public static func pluginApplicationIcon(repository: String) -> NSImage? {
        let bundleID: String
        switch repository.lowercased() {
        case "https://github.com/niall-young/asky-plugin-orca": bundleID = "com.stablyai.orca"
        case "https://github.com/niall-young/asky-plugin-lark": bundleID = "com.bytedance.macos.feishu"
        default: return nil
        }
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return launcherIcon(filePath: application.path)
    }

    private static let launcherIconPixels = 96

    @MainActor private static let launcherIcons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()

    /// Rasterizes a multi-representation system icon to a single bounded bitmap so
    /// caches never retain 512px/1024px ICNS representations in memory.
    public nonisolated static func rasterizedIcon(_ source: NSImage, pixelSize: Int) -> NSImage {
        autoreleasepool {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelSize, pixelsHigh: pixelSize,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { return source }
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
        launcherIcons.removeAllObjects()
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
    @MainActor public static func launcherIcon(filePath: String) -> NSImage {
        if let cached = launcherIcons.object(forKey: filePath as NSString) { return cached }
        let icon = rasterizedIcon(NSWorkspace.shared.icon(forFile: filePath), pixelSize: launcherIconPixels)
        launcherIcons.setObject(icon, forKey: filePath as NSString,
                                cost: launcherIconPixels * launcherIconPixels * 4)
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
        case .clipboard, .plugins, .web, .snippets, .quicklinks, .windowManagement, .systemActions: return nil
        case .memory, .askySettings: return launcherIcon(filePath: Bundle.main.bundlePath)
        }
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return launcherIcon(filePath: application.path)
    }
}
