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

        for candidate in candidates.sorted(by: { $0.location < $1.location }) {
            if skippingCitations, candidate.isCitation || badgeURLs.contains(candidate.url) { continue }
            return candidate.url
        }
        return nil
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
    @State private var preview: ChatLinkService.Preview?
    @State private var cover: NSImage?
    @State private var postAvatar: NSImage?
    @State private var postBadge: NSImage?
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
        let skipsCover = cached?.post?.prefersOverCoverImage == true
        _cover = State(initialValue: skipsCover ? nil : cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
        _postAvatar = State(initialValue: cached?.post?.authorAvatar.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
        _postBadge = State(initialValue: cached?.post?.badgeURL.flatMap { ChatLinkCoverCache.shared.image(for: $0) })
        _loadCompleted = State(initialValue: completed)
    }

    /// True when cached metadata or a completed lookup already guarantees the card renders immediately.
    static func hasCachedContent(for url: URL) -> Bool {
        if ChatLinkService.shared.hasCompletedLookup(for: url) { return true }
        guard let cached = ChatLinkService.shared.cachedPreview(for: url) else { return false }
        return cached.title != nil || cached.image != nil || cached.post != nil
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

    private var currentStageMode: StageMode {
        Self.stageMode(for: preview, hasCover: cover != nil)
    }

    private var showsCard: Bool {
        if loadCompleted { return true }
        guard let preview else { return false }
        return preview.title != nil || cover != nil || preview.post != nil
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
                        if let cover {
                            coverCardContent(cover: cover, cardRadii: radii)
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
        }
        .accessibilityLabel(preview?.title ?? ChatSourceTextView.domain(url))
    }

    /// Rich cover layout (Muse style) when an article/video/photo cover image is available.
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
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 12)
            .frame(width: stageWidth, alignment: .topLeading)
            .frame(maxHeight: Self.coverHeight, alignment: .topLeading)
            .background(stageFill)
            .overlay(alignment: .bottom) {
                if shouldFade {
                    LinearGradient(
                        stops: [
                            .init(color: stageFill.opacity(0), location: 0),
                            .init(color: stageFill.opacity(0.72), location: 0.65),
                            .init(color: stageFill, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 36)
                    .allowsHitTesting(false)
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
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 12)
            .frame(width: stageWidth, alignment: .topLeading)
            .frame(maxHeight: Self.coverHeight, alignment: .topLeading)
            .background(stageFill)
            .overlay(alignment: .bottom) {
                if shouldFade {
                    LinearGradient(
                        stops: [
                            .init(color: stageFill.opacity(0), location: 0),
                            .init(color: stageFill.opacity(0.72), location: 0.65),
                            .init(color: stageFill, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 34)
                    .allowsHitTesting(false)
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
        let skipsCover = cached?.post?.prefersOverCoverImage == true
        cover = skipsCover ? nil : cached?.image.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        postAvatar = cached?.post?.authorAvatar.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
        postBadge = cached?.post?.badgeURL.flatMap { ChatLinkCoverCache.shared.image(for: $0) }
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
        guard let data = try? await ChatImageService.shared.imageData(from: imageURL),
              !Task.isCancelled,
              let decoded = NSImage(data: data) else { return }
        ChatLinkCoverCache.shared.store(decoded, for: imageURL)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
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
        guard let data = try? await ChatImageService.shared.imageData(from: imageURL),
              !Task.isCancelled,
              let decoded = NSImage(data: data) else { return }
        ChatLinkCoverCache.shared.store(decoded, for: imageURL)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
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

    private func apply(_ incoming: ChatLinkService.Preview, completed: Bool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            preview = incoming
            if incoming.post?.prefersOverCoverImage == true {
                cover = nil
            }
            if completed { loadCompleted = true }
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
