import AppKit
import SwiftUI
import Theme

#if DEBUG
@MainActor enum SettingsFileSelectionFixture {
    static var url: URL?
    static var pathSelection: ((URL, Bool) -> URL?)?
}
#endif

extension NSSavePanel {
    /// Single-selection settings pickers share the same cancellation and window fallback.
    func beginSettingsSelection(_ onSelect: @escaping @MainActor (URL) -> Void) {
        #if DEBUG
        if let url = SettingsFileSelectionFixture.url { onSelect(url); return }
        #endif
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = self.url else { return }
            onSelect(url)
        }
        if let window = NSApp.keyWindow {
            if window.attachedSheet == nil {
                beginSheetModal(for: window, completionHandler: completion)
            } else if !(window.attachedSheet is NSSavePanel) {
                begin(completionHandler: completion)
            }
        } else {
            begin(completionHandler: completion)
        }
    }
}

extension View {
    /// Present above the entire settings split view, including its sidebar.
    func settingsDialog<Dialog: View>(isPresented: Bool, @ViewBuilder content: () -> Dialog) -> some View {
        background(SettingsDialogAnchor(content: isPresented ? AnyView(content()) : nil))
    }
}

struct SettingsDialogLink: View {
    enum Style { case link, external, button(loading: Bool) }
    let title: String
    let identifier: String
    var disabled: Bool = false
    var style: Style = .link
    let action: () -> Void

    var body: some View {
        Group {
            switch style {
            case .button(let loading):
                DSButton(title: title, loading: loading, action: action)
            case .external:
                SettingsLinkButton(title: title, action: action)
            case .link:
                DSButton(title: title, style: .dialogCancel, action: action)
            }
        }
        .disabled(disabled)
        .accessibilityIdentifier(identifier)
    }
}

private struct SettingsDialogAnchor: NSViewRepresentable {
    let content: AnyView?

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        // The separate hosting view otherwise loses the presenter's toast model and input styling.
        var environment = context.environment
        if environment.settingsControlSurface != nil {
            environment.settingsControlSurface = .dialog
            environment.settingsRowsDimmed = false
        }
        view.dialog = content.map { AnyView($0.environment(\.self, environment)) }
        view.updateDialog()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.removeDialog() }

    final class Anchor: NSView {
        var dialog: AnyView?
        private var overlay: SettingsDialogOverlay?
        private weak var previousResponder: NSResponder?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateDialog()
        }

        func updateDialog() {
            guard let dialog, let window, let container = window.contentView else {
                removeDialog()
                return
            }
            if let overlay {
                overlay.card.rootView = dialog
                return
            }
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                previousResponder = editor.delegate as? NSView
            } else {
                previousResponder = window.firstResponder
            }
            let overlay = SettingsDialogOverlay(content: dialog)
            self.overlay = overlay
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.width, .height]
            container.addSubview(overlay)
            container.layoutSubtreeIfNeeded()
            // Give the native field focus after SwiftUI has created its AppKit controls.
            DispatchQueue.main.async { [weak self, weak overlay] in
                guard let self, let overlay, self.overlay === overlay,
                      window.attachedSheet == nil, !AppDialogPresenter.shared.isPresenting(in: window),
                      container.subviews.last(where: { $0 is SettingsDialogOverlay }) === overlay else { return }
                window.makeFirstResponder(overlay.initialFocusControl ?? overlay)
                overlay.scheduleCursorRefresh()
            }
        }

        func removeDialog() {
            guard let overlay else { return }
            let window = overlay.window
            overlay.removeFromSuperview()
            self.overlay = nil
            defer { previousResponder = nil }
            guard window?.attachedSheet == nil, !AppDialogPresenter.shared.isPresenting(in: window) else { return }
            if let view = previousResponder as? NSView, view.window === window {
                window?.makeFirstResponder(view)
            } else {
                window?.makeFirstResponder(nil)
            }
        }
    }
}

/// A full-window hit target with a naturally sized card at the window's center.
final class SettingsDialogOverlay: NSView {
    let card: NSHostingView<AnyView>
    private var cursorTrackingArea: NSTrackingArea?
    private var cursorRefreshPending = false

    init(content: AnyView) {
        card = NSHostingView(rootView: content)
        super.init(frame: .zero)
        setAccessibilityIdentifier("settings-dialog-overlay")
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -2 * DSSpacing.sm),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        cursorTrackingArea = area
        scheduleCursorRefresh()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
        scheduleCursorRefresh()
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
        scheduleCursorRefresh()
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
        scheduleCursorRefresh()
    }

    override func mouseExited(with event: NSEvent) {
        scheduleCursorRefresh()
    }

    func scheduleCursorRefresh() {
        guard !cursorRefreshPending else { return }
        cursorRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cursorRefreshPending = false
            self.refreshCursorForCurrentMouseLocation()
        }
    }

    private func refreshCursorForCurrentMouseLocation() {
        guard let window, window.isVisible else { return }
        let screenPoint = NSEvent.mouseLocation
        let topWindowNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        guard topWindowNumber == window.windowNumber else { return }
        let locationInWindow = window.convertPoint(fromScreen: screenPoint)
        updateCursor(at: locationInWindow)
    }

    private func updateCursor(at locationInWindow: NSPoint) {
        cursor(at: locationInWindow)?.set()
    }

    func cursor(at locationInWindow: NSPoint) -> NSCursor? {
        guard let window, let content = window.contentView,
              bounds.contains(convert(locationInWindow, from: nil)) else { return nil }
        if let cursor = ActionArrowCursor.CursorView.cursor(at: locationInWindow, in: window, above: self) {
            return cursor
        }
        guard let hit = content.hitTest(locationInWindow),
              hit === self || hit.isDescendant(of: self) else { return nil }
        return isTextCursorTarget(hit) ? .iBeam : .arrow
    }

    private func isTextCursorTarget(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current, candidate !== self {
            if let textView = candidate as? NSTextView,
               textView.isEditable || textView.isSelectable {
                return true
            }
            if let textField = candidate as? NSTextField,
               textField.isEditable || textField.isSelectable {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    func moveFocus(backwards: Bool) {
        guard let window else { return }
        _ = FormKeyLoop.move(in: window, controls: keyControls, backwards: backwards)
    }

    var initialFocusControl: NSView? {
        // A choice-only dialog should not start with keyboard focus on Cancel.
        keyControls.first { ($0 as? NSTextField)?.isEditable == true || $0 is NSTextView }
    }

    var keyControls: [NSView] {
        FormKeyLoop.controls(in: card, includeControls: true)
    }
}
