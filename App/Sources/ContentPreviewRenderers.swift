import AppKit
import AVKit
import PDFKit
import QuartzCore
import SwiftUI
import Theme
import ToolService
import WebKit


struct PreviewMarkdown: View {
    let text: String
    let directory: URL
    var fileURL: URL? = nil
    var label: String = ""

    var body: some View {
        // Same Markdown styling as AI chat replies; the directory scopes relative images.
        AskyScrollView {
            ChatMarkdownView(text: text, fileDirectory: directory)
                .environment(\.chatMarkdownSurface, .glass)
                .environment(\.chatIsInsidePreviewModal, true)
                .environment(\.chatQuoteAction, { selected in
                    let lineRange = AskyLineRangeCalculator.lineRange(ofExcerpt: selected, in: text)
                    let displayName = label.isEmpty ? (fileURL?.lastPathComponent ?? "Markdown") : label
                    let reference = AskyLineRangeCalculator.middleTruncatedReference(
                        filePath: fileURL?.path,
                        displayName: displayName,
                        lineRange: lineRange
                    )
                    AskyLineQuoteDispatcher.post(AskyLineQuoteRequest(
                        source: .markdownPreview,
                        filePath: fileURL?.path,
                        displayName: displayName,
                        displayReference: reference,
                        startLine: lineRange.lowerBound,
                        endLine: lineRange.upperBound,
                        selectedText: selected
                    ))
                })
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, GlassWindowLayout.contentInset)
                .padding(.vertical, 12)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
            return ToolService.openLauncherURL(url) ? .handled : .discarded
        })
    }
}

/// Block image inside a previewed Markdown file; reads stay inside the file's directory.
struct PreviewMarkdownBlockImage: View {
    let url: URL?
    let directory: URL
    @State private var image: CGImage?

    nonisolated init(url: URL?, directory: URL) {
        self.url = url
        self.directory = directory
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: CGFloat(image.width))
            }
        }
        .task(id: url) {
            guard let url else { return }
            image = await PreviewFile.loadMarkdownImage(at: url, in: directory, maxPixelSize: 1600)
        }
    }
}

struct PreviewWrappedText: NSViewRepresentable {
    @Environment(\.chatCopyFeedbackAction) private var copyFeedback
    let text: String
    var clipboardID: String?
    var fileURL: URL? = nil
    var label: String = ""
    var transientCopy = false

    private static let font = NSFont.systemFont(ofSize: 14, weight: .regular)
    private static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        return style
    }()

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = PreviewCursorGuardedTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.installAskyScrollIndicator(axes: .vertical)
        let view = scroll.documentView as! PreviewCursorGuardedTextView
        view.sourceFilePath = fileURL?.path
        view.sourceDisplayName = label
        if clipboardID != nil {
            view.layoutManager?.allowsNonContiguousLayout = true
            view.layoutManager?.backgroundLayoutEnabled = false
        }
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = Self.font
        view.textColor = .labelColor
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: GlassWindowLayout.contentInset, height: 14)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let guarded = scroll.documentView as? PreviewCursorGuardedTextView {
            guarded.copyFeedback = copyFeedback
            guarded.transientCopy = transientCopy
            guarded.sourceFilePath = fileURL?.path
            guarded.sourceDisplayName = label
        }
        guard let view = scroll.documentView as? NSTextView else { return }
        let id = clipboardID.map { NSUserInterfaceItemIdentifier($0) }
        guard view.identifier != id || view.string != text else { return }
        view.identifier = id
        var style = Self.paragraphStyle
        // A long unbroken token has no word boundaries. Let TextKit wrap it
        // directly at characters instead of scanning the paragraph for breaks.
        if clipboardID != nil, text.utf8.count > 4096,
           text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
            let wrapped = NSMutableParagraphStyle()
            wrapped.lineSpacing = style.lineSpacing
            wrapped.lineBreakMode = .byCharWrapping
            style = wrapped
        }
        let styled = NSAttributedString(string: text, attributes: [
            .font: Self.font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style
        ])
        if clipboardID != nil {
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.textContainer?.lineBreakMode = style.lineBreakMode
        }
        view.textStorage?.setAttributedString(styled)
        view.scrollToBeginningOfDocument(nil)
    }
}

/// AVKit leaves extra space below its movable floating controls by default.
/// Locate the native glass surface using public AppKit types, and align its
/// bottom gap with its horizontal gap without replacing the playback controls.
private final class AlignedPlayerView: AVPlayerView {
    private var controlsBottom: NSLayoutConstraint?
    nonisolated(unsafe) private var controlsLayoutObserver: CFRunLoopObserver?

    deinit {
        if let controlsLayoutObserver {
            CFRunLoopObserverInvalidate(controlsLayoutObserver)
        }
    }

    private func stopControlsObserver() {
        if let controlsLayoutObserver {
            CFRunLoopObserverInvalidate(controlsLayoutObserver)
            self.controlsLayoutObserver = nil
        }
    }

    private func armControlsObserverIfNeeded() {
        guard window != nil, controlsLayoutObserver == nil else { return }
        guard #available(macOS 26.0, *), SurfaceCompatibility.supportsLiquidGlass else { return }
        // AVKit creates its pane asynchronously. Resolve its position at the
        // end of the event cycle, then disarm the observer once aligned so idle
        // main-runloop turns never traverse the view tree.
        let observer = CFRunLoopObserverCreateWithHandler(nil,
            CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.alignFloatingControls() {
                        self.stopControlsObserver()
                    }
                }
            }
        controlsLayoutObserver = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopControlsObserver()
        guard window != nil else { return }
        if !alignFloatingControls() {
            armControlsObserverIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        // AVKit lays out the floating pane below this view in its hierarchy.
        // Resolve that layout before locating and positioning its glass surface.
        subviews.forEach { $0.layoutSubtreeIfNeeded() }
        if !alignFloatingControls() {
            armControlsObserverIfNeeded()
        }
    }

    @discardableResult
    private func alignFloatingControls() -> Bool {
        guard controlsStyle == .floating,
              let glass = glassSurface(in: self) else { return false }
        var controls: NSView = glass
        while let parent = controls.superview, parent !== self,
              abs(parent.bounds.height - controls.frame.height) < 0.5 {
            controls = parent
        }
        guard let container = controls.superview, container !== self,
              controls.bounds.height > 0, controls.bounds.height < container.bounds.height else { return false }
        let frame = convert(controls.bounds, from: controls)
        let inset = max(8, (bounds.width - frame.width) / 2)
        if controlsBottom?.firstItem as? NSView !== controls {
            controlsBottom?.isActive = false
            let constraint = controls.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -inset)
            // Override AVKit's low-priority movable position, preserving its
            // required minimum margins and compact-height fallback.
            constraint.priority = .defaultHigh
            constraint.isActive = true
            controlsBottom = constraint
        } else if abs((controlsBottom?.constant ?? 0) + inset) > 0.5 {
            controlsBottom?.constant = -inset
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            container.layoutSubtreeIfNeeded()
        }
        return true
    }

    private func glassSurface(in view: NSView) -> NSView? {
        if #available(macOS 26.0, *), view is NSGlassEffectView,
           view.bounds.width > 100, view.bounds.height >= 40 { return view }
        return view.subviews.lazy.compactMap { self.glassSurface(in: $0) }.first
    }
}

/// Keep playback local to the visible preview and release its asset when removed.
struct NativeVideoPreview: NSViewRepresentable {
    let url: URL
    var autoPlay = false

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AlignedPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.player = AVPlayer()
        return view
    }

    // The native player's intrinsic height changes when floating controls appear.
    // Always accept the preview's proposed size so controls cannot shrink the video.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVPlayerView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator {
        private(set) var loadedURL: URL?

        func load(_ url: URL, into player: AVPlayer, autoPlay: Bool) {
            guard loadedURL != url else { return }
            loadedURL = url
            player.pause()
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            if autoPlay { player.play() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard let player = view.player else { return }
        context.coordinator.load(url, into: player, autoPlay: autoPlay)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        view.player?.replaceCurrentItem(with: nil)
        view.player = nil
    }
}

/// Sandboxed local WebKit viewer for `.html` / `.htm` files.
struct NativeHTMLPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(true, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard context.coordinator.loadedURL != resolved else { return }
        let coordinator = context.coordinator
        coordinator.loadedURL = resolved
        view.stopLoading()
        Task { [weak view, weak coordinator] in
            guard let rules = await HTMLPreviewPolicy.rules.value, let view, let coordinator,
                  coordinator.loadedURL == resolved, resolved.isFileURL else { return }
            if !coordinator.installedRules {
                view.configuration.userContentController.add(rules)
                coordinator.installedRules = true
            }
            view.loadFileURL(resolved, allowingReadAccessTo: resolved)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
        coordinator.loadedURL = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedURL: URL?
        var installedRules = false

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetURL = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = targetURL.scheme?.lowercased() ?? ""
            if HTMLPreviewPolicy.allows(targetURL, file: loadedURL) {
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .linkActivated,
                      ["http", "https", "mailto"].contains(scheme) {
                _ = ToolService.openLauncherURL(targetURL)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}

/// Native PDFKit viewer for generated and attached PDF documents.
struct NativePDFPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .clear
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url {
            view.document = PDFDocument(url: url)
        }
    }
}

/// Read-only rich document preview for DOCX and RTF files, adapting text color to Light/Dark appearance.
struct PreviewRichDocument: NSViewRepresentable {
    @Environment(\.chatCopyFeedbackAction) private var copyFeedback
    let url: URL

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = PreviewCursorGuardedTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.installAskyScrollIndicator(axes: .vertical)
        let view = scroll.documentView as! NSTextView
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: GlassWindowLayout.contentInset, height: 14)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        load(url, into: view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? PreviewCursorGuardedTextView)?.copyFeedback = copyFeedback
        guard context.coordinator.loadedURL != url,
              let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.loadedURL = url
        load(url, into: view)
    }

    func makeCoordinator() -> Coordinator { Coordinator(loadedURL: url) }

    final class Coordinator {
        var loadedURL: URL
        init(loadedURL: URL) { self.loadedURL = loadedURL }
    }

    private func load(_ url: URL, into view: NSTextView) {
        guard let loaded = try? NSMutableAttributedString(url: url, options: [:], documentAttributes: nil) else {
            view.string = NSLocalizedString("无法预览此文件", comment: "")
            return
        }
        let fullRange = NSRange(location: 0, length: loaded.length)
        loaded.beginEditing()
        loaded.enumerateAttribute(.link, in: fullRange) { link, range, _ in
            if link == nil {
                loaded.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            }
        }
        loaded.removeAttribute(.backgroundColor, range: fullRange)
        loaded.endEditing()
        view.textStorage?.setAttributedString(loaded)
        view.scrollToBeginningOfDocument(nil)
    }
}

/// Sanitized single-file `.svg` visual preview (E28 compliant):
/// sanitizes XML via `SVGSanitizer` into a managed single `.svg` file, prefers native CoreSVG
/// rasterization into `PreviewImage` (with pinch/toolbar zoom), and falls back to the E28-locked
/// single-file `NativeHTMLPreview` (`allowsContentJavaScript = false`, `HTMLPreviewPolicy.rules`).
struct PreviewSVGView: View {
    let url: URL
    let label: String
    let zoomState: PreviewZoomState

    @State private var sanitizedURL: URL?
    @State private var vectorImage: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let vectorImage {
                PreviewImage(image: vectorImage, label: label, zoomState: zoomState)
            } else if let sanitizedURL {
                NativeHTMLPreview(url: sanitizedURL)
                    .id(sanitizedURL)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
                    .padding(.top, 4)
                    .padding(.bottom, GlassWindowLayout.contentInset)
            } else if failed {
                Text(NSLocalizedString("无法预览此文件", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            sanitizedURL = nil
            vectorImage = nil
            failed = false
            let prepared = await Task.detached(priority: .userInitiated) { () -> (URL?, NSImage?) in
                guard let cleanURL = SVGSanitizer.prepareSanitizedFile(from: url) else {
                    return (nil, nil)
                }
                let image = SVGSanitizer.rasterizeVectorImage(at: cleanURL, maxPixelSize: 2048)
                return (cleanURL, image)
            }.value
            guard !Task.isCancelled else { return }
            if let cleanURL = prepared.0 {
                sanitizedURL = cleanURL
                vectorImage = prepared.1
            } else {
                failed = true
            }
        }
    }
}

/// Sticky-header wide grid table viewer for `ContentPreviewWindow` (strict E24 `AskyScrollView` on both axes,
/// 100% reusing `SolidWindowPalette.generatedFileTableHeaderFill` & `generatedFileTableGridBorder` tokens).
struct PreviewExpandedTableView: View {
    let headers: [String]
    let alignments: [HorizontalAlignment]
    let rows: [[String]]

    @Environment(\.colorScheme) private var scheme
    @State private var stage = CGSize(width: 680, height: 440)
    @State private var headerHeight: CGFloat = 36
    @State private var bodyContentHeight: CGFloat?

    static func bodyHeight(content: CGFloat, header: CGFloat, stage: CGFloat) -> CGFloat {
        let limit = max(80, stage - 4 - GlassWindowLayout.contentInset)
        return min(content, max(0, limit - header - 1))
    }

    private var columnWidths: [CGFloat] {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        guard colCount > 0 else { return [] }
        let headerFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: 13, weight: .regular)

        var raw: [CGFloat] = (0..<colCount).map { col in
            var maxW: CGFloat = 88
            if col < headers.count {
                let w = ceil((String(headers[col].prefix(240)) as NSString).size(withAttributes: [.font: headerFont]).width) + 28
                maxW = max(maxW, w)
            }
            for row in rows.prefix(120) where col < row.count {
                let text = String(row[col].prefix(240))
                let w = ceil((text as NSString).size(withAttributes: [.font: bodyFont]).width) + 28
                maxW = max(maxW, w)
            }
            return min(360, maxW)
        }

        let available = max(1, stage.width - GlassWindowLayout.contentInset * 2)
        let total = raw.reduce(0, +)
        if total > 0 && total < available {
            let scale = available / total
            raw = raw.map { floor($0 * scale) }
            raw[colCount - 1] += available - raw.reduce(0, +)
        }
        return raw
    }

    var body: some View {
        let headerFill = SolidWindowPalette.generatedFileTableHeaderFill(scheme)
        let gridBorder = SolidWindowPalette.generatedFileTableGridBorder(scheme)
        let stripeFill = ThemeColor("backgroundHover").color(for: scheme)
        let widths = columnWidths
        let totalWidth = widths.reduce(0, +)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        let bodyHeight = Self.bodyHeight(content: bodyContentHeight ?? CGFloat(rows.count) * 33,
                                         header: headerHeight, stage: stage.height)
        let cardHeight = headerHeight + (rows.isEmpty ? 0 : 1 + bodyHeight)

        AskyScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                tableRow(cells: headers, widths: widths, isHeader: true, gridBorder: gridBorder)
                    .background(headerFill)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }

                if !rows.isEmpty {
                    Rectangle().fill(gridBorder).frame(width: totalWidth, height: 1)
                    AskyScrollView(.vertical) {
                        let content = ForEach(rows.indices, id: \.self) { index in
                            tableRow(cells: rows[index], widths: widths, isHeader: false, gridBorder: gridBorder)
                                .background(index.isMultiple(of: 2) ? Color.clear : stripeFill)
                                .overlay(alignment: .top) {
                                    if index > 0 { Rectangle().fill(gridBorder).frame(height: 0.75) }
                                }
                        }
                        Group {
                            // Wide tables can allocate thousands of selectable cells before first draw.
                            // Keep intrinsic sizing for short tables even when they have many columns.
                            if rows.count <= 120 && (rows.count <= 20 || rows.count * widths.count <= 480) {
                                VStack(spacing: 0) { content }
                            } else {
                                LazyVStack(spacing: 0) { content }
                            }
                        }
                        .frame(width: totalWidth, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyContentHeight = $0 }
                    }
                    .frame(height: bodyHeight)
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .frame(width: totalWidth, alignment: .leading)
        }
        .frame(height: cardHeight)
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(gridBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
        .padding(.top, 4)
        .padding(.bottom, GlassWindowLayout.contentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { stage = $0 }
    }

    private func tableRow(cells: [String], widths: [CGFloat], isHeader: Bool, gridBorder: Color) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(widths.enumerated()), id: \.offset) { colIndex, width in
                let text = colIndex < cells.count ? cells[colIndex] : ""
                let alignment: Alignment = {
                    guard colIndex < alignments.count else { return .leading }
                    switch alignments[colIndex] {
                    case .center: return .center
                    case .trailing: return .trailing
                    default: return .leading
                    }
                }()
                Text(text.isEmpty ? "—" : text)
                    .font(.system(size: 13, weight: isHeader ? .semibold : .regular))
                    .foregroundStyle(isHeader ? ThemeColor.kText : ThemeColor.kTextSubtle)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, isHeader ? 9 : 8)
                    .frame(width: width, alignment: alignment)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .overlay(alignment: .leading) {
                        if colIndex > 0 { Rectangle().fill(gridBorder).frame(width: 0.75) }
                    }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PreviewGalleryView: View {
    let galleryState: PreviewGalleryState
    let chromeState: PreviewChromeState
    let zoomState: PreviewZoomState
    let onSelect: (Int) -> Void

    var body: some View {
        ZStack {
            if let item = galleryState.currentItem {
                Group {
                    if let file = item.file, file.isAvailable {
                        PreviewFileView(file: file, label: item.label, zoomState: zoomState, chromeState: chromeState)
                    } else if let image = item.fallbackImage {
                        PreviewImage(image: image, label: item.label, zoomState: zoomState)
                    } else {
                        Text(NSLocalizedString("无法预览此图片", comment: ""))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
                .id(item.id)
            }

            if galleryState.items.count > 1 {
                HStack {
                    if galleryState.canGoPrevious {
                        Button {
                            onSelect(galleryState.currentIndex - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ThemeColor.kIcon)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressScale)
                        .help(NSLocalizedString("上一张图片", comment: ""))
                        .accessibilityLabel(NSLocalizedString("上一张图片", comment: ""))
                    }
                    Spacer(minLength: 0)
                    if galleryState.canGoNext {
                        Button {
                            onSelect(galleryState.currentIndex + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ThemeColor.kIcon)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(GlassCircleButtonStyle())
                        .help(NSLocalizedString("下一张图片", comment: ""))
                        .accessibilityLabel(NSLocalizedString("下一张图片", comment: ""))
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PreviewImage: View {
    let image: NSImage
    let label: String
    let zoomState: PreviewZoomState

    @State private var activeToken = UUID()
    @State private var pinchScale: CGFloat = 1.0
    @State private var dragTranslation: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var effectiveScale: CGFloat {
        min(PreviewZoomState.maxScale, max(PreviewZoomState.minScale, zoomState.scale * pinchScale))
    }

    private func clampedOffset(_ raw: CGSize, in viewport: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 1.001 else { return .zero }
        let maxX = max(0, (viewport.width * (scale - 1)) / 2)
        let maxY = max(0, (viewport.height * (scale - 1)) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, raw.width)),
            height: min(maxY, max(-maxY, raw.height))
        )
    }

    var body: some View {
        GeometryReader { viewport in
            let scale = effectiveScale
            let rawOffset = CGSize(
                width: zoomState.offset.width + dragTranslation.width,
                height: zoomState.offset.height + dragTranslation.height
            )
            let offset = clampedOffset(rawOffset, in: viewport.size, scale: scale)

            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .accessibilityLabel(label)
                .frame(width: max(1, viewport.size.width - 40), height: max(1, viewport.size.height - 24))
                .scaleEffect(scale)
                .offset(offset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .contentShape(.rect)
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            pinchScale = value.magnification
                        }
                        .onEnded { value in
                            let finalScale = min(PreviewZoomState.maxScale,
                                                 max(PreviewZoomState.minScale, zoomState.scale * value.magnification))
                            zoomState.scale = finalScale <= 1.02 ? PreviewZoomState.minScale : finalScale
                            zoomState.offset = clampedOffset(zoomState.offset, in: viewport.size, scale: zoomState.scale)
                            pinchScale = 1.0
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard zoomState.scale > 1.001 else { return }
                            dragTranslation = value.translation
                        }
                        .onEnded { value in
                            guard zoomState.scale > 1.001 else {
                                dragTranslation = .zero
                                return
                            }
                            let combined = CGSize(
                                width: zoomState.offset.width + value.translation.width,
                                height: zoomState.offset.height + value.translation.height
                            )
                            zoomState.offset = clampedOffset(combined, in: viewport.size, scale: zoomState.scale)
                            dragTranslation = .zero
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)) {
                        zoomState.toggleDoubleTapZoom()
                    }
                }
        }
        .onAppear { zoomState.activate(activeToken) }
        .onDisappear { zoomState.deactivate(activeToken) }
    }
}

struct PreviewColorCardView: View {
    let color: ScreenColor

    var body: some View {
        AskyScrollView {
            VStack(spacing: 8) {
                let swatch = RoundedRectangle(cornerRadius: 12, style: .continuous)
                swatch.fill(color.previewColor)
                    .frame(height: 150)
                    .overlay { swatch.strokeBorder(ThemeColor.kBorderIntense, lineWidth: 0.75) }
                ForEach(ScreenColorFormat.allCases, id: \.self) { format in
                    let suffix = format == .hex && color.alpha < 255 ? String(format: "%02X", color.alpha) : ""
                    let value = color.formatted(format) + suffix
                    HStack {
                        Text(format.rawValue).foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer()
                        Text(verbatim: value).monospacedDigit().textSelection(.enabled)
                        ChatRichBlockActionBar(onCopy: { MessageClipboard.copy(value) })
                    }
                    .font(.system(size: 13))
                }
            }
            .frame(maxWidth: 440)
            .padding(GlassWindowLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct PreviewCalculationCardView: View {
    let expression: String
    let answer: String

    var body: some View {
        AskyScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: expression).foregroundStyle(ThemeColor.kTextSubtle)
                Text(verbatim: answer).font(.system(size: 28, weight: .medium, design: .monospaced))
            }
            .textSelection(.enabled)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 12))
            .padding(GlassWindowLayout.contentInset)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
