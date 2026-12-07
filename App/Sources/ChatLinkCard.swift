import AppKit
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

    /// The first link worth a card, in reading order. Code, inline code and Markdown images never qualify.
    ///
    /// Replies skip every URL the transcript already collapses into a source badge, so the exclusion
    /// matches what the reader actually sees rather than a second guess at the prompt's conventions.
    @MainActor
    static func firstLink(in text: String, skippingCitations: Bool) -> URL? {
        guard !text.isEmpty else { return nil }
        let badgeURLs: Set<URL> = skippingCitations
            ? Set(ChatSourceTextView.sources(in: ChatInlineText.parsed(text)))
            : []
        var working = blanking(fencedCodeRegex, in: text)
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

        for candidate in candidates.sorted(by: { $0.location < $1.location }) {
            if skippingCitations, candidate.isCitation || badgeURLs.contains(candidate.url) { continue }
            return candidate.url
        }
        return nil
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
}

/// Small main-actor LRU cache for decoded link cover images so scrolling back never flashes.
@MainActor
private final class ChatLinkCoverCache {
    static let shared = ChatLinkCoverCache()
    private static let limit = 48
    private var images: [URL: NSImage] = [:]
    private var order: [URL] = []

    func image(for url: URL) -> NSImage? { images[url] }

    func store(_ image: NSImage, for url: URL) {
        if images[url] == nil { order.append(url) }
        images[url] = image
        while order.count > Self.limit {
            let oldest = order.removeFirst()
            images.removeValue(forKey: oldest)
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
/// - Cover-image card (Muse style) when an Open Graph / social cover image is available.
/// - Compact favicon + domain + title + description card (Feishu style) when no cover image exists
///   or when the page cannot be parsed.
/// Connects seamlessly to its parent message bubble via `ChatBubbleGrouping`.
struct ChatLinkCard: View {
    let url: URL
    var tone: ChatLinkCardTone = .assistant
    var grouping: ChatBubbleGrouping = .solo
    /// Applied only while the card is visible so pending fetches add zero gap to parent stacks.
    var topSpacing: CGFloat = 0
    /// AI replies need a way to take the address with them; the user's own message already has the text.
    var allowsCopy: Bool = false
    var onVisibilityChange: ((Bool) -> Void)? = nil
    var onCopy: (() -> Void)? = nil

    static let width: CGFloat = 320
    static let cornerRadius: CGFloat = 16
    static let coverHeight: CGFloat = 168
    static let minCoverHeight: CGFloat = 112
    static let coverInset: CGFloat = 6
    static let titleFontSize: CGFloat = 14
    static let metaFontSize: CGFloat = 12
    static let descriptionFontSize: CGFloat = 12.5
    /// Gap between the card's stacked text rows (domain / title / description) so blocks breathe.
    static let textBlockSpacing: CGFloat = 8
    /// Extra leading inside a wrapped title; default line height packs CJK lines too tightly.
    static let titleLineSpacing: CGFloat = 2.5
    /// Extra leading inside the wrapped description, which reads worst at 12.5pt.
    static let descriptionLineSpacing: CGFloat = 4
    private static let coverFaviconSize: CGFloat = 14
    private static let compactFaviconSize: CGFloat = 16
    private static let copyIconSize: CGFloat = 14
    private static let copyButtonSize: CGFloat = 24

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var preview: ChatLinkService.Preview?
    @State private var cover: NSImage?
    @State private var loadCompleted: Bool
    @State private var copyFeedbackID: UUID?

    init(url: URL, tone: ChatLinkCardTone = .assistant, grouping: ChatBubbleGrouping = .solo,
         topSpacing: CGFloat = 0, allowsCopy: Bool = false,
         onVisibilityChange: ((Bool) -> Void)? = nil, onCopy: (() -> Void)? = nil) {
        self.url = url
        self.tone = tone
        self.grouping = grouping
        self.topSpacing = topSpacing
        self.allowsCopy = allowsCopy
        self.onVisibilityChange = onVisibilityChange
        self.onCopy = onCopy
        let cached = ChatLinkService.shared.cachedPreview(for: url)
        let completed = ChatLinkService.shared.hasCompletedLookup(for: url)
        _preview = State(initialValue: cached)
        _cover = State(initialValue: cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
        _loadCompleted = State(initialValue: completed)
    }

    /// True when cached metadata or a completed lookup already guarantees the card renders immediately.
    static func hasCachedContent(for url: URL) -> Bool {
        if ChatLinkService.shared.hasCompletedLookup(for: url) { return true }
        guard let cached = ChatLinkService.shared.cachedPreview(for: url) else { return false }
        return cached.title != nil || cached.image != nil
    }

    private var showsCard: Bool {
        if loadCompleted { return true }
        guard let preview else { return false }
        return preview.title != nil || cover != nil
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
        .task(id: preview?.image) { await loadCover(from: preview?.image) }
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
        return ZStack(alignment: cover != nil ? .bottomTrailing : .topTrailing) {
            Button {
                _ = ToolService.openLauncherURL(url)
            } label: {
                Group {
                    if let cover {
                        coverCardContent(cover: cover, cardRadii: radii)
                    } else {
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
                    .padding(cover != nil ? .bottom : .top, cover != nil ? 7 : 8)
            }
        }
        .contextMenu {
            Button(NSLocalizedString("打开链接", comment: "")) {
                _ = ToolService.openLauncherURL(url)
            }
            Button(NSLocalizedString("复制链接", comment: "")) {
                if MessageClipboard.copy(url.absoluteString) { onCopy?() }
            }
        }
        .accessibilityLabel(preview?.title ?? ChatSourceTextView.domain(url))
    }

    /// Rich cover layout (Muse style) when a social cover image is available.
    private func coverCardContent(cover: NSImage, cardRadii: RectangleCornerRadii) -> some View {
        let coverShape = UnevenRoundedRectangle(cornerRadii: Self.coverCornerRadii(for: cardRadii), style: .circular)
        let coverWidth = Self.width - Self.coverInset * 2
        let fittedHeight = Self.fittedCoverHeight(for: cover.size, width: coverWidth)
        return VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: cover)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: coverWidth, height: fittedHeight)
                .clipped()
                .clipShape(coverShape)
                .overlay {
                    coverShape.strokeBorder(ThemeColor.kBorder, lineWidth: 0.5)
                }
                .padding(.top, Self.coverInset)
                .padding(.horizontal, Self.coverInset)

            VStack(alignment: .leading, spacing: Self.textBlockSpacing) {
                if let title = preview?.title {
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
        if let data = preview?.favicon, let icon = NSImage(data: data) {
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
            shape.fill(SolidWindowPalette.chatBubble(scheme))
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

    private func loadPreview() async {
        let targetURL = url
        let cached = ChatLinkService.shared.cachedPreview(for: targetURL)
        preview = cached
        cover = cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        if ChatLinkService.shared.hasCompletedLookup(for: targetURL) {
            loadCompleted = true
            return
        }
        loadCompleted = false
        let fetched = try? await ChatLinkService.shared.preview(for: targetURL, onUpdate: { partial in
            Task { @MainActor in
                guard url == targetURL else { return }
                apply(partial, completed: false)
            }
        })
        guard !Task.isCancelled, url == targetURL else { return }
        if let fetched {
            apply(fetched, completed: true)
        } else {
            // Unparseable or blocked page: still show the compact favicon/domain fallback card.
            let latestCached = ChatLinkService.shared.cachedPreview(for: targetURL)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                if let latestCached { preview = latestCached }
                loadCompleted = true
            }
        }
    }

    private func loadCover(from imageURL: URL?) async {
        guard let imageURL else {
            cover = nil
            return
        }
        if let cached = ChatLinkCoverCache.shared.image(for: imageURL) {
            cover = cached
            return
        }
        // The dimension gate rejects icons and tracking pixels and warms the shared image cache.
        guard (try? await ChatImageService.shared.illustrationDimensions(from: imageURL)) != nil,
              !Task.isCancelled,
              let data = try? await ChatImageService.shared.imageData(from: imageURL),
              !Task.isCancelled,
              let decoded = NSImage(data: data) else { return }
        ChatLinkCoverCache.shared.store(decoded, for: imageURL)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            cover = decoded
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

    private func apply(_ incoming: ChatLinkService.Preview, completed: Bool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            preview = incoming
            if completed { loadCompleted = true }
        }
    }
}
