import AppKit
import ScreenshotCore
import SwiftUI

enum ScreenshotEditorPanelMode: Equatable {
    case none, beautify, ocr

    var inspectorRadius: CGFloat { self == .beautify ? DSRadius.popover : DSRadius.window }
}

extension View {
    func screenshotInspectorSurface(_ mode: ScreenshotEditorPanelMode) -> some View {
        let shape = DSRadius.shape(mode.inspectorRadius)
        return clipShape(shape)
            .background(mode == .beautify ? DSColor.Surface.glassInspectorWash : .clear, in: shape)
            .nativeGlassBackground(in: shape, followsLiquidGlassSetting: true)
    }
}

enum ScreenshotEditorReturnSource: Equatable {
    case standalone
    case selection
    case pin(wasBeautified: Bool)
}

enum ScreenshotEditorPanelAction: Equatable {
    case setPanel(ScreenshotEditorPanelMode)
    case dismissOCR
    case returnToSource
}

struct ScreenshotEditorReturnState: Equatable {
    let source: ScreenshotEditorReturnSource
    var hasEnteredAnnotationMode: Bool
    var hasOpenedBeautifyInSession: Bool

    init(source: ScreenshotEditorReturnSource, entryPanel: ScreenshotEditorPanelMode, initialPanel: ScreenshotEditorPanelMode) {
        self.source = source
        self.hasEnteredAnnotationMode = entryPanel == .none
        self.hasOpenedBeautifyInSession = initialPanel == .beautify
    }

    mutating func actionForToggleBeautify(currentPanel: ScreenshotEditorPanelMode,
                                          hasAnnotationEdits: Bool) -> ScreenshotEditorPanelAction {
        guard currentPanel == .beautify else {
            hasOpenedBeautifyInSession = true
            return .setPanel(.beautify)
        }
        switch source {
        case .selection:
            return .returnToSource
        case .pin(let wasBeautified) where !wasBeautified && !hasEnteredAnnotationMode && !hasAnnotationEdits:
            return .returnToSource
        case .pin, .standalone:
            return .setPanel(.none)
        }
    }

    mutating func actionForToggleOCR(currentPanel: ScreenshotEditorPanelMode, isBeautifyActive: Bool,
                                     hasAnnotationEdits: Bool) -> ScreenshotEditorPanelAction {
        guard currentPanel == .ocr else {
            return .setPanel(.ocr)
        }
        if isBeautifyActive && hasOpenedBeautifyInSession {
            return .dismissOCR
        }
        switch source {
        case .selection where !hasEnteredAnnotationMode:
            return .returnToSource
        case .pin where !hasEnteredAnnotationMode && !hasAnnotationEdits:
            return .returnToSource
        case .selection, .pin, .standalone:
            return .dismissOCR
        }
    }

    mutating func exitOCRForAnnotation() {
        hasEnteredAnnotationMode = true
    }
}

private struct ScreenshotEditorScrim: View {
    let beauty: ScreenshotBeautifySession

    var body: some View {
        DSColor.Overlay.screenshotScrimColor.opacity(beauty.isPresented || beauty.retainsSelectionScrim ? 1 : 0)
    }
}

// The editor draws its own full-frame background. Never put another scrim over its controls.
final class ScreenshotEditorScrimPanel: NSPanel {
    static let overlayLevel = NSWindow.Level.screenSaver

    static func companionFrames(displays: [CGRect], editor: CGRect) -> [CGRect] {
        displays.filter { $0 != editor }
    }

    init(frame: CGRect, beauty: ScreenshotBeautifySession) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = Self.overlayLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        let host = NSHostingView(rootView: ScreenshotEditorScrim(beauty: beauty))
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class ScreenshotEditorWindow: NSWindow, NSWindowDelegate {
    enum Action { case copy, save, pin, askAI }
    enum CloseReason { case dismiss, returnToSelection, pin }

    let id = UUID()
    private let canvas: ScreenshotAnnotationCanvasView
    private let beauty: ScreenshotBeautifySession
    private var companionScrims: [ScreenshotEditorScrimPanel] = []
    private let ocr = ScreenshotOCRSession()
    private var monitor: Any?
    private let onAction: (Action, CGImage, ScreenshotArtwork) -> Void
    private let onReturnToSelection: (@MainActor (ScreenshotArtwork) -> Void)?
    private let onClose: (UUID, CloseReason) -> Void
    private let initialAnnotations: [ScreenshotAnnotation]
    private var returnState: ScreenshotEditorReturnState
    private var closeReason: CloseReason = .dismiss
    private static let openEditors = NSHashTable<ScreenshotEditorWindow>.weakObjects()
    private var isClosed = false
    private var exporting = false

    init(image: CGImage, artwork: ScreenshotArtwork?, initialPanel: ScreenshotEditorPanelMode,
         scaleFactor: CGFloat = 1, entryPanel: ScreenshotEditorPanelMode? = nil,
         returnSource: ScreenshotEditorReturnSource = .standalone,
         defaultBeautifySettings: ScreenshotBeautifySettings = .init(),
         onBeautifySettingsChange: ((ScreenshotBeautifySettings) -> Void)? = nil,
         originScreenRect: CGRect? = nil, onReturnToSelection: (@MainActor (ScreenshotArtwork) -> Void)? = nil,
         onAction: @escaping (Action, CGImage, ScreenshotArtwork) -> Void,
         onClose: @escaping (UUID, CloseReason) -> Void) {
        let originScreen = originScreenRect.flatMap { rect in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }
        let screen = originScreen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let scale = scaleFactor.isFinite && scaleFactor > 0 ? scaleFactor : 1
        let viewport = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let source = artwork ?? ScreenshotArtwork(image: image, viewport: viewport, document: .init())
        let resolvedReturnSource: ScreenshotEditorReturnSource = onReturnToSelection != nil ? .selection : returnSource
        canvas = ScreenshotAnnotationCanvasView(artwork: source, inOverlay: false)
        beauty = ScreenshotBeautifySession(source: source, initialPanel: initialPanel,
                                           defaultBeautifySettings: defaultBeautifySettings, screen: screen,
                                           retainsSelectionScrim: resolvedReturnSource == .selection,
                                           onBeautifySettingsChange: onBeautifySettingsChange)
        initialAnnotations = source.document.annotations
        returnState = ScreenshotEditorReturnState(
            source: resolvedReturnSource,
            entryPanel: entryPanel ?? initialPanel,
            initialPanel: initialPanel
        )
        self.onReturnToSelection = onReturnToSelection
        self.onAction = onAction
        self.onClose = onClose
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        title = L10n.text("编辑标注")
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        acceptsMouseMovedEvents = true
        Self.openEditors.add(self)
        delegate = self
        let host = NSHostingView(rootView: ScreenshotEditorContent(
            canvas: canvas, beauty: beauty, ocr: ocr, originScreenRect: originScreenRect, screenFrame: frame,
            onBeautify: { [weak self] in self?.toggleBeautify() },
            onOCR: { [weak self] in self?.toggleOCR() },
            onExitOCRForAnnotation: { [weak self] in self?.exitOCRForAnnotation() },
            onExport: { [weak self] in self?.export($0) },
            onCancel: { [weak self] in self?.close() }
        ))
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        fitScreen(screen)
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(suspendOverlay(_:)),
                                               name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncOverlay(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(suspendOverlay(_:)),
                                                         name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if beauty.panelMode == .ocr { startOCR() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow, self.attachedSheet == nil, !self.canvas.isEditingText else { return event }
            if self.beauty.isReturning { return nil }
            if self.beauty.panelMode == .ocr {
                if event.keyCode == 53, !self.ocr.selectedBlockIndices.isEmpty {
                    self.ocr.clearSelection()
                    return nil
                }
                if event.keyCode == 36 || event.keyCode == 76 { return nil }
                if event.modifierFlags.contains(.command) {
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "c":
                        if self.ocr.preferredSelectedCopyText != nil {
                            self.ocr.copySelection()
                        } else {
                            self.ocr.copyAll()
                        }
                        return nil
                    case "a": self.ocr.selectAllDisplayedText(); return nil
                    default: break
                    }
                }
            } else if self.canvas.handleKey(event) { return nil }
            if event.keyCode == 53 { self.close(); return nil }
            if event.keyCode == 36 || event.keyCode == 76 { self.export(.copy); return nil }
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               event.charactersIgnoringModifiers?.lowercased() == "p" {
                self.export(.pin)
                return nil
            }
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
        host.rootView.screenFrame = frame
        host.rootView.safeInsets = EdgeInsets(top: frame.maxY - visible.maxY, leading: visible.minX - frame.minX,
                                              bottom: visible.minY - frame.minY, trailing: frame.maxX - visible.maxX)
        if self.frame != frame { setFrame(frame, display: false) }
        syncOverlay()
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        suspendOverlay()
        beauty.close()
        // Unmount before purging. An outstanding SwiftUI update can otherwise warm
        // a new gradient on behalf of a window that has already closed.
        contentView = nil
        Self.openEditors.remove(self)
        if Self.openEditors.allObjects.isEmpty {
            ScreenshotBackdropStore.shared.purge()
            PreviewGradients.purge()
        }
        ocr.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ScreenshotTooltipPresenter.shared.hide()
        onClose(id, closeReason)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        syncOverlay()
        beauty.refreshDesktop(screen: screen)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        syncOverlay()
        beauty.refreshDesktop(screen: screen)
    }

    func windowDidResignKey(_ notification: Notification) {
        suspendOverlay()
    }

    @objc private func syncOverlay(_ notification: Notification? = nil) {
        guard !isClosed, isKeyWindow, NSApp.isActive, let screen else {
            suspendOverlay()
            return
        }
        level = ScreenshotEditorScrimPanel.overlayLevel
        let global = beauty.panelMode == .beautify || beauty.isActive
        let frames = global ? ScreenshotEditorScrimPanel.companionFrames(
            displays: NSScreen.screens.map(\.frame), editor: screen.frame
        ) : []
        guard companionScrims.map(\.frame) != frames else { return }
        for panel in companionScrims { panel.orderOut(nil) }
        companionScrims = frames.map { ScreenshotEditorScrimPanel(frame: $0, beauty: beauty) }
        for panel in companionScrims { panel.orderFront(nil) }
    }

    @objc private func suspendOverlay(_ notification: Notification? = nil) {
        for panel in companionScrims { panel.orderOut(nil) }
        companionScrims.removeAll()
        level = .normal
    }

    private var currentArtwork: ScreenshotArtwork {
        var source = canvas.artwork
        source.beautify = beauty.settings
        return source
    }

    private func startOCR() {
        canvas.commitText()
        canvas.session.document.select(nil)
        canvas.needsDisplay = true
        ocr.recognize(canvas.artwork)
    }

    private var hasAnnotationEdits: Bool {
        canvas.session.document.annotations != initialAnnotations
    }

    private func toggleOCR() {
        guard !isClosed, !beauty.isReturning else { return }
        switch returnState.actionForToggleOCR(currentPanel: beauty.panelMode,
                                              isBeautifyActive: beauty.isActive,
                                              hasAnnotationEdits: hasAnnotationEdits) {
        case .setPanel(.ocr):
            startOCR()
            beauty.setPanel(.ocr)
        case .dismissOCR:
            ocr.dismiss()
            beauty.dismissOCR()
        case .returnToSource:
            ocr.dismiss()
            returnToSource()
        case .setPanel(let panel):
            ocr.dismiss()
            beauty.setPanel(panel)
            syncOverlay()
        }
    }

    private func exitOCRForAnnotation() {
        guard !isClosed, !beauty.isReturning, beauty.panelMode == .ocr else { return }
        ocr.dismiss()
        returnState.exitOCRForAnnotation()
        beauty.dismissOCR()
    }

    #if ASKY_UI_STRESS
    func stressToggleBeautify() { toggleBeautify() }
    var stressOCR: ScreenshotOCRSession { ocr }
    var stressCanvas: ScreenshotAnnotationCanvasView { canvas }
    var stressBeauty: ScreenshotBeautifySession { beauty }
    #endif

    private func toggleBeautify() {
        guard !isClosed, !beauty.isReturning else { return }
        canvas.commitText()
        if beauty.panelMode == .ocr { ocr.dismiss() }
        switch returnState.actionForToggleBeautify(currentPanel: beauty.panelMode,
                                                   hasAnnotationEdits: hasAnnotationEdits) {
        case .returnToSource:
            returnToSource()
        case .setPanel(let panel):
            beauty.setPanel(panel)
            syncOverlay()
        case .dismissOCR:
            beauty.dismissOCR()
        }
    }

    private func returnToSource() {
        beauty.isReturning = true
        ScreenshotTooltipPresenter.shared.hide()
        withAnimation(.easeInOut(duration: 0.22), completionCriteria: .removed) {
            beauty.isPresented = false
        } completion: { [weak self] in
            guard let self, !self.isClosed else { return }
            if let onReturnToSelection = self.onReturnToSelection {
                self.closeReason = .returnToSelection
                let artwork = self.currentArtwork
                // Let window dismissal yield activation while the overlay is still suspended.
                self.close()
                onReturnToSelection(artwork)
            } else {
                self.closeReason = .dismiss
                self.close()
            }
        }
    }

    private func export(_ action: Action) {
        guard !isClosed, !beauty.isReturning, !exporting else { return }
        exporting = true
        canvas.commitText()
        Task { [weak self, source = currentArtwork, screen] in
            let wallpaper = source.beautify.isActive
                ? await ScreenshotBackdropStore.shared.image(for: source.beautify.backdrop, screen: screen) : nil
            guard self?.isClosed == false, self?.beauty.isReturning == false else { return }
            let output = await Task.detached(priority: .userInitiated) {
                ScreenshotBeautifyRenderer.render(baseImage: source.image, annotations: source.document,
                                                    settings: source.beautify, backdropImage: wallpaper,
                                                    viewport: source.viewport)
            }.value
            guard let self, !self.isClosed, !self.beauty.isReturning else { return }
            self.exporting = false
            guard let output else {
                WindowRoomHUD.shared.show(L10n.text("截图合成失败"), kind: .error)
                return
            }
            // Let the source pin retire before the replacement is shown.
            if action == .pin { self.closeReason = .pin }
            if action != .save { self.close() }
            self.onAction(action, output, source)
        }
    }
}

extension ScreenshotBeautifySettings {
    fileprivate var previewSource: ScreenshotBackdropStyle? {
        // Warm the saved wallpaper while OCR is open, before the first Beautify click.
        guard backdrop.usesImage else { return nil }
        // Blur is applied by the preview, never baked into the decoded desktop image.
        if case .desktopWallpaper = backdrop { return .desktopWallpaper(blurred: false) }
        return backdrop
    }

    mutating func enableBeautify() {
        isEnabled = true
        if backdrop == .none { backdrop = .gradient(.aurora) }
    }
}

@MainActor @Observable
final class ScreenshotBeautifySession {
    private(set) var panelMode: ScreenshotEditorPanelMode
    // Slider changes belong to the stage. Keep toolbar and swatch dependencies
    // independent of padding, radius and shadow values.
    private(set) var isActive: Bool
    private(set) var backdrop: ScreenshotBackdropStyle
    var settings: ScreenshotBeautifySettings {
        didSet {
            if settings.isActive != oldValue.isActive { isActive = settings.isActive }
            if settings.backdrop != oldValue.backdrop {
                backdrop = settings.backdrop
                PreviewGradients.prepare(backdrop)
            }
            if settings.previewSource != oldValue.previewSource { updateWallpaper() }
            if settings.preferredStyle != oldValue.preferredStyle, onBeautifySettingsChange != nil {
                // AppModel serializes the entire preferences record to SQLite on each write.
                pendingSave?.cancel()
                pendingSave = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    self?.flushPreferences()
                }
            }
        }
    }
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var onBeautifySettingsChange: ((ScreenshotBeautifySettings) -> Void)?
    @ObservationIgnored private var screen: NSScreen?
    @ObservationIgnored private(set) var wallpaperLoad: Task<Void, Never>?
    private(set) var wallpaper: CGImage?
    private(set) var wallpaperFailed = false
    let retainsSelectionScrim: Bool
    var isPresented = false
    var isReturning = false
    private(set) var desktopRevision = 0
    let image: CGImage
    let store: ScreenshotBackdropStore

    init(source: ScreenshotArtwork, initialPanel: ScreenshotEditorPanelMode,
         defaultBeautifySettings: ScreenshotBeautifySettings = .init(), screen: NSScreen? = nil,
         retainsSelectionScrim: Bool = false,
         store: ScreenshotBackdropStore = .shared,
         onBeautifySettingsChange: ((ScreenshotBeautifySettings) -> Void)? = nil) {
        image = source.image
        self.store = store
        self.screen = screen
        self.retainsSelectionScrim = retainsSelectionScrim
        var initial = source.beautify.isEnabled ? source.beautify : defaultBeautifySettings.preferredStyle
        if initialPanel == .beautify { initial.enableBeautify() }
        panelMode = initialPanel
        settings = initial
        isActive = initial.isActive
        backdrop = initial.backdrop
        PreviewGradients.prepare(initial.backdrop)
        // Opening an old pin, even one with a missing file, must not replace the user's defaults.
        restoreMissingBackdrop()
        self.onBeautifySettingsChange = onBeautifySettingsChange
        updateWallpaper()
    }

    func close() {
        flushPreferences()
        wallpaperLoad?.cancel()
        wallpaperLoad = nil
        wallpaper = nil
    }

    func flushPreferences() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        onBeautifySettingsChange?(settings.preferredStyle)
    }

    func reset() {
        settings = ScreenshotBeautifySettings(isEnabled: true)
        // Reset also replaces the preference when an old pin already uses the defaults.
        pendingSave?.cancel()
        pendingSave = nil
        onBeautifySettingsChange?(settings.preferredStyle)
    }

    func setPanel(_ mode: ScreenshotEditorPanelMode) {
        if mode == .beautify {
            settings.enableBeautify()
        } else if mode == .none && panelMode == .beautify {
            settings.isEnabled = false
        }
        panelMode = mode
    }

    func dismissOCR() {
        guard panelMode == .ocr else { return }
        panelMode = settings.isActive ? .beautify : .none
    }

    func restoreMissingBackdrop() {
        switch settings.backdrop {
        case .customImage(let id) where !store.isAvailableCustomImage(id: id),
             .systemWallpaper(let id) where !store.isAvailableSystemWallpaper(path: id):
            settings.backdrop = .gradient(.aurora)
        default: break
        }
    }

    func refreshDesktop(screen: NSScreen?) {
        self.screen = screen
        if case .desktopWallpaper = settings.backdrop {
            desktopRevision += 1
            updateWallpaper()
        }
    }

    private func updateWallpaper() {
        wallpaperLoad?.cancel()
        wallpaperLoad = nil
        wallpaperFailed = false
        guard let style = settings.previewSource else { return }
        if let cached = store.cachedImage(for: style, screen: screen, preview: true) {
            wallpaper = cached
            return
        }
        // Retain the previous frame until the replacement is decoded, even across inspector changes.
        wallpaperLoad = Task { [weak self, screen, store] in
            guard !Task.isCancelled else { return }
            let image = await store.image(for: style, screen: screen, preview: true)
            guard let self, !Task.isCancelled else { return }
            self.wallpaper = image
            self.wallpaperFailed = image == nil
            self.wallpaperLoad = nil
        }
    }
}

private struct ScreenshotEditorContent: View {
    let canvas: ScreenshotAnnotationCanvasView
    let beauty: ScreenshotBeautifySession
    let ocr: ScreenshotOCRSession
    let originScreenRect: CGRect?
    var screenFrame: CGRect
    let onBeautify: () -> Void
    let onOCR: () -> Void
    let onExitOCRForAnnotation: () -> Void
    let onExport: (ScreenshotEditorWindow.Action) -> Void
    let onCancel: () -> Void
    var safeInsets = EdgeInsets()

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                // Leave the controls reachable on narrow displays with the sidebar open.
                ViewThatFits(in: .horizontal) {
                    tools
                    AskyScrollView(.horizontal) { tools.fixedSize() }
                        .frame(height: ScreenshotBarMetrics.toolbar.height)
                }
                .opacity(beauty.isPresented ? 1 : 0)
                .offset(y: beauty.isPresented ? 0 : -10)
                BeautifyStage(canvas: canvas, beauty: beauty, ocr: ocr, originScreenRect: originScreenRect, screenFrame: screenFrame)
                // Reserve the inspector height even for tools with no options.
                ScreenshotAnnotationInspector(session: canvas.session)
                    .nativeGlassBackground(in: ScreenshotBarMetrics.inspector.shape, followsLiquidGlassSetting: true)
                    .opacity(beauty.isPresented && beauty.panelMode != .ocr && canvas.session.showsInspector ? 1 : 0)
                    .offset(y: beauty.isPresented ? 0 : 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if beauty.panelMode != .none {
                VStack(spacing: 0) {
                    switch beauty.panelMode {
                    case .beautify: ScreenshotBeautifyInspector(beauty: beauty, canvas: canvas)
                    case .ocr: ScreenshotOCRInspector(ocr: ocr)
                    case .none: EmptyView()
                    }
                }
                .frame(width: 312)
                .frame(maxHeight: .infinity)
                .screenshotInspectorSurface(beauty.panelMode)
                .offset(x: beauty.isPresented ? 0 : 340)
                .opacity(beauty.isPresented ? 1 : 0)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: beauty.panelMode)
        .padding(DSSpacing.lg)
        .padding(safeInsets)
        // Keep the full-screen scrim outside the workspace clip, including the menu bar seam.
        .clipShape(DSRadius.shape(DSRadius.window))
        .background(ScreenshotEditorScrim(beauty: beauty))
        .allowsHitTesting(!beauty.isReturning)
        .onAppear {
            guard !beauty.isReturning else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                beauty.isPresented = true
            }
        }
        .onChange(of: beauty.store.ids) { beauty.restoreMissingBackdrop() }
    }

    private var tools: some View {
        ScreenshotAnnotationToolbar(
            session: canvas.session,
            isBeautifyActive: beauty.isActive,
            isOCRActive: beauty.panelMode == .ocr,
            onBeautify: onBeautify,
            onOCR: onOCR,
            onExitOCRForAnnotation: onExitOCRForAnnotation,
            onPin: { onExport(.pin) },
            onAskAI: { onExport(.askAI) },
            onSave: { onExport(.save) },
            onCancel: onCancel,
            onCopy: { onExport(.copy) }
        )
        .nativeGlassBackground(in: ScreenshotBarMetrics.toolbar.shape, followsLiquidGlassSetting: true)
    }
}

/// Map the selection to the actual image inside the stage, excluding padding and backdrop.
struct BeautifyStageTransitionMetrics {
    let offset: CGSize
    let scale: CGFloat

    init(originScreenRect: CGRect?, screenFrame: CGRect, imageFrame: CGRect) {
        guard let origin = originScreenRect, !origin.isEmpty, !screenFrame.isEmpty, !imageFrame.isEmpty,
              !origin.isInfinite, !screenFrame.isInfinite, !imageFrame.isInfinite else {
            offset = .zero
            scale = 1
            return
        }
        offset = CGSize(width: origin.midX - screenFrame.minX - imageFrame.midX,
                        height: screenFrame.maxY - origin.midY - imageFrame.midY)
        scale = min(origin.width / imageFrame.width, origin.height / imageFrame.height)
    }
}

struct BeautifyStage: View {
    let canvas: ScreenshotAnnotationCanvasView
    let beauty: ScreenshotBeautifySession
    let ocr: ScreenshotOCRSession
    let originScreenRect: CGRect?
    let screenFrame: CGRect

    var body: some View {
        let settings = beauty.settings
        let layout = ScreenshotBeautifyLayout(image: beauty.image, settings: settings)
        GeometryReader { proxy in
            let scale = max(0, min(proxy.size.width / layout.canvas.width, proxy.size.height / layout.canvas.height))
            let stage = proxy.frame(in: .global)
            let imageFrame = CGRect(
                x: stage.midX + (layout.frame.minX - layout.canvas.midX) * scale,
                y: stage.midY + (layout.canvas.midY - layout.frame.maxY) * scale,
                width: layout.frame.width * scale, height: layout.frame.height * scale
            )
            let collapsed = BeautifyStageTransitionMetrics(originScreenRect: originScreenRect, screenFrame: screenFrame,
                                                           imageFrame: imageFrame)
            let anchor = UnitPoint(x: layout.frame.midX / layout.canvas.width,
                                   y: 1 - layout.frame.midY / layout.canvas.height)
            BeautifyPreview(layout: layout, scale: scale, settings: settings,
                            source: beauty.image, wallpaper: beauty.wallpaper, wallpaperFailed: beauty.wallpaperFailed,
                            decorationOpacity: beauty.isPresented ? 1 : 0) {
                EditorCanvas(canvas: canvas)
                    .allowsHitTesting(beauty.panelMode != .ocr)
                    .overlay {
                        if beauty.panelMode == .ocr {
                            ScreenshotOCROverlayView(ocr: ocr)
                                .opacity(beauty.isPresented ? 1 : 0)
                        }
                    }
            }
            .overlay {
                if !settings.isActive {
                    Rectangle().strokeBorder(DSColor.Border.glassRim, lineWidth: DSBorderWidth.hairline)
                        .opacity(beauty.isPresented ? 1 : 0).allowsHitTesting(false)
                }
            }
            .dsElevation(settings.isActive || !beauty.isPresented ? .none : .menu)
            .scaleEffect(beauty.isPresented ? 1 : collapsed.scale, anchor: anchor)
            .offset(beauty.isPresented ? .zero : collapsed.offset)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
    }
}

@MainActor
enum PreviewGradients {
    @Observable fileprivate final class Entry {
        var image: CGImage?
        @ObservationIgnored var task: Task<Void, Never>?
    }

    private static var entries: [ScreenshotBackdropStyle: Entry] = [:]

    #if ASKY_UI_STRESS
    static var entryCount: Int { entries.count }
    #endif

    static func purge() {
        for entry in entries.values { entry.task?.cancel() }
        entries.removeAll()
    }

    // Warm the saved preset while the annotation tools are visible. Even a cold
    // selection must never rasterize a 1024px artistic wallpaper in View.body.
    static func prepare(_ style: ScreenshotBackdropStyle) {
        let side: Int
        switch style {
        case .gradient: side = 512
        case .artisticWallpaper: side = 1024
        default: return
        }
        guard entries[style] == nil else { return }
        let entry = Entry()
        entries[style] = entry
        entry.task = Task { [weak entry] in
            guard !Task.isCancelled else { return }
            let image = await Task.detached(priority: .userInitiated) {
                render(style, side: side)
            }.value
            guard !Task.isCancelled else { return }
            entry?.image = image
            entry?.task = nil
        }
    }

    static func image(_ style: ScreenshotBackdropStyle) -> CGImage? {
        prepare(style)
        return entries[style]?.image
    }

    private nonisolated static func render(_ style: ScreenshotBackdropStyle, side: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        switch style {
        case .gradient(let preset):
            ScreenshotBeautifyRenderer.drawGradient(preset.colors, in: context, rect: rect)
        case .artisticWallpaper(let preset):
            ScreenshotBeautifyRenderer.drawArtisticWallpaper(preset, in: context, rect: rect)
        default: return nil
        }
        return context.makeImage()
    }
}

/// Convert the renderer’s bottom-left pixel coordinates to top-leading SwiftUI points.
/// Keep the editable view at the content size so AppKit hit testing follows the image.
struct BeautifyPreview<Content: View>: View {
    let layout: ScreenshotBeautifyLayout
    let scale: CGFloat
    let settings: ScreenshotBeautifySettings
    let source: CGImage
    var wallpaper: CGImage?
    var wallpaperFailed = false
    var decorationOpacity: CGFloat = 1
    @ViewBuilder let content: () -> Content

    private var width: CGFloat { layout.canvas.width * scale }
    private var height: CGFloat { layout.canvas.height * scale }

    var body: some View {
        #if ASKY_UI_STRESS
        let _ = UIBodyCounts.previews += 1
        #endif
        let radii = layout.cornerRadii
        let radiusScale = scale * decorationOpacity
        let clipShape = UnevenRoundedRectangle(
            topLeadingRadius: radii.topLeft * radiusScale, bottomLeadingRadius: radii.bottomLeft * radiusScale,
            bottomTrailingRadius: radii.bottomRight * radiusScale, topTrailingRadius: radii.topRight * radiusScale,
            style: .circular
        )
        let offset = CGSize(width: layout.frame.minX * scale, height: (layout.canvas.height - layout.frame.maxY) * scale)
        ZStack(alignment: .topLeading) {
            if settings.isActive {
                backdrop
                    .frame(width: width, height: height)
                    .opacity(decorationOpacity)
                    .allowsHitTesting(false)
                if settings.shadowIntensity > 0 {
                    shadow(clipShape, offset: offset)
                        .frame(width: width, height: height)
                        .clipped()
                        .opacity(decorationOpacity)
                        .allowsHitTesting(false)
                }
            }
            content()
                .frame(width: layout.frame.width * scale, height: layout.frame.height * scale)
                .clipShape(clipShape)
                .offset(offset)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func shadow(_ shape: UnevenRoundedRectangle, offset: CGSize) -> some View {
        let strength = min(1, max(0, settings.shadowIntensity))
        let blur = min(80, max(0, settings.shadowBlur))
        let ambient = min(24, max(2, blur * 14 / 34))
        let contact = min(6, max(1, blur * 3 / 34))
        let rect = CGRect(x: offset.width, y: offset.height, width: layout.frame.width * scale,
                          height: layout.frame.height * scale)
        return Canvas { context, _ in
            // Guaranteed opaque screenshots cast exactly the clipped path. Keep
            // native alpha for snapped windows and pasted images with cutouts.
            let opaque = source.alphaInfo == .none || source.alphaInfo == .noneSkipFirst || source.alphaInfo == .noneSkipLast
            let image = opaque ? nil : context.resolve(Image(decorative: source, scale: 1))
            let path = shape.path(in: rect)
            for (y, radius, opacity) in [(ambient, blur, 0.50), (contact, blur * 0.24, 0.29)] {
                var pass = context
                pass.addFilter(.shadow(color: DSColor.Overlay.screenshotShade.opacity(strength * opacity), radius: radius * scale * layout.renderScale * 0.5,
                                       y: y * scale * layout.renderScale, options: .shadowOnly))
                if let image {
                    pass.drawLayer { layer in
                        layer.clip(to: path)
                        layer.draw(image, in: rect)
                    }
                } else {
                    pass.fill(path, with: .color(DSColor.Overlay.screenshotShade))
                }
            }
        }
    }

    @ViewBuilder private var backdrop: some View {
        switch settings.backdrop {
        case .none: EmptyView()
        case .solid(let color): Color(cgColor: color.cgColor)
        case .gradient(let preset): gradient(preset)
        case .grid(let dark):
            Canvas { context, size in
                let base = ScreenshotRGBColor(hex: dark ? 0x1c1e24 : 0xf4f5f8)
                let dot = ScreenshotRGBColor(hex: dark ? 0x484b55 : 0xc5c9d3)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: base.cgColor)))
                var dots = Path()
                let step = max(20 * scale, max(size.width, size.height) / 100, 1)
                let radius = step / 20
                for y in stride(from: step / 2, to: size.height, by: step) {
                    for x in stride(from: step / 2, to: size.width, by: step) {
                        dots.addEllipse(in: CGRect(x: x - radius, y: size.height - y - radius,
                                                   width: 2 * radius, height: 2 * radius))
                    }
                }
                context.fill(dots, with: .color(Color(cgColor: dot.cgColor)))
            }
        case .artisticWallpaper(let preset):
            if let image = PreviewGradients.image(.artisticWallpaper(preset)) {
                let blur = min(30, max(0, settings.wallpaperBlur))
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
                    .blur(radius: blur * scale, opaque: true)
                    .clipped()
            } else {
                gradient(.aurora)
            }
        case .desktopWallpaper, .bundledWallpaper, .systemWallpaper, .customImage:
            if let wallpaper {
                let blur = settings.backdrop == .desktopWallpaper(blurred: true) && settings.wallpaperBlur == 0
                    ? 18 : min(30, max(0, settings.wallpaperBlur))
                Image(decorative: wallpaper, scale: 1)
                    .resizable().scaledToFill()
                    .frame(width: width, height: height)
                    .blur(radius: blur * scale, opaque: true)
                    .clipped()
            } else if wallpaperFailed {
                gradient(.aurora)
            }
        }
    }

    @ViewBuilder private func gradient(_ preset: ScreenshotGradientPreset) -> some View {
        if let image = PreviewGradients.image(.gradient(preset)) {
            Image(decorative: image, scale: 1).resizable()
        } else {
            // Never expose an empty canvas during the first asynchronous load.
            Canvas(opaque: true, rendersAsynchronously: true) { context, size in
                context.withCGContext { ctx in
                    ctx.translateBy(x: 0, y: size.height)
                    ctx.scaleBy(x: 1, y: -1)
                    ScreenshotBeautifyRenderer.drawGradient(preset.colors, in: ctx, rect: CGRect(origin: .zero, size: size))
                }
            }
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
