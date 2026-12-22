import AppKit
import ImageIO
import os
import SwiftUI
import Theme
import ToolService

/// Chooses the single web link a chat message turns into a preview card.
///
/// The agent prompt keeps two kinds of links apart: paragraph-end `[来源](URL)` citations that render
/// as source badges, and deliberate direct links (a bare URL or `[名称](URL)`) meant to be opened.
/// Replies only card the latter, so routine sourced answers stay free of cards.
enum ChatLinkCardCandidate {
    private static let fencedCodeRegex = try! NSRegularExpression(pattern: #"(?s)(?:```|~~~).*?(?:```|~~~)"#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"`[^`\n]*`"#)
    private static let imageSyntaxRegex = try! NSRegularExpression(pattern: #"!\[[^\]]*\]\([^)]*\)"#)
    private static let linkSyntaxRegex = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(\s*<?([^()\s>]+)>?[^)]*\)"#)
    /// ASCII RFC-3986 URL characters so immediately-following CJK prose/punctuation (without a space)
    /// is never swallowed into the URL.
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+"#)
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?]}»\"'")
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "svg", "ico", "avif", "tif", "tiff"
    ]

    private struct FirstLinkCacheKey: Hashable {
        let text: String
        let skippingCitations: Bool
    }
    private enum CachedLink {
        case missing
        case url(URL)
    }
    @MainActor private static var firstLinkCache: [FirstLinkCacheKey: CachedLink] = [:]
    @MainActor private static var firstLinkCacheOrder: [FirstLinkCacheKey] = []
    private static let firstLinkCacheLimit = 256

    #if DEBUG
    @MainActor static var firstLinkCacheCounts: (entries: Int, ordered: Int) {
        (firstLinkCache.count, firstLinkCacheOrder.count)
    }
    #endif

    /// The first link worth a card, in reading order. Code, inline code and Markdown images never qualify.
    ///
    /// Replies skip every URL the transcript already collapses into a source badge, so the exclusion
    /// matches what the reader actually sees rather than a second guess at the prompt's conventions.
    @MainActor
    static func firstLink(in text: String, skippingCitations: Bool) -> URL? {
        guard !text.isEmpty, text.range(of: "http", options: .caseInsensitive) != nil else { return nil }
        let cacheKey = FirstLinkCacheKey(text: text, skippingCitations: skippingCitations)
        if let cached = firstLinkCache[cacheKey] {
            switch cached {
            case .missing: return nil
            case .url(let url): return url
            }
        }
        var working = blanking(fencedCodeRegex, in: text)
        let badgeURLs: Set<URL> = skippingCitations ? badgeURLs(in: working) : []
        working = blanking(inlineCodeRegex, in: working)
        working = blanking(imageSyntaxRegex, in: working)

        var candidates: [(location: Int, url: URL, isCitation: Bool)] = []
        for match in linkSyntaxRegex.matches(in: working, range: NSRange(location: 0, length: (working as NSString).length)) {
            guard let labelRange = Range(match.range(at: 1), in: working),
                  let destinationRange = Range(match.range(at: 2), in: working),
                  let url = eligible(String(working[destinationRange])) else { continue }
            candidates.append((match.range.location, url, ChatSourceTextView.isCitation(String(working[labelRange]))))
        }

        // Blank inline links first so the bare-URL pass cannot re-add a link already classified by its label.
        working = blanking(linkSyntaxRegex, in: working)
        for match in bareURLRegex.matches(in: working, range: NSRange(location: 0, length: (working as NSString).length)) {
            guard let range = Range(match.range, in: working) else { continue }
            let raw = trimTrailingPunctuation(String(working[range]))
            guard let url = eligible(raw) else { continue }
            candidates.append((match.range.location, url, false))
        }

        var resolved: URL?
        for candidate in candidates.sorted(by: { $0.location < $1.location }) {
            if skippingCitations, candidate.isCitation || badgeURLs.contains(candidate.url) { continue }
            resolved = candidate.url
            break
        }
        if firstLinkCacheOrder.count >= firstLinkCacheLimit, let oldest = firstLinkCacheOrder.first {
            firstLinkCacheOrder.removeFirst()
            firstLinkCache.removeValue(forKey: oldest)
        }
        firstLinkCacheOrder.append(cacheKey)
        firstLinkCache[cacheKey] = resolved.map(CachedLink.url) ?? .missing
        return resolved
    }

    @MainActor
    private static func badgeURLs(in textWithoutFences: String) -> Set<URL> {
        var result: Set<URL> = []
        var blockLines: [String] = []
        func flushBlock() {
            guard !blockLines.isEmpty else { return }
            if blockLines.count > 1 {
                let joined = blockLines.joined(separator: "\n")
                if joined.contains("](") || joined.contains("http") {
                    result.formUnion(ChatSourceTextView.sources(in: ChatInlineText.parsed(joined)))
                }
            }
            blockLines.removeAll(keepingCapacity: true)
        }
        for rawLine in textWithoutFences.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushBlock()
                continue
            }
            let normalized = stripBlockPrefix(trimmed)
            blockLines.append(normalized)
            if normalized.contains("](") || normalized.contains("http") {
                result.formUnion(ChatSourceTextView.sources(in: ChatInlineText.parsed(normalized)))
            }
        }
        flushBlock()
        return result
    }

    private static func stripBlockPrefix(_ line: String) -> String {
        var rest = line[...]
        while true {
            if rest.first == ">" {
                rest = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
                continue
            }
            if let first = rest.first, (first == "-" || first == "*" || first == "+") {
                let after = rest.dropFirst()
                if after.first == " " || after.first == "\t" {
                    rest = after.drop(while: { $0 == " " || $0 == "\t" })
                    continue
                }
            }
            let digits = rest.prefix(while: { $0.isNumber })
            if !digits.isEmpty {
                let afterDigits = rest.dropFirst(digits.count)
                if let punct = afterDigits.first, (punct == "." || punct == ")") {
                    let afterPunct = afterDigits.dropFirst()
                    if afterPunct.first == " " || afterPunct.first == "\t" {
                        rest = afterPunct.drop(while: { $0 == " " || $0 == "\t" })
                        continue
                    }
                }
            }
            break
        }
        return String(rest)
    }

    /// Strips sentence-ending punctuation and unmatched closing parentheses while keeping balanced
    /// parentheses such as Wikipedia article URLs intact.
    private static func trimTrailingPunctuation(_ candidate: String) -> String {
        var raw = candidate
        while let last = raw.last {
            if last == ")" {
                let opens = raw.filter { $0 == "(" }.count
                let closes = raw.filter { $0 == ")" }.count
                if closes > opens {
                    raw.removeLast()
                    continue
                }
                break
            }
            if let scalar = last.unicodeScalars.first, trailingPunctuation.contains(scalar) {
                raw.removeLast()
                continue
            }
            break
        }
        return raw
    }

    private static func eligible(_ raw: String) -> URL? {
        guard let url = URL(string: raw), ChatImageService.supports(url) else { return nil }
        guard !imageExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    /// Overwrite matches with spaces so later passes keep the original offsets.
    private static func blanking(_ regex: NSRegularExpression, in text: String) -> String {
        var result = text
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: String(repeating: " ", count: match.range.length))
        }
        return result
    }

    /// Mirrors `ChatBubble`'s candidate extraction so prefetching and collapse guards match rendered cards.
    @MainActor
    static func firstLink(for item: ChatItem) -> URL? {
        switch item.kind {
        case .user:
            let bodyText: String
            if let segments = item.segments, !segments.isEmpty {
                let textOnly = segments.compactMap { segment -> String? in
                    if case .text(let value) = segment { return value }
                    return nil
                }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                bodyText = textOnly.isEmpty ? item.text : textOnly
            } else {
                bodyText = item.text
            }
            return firstLink(in: bodyText, skippingCitations: false)
        case .assistant:
            guard item.id != "streaming" else { return nil }
            return firstLink(in: item.text, skippingCitations: true)
        default:
            return nil
        }
    }
}

/// Vertical position of a message relative to the transcript's visible scroll viewport.
enum TranscriptCardPlacement: Equatable, Sendable {
    case above
    case visible
    case below
}

/// Bridges transcript scroll-anchor preservation into async-height views (such as `ChatLinkCard`)
/// without attaching per-scroll-frame geometry observers to every card.
struct TranscriptLayoutStabilizer: Sendable {
    let placement: @MainActor @Sendable (String?) -> TranscriptCardPlacement
    let isScrolling: @MainActor @Sendable () -> Bool
    let stabilize: @MainActor @Sendable (@escaping @MainActor () -> Void) -> Void
}

private struct TranscriptLayoutStabilizerKey: EnvironmentKey {
    static let defaultValue: TranscriptLayoutStabilizer? = nil
}

extension EnvironmentValues {
    var transcriptLayoutStabilizer: TranscriptLayoutStabilizer? {
        get { self[TranscriptLayoutStabilizerKey.self] }
        set { self[TranscriptLayoutStabilizerKey.self] = newValue }
    }
}

/// Bounded main-actor LRU cache for decoded link cover images, lightweight cover geometry, and card settlement state.
/// Strictly in-memory (zero disk usage) so bitmap eviction or idle teardown never causes shrink-then-expand jitter.
@MainActor
private final class ChatLinkCoverCache {
    static let shared = ChatLinkCoverCache()
    static let limit = 64
    private static let faviconLimit = 64
    private static let stateLimit = 512

    private struct CachedFavicon {
        let image: NSImage
        let byteCount: Int
    }

    private struct InFlightCover {
        let id: UUID
        let task: Task<NSImage?, Never>
    }

    private var images: [URL: NSImage] = [:]
    private var order: [URL] = []
    private var favicons: [String: CachedFavicon] = [:]
    private var faviconOrder: [String] = []
    private var coverSizes: [URL: NSSize] = [:]
    private var coverSizeOrder: [URL] = []
    private var failedCovers: Set<URL> = []
    private var failedCoverOrder: [URL] = []
    private var completedCards: Set<URL> = []
    private var completedCardOrder: [URL] = []
    private var inFlightCovers: [URL: InFlightCover] = [:]

    var cachedBitmapCount: Int {
        images.count + favicons.count
    }

    func hasBitmap(for url: URL) -> Bool {
        images[url] != nil
    }

    func image(for url: URL) -> NSImage? {
        guard let existing = images[url] else { return nil }
        if order.last != url, let idx = order.firstIndex(of: url) {
            order.remove(at: idx)
            order.append(url)
        }
        return existing
    }

    func store(_ image: NSImage, for url: URL, recordCoverSize: Bool = false) {
        failedCovers.remove(url)
        if let idx = order.firstIndex(of: url) {
            order.remove(at: idx)
        }
        order.append(url)
        images[url] = image
        while order.count > Self.limit {
            let oldest = order.removeFirst()
            images.removeValue(forKey: oldest)
        }
        if recordCoverSize {
            storeCoverSize(image.size, for: url)
        }
    }

    func coverSize(for url: URL) -> NSSize? {
        if let size = coverSizes[url] {
            if coverSizeOrder.last != url, let idx = coverSizeOrder.firstIndex(of: url) {
                coverSizeOrder.remove(at: idx)
                coverSizeOrder.append(url)
            }
            return size
        }
        if let dims = ChatImageService.shared.cachedIllustrationDisplayDimensions(for: url),
           dims.width > 0, dims.height > 0 {
            let size = NSSize(width: dims.width, height: dims.height)
            storeCoverSize(size, for: url)
            return size
        }
        return nil
    }

    func storeCoverSize(_ size: NSSize, for url: URL) {
        guard size.width > 0, size.height > 0 else { return }
        failedCovers.remove(url)
        if let idx = coverSizeOrder.firstIndex(of: url) {
            coverSizeOrder.remove(at: idx)
        }
        coverSizeOrder.append(url)
        coverSizes[url] = size
        while coverSizeOrder.count > Self.stateLimit {
            let oldest = coverSizeOrder.removeFirst()
            coverSizes.removeValue(forKey: oldest)
        }
    }

    func favicon(for url: URL, data: Data) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let key = Self.faviconCacheKey(for: url)
        if let existing = favicons[key], existing.byteCount == data.count {
            if faviconOrder.last != key, let idx = faviconOrder.firstIndex(of: key) {
                faviconOrder.remove(at: idx)
                faviconOrder.append(key)
            }
            return existing.image
        }
        guard let decoded = NSImage(data: data) else { return nil }
        if let idx = faviconOrder.firstIndex(of: key) {
            faviconOrder.remove(at: idx)
        }
        faviconOrder.append(key)
        favicons[key] = CachedFavicon(image: decoded, byteCount: data.count)
        while faviconOrder.count > Self.faviconLimit {
            let oldest = faviconOrder.removeFirst()
            favicons.removeValue(forKey: oldest)
        }
        return decoded
    }

    private static func faviconCacheKey(for url: URL) -> String {
        if let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() {
            if let port = url.port {
                return "\(scheme)://\(host):\(port)"
            }
            return "\(scheme)://\(host)"
        }
        return url.absoluteString
    }

    func hasFailedCover(for url: URL) -> Bool {
        if failedCovers.contains(url) { return true }
        if ChatImageService.shared.hasRejectedIllustration(for: url) {
            markFailedCover(for: url)
            return true
        }
        return false
    }

    func markFailedCover(for url: URL) {
        if coverSizes.removeValue(forKey: url) != nil,
           let idx = coverSizeOrder.firstIndex(of: url) {
            coverSizeOrder.remove(at: idx)
        }
        guard !failedCovers.contains(url) else { return }
        failedCovers.insert(url)
        failedCoverOrder.append(url)
        while failedCoverOrder.count > Self.stateLimit {
            let oldest = failedCoverOrder.removeFirst()
            failedCovers.remove(oldest)
        }
    }

    func hasCompletedCard(for url: URL) -> Bool {
        completedCards.contains(url)
    }

    func markCompletedCard(for url: URL) {
        if completedCards.contains(url) {
            if completedCardOrder.last != url, let idx = completedCardOrder.firstIndex(of: url) {
                completedCardOrder.remove(at: idx)
                completedCardOrder.append(url)
            }
            return
        }
        completedCards.insert(url)
        completedCardOrder.append(url)
        while completedCardOrder.count > Self.stateLimit {
            let oldest = completedCardOrder.removeFirst()
            completedCards.remove(oldest)
        }
    }

    func inFlightCoverTask(for url: URL) -> Task<NSImage?, Never>? {
        inFlightCovers[url]?.task
    }

    func setInFlightCoverTask(_ task: Task<NSImage?, Never>, id: UUID, for url: URL) {
        inFlightCovers[url] = InFlightCover(id: id, task: task)
    }

    func clearInFlightCoverTask(id: UUID, for url: URL) {
        if inFlightCovers[url]?.id == id {
            inFlightCovers.removeValue(forKey: url)
        }
    }

    func purgeImages(includeState: Bool = false) {
        for entry in inFlightCovers.values {
            entry.task.cancel()
        }
        inFlightCovers.removeAll()
        images.removeAll()
        order.removeAll()
        favicons.removeAll()
        faviconOrder.removeAll()
        if includeState {
            coverSizes.removeAll()
            coverSizeOrder.removeAll()
            failedCovers.removeAll()
            failedCoverOrder.removeAll()
            completedCards.removeAll()
            completedCardOrder.removeAll()
        }
    }
}

/// Visual surface tone for a link preview card so user-sent links inherit the user bubble tint.
enum ChatLinkCardTone: Equatable {
    case assistant
    case user(BrandColor)

    var bubbleSide: ChatBubbleSide {
        switch self {
        case .assistant: .leading
        case .user: .trailing
        }
    }
}

/// Preview card for the first link in a message:
/// - Inset social post card (Muse style) for X/Twitter posts & threads, Weibo posts, and coverless Xiaohongshu notes.
/// - Cover-image card when an article/video/photo-note Open Graph cover image is available.
/// - Inset snippet card for coverless general web pages that expose a meaningful description.
/// - Compact favicon + domain + title card when neither a cover image nor excerpt exists (or page is unreachable).
/// Connects seamlessly to its parent message bubble via `ChatBubbleGrouping`.
struct ChatLinkCard: View {
    enum StageMode: Equatable {
        case post(ChatLinkService.PostPreview)
        case cover
        case snippet(String)
        case compact
    }

    let url: URL
    var tone: ChatLinkCardTone = .assistant
    var grouping: ChatBubbleGrouping = .solo
    /// Applied only while the card is visible so pending fetches add zero gap to parent stacks.
    var topSpacing: CGFloat = 0
    /// AI replies need a way to take the address with them; the user's own message already has the text.
    var allowsCopy: Bool = false
    /// Parent transcript item ID so offscreen height changes can compensate scroll position in O(1).
    var messageID: String? = nil
    var onVisibilityChange: ((Bool) -> Void)? = nil
    var onCopy: (() -> Void)? = nil
    var onReply: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil

    static let width: CGFloat = 320
    static let cornerRadius: CGFloat = 16
    static let coverHeight: CGFloat = 168
    static let minCoverHeight: CGFloat = 112
    static let coverInset: CGFloat = 6
    static let titleFontSize: CGFloat = 14
    static let metaFontSize: CGFloat = 12
    static let descriptionFontSize: CGFloat = 12.5
    static let minSnippetLength: Int = 12
    /// Gap between the card's stacked text rows (domain / title / description) so blocks breathe.
    static let textBlockSpacing: CGFloat = 8
    /// Extra leading inside a wrapped title; default line height packs CJK lines too tightly.
    static let titleLineSpacing: CGFloat = 2.5
    /// Extra leading inside the wrapped description, which reads worst at 12.5pt.
    static let descriptionLineSpacing: CGFloat = 4
    private static let coverFaviconSize: CGFloat = 14
    private static let compactFaviconSize: CGFloat = 16
    private static let postAvatarSize: CGFloat = 28
    private static let postBadgeSize: CGFloat = 12
    private static let copyIconSize: CGFloat = 14
    private static let copyButtonSize: CGFloat = 24

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptLayoutStabilizer) private var layoutStabilizer
    @State private var preview: ChatLinkService.Preview?
    @State private var cover: NSImage?
    @State private var coverSize: NSSize?
    @State private var postAvatar: NSImage?
    @State private var postBadge: NSImage?
    @State private var loadCompleted: Bool
    @State private var allowUnresolvedCover: Bool
    @State private var copyFeedbackID: UUID?

    private static let initialCoverSettleBudget: Duration = .milliseconds(1500)

    init(url: URL, tone: ChatLinkCardTone = .assistant, grouping: ChatBubbleGrouping = .solo,
         topSpacing: CGFloat = 0, allowsCopy: Bool = false, messageID: String? = nil,
         onVisibilityChange: ((Bool) -> Void)? = nil, onCopy: (() -> Void)? = nil,
         onReply: (() -> Void)? = nil, onShare: (() -> Void)? = nil) {
        self.url = url
        self.tone = tone
        self.grouping = grouping
        self.topSpacing = topSpacing
        self.allowsCopy = allowsCopy
        self.messageID = messageID
        self.onVisibilityChange = onVisibilityChange
        self.onCopy = onCopy
        self.onReply = onReply
        self.onShare = onShare
        let cached = ChatLinkService.shared.cachedPreview(for: url)
        let completed = ChatLinkService.shared.hasCompletedLookup(for: url)
            || ChatLinkCoverCache.shared.hasCompletedCard(for: url)
        _preview = State(initialValue: cached)
        let skipsCover = cached?.post?.prefersOverCoverImage == true
        let initialCover = skipsCover ? nil : cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        let initialCoverSize = skipsCover ? nil : (initialCover?.size ?? cached?.image.flatMap { ChatLinkCoverCache.shared.coverSize(for: $0) })
        _cover = State(initialValue: initialCover)
        _coverSize = State(initialValue: initialCoverSize)
        _postAvatar = State(initialValue: cached?.post?.authorAvatar.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
        _postBadge = State(initialValue: cached?.post?.badgeURL.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
        _loadCompleted = State(initialValue: completed)
        _allowUnresolvedCover = State(initialValue: false)
    }

    /// Builds concise markdown quote text for replying to or sharing a link preview card.
    static func replyQuoteText(url: URL, preview: ChatLinkService.Preview?) -> String {
        let titleCandidates = [
            preview?.title,
            preview?.post?.authorName,
            preview?.siteName
        ]
        let title = titleCandidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }

        let excerptCandidates = [
            preview?.post?.text,
            preview?.description
        ]
        let excerpt = excerptCandidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0 != title }

        var lines: [String] = []
        if let title {
            let escaped = title
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            lines.append("[\(escaped)](\(url.absoluteString))")
        } else {
            lines.append(url.absoluteString)
        }
        if let excerpt {
            lines.append(excerpt)
        }
        return lines.joined(separator: "\n")
    }

    @MainActor
    static func replyQuoteText(for url: URL) -> String {
        replyQuoteText(url: url, preview: ChatLinkService.shared.cachedPreview(for: url))
    }

    @MainActor
    static func purgeImageCache(includeState: Bool = false) {
        ChatLinkCoverCache.shared.purgeImages(includeState: includeState)
    }

    @MainActor
    static var cachedBitmapCount: Int {
        ChatLinkCoverCache.shared.cachedBitmapCount
    }

    @MainActor
    static var bitmapCacheLimit: Int {
        ChatLinkCoverCache.limit
    }

    @MainActor
    static func hasCachedBitmap(for imageURL: URL) -> Bool {
        ChatLinkCoverCache.shared.hasBitmap(for: imageURL)
    }

    @MainActor
    static func cachedCoverSize(for imageURL: URL) -> NSSize? {
        ChatLinkCoverCache.shared.coverSize(for: imageURL)
    }

    @MainActor
    static func storeCoverBitmap(_ image: NSImage, for imageURL: URL) {
        ChatLinkCoverCache.shared.store(image, for: imageURL, recordCoverSize: true)
    }

    /// Shares the decoded OG cover bitmap and resolution pipeline with other preview surfaces (e.g. clipboard detail).
    @MainActor
    static func cachedCoverImage(for imageURL: URL) -> NSImage? {
        ChatLinkCoverCache.shared.image(for: imageURL)
    }

    @MainActor
    static func loadCoverImage(for imageURL: URL) async -> NSImage? {
        await resolveCover(from: imageURL)
    }

    /// Installs a controllable in-flight cover resolution gate (used by scroll-anchor concurrency regressions).
    @MainActor
    static func holdCoverResolution(for imageURL: URL) -> @MainActor (NSImage?) -> Void {
        let taskID = UUID()
        var continuationRef: CheckedContinuation<NSImage?, Never>?
        let task = Task<NSImage?, Never> { @MainActor in
            defer { ChatLinkCoverCache.shared.clearInFlightCoverTask(id: taskID, for: imageURL) }
            let resolved = await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
                continuationRef = continuation
            }
            guard !Task.isCancelled else { return nil }
            if let resolved {
                ChatLinkCoverCache.shared.store(resolved, for: imageURL, recordCoverSize: true)
                return resolved
            } else {
                ChatLinkCoverCache.shared.markFailedCover(for: imageURL)
                return nil
            }
        }
        ChatLinkCoverCache.shared.setInFlightCoverTask(task, id: taskID, for: imageURL)
        return { image in
            continuationRef?.resume(returning: image)
            continuationRef = nil
        }
    }

    @MainActor
    private static func isCoverSettled(for coverURL: URL) -> Bool {
        ChatLinkCoverCache.shared.image(for: coverURL) != nil
            || ChatLinkCoverCache.shared.coverSize(for: coverURL) != nil
            || ChatLinkCoverCache.shared.hasFailedCover(for: coverURL)
    }

    /// True when cached metadata or a completed lookup already guarantees the card renders immediately
    /// at a stable stage without waiting on an unresolved cover image probe.
    @MainActor
    static func hasCachedContent(for url: URL) -> Bool {
        let cached = ChatLinkService.shared.cachedPreview(for: url)
        if let cached,
           cached.post?.prefersOverCoverImage != true,
           let coverURL = cached.image,
           !isCoverSettled(for: coverURL) {
            return false
        }
        if ChatLinkService.shared.hasCompletedLookup(for: url)
            || ChatLinkCoverCache.shared.hasCompletedCard(for: url) { return true }
        guard let cached else { return false }
        if cached.title != nil || cached.post != nil { return true }
        if cached.post?.prefersOverCoverImage != true, let image = cached.image {
            return isCoverSettled(for: image)
        }
        return false
    }

    /// True once the card's vertical layout (metadata and cover geometry/failure state) has settled in memory.
    /// Remains true even after decoded `NSImage` bitmaps are purged or LRU-evicted.
    @MainActor
    static func isLayoutSettled(for url: URL) -> Bool {
        let completed = ChatLinkService.shared.hasCompletedLookup(for: url)
            || ChatLinkCoverCache.shared.hasCompletedCard(for: url)
        guard completed else { return false }
        guard let cached = ChatLinkService.shared.cachedPreview(for: url) else { return true }
        if cached.post?.prefersOverCoverImage != true, let coverURL = cached.image {
            return isCoverSettled(for: coverURL)
        }
        return true
    }

    @MainActor
    private static func needsPrefetch(for url: URL) -> Bool {
        if !isLayoutSettled(for: url) { return true }
        guard let cached = ChatLinkService.shared.cachedPreview(for: url) else { return false }
        if cached.post?.prefersOverCoverImage != true,
           let coverURL = cached.image,
           !ChatLinkCoverCache.shared.hasBitmap(for: coverURL),
           !ChatLinkCoverCache.shared.hasFailedCover(for: coverURL) {
            return true
        }
        if let avatarURL = cached.post?.authorAvatar,
           !ChatLinkCoverCache.shared.hasBitmap(for: avatarURL) {
            return true
        }
        if let badgeURL = cached.post?.badgeURL,
           !ChatLinkCoverCache.shared.hasBitmap(for: badgeURL) {
            return true
        }
        return false
    }

    /// Warms link metadata and cover/avatar images purely in memory (zero disk) with bounded concurrency
    /// so cards render at their final height and bitmap readiness before the user scrolls to them.
    static func prefetch(_ urls: [URL], concurrency: Int = 3) async {
        var seen: Set<URL> = []
        var pending: [URL] = []
        for url in urls where ChatImageService.supports(url) {
            if seen.insert(url).inserted {
                let shouldWarm = await MainActor.run { needsPrefetch(for: url) }
                if shouldWarm { pending.append(url) }
            }
        }
        guard !pending.isEmpty else { return }
        let limit = max(1, min(concurrency, pending.count))
        await withTaskGroup(of: Void.self) { group in
            var iterator = pending.makeIterator()
            for _ in 0..<limit {
                if let url = iterator.next() {
                    group.addTask { await prefetchSingle(url) }
                }
            }
            for await _ in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if let next = iterator.next() {
                    group.addTask { await prefetchSingle(next) }
                }
            }
        }
    }

    private static func prefetchSingle(_ url: URL) async {
        guard !Task.isCancelled else { return }
        let preview: ChatLinkService.Preview?
        let hadCompletedLookup = ChatLinkService.shared.hasCompletedLookup(for: url)
        if hadCompletedLookup {
            preview = ChatLinkService.shared.cachedPreview(for: url)
        } else {
            preview = try? await ChatLinkService.shared.preview(for: url)
        }
        guard !Task.isCancelled else { return }
        guard let preview else {
            await MainActor.run { ChatLinkCoverCache.shared.markCompletedCard(for: url) }
            return
        }
        if preview.post?.prefersOverCoverImage != true, let coverURL = preview.image {
            _ = await resolveCover(from: coverURL)
            guard !Task.isCancelled else { return }
        }
        if let avatarURL = preview.post?.authorAvatar {
            _ = await resolveAuxiliaryImage(from: avatarURL)
            guard !Task.isCancelled else { return }
        }
        if let badgeURL = preview.post?.badgeURL {
            _ = await resolveAuxiliaryImage(from: badgeURL)
            guard !Task.isCancelled else { return }
        }
        await MainActor.run {
            ChatLinkCoverCache.shared.markCompletedCard(for: url)
        }
    }

    /// Eagerly decompresses image bytes into a backed `CGImage` off the main thread so scroll frames never stall.
    nonisolated private static func decodeBitmapOffMainActor(_ data: Data) async -> (CGImage, NSSize)? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
                      kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary),
                  cgImage.width > 0, cgImage.height > 0 else {
                return nil
            }
            return (cgImage, NSSize(width: cgImage.width, height: cgImage.height))
        }.value
    }

    /// Deduplicated cover resolution that populates both `ChatLinkCoverCache.coverSizes` and `images`.
    @MainActor
    private static func resolveCover(from imageURL: URL) async -> NSImage? {
        if let cached = ChatLinkCoverCache.shared.image(for: imageURL) {
            if ChatLinkCoverCache.shared.coverSize(for: imageURL) == nil {
                ChatLinkCoverCache.shared.storeCoverSize(cached.size, for: imageURL)
            }
            return cached
        }
        if ChatLinkCoverCache.shared.hasFailedCover(for: imageURL) {
            return nil
        }
        if let existingTask = ChatLinkCoverCache.shared.inFlightCoverTask(for: imageURL) {
            return await existingTask.value
        }
        let taskID = UUID()
        let task = Task<NSImage?, Never> { @MainActor in
            defer { ChatLinkCoverCache.shared.clearInFlightCoverTask(id: taskID, for: imageURL) }
            guard (try? await ChatImageService.shared.illustrationDimensions(from: imageURL)) != nil else {
                if !Task.isCancelled {
                    ChatLinkCoverCache.shared.markFailedCover(for: imageURL)
                }
                return nil
            }
            guard !Task.isCancelled else { return nil }
            if let dims = ChatImageService.shared.cachedIllustrationDisplayDimensions(for: imageURL),
               dims.width > 0, dims.height > 0 {
                ChatLinkCoverCache.shared.storeCoverSize(NSSize(width: dims.width, height: dims.height), for: imageURL)
            }
            guard let data = try? await ChatImageService.shared.imageData(from: imageURL),
                  !Task.isCancelled else {
                if !Task.isCancelled {
                    ChatLinkCoverCache.shared.markFailedCover(for: imageURL)
                }
                return nil
            }
            guard let (cgImage, pixelSize) = await decodeBitmapOffMainActor(data) else {
                if !Task.isCancelled {
                    ChatLinkCoverCache.shared.markFailedCover(for: imageURL)
                }
                return nil
            }
            guard !Task.isCancelled else { return nil }
            let decoded = NSImage(cgImage: cgImage, size: pixelSize)
            ChatLinkCoverCache.shared.store(decoded, for: imageURL, recordCoverSize: true)
            return decoded
        }
        ChatLinkCoverCache.shared.setInFlightCoverTask(task, id: taskID, for: imageURL)
        return await task.value
    }

    @MainActor
    private static func resolveAuxiliaryImage(from imageURL: URL) async -> NSImage? {
        if let cached = ChatLinkCoverCache.shared.image(for: imageURL) {
            return cached
        }
        guard let data = try? await ChatImageService.shared.imageData(from: imageURL),
              !Task.isCancelled,
              let (cgImage, pixelSize) = await decodeBitmapOffMainActor(data),
              !Task.isCancelled else {
            return nil
        }
        let decoded = NSImage(cgImage: cgImage, size: pixelSize)
        ChatLinkCoverCache.shared.store(decoded, for: imageURL)
        return decoded
    }

    /// Waits up to `budget` for `coverURL` to resolve or fail without cancelling the shared cover task on timeout.
    @MainActor
    private static func waitForCoverSettlement(from coverURL: URL, budget: Duration) async -> Bool {
        if isCoverSettled(for: coverURL) { return true }
        let coverTask = Task { @MainActor in
            _ = await resolveCover(from: coverURL)
            return true
        }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await coverTask.value
            }
            group.addTask {
                try? await Task.sleep(for: budget)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first || isCoverSettled(for: coverURL)
        }
    }

    static func stageMode(for preview: ChatLinkService.Preview?, hasCover: Bool) -> StageMode {
        if let post = preview?.post, post.prefersOverCoverImage, !post.text.isEmpty {
            return .post(post)
        }
        if hasCover {
            return .cover
        }
        if let post = preview?.post, !post.text.isEmpty {
            return .post(post)
        }
        if let description = preview?.description, description.count >= minSnippetLength {
            return .snippet(description)
        }
        return .compact
    }

    private var hasCoverStage: Bool {
        guard preview?.post?.prefersOverCoverImage != true else { return false }
        return cover != nil || coverSize != nil
    }

    private var currentStageMode: StageMode {
        Self.stageMode(for: preview, hasCover: hasCoverStage)
    }

    private var isWaitingForCoverSettlement: Bool {
        guard !allowUnresolvedCover,
              let preview,
              preview.post?.prefersOverCoverImage != true,
              let coverURL = preview.image else {
            return false
        }
        return !hasCoverStage && !ChatLinkCoverCache.shared.hasFailedCover(for: coverURL)
    }

    private var showsCard: Bool {
        if isWaitingForCoverSettlement { return false }
        if loadCompleted { return true }
        guard let preview else { return false }
        return preview.title != nil || hasCoverStage || preview.post != nil
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Concrete zero-size anchor guarantees `.task(id:)` fires even inside LazyVStack
            // when `preview` starts nil (SwiftUI drops modifiers attached to an empty Group).
            Color.clear.frame(width: 0, height: 0)
            if showsCard {
                card()
                    .padding(.top, topSpacing)
                    .transition(.opacity)
            }
        }
        .onAppear { onVisibilityChange?(showsCard) }
        .onChange(of: showsCard) { _, visible in onVisibilityChange?(visible) }
        .task(id: url) { await loadPreview() }
        .task(id: coverFetchKey) { await loadCover(from: coverFetchURL) }
        .task(id: preview?.post?.authorAvatar) { await loadPostAvatar(from: preview?.post?.authorAvatar) }
        .task(id: preview?.post?.badgeURL) { await loadPostBadge(from: preview?.post?.badgeURL) }
    }

    private var coverFetchURL: URL? {
        guard preview?.post?.prefersOverCoverImage != true else { return nil }
        return preview?.image
    }

    private var coverFetchKey: String {
        coverFetchURL?.absoluteString ?? ""
    }

    static func cardCornerRadii(grouping: ChatBubbleGrouping, side: ChatBubbleSide) -> RectangleCornerRadii {
        grouping.cornerRadii(for: side, outerRadius: cornerRadius, linkedRadius: AgentLayout.linkedBubbleCornerRadius)
    }

    static func coverCornerRadii(for cardRadii: RectangleCornerRadii) -> RectangleCornerRadii {
        func inner(_ outer: CGFloat) -> CGFloat {
            outer <= AgentLayout.linkedBubbleCornerRadius
                ? AgentLayout.linkedBubbleCornerRadius
                : max(AgentLayout.linkedBubbleCornerRadius, outer - coverInset)
        }
        return RectangleCornerRadii(
            topLeading: inner(cardRadii.topLeading),
            bottomLeading: inner(cardRadii.bottomLeading),
            bottomTrailing: inner(cardRadii.bottomTrailing),
            topTrailing: inner(cardRadii.topTrailing)
        )
    }

    private func card() -> some View {
        let radii = Self.cardCornerRadii(grouping: grouping, side: tone.bubbleSide)
        let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .circular)
        let mode = currentStageMode
        let hasVisualStage = mode != .compact
        return ZStack(alignment: hasVisualStage ? .bottomTrailing : .topTrailing) {
            Button {
                _ = ToolService.openLauncherURL(url)
            } label: {
                Group {
                    switch mode {
                    case .post(let post):
                        postCardContent(post: post, cardRadii: radii)
                    case .cover:
                        if let effectiveSize = coverSize ?? cover?.size {
                            coverCardContent(cover: cover, displaySize: effectiveSize, cardRadii: radii)
                        } else {
                            compactCardContent()
                        }
                    case .snippet(let excerpt):
                        snippetCardContent(excerpt: excerpt, cardRadii: radii)
                    case .compact:
                        compactCardContent()
                    }
                }
                .frame(width: Self.width, alignment: .leading)
                .background { cardBackground(in: shape) }
                .clipShape(shape)
            }
            .buttonStyle(.pressless)
            // Hover never recolors a link card: only the action cursor responds to the pointer.
            .glassHoverFeedback(in: shape, illumination: false)

            if allowsCopy {
                copyButton
                    .padding(.trailing, 8)
                    .padding(hasVisualStage ? .bottom : .top, hasVisualStage ? 7 : 8)
            }
        }
        .contextMenu {
            Button(NSLocalizedString("打开链接", comment: "")) {
                _ = ToolService.openLauncherURL(url)
            }
            Button(NSLocalizedString("复制链接", comment: "")) {
                if MessageClipboard.copy(url.absoluteString) { onCopy?() }
            }
            if onReply != nil || onShare != nil {
                Divider()
                if let onReply {
                    Button(NSLocalizedString("回复消息", comment: ""), action: onReply)
                }
                if let onShare {
                    Button(NSLocalizedString("分享回复", comment: ""), action: onShare)
                }
            }
        }
        .accessibilityLabel(preview?.title ?? ChatSourceTextView.domain(url))
    }

    /// Rich cover layout (Muse style) when an article/video/photo cover image or its verified geometry is available.
    private func coverCardContent(cover: NSImage?, displaySize: NSSize, cardRadii: RectangleCornerRadii) -> some View {
        let coverShape = UnevenRoundedRectangle(cornerRadii: Self.coverCornerRadii(for: cardRadii), style: .circular)
        let coverWidth = Self.width - Self.coverInset * 2
        let fittedHeight = Self.fittedCoverHeight(for: displaySize, width: coverWidth)
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if let cover {
                    Image(nsImage: cover)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    SolidWindowPalette.linkPreviewStageFill(scheme)
                }
            }
            .frame(width: coverWidth, height: fittedHeight)
            .clipped()
            .clipShape(coverShape)
            .overlay {
                coverShape.strokeBorder(ThemeColor.kBorder, lineWidth: 0.5)
            }
            .padding(.top, Self.coverInset)
            .padding(.horizontal, Self.coverInset)

            stageFooter(title: preview?.title)
        }
    }

    /// Muse-style miniature social post card (X / Weibo / coverless Xiaohongshu):
    /// inset adaptive surface with author identity, platform mark, and multi-line post body fading softly at the bottom.
    private func postCardContent(post: ChatLinkService.PostPreview, cardRadii: RectangleCornerRadii) -> some View {
        let stageShape = UnevenRoundedRectangle(cornerRadii: Self.coverCornerRadii(for: cardRadii), style: .circular)
        let stageFill = SolidWindowPalette.linkPreviewStageFill(scheme)
        let stageWidth = Self.width - Self.coverInset * 2
        let shouldFade = Self.shouldFadeExcerpt(post.text)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    postAvatarView(name: post.authorName)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            if let name = post.authorName, !name.isEmpty {
                                Text(name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ThemeColor.kText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            if post.isVerified {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Self.verifiedColor(for: post.platform))
                            }
                            if let postBadge {
                                Image(nsImage: postBadge)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: Self.postBadgeSize, height: Self.postBadgeSize)
                                    .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                            }
                        }
                        if let handle = post.authorHandle, !handle.isEmpty {
                            Text(handle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 6)

                    if let platform = post.platform {
                        platformMark(for: platform)
                    }
                }

                Text(post.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(3)
                    .lineLimit(7)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, Self.stageBottomPadding(fades: shouldFade))
            .frame(width: stageWidth, alignment: .topLeading)
            .frame(maxHeight: Self.coverHeight, alignment: .topLeading)
            .clipped()
            .background(stageFill)
            .overlay(alignment: .bottom) {
                if shouldFade {
                    stageBottomFade(fill: stageFill, height: 44)
                }
            }
            .clipShape(stageShape)
            .overlay {
                stageShape.strokeBorder(SolidWindowPalette.linkPreviewStageBorder(scheme), lineWidth: 0.5)
            }
            .padding(.top, Self.coverInset)
            .padding(.horizontal, Self.coverInset)

            stageFooter(title: preview?.title ?? post.authorName)
        }
    }

    /// Unified miniature excerpt stage for coverless general web pages with a meaningful description.
    private func snippetCardContent(excerpt: String, cardRadii: RectangleCornerRadii) -> some View {
        let stageShape = UnevenRoundedRectangle(cornerRadii: Self.coverCornerRadii(for: cardRadii), style: .circular)
        let stageFill = SolidWindowPalette.linkPreviewStageFill(scheme)
        let stageWidth = Self.width - Self.coverInset * 2
        let shouldFade = Self.shouldFadeExcerpt(excerpt)
        let sourceLabel = preview?.siteName ?? ChatSourceTextView.domain(url)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    faviconView(size: 15)
                    Text(sourceLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Text(excerpt)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(3.5)
                    .lineLimit(7)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, Self.stageBottomPadding(fades: shouldFade))
            .frame(width: stageWidth, alignment: .topLeading)
            .frame(maxHeight: Self.coverHeight, alignment: .topLeading)
            .clipped()
            .background(stageFill)
            .overlay(alignment: .bottom) {
                if shouldFade {
                    stageBottomFade(fill: stageFill, height: 42)
                }
            }
            .clipShape(stageShape)
            .overlay {
                stageShape.strokeBorder(SolidWindowPalette.linkPreviewStageBorder(scheme), lineWidth: 0.5)
            }
            .padding(.top, Self.coverInset)
            .padding(.horizontal, Self.coverInset)

            stageFooter(title: preview?.title)
        }
    }

    private func stageFooter(title: String?) -> some View {
        VStack(alignment: .leading, spacing: Self.textBlockSpacing) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: Self.titleFontSize, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(Self.titleLineSpacing)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                faviconView(size: Self.coverFaviconSize)
                Text(ChatSourceTextView.domain(url))
                    .font(.system(size: Self.metaFontSize))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.trailing, allowsCopy ? Self.copyButtonSize + 6 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 11)
    }

    @ViewBuilder
    private func postAvatarView(name: String?) -> some View {
        if let postAvatar {
            Image(nsImage: postAvatar)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.postAvatarSize, height: Self.postAvatarSize)
                .clipShape(Circle())
                .overlay {
                    Circle().strokeBorder(SolidWindowPalette.linkPreviewStageBorder(scheme), lineWidth: 0.5)
                }
        } else if let first = name?.trimmingCharacters(in: .whitespacesAndNewlines).first {
            Text(String(first).uppercased())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(width: Self.postAvatarSize, height: Self.postAvatarSize)
                .background(ThemeColor.kBackgroundNeutral, in: Circle())
        } else {
            faviconView(size: Self.postAvatarSize)
        }
    }

    @ViewBuilder
    private func platformMark(for platform: ChatLinkService.SocialPlatform) -> some View {
        switch platform {
        case .x:
            XBrandGlyph()
                .fill(ThemeColor.kText, style: FillStyle(eoFill: true))
                .frame(width: 15, height: 15)
        case .weibo:
            let accent = SolidWindowPalette.linkPlatformWeiboAccent
            Text("微博")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    accent.opacity(scheme == .dark ? 0.18 : 0.10),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        case .xiaohongshu:
            let accent = SolidWindowPalette.linkPlatformXiaohongshuAccent
            Text("小红书")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    accent.opacity(scheme == .dark ? 0.18 : 0.10),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
    }

    private static func verifiedColor(for platform: ChatLinkService.SocialPlatform?) -> Color {
        switch platform {
        case .weibo: SolidWindowPalette.linkVerifiedWeiboAccent
        default: SolidWindowPalette.linkVerifiedXAccent
        }
    }

    static func shouldFadeExcerpt(_ text: String) -> Bool {
        text.count > 68 || text.filter({ $0 == "\n" }).count >= 2
    }

    static func stageBottomPadding(fades: Bool) -> CGFloat {
        fades ? 0 : 12
    }

    private func stageBottomFade(fill: Color, height: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: fill.opacity(0), location: 0),
                .init(color: fill.opacity(0.32), location: 0.35),
                .init(color: fill.opacity(0.84), location: 0.72),
                .init(color: fill, location: 0.96),
                .init(color: fill, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }

    /// Compact fallback layout (Feishu style) used when no cover image is present or HTML cannot be parsed.
    private func compactCardContent() -> some View {
        let domain = ChatSourceTextView.domain(url)
        let title = preview?.title ?? preview?.siteName
        let subtitle: String? = {
            if let description = preview?.description { return description }
            if title == nil { return nil }
            return nil
        }()
        let fallbackBody = title == nil ? Self.displayAddress(for: url) : nil

        return VStack(alignment: .leading, spacing: Self.textBlockSpacing) {
            HStack(spacing: 7) {
                faviconView(size: Self.compactFaviconSize)
                Text(domain)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.trailing, allowsCopy ? Self.copyButtonSize + 6 : 0)

            if let title {
                Text(title)
                    .font(.system(size: Self.titleFontSize, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(Self.titleLineSpacing)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.system(size: Self.descriptionFontSize))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineSpacing(Self.descriptionLineSpacing)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let fallbackBody {
                Text(fallbackBody)
                    .font(.system(size: Self.titleFontSize, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(Self.titleLineSpacing)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func faviconView(size: CGFloat) -> some View {
        if let data = preview?.favicon,
           let icon = ChatLinkCoverCache.shared.favicon(for: url, data: data) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size >= 16 ? 4 : 3, style: .continuous))
        } else {
            Image(mingCute: "link", size: max(11, size - 4))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(width: size, height: size)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: size >= 16 ? 4 : 3, style: .continuous))
        }
    }

    @ViewBuilder
    private func cardBackground(in shape: UnevenRoundedRectangle) -> some View {
        switch tone {
        case .assistant:
            shape.fill(SolidWindowPalette.chatBubble(scheme))
        case .user(let brandColor):
            shape.fill(SolidWindowPalette.userBubbleBase(scheme))
                .overlay {
                    shape.fill(brandColor.userBubbleTint(for: scheme))
                }
        }
    }

    private var copyButton: some View {
        Button {
            if MessageClipboard.copy(url.absoluteString) {
                copyFeedbackID = UUID()
                onCopy?()
            }
        } label: {
            Group {
                if copyFeedbackID != nil {
                    Image(mingCute: "checkmark", size: Self.copyIconSize)
                } else {
                    Image("ChatCopy")
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.copyIconSize, height: Self.copyIconSize)
                }
            }
            .frame(width: Self.copyButtonSize, height: Self.copyButtonSize)
        }
        .buttonStyle(AgentIconButtonStyle())
        .foregroundStyle(ThemeColor("iconSubtlest"))
        .accessibilityLabel(copyFeedbackID != nil ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制链接", comment: ""))
        .help(copyFeedbackID != nil ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制链接", comment: ""))
        .task(id: copyFeedbackID) {
            guard let feedbackID = copyFeedbackID else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            if copyFeedbackID == feedbackID {
                copyFeedbackID = nil
            }
        }
    }

    // Partial updates are dispatched independently of the view task and can arrive
    // after cancellation or even after the final preview has already been applied.
    final class PreviewUpdates: Sendable {
        private let active = OSAllocatedUnfairLock(initialState: true)
        var isActive: Bool { active.withLock { $0 } }
        func invalidate() { active.withLock { $0 = false } }
    }

    private func loadPreview() async {
        guard !Task.isCancelled else { return }
        let targetURL = url
        let cached = ChatLinkService.shared.cachedPreview(for: targetURL)
        let skipsCover = cached?.post?.prefersOverCoverImage == true
        let cachedCover = skipsCover ? nil : cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        let cachedCoverSize = skipsCover ? nil : (cachedCover?.size ?? cached?.image.flatMap { ChatLinkCoverCache.shared.coverSize(for: $0) })
        let cachedAvatar = cached?.post?.authorAvatar.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        let cachedBadge = cached?.post?.badgeURL.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        let alreadyCompleted = ChatLinkService.shared.hasCompletedLookup(for: targetURL)
            || ChatLinkCoverCache.shared.hasCompletedCard(for: targetURL)
        if preview != cached || cover !== cachedCover || coverSize != cachedCoverSize || loadCompleted != alreadyCompleted {
            applyHeightAffectingChange(animate: false) {
                preview = cached
                cover = cachedCover
                coverSize = cachedCoverSize
                loadCompleted = alreadyCompleted
                onVisibilityChange?(showsCard)
            }
        }
        if postAvatar !== cachedAvatar { postAvatar = cachedAvatar }
        if postBadge !== cachedBadge { postBadge = cachedBadge }
        if alreadyCompleted {
            if let cached,
               cached.post?.prefersOverCoverImage != true,
               let pendingCoverURL = cached.image,
               !Self.isCoverSettled(for: pendingCoverURL) {
                let settled = await Self.waitForCoverSettlement(from: pendingCoverURL, budget: Self.initialCoverSettleBudget)
                guard !Task.isCancelled else { return }
                apply(cached, completed: true, allowUnresolvedCover: !settled)
            }
            return
        }
        let updates = PreviewUpdates()
        let fetched = await withTaskCancellationHandler {
            try? await ChatLinkService.shared.preview(for: targetURL, onUpdate: { partial in
                Task { @MainActor in
                    guard updates.isActive else { return }
                    if partial.post?.prefersOverCoverImage != true,
                       let partialCoverURL = partial.image,
                       !Self.isCoverSettled(for: partialCoverURL) {
                        // Warm the cover immediately while favicon lookup finishes instead of flashing a shorter intermediate stage.
                        _ = await Self.resolveCover(from: partialCoverURL)
                    } else {
                        apply(partial, completed: false, allowUnresolvedCover: false)
                    }
                }
            })
        } onCancel: {
            updates.invalidate()
        }
        updates.invalidate()
        guard !Task.isCancelled else { return }
        if let fetched {
            var allowUnresolved = true
            if fetched.post?.prefersOverCoverImage != true,
               let coverURL = fetched.image,
               !Self.isCoverSettled(for: coverURL) {
                let settled = await Self.waitForCoverSettlement(from: coverURL, budget: Self.initialCoverSettleBudget)
                guard !Task.isCancelled else { return }
                allowUnresolved = !settled
            }
            ChatLinkCoverCache.shared.markCompletedCard(for: targetURL)
            apply(fetched, completed: true, allowUnresolvedCover: allowUnresolved)
        } else {
            // Unparseable or blocked page: still show the compact favicon/domain fallback card.
            ChatLinkCoverCache.shared.markCompletedCard(for: targetURL)
            let latestCached = ChatLinkService.shared.cachedPreview(for: targetURL)
            applyHeightAffectingChange {
                if let latestCached { preview = latestCached }
                loadCompleted = true
                allowUnresolvedCover = true
                onVisibilityChange?(showsCard)
            }
        }
    }

    private func loadCover(from imageURL: URL?) async {
        guard let imageURL else {
            if cover != nil || coverSize != nil {
                applyHeightAffectingChange(animate: false) {
                    cover = nil
                    coverSize = nil
                    onVisibilityChange?(showsCard)
                }
            }
            return
        }
        if let cached = ChatLinkCoverCache.shared.image(for: imageURL) {
            if cover === cached, coverSize == cached.size { return }
            let stageWidth = Self.width - Self.coverInset * 2
            let previousHeight = coverSize.map { Self.fittedCoverHeight(for: $0, width: stageWidth) }
            let nextHeight = Self.fittedCoverHeight(for: cached.size, width: stageWidth)
            if hasCoverStage, previousHeight == nextHeight {
                cover = cached
                coverSize = cached.size
            } else {
                applyHeightAffectingChange(animate: false) {
                    cover = cached
                    coverSize = cached.size
                    onVisibilityChange?(showsCard)
                }
            }
            return
        }
        if let knownSize = ChatLinkCoverCache.shared.coverSize(for: imageURL), coverSize != knownSize {
            applyHeightAffectingChange(animate: false) {
                coverSize = knownSize
                onVisibilityChange?(showsCard)
            }
        }
        if ChatLinkCoverCache.shared.hasFailedCover(for: imageURL) { return }
        guard let decoded = await Self.resolveCover(from: imageURL),
              !Task.isCancelled,
              coverFetchURL == imageURL else {
            return
        }
        let stageWidth = Self.width - Self.coverInset * 2
        let previousHeight = coverSize.map { Self.fittedCoverHeight(for: $0, width: stageWidth) }
        let nextHeight = Self.fittedCoverHeight(for: decoded.size, width: stageWidth)
        if hasCoverStage, let previousHeight, abs(previousHeight - nextHeight) <= 0.5 {
            // Geometry was already reserved on Frame 1; swap in the decoded bitmap with zero layout shift.
            cover = decoded
            if coverSize == nil { coverSize = decoded.size }
        } else {
            applyHeightAffectingChange {
                cover = decoded
                coverSize = decoded.size
                onVisibilityChange?(showsCard)
            }
        }
    }

    private func loadPostAvatar(from imageURL: URL?) async {
        guard let imageURL else {
            postAvatar = nil
            return
        }
        if let cached = ChatLinkCoverCache.shared.image(for: imageURL) {
            postAvatar = cached
            return
        }
        // Avatars are small (48-200px) so load directly without the illustration minimum-size gate.
        guard let decoded = await Self.resolveAuxiliaryImage(from: imageURL),
              !Task.isCancelled else { return }
        let shouldAnimate = !reduceMotion && (layoutStabilizer?.placement(messageID) ?? .visible) == .visible
            && (layoutStabilizer?.isScrolling() != true)
        if shouldAnimate {
            withAnimation(.easeOut(duration: 0.16)) { postAvatar = decoded }
        } else {
            postAvatar = decoded
        }
    }

    private func loadPostBadge(from imageURL: URL?) async {
        guard let imageURL else {
            postBadge = nil
            return
        }
        if let cached = ChatLinkCoverCache.shared.image(for: imageURL) {
            postBadge = cached
            return
        }
        guard let decoded = await Self.resolveAuxiliaryImage(from: imageURL),
              !Task.isCancelled else { return }
        let shouldAnimate = !reduceMotion && (layoutStabilizer?.placement(messageID) ?? .visible) == .visible
            && (layoutStabilizer?.isScrolling() != true)
        if shouldAnimate {
            withAnimation(.easeOut(duration: 0.16)) { postBadge = decoded }
        } else {
            postBadge = decoded
        }
    }

    static func fittedCoverHeight(for imageSize: NSSize, width: CGFloat) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return coverHeight }
        let natural = (width * imageSize.height / imageSize.width).rounded()
        return min(coverHeight, max(minCoverHeight, natural))
    }

    /// Strips scheme and trailing slash for a clean unparseable-link fallback line.
    static func displayAddress(for url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            break
        }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Applies a state mutation that may change card height while keeping the visible transcript anchor
    /// locked whenever the card is above the viewport or the user is actively scrolling.
    private func applyHeightAffectingChange(animate: Bool = true, _ update: @escaping @MainActor () -> Void) {
        let placement = layoutStabilizer?.placement(messageID) ?? .visible
        let scrolling = layoutStabilizer?.isScrolling() ?? false
        let shouldAnimate = animate && !reduceMotion && placement == .visible && !scrolling
        let perform: @MainActor () -> Void = {
            if shouldAnimate {
                withAnimation(.easeOut(duration: 0.16), update)
            } else {
                update()
            }
        }
        if let layoutStabilizer, placement != .below {
            layoutStabilizer.stabilize(perform)
        } else {
            perform()
        }
    }

    private func apply(_ incoming: ChatLinkService.Preview, completed: Bool, allowUnresolvedCover: Bool) {
        let skipsCover = incoming.post?.prefersOverCoverImage == true
        let warmedCover = skipsCover ? nil : incoming.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        let warmedCoverSize = skipsCover ? nil : (warmedCover?.size ?? incoming.image.flatMap { ChatLinkCoverCache.shared.coverSize(for: $0) })
        let warmedAvatar = incoming.post?.authorAvatar.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        let warmedBadge = incoming.post?.badgeURL.flatMap { ChatLinkCoverCache.shared.image(for: $0) }

        let stageWidth = Self.width - Self.coverInset * 2
        let previousVisible = showsCard
        let previousMode = currentStageMode
        let previousFitted = coverSize.map { Self.fittedCoverHeight(for: $0, width: stageWidth) }
        let nextHasCover = !skipsCover && (warmedCover != nil || warmedCoverSize != nil || cover != nil || coverSize != nil)
        let nextMode = Self.stageMode(for: incoming, hasCover: nextHasCover)
        let nextFitted = (warmedCoverSize ?? coverSize).map { Self.fittedCoverHeight(for: $0, width: stageWidth) }

        let mutatesHeight = !previousVisible
            || previousMode != nextMode
            || previousFitted != nextFitted
            || preview?.title != incoming.title
            || preview?.description != incoming.description
            || preview?.siteName != incoming.siteName
            || preview?.post != incoming.post
            || (completed && !loadCompleted)
            || (allowUnresolvedCover && !self.allowUnresolvedCover)

        let performStateUpdate: @MainActor () -> Void = {
            preview = incoming
            if skipsCover {
                cover = nil
                coverSize = nil
            } else {
                if let warmedCover { cover = warmedCover }
                if let warmedCoverSize { coverSize = warmedCoverSize }
            }
            if let warmedAvatar { postAvatar = warmedAvatar }
            if let warmedBadge { postBadge = warmedBadge }
            if completed { loadCompleted = true }
            if allowUnresolvedCover { self.allowUnresolvedCover = true }
            onVisibilityChange?(showsCard)
        }

        if mutatesHeight {
            applyHeightAffectingChange(performStateUpdate)
        } else {
            performStateUpdate()
        }
    }
}

/// Crisp vector glyph for the X platform brand mark inside social post preview cards.
private struct XBrandGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        // Outer X silhouette matching the official 24x24 viewBox geometry.
        path.move(to: pt(18.244, 2.25))
        path.addLine(to: pt(21.552, 2.25))
        path.addLine(to: pt(14.325, 10.51))
        path.addLine(to: pt(22.827, 21.75))
        path.addLine(to: pt(16.17, 21.75))
        path.addLine(to: pt(10.956, 14.933))
        path.addLine(to: pt(4.99, 21.75))
        path.addLine(to: pt(1.68, 21.75))
        path.addLine(to: pt(9.41, 12.915))
        path.addLine(to: pt(1.254, 2.25))
        path.addLine(to: pt(8.08, 2.25))
        path.addLine(to: pt(12.793, 8.481))
        path.closeSubpath()

        // Inner hollow diagonal cutout (counter-clockwise so even-odd fill cuts cleanly).
        path.move(to: pt(17.083, 19.77))
        path.addLine(to: pt(18.916, 19.77))
        path.addLine(to: pt(7.084, 4.126))
        path.addLine(to: pt(5.117, 4.126))
        path.closeSubpath()
        return path
    }
}
