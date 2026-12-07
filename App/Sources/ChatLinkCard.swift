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
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>()\[\]"'\`]+"#)
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?、。，；！？)]}»\"'")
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
            var raw = String(working[range])
            while let last = raw.last, let scalar = last.unicodeScalars.first,
                  trailingPunctuation.contains(scalar) {
                raw.removeLast()
            }
            guard let url = eligible(raw) else { continue }
            candidates.append((match.range.location, url, false))
        }

        for candidate in candidates.sorted(by: { $0.location < $1.location }) {
            if skippingCitations, candidate.isCitation || badgeURLs.contains(candidate.url) { continue }
            return candidate.url
        }
        return nil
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

/// Preview card for the first link in a message: cover image, title and domain, like Muse and Feishu.
struct ChatLinkCard: View {
    let url: URL
    /// AI replies need a way to take the address with them; the user's own message already has the text.
    var allowsCopy: Bool = false
    var onCopy: (() -> Void)? = nil

    static let width: CGFloat = 320
    static let cornerRadius: CGFloat = 16
    static let coverHeight: CGFloat = 168
    static let titleFontSize: CGFloat = 14
    static let metaFontSize: CGFloat = 12
    private static let copyButtonSize: CGFloat = 28

    @Environment(\.colorScheme) private var scheme
    @State private var preview: ChatLinkService.Preview?
    @State private var cover: NSImage?

    var body: some View {
        Group {
            if let preview, preview.title != nil || cover != nil {
                card(preview: preview)
            }
        }
        .task(id: url) { await load() }
    }

    private func card(preview: ChatLinkService.Preview) -> some View {
        Button {
            _ = ToolService.openLauncherURL(url)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let cover {
                    Image(nsImage: cover)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: Self.width, height: Self.coverHeight)
                        .clipped()
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let title = preview.title {
                        Text(title)
                            .font(.system(size: Self.titleFontSize))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(ChatSourceTextView.domain(url))
                        .font(.system(size: Self.metaFontSize))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(width: Self.width, alignment: .leading)
            .background(SolidWindowPalette.chatBubble(scheme))
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .strokeBorder(ThemeColor.kBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: RoundedRectangle(cornerRadius: Self.cornerRadius))
        .overlay(alignment: .topTrailing) {
            if allowsCopy {
                copyButton.padding(8)
            }
        }
        .accessibilityLabel(preview.title ?? ChatSourceTextView.domain(url))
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

    private func load() async {
        preview = nil
        cover = nil
        if let cached = ChatLinkService.shared.cachedPreview(for: url) { preview = cached }
        guard let fetched = try? await ChatLinkService.shared.preview(for: url) else { return }
        preview = fetched
        guard let image = fetched.image else { return }
        // The dimension gate rejects icons and tracking pixels and warms the shared image cache.
        guard (try? await ChatImageService.shared.illustrationDimensions(from: image)) != nil,
              let data = try? await ChatImageService.shared.imageData(from: image),
              let decoded = NSImage(data: data) else { return }
        cover = decoded
    }
}
