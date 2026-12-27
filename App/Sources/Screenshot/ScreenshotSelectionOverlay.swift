import AppKit
import CoreGraphics
import CoreText
import ScreenshotCore
import SwiftUI
import Theme
import ToolService

enum ScreenshotOverlayMode: Equatable, Sendable {
    case standard
    case ocrOnly
    case pinOnly
    case scrollOnly
}

enum ScreenshotOverlayOutcome {
    case cancel
    case copyDefault(CGImage, label: String?, artwork: ScreenshotArtwork?)
    case save(CGImage, label: String?, artwork: ScreenshotArtwork?)
    case pin(CGImage, screenRect: CGRect, label: String?, artwork: ScreenshotArtwork?)
    case ocr(CGImage, screenRect: CGRect, label: String?)
    case askAI(CGImage, label: String?)
    case scroll(displayID: CGDirectDisplayID, screenRect: CGRect, screenFrame: CGRect, scaleFactor: CGFloat, targetPID: pid_t?, label: String?)
    case copyColor(SampledRGB)
}

extension ScreenshotArtwork {
    // A shadowless window capture replaces only the pixels. Vectors stay in display-local points.
    func forEditor(_ panel: ScreenshotEditorPanelMode, settings: ScreenshotBeautifySettings, cleanImage: CGImage? = nil) -> ScreenshotArtwork {
        var editorSettings = settings
        if panel == .beautify { editorSettings.enableBeautify() }
        return ScreenshotArtwork(image: cleanImage ?? image, viewport: viewport, document: document, beautify: editorSettings)
    }

    var selectionSettings: ScreenshotBeautifySettings {
        beautify.preferredStyle
    }
}

/// Manages one borderless frozen capture panel per connected display so selection,
/// smart window snapping, pixel loupe, and floating action bar work seamlessly across monitors.
@MainActor
final class ScreenshotSelectionOverlaySession {
    static let scrimOpacity: CGFloat = 0.42
    private static var activeSessionCount = 0
    private static var visibleOverlaySessionCount = 0

    /// True while a full-screen screenshot selection overlay is visibly covering the screen.
    /// Transient overlays check this so presenting or clicking the capture UI does not dismiss them.
    static var isOverlayVisible: Bool { visibleOverlaySessionCount > 0 }

    private var panels: [ScreenshotOverlayPanel] = []
    private var canvasViews: [CGDirectDisplayID: ScreenshotOverlayCanvasView] = [:]
    private var toolbarPanel: SurfacePanel?
    private var inspectorPanel: SurfacePanel?
    private weak var previousKeyWindow: NSWindow?
    private struct InspectorLayout: Equatable {
        let tool: ScreenshotAnnotationTool?
        let brush: Bool
    }
    private var inspectorLayout: InspectorLayout?
    private var annotationCanvas: ScreenshotAnnotationCanvasView?
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var selectionScaleFactor: CGFloat {
        frames.first { $0.displayID == activeDisplayID }?.scaleFactor ?? 1
    }
    private var activeDisplayID: CGDirectDisplayID?
    private var activeSelection: CGRect?
    private var selectedWindowCandidate: ScreenshotWindowCandidate?
    private var isPresented = false
    private var isCompleted = false
    private var isSuspendedForEditor = false
    private var editorReturnDeadline: ContinuousClock.Instant?
    private var preEditorPID: pid_t?
    private var savedBeautifySettings: ScreenshotBeautifySettings
    private let onBeautifySettingsChange: ((ScreenshotBeautifySettings) -> Void)?
    // Freeze the shadowless window at snap time, before drawing or opening either inspector.
    private var snappedWindow: Task<CGImage?, Never>?
    private var pendingCapture: Task<Void, Never>?

    private let frames: [CapturedDisplayFrame]
    private let mode: ScreenshotOverlayMode
    private let colorFormat: ScreenColorFormat
    private let includeWindowShadow: Bool
    private let includeCursor: Bool
    private let makeToolbarPanel: @MainActor () -> SurfacePanel
    private let makePanel: @MainActor (CGRect) -> ScreenshotOverlayPanel
    private let onEnterEditor: @MainActor (ScreenshotEditorPanelMode, CGRect, String?, ScreenshotArtwork) -> Void
    private let onComplete: @MainActor (ScreenshotOverlayOutcome) -> Void

    init(
        frames: [CapturedDisplayFrame],
        mode: ScreenshotOverlayMode,
        colorFormat: ScreenColorFormat,
        includeWindowShadow: Bool,
        includeCursor: Bool,
        defaultBeautifySettings: ScreenshotBeautifySettings = .init(),
        makePanel: @escaping @MainActor (CGRect) -> ScreenshotOverlayPanel = ScreenshotOverlayPanel.init(contentRect:),
        makeToolbarPanel: @escaping @MainActor () -> SurfacePanel = SurfacePanel.init,
        onBeautifySettingsChange: ((ScreenshotBeautifySettings) -> Void)? = nil,
        onEnterEditor: @escaping @MainActor (ScreenshotEditorPanelMode, CGRect, String?, ScreenshotArtwork) -> Void,
        onComplete: @escaping @MainActor (ScreenshotOverlayOutcome) -> Void
    ) {
        self.frames = frames
        self.mode = mode
        self.colorFormat = colorFormat
        self.includeWindowShadow = includeWindowShadow
        self.includeCursor = includeCursor
        savedBeautifySettings = defaultBeautifySettings.preferredStyle
        self.makePanel = makePanel
        self.makeToolbarPanel = makeToolbarPanel
        self.onBeautifySettingsChange = onBeautifySettingsChange
        self.onEnterEditor = onEnterEditor
        self.onComplete = onComplete
    }

    isolated deinit {
        dismiss(restoreFocus: false)
    }

    var windowIDs: Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        for panel in panels where panel.windowNumber > 0 {
            ids.insert(CGWindowID(panel.windowNumber))
        }
        if let number = toolbarPanel?.windowNumber, number > 0 {
            ids.insert(CGWindowID(number))
        }
        if let number = inspectorPanel?.windowNumber, number > 0 {
            ids.insert(CGWindowID(number))
        }
        return ids
    }

    func present() {
        guard !isPresented, !isCompleted else { return }
        if let currentKey = NSApp.keyWindow, !(currentKey is ScreenshotOverlayPanel) {
            previousKeyWindow = currentKey
        }
        isPresented = true
        Self.activeSessionCount += 1
        Self.visibleOverlaySessionCount += 1
        let pointer = NSEvent.mouseLocation

        for frame in frames {
            let panel = makePanel(frame.screenFrame)
            let canvas = ScreenshotOverlayCanvasView(
                frame: CGRect(origin: .zero, size: frame.screenFrame.size),
                displayFrame: frame,
                mode: mode,
                colorFormat: colorFormat
            )
            canvas.onHoverChanged = { [weak self] displayID in
                self?.clearHoverOnOtherDisplays(except: displayID)
            }
            canvas.isPointerOverToolbar = { [weak self] in
                guard let self, let toolbarPanel, toolbarPanel.isVisible else { return false }
                // A queued canvas event can predate entry into the floating panel.
                let inspector = inspectorPanel.flatMap { $0.isVisible ? $0.frame : nil }
                return Self.toolbarContains(NSEvent.mouseLocation, toolbar: toolbarPanel.frame, inspector: inspector)
            }
            canvas.onSelectionChanged = { [weak self] displayID, rectInScreen, windowCandidate, isDragging in
                self?.handleSelectionChanged(
                    displayID: displayID,
                    rectInScreen: rectInScreen,
                    windowCandidate: windowCandidate,
                    isDragging: isDragging
                )
            }
            canvas.onConfirmDefault = { [weak self] in
                self?.confirmDefault()
            }
            canvas.onCancel = { [weak self, weak panel] in
                if let self {
                    self.finish(.cancel)
                } else {
                    panel?.orderOut(nil)
                    panel?.close()
                }
            }
            canvas.onCopyColor = { [weak self] sampled in
                self?.finish(.copyColor(sampled))
            }
            // Layer contents of the canvas itself are redrawn for the scrim. Keep
            // the frozen desktop in a sibling layer below that transparent view.
            let backing = NSView(frame: canvas.frame)
            backing.wantsLayer = true
            let desktop = CALayer()
            desktop.frame = backing.bounds
            desktop.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            desktop.contentsGravity = .resize
            desktop.contents = frame.image
            backing.layer?.addSublayer(desktop)
            canvas.autoresizingMask = [.width, .height]
            backing.addSubview(canvas)
            panel.contentView = backing
            panel.orderFrontRegardless()
            panels.append(panel)
            canvasViews[frame.displayID] = canvas

            if frame.screenFrame.contains(pointer) {
                panel.makeKey()
                canvas.updatePointerFromGlobal(pointer)
            }
        }

        if panels.first(where: \.isKeyWindow) == nil {
            panels.first?.makeKey()
        }
        NSCursor.crosshair.set()
        installKeyMonitor()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            self?.cancelAfterFocusLoss()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let notifications: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didResignActiveNotification),
            (.default, NSApplication.didChangeScreenParametersNotification),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (workspace, NSWorkspace.didActivateApplicationNotification)
        ]
        for (center, name) in notifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSWorkspace.didActivateApplicationNotification {
                        if pid == ProcessInfo.processInfo.processIdentifier { return }
                        if self.isReturningFromEditor, pid == nil || self.preEditorPID == nil || pid == self.preEditorPID { return }
                    } else if name == NSApplication.didResignActiveNotification, self.isReturningFromEditor {
                        return
                    }
                    self.cancelAfterFocusLoss()
                }
            }
            observers.append((center, token))
        }
    }

    private var isReturningFromEditor: Bool {
        guard let editorReturnDeadline else { return false }
        return .now < editorReturnDeadline
    }

    private func cancelAfterFocusLoss() {
        guard isPresented, !isSuspendedForEditor else { return }
        previousKeyWindow = nil
        finish(.cancel)
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        globalKeyMonitor = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func suspendForEditor() {
        guard isPresented, !isSuspendedForEditor else { return }
        editorReturnDeadline = nil
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        preEditorPID = pid == ProcessInfo.processInfo.processIdentifier ? nil : pid
        isSuspendedForEditor = true
        Self.visibleOverlaySessionCount = max(0, Self.visibleOverlaySessionCount - 1)
        removeKeyMonitor()
        ScreenshotTooltipPresenter.shared.hide()
        toolbarPanel?.orderOut(nil)
        inspectorPanel?.orderOut(nil)
        annotationCanvas?.isHidden = true
        for canvas in canvasViews.values { canvas.deactivate() }
        for panel in panels { panel.orderOut(nil) }
        // This session still owns its panels and remains counted until dismissal.
        NSCursor.arrow.set()
    }

    func resumeFromEditor(with artwork: ScreenshotArtwork) {
        guard isSuspendedForEditor, !isCompleted, let displayID = activeDisplayID,
              let selection = activeSelection, let canvas = annotationCanvas else { return }
        // The regular editor can yield activation after close() returns. Only
        // suppress that focus handoff, never Escape, Space or display changes.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(450))
        editorReturnDeadline = deadline
        isSuspendedForEditor = false
        Self.visibleOverlaySessionCount += 1
        if savedBeautifySettings != artwork.selectionSettings {
            savedBeautifySettings = artwork.selectionSettings
            onBeautifySettingsChange?(savedBeautifySettings)
        }
        canvas.session.document = artwork.document
        canvas.session.changed()
        canvas.isHidden = false
        for view in canvasViews.values { view.reactivate() }
        for panel in panels {
            panel.displayIfNeeded()
            panel.orderFrontRegardless()
        }
        installKeyMonitor()
        canvasViews[displayID]?.window?.makeKey()
        presentToolbar(for: selection, onDisplayID: displayID)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPresented, !self.isSuspendedForEditor,
                  self.editorReturnDeadline == deadline, self.activeDisplayID == displayID else { return }
            self.canvasViews[displayID]?.window?.makeKey()
        }
    }

    func dismiss(restoreFocus: Bool = true) {
        snappedWindow?.cancel()
        snappedWindow = nil
        pendingCapture?.cancel()
        pendingCapture = nil
        removeKeyMonitor()
        guard isPresented else { return }
        let wasSuspended = isSuspendedForEditor
        let focusTarget = restoreFocus ? previousKeyWindow : nil
        previousKeyWindow = nil
        isPresented = false
        isCompleted = true
        isSuspendedForEditor = false
        for canvas in canvasViews.values {
            canvas.deactivate()
        }
        ScreenshotTooltipPresenter.shared.hide()
        toolbarPanel?.orderOut(nil)
        toolbarPanel?.close()
        toolbarPanel = nil
        inspectorPanel?.orderOut(nil)
        inspectorPanel?.close()
        inspectorPanel = nil
        annotationCanvas?.removeFromSuperview()
        annotationCanvas = nil
        for panel in panels {
            panel.discardCursorRects()
            panel.orderOut(nil)
            panel.close()
            panel.contentView = nil
        }
        panels.removeAll()
        canvasViews.removeAll()
        if let focusTarget, focusTarget.isVisible {
            focusTarget.makeKey()
        }
        if !wasSuspended {
            Self.visibleOverlaySessionCount = max(0, Self.visibleOverlaySessionCount - 1)
        }
        Self.activeSessionCount = max(0, Self.activeSessionCount - 1)
        restoreStandardCursor()
    }

    private func restoreStandardCursor() {
        guard Self.activeSessionCount == 0 else { return }
        NSCursor.arrow.set()
        for window in NSApp.windows where window.isVisible {
            if let contentView = window.contentView {
                window.invalidateCursorRects(for: contentView)
            }
            window.resetCursorRects()
        }
        // Defend against a trailing AppKit cursor-update event dispatched at the end of the orderOut tick.
        DispatchQueue.main.async {
            guard Self.activeSessionCount == 0 else { return }
            NSCursor.arrow.set()
        }
    }

    private func finish(_ outcome: ScreenshotOverlayOutcome) {
        guard !isCompleted else { return }
        let shouldRestoreFocus: Bool
        switch outcome {
        case .askAI:
            shouldRestoreFocus = false
        default:
            shouldRestoreFocus = true
        }
        dismiss(restoreFocus: shouldRestoreFocus)
        onComplete(outcome)
    }

    private func clearHoverOnOtherDisplays(except activeID: CGDirectDisplayID) {
        for (id, canvas) in canvasViews where id != activeID {
            canvas.clearTransientHover()
        }
    }

    private func handleSelectionChanged(
        displayID: CGDirectDisplayID,
        rectInScreen: CGRect?,
        windowCandidate: ScreenshotWindowCandidate?,
        isDragging: Bool
    ) {
        snappedWindow?.cancel()
        snappedWindow = nil
        pendingCapture?.cancel()
        pendingCapture = nil
        for (id, canvas) in canvasViews where id != displayID {
            canvas.clearSelection()
        }
        if displayID != activeDisplayID || rectInScreen == nil {
            annotationCanvas?.removeFromSuperview()
            annotationCanvas = nil
        }
        activeDisplayID = rectInScreen != nil ? displayID : nil
        activeSelection = rectInScreen
        selectedWindowCandidate = windowCandidate

        if isDragging || rectInScreen == nil {
            toolbarPanel?.orderOut(nil)
            inspectorPanel?.orderOut(nil)
            annotationCanvas?.isHidden = true
            return
        }

        guard let rectInScreen else { return }
        if let windowCandidate, ScreenshotCropGeometry.canCaptureWindow(windowCandidate, selection: rectInScreen) {
            snappedWindow = Task { [includeCursor] in
                try? await ScreenshotCaptureEngine.captureWindow(windowID: windowCandidate.windowID,
                                                                 includeShadow: false, includeCursor: includeCursor)
            }
        }
        switch mode {
        case .ocrOnly:
            performAction(.ocr)
        case .pinOnly:
            performAction(.pin)
        case .scrollOnly:
            performAction(.scroll)
        case .standard:
            presentToolbar(for: rectInScreen, onDisplayID: displayID)
        }
    }

    private func presentToolbar(for selectionInScreen: CGRect, onDisplayID displayID: CGDirectDisplayID) {
        guard let displayFrame = frames.first(where: { $0.displayID == displayID }) else { return }
        guard let parent = canvasViews[displayID],
              let crop = ScreenshotImageEncoder.crop(displayFrame.image, selectionInScreen: selectionInScreen,
                                                     screenFrame: displayFrame.screenFrame) else { return }
        // Use the same pixel edges as CGImage.cropping even for fractional window frames.
        let scaleX = CGFloat(displayFrame.image.width) / displayFrame.screenFrame.width
        let scaleY = CGFloat(displayFrame.image.height) / displayFrame.screenFrame.height
        let left = floor((selectionInScreen.minX - displayFrame.screenFrame.minX) * scaleX)
        let top = floor((displayFrame.screenFrame.maxY - selectionInScreen.maxY) * scaleY)
        let viewport = CGRect(x: left / scaleX, y: (CGFloat(displayFrame.image.height - crop.height) - top) / scaleY,
                              width: CGFloat(crop.width) / scaleX, height: CGFloat(crop.height) / scaleY)
        let canvas: ScreenshotAnnotationCanvasView
        if let existing = annotationCanvas {
            canvas = existing
            canvas.recrop(image: crop, viewport: viewport)
        } else {
            let source = ScreenshotArtwork(image: crop, viewport: viewport, document: .init())
            canvas = ScreenshotAnnotationCanvasView(artwork: source, inOverlay: true)
            annotationCanvas = canvas
            parent.addSubview(canvas)
            parent.annotations = canvas
            canvas.session.onChange = { [weak self, weak parent] in
                parent?.needsDisplay = true
                self?.presentInspector()
            }
        }
        canvas.frame = viewport
        canvas.isHidden = false
        let toolbarContent = ScreenshotAnnotationToolbar(
            session: canvas.session,
            onScroll: { [weak self] in self?.performAction(.scroll) },
            onBeautify: { [weak self] in self?.performAction(.beautify) },
            onOCR: { [weak self] in self?.performAction(.ocr) },
            onPin: { [weak self] in self?.performAction(.pin) },
            onAskAI: { [weak self] in self?.performAction(.askAI) },
            onSave: { [weak self] in self?.performAction(.save) },
            onCancel: { [weak self] in self?.finish(.cancel) },
            onCopy: { [weak self] in self?.performAction(.copy) }
        )
        .windowSurfaceBackground(in: Capsule())

        let panel: SurfacePanel
        if let existing = toolbarPanel {
            panel = existing
        } else {
            let created = makeToolbarPanel()
            created.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            created.locksKeyAppearance = true
            panel = created
            toolbarPanel = created
        }

        let probe = NSHostingView(rootView: toolbarContent)
        probe.layoutSubtreeIfNeeded()
        let fitting = probe.fittingSize
        let size = CGSize(width: max(240, ceil(fitting.width)), height: max(46, ceil(fitting.height)))
        let origin = ScreenshotCropGeometry.toolbarOrigin(
            for: selectionInScreen,
            toolbarSize: size,
            within: displayFrame.screenFrame
        )
        panel.setSurface(toolbarContent, size: size, cornerRadius: size.height / 2, circular: true, glass: true)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        inspectorLayout = nil
        presentInspector()
    }

    static func toolbarContains(_ point: CGPoint, toolbar: CGRect, inspector: CGRect?) -> Bool {
        // Include the glass edges, button spacing and dividers, even where no control is hit.
        func covers(_ frame: CGRect) -> Bool {
            (frame.minX...frame.maxX).contains(point.x) && (frame.minY...frame.maxY).contains(point.y)
        }
        if covers(toolbar) { return true }
        guard let inspector else { return false }
        if covers(inspector) { return true }
        // Bridge only the shared width of the two rows, whichever is above the other.
        return point.x >= max(toolbar.minX, inspector.minX) && point.x <= min(toolbar.maxX, inspector.maxX)
            && covers(toolbar.union(inspector))
    }

    private func presentInspector() {
        guard let session = annotationCanvas?.session, session.showsInspector,
              let toolbar = toolbarPanel, toolbar.isVisible,
              let display = frames.first(where: { $0.displayID == activeDisplayID }) else {
            inspectorPanel?.orderOut(nil)
            return
        }
        let layout = InspectorLayout(tool: session.editingTool, brush: session.style.brush)
        // Observation updates values in place. Re-measure only when controls change.
        if inspectorPanel?.isVisible == true, inspectorLayout == layout { return }
        inspectorLayout = layout
        let view = ScreenshotAnnotationInspector(session: session)
            .windowSurfaceBackground(in: Capsule())
        let probe = NSHostingView(rootView: view)
        probe.layoutSubtreeIfNeeded()
        let size = probe.fittingSize
        let panel = inspectorPanel ?? SurfacePanel()
        if inspectorPanel == nil {
            panel.level = toolbar.level
            panel.collectionBehavior = toolbar.collectionBehavior
            panel.locksKeyAppearance = true
            panel.animationBehavior = .none
            inspectorPanel = panel
        }
        let bar = toolbar.frame
        let screen = display.screenFrame
        let below = bar.minY - size.height - 6
        let above = bar.maxY + 6
        let preferBelow = bar.maxY <= (activeSelection?.minY ?? 0)
        let placeBelow = below >= screen.minY + 6 && (preferBelow || above + size.height > screen.maxY - 6)
        let x = min(max(screen.minX + 6, bar.minX), screen.maxX - size.width - 6)
        if !panel.isVisible || panel.frame.size != size {
            panel.setSurface(view, size: size, cornerRadius: size.height / 2, circular: true, glass: true)
        }
        panel.setFrameOrigin(CGPoint(x: x, y: placeBelow ? below : above))
        panel.orderFrontRegardless()
    }

    private enum ToolbarAction {
        case copy, save, pin, beautify, ocr, askAI, scroll
    }

    private func confirmDefault() {
        switch mode {
        case .standard: performAction(.copy)
        case .ocrOnly: performAction(.ocr)
        case .pinOnly: performAction(.pin)
        case .scrollOnly: performAction(.scroll)
        }
    }

    private func performAction(_ action: ToolbarAction) {
        guard !isCompleted, !isSuspendedForEditor, pendingCapture == nil,
              let displayID = activeDisplayID,
              let rectInScreen = activeSelection,
              let displayFrame = frames.first(where: { $0.displayID == displayID }) else {
            return
        }
        let candidate = selectedWindowCandidate
        annotationCanvas?.commitText()
        let label = candidate.flatMap { $0.frame == rectInScreen && !$0.ownerName.isEmpty ? $0.ownerName : nil }
        if action == .scroll {
            let center = CGPoint(x: rectInScreen.midX, y: rectInScreen.midY)
            let resolvedPID = candidate?.ownerPID
                ?? displayFrame.windows.first(where: { $0.frame.contains(center) })?.ownerPID
            finish(.scroll(
                displayID: displayID,
                screenRect: rectInScreen,
                screenFrame: displayFrame.screenFrame,
                scaleFactor: displayFrame.scaleFactor,
                targetPID: resolvedPID,
                label: label
            ))
            return
        }
        let crop = annotationCanvas?.artwork.image ?? ScreenshotImageEncoder.crop(
            displayFrame.image, selectionInScreen: rectInScreen, screenFrame: displayFrame.screenFrame)
        guard let crop else { finish(.cancel); return }
        guard let snappedWindow, let candidate else {
            dispatchAction(action, image: crop, screenRect: rectInScreen, label: label)
            return
        }

        // Shadow padding would shift vectors out of their display-local viewport.
        let annotated = annotationCanvas?.session.document.annotations.isEmpty == false
        let shadow = includeWindowShadow && !annotated && (action == .copy || action == .save || action == .askAI)
        let unobstructed = ScreenshotCropGeometry.isWindowUnobstructed(
            candidate, in: displayFrame.windows, screenFrame: displayFrame.screenFrame
        )
        pendingCapture = Task { [weak self, includeCursor] in
            let clean = await snappedWindow.value
            guard !Task.isCancelled else { return }
            let framed = shadow ? (try? await ScreenshotCaptureEngine.captureWindow(
                windowID: candidate.windowID, includeShadow: true, includeCursor: includeCursor
            )) : nil
            guard !Task.isCancelled else { return }
            let image: CGImage
            if let clean, unobstructed {
                image = await Task.detached(priority: .userInitiated) {
                    ScreenshotImageEncoder.compositingDisplayWindowBackdrop(
                        displayCrop: crop, windowMask: clean, shadowedWindow: framed
                    )
                }.value
            } else {
                image = framed ?? clean ?? crop
            }
            guard let self, !Task.isCancelled else { return }
            self.pendingCapture = nil
            self.dispatchAction(action, image: image, screenRect: rectInScreen, label: label)
        }
    }

    private func enterEditor(_ panel: ScreenshotEditorPanelMode, screenRect: CGRect, label: String?, cleanImage: CGImage? = nil) {
        guard let canvas = annotationCanvas else { return }
        canvas.commitText()
        let source = canvas.artwork.forEditor(panel, settings: savedBeautifySettings, cleanImage: cleanImage)
        suspendForEditor()
        onEnterEditor(panel, screenRect, label, source)
    }

    private func dispatchAction(_ action: ToolbarAction, image: CGImage, screenRect: CGRect, label: String?) {
        if action == .beautify || action == .ocr {
            if annotationCanvas != nil {
                enterEditor(action == .ocr ? .ocr : .beautify, screenRect: screenRect, label: label, cleanImage: image)
            } else {
                // OCR-only selections have no annotation canvas or toolbar to restore.
                finish(.ocr(image, screenRect: screenRect, label: label))
            }
            return
        }
        guard let canvas = annotationCanvas, !canvas.session.document.annotations.isEmpty else {
            completeAction(action, output: image, screenRect: screenRect, label: label, artwork: nil)
            return
        }
        let source = canvas.artwork.forEditor(.none, settings: savedBeautifySettings, cleanImage: image)
        pendingCapture = Task { [weak self] in
            let marked = await Task.detached(priority: .userInitiated) {
                ScreenshotAnnotationRenderer(image: source.image, viewport: source.viewport).render(source.document)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.pendingCapture = nil
            guard let marked else {
                WindowRoomHUD.shared.show(L10n.text("截图合成失败"), kind: .error)
                return
            }
            self.completeAction(action, output: marked, screenRect: screenRect, label: label, artwork: source)
        }
    }

    private func completeAction(_ action: ToolbarAction, output: CGImage, screenRect: CGRect,
                                label: String?, artwork: ScreenshotArtwork?) {
        switch action {
        case .copy: finish(.copyDefault(output, label: label, artwork: artwork))
        case .save: finish(.save(output, label: label, artwork: artwork))
        case .pin: finish(.pin(output, screenRect: screenRect, label: label, artwork: artwork))
        case .askAI: finish(.askAI(output, label: label))
        case .beautify, .ocr, .scroll: break
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        if let canvas = annotationCanvas, !canvas.isHidden {
            if canvas.isEditingText { return false }
            if canvas.handleKey(event) { return true }
        }
        if activeSelection != nil,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "p" {
            performAction(.pin)
            return true
        }
        let keyCode = Int(event.keyCode)
        // Escape
        if keyCode == 53 {
            finish(.cancel)
            return true
        }
        // Return / Keypad Enter
        if keyCode == 36 || keyCode == 76 {
            if activeSelection != nil {
                confirmDefault()
                return true
            }
        }
        // Space toggles smart window snapping
        if keyCode == 49 {
            for canvas in canvasViews.values {
                canvas.toggleSmartWindowSnapping()
            }
            return true
        }
        // 'C' copies currently hovered pixel color when no selection is finalized (or Shift+C anytime)
        if event.charactersIgnoringModifiers?.lowercased() == "c",
           !event.modifierFlags.contains(.command),
           let pointerCanvas = canvasViews.values.first(where: { $0.hoveredColor != nil }),
           let sampled = pointerCanvas.hoveredColor {
            finish(.copyColor(sampled))
            return true
        }
        // Cmd+C copies active selection
        if event.charactersIgnoringModifiers?.lowercased() == "c",
           event.modifierFlags.contains(.command),
           activeSelection != nil {
            performAction(.copy)
            return true
        }
        // Cmd+S saves active selection
        if event.charactersIgnoringModifiers?.lowercased() == "s",
           event.modifierFlags.contains(.command),
           activeSelection != nil {
            performAction(.save)
            return true
        }
        // Arrow keys nudge selection (Shift = 10pt, plain = 1pt)
        if let displayID = activeDisplayID, let canvas = canvasViews[displayID] {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            switch keyCode {
            case 123: canvas.nudgeSelection(dx: -step, dy: 0); return true
            case 124: canvas.nudgeSelection(dx: step, dy: 0); return true
            case 125: canvas.nudgeSelection(dx: 0, dy: -step); return true
            case 126: canvas.nudgeSelection(dx: 0, dy: step); return true
            default: break
            }
        }
        return false
    }
}

// MARK: - Borderless Frozen Overlay Panel

class ScreenshotOverlayPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        isOpaque = true
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Re-apply the exact full-display frame after init so macOS never pushes the panel below the menu bar.
        setFrame(contentRect, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        (contentView?.subviews.first as? ScreenshotOverlayCanvasView)?.cancelOperation(sender)
    }

    // Prevent AppKit from constraining the frozen full-screen panel below the menu bar,
    // which otherwise compresses the captured display image vertically on appearance.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - High-FPS CoreGraphics Selection Canvas + Pixel Loupe

final class ScreenshotOverlayCanvasView: NSView {
    private enum DragMode {
        case none
        case creating(anchor: CGPoint)
        case moving(initialRect: CGRect, startPoint: CGPoint)
        case resizing(initialRect: CGRect, handle: ScreenshotResizeHandle, startPoint: CGPoint)
    }

    private let displayFrame: CapturedDisplayFrame
    private let mode: ScreenshotOverlayMode
    private let colorFormat: ScreenColorFormat

    private var trackingAreaRef: NSTrackingArea?
    private var isActive = true
    private var smartWindowSnapping = true
    private var pointerLocal: CGPoint?
    private var hoveredWindow: ScreenshotWindowCandidate?
    private(set) var hoveredColor: SampledRGB?
    weak var annotations: ScreenshotAnnotationCanvasView?
    private var selectionLocal: CGRect?
    private var selectedWindow: ScreenshotWindowCandidate?
    private var dragMode: DragMode = .none

    var onHoverChanged: ((CGDirectDisplayID) -> Void)?
    var isPointerOverToolbar: (() -> Bool)?
    var onSelectionChanged: ((CGDirectDisplayID, CGRect?, ScreenshotWindowCandidate?, Bool) -> Void)?
    var onConfirmDefault: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCopyColor: ((SampledRGB) -> Void)?

    private static let handleHitRadius: CGFloat = 9
    private static let handleVisualRadius: CGFloat = 4.5

    init(frame: CGRect, displayFrame: CapturedDisplayFrame, mode: ScreenshotOverlayMode, colorFormat: ScreenColorFormat) {
        self.displayFrame = displayFrame
        self.mode = mode
        self.colorFormat = colorFormat
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        trackingAreaRef = nil
        guard isActive else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    func reactivate() {
        isActive = true
        updateTrackingAreas()
        needsDisplay = true
    }

    func deactivate() {
        isActive = false
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
            trackingAreaRef = nil
        }
        window?.discardCursorRects()
    }

    func updatePointerFromGlobal(_ globalPoint: CGPoint) {
        let local = CGPoint(
            x: globalPoint.x - displayFrame.screenFrame.minX,
            y: globalPoint.y - displayFrame.screenFrame.minY
        )
        guard bounds.contains(local) else { return }
        pointerLocal = local
        refreshHoverState(at: local)
        needsDisplay = true
    }

    func clearTransientHover() {
        pointerLocal = nil
        hoveredWindow = nil
        hoveredColor = nil
        needsDisplay = true
    }

    func clearSelection() {
        selectionLocal = nil
        selectedWindow = nil
        dragMode = .none
        needsDisplay = true
    }

    func toggleSmartWindowSnapping() {
        smartWindowSnapping.toggle()
        if let pointerLocal {
            refreshHoverState(at: pointerLocal)
        }
        needsDisplay = true
    }

    func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        guard let current = selectionLocal else { return }
        let moved = ScreenshotCropGeometry.nudgedRect(from: current, dx: dx, dy: dy, bounds: bounds)
        selectionLocal = moved
        selectedWindow = nil
        needsDisplay = true
        onSelectionChanged?(displayFrame.displayID, toScreenRect(moved), nil, false)
    }

    // MARK: Mouse Events

    override func cursorUpdate(with event: NSEvent) {
        guard isActive else {
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isActive else { return }
        let point = convert(event.locationInWindow, from: nil)
        pointerLocal = point
        onHoverChanged?(displayFrame.displayID)
        refreshHoverState(at: point)
        updateCursor(at: point)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        if case .none = dragMode {
            pointerLocal = nil
            hoveredWindow = nil
            hoveredColor = nil
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if selectionLocal != nil {
            clearSelection()
            onSelectionChanged?(displayFrame.displayID, nil, nil, false)
        } else {
            onCancel?()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == 53 {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointerLocal = point

        if event.clickCount == 2, let selectionLocal, selectionLocal.contains(point) {
            onConfirmDefault?()
            return
        }

        if let selectionLocal {
            annotations?.commitText()
            annotations?.session.document.select(nil)
            if let handle = hitHandle(at: point, in: selectionLocal) {
                dragMode = .resizing(initialRect: selectionLocal, handle: handle, startPoint: point)
                onSelectionChanged?(displayFrame.displayID, toScreenRect(selectionLocal), nil, true)
                return
            }
            if selectionLocal.contains(point) {
                dragMode = .moving(initialRect: selectionLocal, startPoint: point)
                onSelectionChanged?(displayFrame.displayID, toScreenRect(selectionLocal), nil, true)
                return
            }
        }

        // Start a fresh drag selection (if click doesn't drag far, mouseUp snaps to hoveredWindow).
        selectedWindow = nil
        selectionLocal = nil
        dragMode = .creating(anchor: point)
        onSelectionChanged?(displayFrame.displayID, nil, nil, true)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clampedToBounds(convert(event.locationInWindow, from: nil))
        pointerLocal = point
        hoveredColor = ScreenshotImageEncoder.sampleColor(
            in: displayFrame.image,
            at: toScreenPoint(point),
            screenFrame: displayFrame.screenFrame
        )

        switch dragMode {
        case .none:
            break
        case .creating(let anchor):
            let rect = CGRect(
                x: min(anchor.x, point.x),
                y: min(anchor.y, point.y),
                width: abs(point.x - anchor.x),
                height: abs(point.y - anchor.y)
            )
            if rect.width >= 4 || rect.height >= 4 {
                selectionLocal = rect
                hoveredWindow = nil
            }
        case .moving(let initial, let start):
            let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
            selectionLocal = ScreenshotCropGeometry.movedRect(from: initial, delta: delta, bounds: bounds)
            selectedWindow = nil
        case .resizing(let initial, let handle, let start):
            let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
            selectionLocal = ScreenshotCropGeometry.resizedRect(from: initial, handle: handle, delta: delta, bounds: bounds)
            selectedWindow = nil
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = clampedToBounds(convert(event.locationInWindow, from: nil))
        pointerLocal = point
        let finishedDrag = dragMode
        dragMode = .none

        switch finishedDrag {
        case .creating(let anchor):
            let draggedDistance = hypot(point.x - anchor.x, point.y - anchor.y)
            if draggedDistance < 5, smartWindowSnapping, let hovered = bestWindowAtLocal(point) {
                let clipped = hovered.frame.intersection(displayFrame.screenFrame)
                if !clipped.isNull, clipped.width >= 12, clipped.height >= 12 {
                    selectionLocal = toLocalRect(clipped)
                    selectedWindow = hovered
                }
            } else if let current = selectionLocal, current.width >= 6, current.height >= 6 {
                selectedWindow = nil
            } else {
                selectionLocal = nil
                selectedWindow = nil
            }
        case .moving, .resizing, .none:
            break
        }

        needsDisplay = true
        if let selectionLocal {
            onSelectionChanged?(displayFrame.displayID, toScreenRect(selectionLocal), selectedWindow, false)
        } else {
            onSelectionChanged?(displayFrame.displayID, nil, nil, false)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.clear(dirtyRect)
        ctx.interpolationQuality = .none

        // 2. Active cutout rect (either finalized/dragging selection or hovered smart window)
        let activeCutout: CGRect? = selectionLocal ?? hoveredWindow.map {
            toLocalRect($0.frame.intersection(displayFrame.screenFrame))
        }

        // 3. Dimming scrim with even-odd cutout
        ctx.saveGState()
        let scrimPath = CGMutablePath()
        scrimPath.addRect(bounds)
        if let cutout = activeCutout, cutout.width > 1, cutout.height > 1 {
            scrimPath.addRect(cutout)
        }
        ctx.addPath(scrimPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(ScreenshotSelectionOverlaySession.scrimOpacity).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 4. Selection or smart window highlight border + size badge + anchors
        if let cutout = activeCutout, cutout.width > 1, cutout.height > 1 {
            let isConfirmedSelection = selectionLocal != nil
            drawSelectionFrame(ctx: ctx, rect: cutout, isSelection: isConfirmedSelection)
            drawDimensionBadge(ctx: ctx, rect: cutout, windowName: isConfirmedSelection ? selectedWindow?.ownerName : hoveredWindow?.ownerName)
            if isConfirmedSelection, case .none = dragMode, annotations?.session.tool == nil {
                drawResizeHandles(ctx: ctx, rect: cutout)
            }
        }

        // 5. Pixel magnifier loupe during hover or active drag creation/resize
        let showLoupe: Bool = switch dragMode {
        case .creating, .resizing: true
        case .moving: false
        case .none: selectionLocal == nil && pointerLocal != nil
        }
        if showLoupe, let pointerLocal {
            drawLoupe(ctx: ctx, pointer: pointerLocal)
        }
    }

    private func drawSelectionFrame(ctx: CGContext, rect: CGRect, isSelection: Bool) {
        ctx.saveGState()
        let borderColor = isSelection
            ? NSColor.white.withAlphaComponent(0.95)
            : NSColor.controlAccentColor.withAlphaComponent(0.95)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(isSelection ? 1.5 : 2.5)
        ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))

        if isSelection {
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.32).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(rect.insetBy(dx: -0.75, dy: -0.75))
        }
        ctx.restoreGState()
    }

    private func drawResizeHandles(ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        let r = Self.handleVisualRadius
        for handle in ScreenshotResizeHandle.allCases {
            let center = handlePoint(handle, in: rect)
            let dot = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: dot)
        }
        ctx.restoreGState()
    }

    private func drawDimensionBadge(ctx: CGContext, rect: CGRect, windowName: String?) {
        let pixelW = Int((rect.width * displayFrame.scaleFactor).rounded())
        let pixelH = Int((rect.height * displayFrame.scaleFactor).rounded())
        let modeTag: String? = switch mode {
        case .ocrOnly: "OCR"
        case .pinOnly: L10n.text("贴图")
        case .scrollOnly: L10n.text("滚动截长图")
        case .standard: nil
        }
        let badgeFont: CTFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let labels = [modeTag, windowName].compactMap { $0 }.filter { !$0.isEmpty }
        let context = ScreenshotOverlayTextRenderer.makeLine(
            labels.joined(separator: "  "), font: badgeFont, color: CGColor(gray: 1, alpha: 0.72)
        )
        let dimensions = ScreenshotOverlayTextRenderer.makeLine(
            "\(pixelW) × \(pixelH)", font: badgeFont, color: CGColor(gray: 1, alpha: 1)
        )
        let padH: CGFloat = 9
        let padV: CGFloat = 4
        let gap: CGFloat = labels.isEmpty ? 0 : 12
        let contextWidth = max(0, min(context.size.width, bounds.width - 16 - padH * 2 - gap - dimensions.size.width))
        let pillSize = CGSize(width: contextWidth + gap + dimensions.size.width + padH * 2,
                              height: max(context.size.height, dimensions.size.height) + padV * 2)

        var origin = CGPoint(x: rect.minX, y: rect.maxY + 8)
        if origin.y + pillSize.height > bounds.maxY - 8 {
            origin.y = max(bounds.minY + 8, rect.maxY - pillSize.height - 8)
        }
        origin.x = min(max(bounds.minX + 8, origin.x), bounds.maxX - 8 - pillSize.width)

        let pillRect = CGRect(origin: origin, size: pillSize)
        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.74).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()
        ctx.restoreGState()

        if contextWidth > 0 {
            ScreenshotOverlayTextRenderer.draw(
                context, in: ctx, at: CGPoint(x: pillRect.minX + padH, y: pillRect.minY + padV), maxWidth: contextWidth
            )
        }
        ScreenshotOverlayTextRenderer.draw(
            dimensions, in: ctx, at: CGPoint(x: pillRect.maxX - padH - dimensions.size.width, y: pillRect.minY + padV)
        )
    }

    func drawLoupe(ctx: CGContext, pointer: CGPoint) {
        let loupeSize = CGSize(width: 144, height: 174)
        let previewHeight: CGFloat = 104
        let origin = ScreenshotCropGeometry.loupeOrigin(for: pointer, loupeSize: loupeSize, within: bounds)
        let box = CGRect(origin: origin, size: loupeSize)
        let previewRect = CGRect(x: box.minX, y: box.maxY - previewHeight, width: box.width, height: previewHeight)
        let infoRect = CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height - previewHeight)

        ctx.saveGState()
        let clipPath = CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()

        // Pixelated zoom patch (15x11 pixels around pointer)
        let screenPoint = toScreenPoint(pointer)
        let pixelSize = CGSize(width: displayFrame.image.width, height: displayFrame.image.height)
        if let px = ScreenshotCropGeometry.pixelPoint(for: screenPoint, screenFrame: displayFrame.screenFrame, imagePixelSize: pixelSize) {
            let patchW = 15
            let patchH = 11
            let cropRect = CGRect(
                x: max(0, min(displayFrame.image.width - patchW, px.x - patchW / 2)),
                y: max(0, min(displayFrame.image.height - patchH, px.y - patchH / 2)),
                width: min(patchW, displayFrame.image.width),
                height: min(patchH, displayFrame.image.height)
            )
            if let patch = displayFrame.image.cropping(to: cropRect) {
                ctx.interpolationQuality = .none
                ctx.draw(patch, in: previewRect)
            }
        }

        // Crosshair on center pixel
        let cellW = previewRect.width / 15.0
        let cellH = previewRect.height / 11.0
        let centerCell = CGRect(
            x: previewRect.midX - cellW / 2,
            y: previewRect.midY - cellH / 2,
            width: cellW,
            height: cellH
        )
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(centerCell)
        ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(centerCell.insetBy(dx: -1, dy: -1))

        // Info footer
        ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.10, blue: 0.10, alpha: 0.92))
        ctx.fill(infoRect)

        let sampled = hoveredColor ?? SampledRGB(red: 0, green: 0, blue: 0)
        let formattedColor = formatSampledColor(sampled)

        let swatchRect = CGRect(x: infoRect.minX + 10, y: infoRect.maxY - 22, width: 12, height: 12)
        let swatchPath = CGPath(roundedRect: swatchRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
        ctx.addPath(swatchPath)
        ctx.setFillColor(CGColor(
            srgbRed: CGFloat(sampled.red) / 255.0,
            green: CGFloat(sampled.green) / 255.0,
            blue: CGFloat(sampled.blue) / 255.0,
            alpha: 1
        ))
        ctx.fillPath()
        ctx.addPath(swatchPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.3).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()

        let colorFont: CTFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        let colorLine = ScreenshotOverlayTextRenderer.makeLine(
            formattedColor,
            font: colorFont,
            color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        )
        ScreenshotOverlayTextRenderer.draw(
            colorLine,
            in: ctx,
            at: CGPoint(x: swatchRect.maxX + 6, y: infoRect.maxY - 22),
            maxWidth: infoRect.width - 34
        )

        let hintFont: CTFont = NSFont.systemFont(ofSize: 10, weight: .regular)
        let coordinates = ScreenshotOverlayTextRenderer.makeLine(
            "(\(Int(pointer.x)), \(Int(bounds.height - pointer.y)))",
            font: hintFont, color: CGColor(gray: 1, alpha: 0.9)
        )
        ScreenshotOverlayTextRenderer.draw(
            coordinates, in: ctx, at: CGPoint(x: infoRect.minX + 10, y: infoRect.minY + 28),
            maxWidth: infoRect.width - 20
        )
        let hint = ScreenshotOverlayTextRenderer.makeLine(
            "C  \(L10n.text("复制色值"))", font: hintFont, color: CGColor(gray: 1, alpha: 0.65)
        )
        ScreenshotOverlayTextRenderer.draw(
            hint, in: ctx, at: CGPoint(x: infoRect.minX + 10, y: infoRect.minY + 10),
            maxWidth: infoRect.width - 20
        )

        ctx.restoreGState()

        // Outer border of loupe
        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: Geometry & Helpers

    private func refreshHoverState(at localPoint: CGPoint) {
        let screenPoint = toScreenPoint(localPoint)
        hoveredColor = ScreenshotImageEncoder.sampleColor(
            in: displayFrame.image,
            at: screenPoint,
            screenFrame: displayFrame.screenFrame
        )
        if selectionLocal == nil && smartWindowSnapping {
            hoveredWindow = bestWindowAtLocal(localPoint)
        } else if !smartWindowSnapping {
            hoveredWindow = nil
        }
    }

    private func bestWindowAtLocal(_ localPoint: CGPoint) -> ScreenshotWindowCandidate? {
        ScreenshotCropGeometry.bestWindow(
            at: toScreenPoint(localPoint),
            candidates: displayFrame.windows
        )
    }

    private func updateCursor(at point: CGPoint) {
        if isPointerOverToolbar?() == true {
            NSCursor.arrow.set()
            return
        }
        guard let selectionLocal else {
            NSCursor.crosshair.set()
            return
        }
        if let annotations, !annotations.isHidden, selectionLocal.contains(point), let tool = annotations.session.tool {
            (tool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
        } else if let handle = hitHandle(at: point, in: selectionLocal) {
            switch handle {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            default: NSCursor.crosshair.set()
            }
        } else if selectionLocal.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    private func handlePoint(_ handle: ScreenshotResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .top: CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.minY)
        }
    }

    private func hitHandle(at point: CGPoint, in rect: CGRect) -> ScreenshotResizeHandle? {
        for handle in ScreenshotResizeHandle.allCases {
            let center = handlePoint(handle, in: rect)
            if hypot(point.x - center.x, point.y - center.y) <= Self.handleHitRadius {
                return handle
            }
        }
        return nil
    }

    private func clampedToBounds(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(bounds.minX, point.x), bounds.maxX),
            y: min(max(bounds.minY, point.y), bounds.maxY)
        )
    }

    private func toScreenPoint(_ local: CGPoint) -> CGPoint {
        CGPoint(x: local.x + displayFrame.screenFrame.minX, y: local.y + displayFrame.screenFrame.minY)
    }

    private func toScreenRect(_ local: CGRect) -> CGRect {
        local.offsetBy(dx: displayFrame.screenFrame.minX, dy: displayFrame.screenFrame.minY)
    }

    private func toLocalRect(_ screenRect: CGRect) -> CGRect {
        screenRect.offsetBy(dx: -displayFrame.screenFrame.minX, dy: -displayFrame.screenFrame.minY)
    }

    private func formatSampledColor(_ sampled: SampledRGB) -> String {
        ScreenColor(red: sampled.red, green: sampled.green, blue: sampled.blue).formatted(colorFormat)
    }

    #if DEBUG
    func setPreviewStateForTesting(
        pointer: CGPoint?,
        selection: CGRect?,
        hoveredWindow: ScreenshotWindowCandidate?
    ) {
        pointerLocal = pointer
        selectionLocal = selection
        self.hoveredWindow = hoveredWindow
        if let pointer {
            refreshHoverState(at: pointer)
        }
        needsDisplay = true
    }
    #endif
}

/// Pure CoreText renderer for custom `CGContext` overlays.
/// Avoids AppKit `NSString.draw(at:/in:withAttributes:)` and `NSGraphicsContext.current`
/// so `TAttributes::ApplyFont` never throws `NSInvalidArgumentException` on macOS 26/27.
enum ScreenshotOverlayTextRenderer {
    struct MeasuredLine {
        let line: CTLine?
        let size: CGSize
        let descent: CGFloat
    }

    static func makeLine(_ text: String, font: CTFont, color: CGColor) -> MeasuredLine {
        guard !text.isEmpty else {
            return MeasuredLine(line: nil, size: .zero, descent: 0)
        }
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        guard let attributed = CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            attributes as CFDictionary
        ) else {
            return MeasuredLine(line: nil, size: .zero, descent: 0)
        }
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return MeasuredLine(
            line: line,
            size: CGSize(width: ceil(max(0, width)), height: ceil(max(0, ascent + descent))),
            descent: descent
        )
    }

    static func draw(
        _ measured: MeasuredLine,
        in ctx: CGContext,
        at origin: CGPoint,
        maxWidth: CGFloat? = nil
    ) {
        guard let line = measured.line else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let maxWidth, maxWidth > 0 {
            ctx.clip(to: CGRect(
                x: origin.x,
                y: origin.y - 2,
                width: maxWidth,
                height: measured.size.height + 4
            ))
        }
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: origin.x, y: origin.y + measured.descent)
        CTLineDraw(line, ctx)
    }
}
