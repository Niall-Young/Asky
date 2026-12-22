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
    var onReturn: (() -> Void)?

    override var canBecomeKey: Bool {
        super.canBecomeKey && WindowPresentation.allowsAutomaticKeyPromotion(for: self)
    }

    override var canBecomeMain: Bool {
        super.canBecomeMain && WindowPresentation.allowsAutomaticKeyPromotion(for: self)
    }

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
        if let onReturn, event.type == .keyDown, [36, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           attachedSheet == nil, NSApp.modalWindow == nil,
           contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) != true {
            if !event.isARepeat { onReturn() }
            return
        }
        if event.type == .keyDown, event.keyCode == 48,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let dialog = contentView?.subviews.compactMap({ $0 as? SettingsDialogOverlay }).first {
            dialog.moveFocus(backwards: event.modifierFlags.contains(.shift))
            return
        }
        if event.type == .leftMouseDown {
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
