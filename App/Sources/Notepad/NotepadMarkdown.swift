import AppKit
import SwiftUI
import Theme
import ToolService
import cmark_gfm
import cmark_gfm_extensions

/// Keep Markdown in TextKit's storage, including invisible punctuation. Selection, undo,
/// copy, list edits and persistence therefore all use the same UTF-16 source offsets.
@MainActor
final class NotepadMarkdown: NSObject, @MainActor NSLayoutManagerDelegate {
    private static let replacement = NSAttributedString.Key("NotepadDisplayGlyph")
    private static let zeroWidthSpace: unichar = 0x200B
    private var blockPrefixes: Set<NSRange> = []
    private var markers: [NSRange] = []
    private var revealed: Set<NSRange> = []
    private(set) var linkRanges: [(range: NSRange, url: URL)] = []
    private var source = ""
    var sections: [NotepadSection] = []
    private(set) var blocks: [NotepadCodeBlock] = []
    private var codeContent: [NSRange] = []

    // Cache relative color runs, never document offsets or paragraph attributes.
    private let highlights: NSCache<NSData, NSAttributedString> = {
        let cache = NSCache<NSData, NSAttributedString>()
        cache.countLimit = 64
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    private func highlight(_ code: String, as language: SyntaxLanguage, in styled: NSMutableAttributedString,
                           offset: Int, scheme: ColorScheme) {
        // Exact UTF-8 distinguishes canonically equivalent strings with different UTF-16 lengths.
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
            styled.addAttribute(.foregroundColor, value: color,
                                range: NSRange(location: offset + range.location, length: range.length))
        }
    }

    // TextKit keeps the Markdown characters for copying, undo and cursor offsets.
    // Rasterize the same mark as Settings only once per state and appearance.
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
        let renderer = ImageRenderer(content: SettingsCheckboxMark(isOn: checked, contrast: taskContrast)
            .environment(\.colorScheme, taskScheme))
        renderer.scale = 2
        let image = renderer.nsImage
        taskMarks[checked] = image
        return image
    }

    private(set) var imageRanges: [NSRange] = []
    var hasImages: Bool { !imageRanges.isEmpty }

    func imageBeforeCaret(_ offset: Int) -> NSRange? {
        let text = source as NSString
        for range in imageRanges {
            let end = NSMaxRange(range)
            if offset == end || (offset == end + 1 && end < text.length && text.character(at: end) == 10) {
                return NSRange(location: range.location, length: offset - range.location)
            }
        }
        return nil
    }

    func imageAfterCaret(_ offset: Int) -> NSRange? {
        imageRanges.first { $0.location == offset }
    }

    func hiddenImage(at offset: Int, in editor: NotepadTextView) -> (range: NSRange, rect: NSRect)? {
        guard let storage = editor.textStorage, let layout = editor.layoutManager,
              let container = editor.textContainer else { return nil }
        for range in imageRanges where offset == range.location || offset == NSMaxRange(range) {
            guard range.location < storage.length,
                  storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor == .clear,
                  let image = storage.attribute(.notepadImage, at: range.location, effectiveRange: nil) as? NSImage,
                  let line = layout.notepadLine(at: range.location) else { continue }
            let size = NotepadLayoutManager.previewSize(image, in: container)
            let origin = editor.textContainerOrigin
            let rect = NSRect(x: origin.x + container.lineFragmentPadding, y: origin.y + line.minY + 6,
                              width: size.width, height: size.height)
            return (range, rect)
        }
        return nil
    }

    func isCode(at offset: Int) -> Bool {
        codeContent.contains { $0.location <= offset && offset <= NSMaxRange($0) }
    }

    func caretFont(in editor: NotepadTextView, at offset: Int) -> NSFont {
        // At the start of a heading the typing attributes still describe the
        // preceding paragraph. Hidden Markdown markers may also have tiny fonts.
        if let storage = editor.textStorage {
            for index in [offset, offset - 1] where index >= 0 && index < storage.length {
                if let heading = storage.attribute(.notepadHeadingFont, at: index, effectiveRange: nil) as? NSFont {
                    return heading
                }
            }
        }
        return isCode(at: offset) ? Self.codeFont : NotepadTextView.editorFont
    }

    func link(at offset: Int) -> (range: NSRange, url: URL)? {
        linkRanges.first { NSLocationInRange(offset, $0.range) }
    }

    func isLinkRevealed(_ linkRange: NSRange) -> Bool {
        revealed.contains { NSIntersectionRange($0, linkRange).length > 0 }
    }

    func selectionChanged(in editor: NotepadTextView) {
        guard !editor.hasMarkedText(), editor.string == source else { return }
        if let layout = editor.layoutManager as? NotepadLayoutManager {
            layout.activeSelection = editor.selectedRange()
            layout.activeScheme = editor.editorScheme
        }
        // Never reveal/collapse markers mid-drag: shifting line heights under the pointer
        // tears selections apart. Image selection highlights still redraw immediately.
        if editor.isDragSelecting {
            if hasImages { editor.needsDisplay = true }
            return
        }
        if sections.contains(where: { $0.collapsed && $0.contains(editor.selectedRange()) }) ||
            visibleMarkers(at: editor.selectedRange()) != revealed {
            render(in: editor)
        } else {
            if hasImages { editor.needsDisplay = true }
            updateTypingAttributes(in: editor)
        }
    }

    private func visibleMarkers(at selection: NSRange) -> Set<NSRange> {
        Set(markers.filter { marker in
            if selection.length > 0 { return NSIntersectionRange(selection, marker).length > 0 }
            return selection.location > marker.location && selection.location < NSMaxRange(marker)
        })
    }

    func render(in editor: NotepadTextView) {
        guard !editor.hasMarkedText(), let storage = editor.textStorage else { return }
        source = editor.string
        sections.removeAll(keepingCapacity: true)
        blocks.removeAll(keepingCapacity: true)
        editor.needsLayout = true
        editor.needsDisplay = true
        markers.removeAll(keepingCapacity: true)
        linkRanges.removeAll(keepingCapacity: true)
        imageRanges.removeAll(keepingCapacity: true)
        codeContent.removeAll(keepingCapacity: true)
        blockPrefixes.removeAll(keepingCapacity: true)
        let styled = NSMutableAttributedString(string: source, attributes: editor.baseAttributes())
        if styled.length > 0 {
            parse(styled, editor: editor)
            revealed = visibleMarkers(at: editor.selectedRange())
            for marker in markers {
                if revealed.contains(marker) {
                    // Revealing inline markers inside a heading or code block must preserve
                    // heading typography and block layout instead of resetting to 14pt body.
                    if styled.attribute(.notepadCodeBlock, at: marker.location, effectiveRange: nil) == nil {
                        let headingFont = styled.attribute(.notepadHeadingFont, at: marker.location, effectiveRange: nil) as? NSFont
                        let paragraphStyle = styled.attribute(.paragraphStyle, at: marker.location, effectiveRange: nil)
                        var attrs = editor.baseAttributes()
                        if let headingFont {
                            attrs[.font] = headingFont
                            attrs[.notepadHeadingFont] = headingFont
                        }
                        if let paragraphStyle {
                            attrs[.paragraphStyle] = paragraphStyle
                        }
                        styled.setAttributes(attrs, range: marker)
                    }
                    styled.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: marker)
                } else if styled.attribute(.chatInlineCode, at: marker.location, effectiveRange: nil) != nil {
                    // Let the two delimiters provide the preview's nonbreaking-space padding.
                    styled.addAttribute(Self.replacement, value: unichar(0xA0), range: marker)
                    if marker.location == 0 || (source as NSString).character(at: marker.location - 1) == 10 {
                        styled.addAttribute(.kern, value: -NotepadLayoutManager.inlineGap, range: marker)
                    }
                } else if blockPrefixes.contains(marker) {
                    // Keep the heading's line height and caret even before its first letter.
                    styled.addAttributes([Self.replacement: Self.zeroWidthSpace,
                                          .foregroundColor: NSColor.clear], range: marker)
                } else {
                    // Almost zero advance, but still an insertion position for editing the delimiter.
                    styled.addAttributes([.font: NSFont.systemFont(ofSize: 0.01),
                                          .foregroundColor: NSColor.clear], range: marker)
                }
            }
            applySections(to: styled, selection: editor.selectedRange())
            // Only invalidate changed runs. Replacing the document here would reset the
            // caret, interrupt undo coalescing and force TextKit to lay out the whole note.
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attrs, range, _ in
                // TextKit can split an otherwise identical run around an insertion.
                // Restrict writes to the differing intersections, even in long plain paragraphs.
                let desired = NSDictionary(dictionary: attrs)
                storage.enumerateAttributes(in: range, options: .longestEffectiveRangeNotRequired) { current, part, _ in
                    if !desired.isEqual(to: current) { storage.setAttributes(attrs, range: part) }
                }
            }
            storage.endEditing()
        }
        editor.blockControls.synchronize(in: editor)
        if let layout = editor.layoutManager as? NotepadLayoutManager {
            layout.activeSelection = editor.selectedRange()
            layout.activeScheme = editor.editorScheme
        }
        updateTypingAttributes(in: editor)
    }

    func updateTypingAttributes(in editor: NotepadTextView) {
        var attributes = editor.baseAttributes()
        let selection = editor.selectedRange()
        if selection.length == 0, selection.location > 0, let storage = editor.textStorage,
           selection.location <= storage.length {
            let previous = selection.location - 1
            // Keep the insertion point and IME at heading size even after an inline delimiter.
            if let heading = storage.attribute(.notepadHeadingFont, at: previous, effectiveRange: nil) as? NSFont {
                attributes[.font] = heading
                attributes[.paragraphStyle] = storage.attribute(.paragraphStyle, at: previous, effectiveRange: nil)
            } else if storage.attribute(Self.replacement, at: previous, effectiveRange: nil) as? unichar == Self.zeroWidthSpace {
                attributes[.font] = storage.attribute(.font, at: previous, effectiveRange: nil)
            }
            // Preserve inline formatting (bold, italic, strikethrough, inline code, links)
            // while typing or composing IME inside a formatted span.
            if selection.location < storage.length {
                let prevAttrs = storage.attributes(at: previous, effectiveRange: nil)
                let nextAttrs = storage.attributes(at: selection.location, effectiveRange: nil)
                if let prevFont = prevAttrs[.font] as? NSFont, prevFont.pointSize >= 10,
                   prevAttrs[.foregroundColor] as? NSColor != .clear,
                   !markers.contains(where: { NSLocationInRange(previous, $0) }) {
                    if prevFont.fontDescriptor.symbolicTraits.contains(.bold),
                       let nextFont = nextAttrs[.font] as? NSFont,
                       (nextFont.fontDescriptor.symbolicTraits.contains(.bold) || markers.contains(where: { NSLocationInRange(selection.location, $0) })) {
                        attributes[.font] = prevFont
                    }
                    if let oblique = prevAttrs[.obliqueness],
                       (nextAttrs[.obliqueness] != nil || markers.contains(where: { NSLocationInRange(selection.location, $0) })) {
                        attributes[.obliqueness] = oblique
                    }
                    if let strike = prevAttrs[.strikethroughStyle],
                       (nextAttrs[.strikethroughStyle] != nil || markers.contains(where: { NSLocationInRange(selection.location, $0) })) {
                        attributes[.strikethroughStyle] = strike
                    }
                    if let inlineCode = prevAttrs[.chatInlineCode],
                       (nextAttrs[.chatInlineCode] != nil || markers.contains(where: { NSLocationInRange(selection.location, $0) })) {
                        attributes[.font] = prevFont
                        attributes[.chatInlineCode] = inlineCode
                    }
                }
            }
        }
        if let storage = editor.textStorage, storage.length > 0,
           let content = codeContent.first(where: {
               $0.location <= selection.location && NSMaxRange(selection) <= NSMaxRange($0)
           }) {
            attributes[.font] = Self.codeFont
            attributes[.paragraphStyle] = Self.codeParagraph()
            // Markdown rendering pauses during IME composition. Keep marked text in
            // the same background run, even on an empty line at the end of the note.
            let anchor = min(content.location, storage.length - 1)
            for key in [NSAttributedString.Key.notepadCodeBlock, .notepadOpenFence] {
                attributes[key] = storage.attribute(key, at: anchor, effectiveRange: nil)
            }
        }
        editor.typingAttributes = attributes
    }

    static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private static func codeParagraph() -> NSMutableParagraphStyle {
        let paragraph = NotepadTextView.typography.paragraph(monospaced: true)
        paragraph.firstLineHeadIndent = NotepadCodeBlock.inset
        paragraph.headIndent = NotepadCodeBlock.inset
        paragraph.tailIndent = -NotepadCodeBlock.inset
        paragraph.minimumLineHeight = MarkdownTextStyle.blockVerticalInset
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

    private func parse(_ styled: NSMutableAttributedString, editor: NotepadTextView) {
        let scheme = editor.editorScheme
        let typography = NotepadTextView.typography
        guard let document = Self.document(for: source) else { return }
        defer { cmark_node_free(document) }
        guard let iterator = cmark_iter_new(document) else { return }
        defer { cmark_iter_free(iterator) }
        var quoteOrdinal = 0
        let positions = SourcePositions(source)
        let text = source as NSString
        while true {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { break }
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator),
                  let range = positions.range(of: node) else { continue }
            let start = range.location
            let end = NSMaxRange(range)
            // A Markdown separator line already occupies space in TextKit. Give it the
            // preview's paragraph gap without changing the source or the active empty line.
            var followsBlankLine = false
            if cmark_node_parent(node) == document, start > 1 {
                let previous = text.lineRange(for: NSRange(location: start - 1, length: 0))
                if previous.length <= 2, text.substring(with: previous).allSatisfy(\.isNewline) {
                    followsBlankLine = true
                    let gap = NSMutableParagraphStyle()
                    gap.maximumLineHeight = MarkdownTextStyle.paragraphGap
                    styled.addAttribute(.paragraphStyle, value: gap, range: previous)
                }
            }
            switch cmark_node_get_type(node) {
            case CMARK_NODE_HEADING:
                let level = Int(cmark_node_get_heading_level(node))
                // CommonMark accepts a bare run of hashes as an empty heading.
                // In an editor the user is still typing the prefix until the space.
                if text.character(at: start) == 35 {
                    guard hasSeparator(at: start + level, in: text) else { continue }
                    let prefix = NSRange(location: start, length: level + 1)
                    blockPrefixes.insert(prefix)
                    markers.append(prefix)
                } else {
                    // cmark treats a single dash after a paragraph as a Setext underline.
                    // Keep the previous line intact while starting a list.
                    let lastLine = text.lineRange(for: NSRange(location: end - 1, length: 0))
                    let underline = text.substring(with: lastLine).trimmingCharacters(in: .whitespacesAndNewlines)
                    if underline == "-" || underline == "=" {
                        let dash = text.range(of: "-", range: lastLine)
                        if dash.location != NSNotFound, hasSeparator(at: NSMaxRange(dash), in: text) {
                            styled.addAttribute(Self.replacement, value: unichar(0x2022), range: dash)
                        }
                        continue
                    }
                }
                let headingLineStart = text.lineRange(for: NSRange(location: start, length: 0)).location
                let paragraph = typography.paragraph()
                if let existing = styled.attribute(.paragraphStyle, at: headingLineStart, effectiveRange: nil) as? NSParagraphStyle {
                    paragraph.firstLineHeadIndent = existing.firstLineHeadIndent
                    paragraph.headIndent = existing.headIndent
                }
                if start > 1, text.character(at: start - 2) != 10 {
                    paragraph.paragraphSpacingBefore = MarkdownTextStyle.headingTop
                }
                paragraph.paragraphSpacing = MarkdownTextStyle.headingBottom
                if cmark_node_parent(node) == document {
                    let collapsed = editor.textStorage?.attribute(.notepadCollapsed, at: start, effectiveRange: nil) as? Bool
                    sections.append(NotepadSection(heading: range, level: level, collapsed: collapsed == true))
                }
                let size: CGFloat = [22, 19, 17, 16, 15, 14.5][level - 1]
                let font = MarkdownTextStyle(fontSize: size).headingFont
                styled.addAttributes([.font: font, .notepadHeadingFont: font], range: range)
                styled.addAttribute(.paragraphStyle, value: paragraph,
                                    range: NSRange(location: headingLineStart, length: end - headingLineStart))
            case CMARK_NODE_STRONG, CMARK_NODE_EMPH:
                let bold = cmark_node_get_type(node) == CMARK_NODE_STRONG
                let font = styled.attribute(.font, at: start, effectiveRange: nil) as? NSFont ?? NotepadTextView.editorFont
                if bold {
                    styled.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: range)
                } else {
                    // CJK fallback faces often have no italic variant.
                    styled.addAttribute(.obliqueness, value: 0.2, range: range)
                }
                hidePair(in: range, width: bold ? 2 : 1)
            case CMARK_NODE_IMAGE:
                // Standalone images are atomic rendered blocks: never reveal raw
                // `![alt](NotepadImages/UUID.ext)` text when selected or traversed.
                let imageLine = text.lineRange(for: NSRange(location: start, length: 0))
                let leadingSlice = text.substring(with: NSRange(location: imageLine.location, length: start - imageLine.location))
                let lineContentEnd = {
                    var idx = NSMaxRange(imageLine)
                    if idx > imageLine.location, text.character(at: idx - 1) == 10 { idx -= 1 }
                    if idx > imageLine.location, text.character(at: idx - 1) == 13 { idx -= 1 }
                    return idx
                }()
                guard leadingSlice.allSatisfy({ $0 == " " || $0 == "\t" }),
                      end <= lineContentEnd,
                      text.substring(with: NSRange(location: end, length: lineContentEnd - end)).allSatisfy({ $0 == " " || $0 == "\t" }),
                      let destination = cmark_node_get_url(node),
                      let image = editor.images?.preview(for: String(cString: destination), in: editor),
                      let container = editor.textContainer else { continue }
                let atomicRange = NSRange(location: imageLine.location, length: lineContentEnd - imageLine.location)
                let size = NotepadLayoutManager.previewSize(image, in: container)
                let paragraph = NSMutableParagraphStyle()
                paragraph.minimumLineHeight = ceil(size.height) + 12
                styled.addAttributes([.notepadImage: image,
                                      .paragraphStyle: paragraph,
                                      Self.replacement: Self.zeroWidthSpace,
                                      .foregroundColor: NSColor.clear], range: atomicRange)
                imageRanges.append(atomicRange)
            case CMARK_NODE_LINK:
                styled.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                      .foregroundColor: ThemeColor.kTextLink.nsColor(for: scheme)], range: range)
                if let rawDestination = cmark_node_get_url(node),
                   let url = URL(string: String(cString: rawDestination)),
                   let urlScheme = url.scheme?.lowercased(),
                   ["http", "https", "mailto", "asky"].contains(urlScheme) {
                    linkRanges.append((range: range, url: url))
                }
                if text.character(at: start) == 91,
                   let last = cmark_node_last_child(node), let label = positions.range(of: last),
                   NSMaxRange(label) < end, text.character(at: NSMaxRange(label)) == 93 {
                    markers.append(NSRange(location: start, length: 1))
                    markers.append(NSRange(location: NSMaxRange(label), length: end - NSMaxRange(label)))
                }
            case CMARK_NODE_CODE:
                // cmark omits the backticks from inline code source positions.
                var width = 0
                while start > width, end + width < text.length,
                      text.character(at: start - width - 1) == 96, text.character(at: end + width) == 96 {
                    width += 1
                }
                let padded = width > 0 ? NSRange(location: start - 1, length: range.length + 2) : range
                styled.addAttributes([.font: typography.inlineCodeFont,
                                      .chatInlineCode: ThemeColor.kBackgroundNeutral.nsColor(for: scheme)], range: padded)
                if width > 0 { hidePair(in: padded, width: 1) }
                if width > 1 {
                    hidePair(in: NSRange(location: start - width, length: range.length + 2 * width), width: width - 1)
                }
            case CMARK_NODE_CODE_BLOCK:
                var block = range
                var content = range
                let firstLine = text.lineRange(for: NSRange(location: start, length: 0))
                let opening = text.substring(with: firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
                var pendingFence = false
                var closingLine: NSRange?
                if opening.hasPrefix("```") || opening.hasPrefix("~~~") {
                    // Leave an unfinished opening fence visible until Space or Return.
                    let first = text.substring(with: firstLine).drop(while: { $0 == " " || $0 == "\t" })
                    guard first.contains(where: { $0.isWhitespace }) else { continue }
                    if first.last?.isNewline == false {
                        // A pasted or restored fence followed by a space has no body line yet.
                        guard opening.allSatisfy({ $0 == opening.first }) else { continue }
                        pendingFence = true
                    }
                    content.location = NSMaxRange(firstLine)
                    content.length = max(0, end - content.location)
                    let lastLine = text.lineRange(for: NSRange(location: end - 1, length: 0))
                    let closing = text.substring(with: lastLine).trimmingCharacters(in: .whitespacesAndNewlines)
                    let fenceLength = opening.prefix { $0 == opening.first }.count
                    if lastLine != firstLine, closing.count >= fenceLength, closing.allSatisfy({ $0 == opening.first }) {
                        closingLine = lastLine
                        content.length = lastLine.location - content.location
                    } else {
                        // An unclosed fence extends to EOF, including any trailing blank lines
                        // and the extra line fragment TextKit draws for the live caret.
                        block.length = text.length - start
                        content.length = text.length - content.location
                        styled.addAttribute(.notepadOpenFence, value: true, range: block)
                    }
                }
                let fencedCode = content.location > start
                    ? NotepadCodeBlock(text: text, opening: firstLine, content: content, closing: closingLine)
                    : nil
                codeContent.append(fencedCode?.body ?? content)
                styled.addAttributes([.font: Self.codeFont, .paragraphStyle: Self.codeParagraph(),
                                      .notepadCodeBlock: NotepadBlockDecoration(id: codeContent.count, color: ThemeColor.kBackgroundNeutral.nsColor(for: scheme))],
                                     range: block)
                var language: SyntaxLanguage?
                if let code = fencedCode {
                    if !pendingFence { blocks.append(code) }
                    language = code.language
                    // Hidden fence lines supply the insets. Keep paragraph gaps outside the fill.
                    let header = Self.codeParagraph()
                    if !pendingFence { header.minimumLineHeight = NotepadCodeBlock.headerHeight }
                    if firstLine.location > 0 && !followsBlankLine {
                        header.paragraphSpacingBefore = MarkdownTextStyle.paragraphGap
                    }
                    // The final insertion line has no trailing line spacing. Split it across the insets.
                    if closingLine == nil { header.minimumLineHeight += header.lineSpacing / 2 }
                    header.lineSpacing = 0
                    if pendingFence {
                        header.paragraphSpacingBefore += header.minimumLineHeight
                        styled.addAttributes([.font: NotepadTextView.editorFont,
                                              Self.replacement: Self.zeroWidthSpace,
                                              .foregroundColor: NSColor.clear,
                                              .notepadPendingFence: header.minimumLineHeight], range: firstLine)
                    } else {
                        // Fences stay permanently atomic; language is changed via the native picker.
                        styled.addAttributes([.font: NSFont.systemFont(ofSize: 0.01),
                                              .foregroundColor: NSColor.clear], range: firstLine)
                    }
                    if let closingLine {
                        let footer = Self.codeParagraph()
                        footer.lineSpacing = 0
                        if content.length == 0 {
                            // Adjacent fences have no body line of their own.
                            footer.minimumLineHeight += Self.codeFont.pointSize
                        }
                        let next = NSMaxRange(closingLine)
                        let endsWithNewline = closingLine.length > 0 &&
                            (text.character(at: next - 1) == 10 || text.character(at: next - 1) == 13)
                        // Keep the paragraph gap below the closing fence on empty/trailing lines too,
                        // unless the next line is a compressed blank separator before a sibling block.
                        var followedByCompressedBlankLine = false
                        if cmark_node_parent(node) == document,
                           let sibling = cmark_node_next(node),
                           let siblingRange = positions.range(of: sibling),
                           next < text.length {
                            let blankLine = text.lineRange(for: NSRange(location: next, length: 0))
                            if blankLine.length <= 2,
                               text.substring(with: blankLine).allSatisfy(\.isNewline),
                               siblingRange.location > 1,
                               text.lineRange(for: NSRange(location: siblingRange.location - 1, length: 0)) == blankLine {
                                followedByCompressedBlankLine = true
                            }
                        }
                        if endsWithNewline && !followedByCompressedBlankLine {
                            footer.paragraphSpacing = MarkdownTextStyle.paragraphGap
                        }
                        styled.addAttributes([.paragraphStyle: footer,
                                              .font: NSFont.systemFont(ofSize: 0.01),
                                              .foregroundColor: NSColor.clear], range: closingLine)
                    }
                    styled.addAttribute(.paragraphStyle, value: header, range: firstLine)
                }
                if content.length > 0, content.length <= SyntaxHighlighter.maxLength {
                    let code = text.substring(with: content)
                    if let resolved = language ?? NotepadCodeBlock.automaticLanguage(for: code) {
                        highlight(code, as: resolved, in: styled, offset: content.location, scheme: scheme)
                    }
                }
            case CMARK_NODE_ITEM:
                var markerStart = start
                while markerStart < end && hasSeparator(at: markerStart, in: text) { markerStart += 1 }
                guard markerStart < end else { continue }
                let bullet = [42, 43, 45].contains(text.character(at: markerStart))
                guard !bullet || hasSeparator(at: markerStart + 1, in: text) else { continue }
                let lineStart = text.lineRange(for: NSRange(location: markerStart, length: 0)).location
                var leadingColumns = 0
                var indentIdx = lineStart
                while indentIdx < markerStart {
                    let ch = text.character(at: indentIdx)
                    if ch == 9 { leadingColumns += 2 } else if ch == 32 { leadingColumns += 1 } else { break }
                    indentIdx += 1
                }
                let visualLevel = max(listDepth(of: node) - 1, leadingColumns / 2)
                let nestIndent = CGFloat(visualLevel) * 18
                if visualLevel > 0, markerStart > lineStart {
                    let leading = NSRange(location: lineStart, length: markerStart - lineStart)
                    if text.substring(with: leading).allSatisfy({ $0 == " " || $0 == "\t" }) {
                        blockPrefixes.insert(leading)
                        markers.append(leading)
                    }
                }
                let paragraph = typography.paragraph()
                let quoteIndent: CGFloat
                if styled.attribute(.notepadQuote, at: lineStart, effectiveRange: nil) != nil,
                   let existing = styled.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil) as? NSParagraphStyle {
                    quoteIndent = existing.headIndent
                } else {
                    quoteIndent = 0
                }
                let baseIndent = quoteIndent + nestIndent
                if cmark_node_next(node) != nil { paragraph.paragraphSpacing = MarkdownTextStyle.listGap }
                if bullet {
                    var bracket = markerStart + 1
                    while bracket < end && hasSeparator(at: bracket, in: text) { bracket += 1 }
                    if bracket + 2 < end, text.character(at: bracket) == 91, text.character(at: bracket + 2) == 93,
                       String(cString: cmark_node_get_type_string(node)) == "tasklist",
                       let image = taskMark(checked: cmark_gfm_extensions_get_tasklist_item_checked(node), editor: editor) {
                        let content = bracket + 3
                        let prefix = NSRange(location: markerStart, length: content - markerStart + (hasSeparator(at: content, in: text) ? 1 : 0))
                        blockPrefixes.insert(prefix)
                        markers.append(prefix)
                        // Brackets can retain an advance in fallback fonts even with zero-width glyphs.
                        styled.addAttribute(.font, value: NSFont.systemFont(ofSize: 0.01),
                                            range: NSRange(location: bracket, length: 3))
                        paragraph.firstLineHeadIndent = baseIndent + NotepadLayoutManager.taskIndent
                        paragraph.headIndent = baseIndent + NotepadLayoutManager.taskIndent
                        // The attribute sits exactly on the one character changed by a click.
                        styled.addAttribute(.notepadTask, value: image, range: NSRange(location: bracket + 1, length: 1))
                    } else {
                        let width = ("• " as NSString).size(withAttributes: [.font: NotepadTextView.editorFont]).width
                        paragraph.headIndent = baseIndent + MarkdownTextStyle.bulletWidth + MarkdownTextStyle.markerGap
                        paragraph.firstLineHeadIndent = max(baseIndent, paragraph.headIndent - width)
                        styled.addAttribute(Self.replacement, value: unichar(0x2022), range: NSRange(location: markerStart, length: 1))
                    }
                } else {
                    var markerEnd = markerStart
                    while markerEnd < end, let ch = UnicodeScalar(text.character(at: markerEnd)),
                          ch.value >= 48 && ch.value <= 57 {
                        markerEnd += 1
                    }
                    if markerEnd < end, [46, 41].contains(text.character(at: markerEnd)) {
                        markerEnd += 1
                        if hasSeparator(at: markerEnd, in: text) { markerEnd += 1 }
                        let prefixText = text.substring(with: NSRange(location: markerStart, length: markerEnd - markerStart))
                        let markerWidth = ceil((prefixText as NSString).size(withAttributes: [.font: NotepadTextView.editorFont]).width)
                        paragraph.firstLineHeadIndent = baseIndent
                        paragraph.headIndent = baseIndent + markerWidth
                    } else if baseIndent > 0 {
                        paragraph.firstLineHeadIndent = baseIndent
                        paragraph.headIndent = baseIndent
                    }
                }
                styled.addAttribute(.paragraphStyle, value: paragraph,
                                    range: NSRange(location: lineStart, length: end - lineStart))
            case CMARK_NODE_BLOCK_QUOTE:
                guard hasSeparator(at: start + 1, in: text) else { continue }
                quoteOrdinal += 1
                let quoteLineStart = text.lineRange(for: NSRange(location: start, length: 0)).location
                let paragraph = typography.paragraph()
                paragraph.firstLineHeadIndent = MarkdownTextStyle.quoteWidth + MarkdownTextStyle.quoteGap
                paragraph.headIndent = paragraph.firstLineHeadIndent
                styled.addAttributes([.foregroundColor: ThemeColor.kTextSubtle.nsColor(for: scheme),
                                      .notepadQuote: NotepadBlockDecoration(id: quoteOrdinal, color: ThemeColor.kBorderIntense.nsColor(for: scheme))],
                                     range: range)
                styled.addAttribute(.paragraphStyle, value: paragraph,
                                    range: NSRange(location: quoteLineStart, length: end - quoteLineStart))
                var offset = start
                while offset < end {
                    if text.character(at: offset) == 62 {
                        if hasSeparator(at: offset + 1, in: text) {
                            let prefix = NSRange(location: offset, length: 2)
                            blockPrefixes.insert(prefix)
                            markers.append(prefix)
                        } else if offset > start,
                                  offset + 1 >= text.length || text.character(at: offset + 1) == 10 || text.character(at: offset + 1) == 13 {
                            let prefix = NSRange(location: offset, length: 1)
                            blockPrefixes.insert(prefix)
                            markers.append(prefix)
                        }
                    }
                    offset = NSMaxRange(text.lineRange(for: NSRange(location: offset, length: 0)))
                }
            case CMARK_NODE_THEMATIC_BREAK:
                let hrLineStart = text.lineRange(for: NSRange(location: start, length: 0)).location
                blockPrefixes.insert(range)
                markers.append(range)
                let paragraph = typography.paragraph()
                paragraph.minimumLineHeight = 16
                styled.addAttribute(.notepadDivider, value: ThemeColor.kBorder.nsColor(for: scheme), range: range)
                styled.addAttribute(.paragraphStyle, value: paragraph,
                                    range: NSRange(location: hrLineStart, length: end - hrLineStart))
            case CMARK_NODE_TEXT, CMARK_NODE_PARAGRAPH, CMARK_NODE_LIST:
                continue
            default:
                if String(cString: cmark_node_get_type_string(node)) == "strikethrough" {
                    styled.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                    hidePair(in: range, width: text.substring(with: range).hasPrefix("~~") ? 2 : 1)
                }
            }
        }
    }

    private func listDepth(of node: UnsafeMutablePointer<cmark_node>) -> Int {
        var depth = 0
        var current = cmark_node_parent(node)
        while let parent = current {
            if cmark_node_get_type(parent) == CMARK_NODE_LIST { depth += 1 }
            current = cmark_node_parent(parent)
        }
        return max(1, depth)
    }

    private func hasSeparator(at index: Int, in text: NSString) -> Bool {
        guard index < text.length else { return false }
        let character = text.character(at: index)
        return character == 32 || character == 9
    }

    private func hidePair(in range: NSRange, width: Int) {
        guard range.length > 2 * width else { return }
        markers.append(NSRange(location: range.location, length: width))
        markers.append(NSRange(location: NSMaxRange(range) - width, length: width))
    }

    // Substitute marker glyphs at layout time only. The backing characters stay editable.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>, font: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }
        var updated: [CGGlyph]?
        let hasFolds = sections.contains(where: \.collapsed)
        var properties: [NSLayoutManager.GlyphProperty]?
        for i in 0..<glyphRange.length {
            guard charIndexes[i] >= 0, charIndexes[i] < storage.length else { continue }
            if hasFolds, storage.attribute(.notepadHidden, at: charIndexes[i], effectiveRange: nil) != nil {
                if properties == nil { properties = Array(UnsafeBufferPointer(start: props, count: glyphRange.length)) }
                properties?[i] = .null
                continue
            }
            guard var character = storage.attribute(Self.replacement, at: charIndexes[i], effectiveRange: nil) as? unichar else { continue }
            var glyph: CGGlyph = 0
            if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) {
                if updated == nil { updated = Array(UnsafeBufferPointer(start: glyphs, count: glyphRange.length)) }
                updated?[i] = glyph
            } else if character == Self.zeroWidthSpace {
                // CJK/emoji fallback fonts (e.g. PingFang SC) lack a 0x200B glyph; suppress width cleanly.
                if properties == nil { properties = Array(UnsafeBufferPointer(start: props, count: glyphRange.length)) }
                properties?[i] = .null
            }
        }
        if let properties {
            let result = updated ?? Array(UnsafeBufferPointer(start: glyphs, count: glyphRange.length))
            layoutManager.setGlyphs(result, properties: properties, characterIndexes: charIndexes, font: font, forGlyphRange: glyphRange)
        } else if let updated {
            layoutManager.setGlyphs(updated, properties: props, characterIndexes: charIndexes, font: font, forGlyphRange: glyphRange)
        } else {
            return 0
        }
        return glyphRange.length
    }
}

/// cmark columns are one-based UTF-8 bytes (inclusive end). TextKit uses UTF-16.
private struct SourcePositions {
    private var lines = [0]
    private var offsets: [Int] = []

    init(_ text: String) {
        offsets.reserveCapacity(text.utf8.count + 1)
        var utf16 = 0
        var previousCR = false
        for scalar in text.unicodeScalars {
            let width = scalar.utf8.count
            if scalar == "\n", previousCR { lines.removeLast() }
            if scalar == "\r" || scalar == "\n" { lines.append(offsets.count + width) }
            previousCR = scalar == "\r"
            for _ in 0..<width { offsets.append(utf16) }
            utf16 += scalar.utf16.count
        }
        offsets.append(utf16)
    }

    func range(of node: UnsafeMutablePointer<cmark_node>) -> NSRange? {
        let first = Int(cmark_node_get_start_line(node)) - 1
        let last = Int(cmark_node_get_end_line(node)) - 1
        guard lines.indices.contains(first), lines.indices.contains(last) else { return nil }
        let start = lines[first] + Int(cmark_node_get_start_column(node)) - 1
        let end = lines[last] + Int(cmark_node_get_end_column(node))
        guard offsets.indices.contains(start), offsets.indices.contains(end), offsets[end] > offsets[start] else { return nil }
        return NSRange(location: offsets[start], length: offsets[end] - offsets[start])
    }
}

extension NSAttributedString.Key {
    static let notepadPendingFence = Self("NotepadPendingFence")
    static let notepadOpenFence = Self("NotepadOpenFence")
    static let notepadCodeBlock = Self("NotepadCodeBlock")
    static let notepadImage = Self("NotepadImage")
}

private final class NotepadBlockDecoration: NSObject {
    let id: Int
    let color: NSColor

    init(id: Int, color: NSColor) {
        self.id = id
        self.color = color
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NotepadBlockDecoration else { return false }
        return id == other.id && color.isEqual(other.color)
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(id)
        hasher.combine(color)
        return hasher.finalize()
    }
}

private extension NSAttributedString.Key {
    static let notepadTask = Self("NotepadTask")
    static let notepadHeadingFont = Self("NotepadHeadingFont")
    static let notepadQuote = Self("NotepadQuote")
    static let notepadDivider = Self("NotepadDivider")
}

extension NSLayoutManager {
    // Callers lay out the container or viewport first. Never ask a suppressed
    // character or the end-of-document sentinel for line fragment geometry.
    func notepadGlyph(at index: Int) -> Int? {
        guard let storage = textStorage, index >= 0, index < storage.length,
              storage.attribute(.notepadHidden, at: index, effectiveRange: nil) == nil else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph >= 0, glyph < numberOfGlyphs else { return nil }
        return glyph
    }

    func notepadLine(at index: Int) -> NSRect? {
        guard let glyph = notepadGlyph(at: index) else { return nil }
        return lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }
}

/// Draw block decorations below the shared inline backgrounds and native selection.
final class NotepadLayoutManager: MarkdownLayoutManager {
    static let inlineGap: CGFloat = 4
    override var inlineCodeOuterGap: CGFloat { Self.inlineGap }
    var activeSelection = NSRange(location: NSNotFound, length: 0)
    var activeScheme: ColorScheme = .light

    static let taskIndent = SettingsCheckboxMark.size + 8

    private func taskRect(at index: Int, image: NSImage) -> NSRect? {
        guard let glyph = notepadGlyph(at: index) else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = location(forGlyphAt: glyph)
        let capHeight = NSFont.systemFont(ofSize: image.size.height).capHeight
        return NSRect(x: round(line.minX + baseline.x - Self.taskIndent),
                      y: round(line.minY + baseline.y - (capHeight + image.size.height) / 2),
                      width: image.size.width, height: image.size.height)
    }

    // Look only at the clicked visual line, including when a long item wraps.
    func taskIndex(at point: NSPoint) -> Int? {
        guard let storage = textStorage, storage.length > 0, let container = textContainers.first else { return nil }
        ensureLayout(for: container)
        let glyph = glyphIndex(for: point, in: container)
        guard glyph < numberOfGlyphs else { return nil }
        var line = NSRange()
        _ = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        guard line.length > 0, line.fitsNotepadLength(numberOfGlyphs) else { return nil }
        let characters = characterRange(forGlyphRange: line, actualGlyphRange: nil)
        guard characters.fitsNotepadLength(storage.length) else { return nil }
        var index: Int?
        storage.enumerateAttribute(.notepadTask, in: characters) { value, range, stop in
            guard let image = value as? NSImage, self.taskRect(at: range.location, image: image)?.contains(point) == true else { return }
            index = range.location
            stop.pointee = true
        }
        return index
    }

    static func previewSize(_ image: NSImage, in container: NSTextContainer) -> NSSize {
        let width = max(1, container.containerSize.width - 2 * container.lineFragmentPadding)
        let scale = min(1, width / image.size.width, 360 / image.size.height)
        return NSSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    func blockBounds(for glyphs: NSRange, open: Bool) -> (top: CGFloat, bottom: CGFloat) {
        guard glyphs.length > 0, glyphs.fitsNotepadLength(numberOfGlyphs) else { return (0, 0) }
        var top = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
        if open, let storage = textStorage, case let index = characterIndexForGlyph(at: glyphs.location),
           index < storage.length, let inset = storage.attribute(.notepadPendingFence, at: index, effectiveRange: nil) as? CGFloat {
            top -= inset
        }
        var bottom = lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY
        if open {
            bottom = max(bottom, extraLineFragmentRect.maxY) + MarkdownTextStyle.blockVerticalInset
            bottom = max(bottom, top + 2 * MarkdownTextStyle.blockVerticalInset + 22)
        }
        return (top, bottom)
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        if let storage = textStorage, charRange.length > 0, charRange.fitsNotepadLength(storage.length) {
            var allImages = true
            storage.enumerateAttribute(.notepadImage, in: charRange) { value, _, stop in
                if value == nil {
                    allImages = false
                    stop.pointee = true
                }
            }
            if allImages { return }
        }
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        guard glyphsToShow.fitsNotepadLength(numberOfGlyphs) else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visible.fitsNotepadLength(storage.length) else { return }
        storage.enumerateAttribute(.notepadTask, in: visible) { value, range, _ in
            guard let image = value as? NSImage,
                  let rect = self.taskRect(at: range.location, image: image)?.offsetBy(dx: origin.x, dy: origin.y) else { return }
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        storage.enumerateAttribute(.notepadDivider, in: visible) { value, range, _ in
            guard let color = value as? NSColor,
                  storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor == .clear else { return }
            guard let line = self.notepadLine(at: range.location) else { return }
            let padding = container.lineFragmentPadding
            let rect = NSRect(x: origin.x + padding, y: round(origin.y + line.midY),
                              width: max(0, container.containerSize.width - 2 * padding), height: 1)
            color.setFill()
            rect.fill()
        }
        for key in [NSAttributedString.Key.notepadCodeBlock, .notepadQuote] {
            storage.enumerateAttribute(key, in: visible) { value, range, _ in
                guard let decoration = value as? NotepadBlockDecoration else { return }
                let color = decoration.color
                // A dirty rect may start in the middle of a block. Round only its actual ends.
                var block = NSRange()
                _ = storage.attribute(key, at: range.location, longestEffectiveRange: &block,
                                      in: NSRange(location: 0, length: storage.length))
                let glyphs = self.glyphRange(forCharacterRange: block, actualCharacterRange: nil)
                guard glyphs.length > 0 else { return }
                let quote = key == .notepadQuote
                let open = !quote && storage.attribute(.notepadOpenFence, at: range.location, effectiveRange: nil) != nil
                let (top, bottom) = self.blockBounds(for: glyphs, open: open)
                let padding = container.lineFragmentPadding
                let rect = NSRect(x: origin.x + padding, y: origin.y + top,
                                  width: quote ? MarkdownTextStyle.quoteWidth : container.containerSize.width - 2 * padding,
                                  height: bottom - top)
                let radius = quote ? rect.width / 2 : MarkdownTextStyle.blockRadius
                color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        // Draw images after selection backgrounds so native rounded selection tint
        // cleanly overlays the image instead of a raw rectangular text highlight.
        let selection = activeSelection
        let editorScheme = activeScheme
        let loadingPlaceholder = NotepadImages.loadingPlaceholder
        let brokenPlaceholder = NotepadImages.brokenPlaceholder
        storage.enumerateAttribute(.notepadImage, in: visible) { value, range, _ in
            guard let image = value as? NSImage else { return }
            guard let line = self.notepadLine(at: range.location) else { return }
            let size = Self.previewSize(image, in: container)
            let rect = NSRect(x: origin.x + container.lineFragmentPadding, y: origin.y + line.minY + 6,
                              width: size.width, height: size.height)
            let clip = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            if image === loadingPlaceholder || image === brokenPlaceholder {
                ThemeColor.kBackgroundNeutral.nsColor(for: editorScheme).setFill()
                clip.fill()
                let icon = MingCute.image("photo", size: 22)
                let iconRect = NSRect(x: round(rect.midX - 11), y: round(rect.midY - 11), width: 22, height: 22)
                let tint = (image === brokenPlaceholder ? ThemeColor.kTextSubtlest : ThemeColor.kIconSubtle)
                    .nsColor(for: editorScheme)
                let tinted = NSImage(size: iconRect.size, flipped: false) { drawRect in
                    icon.draw(in: drawRect)
                    tint.setFill()
                    drawRect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                if image === brokenPlaceholder {
                    let slash = NSBezierPath()
                    slash.move(to: NSPoint(x: iconRect.minX + 2, y: iconRect.minY + 2))
                    slash.line(to: NSPoint(x: iconRect.maxX - 2, y: iconRect.maxY - 2))
                    slash.lineWidth = 1.6
                    slash.lineCapStyle = .round
                    tint.setStroke()
                    slash.stroke()
                }
            } else {
                clip.addClip()
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if selection.length > 0, NSIntersectionRange(selection, range).length > 0 {
                let accent = NSColor.controlAccentColor
                accent.withAlphaComponent(0.18).setFill()
                clip.fill()
                let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
                border.lineWidth = 2
                accent.withAlphaComponent(0.85).setStroke()
                border.stroke()
            }
        }
    }
}
