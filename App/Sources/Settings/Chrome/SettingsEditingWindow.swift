import AppKit

extension NSWindow {
    /// End active text editing before dispatching a left click outside the editor,
    /// preserving the clicked control's action while leaving read-only text views alone.
    func endEditingIfOutsideClick(_ event: NSEvent) {
        guard event.type == .leftMouseDown,
              let editor = firstResponder as? NSTextView,
              editor.isEditable else { return }
        let input: NSView? = editor.isFieldEditor ? editor.delegate as? NSView : editor
        if let input,
           !input.bounds.contains(input.convert(event.locationInWindow, from: nil)) {
            makeFirstResponder(nil)
        }
    }
}

/// End editing before dispatching an outside click, preserving the clicked control's action.
@MainActor
final class SettingsEditingWindow: NSWindow {
    var onFocusSearch: (() -> Void)?
    #if DEBUG
    var onReturn: (() -> Void)?
    var routesRecorderClicks = false
    #endif

    override var canBecomeKey: Bool {
        super.canBecomeKey && WindowPresentation.allowsAutomaticKeyPromotion(for: self)
    }

    override var canBecomeMain: Bool {
        super.canBecomeMain && WindowPresentation.allowsAutomaticKeyPromotion(for: self)
    }

    #if DEBUG
    private static let interactiveAccessibilityRoles: Set<NSAccessibility.Role> = [
        .button, .checkBox, .popUpButton, .radioButton, .textField, .textArea, .comboBox, .slider, .menuButton,
    ]

    private var hasFocusedInteractiveResponder: Bool {
        guard let responder = firstResponder, responder !== self else { return false }
        if responder is NSControl || responder is HotKeyRecorderField { return true }
        if let text = responder as? NSTextView, text.isEditable { return true }
        if let view = responder as? NSView,
           let role = view.accessibilityRole(),
           Self.interactiveAccessibilityRoles.contains(role) {
            return true
        }
        return false
    }

    func canDispatchReturn(for event: NSEvent) -> Bool {
        guard onReturn != nil, event.type == .keyDown, [36, 76].contains(event.keyCode),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              attachedSheet == nil, NSApp.modalWindow == nil,
              contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) != true,
              !hasFocusedInteractiveResponder else { return false }
        return true
    }
    #endif

    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) ?? true {
            close()
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           let recorder = firstResponder as? HotKeyRecorderField,
           recorder.recording {
            recorder.keyDown(with: event)
            return
        }
        if event.type == .flagsChanged,
           let recorder = firstResponder as? HotKeyRecorderField,
           recorder.recording {
            recorder.flagsChanged(with: event)
            return
        }
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f",
           contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) != true {
            onFocusSearch?()
            return
        }
        #if DEBUG
        if canDispatchReturn(for: event) {
            if !event.isARepeat { onReturn?() }
            return
        }
        #endif
        if event.type == .keyDown, event.keyCode == 48,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let dialog = contentView?.subviews.compactMap({ $0 as? SettingsDialogOverlay }).first {
            dialog.moveFocus(backwards: event.modifierFlags.contains(.shift))
            return
        }
        if event.type == .leftMouseDown {
            #if DEBUG
            // Deliver the tour's first click directly, just like recorder key events.
            if routesRecorderClicks, let contentView, let parent = contentView.superview,
               let recorder = contentView.hitTest(parent.convert(event.locationInWindow, from: nil)) as? HotKeyRecorderField {
                recorder.mouseDown(with: event)
                return
            }
            #endif
            if let recorder = firstResponder as? HotKeyRecorderField,
               !recorder.bounds.contains(recorder.convert(event.locationInWindow, from: nil)) {
                makeFirstResponder(nil)
            } else {
                endEditingIfOutsideClick(event)
            }
        }
        super.sendEvent(event)
    }
}
