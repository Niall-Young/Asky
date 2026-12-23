import AppKit
import CoreGraphics
import ScreenshotCore
import SwiftUI

struct ScreenshotPinCallbacks {
    let onCopy: (CGImage) -> Void
    let onSave: (CGImage, String?) -> Void
    let onOCR: (CGImage) -> Void
    let onAskAI: (CGImage, String?, ScreenshotAskAIPreset) -> Void
}

/// Manages multiple floating borderless "Pin to Screen" screenshot windows.
@MainActor
final class ScreenshotPinManager {
    private var controllers: [UUID: ScreenshotPinWindowController] = [:]
    private let callbacks: ScreenshotPinCallbacks

    init(callbacks: ScreenshotPinCallbacks) {
        self.callbacks = callbacks
    }

    func pin(image: CGImage, initialScreenRect: CGRect? = nil, label: String? = nil) {
        let id = UUID()
        let controller = ScreenshotPinWindowController(
            id: id,
            image: image,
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
private final class ScreenshotPinWindowController {
    let id: UUID
    private let cgImage: CGImage
    private let label: String?
    private let baseLogicalSize: CGSize
    private var zoomScale: CGFloat = 1.0
    private var isCollapsed = false
    private var expandedFrame: CGRect?
    private let panel: ScreenshotPinPanel
    private let contentViewRef: ScreenshotPinContentView
    private let callbacks: ScreenshotPinCallbacks
    private let onClose: (UUID) -> Void
    private let onCloseAll: () -> Void

    init(
        id: UUID,
        image: CGImage,
        label: String?,
        initialScreenRect: CGRect?,
        callbacks: ScreenshotPinCallbacks,
        onClose: @escaping (UUID) -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.id = id
        self.cgImage = image
        self.label = label
        self.callbacks = callbacks
        self.onClose = onClose
        self.onCloseAll = onCloseAll

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let natural = CGSize(
            width: max(80, CGFloat(image.width) / scale),
            height: max(60, CGFloat(image.height) / scale)
        )
        let targetRect: CGRect
        if let initial = initialScreenRect, initial.width >= 40, initial.height >= 40 {
            targetRect = initial
            self.baseLogicalSize = initial.size
        } else {
            let maxW: CGFloat = 640
            let maxH: CGFloat = 480
            let fit = min(1.0, min(maxW / natural.width, maxH / natural.height))
            let size = CGSize(width: (natural.width * fit).rounded(), height: (natural.height * fit).rounded())
            self.baseLogicalSize = size
            let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
            targetRect = CGRect(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }

        let panel = ScreenshotPinPanel(contentRect: targetRect)
        let contentView = ScreenshotPinContentView(frame: CGRect(origin: .zero, size: targetRect.size), image: image)
        self.panel = panel
        self.contentViewRef = contentView

        contentView.onZoomDelta = { [weak self] deltaY in
            self?.applyZoom(deltaY: deltaY)
        }
        contentView.onDoubleClick = { [weak self] in
            self?.toggleCollapse()
        }
        contentView.onContextMenu = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }
        contentView.onRequestClose = { [weak self] in
            self?.dismiss()
        }
        panel.contentView = contentView
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel.orderOut(nil)
        onClose(id)
    }

    private func applyZoom(deltaY: CGFloat) {
        guard !isCollapsed else { return }
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        let nextScale = min(max(0.25, zoomScale * factor), 4.0)
        guard abs(nextScale - zoomScale) > 0.001 else { return }
        zoomScale = nextScale

        let current = panel.frame
        let newSize = CGSize(
            width: max(60, (baseLogicalSize.width * zoomScale).rounded()),
            height: max(48, (baseLogicalSize.height * zoomScale).rounded())
        )
        let newOrigin = CGPoint(
            x: current.midX - newSize.width / 2,
            y: current.midY - newSize.height / 2
        )
        panel.setFrame(CGRect(origin: newOrigin, size: newSize), display: true)
    }

    private func resetZoom() {
        if isCollapsed { toggleCollapse() }
        zoomScale = 1.0
        let current = panel.frame
        let origin = CGPoint(x: current.midX - baseLogicalSize.width / 2, y: current.midY - baseLogicalSize.height / 2)
        panel.setFrame(CGRect(origin: origin, size: baseLogicalSize), display: true)
    }

    private func toggleCollapse() {
        if isCollapsed {
            isCollapsed = false
            contentViewRef.isCollapsed = false
            if let expandedFrame {
                panel.setFrame(expandedFrame, display: true)
            }
        } else {
            expandedFrame = panel.frame
            isCollapsed = true
            contentViewRef.isCollapsed = true
            let collapsedSize = CGSize(width: 120, height: 32)
            let origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - collapsedSize.height)
            panel.setFrame(CGRect(origin: origin, size: collapsedSize), display: true)
        }
    }

    private func setOpacity(_ alpha: CGFloat) {
        panel.alphaValue = alpha
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem(L10n.text("复制图片")) { [weak self] in
            guard let self else { return }
            self.callbacks.onCopy(self.cgImage)
        })
        menu.addItem(menuItem(L10n.text("保存图片")) { [weak self] in
            guard let self else { return }
            self.callbacks.onSave(self.cgImage, self.label)
        })
        menu.addItem(menuItem(L10n.text("提取文字")) { [weak self] in
            guard let self else { return }
            self.callbacks.onOCR(self.cgImage)
        })
        menu.addItem(menuItem(L10n.text("问 Asky")) { [weak self] in
            guard let self else { return }
            self.callbacks.onAskAI(self.cgImage, self.label, .askCurrent)
        })
        menu.addItem(.separator())

        let opacityItem = NSMenuItem(title: L10n.text("透明度"), action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for value in [100, 80, 60, 40] {
            let item = menuItem("\(value)%") { [weak self] in
                self?.setOpacity(CGFloat(value) / 100.0)
            }
            if abs(panel.alphaValue - CGFloat(value) / 100.0) < 0.05 {
                item.state = .on
            }
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(menuItem(L10n.text("重置大小")) { [weak self] in self?.resetZoom() })
        menu.addItem(menuItem(isCollapsed ? L10n.text("展开贴图") : L10n.text("折叠贴图")) { [weak self] in self?.toggleCollapse() })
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

private final class ScreenshotPinPanel: NSPanel {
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
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class ScreenshotPinContentView: NSView {
    private let cgImage: CGImage
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    var isCollapsed = false {
        didSet { needsDisplay = true }
    }

    var onZoomDelta: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onContextMenu: (() -> NSMenu)?
    var onRequestClose: (() -> Void)?

    init(frame: CGRect, image: CGImage) {
        self.cgImage = image
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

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
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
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
        if abs(delta) > 0.1 {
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
        let path = CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        if isCollapsed {
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 0.92))
            ctx.fill(bounds)
            let label = L10n.text("已折叠贴图") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            ]
            let size = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
        } else {
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: bounds)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(isHovered ? 0.55 : 0.22).cgColor)
        ctx.setLineWidth(isHovered ? 1.5 : 0.75)
        ctx.strokePath()
        ctx.restoreGState()
    }
}
