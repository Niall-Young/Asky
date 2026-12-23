import AppKit
import CoreGraphics
import Observation
import ScreenshotCore
import SwiftUI
import Theme

struct ScreenshotPinCallbacks {
    let onEdit: (CGImage, String?, ScreenshotArtwork?, ScreenshotEditorPanelMode, CGRect?,
                 @escaping @MainActor (ScreenshotEditorWindow.CloseReason) -> Void) -> Void
    let onCopy: (CGImage) -> Void
    let onSave: (CGImage, String?) -> Void
    let onAskAI: (CGImage, String?) -> Void
}

/// Manages multiple floating borderless "Pin to Screen" screenshot windows styled after 1Capture:
/// defaults to 1:1 natural pixel size for side-by-side comparison, with hover glass HUD controls.
@MainActor
final class ScreenshotPinManager {
    private var controllers: [UUID: ScreenshotPinWindowController] = [:]
    private let callbacks: ScreenshotPinCallbacks

    init(callbacks: ScreenshotPinCallbacks) {
        self.callbacks = callbacks
    }

    func pin(image: CGImage, initialScreenRect: CGRect? = nil, label: String? = nil, artwork: ScreenshotArtwork? = nil) {
        let trimmed = artwork == nil ? ScreenshotImageEncoder.trimmingTransparentPadding(image) : image
        let id = UUID()
        let controller = ScreenshotPinWindowController(
            id: id,
            image: trimmed,
            artwork: artwork,
            label: label,
            initialScreenRect: initialScreenRect,
            callbacks: callbacks,
            onClose: { [weak self] closedID in
                self?.controllers.removeValue(forKey: closedID)
            },
            onCloseAll: { [weak self] in
                self?.closeAll()
            }
        )
        controllers[id] = controller
        controller.show()
    }

    func closeAll() {
        let all = Array(controllers.values)
        controllers.removeAll()
        for controller in all {
            controller.dismiss()
        }
    }
}

enum ScreenshotPinBottomPillTier: Equatable {
    case full, medium, compact

    static func forAvailableWidth(_ availableWidth: CGFloat) -> Self {
        if availableWidth >= 306 { return .full }
        if availableWidth >= 186 { return .medium }
        return .compact
    }
}

struct ScreenshotPinBorderStyle {
    let color: NSColor
    let lineWidth: CGFloat

    @MainActor
    static func resolved(
        brandColor: BrandColor? = nil,
        isActive: Bool,
        isCollapsed: Bool,
        size: CGSize
    ) -> Self {
        let resolvedBrand = brandColor ?? BrandTheme.shared.color
        let minSide = min(size.width, size.height)
        let baseWidth: CGFloat = isCollapsed ? 1.5 : 2.0
        let lineWidth = minSide > 0 ? min(baseWidth, max(1.0, minSide / 4)) : baseWidth
        let alpha: CGFloat = isActive ? 1.0 : 0.9
        return Self(color: resolvedBrand.nsColor.withAlphaComponent(alpha), lineWidth: lineWidth)
    }

    static func cornerRadius(for size: CGSize) -> CGFloat {
        let minSide = max(0, min(size.width, size.height))
        if minSide >= 40 { return 10 }
        return min(10, minSide * 0.25)
    }
}

struct ScreenshotPinHUDLayout: Equatable {
    static let minimumInternalSize = CGSize(width: 170, height: 84)
    static let closeButtonSize = CGSize(width: 32, height: 32)
    static let toolbarGap: CGFloat = 6
    static let closeGap: CGFloat = 6
    static let statusGap: CGFloat = 8
    static let screenMargin: CGFloat = 8

    let toolbarFrame: CGRect
    let closeFrame: CGRect
    let toolbarBelow: Bool
    let closeOnRight: Bool

    static func shouldUseExternalHUD(pinSize: CGSize, isCollapsed: Bool) -> Bool {
        guard !isCollapsed else { return false }
        return pinSize.width < minimumInternalSize.width || pinSize.height < minimumInternalSize.height
    }

    init(
        pinFrame: CGRect,
        visibleFrame: CGRect,
        toolbarSize: CGSize,
        closeSize: CGSize = Self.closeButtonSize
    ) {
        let safe = visibleFrame.insetBy(dx: Self.screenMargin, dy: Self.screenMargin)
        let clampedToolbarWidth = min(toolbarSize.width, max(0, safe.width))
        let clampedToolbarHeight = min(toolbarSize.height, max(0, safe.height))
        let effectiveToolbarSize = CGSize(width: clampedToolbarWidth, height: clampedToolbarHeight)

        let rawBelowY = pinFrame.minY - Self.toolbarGap - effectiveToolbarSize.height
        let rawAboveY = pinFrame.maxY + Self.toolbarGap
        let fitsBelow = rawBelowY >= safe.minY
        let fitsAbove = rawAboveY + effectiveToolbarSize.height <= safe.maxY
        let preferBelow = fitsBelow || (!fitsAbove && (pinFrame.minY - safe.minY) >= (safe.maxY - pinFrame.maxY))

        let toolbarRawX = (pinFrame.midX - effectiveToolbarSize.width / 2).rounded()
        let toolbarX = max(safe.minX, min(toolbarRawX, safe.maxX - effectiveToolbarSize.width))

        // Place the close button outside the trailing edge first, then leading edge, then opposite side of toolbar.
        let rightX = pinFrame.maxX + Self.closeGap
        let leftX = pinFrame.minX - Self.closeGap - closeSize.width
        let fitsRight = rightX + closeSize.width <= safe.maxX
        let fitsLeft = leftX >= safe.minX

        let topAlignedY = pinFrame.maxY - closeSize.height
        let preferredSideY: CGFloat
        if pinFrame.height < closeSize.height {
            preferredSideY = preferBelow
                ? max(pinFrame.minY, topAlignedY)
                : min(topAlignedY, pinFrame.minY)
        } else {
            preferredSideY = topAlignedY
        }
        let clampedSideY = max(safe.minY, min(preferredSideY, safe.maxY - closeSize.height))

        let resolvedClose: CGRect
        let resolvedCloseOnRight: Bool
        if fitsRight {
            resolvedClose = CGRect(x: rightX.rounded(), y: clampedSideY.rounded(),
                                   width: closeSize.width, height: closeSize.height)
            resolvedCloseOnRight = true
        } else if fitsLeft {
            resolvedClose = CGRect(x: leftX.rounded(), y: clampedSideY.rounded(),
                                   width: closeSize.width, height: closeSize.height)
            resolvedCloseOnRight = false
        } else {
            // Ultra-wide pin reaching both horizontal edges: place close button on the opposite vertical side.
            let altX = max(safe.minX, min((pinFrame.maxX - closeSize.width).rounded(), safe.maxX - closeSize.width))
            let altY: CGFloat
            if preferBelow {
                let aboveCloseY = pinFrame.maxY + Self.closeGap
                altY = aboveCloseY + closeSize.height <= safe.maxY
                    ? aboveCloseY
                    : max(safe.minY, min(pinFrame.minY - Self.closeGap - closeSize.height, safe.maxY - closeSize.height))
            } else {
                let belowCloseY = pinFrame.minY - Self.closeGap - closeSize.height
                altY = belowCloseY >= safe.minY
                    ? belowCloseY
                    : max(safe.minY, min(pinFrame.maxY + Self.closeGap, safe.maxY - closeSize.height))
            }
            resolvedClose = CGRect(x: altX, y: altY.rounded(), width: closeSize.width, height: closeSize.height)
            resolvedCloseOnRight = true
        }

        // Compute final toolbar Y while avoiding overlap with a side-placed close button on ultra-short edge pins.
        let toolbarXRange = toolbarX..<(toolbarX + effectiveToolbarSize.width)
        let closeHorizontallyOverlapsToolbar = resolvedClose.maxX > toolbarXRange.lowerBound
            && resolvedClose.minX < toolbarXRange.upperBound

        var finalToolbarBelow = preferBelow
        var finalToolbarY: CGFloat
        if preferBelow {
            let bottomAnchor = (closeHorizontallyOverlapsToolbar && resolvedClose.minY < pinFrame.minY)
                ? resolvedClose.minY
                : pinFrame.minY
            let candidateY = bottomAnchor - Self.toolbarGap - effectiveToolbarSize.height
            if candidateY >= safe.minY {
                finalToolbarY = candidateY
            } else if fitsAbove {
                finalToolbarBelow = false
                let topAnchor = (closeHorizontallyOverlapsToolbar && resolvedClose.maxY > pinFrame.maxY)
                    ? resolvedClose.maxY
                    : pinFrame.maxY
                finalToolbarY = min(safe.maxY - effectiveToolbarSize.height, topAnchor + Self.toolbarGap)
            } else {
                finalToolbarY = max(safe.minY, candidateY)
            }
        } else {
            let topAnchor = (closeHorizontallyOverlapsToolbar && resolvedClose.maxY > pinFrame.maxY)
                ? resolvedClose.maxY
                : pinFrame.maxY
            let candidateY = topAnchor + Self.toolbarGap
            if candidateY + effectiveToolbarSize.height <= safe.maxY {
                finalToolbarY = candidateY
            } else if fitsBelow {
                finalToolbarBelow = true
                finalToolbarY = max(safe.minY, pinFrame.minY - Self.toolbarGap - effectiveToolbarSize.height)
            } else {
                finalToolbarY = max(safe.minY, safe.maxY - effectiveToolbarSize.height)
            }
        }

        var finalToolbar = CGRect(
            x: toolbarX.rounded(),
            y: finalToolbarY.rounded(),
            width: effectiveToolbarSize.width,
            height: effectiveToolbarSize.height
        )
        var finalClose = resolvedClose

        // Final safeguard against close/toolbar overlap in extreme corner configurations.
        if finalClose.intersects(finalToolbar) {
            if finalToolbar.maxX + Self.closeGap + finalClose.width <= safe.maxX {
                finalClose.origin.x = (finalToolbar.maxX + Self.closeGap).rounded()
                finalClose.origin.y = (finalToolbar.midY - finalClose.height / 2).rounded()
            } else if finalToolbar.minX - Self.closeGap - finalClose.width >= safe.minX {
                finalClose.origin.x = (finalToolbar.minX - Self.closeGap - finalClose.width).rounded()
                finalClose.origin.y = (finalToolbar.midY - finalClose.height / 2).rounded()
            } else {
                let shiftedWidth = max(0, safe.width - finalClose.width - Self.closeGap)
                finalToolbar.size.width = min(finalToolbar.width, shiftedWidth)
                finalToolbar.origin.x = safe.minX.rounded()
                finalClose.origin.x = (finalToolbar.maxX + Self.closeGap).rounded()
                finalClose.origin.y = (finalToolbar.midY - finalClose.height / 2).rounded()
            }
        }

        self.toolbarFrame = finalToolbar
        self.closeFrame = finalClose
        self.toolbarBelow = finalToolbarBelow
        self.closeOnRight = resolvedCloseOnRight
    }

    func statusFrame(for statusSize: CGSize, pinFrame: CGRect, visibleFrame: CGRect) -> CGRect {
        let safe = visibleFrame.insetBy(dx: Self.screenMargin, dy: Self.screenMargin)
        let width = min(statusSize.width, max(0, safe.width))
        let height = min(statusSize.height, max(0, safe.height))
        let rawX = (pinFrame.midX - width / 2).rounded()
        let x = max(safe.minX, min(rawX, safe.maxX - width))

        let aboveY = pinFrame.maxY + Self.statusGap
        let belowY = pinFrame.minY - Self.statusGap - height
        let preferAbove = toolbarBelow
        var y: CGFloat
        if preferAbove {
            y = aboveY + height <= safe.maxY ? aboveY : max(safe.minY, toolbarFrame.minY - Self.statusGap - height)
        } else {
            y = belowY >= safe.minY ? belowY : min(safe.maxY - height, toolbarFrame.maxY + Self.statusGap)
        }
        var rect = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        if rect.intersects(closeFrame) {
            let shiftedAbove = max(pinFrame.maxY, closeFrame.maxY) + Self.statusGap
            let shiftedBelow = min(pinFrame.minY, closeFrame.minY) - Self.statusGap - height
            if preferAbove && shiftedAbove + height <= safe.maxY {
                rect.origin.y = shiftedAbove.rounded()
            } else if shiftedBelow >= safe.minY {
                rect.origin.y = shiftedBelow.rounded()
            }
        }
        return rect
    }

    /// Returns true if the screen-space pointer lies inside the pin, either external HUD panel,
    /// or the narrow gap bridging the pin to the toolbar or close button.
    func isPointInHoverZone(_ point: CGPoint, pinFrame: CGRect) -> Bool {
        let paddedPin = pinFrame.insetBy(dx: -2, dy: -2)
        if paddedPin.contains(point) || toolbarFrame.insetBy(dx: -2, dy: -2).contains(point)
            || closeFrame.insetBy(dx: -2, dy: -2).contains(point) {
            return true
        }
        if Self.bridgeRect(from: pinFrame, to: toolbarFrame).contains(point) {
            return true
        }
        if Self.bridgeRect(from: pinFrame, to: closeFrame).contains(point) {
            return true
        }
        return false
    }

    private static func bridgeRect(from a: CGRect, to b: CGRect) -> CGRect {
        let minX = min(a.minX, b.minX)
        let maxX = max(a.maxX, b.maxX)
        let minY = min(a.minY, b.minY)
        let maxY = max(a.maxY, b.maxY)
        if b.maxY <= a.minY {
            return CGRect(x: minX, y: b.maxY - 2, width: maxX - minX, height: (a.minY - b.maxY) + 4)
        }
        if b.minY >= a.maxY {
            return CGRect(x: minX, y: a.maxY - 2, width: maxX - minX, height: (b.minY - a.maxY) + 4)
        }
        if b.minX >= a.maxX {
            return CGRect(x: a.maxX - 2, y: minY, width: (b.minX - a.maxX) + 4, height: maxY - minY)
        }
        if b.maxX <= a.minX {
            return CGRect(x: b.maxX - 2, y: minY, width: (a.minX - b.maxX) + 4, height: maxY - minY)
        }
        return a.union(b)
    }
}

@MainActor
@Observable
private final class ScreenshotPinState {
    var isHovered = false
    var isMenuOpen = false
    var isFocused = false
    var isCollapsed = false
    var pillTier: ScreenshotPinBottomPillTier = .full
    var showsOCRButton = false
    var zoomScale: CGFloat = 1.0
    var opacityValue: CGFloat = 1.0
    var statusBadgeText: String?

    var zoomPercent: Int { Int((zoomScale * 100).rounded()) }
    var opacityPercent: Int { Int((opacityValue * 100).rounded()) }
}

struct ScreenshotPinPlacement {
    let baseSize: CGSize
    let zoom: CGFloat
    let frame: CGRect

    init(naturalSize: CGSize, initialScreenRect: CGRect?, visibleFrame: CGRect) {
        if let initial = initialScreenRect, !initial.isEmpty {
            baseSize = initial.size
            zoom = 1
            frame = initial
            return
        }
        // Scale both dimensions together. Independent minimums stretch panoramic captures.
        baseSize = naturalSize
        zoom = min(1, visibleFrame.width * 0.92 / naturalSize.width, visibleFrame.height * 0.92 / naturalSize.height)
        let size = CGSize(width: naturalSize.width * zoom, height: naturalSize.height * zoom)
        frame = CGRect(x: (visibleFrame.midX - size.width / 2).rounded(),
                       y: (visibleFrame.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }
}

@MainActor
final class ScreenshotPinWindowController {
    let id: UUID
    private let artwork: ScreenshotArtwork?
    private let cgImage: CGImage
    private let label: String?
    private let baseLogicalSize: CGSize
    private var expandedFrame: CGRect?
    private var statusBadgeTimer: Timer?
    private var hoverHideTimer: Timer?
    private var isEditing = false
    private var isCanvasHovered = false
    private var isExternalToolbarHovered = false
    private var isExternalCloseHovered = false
    private var lastExternalLayout: ScreenshotPinHUDLayout?
    private let state = ScreenshotPinState()
    private let moreMenu = ScreenshotPinMenu()
    private let panel: ScreenshotPinPanel
    private let canvasView: ScreenshotPinCanvasView
    private(set) var externalToolbarPanel: NSPanel?
    private(set) var externalClosePanel: NSPanel?
    private(set) var externalStatusPanel: NSPanel?
    private var externalToolbarHost: PinInteractiveHostView<PinBottomPillHUD>?
    private var externalCloseHost: PinInteractiveHostView<PinCloseButtonHUD>?
    private var externalStatusHost: PinPassthroughBadgeHostView<PinStatusBadgeHUD>?
    private let callbacks: ScreenshotPinCallbacks
    private let onClose: (UUID) -> Void
    private let onCloseAll: () -> Void

    init(
        id: UUID,
        image: CGImage,
        artwork: ScreenshotArtwork?,
        label: String?,
        initialScreenRect: CGRect?,
        callbacks: ScreenshotPinCallbacks,
        makePanel: (CGRect) -> ScreenshotPinPanel = { ScreenshotPinPanel(contentRect: $0) },
        onClose: @escaping (UUID) -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.id = id
        self.artwork = artwork
        self.cgImage = image
        self.label = label
        self.callbacks = callbacks
        self.onClose = onClose
        self.onCloseAll = onCloseAll

        let pointer = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let scale = targetScreen?.backingScaleFactor ?? 2.0
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let placement = ScreenshotPinPlacement(
            naturalSize: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale),
            initialScreenRect: initialScreenRect, visibleFrame: visible
        )
        baseLogicalSize = placement.baseSize
        state.zoomScale = placement.zoom
        let targetRect = placement.frame
        let panel = makePanel(targetRect)
        let canvas = ScreenshotPinCanvasView(frame: CGRect(origin: .zero, size: targetRect.size), image: image, state: state)
        self.panel = panel
        self.canvasView = canvas

        panel.onKeyChange = { [weak self] isKey in
            self?.state.isFocused = isKey
            self?.canvasView.needsDisplay = true
        }
        panel.onFrameDidMove = { [weak self] in
            self?.repositionExternalHUD()
        }
        canvas.onHoverChanged = { [weak self] hovered in
            self?.handleCanvasHoverChanged(hovered)
        }
        canvas.onZoomDelta = { [weak self] deltaY in
            self?.applyZoom(deltaY: deltaY)
        }
        canvas.onOpacityDelta = { [weak self] deltaY in
            self?.adjustOpacity(deltaY: deltaY)
        }
        canvas.onDoubleClick = { [weak self] in
            self?.toggleCollapse()
        }
        canvas.onContextMenu = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }
        canvas.onRequestClose = { [weak self] in
            self?.dismiss()
        }

        let closeView = makeCloseButtonHUD(showsLegacyShadow: true)
        let statusView = makeStatusBadgeHUD(showsLegacyShadow: true)
        let bottomPillView = makeBottomPillHUD(showsLegacyShadow: true)
        let ocrView = PinOCRButtonHUD(state: state) { [weak self] in self?.edit(.ocr) }
        canvas.installHUDControls(
            closeView: closeView,
            statusView: statusView,
            bottomPillView: bottomPillView,
            ocrView: ocrView
        )

        panel.contentView = canvas
        panel.invalidateShadow()
    }

    private func makeCloseButtonHUD(showsLegacyShadow: Bool) -> PinCloseButtonHUD {
        PinCloseButtonHUD(state: state, showsLegacyShadow: showsLegacyShadow) { [weak self] in self?.dismiss() }
    }

    private func makeStatusBadgeHUD(showsLegacyShadow: Bool) -> PinStatusBadgeHUD {
        PinStatusBadgeHUD(state: state, showsLegacyShadow: showsLegacyShadow)
    }

    private func makeBottomPillHUD(showsLegacyShadow: Bool) -> PinBottomPillHUD {
        PinBottomPillHUD(
            state: state,
            showsLegacyShadow: showsLegacyShadow,
            onCycleOpacity: { [weak self] in self?.cycleOpacity() },
            onEdit: { [weak self] in self?.edit($0) },
            onCopy: { [weak self] in
                guard let self else { return }
                self.callbacks.onCopy(self.cgImage)
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.callbacks.onSave(self.cgImage, self.label)
            },
            onAskAI: { [weak self] in
                guard let self else { return }
                self.callbacks.onAskAI(self.cgImage, self.label)
            },
            onShowMoreMenu: { [weak self] anchor in
                guard let self else { return }
                self.moreMenu.show(from: anchor, items: self.moreMenuItems) { [weak self] open in
                    guard let self else { return }
                    self.state.isMenuOpen = open
                    self.canvasView.needsLayout = true
                    if open {
                        self.cancelHoverHideTimer()
                    } else {
                        self.evaluateHoverStateAfterChange()
                    }
                }
            },
            onHideMoreMenu: { [weak self] in self?.moreMenu.dismiss() },
            onResetZoom: { [weak self] in
                self?.resetZoom()
            }
        )
    }

    private var usesExternalHUD: Bool {
        ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: panel.frame.size, isCollapsed: state.isCollapsed)
    }

    private func targetVisibleFrame() -> CGRect {
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? panel.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func handleCanvasHoverChanged(_ hovered: Bool) {
        isCanvasHovered = hovered
        evaluateHoverStateAfterChange()
    }

    private func handleExternalToolbarHoverChanged(_ hovered: Bool) {
        isExternalToolbarHovered = hovered
        evaluateHoverStateAfterChange()
    }

    private func handleExternalCloseHoverChanged(_ hovered: Bool) {
        isExternalCloseHovered = hovered
        evaluateHoverStateAfterChange()
    }

    private func evaluateHoverStateAfterChange() {
        let directlyHovered = isCanvasHovered || isExternalToolbarHovered || isExternalCloseHovered
        if directlyHovered || state.isMenuOpen {
            cancelHoverHideTimer()
            if !state.isHovered {
                state.isHovered = true
                canvasView.needsLayout = true
                canvasView.needsDisplay = true
            }
            syncExternalHUD()
            return
        }

        if !usesExternalHUD {
            cancelHoverHideTimer()
            setHoveredFalse()
            return
        }

        // In external HUD mode, keep controls alive briefly so the pointer can cross the gap
        // between the pin and the external toolbar or close button.
        scheduleHoverHideCheck()
    }

    private func cancelHoverHideTimer() {
        hoverHideTimer?.invalidate()
        hoverHideTimer = nil
    }

    private func scheduleHoverHideCheck() {
        cancelHoverHideTimer()
        hoverHideTimer = Timer.scheduledTimer(withTimeInterval: 0.24, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkExternalHoverGraceExpiry()
            }
        }
    }

    private func checkExternalHoverGraceExpiry() {
        hoverHideTimer = nil
        guard !state.isMenuOpen else { return }
        if isCanvasHovered || isExternalToolbarHovered || isExternalCloseHovered { return }
        if let layout = lastExternalLayout, layout.isPointInHoverZone(NSEvent.mouseLocation, pinFrame: panel.frame) {
            scheduleHoverHideCheck()
            return
        }
        setHoveredFalse()
    }

    private func setHoveredFalse() {
        if state.isHovered {
            state.isHovered = false
            canvasView.needsLayout = true
            canvasView.needsDisplay = true
        }
        syncExternalHUD()
    }

    private func ensureExternalHUDPanels() {
        if externalToolbarPanel == nil {
            let host = PinInteractiveHostView(rootView: makeBottomPillHUD(showsLegacyShadow: false))
            host.sizingOptions = []
            let container = PinExternalHoverContainerView(hostedView: host)
            container.onHoverChanged = { [weak self] hovered in
                self?.handleExternalToolbarHoverChanged(hovered)
            }
            let child = makeExternalPanel(contentView: container, ignoresMouseEvents: false)
            externalToolbarHost = host
            externalToolbarPanel = child
        }
        if externalClosePanel == nil {
            let host = PinInteractiveHostView(rootView: makeCloseButtonHUD(showsLegacyShadow: false))
            host.sizingOptions = []
            let container = PinExternalHoverContainerView(hostedView: host)
            container.onHoverChanged = { [weak self] hovered in
                self?.handleExternalCloseHoverChanged(hovered)
            }
            let child = makeExternalPanel(contentView: container, ignoresMouseEvents: false)
            externalCloseHost = host
            externalClosePanel = child
        }
    }

    private func ensureExternalStatusPanel() {
        guard externalStatusPanel == nil else { return }
        let host = PinPassthroughBadgeHostView(rootView: makeStatusBadgeHUD(showsLegacyShadow: false))
        host.sizingOptions = []
        let container = PinExternalHoverContainerView(hostedView: host)
        let child = makeExternalPanel(contentView: container, ignoresMouseEvents: true)
        externalStatusHost = host
        externalStatusPanel = child
    }

    private func makeExternalPanel(contentView: NSView, ignoresMouseEvents: Bool) -> NSPanel {
        let child = PinExternalHUDPanel(contentRect: CGRect(x: 0, y: 0, width: 32, height: 32))
        child.level = panel.level
        child.collectionBehavior = panel.collectionBehavior
        child.appearance = panel.effectiveAppearance
        child.ignoresMouseEvents = ignoresMouseEvents
        child.contentView = contentView
        return child
    }

    private func syncExternalHUD() {
        let external = usesExternalHUD
        let showControls = external && (state.isHovered || state.isMenuOpen)
        let showStatus = external && state.statusBadgeText != nil

        if !showControls {
            hideExternalPanel(externalToolbarPanel)
            hideExternalPanel(externalClosePanel)
            isExternalToolbarHovered = false
            isExternalCloseHovered = false
            lastExternalLayout = nil
        }

        if showControls || showStatus {
            let visible = targetVisibleFrame()
            let tier = ScreenshotPinBottomPillTier.forAvailableWidth(visible.width - 32)
            if state.pillTier != tier { state.pillTier = tier }
            if state.showsOCRButton { state.showsOCRButton = false }

            ensureExternalHUDPanels()
            let toolbarSize = measuredExternalToolbarSize(maxWidth: max(152, visible.width - 16))
            let layout = ScreenshotPinHUDLayout(
                pinFrame: panel.frame,
                visibleFrame: visible,
                toolbarSize: toolbarSize,
                closeSize: ScreenshotPinHUDLayout.closeButtonSize
            )
            lastExternalLayout = layout

            if showControls {
                if let toolbarPanel = externalToolbarPanel, let toolbarHost = externalToolbarHost {
                    presentExternalPanel(toolbarPanel, frame: layout.toolbarFrame)
                    toolbarPanel.contentView?.layoutSubtreeIfNeeded()
                    toolbarHost.layoutSubtreeIfNeeded()
                }
                if let closePanel = externalClosePanel, let closeHost = externalCloseHost {
                    presentExternalPanel(closePanel, frame: layout.closeFrame)
                    closePanel.contentView?.layoutSubtreeIfNeeded()
                    closeHost.layoutSubtreeIfNeeded()
                }
            }

            if showStatus {
                ensureExternalStatusPanel()
                if let statusPanel = externalStatusPanel, let statusHost = externalStatusHost {
                    let fit = SurfacePanel.fittingSize(
                        of: makeStatusBadgeHUD(showsLegacyShadow: false),
                        maxWidth: max(100, visible.width - 32)
                    )
                    let statusSize = CGSize(width: max(100, ceil(fit.width) + 8), height: max(32, ceil(fit.height) + 6))
                    let statusFrame = layout.statusFrame(for: statusSize, pinFrame: panel.frame, visibleFrame: visible)
                    presentExternalPanel(statusPanel, frame: statusFrame)
                    statusPanel.contentView?.layoutSubtreeIfNeeded()
                    statusHost.layoutSubtreeIfNeeded()
                }
            } else {
                hideExternalPanel(externalStatusPanel)
            }
        } else {
            hideExternalPanel(externalStatusPanel)
        }
    }

    private func measuredExternalToolbarSize(maxWidth: CGFloat) -> CGSize {
        let fit = SurfacePanel.fittingSize(
            of: makeBottomPillHUD(showsLegacyShadow: false),
            maxWidth: maxWidth
        )
        return CGSize(width: max(152, ceil(fit.width) + 8), height: max(40, ceil(fit.height) + 6))
    }

    private func presentExternalPanel(_ child: NSPanel, frame: CGRect) {
        child.appearance = panel.effectiveAppearance
        child.level = panel.level
        if abs(child.frame.minX - frame.minX) > 0.5
            || abs(child.frame.minY - frame.minY) > 0.5
            || abs(child.frame.width - frame.width) > 0.5
            || abs(child.frame.height - frame.height) > 0.5 {
            child.setFrame(frame, display: true)
        }
        guard panel.isVisible else { return }
        if child.parent !== panel {
            panel.addChildWindow(child, ordered: .above)
        }
        if !child.isVisible {
            child.orderFront(nil)
        }
        child.invalidateShadow()
    }

    private func hideExternalPanel(_ child: NSPanel?) {
        guard let child else { return }
        if child.parent === panel {
            panel.removeChildWindow(child)
        }
        if child.isVisible {
            child.orderOut(nil)
        }
    }

    private func repositionExternalHUD() {
        guard usesExternalHUD, (state.isHovered || state.isMenuOpen || state.statusBadgeText != nil) else { return }
        syncExternalHUD()
    }

    func show() {
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func dismiss() {
        isEditing = false
        hide()
        onClose(id)
    }

    private func hide() {
        moreMenu.dismiss(animated: false)
        cancelHoverHideTimer()
        statusBadgeTimer?.invalidate()
        statusBadgeTimer = nil
        state.statusBadgeText = nil
        isCanvasHovered = false
        isExternalToolbarHovered = false
        isExternalCloseHovered = false
        state.isHovered = false
        state.isMenuOpen = false
        lastExternalLayout = nil
        hideExternalPanel(externalToolbarPanel)
        hideExternalPanel(externalClosePanel)
        hideExternalPanel(externalStatusPanel)
        canvasView.needsLayout = true
        ScreenshotTooltipPresenter.shared.hide()
        panel.orderOut(nil)
    }

    private func applyZoom(deltaY: CGFloat) {
        guard !state.isCollapsed else { return }
        if state.isMenuOpen { moreMenu.dismiss(animated: false) }
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        let nextScale = min(max(0.25, state.zoomScale * factor), 4.0)
        guard abs(nextScale - state.zoomScale) > 0.001 else { return }
        state.zoomScale = nextScale

        let current = panel.frame
        let minWidth = min(80, max(16, baseLogicalSize.width))
        let minHeight = min(56, max(16, baseLogicalSize.height))
        let newSize = CGSize(
            width: max(minWidth, (baseLogicalSize.width * nextScale).rounded()),
            height: max(minHeight, (baseLogicalSize.height * nextScale).rounded())
        )
        let newOrigin = CGPoint(
            x: (current.midX - newSize.width / 2).rounded(),
            y: (current.midY - newSize.height / 2).rounded()
        )
        panel.setFrame(CGRect(origin: newOrigin, size: newSize), display: true)
        panel.invalidateShadow()
        canvasView.needsLayout = true
        syncExternalHUD()
        showStatusBadge(L10n.format("缩放: %d%%", state.zoomPercent))
    }

    private func resetZoom() {
        if state.isCollapsed { toggleCollapse() }
        state.zoomScale = 1.0
        let current = panel.frame
        let origin = CGPoint(
            x: (current.midX - baseLogicalSize.width / 2).rounded(),
            y: (current.midY - baseLogicalSize.height / 2).rounded()
        )
        panel.setFrame(CGRect(origin: origin, size: baseLogicalSize), display: true)
        panel.invalidateShadow()
        canvasView.needsLayout = true
        syncExternalHUD()
        showStatusBadge(L10n.format("缩放: %d%%", 100))
    }

    private func adjustOpacity(deltaY: CGFloat) {
        let step: CGFloat = deltaY > 0 ? 0.05 : -0.05
        setOpacity(min(max(0.2, state.opacityValue + step), 1.0))
    }

    private func cycleOpacity() {
        let levels = ScreenshotPinMenu.opacityLevels.map { CGFloat($0) / 100 }
        let current = state.opacityValue
        let next = levels.first(where: { $0 < current - 0.04 }) ?? 1.0
        setOpacity(next)
    }

    private func setOpacity(_ alpha: CGFloat) {
        let clamped = min(max(0.2, alpha), 1.0)
        state.opacityValue = clamped
        panel.alphaValue = clamped
        showStatusBadge(L10n.format("不透明度: %d%%", state.opacityPercent))
    }

    private func showStatusBadge(_ text: String) {
        state.statusBadgeText = text
        canvasView.needsLayout = true
        syncExternalHUD()
        statusBadgeTimer?.invalidate()
        statusBadgeTimer = Timer.scheduledTimer(withTimeInterval: 1.3, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.state.statusBadgeText = nil
                self?.canvasView.needsLayout = true
                self?.syncExternalHUD()
            }
        }
    }

    private func toggleCollapse() {
        if state.isCollapsed {
            state.isCollapsed = false
            canvasView.needsLayout = true
            canvasView.needsDisplay = true
            if let expandedFrame {
                panel.setFrame(expandedFrame, display: true)
            }
        } else {
            expandedFrame = panel.frame
            state.isCollapsed = true
            canvasView.needsLayout = true
            canvasView.needsDisplay = true
            let collapsedSize = CGSize(width: 156, height: 38)
            let origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - collapsedSize.height)
            panel.setFrame(CGRect(origin: origin, size: collapsedSize), display: true)
        }
        syncExternalHUD()
        panel.invalidateShadow()
    }

    private var editorOriginScreenRect: CGRect? {
        guard !state.isCollapsed else { return nil }
        let frame = panel.frame
        guard let artwork, artwork.beautify.isActive else { return frame }
        let layout = ScreenshotBeautifyLayout(image: artwork.image, settings: artwork.beautify)
        guard layout.canvas.width > 0, layout.canvas.height > 0 else { return frame }
        let scaleX = frame.width / layout.canvas.width
        let scaleY = frame.height / layout.canvas.height
        return CGRect(
            x: frame.minX + layout.frame.minX * scaleX,
            y: frame.minY + layout.frame.minY * scaleY,
            width: layout.frame.width * scaleX,
            height: layout.frame.height * scaleY
        )
    }

    func edit(_ mode: ScreenshotEditorPanelMode) {
        guard !isEditing else { return }
        let originScreenRect = editorOriginScreenRect
        isEditing = true
        hide()
        callbacks.onEdit(cgImage, label, artwork, mode, originScreenRect) { [weak self] reason in
            guard let self, self.isEditing else { return }
            self.isEditing = false
            if reason == .pin {
                self.onClose(self.id)
            } else {
                self.show()
            }
        }
    }

    /// Actions not already exposed as visible buttons on the hover HUD.
    private var moreMenuItems: [ScreenshotPinMenu.Item] {
        var overflow: [ScreenshotPinMenu.Item] = []
        if state.pillTier != .full {
            overflow.append(.action(L10n.text("保存图片"), "arrow.down.to.line") { [weak self] in
                guard let self else { return }
                self.callbacks.onSave(self.cgImage, self.label)
            })
        }
        if !state.showsOCRButton {
            overflow.append(.action(L10n.text("提取文字"), LauncherFunctionIcon.Kind.screenshotOCR.symbol) { [weak self] in
                self?.edit(.ocr)
            })
        }
        if state.pillTier == .compact {
            overflow.append(.action(L10n.text("问 Asky"), "sparkles") { [weak self] in
                guard let self else { return }
                self.callbacks.onAskAI(self.cgImage, self.label)
            })
        }

        var items = overflow
        if !overflow.isEmpty { items.append(.divider) }
        if state.pillTier != .full {
            items.append(.opacity(state.opacityValue) { [weak self] in self?.setOpacity($0) })
            items.append(.action(L10n.text("重置大小"), "arrow.counterclockwise") { [weak self] in self?.resetZoom() })
        }
        items.append(.action(state.isCollapsed ? L10n.text("展开贴图") : L10n.text("折叠贴图"),
                             state.isCollapsed ? "arrow.up.left.and.arrow.down.right" : "fullscreen.exit") { [weak self] in
            self?.toggleCollapse()
        })
        items.append(.divider)
        items.append(.action(L10n.text("关闭全部贴图"), "rectangle.stack.badge.minus", destructive: true) { [weak self] in
            self?.onCloseAll()
        })
        return items
    }

    private var contextMenuItems: [ScreenshotPinMenu.Item] {
        [
            .action(L10n.text("编辑标注"), "edit-3") { [weak self] in self?.edit(.none) },
            .action(L10n.text("美化"), "magic-3") { [weak self] in self?.edit(.beautify) },
            .action(L10n.text("复制图片"), "copy") { [weak self] in
                guard let self else { return }
                self.callbacks.onCopy(self.cgImage)
            },
            .action(L10n.text("保存图片"), "arrow.down.to.line") { [weak self] in
                guard let self else { return }
                self.callbacks.onSave(self.cgImage, self.label)
            },
            .action(L10n.text("提取文字"), LauncherFunctionIcon.Kind.screenshotOCR.symbol) { [weak self] in self?.edit(.ocr) },
            .action(L10n.text("问 Asky"), "sparkles") { [weak self] in
                guard let self else { return }
                self.callbacks.onAskAI(self.cgImage, self.label)
            },
            .divider,
            .opacity(state.opacityValue) { [weak self] in self?.setOpacity($0) },
            .action(L10n.text("重置大小"), "arrow.counterclockwise") { [weak self] in self?.resetZoom() },
            .action(state.isCollapsed ? L10n.text("展开贴图") : L10n.text("折叠贴图"),
                    state.isCollapsed ? "arrow.up.left.and.arrow.down.right" : "fullscreen.exit") { [weak self] in
                self?.toggleCollapse()
            },
            .divider,
            .action(L10n.text("关闭贴图"), "xmark", destructive: true) { [weak self] in self?.dismiss() },
            .action(L10n.text("关闭全部贴图"), "rectangle.stack.badge.minus", destructive: true) { [weak self] in self?.onCloseAll() },
        ]
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        for item in contextMenuItems {
            switch item {
            case .action(let title, let icon, _, let handler):
                let action = menuItem(title) { handler() }
                action.image = MingCute.image(icon)
                menu.addItem(action)
            case .divider:
                menu.addItem(.separator())
            case .opacity(let value, let apply):
                let opacity = NSMenuItem(title: L10n.text("透明度"), action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for percent in ScreenshotPinMenu.opacityLevels {
                    let level = CGFloat(percent) / 100
                    let entry = menuItem("\(percent)%") { apply(level) }
                    if abs(value - level) < 0.05 { entry.state = .on }
                    submenu.addItem(entry)
                }
                opacity.submenu = submenu
                menu.addItem(opacity)
            }
        }
        return menu
    }

    private func menuItem(_ title: String, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let box = PinMenuActionBox(handler: handler)
        let item = NSMenuItem(title: title, action: #selector(PinMenuActionBox.invoke), keyEquivalent: "")
        item.target = box
        item.representedObject = box
        return item
    }
}

private final class PinMenuActionBox: NSObject {
    let handler: @MainActor () -> Void
    init(handler: @escaping @MainActor () -> Void) { self.handler = handler }
    @MainActor @objc func invoke() { handler() }
}

class ScreenshotPinPanel: NSPanel {
    var onKeyChange: ((Bool) -> Void)?
    var onFrameDidMove: (() -> Void)?

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowDidMove),
            name: NSWindow.didMoveNotification,
            object: self
        )
    }

    @objc private func handleWindowDidMove() {
        onFrameDidMove?()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        onKeyChange?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyChange?(false)
    }
}

private final class PinExternalHUDPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Canvas View (1:1 Image + Brand Border + Drag/Zoom/Opacity)

private final class ScreenshotPinCanvasView: NSView {
    private let cgImage: CGImage
    private let state: ScreenshotPinState
    private var trackingAreaRef: NSTrackingArea?
    private var closeHost: PinInteractiveHostView<PinCloseButtonHUD>?
    private var statusHost: PinPassthroughBadgeHostView<PinStatusBadgeHUD>?
    private var bottomPillHost: PinInteractiveHostView<PinBottomPillHUD>?
    private var ocrHost: PinInteractiveHostView<PinOCRButtonHUD>?

    var onHoverChanged: ((Bool) -> Void)?
    var onZoomDelta: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onContextMenu: (() -> NSMenu)?
    var onRequestClose: (() -> Void)?

    init(frame: CGRect, image: CGImage, state: ScreenshotPinState) {
        self.cgImage = image
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        observeBrandColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func observeBrandColor() {
        withObservationTracking {
            _ = BrandTheme.shared.color
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.needsDisplay = true
                self.observeBrandColor()
            }
        }
    }

    override var acceptsFirstResponder: Bool { true }

    func installHUDControls(
        closeView: PinCloseButtonHUD,
        statusView: PinStatusBadgeHUD,
        bottomPillView: PinBottomPillHUD,
        ocrView: PinOCRButtonHUD
    ) {
        closeHost?.removeFromSuperview()
        statusHost?.removeFromSuperview()
        bottomPillHost?.removeFromSuperview()
        ocrHost?.removeFromSuperview()

        let close = PinInteractiveHostView(rootView: closeView)
        let status = PinPassthroughBadgeHostView(rootView: statusView)
        let bottom = PinInteractiveHostView(rootView: bottomPillView)
        let ocr = PinInteractiveHostView(rootView: ocrView)

        addSubview(status)
        addSubview(bottom)
        addSubview(ocr)
        addSubview(close)

        closeHost = close
        statusHost = status
        bottomPillHost = bottom
        ocrHost = ocr
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let externalHUD = ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: bounds.size, isCollapsed: state.isCollapsed)
        let showControls = state.isHovered || state.isMenuOpen
        let showClose = (!externalHUD && showControls) || state.isCollapsed
        let showBottom = !externalHUD && showControls && !state.isCollapsed

        if let closeHost {
            closeHost.isHidden = !showClose
            let size = ScreenshotPinHUDLayout.closeButtonSize
            let insetY: CGFloat = state.isCollapsed ? (bounds.height - size.height) / 2 : 7
            let insetX: CGFloat = 7
            closeHost.frame = CGRect(
                x: max(2, bounds.maxX - insetX - size.width),
                y: max(2, bounds.maxY - insetY - size.height),
                width: size.width,
                height: size.height
            )
        }

        if let statusHost {
            let hasBadge = !externalHUD && !state.isCollapsed && state.statusBadgeText != nil
            statusHost.isHidden = !hasBadge
            if hasBadge {
                statusHost.layoutSubtreeIfNeeded()
                let fit = statusHost.fittingSize
                let width = min(max(0, bounds.width - 20), max(100, fit.width + 8))
                let height = max(32, fit.height + 6)
                statusHost.frame = CGRect(
                    x: ((bounds.width - width) / 2).rounded(),
                    y: max(8, bounds.maxY - 8 - height),
                    width: width,
                    height: height
                )
            }
        }

        let ocrSize = CGSize(width: 38, height: 38)
        var bottomPillWidth: CGFloat = 0

        if let bottomPillHost {
            bottomPillHost.isHidden = !showBottom
            if !bottomPillHost.isHidden {
                let tier = ScreenshotPinBottomPillTier.forAvailableWidth(bounds.width - 16)
                if state.pillTier != tier { state.pillTier = tier }
                bottomPillHost.layoutSubtreeIfNeeded()
                let fit = bottomPillHost.fittingSize
                let width = min(bounds.width - 16, ceil(fit.width) + 8)
                let height = max(40, fit.height + 6)
                bottomPillWidth = width
                bottomPillHost.frame = CGRect(
                    x: ((bounds.width - width) / 2).rounded(),
                    y: 8,
                    width: width,
                    height: height
                )
            }
        }

        if let ocrHost {
            let enoughRoomBesidePill = (bounds.width - bottomPillWidth) / 2 >= ocrSize.width + 14
            let showsOCR = showBottom && enoughRoomBesidePill && bounds.height >= 80
            if !externalHUD && state.showsOCRButton != showsOCR { state.showsOCRButton = showsOCR }
            ocrHost.isHidden = !showsOCR
            if !ocrHost.isHidden {
                ocrHost.frame = CGRect(
                    x: max(6, bounds.maxX - 8 - ocrSize.width),
                    y: 9,
                    width: ocrSize.width,
                    height: ocrSize.height
                )
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        if let onHoverChanged {
            onHoverChanged(true)
        } else {
            state.isHovered = true
            needsLayout = true
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let onHoverChanged {
            onHoverChanged(false)
        } else {
            state.isHovered = false
            needsLayout = true
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.1 else { return }
        if event.modifierFlags.contains(.option) {
            onOpacityDelta?(delta)
        } else {
            onZoomDelta?(delta)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape closes focused pin window
            onRequestClose?()
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cornerRadius = ScreenshotPinBorderStyle.cornerRadius(for: bounds.size)
        let outerPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()

        if state.isCollapsed {
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 0.92))
            ctx.fill(bounds)
            let label = L10n.text("已折叠贴图") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            ]
            let size = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: 12, y: (bounds.height - size.height) / 2), withAttributes: attrs)
        } else {
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: bounds)
        }
        ctx.restoreGState()

        // Always render a crisp brand-colored border around pinned screenshots so they stand out immediately.
        let isActive = state.isHovered || state.isFocused
        let border = ScreenshotPinBorderStyle.resolved(
            isActive: isActive,
            isCollapsed: state.isCollapsed,
            size: bounds.size
        )
        let inset = border.lineWidth / 2
        let borderRect = bounds.insetBy(dx: inset, dy: inset)
        if borderRect.width > 0, borderRect.height > 0 {
            let borderCorner = min(max(0, cornerRadius - inset), borderRect.width / 2, borderRect.height / 2)
            let borderPath = CGPath(
                roundedRect: borderRect,
                cornerWidth: borderCorner,
                cornerHeight: borderCorner,
                transform: nil
            )
            var strokeColor: CGColor = border.color.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                strokeColor = border.color.cgColor
            }
            ctx.saveGState()
            ctx.addPath(borderPath)
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(border.lineWidth)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

/// Hosts an individual compact HUD control (close button, bottom pill, or OCR button)
/// without covering the rest of the image, so window dragging stays native everywhere else.
private final class PinInteractiveHostView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Wraps an external HUD SwiftUI host inside a plain NSView container so SwiftUI
/// never auto-resizes the owning panel, while tracking pointer enter/exit for hover bridging.
private final class PinExternalHoverContainerView: NSView {
    private let hostedView: NSView
    private var trackingAreaRef: NSTrackingArea?
    var onHoverChanged: ((Bool) -> Void)?

    init(hostedView: NSView) {
        self.hostedView = hostedView
        super.init(frame: .zero)
        hostedView.autoresizingMask = [.width, .height]
        addSubview(hostedView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        hostedView.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

/// Non-interactive floating status pill (opacity/zoom badge) that never intercepts clicks or drags.
private final class PinPassthroughBadgeHostView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 1Capture-Style Hover Glass HUD

private struct PinCloseButtonHUD: View {
    @Bindable var state: ScreenshotPinState
    var showsLegacyShadow: Bool = true
    let onClose: () -> Void

    var body: some View {
        PinGlassCircleButton(
            symbol: "xmark",
            iconSize: 12.5,
            diameter: 28,
            tooltip: L10n.text("关闭贴图"),
            shortcut: "Esc",
            showsLegacyShadow: showsLegacyShadow,
            action: onClose
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PinStatusBadgeHUD: View {
    @Bindable var state: ScreenshotPinState
    var showsLegacyShadow: Bool = true

    var body: some View {
        if let badge = state.statusBadgeText {
            Text(badge)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(ThemeColor.kText)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .nativeGlassBackground(
                    in: Capsule(),
                    followsLiquidGlassSetting: true,
                    matchesActiveAppearance: true
                )
                .modifier(ConditionalLegacyFloatingShadow(enabled: showsLegacyShadow, radius: 10, y: 3))
        }
    }
}

private struct PinBottomPillHUD: View {
    @Bindable var state: ScreenshotPinState
    var showsLegacyShadow: Bool = true
    let onCycleOpacity: () -> Void
    let onEdit: (ScreenshotEditorPanelMode) -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onAskAI: () -> Void
    let onShowMoreMenu: (SettingsMoreMenuAnchorView) -> Void
    let onHideMoreMenu: () -> Void
    let onResetZoom: () -> Void

    private var moreButton: some View {
        PinMoreButton(isOpen: state.isMenuOpen, onOpen: onShowMoreMenu, onClose: onHideMoreMenu)
    }

    var body: some View {
        HStack(spacing: 2) {
            if state.pillTier == .full {
                PinGlassPillButton(symbol: "eye", tooltip: L10n.text("透明度"), action: onCycleOpacity)
            }
            PinGlassPillButton(symbol: "edit-3", tooltip: L10n.text("编辑标注")) { onEdit(.none) }
            PinGlassPillButton(symbol: "magic-3", tooltip: L10n.text("美化")) { onEdit(.beautify) }
            PinGlassPillButton(symbol: "copy", tooltip: L10n.text("复制"), action: onCopy)
            if state.pillTier == .full {
                PinGlassPillButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存"), action: onSave)
            }
            if state.pillTier != .compact {
                PinGlassPillButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)
            }
            moreButton
            if state.pillTier == .full {
                PinZoomPercentButton(percent: state.zoomPercent, action: onResetZoom)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .fixedSize()
        .nativeGlassBackground(
            in: Capsule(),
            interactive: true,
            followsLiquidGlassSetting: true,
            matchesActiveAppearance: true
        )
        .modifier(ConditionalLegacyFloatingShadow(enabled: showsLegacyShadow, radius: 12, y: 4))
    }
}

private struct PinMoreButton: View {
    let isOpen: Bool
    let onOpen: (SettingsMoreMenuAnchorView) -> Void
    let onClose: () -> Void
    @State private var anchor = SettingsMoreMenuAnchorBox()

    var body: some View {
        PinGlassPillButton(symbol: "ellipsis.vertical", tooltip: L10n.text("更多"), action: open)
            .opacity(isOpen ? 0 : 1)
            .allowsHitTesting(!isOpen)
            .background {
                SettingsMoreMenuAnchorReader(box: anchor, titles: [], isMenuOpen: isOpen,
                                             onOpen: open, onClose: onClose, onHover: { _ in })
                    .allowsHitTesting(false)
            }
    }

    private func open() {
        if let view = anchor.view { onOpen(view) }
    }
}

private struct PinOCRButtonHUD: View {
    @Bindable var state: ScreenshotPinState
    let onOCR: () -> Void

    var body: some View {
        PinGlassCircleButton(symbol: LauncherFunctionIcon.Kind.screenshotOCR.symbol, iconSize: 16, diameter: 34,
                             tooltip: L10n.text("提取文字"), action: onOCR)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ConditionalLegacyFloatingShadow: ViewModifier {
    let enabled: Bool
    let radius: CGFloat
    let y: CGFloat

    func body(content: Content) -> some View {
        if enabled {
            content.legacyFloatingShadow(radius: radius, y: y)
        } else {
            content
        }
    }
}

private struct PinGlassCircleButton: View {
    let symbol: String
    let iconSize: CGFloat
    let diameter: CGFloat
    let tooltip: String
    var shortcut: String? = nil
    var showsLegacyShadow: Bool = true
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: iconSize)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: diameter, height: diameter)
                .background(
                    Circle()
                        .fill(hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear))
                )
                .nativeGlassBackground(
                    in: Circle(),
                    interactive: true,
                    followsLiquidGlassSetting: true,
                    matchesActiveAppearance: true
                )
                .modifier(ConditionalLegacyFloatingShadow(enabled: showsLegacyShadow, radius: 8, y: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .screenshotTooltip(tooltip, shortcut: shortcut)
    }
}

private struct PinGlassPillButton: View {
    let symbol: String
    let tooltip: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 16.5)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: 32, height: 28)
                .background(
                    Capsule()
                        .fill(hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .screenshotTooltip(tooltip)
    }
}

private struct PinZoomPercentButton: View {
    let percent: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("\(percent)%")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(ThemeColor.kText)
                .padding(.horizontal, 7)
                .frame(height: 28)
                .background(
                    Capsule()
                        .fill(hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .screenshotTooltip(L10n.text("点击重置为 100%"))
    }
}
