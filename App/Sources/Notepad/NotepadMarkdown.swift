import AppKit
import SwiftUI
import Theme
import ToolService
import cmark_gfm
import cmark_gfm_extensions

/// Semantic styling engine for the native Notepad editor.
/// Reads semantic attributes (`.notepadBlock`, `.notepadBold`, `.notepadItalic`,
/// `.notepadInlineCode`, `.notepadLink`, attachments) directly from `NSTextStorage` and
/// applies visual typography without keeping hidden Markdown syntax in the text buffer.
@MainActor
final class NotepadMarkdown: NSObject {
    private(set) var blocks: [NotepadCodeBlock] = []

    // Cache syntax highlight runs by (language, scheme, code UTF-8).
    private let highlights: NSCache<NSData, NSAttributedString> = {
        let cache = NSCache<NSData, NSAttributedString>()
        cache.countLimit = 64
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    private var taskMarks: [Bool: NSImage] = [:]
    private var taskScheme: ColorScheme = .light
    private var taskContrast: ColorSchemeContrast = .standard

    private func taskMark(checked: Bool, editor: NotepadTextView) -> NSImage? {
        if editor.editorScheme != taskScheme || editor.editorContrast != taskContrast {
            taskMarks.removeAll()
            taskScheme = editor.editorScheme
            taskContrast = editor.editorContrast
        }
        if let image = taskMarks[checked] { return image }
        let mark = DSCheckboxGlyph(value: checked ? .on : .off, size: DSSizing.checkbox,
                                   fill: DSColor.Surface.input,
                                   border: taskContrast == .increased ? DSColor.Icon.primary :
                                       (checked ? DSColor.Border.strong : DSColor.Border.default))
        let renderer = ImageRenderer(content: mark.environment(\.colorScheme, taskScheme))
        renderer.scale = 2
        let image = renderer.nsImage
        taskMarks[checked] = image
        return image
    }

    static let codeFont = NotepadTextView.typography.inlineCodeFont
    private static let metrics = NSLayoutManager()

    // Supply only the missing leading. Fixed line boxes would crop images and IME text.
    static func paragraph(for font: NSFont = NotepadTextView.editorFont) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        let body = DSTypography.Token.body
        let target = font.pointSize + (body.lineHeight - body.fontSize)
        // CJK fallback can report a shorter line than the heading font (e.g. H1).
        // Reserve its native height as a floor, without capping attachments or IME.
        style.minimumLineHeight = metrics.defaultLineHeight(for: font)
        style.lineSpacing = max(0, target - metrics.defaultLineHeight(for: font))
        return style
    }

    nonisolated static let bodyParagraphSpacing: CGFloat = 8
    nonisolated static let listItemSpacing: CGFloat = 6
    nonisolated static let quoteParagraphSpacing: CGFloat = 6
    nonisolated static let quoteVerticalPadding: CGFloat = 6
    nonisolated static let inlineCodeTightKern: CGFloat = 7.5
    nonisolated static let inlineCodeSpacedKern: CGFloat = 3.5

    nonisolated static func quoteBarColor(for scheme: ColorScheme) -> NSColor {
        NSColor(DSColor.Icon.primary)
            .withAlphaComponent(scheme == .dark ? 0.28 : 0.22)
    }

    nonisolated static func quoteGradient(for scheme: ColorScheme) -> NSGradient? {
        let base = NSColor(DSColor.Icon.primary)
        let start = base.withAlphaComponent(scheme == .dark ? 0.065 : 0.045)
        let mid = base.withAlphaComponent(scheme == .dark ? 0.022 : 0.015)
        let end = base.withAlphaComponent(0)
        return NSGradient(colorsAndLocations: (start, 0.0), (mid, 0.55), (end, 1.0))
    }

    static func headingFont(level: Int) -> NSFont {
        let clamped = max(1, min(6, level))
        let size: CGFloat = [22, 19, 17, 16, 15, 14.5][clamped - 1]
        return MarkdownTextStyle(fontSize: size).headingFont
    }

    private static func listGroupKey(_ style: NotepadBlockStyle) -> Int? {
        switch style.kind {
        case .bullet: 1
        case .ordered: 2
        case .task: 3
        default: nil
        }
    }

    /// Single source of truth for vertical paragraph spacing shared by BOTH `render(in:)`
    /// (every stored paragraph, empty or non-empty) AND `visualTypingAttributes(for:previous:editor:)`
    /// (live trailing empty lines and live IME composition). Depends ONLY on `(previous, style)` —
    /// never on whether a line currently has 0 or >0 characters — so pressing Return, typing the
    /// first character, or deleting a line back to empty produces strictly 0pt vertical jump for
    /// both the active line and every paragraph below it.
    static func paragraphSpacing(
        for style: NotepadBlockStyle,
        previous: NotepadBlockStyle?,
        hasAttachment: Bool = false
    ) -> (before: CGFloat, after: CGFloat) {
        switch style.kind {
        case .body:
            if hasAttachment {
                let before: CGFloat
                if let previous {
                    before = previous.quoteDepth != nil ? 8 : 4
                } else {
                    before = 0
                }
                return (before, 10)
            }
            let before: CGFloat
            if let previous {
                if previous.quoteDepth != nil {
                    before = 8
                } else if previous.isList {
                    before = 6
                } else {
                    before = 0
                }
            } else {
                before = 0
            }
            return (before, Self.bodyParagraphSpacing)

        case .heading:
            let before: CGFloat = previous != nil ? MarkdownTextStyle.headingTop : 0
            return (before, MarkdownTextStyle.headingBottom)

        case .bullet, .ordered, .task:
            let before: CGFloat
            if let previous,
               previous.quoteDepth != nil || (previous.isList && listGroupKey(previous) != listGroupKey(style)) {
                before = 6
            } else {
                before = 0
            }
            return (before, Self.listItemSpacing)

        case .quote:
            // Always reserve top clearance when entering a quote after ANY non-quote paragraph
            // (including empty blank lines), because `quoteVisualBounds` extends upward by
            // `quoteVerticalPadding` and must never collide with the preceding line's caret.
            let before: CGFloat
            if let previous, previous.quoteDepth == nil {
                before = previous == .body ? 6 : 12
            } else {
                before = 0
            }
            return (before, Self.quoteParagraphSpacing)

        case .codeBlock:
            // Code blocks use `codeParagraph(isFirst:isLast:startsAtDocumentTop:)` for card padding.
            return (0, 0)
        }
    }

    static func codeParagraph(isFirst: Bool, isLast: Bool, startsAtDocumentTop: Bool) -> NSMutableParagraphStyle {
        let paragraph = Self.paragraph(for: codeFont)
        paragraph.firstLineHeadIndent = NotepadCodeBlock.inset
        paragraph.headIndent = NotepadCodeBlock.inset
        paragraph.tailIndent = -NotepadCodeBlock.inset
        paragraph.minimumLineHeight = max(paragraph.minimumLineHeight, MarkdownTextStyle.blockVerticalInset)
        if isFirst {
            paragraph.paragraphSpacingBefore = (startsAtDocumentTop ? 0 : MarkdownTextStyle.paragraphGap) + NotepadCodeBlock.headerHeight
        }
        if isLast {
            paragraph.paragraphSpacing = MarkdownTextStyle.blockVerticalInset + MarkdownTextStyle.paragraphGap
        }
        return paragraph
    }

    static func document(for source: String) -> UnsafeMutablePointer<cmark_node>? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in ["strikethrough", "tasklist"] {
            if let syntax = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, syntax)
            }
        }
        cmark_parser_feed(parser, source, source.utf8.count)
        return cmark_parser_finish(parser)
    }

    func isCode(at offset: Int) -> Bool {
        blocks.contains { $0.range.location <= offset && offset <= NSMaxRange($0.range) }
    }

    func block(at offset: Int) -> NotepadCodeBlock? {
        blocks.first { $0.range.location <= offset && offset <= NSMaxRange($0.range) }
    }

    func blockStyle(at offset: Int, in storage: NSTextStorage) -> NotepadBlockStyle {
        guard storage.length > 0 else { return .body }
        let probe = min(max(0, offset), storage.length - 1)
        return (storage.attribute(.notepadBlock, at: probe, effectiveRange: nil) as? NotepadBlockStyle) ?? .body
    }

    func caretFont(in editor: NotepadTextView, at offset: Int) -> NSFont {
        guard let storage = editor.textStorage, storage.length > 0 else {
            return (editor.typingAttributes[.font] as? NSFont) ?? NotepadTextView.editorFont
        }
        let probe = offset < storage.length ? offset : max(0, offset - 1)
        let style = blockStyle(at: probe, in: storage)
        switch style.kind {
        case let .heading(level): return Self.headingFont(level: level)
        case .codeBlock: return Self.codeFont
        default: return NotepadTextView.editorFont
        }
    }

    func syncLayoutState(in editor: NotepadTextView) {
        guard let layout = editor.layoutManager as? NotepadLayoutManager,
              let storage = editor.textStorage else { return }
        let selection = editor.selectedRange()
        layout.activeSelection = selection
        layout.activeScheme = editor.editorScheme
        let pending = editor.typingAttributes[.notepadBlock] as? NotepadBlockStyle
        let nsText = storage.string as NSString
        let isAtTrailingEmpty = storage.length == 0 ||
            (selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        layout.trailingEmptyBlock = isAtTrailingEmpty ? pending : nil
        if isAtTrailingEmpty, case let .task(_, checked) = pending?.kind {
            layout.trailingTaskMark = taskMark(checked: checked, editor: editor)
        } else {
            layout.trailingTaskMark = nil
        }
    }

    func selectionChanged(in editor: NotepadTextView) {
        guard !editor.hasMarkedText() else { return }
        updateTypingAttributes(in: editor)
        syncLayoutState(in: editor)
        editor.alignInsertionIndicator()
        editor.needsDisplay = true
    }

    private var renderedLength = 0
    private var decorationID = 0

    // The codec has already converted fences into semantic attributes. Extend
    // edits to neighboring lines for paragraph spacing, and to whole affected
    // quote/code groups so their decorations and highlighting remain coherent.
    private func stylingRange(_ edit: NSRange?, in storage: NSTextStorage) -> NSRange {
        let full = NSRange(location: 0, length: storage.length)
        guard let edit, edit.location != NSNotFound, NSMaxRange(edit) <= storage.length,
              storage.length > 0 else { return full }
        let text = storage.string as NSString
        let start = max(0, edit.location - 1)
        let end = min(storage.length, NSMaxRange(edit) + 1)
        var range = text.lineRange(for: NSRange(location: start, length: end - start))
        func grouped(_ position: Int, _ other: Int) -> Bool {
            let style = blockStyle(at: position, in: storage)
            let adjacent = blockStyle(at: other, in: storage)
            if let id = style.codeBlockID { return id == adjacent.codeBlockID }
            return style.quoteDepth != nil && adjacent.quoteDepth != nil
        }
        while range.location > 0, grouped(range.location, range.location - 1) {
            range = NSUnionRange(range, text.lineRange(for: NSRange(location: range.location - 1, length: 0)))
        }
        while NSMaxRange(range) < storage.length, grouped(NSMaxRange(range) - 1, NSMaxRange(range)) {
            range = NSUnionRange(range, text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0)))
        }
        return range
    }

    func render(in editor: NotepadTextView, editedRange: NSRange? = nil) {
        guard !editor.hasMarkedText(), let storage = editor.textStorage else { return }
        let scheme = editor.editorScheme
        let typography = NotepadTextView.typography
        let nsText = storage.string as NSString
        let totalLength = storage.length
        let containerWidth = editor.availableContentWidth

        let range = stylingRange(editedRange, in: storage)
        let delta = totalLength - renderedLength
        renderedLength = totalLength
        let oldEnd = NSMaxRange(range) - delta
        let before = blocks.filter { $0.start < range.location && NSMaxRange($0.range) <= range.location }
        let after = blocks.compactMap { block -> NotepadCodeBlock? in
            guard block.start >= oldEnd, block.start < totalLength - delta else { return nil }
            if delta == 0 { return block }
            let shifted = NSRange(location: block.start + delta, length: block.range.length)
            return NotepadCodeBlock(id: block.id, range: shifted, rawLanguage: block.rawLanguage)
        }
        blocks = before

        if totalLength > 0 {
            struct ParagraphInfo {
                let lineRange: NSRange
                let contentRange: NSRange
                let style: NotepadBlockStyle
                let hasAttachment: Bool
            }

            var paragraphs: [ParagraphInfo] = []
            var offset = range.location
            while offset < NSMaxRange(range) {
                let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
                let lineEnd = NSMaxRange(lineRange)
                var contentEnd = lineEnd
                if contentEnd > lineRange.location, nsText.character(at: contentEnd - 1) == 10 { contentEnd -= 1 }
                if contentEnd > lineRange.location, nsText.character(at: contentEnd - 1) == 13 { contentEnd -= 1 }
                let contentRange = NSRange(location: lineRange.location, length: contentEnd - lineRange.location)
                let style = (storage.attribute(.notepadBlock, at: lineRange.location, effectiveRange: nil) as? NotepadBlockStyle) ?? .body
                let hasAttachment = contentRange.length == 1 &&
                    storage.attribute(.attachment, at: contentRange.location, effectiveRange: nil) != nil
                paragraphs.append(ParagraphInfo(lineRange: lineRange, contentRange: contentRange, style: style, hasAttachment: hasAttachment))
                if lineEnd <= offset { break }
                offset = lineEnd
            }

            // Group consecutive code block paragraphs into NotepadCodeBlock descriptors.
            var codeRangesByID: [String: (firstIdx: Int, lastIdx: Int, range: NSRange, language: String?)] = [:]
            var codeOrder: [String] = []
            for (idx, p) in paragraphs.enumerated() {
                if case let .codeBlock(id, lang) = p.style.kind {
                    if let existing = codeRangesByID[id] {
                        let newEnd = NSMaxRange(p.contentRange)
                        codeRangesByID[id] = (existing.firstIdx, idx, NSRange(location: existing.range.location, length: newEnd - existing.range.location), existing.language ?? lang)
                    } else {
                        codeRangesByID[id] = (idx, idx, p.contentRange, lang)
                        codeOrder.append(id)
                    }
                }
            }
            for id in codeOrder {
                if let entry = codeRangesByID[id] {
                    blocks.append(NotepadCodeBlock(id: id, range: entry.range, rawLanguage: entry.language))
                }
            }

            // Build visual attributes per paragraph while preserving every semantic attribute & attachment.
            storage.beginEditing()
            var activeQuoteID = 0
            var codeDecorations: [String: NotepadBlockDecoration] = [:]

            for (idx, p) in paragraphs.enumerated() {
                let lineRange = p.lineRange
                let baseFont: NSFont
                let baseColor: NSColor
                let paragraphStyle: NSMutableParagraphStyle
                var blockAttrs: [NSAttributedString.Key: Any] = [.notepadBlock: p.style]

                let prevStyle = idx > 0 ? paragraphs[idx - 1].style :
                    (lineRange.location > 0 ? blockStyle(at: lineRange.location - 1, in: storage) : nil)
                let spacing = Self.paragraphSpacing(for: p.style, previous: prevStyle, hasAttachment: p.hasAttachment)

                switch p.style.kind {
                case .body:
                    activeQuoteID = 0
                    baseFont = NotepadTextView.editorFont
                    baseColor = editor.editorTextColor
                    paragraphStyle = Self.paragraph(for: baseFont)
                    paragraphStyle.paragraphSpacingBefore = spacing.before
                    paragraphStyle.paragraphSpacing = spacing.after
                case let .heading(level):
                    activeQuoteID = 0
                    baseFont = Self.headingFont(level: level)
                    baseColor = editor.editorTextColor
                    paragraphStyle = Self.paragraph(for: baseFont)
                    paragraphStyle.paragraphSpacingBefore = spacing.before
                    paragraphStyle.paragraphSpacing = spacing.after
                case let .bullet(level):
                    activeQuoteID = 0
                    baseFont = NotepadTextView.editorFont
                    baseColor = editor.editorTextColor
                    paragraphStyle = Self.paragraph(for: baseFont)
                    let indent = CGFloat(level) * 18 + MarkdownTextStyle.bulletWidth + MarkdownTextStyle.markerGap
                    paragraphStyle.firstLineHeadIndent = indent
                    paragraphStyle.headIndent = indent
                    paragraphStyle.paragraphSpacingBefore = spacing.before
                    paragraphStyle.paragraphSpacing = spacing.after
                    blockAttrs[.notepadListMarker] = NotepadListMarkerDecoration(
                        text: "•",
                        indent: CGFloat(level) * 18,
                        color: editor.editorTextColor
                    )
                case let .ordered(level, number):
                    activeQuoteID = 0
                    baseFont = NotepadTextView.editorFont
                    baseColor = editor.editorTextColor
                    paragraphStyle = Self.paragraph(for: baseFont)
                    let label = "\(number)."
                    let indent = NotepadLayoutManager.orderedIndent(level: level, label: label)
                    paragraphStyle.firstLineHeadIndent = indent
                    paragraphStyle.headIndent = indent
                    paragraphStyle.paragraphSpacingBefore = spacing.before
                    paragraphStyle.paragraphSpacing = spacing.after
                    blockAttrs[.notepadListMarker] = NotepadListMarkerDecoration(
                        text: label,
                        indent: CGFloat(level) * 18,
                        color: editor.editorTextColor
                    )
                case let .task(level, checked):
                    activeQuoteID = 0
                    baseFont = NotepadTextView.editorFont
                    baseColor = checked ? NSColor(DSColor.Text.secondary) : editor.editorTextColor
                    paragraphStyle = Self.paragraph(for: baseFont)
                    let indent = CGFloat(level) * 18 + NotepadLayoutManager.taskIndent
                    paragraphStyle.firstLineHeadIndent = indent
                    paragraphStyle.headIndent = indent
                    paragraphStyle.paragraphSpacingBefore = spacing.before
                    paragraphStyle.paragraphSpacing = spacing.after
                    if let mark = taskMark(checked: checked, editor: editor) {
                        blockAttrs[.notepadTask] = mark
                    }
                case let .quote(depth):
                    if activeQuoteID == 0 {
                        decorationID &+= 1
                        activeQuoteID = decorationID
                    }
                    baseFont = NotepadTextView.editorFont
                    baseColor = NSColor(DSColor.Text.secondary)
                    paragraphStyle = Self.paragraph(for: baseFont)
                    let indent = CGFloat(depth) * (MarkdownTextStyle.quoteWidth + MarkdownTextStyle.quoteGap)
                    paragraphStyle.firstLineHeadIndent = indent
                    paragraphStyle.headIndent = indent
                    paragraphStyle.paragraphSpacingBefore = spacing.before
                    paragraphStyle.paragraphSpacing = spacing.after
                    blockAttrs[.notepadQuote] = NotepadBlockDecoration(
                        id: activeQuoteID,
                        color: Self.quoteBarColor(for: scheme),
                        depth: depth
                    )
                case let .codeBlock(id, _):
                    activeQuoteID = 0
                    baseFont = Self.codeFont
                    baseColor = editor.editorTextColor
                    let entry = codeRangesByID[id]
                    let isFirst = entry?.firstIdx == idx
                    let isLast = entry?.lastIdx == idx
                    paragraphStyle = Self.codeParagraph(isFirst: isFirst, isLast: isLast, startsAtDocumentTop: lineRange.location == 0)
                    let decoration: NotepadBlockDecoration
                    if let existing = codeDecorations[id] {
                        decoration = existing
                    } else {
                        decorationID &+= 1
                        decoration = NotepadBlockDecoration(id: decorationID, color: NSColor(DSColor.Surface.controlFill))
                        codeDecorations[id] = decoration
                    }
                    blockAttrs[.notepadCodeBlock] = decoration
                }

                // Update inline runs within this paragraph cleanly.
                storage.enumerateAttributes(in: lineRange, options: []) { current, runRange, _ in
                    var desired = blockAttrs
                    desired[.paragraphStyle] = paragraphStyle
                    if current[.notepadEmptyTerminator] != nil && p.style != .body {
                        desired[.notepadEmptyTerminator] = true
                    }

                    if let attachment = current[.attachment] {
                        desired[.attachment] = attachment
                        desired[.font] = baseFont
                        desired[.foregroundColor] = baseColor
                        if let img = attachment as? NotepadImageAttachment {
                            if abs(img.containerWidth - containerWidth) > 0.5 { img.containerWidth = containerWidth }
                            if img.colorScheme != scheme { img.colorScheme = scheme }
                        } else if let div = attachment as? NotepadDividerAttachment {
                            if abs(div.containerWidth - containerWidth) > 0.5 { div.containerWidth = containerWidth }
                            if div.colorScheme != scheme { div.colorScheme = scheme }
                        }
                    } else if p.style.isCodeBlock {
                        desired[.font] = Self.codeFont
                        desired[.foregroundColor] = baseColor
                    } else {
                        let isBold = (current[.notepadBold] as? Bool) == true
                        let isItalic = (current[.notepadItalic] as? Bool) == true
                        let isInlineCode = (current[.notepadInlineCode] as? Bool) == true
                        let isStrike = (current[.strikethroughStyle] as? Int ?? 0) != 0
                        let link = current[.notepadLink] as? String

                        var font = isInlineCode ? typography.inlineCodeFont : baseFont
                        if isBold && !isInlineCode {
                            font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                        }
                        desired[.font] = font
                        desired[.foregroundColor] = link != nil ? NSColor(DSColor.Text.accent) : baseColor
                        if isBold { desired[.notepadBold] = true }
                        if isItalic {
                            desired[.notepadItalic] = true
                            desired[.obliqueness] = 0.2
                        }
                        if isStrike { desired[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                        if isInlineCode {
                            desired[.notepadInlineCode] = true
                        }
                        if let link, !link.isEmpty {
                            desired[.notepadLink] = link
                            desired[.underlineStyle] = NSUnderlineStyle.single.rawValue
                        }
                    }

                    if !NSDictionary(dictionary: desired).isEqual(to: current) {
                        storage.setAttributes(desired, range: runRange)
                    }
                }

                // Add pure-visual horizontal breathing room (`.kern`) around inline code spans
                // so the rounded pill never touches adjacent CJK or Latin text, with or without spaces.
                if !p.style.isCodeBlock, p.contentRange.length > 0 {
                    var kerns: [(Int, CGFloat)] = []
                    storage.enumerateAttribute(.notepadInlineCode, in: p.contentRange, options: []) { value, run, _ in
                        guard (value as? Bool) == true, run.length > 0 else { return }
                        if run.location > p.contentRange.location {
                            let prevIdx = run.location - 1
                            if storage.attribute(.attachment, at: prevIdx, effectiveRange: nil) == nil {
                                let prevChar = nsText.character(at: prevIdx)
                                let amount: CGFloat = (prevChar == 32 || prevChar == 9)
                                    ? Self.inlineCodeSpacedKern
                                    : Self.inlineCodeTightKern
                                kerns.append((prevIdx, amount))
                            }
                        }
                        let runEnd = NSMaxRange(run)
                        if runEnd < NSMaxRange(p.contentRange) {
                            let nextChar = nsText.character(at: runEnd)
                            let amount: CGFloat = (nextChar == 32 || nextChar == 9)
                                ? Self.inlineCodeSpacedKern
                                : Self.inlineCodeTightKern
                            kerns.append((runEnd - 1, amount))
                        }
                    }
                    for (charIdx, amount) in kerns {
                        storage.addAttribute(.kern, value: amount, range: NSRange(location: charIdx, length: 1))
                    }
                }
            }

            // Apply syntax highlighting over each code block using the shared token cache.
            for block in blocks.dropFirst(before.count) where block.range.length > 0 && block.range.length <= SyntaxHighlighter.maxLength {
                let code = nsText.substring(with: block.range)
                if let resolved = block.language ?? NotepadCodeBlock.automaticLanguage(for: code) {
                    applyHighlight(code, as: resolved, in: storage, offset: block.range.location, scheme: scheme)
                }
            }

            storage.endEditing()
        }

        blocks.append(contentsOf: after)
        editor.needsLayout = true
        editor.needsDisplay = true
        editor.blockControls.synchronize(in: editor)
        updateTypingAttributes(in: editor)
        syncLayoutState(in: editor)
        editor.alignInsertionIndicator()
    }

    private func applyHighlight(_ code: String, as language: SyntaxLanguage, in storage: NSTextStorage,
                                offset: Int, scheme: ColorScheme) {
        var key = Data(language.rawValue.utf8)
        key.append(scheme == .dark ? 1 : 0)
        key.append(contentsOf: code.utf8)
        let colors: NSAttributedString
        if let cached = highlights.object(forKey: key as NSData) {
            colors = cached
        } else {
            let result = NSMutableAttributedString(string: code)
            MarkdownTextStyle.highlight(code, as: language, in: result, scheme: scheme)
            colors = result
            highlights.setObject(result, forKey: key as NSData, cost: key.count + result.length * 8)
        }
        colors.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: colors.length)) { color, range, _ in
            guard let color else { return }
            let target = NSRange(location: offset + range.location, length: range.length)
            guard target.fitsNotepadLength(storage.length) else { return }
            storage.addAttribute(.foregroundColor, value: color, range: target)
        }
    }

    func updateTypingAttributes(in editor: NotepadTextView) {
        guard let storage = editor.textStorage else {
            editor.typingAttributes = editor.baseAttributes()
            return
        }
        let selection = editor.selectedRange()
        guard storage.length > 0 else {
            // Empty document: preserve user's active typing block/inline toggles cleanly.
            var attrs = editor.typingAttributes
            if attrs[.font] == nil { attrs[.font] = NotepadTextView.editorFont }
            if attrs[.foregroundColor] == nil { attrs[.foregroundColor] = editor.editorTextColor }
            if attrs[.paragraphStyle] == nil { attrs[.paragraphStyle] = Self.paragraph() }
            if attrs[.notepadBlock] == nil { attrs[.notepadBlock] = NotepadBlockStyle.body }
            editor.typingAttributes = attrs
            return
        }

        let nsText = storage.string as NSString
        let loc = min(max(0, selection.location), storage.length)
        let lineRange = nsText.lineRange(for: NSRange(location: min(loc, max(0, storage.length - 1)), length: 0))
        let isAtNewEmptyTrailingLine = loc == storage.length && loc > 0 && nsText.character(at: loc - 1) == 10

        var attrs = editor.baseAttributes()
        if isAtNewEmptyTrailingLine {
            // Preserve the pending block style ONLY if it was explicitly armed for this new
            // trailing line via `applyPendingBlockStyle`. Otherwise AppKit's `setSelectedRanges`
            // copies `.notepadBlock` from `storage.length - 1` (the preceding paragraph's `\n`),
            // which would falsely extend a preceding quote/list/code block onto an empty body line.
            let trailingStyle = editor.explicitPendingBlock ?? .body
            let prevStyle = blockStyle(at: storage.length - 1, in: storage)
            editor.typingAttributes = visualTypingAttributes(for: trailingStyle, previous: prevStyle, editor: editor)
            return
        }
        editor.explicitPendingBlock = nil

        let blockProbe = lineRange.location < storage.length ? lineRange.location : max(0, storage.length - 1)
        let style = (storage.attribute(.notepadBlock, at: blockProbe, effectiveRange: nil) as? NotepadBlockStyle) ?? .body
        let prevStyle: NotepadBlockStyle? = lineRange.location > 0
            ? blockStyle(at: lineRange.location - 1, in: storage)
            : nil
        attrs = visualTypingAttributes(for: style, previous: prevStyle, editor: editor)

        // Inherit inline attributes from the character before the caret only when staying inside
        // the same line and not after an attachment. Never carry `.notepadLink` or `.notepadInlineCode`
        // past the end of a span when the user moves past it or wants plain text.
        if !style.isCodeBlock, selection.length == 0, loc > lineRange.location {
            let prev = loc - 1
            if storage.attribute(.attachment, at: prev, effectiveRange: nil) == nil {
                let prevAttrs = storage.attributes(at: prev, effectiveRange: nil)
                let nextAttrs = loc < storage.length ? storage.attributes(at: loc, effectiveRange: nil) : [:]
                let atLineEnd = loc == storage.length || nsText.character(at: loc) == 10

                let prevBold = (prevAttrs[.notepadBold] as? Bool) == true
                let prevItalic = (prevAttrs[.notepadItalic] as? Bool) == true
                let prevStrike = (prevAttrs[.strikethroughStyle] as? Int ?? 0) != 0
                let prevCode = (prevAttrs[.notepadInlineCode] as? Bool) == true

                // Carry inline code / link only when strictly inside the span (both sides have it),
                // so typing after inline code or a link naturally exits back to plain text!
                let nextCode = !atLineEnd && (nextAttrs[.notepadInlineCode] as? Bool) == true
                if prevCode && nextCode {
                    attrs[.notepadInlineCode] = true
                    attrs[.font] = NotepadTextView.typography.inlineCodeFont
                } else {
                    if prevBold {
                        attrs[.notepadBold] = true
                        if let base = attrs[.font] as? NSFont {
                            attrs[.font] = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
                        }
                    }
                    if prevItalic {
                        attrs[.notepadItalic] = true
                        attrs[.obliqueness] = 0.2
                    }
                    if prevStrike {
                        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    }
                }
            }
        }
        editor.typingAttributes = attrs
    }

    func previousBlockStyle(in editor: NotepadTextView) -> NotepadBlockStyle? {
        guard let storage = editor.textStorage, storage.length > 0 else { return nil }
        let nsText = storage.string as NSString
        let loc = min(max(0, editor.selectedRange().location), storage.length)
        if loc == storage.length, nsText.character(at: storage.length - 1) == 10 {
            return blockStyle(at: storage.length - 1, in: storage)
        }
        let probe = min(loc, storage.length - 1)
        let lineRange = nsText.lineRange(for: NSRange(location: probe, length: 0))
        guard lineRange.location > 0 else { return nil }
        return blockStyle(at: lineRange.location - 1, in: storage)
    }

    func visualTypingAttributes(
        for style: NotepadBlockStyle,
        previous: NotepadBlockStyle?? = nil,
        editor: NotepadTextView
    ) -> [NSAttributedString.Key: Any] {
        let resolvedPrevious = previous ?? previousBlockStyle(in: editor)
        var attrs = editor.baseAttributes()
        attrs[.notepadBlock] = style
        let spacing = Self.paragraphSpacing(for: style, previous: resolvedPrevious)
        switch style.kind {
        case .body:
            let p = Self.paragraph()
            p.paragraphSpacingBefore = spacing.before
            p.paragraphSpacing = spacing.after
            attrs[.paragraphStyle] = p
        case let .heading(level):
            let font = Self.headingFont(level: level)
            attrs[.font] = font
            let p = Self.paragraph(for: font)
            p.paragraphSpacingBefore = spacing.before
            p.paragraphSpacing = spacing.after
            attrs[.paragraphStyle] = p
        case let .codeBlock(id, _):
            attrs[.font] = Self.codeFont
            let isFirst = resolvedPrevious?.codeBlockID != id
            attrs[.paragraphStyle] = Self.codeParagraph(isFirst: isFirst, isLast: true, startsAtDocumentTop: resolvedPrevious == nil)
        case let .quote(depth):
            attrs[.foregroundColor] = NSColor(DSColor.Text.secondary)
            let p = Self.paragraph()
            let indent = CGFloat(depth) * (MarkdownTextStyle.quoteWidth + MarkdownTextStyle.quoteGap)
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            p.paragraphSpacingBefore = spacing.before
            p.paragraphSpacing = spacing.after
            attrs[.paragraphStyle] = p
        case let .bullet(level):
            let p = Self.paragraph()
            let indent = CGFloat(level) * 18 + MarkdownTextStyle.bulletWidth + MarkdownTextStyle.markerGap
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            p.paragraphSpacingBefore = spacing.before
            p.paragraphSpacing = spacing.after
            attrs[.paragraphStyle] = p
        case let .ordered(level, number):
            let p = Self.paragraph()
            let indent = NotepadLayoutManager.orderedIndent(level: level, label: "\(number).")
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            p.paragraphSpacingBefore = spacing.before
            p.paragraphSpacing = spacing.after
            attrs[.paragraphStyle] = p
        case let .task(level, _):
            let p = Self.paragraph()
            let indent = CGFloat(level) * 18 + NotepadLayoutManager.taskIndent
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            p.paragraphSpacingBefore = spacing.before
            p.paragraphSpacing = spacing.after
            attrs[.paragraphStyle] = p
        }
        return attrs
    }

    /// Returns layout-manager decoration attributes (`.notepadListMarker`, `.notepadQuote`,
    /// `.notepadTask`, `.notepadCodeBlock`) for a semantic block style so live Chinese IME
    /// composition keeps markers visible without running a full `render(in:)`.
    func visualDecorationAttributes(for style: NotepadBlockStyle, editor: NotepadTextView) -> [NSAttributedString.Key: Any] {
        let scheme = editor.editorScheme
        switch style.kind {
        case let .bullet(level):
            return [.notepadListMarker: NotepadListMarkerDecoration(
                text: "•",
                indent: CGFloat(level) * 18,
                color: editor.editorTextColor
            )]
        case let .ordered(level, number):
            return [.notepadListMarker: NotepadListMarkerDecoration(
                text: "\(number).",
                indent: CGFloat(level) * 18,
                color: editor.editorTextColor
            )]
        case let .task(_, checked):
            if let mark = taskMark(checked: checked, editor: editor) {
                return [.notepadTask: mark]
            }
            return [:]
        case let .quote(depth):
            return [.notepadQuote: NotepadBlockDecoration(
                id: -1,
                color: Self.quoteBarColor(for: scheme),
                depth: depth
            )]
        case .codeBlock:
            return [.notepadCodeBlock: NotepadBlockDecoration(
                id: -1,
                color: NSColor(DSColor.Surface.controlFill)
            )]
        case .body, .heading:
            return [:]
        }
    }
}

// MARK: - Block & Marker Decorations

final class NotepadBlockDecoration: NSObject {
    let id: Int
    let color: NSColor
    let depth: Int

    init(id: Int, color: NSColor, depth: Int = 1) {
        self.id = id
        self.color = color
        self.depth = depth
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NotepadBlockDecoration else { return false }
        return id == other.id && depth == other.depth && color.isEqual(other.color)
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(id)
        hasher.combine(depth)
        hasher.combine(color)
        return hasher.finalize()
    }
}

final class NotepadListMarkerDecoration: NSObject {
    let text: String
    let indent: CGFloat
    let color: NSColor

    init(text: String, indent: CGFloat, color: NSColor) {
        self.text = text
        self.indent = indent
        self.color = color
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NotepadListMarkerDecoration else { return false }
        return text == other.text && abs(indent - other.indent) < 0.01 && color.isEqual(other.color)
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(text)
        hasher.combine(indent)
        hasher.combine(color)
        return hasher.finalize()
    }
}

extension NSLayoutManager {
    func notepadGlyph(at index: Int) -> Int? {
        guard let storage = textStorage, index >= 0, index < storage.length else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph >= 0, glyph < numberOfGlyphs else { return nil }
        return glyph
    }

    func notepadLine(at index: Int) -> NSRect? {
        guard let glyph = notepadGlyph(at: index) else { return nil }
        return lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }
}

/// Draws semantic block decorations (code cards, quote bars + gradients, inline code badges,
/// list bullets/numbers, task checkboxes) cleanly without any hidden Markdown text in `NSTextStorage`.
final class NotepadLayoutManager: MarkdownLayoutManager, NSLayoutManagerDelegate {
    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        delegate = self
    }

    // TextKit may discard paragraphSpacingBefore at the start of a document.
    // Reserve only the missing header, once, in the actual first line fragment.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphs: NSRange
    ) -> Bool {
        guard glyphs.location == 0, glyphs.length > 0, let storage = textStorage, storage.length > 0,
              storage.attribute(.notepadCodeBlock, at: 0, effectiveRange: nil) != nil else { return false }
        let missing = NotepadCodeBlock.headerHeight - used.pointee.minY
        guard missing > 0 else { return false }
        fragment.pointee.size.height += missing
        used.pointee.origin.y += missing
        baselineOffset.pointee += missing
        return true
    }


    override var inlineCodeOuterGap: CGFloat { 0 }
    static var numberFont: NSFont {
        .monospacedDigitSystemFont(ofSize: DSTypography.Token.body.fontSize, weight: .regular)
    }

    static func orderedIndent(level: Int, label: String) -> CGFloat {
        let width = ceil((label as NSString).size(withAttributes: [.font: numberFont]).width)
        return CGFloat(level) * 18 + max(MarkdownTextStyle.bulletWidth, width) + MarkdownTextStyle.markerGap
    }

    static let taskIndent = DSSizing.checkbox + DSSpacing.sm
    static let inlineCodePadX: CGFloat = 4.0
    static let inlineCodePadY: CGFloat = 1.5
    static let inlineCodeRadius = DSRadius.annotationText

    var activeSelection = NSRange(location: NSNotFound, length: 0)
    var activeScheme: ColorScheme = .light
    var trailingEmptyBlock: NotepadBlockStyle?
    var trailingTaskMark: NSImage?

    /// Returns the visual text baseline offset inside a line fragment for list/task markers.
    /// On empty `\n` paragraphs, AppKit's `location(forGlyphAt:)` sits near the bottom of the
    /// fragment (including line/paragraph spacing); fall back to the font's standard baseline so
    /// bullets, numbers, and checkboxes align with the caret instead of dropping downward.
    func markerBaselineY(at paragraphStart: Int, glyph: Int, font: NSFont) -> CGFloat {
        guard let storage = textStorage, paragraphStart < storage.length else {
            return defaultBaselineOffset(for: font)
        }
        let ch = (storage.string as NSString).character(at: paragraphStart)
        if ch == 10 || ch == 13 {
            let frag = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return (used.minY - frag.minY) + defaultBaselineOffset(for: font)
        }
        return location(forGlyphAt: glyph).y
    }

    // The line fragment also contains leading and paragraph spacing. Only its first
    // font box is shared by the insertion indicator, list marker and task target.
    func bodyLineBox(at glyph: Int) -> NSRect {
        var line = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        line.size.height = defaultLineHeight(for: NSFont.systemFont(ofSize: DSTypography.Token.body.fontSize))
        return line
    }

    func taskRect(at paragraphStart: Int, image: NSImage, in container: NSTextContainer) -> NSRect? {
        guard let storage = textStorage else { return nil }
        let level: Int
        let line: NSRect
        if paragraphStart == storage.length {
            guard case let .task(depth, _) = trailingEmptyBlock?.kind else { return nil }
            level = depth
            line = trailingEmptyLineRect
        } else {
            guard let glyph = notepadGlyph(at: paragraphStart),
                  let block = storage.attribute(.notepadBlock, at: paragraphStart, effectiveRange: nil) as? NotepadBlockStyle,
                  case let .task(depth, _) = block.kind else { return nil }
            level = depth
            line = bodyLineBox(at: glyph)
        }
        return NSRect(x: container.lineFragmentPadding + CGFloat(level) * 18,
                      y: line.midY - image.size.height / 2,
                      width: image.size.width, height: image.size.height)
    }

    func taskParagraphLocation(at point: NSPoint) -> Int? {
        guard let storage = textStorage, let container = textContainers.first else { return nil }
        ensureLayout(for: container)
        func hits(_ start: Int, _ image: NSImage) -> Bool {
            guard let rect = taskRect(at: start, image: image, in: container) else { return false }
            let inset = (rect.width - DSSizing.iconButtonSize) / 2
            return rect.insetBy(dx: inset, dy: inset).contains(point)
        }
        if let trailingTaskMark, hits(storage.length, trailingTaskMark) { return storage.length }
        guard storage.length > 0 else { return nil }
        let glyph = glyphIndex(for: point, in: container)
        guard glyph < numberOfGlyphs else { return nil }
        let charIdx = characterIndexForGlyph(at: glyph)
        guard charIdx < storage.length else { return nil }
        let lineStart = (storage.string as NSString).lineRange(for: NSRange(location: charIdx, length: 0)).location
        guard let image = storage.attribute(.notepadTask, at: lineStart, effectiveRange: nil) as? NSImage else { return nil }
        return hits(lineStart, image) ? lineStart : nil
    }

    /// Canonical glyph/caret rect for the trailing empty line in container coordinates,
    /// skipping any `paragraphSpacingBefore` inherited from the preceding paragraph.
    var trailingEmptyLineRect: NSRect {
        extraLineFragmentUsedRect.height > 0 ? extraLineFragmentUsedRect : extraLineFragmentRect
    }

    func codeBlockBounds(for glyphs: NSRange) -> (top: CGFloat, bottom: CGFloat) {
        guard glyphs.length > 0, glyphs.fitsNotepadLength(numberOfGlyphs) else { return (0, 0) }
        let firstUsed = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let lastUsed = lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
        let top = firstUsed.minY - NotepadCodeBlock.headerHeight
        let lastChar = characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
        let font = textStorage?.attribute(.font, at: lastChar, effectiveRange: nil) as? NSFont
        let height = font.map { defaultLineHeight(for: $0) } ?? lastUsed.height
        var bottom = lastUsed.minY + height + MarkdownTextStyle.blockVerticalInset
        if let storage = textStorage {
            if lastChar == storage.length - 1, (storage.string as NSString).character(at: lastChar) == 10,
               extraLineFragmentRect.height > 0,
               let blockStyle = storage.attribute(.notepadBlock, at: lastChar, effectiveRange: nil) as? NotepadBlockStyle,
               let blockID = blockStyle.codeBlockID,
               trailingEmptyBlock?.codeBlockID == blockID {
                // Keep background covering a live trailing empty line ONLY while still inside the same code block.
                bottom = max(bottom, trailingEmptyLineRect.maxY + MarkdownTextStyle.blockVerticalInset)
            }
        }
        return (top, max(bottom, top + NotepadCodeBlock.headerHeight + 24))
    }

    func quoteVisualBounds(for glyphs: NSRange, fullBlock: NSRange, depth: Int) -> (top: CGFloat, bottom: CGFloat) {
        guard glyphs.length > 0, glyphs.fitsNotepadLength(numberOfGlyphs) else { return (0, 0) }
        var lines = bodyLineBox(at: glyphs.location).union(bodyLineBox(at: NSMaxRange(glyphs) - 1))
        if NSMaxRange(fullBlock) == textStorage?.length, extraLineFragmentRect.height > 0,
           trailingEmptyBlock?.quoteDepth == depth {
            lines = lines.union(trailingEmptyLineRect)
        }
        return (lines.minY - NotepadMarkdown.quoteVerticalPadding, lines.maxY + NotepadMarkdown.quoteVerticalPadding)
    }

    // NSTextView clips NSLayoutManager backgrounds to the text container. The first
    // and last 6 pt can lie in the text view inset, so paint the complete box there.
    func drawExtendedBackgrounds(in dirtyRect: NSRect, at origin: NSPoint, container: NSTextContainer) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let region = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
            .insetBy(dx: 0, dy: -NotepadMarkdown.quoteVerticalPadding)
        let glyphs = glyphRange(forBoundingRect: region, in: container)
        guard glyphs.length > 0 else { return }
        let visible = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.notepadQuote, in: visible) { value, range, _ in
            guard let decoration = value as? NotepadBlockDecoration else { return }
            var full = NSRange()
            _ = storage.attribute(.notepadQuote, at: range.location, longestEffectiveRange: &full,
                                  in: NSRange(location: 0, length: storage.length))
            let block = self.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            let bounds = self.quoteVisualBounds(for: block, fullBlock: full, depth: decoration.depth)
            self.drawQuote(top: origin.y + bounds.top, bottom: origin.y + bounds.bottom, depth: decoration.depth,
                           originX: origin.x, container: container)
        }

        // Inline code rounded badges (zero hidden backticks -> balanced padding around actual glyphs)
        let inlineFill = NSColor(DSColor.Surface.controlFill)
        let inlineStroke = NSColor(DSColor.Border.default)
        storage.enumerateAttribute(.notepadInlineCode, in: visible) { value, range, _ in
            guard (value as? Bool) == true else { return }
            let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                ?? MarkdownTextStyle.preview.inlineCodeFont
            self.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, lineContainer, lineGlyphs, _ in
                let segment = NSIntersectionRange(glyphs, lineGlyphs)
                guard segment.length > 0 else { return }
                let pill = self.inlineCodePillRect(for: segment, in: lineContainer,
                                                   fragment: fragment, font: font, origin: origin)
                guard pill.width > 0 else { return }
                let path = NSBezierPath(roundedRect: pill, xRadius: Self.inlineCodeRadius, yRadius: Self.inlineCodeRadius)
                inlineFill.setFill()
                path.fill()
                inlineStroke.setStroke()
                path.lineWidth = 0.5
                path.stroke()
            }
        }
    }

    func drawQuote(top: CGFloat, bottom: CGFloat, depth: Int, originX: CGFloat, container: NSTextContainer) {
        let padding = container.lineFragmentPadding
        let width = MarkdownTextStyle.quoteWidth
        let rect = NSRect(x: originX + padding + width / 2, y: top,
                          width: max(0, container.containerSize.width - 2 * padding - width / 2), height: bottom - top)
        if let gradient = NotepadMarkdown.quoteGradient(for: activeScheme), let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            Self.rightRoundedPath(in: rect, radius: DSRadius.sm).addClip()
            gradient.draw(in: rect, angle: 0)
            ctx.restoreGState()
        }
        NotepadMarkdown.quoteBarColor(for: activeScheme).setFill()
        for level in 0..<depth {
            let x = originX + padding + CGFloat(level) * (width + MarkdownTextStyle.quoteGap)
            let bar = NSRect(x: x, y: top, width: width, height: bottom - top)
            NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }

    /// Rounded path with straight left edge (flush behind the vertical quote bar) and soft
    /// rounded right corners so no corner notches poke out behind the left bar.
    static func rightRoundedPath(in rect: NSRect, radius: CGFloat) -> NSBezierPath {
        let r = min(radius, rect.width / 2, rect.height / 2)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - r, y: rect.minY))
        path.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.minY + r),
                       radius: r, startAngle: 270, endAngle: 360, clockwise: false)
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - r))
        path.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.maxY - r),
                       radius: r, startAngle: 0, endAngle: 90, clockwise: false)
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.close()
        return path
    }

    func inlineCodePillRect(for segment: NSRange, in container: NSTextContainer,
                            fragment: NSRect, font: NSFont, origin: NSPoint) -> NSRect {
        let horizontal = boundingRect(forGlyphRange: segment, in: container)
        let baseline = fragment.minY + location(forGlyphAt: segment.location).y
        let bodyFont = NSFont.systemFont(ofSize: DSTypography.Token.body.fontSize)
        let centerY = baseline - defaultBaselineOffset(for: bodyFont) + defaultLineHeight(for: bodyFont) / 2
        let height = defaultLineHeight(for: font) + Self.inlineCodePadY * 2
        // Exclude any trailing `.kern` applied to the final glyph of the inline code run so the
        // right margin stays white space outside the pill instead of stretching the pill.
        var trailingKern: CGFloat = 0
        if let storage = textStorage, segment.length > 0 {
            let lastCharIdx = characterIndexForGlyph(at: NSMaxRange(segment) - 1)
            if lastCharIdx < storage.length,
               let kern = storage.attribute(.kern, at: lastCharIdx, effectiveRange: nil) as? CGFloat {
                trailingKern = max(0, kern)
            }
        }
        let minAllowedX = origin.x + max(0, container.lineFragmentPadding - Self.inlineCodePadX)
        let maxAllowedX = origin.x + container.containerSize.width - max(0, container.lineFragmentPadding - Self.inlineCodePadX)
        let rawMinX = horizontal.minX + origin.x - Self.inlineCodePadX
        let rawMaxX = (horizontal.maxX - trailingKern) + origin.x + Self.inlineCodePadX
        let clampedMinX = max(minAllowedX, rawMinX)
        let clampedMaxX = min(maxAllowedX, rawMaxX)
        return NSRect(
            x: clampedMinX,
            y: centerY - height / 2 + origin.y,
            width: max(0, clampedMaxX - clampedMinX),
            height: height
        )
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        guard glyphsToShow.fitsNotepadLength(numberOfGlyphs) else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visible.fitsNotepadLength(storage.length) else { return }
        let nsText = storage.string as NSString

        // 1. Code block rounded cards
        var drawnCodeIDs = Set<Int>()
        storage.enumerateAttribute(.notepadCodeBlock, in: visible) { value, range, _ in
            guard let decoration = value as? NotepadBlockDecoration,
                  drawnCodeIDs.insert(decoration.id).inserted else { return }
            var fullBlock = NSRange()
            _ = storage.attribute(.notepadCodeBlock, at: range.location, longestEffectiveRange: &fullBlock,
                                  in: NSRange(location: 0, length: storage.length))
            let glyphs = self.glyphRange(forCharacterRange: fullBlock, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let (top, bottom) = self.codeBlockBounds(for: glyphs)
            let padding = container.lineFragmentPadding
            let rect = NSRect(
                x: origin.x + padding,
                y: origin.y + top,
                width: max(0, container.containerSize.width - 2 * padding),
                height: bottom - top
            )
            decoration.color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: MarkdownTextStyle.blockRadius, yRadius: MarkdownTextStyle.blockRadius).fill()
        }

        // 2. List bullets / ordered numbers and task checkboxes (drawn once per paragraph start)
        var offset = nsText.lineRange(for: NSRange(location: visible.location, length: 0)).location
        let limit = NSMaxRange(visible)
        while offset < limit && offset < storage.length {
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            if let mark = storage.attribute(.notepadTask, at: lineRange.location, effectiveRange: nil) as? NSImage,
               let rect = self.taskRect(at: lineRange.location, image: mark, in: container)?.offsetBy(dx: origin.x, dy: origin.y) {
                mark.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else if let marker = storage.attribute(.notepadListMarker, at: lineRange.location, effectiveRange: nil) as? NotepadListMarkerDecoration,
                      let glyph = self.notepadGlyph(at: lineRange.location),
                      let ctx = NSGraphicsContext.current?.cgContext,
                      !marker.text.isEmpty {
                let frag = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let font = marker.text == "•" ? NSFont.systemFont(ofSize: DSTypography.Token.body.fontSize) : Self.numberFont
                let baselineY = self.markerBaselineY(at: lineRange.location, glyph: glyph, font: font)
                let point = CGPoint(x: origin.x + container.lineFragmentPadding + marker.indent,
                                    y: origin.y + frag.minY + baselineY)
                SafeCoreTextDrawing.drawLine(marker.text, in: ctx, atBaseline: point, font: font,
                                             color: marker.color.cgColor, flipped: true)
            }
            let next = NSMaxRange(lineRange)
            if next <= offset { break }
            offset = next
        }

        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
