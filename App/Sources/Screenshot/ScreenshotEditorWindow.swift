import AppKit
import ScreenshotCore
import SwiftUI
import Theme

@MainActor
final class ScreenshotEditorWindow: NSWindow, NSWindowDelegate {
    enum Action { case copy, save, pin, ocr, askAI }

    let id = UUID()
    private let canvas: ScreenshotAnnotationCanvasView
    private let beauty: ScreenshotBeautifySession
    private var monitor: Any?
    private let onAction: (Action, CGImage, ScreenshotArtwork) -> Void
    private let onClose: (UUID) -> Void

    init(image: CGImage, artwork: ScreenshotArtwork?, showBeautify: Bool,
         onAction: @escaping (Action, CGImage, ScreenshotArtwork) -> Void,
         onClose: @escaping (UUID) -> Void) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let viewport = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let source = artwork ?? ScreenshotArtwork(image: image, viewport: viewport, document: .init())
        canvas = ScreenshotAnnotationCanvasView(artwork: source, inOverlay: false)
        beauty = ScreenshotBeautifySession(source: source, expanded: showBeautify)
        self.onAction = onAction
        self.onClose = onClose
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = L10n.text("编辑标注")
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        acceptsMouseMovedEvents = true
        delegate = self
        let toolbar = ScreenshotAnnotationToolbar(
            session: canvas.session, isEditor: true,
            onOCR: { [weak self] in self?.export(.ocr) },
            onPin: { [weak self] in self?.export(.pin) },
            onAskAI: { [weak self] in self?.export(.askAI) },
            onSave: { [weak self] in self?.export(.save) },
            onCancel: { [weak self] in self?.close() },
            onCopy: { [weak self] in self?.export(.copy) }
        )
        let host = NSHostingView(rootView: ScreenshotEditorContent(canvas: canvas, toolbar: toolbar, beauty: beauty))
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        fitScreen(screen)
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow, self.attachedSheet == nil, !self.canvas.isEditingText else { return event }
            if self.canvas.handleKey(event) { return nil }
            if event.keyCode == 53 { self.close(); return nil }
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": self.export(.copy); return nil
                case "s": self.export(.save); return nil
                default: break
                }
            }
            return event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // The scrim covers the whole screen. Only the controls avoid the menu bar and Dock.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    @objc private func screenParametersChanged(_ notification: Notification) {
        fitScreen(screen ?? NSScreen.main)
    }

    private func fitScreen(_ screen: NSScreen?) {
        guard let screen, let host = contentView as? NSHostingView<ScreenshotEditorContent> else { return }
        let frame = screen.frame
        let visible = screen.visibleFrame
        host.rootView.safeInsets = EdgeInsets(top: frame.maxY - visible.maxY, leading: visible.minX - frame.minX,
                                              bottom: visible.minY - frame.minY, trailing: frame.maxX - visible.maxX)
        if self.frame != frame { setFrame(frame, display: false) }
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ScreenshotTooltipPresenter.shared.hide()
        onClose(id)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        beauty.refreshDesktop()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        beauty.refreshDesktop()
    }

    private func export(_ action: Action) {
        canvas.commitText()
        var source = canvas.artwork
        source.beautify = beauty.settings
        Task { [source, onAction, screen] in
            let wallpaper = source.beautify.isActive
                ? await ScreenshotBackdropStore.shared.image(for: source.beautify.backdrop, screen: screen) : nil
            let output = await Task.detached(priority: .userInitiated) {
                ScreenshotBeautifyRenderer.render(baseImage: source.image, annotations: source.document,
                                                    settings: source.beautify, backdropImage: wallpaper,
                                                    viewport: source.viewport)
            }.value
            guard let output else {
                WindowRoomHUD.shared.show(L10n.text("截图合成失败"), kind: .error)
                return
            }
            onAction(action, output, source)
        }
    }
}

@MainActor @Observable
final class ScreenshotBeautifySession {
    var settings: ScreenshotBeautifySettings
    var expanded: Bool
    var desktopRevision = 0
    let image: CGImage
    let store = ScreenshotBackdropStore.shared

    init(source: ScreenshotArtwork, expanded: Bool) {
        image = source.image
        settings = source.beautify
        self.expanded = expanded
        if expanded { settings.isEnabled = true }
        restoreMissingBackdrop()
    }

    func restoreMissingBackdrop() {
        if case .customImage(let id) = settings.backdrop, !store.ids.contains(id) {
            settings.backdrop = .gradient(.aurora)
        }
    }

    func refreshDesktop() {
        if case .desktopWallpaper = settings.backdrop { desktopRevision += 1 }
    }
}

private struct ScreenshotEditorContent: View {
    let canvas: ScreenshotAnnotationCanvasView
    let toolbar: ScreenshotAnnotationToolbar
    let beauty: ScreenshotBeautifySession
    var safeInsets = EdgeInsets()
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                // Leave the controls reachable on narrow displays with the sidebar open.
                ViewThatFits(in: .horizontal) {
                    tools
                    AskyScrollView(.horizontal) { tools.fixedSize() }
                        .frame(height: 44)
                }
                BeautifyStage(canvas: canvas, beauty: beauty)
                // Reserve the inspector height even for tools with no options.
                ScreenshotAnnotationInspector(session: canvas.session)
                    .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                    .opacity(canvas.session.showsInspector ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if beauty.expanded {
                ScreenshotBeautifyInspector(beauty: beauty, canvas: canvas)
                    .frame(width: 312)
                    .frame(maxHeight: .infinity)
                    .nativeGlassBackground(in: RoundedRectangle(cornerRadius: 16), followsLiquidGlassSetting: true)
            }
        }
        .padding(16)
        .padding(safeInsets)
        .background(Color.black.opacity(0.48))
        .onChange(of: beauty.store.ids) { beauty.restoreMissingBackdrop() }
    }

    private var tools: some View {
        HStack(spacing: 8) {
            toolbar.nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
            Button {
                canvas.commitText()
                beauty.expanded.toggle()
                if beauty.expanded { beauty.settings.isEnabled = true }
            } label: {
                HStack(spacing: 6) {
                    Image(mingCute: "magic-3", size: 16)
                    Text(L10n.text("美化")).font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .foregroundStyle(ThemeColor.kText)
                .background(Capsule().fill(ThemeColor.kInteractionHover).opacity(hovered ? 1 : beauty.expanded ? 0.65 : 0))
                .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                .contentShape(Capsule())
            }
            .buttonStyle(.pressless)
            .onHover { hovered = $0 }
            .screenshotTooltip(L10n.text("美化"))
        }
    }
}

private actor DecorationRenderer {
    func render(_ image: CGImage, settings: ScreenshotBeautifySettings, wallpaper: CGImage?) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return ScreenshotBeautifyRenderer.previewBackground(baseImage: image, settings: settings, backdropImage: wallpaper)
    }
}

private struct BeautifyStage: View {
    let canvas: ScreenshotAnnotationCanvasView
    let beauty: ScreenshotBeautifySession
    @State private var renderer = DecorationRenderer()
    @State private var background: CGImage?
    @State private var loaded: (style: ScreenshotBackdropStyle, revision: Int, image: CGImage)?

    private struct Request: Equatable {
        var settings: ScreenshotBeautifySettings
        var revision: Int
    }

    var body: some View {
        let settings = beauty.settings
        let layout = ScreenshotBeautifyLayout(image: beauty.image, settings: settings)
        let request = Request(settings: settings, revision: beauty.desktopRevision)
        GeometryReader { proxy in
            let scale = max(0, min(proxy.size.width / layout.canvas.width, proxy.size.height / layout.canvas.height))
            BeautifyPreview(layout: layout, scale: scale, background: settings.isActive ? background : nil) {
                EditorCanvas(canvas: canvas)
            }
            .overlay {
                if !settings.isActive { Rectangle().strokeBorder(.white.opacity(0.3)) }
            }
            .shadow(color: .black.opacity(settings.isActive ? 0 : 0.28), radius: 12, y: 4)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .task(id: request) {
            guard settings.isActive else {
                background = nil
                loaded = nil
                return
            }
            // A slider drag should never keep decoding the same full-size desktop or custom image.
            let style = settings.backdrop
            if !style.usesImage {
                loaded = nil
            } else if loaded?.style != style || loaded?.revision != request.revision {
                let photo = await beauty.store.image(for: style, screen: canvas.window?.screen)
                guard !Task.isCancelled else { return }
                loaded = photo.map { (style, request.revision, $0) }
            }
            let output = await renderer.render(beauty.image, settings: settings, wallpaper: loaded?.image)
            if !Task.isCancelled { background = output }
        }
    }
}

/// Convert the renderer’s bottom-left pixel coordinates to top-leading SwiftUI points.
/// Keep the editable view at the content size so AppKit hit testing follows the image.
struct BeautifyPreview<Content: View>: View {
    let layout: ScreenshotBeautifyLayout
    let scale: CGFloat
    let background: CGImage?
    @ViewBuilder let content: () -> Content

    var body: some View {
        let radii = layout.cornerRadii
        let width = layout.canvas.width * scale
        let height = layout.canvas.height * scale
        ZStack(alignment: .topLeading) {
            if let background {
                Image(decorative: background, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
            }
            content()
                .frame(width: layout.content.width * scale, height: layout.content.height * scale)
                .offset(x: (layout.content.minX - layout.frame.minX) * scale,
                        y: (layout.frame.maxY - layout.content.maxY) * scale)
                .frame(width: layout.frame.width * scale, height: layout.frame.height * scale, alignment: .topLeading)
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: radii.topLeft * scale, bottomLeadingRadius: radii.bottomLeft * scale,
                    bottomTrailingRadius: radii.bottomRight * scale, topTrailingRadius: radii.topRight * scale,
                    style: .circular
                ))
                .offset(x: layout.frame.minX * scale, y: (layout.canvas.height - layout.frame.maxY) * scale)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: layout.outerRadius * scale, style: .circular))
    }
}

private struct EditorCanvas: NSViewRepresentable {
    let canvas: ScreenshotAnnotationCanvasView
    func makeNSView(context: Context) -> ScreenshotAnnotationCanvasView { canvas }
    func updateNSView(_ nsView: ScreenshotAnnotationCanvasView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ScreenshotAnnotationCanvasView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: canvas.artwork.viewport.size)
    }
}
