import AppKit
import AVKit
import PDFKit
import QuartzCore
import SwiftUI
import Theme
import ToolService
import WebKit

/// An item in a multi-image gallery presented by `ContentPreviewWindow`.
struct PreviewGalleryItem: Identifiable {
    let id: String
    let label: String
    let file: PreviewFile?
    let fallbackImage: NSImage?

    init(id: String, label: String, file: PreviewFile? = nil, fallbackImage: NSImage? = nil) {
        self.id = id
        self.label = label
        self.file = file
        self.fallbackImage = fallbackImage
    }
}

/// The chat and keyboard previews share the same glass and content views.
@MainActor
final class ContentPreviewWindow: NSWindowController, NSWindowDelegate {
    static let shared = ContentPreviewWindow()
    static let quick = ContentPreviewWindow()

    static let cornerRadius: CGFloat = LauncherLayout.shellCornerRadius

    /// Corner radius of a standard system window, so a zoomed preview reads exactly like a
    /// window zoomed by double-clicking its title bar. Measured 16 pt for a plain titled
    /// window on macOS 26/27 and 10 pt before; a global override wins when the user set one.
    static var zoomedCornerRadius: CGFloat {
        if let override = UserDefaults.standard.object(forKey: "NSConvolutionOverride1") as? NSNumber,
           override.doubleValue > 0 {
            return CGFloat(override.doubleValue)
        }
        if #available(macOS 26, *) { return 16 }
        return 10
    }

    private let presentation = WindowPresentation()
    private let chromeState = PreviewChromeState()
    private let zoomState = PreviewZoomState()
    private let galleryState = PreviewGalleryState()
    private var restoredFrame: NSRect?
    private weak var originPanel: NSPanel?
    private var onBlur: (() -> Void)?
    private weak var shortcutWindow: NSPanel?
    private var shouldRouteShortcut: ((NSEvent) -> Bool)?
    private var shortcutCapture: PreviewShortcutCapture?

    private var activeCornerRadius: CGFloat {
        chromeState.isExpanded ? Self.zoomedCornerRadius : Self.cornerRadius
    }

    private func applyCorners(on window: NSWindow) {
        guard let surface = window.contentView else { return }
        WindowSurface.updateCorners(of: surface, radius: activeCornerRadius, circular: true)
    }

    private init() { super.init(window: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var isVisible: Bool { isWindowLoaded && window?.isVisible == true }
    var isExpanded: Bool { chromeState.isExpanded }

    func show(image: NSImage, label: String) {
        let level = NSApp.keyWindow?.level ?? .normal
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            chromeState.isExpanded = false
            restoredFrame = nil
        }
        galleryState.clear()
        let title = label.isEmpty ? NSLocalizedString("图片预览", comment: "") : label
        chromeState.title = title
        chromeState.counter = nil
        chromeState.fileURL = nil
        chromeState.canCopy = false
        chromeState.copiedFeedback = false
        chromeState.supportsHTMLRender = false
        chromeState.showingHTMLSource = false
        window.title = title
        zoomState.reset()
        install(PreviewImage(image: image, label: label, zoomState: zoomState), title: title, in: window)
        presentation.show(window, level: level)
    }

    func show(gallery items: [PreviewGalleryItem], initialIndex: Int) {
        guard !items.isEmpty else { return }
        let clampedIndex = min(max(0, initialIndex), items.count - 1)
        let level = NSApp.keyWindow?.level ?? .normal
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            chromeState.isExpanded = false
            restoredFrame = nil
        }
        galleryState.configure(items: items, index: clampedIndex)
        syncGalleryChrome(in: window)
        zoomState.reset()
        install(
            PreviewGalleryView(
                galleryState: galleryState,
                zoomState: zoomState,
                onSelect: { [weak self] index in self?.selectGalleryIndex(index) }
            ),
            title: chromeState.title,
            in: window
        )
        presentation.show(window, level: level)
    }

    func show(file: PreviewFile, label: String) {
        let level = NSApp.keyWindow?.level ?? .normal
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            chromeState.isExpanded = false
            restoredFrame = nil
        }
        galleryState.clear()
        let title = label.isEmpty ? (file.url?.lastPathComponent ?? NSLocalizedString("预览", comment: "")) : label
        chromeState.title = title
        chromeState.counter = nil
        chromeState.fileURL = file.url
        chromeState.canCopy = file.url.map(GeneratedFileService.canCopyTextContent(of:)) ?? false
        chromeState.copiedFeedback = false
        chromeState.supportsHTMLRender = Self.isHTMLFile(file.url)
        chromeState.showingHTMLSource = false
        window.title = title
        zoomState.reset()
        install(PreviewFileView(file: file, label: title, zoomState: zoomState, chromeState: chromeState), title: title, in: window)
        presentation.show(window, level: level)
    }

    func show(file: PreviewFile, label: String, from owner: NSPanel, shortcut: LauncherActionShortcut,
              onBlur: @escaping () -> Void) {
        if let previous = originPanel { dismiss(from: previous) }
        let panel = (window as? PreviewPanel) ?? makePanel()
        originPanel = owner
        self.onBlur = onBlur
        chromeState.isExpanded = false
        galleryState.clear()
        chromeState.title = label
        chromeState.counter = nil
        chromeState.fileURL = file.url
        chromeState.canCopy = file.url.map(GeneratedFileService.canCopyTextContent(of:)) ?? false
        chromeState.copiedFeedback = false
        chromeState.supportsHTMLRender = Self.isHTMLFile(file.url)
        chromeState.showingHTMLSource = false
        restoredFrame = nil
        zoomState.reset()
        panel.shortcut = shortcut
        panel.title = label
        panel.level = owner.level
        if let screen = owner.screen {
            let area = screen.visibleFrame.insetBy(dx: 16, dy: 16)
            var frame = panel.frame
            frame.size.width = min(frame.width, area.width)
            frame.size.height = min(frame.height, area.height)
            frame.origin = NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2)
            panel.setFrame(frame.integral, display: false)
        }
        install(PreviewFileView(file: file, label: label, zoomState: zoomState, chromeState: chromeState), title: label, in: panel)
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func selectGalleryIndex(_ index: Int) {
        guard galleryState.items.indices.contains(index), index != galleryState.currentIndex else { return }
        galleryState.currentIndex = index
        zoomState.reset()
        if let window {
            syncGalleryChrome(in: window)
        }
    }

    private func syncGalleryChrome(in window: NSWindow) {
        guard let item = galleryState.currentItem else { return }
        let title = item.label.isEmpty ? NSLocalizedString("图片预览", comment: "") : item.label
        chromeState.title = title
        chromeState.counter = galleryState.items.count > 1
            ? "\(galleryState.currentIndex + 1) / \(galleryState.items.count)"
            : nil
        chromeState.fileURL = item.file?.url
        chromeState.canCopy = false
        chromeState.copiedFeedback = false
        chromeState.supportsHTMLRender = false
        chromeState.showingHTMLSource = false
        window.title = title
    }

    private static let expandAnimationDuration: TimeInterval = 0.18

    func toggleExpand() {
        guard let window else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target: NSRect
        if chromeState.isExpanded {
            target = restoredFrame ?? Self.centeredDefaultFrame(on: window.screen ?? NSScreen.main)
            restoredFrame = nil
            chromeState.isExpanded = false
        } else {
            restoredFrame = window.frame
            target = Self.expandedFrame(for: window)
            chromeState.isExpanded = true
        }
        applyCorners(on: window)
        setWindowFrame(target.integral, on: window, animate: animate)
    }

    private func setWindowFrame(_ target: NSRect, on window: NSWindow, animate: Bool) {
        guard animate else {
            window.setFrame(target, display: true, animate: false)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.expandAnimationDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0)
            window.animator().setFrame(target, display: true)
        }
    }

    func isShowing(from owner: NSPanel) -> Bool { originPanel === owner }

    func contains(_ point: NSPoint, from owner: NSPanel) -> Bool {
        isShowing(from: owner) && window?.isVisible == true && window?.frame.contains(point) == true
    }

    func captureShortcut(in panel: NSPanel, when shouldRoute: @escaping (NSEvent) -> Bool) {
        shortcutWindow = panel
        shouldRouteShortcut = shouldRoute
        if shortcutCapture == nil {
            shortcutCapture = PreviewShortcutCapture { [weak self] event in
                guard let self, let panel = self.shortcutWindow, panel.isVisible, panel.isKeyWindow,
                      self.shouldRouteShortcut?(event) == true else { return false }
                // Decode files and change key windows after the event tap returns.
                Task { @MainActor [weak panel] in
                    guard let panel, panel.isKeyWindow else { return }
                    panel.sendEvent(event)
                }
                return true
            }
        }
        shortcutCapture?.setEnabled(true)
    }

    func releaseShortcut(in panel: NSPanel) {
        guard shortcutWindow === panel else { return }
        shortcutCapture?.invalidate()
        shortcutCapture = nil
        shortcutWindow = nil
        shouldRouteShortcut = nil
    }

    func dismiss(from owner: NSPanel) {
        guard isShowing(from: owner) else { return }
        clearOwner()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let panel = window as? PreviewPanel { releaseShortcut(in: panel) }
        let previousOwner = originPanel
        clearOwner()
        if chromeState.isExpanded, let window {
            let target = restoredFrame ?? Self.centeredDefaultFrame(on: window.screen ?? NSScreen.main)
            window.setFrame(target.integral, display: false)
        }
        chromeState.isExpanded = false
        chromeState.counter = nil
        chromeState.fileURL = nil
        chromeState.canCopy = false
        chromeState.copiedFeedback = false
        chromeState.supportsHTMLRender = false
        chromeState.showingHTMLSource = false
        galleryState.clear()
        restoredFrame = nil
        zoomState.reset()
        zoomState.isActive = false
        window?.contentView = nil
        if let previousOwner {
            // Restore the existing field editor after AppKit has finished closing the preview.
            Task { @MainActor [weak previousOwner] in
                guard let previousOwner, previousOwner.isVisible, self.originPanel == nil else { return }
                previousOwner.makeKey()
            }
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard chromeState.isExpanded, let window else { return }
        let target = Self.expandedFrame(for: window)
        if abs(window.frame.width - target.width) > 4 || abs(window.frame.height - target.height) > 4 {
            chromeState.isExpanded = false
            restoredFrame = nil
            applyCorners(on: window)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let panel = window as? PreviewPanel, originPanel != nil else { return }
        captureShortcut(in: panel) { [weak panel] event in panel?.shortcut.matches(event) == true }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let panel = window as? PreviewPanel { releaseShortcut(in: panel) }
        guard let owner = originPanel else { return }
        Task { @MainActor [weak self, weak owner] in
            guard let self, let owner, self.isShowing(from: owner), self.window?.isKeyWindow == false else { return }
            let onBlur = self.onBlur
            self.dismiss(from: owner)
            if !owner.isKeyWindow { onBlur?() }
        }
    }

    private func clearOwner() {
        if let window { originPanel?.removeChildWindow(window) }
        originPanel = nil
        onBlur = nil
    }

    private static func isHTMLFile(_ url: URL?) -> Bool {
        guard let ext = url?.pathExtension.lowercased() else { return false }
        return ext == "html" || ext == "htm"
    }

    private static let frame = NSRect(x: 0, y: 0, width: 680, height: 560)
    private static let style: NSWindow.StyleMask = [.borderless, .resizable, .fullSizeContentView]

    /// AppKit's own zoom fills the screen's visible frame exactly, with no inset and the
    /// same window corners it draws unzoomed; a borderless window gets no `performZoom`,
    /// so the zoomed preview reproduces both.
    private static func expandedFrame(for window: NSWindow) -> NSRect {
        (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    private static func centeredDefaultFrame(on screen: NSScreen?) -> NSRect {
        guard let area = screen?.visibleFrame else { return frame }
        let size = NSSize(width: min(frame.width, area.width - 32), height: min(frame.height, area.height - 32))
        return NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func makeWindow() -> NSWindow {
        let window = PreviewWindow(contentRect: Self.frame, styleMask: Self.style.union(.miniaturizable),
                                   backing: .buffered, defer: false)
        window.onKeyShortcut = { [weak self] event in self?.handlePreviewShortcut(event) ?? false }
        configure(window)
        return window
    }

    private func makePanel() -> PreviewPanel {
        let panel = PreviewPanel(contentRect: Self.frame, styleMask: Self.style.union(.nonactivatingPanel),
                                 backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.onKeyShortcut = { [weak self] event in self?.handlePreviewShortcut(event) ?? false }
        configure(panel)
        return panel
    }

    private func handlePreviewShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [.command, .control], chars == "f" {
            toggleExpand()
            return true
        }
        if flags.isEmpty, galleryState.items.count > 1 {
            if event.keyCode == 123 { // Left Arrow
                if galleryState.canGoPrevious { selectGalleryIndex(galleryState.currentIndex - 1) }
                return true
            }
            if event.keyCode == 124 { // Right Arrow
                if galleryState.canGoNext { selectGalleryIndex(galleryState.currentIndex + 1) }
                return true
            }
        }
        guard zoomState.isActive else { return false }
        if flags == .command || flags == [.command, .shift] {
            if chars == "=" || chars == "+" {
                zoomState.zoomIn()
                return true
            }
            if chars == "-" || chars == "_" {
                zoomState.zoomOut()
                return true
            }
            if chars == "0" {
                zoomState.reset()
                return true
            }
        }
        return false
    }

    private func configure(_ window: NSWindow) {
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.contentMinSize = NSSize(width: 320, height: 280)
        self.window = window
        window.center()
    }

    private func install(_ content: some View, title: String, in window: NSWindow) {
        // Match Launcher, Clipboard, and Agent windows: borderless Spotlight-style glass
        // with shared 26 pt circular corners and an in-window draggable header bar.
        let root = PreviewWindowChrome(
            title: title,
            chromeState: chromeState,
            copyContent: { [weak self] in self?.copyCurrentFileContent() },
            saveCopy: { [weak self] in self?.saveCurrentFileCopy() },
            openExternal: { [weak self] in self?.openCurrentFileExternally() },
            toggleExpand: { [weak self] in self?.toggleExpand() },
            close: { [weak window] in window?.close() }
        ) {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
        window.contentView = WindowSurface.glassContentView(host, cornerRadius: activeCornerRadius)
        if let surface = window.contentView {
            WindowSurface.updateCorners(of: surface, radius: activeCornerRadius, circular: true)
        }
    }
    private func copyCurrentFileContent() {
        guard let url = chromeState.fileURL else { return }
        if GeneratedFileService.copyTextContent(of: url) {
            chromeState.copiedFeedback = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.chromeState.copiedFeedback = false
            }
        }
    }

    private func saveCurrentFileCopy() {
        guard let url = chromeState.fileURL else { return }
        let name = chromeState.title.isEmpty ? url.lastPathComponent : chromeState.title
        let hostWindow = window
        Task { @MainActor in
            _ = try? await GeneratedFileService.saveCopy(of: url, suggestedName: name, for: hostWindow)
        }
    }

    private func openCurrentFileExternally() {
        guard let url = chromeState.fileURL else { return }
        _ = GeneratedFileService.openWithDefaultApp(url)
    }
}

@MainActor
@Observable
private final class PreviewChromeState {
    var isExpanded = false
    var title = ""
    var counter: String?
    var fileURL: URL?
    var canCopy = false
    var copiedFeedback = false
    var supportsHTMLRender = false
    var showingHTMLSource = false
}

@MainActor
@Observable
private final class PreviewGalleryState {
    var items: [PreviewGalleryItem] = []
    var currentIndex = 0

    var currentItem: PreviewGalleryItem? {
        items.indices.contains(currentIndex) ? items[currentIndex] : nil
    }

    var canGoPrevious: Bool { currentIndex > 0 }
    var canGoNext: Bool { currentIndex + 1 < items.count }

    func configure(items: [PreviewGalleryItem], index: Int) {
        self.items = items
        self.currentIndex = min(max(0, index), max(0, items.count - 1))
    }

    func clear() {
        items = []
        currentIndex = 0
    }
}

@MainActor
@Observable
private final class PreviewZoomState {
    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 6.0
    static let stepFactor: CGFloat = 1.25

    var scale: CGFloat = 1.0
    var offset: CGSize = .zero
    var isActive = false

    func zoomIn() {
        let next = min(Self.maxScale, scale * Self.stepFactor)
        scale = next
    }

    func zoomOut() {
        let next = max(Self.minScale, scale / Self.stepFactor)
        scale = next <= 1.02 ? Self.minScale : next
        if scale <= Self.minScale { offset = .zero }
    }

    func reset() {
        scale = Self.minScale
        offset = .zero
    }

    func toggleDoubleTapZoom() {
        if scale > 1.05 {
            reset()
        } else {
            scale = 2.0
            offset = .zero
        }
    }
}

private final class PreviewWindow: NSWindow {
    var onKeyShortcut: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyShortcut?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

private struct PreviewWindowChrome<Content: View>: View {
    let title: String
    let chromeState: PreviewChromeState
    let copyContent: () -> Void
    let saveCopy: () -> Void
    let openExternal: () -> Void
    let toggleExpand: () -> Void
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(chromeState.title.isEmpty ? title : chromeState.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let counter = chromeState.counter {
                        Text(counter)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(.rect)
                .background(PreviewHeaderDragArea(onDoubleClick: toggleExpand))

                if chromeState.supportsHTMLRender {
                    Button {
                        chromeState.showingHTMLSource.toggle()
                    } label: {
                        Image(systemName: chromeState.showingHTMLSource ? "globe" : "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ThemeColor.kIcon)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .help(chromeState.showingHTMLSource
                          ? NSLocalizedString("切换网页预览", comment: "")
                          : NSLocalizedString("切换源码视图", comment: ""))
                    .accessibilityLabel(chromeState.showingHTMLSource
                                        ? NSLocalizedString("切换网页预览", comment: "")
                                        : NSLocalizedString("切换源码视图", comment: ""))
                    .accessibilityIdentifier("content-preview-html-toggle")
                }

                if chromeState.canCopy {
                    Button(action: copyContent) {
                        Image(mingCute: chromeState.copiedFeedback ? "checkmark" : "doc.on.clipboard", size: 13)
                            .foregroundStyle(ThemeColor.kIcon)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .help(chromeState.copiedFeedback
                          ? NSLocalizedString("已复制", comment: "")
                          : NSLocalizedString("复制内容", comment: ""))
                    .accessibilityLabel(NSLocalizedString("复制内容", comment: ""))
                    .accessibilityIdentifier("content-preview-copy")
                }

                if chromeState.fileURL != nil {
                    Button(action: saveCopy) {
                        Image(mingCute: "arrow.down.to.line", size: 13)
                            .foregroundStyle(ThemeColor.kIcon)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .help(NSLocalizedString("另存为", comment: ""))
                    .accessibilityLabel(NSLocalizedString("另存为", comment: ""))
                    .accessibilityIdentifier("content-preview-save")

                    Button(action: openExternal) {
                        Image(mingCute: "arrow.up.right", size: 13)
                            .foregroundStyle(ThemeColor.kIcon)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .help(NSLocalizedString("用默认应用打开", comment: ""))
                    .accessibilityLabel(NSLocalizedString("用默认应用打开", comment: ""))
                    .accessibilityIdentifier("content-preview-open-external")
                }

                Button(action: toggleExpand) {
                    Image(systemName: chromeState.isExpanded
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ThemeColor.kIcon)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(GlassCircleButtonStyle())
                .help(chromeState.isExpanded
                      ? NSLocalizedString("还原窗口", comment: "")
                      : NSLocalizedString("放大窗口", comment: ""))
                .accessibilityLabel(chromeState.isExpanded
                                    ? NSLocalizedString("还原窗口", comment: "")
                                    : NSLocalizedString("放大窗口", comment: ""))
                .accessibilityIdentifier("content-preview-expand")

                Button(action: close) {
                    Image(mingCute: "xmark", size: 12.5)
                        .foregroundStyle(ThemeColor.kIcon)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(GlassCircleButtonStyle())
                .help(NSLocalizedString("关闭", comment: ""))
                .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
                .accessibilityIdentifier("content-preview-close")
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .windowSurfaceBackground(
            in: RoundedRectangle(
                cornerRadius: chromeState.isExpanded
                    ? ContentPreviewWindow.zoomedCornerRadius
                    : ContentPreviewWindow.cornerRadius,
                style: .circular
            )
        )
    }
}

private struct PreviewHeaderDragArea: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {
        view.onDoubleClick = onDoubleClick
    }

    final class DragView: NSView {
        var onDoubleClick: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
                return
            }
            window?.performDrag(with: event)
        }
    }
}

private struct PreviewFileView: View {
    let file: PreviewFile
    let label: String
    let zoomState: PreviewZoomState
    var chromeState: PreviewChromeState? = nil
    @State private var result: Result<PreviewFile.Content, Error>?

    init(file: PreviewFile, label: String, zoomState: PreviewZoomState, chromeState: PreviewChromeState? = nil) {
        self.file = file
        self.label = label
        self.zoomState = zoomState
        self.chromeState = chromeState
        if case .text(let text) = file {
            _result = State(initialValue: .success(.wrappedText(text)))
        }
    }

    var body: some View {
        Group {
            if let chromeState, chromeState.supportsHTMLRender, !chromeState.showingHTMLSource, let url = file.url {
                NativeHTMLPreview(url: url)
                    .id(url)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 20)
            } else {
                switch result {
                case .success(.image(let image)):
                    PreviewImage(image: NSImage(cgImage: image, size: .zero), label: label, zoomState: zoomState)
                case .success(.video(let url)):
                    NativeVideoPreview(url: url, autoPlay: true)
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                case .success(.pdf(let url)):
                    NativePDFPreview(url: url)
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                case .success(.richDocument(let url)):
                    PreviewRichDocument(url: url)
                        .id(url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .success(.markdown(let text, let directory)):
                    PreviewMarkdown(text: text, directory: directory)
                case .success(.plainText(let text, let highlights)):
                    PreviewPlainText(text: text, highlights: highlights)
                case .success(.wrappedText(let text)):
                    PreviewWrappedText(text: text)
                case .failure:
                    Text(NSLocalizedString("无法预览此文件", comment: ""))
                case nil:
                    ProgressView().controlSize(.small)
                }
            }
        }
        .task {
            guard result == nil else { return }
            do {
                let content = try await file.load()
                if !Task.isCancelled { result = .success(content) }
            } catch {
                if !Task.isCancelled { result = .failure(error) }
            }
        }
    }
}

private struct PreviewGalleryView: View {
    let galleryState: PreviewGalleryState
    let zoomState: PreviewZoomState
    let onSelect: (Int) -> Void

    var body: some View {
        ZStack {
            if let item = galleryState.currentItem {
                Group {
                    if let file = item.file, file.isAvailable {
                        PreviewFileView(file: file, label: item.label, zoomState: zoomState)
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
                        }
                        .buttonStyle(GlassCircleButtonStyle())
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

private final class PreviewPanel: NSPanel {
    var shortcut = LocalShortcutAction.launcherPreview.defaultShortcut
    var onKeyShortcut: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if shortcut.matches(event) || LocalShortcutAction.launcherEscape.defaultShortcut.matches(event) {
            if !event.isARepeat { close() }
            return
        }
        if event.type == .keyDown, onKeyShortcut?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

private struct PreviewImage: View {
    let image: NSImage
    let label: String
    let zoomState: PreviewZoomState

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

            ZStack(alignment: .bottom) {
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

                HStack(spacing: 2) {
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.86)) {
                            zoomState.zoomOut()
                            zoomState.offset = clampedOffset(zoomState.offset, in: viewport.size, scale: zoomState.scale)
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ThemeColor.kIcon)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(PreviewZoomButtonStyle())
                    .disabled(scale <= PreviewZoomState.minScale + 0.001)
                    .opacity(scale <= PreviewZoomState.minScale + 0.001 ? 0.4 : 1)
                    .help(NSLocalizedString("缩小", comment: ""))
                    .accessibilityLabel(NSLocalizedString("缩小", comment: ""))
                    .accessibilityIdentifier("content-preview-zoom-out")

                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.86)) {
                            zoomState.reset()
                        }
                    } label: {
                        Text("\(Int(round(scale * 100)))%")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kText)
                            .frame(minWidth: 44, minHeight: 26)
                    }
                    .buttonStyle(PreviewZoomButtonStyle())
                    .help(NSLocalizedString("重置缩放", comment: ""))
                    .accessibilityLabel(NSLocalizedString("重置缩放", comment: ""))
                    .accessibilityIdentifier("content-preview-zoom-reset")

                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.86)) {
                            zoomState.zoomIn()
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ThemeColor.kIcon)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(PreviewZoomButtonStyle())
                    .disabled(scale >= PreviewZoomState.maxScale - 0.001)
                    .opacity(scale >= PreviewZoomState.maxScale - 0.001 ? 0.4 : 1)
                    .help(NSLocalizedString("放大", comment: ""))
                    .accessibilityLabel(NSLocalizedString("放大", comment: ""))
                    .accessibilityIdentifier("content-preview-zoom-in")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Capsule())
                .nativeGlassBackground(in: Capsule())
                .padding(.bottom, 16)
                .zIndex(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { zoomState.isActive = true }
        .onDisappear { zoomState.isActive = false }
    }
}

private struct PreviewZoomButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .glassHoverFeedback(in: Capsule())
    }
}

private struct PreviewPlainText: NSViewRepresentable {
    let text: String
    let highlights: [SyntaxHighlight]

    private static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = Self.font
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 19, height: 12)
        view.isHorizontallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView,
              view.string != text || context.coordinator.highlights != highlights else { return }
        context.coordinator.highlights = highlights
        let styled = NSMutableAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor])
        let length = styled.length
        styled.beginEditing()
        for highlight in highlights where highlight.location + highlight.length <= length {
            styled.addAttribute(.foregroundColor, value: Self.color(for: highlight.kind), range: highlight.range)
            if highlight.kind == .keyword { styled.addAttribute(.font, value: Self.boldFont, range: highlight.range) }
        }
        styled.endEditing()
        view.textStorage?.setAttributedString(styled)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var highlights: [SyntaxHighlight] = []
    }

    /// Xcode-inspired source colors, resolved per appearance so the preview follows light and dark mode live.
    private static let palette: [SyntaxHighlight.Kind: NSColor] = [
        .comment: dynamic(0x5D6C79, 0x7F8C98),
        .string: dynamic(0xC41A16, 0xFC6A5D),
        .number: dynamic(0x1C00CF, 0xD0BF69),
        .keyword: dynamic(0x9B2393, 0xFC5FA3),
        .literal: dynamic(0x9B2393, 0xFC5FA3),
        .type: dynamic(0x0B4F79, 0x5DD8FF),
        .function: dynamic(0x326D74, 0x67B7A4),
        .attribute: dynamic(0x815F03, 0xFD8F3F),
        .property: dynamic(0x0F68A0, 0x41A1C0),
        .tag: dynamic(0x9B2393, 0xFC5FA3),
        .inserted: dynamic(0x1F7A35, 0x67D17E),
        .deleted: dynamic(0xB3261E, 0xFF7B72),
        .meta: dynamic(0x6C36A9, 0xB281EB)
    ]

    private static func color(for kind: SyntaxHighlight.Kind) -> NSColor { palette[kind] ?? .labelColor }

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
}

private struct PreviewMarkdown: View {
    let text: String
    let directory: URL

    var body: some View {
        // Same Markdown styling as AI chat replies; the directory scopes relative images.
        ScrollView {
            ChatMarkdownView(text: text, fileDirectory: directory)
                .environment(\.chatMarkdownSurface, .glass)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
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

private struct PreviewWrappedText: NSViewRepresentable {
    let text: String

    private static let font = NSFont.systemFont(ofSize: 14, weight: .regular)
    private static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        return style
    }()

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = Self.font
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 24, height: 14)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        let styled = NSAttributedString(string: text, attributes: [
            .font: Self.font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: Self.paragraphStyle
        ])
        view.textStorage?.setAttributedString(styled)
        view.scrollToBeginningOfDocument(nil)
    }
}

/// AVKit leaves extra space below its movable floating controls by default.
/// Locate the native glass surface using public AppKit types, and align its
/// bottom gap with its horizontal gap without replacing the playback controls.
private final class AlignedPlayerView: AVPlayerView {
    private var controlsBottom: NSLayoutConstraint?
    private var controlsLayoutObserver: CFRunLoopObserver?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let controlsLayoutObserver { CFRunLoopObserverInvalidate(controlsLayoutObserver) }
        controlsLayoutObserver = nil
        guard window != nil else { return }
        guard #available(macOS 26.0, *), !SurfaceCompatibility.useLegacyMaterial else { return }
        // AVKit creates its pane asynchronously. Resolve its position at the
        // end of the event cycle, before the window server receives the frame.
        let observer = CFRunLoopObserverCreateWithHandler(nil,
            CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.alignFloatingControls() }
            }
        controlsLayoutObserver = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    override func layout() {
        super.layout()
        // AVKit lays out the floating pane below this view in its hierarchy.
        // Resolve that layout before locating and positioning its glass surface.
        subviews.forEach { $0.layoutSubtreeIfNeeded() }
        alignFloatingControls()
    }

    private func alignFloatingControls() {
        guard controlsStyle == .floating,
              let glass = glassSurface(in: self) else { return }
        var controls: NSView = glass
        while let parent = controls.superview, parent !== self,
              abs(parent.bounds.height - controls.frame.height) < 0.5 {
            controls = parent
        }
        guard let container = controls.superview, container !== self,
              controls.bounds.height > 0, controls.bounds.height < container.bounds.height else { return }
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
        let player = AVPlayer(url: url)
        view.player = player
        if autoPlay { player.play() }
        return view
    }

    // The native player's intrinsic height changes when floating controls appear.
    // Always accept the preview's proposed size so controls cannot shrink the video.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVPlayerView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player?.replaceCurrentItem(with: nil)
        view.player = nil
    }
}

/// Sandboxed local WebKit viewer for `.html` / `.htm` files.
private struct NativeHTMLPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(true, forKey: "drawsBackground")
        context.coordinator.loadedURL = url
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedURL: URL?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetURL = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = targetURL.scheme?.lowercased() ?? ""
            if scheme == "file" || scheme == "about" || scheme == "data" || scheme == "blob" {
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
private struct NativePDFPreview: NSViewRepresentable {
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
private struct PreviewRichDocument: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.textContainerInset = NSSize(width: 24, height: 14)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        load(url, into: view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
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
