import AppKit
import ScreenshotCore
import SwiftUI
import Theme

@MainActor
final class ScreenshotEditorWindow: NSWindow, NSWindowDelegate {
    enum Action { case copy, save, pin, ocr, askAI }

    let id = UUID()
    private let canvas: ScreenshotAnnotationCanvasView
    private var monitor: Any?
    private let onAction: (Action, CGImage, ScreenshotArtwork) -> Void
    private let onClose: (UUID) -> Void

    init(image: CGImage, artwork: ScreenshotArtwork?,
         onAction: @escaping (Action, CGImage, ScreenshotArtwork) -> Void,
         onClose: @escaping (UUID) -> Void) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let viewport = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let source = artwork ?? ScreenshotArtwork(image: image, viewport: viewport, document: .init())
        canvas = ScreenshotAnnotationCanvasView(artwork: source, inOverlay: false)
        self.onAction = onAction
        self.onClose = onClose
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = CGSize(width: min(visible.width, max(800, source.viewport.width + 40)),
                          height: min(visible.height - 40, max(440, source.viewport.height + 150)))
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                          width: size.width, height: size.height)
        super.init(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = L10n.text("编辑标注")
        contentMinSize = CGSize(width: 800, height: 320)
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
        contentView = NSHostingView(rootView: ScreenshotEditorContent(canvas: canvas, toolbar: toolbar))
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

    private func export(_ action: Action) {
        guard let image = canvas.output() else {
            WindowRoomHUD.shared.show(L10n.text("截图合成失败"), kind: .error)
            return
        }
        onAction(action, image, canvas.artwork)
    }
}

private struct ScreenshotEditorContent: View {
    let canvas: ScreenshotAnnotationCanvasView
    let toolbar: ScreenshotAnnotationToolbar

    var body: some View {
        VStack(spacing: 8) {
            EditorCanvas(canvas: canvas)
                .aspectRatio(canvas.artwork.viewport.size, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            ScreenshotAnnotationInspector(session: canvas.session)
                .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                .opacity(canvas.session.showsInspector ? 1 : 0)
                // Keep the image stationary when selecting an annotation reveals its controls.
                .frame(height: 42)
            toolbar.nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
        }
        .padding(12)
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
