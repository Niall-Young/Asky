import AppKit
import CoreGraphics
import Observation
import ScreenshotCore
import SwiftUI
import Theme

struct ScreenshotPinCallbacks {
    let onEdit: (CGImage, String?, ScreenshotArtwork?, ScreenshotEditorPanelMode,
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

@MainActor
@Observable
private final class ScreenshotPinState {
    var isHovered = false
    var isFocused = false
    var isCollapsed = false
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
    private var isEditing = false
    private let state = ScreenshotPinState()
    private let panel: ScreenshotPinPanel
    private let canvasView: ScreenshotPinCanvasView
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

        let closeView = PinCloseButtonHUD(state: state) { [weak self] in self?.dismiss() }
        let statusView = PinStatusBadgeHUD(state: state)
        let bottomPillView = PinBottomPillHUD(
            state: state,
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
            onShowMoreMenu: { [weak self] in
                self?.presentMoreMenuFromHUD()
            },
            onResetZoom: { [weak self] in
                self?.resetZoom()
            }
        )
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
        statusBadgeTimer?.invalidate()
        statusBadgeTimer = nil
        state.statusBadgeText = nil
        state.isHovered = false
        canvasView.needsLayout = true
        ScreenshotTooltipPresenter.shared.hide()
        panel.orderOut(nil)
    }

    private func applyZoom(deltaY: CGFloat) {
        guard !state.isCollapsed else { return }
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        let nextScale = min(max(0.25, state.zoomScale * factor), 4.0)
        guard abs(nextScale - state.zoomScale) > 0.001 else { return }
        state.zoomScale = nextScale

        let current = panel.frame
        let newSize = CGSize(
            width: max(80, (baseLogicalSize.width * nextScale).rounded()),
            height: max(56, (baseLogicalSize.height * nextScale).rounded())
        )
        let newOrigin = CGPoint(
            x: (current.midX - newSize.width / 2).rounded(),
            y: (current.midY - newSize.height / 2).rounded()
        )
        panel.setFrame(CGRect(origin: newOrigin, size: newSize), display: true)
        panel.invalidateShadow()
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
        showStatusBadge(L10n.format("缩放: %d%%", 100))
    }

    private func adjustOpacity(deltaY: CGFloat) {
        let step: CGFloat = deltaY > 0 ? 0.05 : -0.05
        setOpacity(min(max(0.2, state.opacityValue + step), 1.0))
    }

    private func cycleOpacity() {
        let levels: [CGFloat] = [1.0, 0.8, 0.6, 0.4]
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
        statusBadgeTimer?.invalidate()
        statusBadgeTimer = Timer.scheduledTimer(withTimeInterval: 1.3, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.state.statusBadgeText = nil
                self?.canvasView.needsLayout = true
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
        panel.invalidateShadow()
    }

    private func presentMoreMenuFromHUD() {
        let menu = makeContextMenu()
        let location = canvasView.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
        menu.popUp(positioning: nil, at: location, in: canvasView)
    }

    func edit(_ mode: ScreenshotEditorPanelMode) {
        guard !isEditing else { return }
        isEditing = true
        hide()
        callbacks.onEdit(cgImage, label, artwork, mode) { [weak self] reason in
            guard let self, self.isEditing else { return }
            self.isEditing = false
            if reason == .pin {
                self.onClose(self.id)
            } else {
                self.show()
            }
        }
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let editItem = menuItem(L10n.text("编辑标注")) { [weak self] in self?.edit(.none) }
        editItem.image = MingCute.image("edit-3")
        menu.addItem(editItem)
        let beautifyItem = menuItem(L10n.text("美化")) { [weak self] in self?.edit(.beautify) }
        beautifyItem.image = MingCute.image("magic-3")
        menu.addItem(beautifyItem)
        menu.addItem(menuItem(L10n.text("复制图片")) { [weak self] in
            guard let self else { return }
            self.callbacks.onCopy(self.cgImage)
        })
        menu.addItem(menuItem(L10n.text("保存图片")) { [weak self] in
            guard let self else { return }
            self.callbacks.onSave(self.cgImage, self.label)
        })
        menu.addItem(menuItem(L10n.text("提取文字")) { [weak self] in self?.edit(.ocr) })
        menu.addItem(menuItem(L10n.text("问 Asky")) { [weak self] in
            guard let self else { return }
            self.callbacks.onAskAI(self.cgImage, self.label)
        })
        menu.addItem(.separator())

        let opacityItem = NSMenuItem(title: L10n.text("透明度"), action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for value in [100, 80, 60, 40] {
            let item = menuItem("\(value)%") { [weak self] in
                self?.setOpacity(CGFloat(value) / 100.0)
            }
            if abs(state.opacityValue - CGFloat(value) / 100.0) < 0.05 {
                item.state = .on
            }
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(menuItem(L10n.text("重置大小")) { [weak self] in self?.resetZoom() })
        menu.addItem(menuItem(state.isCollapsed ? L10n.text("展开贴图") : L10n.text("折叠贴图")) { [weak self] in self?.toggleCollapse() })
        menu.addItem(.separator())
        menu.addItem(menuItem(L10n.text("关闭贴图")) { [weak self] in self?.dismiss() })
        menu.addItem(menuItem(L10n.text("关闭全部贴图")) { [weak self] in self?.onCloseAll() })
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

// MARK: - Canvas View (1:1 Image + 1Capture-style Highlight Frame + Drag/Zoom/Opacity)

private final class ScreenshotPinCanvasView: NSView {
    private let cgImage: CGImage
    private let state: ScreenshotPinState
    private var trackingAreaRef: NSTrackingArea?
    private var closeHost: PinInteractiveHostView<PinCloseButtonHUD>?
    private var statusHost: PinPassthroughBadgeHostView<PinStatusBadgeHUD>?
    private var bottomPillHost: PinInteractiveHostView<PinBottomPillHUD>?
    private var ocrHost: PinInteractiveHostView<PinOCRButtonHUD>?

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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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
        let showControls = state.isHovered
        let showClose = showControls || state.isCollapsed
        let showBottom = showControls && !state.isCollapsed

        if let closeHost {
            closeHost.isHidden = !showClose
            let size = CGSize(width: 32, height: 32)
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
            let hasBadge = !state.isCollapsed && state.statusBadgeText != nil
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
            bottomPillHost.isHidden = !showBottom || bounds.width < 170 || bounds.height < 84
            if !bottomPillHost.isHidden {
                bottomPillHost.layoutSubtreeIfNeeded()
                let fit = bottomPillHost.fittingSize
                let width = min(bounds.width - 16, max(236, fit.width + 8))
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
            ocrHost.isHidden = !showBottom || !enoughRoomBesidePill || bounds.height < 80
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
        state.isHovered = true
        needsLayout = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        state.isHovered = false
        needsLayout = true
        needsDisplay = true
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
        let cornerRadius: CGFloat = state.isCollapsed ? 10 : 10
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

        // 1Capture-style crisp inner edge highlight when hovered or focused (tight to the trimmed content, zero hollow margin).
        if !state.isCollapsed {
            let highlighted = state.isHovered || state.isFocused
            let strokeWidth: CGFloat = highlighted ? 2.0 : 0.75
            let inset = strokeWidth / 2
            let borderPath = CGPath(
                roundedRect: bounds.insetBy(dx: inset, dy: inset),
                cornerWidth: max(0, cornerRadius - inset),
                cornerHeight: max(0, cornerRadius - inset),
                transform: nil
            )
            ctx.saveGState()
            ctx.addPath(borderPath)
            if highlighted {
                ctx.setStrokeColor(CGColor(srgbRed: 0.30, green: 0.85, blue: 0.25, alpha: 0.92))
            } else {
                ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14))
            }
            ctx.setLineWidth(strokeWidth)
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

/// Non-interactive floating status pill (opacity/zoom badge) that never intercepts clicks or drags.
private final class PinPassthroughBadgeHostView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 1Capture-Style Hover Glass HUD

private struct PinCloseButtonHUD: View {
    @Bindable var state: ScreenshotPinState
    let onClose: () -> Void

    var body: some View {
        PinGlassCircleButton(symbol: "xmark", iconSize: 12.5, diameter: 28, tooltip: L10n.text("关闭贴图"), shortcut: "Esc", action: onClose)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PinStatusBadgeHUD: View {
    @Bindable var state: ScreenshotPinState

    var body: some View {
        if let badge = state.statusBadgeText {
            Text(badge)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(ThemeColor.kText)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .nativeGlassBackground(
                    in: Capsule(),
                    followsLiquidGlassSetting: true,
                    matchesActiveAppearance: true
                )
                .legacyFloatingShadow(radius: 10, y: 3)
        }
    }
}

private struct PinBottomPillHUD: View {
    @Bindable var state: ScreenshotPinState
    let onCycleOpacity: () -> Void
    let onEdit: (ScreenshotEditorPanelMode) -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onAskAI: () -> Void
    let onShowMoreMenu: () -> Void
    let onResetZoom: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                PinGlassPillButton(symbol: "eye", tooltip: L10n.text("透明度"), action: onCycleOpacity)
                PinGlassPillButton(symbol: "edit-3", tooltip: L10n.text("编辑标注")) { onEdit(.none) }
                PinGlassPillButton(symbol: "magic-3", tooltip: L10n.text("美化")) { onEdit(.beautify) }
                PinGlassPillButton(symbol: "copy", tooltip: L10n.text("复制"), action: onCopy)
                PinGlassPillButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存"), action: onSave)
                PinGlassPillButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)
                PinGlassPillButton(symbol: "ellipsis.vertical", tooltip: L10n.text("更多"), action: onShowMoreMenu)
                PinZoomPercentButton(percent: state.zoomPercent, action: onResetZoom)
            }
            HStack(spacing: 2) {
                PinGlassPillButton(symbol: "edit-3", tooltip: L10n.text("编辑标注")) { onEdit(.none) }
                PinGlassPillButton(symbol: "magic-3", tooltip: L10n.text("美化")) { onEdit(.beautify) }
                PinGlassPillButton(symbol: "copy", tooltip: L10n.text("复制"), action: onCopy)
                PinGlassPillButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)
                PinGlassPillButton(symbol: "ellipsis.vertical", tooltip: L10n.text("更多"), action: onShowMoreMenu)
            }
            HStack(spacing: 2) {
                PinGlassPillButton(symbol: "edit-3", tooltip: L10n.text("编辑标注")) { onEdit(.none) }
                PinGlassPillButton(symbol: "magic-3", tooltip: L10n.text("美化")) { onEdit(.beautify) }
                PinGlassPillButton(symbol: "copy", tooltip: L10n.text("复制"), action: onCopy)
                PinGlassPillButton(symbol: "ellipsis.vertical", tooltip: L10n.text("更多"), action: onShowMoreMenu)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .nativeGlassBackground(
            in: Capsule(),
            interactive: true,
            followsLiquidGlassSetting: true,
            matchesActiveAppearance: true
        )
        .legacyFloatingShadow(radius: 12, y: 4)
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

private struct PinGlassCircleButton: View {
    let symbol: String
    let iconSize: CGFloat
    let diameter: CGFloat
    let tooltip: String
    var shortcut: String? = nil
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
                .legacyFloatingShadow(radius: 8, y: 2)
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
