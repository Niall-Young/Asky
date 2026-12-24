import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Markdown image reads belong to the native ToolService module, never the agent or UI.
public actor ChatImageService {
    public struct ImageDimensions: Sendable, Equatable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    private struct CachedImage: Sendable {
        let data: Data
        let dimensions: ImageDimensions
        let displayDimensions: ImageDimensions
    }

    private enum IllustrationOutcome: Sendable, Equatable {
        case accepted(displayDimensions: ImageDimensions)
        case rejected
    }

    private struct DimensionSnapshot: Sendable {
        var outcomes: [URL: IllustrationOutcome] = [:]
        var order: [URL] = []
    }

    private struct ImageFlight {
        let task: Task<CachedImage, Error>
        var waiters: [UUID: CheckedContinuation<CachedImage, Error>]
    }

    public static let shared = ChatImageService()
    private let session: URLSession
    private let ownsSession: Bool
    private let policy: PublicFetchPolicy
    private let transfer: any PublicFetchTransferring
    private var cache: [URL: CachedImage] = [:]
    private var order: [URL] = []
    private var cacheBytes = 0
    private var inFlight: [URL: ImageFlight] = [:]
    private let dimensionSnapshot = OSAllocatedUnfairLock(initialState: DimensionSnapshot())
    private let dimensionCacheLimit: Int
    private static let downloadLimit = 10 * 1024 * 1024
    private static let cacheLimit = 32 * 1024 * 1024
    public static let defaultDimensionCacheLimit = 512
    private static let minIllustrationShortSide = 120
    private static let minIllustrationLongSide = 180
    private static let minIllustrationArea = 28_000
    private static let maxIllustrationAspectRatio = 3.2

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        // Image URLs come from untrusted pages, so the connection itself must reach approved addresses only.
        configuration.protocolClasses = [PinnedPublicFetchProtocol.self]
        session = URLSession(configuration: configuration, delegate: PublicPageRedirects(policy: .shared), delegateQueue: nil)
        ownsSession = true
        policy = .shared
        transfer = SystemFetchTransfer()
        dimensionCacheLimit = Self.defaultDimensionCacheLimit
    }

    init(session: URLSession, policy: PublicFetchPolicy = .shared,
         transfer: any PublicFetchTransferring = SystemFetchTransfer(),
         dimensionCacheLimit: Int = ChatImageService.defaultDimensionCacheLimit) {
        self.session = session
        ownsSession = false
        self.policy = policy
        self.transfer = transfer
        self.dimensionCacheLimit = max(1, dimensionCacheLimit)
    }

    deinit {
        if ownsSession { session.invalidateAndCancel() }
    }

    public static func supports(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
            && url.user == nil && url.password == nil
    }

    /// Reject UI icons, tiny thumbnails, tracking pixels, and ultra-thin strips/banners
    /// regardless of misleading URL parameters (e.g. `_W_2048_1536` on a 32x32 arrow icon).
    public static func isAcceptableIllustration(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        let shortSide = min(width, height)
        let longSide = max(width, height)
        guard shortSide >= minIllustrationShortSide, longSide >= minIllustrationLongSide else { return false }
        guard Int64(width) * Int64(height) >= Int64(minIllustrationArea) else { return false }
        return Double(longSide) <= Double(shortSide) * maxIllustrationAspectRatio
    }

    /// Synchronous lock-protected lookup of verified thumbnail display dimensions for zero-jitter first-frame layout.
    public nonisolated func cachedIllustrationDisplayDimensions(for url: URL) -> ImageDimensions? {
        dimensionSnapshot.withLock { state in
            guard case .accepted(let dims) = state.outcomes[url] else { return nil }
            return dims
        }
    }

    /// True once an image URL was decoded and conclusively failed the illustration dimension gate.
    public nonisolated func hasRejectedIllustration(for url: URL) -> Bool {
        dimensionSnapshot.withLock { state in
            state.outcomes[url] == .rejected
        }
    }

    /// Releases cached thumbnail PNG bytes under memory pressure while retaining lightweight display dimensions.
    public func purgeDataCache() {
        cache.removeAll()
        order.removeAll()
        cacheBytes = 0
    }

    public var cachedDataByteCount: Int {
        cacheBytes
    }

    /// Seeds in-memory image bytes through the real thumbnail & dimension pipeline (used by deterministic UI regressions).
    @discardableResult
    public func seedImageData(_ data: Data, for url: URL) throws -> ImageDimensions {
        guard Self.supports(url) else { throw URLError(.unsupportedURL) }
        let decoded = try Self.thumbnailWithDimensions(data)
        storeCachedImage(decoded, for: url)
        return decoded.displayDimensions
    }

    private nonisolated func recordDimensionOutcome(for url: URL, cached: CachedImage) {
        let outcome: IllustrationOutcome = Self.isAcceptableIllustration(
            width: cached.dimensions.width,
            height: cached.dimensions.height
        ) ? .accepted(displayDimensions: cached.displayDimensions) : .rejected
        let cap = dimensionCacheLimit
        dimensionSnapshot.withLock { state in
            if let existingIndex = state.order.firstIndex(of: url) {
                state.order.remove(at: existingIndex)
            }
            state.outcomes[url] = outcome
            state.order.append(url)
            while state.order.count > cap {
                let oldest = state.order.removeFirst()
                state.outcomes.removeValue(forKey: oldest)
            }
        }
    }

    private func storeCachedImage(_ decoded: CachedImage, for url: URL) {
        recordDimensionOutcome(for: url, cached: decoded)
        if let existing = cache.removeValue(forKey: url) {
            cacheBytes -= existing.data.count
            if let idx = order.firstIndex(of: url) {
                order.remove(at: idx)
            }
        }
        while cacheBytes + decoded.data.count > Self.cacheLimit, !order.isEmpty {
            let oldest = order.removeFirst()
            cacheBytes -= cache.removeValue(forKey: oldest)?.data.count ?? 0
        }
        if decoded.data.count <= Self.cacheLimit {
            cache[url] = decoded
            order.append(url)
            cacheBytes += decoded.data.count
        }
    }

    public func imageData(from url: URL) async throws -> Data {
        try await loadCachedImage(from: url).data
    }

    /// Decode an illustration, warm the thumbnail cache, and enforce minimum illustration pixel dimensions.
    public func illustrationDimensions(from url: URL) async throws -> ImageDimensions {
        let cached = try await loadCachedImage(from: url)
        guard Self.isAcceptableIllustration(width: cached.dimensions.width, height: cached.dimensions.height) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return cached.dimensions
    }

    private func loadCachedImage(from url: URL) async throws -> CachedImage {
        try Task.checkCancellation()
        guard Self.supports(url) else { throw URLError(.unsupportedURL) }
        if let existing = cache[url] {
            if order.last != url, let idx = order.firstIndex(of: url) {
                order.remove(at: idx)
                order.append(url)
            }
            recordDimensionOutcome(for: url, cached: existing)
            return existing
        }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CachedImage, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if inFlight[url] != nil {
                    inFlight[url]?.waiters[waiterID] = continuation
                    return
                }
                let task = Task<CachedImage, Error> {
                    let data = try await self.remoteData(from: url)
                    return try Self.thumbnailWithDimensions(data)
                }
                inFlight[url] = ImageFlight(task: task, waiters: [waiterID: continuation])
                Task {
                    let outcome: Result<CachedImage, Error>
                    do { outcome = .success(try await task.value) }
                    catch { outcome = .failure(error) }
                    self.finishImageFlight(for: url, outcome: outcome)
                }
            }
        } onCancel: {
            Task { await self.cancelImageWaiter(for: url, waiterID: waiterID) }
        }
    }

    private func cancelImageWaiter(for url: URL, waiterID: UUID) {
        guard let continuation = inFlight[url]?.waiters.removeValue(forKey: waiterID) else { return }
        continuation.resume(throwing: CancellationError())
        if inFlight[url]?.waiters.isEmpty == true {
            inFlight.removeValue(forKey: url)?.task.cancel()
        }
    }

    private func finishImageFlight(for url: URL, outcome: Result<CachedImage, Error>) {
        guard let flight = inFlight.removeValue(forKey: url) else { return }
        let resolved: Result<CachedImage, Error>
        switch outcome {
        case .success(let decoded):
            if let existing = cache[url] {
                recordDimensionOutcome(for: url, cached: existing)
                resolved = .success(existing)
            } else {
                storeCachedImage(decoded, for: url)
                resolved = .success(decoded)
            }
        case .failure(let error):
            resolved = .failure(error)
        }
        for continuation in flight.waiters.values {
            continuation.resume(with: resolved)
        }
    }

    /// Verify every selected illustration before publication and warm the UI's thumbnail cache.
    /// Rejects broken URLs, non-images, tiny icons, and ultra-thin strips within a five-second budget.
    public func availableImages(_ urls: [URL]) async throws -> Set<URL> {
        let probed = await probeIllustrations(urls, budget: .seconds(5), maxConcurrent: 3)
        try Task.checkCancellation()
        return Set(probed.compactMap { url, dimensions in
            dimensions != nil ? url : nil
        })
    }

    /// Probe candidate illustration URLs concurrently within a tight budget.
    /// Map values distinguish:
    /// - `.some(dimensions)`: verified acceptable illustration (cached for instant UI display)
    /// - `.some(nil)`: conclusively failed download/decode or failed illustration dimension gate
    /// - missing key: timed out before completion
    public func probeIllustrations(_ urls: [URL], budget: Duration = .milliseconds(2500),
                                   maxConcurrent: Int = 4) async -> [URL: ImageDimensions?] {
        let candidates = Array(Set(urls)).sorted { $0.absoluteString < $1.absoluteString }
        guard !candidates.isEmpty else { return [:] }
        let concurrency = max(1, min(maxConcurrent, candidates.count))
        return await withTaskGroup(of: (URL?, ImageDimensions?).self) { group in
            group.addTask {
                try? await Task.sleep(for: budget)
                return (nil, nil)
            }
            func enqueue(_ url: URL) {
                group.addTask {
                    do { return (url, try await self.illustrationDimensions(from: url)) }
                    catch { return (url, nil) }
                }
            }
            for url in candidates.prefix(concurrency) { enqueue(url) }
            var next = concurrency, completed = 0
            var results: [URL: ImageDimensions?] = [:]
            for await (url, dimensions) in group {
                guard let url else { group.cancelAll(); break }
                completed += 1
                results[url] = dimensions
                if completed == candidates.count { group.cancelAll(); break }
                if next < candidates.count { enqueue(candidates[next]); next += 1 }
            }
            return results
        }
    }

    /// The explicit download action saves the original image, not the display thumbnail.
    public func download(from url: URL) async throws -> URL {
        let data = try await remoteData(from: url)
        let directory = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        return try Self.saveImage(data, source: url, directory: directory)
    }

    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let weiboImageDomains = ["sinaimg.cn", "sinaimg.com", "weibocdn.com"]
    private static let wechatImageDomains = ["mmbiz.qpic.cn", "mmbiz.qlogo.cn"]

    /// Sina/Weibo and WeChat Official Account image CDNs enforce anti-hotlink Referer checks
    /// (HTTP 403 or placeholder image without the platform Referer).
    /// Keep other image hosts referer-free so unrelated requests never leak origin context.
    static func refererHeader(for url: URL) -> String? {
        guard let rawHost = url.host?.lowercased() else { return nil }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if Self.weiboImageDomains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            return "https://weibo.com/"
        }
        if Self.wechatImageDomains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            return "https://mp.weixin.qq.com/"
        }
        return nil
    }

    private func remoteData(from url: URL) async throws -> Data {
        guard Self.supports(url) else { throw URLError(.unsupportedURL) }
        // Image URLs come from untrusted page content, so the first request is gated exactly like
        // every redirect hop, immediately before the connection attempt.
        try policy.validate(url)
        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8", forHTTPHeaderField: "Accept")
        if let referer = Self.refererHeader(for: url) {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        request = request.stamped(PublicFetchStamp(policy: policy, transfer: transfer,
                                                   maxBodyBytes: Self.downloadLimit, timeout: .seconds(30)))
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              let finalURL = response.url, policy.allows(finalURL) else { throw URLError(.badServerResponse) }
        guard response.expectedContentLength <= Self.downloadLimit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < Self.downloadLimit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    static func saveImage(_ data: Data, source url: URL, directory: URL) throws -> URL {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(image),
              let type = UTType(identifier as String), type.conforms(to: .image),
              let fileExtension = type.preferredFilenameExtension else { throw CocoaError(.fileReadCorruptFile) }
        var name = url.deletingPathExtension().lastPathComponent
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != ":" && $0 != "/" }.prefix(120))
        if name.isEmpty || name == "." || name == ".." { name = "Asky-image" }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for suffix in 0..<10000 {
            let filename = name + (suffix == 0 ? "" : " (\(suffix))") + "." + fileExtension
            let destination = directory.appendingPathComponent(filename)
            do {
                try data.write(to: destination, options: .withoutOverwriting)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func thumbnail(_ data: Data) throws -> Data {
        try thumbnailWithDimensions(data).data
    }

    private static let maxSourceSidePixels = 16_384
    private static let maxSourceTotalPixels = 64_000_000

    private static func thumbnailWithDimensions(_ data: Data) throws -> CachedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let headerDimensions = sourceDimensions(from: source)
        if let dims = headerDimensions {
            guard dims.width <= maxSourceSidePixels,
                  dims.height <= maxSourceSidePixels,
                  Int64(dims.width) * Int64(dims.height) <= Int64(maxSourceTotalPixels) else {
                throw CocoaError(.fileReadTooLarge)
            }
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let displayDimensions = ImageDimensions(width: image.width, height: image.height)
        guard displayDimensions.width <= maxSourceSidePixels,
              displayDimensions.height <= maxSourceSidePixels else {
            throw CocoaError(.fileReadTooLarge)
        }
        let dimensions = headerDimensions ?? displayDimensions
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileReadCorruptFile) }
        return CachedImage(data: output as Data, dimensions: dimensions, displayDimensions: displayDimensions)
    }

    private static func sourceDimensions(from source: CGImageSource) -> ImageDimensions? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0, rawHeight > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) {
            return ImageDimensions(width: rawHeight, height: rawWidth)
        }
        return ImageDimensions(width: rawWidth, height: rawHeight)
    }
}
