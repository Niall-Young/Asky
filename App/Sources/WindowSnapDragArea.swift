import AppKit
import SwiftUI

enum WindowSnapPlacement {
    case launcher, settings

    func topLeft(in visible: NSRect, size: NSSize) -> NSPoint {
        let inset: CGFloat
        switch self {
        case .launcher:
            inset = visible.height * LauncherLayout.topInsetFraction
        case .settings:
            // Match NSWindow.center() as the user changes the Settings height.
            inset = max(0, visible.height - size.height) / 4
        }
        return NSPoint(x: (visible.midX - size.width / 2).rounded(),
                       y: (visible.maxY - inset).rounded())
    }
}

/// Always measure from the original grab point. Measuring from the snapped
/// window would lose small deltas and make it impossible to pull away slowly.
struct WindowSnapDrag {
    let start: NSPoint
    let topLeft: NSPoint
    private var previousTarget: NSPoint?
    private var pinnedX = false
    private var pinnedY = false

    init(start: NSPoint, frame: NSRect) {
        self.start = start
        topLeft = NSPoint(x: frame.minX, y: frame.maxY)
    }

    mutating func position(at pointer: NSPoint, target: NSPoint) -> NSPoint? {
        let dx = pointer.x - start.x
        let dy = pointer.y - start.y
        guard previousTarget != nil || hypot(dx, dy) >= 3 else { return nil }
        let x = topLeft.x + dx
        let y = topLeft.y + dy
        let sameTarget = previousTarget == target
        pinnedX = abs(x - target.x) <= (sameTarget && pinnedX ? 14 : 8)
        pinnedY = abs(y - target.y) <= (sameTarget && pinnedY ? 14 : 8)
        previousTarget = target
        return NSPoint(x: pinnedX ? target.x : x.rounded(), y: pinnedY ? target.y : y.rounded())
    }
}

/// Only header gaps participate. The controls and field editor above the
/// background keep their own mouse tracking and selection behavior.
struct WindowSnapDragArea: NSViewRepresentable {
    var placement: WindowSnapPlacement?
    var onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.placement = placement
        view.onDoubleClick = onDoubleClick
    }

    final class DragView: NSView {
        var placement: WindowSnapPlacement?
        var onDoubleClick: (() -> Void)?
        private var drag: WindowSnapDrag?
        private var guides: WindowSnapGuides?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            endDrag()
            guard let window else { return }
            if event.clickCount == 2, let onDoubleClick {
                onDoubleClick()
            } else if placement == nil {
                window.performDrag(with: event)
            } else if !window.styleMask.contains(.fullScreen), window.isMovable {
                drag = WindowSnapDrag(start: window.convertPoint(toScreen: event.locationInWindow),
                                      frame: window.frame)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let placement, drag != nil else { return }
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? window.screen else { return }
            let target = placement.topLeft(in: screen.visibleFrame, size: window.frame.size)
            guard var point = drag?.position(at: pointer, target: target) else { return }

            if guides == nil {
                guides = WindowSnapGuides(owner: window)
                for name in [NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged),
                                                           name: name, object: window)
                }
            }
            guides?.show(on: screen, target: target, topAligned: point.y == target.y, owner: window)
            point.y = min(point.y, screen.visibleFrame.maxY)
            window.setFrameTopLeftPoint(point)
        }

        override func mouseUp(with event: NSEvent) { endDrag() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            endDrag()
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func windowVisibilityChanged(_ note: Notification) {
            if note.name == NSWindow.willCloseNotification || window?.isVisible != true { endDrag() }
        }

        private func endDrag() {
            drag = nil
            guard let guides else { return }
            for name in [NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] {
                NotificationCenter.default.removeObserver(self, name: name, object: window)
            }
            guides.orderOut(nil)
            self.guides = nil
        }
    }
}

final class WindowSnapGuides: NSPanel {
    private let lines = Lines()

    init(owner: NSWindow) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllSpaces]
        level = owner.level
        appearance = owner.effectiveAppearance
        contentView = lines
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(on screen: NSScreen, target: NSPoint, topAligned: Bool, owner: NSWindow) {
        guard owner.isVisible else { return }
        lines.topAligned = topAligned
        let bounds = screen.frame
        let anchor = NSRect(x: target.x - bounds.minX, y: target.y - bounds.minY,
                            width: owner.frame.width, height: 0)
        guard !isVisible || frame != bounds || lines.anchor != anchor else { return }
        setFrame(bounds, display: false)
        lines.anchor = anchor
        lines.needsDisplay = true
        order(.below, relativeTo: owner.windowNumber)
    }

    final class Lines: NSView {
        var anchor = NSRect.zero
        private var topY: CGFloat { anchor.maxY + 3 }
        var topAligned = false {
            didSet {
                guard oldValue != topAligned else { return }
                setNeedsDisplay(NSRect(x: 0, y: topY - 2, width: bounds.width, height: 4))
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath()
            for x in [anchor.minX - 2, anchor.maxX + 2] {
                path.move(to: NSPoint(x: x, y: 0))
                path.line(to: NSPoint(x: x, y: bounds.height))
            }
            path.lineWidth = 2
            path.setLineDash([8, 12], count: 2, phase: 0)
            NSColor.gray.withAlphaComponent(0.55).setStroke()
            path.stroke()

            path.removeAllPoints()
            path.move(to: NSPoint(x: 0, y: topY))
            path.line(to: NSPoint(x: bounds.width, y: topY))
            if topAligned { BrandTheme.shared.color.nsColor.setStroke() }
            path.stroke()
        }
    }
}
