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
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = CGSize(width: min(visible.width, max(880, source.viewport.width + (showBeautify ? 366 : 40))),
                          height: min(visible.height - 40, max(620, source.viewport.height + 150)))
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                          width: size.width, height: size.height)
        super.init(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = L10n.text("编辑标注")
        contentMinSize = CGSize(width: 840, height: 360)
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
        contentView = NSHostingView(rootView: ScreenshotEditorContent(canvas: canvas, toolbar: toolbar, beauty: beauty))
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow, !self.canvas.isEditingText else { return event }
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

    func windowWillClose(_ notification: Notification) {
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
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                toolbar.nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                Spacer(minLength: 0)
                Button {
                    canvas.commitText()
                    beauty.expanded.toggle()
                    if beauty.expanded { beauty.settings.isEnabled = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(mingCute: "paintbrush", size: 16)
                        Text(L10n.text("美化")).font(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .foregroundStyle(ThemeColor.kText)
                    .background(Capsule().fill(ThemeColor.kInteractionHover).opacity(hovered ? 1 : beauty.expanded ? 0.65 : 0))
                    .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                    .contentShape(Capsule())
                }
                .buttonStyle(.pressless)
                .onHover { hovered = $0 }
                .screenshotTooltip(L10n.text("美化"))
            }
            HStack(spacing: 12) {
                BeautifyStage(canvas: canvas, beauty: beauty)
                if beauty.expanded {
                    ScreenshotBeautifyInspector(beauty: beauty, canvas: canvas)
                        .frame(width: 314)
                        .nativeGlassBackground(in: RoundedRectangle(cornerRadius: 16), followsLiquidGlassSetting: true)
                }
            }
            ScreenshotAnnotationInspector(session: canvas.session)
                .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                .opacity(canvas.session.showsInspector ? 1 : 0)
                // Keep the image stationary when selecting an annotation reveals its controls.
                .frame(height: 42)
        }
        .padding(12)
        .onChange(of: beauty.store.ids) { beauty.restoreMissingBackdrop() }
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
            let scale = min(proxy.size.width / layout.canvas.width, proxy.size.height / layout.canvas.height)
            ZStack(alignment: .topLeading) {
                if settings.isActive, let background {
                    Image(decorative: background, scale: 1)
                        .resizable()
                        .allowsHitTesting(false)
                }
                // Keep the live AppKit canvas at the content rect so edits use the original viewport.
                EditorCanvas(canvas: canvas)
                    .frame(width: layout.content.width * scale, height: layout.content.height * scale)
                    .frame(width: layout.frame.width * scale, height: layout.frame.height * scale)
                    .clipShape(RoundedRectangle(cornerRadius: layout.radius * scale, style: .circular))
                    .offset(x: layout.frame.minX * scale, y: (layout.canvas.height - layout.frame.maxY) * scale)
            }
            .frame(width: layout.canvas.width * scale, height: layout.canvas.height * scale, alignment: .topLeading)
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

private struct EditorCanvas: NSViewRepresentable {
    let canvas: ScreenshotAnnotationCanvasView
    func makeNSView(context: Context) -> ScreenshotAnnotationCanvasView { canvas }
    func updateNSView(_ nsView: ScreenshotAnnotationCanvasView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ScreenshotAnnotationCanvasView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: canvas.artwork.viewport.size)
    }
}
