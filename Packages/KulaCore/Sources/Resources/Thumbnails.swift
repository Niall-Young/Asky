import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// Image I/O thumbnailing straight from the source file at display size (no full decode first),
/// with an accounted LRU cache and at most `Budgets.decodeConcurrency` concurrent decodes.
public final class ThumbnailService: Sendable {
    public struct Thumbnail: @unchecked Sendable {
        public let image: CGImage
        public var cost: Int { image.bytesPerRow * image.height }
    }

    /// Longest edge at or below which a bitmap stays in the warm row cache; larger bitmaps
    /// live in `previewCache` so closing a window can drop multi-MB previews immediately.
    public static let rowMaxPixelThreshold = 160

    public let cache: CostLRUCache<String, Thumbnail>
    public let previewCache: CostLRUCache<String, Thumbnail>
    private let limiter: ConcurrencyLimiter

    public init(budget: Int = Budgets.imageCacheBytes, concurrency: Int = Budgets.decodeConcurrency) {
        let rowBudget = min(budget, 8 * 1024 * 1024)
        let previewBudget = min(budget, 8 * 1024 * 1024)
        cache = CostLRUCache(name: "thumbnails-row", costLimit: rowBudget)
        previewCache = CostLRUCache(name: "thumbnails-preview", costLimit: previewBudget)
        limiter = ConcurrencyLimiter(limit: concurrency)
    }

    private func tier(for maxPixelSize: Int) -> CostLRUCache<String, Thumbnail> {
        maxPixelSize <= Self.rowMaxPixelThreshold ? cache : previewCache
    }

    private static func cacheKey(for url: URL, maxPixelSize: Int) -> String {
        "\(url.path)#\(maxPixelSize)"
    }

    public func cachedThumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        tier(for: maxPixelSize).value(for: Self.cacheKey(for: url, maxPixelSize: maxPixelSize))?.image
    }

    public func thumbnail(for url: URL, maxPixelSize: Int) async -> CGImage? {
        let key = Self.cacheKey(for: url, maxPixelSize: maxPixelSize)
        let target = tier(for: maxPixelSize)
        if let hit = target.value(for: key) { return hit.image }
        let image: CGImage? = await limiter.withPermit {
            if Task.isCancelled { return nil }
            if let hit = target.value(for: key) { return hit.image }
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Self.decode(url: url, maxPixelSize: maxPixelSize))
                }
            }
        }
        guard let image, !Task.isCancelled else { return nil }
        let t = Thumbnail(image: image)
        target.insert(t, for: key, cost: t.cost)
        return image
    }

    public func purgePreviews() {
        previewCache.removeAll()
    }

    public func purgeAll() {
        previewCache.removeAll()
        cache.removeAll()
    }

    public static func decode(url: URL, maxPixelSize: Int) -> CGImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts) else { return nil }
        let opts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts)
    }

    /// Writes a PNG thumbnail file (used for clipboard history rows).
    public static func writeThumbnail(from source: URL, to dest: URL, maxPixelSize: Int) -> Bool {
        guard let img = decode(url: source, maxPixelSize: maxPixelSize),
              let d = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(d, img, nil)
        return CGImageDestinationFinalize(d)
    }
}

/// Dispatches memory-pressure events; observers trim rebuildable caches and lower concurrency.
public final class MemoryPressureMonitor: Sendable {
    private let source: DispatchSourceMemoryPressure

    public init(handler: @escaping @Sendable (_ critical: Bool) -> Void) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        let s = source
        source.setEventHandler { handler(s.data.contains(.critical)) }
        source.activate()
    }

    deinit { source.cancel() }
}
