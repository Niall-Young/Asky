import AppKit
import Contracts
import MarkdownUI
import SwiftUI
import Theme
import ToolService

/// File card stack rendered below assistant replies when AI generates files.
struct ChatGeneratedFileCardStack: View {
    let files: [GeneratedFileCard]
    var grouping: ChatBubbleGrouping = .solo
    var onPreview: (GeneratedFileCard) -> Void
    var onSave: (GeneratedFileCard) -> Void
    var onCopy: (GeneratedFileCard) -> Void
    var onOpenExternal: (GeneratedFileCard) -> Void
    var onRevealInFinder: (GeneratedFileCard) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                let cardGrouping = ChatBubbleGrouping(
                    connectsAbove: index == 0 ? grouping.connectsAbove : true,
                    connectsBelow: index == files.count - 1 ? grouping.connectsBelow : true
                )
                ChatGeneratedFileCard(
                    card: file,
                    grouping: cardGrouping,
                    onPreview: { onPreview(file) },
                    onSave: { onSave(file) },
                    onCopy: { onCopy(file) },
                    onOpenExternal: { onOpenExternal(file) },
                    onRevealInFinder: { onRevealInFinder(file) }
                )
            }
        }
    }
}

/// Native file card matching Figma `169:179` (360 × 254 pt):
/// - Single-row header with filename (14/400) + file size (14/400) and 1 pt bottom divider.
/// - 120 pt rounded-12 preview stage whose bottom melts seamlessly into the card surface.
/// - Right-aligned action row with "访达中显示" and "打开" (14/500, 40 pt tall, radius 12).
/// - Clicking the card opens `ContentPreviewWindow`; dragging exports the file directly.
struct ChatGeneratedFileCard: View {
    let card: GeneratedFileCard
    var grouping: ChatBubbleGrouping = .solo
    var onPreview: () -> Void
    var onSave: () -> Void
    var onCopy: () -> Void
    var onOpenExternal: () -> Void
    var onRevealInFinder: () -> Void
    var onReply: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var preview: GeneratedFilePreviewContent?
    @State private var revealHovered = false
    @State private var openHovered = false

    private static let cardWidth: CGFloat = 360
    static let cardCornerRadius: CGFloat = 24
    static let linkedCornerRadius: CGFloat = 6
    private static let headerLineHeight: CGFloat = 22
    private static let previewHeight: CGFloat = 120
    private static let previewCornerRadius: CGFloat = 12

    private var fileURL: URL { URL(filePath: card.path) }
    private var fileExists: Bool { FileManager.default.fileExists(atPath: card.path) }
    private var canCopyText: Bool { fileExists && GeneratedFileService.canCopyTextContent(of: fileURL) }

    private var sizeLine: String {
        guard fileExists else {
            return NSLocalizedString("文件已移除", comment: "")
        }
        return ByteCountFormatter.string(fromByteCount: Int64(card.byteSize), countStyle: .file)
    }

    var body: some View {
        let bubbleShape = UnevenRoundedRectangle(
            cornerRadii: grouping.cornerRadii(
                for: .leading,
                outerRadius: Self.cardCornerRadius,
                linkedRadius: Self.linkedCornerRadius
            ),
            style: .circular
        )

        VStack(alignment: .leading, spacing: 0) {
            headerSection

            if fileExists {
                Rectangle()
                    .fill(SolidWindowPalette.separator(scheme))
                    .frame(height: 1)

                if let preview, preview.hasVisualStage {
                    previewStage(for: preview)
                        .padding(.vertical, 12)
                        .transition(.opacity)
                } else {
                    previewPlaceholder
                        .padding(.vertical, 12)
                }

                actionRow
                    .padding(.top, 8)
                    .padding(.bottom, 16)
            }
        }
        .padding(.horizontal, 16)
        .frame(width: Self.cardWidth, alignment: .leading)
        .background {
            bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
        }
        .overlay {
            bubbleShape.strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
        }
        .clipShape(bubbleShape)
        .contentShape(bubbleShape)
        .pointingHandCursor(enabled: fileExists)
        .onTapGesture {
            if fileExists { onPreview() }
        }
        .onDrag {
            GeneratedFileService.dragItemProvider(for: fileURL, fileName: card.fileName)
        }
        .contextMenu {
            if fileExists {
                Button(NSLocalizedString("打开", comment: ""), action: onOpenExternal)
                Button(NSLocalizedString("预览", comment: ""), action: onPreview)
                Button(NSLocalizedString("另存为", comment: ""), action: onSave)
                Button(NSLocalizedString("访达中显示", comment: ""), action: onRevealInFinder)
                if canCopyText {
                    Divider()
                    Button(NSLocalizedString("复制内容", comment: ""), action: onCopy)
                }
            }
            if onReply != nil || onShare != nil {
                if fileExists {
                    Divider()
                }
                if let onReply {
                    Button(NSLocalizedString("回复消息", comment: ""), action: onReply)
                }
                if let onShare {
                    Button(NSLocalizedString("分享回复", comment: ""), action: onShare)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.fileName), \(sizeLine)")
        .accessibilityIdentifier("generated-file-card-" + card.id)
        .task(id: card.path) {
            guard fileExists else {
                preview = nil
                return
            }
            if let cached = GeneratedFilePreviewCache.shared.cachedPreview(for: fileURL) {
                preview = cached
                return
            }
            let loaded = await GeneratedFilePreviewCache.shared.loadPreview(
                for: fileURL,
                fileExtension: card.fileExtension
            )
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                preview = loaded
            }
        }
    }

    // MARK: - Header (`169:180`)

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 20) {
            Text(card.fileName)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(fileExists ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
                .fileNameLineLimit(1)
                .frame(maxWidth: .infinity, minHeight: Self.headerLineHeight, alignment: .leading)

            Text(sizeLine)
                .font(.system(size: 14, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                .lineLimit(1)
                .fixedSize()
                .frame(minHeight: Self.headerLineHeight, alignment: .trailing)
        }
        .padding(.top, 12)
        .padding(.bottom, fileExists ? 11 : 12)
    }

    // MARK: - Preview Stage (`169:183` / `169:372`)

    private var previewPlaceholder: some View {
        RoundedRectangle(cornerRadius: Self.previewCornerRadius, style: .continuous)
            .fill(SolidWindowPalette.generatedFilePreviewFill(scheme))
            .frame(maxWidth: .infinity)
            .frame(height: Self.previewHeight)
            .mask(previewBottomMeltMask)
            .allowsHitTesting(false)
    }

    private func previewStage(for content: GeneratedFilePreviewContent) -> some View {
        let previewShape = RoundedRectangle(cornerRadius: Self.previewCornerRadius, style: .continuous)

        return ZStack(alignment: .topLeading) {
            SolidWindowPalette.generatedFilePreviewFill(scheme)

            Group {
                switch content {
                case .markdown(let excerpt, let directory):
                    GeneratedFileMarkdownPreview(excerpt: excerpt, directory: directory)
                case .htmlSnapshot(let image):
                    rasterPreview(image: image)
                case .pdfPage(let image):
                    rasterPreview(image: image)
                case .richText(let text):
                    GeneratedFileProsePreview(text: text)
                case .code(let codePreview):
                    GeneratedFileCodePreview(preview: codePreview)
                case .table(let tablePreview):
                    GeneratedFileTablePreview(preview: tablePreview)
                case .image(let image):
                    rasterPreview(image: image)
                case .video(let thumbnail):
                    ZStack {
                        rasterPreview(image: thumbnail)
                        Circle()
                            .fill(Color.black.opacity(0.42))
                            .frame(width: 34, height: 34)
                            .overlay {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .offset(x: 1)
                            }
                    }
                case .none:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.previewHeight, maxHeight: Self.previewHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.previewHeight)
        .clipShape(previewShape)
        .mask(previewBottomMeltMask)
        .allowsHitTesting(false)
    }

    /// Soft bottom fade melting both the preview content and its lifted surface smoothly into the card background.
    private var previewBottomMeltMask: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0.0),
                .init(color: .black, location: 0.54),
                .init(color: .black.opacity(0.72), location: 0.74),
                .init(color: .black.opacity(0.24), location: 0.90),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func rasterPreview(image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity, minHeight: Self.previewHeight, maxHeight: Self.previewHeight, alignment: .top)
            .clipped()
    }

    // MARK: - Action Row (`169:190`)

    private var actionRow: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)

            cardActionButton(
                title: NSLocalizedString("访达中显示", comment: ""),
                hovered: $revealHovered,
                identifier: "generated-file-reveal-" + card.id,
                action: onRevealInFinder
            )

            cardActionButton(
                title: NSLocalizedString("打开", comment: ""),
                hovered: $openHovered,
                identifier: "generated-file-open-" + card.id,
                action: onOpenExternal
            )
        }
    }

    private func cardActionButton(
        title: String,
        hovered: Binding<Bool>,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.previewCornerRadius, style: .continuous)
        let fill = hovered.wrappedValue
            ? ThemeColor("borderIntense").color(for: scheme)
            : ThemeColor("backgroundPrimarySubtle").color(for: scheme)

        return Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle((hovered.wrappedValue ? ThemeColor.kText : ThemeColor.kTextSubtle).color(for: scheme))
                .lineLimit(1)
                .padding(.horizontal, 20)
                .frame(height: 40)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
        .buttonStyle(.pressless)
        .onHover { hovered.wrappedValue = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered.wrappedValue)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Adaptive Miniature Markdown Preview

private struct GeneratedFileMarkdownPreview: View {
    let excerpt: String
    let directory: URL
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let parsed = MarkdownContent(ChatMarkdownView.escapeSingleTildes(excerpt))
        let ink = ThemeColor.kText.color(for: scheme)
        let subtleInk = ThemeColor.kTextSubtle.color(for: scheme)
        let inlineCodeFill = SolidWindowPalette.generatedFileInlineCodeFill(scheme)
        let codeBlockFill = SolidWindowPalette.generatedFileMarkdownCodeBlockFill(scheme)
        let dividerColor = ThemeColor.kBorder.color(for: scheme)

        Markdown(parsed, baseURL: directory, imageBaseURL: directory)
            .markdownTextStyle {
                FontSize(10.5)
                FontWeight(.regular)
                ForegroundColor(ink)
            }
            .markdownTextStyle(\.code) {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                ForegroundColor(ink)
                BackgroundColor(inlineCodeFill)
            }
            .markdownTextStyle(\.strong) {
                FontWeight(.semibold)
            }
            .markdownTextStyle(\.link) {
                ForegroundColor(ThemeColor.kTextLink.color(for: scheme))
            }
            .markdownBlockStyle(\.heading1) { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontSize(13)
                        FontWeight(.semibold)
                        ForegroundColor(ink)
                    }
                    .markdownMargin(top: 0, bottom: 5)
            }
            .markdownBlockStyle(\.heading2) { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontSize(12)
                        FontWeight(.semibold)
                        ForegroundColor(ink)
                    }
                    .markdownMargin(top: 5, bottom: 3)
            }
            .markdownBlockStyle(\.heading3) { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontSize(11)
                        FontWeight(.medium)
                        ForegroundColor(ink)
                    }
                    .markdownMargin(top: 4, bottom: 2)
            }
            .markdownBlockStyle(\.paragraph) { configuration in
                configuration.label
                    .lineSpacing(2.5)
                    .markdownMargin(top: 0, bottom: 4.5)
            }
            .markdownBlockStyle(\.listItem) { configuration in
                configuration.label
                    .lineSpacing(2)
                    .markdownMargin(top: 1.5, bottom: 1.5)
            }
            .markdownBlockStyle(\.blockquote) { configuration in
                HStack(alignment: .top, spacing: 7) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(dividerColor)
                        .frame(width: 2)
                    configuration.label
                        .markdownTextStyle {
                            ForegroundColor(subtleInk)
                        }
                }
                .markdownMargin(top: 2, bottom: 4)
            }
            .markdownBlockStyle(\.codeBlock) { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(9)
                        ForegroundColor(ink)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(codeBlockFill)
                    )
                    .markdownMargin(top: 2, bottom: 4)
            }
            .markdownBlockStyle(\.thematicBreak) {
                Rectangle()
                    .fill(dividerColor)
                    .frame(height: 0.75)
                    .markdownMargin(top: 4, bottom: 4)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 14)
    }
}

// MARK: - Adaptive Prose / Rich-Text Preview

private struct GeneratedFileProsePreview: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(ThemeColor.kText.color(for: scheme))
            .lineSpacing(3.5)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 14)
    }
}

// MARK: - Adaptive Miniature Code / Text Preview

private struct GeneratedFileCodePreview: View {
    let preview: GeneratedFilePreviewContent.CodePreview
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if preview.isSourceCode {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(preview.lines.prefix(7)) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(line.number)")
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(SolidWindowPalette.generatedFileCodeGutter(scheme))
                            .frame(width: 18, alignment: .trailing)

                        styledLineText(line)
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        } else {
            GeneratedFileProsePreview(
                text: preview.lines
                    .prefix(7)
                    .map { $0.segments.map(\.text).joined() }
                    .joined(separator: "\n")
            )
        }
    }

    private func styledLineText(_ line: GeneratedFilePreviewContent.CodeLine) -> Text {
        var result = Text("")
        for segment in line.segments {
            let color = SolidWindowPalette.codePreviewColor(for: segment.role, scheme: scheme)
            let piece = Text(segment.text)
                .foregroundColor(color)
                .fontWeight(segment.isBold ? .semibold : .regular)
            result = result + piece
        }
        return result
    }
}

// MARK: - Adaptive Miniature CSV / TSV Table Preview

private struct GeneratedFileTablePreview: View {
    let preview: GeneratedFilePreviewContent.TablePreview
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let headerFill = SolidWindowPalette.generatedFileTableHeaderFill(scheme)
        let gridBorder = SolidWindowPalette.generatedFileTableGridBorder(scheme)

        VStack(alignment: .leading, spacing: 0) {
            tableRow(cells: preview.headers, isHeader: true, gridBorder: gridBorder)
                .background(headerFill)

            ForEach(Array(preview.rows.prefix(4).enumerated()), id: \.offset) { _, row in
                Rectangle()
                    .fill(gridBorder)
                    .frame(height: 0.75)
                tableRow(cells: row, isHeader: false, gridBorder: gridBorder)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func tableRow(cells: [String], isHeader: Bool, gridBorder: Color) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { colIndex, cell in
                if colIndex > 0 {
                    Rectangle()
                        .fill(gridBorder)
                        .frame(width: 0.75)
                }
                Text(cell.isEmpty ? "—" : cell)
                    .font(.system(size: 10.5, weight: isHeader ? .semibold : .regular))
                    .foregroundStyle(
                        (isHeader ? ThemeColor.kText : ThemeColor.kTextSubtle).color(for: scheme)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 9)
                    .padding(.vertical, isHeader ? 6 : 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
