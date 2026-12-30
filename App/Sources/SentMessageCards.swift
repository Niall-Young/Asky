import AppKit
import SwiftUI
import Contracts
import LocalStore
import MarkdownUI
import Theme
import ToolService


// MARK: - Creative Sent Message Presentation

private struct QuoteNaturalHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct QuotePreviewHeightClampLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let width = proposal.width.map { min(natural.width, $0) } ?? natural.width
        return CGSize(width: width, height: min(natural.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let natural = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        content.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: natural.height)
        )
    }
}

private struct SentReplyMarkdownPreview: View {
    let text: String
    var maxHeight: CGFloat = 132
    @State private var isOverflowing = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let parts = ChatFormParser.parse(text, streaming: false)
        let content = Group {
            if parts.isEmpty {
                Text(NSLocalizedString("回复消息", comment: ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(parts) { part in
                        switch part.content {
                        case .markdown(let body):
                            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                ChatMarkdownView(text: trimmed, compactQuote: true)
                                    .environment(\.chatMarkdownInBubble, true)
                            }
                        case .form(let form):
                            let summary = ComposerTextPreview.singleLine(
                                form.title ?? form.fields.map(\.label).joined(separator: "、")
                            )
                            if !summary.isEmpty {
                                Text(summary)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        }

        let clamped = QuotePreviewHeightClampLayout(maxHeight: maxHeight) {
            content
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: QuoteNaturalHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .clipped()
        .onPreferenceChange(QuoteNaturalHeightKey.self) { height in
            let next = height > maxHeight + 1
            if isOverflowing != next { isOverflowing = next }
        }

        clamped.mask(
            VStack(spacing: 0) {
                Color.black
                LinearGradient(
                    colors: [.black, isOverflowing ? .clear : .black],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 24)
            }
        )
    }
}

/// Muse-style sent quote card designed to sit tucked right behind the user's reply bubble.
struct SentQuoteBubbleCard: View {
    let quotes: [MessageQuote]
    let overlapsBelow: Bool
    let canRevealReply: (String) -> Bool
    let onRevealReply: (MessageQuote) -> Void
    @State private var activeFullQuote: MessageQuote?
    @Environment(\.colorScheme) private var colorScheme

    private var surfaceFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045)
    }

    private var codeBackground: NSColor {
        colorScheme == .dark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.065)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(quotes) { quote in
                let isReply = quote.kind == .reply
                let disabled = isReply && !canRevealReply(quote.sourceMessageID)
                let preview = ComposerTextPreview.quotePreviewContent(quote)
                Button {
                    if isReply {
                        onRevealReply(quote)
                    } else {
                        activeFullQuote = quote
                    }
                } label: {
                    Group {
                        if isReply, !quote.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            SentReplyMarkdownPreview(text: quote.text)
                        } else {
                            QuotePreviewText(
                                content: preview,
                                fontSize: 13,
                                lineLimit: 2,
                                lineSpacing: 3,
                                shrinkToFit: true,
                                foreground: NSColor(ThemeColor.kTextSubtle.color(for: colorScheme)),
                                codeBackground: codeBackground
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .allowsHitTesting(false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .disabled(disabled)
                .pointingHandCursor(enabled: !disabled)
                .help(String(preview.plainText.prefix(180)))
                .accessibilityLabel(isReply ? NSLocalizedString("查看原回复", comment: "") : preview.plainText)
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
                AskyScrollView {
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
/// - Images render in a Muse-style photo grid capped at 9 tiles (`+N` scrim on the 9th tile when overflowing)
///   that opens the multi-image preview window on click.
/// - Files and pasted notes render below as clean right-aligned cards.
struct SentAttachmentDeck: View {
    let attachments: [AttachmentRef]
    let pastedTexts: [MessagePastedText]

    var suppliedThumbnails: [String: Data] = [:]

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
                    SentHeroImageCard(attachment: only, thumbnail: suppliedThumbnails[only.id])
                } else if images.count > 1 {
                    SentImageGrid(attachments: images)
                }

                if !others.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(others) { item in
                            switch item {
                            case .attachment(let ref):
                                SentTactileFileCard(attachment: ref, compact: false)
                            case .pastedText(let snippet):
                                SentDogEarNoteCard(snippet: snippet, compact: false)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Muse-style square photo grid capped at 9 visible tiles (`+N` scrim on the 9th tile when overflowing).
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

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
                Color.black.opacity(0.54)
                Text("+\(overflowCount)")
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08), lineWidth: 0.75))
        .contentShape(shape)
        .onAttachmentPreview(attachment, perform: onTap)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            overflowCount > 0
                ? String(format: NSLocalizedString("查看全部图片，还有 %d 张", comment: ""), overflowCount)
                : URL(filePath: attachment.path).lastPathComponent
        )
        .task(id: "\(attachment.id)#\(attachment.path)#\(Int(size.rounded()))#\(displayScale)") {
            let image = await AttachmentThumbnailLoader.load(
                for: attachment,
                pointSize: CGSize(width: size, height: size),
                displayScale: displayScale
            )
            if let image {
                loadedImage = image
                onLoaded(image)
            }
        }
    }
}

private struct SentHeroImageCard: View {
    let attachment: AttachmentRef
    let thumbnail: Data?
    @State private var loadedImage: NSImage?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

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
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08), lineWidth: 0.75))
        .contentShape(shape)
        .onAttachmentPreview(attachment) {
            guard thumbnail == nil else { return }
            AttachmentPreviewOpener.openImage(attachment, fallbackImage: loadedImage)
        }
        .task(id: "\(attachment.path)#\(displayScale)") {
            if let thumbnail {
                loadedImage = NSImage(data: thumbnail)
                return
            }
            loadedImage = await AttachmentThumbnailLoader.load(
                for: attachment,
                pointSize: CGSize(width: 168, height: 126),
                displayScale: displayScale
            )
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
        let cardFill = SolidWindowPalette.sentFileCardFill(colorScheme, hovered: hovering)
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
                                .font(.system(size: 12, weight: .bold))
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
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                        .fileNameLineLimit(2)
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
                            .fileNameLineLimit(1)
                        HStack(spacing: 5) {
                            if let fileExt {
                                Text(fileExt)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(neutralBadgeTextColor)
                            }
                            Text(fileSize)
                                .font(.system(size: 12))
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onAttachmentPreview(attachment) {
            AttachmentPreviewOpener.openFile(attachment)
        }
        .help("\(fileName) (\(fileSize))")
    }
}

/// A miniature dog-eared paper manuscript card for sent long pasted text.
private struct SentDogEarNoteCard: View {
    let snippet: MessagePastedText
    let compact: Bool
    @State private var showingPopover = false
    @State private var isOverflowing = false
    @Environment(\.colorScheme) private var colorScheme

    private var trimmed: String {
        snippet.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let width: CGFloat = compact ? 116 : 224
        let height: CGFloat = compact ? 90 : 114
        let dogEarSize: CGFloat = compact ? 15 : 18
        let textPadding = EdgeInsets(
            top: compact ? 9 : 11,
            leading: compact ? 10 : 12,
            bottom: compact ? 28 : 34,
            trailing: dogEarSize + 6
        )
        let maxTextHeight = height - textPadding.top - textPadding.bottom
        let shape = DogEarCardShape(cornerRadius: 14, foldSize: dogEarSize)
        let paperFill = SolidWindowPalette.sentNoteCardFill(colorScheme)

        // Clamp the manuscript to the space above the character count and only fade the last
        // few points when the text is actually cut off, matching the sent quote card.
        let clamped = QuotePreviewHeightClampLayout(maxHeight: maxTextHeight) {
            Text(trimmed)
                .font(.system(size: compact ? 12 : 12.5, weight: .regular))
                .lineSpacing(compact ? 2 : 2.5)
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: QuoteNaturalHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .clipped()
        .onPreferenceChange(QuoteNaturalHeightKey.self) { natural in
            let next = natural > maxTextHeight + 1
            if isOverflowing != next { isOverflowing = next }
        }

        ZStack(alignment: .bottomLeading) {
            clamped.mask(
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, isOverflowing ? .clear : .black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 24)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(textPadding)

            Text(String(format: NSLocalizedString("%d 字", comment: ""), snippet.text.count))
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .padding(.leading, compact ? 10 : 12)
                .padding(.bottom, compact ? 8 : 10)
        }
        .frame(width: width, height: height)
        .background(shape.fill(paperFill))
        .overlay(alignment: .topTrailing) {
            DogEarFlapShape(foldSize: dogEarSize)
                .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07))
                .frame(width: dogEarSize, height: dogEarSize)
        }
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.09), lineWidth: 0.75))
        .contentShape(shape)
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
