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
            for candidate in Self.parentFaviconCandidates(for: pageBase, excluding: origin) {
                if Task.isCancelled { return nil }
                if let data = await self.fetchFaviconData(from: candidate) {
                    return data
                }
            }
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
        return (Self.decodeHTML(data, textEncodingName: response.textEncodingName), base)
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
        if let target = Self.xStatusTarget(for: url) {
            return await fetchXSocialPreview(target: target)
        }
        if let statusID = Self.weiboStatusID(for: url) {
            return await fetchWeiboSocialPreview(statusID: statusID)
        }
        return nil
    }

    private func fetchXSocialPreview(target: (handle: String?, id: String, isArticlePath: Bool)) async -> Preview? {
        var primary: Preview?
        if let endpoint = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(target.id)&lang=en&token=0"),
           let data = await fetchBoundedJSON(from: endpoint) {
            primary = Self.parseXSyndicationJSON(data, fallbackHandle: target.handle, isArticlePath: target.isArticlePath)
            if primary?.post != nil { return primary }
        }
        let handleSegment = target.handle?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "i"
        let fallbackEndpoints = [
            URL(string: "https://api.fxtwitter.com/\(handleSegment)/status/\(target.id)"),
            URL(string: "https://api.fxtwitter.com/2/status/\(target.id)")
        ].compactMap { $0 }
        for endpoint in fallbackEndpoints {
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

    /// Standard site-level favicon fallback for mobile/subdomains (e.g. m.36kr.com -> www.36kr.com/favicon.ico).
    static func parentFaviconCandidates(for url: URL, excluding origin: URL) -> [URL] {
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
            components.path = "/favicon.ico"
            if let candidate = components.url, candidate.host?.lowercased() != origin.host?.lowercased() {
                results.append(candidate)
            }
        }
        return results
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

    private static let commentRegex = try! NSRegularExpression(pattern: #"(?is)<!--.*?-->"#)
    private static let jsonLDRegex = try! NSRegularExpression(pattern: #"(?is)<script\b[^>]*type\s*=\s*(?:"application/ld\+json"|'application/ld\+json'|application/ld\+json)[^>]*>([\s\S]*?)</script>"#)
    private static let stripScriptStyleRegex = try! NSRegularExpression(pattern: #"(?is)<(script|style|noscript)\b[^>]*>[\s\S]*?</\1\s*>"#)
    private static let metaTagRegex = try! NSRegularExpression(pattern: #"(?is)<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>"#)
    private static let linkTagRegex = try! NSRegularExpression(pattern: #"(?is)<link\b(?:[^>"']|"[^"]*"|'[^']*')*>"#)
    private static let attrRegex = try! NSRegularExpression(pattern: #"(?is)([a-z_:][a-z0-9_:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+))"#)
    private static let titleTagRegex = try! NSRegularExpression(pattern: #"(?is)<title\b[^>]*>([\s\S]*?)</title>"#)
    private static let charsetMetaRegex = try! NSRegularExpression(pattern: #"(?i)charset\s*=\s*["']?([a-zA-Z0-9._-]+)"#)
    private static let numericEntityRegex = try! NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#)
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)

    private static let blockedTitles: Set<String> = [
        "just a moment...", "just a moment", "attention required!", "attention required",
        "attention required! | cloudflare", "one moment, please...", "checking your browser...",
        "access denied", "403 forbidden", "404 not found", "502 bad gateway", "503 service unavailable",
        "verify you are human", "are you a robot?", "robot or human?", "security check",
        "title", "untitled", "document", "loading...", "loading",
        "sina visitor system", "新浪访客系统",
        "微博", "新浪微博", "微博正文", "微博正文 - 微博",
        "微博-随时随地发现新鲜事", "微博 - 随时随地发现新鲜事", "微博 – 随时随地发现新鲜事",
        "微博登录", "登录 - 微博", "微博通行证", "新浪通行证",
        "x", "twitter", "x (formerly twitter)", "log in to x", "log in / x", "sign in to x",
        "x. it's what's happening / x", "x. it’s what’s happening / x",
        "小红书", "小红书 - 你的生活兴趣社区", "小红书 - 你的生活指南",
        "安全验证", "安全限制", "访问异常", "请稍候", "请稍候...", "验证", "页面不存在", "访问被拒绝"
    ]

    private static let interstitialHosts: Set<String> = [
        "passport.weibo.com", "passport.weibo.cn", "visitor.passport.weibo.cn", "login.sina.com.cn"
    ]

    private static let blockedSiteNames: Set<String> = [
        "title", "untitled", "document", "home", "index", "website", "web", "app", "default", "page"
    ]

    static func decodeHTML(_ data: Data, textEncodingName: String? = nil) -> String {
        let headerName = textEncodingName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let headerName, !headerName.isEmpty, headerName != "iso-8859-1", headerName != "latin1",
           let decoded = decodeData(data, ianaCharset: headerName) {
            return decoded
        }
        // Inspect the first 2 KiB as ASCII/ISO-Latin-1 for <meta charset="..."> declarations.
        let prefix = data.prefix(2048)
        let asciiHead = String(decoding: prefix, as: UTF8.self)
        if let match = charsetMetaRegex.firstMatch(in: asciiHead, range: NSRange(asciiHead.startIndex..., in: asciiHead)),
           let range = Range(match.range(at: 1), in: asciiHead) {
            let declared = String(asciiHead[range]).lowercased()
            if let decoded = decodeData(data, ianaCharset: declared) {
                return decoded
            }
        }
        if let headerName, !headerName.isEmpty, let decoded = decodeData(data, ianaCharset: headerName) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeData(_ data: Data, ianaCharset: String) -> String? {
        let normalized: String
        switch ianaCharset {
        case "gb2312", "gbk", "gb_2312-80", "x-gbk": normalized = "gb18030"
        case "utf8": normalized = "utf-8"
        default: normalized = ianaCharset
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(normalized as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
    }

    static func metadata(in html: String) -> Preview {
        parseHTML(html, base: nil, fallbackURL: nil).preview
    }

    static func parseHTML(_ html: String, base: URL?, fallbackURL: URL?) -> ParsedPage {
        if isInterstitialURL(base, original: fallbackURL) {
            return ParsedPage(preview: Preview(), iconURLs: [], isBlockedInterstitial: true)
        }
        let noComments = commentRegex.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: "")
        let jsonLD = extractJSONLD(in: noComments)
        let cleaned = stripScriptStyleRegex.stringByReplacingMatches(in: noComments, range: NSRange(noComments.startIndex..., in: noComments), withTemplate: "")

        let metas = parseMetaTags(in: cleaned)
        let htmlTitle = firstMatch(titleTagRegex, in: cleaned, group: 1).map(decode)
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
            .contains(where: isBlockedRawTitle)

        let rawSiteCandidates: [String?] = [
            metas["og:site_name"],
            metas["application-name"],
            jsonLD.siteName
        ]
        let explicitSite = rawSiteCandidates.lazy.compactMap { $0 }.compactMap(cleanSiteName).first
        let usableHTMLTitle = htmlTitle.flatMap { isBlockedRawTitle($0) ? nil : $0 }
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

    private static func isBlockedRawTitle(_ raw: String) -> Bool {
        let normalized = collapseWhitespace(decode(raw)).lowercased()
        return !normalized.isEmpty && blockedTitles.contains(normalized)
    }

    private static func isInterstitialURL(_ base: URL?, original: URL?) -> Bool {
        guard let base, let host = base.host?.lowercased() else { return false }
        let originalHost = original?.host?.lowercased()
        if interstitialHosts.contains(host), originalHost != host {
            return true
        }
        let path = base.path.lowercased()
        let originalPath = original?.path.lowercased() ?? ""
        if (path.hasPrefix("/visitor/") || path.hasPrefix("/login.php") || path.hasPrefix("/i/flow/login")),
           originalPath != path {
            return true
        }
        return false
    }

    /// Social cover image in the order platforms publish it: Open Graph first, then Twitter cards, itemprop, then JSON-LD.
    static func firstCoverImage(in metas: [String: String], jsonLD: JSONLDMetadata, base: URL?) -> URL? {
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

    private static let xStatusPathRegex = try! NSRegularExpression(
        pattern: #"^/(?:i/web/|i/|([^/]+)/)(status(?:es)?|article)/(\d+)(?:/|$)"#,
        options: [.caseInsensitive]
    )
    private static let xHostSet: Set<String> = [
        "x.com", "www.x.com", "mobile.x.com", "m.x.com",
        "twitter.com", "www.twitter.com", "mobile.twitter.com", "m.twitter.com",
        "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com"
    ]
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

    static func xStatusTarget(for url: URL) -> (handle: String?, id: String, isArticlePath: Bool)? {
        guard let host = url.host?.lowercased(), xHostSet.contains(host) else { return nil }
        let path = url.path
        let ns = path as NSString
        guard let match = xStatusPathRegex.firstMatch(in: path, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let id = ns.substring(with: match.range(at: 3))
        let kind = ns.substring(with: match.range(at: 2)).lowercased()
        let handleRange = match.range(at: 1)
        let handle = handleRange.location != NSNotFound ? ns.substring(with: handleRange) : nil
        return (handle: handle, id: id, isArticlePath: kind == "article")
    }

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
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if dict["__typename"] as? String == "TweetTombstone" { return nil }
        let user = dict["user"] as? [String: Any]
        let authorName = (user?["name"] as? String).map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        let screenName = (user?["screen_name"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallbackHandle
        let authorHandle = screenName.map { "@\($0)" }
        let rawAvatar = (user?["profile_image_url_https"] as? String)?.replacingOccurrences(of: "_normal.", with: "_200x200.")
        let avatarURL = rawAvatar.flatMap { resolveAvatarOrBadgeURL($0, base: nil) }
        let isVerified = (user?["is_blue_verified"] as? Bool == true) || (user?["verified"] as? Bool == true)
        let badgeRaw = ((user?["highlighted_label"] as? [String: Any])?["badge"] as? [String: Any])?["url"] as? String
        let badgeURL = badgeRaw.flatMap { resolveAvatarOrBadgeURL($0, base: nil) }
        let createdAt = (dict["created_at"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let article = dict["article"] as? [String: Any]
        let isArticle = isArticlePath || article != nil

        let rawBody: String?
        if isArticle {
            rawBody = (article?["preview_text"] as? String) ?? (dict["text"] as? String)
        } else {
            let noteText = (((dict["note_tweet"] as? [String: Any])?["note_tweet_results"] as? [String: Any])?["result"] as? [String: Any])?["text"] as? String
            rawBody = noteText ?? (dict["text"] as? String)
        }

        var cleanedBody = cleanTweetBody(rawBody ?? "", entities: dict["entities"] as? [String: Any])
        if cleanedBody.isEmpty, let quoted = dict["quoted_tweet"] as? [String: Any] {
            let qBody = cleanTweetBody((quoted["text"] as? String) ?? "", entities: quoted["entities"] as? [String: Any])
            if !qBody.isEmpty {
                let qHandle = ((quoted["user"] as? [String: Any])?["screen_name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cleanedBody = (qHandle?.isEmpty == false)
                    ? cleanPostExcerpt("引用 @\(qHandle!)：\(qBody)")
                    : qBody
            }
        }

        let articleTitle = (article?["title"] as? String).map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        let articleCover = (((article?["cover_media"] as? [String: Any])?["media_info"] as? [String: Any])?["original_img_url"] as? String)
            .flatMap { resolveCoverImage($0, base: nil) }

        guard !cleanedBody.isEmpty || articleTitle != nil || user != nil else { return nil }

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
            authorAvatar: avatarURL,
            isVerified: isVerified,
            badgeURL: badgeURL,
            text: cleanedBody,
            prefersOverCoverImage: !isArticle
        )
        return Preview(
            title: fallbackTitle,
            description: cleanedBody.isEmpty ? nil : String(cleanedBody.prefix(240)),
            siteName: "X",
            publishedAt: createdAt?.isEmpty == false ? createdAt : nil,
            image: articleCover,
            post: post
        )
    }

    static func parseXFxTwitterJSON(_ data: Data, fallbackHandle: String?, isArticlePath: Bool) -> Preview? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let code = root["code"] as? Int, code != 200 { return nil }
        guard let status = (root["tweet"] as? [String: Any]) ?? (root["status"] as? [String: Any]) else { return nil }

        let author = status["author"] as? [String: Any]
        let authorName = (author?["name"] as? String).map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        let screenName = (author?["screen_name"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallbackHandle
        let authorHandle = screenName.map { "@\($0)" }
        let avatarURL = (author?["avatar_url"] as? String).flatMap { resolveAvatarOrBadgeURL($0, base: nil) }
        let verification = author?["verification"] as? [String: Any]
        let isVerified = (verification?["verified"] as? Bool == true) || (author?["verified"] as? Bool == true)
        let createdAt = (status["created_at"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let article = status["article"] as? [String: Any]
        let isArticle = isArticlePath || article != nil
        let rawBody: String? = isArticle
            ? ((article?["preview_text"] as? String) ?? (status["text"] as? String))
            : (status["text"] as? String)

        var cleanedBody = cleanTweetBody(rawBody ?? "", entities: nil)
        if cleanedBody.isEmpty, let quote = status["quote"] as? [String: Any] {
            let qBody = cleanTweetBody((quote["text"] as? String) ?? "", entities: nil)
            if !qBody.isEmpty {
                let qHandle = ((quote["author"] as? [String: Any])?["screen_name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cleanedBody = (qHandle?.isEmpty == false)
                    ? cleanPostExcerpt("引用 @\(qHandle!)：\(qBody)")
                    : qBody
            }
        }

        let articleTitle = (article?["title"] as? String).map { collapseWhitespace(decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        let articleCover = (((article?["cover_media"] as? [String: Any])?["media_info"] as? [String: Any])?["original_img_url"] as? String)
            .flatMap { resolveCoverImage($0, base: nil) }

        guard !cleanedBody.isEmpty || articleTitle != nil || author != nil else { return nil }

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
            authorAvatar: avatarURL,
            isVerified: isVerified,
            badgeURL: nil,
            text: cleanedBody,
            prefersOverCoverImage: !isArticle
        )
        return Preview(
            title: fallbackTitle,
            description: cleanedBody.isEmpty ? nil : String(cleanedBody.prefix(240)),
            siteName: "X",
            publishedAt: createdAt?.isEmpty == false ? createdAt : nil,
            image: articleCover,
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
                                            jsonLD: JSONLDMetadata) -> PostPreview? {
        guard let url else { return nil }
        let body = cleanPostExcerpt(rawDescription ?? description ?? "")
        guard !body.isEmpty else { return nil }

        // 1. X status fallback from HTML meta (when syndication is unreachable or still in flight).
        if let target = xStatusTarget(for: url) {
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

    private static func cleanTweetBody(_ raw: String, entities: [String: Any]?) -> String {
        var text = raw
        if let urls = entities?["urls"] as? [[String: Any]] {
            for item in urls {
                guard let short = item["url"] as? String, !short.isEmpty else { continue }
                let display = (item["display_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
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
        if isOnlyURLs(text) || blockedTitles.contains(lower) { return "" }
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

    private static func parseMetaTags(in html: String) -> [String: String] {
        var result: [String: String] = [:]
        let ns = html as NSString
        for match in metaTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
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
        let ns = html as NSString
        for match in linkTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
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

    struct JSONLDMetadata {
        var title: String?
        var description: String?
        var siteName: String?
        var publishedAt: String?
        var image: String?
        var authorName: String?
        var authorAvatar: String?
    }

    private static func extractJSONLD(in html: String) -> JSONLDMetadata {
        var meta = JSONLDMetadata()
        let ns = html as NSString
        for match in jsonLDRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(3) {
            let raw = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = raw.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            collectJSONLD(object, into: &meta)
            if meta.title != nil && meta.description != nil && meta.siteName != nil
                && meta.publishedAt != nil && meta.image != nil && meta.authorName != nil { break }
        }
        return meta
    }

    private static func collectJSONLD(_ node: Any, into meta: inout JSONLDMetadata) {
        if let array = node as? [Any] {
            for item in array { collectJSONLD(item, into: &meta) }
            return
        }
        guard let dict = node as? [String: Any] else { return }
        if meta.title == nil, let headline = (dict["headline"] as? String) ?? (dict["name"] as? String) {
            meta.title = decode(headline)
        }
        if meta.description == nil, let desc = dict["description"] as? String {
            meta.description = decode(desc)
        }
        if meta.publishedAt == nil, let date = dict["datePublished"] as? String {
            meta.publishedAt = decode(date)
        }
        if meta.siteName == nil {
            if let publisher = dict["publisher"] as? [String: Any], let name = publisher["name"] as? String {
                meta.siteName = decode(name)
            }
        }
        if meta.image == nil {
            meta.image = jsonLDImageURL(dict["image"])
        }
        if meta.authorName == nil || meta.authorAvatar == nil {
            collectJSONLDAuthor(dict["author"], into: &meta)
        }
        if let graph = dict["@graph"] {
            collectJSONLD(graph, into: &meta)
        }
    }

    private static func collectJSONLDAuthor(_ node: Any?, into meta: inout JSONLDMetadata) {
        switch node {
        case let string as String:
            if meta.authorName == nil { meta.authorName = decode(string) }
        case let array as [Any]:
            for item in array {
                collectJSONLDAuthor(item, into: &meta)
                if meta.authorName != nil && meta.authorAvatar != nil { break }
            }
        case let dict as [String: Any]:
            if meta.authorName == nil, let name = dict["name"] as? String {
                meta.authorName = decode(name)
            }
            if meta.authorAvatar == nil {
                meta.authorAvatar = jsonLDImageURL(dict["image"])
            }
        default:
            break
        }
    }

    /// Schema.org `image` accepts a URL string, a list, or an ImageObject with `url`/`@id`.
    private static func jsonLDImageURL(_ node: Any?) -> String? {
        switch node {
        case let string as String:
            return string
        case let array as [Any]:
            for item in array {
                if let url = jsonLDImageURL(item) { return url }
            }
            return nil
        case let dict as [String: Any]:
            return (dict["url"] as? String) ?? (dict["@id"] as? String) ?? (dict["contentUrl"] as? String)
        default:
            return nil
        }
    }

    static func cleanTitle(_ raw: String, url: URL? = nil) -> String? {
        let text = collapseWhitespace(decode(raw))
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if isOnlyURLs(text) { return nil }
        if let url, lower == url.absoluteString.lowercased() { return nil }
        if blockedTitles.contains(lower) { return nil }
        return text
    }

    static func cleanDescription(_ raw: String, title: String? = nil, url: URL? = nil) -> String? {
        let text = collapseWhitespace(decode(raw))
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if isOnlyURLs(text) { return nil }
        if let url, lower == url.absoluteString.lowercased() { return nil }
        if let title, lower == title.lowercased() { return nil }
        if blockedTitles.contains(lower) { return nil }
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
        let ns = html as NSString
        for match in metaTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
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

// MARK: - Chunked Head-Only / Bounded-Image URLSession Delegate

private final class LinkStreamDelegate: NSObject, URLSessionDataDelegate, Sendable {
    enum Kind: Sendable {
        case html(maxBytes: Int)
        case image(maxBytes: Int)
        case json(maxBytes: Int)
    }

    private struct TaskState {
        let kind: Kind
        var data = Data()
        var response: HTTPURLResponse?
        var finished = false
        var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    }

    private let redirects: PublicPageRedirects
    private let policy: PublicFetchPolicy
    private let state = OSAllocatedUnfairLock(initialState: [Int: TaskState]())
    private static let headCloseBytes = Array("</head>".utf8)

    init(policy: PublicFetchPolicy = .shared) {
        self.policy = policy
        self.redirects = PublicPageRedirects(policy: policy)
        super.init()
    }

    func fetch(request: URLRequest, on session: URLSession, kind: Kind) async throws -> (Data, HTTPURLResponse) {
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldResumeCancelled = state.withLock { tasks -> Bool in
                    if Task.isCancelled { return true }
                    tasks[id] = TaskState(kind: kind, continuation: continuation)
                    return false
                }
                if shouldResumeCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                task.resume()
            }
        } onCancel: {
            let continuation = state.withLock { tasks -> CheckedContinuation<(Data, HTTPURLResponse), Error>? in
                guard var entry = tasks.removeValue(forKey: id), !entry.finished else { return nil }
                entry.finished = true
                return entry.continuation
            }
            task.cancel()
            continuation?.resume(throwing: CancellationError())
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirects.urlSession(session, task: task, willPerformHTTPRedirection: response,
                             newRequest: request, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let finalURL = http.url, policy.allows(finalURL) else {
            fail(taskID: id, error: URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        let allowed = state.withLock { tasks -> Bool in
            guard var entry = tasks[id], !entry.finished else { return false }
            let mime = http.mimeType?.lowercased() ?? ""
            switch entry.kind {
            case .html:
                guard mime == "text/html" || mime == "application/xhtml+xml" else { return false }
            case .image(let maxBytes):
                if http.expectedContentLength > Int64(maxBytes) { return false }
                if mime.hasPrefix("text/") || mime == "application/json" || mime == "application/javascript" || mime == "application/xhtml+xml" {
                    return false
                }
            case .json(let maxBytes):
                if http.expectedContentLength > Int64(maxBytes) { return false }
                if mime == "text/html" || mime == "application/xhtml+xml" { return false }
            }
            entry.response = http
            tasks[id] = entry
            return true
        }
        if allowed {
            completionHandler(.allow)
        } else {
            fail(taskID: id, error: URLError(.badServerResponse))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        enum Action {
            case keepGoing
            case complete(CheckedContinuation<(Data, HTTPURLResponse), Error>, Data, HTTPURLResponse)
            case fail(CheckedContinuation<(Data, HTTPURLResponse), Error>, Error)
        }

        let action = state.withLock { tasks -> Action in
            guard var entry = tasks[id], !entry.finished else { return .keepGoing }
            let oldCount = entry.data.count
            entry.data.append(data)
            switch entry.kind {
            case .html(let maxBytes):
                let reachedCap = entry.data.count >= maxBytes
                let foundHeadClose = Self.containsHeadClose(in: entry.data, from: max(0, oldCount - 8))
                if reachedCap || foundHeadClose {
                    if reachedCap && entry.data.count > maxBytes {
                        entry.data = entry.data.prefix(maxBytes)
                    }
                    entry.finished = true
                    let continuation = entry.continuation
                    entry.continuation = nil
                    tasks[id] = entry
                    if let continuation, let response = entry.response {
                        return .complete(continuation, entry.data, response)
                    }
                } else {
                    tasks[id] = entry
                }
                return .keepGoing

            case .image(let maxBytes), .json(let maxBytes):
                if entry.data.count > maxBytes {
                    entry.finished = true
                    let continuation = entry.continuation
                    entry.continuation = nil
                    tasks[id] = entry
                    if let continuation {
                        return .fail(continuation, URLError(.dataLengthExceedsMaximum))
                    }
                } else {
                    tasks[id] = entry
                }
                return .keepGoing
            }
        }

        switch action {
        case .keepGoing:
            break
        case .complete(let continuation, let payload, let response):
            dataTask.cancel()
            continuation.resume(returning: (payload, response))
        case .fail(let continuation, let error):
            dataTask.cancel()
            continuation.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let entry = state.withLock { tasks -> TaskState? in
            guard var existing = tasks.removeValue(forKey: id), !existing.finished else { return nil }
            existing.finished = true
            return existing
        }
        guard let continuation = entry?.continuation else { return }
        if let error {
            continuation.resume(throwing: error)
        } else if let response = entry?.response {
            continuation.resume(returning: (entry?.data ?? Data(), response))
        } else {
            continuation.resume(throwing: URLError(.badServerResponse))
        }
    }

    private func fail(taskID: Int, error: Error) {
        let continuation = state.withLock { tasks -> CheckedContinuation<(Data, HTTPURLResponse), Error>? in
            guard var entry = tasks.removeValue(forKey: taskID), !entry.finished else { return nil }
            entry.finished = true
            return entry.continuation
        }
        continuation?.resume(throwing: error)
    }

    /// Case-insensitive ASCII search for `</head>` starting near the newly arrived chunk.
    private static func containsHeadClose(in data: Data, from start: Int) -> Bool {
        let needle = headCloseBytes
        let count = data.count
        guard count >= needle.count, start < count else { return false }
        let limit = count - needle.count
        guard start <= limit else { return false }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            for i in start...limit {
                if ptr[i] == 0x3C && ptr[i + 1] == 0x2F { // "</"
                    var matched = true
                    for j in 2..<needle.count {
                        var b = ptr[i + j]
                        if b >= 0x41 && b <= 0x5A { b += 32 } // ASCII tolower
                        if b != needle[j] { matched = false; break }
                    }
                    if matched { return true }
                }
            }
            return false
        }
    }
}
