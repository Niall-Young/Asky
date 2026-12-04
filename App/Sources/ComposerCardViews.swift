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
    static let quoteRowHeight: CGFloat = 62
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
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onRemove) {
                    Image(mingCute: "xmark", size: 9.5)
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.86) : Color.black.opacity(0.68))
                        .frame(width: 20, height: 20)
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
            Text(preview)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.trailing, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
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
        .onTapGesture {
            AttachmentPreviewOpener.openImage(attachment, fallbackData: thumbnail ?? loadedThumbnail)
        }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: String(format: NSLocalizedString("删除附件：%@", comment: ""), fileName),
                action: onRemove
            )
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
            AttachmentPreviewOpener.openFile(attachment)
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

// MARK: - Shared Attachment Preview Routing

@MainActor
private enum AttachmentPreviewOpener {
    static func openImage(_ attachment: AttachmentRef, fallbackImage: NSImage? = nil, fallbackData: Data? = nil) {
        let url = URL(filePath: attachment.path)
        let fileName = url.lastPathComponent
        let file = PreviewFile.image(url)
        if file.isAvailable {
            ContentPreviewWindow.shared.show(file: file, label: fileName)
        } else if let image = fallbackImage ?? fallbackData.flatMap(NSImage.init(data:)) {
            ContentPreviewWindow.shared.show(image: image, label: fileName)
        }
    }

    static func openImageGallery(_ attachments: [AttachmentRef], initialIndex: Int,
                                 fallbackImages: [String: NSImage] = [:]) {
        let items = attachments.map { attachment -> PreviewGalleryItem in
            let url = URL(filePath: attachment.path)
            let fileName = url.lastPathComponent
            let file = PreviewFile.image(url)
            return PreviewGalleryItem(
                id: attachment.id,
                label: fileName,
                file: file.isAvailable ? file : nil,
                fallbackImage: fallbackImages[attachment.id]
            )
        }
        ContentPreviewWindow.shared.show(gallery: items, initialIndex: initialIndex)
    }

    static func openFile(_ attachment: AttachmentRef) {
        let url = URL(filePath: attachment.path)
        if let preview = PreviewFile(url: url), preview.isAvailable {
            ContentPreviewWindow.shared.show(file: preview, label: url.lastPathComponent)
        } else if FileManager.default.fileExists(atPath: url.path) {
            ToolService.revealInFinder(url)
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

/// Muse-style sent quote card designed to sit tucked right behind the user's reply bubble.
struct SentQuoteBubbleCard: View {
    let quotes: [MessageQuote]
    let overlapsBelow: Bool
    let canRevealReply: (String) -> Bool
    let onRevealReply: (String) -> Void
    @State private var activeFullQuote: MessageQuote?
    @Environment(\.colorScheme) private var colorScheme

    private var surfaceFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(quotes) { quote in
                let isReply = quote.kind == .reply
                let disabled = isReply && !canRevealReply(quote.sourceMessageID)
                Button {
                    if isReply {
                        onRevealReply(quote.sourceMessageID)
                    } else {
                        activeFullQuote = quote
                    }
                } label: {
                    Text(ComposerTextPreview.quotePreview(quote))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityLabel(isReply ? NSLocalizedString("查看原回复", comment: "") : ComposerTextPreview.quotePreview(quote))
                .accessibilityIdentifier(isReply ? "reply-reference-" + quote.id : "quote-reference-" + quote.id)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, overlapsBelow ? 20 : 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(surfaceFill)
        )
        .popover(item: $activeFullQuote, arrowEdge: .top) { quote in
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
        .frame(maxWidth: AgentLayout.userBubbleMaxWidth, alignment: .trailing)
    }
}

/// Sent attachments separated by media type:
/// - Images render in a Muse-style photo grid (capped at 9 tiles with a `+N` overflow badge)
///   that opens the multi-image preview window on click.
/// - Files and pasted notes render below as clean right-aligned cards.
struct SentAttachmentDeck: View {
    let attachments: [AttachmentRef]
    let pastedTexts: [MessagePastedText]
    let accentColor: Color

    @State private var showAllNonImages = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxVisibleNonImages = 3

    private var imageAttachments: [AttachmentRef] {
        attachments.filter { $0.kind == .image }
    }

    private var nonImageItems: [ComposerTrayItem] {
        attachments.filter { $0.kind != .image }.map { .attachment($0) }
            + pastedTexts.map { .pastedText($0) }
    }

    var body: some View {
        let images = imageAttachments
        let others = nonImageItems
        if !images.isEmpty || !others.isEmpty {
            VStack(alignment: .trailing, spacing: 8) {
                if images.count == 1, let only = images.first {
                    SentHeroImageCard(attachment: only)
                } else if images.count > 1 {
                    SentImageGrid(attachments: images)
                }

                if !others.isEmpty {
                    nonImageList(others)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func nonImageList(_ items: [ComposerTrayItem]) -> some View {
        let visibleItems = showAllNonImages ? items : Array(items.prefix(Self.maxVisibleNonImages))
        let hiddenCount = max(0, items.count - Self.maxVisibleNonImages)

        VStack(alignment: .trailing, spacing: 6) {
            ForEach(visibleItems) { item in
                switch item {
                case .attachment(let ref):
                    SentTactileFileCard(attachment: ref, compact: false)
                case .pastedText(let snippet):
                    SentDogEarNoteCard(snippet: snippet, accentColor: accentColor, compact: false)
                }
            }

            if hiddenCount > 0 {
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)) {
                        showAllNonImages.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showAllNonImages
                             ? NSLocalizedString("收起", comment: "")
                             : String(format: NSLocalizedString("展开其余 %d 个附件", comment: ""), hiddenCount))
                        Image(systemName: showAllNonImages ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Muse-style square photo grid capped at 9 tiles (`+N` scrim on the 9th tile when overflowing).
/// Clicking any tile opens the full multi-image preview starting at that index.
private struct SentImageGrid: View {
    let attachments: [AttachmentRef]

    private static let maxVisible = 9
    private static let spacing: CGFloat = 3
    private static let outerRadius: CGFloat = 16
    private static let innerRadius: CGFloat = 4

    @State private var loadedImages: [String: NSImage] = [:]

    private var visibleCount: Int { min(attachments.count, Self.maxVisible) }
    private var overflowCount: Int { max(0, attachments.count - Self.maxVisible) }
    private var columns: Int { (visibleCount == 2 || visibleCount == 4) ? 2 : 3 }
    private var tileSize: CGFloat { columns == 2 ? 128.5 : 86 }

    private var rows: [[Int]] {
        var result: [[Int]] = []
        var idx = 0
        while idx < visibleCount {
            let end = min(idx + columns, visibleCount)
            result.append(Array(idx..<end))
            idx = end
        }
        return result
    }

    private func occupiedPositions(for gridRows: [[Int]]) -> Set<GridPosition> {
        var set: Set<GridPosition> = []
        for (rowIdx, row) in gridRows.enumerated() {
            let colOffset = columns - row.count
            for (localCol, _) in row.enumerated() {
                set.insert(GridPosition(row: rowIdx, col: colOffset + localCol))
            }
        }
        return set
    }

    private func cornerRadii(row: Int, col: Int, occupied: Set<GridPosition>) -> RectangleCornerRadii {
        let hasTop = occupied.contains(GridPosition(row: row - 1, col: col))
        let hasBottom = occupied.contains(GridPosition(row: row + 1, col: col))
        let hasLeft = occupied.contains(GridPosition(row: row, col: col - 1))
        let hasRight = occupied.contains(GridPosition(row: row, col: col + 1))

        return RectangleCornerRadii(
            topLeading: (!hasTop && !hasLeft) ? Self.outerRadius : Self.innerRadius,
            bottomLeading: (!hasBottom && !hasLeft) ? Self.outerRadius : Self.innerRadius,
            bottomTrailing: (!hasBottom && !hasRight) ? Self.outerRadius : Self.innerRadius,
            topTrailing: (!hasTop && !hasRight) ? Self.outerRadius : Self.innerRadius
        )
    }

    var body: some View {
        let gridRows = rows
        let occupied = occupiedPositions(for: gridRows)

        VStack(alignment: .trailing, spacing: Self.spacing) {
            ForEach(Array(gridRows.enumerated()), id: \.offset) { rowIdx, row in
                let colOffset = columns - row.count
                HStack(spacing: Self.spacing) {
                    ForEach(Array(row.enumerated()), id: \.element) { localCol, itemIndex in
                        let attachment = attachments[itemIndex]
                        let col = colOffset + localCol
                        let isOverflowTile = (itemIndex == Self.maxVisible - 1) && overflowCount > 0
                        SentGridImageTile(
                            attachment: attachment,
                            size: tileSize,
                            radii: cornerRadii(row: rowIdx, col: col, occupied: occupied),
                            overflowCount: isOverflowTile ? overflowCount : 0,
                            onLoaded: { image in loadedImages[attachment.id] = image },
                            onTap: {
                                AttachmentPreviewOpener.openImageGallery(
                                    attachments,
                                    initialIndex: itemIndex,
                                    fallbackImages: loadedImages
                                )
                            }
                        )
                    }
                }
            }
        }
    }
}

private struct GridPosition: Hashable {
    let row: Int
    let col: Int
}

private struct SentGridImageTile: View {
    let attachment: AttachmentRef
    let size: CGFloat
    let radii: RectangleCornerRadii
    let overflowCount: Int
    let onLoaded: (NSImage) -> Void
    let onTap: () -> Void

    @State private var loadedImage: NSImage?
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
        ZStack {
            if let image = loadedImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
            } else {
                Rectangle().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                Image(mingCute: "photo", size: 22)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            }

            if overflowCount > 0 {
                Color.black.opacity(hovering ? 0.44 : 0.54)
                Text("+\(overflowCount)")
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            } else if hovering {
                Color.white.opacity(colorScheme == .dark ? 0.08 : 0.12)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(colorScheme == .dark ? 0.14 : 0.65), lineWidth: 0.75))
        .contentShape(shape)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            overflowCount > 0
                ? String(format: NSLocalizedString("查看全部图片，还有 %d 张", comment: ""), overflowCount)
                : URL(filePath: attachment.path).lastPathComponent
        )
        .task(id: attachment.id) {
            let ref = attachment
            let image = await Task.detached(priority: .utility) { () -> NSImage? in
                if let thumb = ComposerAttachmentService.preview(ref).thumbnail, let img = NSImage(data: thumb) {
                    return img
                }
                return NSImage(contentsOfFile: ref.path)
            }.value
            if let image {
                loadedImage = image
                onLoaded(image)
            }
        }
    }
}

private struct SentHeroImageCard: View {
    let attachment: AttachmentRef
    @State private var loadedImage: NSImage?
    @State private var hovering = false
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
        .onTapGesture {
            AttachmentPreviewOpener.openImage(attachment, fallbackImage: loadedImage)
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

private struct SentTactileFileCard: View {
    let attachment: AttachmentRef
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
        let neutralIconColor = ThemeColor.kIconSubtle.color(for: colorScheme)
        let neutralBadgeTextColor = ThemeColor.kTextSubtle.color(for: colorScheme)
        let neutralBadgeFill = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)

        Group {
            if compact {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(mingCute: "doc", size: 18)
                            .foregroundStyle(neutralIconColor)
                        Spacer(minLength: 0)
                        if let fileExt {
                            Text(fileExt)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(neutralBadgeTextColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(neutralBadgeFill, in: .capsule)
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
                            .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                        Image(mingCute: "doc", size: 20)
                            .foregroundStyle(neutralIconColor)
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
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(neutralBadgeTextColor)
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
        .offset(y: compact ? 0 : (hovering ? -1.5 : 0))
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: hovering)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture {
            AttachmentPreviewOpener.openFile(attachment)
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
            ? Color(.sRGB, red: 0.19, green: 0.19, blue: 0.19)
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
        .offset(y: compact ? 0 : (hovering ? -1.5 : 0))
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
