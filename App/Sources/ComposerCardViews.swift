import AppKit
import SwiftUI
import Contracts
import LocalStore
import MarkdownUI
import Theme
import ToolService

enum ComposerTextPreview {
    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func replyPlain(_ text: String) -> String {
        let content = ChatFormParser.parse(text, streaming: false).compactMap { part -> String? in
            switch part.content {
            case .markdown(let body): body
            case .form(let form): form.title ?? form.fields.map(\.label).joined(separator: "、")
            }
        }.joined(separator: "\n")
        let plain = MarkdownContent(content).renderPlainText()
        return singleLine(plain)
    }

    static func quotePreview(_ quote: MessageQuote) -> String {
        let preview = quote.kind == .reply ? replyPlain(quote.text) : singleLine(quote.text)
        if !preview.isEmpty { return preview }
        return quote.kind == .reply
            ? NSLocalizedString("回复消息", comment: "")
            : NSLocalizedString("引用内容", comment: "")
    }

    static func fileExtensionLabel(_ path: String) -> String? {
        let ext = URL(filePath: path).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ext.isEmpty else { return nil }
        return String(ext.prefix(5)).uppercased()
    }
}

// MARK: - Muse-style Composer Quote Banner

enum ComposerCardMetrics {
    static let outerPadding: CGFloat = 8
    static let innerCornerRadius: CGFloat = 14
    static let quoteRowHeight: CGFloat = 52
    static let maxVisibleQuoteRows: CGFloat = 2.35
    static let mediaCardWidth: CGFloat = 84
    static let mediaCardHeight: CGFloat = 76
    static let sectionSpacing: CGFloat = 8

    static func quoteBannerHeight(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        if count == 1 { return quoteRowHeight }
        let total = CGFloat(count) * quoteRowHeight + CGFloat(count - 1)
        return min(total, floor(quoteRowHeight * maxVisibleQuoteRows))
    }

    static func mediaTrayHeight(itemCount: Int) -> CGFloat {
        itemCount > 0 ? mediaCardHeight : 0
    }

    static func extraComposerHeight(quoteCount: Int, mediaCount: Int) -> CGFloat {
        var extra: CGFloat = 0
        let quoteHeight = quoteBannerHeight(count: quoteCount)
        let mediaHeight = mediaTrayHeight(itemCount: mediaCount)
        if quoteHeight > 0 { extra += quoteHeight + sectionSpacing }
        if mediaHeight > 0 { extra += mediaHeight + sectionSpacing }
        return extra
    }
}

struct ComposerQuoteBanner: View {
    let quotes: [MessageQuote]
    let titleForQuote: (MessageQuote, Int) -> String
    let onRemove: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var surfaceFill: Color {
        if reduceTransparency {
            return colorScheme == .dark ? Color(white: 0.22) : Color(white: 0.92)
        }
        return colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.05)
    }

    private var borderStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    private var dividerColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    var body: some View {
        let bannerHeight = ComposerCardMetrics.quoteBannerHeight(count: quotes.count)
        let needsScroll = quotes.count > 2
        Group {
            if needsScroll {
                ScrollView(.vertical) { rows }
                    .scrollIndicators(.hidden)
            } else {
                rows
            }
        }
        .frame(height: bannerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
                .fill(surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
                .strokeBorder(borderStroke, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(quotes.enumerated()), id: \.element.id) { index, quote in
                ComposerQuoteRow(
                    title: titleForQuote(quote, index),
                    preview: ComposerTextPreview.quotePreview(quote),
                    fullText: quote.text,
                    onRemove: { onRemove(quote.id) }
                )
                if index + 1 < quotes.count {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(height: 1)
                        .padding(.horizontal, 12)
                }
            }
        }
    }
}

private struct ComposerQuoteRow: View {
    let title: String
    let preview: String
    let fullText: String
    let onRemove: () -> Void
    @State private var hoveringClose = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                    .lineLimit(1)
                Text(preview)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onRemove) {
                Image(mingCute: "xmark", size: 10.5)
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.86) : Color.black.opacity(0.68))
                    .frame(width: 22, height: 22)
                    .background(
                        Circle().fill(
                            colorScheme == .dark
                                ? Color.white.opacity(hoveringClose ? 0.2 : 0.12)
                                : Color.black.opacity(hoveringClose ? 0.14 : 0.08)
                        )
                    )
            }
            .buttonStyle(.plain)
            .onHover { hoveringClose = $0 }
            .accessibilityLabel(NSLocalizedString("移除引用", comment: ""))
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .frame(height: ComposerCardMetrics.quoteRowHeight)
        .help(String(ComposerTextPreview.singleLine(fullText).prefix(180)))
    }
}

// MARK: - Muse-style Composer Media / File / Pasted Text Tray

enum ComposerTrayItem: Identifiable, Equatable {
    case attachment(AttachmentRef)
    case pastedText(MessagePastedText)

    var id: String {
        switch self {
        case .attachment(let ref): "attachment:\(ref.id)"
        case .pastedText(let snippet): "pasted:\(snippet.id)"
        }
    }
}

struct ComposerMediaTray: View {
    let attachments: [AttachmentRef]
    let thumbnails: [String: Data]
    let pastedTexts: [MessagePastedText]
    let onRemoveAttachment: (AttachmentRef) -> Void
    let onRemovePastedText: (String) -> Void
    let onExpandPastedText: (MessagePastedText) -> Void

    private var items: [ComposerTrayItem] {
        attachments.map { .attachment($0) } + pastedTexts.map { .pastedText($0) }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    switch item {
                    case .attachment(let ref):
                        if ref.kind == .image {
                            MuseImageTile(
                                attachment: ref,
                                thumbnail: thumbnails[ref.id],
                                onRemove: { onRemoveAttachment(ref) }
                            )
                        } else {
                            MuseFileTile(
                                attachment: ref,
                                onRemove: { onRemoveAttachment(ref) }
                            )
                        }
                    case .pastedText(let snippet):
                        MusePastedTextTile(
                            snippet: snippet,
                            onRemove: { onRemovePastedText(snippet.id) },
                            onExpandToDraft: { onExpandPastedText(snippet) }
                        )
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: ComposerCardMetrics.mediaCardHeight)
    }
}

private struct TileCloseBadge: View {
    let accessibilityLabel: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: "xmark", size: 9.5)
                .foregroundStyle(.white.opacity(0.94))
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(Color.black.opacity(hovering ? 0.72 : 0.52))
                        .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(5)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct MuseImageTile: View {
    let attachment: AttachmentRef
    let thumbnail: Data?
    let onRemove: () -> Void
    @State private var loadedThumbnail: Data?
    @State private var showingPreview = false
    @Environment(\.colorScheme) private var colorScheme

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
        ZStack {
            if let data = thumbnail ?? loadedThumbnail, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                Image(mingCute: "photo", size: 22)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            }
        }
        .frame(width: ComposerCardMetrics.mediaCardWidth, height: ComposerCardMetrics.mediaCardHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.1) : .black.opacity(0.08), lineWidth: 0.5))
        .contentShape(shape)
        .onTapGesture { showingPreview = true }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: String(format: NSLocalizedString("删除附件：%@", comment: ""), fileName),
                action: onRemove
            )
        }
        .popover(isPresented: $showingPreview, arrowEdge: .top) {
            AttachmentImagePopover(attachment: attachment, fallbackData: thumbnail ?? loadedThumbnail)
        }
        .task(id: attachment.id) {
            guard thumbnail == nil, loadedThumbnail == nil else { return }
            let ref = attachment
            loadedThumbnail = await Task.detached(priority: .utility) {
                ComposerAttachmentService.preview(ref).thumbnail
            }.value
        }
        .help(fileName)
    }
}

private struct MuseFileTile: View {
    let attachment: AttachmentRef
    let onRemove: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }

    private var surfaceFill: Color {
        if reduceTransparency {
            return colorScheme == .dark ? Color(white: 0.22) : Color(white: 0.92)
        }
        if colorScheme == .dark {
            return Color.white.opacity(hovering ? 0.12 : 0.085)
        }
        return Color.black.opacity(hovering ? 0.08 : 0.05)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
        VStack(spacing: 6) {
            Spacer(minLength: 10)
            Image(mingCute: "doc", size: 22)
                .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            Text(fileName)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 7)
            Spacer(minLength: 6)
        }
        .frame(width: ComposerCardMetrics.mediaCardWidth, height: ComposerCardMetrics.mediaCardHeight)
        .background(shape.fill(surfaceFill))
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.06), lineWidth: 0.5))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture {
            let url = URL(filePath: attachment.path)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
            }
        }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: String(format: NSLocalizedString("删除附件：%@", comment: ""), fileName),
                action: onRemove
            )
        }
        .help("\(fileName) (\(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteSize), countStyle: .file)))")
    }
}

private struct MusePastedTextTile: View {
    let snippet: MessagePastedText
    let onRemove: () -> Void
    let onExpandToDraft: () -> Void
    @State private var hovering = false
    @State private var showingPopover = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var surfaceFill: Color {
        if reduceTransparency {
            return colorScheme == .dark ? Color(white: 0.22) : Color(white: 0.94)
        }
        if colorScheme == .dark {
            return Color.white.opacity(hovering ? 0.12 : 0.085)
        }
        return Color.black.opacity(hovering ? 0.075 : 0.048)
    }

    private var trimmedSnippet: String {
        snippet.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            Text(trimmedSnippet)
                .font(.system(size: 8.5, weight: .regular))
                .lineSpacing(1.5)
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .multilineTextAlignment(.leading)
                .lineLimit(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 10)
                .padding(.leading, 8)
                .padding(.trailing, 24)
                .padding(.bottom, 22)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.65),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            Text(String(format: NSLocalizedString("%d 字", comment: ""), snippet.text.count))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06))
                )
                .padding(.leading, 7)
                .padding(.bottom, 6)
        }
        .frame(width: ComposerCardMetrics.mediaCardWidth, height: ComposerCardMetrics.mediaCardHeight)
        .background(shape.fill(surfaceFill))
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.09) : .black.opacity(0.07), lineWidth: 0.5))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture { showingPopover = true }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: NSLocalizedString("移除粘贴文本", comment: ""),
                action: onRemove
            )
        }
        .popover(isPresented: $showingPopover, arrowEdge: .top) {
            PastedTextPreviewPopover(
                snippet: snippet,
                onExpandToDraft: {
                    showingPopover = false
                    onExpandToDraft()
                }
            )
        }
        .help(String(ComposerTextPreview.singleLine(snippet.text).prefix(140)))
    }
}

// MARK: - Shared Preview Popovers

private struct AttachmentImagePopover: View {
    let attachment: AttachmentRef
    let fallbackData: Data?
    @State private var fullImage: NSImage?

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let image = fullImage ?? fallbackData.flatMap(NSImage.init(data:)) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 360, maxHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Text(NSLocalizedString("无法加载图片预览", comment: ""))
                        .textStyle(.secondary)
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .frame(width: 220, height: 120)
                }
            }
            HStack(spacing: 8) {
                Text(fileName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button(NSLocalizedString("打开", comment: "")) {
                    let url = URL(filePath: attachment.path)
                    if FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .task(id: attachment.path) {
            let path = attachment.path
            fullImage = await Task.detached(priority: .userInitiated) {
                NSImage(contentsOfFile: path)
            }.value
        }
    }
}

private struct PastedTextPreviewPopover: View {
    let snippet: MessagePastedText
    var onExpandToDraft: (() -> Void)? = nil
    @State private var copied = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(mingCute: "doc.on.clipboard", size: 14)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
                Text(String(format: NSLocalizedString("粘贴文本 · %d 字", comment: ""), snippet.text.count))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                Spacer(minLength: 12)
                if let onExpandToDraft {
                    Button(NSLocalizedString("展开到输入框", comment: ""), action: onExpandToDraft)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Button(copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制", comment: "")) {
                    if MessageClipboard.copy(snippet.text) {
                        copied = true
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            ScrollView {
                Text(snippet.text)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
        }
        .padding(14)
        .frame(width: 380)
    }
}

// MARK: - Creative Sent Message Presentation

/// Docked translucent quote ribbon resting above a sent user bubble.
struct SentQuoteRibbonStack: View {
    let quotes: [MessageQuote]
    let accentColor: Color
    let canRevealReply: (String) -> Bool
    let onRevealReply: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            ForEach(quotes) { quote in
                SentQuoteRibbonRow(
                    quote: quote,
                    accentColor: accentColor,
                    isRevealDisabled: quote.kind == .reply && !canRevealReply(quote.sourceMessageID),
                    onReveal: { onRevealReply(quote.sourceMessageID) }
                )
            }
        }
        .frame(maxWidth: AgentLayout.userBubbleMaxWidth, alignment: .trailing)
    }
}

private struct SentQuoteRibbonRow: View {
    let quote: MessageQuote
    let accentColor: Color
    let isRevealDisabled: Bool
    let onReveal: () -> Void
    @State private var hovering = false
    @State private var showingFullQuote = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var preview: String { ComposerTextPreview.quotePreview(quote) }

    private var ribbonFill: Color {
        if colorScheme == .dark {
            return Color.white.opacity(hovering ? 0.11 : 0.065)
        }
        return Color.black.opacity(hovering ? 0.065 : 0.04)
    }

    var body: some View {
        Button {
            if quote.kind == .reply {
                onReveal()
            } else {
                showingFullQuote = true
            }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Capsule()
                    .fill(accentColor.opacity(hovering ? 0.95 : 0.65))
                    .frame(width: 2.5, height: 18)

                Image(mingCute: quote.kind == .reply ? "share_forward" : "text.bubble", size: 12)
                    .foregroundStyle(accentColor.opacity(0.85))

                Text(preview)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, 8)
            .padding(.trailing, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ribbonFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(accentColor.opacity(hovering ? 0.28 : 0.12), lineWidth: 0.75)
            )
            .scaleEffect(hovering ? 1.01 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: hovering)
        }
        .buttonStyle(.plain)
        .disabled(isRevealDisabled)
        .onHover { hovering = $0 }
        .accessibilityLabel(quote.kind == .reply ? NSLocalizedString("查看原回复", comment: "") : preview)
        .accessibilityIdentifier(quote.kind == .reply ? "reply-reference-" + quote.id : "quote-reference-" + quote.id)
        .popover(isPresented: $showingFullQuote, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString("引用内容", comment: ""))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                ScrollView {
                    Text(quote.text)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
            .padding(12)
            .frame(width: 340)
        }
        .help(String(ComposerTextPreview.singleLine(quote.text).prefix(160)))
    }
}

/// Unified creative deck for sent attachments (images, files, and long pasted notes).
/// Single items render as tactile hero artifacts (polaroid image, dog-eared paper note, frosted file card);
/// multiple items fan out from a playful desk stack on hover/focus with spring physics.
struct SentAttachmentDeck: View {
    let attachments: [AttachmentRef]
    let pastedTexts: [MessagePastedText]
    let accentColor: Color

    @State private var hovering = false
    @State private var keyboardExpanded = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var items: [ComposerTrayItem] {
        attachments.map { .attachment($0) } + pastedTexts.map { .pastedText($0) }
    }

    private var expanded: Bool { hovering || keyboardExpanded }
    private static let cardWidth: CGFloat = 94
    private static let cardHeight: CGFloat = 86
    private static let deckStride: CGFloat = 104
    private static let deckContainerHeight: CGFloat = 106

    var body: some View {
        if items.count == 1, let only = items.first {
            singleArtifact(only)
        } else if items.count > 1 {
            stackedDeck
        }
    }

    @ViewBuilder
    private func singleArtifact(_ item: ComposerTrayItem) -> some View {
        switch item {
        case .attachment(let ref) where ref.kind == .image:
            SentHeroImageCard(attachment: ref)
        case .attachment(let ref):
            SentTactileFileCard(attachment: ref, accentColor: accentColor, compact: false)
        case .pastedText(let snippet):
            SentDogEarNoteCard(snippet: snippet, accentColor: accentColor, compact: false)
        }
    }

    private var stackedDeck: some View {
        let count = items.count
        let collapsedWidth: CGFloat = Self.cardWidth + CGFloat(min(count - 1, 2)) * 20 + 16
        let expandedWidth: CGFloat = CGFloat(count) * Self.deckStride - 10 + 16
        let contentWidth = expanded ? expandedWidth : collapsedWidth

        return GeometryReader { geometry in
            ScrollView(.horizontal) {
                ZStack(alignment: .leading) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        deckCard(for: item)
                            .rotationEffect(.degrees(expanded ? 0 : stackRotation(index: index, total: count)))
                            .offset(
                                x: expanded ? CGFloat(index) * Self.deckStride : CGFloat(min(index, 2)) * 20,
                                y: expanded ? 0 : stackVerticalOffset(index: index)
                            )
                            .opacity(expanded || index < 3 ? 1 : 0)
                            .accessibilityHidden(!expanded && index >= 3)
                            .zIndex(Double(index))
                    }
                }
                .frame(width: contentWidth - 16, height: Self.deckContainerHeight, alignment: .leading)
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(!expanded)
            .defaultScrollAnchor(.trailing)
            .frame(width: min(contentWidth, geometry.size.width), height: Self.deckContainerHeight)
            .overlay(alignment: .bottomTrailing) {
                if !expanded && count > 3 {
                    Text("+\(count - 3)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: .capsule)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .focusable().focused($focused).focusEffectDisabled()
            .onKeyPress(.return) { keyboardExpanded.toggle(); return .handled }
            .onKeyPress(.space) { keyboardExpanded.toggle(); return .handled }
            .onKeyPress(.escape) { keyboardExpanded = false; focused = false; return .handled }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { keyboardExpanded = false }
            }
            .accessibilityAction { keyboardExpanded.toggle() }
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82), value: expanded)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: Self.deckContainerHeight)
    }

    @ViewBuilder
    private func deckCard(for item: ComposerTrayItem) -> some View {
        switch item {
        case .attachment(let ref) where ref.kind == .image:
            SentPolaroidTile(attachment: ref, width: Self.cardWidth, height: Self.cardHeight)
        case .attachment(let ref):
            SentTactileFileCard(attachment: ref, accentColor: accentColor, compact: true)
        case .pastedText(let snippet):
            SentDogEarNoteCard(snippet: snippet, accentColor: accentColor, compact: true)
        }
    }

    private func stackRotation(index: Int, total: Int) -> Double {
        if total == 2 { return index == 0 ? -5.5 : 4.5 }
        return switch index {
        case 0: -7.5
        case 1: -1.0
        default: 6.5
        }
    }

    private func stackVerticalOffset(index: Int) -> CGFloat {
        switch index {
        case 0: 3
        case 1: -1
        default: 1
        }
    }
}

private struct SentHeroImageCard: View {
    let attachment: AttachmentRef
    @State private var loadedImage: NSImage?
    @State private var hovering = false
    @State private var showingPreview = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if let image = loadedImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 168, height: 126)
            } else {
                ZStack {
                    Rectangle().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                    Image(mingCute: "photo", size: 28)
                        .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
                }
                .frame(width: 168, height: 126)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(colorScheme == .dark ? 0.16 : 0.72), lineWidth: 1))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: hovering ? 10 : 6, y: hovering ? 4 : 2)
        .scaleEffect(hovering ? 1.02 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: hovering)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture { showingPreview = true }
        .popover(isPresented: $showingPreview, arrowEdge: .leading) {
            AttachmentImagePopover(attachment: attachment, fallbackData: nil)
        }
        .task(id: attachment.path) {
            let ref = attachment
            loadedImage = await Task.detached(priority: .utility) {
                if let thumb = ComposerAttachmentService.preview(ref).thumbnail, let img = NSImage(data: thumb) {
                    return img
                }
                return NSImage(contentsOfFile: ref.path)
            }.value
        }
    }
}

private struct SentPolaroidTile: View {
    let attachment: AttachmentRef
    let width: CGFloat
    let height: CGFloat
    @State private var thumbnail: Data?
    @State private var showingPreview = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            if let thumbnail, let image = NSImage(data: thumbnail) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                Image(mingCute: "photo", size: 22)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(colorScheme == .dark ? 0.22 : 0.8), lineWidth: 1.5))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.12), radius: 6, y: 2)
        .contentShape(shape)
        .onTapGesture { showingPreview = true }
        .popover(isPresented: $showingPreview, arrowEdge: .top) {
            AttachmentImagePopover(attachment: attachment, fallbackData: thumbnail)
        }
        .task(id: attachment.id) {
            let ref = attachment
            thumbnail = await Task.detached(priority: .utility) {
                ComposerAttachmentService.preview(ref).thumbnail
            }.value
        }
    }
}

private struct SentTactileFileCard: View {
    let attachment: AttachmentRef
    let accentColor: Color
    let compact: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }
    private var fileExt: String? { ComposerTextPreview.fileExtensionLabel(attachment.path) }
    private var fileSize: String { ByteCountFormatter.string(fromByteCount: Int64(attachment.byteSize), countStyle: .file) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let cardFill = colorScheme == .dark
            ? Color(white: hovering ? 0.22 : 0.18)
            : Color(white: hovering ? 0.98 : 0.955)

        Group {
            if compact {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Image(mingCute: "doc", size: 18)
                            .foregroundStyle(accentColor)
                        Spacer(minLength: 0)
                        if let fileExt {
                            Text(fileExt)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(accentColor.opacity(0.14), in: .capsule)
                        }
                    }
                    Spacer(minLength: 2)
                    Text(fileName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .padding(10)
                .frame(width: 94, height: 86, alignment: .topLeading)
            } else {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        Image(mingCute: "doc", size: 20)
                            .foregroundStyle(accentColor)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(fileName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            if let fileExt {
                                Text(fileExt)
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(accentColor)
                            }
                            Text(fileSize)
                                .font(.system(size: 11.5))
                                .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                        }
                    }
                    .frame(maxWidth: 160, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
        .background(shape.fill(cardFill))
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08), lineWidth: 0.75))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: hovering ? 8 : 4, y: hovering ? 3 : 1.5)
        .rotationEffect(.degrees(compact ? 0 : (hovering ? 0 : -1.2)))
        .offset(y: compact ? 0 : (hovering ? -2 : 0))
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: hovering)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture {
            let url = URL(filePath: attachment.path)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
            }
        }
        .help("\(fileName) (\(fileSize))")
    }
}

/// A miniature dog-eared paper manuscript card for sent long pasted text.
private struct SentDogEarNoteCard: View {
    let snippet: MessagePastedText
    let accentColor: Color
    let compact: Bool
    @State private var hovering = false
    @State private var showingPopover = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmed: String {
        snippet.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let width: CGFloat = compact ? 94 : 188
        let height: CGFloat = compact ? 86 : 94
        let dogEarSize: CGFloat = compact ? 15 : 18
        let shape = DogEarCardShape(cornerRadius: 14, foldSize: dogEarSize)
        let paperFill = colorScheme == .dark
            ? Color(red: 0.19, green: 0.19, blue: 0.205)
            : Color(red: 0.995, green: 0.992, blue: 0.978)

        ZStack(alignment: .bottomLeading) {
            Text(trimmed)
                .font(.system(size: compact ? 8.5 : 10.5, weight: .regular))
                .lineSpacing(compact ? 1.5 : 2.2)
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .multilineTextAlignment(.leading)
                .lineLimit(compact ? 4 : 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 10)
                .padding(.leading, 10)
                .padding(.trailing, dogEarSize + 4)
                .padding(.bottom, 24)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.62),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            HStack(spacing: 4) {
                Image(mingCute: "doc.on.clipboard", size: 10)
                    .foregroundStyle(accentColor.opacity(0.9))
                Text(String(format: NSLocalizedString("%d 字", comment: ""), snippet.text.count))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(
                Capsule().fill(accentColor.opacity(colorScheme == .dark ? 0.16 : 0.11))
            )
            .padding(.leading, 8)
            .padding(.bottom, 7)
        }
        .frame(width: width, height: height)
        .background(shape.fill(paperFill))
        .overlay(alignment: .topTrailing) {
            DogEarFlapShape(foldSize: dogEarSize)
                .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                .frame(width: dogEarSize, height: dogEarSize)
        }
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.09), lineWidth: 0.75))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.09), radius: hovering ? 9 : 4.5, y: hovering ? 3.5 : 1.5)
        .rotationEffect(.degrees(compact ? 0 : (hovering ? 0 : -1.4)))
        .offset(y: compact ? 0 : (hovering ? -2 : 0))
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: hovering)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture { showingPopover = true }
        .popover(isPresented: $showingPopover, arrowEdge: .leading) {
            PastedTextPreviewPopover(snippet: snippet)
        }
        .help(String(ComposerTextPreview.singleLine(snippet.text).prefix(140)))
    }
}

private struct DogEarCardShape: InsettableShape {
    let cornerRadius: CGFloat
    let foldSize: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> DogEarCardShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let cr = max(0, min(cornerRadius - insetAmount, min(r.width, r.height) / 2))
        let fold = max(0, foldSize - insetAmount * 0.5)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + cr, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
        path.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr,
                    startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: r.minX + cr, y: r.maxY))
        path.addArc(center: CGPoint(x: r.minX + cr, y: r.maxY - cr), radius: cr,
                    startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + cr))
        path.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

private struct DogEarFlapShape: Shape {
    let foldSize: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + 4, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - 4),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}
