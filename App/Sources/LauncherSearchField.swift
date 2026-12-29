import AppKit
import SwiftUI

/// Owns the active AppKit field editor so consuming a command updates visible text immediately.
struct LauncherSearchField: View {
    @Binding var text: String
    var fontSize: CGFloat
    var textColor: NSColor
    var accessibilityLabel = NSLocalizedString("搜索应用、文件、标签页或命令", comment: "")
    var placeholder: String
    var placeholderColor: NSColor? = nil
    var placeholderLineBreakMode: NSLineBreakMode = .byTruncatingTail
    var completion: String? = nil
    var backspaceOnEmpty: () -> Bool
    var move: (Int) -> Void
    /// When set, ←/→ switch items instead of moving the caret.
    var submit: (Bool) -> Void
    /// ⌥⌘C; return false to let the shortcut fall through.
    var copyPath: (() -> Bool)? = nil
    /// ⌘F; reveals the selected file/app in Finder.
    var revealInFinder: (() -> Bool)? = nil
    var copyPathShortcut = LauncherActionShortcut.copyPath
    var revealInFinderShortcut = LauncherActionShortcut.revealInFinder
    var enterFolder: (() -> Bool)? = nil
    var shortcuts = SettingsPreferences()
    var shortcutScope = "launcher"
    var automaticallyFocus = true
    var onCreate: ((NSTextField) -> Void)? = nil

    var body: some View {
        Representable(parent: self)
            .singleLineInputOpticalCenter()
    }

    private struct Representable: NSViewRepresentable {
        let parent: LauncherSearchField

        func makeCoordinator() -> Coordinator { Coordinator(parent) }

        func makeNSView(context: Context) -> NSTextField {
            let field = CompletionTextField()
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.delegate = context.coordinator
            field.setAccessibilityLabel(parent.accessibilityLabel)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            parent.onCreate?(field)
            if parent.automaticallyFocus {
                DispatchQueue.main.async { [weak field] in
                    guard let field else { return }
                    field.window?.makeFirstResponder(field)
                }
            }
            return field
        }

        func updateNSView(_ field: NSTextField, context: Context) {
            context.coordinator.parent = parent
            let placeholderChanged = context.coordinator.configure(field)
            context.coordinator.synchronize(field)
            if placeholderChanged, field.currentEditor() != nil, field.stringValue.isEmpty,
               let window = field.window {
                window.endEditing(for: field)
                window.makeFirstResponder(field)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LauncherSearchField
        init(_ parent: LauncherSearchField) { self.parent = parent }

        @discardableResult
        func configure(_ field: NSTextField) -> Bool {
            // AppKit forwards these setters to the live field editor. Reapplying
            // identical attributes on every result batch resets its layout/caret.
            let font = NSFont.systemFont(ofSize: parent.fontSize)
            if field.font != font { field.font = font }
            if field.textColor != parent.textColor { field.textColor = parent.textColor }
            if let field = field as? CompletionTextField {
                if field.completion != parent.completion { field.completion = parent.completion }
                field.copyPath = parent.copyPath
                field.revealInFinder = parent.revealInFinder
                field.copyPathShortcut = parent.copyPathShortcut
                field.revealInFinderShortcut = parent.revealInFinderShortcut
            }
            var placeholderChanged = false
            if let color = parent.placeholderColor {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = parent.placeholderLineBreakMode
                let value = NSAttributedString(
                    string: parent.placeholder,
                    attributes: [.foregroundColor: color, .font: font, .paragraphStyle: style]
                )
                if field.placeholderAttributedString != value {
                    field.placeholderAttributedString = value
                    placeholderChanged = true
                }
            } else if field.placeholderString != parent.placeholder {
                field.placeholderString = parent.placeholder
                placeholderChanged = true
            }
            return placeholderChanged
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.text = CompletionTextField.searchText(field.stringValue)
            // SwiftUI can defer pushing a transformed Binding back into its TextField.
            // Update the live editor during the same delegate callback instead.
            synchronize(field)
        }

        func synchronize(_ field: NSTextField) {
            let editor = field.currentEditor() as? NSTextView
            defer { (field as? CompletionTextField)?.updateCompletion() }
            guard editor?.hasMarkedText() != true else { return }
            let value = CompletionTextField.searchText(parent.text)
            let editorNeedsUpdate = editor.map { $0.string != value } ?? false
            if field.stringValue != value { field.stringValue = value }
            if let editor, editorNeedsUpdate {
                editor.string = value
                editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let event = NSApp.currentEvent
            let clipboard = parent.shortcutScope == "clipboard"
            func matches(_ action: LocalShortcutAction) -> Bool {
                let shortcut = parent.shortcuts.shortcut(action)
                if let event { return shortcut.matches(event) }
                return shortcut.hasSameKeys(as: action.defaultShortcut)
            }
            if selector == #selector(NSResponder.cancelOperation(_:)),
               !matches(clipboard ? .clipboardEscape : .launcherEscape) { return true }
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                guard matches(.enterFolder), parent.enterFolder?() == true else { return false }
                if let field = control as? NSTextField { synchronize(field) }
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                guard matches(.back), parent.text.isEmpty, parent.backspaceOnEmpty() else { return false }
                if let field = control as? NSTextField { synchronize(field) }
                return true
            case #selector(NSResponder.moveUp(_:)):
                guard matches(clipboard ? .clipboardUp : .launcherUp) else { return false }
                parent.move(-1)
                return true
            case #selector(NSResponder.moveDown(_:)):
                guard matches(clipboard ? .clipboardDown : .launcherDown) else { return false }
                parent.move(1)
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                let secondary = matches(clipboard ? .clipboardCopy : .askAI)
                guard secondary || matches(clipboard ? .paste : .execute) else { return false }
                parent.submit(secondary)
                return true
            default:
                return false
            }
        }
    }
}

/// A display-only suffix: it never enters the binding, selection, clipboard, or IME buffer.
@MainActor
final class CompletionTextField: NSTextField {
    nonisolated static func searchText(_ text: String) -> String {
        let prefix = text.limitedPaste(maxBytes: 16 * 1024).prefix(2_048)
        return String(prefix.map { $0.isNewline ? " " : $0 })
    }

    /// Bound the replacement before AppKit lays out the field editor.
    private final class SearchFormatter: Formatter {
        override func string(for obj: Any?) -> String? { obj as? String }

        override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
                                     for string: String, errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
            obj?.pointee = string as NSString
            return true
        }

        override func isPartialStringValid(_ partialString: String,
                                           newEditingString newString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                                           errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
            let bounded = CompletionTextField.searchText(partialString)
            guard bounded != partialString else { return true }
            newString?.pointee = bounded as NSString
            return false
        }
    }

    private let suffix = CompletionLabel(labelWithString: "")
    private struct CompletionLayout: Equatable {
        let completion: String
        let font: NSFont?
        let value: String
        let bounds: NSRect
        let editor: ObjectIdentifier?
        let editorFrame: NSRect?
        let visibleRect: NSRect?
    }
    private var lastLayout: CompletionLayout?
    var completion: String?
    var copyPath: (() -> Bool)?
    var revealInFinder: (() -> Bool)?
    var copyPathShortcut = LauncherActionShortcut.copyPath
    var revealInFinderShortcut = LauncherActionShortcut.revealInFinder

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        formatter = SearchFormatter()
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        lineBreakMode = .byClipping
        suffix.isHidden = true
        suffix.textColor = .tertiaryLabelColor
        suffix.setAccessibilityElement(false)
        addSubview(suffix)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)),
            name: NSTextView.didChangeSelectionNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func selectionChanged(_ notification: Notification) {
        guard let editor = currentEditor(), notification.object as? NSTextView === editor else { return }
        updateCompletion()
    }

    /// The window offers key equivalents to views before the main menu, so ⌥⌘C wins over ⌘C here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if copyPathShortcut.matches(event), (currentEditor() as? NSTextView)?.hasMarkedText() != true,
           copyPath?() == true { return true }
        if revealInFinderShortcut.matches(event), (currentEditor() as? NSTextView)?.hasMarkedText() != true,
           revealInFinder?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func layout() {
        super.layout()
        updateCompletion()
    }

    func updateCompletion() {
        let editor = currentEditor() as? NSTextView
        let value = stringValue
        guard let completion, !completion.isEmpty, !value.isEmpty,
              editor?.hasMarkedText() != true,
              editor.map({ $0.selectedRange() == NSRange(location: $0.string.utf16.count, length: 0)
                  && $0.string == value && window != nil }) ?? true else {
            lastLayout = nil
            if !suffix.isHidden { suffix.isHidden = true }
            return
        }
        let inputs = CompletionLayout(completion: completion, font: font, value: value, bounds: bounds,
                                      editor: editor.map(ObjectIdentifier.init), editorFrame: editor?.frame,
                                      visibleRect: editor?.visibleRect)
        guard inputs != lastLayout else { return }
        lastLayout = inputs
        if suffix.stringValue != completion || suffix.font != font {
            if suffix.stringValue != completion { suffix.stringValue = completion }
            if suffix.font != font { suffix.font = font }
            suffix.sizeToFit()
        }
        let x: CGFloat
        if let editor, let window {
            let caret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            x = convert(window.convertFromScreen(caret), from: nil).maxX + 8
        } else {
            x = (value as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 18)]).width + 11
        }
        let fits = x >= bounds.minX && x + suffix.frame.width <= bounds.maxX
        if fits {
            let origin = NSPoint(x: x, y: bounds.midY - suffix.frame.height / 2)
            if suffix.frame.origin != origin { suffix.setFrameOrigin(origin) }
        }
        if suffix.isHidden == fits { suffix.isHidden = !fits }
    }
}

@MainActor
private final class CompletionLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
