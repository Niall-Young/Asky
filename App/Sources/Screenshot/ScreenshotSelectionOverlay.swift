import AppKit
import Carbon.HIToolbox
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
    private var shortcuts: [HotKey] = []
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
        guard !isPresented, !isCompleted, !frames.isEmpty else { return }
        let onscreen = WindowPresentation.prepareForPresentation()
        let targets = frames.map { makePanel($0.screenFrame) }
        // Only injected test doubles that intercept ordering and key requests can run offscreen.
        guard onscreen || targets.allSatisfy(\.isOffscreenTestPanel) else { return }
        isPresented = true
        Self.activeSessionCount += 1
        Self.visibleOverlaySessionCount += 1
        let pointer = NSEvent.mouseLocation

        for (frame, panel) in zip(frames, targets) {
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
                canvas.updatePointerFromGlobal(pointer)
            }
        }

        let target = targets.first { $0.frame.contains(pointer) } ?? targets[0]
        if onscreen {
            guard Self.verifyPresentation(of: targets, target: target) else { finish(.cancel); return }
            NSCursor.crosshair.set()
        }
        installKeyMonitor()
    }

    static func verifyPresentation(of panels: [ScreenshotOverlayPanel], target: ScreenshotOverlayPanel) -> Bool {
        if panels.contains(where: { !$0.isVisible }) {
            WindowDiagnostics.shared.record("selection-reorder", window: target)
            // One synchronous retry only. Never resurrect a session after focus/Space loss.
            for panel in panels where !panel.isVisible { panel.orderFrontRegardless() }
        }
        let visible = panels.filter(\.isVisible).count
        WindowDiagnostics.shared.record("selection-present", window: target, extra: [
            ("panels", "\(panels.count)"), ("visible", "\(visible)"),
        ])
        return visible > 0
    }

    // A nonactivating panel can still take the key window from a popover.
    // While another app owns keyboard focus, reserve only the overlay's shortcuts.
    // The events below are local values for the existing handler, never posted.
    private func updateShortcuts() {
        shortcuts.removeAll()
        guard isPresented, !isSuspendedForEditor, NSApp.activationPolicy() != .prohibited,
              !NSApp.isActive, !panels.contains(where: \.isKeyWindow) else { return }
        for event in Self.shortcutEvents(hasSelection: activeSelection != nil) {
            var modifiers: UInt32 = 0
            if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
            if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
            if let binding = try? HotKey(keyCode: UInt32(event.keyCode), modifiers: modifiers, action: { [weak self] in
                _ = self?.handleKeyDown(event)
            }) {
                shortcuts.append(binding)
            }
        }
    }

    static func shortcutEvents(hasSelection: Bool) -> [NSEvent] {
        func event(_ code: Int, _ flags: CGEventFlags = []) -> NSEvent? {
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true) else { return nil }
            key.flags = flags
            return NSEvent(cgEvent: key)
        }
        var events = [kVK_Escape, kVK_Space].compactMap { event($0) }
        var letters: Set<String> = ["C"]
        if hasSelection {
            letters.insert("P")
            letters.formUnion(ScreenshotAnnotationTool.allCases.map(\.shortcut))
            events += [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete].compactMap { event($0) }
            for code in [kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow] {
                events += [event(code), event(code, .maskShift)].compactMap { $0 }
            }
        }
        // Resolve letters through the current keyboard layout just like handleKeyDown.
        for code in 0...kVK_ANSI_Grave {
            guard let key = event(code), let letter = key.charactersIgnoringModifiers?.uppercased() else { continue }
            if letters.contains(letter) { events.append(key) }
            if hasSelection, ["C", "S", "Z"].contains(letter), let command = event(code, .maskCommand) {
                events.append(command)
                if letter == "Z", let redo = event(code, [.maskCommand, .maskShift]) { events.append(redo) }
            }
        }
        return events
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        updateShortcuts()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
        if NSApp.activationPolicy() != .prohibited {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                self?.cancelAfterFocusLoss()
            }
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
                        self.updateShortcuts()
                        return
                    }
                    WindowDiagnostics.shared.record("selection-focus-loss", extra: [("notification", name.rawValue)])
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
        shortcuts.removeAll()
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
        if NSApp.activationPolicy() != .prohibited { NSCursor.arrow.set() }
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
        presentToolbar(for: selection, onDisplayID: displayID)
    }

    func dismiss(restoreFocus: Bool = true) {
        snappedWindow?.cancel()
        snappedWindow = nil
        pendingCapture?.cancel()
        pendingCapture = nil
        removeKeyMonitor()
        guard isPresented else { return }
        let wasSuspended = isSuspendedForEditor
        let focusTarget = restoreFocus && panels.contains(where: \.isKeyWindow) ? previousKeyWindow : nil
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
        guard Self.activeSessionCount == 0, NSApp.activationPolicy() != .prohibited else { return }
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
        let selectionChanged = (activeSelection == nil) != (rectInScreen == nil)
        activeDisplayID = rectInScreen != nil ? displayID : nil
        activeSelection = rectInScreen
        selectedWindowCandidate = windowCandidate
        if selectionChanged { updateShortcuts() }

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
            canvas.onBeginText = { [weak self, weak parent] in
                guard let self, let panel = parent?.window as? ScreenshotOverlayPanel,
                      !panel.isKeyWindow, NSApp.activationPolicy() != .prohibited else { return }
                self.previousKeyWindow = NSApp.keyWindow
                panel.takeTextFocus()
                self.updateShortcuts()
            }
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

    #if DEBUG
    /// Exercise the actual event handler without installing global monitors or ordering a panel.
    func handleKeyForTesting(_ event: NSEvent, canvas: ScreenshotOverlayCanvasView) -> Bool {
        precondition(!isPresented && NSApp.activationPolicy() == .prohibited)
        canvasViews[frames[0].displayID] = canvas
        return handleKeyDown(event)
    }
    #endif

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
        // C finishes the session with the hovered color. Command-C copies the selection.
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
    var isOffscreenTestPanel: Bool { false }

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

    private var requestingTextFocus = false
    override var canBecomeKey: Bool { requestingTextFocus || isKeyWindow }

    func takeTextFocus() {
        requestingTextFocus = true
        defer { requestingTextFocus = false }
        makeKey()
    }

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
        case creating(anchor: CGPoint, candidate: ScreenshotWindowCandidate?)
        case moving(initialRect: CGRect, startPoint: CGPoint)
        case resizing(initialRect: CGRect, handle: ScreenshotResizeHandle, startPoint: CGPoint)
    }

    private let displayFrame: CapturedDisplayFrame
    private let mode: ScreenshotOverlayMode
    private let loupe: ScreenshotLoupe

    private var trackingAreaRef: NSTrackingArea?
    private var isActive = true
    private var smartWindowSnapping = true
    private var pointerLocal: CGPoint?
    private(set) var hoveredWindow: ScreenshotWindowCandidate?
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

    private static let handleHitRadius: CGFloat = 9
    private static let handleVisualRadius: CGFloat = 4.5
    private static let dragThreshold: CGFloat = 4
    private static let highlightWidth: CGFloat = 1
    private static let windowOutlineOffset: CGFloat = 5.5

    init(frame: CGRect, displayFrame: CapturedDisplayFrame, mode: ScreenshotOverlayMode, colorFormat: ScreenColorFormat) {
        self.displayFrame = displayFrame
        self.mode = mode
        loupe = ScreenshotLoupe(format: colorFormat, frame: displayFrame)
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        guard pointerLocal != nil || hoveredWindow != nil || hoveredColor != nil else { return }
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
        let previous = pointerLocal
        let previousID = hoveredWindow?.windowID
        pointerLocal = point
        onHoverChanged?(displayFrame.displayID)
        refreshHoverState(at: point)
        if NSApp.activationPolicy() != .prohibited { updateCursor(at: point) }
        if let previous, selectionLocal == nil, previousID == hoveredWindow?.windowID {
            loupe.invalidateMovement(in: self, from: previous, to: point, cutout: previewRect.map(windowOutline(for:)))
        } else {
            needsDisplay = true
        }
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
            refreshHoverState(at: point)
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

        // Lock the target at mouse-down, including a press just inside a window edge.
        selectedWindow = nil
        selectionLocal = nil
        refreshHoverState(at: point)
        dragMode = .creating(anchor: point, candidate: hoveredWindow)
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
        case .creating(let anchor, _):
            updateCreation(from: anchor, to: point)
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

    private func updateCreation(from anchor: CGPoint, to point: CGPoint) {
        // Once crossed, returning to the anchor must never turn a drag into a click.
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        guard selectionLocal != nil || hypot(dx, dy) >= Self.dragThreshold else { return }
        hoveredWindow = nil
        selectionLocal = CGRect(x: anchor.x, y: anchor.y, width: dx, height: dy).standardized
    }

    override func mouseUp(with event: NSEvent) {
        let point = clampedToBounds(convert(event.locationInWindow, from: nil))
        pointerLocal = point
        let finishedDrag = dragMode
        dragMode = .none

        switch finishedDrag {
        case .creating(let anchor, let candidate):
            // Coalesced events can deliver the final displacement only on mouse-up.
            updateCreation(from: anchor, to: point)
            if selectionLocal == nil, smartWindowSnapping, let candidate {
                selectionLocal = toLocalRect(candidate.frame.intersection(displayFrame.screenFrame))
                selectedWindow = candidate
            } else if selectionLocal?.isEmpty == true {
                selectionLocal = nil
            }
        case .moving, .resizing, .none:
            break
        }

        refreshHoverState(at: point)
        needsDisplay = true
        if let selectionLocal {
            onSelectionChanged?(displayFrame.displayID, toScreenRect(selectionLocal), selectedWindow, false)
        } else {
            onSelectionChanged?(displayFrame.displayID, nil, nil, false)
        }
    }

    // MARK: Drawing

    private var previewRect: CGRect? {
        guard selectionLocal == nil, let hoveredWindow else { return nil }
        return toLocalRect(hoveredWindow.frame.intersection(displayFrame.screenFrame))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.clear(dirtyRect)
        ctx.interpolationQuality = .none

        let activeCutout = selectionLocal ?? previewRect
        let isWindow = selectedWindow != nil || hoveredWindow != nil
        if isWindow, let cutout = activeCutout {
            // A strong scrim makes the preserved shadow area look like a bright halo.
            drawWindowScrim(ctx, around: cutout, opacity: selectionLocal == nil ? 0.16 : 0.22)
        } else {
            ctx.saveGState()
            ctx.addRect(bounds)
            if let cutout = activeCutout, cutout.width > 1, cutout.height > 1 { ctx.addRect(cutout) }
            ctx.setFillColor(CGColor(gray: 0, alpha: ScreenshotSelectionOverlaySession.scrimOpacity))
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }

        let showLoupe: Bool = switch dragMode {
        case .creating, .resizing: true
        case .moving: false
        case .none: selectionLocal == nil && pointerLocal != nil
        }
        let box = showLoupe ? pointerLocal.map { loupe.box(at: $0, within: bounds) } : nil

        // 4. Selection or smart window highlight border + size badge + anchors
        if let cutout = activeCutout, cutout.width > 1, cutout.height > 1 {
            let isConfirmedSelection = selectionLocal != nil
            let outline = isWindow ? windowOutline(for: cutout) : cutout
            drawSelectionFrame(ctx: ctx, rect: outline, isWindow: isWindow)
            drawDimensionBadge(ctx: ctx, rect: cutout, anchor: outline, avoiding: box,
                               windowName: isConfirmedSelection ? selectedWindow?.ownerName : hoveredWindow?.ownerName)
            if isConfirmedSelection, case .none = dragMode, annotations?.session.tool == nil {
                drawResizeHandles(ctx: ctx, rect: outline.intersection(bounds))
            }
        }

        if let box, let pointerLocal, let hoveredColor {
            loupe.draw(ctx, box: box, pointer: pointerLocal, sample: hoveredColor, cutout: activeCutout ?? .null)
        }
    }

    /// kCGWindowBounds excludes the shadow. Fade the scrim outside the native
    /// rim with four strips and four quarter circles, without blurring the desktop.
    private func drawWindowScrim(_ ctx: CGContext, around rect: CGRect, opacity: CGFloat) {
        let inset = min(8, rect.width / 2, rect.height / 2)
        let inner = rect.integral.insetBy(dx: inset, dy: inset)
        let start: CGFloat = 18, end: CGFloat = 56
        let outer = inner.insetBy(dx: -end, dy: -end)
        let colors = [0, 0.15, 0.5, 0.85, 1].map { CGColor(gray: 0, alpha: opacity * $0) }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                        colors: colors as CFArray, locations: nil) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addRect(bounds)
        ctx.addRect(outer)
        ctx.setFillColor(CGColor(gray: 0, alpha: opacity))
        ctx.fillPath(using: .evenOdd)
        for sign: CGFloat in [-1, 1] {
            let x = sign < 0 ? inner.minX : inner.maxX
            let y = sign < 0 ? inner.minY : inner.maxY
            ctx.saveGState()
            ctx.clip(to: CGRect(x: x, y: inner.minY, width: sign * end, height: inner.height).standardized)
            ctx.drawLinearGradient(gradient, start: CGPoint(x: x + sign * start, y: y),
                                   end: CGPoint(x: x + sign * end, y: y), options: [])
            ctx.restoreGState()
            ctx.saveGState()
            ctx.clip(to: CGRect(x: inner.minX, y: y, width: inner.width, height: sign * end).standardized)
            ctx.drawLinearGradient(gradient, start: CGPoint(x: x, y: y + sign * start),
                                   end: CGPoint(x: x, y: y + sign * end), options: [])
            ctx.restoreGState()
            for side: CGFloat in [-1, 1] {
                let corner = CGPoint(x: x, y: side < 0 ? inner.minY : inner.maxY)
                ctx.saveGState()
                ctx.clip(to: CGRect(x: x, y: corner.y, width: sign * end, height: side * end).standardized)
                ctx.drawRadialGradient(gradient, startCenter: corner, startRadius: start,
                                       endCenter: corner, endRadius: end, options: .drawsAfterEndLocation)
                ctx.restoreGState()
            }
        }
    }

    private func drawSelectionFrame(ctx: CGContext, rect: CGRect, isWindow: Bool) {
        ctx.saveGState()
        if isWindow {
            let radius: CGFloat = 12
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.88))
            ctx.setLineWidth(Self.highlightWidth)
            ctx.addPath(CGPath(roundedRect: rect,
                               cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()
        } else {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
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

    private func drawDimensionBadge(ctx: CGContext, rect: CGRect, anchor: CGRect, avoiding box: CGRect?, windowName: String?) {
        let pixelW = Int((rect.width * displayFrame.scaleFactor).rounded())
        let pixelH = Int((rect.height * displayFrame.scaleFactor).rounded())
        let modeTag: String? = switch mode {
        case .ocrOnly: "OCR"
        case .pinOnly: L10n.text("贴图")
        case .scrollOnly: L10n.text("滚动截长图")
        case .standard: nil
        }
        let labels = [modeTag, windowName].compactMap { $0 }.filter { !$0.isEmpty }
        loupe.drawBadge(ctx, dimensions: "\(pixelW) × \(pixelH)", label: labels.joined(separator: "  "),
                        rect: anchor, bounds: bounds, avoiding: box)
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
        } else {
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

    private func windowOutline(for rect: CGRect) -> CGRect {
        rect.insetBy(dx: -Self.windowOutlineOffset, dy: -Self.windowOutlineOffset)
    }

    private func hitHandle(at point: CGPoint, in rect: CGRect) -> ScreenshotResizeHandle? {
        let hitRect = selectedWindow == nil ? rect : windowOutline(for: rect).intersection(bounds)
        for handle in ScreenshotResizeHandle.allCases {
            let center = handlePoint(handle, in: hitRect)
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
    struct Style {
        private let attributes: CFDictionary

        init(size: CGFloat, weight: NSFont.Weight) {
            attributes = [
                kCTFontAttributeName: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
                kCTForegroundColorFromContextAttributeName: true
            ] as CFDictionary
        }

        func line(_ text: String, limit: CGFloat = .infinity) -> MeasuredLine {
            guard !text.isEmpty, limit > 0,
                  let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return .init() }
            let line = CTLineCreateWithAttributedString(string)
            let measured = MeasuredLine(line)
            guard measured.size.width > limit else { return measured }
            let token = self.line("…")
            guard limit >= token.size.width else { return .init() }
            return MeasuredLine(CTLineCreateTruncatedLine(line, limit, .end, token.line))
        }
    }

    struct MeasuredLine {
        fileprivate let line: CTLine?
        let size: CGSize
        private let descent: CGFloat

        init(_ line: CTLine? = nil) {
            self.line = line
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = line.map { CTLineGetTypographicBounds($0, &ascent, &descent, nil) } ?? 0
            size = CGSize(width: ceil(width), height: ceil(ascent + descent))
            self.descent = descent
        }

        func draw(_ ctx: CGContext, x: CGFloat, midY: CGFloat, color: CGColor) {
            guard let line else { return }
            ctx.setFillColor(color)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: (midY - size.height / 2 + descent).rounded())
            CTLineDraw(line, ctx)
        }
    }
}
