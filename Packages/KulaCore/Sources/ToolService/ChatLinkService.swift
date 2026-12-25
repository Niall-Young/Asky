import Contracts
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Bounded source metadata and origin favicon reads for native chat.
public actor ChatLinkService {
    public enum SocialPlatform: String, Sendable, Equatable {
        case x
        case weibo
        case xiaohongshu
    }

    public struct PostPreview: Sendable, Equatable {
        public var platform: SocialPlatform?
        public var authorName: String?
        public var authorHandle: String?
        public var authorAvatar: URL?
        public var isVerified: Bool
        public var badgeURL: URL?
        public var text: String
        /// When true (e.g., X posts/threads, Weibo posts), render this miniature post card
        /// even if the page also exposes an og:image (such as a linked YouTube thumbnail or screenshot).
        /// When false (e.g., Xiaohongshu photo notes, X Articles), prefer a real og:image cover
        /// when available and fall back to this stage when no suitable cover image exists.
        public var prefersOverCoverImage: Bool

        public init(platform: SocialPlatform? = nil, authorName: String? = nil,
                    authorHandle: String? = nil, authorAvatar: URL? = nil,
                    isVerified: Bool = false, badgeURL: URL? = nil,
                    text: String, prefersOverCoverImage: Bool = false) {
            self.platform = platform
            self.authorName = authorName
            self.authorHandle = authorHandle
            self.authorAvatar = authorAvatar
            self.isVerified = isVerified
            self.badgeURL = badgeURL
            self.text = text
            self.prefersOverCoverImage = prefersOverCoverImage
        }
    }

    public struct Preview: Sendable, Equatable {
        public var title: String?
        public var description: String?
        public var siteName: String?
        public var publishedAt: String?
        /// Social cover image (og:image / twitter:image / JSON-LD image) used by link preview cards.
        public var image: URL?
        public var favicon: Data?
        /// Structured social post or content snippet rendered as an inset preview stage.
        public var post: PostPreview?
        public init(title: String? = nil, description: String? = nil, siteName: String? = nil,
                    publishedAt: String? = nil, image: URL? = nil, favicon: Data? = nil,
                    post: PostPreview? = nil) {
            self.title = title
            self.description = description
            self.siteName = siteName
            self.publishedAt = publishedAt
            self.image = image
            self.favicon = favicon
            self.post = post
        }
    }

    private struct SnapshotState {
        var previews: [URL: Preview] = [:]
        var previewOrder: [URL] = []
        var completed: Set<URL> = []
        var completedOrder: [URL] = []
        var favicons: [URL: Data] = [:]
        var faviconOrder: [URL] = []
        var missingFavicons: Set<URL> = []
        var missingFaviconOrder: [URL] = []
    }

    public static let shared = ChatLinkService()

    private static let maxPreviewCache = 256
    private static let maxFaviconCache = 128
    private static let maxHeadBytes = 256 * 1024
    /// Structured social JSON responses (notably Weibo `m.weibo.cn/statuses/show` for celebrity accounts
    /// with embedded `star_page` payloads) regularly exceed 350 KB; keep JSON bounded at 2 MB.
    private static let maxJSONBytes = 2 * 1024 * 1024
    private static let maxFaviconBytes = 256 * 1024
    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let htmlAccept = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    private static let acceptLanguage = "zh-CN,zh;q=0.9,en;q=0.8"

    private let snapshot = OSAllocatedUnfairLock(initialState: SnapshotState())
    /// Answers an origin icon from a local source (a browser's own favicon database) without any network.
    public typealias LocalIconProvider = @Sendable (URL) -> Data?
    private let localIconProvider = OSAllocatedUnfairLock<LocalIconProvider?>(initialState: nil)
    private let session: URLSession
    private let streamDelegate: LinkStreamDelegate
    private let policy: PublicFetchPolicy
    private let transfer: any PublicFetchTransferring
    private struct PreviewWaiter {
        let continuation: CheckedContinuation<Preview, Error>
        let onUpdate: (@Sendable (Preview) -> Void)?
    }
    private struct PreviewFlight {
        let task: Task<Void, Never>
        var waiters: [UUID: PreviewWaiter]
    }
    private var requests: [URL: PreviewFlight] = [:]
    private var faviconTasks: [URL: Task<Data?, Never>] = [:]

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        // Appended last so an existing fixture protocol still wins; production has no other protocol.
        configuration.protocolClasses = [PinnedPublicFetchProtocol.self]
        let delegate = LinkStreamDelegate(policy: .shared)
        self.streamDelegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.policy = .shared
        self.transfer = SystemFetchTransfer()
    }

    init(configuration: URLSessionConfiguration, policy: PublicFetchPolicy = .shared,
         transfer: any PublicFetchTransferring = SystemFetchTransfer()) {
        configuration.protocolClasses = (configuration.protocolClasses ?? []) + [PinnedPublicFetchProtocol.self]
        let delegate = LinkStreamDelegate(policy: policy)
        self.streamDelegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.policy = policy
        self.transfer = transfer
    }

    deinit { session.invalidateAndCancel() }

    // MARK: - Synchronous Cache & Seeding

    /// Instant thread-safe lookup for zero-flash UI rendering.
    public nonisolated func cachedPreview(for url: URL) -> Preview? {
        guard ChatImageService.supports(url) else { return nil }
        let origin = Self.origin(of: url)
        return snapshot.withLock { state in
            let favicon = origin.flatMap { state.favicons[$0] }
            if var preview = state.previews[url] {
                if preview.favicon == nil { preview.favicon = favicon }
                return preview
            }
            if let favicon {
                return Preview(favicon: favicon)
            }
            return nil
        }
    }

    /// True once a network lookup has already completed for this URL.
    public nonisolated func hasCompletedLookup(for url: URL) -> Bool {
        snapshot.withLock { $0.completed.contains(url) }
    }

    /// Instant thread-safe origin favicon lookup for rows that only need a site icon.
    public nonisolated func cachedFavicon(for url: URL) -> Data? {
        guard ChatImageService.supports(url), let origin = Self.origin(of: url) else { return nil }
        return snapshot.withLock { $0.favicons[origin] }
    }

    /// How long a root icon probe may hold the page's declared icons back. A prompt
    /// /favicon.ico still wins without any page request; a hanging one no longer costs a full timeout.
    private static let faviconRootGrace = Duration.milliseconds(500)

    private enum RootIconProbe: Sendable {
        case icon(Data)
        case failed
        case pending
    }

    /// Resumes exactly once with the root probe result, or .pending when the grace window expires first.
    private final class RootIconRace: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<RootIconProbe, Never>?
        private var settled: RootIconProbe?
        private var isResolved = false

        func settle(_ probe: RootIconProbe) {
            lock.lock()
            guard !isResolved else { lock.unlock(); return }
            isResolved = true
            if let continuation {
                self.continuation = nil
                lock.unlock()
                continuation.resume(returning: probe)
            } else {
                settled = probe
                lock.unlock()
            }
        }

        func wait() async -> RootIconProbe {
            await withCheckedContinuation { continuation in
                lock.lock()
                if let settled {
                    self.settled = nil
                    lock.unlock()
                    continuation.resume(returning: settled)
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
            }
        }
    }

    /// Resolve only the origin favicon for a link without loading full page metadata.
    /// Reuses the shared origin cache, tries `/favicon.ico` first, then the page's declared
    /// `<link rel="icon">` and standard parent-domain fallbacks.
    public func favicon(for url: URL) async -> Data? {
        guard ChatImageService.supports(url), let origin = Self.origin(of: url) else { return nil }
        let existing = snapshot.withLock { state -> (Data?, Bool) in
            (state.favicons[origin], state.missingFavicons.contains(origin))
        }
        if let cached = existing.0 { return cached }
        // A browser's own icon database answers first, so a row never waits on the network for an
        // icon the browser already stored. A local miss simply continues to the network path.
        if let local = localIconProvider.withLock({ $0 })?(url) {
            snapshot.withLock { state in Self.storeFavicon(local, for: origin, in: &state) }
            notifyOrigin(origin)
            return local
        }
        if existing.1 { return nil }
        if let task = faviconTasks[origin] { return await task.value }

        let rootIconURL = origin.appendingPathComponent("favicon.ico")
        let task = Task<Data?, Never> {
            // The root probe races a short grace window: a prompt icon still costs exactly one
            // request, while a slow one no longer delays the page's declared icons.
            let race = RootIconRace()
            let rootTask = Task { await self.fetchFaviconData(from: rootIconURL) }
            Task {
                let data = await rootTask.value
                race.settle(data.map(RootIconProbe.icon) ?? .failed)
            }
            Task {
                try? await Task.sleep(for: Self.faviconRootGrace)
                race.settle(.pending)
            }
            let probe = await race.wait()
            if Task.isCancelled { return nil }
            if case .icon(let rootIcon) = probe { return rootIcon }

            if let (html, base) = try? await self.fetchHeadHTML(from: url) {
                let page = Self.parseHTML(html, base: base, fallbackURL: url)
                if !page.isBlockedInterstitial {
                    for iconURL in page.iconURLs.prefix(3) where iconURL.absoluteString != rootIconURL.absoluteString {
                        if Task.isCancelled { return nil }
                        if let data = await self.fetchFaviconData(from: iconURL) { return data }
                    }
                }
            }
            for path in Self.commonIconPaths {
                if Task.isCancelled { return nil }
                if let data = await self.fetchFaviconData(from: origin.appendingPathComponent(path)) { return data }
            }
            if let data = await self.fetchParentFavicon(for: url, excluding: origin) { return data }
            // A slow root probe keeps running: never report a miss while it may still answer.
            if case .pending = probe, let late = await rootTask.value { return late }
            return nil
        }
        faviconTasks[origin] = task
        let result = await task.value
        faviconTasks[origin] = nil

        snapshot.withLock { state in
            if let result {
                Self.storeFavicon(result, for: origin, in: &state)
            } else {
                Self.storeMissingFavicon(for: origin, in: &state)
            }
        }
        if result != nil { notifyOrigin(origin) }
        return result
    }

    /// Warm origin icons for a result list so rows can draw them from cache on first paint.
    /// Skips origins that are already cached, known-missing or in flight, and leaves the
    /// shared origin cache cap unchanged.
    public nonisolated func prefetchFavicons(for urls: [URL], limit: Int = 24, maxConcurrent: Int = 6) {
        guard limit > 0, maxConcurrent > 0 else { return }
        var seen = Set<URL>()
        var collected: [URL] = []
        for url in urls {
            guard collected.count < limit else { break }
            guard ChatImageService.supports(url), let origin = Self.origin(of: url),
                  seen.insert(origin).inserted else { continue }
            collected.append(url)
        }
        let targets = collected
        guard !targets.isEmpty else { return }
        let pending = snapshot.withLock { state in
            targets.filter { url in
                guard let origin = Self.origin(of: url) else { return false }
                return state.favicons[origin] == nil && !state.missingFavicons.contains(origin)
            }
        }
        guard !pending.isEmpty else { return }
        Task { [self] in
            await withTaskGroup(of: Void.self) { group in
                var index = 0
                while index < pending.count, index < maxConcurrent {
                    let url = pending[index]
                    group.addTask { _ = await self.favicon(for: url) }
                    index += 1
                }
                while await group.next() != nil, index < pending.count {
                    let url = pending[index]
                    group.addTask { _ = await self.favicon(for: url) }
                    index += 1
                }
            }
        }
    }

    /// Register the local icon source consulted before any network request. Passing `nil` removes it.
    public nonisolated func setLocalIconProvider(_ provider: LocalIconProvider?) {
        localIconProvider.withLock { $0 = provider }
    }

    /// Seed an origin icon resolved locally (e.g. from a browser's own favicon database).
    /// An icon that is already cached wins, so a local seed never churns a resolved icon.
    public nonisolated func seedFavicon(_ data: Data, for url: URL) {
        guard ChatImageService.supports(url), let origin = Self.origin(of: url) else { return }
        snapshot.withLock { state in
            guard state.favicons[origin] == nil else { return }
            Self.storeFavicon(data, for: origin, in: &state)
        }
    }

    /// Seed known metadata (e.g. from web_search or web_read_page) without overwriting richer HTML values.
    public nonisolated func seed(url: URL, title: String?, siteName: String? = nil, publishedAt: String? = nil,
                                 description: String? = nil, image: URL? = nil, markCompleted: Bool = false,
                                 post: PostPreview? = nil) {
        guard ChatImageService.supports(url) else { return }
        let cleanedTitle = title.flatMap { Self.cleanTitle($0, url: url) }
        let explicitSite = siteName.flatMap(Self.cleanSiteName)
        let inferredSite = explicitSite ?? cleanedTitle.flatMap { Self.inferSiteName(fromTitle: $0, url: url) }
        let cleanedDate = publishedAt.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let cleanedDesc = description.flatMap { Self.cleanDescription($0, title: cleanedTitle, url: url) }
        let validImage = image.flatMap { ChatImageService.supports($0) ? $0 : nil }
        guard cleanedTitle != nil || inferredSite != nil || cleanedDate != nil || cleanedDesc != nil
            || validImage != nil || post != nil || markCompleted else { return }
        let incoming = Preview(title: cleanedTitle, description: cleanedDesc, siteName: inferredSite,
                               publishedAt: cleanedDate, image: validImage, post: post)
        snapshot.withLock { state in
            let existing = state.previews[url]
            let merged = Preview(
                title: existing?.title ?? incoming.title,
                description: existing?.description ?? incoming.description,
                siteName: existing?.siteName ?? incoming.siteName,
                publishedAt: existing?.publishedAt ?? incoming.publishedAt,
                image: existing?.image ?? incoming.image,
                favicon: existing?.favicon,
                post: existing?.post ?? incoming.post
            )
            Self.storePreview(merged, for: url, in: &state, markCompleted: markCompleted)
        }
    }

    /// Extract and seed link previews from completed web_search / web_read_page tool outputs.
    public nonisolated func seed(fromTool tool: String, output: JSONValue?) {
        guard let output else { return }
        switch tool {
        case "web_search":
            for row in output["results"]?.arrayValue ?? [] {
                guard let rawURL = row["url"]?.stringValue, let url = URL(string: rawURL) else { continue }
                seed(url: url,
                     title: row["title"]?.stringValue,
                     siteName: row["siteName"]?.stringValue,
                     publishedAt: row["publishedAt"]?.stringValue)
            }
        case "web_read_page":
            guard let rawURL = output["url"]?.stringValue, let url = URL(string: rawURL) else { return }
            seed(url: url, title: output["title"]?.stringValue)
        default:
            break
        }
    }

    // MARK: - Async Preview & Prefetch

    public func preview(for url: URL, onUpdate: (@Sendable (Preview) -> Void)? = nil) async throws -> Preview {
        try Task.checkCancellation()
        guard ChatImageService.supports(url) else { throw URLError(.unsupportedURL) }
        if hasCompletedLookup(for: url), let cached = cachedPreview(for: url) {
            return cached
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let waiter = PreviewWaiter(continuation: continuation, onUpdate: onUpdate)
                if requests[url] != nil {
                    requests[url]?.waiters[id] = waiter
                    return
                }
                let task = Task {
                    let result: Result<Preview, Error>
                    do { result = .success(try await self.loadPreview(for: url)) }
                    catch { result = .failure(error) }
                    // The last waiter may have cancelled and a new flight may own this URL.
                    guard !Task.isCancelled, let flight = requests.removeValue(forKey: url) else { return }
                    for waiter in flight.waiters.values { waiter.continuation.resume(with: result) }
                }
                requests[url] = PreviewFlight(task: task, waiters: [id: waiter])
            }
        } onCancel: {
            Task { await self.cancelPreviewWaiter(id, for: url) }
        }
    }

    private func cancelPreviewWaiter(_ id: UUID, for url: URL) {
        guard let waiter = requests[url]?.waiters.removeValue(forKey: id) else { return }
        if requests[url]?.waiters.isEmpty == true { requests.removeValue(forKey: url)?.task.cancel() }
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func notify(_ url: URL, preview: Preview) {
        guard let flight = requests[url] else { return }
        for waiter in flight.waiters.values { waiter.onUpdate?(preview) }
    }

    private func notifyOrigin(_ origin: URL) {
        for url in requests.keys where Self.origin(of: url) == origin {
            if let current = cachedPreview(for: url) { notify(url, preview: current) }
        }
    }

    public func prefetch(_ urls: [URL], concurrency: Int = 4) async {
        let pending = urls.filter { ChatImageService.supports($0) && !hasCompletedLookup(for: $0) }
        guard !pending.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var iterator = pending.makeIterator()
            for _ in 0..<min(max(1, concurrency), pending.count) {
                if let url = iterator.next() {
                    group.addTask { _ = try? await self.preview(for: url) }
                }
            }
            for await _ in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if let next = iterator.next() {
                    group.addTask { _ = try? await self.preview(for: next) }
                }
            }
        }
    }

    private func loadPreview(for url: URL) async throws -> Preview {
        let origin = Self.origin(of: url)
        let existingFavicon = origin.flatMap { currentOrigin in
            snapshot.withLock { state -> (Data?, Bool) in
                (state.favicons[currentOrigin], state.missingFavicons.contains(currentOrigin))
            }
        }

        let needSpeculativeRootIcon = origin != nil && existingFavicon?.0 == nil && existingFavicon?.1 != true

        // Fetch HTML <head>, structured social post metadata (when applicable), and speculative
        // origin/favicon.ico in parallel to save full RTTs.
        async let htmlOutcome: (ParsedPage, URL)? = {
            guard let (html, base) = try? await self.fetchHeadHTML(from: url) else { return nil }
            return (Self.parseHTML(html, base: base, fallbackURL: url), base)
        }()

        async let socialOutcome: Preview? = {
            await self.fetchSocialPreview(for: url)
        }()

        async let speculativeRootIcon: Data? = {
            guard needSpeculativeRootIcon, let origin else { return nil }
            let rootIconURL = origin.appendingPathComponent("favicon.ico")
            let data = await self.fetchFaviconData(from: rootIconURL)
            if let data {
                self.snapshot.withLock { state in
                    Self.storeFavicon(data, for: origin, in: &state)
                }
                await self.notifyOrigin(origin)
            }
            return data
        }()

        let pageResult = await htmlOutcome
        let socialPreview = await socialOutcome
        try Task.checkCancellation()
        let pageWasBlocked = pageResult?.0.isBlockedInterstitial == true
        let htmlPreview = Self.mergeSocial(socialPreview, withHTML: pageResult?.0.preview ?? Preview())
        let discoveredIcons = pageWasBlocked ? [] : (pageResult?.0.iconURLs ?? [])

        // Publish metadata to snapshot immediately if it arrived before favicon fallback completes.
        if htmlPreview.title != nil || htmlPreview.description != nil || htmlPreview.siteName != nil
            || htmlPreview.publishedAt != nil || htmlPreview.image != nil || htmlPreview.post != nil {
            let partial = snapshot.withLock { state -> Preview in
                var merged = Self.mergeHTML(htmlPreview, onto: state.previews[url])
                if merged.favicon == nil, let origin { merged.favicon = state.favicons[origin] }
                Self.storePreview(merged, for: url, in: &state, markCompleted: false)
                return merged
            }
            notify(url, preview: partial)
        }

        let favicon: Data?
        if let cached = existingFavicon?.0 {
            favicon = cached
        } else if existingFavicon?.1 == true && discoveredIcons.isEmpty {
            favicon = nil
        } else if let origin {
            let rootData = await speculativeRootIcon
            try Task.checkCancellation()
            let faviconBase = pageWasBlocked ? url : (pageResult?.1 ?? url)
            favicon = await resolveFavicon(origin: origin, pageBase: faviconBase,
                                           discoveredIcons: discoveredIcons, speculativeRootIcon: rootData)
        } else {
            favicon = nil
        }

        try Task.checkCancellation()
        let enrichedPreview = Preview(
            title: htmlPreview.title,
            description: htmlPreview.description,
            siteName: htmlPreview.siteName,
            publishedAt: htmlPreview.publishedAt,
            image: htmlPreview.image,
            favicon: favicon,
            post: htmlPreview.post
        )

        let hasUsablePage = pageResult != nil && !pageWasBlocked
        let hadAnySourceData = hasUsablePage || socialPreview != nil || favicon != nil
        let finalPreview = snapshot.withLock { state -> Preview in
            let existing = state.previews[url]
            var merged = Self.mergeHTML(enrichedPreview, onto: existing)
            if merged.favicon == nil, let origin { merged.favicon = state.favicons[origin] }
            let hasContent = merged.title != nil || merged.description != nil || merged.siteName != nil
                || merged.publishedAt != nil || merged.image != nil || merged.favicon != nil || merged.post != nil
            if hasContent {
                // Only mark completed when we fetched a non-interstitial page or obtained meaningful metadata;
                // transient failures and visitor/login interstitials remain retryable on later hovers.
                Self.storePreview(merged, for: url, in: &state,
                                  markCompleted: hasUsablePage || socialPreview != nil || merged.title != nil || merged.post != nil)
            } else if hasUsablePage {
                // Page responded cleanly with empty metadata; avoid spinning on every hover.
                Self.markCompleted(url, in: &state)
            }
            return merged
        }

        if !hadAnySourceData && finalPreview.title == nil && finalPreview.description == nil
            && finalPreview.siteName == nil && finalPreview.image == nil && finalPreview.favicon == nil
            && finalPreview.post == nil {
            throw URLError(.badServerResponse)
        }
        return finalPreview
    }

    private func resolveFavicon(origin: URL, pageBase: URL, discoveredIcons: [URL], speculativeRootIcon: Data?) async -> Data? {
        if let cached = snapshot.withLock({ $0.favicons[origin] }) { return cached }
        if let task = faviconTasks[origin] { return await task.value }

        let task = Task<Data?, Never> {
            let rootIconURL = origin.appendingPathComponent("favicon.ico")
            // Prefer an explicit <link rel="icon"> if it points somewhere other than /favicon.ico.
            let nonRootDiscovered = discoveredIcons.filter { $0.absoluteString != rootIconURL.absoluteString }
            for iconURL in nonRootDiscovered.prefix(2) {
                if Task.isCancelled { return nil }
                if let data = await self.fetchFaviconData(from: iconURL) {
                    return data
                }
            }
            if let speculativeRootIcon {
                return speculativeRootIcon
            }
            if let data = await self.fetchParentFavicon(for: pageBase, excluding: origin) { return data }
            return nil
        }

        faviconTasks[origin] = task
        let result = await task.value
        faviconTasks[origin] = nil

        snapshot.withLock { state in
            if let result {
                Self.storeFavicon(result, for: origin, in: &state)
            } else {
                Self.storeMissingFavicon(for: origin, in: &state)
            }
        }
        if result != nil { notifyOrigin(origin) }
        return result
    }

    // MARK: - Network Readers

    /// Root icon locations browsers/iOS probe even when the page declares no `<link rel="icon">`.
    private static let commonIconPaths = ["apple-touch-icon.png", "apple-touch-icon-precomposed.png"]

    /// Resolve a favicon shared by the same registrable domain when the copied page's own origin has none.
    /// Checks the parent page's declared icons first (e.g. `apple-touch-icon`), then common root icon paths.
    private func fetchParentFavicon(for pageURL: URL, excluding origin: URL) async -> Data? {
        let excludedRoot = origin.appendingPathComponent("favicon.ico").absoluteString
        for parent in Self.parentOrigins(for: pageURL, excluding: origin) {
            if Task.isCancelled { return nil }
            if let (html, base) = try? await fetchHeadHTML(from: parent) {
                let page = Self.parseHTML(html, base: base, fallbackURL: parent)
                if !page.isBlockedInterstitial {
                    for iconURL in page.iconURLs.prefix(3) where iconURL.absoluteString != excludedRoot {
                        if Task.isCancelled { return nil }
                        if let data = await fetchFaviconData(from: iconURL) { return data }
                    }
                }
            }
            for path in Self.commonIconPaths {
                if Task.isCancelled { return nil }
                if let data = await fetchFaviconData(from: parent.appendingPathComponent(path)) { return data }
            }
            if Task.isCancelled { return nil }
            if let data = await fetchFaviconData(from: parent.appendingPathComponent("favicon.ico")) { return data }
        }
        return nil
    }

    private func fetchHeadHTML(from url: URL) async throws -> (String, URL) {
        // Link previews come from untrusted chat and tool output: gate the first request like a redirect hop.
        try policy.validate(url)
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.htmlAccept, forHTTPHeaderField: "Accept")
        request.setValue(Self.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        request = request.stamped(PublicFetchStamp(policy: policy, transfer: transfer,
                                                   maxBodyBytes: Self.maxHeadBytes, timeout: .seconds(10)))
        let (data, response) = try await streamDelegate.fetch(request: request, on: session, kind: .html(maxBytes: Self.maxHeadBytes))
        guard let base = response.url, policy.allows(base) else { throw URLError(.badServerResponse) }
        return (WebHTMLCharset.decode(data, headerCharset: response.textEncodingName), base)
    }

    private func fetchFaviconData(from url: URL) async -> Data? {
        guard ChatImageService.supports(url), policy.allows(url) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 2.5)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/png,image/webp,image/x-icon,image/vnd.microsoft.icon,image/*;q=0.8", forHTTPHeaderField: "Accept")
        request = request.stamped(PublicFetchStamp(policy: policy, transfer: transfer,
                                                   maxBodyBytes: Self.maxFaviconBytes, timeout: .seconds(4)))
        guard let (data, _) = try? await streamDelegate.fetch(request: request, on: session, kind: .image(maxBytes: Self.maxFaviconBytes)),
              !data.isEmpty else { return nil }
        return Self.faviconThumbnail(data)
    }

    private func fetchBoundedJSON(from url: URL, extraHeaders: [String: String] = [:]) async -> Data? {
        guard ChatImageService.supports(url), (try? policy.validate(url)) != nil else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json,text/plain;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(Self.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        for (field, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request = request.stamped(PublicFetchStamp(policy: policy, transfer: transfer,
                                                   maxBodyBytes: Self.maxJSONBytes, timeout: .seconds(8),
                                                   acceptsCompression: true))
        guard let (data, _) = try? await streamDelegate.fetch(request: request, on: session, kind: .json(maxBytes: Self.maxJSONBytes)),
              !data.isEmpty else { return nil }
        return data
    }

    /// Structured social post preview lookup for platforms whose `<head>` meta lacks author avatar,
    /// verification badges, or clean post body text (X/Twitter posts & threads, Weibo statuses).
    private func fetchSocialPreview(for url: URL) async -> Preview? {
        if let target = WebXClient.target(for: url) {
            return await fetchXSocialPreview(target: target)
        }
        if let statusID = Self.weiboStatusID(for: url) {
            return await fetchWeiboSocialPreview(statusID: statusID)
        }
        return nil
    }

    private func fetchXSocialPreview(target: WebXClient.Target) async -> Preview? {
        var primary: Preview?
        if let endpoint = WebXClient.syndicationURL(id: target.id),
           let data = await fetchBoundedJSON(from: endpoint) {
            primary = Self.parseXSyndicationJSON(data, fallbackHandle: target.handle, isArticlePath: target.isArticlePath)
            if primary?.post != nil { return primary }
        }
        for endpoint in WebXClient.fxStatusURLs(handle: target.handleSegment, id: target.id) {
            guard let data = await fetchBoundedJSON(from: endpoint),
                  let fx = Self.parseXFxTwitterJSON(data, fallbackHandle: target.handle, isArticlePath: target.isArticlePath) else {
                continue
            }
            let combined = Self.mergeSocial(fx, withHTML: primary ?? Preview())
            if combined.post != nil { return combined }
            if primary == nil { primary = combined }
        }
        return primary
    }

    private func fetchWeiboSocialPreview(statusID: String) async -> Preview? {
        let encodedID = statusID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? statusID
        var best: Preview?

        if let endpoint = URL(string: "https://m.weibo.cn/statuses/show?id=\(encodedID)"),
           let data = await fetchBoundedJSON(from: endpoint, extraHeaders: [
               "Referer": "https://m.weibo.cn/",
               "X-Requested-With": "XMLHttpRequest"
           ]),
           let parsed = Self.parseWeiboStatusJSON(data) {
            if parsed.post != nil { return parsed }
            best = parsed
        }

        if let ajaxEndpoint = URL(string: "https://weibo.com/ajax/statuses/show?id=\(encodedID)"),
           let data = await fetchBoundedJSON(from: ajaxEndpoint, extraHeaders: [
               "Referer": "https://weibo.com/",
               "X-Requested-With": "XMLHttpRequest"
           ]),
           let parsed = Self.parseWeiboStatusJSON(data) {
            let combined = Self.mergeWeiboFallback(parsed, onto: best)
            if combined.post != nil { return combined }
            if best == nil { best = combined }
        }

        if let extendEndpoint = URL(string: "https://m.weibo.cn/statuses/extend?id=\(encodedID)"),
           let data = await fetchBoundedJSON(from: extendEndpoint, extraHeaders: [
               "Referer": "https://m.weibo.cn/",
               "X-Requested-With": "XMLHttpRequest"
           ]),
           let parsed = Self.parseWeiboStatusJSON(data) {
            let combined = Self.mergeWeiboFallback(parsed, onto: best)
            if combined.post != nil { return combined }
            if best == nil { best = combined }
        }

        return best
    }

    private static func mergeWeiboFallback(_ fallback: Preview, onto base: Preview?) -> Preview {
        guard let base else { return fallback }
        let mergedPost: PostPreview?
        if let fallbackPost = fallback.post {
            let fallbackAuthor = fallbackPost.authorName == "微博用户" ? nil : fallbackPost.authorName
            let baseAuthor = base.post?.authorName == "微博用户" ? nil : base.post?.authorName
            let baseTitleAuthor: String? = {
                guard let title = base.title, title.hasPrefix("微博上的 ") else { return nil }
                let name = String(title.dropFirst("微博上的 ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? nil : name
            }()
            mergedPost = PostPreview(
                platform: .weibo,
                authorName: baseAuthor ?? fallbackAuthor ?? baseTitleAuthor ?? "微博用户",
                authorHandle: base.post?.authorHandle ?? fallbackPost.authorHandle,
                authorAvatar: base.post?.authorAvatar ?? fallbackPost.authorAvatar,
                isVerified: (base.post?.isVerified == true) || fallbackPost.isVerified,
                badgeURL: base.post?.badgeURL ?? fallbackPost.badgeURL,
                text: fallbackPost.text,
                prefersOverCoverImage: true
            )
        } else {
            mergedPost = base.post
        }
        return Preview(
            title: base.title ?? fallback.title,
            description: fallback.description ?? base.description,
            siteName: base.siteName ?? fallback.siteName ?? "微博",
            publishedAt: base.publishedAt ?? fallback.publishedAt,
            image: base.image ?? fallback.image,
            favicon: base.favicon ?? fallback.favicon,
            post: mergedPost
        )
    }

    // MARK: - Cache Helpers

    private static func mergeHTML(_ incoming: Preview, onto existing: Preview?) -> Preview {
        Preview(
            title: incoming.title ?? existing?.title,
            description: incoming.description ?? existing?.description,
            siteName: incoming.siteName ?? existing?.siteName,
            publishedAt: incoming.publishedAt ?? existing?.publishedAt,
            image: incoming.image ?? existing?.image,
            favicon: incoming.favicon ?? existing?.favicon,
            post: mergePost(incoming.post, onto: existing?.post)
        )
    }

    private static func mergeSocial(_ social: Preview?, withHTML html: Preview) -> Preview {
        guard let social else { return html }
        return Preview(
            title: social.title ?? html.title,
            description: social.description ?? html.description,
            siteName: social.siteName ?? html.siteName,
            publishedAt: html.publishedAt ?? social.publishedAt,
            image: social.image ?? html.image,
            favicon: html.favicon ?? social.favicon,
            post: mergePost(social.post, onto: html.post)
        )
    }

    private static func mergePost(_ incoming: PostPreview?, onto existing: PostPreview?) -> PostPreview? {
        guard let incoming else { return existing }
        guard let existing else { return incoming }
        let text = incoming.text.isEmpty ? existing.text : incoming.text
        return PostPreview(
            platform: incoming.platform ?? existing.platform,
            authorName: incoming.authorName ?? existing.authorName,
            authorHandle: incoming.authorHandle ?? existing.authorHandle,
            authorAvatar: incoming.authorAvatar ?? existing.authorAvatar,
            isVerified: incoming.isVerified || existing.isVerified,
            badgeURL: incoming.badgeURL ?? existing.badgeURL,
            text: text,
            prefersOverCoverImage: incoming.prefersOverCoverImage
        )
    }

    private static func markCompleted(_ url: URL, in state: inout SnapshotState) {
        if state.completed.insert(url).inserted {
            state.completedOrder.append(url)
        }
        while state.completedOrder.count > maxPreviewCache * 2 {
            let oldest = state.completedOrder.removeFirst()
            state.completed.remove(oldest)
        }
    }

    private static func storeMissingFavicon(for origin: URL, in state: inout SnapshotState) {
        if state.missingFavicons.insert(origin).inserted {
            state.missingFaviconOrder.append(origin)
        }
        while state.missingFaviconOrder.count > maxFaviconCache * 2 {
            let oldest = state.missingFaviconOrder.removeFirst()
            state.missingFavicons.remove(oldest)
        }
    }

    private static func storePreview(_ preview: Preview, for url: URL, in state: inout SnapshotState, markCompleted: Bool) {
        if state.previews[url] == nil { state.previewOrder.append(url) }
        state.previews[url] = preview
        if markCompleted { Self.markCompleted(url, in: &state) }
        while state.previewOrder.count > maxPreviewCache {
            let oldest = state.previewOrder.removeFirst()
            state.previews.removeValue(forKey: oldest)
            state.completed.remove(oldest)
        }
    }

    private static func storeFavicon(_ data: Data, for origin: URL, in state: inout SnapshotState) {
        if state.favicons[origin] == nil { state.faviconOrder.append(origin) }
        state.favicons[origin] = data
        state.missingFavicons.remove(origin)
        while state.faviconOrder.count > maxFaviconCache {
            let oldest = state.faviconOrder.removeFirst()
            state.favicons.removeValue(forKey: oldest)
            state.missingFavicons.remove(oldest)
        }
    }

    static func origin(of url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        components.scheme = scheme
        components.host = host
        components.path = "/"
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    /// Parent-domain origins used as favicon fallbacks (e.g. m.36kr.com -> www.36kr.com/, 36kr.com/).
    static func parentOrigins(for url: URL, excluding origin: URL) -> [URL] {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { return [] }
        let root = registrableDomain(for: host)
        guard root.contains(".") else { return [] }
        var hosts: [String] = []
        if host != "www.\(root)" { hosts.append("www.\(root)") }
        if host != root { hosts.append(root) }
        var results: [URL] = []
        for candidateHost in hosts {
            var components = URLComponents()
            components.scheme = scheme
            components.host = candidateHost
            components.path = "/"
            if let candidate = components.url, candidate.host?.lowercased() != origin.host?.lowercased(),
               !results.contains(where: { $0.host?.lowercased() == candidateHost }) {
                results.append(candidate)
            }
        }
        return results
    }

    /// Standard site-level favicon fallback for mobile/subdomains (e.g. m.36kr.com -> www.36kr.com/favicon.ico).
    static func parentFaviconCandidates(for url: URL, excluding origin: URL) -> [URL] {
        parentOrigins(for: url, excluding: origin).map { $0.appendingPathComponent("favicon.ico") }
    }

    static func registrableDomain(for host: String) -> String {
        let labels = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")).split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host }
        let multiPartTLDs: Set<String> = [
            "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
            "co.uk", "org.uk", "ac.uk", "gov.uk",
            "co.jp", "ne.jp", "or.jp", "ac.jp",
            "com.hk", "com.tw", "org.tw", "com.au", "com.sg", "co.kr", "com.br"
        ]
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if labels.count >= 3 && multiPartTLDs.contains(lastTwo) {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    // MARK: - HTML Decoding & Parsing

    struct ParsedPage {
        var preview: Preview
        var iconURLs: [URL]
        var isBlockedInterstitial: Bool = false
    }

    private static let attrRegex = try! NSRegularExpression(pattern: #"(?is)([a-z_:][a-z0-9_:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+))"#)
    private static let numericEntityRegex = try! NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#)
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)
    private static let maxMetadataScanBytes = 512 * 1024
    private static let maxSingleTagBytes = 8 * 1024

    private static let blockedSiteNames: Set<String> = [
        "title", "untitled", "document", "home", "index", "website", "web", "app", "default", "page"
    ]

    static func metadata(in html: String) -> Preview {
        parseHTML(html, base: nil, fallbackURL: nil).preview
    }

    static func parseHTML(_ html: String, base: URL?, fallbackURL: URL?) -> ParsedPage {
        if WebInterstitial.isInterstitialURL(base, original: fallbackURL) {
            return ParsedPage(preview: Preview(), iconURLs: [], isBlockedInterstitial: true)
        }
        let noComments = stripHTMLCommentsLinear(html)
        let jsonLD = WebJSONLDMetadata.extract(in: noComments)
        let cleaned = stripScriptStyleLinear(noComments)

        let metas = parseMetaTags(in: cleaned)
        let htmlTitle = extractFirstTitleLinear(in: cleaned).map(decode)
        let effectiveURL = base ?? fallbackURL

        let rawTitleCandidates: [String?] = [
            metas["og:title"],
            metas["twitter:title"],
            metas["title"],
            metas["dc.title"],
            htmlTitle,
            jsonLD.title
        ]
        let title = rawTitleCandidates.lazy.compactMap { $0 }.compactMap { cleanTitle($0, url: effectiveURL) }.first
        let sawBlockedTitle = [metas["og:title"], metas["twitter:title"], htmlTitle]
            .compactMap { $0 }
            .contains(where: WebInterstitial.isBlockedTitle)

        let rawSiteCandidates: [String?] = [
            metas["og:site_name"],
            metas["application-name"],
            jsonLD.siteName
        ]
        let explicitSite = rawSiteCandidates.lazy.compactMap { $0 }.compactMap(cleanSiteName).first
        let usableHTMLTitle = htmlTitle.flatMap { WebInterstitial.isBlockedTitle($0) ? nil : $0 }
        let siteName = explicitSite ?? (usableHTMLTitle ?? title).flatMap { inferSiteName(fromTitle: $0, url: effectiveURL) }

        let rawDateCandidates: [String?] = [
            metas["article:published_time"],
            metas["og:published_time"],
            metas["publishdate"],
            metas["pubdate"],
            metas["date"],
            metas["dc.date"],
            metas["citation_publication_date"],
            jsonLD.publishedAt
        ]
        let publishedAt = rawDateCandidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }

        let rawDescriptionCandidates: [String?] = [
            metas["og:description"],
            metas["twitter:description"],
            metas["description"],
            jsonLD.description
        ]
        let rawDescription = rawDescriptionCandidates.lazy.compactMap { $0 }
            .first { cleanDescription($0, title: title, url: effectiveURL) != nil }
        let description = rawDescription.flatMap { cleanDescription($0, title: title, url: effectiveURL) }
        let socialRawDescription = rawDescription ?? rawDescriptionCandidates.lazy.compactMap { $0 }
            .first { !cleanPostExcerpt($0).isEmpty }

        let image = firstCoverImage(in: metas, jsonLD: jsonLD, base: effectiveURL)
        let post = buildHTMLSocialPost(url: effectiveURL, title: title, rawDescription: socialRawDescription,
                                       description: description, metas: metas, jsonLD: jsonLD)
            ?? (effectiveURL.flatMap(weiboStatusID(for:)) != nil ? extractWeiboRenderDataPost(in: noComments) : nil)

        let isBlockedInterstitial = sawBlockedTitle && title == nil && description == nil && post == nil && image == nil
        let icons = isBlockedInterstitial ? [] : (base.map { extractIconURLs(in: cleaned, base: $0) } ?? [])
        return ParsedPage(preview: Preview(title: title, description: description, siteName: isBlockedInterstitial ? nil : siteName,
                                           publishedAt: publishedAt, image: image, post: post),
                          iconURLs: icons,
                          isBlockedInterstitial: isBlockedInterstitial)
    }

    /// Social cover image in the order platforms publish it: Open Graph first, then Twitter cards, itemprop, then JSON-LD.
    static func firstCoverImage(in metas: [String: String], jsonLD: WebJSONLDMetadata, base: URL?) -> URL? {
        let rawCandidates: [String?] = [
            metas["og:image"],
            metas["og:image:url"],
            metas["og:image:secure_url"],
            metas["twitter:image"],
            metas["twitter:image:src"],
            metas["image"],
            jsonLD.image
        ]
        for raw in rawCandidates.compactMap({ $0 }) {
            if let url = resolveCoverImage(raw, base: base),
               !isGenericPlatformPlaceholderImage(url, for: base) {
                return url
            }
        }
        return nil
    }

    /// Reject generic site logos served as og:image on social platforms so coverless posts
    /// fall back to the miniature post preview stage instead of a giant platform watermark.
    static func isGenericPlatformPlaceholderImage(_ imageURL: URL, for pageURL: URL?) -> Bool {
        let imgHost = imageURL.host?.lowercased() ?? ""
        let imgPath = imageURL.path.lowercased()
        if let host = pageURL?.host?.lowercased(), WebLocalPageFetcher.isXiaohongshuHost(host) {
            if imgHost.contains("fe-static.xhscdn.com")
                || imgHost.contains("picasso-static.xiaohongshu.com")
                || imgPath.contains("xy_logo")
                || imgPath.contains("default_avatar") {
                return true
            }
        }
        return false
    }

    // MARK: - Social Platform Parsers (X / Weibo / Xiaohongshu)

    private static let weiboHostSet: Set<String> = [
        "weibo.com", "www.weibo.com", "m.weibo.com", "m.weibo.cn", "weibo.cn"
    ]
    private static let weiboStatusSegmentPathRegex = try! NSRegularExpression(
        pattern: #"^/(?:status(?:es)?|detail|comment)/([A-Za-z0-9]+)(?:/|$)"#,
        options: [.caseInsensitive]
    )
    private static let weiboWebPathRegex = try! NSRegularExpression(
        pattern: #"^/(\d{5,})/([A-Za-z0-9]{6,})(?:/|$)"#
    )
    private static let weiboAlphanumericIDRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9]{6,}$"#
    )
    private static let weiboRenderDataRegex = try! NSRegularExpression(
        pattern: #"\$render_data\s*=\s*(\[[\s\S]*?\])(?:\[0\]|;|\s*\|\|)"#
    )
    private static let weiboRepostOnlyPrefixRegex = try! NSRegularExpression(
        pattern: #"^(?://\s*@[^\s:：]+[:：]?\s*)+$"#
    )
    private static let xTitleHandleParenRegex = try! NSRegularExpression(
        pattern: #"^(?:X\s*上的\s*)?(.+?)\s*\(@([A-Za-z0-9_]+)\)(?:\s+on\s+X)?$"#
    )
    private static let htmlBreakRegex = try! NSRegularExpression(pattern: #"(?i)<br\s*/?>"#)
    private static let htmlTagStripRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)
    private static let trailingTcoRegex = try! NSRegularExpression(pattern: #"(?:\s+https?://t\.co/\w+)+\s*$"#, options: [.caseInsensitive])
    private static let excessiveNewlineRegex = try! NSRegularExpression(pattern: #"\n{3,}"#)
    private static let horizontalSpaceRegex = try! NSRegularExpression(pattern: #"[ \t]+"#)

    static func weiboStatusID(for url: URL) -> String? {
        guard let host = url.host?.lowercased(), weiboHostSet.contains(host) else { return nil }
        let path = url.path
        let lower = path.lowercased()
        if lower.hasPrefix("/ttarticle/") || lower.hasPrefix("/u/") || lower.hasPrefix("/n/")
            || lower.hasPrefix("/p/") || lower.hasPrefix("/tv/") {
            return nil
        }
        if lower == "/statuses/show" || lower == "/ajax/statuses/show" {
            if let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name.lowercased() == "id" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !id.isEmpty,
               weiboAlphanumericIDRegex.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil {
                return id
            }
            return nil
        }
        let ns = path as NSString
        if let match = weiboStatusSegmentPathRegex.firstMatch(in: path, range: NSRange(location: 0, length: ns.length)) {
            let candidate = ns.substring(with: match.range(at: 1))
            if candidate.lowercased() != "show" && candidate.lowercased() != "extend" {
                return candidate
            }
        }
        if let match = weiboWebPathRegex.firstMatch(in: path, range: NSRange(location: 0, length: ns.length)) {
            return ns.substring(with: match.range(at: 2))
        }
        return nil
    }

    static func parseXSyndicationJSON(_ data: Data, fallbackHandle: String?, isArticlePath: Bool) -> Preview? {
        guard let status = WebXClient.syndication(data) else { return nil }
        return xPreview(status, fallbackHandle: fallbackHandle, isArticlePath: isArticlePath)
    }

    static func parseXFxTwitterJSON(_ data: Data, fallbackHandle: String?, isArticlePath: Bool) -> Preview? {
        guard let status = WebXClient.fxTwitter(data)?.status else { return nil }
        return xPreview(status, fallbackHandle: fallbackHandle, isArticlePath: isArticlePath)
    }

    private static func xPreview(_ status: WebXClient.Post, fallbackHandle: String?, isArticlePath: Bool) -> Preview? {
        let authorName = status.author?["name"]?.stringValue.map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        let screenName = status.handle ?? fallbackHandle
        let authorHandle = screenName.map { "@\($0)" }
        let isArticle = isArticlePath || status.article != nil
        let articleTitle = status.articleTitle.map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        var cleanedBody = cleanTweetBody(status.articlePreview ?? status.text, entities: status.raw["entities"])
        if cleanedBody.isEmpty, let quote = status.quote {
            let quoted = cleanTweetBody(quote.text, entities: quote.raw["entities"])
            if !quoted.isEmpty {
                cleanedBody = quote.handle.map { cleanPostExcerpt("引用 @\($0)：\(quoted)") } ?? quoted
            }
        }
        guard !cleanedBody.isEmpty || articleTitle != nil || status.author != nil else { return nil }

        let fallbackTitle: String? = {
            if let articleTitle { return articleTitle }
            if let authorName, let authorHandle { return "X 上的 \(authorName) (\(authorHandle))" }
            if let authorHandle { return "X 上的 \(authorHandle)" }
            return nil
        }()

        guard !cleanedBody.isEmpty || fallbackTitle != nil else { return nil }
        let post: PostPreview? = cleanedBody.isEmpty ? nil : PostPreview(
            platform: .x,
            authorName: authorName ?? screenName,
            authorHandle: authorHandle,
            authorAvatar: status.avatar.flatMap { resolveAvatarOrBadgeURL($0, base: nil) },
            isVerified: status.isVerified,
            badgeURL: status.badge.flatMap { resolveAvatarOrBadgeURL($0, base: nil) },
            text: cleanedBody,
            prefersOverCoverImage: !isArticle
        )
        return Preview(
            title: fallbackTitle,
            description: cleanedBody.isEmpty ? nil : String(cleanedBody.prefix(240)),
            siteName: "X",
            publishedAt: WebXClient.parseDate(status.createdAt) ?? status.createdAt,
            image: status.articleCover.flatMap { resolveCoverImage($0, base: nil) },
            post: post
        )
    }

    static func parseWeiboStatusJSON(_ data: Data) -> Preview? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let ok = root["ok"] as? Int, ok <= 0 { return nil }
        let payload = (root["data"] as? [String: Any]) ?? root
        if let innerOK = payload["ok"] as? Int, innerOK <= 0 { return nil }
        return parseWeiboStatusPayload(payload)
    }

    private static func parseWeiboStatusPayload(_ payload: [String: Any]) -> Preview? {
        let retweeted = payload["retweeted_status"] as? [String: Any]
        let user = (payload["user"] as? [String: Any]) ?? (retweeted?["user"] as? [String: Any])
        let authorName = (user?["screen_name"] as? String).map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        let weiboBase = URL(string: "https://m.weibo.cn/")
        let avatarURL = [
            user?["avatar_hd"] as? String,
            user?["avatar_large"] as? String,
            user?["profile_image_url"] as? String
        ]
            .compactMap { $0 }
            .compactMap { resolveAvatarOrBadgeURL($0, base: weiboBase) }
            .first
        let isVerified = (user?["verified"] as? Bool == true) || ((user?["verified_type"] as? Int ?? -1) >= 0)

        let ownBody = extractWeiboBody(from: payload)
        let retweetedBody = retweeted.map(extractWeiboBody(from:)) ?? ""
        let retweetedAuthor = ((retweeted?["user"] as? [String: Any])?["screen_name"] as? String)
            .map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }

        let cleanedBody: String
        if !retweetedBody.isEmpty && (ownBody.isEmpty || isGenericWeiboRepostText(ownBody)) {
            if let retweetedAuthor {
                cleanedBody = cleanPostExcerpt("转发 @\(retweetedAuthor)：\(retweetedBody)")
            } else {
                cleanedBody = retweetedBody
            }
        } else if !ownBody.isEmpty && !retweetedBody.isEmpty && !ownBody.contains(String(retweetedBody.prefix(16))) {
            let quotePrefix = retweetedAuthor.map { "转发 @\($0)：" } ?? "转发："
            cleanedBody = cleanPostExcerpt("\(ownBody)\n\(quotePrefix)\(retweetedBody)")
        } else {
            cleanedBody = ownBody
        }

        let createdAt = (payload["created_at"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let coverURL = firstWeiboPicURL(in: payload) ?? retweeted.flatMap(firstWeiboPicURL(in:))

        let title = authorName.map { "微博上的 \($0)" }
        guard !cleanedBody.isEmpty || title != nil else { return nil }
        let post: PostPreview? = cleanedBody.isEmpty ? nil : PostPreview(
            platform: .weibo,
            authorName: authorName ?? "微博用户",
            authorHandle: nil,
            authorAvatar: avatarURL,
            isVerified: isVerified,
            badgeURL: nil,
            text: cleanedBody,
            prefersOverCoverImage: true
        )
        return Preview(
            title: title,
            description: cleanedBody.isEmpty ? nil : String(cleanedBody.prefix(240)),
            siteName: "微博",
            publishedAt: createdAt?.isEmpty == false ? createdAt : nil,
            image: coverURL,
            post: post
        )
    }

    private static func extractWeiboBody(from status: [String: Any]) -> String {
        if let longText = (status["longText"] as? [String: Any])?["longTextContent"] as? String {
            let cleaned = cleanWeiboHTMLText(longText)
            if !cleaned.isEmpty { return cleaned }
        }
        if let longTextContent = status["longTextContent"] as? String {
            let cleaned = cleanWeiboHTMLText(longTextContent)
            if !cleaned.isEmpty { return cleaned }
        }
        if let htmlText = status["text"] as? String {
            let cleaned = cleanWeiboHTMLText(htmlText)
            if !cleaned.isEmpty { return cleaned }
        }
        if let rawText = status["text_raw"] as? String {
            let cleaned = cleanPostExcerpt(rawText)
            if !cleaned.isEmpty { return cleaned }
        }
        return ""
    }

    private static func isGenericWeiboRepostText(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".。!！~～")))
        if stripped.isEmpty { return true }
        let lower = stripped.lowercased()
        if ["转发微博", "轉發微博", "转发", "轉發", "repost", "repost weibo"].contains(lower) {
            return true
        }
        return weiboRepostOnlyPrefixRegex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)) != nil
    }

    private static func firstWeiboPicURL(in payload: [String: Any]) -> URL? {
        guard let pics = payload["pics"] as? [[String: Any]], let first = pics.first else { return nil }
        let picRaw = ((first["large"] as? [String: Any])?["url"] as? String) ?? (first["url"] as? String)
        return picRaw.flatMap { resolveCoverImage($0, base: nil) }
    }

    private static func extractWeiboRenderDataPost(in html: String) -> PostPreview? {
        guard html.contains("$render_data"),
              let match = weiboRenderDataRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let data = String(html[range]).data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let first = array.first,
              let status = first["status"] as? [String: Any] else {
            return nil
        }
        return parseWeiboStatusPayload(status)?.post
    }

    private static func buildHTMLSocialPost(url: URL?, title: String?, rawDescription: String?,
                                            description: String?, metas: [String: String],
                                            jsonLD: WebJSONLDMetadata) -> PostPreview? {
        guard let url else { return nil }
        let body = cleanPostExcerpt(rawDescription ?? description ?? "")
        guard !body.isEmpty else { return nil }

        // 1. X status fallback from HTML meta (when syndication is unreachable or still in flight).
        if let target = WebXClient.target(for: url) {
            var authorName: String?
            var authorHandle = target.handle.map { "@\($0)" }
            if let title,
               let match = xTitleHandleParenRegex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) {
                let ns = title as NSString
                let parsedName = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let parsedHandle = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !parsedName.isEmpty { authorName = parsedName }
                if !parsedHandle.isEmpty { authorHandle = "@\(parsedHandle)" }
            }
            return PostPreview(
                platform: .x,
                authorName: authorName ?? target.handle,
                authorHandle: authorHandle,
                text: body,
                prefersOverCoverImage: !target.isArticlePath
            )
        }

        // 2. Weibo status fallback from HTML meta.
        if weiboStatusID(for: url) != nil {
            let author = cleanedAuthorName(metas["author"] ?? jsonLD.authorName) ?? title
            return PostPreview(
                platform: .weibo,
                authorName: author ?? "微博",
                authorAvatar: jsonLD.authorAvatar.flatMap { resolveAvatarOrBadgeURL($0, base: url) },
                text: body,
                prefersOverCoverImage: true
            )
        }

        // 3. Xiaohongshu notes: photo notes keep their OG cover image (prefersOverCoverImage = false),
        // while text-only or coverless notes upgrade to the miniature content card.
        if let host = url.host?.lowercased(), WebLocalPageFetcher.isXiaohongshuHost(host) {
            let author = cleanedAuthorName(metas["author"] ?? metas["og:author"] ?? jsonLD.authorName)
            let avatar = jsonLD.authorAvatar.flatMap { resolveAvatarOrBadgeURL($0, base: url) }
            return PostPreview(
                platform: .xiaohongshu,
                authorName: author ?? "小红书",
                authorAvatar: avatar,
                text: body,
                prefersOverCoverImage: false
            )
        }

        return nil
    }

    private static func cleanedAuthorName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = collapseWhitespace(decode(raw))
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return nil }
        return text
    }

    private static func cleanTweetBody(_ raw: String, entities: JSONValue?) -> String {
        var text = raw
        if let urls = entities?["urls"]?.arrayValue {
            for item in urls {
                guard let short = item["url"]?.stringValue, !short.isEmpty else { continue }
                let display = item["display_url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let display, !display.isEmpty, !display.hasPrefix("pic.twitter.com"), !display.hasPrefix("pic.x.com") {
                    text = text.replacingOccurrences(of: short, with: display)
                } else {
                    text = text.replacingOccurrences(of: short, with: "")
                }
            }
        }
        text = trailingTcoRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        return cleanPostExcerpt(text)
    }

    private static func cleanWeiboHTMLText(_ raw: String) -> String {
        var text = htmlBreakRegex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "\n")
        text = htmlTagStripRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        return cleanPostExcerpt(text)
    }

    /// Normalize social post body text while preserving deliberate line breaks for faithful miniature rendering.
    private static func cleanPostExcerpt(_ raw: String) -> String {
        var text = decode(raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let str = String(line)
            return horizontalSpaceRegex.stringByReplacingMatches(
                in: str, range: NSRange(str.startIndex..., in: str), withTemplate: " "
            ).trimmingCharacters(in: .whitespaces)
        }
        text = lines.joined(separator: "\n")
        text = excessiveNewlineRegex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n\n"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let lower = text.lowercased()
        if isOnlyURLs(text) || WebInterstitial.isPlaceholder(lower) { return "" }
        return String(text.prefix(420))
    }

    private static func isOnlyURLs(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return false }
        return tokens.allSatisfy { token in
            let lower = token.lowercased()
            return lower.hasPrefix("http://") || lower.hasPrefix("https://")
        }
    }

    /// Cover images stay on public http(s) and skip vector icons and tracking beacons.
    static func resolveCoverImage(_ raw: String, base: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("data:") else { return nil }
        guard let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              ChatImageService.supports(resolved),
              !["svg", "ico"].contains(resolved.pathExtension.lowercased()),
              !WebPageImageService.isLikelyTrackerOrNoise(resolved) else { return nil }
        return resolved
    }

    /// Author avatars and affiliation badges allow filenames containing "avatar"/"badge"
    /// while still enforcing public http(s) and raster formats.
    static func resolveAvatarOrBadgeURL(_ raw: String, base: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("data:") else { return nil }
        guard let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              ChatImageService.supports(resolved),
              !["svg", "ico"].contains(resolved.pathExtension.lowercased()) else { return nil }
        return resolved
    }

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
    }

    @inline(__always)
    private static func isASCIIWordByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F
    }

    @inline(__always)
    private static func isASCIIWhitespaceByte(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    private static func matchesASCII(_ bytes: [UInt8], at index: Int, literal: [UInt8]) -> Bool {
        guard index + literal.count <= bytes.count else { return false }
        for offset in 0..<literal.count where asciiLower(bytes[index + offset]) != literal[offset] {
            return false
        }
        return true
    }

    /// Single-pass O(N) HTML comment stripper (matches `<!--.*?-->` without quadratic backtracking).
    private static func stripHTMLCommentsLinear(_ html: String) -> String {
        guard html.contains("<!--") else { return html }
        let bytes = Array(html.utf8)
        let n = bytes.count
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var i = 0
        while i < n {
            if i + 3 < n && bytes[i] == 0x3C && bytes[i + 1] == 0x21 && bytes[i + 2] == 0x2D && bytes[i + 3] == 0x2D {
                var j = i + 4
                var foundClose = false
                while j + 2 < n {
                    if bytes[j] == 0x2D && bytes[j + 1] == 0x2D && bytes[j + 2] == 0x3E {
                        i = j + 3
                        foundClose = true
                        break
                    }
                    j += 1
                }
                if foundClose { continue }
                // No closing `-->` remains anywhere in the tail: copy remainder verbatim in O(1).
                out.append(contentsOf: bytes[i..<n])
                break
            }
            out.append(bytes[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Single-pass O(N) `<script>/<style>/<noscript>` stripper immune to thousands of unclosed tags.
    private static func stripScriptStyleLinear(_ html: String) -> String {
        let bytes = Array(html.utf8)
        let n = bytes.count
        guard n > 0 else { return html }
        let lastGT = bytes.lastIndex(of: 0x3E) ?? -1
        guard lastGT >= 0 else { return html }

        let scriptBytes = Array("script".utf8)
        let styleBytes = Array("style".utf8)
        let noscriptBytes = Array("noscript".utf8)
        var missingClose = Set<UInt8>()
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var i = 0

        while i < n {
            if bytes[i] == 0x3C, i < lastGT {
                let matchedTag: (id: UInt8, name: [UInt8])?
                if matchesASCII(bytes, at: i + 1, literal: scriptBytes),
                   i + 1 + scriptBytes.count < n, !isASCIIWordByte(bytes[i + 1 + scriptBytes.count]) {
                    matchedTag = (1, scriptBytes)
                } else if matchesASCII(bytes, at: i + 1, literal: styleBytes),
                          i + 1 + styleBytes.count < n, !isASCIIWordByte(bytes[i + 1 + styleBytes.count]) {
                    matchedTag = (2, styleBytes)
                } else if matchesASCII(bytes, at: i + 1, literal: noscriptBytes),
                          i + 1 + noscriptBytes.count < n, !isASCIIWordByte(bytes[i + 1 + noscriptBytes.count]) {
                    matchedTag = (3, noscriptBytes)
                } else {
                    matchedTag = nil
                }

                if let tag = matchedTag, !missingClose.contains(tag.id) {
                    var openEnd = i + 1 + tag.name.count
                    while openEnd <= lastGT && bytes[openEnd] != 0x3E { openEnd += 1 }
                    if openEnd <= lastGT && bytes[openEnd] == 0x3E {
                        var j = openEnd + 1
                        var closedAt: Int?
                        while j + 2 + tag.name.count <= lastGT {
                            if bytes[j] == 0x3C && bytes[j + 1] == 0x2F
                                && matchesASCII(bytes, at: j + 2, literal: tag.name) {
                                var k = j + 2 + tag.name.count
                                while k <= lastGT && isASCIIWhitespaceByte(bytes[k]) { k += 1 }
                                if k <= lastGT && bytes[k] == 0x3E {
                                    closedAt = k + 1
                                    break
                                }
                            }
                            j += 1
                        }
                        if let closedAt {
                            i = closedAt
                            continue
                        } else {
                            missingClose.insert(tag.id)
                        }
                    }
                }
            }
            out.append(bytes[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Single-pass O(N) extractor for `<meta ...>` and `<link ...>` tags within a bounded prefix window.
    private static func extractTagsLinear(named tagName: String, in html: String) -> [String] {
        let allBytes = Array(html.utf8)
        let scanEnd = min(allBytes.count, maxMetadataScanBytes)
        guard scanEnd > 0 else { return [] }
        var lastGT = -1
        for idx in stride(from: scanEnd - 1, through: 0, by: -1) {
            if allBytes[idx] == 0x3E { lastGT = idx; break }
        }
        guard lastGT >= 0 else { return [] }

        let nameBytes = Array(tagName.lowercased().utf8)
        let nameLen = nameBytes.count
        var tags: [String] = []
        var i = 0
        while i < lastGT {
            if allBytes[i] == 0x3C,
               i + 1 + nameLen <= lastGT,
               matchesASCII(allBytes, at: i + 1, literal: nameBytes),
               !isASCIIWordByte(allBytes[i + 1 + nameLen]) {
                let tagLimit = min(lastGT, i + maxSingleTagBytes)
                var j = i + 1 + nameLen
                var quote: UInt8 = 0
                var foundEnd = -1
                while j <= tagLimit {
                    let b = allBytes[j]
                    if quote != 0 {
                        if b == quote { quote = 0 }
                    } else if b == 0x22 || b == 0x27 {
                        quote = b
                    } else if b == 0x3E {
                        foundEnd = j
                        break
                    }
                    j += 1
                }
                if foundEnd >= 0 {
                    tags.append(String(decoding: allBytes[i...foundEnd], as: UTF8.self))
                    i = foundEnd + 1
                    continue
                }
                // Unclosed tag: advance past `<name` without quadratic rescanning.
                i += 1 + nameLen
                continue
            }
            i += 1
        }
        return tags
    }

    private static func extractFirstTitleLinear(in html: String) -> String? {
        let allBytes = Array(html.utf8)
        let scanEnd = min(allBytes.count, maxMetadataScanBytes)
        guard scanEnd > 0 else { return nil }
        let titleBytes = Array("title".utf8)
        var i = 0
        while i + 7 < scanEnd {
            if allBytes[i] == 0x3C,
               matchesASCII(allBytes, at: i + 1, literal: titleBytes),
               !isASCIIWordByte(allBytes[i + 6]) {
                var openEnd = i + 6
                while openEnd < scanEnd && allBytes[openEnd] != 0x3E { openEnd += 1 }
                guard openEnd < scanEnd else { return nil }
                var j = openEnd + 1
                while j + 7 < scanEnd {
                    if allBytes[j] == 0x3C && allBytes[j + 1] == 0x2F
                        && matchesASCII(allBytes, at: j + 2, literal: titleBytes) {
                        var k = j + 7
                        while k < scanEnd && isASCIIWhitespaceByte(allBytes[k]) { k += 1 }
                        if k < scanEnd && allBytes[k] == 0x3E {
                            return String(decoding: allBytes[(openEnd + 1)..<j], as: UTF8.self)
                        }
                    }
                    j += 1
                }
                return nil
            }
            i += 1
        }
        return nil
    }

    private static func parseMetaTags(in html: String) -> [String: String] {
        var result: [String: String] = [:]
        for tag in extractTagsLinear(named: "meta", in: html) {
            let attrs = parseAttributes(in: tag)
            guard let key = (attrs["property"] ?? attrs["name"] ?? attrs["itemprop"])?.lowercased(),
                  let content = attrs["content"] else { continue }
            let value = decode(content)
            if !value.isEmpty, result[key] == nil {
                result[key] = value
            }
        }
        return result
    }

    static func parseAttributes(in tag: String, decodeValues: Bool = false) -> [String: String] {
        var attrs: [String: String] = [:]
        let ns = tag as NSString
        for match in attrRegex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            if let range = (2...4).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) {
                let raw = ns.substring(with: range)
                attrs[key] = decodeValues ? decode(raw) : raw
            }
        }
        return attrs
    }

    static func extractIconURLs(in html: String, base: URL) -> [URL] {
        var scored: [(url: URL, score: Int)] = []
        var seen = Set<URL>()
        for tag in extractTagsLinear(named: "link", in: html) {
            let attrs = parseAttributes(in: tag)
            guard let relRaw = attrs["rel"]?.lowercased(),
                  let hrefRaw = attrs["href"] else { continue }
            let relTokens = Set(relRaw.split(whereSeparator: \.isWhitespace).map(String.init))
            let isIcon = relTokens.contains("icon")
            let isTouchIcon = relTokens.contains("apple-touch-icon") || relTokens.contains("apple-touch-icon-precomposed")
            guard isIcon || isTouchIcon else { continue }

            let href = decode(hrefRaw)
            if href.isEmpty || href.lowercased().hasPrefix("data:") { continue }
            guard let resolved = URL(string: href, relativeTo: base)?.absoluteURL,
                  ChatImageService.supports(resolved),
                  !seen.contains(resolved) else { continue }

            let ext = resolved.pathExtension.lowercased()
            let typeAttr = attrs["type"]?.lowercased() ?? ""
            // Skip SVG icons since CGImageSource only rasterizes bitmap icon formats.
            if ext == "svg" || typeAttr.contains("svg") { continue }

            var score = isIcon ? 100 : 60
            if ext == "png" || typeAttr.contains("png") { score += 20 }
            else if ext == "ico" || typeAttr.contains("icon") { score += 10 }
            if let sizes = attrs["sizes"]?.lowercased(),
               let px = sizes.split(separator: "x").first.flatMap({ Int($0) }) {
                if (24...64).contains(px) { score += 25 }
                else if (16...128).contains(px) { score += 12 }
            }
            seen.insert(resolved)
            scored.append((resolved, score))
        }
        return scored.sorted { $0.score > $1.score }.map(\.url)
    }

    static func cleanTitle(_ raw: String, url: URL? = nil) -> String? {
        let text = collapseWhitespace(decode(raw))
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if isOnlyURLs(text) { return nil }
        if let url, lower == url.absoluteString.lowercased() { return nil }
        if WebInterstitial.isBlockedNormalizedTitle(lower) { return nil }
        return text
    }

    static func cleanDescription(_ raw: String, title: String? = nil, url: URL? = nil) -> String? {
        let text = collapseWhitespace(decode(raw))
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if isOnlyURLs(text) { return nil }
        if let url, lower == url.absoluteString.lowercased() { return nil }
        if let title, lower == title.lowercased() { return nil }
        if WebInterstitial.isPlaceholder(lower) { return nil }
        return String(text.prefix(240))
    }

    static func cleanSiteName(_ raw: String) -> String? {
        let text = collapseWhitespace(decode(raw))
        guard !text.isEmpty else { return nil }
        if blockedSiteNames.contains(text.lowercased()) { return nil }
        return text
    }

    /// Conservatively infer a site name from common title suffixes (e.g. "Article - 36氪", "Devin | Cognition").
    static func inferSiteName(fromTitle title: String, url: URL?) -> String? {
        let clean = collapseWhitespace(title)
        let explicitSeparators = [" - ", " | ", " — ", " – ", " · ", " ｜ ", "｜", "_", "—"]
        for sep in explicitSeparators {
            if let range = clean.range(of: sep, options: .backwards) {
                let left = clean[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = clean[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if let valid = validateInferredSiteName(right, titlePrefix: left) {
                    return valid
                }
            }
        }
        // Tight hyphen (no surrounding spaces), e.g. "文章标题-36氪" or "Post-TechCrunch":
        // only accept when the suffix contains CJK characters or matches the host stem.
        if let hyphen = clean.range(of: "-", options: .backwards) {
            let left = clean[..<hyphen.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = clean[hyphen.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let valid = validateInferredSiteName(right, titlePrefix: left) {
                let hasCJK = valid.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
                let hostStem = url?.host.map { registrableDomain(for: $0).split(separator: ".").first.map(String.init) ?? "" }?.lowercased() ?? ""
                let normalizedRight = valid.lowercased().replacingOccurrences(of: " ", with: "")
                if hasCJK || (!hostStem.isEmpty && hostStem.count >= 3 && (normalizedRight.contains(hostStem) || hostStem.contains(normalizedRight))) {
                    return valid
                }
            }
        }
        return nil
    }

    private static let siteNameDisallowedPunctuation = CharacterSet(charactersIn: "、，,。！？!?;；")

    private static func validateInferredSiteName(_ candidate: String, titlePrefix: String) -> String? {
        guard titlePrefix.count >= 6, candidate.count >= 2, candidate.count <= 24 else { return nil }
        if candidate.rangeOfCharacter(from: siteNameDisallowedPunctuation) != nil { return nil }
        if candidate.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == "/" }) { return nil }
        if candidate.contains("http://") || candidate.contains("https://") { return nil }
        return cleanSiteName(candidate)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        whitespaceRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMatch(_ expression: NSRegularExpression, in text: String, group: Int = 1) -> String? {
        guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    static func capture(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    static func meta(_ name: String, in html: String) -> String? {
        let lower = name.lowercased()
        for tag in extractTagsLinear(named: "meta", in: html) {
            let attrs = parseAttributes(in: tag)
            if (attrs["property"] ?? attrs["name"])?.lowercased() == lower {
                return attrs["content"]
            }
        }
        return nil
    }

    static func decode(_ text: String) -> String {
        var result = text
        let ns = result as NSString
        let matches = numericEntityRegex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        if !matches.isEmpty {
            for match in matches.reversed() {
                let code = ns.substring(with: match.range(at: 1))
                let value = code.lowercased().hasPrefix("x")
                    ? UInt32(code.dropFirst(), radix: 16)
                    : UInt32(code)
                if let value, let scalar = UnicodeScalar(value), let range = Range(match.range, in: result) {
                    result.replaceSubrange(range, with: String(scalar))
                }
            }
        }
        let entities: [(String, String)] = [
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&hellip;", "…"),
            ("&middot;", "·"),
            ("&lsquo;", "‘"),
            ("&rsquo;", "’"),
            ("&ldquo;", "“"),
            ("&rdquo;", "”"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&amp;", "&")
        ]
        for (entity, value) in entities where result.contains(entity) {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Favicon Normalization

    static func faviconThumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 32,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
