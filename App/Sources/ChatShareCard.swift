import AppKit
import Contracts
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import MarkdownUI
import Observation
import QuartzCore
import SwiftUI
import Theme
import ToolService

enum ChatShareTurnText {
    /// Combines multiple assistant reply bubbles from the same response turn into one cohesive shareable text.
    /// Returns `nil` when the turn contains only a single assistant bubble.
    static func merged(from items: [ChatItem]) -> String? {
        let parts = items
            .filter { $0.kind == .assistant }
            .map { AgentReplyProtocol($0.text).storedText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        return parts.joined(separator: "\n\n")
    }
}

enum ShareCardAppearance: String, CaseIterable, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    init(colorScheme: ColorScheme) {
        self = colorScheme == .dark ? .dark : .light
    }

    var colorScheme: ColorScheme {
        self == .dark ? .dark : .light
    }

    var assetName: String {
        self == .dark ? "ShareCardBackdropDark" : "ShareCardBackdropLight"
    }

    var title: String {
        switch self {
        case .light: NSLocalizedString("浅色", comment: "")
        case .dark: NSLocalizedString("深色", comment: "")
        }
    }
}

@MainActor
final class ShareCardBackdropCache {
    static let shared = ShareCardBackdropCache()

    struct Pair {
        let sharp: NSImage
        let blurred: NSImage
    }

    private var cache: [ShareCardAppearance: Pair] = [:]
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func backdrop(for appearance: ShareCardAppearance) -> Pair {
        if let cached = cache[appearance] { return cached }
        let sharp = NSImage(named: appearance.assetName) ?? fallbackBackdrop(for: appearance)
        let blurred = blur(sharp, radius: 22, isDark: appearance == .dark) ?? sharp
        let pair = Pair(sharp: sharp, blurred: blurred)
        cache[appearance] = pair
        return pair
    }

    func purge() {
        guard !cache.isEmpty else { return }
        cache.removeAll()
        ciContext.clearCaches()
    }

    private func blur(_ image: NSImage, radius: Double, isDark: Bool) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cgImage)
        let extent = input.extent

        let blurFilter = CIFilter.gaussianBlur()
        blurFilter.inputImage = input.clampedToExtent()
        blurFilter.radius = Float(radius)
        guard let blurred = blurFilter.outputImage?.cropped(to: extent) else { return nil }

        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = blurred
        colorControls.saturation = 1.32
        colorControls.brightness = isDark ? 0.02 : 0.01
        colorControls.contrast = 1.04

        let finalImage = (colorControls.outputImage ?? blurred).cropped(to: extent)
        guard let outputCG = ciContext.createCGImage(finalImage, from: extent) else { return nil }
        return NSImage(cgImage: outputCG, size: image.size)
    }

    private func fallbackBackdrop(for appearance: ShareCardAppearance) -> NSImage {
        let size = NSSize(width: 1200, height: 1500)
        return NSImage(size: size, flipped: false) { rect in
            let colors: [NSColor] = appearance == .dark
                ? [
                    NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.22, alpha: 1),
                    NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.34, alpha: 1),
                    NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 1),
                ]
                : [
                    NSColor(calibratedRed: 0.56, green: 0.74, blue: 0.90, alpha: 1),
                    NSColor(calibratedRed: 0.85, green: 0.82, blue: 0.76, alpha: 1),
                    NSColor(calibratedRed: 0.48, green: 0.64, blue: 0.72, alpha: 1),
                ]
            if let gradient = NSGradient(colors: colors) {
                gradient.draw(in: rect, angle: -90)
            }
            return true
        }
    }
}

struct ChatShareCardContent: View {
    let text: String
    let appearance: ShareCardAppearance
    var images: [URL: CGImage] = [:]
    var isLoadingImages: Bool = false

    private var isDark: Bool { appearance == .dark }

    private var primaryTextColor: Color {
        isDark ? Color(white: 0.95) : Color(white: 0.11)
    }

    private var subtleTextColor: Color {
        isDark ? Color(white: 0.72) : Color(white: 0.38)
    }

    private var brandTextColor: Color {
        isDark ? Color(white: 0.96) : Color(white: 0.12)
    }

    private var codeBackgroundColor: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    private var borderColor: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
    }

    private var gallery: ChatGallerySnapshot {
        ChatGallerySnapshot(images: images, isLoading: isLoadingImages, borderColor: borderColor,
                            placeholderColor: codeBackgroundColor)
    }

    private var formattedMarkdown: String {
        Self.formattedMarkdown(from: text)
    }

    static func formattedMarkdown(from text: String) -> String {
        let parts = ChatFormParser.parse(text, streaming: false)
        return parts.map { part in
            switch part.content {
            case .markdown(let body):
                return ChatCitationStripper.stripCitations(from: ChatMarkdownView.prepareMath(body))
            case .form(let form):
                var lines: [String] = []
                if let title = form.title, !title.isEmpty { lines.append("**\(title)**") }
                for field in form.fields {
                    lines.append("- \(field.label)")
                }
                return lines.joined(separator: "\n")
            }
        }
        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .joined(separator: "\n\n")
    }

    /// Extracts all supported remote image URLs from share-card Markdown, ignoring fenced/inline code.
    static func imageURLs(in text: String) -> [URL] {
        imageURLs(inFormattedMarkdown: formattedMarkdown(from: text))
    }

    static func imageURLs(inFormattedMarkdown markdown: String) -> [URL] {
        let lines = markdown.components(separatedBy: "\n")
        var urls: [URL] = []
        var seen: Set<URL> = []
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        for line in lines where !fence.consumes(line) {
            guard line.contains("![") else { continue }
            let parsed = ChatInlineText.parsed(line)
            for run in parsed.runs {
                guard let url = run.imageURL,
                      ChatImageService.supports(url),
                      ChatMath.formula(url) == nil,
                      seen.insert(url).inserted else { continue }
                urls.append(url)
            }
        }
        return urls
    }

    private func visibleParts(from markdown: String) -> [ChatGalleryPart] {
        ChatImageGalleryContent.parts(markdown).compactMap { part in
            switch part {
            case .markdown(let body):
                return .markdown(body)
            case .images(let photos):
                if isLoadingImages {
                    return .images(photos)
                }
                let loaded = photos.filter { images[$0.url] != nil }
                return loaded.isEmpty ? nil : .images(loaded)
            }
        }
    }

    var body: some View {
        let parts = visibleParts(from: formattedMarkdown)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image("AskyLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                Text(verbatim: "Asky")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(brandTextColor)
                Spacer(minLength: 0)
            }

            ChatMarkdownView.blocks(parts, spacing: 12, snapshot: gallery, markdown: markdownBlock)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func markdownBlock(_ content: String) -> some View {
        Markdown(ChatMarkdownView.parsedMarkdown(content))
            .markdownTextStyle {
                FontSize(14)
                FontWeight(.regular)
                ForegroundColor(primaryTextColor)
            }
            .markdownTextStyle(\.strong) {
                FontWeight(.semibold)
            }
            .markdownTextStyle(\.code) {
                FontSize(12.5)
                FontFamilyVariant(.monospaced)
                BackgroundColor(codeBackgroundColor)
            }
            .markdownTextStyle(\.link) {
                ForegroundColor(primaryTextColor)
            }
            .markdownBlockStyle(\.heading1) { sectionHeading($0, size: 15.5) }
            .markdownBlockStyle(\.heading2) { sectionHeading($0, size: 14) }
            .markdownBlockStyle(\.heading3) { sectionHeading($0, size: 14) }
            .markdownBlockStyle(\.heading4) { sectionHeading($0, size: 14) }
            .markdownBlockStyle(\.heading5) { sectionHeading($0, size: 14) }
            .markdownBlockStyle(\.heading6) { sectionHeading($0, size: 14) }
            .markdownBlockStyle(\.paragraph) { configuration in
                let rendered = configuration.content.renderMarkdown()
                Group {
                    if rendered.contains("asky-math://"), !ChatInlineText.isImageOnly(rendered) {
                        ChatInlineText.Snapshot(
                            markdown: rendered,
                            fontSize: 14,
                            weight: .regular,
                            fallbackColor: primaryTextColor,
                            codeBackgroundColor: codeBackgroundColor,
                            images: images
                        )
                    } else {
                        configuration.label
                    }
                }
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .markdownMargin(top: 0, bottom: 10)
            }
            .markdownBlockStyle(\.listItem) { configuration in
                configuration.label
                    .markdownMargin(top: 6, bottom: 6)
            }
            .markdownBlockStyle(\.codeBlock) { configuration in
                configuration.label
                    .markdownTextStyle {
                        FontSize(12)
                        FontFamilyVariant(.monospaced)
                        ForegroundColor(primaryTextColor)
                    }
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .background(codeBackgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 0.5)
                    }
                    .markdownMargin(top: 4, bottom: 12)
            }
            .markdownBlockStyle(\.blockquote) { configuration in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(subtleTextColor.opacity(0.45))
                        .frame(width: 3)
                    configuration.label
                        .environment(\.chatSnapshotTextColor, subtleTextColor)
                        .markdownTextStyle {
                            ForegroundColor(subtleTextColor)
                        }
                }
                .fixedSize(horizontal: false, vertical: true)
                .markdownMargin(top: 2, bottom: 11)
            }
            .markdownBlockStyle(\.table) { configuration in
                configuration.label
                    .markdownTableBorderStyle(.init(.allBorders, color: borderColor, width: 0.5))
                    .markdownTableBackgroundStyle(.alternatingRows(
                        Color.clear,
                        isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.025),
                        header: codeBackgroundColor
                    ))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 0.5)
                    }
                    .markdownMargin(top: 4, bottom: 12)
            }
            .markdownBlockStyle(\.tableCell) { configuration in
                let rendered = configuration.content.renderMarkdown()
                Group {
                    if rendered.contains("asky-math://") {
                        ChatInlineText.Snapshot(
                            markdown: rendered,
                            fontSize: 12.5,
                            weight: configuration.row == 0 ? .semibold : .regular,
                            fallbackColor: primaryTextColor,
                            codeBackgroundColor: codeBackgroundColor,
                            images: images
                        )
                    } else {
                        configuration.label
                            .markdownTextStyle {
                                FontSize(12.5)
                            }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
            }
            .markdownBlockStyle(\.thematicBreak) {
                Rectangle()
                    .fill(borderColor)
                    .frame(height: 1)
                    .markdownMargin(top: 10, bottom: 10)
            }
            .markdownImageProvider(ChatImageProvider(snapshot: gallery, snapshotTextColor: primaryTextColor))
            .markdownInlineImageProvider(ChatInlineImageProvider(color: NSColor(primaryTextColor), preloaded: images))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionHeading(_ configuration: BlockConfiguration, size: CGFloat) -> some View {
        let rendered = configuration.content.renderMarkdown()
        return Group {
            if rendered.contains("asky-math://") {
                ChatInlineText.Snapshot(
                    markdown: ChatMarkdownView.stripHeadingPrefix(rendered),
                    fontSize: size,
                    weight: .semibold,
                    fallbackColor: primaryTextColor,
                    codeBackgroundColor: codeBackgroundColor,
                    images: images
                )
            } else {
                configuration.label
                    .markdownTextStyle {
                        FontSize(size)
                        FontWeight(.semibold)
                        ForegroundColor(primaryTextColor)
                    }
            }
        }
        .markdownMargin(top: 14, bottom: 6)
    }
}

private struct ShareCardFrostedGlassStyle {
    let isDark: Bool

    var tint: Color {
        isDark
            ? Color(red: 0.06, green: 0.08, blue: 0.13).opacity(0.26)
            : Color.white.opacity(0.28)
    }

    var sheen: LinearGradient {
        if isDark {
            LinearGradient(
                colors: [Color.white.opacity(0.08), Color.white.opacity(0.01)],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            LinearGradient(
                colors: [Color.white.opacity(0.16), Color.white.opacity(0.03)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    var border: LinearGradient {
        if isDark {
            LinearGradient(
                colors: [Color.white.opacity(0.22), Color.white.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            LinearGradient(
                colors: [Color.white.opacity(0.58), Color.white.opacity(0.26)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    var shadowColor: Color {
        isDark
            ? Color.black.opacity(0.24)
            : Color(red: 0.08, green: 0.14, blue: 0.24).opacity(0.08)
    }

    var shadowRadius: CGFloat {
        isDark ? 18 : 16
    }

    var shadowOffsetY: CGFloat {
        isDark ? 8 : 6
    }
}

private struct ShareCardCanvas<Content: View>: View {
    static var canvasWidth: CGFloat { 600 }
    static var contentWidth: CGFloat { canvasWidth - 2 * (outerHorizontalPadding + inset) }
    private static var outerHorizontalPadding: CGFloat { 36 }
    private static var inset: CGFloat { 28 }
    private static var outerVerticalPadding: CGFloat { 40 }
    private static var cardCornerRadius: CGFloat { ChatCardTokens.shareCanvasRadius }

    let appearance: ShareCardAppearance
    @ViewBuilder let content: () -> Content

    private var isDark: Bool { appearance == .dark }
    private var frostedStyle: ShareCardFrostedGlassStyle { ShareCardFrostedGlassStyle(isDark: isDark) }
    private var backdrop: ShareCardBackdropCache.Pair { ShareCardBackdropCache.shared.backdrop(for: appearance) }

    var body: some View {
        let outerH = Self.outerHorizontalPadding
        let outerV = Self.outerVerticalPadding
        let shape = RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)

        ZStack {
            GeometryReader { canvasProxy in
                Image(nsImage: backdrop.sharp)
                    .resizable()
                    .scaledToFill()
                    .frame(width: canvasProxy.size.width, height: canvasProxy.size.height)
                    .clipped()
            }

            content()
                .padding(.horizontal, Self.inset)
                .padding(.vertical, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    GeometryReader { cardProxy in
                        let canvasWidth = cardProxy.size.width + outerH * 2
                        let canvasHeight = cardProxy.size.height + outerV * 2
                        Image(nsImage: backdrop.blurred)
                            .resizable()
                            .scaledToFill()
                            .frame(width: canvasWidth, height: canvasHeight)
                            .clipped()
                            .offset(x: -outerH, y: -outerV)
                            .frame(width: cardProxy.size.width, height: cardProxy.size.height, alignment: .topLeading)
                    }
                    .overlay(frostedStyle.tint)
                    .overlay(frostedStyle.sheen)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(frostedStyle.border, lineWidth: 1)
                    }
                    .compositingGroup()
                    .shadow(
                        color: frostedStyle.shadowColor,
                        radius: frostedStyle.shadowRadius,
                        x: 0,
                        y: frostedStyle.shadowOffsetY
                    )
                }
                .padding(.horizontal, outerH)
                .padding(.vertical, outerV)
        }
        .frame(width: Self.canvasWidth)
        .fixedSize(horizontal: false, vertical: true)
        .clipped()
        .environment(\.colorScheme, appearance.colorScheme)
    }
}

@MainActor
enum ChatShareCardRenderer {
    nonisolated static func decodeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0 else {
            return nil
        }
        return image
    }

    static func loadImages(
        for text: String,
        existing: [URL: CGImage] = [:],
        timeout: Duration = .seconds(8),
        fetchData: @escaping @Sendable (URL) async throws -> Data = { try await ChatImageService.shared.imageData(from: $0) }
    ) async -> [URL: CGImage] {
        let urls = ChatShareCardContent.imageURLs(in: text)
        guard !urls.isEmpty else { return existing }
        let missing = urls.filter { existing[$0] == nil }
        guard !missing.isEmpty else { return existing }

        let fetched: [URL: CGImage] = await withTaskGroup(of: (URL?, CGImage?).self) { group in
            group.addTask {
                try? await Task.sleep(for: timeout)
                return (nil, nil)
            }
            for url in missing {
                group.addTask {
                    guard let data = try? await fetchData(url),
                          let image = decodeCGImage(from: data) else {
                        return (url, nil)
                    }
                    return (url, image)
                }
            }

            var loaded: [URL: CGImage] = [:]
            var completed = 0
            for await (url, image) in group {
                guard let url else {
                    group.cancelAll()
                    break
                }
                completed += 1
                if let image {
                    loaded[url] = image
                }
                if completed == missing.count {
                    group.cancelAll()
                    break
                }
            }
            return loaded
        }

        guard !fetched.isEmpty else { return existing }
        var merged = existing
        for (url, image) in fetched {
            merged[url] = image
        }
        return merged
    }

    static func renderPNG(
        text: String,
        appearance: ShareCardAppearance,
        images: [URL: CGImage] = [:],
        scale: CGFloat = 2.0
    ) -> Data? {
        renderCard(appearance: appearance, scale: scale) {
            ChatShareCardContent(text: text, appearance: appearance, images: images)
        }
    }

    static func renderPNG(usage: UsageSnapshot, appearance: ShareCardAppearance) -> Data? {
        renderCard(appearance: appearance, scale: 2) {
            UsageShareContent(snapshot: usage)
        }
    }

    private static func renderCard<Content: View>(
        appearance: ShareCardAppearance, scale: CGFloat, @ViewBuilder content: @escaping () -> Content
    ) -> Data? {
        let view = ShareCardCanvas(appearance: appearance, content: content)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(width: ShareCardCanvas<Content>.canvasWidth, height: nil)
        guard let cgImage = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    static func renderPNGLoadingImages(
        text: String,
        appearance: ShareCardAppearance,
        existingImages: [URL: CGImage] = [:],
        timeout: Duration = .seconds(8),
        scale: CGFloat = 2.0,
        fetchData: @escaping @Sendable (URL) async throws -> Data = { try await ChatImageService.shared.imageData(from: $0) }
    ) async -> Data? {
        let images = await loadImages(for: text, existing: existingImages, timeout: timeout, fetchData: fetchData)
        return renderPNG(text: text, appearance: appearance, images: images, scale: scale)
    }
}

@MainActor
final class ChatShareWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ChatShareWindowController()

    private static let cornerRadius = ChatCardTokens.outerCornerRadius
    private let presentation = WindowPresentation.shared
    private let outsideClickDismissal = OutsideClickDismissal()
    private let entranceAnimator = WindowEntranceAnimator()
    private var previewState: ChatSharePreviewState?
    private var isApplyingFrame = false
    private var autoDismissSuspensionCount = 0
    private var shareCoordinator: SystemShareCoordinator?

    struct ImageActions {
        var copy: @MainActor (Data) -> Bool = { ShareImageService.copyPNG($0) }
        var save: @MainActor (Data, NSWindow?) async throws -> URL? = {
            try await ShareImageService.savePNG($0, for: $1)
        }
    }

    private let imageActions: ImageActions

    init(imageActions: ImageActions = ImageActions()) {
        self.imageActions = imageActions
        super.init(window: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var isAutoDismissSuspended: Bool {
        autoDismissSuspensionCount > 0 || window?.attachedSheet != nil
            || AppDialogPresenter.shared.isPresenting(in: window)
    }

    func show(text: String, fullTurnText: String? = nil, colorScheme: ColorScheme, from sourceWindow: NSWindow? = nil) {
        let normalizedFullTurn: String? = fullTurnText.flatMap { candidate in
            let trimmedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSingle = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCandidate.isEmpty, trimmedCandidate != trimmedSingle else { return nil }
            return trimmedCandidate
        }

        let key = NSApp.keyWindow
        let source = sourceWindow ?? (key is AgentWindow || key is LauncherPanel ? key : nil)
        let visibleSource = source.flatMap { $0.isVisible && !$0.isMiniaturized && $0.screen != nil ? $0 : nil }
        present(subject: .reply(text, fullTurn: normalizedFullTurn), colorScheme: colorScheme, from: visibleSource)
    }

    func show(usage: UsageSnapshot, colorScheme: ColorScheme) {
        present(subject: .usage(usage), colorScheme: colorScheme, from: nil)
    }

    func present(subject: ShareSubject, colorScheme: ColorScheme, from source: NSWindow?) {
        let wasVisible = window?.isVisible == true
        let screen: NSScreen?
        let anchor: NSRect?
        let layout: ChatShareLayout
        switch subject {
        case .reply:
            screen = source?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            anchor = source?.frame
            layout = (source as? AgentWindow).map { .reply(maxHeight: $0.frame.height) } ?? .reply()
        case .usage:
            layout = .usage
            screen = (wasVisible ? window?.screen : NSApp.keyWindow?.screen) ?? NSScreen.main
            anchor = wasVisible ? window?.frame : nil
        }
        guard let visible = screen?.visibleFrame else { return }
        let level = source?.level ?? NSApp.keyWindow?.level ?? .normal
        shareCoordinator?.cancel()
        shareCoordinator = nil
        autoDismissSuspensionCount = 0
        entranceAnimator.stop()

        let appearance = ShareCardAppearance(colorScheme: colorScheme)
        let window = self.window ?? makeWindow(frame: layout.frame(visible: visible, centeredOn: anchor))
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let entrance = ChatSharePreviewState(
            isPresented: wasVisible || reduceMotion || NSApp.activationPolicy() == .prohibited,
            anchor: anchor ?? visible, layout: layout
        )
        previewState = nil
        window.title = subject.title
        let content = ChatSharePreviewSheet(
            subject: subject,
            imageActions: imageActions,
            initialAppearance: appearance,
            entrance: entrance,
            windowProvider: { [weak window] in window },
            onContentHeight: { [weak self, weak entrance] height in
                guard let entrance, height > 0, height != entrance.contentHeight else { return }
                entrance.contentHeight = height
                guard self?.previewState === entrance else { return }
                // Coalesce Markdown margin updates before resizing the window.
                DispatchQueue.main.async { [weak self, weak entrance] in
                    guard let self, let entrance, self.previewState === entrance,
                          entrance.contentHeight == height else { return }
                    self.fitPreview()
                }
            },
            suspendAutoDismiss: { [weak self] in
                self?.suspendAutoDismiss() ?? {}
            },
            presentSystemShare: { [weak self] url, anchor in
                self?.presentSystemShare(url: url, anchor: anchor)
            },
            close: { [weak self] in
                self?.dismiss()
            }
        )
        let host = NSHostingView(rootView: content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
            .ignoresSafeArea())
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
        window.contentView = WindowSurface.glassContentView(host, cornerRadius: Self.cornerRadius)
        if let surface = window.contentView {
            WindowSurface.updateCorners(of: surface, radius: Self.cornerRadius, circular: true)
            // Resolve Markdown block margins in the actual viewport before revealing the window.
            surface.layoutSubtreeIfNeeded()
        }
        let frame = layout.frame(contentHeight: entrance.contentHeight, visible: visible, centeredOn: entrance.anchor)
        window.setFrame(frame, display: false)
        previewState = entrance
        window.alphaValue = 1
        if wasVisible {
            presentation.show(window, level: level)
        } else {
            presentation.show(window, level: level) { [weak self] revealedWindow, targetAlpha in
                guard let self, self.previewState === entrance else { return }
                self.beginEntrance(window: revealedWindow, targetAlpha: targetAlpha, entrance: entrance)
            }
        }
        updateOutsideClickDismissal()
    }

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingFrame, let window else { return }
        previewState?.anchor = window.frame
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if window?.isVisible == true { fitPreview() }
    }

    private func fitPreview() {
        guard !isApplyingFrame, let window, let visible = window.screen?.visibleFrame, let previewState else { return }
        let frame = previewState.layout.frame(contentHeight: previewState.contentHeight,
                                               visible: visible, centeredOn: previewState.anchor)
        guard frame != window.frame else { return }
        isApplyingFrame = true
        defer { isApplyingFrame = false }
        window.setFrame(frame, display: window.isVisible)
    }

    private func beginEntrance(window: NSWindow, targetAlpha: CGFloat, entrance: ChatSharePreviewState) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        entranceAnimator.start(window: window, targetAlpha: targetAlpha, reduceMotion: reduceMotion)
        guard !reduceMotion else {
            entrance.isPresented = true
            return
        }
        DispatchQueue.main.async { [weak self, weak entrance] in
            guard let self, let entrance, self.previewState === entrance else { return }
            entrance.isPresented = true
        }
    }

    func dismiss() {
        entranceAnimator.stop()
        previewState = nil
        outsideClickDismissal.hide()
        shareCoordinator?.cancel()
        shareCoordinator = nil
        autoDismissSuspensionCount = 0
        ShareCardBackdropCache.shared.purge()
        guard let window else { return }
        let shouldClose = window.isVisible || window.contentView != nil
        window.orderOut(nil)
        window.alphaValue = 1
        if shouldClose {
            window.close()
        }
        window.contentView = nil
    }

    func suspendAutoDismiss() -> () -> Void {
        autoDismissSuspensionCount += 1
        updateOutsideClickDismissal()
        var active = true
        return { [weak self] in
            guard active else { return }
            active = false
            guard let self else { return }
            self.autoDismissSuspensionCount = max(0, self.autoDismissSuspensionCount - 1)
            self.updateOutsideClickDismissal()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window, window.isVisible, !isAutoDismissSuspended,
              !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
        dismiss()
    }

    func windowWillClose(_ notification: Notification) {
        entranceAnimator.stop()
        previewState = nil
        outsideClickDismissal.hide()
        shareCoordinator?.cancel()
        shareCoordinator = nil
        autoDismissSuspensionCount = 0
        ShareCardBackdropCache.shared.purge()
        window?.alphaValue = 1
        window?.contentView = nil
    }

    private func updateOutsideClickDismissal() {
        guard let window, window.isVisible, !isAutoDismissSuspended else {
            outsideClickDismissal.hide()
            return
        }
        outsideClickDismissal.show(contains: { [weak self] point in
            guard let self, let window = self.window else { return false }
            if self.isAutoDismissSuspended { return true }
            return window.isVisible && window.frame.contains(point)
        }, dismiss: { [weak self] in
            self?.dismiss()
        })
    }

    private func presentSystemShare(url: URL, anchor: NSView) {
        shareCoordinator?.cancel()
        let resume = suspendAutoDismiss()
        let created = SystemShareCoordinator(
            sourceWindow: window,
            onFinish: { [weak self] coordinator, cancelled in
                resume()
                guard let self else { return }
                if self.shareCoordinator === coordinator {
                    self.shareCoordinator = nil
                }
                if cancelled {
                    Task { @MainActor [weak self] in
                        guard let self, let window = self.window,
                              window.isVisible, !window.isKeyWindow, !self.isAutoDismissSuspended else { return }
                        self.dismiss()
                    }
                }
            }
        )
        shareCoordinator = created
        created.present(items: [url], relativeTo: anchor.bounds, of: anchor)
    }

    private func makeWindow(frame: NSRect) -> NSWindow {
        let window = ChatShareWindow(
            contentRect: frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.delegate = self
        window.animationBehavior = .none
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        self.window = window
        return window
    }
}

@MainActor
final class SystemShareCoordinator: NSObject, @MainActor NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    private weak var sourceWindow: NSWindow?
    private var onFinish: ((SystemShareCoordinator, _ cancelled: Bool) -> Void)?
    private var fallbackTask: Task<Void, Never>?
    private var isPresentingService = false

    private let recoveryDelay: Duration

    init(sourceWindow: NSWindow?, recoveryDelay: Duration = .seconds(120),
         onFinish: @escaping (SystemShareCoordinator, _ cancelled: Bool) -> Void) {
        self.sourceWindow = sourceWindow
        self.recoveryDelay = recoveryDelay
        self.onFinish = onFinish
    }

    func present(items: [Any], relativeTo rect: NSRect, of view: NSView) {
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        scheduleRecovery(after: recoveryDelay)
        picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    func cancel() {
        complete(cancelled: false)
    }

    private func complete(cancelled: Bool) {
        fallbackTask?.cancel()
        fallbackTask = nil
        isPresentingService = false
        let finish = onFinish
        onFinish = nil
        finish?(self, cancelled)
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                                          delegateFor sharingService: NSSharingService) -> (any NSSharingServiceDelegate)? {
        MainActor.assumeIsolated { self }
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                                          didChoose service: NSSharingService?) {
        let choseService = service != nil
        MainActor.assumeIsolated {
            guard choseService else {
                complete(cancelled: true)
                return
            }
            if !isPresentingService { scheduleRecovery(after: .milliseconds(800)) }
        }
    }

    func sharingService(_ sharingService: NSSharingService,
                        sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        sourceWindow
    }

    func sharingService(_ sharingService: NSSharingService, willShareItems items: [Any]) {
        isPresentingService = true
        // Some extensions close without reporting either completion or failure.
        scheduleRecovery(after: recoveryDelay)
    }

    private func scheduleRecovery(after delay: Duration) {
        guard onFinish != nil else { return }
        fallbackTask?.cancel()
        fallbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.complete(cancelled: false)
        }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        complete(cancelled: false)
    }

    func sharingService(_ sharingService: NSSharingService,
                        didFailToShareItems items: [Any],
                        error: any Error) {
        complete(cancelled: false)
    }
}

private final class ChatShareWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private struct ChatSharePreviewSheet: View {
    let subject: ShareSubject
    let imageActions: ChatShareWindowController.ImageActions
    let entrance: ChatSharePreviewState
    let windowProvider: () -> NSWindow?
    let onContentHeight: (CGFloat) -> Void
    let suspendAutoDismiss: () -> () -> Void
    let presentSystemShareAction: (URL, NSView) -> Void
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appearance: ShareCardAppearance
    @State private var scope: ShareCardScope
    @State private var copied = false
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var resumeErrorSuspension: (() -> Void)?
    @State private var shareAnchor = ShareAnchorBox()
    @State private var resolvedImages: [URL: CGImage] = [:]
    @State private var completedImageLoadTexts: Set<String> = []
    @State private var isLoadingImages = false
    @State private var isExporting = false
    @State private var exportTask: Task<Void, Never>?

    init(
        subject: ShareSubject,
        imageActions: ChatShareWindowController.ImageActions,
        initialAppearance: ShareCardAppearance,
        entrance: ChatSharePreviewState,
        windowProvider: @escaping () -> NSWindow?,
        onContentHeight: @escaping (CGFloat) -> Void,
        suspendAutoDismiss: @escaping () -> () -> Void,
        presentSystemShare: @escaping (URL, NSView) -> Void,
        close: @escaping () -> Void
    ) {
        self.subject = subject
        self.imageActions = imageActions
        self.entrance = entrance
        self.windowProvider = windowProvider
        self.onContentHeight = onContentHeight
        self.suspendAutoDismiss = suspendAutoDismiss
        self.presentSystemShareAction = presentSystemShare
        self.close = close
        _appearance = State(initialValue: initialAppearance)
        _scope = State(initialValue: subject.hasFullTurn ? .fullTurn : .singleBubble)
    }

    private var activeText: String {
        guard case let .reply(text, fullTurn) = subject else { return "" }
        return scope == .fullTurn ? (fullTurn ?? text) : text
    }

    private var isDark: Bool { appearance == .dark }
    private var frostedStyle: ShareCardFrostedGlassStyle { ShareCardFrostedGlassStyle(isDark: isDark) }
    private var revealed: Bool { entrance.isPresented || reduceMotion }
    private var backdrop: ShareCardBackdropCache.Pair { ShareCardBackdropCache.shared.backdrop(for: appearance) }

    @ViewBuilder private func previewContent(height: CGFloat) -> some View {
        switch subject {
        case .reply:
            AskyScrollView {
                ChatShareCardContent(text: activeText, appearance: appearance, images: resolvedImages,
                                     isLoadingImages: isLoadingImages)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
                    .padding(.horizontal, ChatShareLayout.horizontalPadding)
                    .padding(.vertical, ChatShareLayout.verticalPadding)
                    .frame(width: ChatShareLayout.cardWidth, alignment: .leading)
                    .allowsHitTesting(false)
            }
            .id(scope)
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: ChatShareLayout.cardWidth)
        case .usage(let snapshot):
            // Keep the entire usage grid visible even on a small display.
            let width = ShareCardCanvas<UsageShareContent>.contentWidth
            let available = max(1, height - 2 * ChatShareLayout.verticalPadding)
            let scale = min(1, available / max(1, entrance.contentHeight))
            UsageShareContent(snapshot: snapshot)
                .frame(width: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
                .scaleEffect(scale)
                .frame(width: width * scale, height: entrance.contentHeight * scale)
                .padding(.horizontal, ChatShareLayout.horizontalPadding)
                .padding(.vertical, ChatShareLayout.verticalPadding)
                .allowsHitTesting(false)
        }
    }

    private var chromeTextColor: Color {
        isDark ? Color.white.opacity(0.94) : Color(white: 0.12)
    }

    var body: some View {
        GeometryReader { canvas in
            preview(width: canvas.size.width, height: canvas.size.height)
        }
    }

    private func preview(width: CGFloat, height: CGFloat) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: ChatCardTokens.outerCornerRadius, style: .continuous)

        return ZStack {
            // Full-bleed scenic landscape as the modal's own backdrop.
            Image(nsImage: backdrop.sharp)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .scaleEffect(revealed ? 1.0 : 1.055)
                .clipped()
                .animation(reduceMotion ? nil : .easeOut(duration: 0.34), value: revealed)

            // Subtle top & bottom scrim so floating title and labels stay legible in both appearances.
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        (isDark ? Color.black : Color.white).opacity(isDark ? 0.30 : 0.22),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 80)
                Spacer(minLength: 0)
                LinearGradient(
                    colors: [
                        .clear,
                        (isDark ? Color.black : Color.white).opacity(isDark ? 0.38 : 0.32)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 124)
            }
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    HStack(spacing: 0) {
                        Text(subject.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(chromeTextColor)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(.rect)
                    .background(WindowDragArea())

                    if subject.hasFullTurn {
                        ShareScopeToggle(selection: $scope, isDark: isDark, reduceMotion: reduceMotion)
                    }

                    Button(action: close) {
                        Image(mingCute: "xmark", size: 12.5)
                            .foregroundStyle(chromeTextColor.opacity(0.92))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
                }
                .padding(.horizontal, GlassWindowLayout.contentInset)
                .padding(.top, GlassWindowLayout.contentInset)
                .padding(.bottom, 18)
                .frame(height: ChatShareLayout.headerHeight)
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 6)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: revealed)
                .zIndex(1)

                previewContent(height: height - ChatShareLayout.chromeHeight)
                    .clipShape(cardShape)
                    .background {
                        GeometryReader { cardProxy in
                            let origin = cardProxy.frame(in: .named("share-modal-canvas")).origin
                            Image(nsImage: backdrop.blurred)
                                .resizable()
                                .scaledToFill()
                                .frame(width: width, height: height)
                                .clipped()
                                .offset(x: -origin.x, y: -origin.y)
                                .frame(width: cardProxy.size.width, height: cardProxy.size.height, alignment: .topLeading)
                        }
                        .overlay(frostedStyle.tint)
                        .overlay(frostedStyle.sheen)
                        .clipShape(cardShape)
                        .overlay {
                            cardShape.strokeBorder(frostedStyle.border, lineWidth: 1)
                        }
                        .compositingGroup()
                        .shadow(
                            color: frostedStyle.shadowColor,
                            radius: frostedStyle.shadowRadius,
                            x: 0,
                            y: frostedStyle.shadowOffsetY
                        )
                    }
                    .scaleEffect(revealed ? 1 : 0.94, anchor: .center)
                    .offset(y: revealed ? 0 : 12)
                    .opacity(revealed ? 1 : 0)
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84).delay(0.02),
                        value: revealed
                    )

                HStack(spacing: 4) {
                    ShareCircleActionButton(
                        identifier: "share-copy",
                        title: copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制图片", comment: ""),
                        mingCute: copied ? "checkmark" : "doc.on.clipboard",
                        isDark: isDark,
                        action: copyImage
                    )
                    .shareActionEntrance(revealed: revealed, index: 0, reduceMotion: reduceMotion)

                    ShareCircleActionButton(
                        identifier: "share-save",
                        title: saved ? NSLocalizedString("已保存图片", comment: "") : NSLocalizedString("保存图片", comment: ""),
                        mingCute: saved ? "checkmark" : "arrow.down.to.line",
                        isDark: isDark,
                        action: saveImage
                    )
                    .shareActionEntrance(revealed: revealed, index: 1, reduceMotion: reduceMotion)

                    ShareCircleActionButton(
                        identifier: "share-system",
                        title: NSLocalizedString("系统分享", comment: ""),
                        assetImage: "ChatShare",
                        isDark: isDark,
                        action: presentSystemShare
                    )
                    .background(ShareAnchorReader(box: shareAnchor).allowsHitTesting(false))
                    .shareActionEntrance(revealed: revealed, index: 2, reduceMotion: reduceMotion)

                    ShareCircleActionButton(
                        identifier: "share-theme",
                        title: appearance.title,
                        assetImage: "ChatThemeToggle",
                        isDark: isDark,
                        action: {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                appearance = appearance == .dark ? .light : .dark
                            }
                        }
                    )
                    .shareActionEntrance(revealed: revealed, index: 3, reduceMotion: reduceMotion)
                }
                .padding(.top, 22)
                .padding(.bottom, GlassWindowLayout.contentInset)
                .frame(height: ChatShareLayout.footerHeight)
            }
        }
        .frame(width: width, height: height)
        .coordinateSpace(name: "share-modal-canvas")
        .overlay {
            if WindowSurface.usesNativeGlass {
                RoundedRectangle(cornerRadius: ChatCardTokens.outerCornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(isDark ? 0.16 : 0.45), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, appearance.colorScheme)
        .appDialog(
            NSLocalizedString("分享失败", comment: ""),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { presented in
                    if !presented {
                        errorMessage = nil
                        resumeErrorSuspension?()
                        resumeErrorSuspension = nil
                    }
                }
            ),
            details: [errorMessage ?? ""],
            buttons: [NSLocalizedString("好", comment: "")]
        )
        .onChange(of: activeText) { _, _ in
            exportTask?.cancel()
            exportTask = nil
            isExporting = false
        }
        .onDisappear {
            exportTask?.cancel()
            exportTask = nil
            isExporting = false
            resumeErrorSuspension?()
            resumeErrorSuspension = nil
        }
        .task(id: activeText) {
            guard case .reply = subject else { return }
            let targetText = activeText
            let urls = ChatShareCardContent.imageURLs(in: targetText)
            guard !urls.isEmpty else {
                isLoadingImages = false
                completedImageLoadTexts.insert(targetText)
                return
            }
            let missing = urls.filter { resolvedImages[$0] == nil }
            guard !missing.isEmpty else {
                isLoadingImages = false
                completedImageLoadTexts.insert(targetText)
                return
            }
            isLoadingImages = true
            let loaded = await ChatShareCardRenderer.loadImages(for: targetText, existing: resolvedImages)
            guard !Task.isCancelled else { return }
            resolvedImages = loaded
            completedImageLoadTexts.insert(targetText)
            isLoadingImages = false
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .milliseconds(1400))
            copied = false
        }
        .task(id: saved) {
            guard saved else { return }
            try? await Task.sleep(for: .milliseconds(1600))
            saved = false
        }
    }

    private func showError(_ message: String) {
        if resumeErrorSuspension == nil {
            resumeErrorSuspension = suspendAutoDismiss()
        }
        errorMessage = message
    }

    private func withRenderedPNG(_ perform: @escaping @MainActor (Data) -> Void) {
        guard !isExporting else { return }
        if case .usage(let snapshot) = subject {
            guard let png = ChatShareCardRenderer.renderPNG(usage: snapshot, appearance: appearance) else {
                showError(L10n.text("生成分享图片失败"))
                return
            }
            perform(png)
            return
        }
        let targetText = activeText
        let targetAppearance = appearance
        let urls = ChatShareCardContent.imageURLs(in: targetText)
        let needsImageLoad = !urls.isEmpty
            && !completedImageLoadTexts.contains(targetText)
            && urls.contains { resolvedImages[$0] == nil }

        if !needsImageLoad {
            guard let png = ChatShareCardRenderer.renderPNG(
                text: targetText,
                appearance: targetAppearance,
                images: resolvedImages
            ) else {
                showError(NSLocalizedString("生成分享图片失败", comment: ""))
                return
            }
            perform(png)
            return
        }

        isExporting = true
        exportTask?.cancel()
        exportTask = Task { @MainActor in
            defer {
                isExporting = false
                exportTask = nil
            }
            let loaded = await ChatShareCardRenderer.loadImages(for: targetText, existing: resolvedImages)
            guard !Task.isCancelled, activeText == targetText else { return }
            resolvedImages = loaded
            completedImageLoadTexts.insert(targetText)
            isLoadingImages = false
            guard let png = ChatShareCardRenderer.renderPNG(
                text: targetText,
                appearance: appearance,
                images: loaded
            ) else {
                showError(NSLocalizedString("生成分享图片失败", comment: ""))
                return
            }
            perform(png)
        }
    }

    private func presentSystemShare() {
        withRenderedPNG { png in
            guard let anchor = shareAnchor.view,
                  let url = try? ShareImageService.writeTemporarySharePNG(png) else {
                showError(NSLocalizedString("生成分享图片失败", comment: ""))
                return
            }
            presentSystemShareAction(url, anchor)
        }
    }

    private func copyImage() {
        withRenderedPNG { png in
            guard imageActions.copy(png) else {
                showError(NSLocalizedString("生成分享图片失败", comment: ""))
                return
            }
            copied = true
        }
    }

    private func saveImage() {
        withRenderedPNG { png in
            let resume = suspendAutoDismiss()
            Task {
                defer { resume() }
                do {
                    if try await imageActions.save(png, windowProvider()) != nil {
                        saved = true
                    }
                } catch {
                    showError(error.localizedDescription)
                }
            }
        }
    }
}

private extension View {
    func shareActionEntrance(revealed: Bool, index: Int, reduceMotion: Bool) -> some View {
        self
            .scaleEffect(revealed ? 1 : 0.88)
            .offset(y: revealed ? 0 : 10)
            .opacity(revealed ? 1 : 0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.80).delay(0.03 + Double(index) * 0.03),
                value: revealed
            )
    }
}

private struct ShareScopeToggle: View {
    @Binding var selection: ShareCardScope
    let isDark: Bool
    let reduceMotion: Bool

    @Namespace private var indicator

    private var indicatorFill: Color {
        if !SurfaceCompatibility.supportsLiquidGlass && !isDark {
            return Color.black.opacity(0.09)
        }
        return isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.68)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ShareCardScope.allCases) { option in
                ShareScopeOptionButton(
                    option: option,
                    isSelected: selection == option,
                    isDark: isDark,
                    reduceMotion: reduceMotion,
                    indicatorFill: indicatorFill,
                    indicator: indicator
                ) {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)) {
                        selection = option
                    }
                }
            }
        }
        .padding(3)
        .frame(height: 28)
        .nativeGlassBackground(in: Capsule())
    }
}

private struct ShareScopeOptionButton: View {
    let option: ShareCardScope
    let isSelected: Bool
    let isDark: Bool
    let reduceMotion: Bool
    let indicatorFill: Color
    let indicator: Namespace.ID
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(option.title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isSelected
                        ? (isDark ? Color.white.opacity(0.96) : Color(white: 0.10))
                        : (isDark ? Color.white.opacity(0.68) : Color(white: 0.24))
                )
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(indicatorFill)
                            .matchedGeometryEffect(id: "share-scope-indicator", in: indicator)
                    } else if hovered {
                        Capsule()
                            .fill(InteractionHighlight.hoverFill(for: scheme))
                    }
                }
                .contentShape(Capsule())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .accessibilityIdentifier("share-scope-\(option.rawValue)")
    }
}

private struct ShareCircleActionButton: View {
    static let slotWidth: CGFloat = 76

    let identifier: String
    let title: String
    var mingCute: String? = nil
    var assetImage: String? = nil
    let isDark: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Group {
                    if let mingCute {
                        Image(mingCute: mingCute, size: 19)
                    } else if let assetImage {
                        Image(assetImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 19, height: 19)
                    }
                }
                .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color(white: 0.12))
                .frame(width: 46, height: 46)
            }
            .buttonStyle(GlassCircleButtonStyle())
            .accessibilityIdentifier(identifier)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isDark ? Color.white.opacity(0.90) : Color(white: 0.14))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(width: Self.slotWidth)
    }
}

@MainActor
private final class ShareAnchorBox {
    weak var view: NSView?
}

private struct ShareAnchorReader: NSViewRepresentable {
    let box: ShareAnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        box.view = view
    }
}
