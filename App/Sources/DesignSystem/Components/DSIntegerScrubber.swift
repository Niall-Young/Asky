import AppKit
import SwiftUI

/// Window coordinates keep sub-point motion, even when a live preview changes the layout.
struct DSIntegerScrub {
    private static let step: CGFloat = 2.5
    var anchor: CGFloat
    var value: Int
    let limits: ClosedRange<Int>

    static func accepts(prefix: Bool, option: Bool) -> Bool { prefix || option }

    mutating func move(to x: CGFloat) -> Int? {
        let steps = Int((x - anchor) / Self.step)
        let next = min(limits.upperBound, max(limits.lowerBound, value + steps))
        // Discard overshoot at a stop so reversing direction works immediately.
        if next != value + steps {
            anchor = x
        } else {
            anchor += CGFloat(steps) * Self.step
        }
        guard next != value else { return nil }
        value = next
        return next
    }
}

/// Overlay a labeled numeric field. Ordinary field clicks pass through to the native editor.
/// Capture the callback at mouse-down so the caller can restore its exact snapshot on Escape.
struct DSIntegerScrubber: NSViewRepresentable {
    let value: Int
    let limits: ClosedRange<Int>
    let prefixWidth: CGFloat
    let change: (Int?) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.input = context.environment.isEnabled ? self : nil
    }

    static func cancel(in window: NSWindow?) -> Bool {
        guard let window, let active = Surface.active, active.window === window else { return false }
        active.finish(cancel: true)
        return true
    }

    final class Surface: NSView {
        fileprivate static weak var active: Surface?
        fileprivate var input: DSIntegerScrubber?
        private var drag: DSIntegerScrub?
        private var update: ((Int?) -> Void)?
        private var needsOption = false
        private var resizing = false
        private var monitor: Any?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard !trackingAreas.contains(where: { $0.owner === self }) else { return }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                .cursorUpdate, .mouseMoved, .mouseEnteredAndExited], owner: self))
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            finish()
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard let newWindow else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(resign),
                name: NSWindow.didResignKeyNotification, object: newWindow)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.flagsChanged(with: event) }
                return event
            }
        }

        isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
        @objc private func resign() { finish() }

        private func accepts(_ point: CGPoint, option: Bool) -> Bool {
            guard let input, visibleRect.contains(point), !isHiddenOrHasHiddenAncestor else { return false }
            return DSIntegerScrub.accepts(prefix: point.x < input.prefixWidth, option: option)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let option = NSApp.currentEvent?.modifierFlags.contains(.option) ?? NSEvent.modifierFlags.contains(.option)
            return accepts(convert(point, from: superview), option: option) ? self : nil
        }

        override func flagsChanged(with event: NSEvent) {
            let option = event.modifierFlags.contains(.option)
            if needsOption && !option { finish(); return }
            guard let window, window.isKeyWindow else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            cursor(accepts(point, option: option))
        }

        override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { cursor(false) }
        override func mouseMoved(with event: NSEvent) {
            cursor(accepts(convert(event.locationInWindow, from: nil), option: event.modifierFlags.contains(.option)))
        }

        private func cursor(_ show: Bool) {
            if show && window?.isKeyWindow == true && (Self.active == nil || Self.active === self) {
                NSCursor.resizeLeftRight.set()
                resizing = true
            } else if resizing {
                if NSCursor.current == .resizeLeftRight { NSCursor.arrow.set() }
                resizing = false
            }
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let option = event.modifierFlags.contains(.option)
            guard let input, accepts(point, option: option) else { return }
            Self.active = self
            needsOption = option
            drag = DSIntegerScrub(anchor: event.locationInWindow.x, value: input.value, limits: input.limits)
            update = input.change
            cursor(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard drag != nil else { return }
            if needsOption && !event.modifierFlags.contains(.option) { finish(); return }
            cursor(visibleRect.contains(convert(event.locationInWindow, from: nil)))
            if let value = drag?.move(to: event.locationInWindow.x) { update?(value) }
        }

        override func mouseUp(with event: NSEvent) { finish() }

        fileprivate func finish(cancel: Bool = false) {
            if Self.active === self { Self.active = nil }
            let restore = update
            drag = nil
            update = nil
            needsOption = false
            cursor(false)
            if cancel { restore?(nil) }
        }
    }
}
