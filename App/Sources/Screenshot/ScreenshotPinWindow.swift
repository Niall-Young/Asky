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
    private var generation: UInt64 = 0
    private var controllers: [UUID: ScreenshotPinWindowController] = [:]
    private let makePanel: @MainActor (CGRect) -> ScreenshotPinPanel
    private let makeCallbacks: (CGFloat) -> ScreenshotPinCallbacks

    init(
        makePanel: @escaping @MainActor (CGRect) -> ScreenshotPinPanel = ScreenshotPinPanel.init(contentRect:),
        makeCallbacks: @escaping (CGFloat) -> ScreenshotPinCallbacks
    ) {
        self.makePanel = makePanel
        self.makeCallbacks = makeCallbacks
    }

    @discardableResult
    func pin(image: CGImage, initialScreenRect: CGRect? = nil, label: String? = nil,
             artwork: ScreenshotArtwork? = nil, scaleFactor: CGFloat = 1) -> Task<Bool, Never>? {
        guard image.width > 0, image.height > 0 else { return nil }
        return Task { [weak self, generation] in
            guard !Task.isCancelled, self?.generation == generation else { return false }
            let trimmed = artwork == nil ? await Task.detached(priority: .userInitiated) {
                ScreenshotImageEncoder.trimmingTransparentPadding(image)
            }.value : image
            guard !Task.isCancelled, self?.generation == generation else { return false }
            return self?.show(trimmed, initialScreenRect: initialScreenRect, label: label,
                       artwork: artwork, scaleFactor: scaleFactor) ?? false
        }
    }

    private func show(_ trimmed: CGImage, initialScreenRect: CGRect?, label: String?,
                      artwork: ScreenshotArtwork?, scaleFactor: CGFloat) -> Bool {
        let id = UUID()
        let controller = ScreenshotPinWindowController(
            id: id,
            image: trimmed,
            artwork: artwork,
            label: label,
            initialScreenRect: initialScreenRect,
            scaleFactor: scaleFactor,
            callbacks: makeCallbacks(scaleFactor),
            makePanel: makePanel,
            onClose: { [weak self] closedID in
                self?.controllers.removeValue(forKey: closedID)
            },
            onCloseAll: { [weak self] in
                self?.closeAll()
            }
        )
        controllers[id] = controller
        controller.show()
        return controller.isVisible
    }

    func closeAll() {
        generation &+= 1
        let all = Array(controllers.values)
        controllers.removeAll()
        for controller in all {
            controller.dismiss()
        }
    }
}

struct ScreenshotPinBorderStyle {
    let color: NSColor
    let lineWidth: CGFloat

    @MainActor
    static func resolved(
        brandColor: BrandColor? = nil,
        isActive: Bool,
        size: CGSize
    ) -> Self {
        let resolvedBrand = brandColor ?? BrandTheme.shared.color
        let minSide = min(size.width, size.height)
        let baseWidth: CGFloat = 2
        let lineWidth = minSide > 0 ? min(baseWidth, max(1.0, minSide / 4)) : baseWidth
        let alpha: CGFloat = isActive ? 1.0 : 0.9
        return Self(color: resolvedBrand.nsColor.withAlphaComponent(alpha), lineWidth: lineWidth)
    }

    static func cornerRadius(for size: CGSize) -> CGFloat {
        let minSide = max(0, min(size.width, size.height))
        return min(LauncherLayout.shellCornerRadius, minSide * 0.4)
    }
}

struct ScreenshotPinHUDLayout: Equatable {
    static let minimumInternalSize = CGSize(width: 170, height: 84)
    static let closeButtonSize = CGSize(width: 32, height: 32)
    static let minimumToolbarHeight: CGFloat = 40
    static let toolbarGap: CGFloat = 6
    static let closeGap: CGFloat = 6
    static let statusGap: CGFloat = 8
    static let screenMargin: CGFloat = 8

    let toolbarFrame: CGRect
    let closeFrame: CGRect
    let toolbarBelow: Bool
    let closeOnRight: Bool

    static func shouldUseExternalHUD(pinSize: CGSize) -> Bool {
        return pinSize.width < minimumInternalSize.width || pinSize.height < minimumInternalSize.height
    }

    static func shouldUseExternalStatus(pinSize: CGSize, badgeSize: CGSize) -> Bool {
        // Reserve the close button on the right and the action strip below the badge.
        let side = statusGap + closeButtonSize.width + statusGap
        return shouldUseExternalHUD(pinSize: pinSize)
            || pinSize.width < badgeSize.width + 2 * side
            || pinSize.height < badgeSize.height + minimumToolbarHeight + 3 * statusGap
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

        // Straddle the top-right corner of the pin like a floating badge so the close button
        // overlaps the corner arc while extending partially outside the compact image.
        let pinCorner = ScreenshotPinBorderStyle.cornerRadius(for: pinFrame.size)
        let cornerInset = min(6, pinCorner * 0.293)
        let rawCloseX = (pinFrame.maxX - cornerInset - closeSize.width / 2).rounded()
        let rawCloseY = (pinFrame.maxY - cornerInset - closeSize.height / 2).rounded()
        let clampedCloseX = max(safe.minX, min(rawCloseX, safe.maxX - closeSize.width))
        let clampedCloseY = max(safe.minY, min(rawCloseY, safe.maxY - closeSize.height))
        let resolvedClose = CGRect(
            x: clampedCloseX.rounded(),
            y: clampedCloseY.rounded(),
            width: closeSize.width,
            height: closeSize.height
        )
        let resolvedCloseOnRight = true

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
    var isMenuExpanded = false
    var isFocused = false
    var zoomScale: CGFloat = 1.0
    var opacityValue: CGFloat = 1.0
    var statusBadgeText: String?
    var statusBadgeSize: CGSize = .zero

    func externalStatus(for pinSize: CGSize) -> Bool {
        statusBadgeText != nil && ScreenshotPinHUDLayout.shouldUseExternalStatus(pinSize: pinSize, badgeSize: statusBadgeSize)
    }

    var zoomPercent: Int { Int((zoomScale * 100).rounded()) }
    var opacityPercent: Int { Int((opacityValue * 100).rounded()) }
}

struct ScreenshotPinPlacement {
    let baseSize: CGSize
    let zoom: CGFloat
    let frame: CGRect

    static func maximumZoom(for size: CGSize, backingScale: CGFloat) -> CGFloat {
        guard size.width > 0, size.height > 0, backingScale > 0 else { return 1 }
        let w = size.width * backingScale
        let h = size.height * backingScale
        // Leave room for outward rounding to whole backing pixels on each edge.
        let edgeLimit = 8190 / max(w, h)
        let areaLimit = sqrt(33_554_432 / w / h)
        var limit = min(4, edgeLimit, areaLimit)
        if (ceil(w * limit) + 2) * (ceil(h * limit) + 2) > 33_554_432 {
            limit *= 0.998
        }
        return limit
    }

    init(naturalSize: CGSize, initialScreenRect: CGRect?, visibleFrame: CGRect, backingScale: CGFloat = 1) {
        guard naturalSize.width > 0, naturalSize.height > 0,
              naturalSize.width.isFinite, naturalSize.height.isFinite else {
            baseSize = CGSize(width: 1, height: 1)
            zoom = 1
            frame = CGRect(origin: .zero, size: baseSize)
            return
        }
        let initial = initialScreenRect.flatMap { $0.isEmpty || $0.isInfinite ? nil : $0 }
        baseSize = initial?.size ?? naturalSize
        let limit = Self.maximumZoom(for: baseSize, backingScale: backingScale)
        if let initial, limit >= 1 {
            zoom = 1
            frame = initial
            return
        }
        let target = initial ?? visibleFrame
        let margin: CGFloat = initial == nil ? 0.92 : 1
        zoom = min(1, limit, max(1, target.width) * margin / baseSize.width,
                   max(1, target.height) * margin / baseSize.height)
        let size = CGSize(width: max(1, baseSize.width * zoom), height: max(1, baseSize.height * zoom))
        frame = CGRect(x: (target.midX - size.width / 2).rounded(),
                       y: (target.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }
}

@MainActor
final class ScreenshotPinWindowController {
    let id: UUID
    private let artwork: ScreenshotArtwork?
    private let cgImage: CGImage
    private let label: String?
    private let baseLogicalSize: CGSize
    private let initialZoomScale: CGFloat

    // A dragged window may acquire its new backing before AppKit reports the display change.
    private static var backingScale: CGFloat { NSScreen.screens.map(\.backingScaleFactor).max() ?? 2 }
    private var statusBadgeTimer: Timer?
    private var hoverHideTimer: Timer?
    private var isEditing = false
    private var isCanvasHovered = false
    private var isExternalToolbarHovered = false
    private var isExternalCloseHovered = false
    private var lastExternalLayout: ScreenshotPinHUDLayout?
    private let state = ScreenshotPinState()
    private let moreMenu = ScreenshotPinMenu()
    private weak var opacityMenu: NSMenu?
    var opacity: CGFloat { state.opacityValue }
    var zoomPercent: Int { state.zoomPercent }
    var isVisible: Bool { panel.isVisible }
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
        scaleFactor: CGFloat = 1,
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
        let scale = scaleFactor > 0 && scaleFactor.isFinite ? scaleFactor : 1
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let placement = ScreenshotPinPlacement(
            naturalSize: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale),
            initialScreenRect: initialScreenRect, visibleFrame: visible, backingScale: Self.backingScale
        )
        baseLogicalSize = placement.baseSize
        initialZoomScale = placement.zoom
        state.zoomScale = placement.zoom
        let targetRect = placement.frame
        let panel = makePanel(targetRect)
        let canvas = ScreenshotPinCanvasView(frame: CGRect(origin: .zero, size: targetRect.size), image: image, state: state)
        self.panel = panel
        self.canvasView = canvas

        canvas.onBackingChange = { [weak self] in
            guard let self else { return }
            self.setZoom(self.state.zoomScale)
        }
        panel.onKeyChange = { [weak self] isKey in
            self?.state.isFocused = isKey
            self?.canvasView.updateBorder()
        }
        panel.onFrameDidMove = { [weak self] in
            self?.repositionExternalHUD()
        }
        canvas.onHoverChanged = { [weak self] hovered in
            self?.handleCanvasHoverChanged(hovered)
        }
        canvas.onZoomFactor = { [weak self] factor in
            self?.applyZoom(factor: factor)
        }
        canvas.onOpacityDelta = { [weak self] delta in
            guard let self else { return }
            self.setOpacity(self.opacity + delta)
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
        canvas.installHUDControls(
            closeView: closeView,
            statusView: statusView,
            bottomPillView: bottomPillView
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
            onCopy: { [weak self] in
                guard let self else { return }
                self.callbacks.onCopy(self.cgImage)
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.callbacks.onSave(self.cgImage, self.label)
            },
            onShowMoreMenu: { [weak self] anchor in
                guard let self else { return }
                self.moreMenu.show(from: anchor, in: self.panel, items: self.menuItems(contextMenu: false),
                                   onExpansionChanged: { [weak self] in self?.state.isMenuExpanded = $0 }) { [weak self] open in
                    guard let self else { return }
                    self.state.isMenuOpen = open
                    self.canvasView.needsLayout = true
                    self.evaluateHoverStateAfterChange()
                }
            },
            onHideMoreMenu: { [weak self] in self?.moreMenu.dismiss() }
        )
    }

    private var usesExternalHUD: Bool {
        ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: panel.frame.size)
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
                canvasView.updateBorder()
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
            canvasView.updateBorder()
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
        let showStatus = state.externalStatus(for: panel.frame.size)

        if !showControls {
            hideExternalPanel(externalToolbarPanel)
            hideExternalPanel(externalClosePanel)
            isExternalToolbarHovered = false
            isExternalCloseHovered = false
            lastExternalLayout = nil
        }

        if showControls || showStatus {
            let visible = targetVisibleFrame()

            ensureExternalHUDPanels()
            let toolbarSize = measuredExternalToolbarSize(maxWidth: visible.width - 16)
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
                    let statusFrame = layout.statusFrame(for: state.statusBadgeSize, pinFrame: panel.frame, visibleFrame: visible)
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
        return CGSize(width: ceil(fit.width) + 8, height: max(ScreenshotPinHUDLayout.minimumToolbarHeight, ceil(fit.height) + 6))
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
        guard (usesExternalHUD && (state.isHovered || state.isMenuOpen))
                || state.externalStatus(for: panel.frame.size) else { return }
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

    private func applyZoom(factor: CGFloat) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        if state.isMenuOpen { moreMenu.dismiss(animated: false) }
        setZoom(state.zoomScale * factor)
    }

    private func setZoom(_ requested: CGFloat) {
        let backing = max(panel.backingScaleFactor, Self.backingScale)
        let computedMaxScale = ScreenshotPinPlacement.maximumZoom(for: baseLogicalSize, backingScale: backing)
        let minZoomScale = min(0.25, initialZoomScale, computedMaxScale)
        let maxZoomScale = max(minZoomScale, computedMaxScale)
        let scale = min(max(minZoomScale, requested), maxZoomScale)
        guard scale != state.zoomScale else { return }
        state.zoomScale = scale
        let current = panel.frame
        // Always scale from the original dimensions, including after a switch to the external toolbar.
        let newSize = CGSize(width: max(1, baseLogicalSize.width * scale), height: max(1, baseLogicalSize.height * scale))
        let newOrigin = CGPoint(x: current.midX - newSize.width / 2, y: current.midY - newSize.height / 2)
        panel.setFrame(CGRect(origin: newOrigin, size: newSize), display: true)
        panel.invalidateShadow()
        canvasView.needsLayout = true
        syncExternalHUD()
        showStatusBadge(L10n.format("缩放: %d%%", state.zoomPercent))
    }

    private func setOpacity(_ alpha: CGFloat) {
        let minimum = CGFloat(ScreenshotPinMenu.Preset.minimumOpacityPercent) / 100
        let clamped = min(max(minimum, alpha), 1)
        let previous = state.opacityPercent
        state.opacityValue = clamped
        panel.alphaValue = clamped
        if state.opacityPercent != previous {
            if let opacityMenu { syncOpacityMenu(opacityMenu) }
            if state.isMenuOpen { moreMenu.refresh(menuItems(contextMenu: false)) }
        }
        showStatusBadge(L10n.format("不透明度: %d%%", state.opacityPercent))
    }

    private func syncOpacityMenu(_ menu: NSMenu) {
        let current = state.opacityPercent
        let checked = ScreenshotPinMenu.Preset.opacity.checkedLevel(for: current)
        for item in menu.items where item.tag > 0 {
            item.state = item.tag == checked ? .on : .off
        }
        // Tag zero is reserved for a readout between presets, never a second setting.
        let readout = menu.item(withTag: 0)
        if checked == nil {
            let item = readout ?? NSMenuItem()
            item.title = L10n.format("不透明度: %d%%", current)
            item.state = .on
            if readout == nil { menu.insertItem(item, at: 0) }
        } else if let readout {
            menu.removeItem(readout)
        }
    }

    private func showStatusBadge(_ text: String) {
        state.statusBadgeSize = SurfacePanel.fittingSize(of: PinStatusLabel(text: text), maxWidth: targetVisibleFrame().width - 16)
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

    private var editorOriginScreenRect: CGRect {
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

    private func menuItems(contextMenu: Bool) -> [ScreenshotPinMenu.Item] {
        var items: [ScreenshotPinMenu.Item] = [
            .action(L10n.text("编辑标注"), "line-squiggle") { [weak self] in self?.edit(.none) },
            .action(L10n.text("美化"), "magic-3") { [weak self] in self?.edit(.beautify) },
        ]
        if contextMenu {
            items.append(.action(L10n.text("复制图片"), "copy") { [weak self] in
                guard let self else { return }
                self.callbacks.onCopy(self.cgImage)
            })
            items.append(.action(L10n.text("保存图片"), "arrow.down.to.line") { [weak self] in
                guard let self else { return }
                self.callbacks.onSave(self.cgImage, self.label)
            })
        }
        items += [
            .action(L10n.text("提取文字"), LauncherFunctionIcon.Kind.screenshotOCR.symbol) { [weak self] in self?.edit(.ocr) },
            .action(L10n.text("问 Asky"), "sparkles") { [weak self] in
                guard let self else { return }
                self.callbacks.onAskAI(self.cgImage, self.label)
            },
            .divider,
            .presets(.opacity, state.opacityPercent) { [weak self] in self?.setOpacity($0) },
            .presets(.zoom, state.zoomPercent) { [weak self] in self?.setZoom($0) },
            .divider,
        ]
        if contextMenu {
            items.append(.action(L10n.text("关闭贴图"), "xmark") { [weak self] in self?.dismiss() })
        }
        items.append(.action(L10n.text("关闭全部贴图"), "xmark.circle", onCloseAll))
        return items
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        for item in menuItems(contextMenu: true) {
            switch item {
            case .action(let title, let icon, let handler):
                let action = menuItem(title) { handler() }
                action.image = MingCute.image(icon)
                menu.addItem(action)
            case .divider:
                menu.addItem(.separator())
            case .presets(let preset, let current, let apply):
                let parent = NSMenuItem(title: preset.title, action: nil, keyEquivalent: "")
                parent.image = MingCute.image(preset.icon)
                let submenu = NSMenu()
                for percent in preset.levels {
                    let entry = menuItem("\(percent)%") { apply(CGFloat(percent) / 100) }
                    entry.tag = percent
                    if current == percent { entry.state = .on }
                    submenu.addItem(entry)
                }
                if preset == .opacity {
                    opacityMenu = submenu
                    syncOpacityMenu(submenu)
                }
                parent.submenu = submenu
                menu.addItem(parent)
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
    override func orderFrontRegardless() {
        guard WindowPresentation.prepareForPresentation() else { return }
        super.orderFrontRegardless()
    }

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
    private let imageLayer = CALayer()
    private let borderLayer = CALayer()
    var onBackingChange: (() -> Void)?
    private let state: ScreenshotPinState
    private var trackingAreaRef: NSTrackingArea?
    private var closeHost: PinInteractiveHostView<PinCloseButtonHUD>?
    private var statusHost: PinPassthroughBadgeHostView<PinStatusBadgeHUD>?
    private var bottomPillHost: PinInteractiveHostView<PinBottomPillHUD>?

    var onHoverChanged: ((Bool) -> Void)?
    private var scrollStartFlags: NSEvent.ModifierFlags?
    var onZoomFactor: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onContextMenu: (() -> NSMenu)?
    var onRequestClose: (() -> Void)?

    init(frame: CGRect, image: CGImage, state: ScreenshotPinState) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        imageLayer.contents = image
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.masksToBounds = true
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(borderLayer)
        layoutImage()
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
                self.updateBorder()
                self.observeBrandColor()
            }
        }
    }

    override var acceptsFirstResponder: Bool { true }

    func installHUDControls(
        closeView: PinCloseButtonHUD,
        statusView: PinStatusBadgeHUD,
        bottomPillView: PinBottomPillHUD
    ) {
        closeHost?.removeFromSuperview()
        statusHost?.removeFromSuperview()
        bottomPillHost?.removeFromSuperview()

        let close = PinInteractiveHostView(rootView: closeView)
        let status = PinPassthroughBadgeHostView(rootView: statusView)
        let bottom = PinInteractiveHostView(rootView: bottomPillView)

        addSubview(status)
        addSubview(bottom)
        addSubview(close)

        closeHost = close
        statusHost = status
        bottomPillHost = bottom
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layoutImage()
        let externalHUD = ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: bounds.size)
        let showControls = !externalHUD && (state.isHovered || state.isMenuOpen)

        if let closeHost {
            closeHost.isHidden = !showControls
            let size = ScreenshotPinHUDLayout.closeButtonSize
            let inset: CGFloat = 8
            closeHost.frame = CGRect(
                x: max(2, bounds.maxX - inset - size.width),
                y: max(2, bounds.maxY - inset - size.height),
                width: size.width,
                height: size.height
            )
        }

        if let statusHost {
            let hasBadge = state.statusBadgeText != nil && !state.externalStatus(for: bounds.size)
            statusHost.isHidden = !hasBadge
            if hasBadge {
                let width = state.statusBadgeSize.width
                let height = state.statusBadgeSize.height
                statusHost.frame = CGRect(
                    x: ((bounds.width - width) / 2).rounded(),
                    y: max(8, bounds.maxY - 8 - height),
                    width: width,
                    height: height
                )
            }
        }

        if let bottomPillHost {
            bottomPillHost.isHidden = !showControls
            if showControls {
                bottomPillHost.layoutSubtreeIfNeeded()
                let fit = bottomPillHost.fittingSize
                let width = min(bounds.width - 16, ceil(fit.width) + 8)
                let height = max(ScreenshotPinHUDLayout.minimumToolbarHeight, fit.height + 6)
                bottomPillHost.frame = CGRect(
                    x: ((bounds.width - width) / 2).rounded(),
                    y: 8,
                    width: width,
                    height: height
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
            updateBorder()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let onHoverChanged {
            onHoverChanged(false)
        } else {
            state.isHovered = false
            needsLayout = true
            updateBorder()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Stop both adjustments on lift, even if Option is released during momentum.
        guard event.momentumPhase.isEmpty else { return }
        let phase = event.phase
        if !phase.intersection([.ended, .cancelled, .mayBegin]).isEmpty {
            scrollStartFlags = nil
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Latch before checking the delta: a gesture can begin with zero movement.
        if phase.contains(.began) || (phase.contains(.changed) && scrollStartFlags == nil) {
            scrollStartFlags = flags
        }
        guard phase.isEmpty || scrollStartFlags == flags else { return }
        let delta = event.scrollingDeltaY
        guard bounds.contains(convert(event.locationInWindow, from: nil)), delta.isFinite, delta != 0 else { return }
        if flags == .option {
            // Trackpad deltas are points. A wheel notch always moves five percent.
            onOpacityDelta?(event.hasPreciseScrollingDeltas ? delta / 400 : (delta > 0 ? 0.05 : -0.05))
        } else if flags.isEmpty {
            if event.hasPreciseScrollingDeltas {
                // Integrate distance, not frame count. Bound spikes symmetrically in log space.
                let limit = log(CGFloat(1.08))
                onZoomFactor?(exp(min(limit, max(-limit, delta / 400))))
            } else {
                onZoomFactor?(delta > 0 ? 1.06 : 0.94)
            }
        }
    }

    override func magnify(with event: NSEvent) {
        guard !event.phase.contains(.cancelled),
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onZoomFactor?(1 + event.magnification)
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

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onBackingChange?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func layoutImage() {
        guard imageLayer.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        borderLayer.frame = bounds
        let radius = ScreenshotPinBorderStyle.cornerRadius(for: bounds.size)
        imageLayer.cornerRadius = radius
        borderLayer.cornerRadius = radius
        updateBorder()
        CATransaction.commit()
    }

    func updateBorder() {
        let border = ScreenshotPinBorderStyle.resolved(isActive: state.isHovered || state.isFocused, size: bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.borderWidth = border.lineWidth
        effectiveAppearance.performAsCurrentDrawingAppearance {
            borderLayer.borderColor = border.color.cgColor
        }
        CATransaction.commit()
    }
}

/// Hosts an individual compact HUD control (close button or bottom pill)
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
            PinStatusLabel(text: badge)
                .modifier(ConditionalLegacyFloatingShadow(enabled: showsLegacyShadow, radius: 10, y: 3))
        }
    }
}

struct PinStatusLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .textStyle(.resultPrimary)
            .foregroundStyle(ThemeColor.kText)
            .fixedSize()
            .statusToastLayout()
            .nativeGlassBackground(in: Capsule(style: .circular), followsLiquidGlassSetting: true,
                                   matchesActiveAppearance: true)
    }
}

private struct PinBottomPillHUD: View {
    @Bindable var state: ScreenshotPinState
    var showsLegacyShadow: Bool = true
    let onCopy: () -> Void
    let onSave: () -> Void
    let onShowMoreMenu: (SettingsMoreMenuAnchorView) -> Void
    let onHideMoreMenu: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                PinGlassPillButton(symbol: "copy", tooltip: L10n.text("复制"), action: onCopy)
                PinGlassPillButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存"), action: onSave)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .interactiveGlassSurface(
                in: Capsule(),
                followsLiquidGlassSetting: true,
                matchesActiveAppearance: true,
                illumination: false
            )
            .modifier(ConditionalLegacyFloatingShadow(enabled: showsLegacyShadow, radius: 12, y: 4))

            PinMoreButton(isOpen: state.isMenuOpen, isExpanded: state.isMenuExpanded, showsLegacyShadow: showsLegacyShadow,
                          onOpen: onShowMoreMenu, onClose: onHideMoreMenu)
        }
        .fixedSize()
    }
}

private struct PinMoreButton: View {
    let isOpen: Bool
    let isExpanded: Bool
    let showsLegacyShadow: Bool
    let onOpen: (SettingsMoreMenuAnchorView) -> Void
    let onClose: () -> Void
    @State private var anchor = SettingsMoreMenuAnchorBox()

    var body: some View {
        PinGlassCircleButton(symbol: "ellipsis.vertical", iconSize: 16.5, diameter: 36,
                             tooltip: L10n.text("更多"), showsLegacyShadow: showsLegacyShadow, action: open)
            .accessibilityLabel(L10n.text("更多"))
            .modifier(MenuMorphOpacity(.trigger, expanded: isExpanded))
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

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: iconSize)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: diameter, height: diameter)
                .interactiveGlassSurface(
                    in: Circle(),
                    followsLiquidGlassSetting: true,
                    matchesActiveAppearance: true
                )
                .modifier(ConditionalLegacyFloatingShadow(enabled: showsLegacyShadow, radius: 8, y: 2))
        }
        .buttonStyle(.pressScale)
        .screenshotTooltip(tooltip, shortcut: shortcut)
    }
}

private struct PinGlassPillButton: View {
    let symbol: String
    let tooltip: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 16.5)
                .foregroundStyle(ThemeColor.kText)
                .frame(width: 32, height: 28)
                .contentShape(Capsule())
                .glassHoverFeedback(in: Capsule(), legacyOnly: true, followsLiquidGlassSetting: true)
        }
        .buttonStyle(.pressScale)
        .accessibilityLabel(tooltip)
        .screenshotTooltip(tooltip)
    }
}
