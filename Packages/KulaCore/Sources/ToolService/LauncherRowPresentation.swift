import AppKit
import UniformTypeIdentifiers

/// Only display resources are cached here, never search hits or file availability.
public enum LauncherArtworkRequest: Hashable, Sendable {
    case file(path: String, includeType: Bool = false)
    case application(bundleID: String)
    case browser(URL)
    case defaultAppForFile(path: String)
    case defaultAppForURL(URL)
    case systemSetting(SystemSettingID)
    case privacyGraphic(PrivacyGraphic)

    fileprivate var cacheKey: NSString {
        switch self {
        case .file(let path, let includeType): "file:\(includeType):\(path)" as NSString
        case .application(let bundleID): "app:\(bundleID)" as NSString
        case .defaultAppForFile(let path): "handler:file:\(path)" as NSString
        case .defaultAppForURL(let url): "handler:url:\(url.scheme?.lowercased() ?? url.absoluteString)" as NSString
        case .browser(let url): "browser:\(url.scheme ?? "")" as NSString
        case .systemSetting(let id): "system-setting:\(id.rawValue)" as NSString
        case .privacyGraphic(let graphic): graphic.rawValue as NSString
        }
    }
}

/// The bitmap is fully drawn on the worker and never mutated after publication.
public struct LauncherRowPresentation: @unchecked Sendable {
    public let icon: NSImage?
    public let fileType: String?
}

private final class PresentationEntry {
    let value: LauncherRowPresentation
    let created = ContinuousClock.now
    init(_ value: LauncherRowPresentation) { self.value = value }
}

/// NSCache supports concurrent access; entries and their rasterized images are immutable.
private final class PresentationCache: @unchecked Sendable {
    static let shared = PresentationCache()
    let entries: NSCache<NSString, PresentationEntry> = {
        let cache = NSCache<NSString, PresentationEntry>()
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    func store(_ value: LauncherRowPresentation, for request: LauncherArtworkRequest) {
        entries.setObject(PresentationEntry(value), forKey: request.cacheKey,
                          cost: ToolService.artworkCost(of: value.icon))
    }

    func value(for request: LauncherArtworkRequest) -> LauncherRowPresentation? {
        guard let entry = entries.object(forKey: request.cacheKey) else { return nil }
        let ttl: Duration
        switch request {
        case .application, .browser, .defaultAppForURL, .systemSetting, .privacyGraphic:
            ttl = .seconds(300)
        case .file(let path, _) where path.hasSuffix(".app"):
            ttl = .seconds(300)
        case .file, .defaultAppForFile:
            ttl = .seconds(5)
        }
        guard entry.created.duration(to: .now) < ttl else { return nil }
        return entry.value
    }
}

/// Serialize cold system lookups rather than starting one blocking operation per row.
private actor LauncherArtworkWorker {
    static let shared = LauncherArtworkWorker()

    func load(_ request: LauncherArtworkRequest) -> LauncherRowPresentation? {
        guard !Task.isCancelled else { return nil }
        if let warm = PresentationCache.shared.value(for: request) { return warm }
        let value = autoreleasepool {
            let path: String?
            var type: String?
            switch request {
            case .file(let filePath, let includeType):
                path = filePath
                if includeType {
                    let url = URL(fileURLWithPath: filePath)
                    let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
                    type = values?.isDirectory == true
                        ? (values?.contentType ?? .folder).localizedDescription
                        : (!url.pathExtension.isEmpty ? url.pathExtension.uppercased() : values?.contentType?.localizedDescription)
                }
            case .application(let bundleID):
                path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
            case .defaultAppForFile(let filePath):
                // A per-file Open With override takes precedence over the extension.
                let file = URL(fileURLWithPath: filePath)
                path = NSWorkspace.shared.urlForApplication(toOpen: file)?.path ?? filePath
            case .defaultAppForURL(let url):
                guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else {
                    let icon = ToolService.rasterizedIconIfPossible(NSWorkspace.shared.icon(for: .applicationBundle),
                                                                    pixelSize: ToolService.launcherArtworkPixels)
                    return LauncherRowPresentation(icon: icon, fileType: nil)
                }
                path = handler.path
            case .browser(let url):
                path = NSWorkspace.shared.urlForApplication(toOpen: url)?.path
            case .systemSetting(let id):
                return LauncherRowPresentation(icon: SystemSettingArtwork.icon(for: id), fileType: nil)
            case .privacyGraphic(let graphic):
                return LauncherRowPresentation(icon: SystemSettingArtwork.registeredIcon(graphic.rawValue), fileType: nil)
            }
            return LauncherRowPresentation(icon: path.flatMap(Self.bitmap), fileType: type)
        }
        guard !Task.isCancelled else { return nil }
        PresentationCache.shared.store(value, for: request)
        return value
    }

    // Keep alert-size images out of the small, heavily reused row cache.
    func alertArtwork(_ request: LauncherArtworkRequest) -> LauncherRowPresentation? {
        guard !Task.isCancelled else { return nil }
        let pixels = 128
        let icon: NSImage?
        switch request {
        case .systemSetting(let id):
            icon = SystemSettingArtwork.icon(for: id, pixels: pixels)
        case .privacyGraphic(let graphic):
            icon = SystemSettingArtwork.registeredIcon(graphic.rawValue, pixels: pixels)
        case .application(let bundleID):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            icon = ToolService.rasterizedIconIfPossible(NSWorkspace.shared.icon(forFile: url.path), pixelSize: pixels)
        default: return nil
        }
        return LauncherRowPresentation(icon: icon, fileType: nil)
    }

    private static func bitmap(for path: String) -> NSImage? {
        ToolService.rasterizedIconIfPossible(NSWorkspace.shared.icon(forFile: path),
                                             pixelSize: ToolService.launcherArtworkPixels)
    }
}

extension ToolService {
    /// Cache-only: safe to call while SwiftUI constructs a row, with no system reads.
    public static func cachedLauncherPresentation(for request: LauncherArtworkRequest) -> LauncherRowPresentation? {
        PresentationCache.shared.value(for: request)
    }

    /// Synchronous insert for main-actor callers that must answer without awaiting the worker.
    static func storeLauncherPresentation(_ value: LauncherRowPresentation, for request: LauncherArtworkRequest) {
        PresentationCache.shared.store(value, for: request)
    }

    public static func loadAlertArtwork(for request: LauncherArtworkRequest) async -> LauncherRowPresentation? {
        await LauncherArtworkWorker.shared.alertArtwork(request)
    }

    public static func loadLauncherPresentation(for request: LauncherArtworkRequest) async -> LauncherRowPresentation? {
        await LauncherArtworkWorker.shared.load(request)
    }

    public static func purgeLauncherPresentationCache() {
        PresentationCache.shared.entries.removeAllObjects()
    }
}
