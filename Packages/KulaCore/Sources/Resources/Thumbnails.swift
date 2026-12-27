import Foundation
import os
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// Image I/O thumbnailing straight from the source file at display size (no full decode first),
/// with an accounted LRU cache and at most `Budgets.decodeConcurrency` concurrent decodes.
public final class ThumbnailService: Sendable {
    public struct Thumbnail: @unchecked Sendable {
        public let image: CGImage
        fileprivate let source: FileVersion
        public var cost: Int { image.bytesPerRow * image.height }
    }

    /// Longest edge at or below which a bitmap stays in the warm row cache; larger bitmaps
    /// live in `previewCache` so closing a window can drop multi-MB previews immediately.
    public static let rowMaxPixelThreshold = 160

    public let cache: CostLRUCache<String, Thumbnail>
    public let previewCache: CostLRUCache<String, Thumbnail>
    private let limiter: ConcurrencyLimiter
    private let generation = OSAllocatedUnfairLock(initialState: UInt64(0))

    fileprivate struct FileVersion: Equatable, Sendable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.isFileURL, fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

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
        let requested = generation.withLock { $0 }
        // Synchronous lookups supply an immediate first frame only. Revalidate
        // file identity on the decode queue, even for a warm image.
        let result: Thumbnail? = try? await limiter.withCancellablePermit {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let version = FileVersion(url) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    if let hit = target.value(for: key), hit.source == version {
                        continuation.resume(returning: hit)
                        return
                    }
                    guard let image = Self.decode(url: url, maxPixelSize: maxPixelSize),
                          FileVersion(url) == version else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: Thumbnail(image: image, source: version))
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        // A decode finishing after the panel closes must not refill a purged tier.
        generation.withLock { current in
            guard current == requested else { return }
            if let result { target.insert(result, for: key, cost: result.cost) }
            else { target.remove(key) }
        }
        return result?.image
    }

    public func purgePreviews() {
        generation.withLock {
            $0 &+= 1
            previewCache.removeAll()
        }
    }

    public func purgeAll() {
        generation.withLock {
            $0 &+= 1
            previewCache.removeAll()
            cache.removeAll()
        }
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
