import SwiftUI

extension EnvironmentValues {
    @Entry var dsDialogKeyboardEnabled = true
}

/// Scope shortcuts to the visible card. A window-wide SwiftUI default button
/// would also fire in the other Storybook pane or below a nested confirmation.
struct DSDialogKeyboard: NSViewRepresentable {
    let primary: DSDialogAction?
    let close: () -> Void
    @Environment(\.dsDialogKeyboardEnabled) private var enabled

    func makeNSView(context: Context) -> Route { Route() }
    func updateNSView(_ view: Route, context: Context) {
        view.primary = primary
        view.close = enabled ? close : nil
        view.allowSubmission = context.environment.isEnabled
    }

    final class Route: NSView {
        var primary: DSDialogAction?
        var close: (() -> Void)?
        var allowSubmission = true
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated { self?.handle(event) == true }
                return consumed ? nil : event
            }
        }

        isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        func handle(_ event: NSEvent) -> Bool {
            guard let close, let window, event.window === window, let root = window.contentView,
                  !isHiddenOrHasHiddenAncestor, !bounds.isEmpty, window.attachedSheet == nil,
                  SettingsChoicePresenter.shared.activeOverlay?.window !== window,
                  SettingsListMenu.activeOverlay(in: window) == nil,
                  FormPickerOverlayController.active?.popover?.parent !== window,
                  SettingsMoreMenuPresenter.shared.activeOverlay?.window !== window,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true,
                  (window.firstResponder as? HotKeyRecorderField)?.recording != true else { return false }
            let top: NSView? = AppDialogPresenter.shared.activeOverlay(in: window)
                ?? root.subviews.last(where: { $0 is SettingsDialogOverlay })
            if let top, !isDescendant(of: top) { return false }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53 && DSIntegerScrubber.cancel(in: window) { return true }
            if event.keyCode == 53 && flags.isEmpty {
                if !event.isARepeat { close() }
                return true
            }
            if event.keyCode == 48 && (flags.isEmpty || flags == .shift) {
                let region = convert(bounds, to: nil)
                let controls = FormKeyLoop.controls(in: top ?? root, includeControls: true).filter {
                    if top != nil { return true }
                    let frame = $0.convert($0.bounds, to: nil)
                    return region.contains(NSPoint(x: frame.midX, y: frame.midY))
                }
                _ = FormKeyLoop.move(in: window, controls: controls, backwards: flags == .shift)
                return true
            }
            let enter = event.keyCode == 36 || event.keyCode == 76
            if flags.isEmpty, enter || event.keyCode == 49,
               let button = window.firstResponder as? FormButtonAnchor.Anchor,
               convert(bounds, to: nil).intersects(button.convert(button.bounds, to: nil)) {
                if !event.isARepeat { button.action?() }
                return true
            }
            guard enter else { return false }
            if flags.isEmpty, window.firstResponder is SettingsChoiceAnchorView { return false }
            guard let primary, primary.shortcut.matches(flags) else {
                return top is AppDialogOverlay && !(window.firstResponder is NSTextView)
            }
            if allowSubmission && !event.isARepeat { primary.invoke() }
            return true
        }
    }
}
