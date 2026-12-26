import AppKit
import Contracts
import MarkdownUI
import SwiftUI
import Theme
import ToolService

/// Native file card matching Figma `169:179` (360 × 254 pt):
/// - Single-row header with filename (14/400) + file size (14/400) and 1 pt bottom divider.
/// - 120 pt rounded-12 preview stage whose bottom melts seamlessly into the card surface.
/// - Equal-width action row with "访达中显示" and "打开" (14/500, 40 pt tall, radius 12).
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var exists = true
    @State private var preview: GeneratedFilePreviewContent?
    @State private var canCopy = false

    private var fileURL: URL { URL(filePath: card.path) }

    private func sizeLine(exists: Bool) -> String {
        guard exists else {
            return NSLocalizedString("文件已移除", comment: "")
        }
        return ByteCountFormatter.string(fromByteCount: Int64(card.byteSize), countStyle: .file)
    }

    var body: some View {
        let currentSizeLine = sizeLine(exists: exists)
        ChatCardShell(.file, grouping: grouping, identifier: "generated-file-card-" + card.id, menu: menu) {
            ChatCardHeader(title: card.fileName, isFileName: true, subdued: !exists,
                           trailing: .metadata(currentSizeLine))
        } content: {
            exists ? previewStage : nil
        } footer: {
            exists ? actionRow : nil
        }
        .clipShape(ChatCardTokens.bubbleShape(for: grouping))
        .pointingHandCursor(enabled: exists)
        .onTapGesture {
            if exists { onPreview() }
        }
        .onDrag {
            GeneratedFileService.dragItemProvider(for: fileURL, fileName: card.fileName)
        }
        .accessibilityLabel("\(card.fileName), \(currentSizeLine)")
        .task(id: card.path) {
            preview = nil
            canCopy = false
            let (present, copyable) = await Self.availability(of: fileURL)
            guard !Task.isCancelled else { return }
            exists = present
            canCopy = copyable
            guard present else { return }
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

    @concurrent private static func availability(of url: URL) async -> (Bool, Bool) {
        let exists = FileManager.default.fileExists(atPath: url.path)
        return (exists, exists && GeneratedFileService.canCopyTextContent(of: url))
    }

    private var menu: ChatCardMenu {
        ChatCardMenu(actions: exists ? [
            .init(title: NSLocalizedString("打开", comment: ""), perform: onOpenExternal),
            .init(title: NSLocalizedString("预览", comment: ""), perform: onPreview),
            .init(title: NSLocalizedString("另存为", comment: ""), perform: onSave),
            .init(title: NSLocalizedString("访达中显示", comment: ""), perform: onRevealInFinder)
        ] : [], copyTitle: NSLocalizedString("复制内容", comment: ""),
        separatesCopy: true, onCopy: exists && canCopy ? onCopy : nil, onReply: onReply, onShare: onShare)
    }

    private var previewStage: some View {
        ChatCardPreviewFrame {
            if let content = preview, content.hasVisualStage {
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
        }
    }

    private func rasterPreview(image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity, minHeight: ChatCardTokens.previewHeight, maxHeight: ChatCardTokens.previewHeight, alignment: .top)
            .clipped()
    }

    private var actionRow: some View {
        ChatCardActionBar(layout: .inlinePair) {
            ChatCardActionButton(title: NSLocalizedString("访达中显示", comment: ""),
                                 identifier: "generated-file-reveal-" + card.id, action: onRevealInFinder)
            ChatCardActionButton(title: NSLocalizedString("打开", comment: ""),
                                 identifier: "generated-file-open-" + card.id, action: onOpenExternal)
        }
    }
}

// MARK: - Adaptive Miniature Markdown Preview

private struct GeneratedFileMarkdownPreview: View {
    let excerpt: String
    let directory: URL
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let parsed = MarkdownContent(ChatMarkdownView.prepareMarkdown(excerpt))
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
