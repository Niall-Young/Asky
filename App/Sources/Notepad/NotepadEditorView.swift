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

/// Pure native semantic Markdown `NSTextView`.
/// Stores rich semantic attributes and atomic `NSTextAttachment`s directly in `NSTextStorage`
/// (zero hidden Markdown syntax characters), with ProseMirror-style InputRules, reliable
/// format toggling/clearing, native Undo/Redo, IME safety, and lossless Markdown serialization.
final class NotepadTextView: NSTextView, @preconcurrency NSTextStorageDelegate {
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
    static let verticalInset: CGFloat = 14
    static let maxContentWidth: CGFloat = 680

    static func horizontalInset(for viewportWidth: CGFloat, lineFragmentPadding: CGFloat) -> CGFloat {
        let margin = max(AgentLayout.headerControlInset, floor((viewportWidth - maxContentWidth) / 2))
        return max(0, margin - lineFragmentPadding)
    }

    var editorContrast: ColorSchemeContrast = .standard {
        didSet {
            if oldValue != editorContrast { applyTypographyToStorage() }
        }
    }
    var editorScheme: ColorScheme = .light {
        didSet {
            selectedTextAttributes = ChatTextSelection.attributes(for: editorScheme)
            if oldValue != editorScheme { applyTypographyToStorage() }
        }
    }

    func baseAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = Self.typography.paragraph()
        paragraph.paragraphSpacing = NotepadMarkdown.bodyParagraphSpacing
        return [
            .font: Self.editorFont,
            .foregroundColor: editorTextColor,
            .paragraphStyle: paragraph,
            .notepadBlock: NotepadBlockStyle.body,
        ]
    }

    var availableContentWidth: CGFloat {
        let padding = textContainer?.lineFragmentPadding ?? 5
        let containerWidth = textContainer?.containerSize.width ?? 0
        if containerWidth > padding * 2 + 20 {
            return containerWidth - padding * 2
        }
        let fallback = bounds.width - textContainerInset.width * 2 - padding * 2
        return max(120, fallback)
    }

    let markdown = NotepadMarkdown()
    let blockControls = NotepadBlockControls()
    var images: NotepadImages?
    var lastAppliedFormatNonce: UInt64 = 0
    private var editTask: Task<Void, Never>?
    private var pendingEdit: ((String) -> Void)?
    var hasPendingEdit: Bool { pendingEdit != nil || hasMarkedText() }

    func scheduleEdit(_ commit: @escaping (String) -> Void) {
        editTask?.cancel()
        pendingEdit = commit
        editTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.flushPendingEdit()
        }
    }

    func flushPendingEdit(force: Bool = false) {
        if hasMarkedText() {
            guard force else { return }
            // Unmarking alone can leave the preedit characters in NSTextStorage.
            super.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: markedRange())
            inputContext?.discardMarkedText()
            unmarkText()
        }
        guard let commit = pendingEdit else { return }
        discardPendingEdit()
        commit(markdownString)
    }

    func discardPendingEdit() {
        editTask?.cancel()
        editTask = nil
        pendingEdit = nil
    }
    private var documentID = UUID()
    private var isApplyingInternalMutation = false
    /// Preserves active block semantics (list/heading/quote/code) across macOS IME composition
    /// because AppKit's `setMarkedText` strips custom attributes from marked text on empty lines.
    private var pendingIMEBlock: NotepadBlockStyle?
    private var pendingIMEInlineAttributes: [NSAttributedString.Key: Any]?
    /// Block style explicitly armed for the live trailing empty line (via `applyPendingBlockStyle`),
    /// distinguishing intentional continuation (e.g. Return inside quote/list) from AppKit's
    /// automatic `typingAttributes` copy of `storage.length - 1` on caret navigation.
    var explicitPendingBlock: NotepadBlockStyle?

    /// Canonical Markdown serialized from the live semantic document.
    var markdownString: String {
        guard let storage = textStorage else { return "" }
        return NotepadDocumentCodec.serialize(storage)
    }

    // MARK: - Layout & Resize

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = frame.width != newSize.width
        let oldContainerWidth = textContainer?.containerSize.width
        var insetChanged = false
        if widthChanged, let container = textContainer, container.widthTracksTextView {
            let inset = Self.horizontalInset(for: newSize.width, lineFragmentPadding: container.lineFragmentPadding)
            if abs(textContainerInset.width - inset) > 0.01 {
                insetChanged = true
                container.widthTracksTextView = false
                textContainerInset = NSSize(width: inset, height: textContainerInset.height)
                container.widthTracksTextView = true
            }
        }
        super.setFrameSize(newSize)
        if widthChanged {
            if let container = textContainer, container.widthTracksTextView {
                let targetWidth = max(0, bounds.width - textContainerInset.width * 2)
                if abs(container.containerSize.width - targetWidth) > 0.01 {
                    container.containerSize.width = targetWidth
                }
            }
            if oldContainerWidth != textContainer?.containerSize.width {
                refreshAttachmentSizes()
            }
            if insetChanged {
                if window?.firstResponder === self {
                    updateInsertionPointStateAndRestartTimer(false)
                }
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    private var changedRange: NSRange?
    private var multipleChanges = false

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard !isApplyingInternalMutation, editedMask.contains(.editedCharacters) else { return }
        if changedRange != nil { multipleChanges = true }
        changedRange = editedRange
    }

    func applyTypographyToStorage(editedRange: NSRange? = nil) {
        insertionPointColor = editorTextColor
        markdown.render(in: self, editedRange: editedRange)
        changedRange = nil
        multipleChanges = false
    }

    override func didChangeText() {
        super.didChangeText()
        guard !isApplyingInternalMutation, !hasMarkedText() else { return }
        applyTypographyToStorage(editedRange: multipleChanges ? nil : changedRange)
    }

    func updateMarkdownSelection() {
        markdown.selectionChanged(in: self)
    }

    private func notifyDocumentChanged() {
        needsDisplay = true
        guard !hasMarkedText() else { return }
        if let delegate {
            let note = Notification(name: NSText.didChangeNotification, object: self)
            delegate.textDidChange?(note)
        }
    }

    // MARK: - Caret Alignment

    private func isOnEmptyTrailingLine(_ selection: NSRange) -> Bool {
        guard let storage = textStorage else { return true }
        if storage.length == 0 { return true }
        return selection.length == 0 && selection.location == storage.length &&
            (storage.string as NSString).character(at: storage.length - 1) == 10
    }

    private func applyPendingBlockStyle(_ style: NotepadBlockStyle) {
        explicitPendingBlock = isOnEmptyTrailingLine(selectedRange()) ? style : nil
        typingAttributes = markdown.visualTypingAttributes(for: style, editor: self)
        markdown.syncLayoutState(in: self)
        needsLayout = true
        needsDisplay = true
        if window?.firstResponder === self {
            updateInsertionPointStateAndRestartTimer(false)
        }
    }

    func caretRect(_ rect: NSRect) -> NSRect {
        guard rect.height > 0, let layoutManager, !hasMarkedText() else { return rect }
        let selection = selectedRange()
        guard selection.length == 0, selection.location != NSNotFound else { return rect }
        let onTrailingEmpty = isOnEmptyTrailingLine(selection)
        let pendingBlock = onTrailingEmpty
            ? (typingAttributes[.notepadBlock] as? NotepadBlockStyle)
            : nil
        let font: NSFont = {
            if let pendingBlock {
                switch pendingBlock.kind {
                case let .heading(level): return NotepadMarkdown.headingFont(level: level)
                case .codeBlock: return NotepadMarkdown.codeFont
                default: return Self.editorFont
                }
            }
            return markdown.caretFont(in: self, at: selection.location)
        }()
        let height = layoutManager.defaultLineHeight(for: font)
        var result = rect
        if abs(rect.height - height) > 0.01 {
            result.size.height = height
            if rect.height < height {
                result.origin.y = rect.midY - height / 2
            }
        }
        // AppKit's `extraLineFragmentRect`, empty-document caret, and empty middle `\n` lines
        // can ignore `firstLineHeadIndent` or include `paragraphSpacingBefore` in the caret's Y.
        // Anchor both X (real text column, including 0 on `.body`) and Y (`lineFragmentUsedRect.minY`
        // / `trailingEmptyLineRect.minY`) from the same layout coordinates used by block markers.
        if let container = textContainer {
            let storage = textStorage
            if storage == nil || storage?.length == 0 {
                let para = typingAttributes[.paragraphStyle] as? NSParagraphStyle
                let indent = para?.firstLineHeadIndent ?? 0
                let topOffset: CGFloat = pendingBlock?.isCodeBlock == true ? NotepadCodeBlock.headerHeight : 0
                result.origin.x = textContainerOrigin.x + container.lineFragmentPadding + indent
                result.origin.y = textContainerOrigin.y + topOffset
                result.size.height = height
            } else if onTrailingEmpty {
                layoutManager.ensureLayout(for: container)
                let para = typingAttributes[.paragraphStyle] as? NSParagraphStyle
                let indent = para?.firstLineHeadIndent ?? 0
                result.origin.x = textContainerOrigin.x + container.lineFragmentPadding + indent
                if let layout = layoutManager as? NotepadLayoutManager, layout.extraLineFragmentRect.height > 0 {
                    result.origin.y = textContainerOrigin.y + layout.trailingEmptyLineRect.minY
                    result.size.height = height
                }
            } else if let storage, selection.location < storage.length {
                let nsText = storage.string as NSString
                let lineRange = nsText.lineRange(for: NSRange(location: selection.location, length: 0))
                let contentEnd = lineEndBefore(NSMaxRange(lineRange), in: nsText)
                if selection.location == lineRange.location && contentEnd == lineRange.location {
                    layoutManager.ensureLayout(for: container)
                    let para = storage.attribute(.paragraphStyle, at: lineRange.location, effectiveRange: nil) as? NSParagraphStyle
                    let indent = para?.firstLineHeadIndent ?? 0
                    result.origin.x = textContainerOrigin.x + container.lineFragmentPadding + indent
                    if let glyph = layoutManager.notepadGlyph(at: lineRange.location) {
                        let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                        result.origin.y = textContainerOrigin.y + used.minY
                        result.size.height = height
                    }
                } else {
                    let probe = selection.location < contentEnd
                        ? selection.location
                        : max(lineRange.location, contentEnd - 1)
                    if let glyph = layoutManager.notepadGlyph(at: probe) {
                        let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                        let minY = textContainerOrigin.y + used.minY
                        if rect.height >= height && result.origin.y < minY - 0.5 {
                            result.origin.y = minY
                        }
                    }
                }
            }
        }
        return result
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        alignInsertionIndicator()
    }

    func alignInsertionIndicator() {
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
        let length = textStorage?.length ?? 0
        let start = min(max(0, range.location), length)
        setSelectedRange(NSRange(location: start, length: min(max(0, range.length), length - start)))
    }

    // MARK: - Document Load

    func replaceEntireDocument(_ newMarkdown: String) {
        discardPendingEdit()
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        pendingIMEBlock = nil
        pendingIMEInlineAttributes = nil
        explicitPendingBlock = nil
        documentID = UUID()
        undoManager?.removeAllActions()
        let parsed = NotepadDocumentCodec.deserialize(
            newMarkdown,
            scheme: editorScheme,
            contrast: editorContrast,
            images: images,
            editor: self,
            containerWidth: availableContentWidth
        )
        isApplyingInternalMutation = true
        if let storage = textStorage {
            storage.delegate = self
            storage.beginEditing()
            storage.setAttributedString(parsed)
            storage.endEditing()
        }
        isApplyingInternalMutation = false
        typingAttributes = baseAttributes()
        let startRange = NSRange(location: 0, length: 0)
        setClampedSelection(startRange)
        applyTypographyToStorage()
        scrollRangeToVisible(startRange)
        let topOffset = -(enclosingScrollView?.contentInsets.top ?? 0)
        enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: topOffset))
        enclosingScrollView?.reflectScrolledClipView(enclosingScrollView!.contentView)
        needsDisplay = true
    }

    // MARK: - Attachments (Images & Dividers)

    func isAttachmentSelected(_ attachment: NSTextAttachment) -> Bool {
        let sel = selectedRange()
        guard sel.length > 0, let storage = textStorage, sel.fitsNotepadLength(storage.length) else { return false }
        var found = false
        storage.enumerateAttribute(.attachment, in: sel) { value, _, stop in
            if (value as? NSTextAttachment) === attachment {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    func refreshImageAttachments(for path: String, image: NSImage) {
        guard let storage = textStorage, storage.length > 0 else { return }
        var invalidated: [NSRange] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let img = value as? NotepadImageAttachment, img.path == path else { return }
            img.previewImage = image
            invalidated.append(range)
        }
        guard !invalidated.isEmpty, let layout = layoutManager else { return }
        for range in invalidated {
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            layout.invalidateDisplay(forCharacterRange: range)
        }
        needsLayout = true
        needsDisplay = true
    }

    private func refreshAttachmentSizes() {
        guard let storage = textStorage, storage.length > 0, let layout = layoutManager else { return }
        let width = availableContentWidth
        var invalidated: [NSRange] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let img = value as? NotepadImageAttachment, abs(img.containerWidth - width) > 0.5 {
                img.containerWidth = width
                invalidated.append(range)
            } else if let div = value as? NotepadDividerAttachment, abs(div.containerWidth - width) > 0.5 {
                div.containerWidth = width
                invalidated.append(range)
            }
        }
        for range in invalidated {
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            layout.invalidateDisplay(forCharacterRange: range)
        }
    }

    func imageAttachmentLocations() -> [Int] {
        guard let storage = textStorage, storage.length > 0 else { return [] }
        var locations: [Int] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value is NotepadImageAttachment { locations.append(range.location) }
        }
        return locations
    }

    private func imageAttachmentIndex(at point: NSPoint) -> Int? {
        guard !hasMarkedText(), let storage = textStorage, storage.length > 0,
              let layout = layoutManager, let container = textContainer else { return nil }
        layout.ensureLayout(for: container)
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let charIdx = layout.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard charIdx < storage.length,
              storage.attribute(.attachment, at: charIdx, effectiveRange: nil) is NotepadImageAttachment else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: charIdx)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard rect.contains(local) else { return nil }
        return charIdx
    }

    // MARK: - Mouse & Link Interaction

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if modifiers == .command, let url = linkURL(at: point) {
            _ = ToolService.openLauncherURL(url)
            return
        }
        if toggleTask(at: point, modifiers: event.modifierFlags) { return }
        if modifiers.isEmpty, event.clickCount == 1, let imgIdx = imageAttachmentIndex(at: point) {
            window?.makeFirstResponder(self)
            setClampedSelection(NSRange(location: imgIdx, length: 1))
            needsDisplay = true
            return
        }
        if appendLineAfterTrailingCodeBlockIfClickedBelow(at: point, modifiers: event.modifierFlags) { return }

        let candidateLink = (modifiers.isEmpty && event.clickCount == 1) ? linkURL(at: point) : nil
        super.mouseDown(with: event)
        if let candidateLink, selectedRange().length == 0 {
            let endPoint = convert(window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow, from: nil)
            if hypot(endPoint.x - point.x, endPoint.y - point.y) <= 4 {
                _ = ToolService.openLauncherURL(candidateLink)
                return
            }
        }
        updateMarkdownSelection()
    }

    func linkURL(at point: NSPoint) -> URL? {
        guard !hasMarkedText(), let storage = textStorage, storage.length > 0,
              let layout = layoutManager, let container = textContainer else { return nil }
        layout.ensureLayout(for: container)
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let charIdx = layout.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard charIdx < storage.length,
              let raw = storage.attribute(.notepadLink, at: charIdx, effectiveRange: nil) as? String,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "asky"].contains(scheme) else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: charIdx)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard rect.insetBy(dx: -2, dy: -2).contains(local) else { return nil }
        return url
    }

    private func taskLocation(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Int? {
        guard modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              isEditable, !hasMarkedText(), let layout = layoutManager as? NotepadLayoutManager else { return nil }
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        return layout.taskParagraphLocation(at: local)
    }

    func toggleTask(at point: NSPoint, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard let lineStart = taskLocation(at: point, modifiers: modifiers),
              let storage = textStorage, lineStart < storage.length else { return false }
        let lineRange = (storage.string as NSString).lineRange(for: NSRange(location: lineStart, length: 0))
        let style = markdown.blockStyle(at: lineStart, in: storage)
        guard case .task = style.kind else { return false }
        let toggled = style.toggledTask()
        let savedSelection = selectedRange()
        mutateStorageUndoably(in: lineRange, newSelection: savedSelection) { s in
            s.addAttribute(.notepadBlock, value: toggled, range: lineRange)
        }
        return true
    }

    private func appendLineAfterTrailingCodeBlockIfClickedBelow(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              isEditable, !hasMarkedText(),
              let last = markdown.blocks.last,
              let storage = textStorage, storage.length > 0,
              let layout = layoutManager as? NotepadLayoutManager,
              let container = textContainer else { return false }
        let nsText = storage.string as NSString
        let lastLine = nsText.lineRange(for: NSRange(location: max(0, NSMaxRange(last.range) - 1), length: 0))
        guard NSMaxRange(lastLine) == storage.length else { return false }
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: last.range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return false }
        let (_, bottom) = layout.codeBlockBounds(for: glyphs)
        guard point.y > textContainerOrigin.y + bottom else { return false }
        window?.makeFirstResponder(self)
        let insertLoc = storage.length
        let needsNewline = nsText.character(at: insertLoc - 1) != 10
        let replacement = NSAttributedString(string: needsNewline ? "\n" : "", attributes: baseAttributes())
        if replacement.length > 0 {
            mutateStorageUndoably(in: NSRange(location: insertLoc, length: 0),
                                  newSelection: NSRange(location: insertLoc + 1, length: 0)) { s in
                s.insert(replacement, at: insertLoc)
            }
        }
        typingAttributes = baseAttributes()
        setClampedSelection(NSRange(location: storage.length, length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    // MARK: - Rule E13 Cursor Guard

    private func applyInteractiveCursor(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        if blockControls.contains(point: point) || taskLocation(at: point, modifiers: event.modifierFlags) != nil {
            NSCursor.arrow.set()
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers.isEmpty, imageAttachmentIndex(at: point) != nil {
            NSCursor.arrow.set()
            return true
        }
        if (modifiers.isEmpty || modifiers == .command), linkURL(at: point) != nil {
            NSCursor.pointingHand.set()
            return true
        }
        return false
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window), !applyInteractiveCursor(event) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window), !applyInteractiveCursor(event) else { return }
        if NSCursor.current == .arrow || NSCursor.current == .pointingHand { NSCursor.iBeam.set() }
        super.mouseMoved(with: event)
    }

    // MARK: - Placeholder & Live Empty-Line Marker Rendering

    override func draw(_ dirtyRect: NSRect) {
        drawPendingEmptyLineDecoration()
        super.draw(dirtyRect)
        guard (textStorage?.length ?? 0) == 0,
              !hasMarkedText(),
              !placeholderText.isEmpty,
              let textContainer else { return }
        let pendingBlock = typingAttributes[.notepadBlock] as? NotepadBlockStyle
        let indent = (pendingBlock != nil && pendingBlock != .body)
            ? ((typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.firstLineHeadIndent ?? 0)
            : 0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: (typingAttributes[.font] as? NSFont) ?? Self.editorFont,
            .foregroundColor: placeholderColor,
            .paragraphStyle: Self.typography.paragraph(),
        ]
        let origin = textContainerOrigin
        let padding = textContainer.lineFragmentPadding
        let rect = NSRect(
            x: origin.x + padding + indent,
            y: origin.y,
            width: max(0, bounds.width - origin.x * 2 - padding * 2 - indent),
            height: max(24, bounds.height - origin.y * 2)
        )
        (placeholderText as NSString).draw(in: rect, withAttributes: attrs)
    }

    /// Draws live list bullets, numbers, task checkboxes, quote bars, or code cards on an empty
    /// document (`storage.length == 0`, where `NSLayoutManager.drawBackground` is never invoked)
    /// or on a live trailing empty line after `\n`.
    private func drawPendingEmptyLineDecoration() {
        guard !hasMarkedText(),
              let storage = textStorage,
              let layout = layoutManager as? NotepadLayoutManager,
              let container = textContainer else { return }
        let selection = selectedRange()
        guard isOnEmptyTrailingLine(selection),
              let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle,
              pending != .body else { return }

        let origin = textContainerOrigin
        let lineRect: NSRect
        if storage.length == 0 {
            let fontForLine = pending.isCodeBlock ? NotepadMarkdown.codeFont : Self.editorFont
            let lineHeight = layout.defaultLineHeight(for: fontForLine)
            let topOffset: CGFloat = pending.isCodeBlock ? NotepadCodeBlock.headerHeight : 0
            lineRect = NSRect(x: origin.x, y: origin.y + topOffset,
                              width: max(0, container.containerSize.width), height: lineHeight)
        } else {
            layout.ensureLayout(for: container)
            let extra = layout.trailingEmptyLineRect
            guard extra.height > 0 else { return }
            lineRect = extra.offsetBy(dx: origin.x, dy: origin.y)
        }

        let font = Self.editorFont
        let baselineOffset = layout.defaultBaselineOffset(for: font)
        switch pending.kind {
        case let .bullet(level):
            let x = origin.x + container.lineFragmentPadding + CGFloat(level) * 18
            let y = lineRect.minY + baselineOffset - font.ascender
            ("•" as NSString).draw(at: NSPoint(x: x, y: y),
                                   withAttributes: [.font: font, .foregroundColor: editorTextColor])
        case let .ordered(level, number):
            let x = origin.x + container.lineFragmentPadding + CGFloat(level) * 18
            let y = lineRect.minY + baselineOffset - font.ascender
            ("\(number)." as NSString).draw(at: NSPoint(x: x, y: y),
                                            withAttributes: [.font: font, .foregroundColor: editorTextColor])
        case let .task(level, checked):
            if let mark = markdown.taskMarkImage(checked: checked, editor: self) {
                let capHeight = NSFont.systemFont(ofSize: mark.size.height).capHeight
                let x = round(origin.x + container.lineFragmentPadding + CGFloat(level) * 18)
                let y = round(lineRect.minY + baselineOffset - (capHeight + mark.size.height) / 2)
                mark.draw(in: NSRect(x: x, y: y, width: mark.size.width, height: mark.size.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        case let .quote(depth):
            // If immediately continuing an existing quote paragraph, NotepadLayoutManager already
            // extended both the gradient background and vertical bar seamlessly across `extraLineFragmentRect`.
            // Only draw a standalone bar + gradient when starting fresh.
            let prevMatches: Bool = {
                guard storage.length > 0 else { return false }
                let prevStyle = markdown.blockStyle(at: storage.length - 1, in: storage)
                return prevStyle.quoteDepth == depth
            }()
            if !prevMatches {
                let padding = container.lineFragmentPadding
                let barHalf = MarkdownTextStyle.quoteWidth / 2
                let baseline = lineRect.minY + baselineOffset
                let top = lineRect.minY - NotepadMarkdown.quoteVerticalPadding
                let bottom = baseline - font.descender + NotepadMarkdown.quoteVerticalPadding
                let bgRect = NSRect(
                    x: origin.x + padding + barHalf,
                    y: top,
                    width: max(0, container.containerSize.width - 2 * padding - barHalf),
                    height: max(12, bottom - top)
                )
                if let gradient = NotepadMarkdown.quoteGradient(for: editorScheme) {
                    NSGraphicsContext.saveGraphicsState()
                    NotepadLayoutManager.rightRoundedPath(in: bgRect, radius: 6).addClip()
                    gradient.draw(in: bgRect, angle: 0)
                    NSGraphicsContext.restoreGraphicsState()
                }
                let step = MarkdownTextStyle.quoteWidth + MarkdownTextStyle.quoteGap
                NotepadMarkdown.quoteBarColor(for: editorScheme).setFill()
                for level in 0..<max(1, depth) {
                    let x = origin.x + padding + CGFloat(level) * step
                    let rect = NSRect(x: x, y: top, width: MarkdownTextStyle.quoteWidth, height: max(12, bottom - top))
                    NSBezierPath(roundedRect: rect, xRadius: rect.width / 2, yRadius: rect.width / 2).fill()
                }
            }
        case let .codeBlock(id, _):
            let prevMatches: Bool = {
                guard storage.length > 0 else { return false }
                return markdown.blockStyle(at: storage.length - 1, in: storage).codeBlockID == id
            }()
            if !prevMatches {
                let padding = container.lineFragmentPadding
                let top = lineRect.minY - NotepadCodeBlock.headerHeight
                let bottom = max(lineRect.maxY + MarkdownTextStyle.blockVerticalInset,
                                 top + NotepadCodeBlock.headerHeight + 24)
                let rect = NSRect(
                    x: origin.x + padding,
                    y: top,
                    width: max(0, container.containerSize.width - 2 * padding),
                    height: bottom - top
                )
                ThemeColor.kBackgroundNeutral.nsColor(for: editorScheme).setFill()
                NSBezierPath(roundedRect: rect, xRadius: MarkdownTextStyle.blockRadius, yRadius: MarkdownTextStyle.blockRadius).fill()
            }
        default:
            break
        }
    }

    // MARK: - Undoable Semantic Mutation Engine

    private func mutateStorageUndoably(
        in affectedRange: NSRange,
        newSelection: NSRange,
        action: (NSTextStorage) -> Void
    ) {
        guard let storage = textStorage, affectedRange.fitsNotepadLength(storage.length) else { return }
        let beforeSelection = selectedRange()
        let beforeLength = storage.length
        let oldSlice = NSAttributedString(attributedString: storage.attributedSubstring(from: affectedRange))

        breakUndoCoalescing()
        isApplyingInternalMutation = true
        storage.beginEditing()
        action(storage)
        storage.endEditing()
        isApplyingInternalMutation = false

        let lengthDelta = storage.length - beforeLength
        let newSliceRange = NSRange(location: affectedRange.location, length: max(0, affectedRange.length + lengthDelta))
        let newSlice = newSliceRange.fitsNotepadLength(storage.length)
            ? NSAttributedString(attributedString: storage.attributedSubstring(from: newSliceRange))
            : NSAttributedString()

        registerUndoReplacement(range: newSliceRange, restore: oldSlice, restoreSelection: beforeSelection,
                                redoSlice: newSlice, redoSelection: newSelection)
        setClampedSelection(newSelection)
        applyTypographyToStorage(editedRange: newSliceRange)
        notifyDocumentChanged()
        breakUndoCoalescing()
    }

    private func registerUndoReplacement(
        range: NSRange,
        restore: NSAttributedString,
        restoreSelection: NSRange,
        redoSlice: NSAttributedString,
        redoSelection: NSRange
    ) {
        undoManager?.registerUndo(withTarget: self) { target in
            guard let storage = target.textStorage, range.fitsNotepadLength(storage.length) else { return }
            target.isApplyingInternalMutation = true
            storage.beginEditing()
            storage.replaceCharacters(in: range, with: restore)
            storage.endEditing()
            target.isApplyingInternalMutation = false

            let restoredRange = NSRange(location: range.location, length: restore.length)
            target.registerUndoReplacement(range: restoredRange, restore: redoSlice, restoreSelection: redoSelection,
                                           redoSlice: restore, redoSelection: restoreSelection)
            target.setClampedSelection(restoreSelection)
            target.applyTypographyToStorage(editedRange: restoredRange)
            target.notifyDocumentChanged()
        }
    }

    func applyCodeBlockLanguage(_ rawLanguage: String?, forBlockID blockID: String) {
        guard let storage = textStorage, storage.length > 0,
              let block = markdown.blocks.first(where: { $0.id == blockID }) else { return }
        let nsText = storage.string as NSString
        let firstLine = nsText.lineRange(for: NSRange(location: block.range.location, length: 0))
        let lastProbe = max(block.range.location, NSMaxRange(block.range) - (block.range.length > 0 ? 1 : 0))
        let lastLine = nsText.lineRange(for: NSRange(location: min(lastProbe, max(0, storage.length - 1)), length: 0))
        let fullRange = NSRange(location: firstLine.location, length: NSMaxRange(lastLine) - firstLine.location)
        let updated = NotepadBlockStyle(.codeBlock(id: blockID, language: rawLanguage))
        let savedSelection = selectedRange()
        mutateStorageUndoably(in: fullRange, newSelection: savedSelection) { s in
            s.addAttribute(.notepadBlock, value: updated, range: fullRange)
        }
    }

    // MARK: - ProseMirror-Style Input Rules & IME-Safe Text Entry

    override func unmarkText() {
        pendingIMEBlock = nil
        pendingIMEInlineAttributes = nil
        super.unmarkText()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let input = (string as? NSAttributedString)?.string ?? string as? String
        let startingComposition = !hasMarkedText()
        if startingComposition, let input, !input.isEmpty,
           self.selectedRange().length == 0,
           replacementRange.location == NSNotFound || replacementRange == self.selectedRange() {
            separateCaretFromAdjacentAttachmentIfNeeded()
        }
        if startingComposition {
            let sel = self.selectedRange()
            if isOnEmptyTrailingLine(sel) {
                pendingIMEBlock = (typingAttributes[.notepadBlock] as? NotepadBlockStyle) ?? .body
            } else if let storage = textStorage, storage.length > 0 {
                let probe = min(sel.location, storage.length - 1)
                let lineStart = (storage.string as NSString).lineRange(for: NSRange(location: probe, length: 0)).location
                pendingIMEBlock = markdown.blockStyle(at: lineStart, in: storage)
            } else {
                pendingIMEBlock = .body
            }
            var inline: [NSAttributedString.Key: Any] = [:]
            for key in [NSAttributedString.Key.notepadBold, .notepadItalic, .strikethroughStyle, .notepadInlineCode] {
                if let val = typingAttributes[key] { inline[key] = val }
            }
            pendingIMEInlineAttributes = inline
        }

        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)

        // If the user cancelled IME composition back to an empty line, keep their pending block style.
        if (input ?? "").isEmpty, let pending = pendingIMEBlock {
            pendingIMEBlock = nil
            pendingIMEInlineAttributes = nil
            if isOnEmptyTrailingLine(self.selectedRange()) {
                applyPendingBlockStyle(pending)
            }
            return
        }

        // Re-apply block semantics, paragraph indentation, AND visual marker decorations onto
        // marked text so bullets/numbers/checkboxes/quote bars stay visible while typing pinyin.
        if let pending = pendingIMEBlock, pending != .body,
           let storage = textStorage, storage.length > 0 {
            let marked = markedRange()
            if marked.location != NSNotFound, marked.fitsNotepadLength(storage.length), marked.length > 0 {
                let visual = markdown.visualTypingAttributes(for: pending, editor: self)
                let decorations = markdown.visualDecorationAttributes(for: pending, editor: self)
                let lineRange = (storage.string as NSString).lineRange(for: marked)
                isApplyingInternalMutation = true
                storage.beginEditing()
                storage.addAttribute(.notepadBlock, value: pending, range: lineRange)
                if let para = visual[.paragraphStyle] {
                    storage.addAttribute(.paragraphStyle, value: para, range: lineRange)
                }
                if let font = visual[.font] {
                    storage.addAttribute(.font, value: font, range: marked)
                }
                if let color = visual[.foregroundColor] {
                    storage.addAttribute(.foregroundColor, value: color, range: marked)
                }
                for (k, v) in decorations {
                    storage.addAttribute(k, value: v, range: lineRange)
                }
                storage.endEditing()
                isApplyingInternalMutation = false
                needsDisplay = true
            }
        }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let input = (insertString as? NSAttributedString)?.string ?? insertString as? String
        let wasComposingIME = hasMarkedText()
        let savedIMEBlock = wasComposingIME ? pendingIMEBlock : nil
        let savedIMEInline = wasComposingIME ? pendingIMEInlineAttributes : nil
        pendingIMEBlock = nil
        pendingIMEInlineAttributes = nil
        explicitPendingBlock = nil

        if !wasComposingIME, let input, !input.isEmpty,
           selectedRange().length == 0,
           replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           let first = input.first, !first.isNewline {
            separateCaretFromAdjacentAttachmentIfNeeded()
        }

        // Only carry pendingBlock onto a brand-new empty line (empty doc or trailing empty line).
        // Never leak typingAttributes from the old selection onto an explicit replacementRange elsewhere.
        let targetRange: NSRange = {
            if wasComposingIME, markedRange().location != NSNotFound {
                return markedRange()
            }
            return replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        }()
        let storageBefore = textStorage
        let wasEmptyTrailingLine: Bool = {
            guard !wasComposingIME, let s = storageBefore else { return false }
            if s.length == 0 { return true }
            return targetRange.length == 0 && targetRange.location == s.length &&
                (s.string as NSString).character(at: s.length - 1) == 10
        }()
        let targetLineBlock: NotepadBlockStyle? = {
            if let savedIMEBlock { return savedIMEBlock }
            guard let s = storageBefore, s.length > 0, !wasEmptyTrailingLine,
                  targetRange.location <= s.length else { return nil }
            let probe = targetRange.location < s.length ? targetRange.location : max(0, targetRange.location - 1)
            let lineStart = (s.string as NSString).lineRange(for: NSRange(location: probe, length: 0)).location
            return markdown.blockStyle(at: lineStart, in: s)
        }()
        let pendingBlock = wasEmptyTrailingLine ? (typingAttributes[.notepadBlock] as? NotepadBlockStyle) : nil

        super.insertText(insertString, replacementRange: replacementRange)

        guard !hasMarkedText(), let input, !input.isEmpty, let storage = textStorage, storage.length > 0 else { return }
        let insertedLoc = max(0, min(targetRange.location, storage.length - 1))
        let committedLen = (input as NSString).length
        let committedRange = NSRange(location: insertedLoc, length: min(committedLen, storage.length - insertedLoc))
        var repairedAttributes = false
        if let savedIMEInline, !savedIMEInline.isEmpty, committedRange.length > 0 {
            isApplyingInternalMutation = true
            storage.beginEditing()
            for (k, v) in savedIMEInline { storage.addAttribute(k, value: v, range: committedRange) }
            storage.endEditing()
            isApplyingInternalMutation = false
            repairedAttributes = true
        }
        let affectedLines = (storage.string as NSString).lineRange(for: committedRange.length > 0 ? committedRange : NSRange(location: insertedLoc, length: 0))
        if let pendingBlock, pendingBlock != .body {
            if markdown.blockStyle(at: affectedLines.location, in: storage) == .body {
                isApplyingInternalMutation = true
                storage.beginEditing()
                storage.addAttribute(.notepadBlock, value: pendingBlock, range: affectedLines)
                storage.endEditing()
                isApplyingInternalMutation = false
                repairedAttributes = true
            }
        } else if let targetLineBlock {
            if markdown.blockStyle(at: affectedLines.location, in: storage) != targetLineBlock {
                isApplyingInternalMutation = true
                storage.beginEditing()
                storage.addAttribute(.notepadBlock, value: targetLineBlock, range: affectedLines)
                storage.endEditing()
                isApplyingInternalMutation = false
                repairedAttributes = true
            }
        }
        if repairedAttributes {
            applyTypographyToStorage(editedRange: affectedLines)
            notifyDocumentChanged()
        }

        // Block InputRules trigger on Space (including multi-char IME/test commits ending in Space).
        if input.hasSuffix(" ") {
            if applyBlockInputRuleOnSpace() { return }
        }
        // Inline InputRules trigger on closing delimiter.
        if input.contains(where: { $0 == "*" || $0 == "~" || $0 == "`" || $0 == ")" }) {
            _ = applyInlineInputRule()
        }
    }

    private func separateCaretFromAdjacentAttachmentIfNeeded() {
        guard let storage = textStorage, storage.length > 0 else { return }
        let offset = selectedRange().location
        let afterAttachment = offset > 0 && offset <= storage.length &&
            storage.attribute(.attachment, at: offset - 1, effectiveRange: nil) != nil
        let beforeAttachment = offset < storage.length &&
            storage.attribute(.attachment, at: offset, effectiveRange: nil) != nil
        if afterAttachment {
            super.insertText("\n", replacementRange: NSRange(location: offset, length: 0))
            typingAttributes = baseAttributes()
        } else if beforeAttachment {
            super.insertText("\n", replacementRange: NSRange(location: offset, length: 0))
            setClampedSelection(NSRange(location: offset, length: 0))
            typingAttributes = baseAttributes()
        }
    }

    private func applyBlockInputRuleOnSpace() -> Bool {
        guard let storage = textStorage, storage.length > 0 else { return false }
        let caret = selectedRange().location
        guard selectedRange().length == 0, caret > 0, caret <= storage.length else { return false }
        let nsText = storage.string as NSString
        let lineRange = nsText.lineRange(for: NSRange(location: caret - 1, length: 0))
        let style = markdown.blockStyle(at: lineRange.location, in: storage)
        guard style == .body else { return false }

        let prefixRange = NSRange(location: lineRange.location, length: caret - lineRange.location)
        let prefix = nsText.substring(with: prefixRange)

        var newBlock: NotepadBlockStyle?
        if prefix.hasPrefix("#") && prefix.hasSuffix(" ") {
            let hashes = prefix.dropLast()
            if (1...6).contains(hashes.count), hashes.allSatisfy({ $0 == "#" }) {
                newBlock = NotepadBlockStyle(.heading(level: hashes.count))
            }
        } else if prefix == "- " || prefix == "* " || prefix == "+ " {
            newBlock = NotepadBlockStyle(.bullet(level: 0))
        } else if prefix == "[] " || prefix == "[ ] " || prefix == "- [ ] " {
            newBlock = NotepadBlockStyle(.task(level: 0, checked: false))
        } else if prefix == "[x] " || prefix == "[X] " || prefix == "- [x] " || prefix == "- [X] " {
            newBlock = NotepadBlockStyle(.task(level: 0, checked: true))
        } else if prefix == "> " {
            newBlock = NotepadBlockStyle(.quote(depth: 1))
        } else if prefix.hasSuffix(". ") || prefix.hasSuffix(") ") {
            let digits = prefix.dropLast(2)
            if !digits.isEmpty, digits.count <= 9, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let num = Int(digits) {
                newBlock = NotepadBlockStyle(.ordered(level: 0, number: max(1, num)))
            }
        } else if prefix == "--- " || prefix == "*** " {
            let divider = NotepadDividerAttachment(containerWidth: availableContentWidth, scheme: editorScheme)
            let replacement = NSMutableAttributedString(attachment: divider)
            replacement.append(NSAttributedString(string: "\n", attributes: baseAttributes()))
            mutateStorageUndoably(in: prefixRange, newSelection: NSRange(location: lineRange.location + 2, length: 0)) { s in
                s.replaceCharacters(in: prefixRange, with: replacement)
            }
            applyPendingBlockStyle(.body)
            return true
        } else if (prefix.hasPrefix("```") || prefix.hasPrefix("~~~")) && prefix.hasSuffix(" ") {
            let trimmed = String(prefix.dropLast())
            let fenceChar = trimmed.first!
            let count = trimmed.prefix { $0 == fenceChar }.count
            if count >= 3 {
                let langRaw = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
                let lang = (langRaw.isEmpty || langRaw.lowercased() == "auto") ? nil : langRaw
                newBlock = NotepadBlockStyle(.codeBlock(id: UUID().uuidString, language: lang))
            }
        }

        guard let newBlock else { return false }
        let lineContentEnd = lineEndBefore(NSMaxRange(lineRange), in: nsText)
        let afterPrefixLength = max(0, lineContentEnd - caret)
        mutateStorageUndoably(in: lineRange, newSelection: NSRange(location: lineRange.location, length: 0)) { s in
            s.deleteCharacters(in: prefixRange)
            let updatedLineLen = lineRange.length - prefixRange.length
            if updatedLineLen > 0 {
                s.addAttribute(.notepadBlock, value: newBlock, range: NSRange(location: lineRange.location, length: updatedLineLen))
            }
        }
        if afterPrefixLength == 0 {
            applyPendingBlockStyle(newBlock)
        }
        return true
    }

    private func applyInlineInputRule() -> Bool {
        guard let storage = textStorage, storage.length >= 3 else { return false }
        let caret = selectedRange().location
        guard selectedRange().length == 0, caret > 0, caret <= storage.length else { return false }
        let nsText = storage.string as NSString
        let lineRange = nsText.lineRange(for: NSRange(location: caret - 1, length: 0))
        let blockStyle = markdown.blockStyle(at: lineRange.location, in: storage)
        guard !blockStyle.isCodeBlock else { return false }

        let beforeRange = NSRange(location: lineRange.location, length: caret - lineRange.location)
        let before = nsText.substring(with: beforeRange)

        func replaceInline(matchLen: Int, inner: String, extra: [NSAttributedString.Key: Any]) -> Bool {
            guard !inner.isEmpty else { return false }
            let matchRange = NSRange(location: caret - matchLen, length: matchLen)
            var attrs: [NSAttributedString.Key: Any] = [.notepadBlock: blockStyle]
            for (k, v) in extra { attrs[k] = v }
            let replacement = NSAttributedString(string: inner, attributes: attrs)
            mutateStorageUndoably(in: matchRange, newSelection: NSRange(location: matchRange.location + replacement.length, length: 0)) { s in
                s.replaceCharacters(in: matchRange, with: replacement)
            }
            // Exit inline style right after closing delimiter so subsequent typing is clean plain text.
            typingAttributes = markdown.visualTypingAttributes(for: blockStyle, editor: self)
            return true
        }

        // 1. Bold: **text**
        if before.hasSuffix("**"), before.count >= 5 {
            let withoutClose = before.dropLast(2)
            if let open = withoutClose.range(of: "**", options: .backwards) {
                let inner = String(withoutClose[open.upperBound...])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    let matchLen = (String(before[open.lowerBound...]) as NSString).length
                    return replaceInline(matchLen: matchLen, inner: inner, extra: [.notepadBold: true])
                }
            }
        }
        // 2. Italic: *text* (single asterisk)
        if before.hasSuffix("*"), !before.hasSuffix("**"), before.count >= 3 {
            let withoutClose = before.dropLast(1)
            if let open = withoutClose.range(of: "*", options: .backwards) {
                let prevIsStar = open.lowerBound > withoutClose.startIndex && withoutClose[withoutClose.index(before: open.lowerBound)] == "*"
                let inner = String(withoutClose[open.upperBound...])
                if !prevIsStar, !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" "), !inner.contains("*") {
                    let matchLen = (String(before[open.lowerBound...]) as NSString).length
                    return replaceInline(matchLen: matchLen, inner: inner, extra: [.notepadItalic: true])
                }
            }
        }
        // 3. Strikethrough: ~~text~~
        if before.hasSuffix("~~"), before.count >= 5 {
            let withoutClose = before.dropLast(2)
            if let open = withoutClose.range(of: "~~", options: .backwards) {
                let inner = String(withoutClose[open.upperBound...])
                if !inner.isEmpty {
                    let matchLen = (String(before[open.lowerBound...]) as NSString).length
                    return replaceInline(matchLen: matchLen, inner: inner,
                                         extra: [.strikethroughStyle: NSUnderlineStyle.single.rawValue])
                }
            }
        }
        // 4. Inline code: `code`
        if before.hasSuffix("`"), !before.hasSuffix("``"), before.count >= 3 {
            let withoutClose = before.dropLast(1)
            if let open = withoutClose.range(of: "`", options: .backwards) {
                let prevIsTick = open.lowerBound > withoutClose.startIndex && withoutClose[withoutClose.index(before: open.lowerBound)] == "`"
                let inner = String(withoutClose[open.upperBound...])
                if !prevIsTick, !inner.isEmpty {
                    let matchLen = (String(before[open.lowerBound...]) as NSString).length
                    return replaceInline(matchLen: matchLen, inner: inner, extra: [.notepadInlineCode: true])
                }
            }
        }
        // 5. Link: [label](url)
        if before.hasSuffix(")"), let mid = before.range(of: "](", options: .backwards),
           let open = before[..<mid.lowerBound].range(of: "[", options: .backwards) {
            let label = String(before[open.upperBound..<mid.lowerBound])
            let url = String(before[mid.upperBound..<before.index(before: before.endIndex)])
            let prevIsBang = open.lowerBound > before.startIndex && before[before.index(before: open.lowerBound)] == "!"
            if !prevIsBang, !label.isEmpty, !url.isEmpty, !url.contains(where: \.isWhitespace) {
                let matchLen = (String(before[open.lowerBound...]) as NSString).length
                return replaceInline(matchLen: matchLen, inner: label, extra: [.notepadLink: url])
            }
        }
        return false
    }

    // MARK: - Keyboard Navigation, Newline, Backspace, Delete, Tab

    private func lineEndBefore(_ offset: Int, in text: NSString) -> Int {
        var target = min(text.length, max(0, offset))
        if target > 0, text.character(at: target - 1) == 10 { target -= 1 }
        if target > 0, text.character(at: target - 1) == 13 { target -= 1 }
        return target
    }

    @discardableResult
    func exitCurrentCodeBlock() -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage, storage.length > 0 else { return false }
        let selection = selectedRange()
        guard let block = markdown.block(at: selection.location) else { return false }
        let nsText = storage.string as NSString
        let lastProbe = max(block.range.location, NSMaxRange(block.range) - (block.range.length > 0 ? 1 : 0))
        let lastLine = nsText.lineRange(for: NSRange(location: min(lastProbe, storage.length - 1), length: 0))
        let afterBlock = NSMaxRange(lastLine)
        if afterBlock < storage.length {
            setClampedSelection(NSRange(location: afterBlock, length: 0))
            applyPendingBlockStyle(.body)
            scrollRangeToVisible(selectedRange())
            return true
        }
        let needsNewline = lastLine.length == 0 || nsText.character(at: storage.length - 1) != 10
        if needsNewline {
            let insertLoc = storage.length
            let newline = NSAttributedString(string: "\n", attributes: [.notepadBlock: NotepadBlockStyle(.codeBlock(id: block.id, language: block.rawLanguage))])
            mutateStorageUndoably(in: NSRange(location: insertLoc, length: 0),
                                  newSelection: NSRange(location: insertLoc + 1, length: 0)) { s in
                s.insert(newline, at: insertLoc)
            }
        }
        setClampedSelection(NSRange(location: storage.length, length: 0))
        applyPendingBlockStyle(.body)
        scrollRangeToVisible(selectedRange())
        return true
    }

    override func moveDown(_ sender: Any?) {
        let selection = selectedRange()
        if isEditable, !hasMarkedText(), selection.length == 0,
           let storage = textStorage, storage.length > 0,
           let block = markdown.block(at: selection.location) {
            let nsText = storage.string as NSString
            let lastProbe = max(block.range.location, NSMaxRange(block.range) - (block.range.length > 0 ? 1 : 0))
            let lastLine = nsText.lineRange(for: NSRange(location: min(lastProbe, storage.length - 1), length: 0))
            let currentLine = nsText.lineRange(for: NSRange(location: min(selection.location, storage.length - 1), length: 0))
            if currentLine == lastLine && NSMaxRange(lastLine) == storage.length {
                if exitCurrentCodeBlock() { return }
            }
        }
        super.moveDown(sender)
    }

    override func insertNewline(_ sender: Any?) {
        if handleSemanticNewline() { return }
        super.insertNewline(sender)
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        if handleSemanticNewline() { return }
        super.insertNewlineIgnoringFieldEditor(sender)
    }

    private func handleSemanticNewline() -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let selection = selectedRange()
        let nsText = storage.string as NSString

        // 1. Selected image/divider attachment: insert a new body line below instead of erasing the image.
        if selection.length == 1, selection.location < storage.length,
           storage.attribute(.attachment, at: selection.location, effectiveRange: nil) != nil {
            let insertLoc = selection.location + 1
            let nl = NSAttributedString(string: "\n", attributes: baseAttributes())
            mutateStorageUndoably(in: NSRange(location: insertLoc, length: 0),
                                  newSelection: NSRange(location: insertLoc + 1, length: 0)) { s in
                s.insert(nl, at: insertLoc)
            }
            applyPendingBlockStyle(.body)
            scrollRangeToVisible(selectedRange())
            return true
        }

        guard selection.length == 0 else { return false }

        // Empty document with pending block style (e.g. empty heading/list): Enter clears back to body.
        if storage.length == 0 {
            if let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle, pending != .body {
                applyPendingBlockStyle(.body)
                return true
            }
            return false
        }

        // Caret on a brand-new empty trailing line (after a final `\n`):
        if selection.location == storage.length && nsText.character(at: storage.length - 1) == 10 {
            if let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle, pending != .body {
                if let level = pending.listLevel, level > 0 {
                    applyPendingBlockStyle(pending.withListLevel(level - 1))
                } else {
                    applyPendingBlockStyle(.body)
                }
                return true
            }
            return false
        }

        let probe = min(selection.location, storage.length - 1)
        let lineRange = nsText.lineRange(for: NSRange(location: probe, length: 0))
        let contentEnd = lineEndBefore(NSMaxRange(lineRange), in: nsText)
        let contentRange = NSRange(location: lineRange.location, length: contentEnd - lineRange.location)
        let lineText = nsText.substring(with: contentRange)
        let style = markdown.blockStyle(at: lineRange.location, in: storage)

        // 2. Block InputRules triggered by Enter (``` / ```lang / ---) on a plain body line.
        if style == .body, selection.location == contentEnd {
            let trimmed = lineText.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let ch = trimmed.first!
                let count = trimmed.prefix { $0 == ch }.count
                if count >= 3 {
                    let langRaw = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
                    let lang = (langRaw.isEmpty || langRaw.lowercased() == "auto") ? nil : langRaw
                    let codeStyle = NotepadBlockStyle(.codeBlock(id: UUID().uuidString, language: lang))
                    mutateStorageUndoably(in: contentRange, newSelection: NSRange(location: lineRange.location, length: 0)) { s in
                        s.deleteCharacters(in: contentRange)
                        if lineRange.location < s.length {
                            let newLine = (s.string as NSString).lineRange(for: NSRange(location: lineRange.location, length: 0))
                            s.addAttribute(.notepadBlock, value: codeStyle, range: newLine)
                        }
                    }
                    applyPendingBlockStyle(codeStyle)
                    return true
                }
            }
            if trimmed.count >= 3,
               let first = trimmed.first, ["-", "*", "_"].contains(first),
               trimmed.allSatisfy({ $0 == first || $0 == " " }) {
                let divider = NotepadDividerAttachment(containerWidth: availableContentWidth, scheme: editorScheme)
                let rep = NSMutableAttributedString(attachment: divider)
                rep.append(NSAttributedString(string: "\n", attributes: baseAttributes()))
                mutateStorageUndoably(in: contentRange, newSelection: NSRange(location: lineRange.location + 2, length: 0)) { s in
                    s.replaceCharacters(in: contentRange, with: rep)
                }
                applyPendingBlockStyle(.body)
                return true
            }
        }

        // 3. Heading: Enter starts a plain `.body` paragraph below.
        if case .heading = style.kind {
            let nl = NSAttributedString(string: "\n", attributes: [.notepadBlock: style])
            mutateStorageUndoably(in: selection, newSelection: NSRange(location: selection.location + 1, length: 0)) { s in
                s.insert(nl, at: selection.location)
                let nextStart = selection.location + 1
                if nextStart < s.length {
                    let nextLine = (s.string as NSString).lineRange(for: NSRange(location: nextStart, length: 0))
                    s.addAttribute(.notepadBlock, value: NotepadBlockStyle.body, range: nextLine)
                }
            }
            applyPendingBlockStyle(.body)
            scrollRangeToVisible(selectedRange())
            return true
        }

        // 4. Lists (bullet / ordered / task): empty item outdents or exits; non-empty continues & renumbers!
        if style.isList {
            let isEmpty = lineText.trimmingCharacters(in: .whitespaces).isEmpty
            if isEmpty {
                let nextStyle: NotepadBlockStyle
                if let level = style.listLevel, level > 0 {
                    nextStyle = style.withListLevel(level - 1)
                } else {
                    nextStyle = .body
                }
                mutateStorageUndoably(in: lineRange, newSelection: NSRange(location: lineRange.location, length: 0)) { s in
                    s.addAttribute(.notepadBlock, value: nextStyle, range: lineRange)
                    renumberOrderedLists(in: s)
                }
                applyPendingBlockStyle(nextStyle)
                return true
            }
            let continued: NotepadBlockStyle
            switch style.kind {
            case let .bullet(level): continued = NotepadBlockStyle(.bullet(level: level))
            case let .ordered(level, number): continued = NotepadBlockStyle(.ordered(level: level, number: number + 1))
            case let .task(level, _): continued = NotepadBlockStyle(.task(level: level, checked: false))
            default: continued = .body
            }
            let nl = NSAttributedString(string: "\n", attributes: [.notepadBlock: style])
            mutateStorageUndoably(in: selection, newSelection: NSRange(location: selection.location + 1, length: 0)) { s in
                s.insert(nl, at: selection.location)
                let nextStart = selection.location + 1
                if nextStart < s.length {
                    let nextLine = (s.string as NSString).lineRange(for: NSRange(location: nextStart, length: 0))
                    s.addAttribute(.notepadBlock, value: continued, range: nextLine)
                }
                renumberOrderedLists(in: s)
            }
            applyPendingBlockStyle(continued)
            scrollRangeToVisible(selectedRange())
            return true
        }

        // 5. Quote: empty quote line clears to body; non-empty quote continues quote cleanly with indented caret.
        if case .quote = style.kind {
            if lineText.trimmingCharacters(in: .whitespaces).isEmpty {
                mutateStorageUndoably(in: lineRange, newSelection: NSRange(location: lineRange.location, length: 0)) { s in
                    s.addAttribute(.notepadBlock, value: NotepadBlockStyle.body, range: lineRange)
                }
                applyPendingBlockStyle(.body)
                return true
            }
            let nl = NSAttributedString(string: "\n", attributes: [.notepadBlock: style])
            mutateStorageUndoably(in: selection, newSelection: NSRange(location: selection.location + 1, length: 0)) { s in
                s.insert(nl, at: selection.location)
                let nextStart = selection.location + 1
                if nextStart < s.length {
                    let nextLine = (s.string as NSString).lineRange(for: NSRange(location: nextStart, length: 0))
                    s.addAttribute(.notepadBlock, value: style, range: nextLine)
                }
            }
            applyPendingBlockStyle(style)
            scrollRangeToVisible(selectedRange())
            return true
        }

        // 6. Code block: double empty trailing line exits onto a clean body line; otherwise continues code block.
        if case let .codeBlock(id, lang) = style.kind, let block = markdown.blocks.first(where: { $0.id == id }) {
            let blockText = nsText.substring(with: block.range)
            if selection.location == NSMaxRange(block.range),
               (blockText.hasSuffix("\n\n") || (blockText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && blockText.contains("\n"))) {
                var trimStart = NSMaxRange(block.range)
                var trimmed = 0
                while trimmed < 2, trimStart > block.range.location, nsText.character(at: trimStart - 1) == 10 {
                    trimStart -= 1
                    trimmed += 1
                }
                let trimRange = NSRange(location: trimStart, length: NSMaxRange(block.range) - trimStart)
                let nl = NSAttributedString(string: "\n", attributes: [.notepadBlock: NotepadBlockStyle(.codeBlock(id: id, language: lang))])
                mutateStorageUndoably(in: trimRange, newSelection: NSRange(location: trimStart + 1, length: 0)) { s in
                    s.replaceCharacters(in: trimRange, with: nl)
                }
                applyPendingBlockStyle(.body)
                scrollRangeToVisible(selectedRange())
                return true
            }
            let nl = NSAttributedString(string: "\n", attributes: [.notepadBlock: style])
            mutateStorageUndoably(in: selection, newSelection: NSRange(location: selection.location + 1, length: 0)) { s in
                s.insert(nl, at: selection.location)
                let nextStart = selection.location + 1
                if nextStart < s.length {
                    let nextLine = (s.string as NSString).lineRange(for: NSRange(location: nextStart, length: 0))
                    s.addAttribute(.notepadBlock, value: style, range: nextLine)
                }
            }
            applyPendingBlockStyle(style)
            scrollRangeToVisible(selectedRange())
            return true
        }

        return false
    }

    override func deleteBackward(_ sender: Any?) {
        if handleSemanticDeleteBackward() { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if handleSemanticDeleteForward() { return }
        super.deleteForward(sender)
    }

    private func handleSemanticDeleteBackward() -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let selection = selectedRange()

        // 1. Deleting a selected attachment also removes its own trailing newline cleanly.
        if selection.length == 1, selection.location < storage.length,
           storage.attribute(.attachment, at: selection.location, effectiveRange: nil) != nil {
            let nsText = storage.string as NSString
            let lineRange = nsText.lineRange(for: selection)
            let removeRange: NSRange
            if NSMaxRange(lineRange) > NSMaxRange(selection) {
                removeRange = lineRange
            } else if selection.location > 0, nsText.character(at: selection.location - 1) == 10 {
                removeRange = NSRange(location: selection.location - 1, length: 2)
            } else {
                removeRange = selection
            }
            mutateStorageUndoably(in: removeRange, newSelection: NSRange(location: removeRange.location, length: 0)) { s in
                s.deleteCharacters(in: removeRange)
            }
            return true
        }

        guard selection.length == 0 else { return false }

        // Empty document with pending block style: Backspace clears it immediately!
        if storage.length == 0 {
            if let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle, pending != .body {
                applyPendingBlockStyle(.body)
                return true
            }
            return false
        }

        let nsText = storage.string as NSString

        // Caret on a brand-new trailing empty line with pending style: clear style first.
        if selection.location == storage.length && nsText.character(at: storage.length - 1) == 10 {
            if let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle, pending != .body {
                if let level = pending.listLevel, level > 0 {
                    applyPendingBlockStyle(pending.withListLevel(level - 1))
                } else {
                    applyPendingBlockStyle(.body)
                }
                return true
            }
            return false
        }

        let probe = min(selection.location, storage.length - 1)
        let lineRange = nsText.lineRange(for: NSRange(location: probe, length: 0))
        let style = markdown.blockStyle(at: lineRange.location, in: storage)

        // 2. Backspace at column 0 of ANY formatted block clears or outdents it cleanly!
        if selection.location == lineRange.location {
            switch style.kind {
            case .body:
                return false
            case .heading:
                mutateStorageUndoably(in: lineRange, newSelection: selection) { s in
                    s.addAttribute(.notepadBlock, value: NotepadBlockStyle.body, range: lineRange)
                }
                typingAttributes = baseAttributes()
                return true
            case .bullet, .ordered, .task:
                let nextStyle: NotepadBlockStyle = (style.listLevel ?? 0) > 0
                    ? style.withListLevel((style.listLevel ?? 1) - 1)
                    : .body
                mutateStorageUndoably(in: lineRange, newSelection: selection) { s in
                    s.addAttribute(.notepadBlock, value: nextStyle, range: lineRange)
                    renumberOrderedLists(in: s)
                }
                typingAttributes = markdown.visualTypingAttributes(for: nextStyle, editor: self)
                return true
            case let .quote(depth):
                let nextStyle: NotepadBlockStyle = depth > 1 ? NotepadBlockStyle(.quote(depth: depth - 1)) : .body
                mutateStorageUndoably(in: lineRange, newSelection: selection) { s in
                    s.addAttribute(.notepadBlock, value: nextStyle, range: lineRange)
                }
                typingAttributes = markdown.visualTypingAttributes(for: nextStyle, editor: self)
                return true
            case let .codeBlock(id, _):
                // Only unwrap when at column 0 of line 1 of the code block!
                if let block = markdown.blocks.first(where: { $0.id == id }), block.range.location == lineRange.location {
                    let lastProbe = max(block.range.location, NSMaxRange(block.range) - (block.range.length > 0 ? 1 : 0))
                    let lastLine = nsText.lineRange(for: NSRange(location: min(lastProbe, storage.length - 1), length: 0))
                    let fullRange = NSRange(location: lineRange.location, length: NSMaxRange(lastLine) - lineRange.location)
                    mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
                        s.addAttribute(.notepadBlock, value: NotepadBlockStyle.body, range: fullRange)
                    }
                    typingAttributes = baseAttributes()
                    return true
                }
                return false
            }
        }
        return false
    }

    private func handleSemanticDeleteForward() -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let selection = selectedRange()
        if selection.length == 1, selection.location < storage.length,
           storage.attribute(.attachment, at: selection.location, effectiveRange: nil) != nil {
            return handleSemanticDeleteBackward()
        }
        return false
    }

    override func insertTab(_ sender: Any?) {
        if handleSemanticTab(shift: false) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if handleSemanticTab(shift: true) { return }
        super.insertBacktab(sender)
    }

    private func handleSemanticTab(shift: Bool) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let selection = selectedRange()
        if storage.length == 0 {
            if let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle, pending.isList {
                let current = pending.listLevel ?? 0
                let next = max(0, min(6, current + (shift ? -1 : 1)))
                applyPendingBlockStyle(pending.withListLevel(next))
                return true
            }
            return shift
        }
        if isOnEmptyTrailingLine(selection),
           let pending = typingAttributes[.notepadBlock] as? NotepadBlockStyle, pending.isList {
            let current = pending.listLevel ?? 0
            let next = max(0, min(6, current + (shift ? -1 : 1)))
            applyPendingBlockStyle(pending.withListLevel(next))
            return true
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }

        if styles.allSatisfy(\.isList) {
            let fullRange = NSRange(location: touched.first!.location,
                                    length: NSMaxRange(touched.last!) - touched.first!.location)
            mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
                for (range, style) in zip(touched, styles) {
                    let current = style.listLevel ?? 0
                    let next = max(0, min(6, current + (shift ? -1 : 1)))
                    s.addAttribute(.notepadBlock, value: style.withListLevel(next), range: range)
                }
                renumberOrderedLists(in: s)
            }
            return true
        }

        if styles.allSatisfy(\.isCodeBlock), !shift, selection.length == 0 {
            insertText("  ", replacementRange: selection)
            return true
        }
        return shift
    }

    private func renumberOrderedLists(in storage: NSTextStorage) {
        guard storage.length > 0 else { return }
        let nsText = storage.string as NSString
        var counters: [Int: Int] = [:]
        var offset = 0
        while offset < storage.length {
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            let style = markdown.blockStyle(at: lineRange.location, in: storage)
            switch style.kind {
            case let .ordered(level, _):
                counters = counters.filter { $0.key <= level }
                let next = (counters[level] ?? 0) + 1
                counters[level] = next
                let updated = style.withOrderedNumber(next)
                if updated != style {
                    storage.addAttribute(.notepadBlock, value: updated, range: lineRange)
                }
            case let .bullet(level), let .task(level, _):
                counters = counters.filter { $0.key < level }
            default:
                counters.removeAll()
            }
            let nextOffset = NSMaxRange(lineRange)
            if nextOffset <= offset { break }
            offset = nextOffset
        }
    }

    private func touchedParagraphRanges(for selection: NSRange, in storage: NSTextStorage) -> [NSRange] {
        guard storage.length > 0 else { return [] }
        let nsText = storage.string as NSString
        let start = min(max(0, selection.location), storage.length - 1)
        let rawEnd = NSMaxRange(selection)
        let endProbe: Int
        if selection.length > 0, rawEnd > start, nsText.character(at: rawEnd - 1) == 10 {
            endProbe = max(start, rawEnd - 2)
        } else {
            endProbe = min(max(start, rawEnd - (selection.length > 0 ? 1 : 0)), storage.length - 1)
        }
        var ranges: [NSRange] = []
        var offset = nsText.lineRange(for: NSRange(location: start, length: 0)).location
        while offset <= endProbe && offset < storage.length {
            let line = nsText.lineRange(for: NSRange(location: offset, length: 0))
            ranges.append(line)
            let next = NSMaxRange(line)
            if next <= offset { break }
            offset = next
        }
        return ranges
    }

    // MARK: - Synchronous Semantic Formatting & Clearing

    func applyMarkdownAction(_ action: NotepadMarkdownAction) {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
        let selection = selectedRange()

        switch action {
        case .bold:
            toggleInlineAttribute(.notepadBold, value: true, in: storage, selection: selection)
        case .italic:
            toggleInlineAttribute(.notepadItalic, value: true, in: storage, selection: selection)
        case .strikethrough:
            toggleInlineAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, in: storage, selection: selection)
        case .inlineCode:
            toggleInlineAttribute(.notepadInlineCode, value: true, in: storage, selection: selection)
        case .link:
            toggleLink(in: storage, selection: selection)
        case .heading1:
            toggleBlockHeading(level: 1, cycle: false, in: storage, selection: selection)
        case .heading2:
            toggleBlockHeading(level: 2, cycle: false, in: storage, selection: selection)
        case .heading3:
            toggleBlockHeading(level: 3, cycle: false, in: storage, selection: selection)
        case .heading:
            toggleBlockHeading(level: 1, cycle: true, in: storage, selection: selection)
        case .unorderedList:
            toggleList(target: .bullet(level: 0), in: storage, selection: selection)
        case .orderedList:
            toggleList(target: .ordered(level: 0, number: 1), in: storage, selection: selection)
        case .taskList:
            toggleList(target: .task(level: 0, checked: false), in: storage, selection: selection)
        case .codeBlock:
            toggleCodeBlock(in: storage, selection: selection)
        }

        scrollRangeToVisible(selectedRange())
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
    }

    private func toggleInlineAttribute(_ key: NSAttributedString.Key, value: Any,
                                       in storage: NSTextStorage, selection: NSRange) {
        if selection.length > 0, selection.fitsNotepadLength(storage.length) {
            if markdown.isCode(at: selection.location) && markdown.isCode(at: NSMaxRange(selection)) { return }
            var allHave = true
            var hasText = false
            storage.enumerateAttributes(in: selection, options: []) { attrs, _, stop in
                if attrs[.attachment] != nil { return }
                hasText = true
                if attrs[key] == nil {
                    allHave = false
                    stop.pointee = true
                }
            }
            guard hasText else { return }
            mutateStorageUndoably(in: selection, newSelection: selection) { s in
                if allHave {
                    s.removeAttribute(key, range: selection)
                    if key == .notepadItalic { s.removeAttribute(.obliqueness, range: selection) }
                } else {
                    s.addAttribute(key, value: value, range: selection)
                }
            }
            return
        }

        // Collapsed caret: if inside an existing styled run, clear that entire run cleanly;
        // otherwise toggle typingAttributes ON/OFF immediately so user is never stuck!
        if storage.length > 0 {
            let loc = min(selection.location, storage.length)
            if markdown.isCode(at: loc) { return }
            let probe = (loc < storage.length && storage.attribute(key, at: loc, effectiveRange: nil) != nil)
                ? loc
                : (loc > 0 && storage.attribute(key, at: loc - 1, effectiveRange: nil) != nil ? loc - 1 : nil)
            if let probe, loc > 0 && loc < storage.length,
               storage.attribute(key, at: loc - 1, effectiveRange: nil) != nil,
               storage.attribute(key, at: loc, effectiveRange: nil) != nil {
                var run = NSRange()
                _ = storage.attribute(key, at: probe, longestEffectiveRange: &run,
                                      in: NSRange(location: 0, length: storage.length))
                mutateStorageUndoably(in: run, newSelection: selection) { s in
                    s.removeAttribute(key, range: run)
                    if key == .notepadItalic { s.removeAttribute(.obliqueness, range: run) }
                }
                return
            }
        }

        var attrs = typingAttributes
        if attrs[key] != nil {
            attrs.removeValue(forKey: key)
            if key == .notepadInlineCode {
                attrs[.font] = markdown.caretFont(in: self, at: selection.location)
            }
            if key == .notepadItalic { attrs.removeValue(forKey: .obliqueness) }
            if key == .notepadBold {
                attrs[.font] = markdown.caretFont(in: self, at: selection.location)
            }
        } else {
            attrs[key] = value
            if key == .notepadBold, let base = attrs[.font] as? NSFont {
                attrs[.font] = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
            }
            if key == .notepadItalic { attrs[.obliqueness] = 0.2 }
            if key == .notepadInlineCode {
                attrs[.font] = Self.typography.inlineCodeFont
            }
        }
        typingAttributes = attrs
    }

    private func toggleLink(in storage: NSTextStorage, selection: NSRange) {
        if storage.length > 0 {
            let loc = min(selection.location, storage.length)
            if markdown.isCode(at: loc) { return }
            if selection.length > 0 {
                var allLinked = true
                storage.enumerateAttribute(.notepadLink, in: selection) { value, _, stop in
                    if value == nil { allLinked = false; stop.pointee = true }
                }
                if allLinked {
                    mutateStorageUndoably(in: selection, newSelection: selection) { s in
                        s.removeAttribute(.notepadLink, range: selection)
                        s.removeAttribute(.underlineStyle, range: selection)
                    }
                    return
                }
                let text = (storage.string as NSString).substring(with: selection)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                let url = (lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("asky://"))
                    ? trimmed
                    : "url"
                mutateStorageUndoably(in: selection, newSelection: selection) { s in
                    s.addAttribute(.notepadLink, value: url, range: selection)
                }
                return
            }
            // Collapsed caret on an existing link: clear it cleanly!
            let probe = loc < storage.length && storage.attribute(.notepadLink, at: loc, effectiveRange: nil) != nil
                ? loc
                : (loc > 0 && storage.attribute(.notepadLink, at: loc - 1, effectiveRange: nil) != nil ? loc - 1 : nil)
            if let probe {
                var run = NSRange()
                _ = storage.attribute(.notepadLink, at: probe, longestEffectiveRange: &run,
                                      in: NSRange(location: 0, length: storage.length))
                mutateStorageUndoably(in: run, newSelection: selection) { s in
                    s.removeAttribute(.notepadLink, range: run)
                    s.removeAttribute(.underlineStyle, range: run)
                }
                return
            }
        }
    }

    private func toggleBlockHeading(level: Int, cycle: Bool, in storage: NSTextStorage, selection: NSRange) {
        let nsText = storage.string as NSString
        let onEmptyTrailingLine = storage.length == 0 ||
            (selection.length == 0 && selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        if onEmptyTrailingLine {
            let current = (typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.headingLevel
            let target: NotepadBlockStyle
            if cycle {
                if let current { target = current >= 3 ? .body : NotepadBlockStyle(.heading(level: current + 1)) }
                else { target = NotepadBlockStyle(.heading(level: 1)) }
            } else {
                target = current == level ? .body : NotepadBlockStyle(.heading(level: level))
            }
            applyPendingBlockStyle(target)
            return
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        guard !touched.isEmpty else { return }
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }
        if styles.allSatisfy(\.isCodeBlock) { return }

        let target: NotepadBlockStyle
        if cycle {
            let levels = styles.map(\.headingLevel)
            if let first = levels.first, let lvl = first, levels.allSatisfy({ $0 == lvl }) {
                target = lvl >= 3 ? .body : NotepadBlockStyle(.heading(level: lvl + 1))
            } else {
                target = NotepadBlockStyle(.heading(level: 1))
            }
        } else {
            target = styles.allSatisfy({ $0.headingLevel == level }) ? .body : NotepadBlockStyle(.heading(level: level))
        }

        let fullRange = NSRange(location: touched.first!.location, length: NSMaxRange(touched.last!) - touched.first!.location)
        mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
            for range in touched {
                s.addAttribute(.notepadBlock, value: target, range: range)
            }
            renumberOrderedLists(in: s)
        }
    }

    private func toggleList(target: NotepadBlockStyle.Kind, in storage: NSTextStorage, selection: NSRange) {
        let nsText = storage.string as NSString
        let onEmptyTrailingLine = storage.length == 0 ||
            (selection.length == 0 && selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        if onEmptyTrailingLine {
            let current = typingAttributes[.notepadBlock] as? NotepadBlockStyle
            let matches: Bool = switch (current?.kind, target) {
            case (.bullet?, .bullet), (.ordered?, .ordered), (.task?, .task): true
            default: false
            }
            let next = matches ? NotepadBlockStyle.body : NotepadBlockStyle(target)
            applyPendingBlockStyle(next)
            return
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        guard !touched.isEmpty else { return }
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }
        if styles.allSatisfy(\.isCodeBlock) { return }

        let allMatch = styles.allSatisfy { style in
            switch (style.kind, target) {
            case (.bullet, .bullet), (.ordered, .ordered), (.task, .task): true
            default: false
            }
        }

        let fullRange = NSRange(location: touched.first!.location, length: NSMaxRange(touched.last!) - touched.first!.location)
        mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
            for (range, existing) in zip(touched, styles) {
                let level = existing.listLevel ?? 0
                let next: NotepadBlockStyle
                if allMatch {
                    next = .body
                } else {
                    switch target {
                    case .bullet: next = NotepadBlockStyle(.bullet(level: level))
                    case .ordered: next = NotepadBlockStyle(.ordered(level: level, number: 1))
                    case .task: next = NotepadBlockStyle(.task(level: level, checked: false))
                    default: next = .body
                    }
                }
                s.addAttribute(.notepadBlock, value: next, range: range)
            }
            renumberOrderedLists(in: s)
        }
    }

    private func toggleCodeBlock(in storage: NSTextStorage, selection: NSRange) {
        let nsText = storage.string as NSString
        let onEmptyTrailingLine = storage.length == 0 ||
            (selection.length == 0 && selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        if onEmptyTrailingLine {
            let isCode = (typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.isCodeBlock == true
            let next = isCode ? NotepadBlockStyle.body : NotepadBlockStyle(.codeBlock(id: UUID().uuidString, language: nil))
            applyPendingBlockStyle(next)
            return
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        guard !touched.isEmpty else { return }
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }
        let allCode = styles.allSatisfy(\.isCodeBlock)

        let fullRange: NSRange
        if allCode, let id = styles.first?.codeBlockID, let block = markdown.blocks.first(where: { $0.id == id }) {
            let firstLine = nsText.lineRange(for: NSRange(location: block.range.location, length: 0))
            let lastProbe = max(block.range.location, NSMaxRange(block.range) - (block.range.length > 0 ? 1 : 0))
            let lastLine = nsText.lineRange(for: NSRange(location: min(lastProbe, storage.length - 1), length: 0))
            fullRange = NSRange(location: firstLine.location, length: NSMaxRange(lastLine) - firstLine.location)
        } else {
            fullRange = NSRange(location: touched.first!.location, length: NSMaxRange(touched.last!) - touched.first!.location)
        }

        let target = allCode ? NotepadBlockStyle.body : NotepadBlockStyle(.codeBlock(id: UUID().uuidString, language: nil))
        mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
            s.addAttribute(.notepadBlock, value: target, range: fullRange)
            if !allCode {
                for key in [NSAttributedString.Key.notepadBold, .notepadItalic, .strikethroughStyle,
                            .notepadInlineCode, .notepadLink, .underlineStyle, .obliqueness] {
                    s.removeAttribute(key, range: fullRange)
                }
            }
            renumberOrderedLists(in: s)
        }
    }

    // MARK: - Copy, Paste, Line-Numbered Quote & Images

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        guard hasQuotableSelection else { return baseMenu }
        let quoteItem = NSMenuItem(
            title: CaptureMermaidCopy.quoteToAskyChat,
            action: #selector(quoteSelectedLinesToAskyChat(_:)),
            keyEquivalent: "J"
        )
        quoteItem.keyEquivalentModifierMask = [.command, .shift]
        quoteItem.target = self
        baseMenu.insertItem(.separator(), at: 0)
        baseMenu.insertItem(quoteItem, at: 0)
        return baseMenu
    }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "j",
           hasQuotableSelection {
            quoteSelectedLinesToAskyChat(self)
            return
        }
        super.keyDown(with: event)
    }

    private var hasQuotableSelection: Bool {
        let sel = selectedRange()
        guard sel.length > 0, let storage = textStorage, sel.fitsNotepadLength(storage.length) else { return false }
        let md = NotepadDocumentCodec.serialize(storage.attributedSubstring(from: sel))
        return !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc func quoteSelectedLinesToAskyChat(_ sender: Any?) {
        guard !hasMarkedText(), let storage = textStorage else { return }
        let sel = selectedRange()
        guard sel.length > 0, sel.fitsNotepadLength(storage.length) else { return }
        let selectedMarkdown = NotepadDocumentCodec.serialize(storage.attributedSubstring(from: sel))
        guard !selectedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let lineRange = AskyLineRangeCalculator.lineRange(for: sel, in: storage.string)
        let firstLineTitle = storage.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let displayName = firstLineTitle ?? L10n.text("记事本")
        let reference = AskyLineRangeCalculator.middleTruncatedReference(
            filePath: nil,
            displayName: displayName,
            lineRange: lineRange
        )
        AskyLineQuoteDispatcher.post(AskyLineQuoteRequest(
            source: .notepad,
            filePath: nil,
            displayName: displayName,
            displayReference: reference,
            startLine: lineRange.lowerBound,
            endLine: lineRange.upperBound,
            selectedText: selectedMarkdown
        ))
    }

    override func copy(_ sender: Any?) {
        guard let storage = textStorage else { super.copy(sender); return }
        let sel = selectedRange()
        guard sel.length > 0, sel.fitsNotepadLength(storage.length) else { return }
        let slice = storage.attributedSubstring(from: sel)
        let md = NotepadDocumentCodec.serialize(slice)
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(md, forType: .string)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        let sel = selectedRange()
        guard sel.length > 0 else { return }
        mutateStorageUndoably(in: sel, newSelection: NSRange(location: sel.location, length: 0)) { s in
            s.deleteCharacters(in: sel)
        }
    }

    func chooseImage() {
        guard let window, !hasMarkedText(), window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let original = documentID
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.documentID == original else { return }
            window.makeFirstResponder(self)
            guard response == .OK, !panel.urls.isEmpty else { return }
            if panel.urls.count == 1 {
                self.insertImage(try? Data(contentsOf: panel.urls[0], options: .mappedIfSafe))
            } else {
                self.insertImages(panel.urls.map { try? Data(contentsOf: $0, options: .mappedIfSafe) })
            }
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
        if Self.imageTypes.contains(type) {
            if pasteImage(from: board) { return true }
            return pasteMarkdownOrPlainText(from: board)
        }
        return super.readSelection(from: board, type: type)
    }

    override func paste(_ sender: Any?) {
        if pasteImage(from: .general) { return }
        pasteMarkdownOrPlainText(from: .general)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard let text = pasteText(from: .general) else { return }
        pastePlainText(text)
    }

    private func pastePlainText(_ pasted: String) {
        guard !hasMarkedText(), let storage = textStorage else { return }
        separateCaretFromAdjacentAttachmentIfNeeded()
        let selection = selectedRange()
        let blockStyle = storage.length > 0
            ? markdown.blockStyle(at: min(selection.location, storage.length - 1), in: storage)
            : ((typingAttributes[.notepadBlock] as? NotepadBlockStyle) ?? .body)
        let attributed = NSAttributedString(string: pasted, attributes: [.notepadBlock: blockStyle])
        mutateStorageUndoably(in: selection, newSelection: NSRange(location: selection.location + attributed.length, length: 0)) { s in
            s.replaceCharacters(in: selection, with: attributed)
        }
        scrollRangeToVisible(selectedRange())
    }

    private func fileURLs(from board: NSPasteboard) -> [URL] {
        guard board.types?.contains(.fileURL) == true else { return [] }
        return board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func pasteText(from board: NSPasteboard) -> String? {
        let limit = 512 * 1024
        if let text = board.string(forType: .string), !text.isEmpty {
            return text.limitedPaste(maxBytes: limit)
        }
        let names = fileURLs(from: board).map(\.lastPathComponent)
        if !names.isEmpty { return names.joined(separator: "\n").limitedPaste(maxBytes: limit) }
        guard let data = board.data(forType: .rtf), data.count <= limit,
              let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string else { return nil }
        return text.limitedPaste(maxBytes: limit)
    }

    @discardableResult
    func pasteMarkdownOrPlainText(from board: NSPasteboard) -> Bool {
        guard !hasMarkedText(), textStorage != nil,
              let pasted = pasteText(from: board), !pasted.isEmpty else { return false }
        separateCaretFromAdjacentAttachmentIfNeeded()
        let selection = selectedRange()
        let insideCode = markdown.isCode(at: selection.location)
        if insideCode || board.types?.contains(.fileURL) == true {
            pastePlainText(pasted)
            return true
        }
        let parsed = NotepadDocumentCodec.deserialize(
            pasted,
            scheme: editorScheme,
            contrast: editorContrast,
            images: images,
            editor: self,
            containerWidth: availableContentWidth
        )
        mutateStorageUndoably(in: selection, newSelection: NSRange(location: selection.location + parsed.length, length: 0)) { s in
            s.replaceCharacters(in: selection, with: parsed)
        }
        scrollRangeToVisible(selectedRange())
        return true
    }

    func pasteImage(from board: NSPasteboard) -> Bool {
        guard !hasMarkedText(), images != nil else { return false }
        // Finder also publishes a TIFF of the file icon. Never decode that in
        // preference to the files, or to a spreadsheet's text representation.
        if board.types?.contains(.fileURL) != true {
            guard let type = board.availableType(from: [.png, .tiff]),
                  type != .tiff || board.availableType(from: [.string, .rtf]) == nil else { return false }
            insertImage(board.data(forType: type))
            return true
        }
        let files = fileURLs(from: board)
        guard !files.isEmpty, files.allSatisfy({
            (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image)) == true
        }) else { return false }
        if files.count == 1 {
            insertImage(try? Data(contentsOf: files[0], options: .mappedIfSafe))
        } else {
            insertImages(files.map { try? Data(contentsOf: $0, options: .mappedIfSafe) })
        }
        return true
    }

    func insertImage(_ data: Data?) {
        insertImages([data])
    }

    func insertImages(_ payloads: [Data?]) {
        guard !hasMarkedText(), let images, let storage = textStorage else { return }
        var attachments: [NotepadImageAttachment] = []
        let alt = L10n.text("图片")
        for payload in payloads {
            if let data = payload, let path = try? images.savePath(data) {
                let preview = images.preview(for: path, in: self) ?? NotepadImages.loadingPlaceholder
                attachments.append(NotepadImageAttachment(
                    path: path,
                    alt: alt,
                    preview: preview,
                    containerWidth: availableContentWidth,
                    scheme: editorScheme
                ))
            }
        }
        guard !attachments.isEmpty else {
            guard let window else { return }
            let alert = AppDialog.make()
            alert.messageText = L10n.text("无法插入图片", table: .notepad)
            alert.addButton(withTitle: L10n.text("确定"))
            Task { @MainActor in _ = await AppDialog.present(alert, for: window) }
            return
        }

        let selection = selectedRange()
        guard selection.fitsNotepadLength(storage.length) else { return }
        let nsText = storage.string as NSString
        let needsLeadingNewline = selection.location > 0 && nsText.character(at: selection.location - 1) != 10

        let insertion = NSMutableAttributedString()
        if needsLeadingNewline {
            insertion.append(NSAttributedString(string: "\n", attributes: baseAttributes()))
        }
        for (idx, attachment) in attachments.enumerated() {
            if idx > 0 {
                insertion.append(NSAttributedString(string: "\n", attributes: baseAttributes()))
            }
            let attStr = NSMutableAttributedString(attachment: attachment)
            attStr.addAttribute(.notepadBlock, value: NotepadBlockStyle.body, range: NSRange(location: 0, length: attStr.length))
            insertion.append(attStr)
        }
        insertion.append(NSAttributedString(string: "\n", attributes: baseAttributes()))

        let newCaret = selection.location + insertion.length
        mutateStorageUndoably(in: selection, newSelection: NSRange(location: newCaret, length: 0)) { s in
            s.replaceCharacters(in: selection, with: insertion)
        }
        typingAttributes = baseAttributes()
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
        textView.isRichText = true
        textView.usesFontPanel = false
        textView.usesInspectorBar = false
        textView.usesRuler = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(
            width: NotepadTextView.horizontalInset(for: textView.bounds.width, lineFragmentPadding: textContainer.lineFragmentPadding),
            height: NotepadTextView.verticalInset
        )
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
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
        if textView.editorScheme != colorScheme {
            textView.editorScheme = colorScheme
        }
        textView.editorContrast = contrast
        textView.placeholderColor = ThemeColor.kTextSubtlest.nsColor(for: colorScheme)

        if context.coordinator.lastDocumentNonce != documentNonce {
            context.coordinator.lastDocumentNonce = documentNonce
            context.coordinator.isApplyingProgrammaticUpdate = true
            textView.replaceEntireDocument(text)
            context.coordinator.isApplyingProgrammaticUpdate = false
        }

        if let formatRequest,
           context.coordinator.lastFormatNonce != formatRequest.nonce,
           textView.lastAppliedFormatNonce != formatRequest.nonce {
            context.coordinator.lastFormatNonce = formatRequest.nonce
            textView.lastAppliedFormatNonce = formatRequest.nonce
            let action = formatRequest.action
            DispatchQueue.main.async { [weak textView] in
                textView?.applyMarkdownAction(action)
            }
        } else if let formatRequest {
            context.coordinator.lastFormatNonce = formatRequest.nonce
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
            textView.scheduleEdit(onTextChange)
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
