import AppKit
import SwiftUI
import LocalStore
import Theme

struct ComposerPlainTextInsertion: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let appendToEnd: Bool

    init(text: String, appendToEnd: Bool = false) {
        self.text = text
        self.appendToEnd = appendToEnd
    }
}

/// Keeps line height and baseline consistent so the composer height and caret stay steady.
private final class ComposerLineLayoutDelegate: NSObject, NSLayoutManagerDelegate {
    let lineHeight: CGFloat
    let lineSpacing: CGFloat
    let baseline: CGFloat

    init(lineHeight: CGFloat, lineSpacing: CGFloat, baseline: CGFloat) {
        self.lineHeight = lineHeight
        self.lineSpacing = lineSpacing
        self.baseline = baseline
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        var changed = false
        if lineFragmentRect.pointee.height < lineHeight {
            lineFragmentRect.pointee.size.height = lineHeight
            changed = true
        }
        if lineFragmentUsedRect.pointee.height < lineHeight {
            lineFragmentUsedRect.pointee.size.height = lineHeight
            changed = true
        }
        if lineFragmentUsedRect.pointee.height <= lineHeight + lineSpacing + 0.5,
           abs(baselineOffset.pointee - baseline) > 0.01 {
            baselineOffset.pointee = baseline
            changed = true
        }
        return changed
    }
}

private extension NSRange {
    func fits(in length: Int) -> Bool {
        location != NSNotFound && location >= 0 && location <= length
            && self.length >= 0 && self.length <= length - location
    }
}

private final class ComposerScrollView: NSScrollView {
    var widthChanged: (() -> Void)?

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
        let oldWidth = contentSize.width
        super.setFrameSize(newSize)
        if contentSize.width != oldWidth { widthChanged?() }
        if changed { invalidateIMEIfComposing() }
    }

    private func invalidateIMEIfComposing() {
        guard let editor = documentView as? ComposerTextView, editor.hasMarkedText() else { return }
        editor.inputContext?.invalidateCharacterCoordinates()
    }
}

enum ComposerTextAttributes {
    static let unorderedBullet = NSAttributedString.Key("asky.composer.unorderedBullet")
}

/// Renders unordered Markdown list markers (`-`, `*`, `+`) as crisp bullets aligned with
/// the 14 pt prose baseline while keeping the underlying text storage pure Markdown.
private final class ComposerLayoutManager: NSLayoutManager {
    var bulletColor: NSColor = .secondaryLabelColor

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard glyphsToShow.length > 0,
              let storage = textStorage,
              let graphics = NSGraphicsContext.current else { return }

        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.length > 0 else { return }

        let context = graphics.cgContext
        let deviceUnit = context.convertToDeviceSpace(CGSize(width: 1, height: 1))
        let scaleX = max(1, abs(deviceUnit.width))
        let scaleY = max(1, abs(deviceUnit.height))
        // Matches ChatListBulletAttachmentCell's optical center above the 14 pt baseline.
        let opticalAboveBaseline: CGFloat = 4.8
        let isFlipped = graphics.isFlipped
        let color = bulletColor

        storage.enumerateAttribute(ComposerTextAttributes.unorderedBullet, in: charRange, options: []) { value, range, _ in
            guard let bullet = value as? ChatListBullet, range.length > 0 else { return }
            let glyphRange = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return }
            let firstGlyph = glyphRange.location
            guard let container = self.textContainer(forGlyphAt: firstGlyph, effectiveRange: nil) else { return }
            let lineRect = self.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
            let glyphLocation = self.location(forGlyphAt: firstGlyph)
            let glyphRect = self.boundingRect(forGlyphRange: glyphRange, in: container)

            let baselineY = origin.y + lineRect.minY + glyphLocation.y
            let rawCenterX = origin.x + glyphRect.midX
            let rawCenterY = isFlipped ? (baselineY - opticalAboveBaseline) : (baselineY + opticalAboveBaseline)
            let centerX = round(rawCenterX * scaleX) / scaleX
            let centerY = round(rawCenterY * scaleY) / scaleY

            context.saveGState()
            switch bullet {
            case .disc:
                let size: CGFloat = 5
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: centerX - size / 2, y: centerY - size / 2, width: size, height: size)).fill()
            case .circle:
                let size: CGFloat = 3.8
                color.setStroke()
                let path = NSBezierPath(ovalIn: NSRect(x: centerX - size / 2, y: centerY - size / 2, width: size, height: size))
                path.lineWidth = 1.2
                path.stroke()
            case .square:
                let size: CGFloat = 4.5
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: centerX - size / 2, y: centerY - size / 2, width: size, height: size), xRadius: 0.6, yRadius: 0.6).fill()
            }
            context.restoreGState()
        }
    }
}

/// TextKit reserves a single, atomic glyph. The hosted chip supplies its interactive content.
private final class ComposerCapabilityCell: NSTextAttachmentCell {
    let capability: MessageCapabilityTag
    let width: CGFloat

    init(_ tag: MessageCapabilityTag) {
        self.capability = tag
        width = ComposerCapabilityTagChip.width(for: tag)
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override func cellSize() -> NSSize { NSSize(width: width + 6, height: 20) }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -5) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
}

/// Track the entire glyph, including the area revealed for the remove button.
final class ComposerCapabilityTagView: NSHostingView<ComposerCapabilityTagChip> {
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        rootView.hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        rootView.hovering = false
    }
}

/// The editor owns the attachment glyphs. The model receives positions relative to plain text.
@MainActor
final class ComposerCapabilityEditor {
    fileprivate weak var editor: ComposerTextView?

    var text: String? { editor?.string }

    var isComposing: Bool { editor?.composing == true }

    @discardableResult
    func accept(_ tag: MessageCapabilityTag, explicitStart: Int? = nil) -> Bool {
        guard let editor, !editor.composing else { return false }
        let text = editor.string
        let selection = editor.selectedRange()
        guard selection.fits(in: text.utf16.count),
              let match = ComposerMentionMatch.detect(in: text, selection: selection, explicitStart: explicitStart)
        else { return false }
        let range = NSRange(match.replacementRange, in: text)
        let alreadyPresent = editor.capabilities.contains { $0.cell.capability.id == tag.id }
        return editor.replaceCapability(in: range, with: alreadyPresent ? nil : tag)
    }
}

private final class ComposerTextView: NSTextView {
    var pasteAttachment: (NSPasteboard) -> Bool = { _ in false }
    var pasteLongText: (String) -> Bool = { _ in false }
    var onCompositionChanged: (() -> Void)?
    private(set) var updatingComposition = false
    var composing: Bool { updatingComposition || hasMarkedText() }
    private var committedHeight: (width: CGFloat, font: NSFont?, height: CGFloat)?
    var onUserInteract: () -> Void = {}
    var onProgrammaticFocus: () -> Void = {}
    var handleMentionKey: (NSEvent) -> Bool = { _ in false }
    var isSingleLine = true
    var isCompact = false
    /// True while a temporary IME spelling overflows the last line without needing more height.
    var holdsCompositionOverflow = false
    var shortcuts = SettingsPreferences()
    var submit: () -> Void = {}
    var focusChanged: (Bool) -> Void = { _ in }
    var placeholderColor: NSColor = .placeholderTextColor {
        didSet {
            if placeholderColor != oldValue {
                placeholderLayoutCache = nil
                if (textStorage?.length ?? 0) == 0 { needsDisplay = true }
            }
        }
    }
    var baseTextColor: NSColor = .labelColor
    var listMarkerColor: NSColor = .secondaryLabelColor
    var linkTextColor: NSColor = .linkColor
    private var cachedListParagraphStyles: [Int: NSParagraphStyle] = [:]
    private var placeholderLayoutCache: (storage: NSTextStorage, layout: NSLayoutManager, container: NSTextContainer, text: String)?
    private var composerLayoutManager: ComposerLayoutManager? { layoutManager as? ComposerLayoutManager }

    static let lineHeight: CGFloat = 22
    static let lineSpacing: CGFloat = 3
    static let verticalInset: CGFloat = 3
    static let minEditorHeight: CGFloat = lineHeight + verticalInset * 2
    static let maxEditorHeight: CGFloat = 200
    static let bodyFont = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let unorderedMarkerFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let orderedMarkerFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium)
    static let maxCaretHeight: CGFloat = ceil(bodyFont.ascender - bodyFont.descender) + 1
    static let lineBaseline: CGFloat = {
        let bodyHeight = bodyFont.ascender - bodyFont.descender
        let yOffset = floor(bodyFont.descender + (bodyHeight - lineHeight) / 2)
        return lineHeight + yOffset
    }()
    static let bodyParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.lineSpacing = lineSpacing
        return style.copy() as! NSParagraphStyle
    }()
    let lineLayoutDelegate = ComposerLineLayoutDelegate(
        lineHeight: lineHeight,
        lineSpacing: lineSpacing,
        baseline: lineBaseline
    )

    private func markerFont(for kind: ComposerListKind) -> NSFont {
        switch kind {
        case .unordered: Self.unorderedMarkerFont
        case .task: Self.bodyFont
        case .ordered: Self.orderedMarkerFont
        }
    }

    private func listParagraphStyle(headIndent: CGFloat) -> NSParagraphStyle {
        let key = max(0, Int(ceil(headIndent)))
        if key == 0 { return Self.bodyParagraphStyle }
        if let cached = cachedListParagraphStyles[key] { return cached }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Self.lineHeight
        style.lineSpacing = Self.lineSpacing
        style.firstLineHeadIndent = 0
        style.headIndent = CGFloat(key)
        let immutable = style.copy() as! NSParagraphStyle
        cachedListParagraphStyles[key] = immutable
        return immutable
    }

    private func listHangingIndent(for line: ComposerListLine, in text: NSString) -> CGFloat {
        let indentWidth: CGFloat
        if line.indentUTF16Length > 0 {
            let indentStr = text.substring(with: NSRange(location: line.lineRange.location, length: line.indentUTF16Length))
            indentWidth = (indentStr as NSString).size(withAttributes: [.font: Self.bodyFont]).width
        } else {
            indentWidth = 0
        }
        let markerStr = text.substring(with: line.markerRange)
        let markerWidth = (markerStr as NSString).size(withAttributes: [.font: markerFont(for: line.kind)]).width
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: Self.bodyFont]).width
        return ceil(indentWidth + markerWidth + spaceWidth)
    }

    private func paragraphStyleForCurrentSelection() -> NSParagraphStyle {
        guard let text = textStorage?.string, !text.isEmpty else { return Self.bodyParagraphStyle }
        let location = selectedRange().location
        guard location != NSNotFound,
              let line = ComposerListEditing.listLine(at: location, in: text) else {
            return Self.bodyParagraphStyle
        }
        return listParagraphStyle(headIndent: listHangingIndent(for: line, in: text as NSString))
    }

    func baseAttributes(paragraphStyle: NSParagraphStyle = bodyParagraphStyle) -> [NSAttributedString.Key: Any] {
        [
            .font: Self.bodyFont,
            .foregroundColor: baseTextColor,
            .paragraphStyle: paragraphStyle
        ]
    }

    func updateTypingAttributes() {
        let paragraphStyle = paragraphStyleForCurrentSelection()
        let expected = baseAttributes(paragraphStyle: paragraphStyle)
        if (typingAttributes[.font] as? NSFont) == Self.bodyFont,
           (typingAttributes[.foregroundColor] as? NSColor) == baseTextColor,
           (typingAttributes[.paragraphStyle] as? NSParagraphStyle) == paragraphStyle,
           typingAttributes.count == expected.count {
            return
        }
        typingAttributes = expected
    }

    func applyThemeColors(text: NSColor, placeholder: NSColor, listMarker: NSColor, link: NSColor) {
        baseTextColor = text
        placeholderColor = placeholder
        listMarkerColor = listMarker
        linkTextColor = link
        insertionPointColor = text
        composerLayoutManager?.bulletColor = listMarker
        if !hasMarkedText() {
            normalizeTextAttributesIfNeeded()
            updateTypingAttributes()
        }
        needsDisplay = true
    }

    func naturalContentHeight() -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return Self.minEditorHeight }
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height + textContainerInset.height * 2)
    }

    func containsNewline() -> Bool {
        guard let text = textStorage?.string else { return false }
        return text.contains("\n") || text.contains("\r")
    }

    func singleLineContentWidth() -> CGFloat {
        guard let storage = textStorage, storage.length > 0 else { return 0 }
        let rect = storage.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: Self.lineHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(rect.width)
    }

    // The viewport animates from the narrow inline field to the full row. Use the
    // destination width throughout so temporary wraps never add a blank line.
    func layoutForExpandedWidth(_ width: CGFloat, in scroll: NSScrollView) {
        guard let container = textContainer else { return }
        let scrollerWidth = max(0, scroll.bounds.width - scroll.contentSize.width)
        let textWidth = max(1, width - scrollerWidth - 2 * textContainerInset.width)
        if container.widthTracksTextView { container.widthTracksTextView = false }
        if abs(container.containerSize.width - textWidth) > 0.5 {
            container.containerSize.width = textWidth
        }
    }

    var validMarkedRange: NSRange? {
        guard hasMarkedText(), let storage = textStorage else { return nil }
        let marked = markedRange()
        guard marked.length > 0, marked.fits(in: storage.length) else { return nil }
        return marked
    }

    // Keep the toolbar and text inset fixed while an IME spelling temporarily
    // overflows. If the spelling itself cannot fit, let it wrap normally.
    func fitSingleLineComposition(width: CGFloat, hasNewline: Bool, in scroll: NSScrollView) -> Bool {
        let viewport = scroll.contentSize.width
        guard viewport > 0 else { return false }
        let insets = textContainerInset.width * 2
        var keepInline = isSingleLine && !isCompact && !hasNewline && validMarkedRange != nil
        if keepInline, width + insets > viewport, let storage = textStorage, let marked = validMarkedRange {
            keepInline = ceil(storage.attributedSubstring(from: marked).size().width) + insets <= viewport
        }
        let targetWidth = keepInline ? max(viewport, width + insets) : viewport
        if abs(frame.width - targetWidth) > 0.5 {
            setFrameSize(NSSize(width: targetWidth, height: max(Self.minEditorHeight, frame.height)))
        }
        if keepInline, targetWidth > viewport, let layout = layoutManager, let container = textContainer,
           let marked = validMarkedRange {
            let glyphs = layout.glyphRange(forCharacterRange: marked, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let offset = max(0, ceil(rect.maxX + insets - viewport))
            scroll.contentView.scroll(to: NSPoint(x: offset, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return keepInline
    }

    /// Height the committed text needs while an IME spelling is still in flight.
    func committedContentHeight() -> CGFloat {
        guard let storage = textStorage, let container = textContainer, let marked = validMarkedRange else {
            return naturalContentHeight()
        }
        let width = container.containerSize.width
        if let committedHeight, committedHeight.width == width, committedHeight.font == font {
            return committedHeight.height
        }
        // A resize or a replaced selection needs one fresh measurement, independent of the spelling.
        let committed = NSTextStorage(attributedString: storage)
        committed.deleteCharacters(in: marked)
        let layout = NSLayoutManager()
        layout.delegate = lineLayoutDelegate
        let measuring = NSTextContainer(size: container.containerSize)
        measuring.lineFragmentPadding = container.lineFragmentPadding
        committed.addLayoutManager(layout)
        layout.addTextContainer(measuring)
        layout.ensureLayout(for: measuring)
        let height = ceil(layout.usedRect(for: measuring).height + textContainerInset.height * 2)
        committedHeight = (width, font, height)
        return height
    }

    // The expanded composer wraps, so a spelling at the end of a full line would grow it and
    // shrink it back on commit. A spelling that still fits one line only overflows temporarily.
    func compositionFitsOneLine() -> Bool {
        guard let storage = textStorage, let container = textContainer, let range = validMarkedRange else { return false }
        return ceil(storage.attributedSubstring(from: range).size().width) <= container.containerSize.width
    }

    func pinScrollToTop() {
        guard let scroll = enclosingScrollView else { return }
        if scroll.contentView.bounds.origin != .zero {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        if isSingleLine && hasMarkedText() { return false }
        if isCompact || isSingleLine || naturalContentHeight() <= Self.maxEditorHeight {
            // A held composition keeps its overflow inside the unchanged composer, so the
            // spelling has to scroll into view instead of pinning back to the top.
            if !holdsCompositionOverflow {
                pinScrollToTop()
                return false
            }
        }
        return super.scrollToVisible(rect)
    }

    private func clampedCaretRect(_ rect: NSRect) -> NSRect {
        guard rect.height > Self.maxCaretHeight else { return rect }
        let effectiveLineHeight = min(rect.height, Self.lineHeight)
        let delta = floor((effectiveLineHeight - Self.maxCaretHeight) / 2)
        return NSRect(x: rect.origin.x, y: rect.origin.y + delta,
                      width: rect.width, height: Self.maxCaretHeight)
    }

    private func clampInsertionIndicators(in view: NSView) {
        for subview in view.subviews {
            if subview is NSTextInsertionIndicator {
                let clamped = clampedCaretRect(subview.frame)
                if clamped != subview.frame {
                    subview.frame = clamped
                }
            } else if !subview.subviews.isEmpty {
                clampInsertionIndicators(in: subview)
            }
        }
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        clampInsertionIndicators(in: self)
    }

    private var chipViews: [ObjectIdentifier: ComposerCapabilityTagView] = [:]
    var capabilities: [(cell: ComposerCapabilityCell, range: NSRange)] {
        guard let storage = textStorage, storage.containsAttachments else { return [] }
        var result: [(ComposerCapabilityCell, NSRange)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? ComposerCapabilityCell {
                result.append((cell, range))
            }
        }
        return result
    }

    private func token(_ tag: MessageCapabilityTag) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ComposerCapabilityCell(tag)
        let token = NSMutableAttributedString(attachment: attachment)
        token.addAttributes(baseAttributes(), range: NSRange(location: 0, length: token.length))
        return token
    }

    @discardableResult
    func replaceCapability(in range: NSRange, with tag: MessageCapabilityTag?) -> Bool {
        guard !composing, let storage = textStorage, range.fits(in: storage.length) else { return false }
        let replacement = tag.map(token) ?? NSAttributedString(string: "")
        guard shouldChangeText(in: range, replacementString: replacement.string),
              range.fits(in: storage.length) else { return false }
        storage.replaceCharacters(in: range, with: replacement)
        let caret = min(range.location + replacement.length, (string as NSString).length)
        setSelectedRange(NSRange(location: caret, length: 0))
        didChangeText()
        scrollRangeToVisible(selectedRange())
        window?.makeFirstResponder(self)
        return true
    }

    private var chipEntries: [(cell: ComposerCapabilityCell, range: NSRange)] = []

    private func syncCapabilityChips() {
        guard !chipViews.isEmpty || textStorage?.containsAttachments == true else { return }
        chipEntries = capabilities
        let ids = Set(chipEntries.map { ObjectIdentifier($0.cell) })
        for (id, view) in chipViews where !ids.contains(id) {
            view.removeFromSuperview()
            chipViews[id] = nil
        }
        for (cell, _) in chipEntries where chipViews[ObjectIdentifier(cell)] == nil {
            let chip = ComposerCapabilityTagChip(tag: cell.capability) { [weak self, weak cell] in
                guard let self, let entry = self.capabilities.first(where: { $0.cell === cell }) else { return }
                self.replaceCapability(in: entry.range, with: nil)
            }
            let view = ComposerCapabilityTagView(rootView: chip)
            view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                               owner: view, userInfo: nil))
            view.setAccessibilityIdentifier("composer-capability-tag")
            chipViews[ObjectIdentifier(cell)] = view
            addSubview(view)
        }
        needsLayout = true
    }

    private func layoutCapabilityChips() {
        guard !chipEntries.isEmpty, let layoutManager, let storage = textStorage else { return }
        for (cell, range) in chipEntries {
            guard let view = chipViews[ObjectIdentifier(cell)], range.length > 0,
                  range.fits(in: storage.length) else { continue }
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            guard glyph < layoutManager.numberOfGlyphs else { continue }
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = layoutManager.location(forGlyphAt: glyph)
            let target = NSRect(x: round(textContainerOrigin.x + line.minX + point.x + 2),
                                y: round(textContainerOrigin.y + line.minY),
                                width: cell.width, height: ComposerCapabilityTagChip.height)
            if view.frame != target { view.frame = target }
        }
    }

    override func layout() {
        super.layout()
        layoutCapabilityChips()
        clampInsertionIndicators(in: self)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        super.drawInsertionPoint(in: clampedCaretRect(rect), color: color, turnedOn: flag)
    }

    func resetDraft(tags: [MessageCapabilityTag]) {
        guard let storage = textStorage else { return }
        committedHeight = nil
        if hasMarkedText() {
            updatingComposition = true
            super.unmarkText()
            updatingComposition = false
        }
        undoManager?.removeAllActions()
        let initial = NSMutableAttributedString()
        for tag in tags { initial.append(token(tag)) }
        storage.setAttributedString(initial)
        syncCapabilityChips()
        setSelectedRange(NSRange(location: initial.length, length: 0))
        needsLayout = true
        updateTypingAttributes()
        pinScrollToTop()
        needsDisplay = true
    }

    // TextKit can notify the delegate before the marked range has settled. Publish once
    // after the outermost IME operation, including unmarkText without a textDidChange.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !updatingComposition else {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        onUserInteract()
        if !hasMarkedText() {
            let replaced = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
            committedHeight = nil
            if !isSingleLine, replaced.length == 0, let container = textContainer {
                committedHeight = (container.containerSize.width, font, naturalContentHeight())
            }
        } else if replacementRange.location != NSNotFound, replacementRange != validMarkedRange {
            committedHeight = nil
        }
        updatingComposition = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        finishCompositionUpdate()
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard hasMarkedText(), !updatingComposition else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        updatingComposition = true
        committedHeight = nil
        super.insertText(insertString, replacementRange: replacementRange)
        finishCompositionUpdate()
    }

    override func unmarkText() {
        guard hasMarkedText(), !updatingComposition else {
            super.unmarkText()
            return
        }
        updatingComposition = true
        super.unmarkText()
        finishCompositionUpdate()
    }

    private func finishCompositionUpdate() {
        updatingComposition = false
        if !hasMarkedText() {
            committedHeight = nil
            normalizeTextAttributesIfNeeded()
            updateTypingAttributes()
        }
        syncCapabilityChips()
        onCompositionChanged?()
        if (textStorage?.length ?? 0) == 0 { needsDisplay = true }
    }

    override func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = super.firstRect(forCharacterRange: aRange, actualRange: actualRange)
        if rect.height > 0 { return rect }
        return fallbackFirstRect(forCharacterRange: aRange, actualRange: actualRange) ?? rect
    }

    private func fallbackFirstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer?) -> NSRect? {
        guard aRange.location != NSNotFound,
              let storage = textStorage,
              let layout = layoutManager,
              let container = textContainer,
              let window else { return nil }
        layout.ensureLayout(for: container)
        let length = storage.length
        let loc = min(aRange.location, length)
        let len = min(aRange.length, max(0, length - loc))

        var localRect: NSRect
        if len > 0 {
            let glyphRange = layout.glyphRange(forCharacterRange: NSRange(location: loc, length: len), actualCharacterRange: nil)
            if glyphRange.length > 0, glyphRange.location < layout.numberOfGlyphs {
                var lineGlyphRange = NSRange()
                _ = layout.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: &lineGlyphRange)
                let firstLineGlyphs = NSIntersectionRange(glyphRange, lineGlyphRange)
                let targetGlyphs = firstLineGlyphs.length > 0
                    ? firstLineGlyphs
                    : NSRange(location: glyphRange.location, length: 1)
                localRect = layout.boundingRect(forGlyphRange: targetGlyphs, in: container)
                if let actualRange {
                    actualRange.pointee = layout.characterRange(forGlyphRange: targetGlyphs, actualGlyphRange: nil)
                }
            } else {
                localRect = caretContainerRect(at: loc, length: length, layout: layout, container: container)
                if let actualRange { actualRange.pointee = NSRange(location: loc, length: 0) }
            }
        } else {
            localRect = caretContainerRect(at: loc, length: length, layout: layout, container: container)
            if let actualRange { actualRange.pointee = NSRange(location: loc, length: 0) }
        }

        if localRect.height <= 0 {
            localRect.size.height = Self.lineHeight
        }
        localRect.origin.x += textContainerOrigin.x
        localRect.origin.y += textContainerOrigin.y
        let windowRect = convert(localRect, to: nil)
        return window.convertToScreen(windowRect)
    }

    private func caretContainerRect(
        at loc: Int,
        length: Int,
        layout: NSLayoutManager,
        container: NSTextContainer
    ) -> NSRect {
        if length == 0 {
            return NSRect(x: 0, y: 0, width: 0, height: Self.lineHeight)
        }
        if loc == length, layout.extraLineFragmentRect.height > 0 {
            return NSRect(
                x: layout.extraLineFragmentUsedRect.minX,
                y: layout.extraLineFragmentRect.minY,
                width: 0,
                height: layout.extraLineFragmentRect.height
            )
        }
        if loc < length {
            let glyphIndex = layout.glyphIndexForCharacter(at: loc)
            guard glyphIndex < layout.numberOfGlyphs else { return .zero }
            let lineRect = layout.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let glyphLoc = layout.location(forGlyphAt: glyphIndex)
            return NSRect(
                x: lineRect.minX + glyphLoc.x,
                y: lineRect.minY,
                width: 0,
                height: max(lineRect.height, Self.lineHeight)
            )
        }
        let glyphIndex = layout.glyphIndexForCharacter(at: length - 1)
        guard glyphIndex < layout.numberOfGlyphs else { return .zero }
        let glyphRect = layout.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        return NSRect(
            x: glyphRect.maxX,
            y: glyphRect.minY,
            width: 0,
            height: max(glyphRect.height, Self.lineHeight)
        )
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        onUserInteract()
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard (textStorage?.length ?? 0) == 0, !hasMarkedText(), let textContainer else { return }
        let placeholderText = NSLocalizedString("输入你的任务", comment: "")
        let layout: NSLayoutManager
        let container: NSTextContainer
        if let cached = placeholderLayoutCache, cached.text == placeholderText {
            layout = cached.layout
            container = cached.container
            if container.containerSize != textContainer.containerSize {
                container.containerSize = textContainer.containerSize
            }
            if container.lineFragmentPadding != textContainer.lineFragmentPadding {
                container.lineFragmentPadding = textContainer.lineFragmentPadding
            }
        } else {
            let storage = NSTextStorage(string: placeholderText, attributes: [
                .font: Self.bodyFont, .foregroundColor: placeholderColor, .paragraphStyle: Self.bodyParagraphStyle
            ])
            let newLayout = NSLayoutManager()
            newLayout.delegate = lineLayoutDelegate
            let newContainer = NSTextContainer(containerSize: textContainer.containerSize)
            newContainer.lineFragmentPadding = textContainer.lineFragmentPadding
            storage.addLayoutManager(newLayout)
            newLayout.addTextContainer(newContainer)
            placeholderLayoutCache = (storage, newLayout, newContainer, placeholderText)
            layout = newLayout
            container = newContainer
        }
        let glyphs = layout.glyphRange(for: container)
        layout.drawGlyphs(forGlyphRange: glyphs, at: textContainerOrigin)
    }

    override func didChangeText() {
        super.didChangeText()
        guard !updatingComposition else { return }
        committedHeight = nil
        syncCapabilityChips()
        if !hasMarkedText() {
            normalizeTextAttributesIfNeeded()
            updateTypingAttributes()
        }
        if (textStorage?.length ?? 0) == 0 {
            needsDisplay = true
        }
    }

    private func normalizeTextAttributesIfNeeded() {
        guard let storage = textStorage, storage.length > 0 else { return }
        let text = storage.string
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: storage.length)
        let documentLines = ComposerListEditing.parseDocumentLines(in: text)
        let hasListLines = documentLines.contains { $0.list != nil }
        let linkMatches = ComposerLinkParsing.parseLinks(in: text, lines: documentLines)

        if !hasListLines && linkMatches.isEmpty {
            let expectedFont = Self.bodyFont
            let expectedColor = baseTextColor
            let expectedParagraph = Self.bodyParagraphStyle
            var rangesToFix: [NSRange] = []
            storage.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
                let fontOK = (attrs[.font] as? NSFont) == expectedFont
                let colorOK = (attrs[.foregroundColor] as? NSColor) == expectedColor
                let paraOK = (attrs[.paragraphStyle] as? NSParagraphStyle) == expectedParagraph
                let underlineOK = (attrs[.underlineStyle] as? Int ?? 0) == 0
                let bulletOK = attrs[ComposerTextAttributes.unorderedBullet] == nil
                if !fontOK || !colorOK || !paraOK || !underlineOK || !bulletOK {
                    rangesToFix.append(range)
                }
            }
            guard !rangesToFix.isEmpty else { return }
            let base = baseAttributes()
            storage.beginEditing()
            for range in rangesToFix {
                storage.addAttributes(base, range: range)
                storage.removeAttribute(.underlineStyle, range: range)
                storage.removeAttribute(ComposerTextAttributes.unorderedBullet, range: range)
            }
            storage.endEditing()
            needsDisplay = true
            return
        }

        struct ExpectedRun {
            let range: NSRange
            let font: NSFont
            let color: NSColor
            let paragraph: NSParagraphStyle
            let underline: Bool
            let bullet: ChatListBullet?
        }

        var expectedRuns: [ExpectedRun] = []
        var linkIndex = 0

        func appendPlainRun(from start: Int, to end: Int, paragraph: NSParagraphStyle) {
            guard end > start else { return }
            expectedRuns.append(ExpectedRun(
                range: NSRange(location: start, length: end - start),
                font: Self.bodyFont,
                color: baseTextColor,
                paragraph: paragraph,
                underline: false,
                bullet: nil
            ))
        }

        for docLine in documentLines where docLine.fullRange.length > 0 {
            let paraRange = docLine.fullRange
            let paraEnd = NSMaxRange(paraRange)
            let paraStyle: NSParagraphStyle
            if let list = docLine.list {
                paraStyle = listParagraphStyle(headIndent: listHangingIndent(for: list, in: nsText))
            } else {
                paraStyle = Self.bodyParagraphStyle
            }

            var cursor = paraRange.location
            if let list = docLine.list {
                let markerStart = list.markerRange.location
                let markerEnd = NSMaxRange(list.markerRange)
                appendPlainRun(from: cursor, to: markerStart, paragraph: paraStyle)

                if list.markerRange.length > 0 {
                    if case .unordered = list.kind {
                        let level = (list.indentWidth / 2) + 1
                        expectedRuns.append(ExpectedRun(
                            range: list.markerRange,
                            font: markerFont(for: list.kind),
                            color: .clear,
                            paragraph: paraStyle,
                            underline: false,
                            bullet: ChatListBullet.forLevel(level)
                        ))
                    } else {
                        expectedRuns.append(ExpectedRun(
                            range: list.markerRange,
                            font: markerFont(for: list.kind),
                            color: listMarkerColor,
                            paragraph: paraStyle,
                            underline: false,
                            bullet: nil
                        ))
                    }
                }
                cursor = markerEnd
            }

            while linkIndex < linkMatches.count && linkMatches[linkIndex].range.location < paraEnd {
                let match = linkMatches[linkIndex]
                linkIndex += 1
                let matchStart = match.range.location
                let matchEnd = NSMaxRange(match.range)
                guard matchStart >= cursor && matchEnd <= paraEnd else { continue }

                appendPlainRun(from: cursor, to: matchStart, paragraph: paraStyle)
                switch match.kind {
                case .bareURL:
                    expectedRuns.append(ExpectedRun(
                        range: match.range,
                        font: Self.bodyFont,
                        color: linkTextColor,
                        paragraph: paraStyle,
                        underline: true,
                        bullet: nil
                    ))
                case .markdown(let labelRange, let urlRange):
                    if labelRange.location > matchStart {
                        expectedRuns.append(ExpectedRun(
                            range: NSRange(location: matchStart, length: labelRange.location - matchStart),
                            font: Self.bodyFont,
                            color: listMarkerColor,
                            paragraph: paraStyle,
                            underline: false,
                            bullet: nil
                        ))
                    }
                    if labelRange.length > 0 {
                        expectedRuns.append(ExpectedRun(
                            range: labelRange,
                            font: Self.bodyFont,
                            color: linkTextColor,
                            paragraph: paraStyle,
                            underline: true,
                            bullet: nil
                        ))
                    }
                    let labelEnd = NSMaxRange(labelRange)
                    if urlRange.location > labelEnd {
                        expectedRuns.append(ExpectedRun(
                            range: NSRange(location: labelEnd, length: urlRange.location - labelEnd),
                            font: Self.bodyFont,
                            color: listMarkerColor,
                            paragraph: paraStyle,
                            underline: false,
                            bullet: nil
                        ))
                    }
                    if urlRange.length > 0 {
                        expectedRuns.append(ExpectedRun(
                            range: urlRange,
                            font: Self.bodyFont,
                            color: linkTextColor,
                            paragraph: paraStyle,
                            underline: false,
                            bullet: nil
                        ))
                    }
                    let urlEnd = NSMaxRange(urlRange)
                    if matchEnd > urlEnd {
                        expectedRuns.append(ExpectedRun(
                            range: NSRange(location: urlEnd, length: matchEnd - urlEnd),
                            font: Self.bodyFont,
                            color: listMarkerColor,
                            paragraph: paraStyle,
                            underline: false,
                            bullet: nil
                        ))
                    }
                }
                cursor = matchEnd
            }

            appendPlainRun(from: cursor, to: paraEnd, paragraph: paraStyle)
        }

        var runsToFix: [ExpectedRun] = []
        for run in expectedRuns where run.range.length > 0 {
            var needsUpdate = false
            let expectedUnderline = run.underline ? NSUnderlineStyle.single.rawValue : 0
            storage.enumerateAttributes(in: run.range, options: []) { attrs, _, stop in
                let fontOK = (attrs[.font] as? NSFont) == run.font
                let colorOK = (attrs[.foregroundColor] as? NSColor) == run.color
                let paraOK = (attrs[.paragraphStyle] as? NSParagraphStyle) == run.paragraph
                let underlineOK = (attrs[.underlineStyle] as? Int ?? 0) == expectedUnderline
                let bulletOK = (attrs[ComposerTextAttributes.unorderedBullet] as? ChatListBullet) == run.bullet
                if !fontOK || !colorOK || !paraOK || !underlineOK || !bulletOK {
                    needsUpdate = true
                    stop.pointee = true
                }
            }
            if needsUpdate {
                runsToFix.append(run)
            }
        }
        guard !runsToFix.isEmpty else { return }

        storage.beginEditing()
        for run in runsToFix {
            storage.addAttributes([
                .font: run.font,
                .foregroundColor: run.color,
                .paragraphStyle: run.paragraph
            ], range: run.range)
            if run.underline {
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: run.range)
            } else {
                storage.removeAttribute(.underlineStyle, range: run.range)
            }
            if let bullet = run.bullet {
                storage.addAttribute(ComposerTextAttributes.unorderedBullet, value: bullet, range: run.range)
            } else {
                storage.removeAttribute(ComposerTextAttributes.unorderedBullet, range: run.range)
            }
        }
        storage.endEditing()
        needsDisplay = true
    }

    @discardableResult
    private func applyListEdit(_ edit: ComposerListEdit) -> Bool {
        guard let storage = textStorage else { return false }
        if edit.replaceRange.length == 0 && edit.replacement.isEmpty {
            let clamped = NSIntersectionRange(edit.selectedRange, NSRange(location: 0, length: storage.length))
            if selectedRange() != clamped { setSelectedRange(clamped); updateTypingAttributes() }
            return true
        }
        guard edit.replaceRange.fits(in: storage.length),
              shouldChangeText(in: edit.replaceRange, replacementString: edit.replacement),
              edit.replaceRange.fits(in: storage.length) else { return false }
        storage.replaceCharacters(in: edit.replaceRange,
                                  with: NSAttributedString(string: edit.replacement, attributes: baseAttributes()))
        didChangeText()
        let clamped = NSIntersectionRange(edit.selectedRange, NSRange(location: 0, length: storage.length))
        setSelectedRange(clamped); updateTypingAttributes(); scrollRangeToVisible(clamped)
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let agentWindow = window as? AgentWindow {
            agentWindow.registerComposerTextView(self) { [weak self] in
                self?.onProgrammaticFocus()
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            updateTypingAttributes()
            focusChanged(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged(false) }
        return accepted
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !hasMarkedText(), shortcuts.shortcut(.send).matches(event) {
            if handleMentionKey(event) { return true }
            submit(); return true
        }
        if !hasMarkedText(), shortcuts.shortcut(.newline).matches(event) {
            onUserInteract()
            insertNewlineIgnoringFieldEditor(nil); return true
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            paste(nil)
            return true
        }
        if mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "v" {
            pasteAsPlainText(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        onUserInteract()
        if !hasMarkedText(), handleMentionKey(event) { return }
        if !hasMarkedText(), shortcuts.shortcut(.send).matches(event) { submit(); return }
        if !hasMarkedText(), shortcuts.shortcut(.newline).matches(event) {
            insertNewlineIgnoringFieldEditor(nil); return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            paste(nil)
        } else if mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "v" {
            pasteAsPlainText(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)) { return true }
        return super.validateUserInterfaceItem(item)
    }

    // Prefer attachments over the path or text representation offered by the same drag.
    private static let attachmentTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        Self.attachmentTypes + super.acceptableDragTypes
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        Self.attachmentTypes + super.readablePasteboardTypes
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if pasteAttachment(pasteboard) { return true }
        return super.readSelection(from: pasteboard, type: type)
    }

    override func paste(_ sender: Any?) {
        onUserInteract()
        if pasteAttachment(.general) { return }
        guard let string = NSPasteboard.general.string(forType: .string), !string.isEmpty else { return }
        if pasteLongText(string) { return }
        insertPlainString(string)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        onUserInteract()
        guard let string = NSPasteboard.general.string(forType: .string), !string.isEmpty else { return }
        if pasteLongText(string) { return }
        insertPlainString(string)
    }

    /// Appends incoming context without replacing a user's selection or marked text.
    func appendPlainString(_ text: String) {
        guard !text.isEmpty, !composing, let storage = textStorage else { return }
        let separator = string.isEmpty || string.hasSuffix("\n\n") ? "" : (string.hasSuffix("\n") ? "\n" : "\n\n")
        setSelectedRange(NSRange(location: storage.length, length: 0))
        insertPlainString(separator + text)
    }

    func insertPlainString(_ string: String) {
        if hasMarkedText() { unmarkText() }
        let range = selectedRange()
        if let storage = textStorage, range.fits(in: storage.length),
           shouldChangeText(in: range, replacementString: string), range.fits(in: storage.length) {
            storage.replaceCharacters(in: range, with: NSAttributedString(string: string, attributes: baseAttributes()))
            didChangeText()
            let caret = min(range.location + (string as NSString).length, storage.length)
            setSelectedRange(NSRange(location: caret, length: 0))
            updateTypingAttributes()
        }
    }
}

struct ComposerTextEditor: NSViewRepresentable {
    @Binding var height: CGFloat
    @Binding var isFocused: Bool
    var isSingleLine = true
    var isCompact = false
    var expandedWidth: CGFloat?
    var resetRevision: Int
    var focusRevision: Int = 0
    var capabilityEditor: ComposerCapabilityEditor?
    var capabilityTags: [MessageCapabilityTag] = []
    var onCapabilityTagsChanged: ([MessageCapabilityTag]) -> Void = { _ in }
    var pendingTextInsertions: [ComposerPlainTextInsertion] = []
    var consumeTextInsertions: ([UUID]) -> Void = { _ in }
    var onTextChanged: (String) -> Void
    var onSelectionChanged: (NSRange) -> Void = { _ in }
    var onMarkedTextChanged: (Bool) -> Void = { _ in }
    var onLayoutMetricsChanged: (CGFloat, Bool) -> Void = { _, _ in }
    var onUserInteract: () -> Void = {}
    var onProgrammaticFocus: () -> Void = {}
    var handleMentionKey: (NSEvent) -> Bool = { _ in false }
    var pasteAttachment: (NSPasteboard) -> Bool
    var pasteLongText: (String) -> Bool
    var submit: () -> Void
    var shortcuts = SettingsPreferences()
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ComposerScrollView()
        let storage = NSTextStorage()
        let layout = ComposerLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)

        let editor = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 0, height: ComposerTextView.minEditorHeight),
                                      textContainer: container)
        layout.delegate = editor.lineLayoutDelegate
        editor.isRichText = false
        editor.allowsUndo = true
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.font = ComposerTextView.bodyFont
        editor.defaultParagraphStyle = ComposerTextView.bodyParagraphStyle
        editor.updateTypingAttributes()
        editor.textContainerInset = NSSize(width: 8, height: ComposerTextView.verticalInset)
        editor.minSize = NSSize(width: 0, height: ComposerTextView.minEditorHeight)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.delegate = context.coordinator
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in
            coordinator?.pendingResign = !focused
            DispatchQueue.main.async {
                coordinator?.parent.isFocused = focused
                if !focused { coordinator?.pendingResign = false }
            }
        }
        editor.onCompositionChanged = { [weak coordinator = context.coordinator] in
            coordinator?.compositionChanged()
        }
        scroll.widthChanged = { [weak coordinator = context.coordinator] in
            DispatchQueue.main.async { coordinator?.updateHeightIfNeeded() }
        }
        editor.setAccessibilityLabel(NSLocalizedString("消息输入", comment: ""))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = editor
        scroll.installAskyScrollIndicator(axes: .vertical)
        context.coordinator.editor = editor
        capabilityEditor?.editor = editor
        if resetRevision == 0, !capabilityTags.isEmpty { editor.resetDraft(tags: capabilityTags) }
        DispatchQueue.main.async { [weak editor] in
            guard let editor, let window = editor.window, !(window is AgentWindow) else { return }
            window.makeFirstResponder(editor)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ComposerTextView else { return }
        context.coordinator.parent = self
        editor.pasteAttachment = pasteAttachment
        editor.pasteLongText = pasteLongText
        editor.onUserInteract = onUserInteract
        editor.onProgrammaticFocus = onProgrammaticFocus
        editor.handleMentionKey = handleMentionKey
        editor.isSingleLine = isSingleLine
        editor.isCompact = isCompact
        editor.shortcuts = shortcuts
        editor.submit = submit

        if context.coordinator.lastColorScheme != colorScheme {
            context.coordinator.lastColorScheme = colorScheme
            editor.applyThemeColors(
                text: ThemeColor.kText.nsColor(for: colorScheme),
                placeholder: ThemeColor.kTextSubtlest.nsColor(for: colorScheme),
                listMarker: ThemeColor.kTextSubtle.nsColor(for: colorScheme),
                link: ThemeColor.kTextLink.nsColor(for: colorScheme)
            )
            editor.selectedTextAttributes = ChatTextSelection.attributes(for: colorScheme)
        }

        if context.coordinator.lastResetRevision != resetRevision {
            context.coordinator.lastResetRevision = resetRevision
            editor.resetDraft(tags: capabilityTags)
            context.coordinator.syncMarkedTextState(false)
        }
        context.coordinator.scheduleInsertions()

        if context.coordinator.lastFocusRevision != focusRevision {
            context.coordinator.lastFocusRevision = focusRevision
            context.coordinator.pendingResign = false
            if let window = editor.window, window.firstResponder !== editor {
                window.makeFirstResponder(editor)
            }
        } else if isFocused, !context.coordinator.pendingResign, editor.window?.firstResponder !== editor {
            editor.window?.makeFirstResponder(editor)
        }
        context.coordinator.updateHeightIfNeeded()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextEditor
        fileprivate weak var editor: ComposerTextView?
        var lastResetRevision = 0
        var lastFocusRevision = 0
        var lastColorScheme: ColorScheme?
        var lastMarkedText = false
        var lastSingleLineWidth: CGFloat = -1
        var lastHasNewline = false
        var lastNeedsScroll = false
        private var pendingHeight: CGFloat?
        var pendingResign = false
        private var appliedInsertionIDs: Set<UUID> = []
        private var insertionScheduled = false
        private struct LayoutInputs: Equatable {
            let viewport: CGFloat
            let expandedWidth: CGFloat?
            let singleLine: Bool
            let compact: Bool
            let resetRevision: Int
        }
        private var lastLayout: LayoutInputs?

        init(_ parent: ComposerTextEditor) { self.parent = parent }

        func scheduleInsertions() {
            guard !insertionScheduled else { return }
            guard !parent.pendingTextInsertions.isEmpty else {
                appliedInsertionIDs.removeAll()
                return
            }
            insertionScheduled = true
            // Read the latest queue after SwiftUI finishes updating. A reset may have
            // replaced or removed pending insertions before this block runs.
            DispatchQueue.main.async { [weak self] in
                guard let self, let editor else { return }
                insertionScheduled = false
                guard !editor.composing else { return }
                let pending = parent.pendingTextInsertions.filter { appliedInsertionIDs.insert($0.id).inserted }
                guard !pending.isEmpty else { return }
                for insertion in pending {
                    if insertion.appendToEnd {
                        editor.appendPlainString(insertion.text)
                    } else {
                        editor.insertPlainString(insertion.text)
                    }
                }
                parent.consumeTextInsertions(pending.map(\.id))
            }
        }

        func compositionChanged() {
            guard let editor else { return }
            syncText()
            if !editor.composing {
                parent.onSelectionChanged(editor.selectedRange())
                scheduleInsertions()
            }
        }

        func syncMarkedTextState(_ composing: Bool) {
            guard lastMarkedText != composing else { return }
            lastMarkedText = composing
            DispatchQueue.main.async { [weak self] in
                self?.parent.onMarkedTextChanged(composing)
            }
        }

        private func syncLayoutMetrics(for editor: ComposerTextView, in scroll: NSScrollView) {
            let hasNewline = editor.containsNewline()
            let width = !parent.isSingleLine && hasNewline ? 0 : editor.singleLineContentWidth()
            if !parent.isSingleLine, let expandedWidth = parent.expandedWidth {
                editor.layoutForExpandedWidth(expandedWidth, in: scroll)
            } else {
                if let container = editor.textContainer, !container.widthTracksTextView {
                    container.widthTracksTextView = true
                }
                if editor.fitSingleLineComposition(width: width, hasNewline: hasNewline, in: scroll) { return }
            }
            guard abs(width - lastSingleLineWidth) > 0.5 || hasNewline != lastHasNewline else { return }
            lastSingleLineWidth = width
            lastHasNewline = hasNewline
            DispatchQueue.main.async { [weak self] in
                self?.parent.onLayoutMetricsChanged(width, hasNewline)
            }
        }

        func textDidChange(_ notification: Notification) {
            syncText()
        }

        private func syncText() {
            guard let editor, !editor.updatingComposition else { return }
            syncMarkedTextState(editor.hasMarkedText())
            updateHeightIfNeeded(textChanged: true)
            guard !editor.hasMarkedText() else { return }
            let entries = editor.capabilities
            var removedLength = 0
            let tags = entries.map { entry in
                var tag = entry.cell.capability
                tag.utf16Offset = entry.range.location - removedLength
                removedLength += entry.range.length
                return tag
            }
            if tags != parent.capabilityTags {
                // Another edit can arrive before SwiftUI refreshes the representable.
                parent.capabilityTags = tags
                parent.onCapabilityTagsChanged(tags)
            }
            if entries.isEmpty {
                parent.onTextChanged(editor.string)
            } else {
                let plain = NSMutableString(string: editor.string)
                for entry in entries.reversed() { plain.deleteCharacters(in: entry.range) }
                parent.onTextChanged(plain as String)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor, !editor.composing else { return }
            editor.updateTypingAttributes()
            // Programmatic insertions can change the selection during updateNSView.
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let editor, !editor.composing else { return }
                self?.parent.onSelectionChanged(editor.selectedRange())
            }
        }

        private func publishHeight(_ height: CGFloat) {
            // A same-turn commit can supersede the spelling's queued height.
            if pendingHeight != nil {
                pendingHeight = height
                return
            }
            guard abs(parent.height - height) > 1 else { return }
            pendingHeight = height
            DispatchQueue.main.async { [weak self] in
                guard let self, let height = pendingHeight else { return }
                pendingHeight = nil
                if abs(parent.height - height) > 1 { parent.height = height }
            }
        }

        func updateHeightIfNeeded(textChanged: Bool = false) {
            guard let editor, let scroll = editor.enclosingScrollView else { return }
            let inputs = LayoutInputs(viewport: scroll.contentSize.width, expandedWidth: parent.expandedWidth,
                                      singleLine: parent.isSingleLine, compact: parent.isCompact,
                                      resetRevision: parent.resetRevision)
            guard textChanged || inputs != lastLayout else { return }
            lastLayout = inputs
            editor.holdsCompositionOverflow = false
            syncLayoutMetrics(for: editor, in: scroll)
            if parent.isCompact {
                pendingHeight = nil
                lastNeedsScroll = false
                editor.pinScrollToTop()
                return
            }
            if parent.isSingleLine {
                lastNeedsScroll = false
                if !editor.hasMarkedText() { editor.pinScrollToTop() }
                publishHeight(ComposerTextView.minEditorHeight)
                return
            }
            let natural = editor.naturalContentHeight()
            // Same rule as the single-line field: while the spelling itself still fits one line,
            // keep the committed height and scroll the overflow inside the composer.
            let holdsComposition = editor.hasMarkedText() && editor.compositionFitsOneLine()
            editor.holdsCompositionOverflow = holdsComposition
            if holdsComposition {
                if editor.frame.height < natural {
                    editor.setFrameSize(NSSize(width: editor.frame.width, height: natural))
                }
                if let marked = editor.validMarkedRange { editor.scrollRangeToVisible(marked) }
                scroll.reflectScrolledClipView(scroll.contentView)
                let committed = editor.committedContentHeight()
                let heldHeight = min(ComposerTextView.maxEditorHeight, max(ComposerTextView.minEditorHeight, committed))
                publishHeight(heldHeight)
                return
            }
            let needsScroll = natural > ComposerTextView.maxEditorHeight
            let scrollableChanged = lastNeedsScroll != needsScroll
            lastNeedsScroll = needsScroll
            if scrollableChanged {
                if let width = parent.expandedWidth {
                    editor.layoutForExpandedWidth(width, in: scroll)
                }
            }
            if needsScroll {
                let grew = editor.frame.height < natural
                if grew {
                    editor.setFrameSize(NSSize(width: editor.frame.width, height: natural))
                }
                scroll.reflectScrolledClipView(scroll.contentView)
                if scrollableChanged {
                    DispatchQueue.main.async { [weak scroll, weak editor] in
                        guard let scroll else { return }
                        scroll.reflectScrolledClipView(scroll.contentView)
                        if let editor {
                            editor.scrollRangeToVisible(editor.selectedRange())
                            if editor.hasMarkedText() {
                                editor.inputContext?.invalidateCharacterCoordinates()
                            }
                        }
                        scroll.flashScrollers()
                    }
                } else if editor.hasMarkedText() || grew {
                    editor.scrollRangeToVisible(editor.selectedRange())
                    scroll.flashAskyScrollIndicator()
                }
            } else {
                editor.pinScrollToTop()
            }
            let height = min(ComposerTextView.maxEditorHeight, max(ComposerTextView.minEditorHeight, natural))
            publishHeight(height)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            return false
        }
    }
}
