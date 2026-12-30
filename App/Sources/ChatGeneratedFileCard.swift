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
    var suppliedPreview: GeneratedFilePreviewContent? = nil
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
            ChatCardHeader(title: .fileName(card.fileName), subdued: !exists,
                           trailing: .metadata(currentSizeLine))
        } content: {
            exists ? ChatCardFilePreview(preview: preview) : nil
        } footer: {
            exists ? actionRow : .none
        }
        .clipShape(ChatCardTokens.bubbleShape(for: grouping))
        .pointingHandCursor(enabled: exists)
        .onTapGesture {
            if exists { onPreview() }
        }
        .onDrag {
            guard suppliedPreview == nil else { return NSItemProvider() }
            return GeneratedFileService.dragItemProvider(for: fileURL, fileName: card.fileName)
        }
        .accessibilityLabel("\(card.fileName), \(currentSizeLine)")
        .task(id: card.path) {
            if let suppliedPreview {
                preview = suppliedPreview
                return
            }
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

    private var actionRow: ChatCardFooter {
        .passive(.inlinePair(
            .init(title: NSLocalizedString("访达中显示", comment: ""),
                  identifier: "generated-file-reveal-" + card.id, action: onRevealInFinder),
            .init(title: NSLocalizedString("打开", comment: ""),
                  identifier: "generated-file-open-" + card.id, action: onOpenExternal)
        ))
    }
}
