import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Join the live AppKit key loop without replacing the SwiftUI button or intercepting clicks.
struct FormButtonAnchor: NSViewRepresentable {
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var identifier: String?
    init(identifier: String? = nil, action: @escaping () -> Void) {
        self.identifier = identifier
        self.action = action
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.focusRingType = .exterior
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
        view.action = enabled ? action : nil
    }

    final class Anchor: NSView {
        var action: (() -> Void)?
        func performClick(_ sender: Any?) { action?() }
        override var acceptsFirstResponder: Bool { action != nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() {
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
    }
}

/// Resolve the live controls on Tab. Dynamic rows, disabled fields and shebang changes
/// then need no parallel registry, and clicks automatically define the starting point.
@MainActor
enum FormKeyLoop {
    static func controls(in root: NSView, includeControls: Bool = false) -> [NSView] {
        var fields: [(view: NSView, top: CGFloat, left: CGFloat)] = []
        func visit(_ view: NSView) {
            guard !view.isHidden, !(view is SettingsChoiceOverlay) else { return }
            let frame: NSView
            if let editor = view as? NSTextView {
                guard editor.isEditable, !editor.isFieldEditor else { return }
                frame = editor.enclosingScrollView ?? editor
            } else if let control = view as? NSControl {
                guard control.isEnabled else { return }
                if let field = control as? NSTextField {
                    guard field.isEditable else { return }
                } else if !includeControls || !control.acceptsFirstResponder {
                    view.subviews.forEach(visit)
                    return
                }
                frame = control
            } else if view is SettingsChoiceAnchorView || view is FormButtonAnchor.Anchor {
                frame = view
            } else {
                view.subviews.forEach(visit)
                return
            }
            guard view.acceptsFirstResponder, !frame.bounds.isEmpty else { return }
            let rect = frame.convert(frame.bounds, to: nil)
            // Compare row centers for controls of unequal height. The multiline editor
            // starts at the top of its column even when the right column has scrolled.
            let offset = frame.enclosingScrollView?.documentVisibleRect.minY ?? 0
            let y = view is NSTextView ? rect.maxY : rect.midY
            fields.append((view, (-y + offset).rounded(), rect.minX))
        }
        visit(root)
        return fields.sorted { ($0.top, $0.left) < ($1.top, $1.left) }.map(\.view)
    }

    static func move(in window: NSWindow, controls: [NSView], backwards: Bool) -> Bool {
        guard !controls.isEmpty else { return false }
        let current = controls.firstIndex { view in
            view === window.firstResponder ||
                (view as? NSTextField)?.currentEditor() === window.firstResponder
        }
        let index = current.map { ($0 + (backwards ? -1 : 1) + controls.count) % controls.count }
            ?? (backwards ? controls.count - 1 : 0)
        let next = controls[index]
        if let choice = next as? SettingsChoiceAnchorView {
            guard choice.focusFromKeyboard() else { return false }
        } else {
            guard window.makeFirstResponder(next) else { return false }
        }
        guard !(next is NSTextView) else { return true }
        if let panel = window as? LauncherPanel, panel.editingForm,
           let scroll = next.enclosingScrollView, let document = scroll.documentView {
            // visibleRect includes the blurred bars. In window coordinates Y grows upward.
            // Reserve only the portion of each bar that overlaps this particular viewport.
            let viewport = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
            let shell = panel.contentLayoutRect
            let top = max(0, viewport.maxY - shell.maxY + LauncherLayout.secondaryHeaderHeight)
            let bottom = max(0, shell.minY + LauncherLayout.actionBarHeight - viewport.minY)
            var target = next.convert(next.bounds, to: nil)
            let ring = max(0, (SettingsMetrics.controlHeight - target.height) / 2) + 4
            target = target.insetBy(dx: 0, dy: -ring)
            target.origin.y -= bottom
            target.size.height += top + bottom
            document.scrollToVisible(document.convert(target, from: nil))
        } else if !next.visibleRect.contains(next.bounds) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
                context.allowsImplicitAnimation = true
                next.scrollToVisible(next.bounds.insetBy(dx: 0, dy: -4))
            }
        }
        return true
    }

    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, let root = window.contentView,
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch Int(event.keyCode) {
        case kVK_Tab where flags.isEmpty || flags == .shift:
            if let dialog = root.subviews.compactMap({ $0 as? SettingsDialogOverlay }).last {
                dialog.moveFocus(backwards: flags == .shift)
                return true
            }
            let fields = controls(in: root)
            guard fields.contains(where: { $0 is SettingsChoiceAnchorView }) else { return false }
            return move(in: window, controls: fields, backwards: flags == .shift)
        case kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter, kVK_DownArrow, kVK_UpArrow:
            guard flags.isEmpty else { return false }
            if let button = window.firstResponder as? FormButtonAnchor.Anchor {
                guard ![kVK_DownArrow, kVK_UpArrow].contains(Int(event.keyCode)) else { return false }
                if !event.isARepeat { button.action?() }
                return true
            }
            guard let choice = window.firstResponder as? SettingsChoiceAnchorView else { return false }
            if !event.isARepeat { choice.openMenu() }
            return true
        default: return false
        }
    }
}
