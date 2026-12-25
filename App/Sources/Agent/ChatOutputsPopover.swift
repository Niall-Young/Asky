import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Extracted files and web references from the currently loaded conversation items.
struct ChatOutputsSnapshot: Equatable {
    struct GeneratedOutput: Identifiable, Equatable {
        let id: String
        let card: GeneratedFileCard
        let messageID: String
        let cardID: String
    }

    struct ReferencedSource: Identifiable, Equatable {
        let id: String
        let url: URL
        let title: String
        let domain: String
        let messageID: String
    }

    let files: [GeneratedOutput]
    let sources: [ReferencedSource]

    var isEmpty: Bool { files.isEmpty && sources.isEmpty }
    var totalCount: Int { files.count + sources.count }

    private static let fencedCodeRegex = try! NSRegularExpression(pattern: #"(?s)(?:```|~~~).*?(?:```|~~~)"#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"`[^`\n]*`"#)
    private static let imageSyntaxRegex = try! NSRegularExpression(pattern: #"!\[[^\]]*\]\([^)]*\)"#)
    private static let linkSyntaxRegex = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(\s*<?([^()\s>]+)>?[^)]*\)"#)
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+"#)
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?]}»\"'")
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "svg", "ico", "avif", "tif", "tiff"
    ]

    @MainActor
    static func extract(from items: [ChatItem]) -> ChatOutputsSnapshot {
        var fileMap: [String: GeneratedOutput] = [:]
        var fileOrder: [String] = []
        var sourceMap: [String: ReferencedSource] = [:]
        var sourceOrder: [String] = []

        for item in items {
            for card in item.generatedFiles {
                let key = URL(filePath: card.path).standardizedFileURL.path
                let output = GeneratedOutput(
                    id: "\(item.id):\(card.id)",
                    card: card,
                    messageID: item.id,
                    cardID: "file:\(card.id)"
                )
                if fileMap[key] == nil {
                    fileOrder.append(key)
                }
                fileMap[key] = output
            }

            guard item.kind == .assistant || item.kind == .toolNarration else { continue }
            guard !item.text.isEmpty, item.text.range(of: "http", options: .caseInsensitive) != nil else { continue }
            for candidate in extractLinks(from: item.text) {
                let key = candidate.url.absoluteString
                guard sourceMap[key] == nil else { continue }
                let cachedTitle = ChatLinkService.shared.cachedPreview(for: candidate.url)?.title?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let domain = ChatSourceTextView.domain(candidate.url)
                let resolvedTitle: String
                if let cachedTitle, !cachedTitle.isEmpty {
                    resolvedTitle = cachedTitle
                } else if let label = candidate.label, !label.isEmpty, !ChatSourceTextView.isCitation(label) {
                    resolvedTitle = label
                } else {
                    resolvedTitle = domain
                }
                sourceOrder.append(key)
                sourceMap[key] = ReferencedSource(
                    id: key,
                    url: candidate.url,
                    title: resolvedTitle,
                    domain: domain,
                    messageID: item.id
                )
            }
        }

        let files = fileOrder.reversed().compactMap { fileMap[$0] }
        let sources = sourceOrder.compactMap { sourceMap[$0] }
        return ChatOutputsSnapshot(files: files, sources: sources)
    }

    private static func blanking(_ regex: NSRegularExpression, in text: String) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let replacement = String(repeating: " ", count: match.range.length)
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    private static func eligibleURL(_ raw: String) -> URL? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let scalar = cleaned.unicodeScalars.last, trailingPunctuation.contains(scalar) {
            cleaned.removeLast()
        }
        guard let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        if imageExtensions.contains(url.pathExtension.lowercased()) {
            return nil
        }
        return url
    }

    private static func extractLinks(from text: String) -> [(url: URL, label: String?)] {
        var working = blanking(fencedCodeRegex, in: text)
        working = blanking(inlineCodeRegex, in: working)
        working = blanking(imageSyntaxRegex, in: working)

        var found: [(location: Int, url: URL, label: String?)] = []
        let fullLength = (working as NSString).length
        for match in linkSyntaxRegex.matches(in: working, range: NSRange(location: 0, length: fullLength)) {
            guard let labelRange = Range(match.range(at: 1), in: working),
                  let destRange = Range(match.range(at: 2), in: working),
                  let url = eligibleURL(String(working[destRange])) else { continue }
            let label = String(working[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            found.append((match.range.location, url, label.isEmpty ? nil : label))
        }

        working = blanking(linkSyntaxRegex, in: working)
        for match in bareURLRegex.matches(in: working, range: NSRange(location: 0, length: (working as NSString).length)) {
            guard let range = Range(match.range, in: working),
                  let url = eligibleURL(String(working[range])) else { continue }
            found.append((match.range.location, url, nil))
        }

        return found
            .sorted { $0.location < $1.location }
            .map { ($0.url, $0.label) }
    }
}

/// Compact header trigger & glass popover for inspecting generated files and referenced web links
/// in the currently loaded conversation.
struct ChatOutputsOverlay: View {
    @Bindable var model: AgentModel
    @Binding var isPresented: Bool
    var onWillOpen: () -> Void = {}

    @State private var anchor = OutputsPopoverAnchor()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let popoverWidth: CGFloat = 312
    private static let maxScrollHeight: CGFloat = 320

    private var snapshot: ChatOutputsSnapshot {
        ChatOutputsSnapshot.extract(from: model.items)
    }

    private var popoverAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isPresented ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    var body: some View {
        let current = snapshot
        if !current.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                AgentHeaderOutputsTrigger(
                    count: current.totalCount,
                    isPresented: isPresented
                ) {
                    if isPresented {
                        setPresented(false)
                    } else {
                        onWillOpen()
                        setPresented(true)
                    }
                }

                if isPresented {
                    popoverCard(for: current)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .scale(scale: 0.92, anchor: .topLeading).combined(with: .opacity)
                        )
                }
            }
            .animation(popoverAnimation, value: isPresented)
            .background {
                ChatLocalEventMonitor(
                    enabled: isPresented,
                    surface: .popover,
                    contentView: { anchor.view },
                    dismiss: { setPresented(false) },
                    onKeyDown: { event in
                        guard isPresented else { return false }
                        if event.keyCode == 53 {
                            setPresented(false)
                            return true
                        }
                        return false
                    }
                )
                .allowsHitTesting(false)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                if let owner = anchor.view?.window, event.object as? NSWindow === owner {
                    setPresented(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let owner = anchor.view?.window, event.object as? NSWindow === owner {
                    setPresented(false)
                }
            }
            .onDisappear { isPresented = false }
        } else {
            EmptyView()
                .onAppear { if isPresented { isPresented = false } }
        }
    }

    private func setPresented(_ value: Bool) {
        guard isPresented != value else { return }
        withAnimation(reduceMotion ? nil : (value ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation)) {
            isPresented = value
        }
    }

    private func popoverCard(for current: ChatOutputsSnapshot) -> some View {
        let shape = RoundedRectangle(cornerRadius: AgentMenuLayout.cornerRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(NSLocalizedString("产出与来源", comment: ""))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ThemeColor.kText.color(for: scheme))
                Spacer(minLength: 4)
                Text("\(current.totalCount)")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
            }
            .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding + AgentMenuLayout.padding)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle()
                .fill(ThemeColor.kBorder.color(for: scheme))
                .frame(height: 1)
                .padding(.horizontal, 10)

            AskyScrollView(.vertical) {
                VStack(alignment: .leading, spacing: AgentMenuLayout.rowSpacing) {
                    if !current.files.isEmpty {
                        sectionLabel(NSLocalizedString("生成文件", comment: ""))
                        ForEach(current.files) { entry in
                            OutputPopoverRow(
                                icon: "text.document",
                                title: entry.card.fileName,
                                subtitle: ByteCountFormatter.string(
                                    fromByteCount: Int64(entry.card.byteSize),
                                    countStyle: .file
                                ),
                                primaryHelp: NSLocalizedString("打开文件预览", comment: ""),
                                onOpen: {
                                    setPresented(false)
                                    DispatchQueue.main.async {
                                        model.previewGeneratedFile(entry.card)
                                    }
                                },
                                onReveal: {
                                    setPresented(false)
                                    DispatchQueue.main.async {
                                        _ = model.revealReply(entry.messageID, cardID: entry.cardID)
                                    }
                                }
                            )
                        }
                    }

                    if !current.sources.isEmpty {
                        if !current.files.isEmpty {
                            Rectangle()
                                .fill(ThemeColor.kBorder.color(for: scheme))
                                .frame(height: 1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                        sectionLabel(NSLocalizedString("引用来源", comment: ""))
                        ForEach(current.sources) { source in
                            OutputPopoverRow(
                                icon: "globe",
                                title: source.title,
                                subtitle: source.domain,
                                primaryHelp: NSLocalizedString("打开链接", comment: ""),
                                onOpen: {
                                    setPresented(false)
                                    DispatchQueue.main.async {
                                        _ = ToolService.openLauncherURL(source.url)
                                    }
                                },
                                onReveal: {
                                    setPresented(false)
                                    DispatchQueue.main.async {
                                        _ = model.revealReply(source.messageID)
                                    }
                                }
                            )
                        }
                    }
                }
                .padding(AgentMenuLayout.padding)
            }
            .frame(maxHeight: Self.maxScrollHeight)
        }
        .frame(width: Self.popoverWidth, alignment: .leading)
        .nativeGlassBackground(in: shape, followsLiquidGlassSetting: true)
        .legacyFloatingShadow(radius: 18, y: 8)
        .background(OutputsPopoverReader(anchor: anchor).allowsHitTesting(false))
        .actionArrowCursor()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-outputs-popover")
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
            .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }
}

private struct OutputPopoverRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let primaryHelp: String
    let onOpen: () -> Void
    let onReveal: () -> Void

    @State private var rowHovered = false
    @State private var revealHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AgentMenuLayout.rowCornerRadius, style: .continuous)
        HStack(spacing: 6) {
            Button(action: onOpen) {
                HStack(spacing: AgentMenuLayout.iconSpacing) {
                    Image(mingCute: icon, size: AgentMenuLayout.iconSize)
                        .foregroundStyle(ThemeColor.kIconSubtle.color(for: scheme))
                        .frame(width: AgentMenuLayout.iconSlotWidth, height: AgentMenuLayout.iconSize)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(ThemeColor.kText.color(for: scheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(subtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .focusable(false)
            .help(primaryHelp)

            Button(action: onReveal) {
                Image(mingCute: "arrow.up.right", size: 13)
                    .foregroundStyle(
                        revealHovered
                            ? ThemeColor.kText.color(for: scheme)
                            : ThemeColor.kIconSubtle.color(for: scheme)
                    )
                    .frame(width: 24, height: 24)
                    .background(
                        revealHovered ? ThemeColor.kInteractionHover.color(for: scheme) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .focusable(false)
            .onHover { revealHovered = $0 }
            .help(NSLocalizedString("定位到原消息", comment: ""))
            .accessibilityLabel(NSLocalizedString("定位到原消息", comment: ""))
        }
        .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding)
        .padding(.vertical, 6)
        .background(
            rowHovered ? ThemeColor.kInteractionHover.color(for: scheme) : .clear,
            in: shape
        )
        .contentShape(shape)
        .onHover { rowHovered = $0 }
    }
}

@MainActor private final class OutputsPopoverAnchor {
    weak var view: NSView?
}

private struct OutputsPopoverReader: NSViewRepresentable {
    let anchor: OutputsPopoverAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}
