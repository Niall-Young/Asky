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
}

/// Preview card for the first link in a message: cover image, title and domain, like Muse and Feishu.
struct ChatLinkCard: View {
    let url: URL
    var tone: ChatLinkCardTone = .assistant
    /// Applied only while the card is visible so hidden/failed fetches add zero gap to parent stacks.
    var topSpacing: CGFloat = 0
    /// AI replies need a way to take the address with them; the user's own message already has the text.
    var allowsCopy: Bool = false
    var onCopy: (() -> Void)? = nil

    static let width: CGFloat = 320
    static let cornerRadius: CGFloat = 16
    static let coverHeight: CGFloat = 168
    static let minCoverHeight: CGFloat = 112
    static let coverInset: CGFloat = 6
    static var coverCornerRadius: CGFloat { cornerRadius - coverInset }
    static let titleFontSize: CGFloat = 14
    static let metaFontSize: CGFloat = 12
    private static let faviconSize: CGFloat = 14
    private static let copyButtonSize: CGFloat = 28

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var preview: ChatLinkService.Preview?
    @State private var cover: NSImage?
    @State private var isHovered = false

    init(url: URL, tone: ChatLinkCardTone = .assistant, topSpacing: CGFloat = 0,
         allowsCopy: Bool = false, onCopy: (() -> Void)? = nil) {
        self.url = url
        self.tone = tone
        self.topSpacing = topSpacing
        self.allowsCopy = allowsCopy
        self.onCopy = onCopy
        let cached = ChatLinkService.shared.cachedPreview(for: url)
        _preview = State(initialValue: cached)
        _cover = State(initialValue: cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
    }

    private var showsCard: Bool {
        guard let preview else { return false }
        return preview.title != nil || cover != nil
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Concrete zero-size anchor guarantees `.task(id:)` fires even inside LazyVStack
            // when `preview` starts nil (SwiftUI drops modifiers attached to an empty Group).
            Color.clear.frame(width: 0, height: 0)
            if showsCard, let preview {
                card(preview: preview)
                    .padding(.top, topSpacing)
                    .transition(.opacity)
            }
        }
        .task(id: url) { await loadPreview() }
        .task(id: preview?.image) { await loadCover(from: preview?.image) }
    }

    private func card(preview: ChatLinkService.Preview) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let coverShape = RoundedRectangle(cornerRadius: Self.coverCornerRadius, style: .continuous)
        let coverWidth = Self.width - Self.coverInset * 2
        return Button {
            _ = ToolService.openLauncherURL(url)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let cover {
                    let fittedHeight = Self.fittedCoverHeight(for: cover.size, width: coverWidth)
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
                }
                VStack(alignment: .leading, spacing: 5) {
                    if let title = preview.title {
                        Text(title)
                            .font(.system(size: Self.titleFontSize, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        if let data = preview.favicon, let icon = NSImage(data: data) {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: Self.faviconSize, height: Self.faviconSize)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        }
                        Text(ChatSourceTextView.domain(url))
                            .font(.system(size: Self.metaFontSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.top, cover != nil ? 10 : 12)
                .padding(.bottom, 11)
            }
            .frame(width: Self.width, alignment: .leading)
            .background { cardBackground(in: shape) }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(ThemeColor.kBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: shape)
        .overlay(alignment: .topTrailing) {
            if allowsCopy, isHovered {
                copyButton
                    .padding(cover != nil ? Self.coverInset + 6 : 8)
                    .transition(.opacity)
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(NSLocalizedString("打开链接", comment: "")) {
                _ = ToolService.openLauncherURL(url)
            }
            Button(NSLocalizedString("复制链接", comment: "")) {
                if MessageClipboard.copy(url.absoluteString) { onCopy?() }
            }
        }
        .accessibilityLabel(preview.title ?? ChatSourceTextView.domain(url))
    }

    @ViewBuilder
    private func cardBackground(in shape: RoundedRectangle) -> some View {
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
            if MessageClipboard.copy(url.absoluteString) { onCopy?() }
        } label: {
            Image(mingCute: "doc.on.clipboard", size: 14)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: Self.copyButtonSize, height: Self.copyButtonSize)
                .background(.regularMaterial, in: .circle)
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: .circle)
        .accessibilityLabel(NSLocalizedString("复制链接", comment: ""))
        .help(NSLocalizedString("复制链接", comment: ""))
    }

    private func loadPreview() async {
        let targetURL = url
        let cached = ChatLinkService.shared.cachedPreview(for: targetURL)
        preview = cached
        cover = cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        guard !ChatLinkService.shared.hasCompletedLookup(for: targetURL) else { return }
        guard let fetched = try? await ChatLinkService.shared.preview(for: targetURL, onUpdate: { partial in
            Task { @MainActor in
                guard url == targetURL else { return }
                apply(partial)
            }
        }) else { return }
        guard !Task.isCancelled, url == targetURL else { return }
        apply(fetched)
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

    private func apply(_ incoming: ChatLinkService.Preview) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            preview = incoming
        }
    }
}
