import AppKit
import AVKit
import PDFKit
import QuartzCore
import SwiftUI
import LocalStore
import Theme
import ToolService
import WebKit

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
    static let shared = ContentPreviewWindow(origin: .chat)
    static let quick = ContentPreviewWindow(origin: .launcher)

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

    private let presentation = WindowPresentation.shared
    private let chromeState: PreviewChromeState
    private var zoomState: PreviewZoomState { chromeState.zoom }
    private let galleryState = PreviewGalleryState()
    private var restoredFrame: NSRect?
    private var originFocus: PreviewFocus?
    private var menuFocus: PreviewFocus?
    private weak var quickOwner: NSWindow?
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

    private init(origin: PreviewChromeState.Origin) {
        chromeState = PreviewChromeState(origin: origin)
        super.init(window: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func bindShortcuts(to app: AppModel) {
        chromeState.shortcut = { [weak app] action in
            app?.preferences.shortcut(action) ?? action.defaultShortcut
        }
        chromeState.appMenuActions = .standard(app: app, beforeOpen: { [weak self] in
            self?.window?.close()
        })
    }

    var isVisible: Bool { isWindowLoaded && window?.isVisible == true }
    var isExpanded: Bool { chromeState.isExpanded }
    var isCapturingSystemShortcut: Bool { shortcutCapture != nil }

    private func showContent(_ content: some View) {
        let owner = NSApp.keyWindow
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            if owner !== window { originFocus = PreviewFocus(owner) }
            chromeState.isExpanded = false
            restoredFrame = nil
        }
        zoomState.reset()
        window.title = chromeState.title
        install(content, title: chromeState.title, in: window)
        presentation.show(window, level: owner?.level ?? .normal)
    }

    func show(image: NSImage, label: String, save: PreviewCustomSavePayload? = nil) {
        galleryState.clear()
        chromeState.configure(title: label.isEmpty ? L10n.text("图片预览") : label, image: image, save: save)
        showContent(PreviewImage(image: image, label: label, zoomState: zoomState))
    }

    func showTable(headers: [String], alignments: [HorizontalAlignment], rows: [[String]],
                   csvText: String, csvFileData: Data) {
        galleryState.clear()
        chromeState.configureTable(csvText: csvText, csvFileData: csvFileData)
        showContent(PreviewExpandedTableView(headers: headers, alignments: alignments, rows: rows))
    }

    func showScript(text: String, title: String, record: ScriptRunRecord, app: AppModel) {
        galleryState.clear()
        chromeState.configureScript(title: title, text: text, record: record, app: app)
        showContent(ScriptPreviewOutput(state: chromeState))
    }

    func showCode(text: String, language: SyntaxLanguage?, title: String) {
        galleryState.clear()
        chromeState.configure(title: title, text: text)
        let highlights = language.map { SyntaxHighlighter.highlight(text, as: $0) } ?? []
        showContent(PreviewPlainText(text: text, highlights: highlights, label: title))
    }

    func showMarkdown(text: String, directory: URL, title: String) {
        galleryState.clear()
        chromeState.configure(title: title, text: text)
        showContent(PreviewMarkdown(text: text, directory: directory, label: title))
    }

    func show(gallery items: [PreviewGalleryItem], initialIndex: Int) {
        guard !items.isEmpty else { return }
        showContent(gallery(items, initialIndex: initialIndex))
    }

    private func gallery(_ items: [PreviewGalleryItem], initialIndex: Int) -> PreviewGalleryView {
        galleryState.configure(items: items, index: min(max(0, initialIndex), items.count - 1))
        syncGalleryChrome()
        return PreviewGalleryView(galleryState: galleryState, chromeState: chromeState, zoomState: zoomState,
                                  onSelect: { [weak self] index in self?.selectGalleryIndex(index) })
    }

    func show(file: PreviewFile, label: String) {
        galleryState.clear()
        let title = label.isEmpty ? (file.url?.lastPathComponent ?? L10n.text("预览")) : label
        chromeState.configure(title: title, file: file)
        showContent(PreviewFileView(file: file, label: title, zoomState: zoomState, chromeState: chromeState))
    }

    func show(file: PreviewFile, label: String, from owner: NSPanel, shortcut: LauncherActionShortcut,
              onBlur: @escaping () -> Void) {
        show(.file(file, label: label), from: owner, shortcut: shortcut, onBlur: onBlur)
    }

    func show(_ payload: LauncherQuickPreview, from owner: NSPanel, shortcut: LauncherActionShortcut,
              onBlur: @escaping () -> Void) {
        let panel = prepareQuickPanel(owner, shortcut: shortcut, onBlur: onBlur)
        switch payload {
        case .file(let file, let label):
            chromeState.configure(title: label, file: file)
            install(PreviewFileView(file: file, label: label, zoomState: zoomState, chromeState: chromeState),
                    title: label, in: panel)
        case .markdown(let text, let directory, let title, let copy):
            chromeState.configure(title: title, text: copy)
            install(PreviewMarkdown(text: text, directory: directory, label: title), title: title, in: panel)
        case .text(let text, let title, let copy, let transient):
            chromeState.configure(title: title, text: copy)
            chromeState.transientCopy = transient
            install(PreviewWrappedText(text: text, label: title, transientCopy: transient), title: title, in: panel)
        case .color(let color, let title, let copy):
            chromeState.configure(title: title, text: copy)
            install(PreviewColorCardView(color: color), title: title, in: panel)
        case .calculation(let expression, let answer, let title):
            chromeState.configure(title: title, text: answer)
            install(PreviewCalculationCardView(expression: expression, answer: answer), title: title, in: panel)
        }
        present(panel, above: owner)
    }

    func show(gallery items: [PreviewGalleryItem], initialIndex: Int, from editor: NSTextView,
              shortcut: LauncherActionShortcut) {
        guard let owner = editor.window, !items.isEmpty else { return }
        let panel = prepareQuickPanel(owner, shortcut: shortcut, editor: editor)
        let content = gallery(items, initialIndex: initialIndex)
        install(content, title: chromeState.title, in: panel)
        present(panel, above: owner)
    }

    private func prepareQuickPanel(_ owner: NSWindow, shortcut: LauncherActionShortcut,
                                   editor: NSTextView? = nil, onBlur: (() -> Void)? = nil) -> PreviewPanel {
        if let previous = quickOwner { dismiss(from: previous) }
        let panel = (window as? PreviewPanel) ?? makePanel()
        quickOwner = owner
        chromeState.origin = editor == nil ? .launcher : .chat
        originFocus = PreviewFocus(owner, preferredResponder: editor)
        self.onBlur = onBlur
        chromeState.isExpanded = false
        galleryState.clear()
        restoredFrame = nil
        zoomState.reset()
        panel.shortcut = shortcut
        panel.level = owner.level
        let frame: NSRect
        if editor != nil, let screen = owner.screen {
            let area = screen.visibleFrame
            let size = Self.centeredDefaultFrame(on: screen).size
            frame = NSRect(x: min(max(owner.frame.midX - size.width / 2, area.minX), area.maxX - size.width),
                           y: min(max(owner.frame.midY - size.height / 2, area.minY), area.maxY - size.height),
                           width: size.width, height: size.height).integral
        } else {
            frame = owner.screen.map { Self.quickPreviewFrame(over: owner.frame, in: $0.visibleFrame) } ?? owner.frame
        }
        panel.setFrame(frame, display: false)
        return panel
    }

    private func present(_ panel: PreviewPanel, above owner: NSWindow) {
        panel.title = chromeState.title
        guard NSApp.activationPolicy() != .prohibited else { return }
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func selectGalleryIndex(_ index: Int) {
        guard galleryState.items.indices.contains(index), index != galleryState.currentIndex else { return }
        galleryState.currentIndex = index
        zoomState.reset()
        syncGalleryChrome()
        window?.title = chromeState.title
    }

    private func syncGalleryChrome() {
        guard let item = galleryState.currentItem else { return }
        let title = item.label.isEmpty ? L10n.text("图片预览") : item.label
        chromeState.configure(title: title, file: item.file, image: item.fallbackImage)
        chromeState.counter = galleryState.items.count > 1
            ? "\(galleryState.currentIndex + 1) / \(galleryState.items.count)" : nil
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

    func isShowing(from owner: NSWindow) -> Bool { quickOwner === owner }

    func contains(_ point: NSPoint, from owner: NSPanel) -> Bool {
        isShowing(from: owner) && window?.isVisible == true && window?.frame.contains(point) == true
    }

    func captureShortcut(in panel: NSPanel, shortcuts: [LauncherActionShortcut],
                         when shouldRoute: @escaping (NSEvent) -> Bool) {
        guard shortcuts.contains(where: \.requiresSystemPreviewCapture) else {
            releaseShortcut(in: panel)
            return
        }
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

    func dismiss(from owner: NSWindow) {
        guard isShowing(from: owner) else { return }
        originFocus = nil
        clearOwner()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let panel = window as? PreviewPanel { releaseShortcut(in: panel) }
        let focus = originFocus
        originFocus = nil
        menuFocus = nil
        chromeState.menuChanged = nil
        clearOwner()
        if chromeState.isExpanded, let window {
            let target = restoredFrame ?? Self.centeredDefaultFrame(on: window.screen ?? NSScreen.main)
            window.setFrame(target.integral, display: false)
        }
        chromeState.isExpanded = false
        chromeState.configure(title: "")
        galleryState.clear()
        restoredFrame = nil
        zoomState.deactivateAll()
        window?.contentView = nil
        if let focus {
            Task { @MainActor [weak self] in
                guard let self, !self.isVisible, self.originFocus == nil,
                      let owner = focus.window,
                      NSApp.keyWindow == nil || NSApp.keyWindow === owner || NSApp.keyWindow === self.window else { return }
                // Unordered windows can restore a local responder without key promotion.
                if NSApp.activationPolicy() != .prohibited {
                    guard owner.isVisible else { return }
                    if self.window is PreviewPanel {
                        owner.makeKey()
                    } else {
                        guard NSApp.isActive else { return }
                        owner.makeKeyAndOrderFront(nil)
                    }
                }
                focus.restoreResponder()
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
        guard let panel = window as? PreviewPanel, quickOwner != nil else { return }
        captureShortcut(in: panel, shortcuts: [panel.shortcut]) { [weak panel] event in
            panel?.shortcut.matches(event) == true
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let panel = window as? PreviewPanel { releaseShortcut(in: panel) }
        guard let owner = quickOwner else { return }
        Task { @MainActor [weak self, weak owner] in
            guard let self, let owner, self.isShowing(from: owner), self.window?.isKeyWindow == false,
                  self.window?.attachedSheet == nil else { return }
            let onBlur = self.onBlur
            self.dismiss(from: owner)
            if !owner.isKeyWindow { onBlur?() }
        }
    }

    private func clearOwner() {
        if let window, window.parent === quickOwner { quickOwner?.removeChildWindow(window) }
        quickOwner = nil
        onBlur = nil
    }

    static func isHTMLFile(_ url: URL?) -> Bool {
        guard let ext = url?.pathExtension.lowercased() else { return false }
        return ext == "html" || ext == "htm"
    }

    static func isSVGFile(_ url: URL?) -> Bool {
        url?.pathExtension.lowercased() == "svg"
    }

    private static let frame = NSRect(x: 0, y: 0, width: WindowMetrics.glassWindowWidth, height: 560)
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

    static func quickPreviewFrame(over owner: NSRect, in visibleFrame: NSRect) -> NSRect {
        // The launcher can still be expanding. Its top edge is stable throughout the animation.
        let width = min(owner.width, visibleFrame.width - 32)
        let height = LauncherLayout.expandedHeight(forVisibleHeight: visibleFrame.height)
        let x = min(max((owner.midX - width / 2).rounded(), visibleFrame.minX), visibleFrame.maxX - width)
        let top = min(max(owner.maxY, visibleFrame.minY + height), visibleFrame.maxY)
        return NSRect(x: x, y: top - height, width: width, height: height)
    }

    private func makePanel() -> PreviewPanel {
        let frame = NSRect(x: 0, y: 0, width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
        let panel = PreviewPanel(contentRect: frame, styleMask: Self.style.union(.nonactivatingPanel),
                                 backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.onKeyShortcut = { [weak self] event in self?.handlePreviewShortcut(event) ?? false }
        configure(panel)
        return panel
    }

    private func handlePreviewShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.attachedSheet == nil,
              (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let preview = (window as? PreviewPanel)?.shortcut ?? chromeState.shortcut(.launcherPreview)
        if chromeState.handleShortcut(event, preview: preview, firstResponder: window?.firstResponder,
                                      perform: performToolbarAction, close: { window?.close() }) { return true }
        guard !chromeState.isAppMenuPresented else { return false }
        if !chromeState.isMenuPresented, flags.isEmpty, galleryState.items.count > 1 {
            if event.keyCode == 123 { // Left Arrow
                if galleryState.canGoPrevious { selectGalleryIndex(galleryState.currentIndex - 1) }
                return true
            }
            if event.keyCode == 124 { // Right Arrow
                if galleryState.canGoNext { selectGalleryIndex(galleryState.currentIndex + 1) }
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
        chromeState.menuChanged = { [weak self, weak window] open in
            guard let self, let window else { return }
            if open {
                self.menuFocus = PreviewFocus(window)
            } else if let focus = self.menuFocus {
                self.menuFocus = nil
                Task { @MainActor [weak self] in
                    guard let self, !self.chromeState.isMenuPresented, !self.chromeState.isAppMenuPresented,
                          self.window?.isKeyWindow == true else { return }
                    focus.restoreResponder(fallbackToContent: true)
                }
            }
        }
        let root = PreviewWindowChrome(
            title: title,
            chromeState: chromeState,
            perform: { [weak self] in self?.performToolbarAction($0) },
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

    private func performToolbarAction(_ action: LocalShortcutAction) {
        switch action {
        case .previewMore: chromeState.toggleMenu(); return
        case .previewZoomIn: zoomState.zoomIn(); return
        case .previewZoomOut: zoomState.zoomOut(); return
        case .previewZoomReset: zoomState.reset()
        case .previewCopy: copyCurrentFileContent(); return
        case .previewSource: chromeState.showingHTMLSource.toggle()
        case .previewSave: saveCurrentFileCopy()
        case .previewOpen: openCurrentFileExternally()
        case .previewExpand: toggleExpand()
        default: return
        }
        chromeState.isMenuPresented = false
    }

    private func copyCurrentFileContent() {
        if let text = chromeState.customCopyText {
            let copied = chromeState.transientCopy ? ClipboardAccess.copyTransient(text) : MessageClipboard.copy(text)
            if copied { chromeState.didCopy() }
        } else if let image = chromeState.customCopyImage {
            let board = NSPasteboard.general
            if let payload = chromeState.customSavePayload, payload.contentType == .png {
                board.clearContents()
                if board.setData(payload.data, forType: .png) { chromeState.didCopy() }
            } else if let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]) {
                board.clearContents()
                if board.setData(png, forType: .png) { chromeState.didCopy() }
            }
        } else if let url = chromeState.file?.url, GeneratedFileService.copyTextContent(of: url) {
            chromeState.didCopy()
        }
    }

    private func saveCurrentFileCopy() {
        guard let host = window else { return }
        let payload = chromeState.customSavePayload
        let file = chromeState.file
        let title = chromeState.title
        Task { @MainActor in
            do {
                if let payload {
                    guard try await payload.save(in: host) else { return }
                } else if let file, let url = file.url {
                    let name = try file.suggestedSaveName(title)
                    guard try await GeneratedFileService.saveCopy(of: url, suggestedName: name, for: host) != nil else { return }
                } else { return }
                chromeState.showToast(L10n.text("已保存"))
            } catch { chromeState.showToast(error.localizedDescription, kind: .error) }
        }
    }

    private func openCurrentFileExternally() {
        guard let file = chromeState.file else { return }
        Task { @MainActor in
            guard let url = try? await file.urlForExternalOpen(),
                  GeneratedFileService.openWithDefaultApp(url) else {
                NSSound.beep()
                return
            }
        }
    }
}

@MainActor
@Observable
final class PreviewGalleryState {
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
final class PreviewZoomState {
    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 6.0
    static let stepFactor: CGFloat = 1.25

    var scale: CGFloat = 1.0
    var offset: CGSize = .zero
    private static let manualToken = UUID()
    private var activeTokens: Set<UUID> = []

    var isActive: Bool {
        get { !activeTokens.isEmpty }
        set {
            if newValue {
                activeTokens.insert(Self.manualToken)
            } else {
                activeTokens.removeAll()
            }
        }
    }

    func activate(_ token: UUID) {
        activeTokens.insert(token)
    }

    func deactivate(_ token: UUID) {
        activeTokens.remove(token)
    }

    func deactivateAll() {
        activeTokens.removeAll()
        reset()
    }

    var percentage: String { "\(Int((scale * 100).rounded()))%" }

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

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyShortcut?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyShortcut?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

struct ScriptPreviewOutput: View {
    let state: PreviewChromeState

    var body: some View {
        PreviewPlainText(text: state.customCopyText ?? "", highlights: [], label: state.title)
    }
}

struct PreviewWindowChrome<Content: View>: View {
    let title: String
    let chromeState: PreviewChromeState
    let perform: (LocalShortcutAction) -> Void
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(chromeState.title.isEmpty ? title : chromeState.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ThemeColor.kText)
                        .fileNameLineLimit(1)
                    if let counter = chromeState.counter {
                        Text(counter)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .allowsHitTesting(false)
                .background(WindowSnapDragArea(placement: chromeState.origin == .launcher ? .launcher : nil,
                                               onDoubleClick: { perform(.previewExpand) }))
                .contentShape(.rect)

                if let activity = chromeState.scriptActivity {
                    Button(action: chromeState.rerunScript) {
                        Group {
                            if activity.isSlow { ProgressView().controlSize(.small) }
                            else { Image(mingCute: "arrow.clockwise", size: 18) }
                        }
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .help(L10n.text("重新运行") + " ⌘R")
                    .accessibilityLabel(L10n.text("重新运行"))
                    .accessibilityIdentifier("script-preview-rerun")
                    Button { perform(.previewCopy) } label: {
                        Image(mingCute: chromeState.copiedFeedback ? "checkmark" : "copy", size: 18)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .help(L10n.text("复制输出"))
                    .accessibilityLabel(L10n.text("复制输出"))
                    .accessibilityIdentifier("script-preview-copy")
                }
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
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .padding(.top, GlassWindowLayout.contentInset)
            .padding(.bottom, 10)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, LauncherLayout.actionBarHeight - 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if chromeState.isMenuPresented {
                Color.clear.contentShape(.rect).onTapGesture { chromeState.isMenuPresented = false }
            }
        }
        .overlay(alignment: .bottom) {
            PreviewActionBar(state: chromeState, perform: perform)
        }
        .overlayPreferenceValue(LauncherAppMenuAnchorKey.self) { anchor in
            if let anchor, let actions = chromeState.appMenuActions {
                LauncherAppMenuOverlay(
                    anchor: anchor,
                    isPresented: Binding(
                        get: { chromeState.isAppMenuPresented },
                        set: { chromeState.isAppMenuPresented = $0 }
                    ),
                    actions: actions,
                    onWillOpen: { chromeState.isMenuPresented = false }
                )
            }
        }
        .environment(\.chatRichCopyToastAction, { chromeState.didCopy() })
        .environment(\.chatCopyFeedbackAction, { chromeState.didCopy() })
        .overlay(alignment: .top) {
            if let toast = chromeState.toast {
                ClipboardStatusToast(message: toast.message, kind: toast.kind)
                    .padding(.top, 14)
                    .allowsHitTesting(false)
            }
        }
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

struct PreviewActionBar: View {
    @Bindable var state: PreviewChromeState
    let perform: (LocalShortcutAction) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Zoom {
        static let button: CGFloat = 28
        static let label: CGFloat = 44
        static let spacing: CGFloat = 2
        static let padding: CGFloat = 6
        static let width = label + 2 * (button + spacing + padding)
    }

    private struct ZoomGap: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    var body: some View {
        GeometryReader { geometry in
            bar(availableWidth: geometry.size.width - 2 * GlassWindowLayout.edgeInset)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: LauncherLayout.actionBarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content-preview-action-bar")
    }

    private func bar(availableWidth: CGFloat) -> some View {
        let searchable = state.origin == .launcher
        let menuWidth = searchable ? MoreActionsLayout.width(available: availableWidth) : min(280, max(0, availableWidth))
        let spacing: CGFloat = 8
        let showLeadingControls = !state.isMenuPresented || availableWidth >= menuWidth + LauncherAppMenuTriggerPlaceholder.size + 2 * spacing
        let showExpandButton = !state.isMenuPresented || availableWidth >= menuWidth + 140
        return HStack(spacing: showLeadingControls ? spacing : 0) {
            if showLeadingControls && state.appMenuActions != nil {
                LauncherAppMenuTriggerPlaceholder()
            }
            Spacer(minLength: 0)
                .anchorPreference(key: ZoomGap.self, value: .bounds) { $0 }

            HStack(spacing: spacing) {
                if showExpandButton {
                    ViewThatFits(in: .horizontal) {
                        expandButton(shortcut: state.shortcut(.previewExpand).label)
                        expandButton(shortcut: nil)
                        Color.clear.frame(width: 0, height: 0)
                    }
                }

                if !state.menuActions.isEmpty {
                    let actions = state.filteredMenuActions
                    let listHeight = MoreActionsLayout.flatListHeight(count: actions.count)
                    // Standalone chat menus use 8 pt bottom padding instead of the 6 pt above a search footer.
                    let height = searchable ? MoreActionsLayout.height(listHeight: listHeight) : min(LauncherLayout.searchableActionsMenuMaxHeight, listHeight + 2)
                    let shortcut = state.shortcut(.previewMore).label
                    LauncherActionLabel(title: "更多", shortcut: shortcut)
                        .fixedSize()
                        .hidden()
                        .accessibilityHidden(true)
                        .frame(width: state.isMenuPresented ? menuWidth : nil, alignment: .trailing)
                        .overlay(alignment: .bottomTrailing) {
                            MorphingActionsContainer(
                                isPresented: state.isMenuPresented,
                                menuWidth: menuWidth,
                                menuHeight: height,
                                shortcutLabel: shortcut,
                                accessibilityIdentifier: "content-preview-more",
                                toggle: { perform(.previewMore) }
                            ) {
                                if searchable {
                                    SearchableActionsMenu(
                                        query: $state.actionSearchQuery, isPresented: state.isMenuPresented,
                                        height: height, listHeight: listHeight,
                                        navigation: state.actionNavigation,
                                        lastID: actions.indices.last, identifier: "content-preview-actions"
                                    ) {
                                        menu
                                    }
                                    .frame(width: menuWidth)
                                } else {
                                    MoreActionsList(viewport: height, listHeight: listHeight + 2,
                                                    navigation: state.actionNavigation, lastID: actions.indices.last) {
                                        menu
                                    }
                                    .frame(width: menuWidth)
                                }
                            }
                            .frame(height: state.isMenuPresented ? height : nil, alignment: .bottomTrailing)
                        }
                }
            }
        }
        .overlayPreferenceValue(ZoomGap.self) { anchor in
            if state.zoom.isActive, showLeadingControls, let anchor {
                GeometryReader { bar in
                    // Center on the window. Only constrain the capsule when it would hit an action.
                    let gap = bar[anchor]
                    if gap.width >= Zoom.width {
                        let half = Zoom.width / 2
                        let center = min(max(bar.size.width / 2, gap.minX + half), gap.maxX - half)
                        zoomControls.position(x: center, y: bar.size.height / 2)
                    }
                }
            }
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
    }

    private func expandButton(shortcut: String?) -> some View {
        Button { perform(.previewExpand) } label: {
            LauncherActionLabel(
                title: state.isExpanded ? "还原窗口" : "全屏",
                shortcut: shortcut,
                tableName: state.isExpanded ? "Localizable" : "WindowManagement"
            )
        }
        .buttonStyle(LauncherActionButtonStyle())
        .focusable(false)
        .accessibilityIdentifier("content-preview-expand")
    }

    private var zoomControls: some View {
        HStack(spacing: Zoom.spacing) {
            zoomButton(.previewZoomOut, symbol: "minus", disabled: state.zoom.scale <= PreviewZoomState.minScale)
            Text(state.zoom.percentage)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kText)
                .frame(width: Zoom.label)
                .accessibilityIdentifier("content-preview-zoom-percentage")
            zoomButton(.previewZoomIn, symbol: "plus", disabled: state.zoom.scale >= PreviewZoomState.maxScale)
        }
        .padding(.horizontal, Zoom.padding)
        .padding(.vertical, 4)
        .fixedSize()
        .nativeGlassBackground(in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content-preview-zoom")
    }

    private func zoomButton(_ action: LocalShortcutAction, symbol: String, disabled: Bool) -> some View {
        let title = NSLocalizedString(action.title, comment: "")
        return Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.86)) {
                perform(action)
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ThemeColor.kIcon)
                .frame(width: Zoom.button, height: Zoom.button)
                .contentShape(Capsule())
                .glassHoverFeedback(in: Capsule())
        }
        .buttonStyle(.pressScale)
        .focusable(false)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .help("\(title)  \(state.shortcut(action).label)")
        .accessibilityLabel(title)
        .accessibilityIdentifier(action == .previewZoomIn ? "content-preview-zoom-in" : "content-preview-zoom-out")
    }

    private var menu: some View {
        VStack(spacing: 4) {
            if state.filteredMenuActions.isEmpty { MoreActionsEmptyRow() }
            ForEach(Array(state.filteredMenuActions.enumerated()), id: \.element) { index, action in
                Button { perform(action) } label: {
                    MoreActionRowLabel(icon: actionIcon(for: action), title: state.label(for: action),
                                       shortcut: state.shortcut(action).label)
                }
                .buttonStyle(.pressless)
                .focusable(false)
                .background(state.selection == index ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10))
                .background(MoreActionPointer(index: index, selection: $state.selection))
                .accessibilityAddTraits(state.selection == index ? .isSelected : [])
                .id(MoreActionsRowID(index))
                .accessibilityIdentifier("content-preview-\(action.rawValue)")
            }
        }
        .padding([.top, .horizontal], 8)
        .padding(.bottom, state.origin == .launcher ? 6 : 8)
        .foregroundStyle(ThemeColor.kText)
        .accessibilityIdentifier("content-preview-actions-menu")
    }

    private func actionIcon(for action: LocalShortcutAction) -> LauncherActionIcon {
        switch action {
        case .previewSave:
            return .glyph("arrow.down.to.line")
        case .previewOpen:
            if let url = state.file?.url {
                return .defaultAppForFile(path: url.path)
            }
            return .glyph("arrow.up.right")
        case .previewCopy:
            return .glyph(state.copiedFeedback ? "checkmark" : "copy")
        case .previewSource:
            return .glyph(state.showingHTMLSource ? "globe" : "chevron.left.forwardslash.chevron.right")
        case .previewZoomReset:
            return .glyph("arrow.clockwise")
        default:
            return .glyph("arrow.up.right")
        }
    }
}

struct PreviewFileView: View {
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
                if ContentPreviewWindow.isSVGFile(url) {
                    PreviewSVGView(url: url, label: label, zoomState: zoomState)
                        .id(url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NativeHTMLPreview(url: url)
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                        .padding(.top, 4)
                        .padding(.bottom, GlassWindowLayout.contentInset)
                }
            } else {
                switch result {
                case .success(.image(let image)):
                    PreviewImage(image: NSImage(cgImage: image, size: .zero), label: label, zoomState: zoomState)
                case .success(.video(let url)):
                    NativeVideoPreview(url: url, autoPlay: true)
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                        .padding(.top, 4)
                        .padding(.bottom, GlassWindowLayout.contentInset)
                case .success(.pdf(let url)):
                    NativePDFPreview(url: url)
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                        .padding(.top, 4)
                        .padding(.bottom, GlassWindowLayout.contentInset)
                case .success(.richDocument(let url)):
                    PreviewRichDocument(url: url)
                        .id(url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .success(.markdown(let text, let directory)):
                    PreviewMarkdown(text: text, directory: directory, fileURL: file.url, label: label)
                case .success(.plainText(let text, let highlights)):
                    PreviewPlainText(text: text, highlights: highlights, fileURL: file.url, label: label)
                case .success(.wrappedText(let text)):
                    PreviewWrappedText(text: text, fileURL: file.url, label: label)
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
                if let url = file.url, ContentPreviewWindow.isSVGFile(url) {
                    let source = try await Self.loadSVGSource(at: url)
                    guard !Task.isCancelled else { return }
                    if case .plainText(let text, _) = source { chromeState?.customCopyText = text }
                    result = .success(source)
                } else {
                    let content = try await file.load()
                    guard !Task.isCancelled else { return }
                    if case .image(let image) = content {
                        chromeState?.customCopyImage = NSImage(cgImage: image, size: .zero)
                        chromeState?.canCopy = true
                    }
                    result = .success(content)
                }
            } catch {
                if !Task.isCancelled { result = .failure(error) }
            }
        }
    }

    private static func loadSVGSource(at url: URL) async throws -> PreviewFile.Content {
        try await Task.detached(priority: .userInitiated) {
            let resolved = url.resolvingSymlinksInPath()
            let data = try Data(contentsOf: resolved, options: .mappedIfSafe)
            guard var text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            let language = SyntaxLanguage(url: resolved, text: text)
            return .plainText(text, highlights: language.map { SyntaxHighlighter.highlight(text, as: $0) } ?? [])
        }.value
    }
}

private final class PreviewPanel: NSPanel {
    var shortcut = LocalShortcutAction.launcherPreview.defaultShortcut
    var onKeyShortcut: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyShortcut?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyShortcut?(event) == true { return }
        super.sendEvent(event)
    }
}

/// Guards covered preview text against leaking an I-beam cursor onto the floating More menu or chrome,
/// and enables line-numbered selection quoting ("引用到 Asky 对话") via context menu and `⇧⌘J`.
final class PreviewCursorGuardedTextView: NSTextView {
    var copyFeedback: (() -> Void)?
    var transientCopy = false

    override func copy(_ sender: Any?) {
        if transientCopy {
            let selection = selectedRange()
            if selection.length > 0, ClipboardAccess.copyTransient((string as NSString).substring(with: selection)) {
                copyFeedback?()
            }
            return
        }
        let before = NSPasteboard.general.changeCount
        super.copy(sender)
        if NSPasteboard.general.changeCount != before { copyFeedback?() }
    }

    var sourceFilePath: String?
    var sourceDisplayName: String = ""

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        guard hasQuotableSelection else { return baseMenu }
        let quoteItem = NSMenuItem(
            title: CaptureMermaidCopy.quoteToAskyChat,
            action: #selector(quoteSelectionToAskyChat(_:)),
            keyEquivalent: "J"
        )
        quoteItem.keyEquivalentModifierMask = [.command, .shift]
        quoteItem.target = self
        baseMenu.insertItem(.separator(), at: 0)
        baseMenu.insertItem(quoteItem, at: 0)
        return baseMenu
    }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "j",
           hasQuotableSelection {
            quoteSelectionToAskyChat(self)
            return
        }
        super.keyDown(with: event)
    }

    private var hasQuotableSelection: Bool {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return false }
        let text = (storage.string as NSString).substring(with: range)
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func quoteSelectionToAskyChat(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        let fullText = storage.string
        let selected = (fullText as NSString).substring(with: range)
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let lineRange = AskyLineRangeCalculator.lineRange(for: range, in: fullText)
        let displayName = sourceDisplayName.isEmpty
            ? (sourceFilePath.map { URL(filePath: $0).lastPathComponent } ?? NSLocalizedString("文本预览", comment: ""))
            : sourceDisplayName
        let reference = AskyLineRangeCalculator.middleTruncatedReference(
            filePath: sourceFilePath,
            displayName: displayName,
            lineRange: lineRange
        )
        AskyLineQuoteDispatcher.post(AskyLineQuoteRequest(
            source: .filePreview,
            filePath: sourceFilePath,
            displayName: displayName,
            displayReference: reference,
            startLine: lineRange.lowerBound,
            endLine: lineRange.upperBound,
            selectedText: selected
        ))
    }
}

struct PreviewPlainText: NSViewRepresentable {
    @Environment(\.chatCopyFeedbackAction) private var copyFeedback

    static func needsWrapping(_ text: String) -> Bool {
        guard text.utf8.count > 16_384 else { return false }
        var length = 0
        for byte in text.utf8 {
            length = byte == 10 || byte == 13 ? 0 : length + 1
            if length > 16_384 { return true }
        }
        return false
    }

    let text: String
    let highlights: [SyntaxHighlight]
    var fileURL: URL? = nil
    var label: String = ""

    private static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = PreviewCursorGuardedTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.installAskyFadingViewport(axes: [.vertical, .horizontal])
        let view = scroll.documentView as! PreviewCursorGuardedTextView
        view.sourceFilePath = fileURL?.path
        view.sourceDisplayName = label
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = Self.font
        view.textColor = .labelColor
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: GlassWindowLayout.contentInset, height: 12)
        view.isHorizontallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let guarded = scroll.documentView as? PreviewCursorGuardedTextView {
            guarded.copyFeedback = copyFeedback
            guarded.sourceFilePath = fileURL?.path
            guarded.sourceDisplayName = label
        }
        guard let view = scroll.documentView as? NSTextView,
              view.string != text || context.coordinator.highlights != highlights else { return }
        context.coordinator.highlights = highlights
        let wrap = Self.needsWrapping(text)
        view.isHorizontallyResizable = !wrap
        view.autoresizingMask = wrap ? [.width] : []
        view.textContainer?.widthTracksTextView = wrap
        view.textContainer?.lineBreakMode = wrap ? .byCharWrapping : .byWordWrapping
        if wrap {
            view.setFrameSize(NSSize(width: scroll.contentSize.width, height: view.frame.height))
        } else {
            view.textContainer?.containerSize = view.maxSize
        }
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
