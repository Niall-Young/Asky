import AppKit

/// Observes outside presses without placing windows over the user's other apps.
/// Local events are forwarded unchanged; global observation never consumes input.
@MainActor
final class OutsideClickDismissal {
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var dismiss: () -> Void = {}
    private var contains: (NSPoint) -> Bool = { _ in false }

    func show(contains: @escaping (NSPoint) -> Bool,
              dismiss: @escaping () -> Void) {
        hide()
        self.contains = contains
        self.dismiss = dismiss
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
        }
    }

    isolated deinit { hide() }

    func hide() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        dismiss = {}
        contains = { _ in false }
    }

    private func observe(_ event: NSEvent) {
        guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        guard !contains(point) else { return }
        dismiss()
    }
}

/// Shared local event monitor for in-window transient popovers and menus:
/// dismisses on Escape, outside clicks (consuming clicks inside the same window),
/// and optionally on scroll-wheel events outside the popover's views.
@MainActor
final class LocalPopoverDismissMonitor {
    private var monitor: Any?

    func start(
        views: @escaping @MainActor () -> [NSView?],
        dismissOnScroll: Bool = false,
        onScrollDismiss: (@MainActor () -> Void)? = nil,
        onKeyDown: (@MainActor (NSEvent) -> Bool)? = nil,
        dismiss: @escaping @MainActor () -> Void
    ) {
        stop()
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown]
        if dismissOnScroll { mask.insert(.scrollWheel) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            if MainActor.assumeIsolated({ ScreenshotSelectionOverlaySession.isOverlayVisible }) {
                return event
            }
            let point = event.locationInWindow
            let window = event.window
            if event.type == .scrollWheel {
                MainActor.assumeIsolated {
                    if !Self.contains(point: point, in: window, views: views()) {
                        (onScrollDismiss ?? dismiss)()
                    }
                }
                return event
            }
            if event.type == .keyDown, let onKeyDown {
                return MainActor.assumeIsolated { onKeyDown(event) } ? nil : event
            }
            let isEscape = event.type == .keyDown && event.keyCode == 53
            if event.type == .keyDown && !isEscape { return event }
            let consumed = MainActor.assumeIsolated {
                let currentViews = views()
                if !isEscape, Self.contains(point: point, in: window, views: currentViews) {
                    return false
                }
                let sameWindow = window != nil && currentViews.contains { $0?.window === window }
                dismiss()
                return sameWindow
            }
            return consumed ? nil : event
        }
    }

    isolated deinit { stop() }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static func contains(point: NSPoint, in window: NSWindow?, views: [NSView?]) -> Bool {
        views.contains { view in
            guard let view, window === view.window else { return false }
            return view.bounds.contains(view.convert(point, from: nil))
        }
    }
}
