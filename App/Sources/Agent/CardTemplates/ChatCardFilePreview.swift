import AppKit
import MarkdownUI
import SwiftUI
import Theme

struct ChatCardFilePreview: View {
    let preview: GeneratedFilePreviewContent?

    private var style: ChatCardBodyStyle {
        guard let preview else { return .mediaStage }
        switch preview {
        case .image, .video, .pdfPage, .none: return .mediaStage
        case .markdown, .htmlSnapshot, .richText, .code, .table: return .fadedInsetPreview
        }
    }

    var body: some View {
        ChatCardPreviewFrame(style: style) {
            if let content = preview, content.hasVisualStage {
                switch content {
                case .markdown(let excerpt, let directory):
                    GeneratedFileMarkdownPreview(excerpt: excerpt, directory: directory)
                case .htmlSnapshot(let image), .pdfPage(let image), .image(let image):
                    rasterPreview(image: image)
                case .richText(let text):
                    GeneratedFileProsePreview(text: text)
                case .code(let codePreview):
                    GeneratedFileCodePreview(preview: codePreview)
                case .table(let tablePreview):
                    GeneratedFileTablePreview(preview: tablePreview)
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
            result = Text("\(result)\(piece)")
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
