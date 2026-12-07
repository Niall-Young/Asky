import AppKit
import SwiftUI
import Contracts
import Theme
import ToolService

/// Compact interactive file card stack rendered below assistant replies when AI generates files.
struct ChatGeneratedFileCardStack: View {
    let files: [GeneratedFileCard]
    var grouping: ChatBubbleGrouping = .solo
    var onPreview: (GeneratedFileCard) -> Void
    var onSave: (GeneratedFileCard) -> Void
    var onCopy: (GeneratedFileCard) -> Void
    var onOpenExternal: (GeneratedFileCard) -> Void
    var onRevealInFinder: (GeneratedFileCard) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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

/// Standalone compact file card for an AI-generated file:
/// - Click opens `ContentPreviewWindow` (with Copy / Save As / Open External in header).
/// - Quick download button opens `NSSavePanel`.
/// - Draggable directly out to Desktop, Finder, Mail, or chat apps.
struct ChatGeneratedFileCard: View {
    let card: GeneratedFileCard
    var grouping: ChatBubbleGrouping = .solo
    var onPreview: () -> Void
    var onSave: () -> Void
    var onCopy: () -> Void
    var onOpenExternal: () -> Void
    var onRevealInFinder: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardHovered = false
    @State private var saveHovered = false

    private static let outerRadius: CGFloat = 16
    private static let linkedRadius: CGFloat = 6

    private var fileURL: URL { URL(filePath: card.path) }
    private var fileExists: Bool { FileManager.default.fileExists(atPath: card.path) }
    private var canCopyText: Bool { fileExists && GeneratedFileService.canCopyTextContent(of: fileURL) }

    private var iconSymbol: String {
        switch card.fileExtension {
        case "pdf", "docx", "doc", "rtf", "md", "markdown", "txt":
            return "text.document"
        case "png", "jpg", "jpeg", "webp", "gif", "heic", "svg":
            return "photo"
        case "mp4", "mov", "m4v":
            return "video"
        default:
            return "doc"
        }
    }

    private var metadataLine: String {
        guard fileExists else {
            return NSLocalizedString("文件已移除", comment: "")
        }
        var parts: [String] = []
        if let badge = card.formatBadge {
            parts.append(badge)
        }
        if let pages = card.pageCount, pages > 0 {
            parts.append(String(format: NSLocalizedString("%d 页", comment: ""), pages))
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(card.byteSize), countStyle: .file)
        parts.append(sizeText)
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            cornerRadii: grouping.cornerRadii(
                for: .leading,
                outerRadius: Self.outerRadius,
                linkedRadius: Self.linkedRadius
            ),
            style: .continuous
        )
        let cardFill = SolidWindowPalette.sentFileCardFill(scheme, hovered: cardHovered && fileExists)
        let tileFill = scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)

        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tileFill)
                Image(mingCute: iconSymbol, size: 20)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: scheme))
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(card.fileName)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(fileExists ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtle.color(for: scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(metadataLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                    .lineLimit(1)

                if fileExists, let summary = card.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if fileExists {
                Button(action: onSave) {
                    Image(mingCute: "arrow.down.to.line", size: 15)
                        .foregroundStyle((saveHovered ? ThemeColor.kIcon : ThemeColor.kIconSubtle).color(for: scheme))
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(saveHovered ? ThemeColor.kInteractionHover.color(for: scheme) : .clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.pressless)
                .onHover { saveHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: saveHovered)
                .help(NSLocalizedString("另存为", comment: ""))
                .accessibilityLabel(String(format: NSLocalizedString("另存为 %@", comment: ""), card.fileName))
                .accessibilityIdentifier("generated-file-save-" + card.id)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, fileExists ? 8 : 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 360, alignment: .leading)
        .background(shape.fill(cardFill))
        .overlay {
            shape.strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
        }
        .contentShape(shape)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: cardHovered)
        .onHover { cardHovered = $0 }
        .pointingHandCursor(enabled: fileExists)
        .onTapGesture {
            if fileExists { onPreview() }
        }
        .onDrag {
            GeneratedFileService.dragItemProvider(for: fileURL, fileName: card.fileName)
        }
        .contextMenu {
            if fileExists {
                Button(NSLocalizedString("预览", comment: ""), action: onPreview)
                Button(NSLocalizedString("另存为", comment: ""), action: onSave)
                Button(NSLocalizedString("用默认应用打开", comment: ""), action: onOpenExternal)
                Button(NSLocalizedString("在访达中显示", comment: ""), action: onRevealInFinder)
                if canCopyText {
                    Divider()
                    Button(NSLocalizedString("复制内容", comment: ""), action: onCopy)
                }
            }
        }
        .help(fileExists ? "\(card.fileName) (\(metadataLine))" : NSLocalizedString("文件已移除", comment: ""))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.fileName), \(metadataLine)")
        .accessibilityIdentifier("generated-file-card-" + card.id)
    }
}
