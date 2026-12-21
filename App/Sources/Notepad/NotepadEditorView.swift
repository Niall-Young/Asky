import AppKit
import Contracts
import SwiftUI
import Theme

/// Scroll view with Asky's indicator flashing and IME coordinate invalidation on resize.
private final class NotepadScrollView: NSScrollView {
    override func flashScrollers() {
        super.flashScrollers()
        flashAskyScrollIndicator()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let changed = frame.origin != newOrigin
        super.setFrameOrigin(newOrigin)
        if changed { invalidateIMEIfComposing() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { invalidateIMEIfComposing() }
    }

    private func invalidateIMEIfComposing() {
        guard let editor = documentView as? NotepadTextView, editor.hasMarkedText() else { return }
        editor.inputContext?.invalidateCharacterCoordinates()
    }
}

/// Custom `NSTextView` for Markdown note editing with IME safety, native Undo/Redo,
/// `ComposerListEditing` list continuation/indent/outdent, and E13 hover-cursor protection.
final class NotepadTextView: NSTextView {
    var placeholderText: String = "" {
        didSet {
            if oldValue != placeholderText { needsDisplay = true }
        }
    }
    var placeholderColor: NSColor = .placeholderTextColor {
        didSet {
            if oldValue != placeholderColor { needsDisplay = true }
        }
    }
    var editorTextColor: NSColor { ThemeColor.kText.nsColor(for: editorScheme) }

    static let typography = MarkdownTextStyle(fontSize: 16)
    static let editorFont = NSFont.systemFont(ofSize: typography.fontSize, weight: .regular)
    var editorScheme: ColorScheme = .light {
        didSet {
            if oldValue != editorScheme { applyTypographyToStorage() }
        }
    }

    func baseAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: Self.editorFont,
            .foregroundColor: editorTextColor,
            .paragraphStyle: Self.typography.paragraph(),
        ]
    }

    private let markdown = NotepadMarkdown()

    func applyTypographyToStorage() {
        insertionPointColor = editorTextColor
        layoutManager?.delegate = markdown
        markdown.render(in: self)
    }

    override func didChangeText() {
        super.didChangeText()
        applyTypographyToStorage()
    }

    func updateMarkdownSelection() {
        markdown.selectionChanged(in: self)
    }

    func replaceEntireDocument(_ newText: String) {
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        undoManager?.removeAllActions()
        let attrs = baseAttributes()
        if let storage = textStorage {
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: newText, attributes: attrs))
            storage.endEditing()
        } else {
            string = newText
        }
        typingAttributes = attrs
        let startRange = NSRange(location: 0, length: 0)
        setSelectedRange(startRange)
        applyTypographyToStorage()
        scrollRangeToVisible(startRange)
        enclosingScrollView?.contentView.scroll(to: .zero)
        enclosingScrollView?.reflectScrolledClipView(enclosingScrollView!.contentView)
        needsDisplay = true
    }

    // MARK: - Rule E13 Cursor Guard

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }

    // MARK: - Placeholder Rendering

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard (textStorage?.length ?? 0) == 0,
              !hasMarkedText(),
              !placeholderText.isEmpty,
              let textContainer else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.editorFont,
            .foregroundColor: placeholderColor,
            .paragraphStyle: Self.typography.paragraph(),
        ]
        let origin = textContainerOrigin
        let padding = textContainer.lineFragmentPadding
        let rect = NSRect(
            x: origin.x + padding,
            y: origin.y,
            width: max(0, bounds.width - origin.x * 2 - padding * 2),
            height: max(24, bounds.height - origin.y * 2)
        )
        (placeholderText as NSString).draw(in: rect, withAttributes: attrs)
    }

    // MARK: - ComposerListEditing Integration (IME-safe)

    private func applyListEdit(_ edit: ComposerListEdit) -> Bool {
        guard shouldChangeText(in: edit.replaceRange, replacementString: edit.replacement) else {
            return false
        }
        textStorage?.replaceCharacters(
            in: edit.replaceRange,
            with: NSAttributedString(string: edit.replacement, attributes: baseAttributes())
        )
        didChangeText()
        setSelectedRange(edit.selectedRange)
        typingAttributes = baseAttributes()
        scrollRangeToVisible(edit.selectedRange)
        return true
    }

    private func applyListNewlineIfNeeded() -> Bool {
        guard !hasMarkedText(),
              let edit = ComposerListEditing.handleNewline(in: string, selectedRange: selectedRange()) else {
            return false
        }
        return applyListEdit(edit)
    }

    private func applyListBackspaceIfNeeded() -> Bool {
        guard !hasMarkedText(),
              let edit = ComposerListEditing.handleBackspace(in: string, selectedRange: selectedRange()) else {
            return false
        }
        return applyListEdit(edit)
    }

    private func applyListTabIfNeeded(shift: Bool) -> Bool {
        guard !hasMarkedText(),
              let edit = ComposerListEditing.handleTab(in: string, selectedRange: selectedRange(), shift: shift) else {
            return false
        }
        return applyListEdit(edit)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        // A space after a fresh fence starts the body. Otherwise the first text typed
        // after that space would disappear into the hidden language marker.
        let input = (insertString as? NSAttributedString)?.string ?? insertString as? String
        if !hasMarkedText(), let input, selectedRange().length == 0,
           replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           let storage = textStorage, selectedRange().location == storage.length, storage.length >= 3 {
            if storage.attribute(.notepadPendingFence, at: storage.length - 1, effectiveRange: nil) != nil,
               let first = input.first, !first.isNewline {
                super.insertText("\n" + input, replacementRange: replacementRange)
                return
            }
            let start = storage.length - 3
            let text = string as NSString
            if input == " ", (start == 0 || text.character(at: start - 1) == 10),
               ["```", "~~~"].contains(text.substring(from: start)), !markdown.isCode(at: start) {
                super.insertText("\n", replacementRange: replacementRange)
                return
            }
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    override func insertNewline(_ sender: Any?) {
        if applyListNewlineIfNeeded() { return }
        super.insertNewline(sender)
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        if applyListNewlineIfNeeded() { return }
        super.insertNewlineIgnoringFieldEditor(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        if applyListBackspaceIfNeeded() { return }
        super.deleteBackward(sender)
    }

    override func insertTab(_ sender: Any?) {
        if applyListTabIfNeeded(shift: false) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if applyListTabIfNeeded(shift: true) { return }
        super.insertBacktab(sender)
    }

    // MARK: - Markdown Formatting (IME-safe, Undo-friendly)

    func applyMarkdownAction(_ action: NotepadMarkdownAction) {
        guard !hasMarkedText() else { return }
        let current = string
        let edit = NotepadMarkdownFormatter.apply(action, to: current, selectedRange: selectedRange())
        let (replaceRange, replacement) = Self.minimalReplacement(from: current, to: edit.text)
        if replaceRange.length > 0 || !replacement.isEmpty {
            guard shouldChangeText(in: replaceRange, replacementString: replacement) else { return }
            textStorage?.replaceCharacters(
                in: replaceRange,
                with: NSAttributedString(string: replacement, attributes: baseAttributes())
            )
            didChangeText()
        }
        let maxLength = (string as NSString).length
        let clampedLoc = max(0, min(edit.selectedRange.location, maxLength))
        let clampedLen = max(0, min(edit.selectedRange.length, maxLength - clampedLoc))
        let targetRange = NSRange(location: clampedLoc, length: clampedLen)
        setSelectedRange(targetRange)
        markdown.updateTypingAttributes(in: self)
        scrollRangeToVisible(targetRange)
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
    }

    private static func minimalReplacement(from oldText: String, to newText: String) -> (NSRange, String) {
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length
        var prefix = 0
        let minLen = min(oldLen, newLen)
        while prefix < minLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }
        var oldEnd = oldLen
        var newEnd = newLen
        while oldEnd > prefix && newEnd > prefix && oldNS.character(at: oldEnd - 1) == newNS.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        let replaceRange = NSRange(location: prefix, length: oldEnd - prefix)
        let replacement = newNS.substring(with: NSRange(location: prefix, length: newEnd - prefix))
        return (replaceRange, replacement)
    }

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }
}

/// SwiftUI bridge hosting `NotepadTextView` inside an `NSScrollView`.
struct NotepadEditorView: NSViewRepresentable {
    let text: String
    let documentNonce: UInt64
    let focusNonce: UInt64
    let allowsAutoFocus: Bool
    let formatRequest: (nonce: UInt64, action: NotepadMarkdownAction)?
    let onReady: (NotepadTextView) -> Void
    let placeholder: String
    let onTextChange: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(allowsAutoFocus: allowsAutoFocus, onTextChange: onTextChange)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NotepadScrollView()
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay

        let textStorage = NSTextStorage()
        let layoutManager = NotepadLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let textView = NotepadTextView(frame: .zero, textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 19, height: 20)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.placeholderText = placeholder
        textView.editorScheme = colorScheme
        textView.placeholderColor = ThemeColor.kTextSubtlest.nsColor(for: colorScheme)
        textView.replaceEntireDocument(text)

        scrollView.documentView = textView
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        onReady(textView)
        context.coordinator.textView = textView
        context.coordinator.allowsAutoFocus = allowsAutoFocus
        context.coordinator.lastDocumentNonce = documentNonce
        context.coordinator.lastFormatNonce = formatRequest?.nonce ?? 0
        if allowsAutoFocus {
            context.coordinator.scheduleFocus(nonce: focusNonce)
        } else {
            context.coordinator.lastFocusNonce = focusNonce
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onTextChange = onTextChange
        context.coordinator.allowsAutoFocus = allowsAutoFocus
        guard let textView = context.coordinator.textView else { return }

        textView.placeholderText = placeholder
        textView.editorScheme = colorScheme
        textView.placeholderColor = ThemeColor.kTextSubtlest.nsColor(for: colorScheme)

        if context.coordinator.lastDocumentNonce != documentNonce {
            context.coordinator.lastDocumentNonce = documentNonce
            context.coordinator.isApplyingProgrammaticUpdate = true
            textView.replaceEntireDocument(text)
            context.coordinator.isApplyingProgrammaticUpdate = false
        }

        if let formatRequest, context.coordinator.lastFormatNonce != formatRequest.nonce {
            context.coordinator.lastFormatNonce = formatRequest.nonce
            let action = formatRequest.action
            DispatchQueue.main.async { [weak textView] in
                textView?.applyMarkdownAction(action)
            }
        }

        if allowsAutoFocus, context.coordinator.lastFocusNonce != focusNonce {
            context.coordinator.scheduleFocus(nonce: focusNonce)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var allowsAutoFocus: Bool
        var onTextChange: (String) -> Void
        weak var textView: NotepadTextView?
        var lastDocumentNonce: UInt64 = 0
        var lastFocusNonce: UInt64 = 0
        var lastFormatNonce: UInt64 = 0
        var isApplyingProgrammaticUpdate = false

        init(allowsAutoFocus: Bool, onTextChange: @escaping (String) -> Void) {
            self.allowsAutoFocus = allowsAutoFocus
            self.onTextChange = onTextChange
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingProgrammaticUpdate else { return }
            textView?.updateMarkdownSelection()
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticUpdate,
                  let textView = notification.object as? NotepadTextView else { return }
            textView.needsDisplay = true
            guard !textView.hasMarkedText() else { return }
            onTextChange(textView.string)
        }

        func scheduleFocus(nonce: UInt64) {
            lastFocusNonce = nonce
            guard allowsAutoFocus else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.allowsAutoFocus,
                      let textView = self.textView,
                      let window = textView.window else { return }
                if window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                }
            }
        }
    }
}
