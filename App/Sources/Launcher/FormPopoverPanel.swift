import SwiftUI

/// The owner stays key, including while a searchable menu edits its query.
final class FormPopoverPanel: SurfacePanel {
    private var cancel: (() -> Void)?
    private var outsideMonitor: Any?
    private weak var anchor: NSView?

    static func placement(trigger: CGRect, size: CGSize, screen: CGRect) -> CGRect {
        let gap = FormPickerOverlayMetrics.triggerGap
        let below = trigger.minY - gap - size.height
        let y = below >= screen.minY ? below : trigger.maxY + gap
        let x = max(screen.minX, min(trigger.minX, screen.maxX - size.width))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    static func placement(anchor: NSView, size: CGSize) -> CGRect {
        guard let window = anchor.window else { return .zero }
        let trigger = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let center = CGPoint(x: trigger.midX, y: trigger.midY)
        let display = NSScreen.screens.first { $0.frame.contains(center) } ?? window.screen ?? NSScreen.main
        return placement(trigger: trigger, size: size, screen: display?.visibleFrame ?? .infinite)
    }

    init(anchor: NSView, scheme: ColorScheme?, cancel: @escaping () -> Void) {
        self.anchor = anchor
        self.cancel = cancel
        super.init()
        animationBehavior = .none
        level = anchor.window?.level ?? .floating
        let inherited = anchor.effectiveAppearance
        if let scheme, (inherited.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) != (scheme == .dark) {
            appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        } else {
            appearance = inherited
        }
    }

    func resize(to size: CGSize) {
        guard let anchor else { return }
        setFrame(Self.placement(anchor: anchor, size: size), display: false)
    }

    func attach() {
        guard let anchor, let owner = anchor.window else { invalidate(); return }
        matchesActiveAppearance = owner.isKeyWindow
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification, SelectSessions.willOpen] {
            center.addObserver(self, selector: #selector(invalidate), name: name, object: owner)
        }
        center.addObserver(self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: owner)
        var ancestor = anchor.superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                center.addObserver(self, selector: #selector(invalidate), name: NSView.boundsDidChangeNotification, object: clip)
            }
            ancestor = view.superview
        }
        if owner.isVisible {
            center.addObserver(self, selector: #selector(checkOwner), name: NSWindow.didChangeOcclusionStateNotification, object: owner)
            outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    if !ScreenshotSelectionOverlaySession.isOverlayVisible { self?.invalidate() }
                }
            }
        }
        owner.addChildWindow(self, ordered: .above)
    }

    @objc private func resigned() {
        if !ScreenshotSelectionOverlaySession.isOverlayVisible { invalidate() }
    }

    @objc private func checkOwner() {
        if parent?.isVisible != true { invalidate() }
    }

    @objc func invalidate() { cancel?() }

    func detach() {
        cancel = nil
        NotificationCenter.default.removeObserver(self)
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
        parent?.removeChildWindow(self)
        contentView = nil
        close()
    }

    /// Local key monitors handle navigation first. Keep composition and editing in AppKit.
    func editSearch(_ event: NSEvent) -> Bool {
        guard let editor = firstResponder as? NSTextView else { return false }
        if event.modifierFlags.contains(.command) { return editor.performKeyEquivalent(with: event) }
        editor.keyDown(with: event)
        return true
    }
}
