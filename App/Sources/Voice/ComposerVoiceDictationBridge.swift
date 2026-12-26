import AppKit

/// The anchor lives in TextKit's UTF-16 coordinates (including attachment glyphs).
/// A user edit commits the previous fragment. Only the next spoken suffix is mutable.
@MainActor
final class ComposerVoiceDictationBridge {
    private weak var editor: ComposerTextView?
    private var range: NSRange
    private var original: NSAttributedString
    private var expectedSelection: NSRange
    private var inserted: String?
    private var frozen = ""
    private var lastTranscript = ""
    private var applying = false

    init?(editor: ComposerTextView) {
        if editor.hasMarkedText() { editor.unmarkText() }
        guard !editor.composing, let storage = editor.textStorage else { return nil }
        self.editor = editor
        let selected = editor.selectedRange()
        let end = NSRange(location: storage.length, length: 0)
        let focused = editor.window == nil || editor.window?.firstResponder === editor
        range = focused && selected.fits(in: storage.length) ? selected : end
        expectedSelection = selected
        original = storage.attributedSubstring(from: range)
    }

    private func stillAnchored(_ editor: ComposerTextView, _ storage: NSTextStorage) -> Bool {
        guard range.fits(in: storage.length), editor.selectedRange() == expectedSelection else { return false }
        return (storage.string as NSString).substring(with: range) == (inserted ?? original.string)
    }

    @discardableResult
    func updatePartial(_ transcript: String) -> Bool {
        guard !applying, let editor, let storage = editor.textStorage, !editor.composing else { return false }
        if !stillAnchored(editor, storage) {
            let selection = editor.selectedRange()
            guard selection.fits(in: storage.length) else { return false }
            range = selection
            original = storage.attributedSubstring(from: selection)
            expectedSelection = selection
            inserted = nil
            frozen = lastTranscript
        }
        lastTranscript = transcript
        let suffix = String(transcript.dropFirst(frozen.count))
        guard !suffix.isEmpty else { return false }
        let left = range.location > 0 ? (storage.string as NSString).character(at: range.location - 1) : 0
        let space = Self.asciiWord(left) && Self.asciiWord(suffix.utf16.first ?? 0)
        let text = (space ? " " : "") + suffix
        if inserted == text { return true }
        let value = NSAttributedString(string: text, attributes: editor.baseAttributes())
        let caret = NSRange(location: range.location + value.length, length: 0)
        guard replace(value, selection: caret, in: editor) else { return false }
        inserted = text
        range.length = value.length
        expectedSelection = caret
        return true
    }

    func cancelAndRollback() {
        guard inserted != nil, let editor, !editor.composing, let storage = editor.textStorage,
              stillAnchored(editor, storage) else { return }
        _ = replace(original, selection: NSRange(location: range.location, length: original.length), in: editor)
        inserted = nil
    }

    private func replace(_ text: NSAttributedString, selection: NSRange, in editor: ComposerTextView) -> Bool {
        guard !applying, let storage = editor.textStorage else { return false }
        applying = true
        defer { applying = false }
        guard editor.shouldChangeText(in: range, replacementString: text.string),
              range.fits(in: storage.length) else { return false }
        storage.replaceCharacters(in: range, with: text)
        editor.setSelectedRange(selection)
        editor.didChangeText()
        editor.scrollRangeToVisible(selection)
        return true
    }

    private static func asciiWord(_ value: UInt16) -> Bool {
        (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value)
    }
}
