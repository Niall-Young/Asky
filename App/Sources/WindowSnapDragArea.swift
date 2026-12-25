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
            guides?.show(on: screen, target: target,
                         alignedX: point.x == target.x, alignedY: point.y == target.y, owner: window)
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
            guides.dismiss()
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

    func show(on screen: NSScreen, target: NSPoint, alignedX: Bool, alignedY: Bool, owner: NSWindow) {
        guard owner.isVisible else { return }
        lines.setAligned(x: alignedX, y: alignedY)
        let bounds = screen.frame
        let anchor = NSRect(x: target.x - bounds.minX, y: target.y - bounds.minY,
                            width: owner.frame.width, height: 0)
        guard !isVisible || frame != bounds || lines.anchor != anchor else { return }
        setFrame(bounds, display: false)
        lines.anchor = anchor
        lines.needsDisplay = true
        order(.below, relativeTo: owner.windowNumber)
    }

    func dismiss() {
        lines.stopFlash()
        orderOut(nil)
    }

    final class Lines: NSView {
        var anchor = NSRect.zero
        private var topY: CGFloat { anchor.maxY + 3 }
        private var alignedX = false
        private var alignedY = false
        private var sideFlashStart: TimeInterval?
        private var topFlashStart: TimeInterval?
        private var flashTimer: Timer?
        private static let flashDuration: TimeInterval = 0.45
        private(set) var sideFlashAlpha: CGFloat = 0
        private(set) var topFlashAlpha: CGFloat = 0

        /// Each axis flashes only the guides it snaps to: the horizontal guide
        /// for top alignment and both vertical guides together for horizontal
        /// alignment.
        func setAligned(x: Bool, y: Bool, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            let sideEngaged = x && !alignedX
            let topEngaged = y && !alignedY
            alignedX = x
            alignedY = y
            guard sideEngaged || topEngaged else { return }
            if sideEngaged {
                sideFlashStart = now
                sideFlashAlpha = 1
            }
            if topEngaged {
                topFlashStart = now
                topFlashAlpha = 1
            }
            setNeedsDisplay(bounds)
            if flashTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.advanceFlash(to: ProcessInfo.processInfo.systemUptime)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                flashTimer = timer
            }
        }

        /// `now` drives the fade; tests pass explicit timestamps.
        func advanceFlash(to now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            guard sideFlashStart != nil || topFlashStart != nil else { return }
            if let start = sideFlashStart {
                sideFlashAlpha = progressAlpha(at: now, start: start)
                if sideFlashAlpha == 0 { sideFlashStart = nil }
            }
            if let start = topFlashStart {
                topFlashAlpha = progressAlpha(at: now, start: start)
                if topFlashAlpha == 0 { topFlashStart = nil }
            }
            if sideFlashStart == nil && topFlashStart == nil {
                stopFlash()
            }
            setNeedsDisplay(bounds)
        }

        private func progressAlpha(at now: TimeInterval, start: TimeInterval) -> CGFloat {
            let progress = min(max((now - start) / Self.flashDuration, 0), 1)
            let remaining = 1 - progress
            return remaining * remaining
        }

        isolated deinit {
            stopFlash()
        }

        func stopFlash() {
            flashTimer?.invalidate()
            flashTimer = nil
        }

        override func draw(_ dirtyRect: NSRect) {
            let sides = NSBezierPath()
            for x in [anchor.minX - 2, anchor.maxX + 2] {
                sides.move(to: NSPoint(x: x, y: 0))
                sides.line(to: NSPoint(x: x, y: bounds.height))
            }
            let top = NSBezierPath()
            top.move(to: NSPoint(x: 0, y: topY))
            top.line(to: NSPoint(x: bounds.width, y: topY))
            for path in [sides, top] {
                path.lineWidth = 2
                path.setLineDash([8, 12], count: 2, phase: 0)
            }
            NSColor.gray.withAlphaComponent(0.55).setStroke()
            sides.stroke()
            top.stroke()

            let brand = BrandTheme.shared.color.nsColor
            if sideFlashAlpha > 0 {
                brand.withAlphaComponent(sideFlashAlpha).setStroke()
                sides.stroke()
            }
            if topFlashAlpha > 0 {
                brand.withAlphaComponent(topFlashAlpha).setStroke()
                top.stroke()
            }
        }
    }
}
