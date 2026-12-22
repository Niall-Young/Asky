import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

/// Scroll view with Asky's indicator flashing and IME coordinate invalidation on resize.
private final class NotepadScrollView: NSScrollView {
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        documentView?.needsLayout = true
    }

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

    static let typography = MarkdownTextStyle(fontSize: 14)
    static let editorFont = NSFont.systemFont(ofSize: typography.fontSize, weight: .regular)
    var editorContrast: ColorSchemeContrast = .standard {
        didSet {
            if oldValue != editorContrast { applyTypographyToStorage() }
        }
    }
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

    let markdown = NotepadMarkdown()
    let blockControls = NotepadBlockControls()
    var images: NotepadImages?
    private var documentID = UUID()

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.width != newSize.width
        super.setFrameSize(newSize)
        if changed, markdown.hasImages { applyTypographyToStorage() }
    }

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

    // TextKit includes line spacing, compressed paragraph gaps and image heights
    // in the insertion rect. Keep those layout metrics out of the blinking caret.
    private func caretRect(_ rect: NSRect) -> NSRect {
        guard rect.height > 0, let layoutManager, !hasMarkedText() else { return rect }
        let selection = selectedRange()
        guard selection.length == 0, selection.location != NSNotFound else { return rect }
        let font = markdown.caretFont(in: self, at: selection.location)
        let height = layoutManager.defaultLineHeight(for: font)
        guard abs(rect.height - height) > 0.01 else { return rect }
        var result = rect
        result.size.height = height
        // Ordinary line spacing is below the text. Empty separators and code
        // blocks instead have space on both sides of the insertion point.
        if rect.height < height || font.isFixedPitch {
            result.origin.y = rect.midY - height / 2
        }
        return result
    }

    // Overriding drawInsertionPoint makes AppKit fall back to the legacy caret.
    private func alignInsertionIndicator() {
        for case let indicator as NSTextInsertionIndicator in subviews {
            let rect = caretRect(indicator.frame)
            if rect != indicator.frame { indicator.frame = rect }
        }
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        alignInsertionIndicator()
    }

    override func layout() {
        super.layout()
        alignInsertionIndicator()
        blockControls.layout(in: self)
    }

    func setClampedSelection(_ range: NSRange) {
        let length = (string as NSString).length
        let start = min(max(0, range.location), length)
        setSelectedRange(NSRange(location: start, length: min(max(0, range.length), length - start)))
    }

    func replaceEntireDocument(_ newText: String) {
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        documentID = UUID()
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
        setClampedSelection(startRange)
        applyTypographyToStorage()
        scrollRangeToVisible(startRange)
        let topOffset = -(enclosingScrollView?.contentInsets.top ?? 0)
        enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: topOffset))
        enclosingScrollView?.reflectScrolledClipView(enclosingScrollView!.contentView)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if toggleTask(at: point, modifiers: event.modifierFlags) { return }
        if redirectCodeBlockFenceClick(at: point, modifiers: event.modifierFlags) { return }
        if appendLineAfterTrailingCodeBlockIfClickedBelow(at: point, modifiers: event.modifierFlags) { return }
        super.mouseDown(with: event)
    }

    private func appendLineAfterTrailingCodeBlockIfClickedBelow(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              isEditable, !hasMarkedText(),
              let last = markdown.blocks.last, let closing = last.closing,
              let storage = textStorage, let layout = layoutManager,
              let container = textContainer, closing.length > 0, NSMaxRange(closing) == storage.length,
              storage.length > 0,
              (string as NSString).character(at: storage.length - 1) != 10,
              storage.attribute(.notepadHidden, at: closing.location, effectiveRange: nil) == nil else { return false }
        layout.ensureLayout(for: container)
        guard let glyph = layout.notepadGlyph(at: storage.length - 1) else { return false }
        let lastRect = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        guard point.y > lastRect.maxY else { return false }
        window?.makeFirstResponder(self)
        breakUndoCoalescing()
        insertText("\n", replacementRange: NSRange(location: storage.length, length: 0))
        breakUndoCoalescing()
        setClampedSelection(NSRange(location: (string as NSString).length, length: 0))
        return true
    }

    private func lineEndBefore(_ offset: Int, in text: NSString) -> Int {
        var target = min(text.length, max(0, offset))
        if target > 0, text.character(at: target - 1) == 10 { target -= 1 }
        if target > 0, text.character(at: target - 1) == 13 { target -= 1 }
        return target
    }

    private func redirectCodeBlockFenceClick(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              !hasMarkedText(), !blockControls.contains(point: point),
              !markdown.blocks.isEmpty, let container = textContainer,
              let layout = layoutManager, let storage = textStorage else { return false }
        layout.ensureLayout(for: container)
        let origin = textContainerOrigin
        let nsText = string as NSString
        for block in markdown.blocks {
            if block.start < storage.length,
               storage.attribute(.foregroundColor, at: block.start, effectiveRange: nil) as? NSColor == .clear,
               let glyph = layout.notepadGlyph(at: block.start) {
                let full = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
                if point.y >= full.minY && point.y <= full.maxY {
                    let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
                    window?.makeFirstResponder(self)
                    let target = (point.y < used.minY && block.start > 0)
                        ? lineEndBefore(block.start, in: nsText)
                        : min(block.body.location, storage.length)
                    setClampedSelection(NSRange(location: target, length: 0))
                    return true
                }
            }
            if let closing = block.closing, closing.location < storage.length,
               storage.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
               let glyph = layout.notepadGlyph(at: closing.location) {
                let full = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
                if point.y >= full.minY && point.y <= full.maxY {
                    let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
                    window?.makeFirstResponder(self)
                    let target = point.y > used.maxY
                        ? min(NSMaxRange(closing), storage.length)
                        : min(NSMaxRange(block.body), storage.length)
                    setClampedSelection(NSRange(location: target, length: 0))
                    return true
                }
            }
        }
        return false
    }

    private func taskIndex(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Int? {
        guard modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              isEditable, !hasMarkedText(), let layout = layoutManager as? NotepadLayoutManager else { return nil }
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        return layout.taskIndex(at: local)
    }

    func toggleTask(at point: NSPoint, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard let index = taskIndex(at: point, modifiers: modifiers), let storage = textStorage,
              index >= 0, index < storage.length else { return false }
        let range = NSRange(location: index, length: 1)
        let replacement = (storage.string as NSString).character(at: index) == 32 ? "x" : " "
        guard shouldChangeText(in: range, replacementString: replacement), index < storage.length else { return false }
        let selection = selectedRange()
        storage.replaceCharacters(in: range, with: replacement)
        didChangeText()
        setClampedSelection(selection)
        return true
    }

    // MARK: - Rule E13 Cursor Guard

    private func applyInteractiveCursor(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard blockControls.contains(point: point) || taskIndex(at: point, modifiers: event.modifierFlags) != nil else { return false }
        NSCursor.arrow.set()
        return true
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window), !applyInteractiveCursor(event) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window), !applyInteractiveCursor(event) else { return }
        // Leaving a mark within the same text view need not trigger cursorUpdate.
        if NSCursor.current == .arrow { NSCursor.iBeam.set() }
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
        setClampedSelection(edit.selectedRange)
        typingAttributes = baseAttributes()
        scrollRangeToVisible(selectedRange())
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

    /// Exit the active fenced code block onto a normal body line below it (closing an open fence if needed).
    @discardableResult
    func exitCurrentCodeBlock() -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let selection = selectedRange()
        guard let block = markdown.blocks.first(where: {
            selection.location >= $0.body.location && NSMaxRange(selection) <= NSMaxRange($0.body)
        }) else { return false }
        return exitCodeBlock(block, trimTrailingBlankLines: false)
    }

    private func exitCodeBlockIfTrailingBlankNewline() -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let selection = selectedRange()
        guard selection.length == 0,
              let block = markdown.blocks.first(where: { selection.location == NSMaxRange($0.body) }) else {
            return false
        }
        let text = string as NSString
        guard block.body.fitsNotepadLength(text.length) else { return false }
        let bodyText = text.substring(with: block.body)
        let hasDoubleTrailingBlank = bodyText.hasSuffix("\n\n") || bodyText.hasSuffix("\r\n\r\n")
        let emptyWithBlankLine = bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && bodyText.contains("\n")
        guard hasDoubleTrailingBlank || emptyWithBlankLine else { return false }
        return exitCodeBlock(block, trimTrailingBlankLines: true)
    }

    private func exitCodeBlock(_ block: NotepadCodeBlock, trimTrailingBlankLines: Bool) -> Bool {
        let nsText = string as NSString
        guard block.fits(in: nsText) else { return false }
        let openingText = nsText.substring(with: block.opening)
        let trimmedOpening = openingText.drop(while: { $0 == " " || $0 == "\t" })
        let fenceChar = trimmedOpening.first ?? "`"
        let fenceCount = max(3, trimmedOpening.prefix { $0 == fenceChar }.count)
        let fence = String(repeating: String(fenceChar), count: fenceCount)

        var contentEnd = NSMaxRange(block.body)
        if trimTrailingBlankLines {
            var trimmed = 0
            while trimmed < 2, contentEnd > block.body.location {
                if nsText.character(at: contentEnd - 1) == 10 {
                    contentEnd -= 1
                    if contentEnd > block.body.location, nsText.character(at: contentEnd - 1) == 13 {
                        contentEnd -= 1
                    }
                    trimmed += 1
                } else {
                    break
                }
            }
        }

        breakUndoCoalescing()
        if let closing = block.closing {
            let trimRange = NSRange(location: contentEnd, length: max(0, NSMaxRange(block.body) - contentEnd))
            if trimRange.length > 0 {
                insertText("", replacementRange: trimRange)
            }
            let updatedNS = string as NSString
            let shiftedClosingEnd = max(0, min(NSMaxRange(closing) - trimRange.length, updatedNS.length))
            let hasNewlineAfterClosing = shiftedClosingEnd > 0 && updatedNS.character(at: shiftedClosingEnd - 1) == 10
            if !hasNewlineAfterClosing {
                insertText("\n", replacementRange: NSRange(location: shiftedClosingEnd, length: 0))
                setClampedSelection(NSRange(location: shiftedClosingEnd + 1, length: 0))
            } else {
                setClampedSelection(NSRange(location: shiftedClosingEnd, length: 0))
            }
        } else {
            let replaceRange = NSRange(location: contentEnd, length: max(0, NSMaxRange(block.body) - contentEnd))
            let prefix = contentEnd > block.body.location ? "\n" : ""
            let insertion = prefix + fence + "\n"
            insertText(insertion, replacementRange: replaceRange)
            setClampedSelection(NSRange(location: contentEnd + (insertion as NSString).length, length: 0))
        }
        breakUndoCoalescing()
        markdown.updateTypingAttributes(in: self)
        scrollRangeToVisible(selectedRange())
        return true
    }

    override func moveDown(_ sender: Any?) {
        let selection = selectedRange()
        if isEditable, !hasMarkedText(), selection.length == 0,
           let block = markdown.blocks.first(where: {
               $0.closing != nil &&
               selection.location >= $0.body.location && selection.location <= NSMaxRange($0.body)
           }),
           let closing = block.closing, block.fits(in: string as NSString),
           textStorage?.attribute(.notepadHidden, at: closing.location, effectiveRange: nil) == nil {
            let nsText = string as NSString
            let bodyEnd = NSMaxRange(block.body)
            let bodyEndsWithNewline = block.body.length > 0 &&
                (nsText.character(at: bodyEnd - 1) == 10 || nsText.character(at: bodyEnd - 1) == 13)
            let currentLine = nsText.lineRange(for: NSRange(location: selection.location, length: 0))
            let onLastLogicalLine = bodyEndsWithNewline
                ? selection.location == bodyEnd
                : NSMaxRange(currentLine) >= bodyEnd
            if onLastLogicalLine {
                var onLastVisualLine = true
                if !bodyEndsWithNewline, block.body.length > 0,
                   let layout = layoutManager, let container = textContainer {
                    layout.ensureLayout(for: container)
                    let lastBodyIdx = max(block.body.location, bodyEnd - 1)
                    let curIdx = min(max(selection.location, block.body.location), lastBodyIdx)
                    guard let curRect = layout.notepadLine(at: curIdx),
                          let lastRect = layout.notepadLine(at: lastBodyIdx) else { return super.moveDown(sender) }
                    onLastVisualLine = curRect.maxY >= lastRect.maxY - 0.5
                }
                if onLastVisualLine {
                    let closingEnd = NSMaxRange(closing)
                    let hasNewlineAfterClosing = closing.length > 0 &&
                        (nsText.character(at: closingEnd - 1) == 10 || nsText.character(at: closingEnd - 1) == 13)
                    if !hasNewlineAfterClosing, closingEnd == nsText.length {
                        breakUndoCoalescing()
                        insertText("\n", replacementRange: NSRange(location: nsText.length, length: 0))
                        breakUndoCoalescing()
                        setClampedSelection(NSRange(location: (string as NSString).length, length: 0))
                        scrollRangeToVisible(selectedRange())
                        return
                    } else if hasNewlineAfterClosing,
                              textStorage?.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
                              textStorage?.attribute(.notepadHidden, at: closing.location, effectiveRange: nil) == nil {
                        setClampedSelection(NSRange(location: min(closingEnd, nsText.length), length: 0))
                        scrollRangeToVisible(selectedRange())
                        return
                    }
                }
            }
        }
        super.moveDown(sender)
    }

    override func moveUp(_ sender: Any?) {
        let selection = selectedRange()
        if isEditable, !hasMarkedText(), selection.length == 0, let storage = textStorage,
           selection.fitsNotepadLength(storage.length) {
            let nsText = string as NSString
            let currentLine = nsText.lineRange(for: NSRange(location: selection.location, length: 0))
            if let block = markdown.blocks.first(where: {
                guard $0.fits(in: nsText), let closing = $0.closing,
                      closing.location < storage.length,
                      storage.attribute(.foregroundColor, at: closing.location, effectiveRange: nil) as? NSColor == .clear,
                      storage.attribute(.notepadHidden, at: closing.location, effectiveRange: nil) == nil else { return false }
                return currentLine.location == NSMaxRange(closing)
            }) {
                var onFirstVisualLine = true
                if selection.location > currentLine.location, let layout = layoutManager, let container = textContainer {
                    layout.ensureLayout(for: container)
                    let curIdx = min(selection.location, max(currentLine.location, nsText.length - 1))
                    guard let firstRect = layout.notepadLine(at: currentLine.location),
                          let curRect = layout.notepadLine(at: curIdx) else { return super.moveUp(sender) }
                    onFirstVisualLine = curRect.minY <= firstRect.minY + 0.5
                }
                if onFirstVisualLine {
                    setClampedSelection(NSRange(location: min(NSMaxRange(block.body), nsText.length), length: 0))
                    scrollRangeToVisible(selectedRange())
                    return
                }
            }
            if let block = markdown.blocks.first(where: {
                guard $0.fits(in: nsText), $0.start < storage.length,
                      storage.attribute(.foregroundColor, at: $0.start, effectiveRange: nil) as? NSColor == .clear,
                      storage.attribute(.notepadHidden, at: $0.start, effectiveRange: nil) == nil else { return false }
                return selection.location >= $0.body.location && selection.location <= NSMaxRange($0.body) &&
                    currentLine.location == $0.body.location
            }) {
                var onFirstVisualLine = true
                if selection.location > block.body.location, let layout = layoutManager, let container = textContainer {
                    layout.ensureLayout(for: container)
                    let curIdx = min(selection.location, max(block.body.location, NSMaxRange(block.body) - 1))
                    guard let firstRect = layout.notepadLine(at: block.body.location),
                          let curRect = layout.notepadLine(at: curIdx) else { return super.moveUp(sender) }
                    onFirstVisualLine = curRect.minY <= firstRect.minY + 0.5
                }
                if onFirstVisualLine {
                    let target = block.start > 0 ? lineEndBefore(block.start, in: nsText) : block.body.location
                    setClampedSelection(NSRange(location: min(target, nsText.length), length: 0))
                    scrollRangeToVisible(selectedRange())
                    return
                }
            }
        }
        super.moveUp(sender)
    }

    override func insertNewline(_ sender: Any?) {
        if exitCodeBlockIfTrailingBlankNewline() { return }
        if applyListNewlineIfNeeded() { return }
        super.insertNewline(sender)
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        if exitCodeBlockIfTrailingBlankNewline() { return }
        if applyListNewlineIfNeeded() { return }
        super.insertNewlineIgnoringFieldEditor(sender)
    }

    // Reveal the section before a deletion can join the visible title to hidden text.
    private func revealFoldBeforeDeleting(backward: Bool) -> Bool {
        let selection = selectedRange()
        guard !hasMarkedText(), selection.length == 0, selection.fitsNotepadLength((string as NSString).length),
              let section = markdown.sections.first(where: {
            guard $0.collapsed else { return false }
            if !backward { return selection.location == $0.body.location }
            let end = NSMaxRange($0.body)
            return selection.location > end && selection.location <= end + 2 &&
                (string as NSString).substring(with: NSRange(location: end, length: selection.location - end)).allSatisfy(\.isNewline)
        }) else { return false }
        markdown.toggleSection(at: section.heading.location, in: self)
        return true
    }

    override func deleteForward(_ sender: Any?) {
        if !revealFoldBeforeDeleting(backward: false) { super.deleteForward(sender) }
    }

    private func handleCodeBlockFenceBackspace() -> Bool {
        let selection = selectedRange()
        guard !hasMarkedText(), selection.length == 0,
              let block = markdown.blocks.first(where: { selection.location == NSMaxRange($0.opening) }) else {
            return false
        }
        let nsText = string as NSString
        guard block.fits(in: nsText) else { return false }
        let full = block.unwrapRange(in: nsText)
        guard NSMaxRange(full) <= nsText.length else { return false }
        let replacement = block.body.length > 0 ? nsText.substring(with: block.body) : ""
        breakUndoCoalescing()
        insertText(replacement, replacementRange: full)
        breakUndoCoalescing()
        setClampedSelection(NSRange(location: full.location, length: 0))
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        if revealFoldBeforeDeleting(backward: true) { return }
        if handleCodeBlockFenceBackspace() { return }
        if !hasMarkedText(), selectedRange().length == 0,
           let range = markdown.imageBeforeCaret(selectedRange().location) {
            insertText("", replacementRange: range)
            return
        }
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
        setClampedSelection(edit.selectedRange)
        markdown.updateTypingAttributes(in: self)
        scrollRangeToVisible(selectedRange())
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

    // MARK: - Images

    func chooseImage() {
        guard let window, !hasMarkedText(), window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        let original = documentID
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.documentID == original else { return }
            window.makeFirstResponder(self)
            guard response == .OK, let url = panel.url else { return }
            self.insertImage(try? Data(contentsOf: url, options: .mappedIfSafe))
        }
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        Self.imageTypes + super.acceptableDragTypes
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        Self.imageTypes + super.readablePasteboardTypes
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if Self.imageTypes.contains(type), pasteImage(from: board) { return true }
        return super.readSelection(from: board, type: type)
    }

    override func paste(_ sender: Any?) {
        if !pasteImage(from: .general) { pasteAsPlainText(sender) }
    }

    func pasteImage(from board: NSPasteboard) -> Bool {
        guard !hasMarkedText(), images != nil else { return false }
        if let type = board.availableType(from: [.png, .tiff]) {
            insertImage(board.data(forType: type))
            return true
        }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        guard let files = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              files.count == 1, let url = files.first else { return false }
        insertImage(try? Data(contentsOf: url, options: .mappedIfSafe))
        return true
    }

    func insertImage(_ data: Data?) {
        guard !hasMarkedText(), let images else { return }
        guard let data, let reference = try? images.save(data) else {
            guard let window else { return }
            let alert = AppDialog.make()
            alert.messageText = L10n.text("无法插入图片", table: .notepad)
            alert.addButton(withTitle: L10n.text("确定"))
            Task { @MainActor in _ = await AppDialog.present(alert, for: window) }
            return
        }
        let selection = selectedRange()
        let text = string as NSString
        guard selection.fitsNotepadLength(text.length) else { return }
        let prefix = selection.location > 0 && text.character(at: selection.location - 1) != 10 ? "\n" : ""
        breakUndoCoalescing()
        insertText(prefix + reference + "\n", replacementRange: selection)
        breakUndoCoalescing()
        scrollRangeToVisible(selectedRange())
    }
}

/// SwiftUI bridge hosting `NotepadTextView` inside an `NSScrollView`.
struct NotepadEditorView: NSViewRepresentable {
    let text: String
    let documentNonce: UInt64
    let focusNonce: UInt64
    let allowsAutoFocus: Bool
    let formatRequest: (nonce: UInt64, action: NotepadMarkdownAction)?
    let images: NotepadImages
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    let onReady: (NotepadTextView) -> Void
    let placeholder: String
    let onTextChange: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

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
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        scrollView.scrollerInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)

        let textStorage = NSTextStorage()
        let layoutManager = NotepadLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let textView = NotepadTextView(frame: .zero, textContainer: textContainer)
        textView.images = images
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
        textView.textContainerInset = NSSize(width: 28, height: 14)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        let insets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        if scrollView.contentInsets.top != insets.top || scrollView.contentInsets.bottom != insets.bottom {
            scrollView.contentInsets = insets
            scrollView.scrollerInsets = insets
        }
        textView.placeholderText = placeholder
        textView.editorScheme = colorScheme
        textView.editorContrast = contrast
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

        let insets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        if scrollView.contentInsets.top != insets.top || scrollView.contentInsets.bottom != insets.bottom {
            scrollView.contentInsets = insets
            scrollView.scrollerInsets = insets
        }
        textView.placeholderText = placeholder
        textView.editorScheme = colorScheme
        textView.editorContrast = contrast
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
