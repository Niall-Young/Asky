import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService
import cmark_gfm
import cmark_gfm_extensions

// MARK: - Semantic Keys

extension NSAttributedString.Key {
    static let notepadBlock = Self("NotepadBlockStyle")
    static let notepadBold = Self("NotepadBold")
    static let notepadItalic = Self("NotepadItalic")
    static let notepadInlineCode = Self("NotepadInlineCode")
    static let notepadLink = Self("NotepadLink")
    static let notepadCodeBlock = Self("NotepadCodeBlock")
    static let notepadQuote = Self("NotepadQuote")
    static let notepadTask = Self("NotepadTask")
    static let notepadListMarker = Self("NotepadListMarker")
}

// MARK: - Semantic Block Model

/// Strongly-typed paragraph semantics stored directly in `NSTextStorage`.
/// No raw Markdown syntax characters (`# `, `- [ ] `, `> `, `` ``` ``) exist in the editable buffer.
final class NotepadBlockStyle: NSObject, NSCopying, @unchecked Sendable {
    enum Kind: Hashable {
        case body
        case heading(level: Int)
        case bullet(level: Int)
        case ordered(level: Int, number: Int)
        case task(level: Int, checked: Bool)
        case quote(depth: Int)
        case codeBlock(id: String, language: String?)
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
        super.init()
    }

    static let body = NotepadBlockStyle(.body)

    func copy(with zone: NSZone? = nil) -> Any {
        NotepadBlockStyle(kind)
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NotepadBlockStyle else { return false }
        return kind == other.kind
    }

    override var hash: Int { kind.hashValue }

    var isList: Bool {
        switch kind {
        case .bullet, .ordered, .task: true
        default: false
        }
    }

    var listLevel: Int? {
        switch kind {
        case let .bullet(level), let .ordered(level, _), let .task(level, _): level
        default: nil
        }
    }

    var headingLevel: Int? {
        if case let .heading(level) = kind { return level }
        return nil
    }

    var codeBlockID: String? {
        if case let .codeBlock(id, _) = kind { return id }
        return nil
    }

    var codeBlockLanguage: String? {
        if case let .codeBlock(_, lang) = kind { return lang }
        return nil
    }

    var isCodeBlock: Bool { codeBlockID != nil }

    var quoteDepth: Int? {
        if case let .quote(depth) = kind { return depth }
        return nil
    }

    func withListLevel(_ level: Int) -> NotepadBlockStyle {
        let clamped = max(0, min(6, level))
        switch kind {
        case .bullet: return NotepadBlockStyle(.bullet(level: clamped))
        case let .ordered(_, number): return NotepadBlockStyle(.ordered(level: clamped, number: number))
        case let .task(_, checked): return NotepadBlockStyle(.task(level: clamped, checked: checked))
        default: return self
        }
    }

    func withOrderedNumber(_ number: Int) -> NotepadBlockStyle {
        if case let .ordered(level, _) = kind {
            return NotepadBlockStyle(.ordered(level: level, number: max(1, number)))
        }
        return self
    }

    func toggledTask() -> NotepadBlockStyle {
        if case let .task(level, checked) = kind {
            return NotepadBlockStyle(.task(level: level, checked: !checked))
        }
        return self
    }

    func withCodeLanguage(_ language: String?) -> NotepadBlockStyle {
        if case let .codeBlock(id, _) = kind {
            return NotepadBlockStyle(.codeBlock(id: id, language: language))
        }
        return self
    }
}

// MARK: - Atomic Native Attachments (1-char U+FFFC, never shatter into raw Markdown)

@MainActor
final class NotepadImageAttachment: NSTextAttachment {
    let path: String
    let alt: String
    var previewImage: NSImage {
        didSet { imageCell.previewImage = previewImage }
    }
    var containerWidth: CGFloat {
        didSet { imageCell.containerWidth = containerWidth }
    }
    var colorScheme: ColorScheme {
        didSet { imageCell.colorScheme = colorScheme }
    }

    private let imageCell: NotepadImageAttachmentCell

    init(path: String, alt: String, preview: NSImage, containerWidth: CGFloat, scheme: ColorScheme) {
        self.path = path
        self.alt = alt
        self.previewImage = preview
        self.containerWidth = containerWidth
        self.colorScheme = scheme
        self.imageCell = NotepadImageAttachmentCell(preview: preview, containerWidth: containerWidth, scheme: scheme)
        super.init(data: nil, ofType: nil)
        self.attachmentCell = imageCell
        self.imageCell.owner = self
    }

    required init?(coder: NSCoder) { nil }

    var displaySize: NSSize { imageCell.displaySize }
}

final class NotepadImageAttachmentCell: NSTextAttachmentCell {
    weak var owner: NotepadImageAttachment?
    var previewImage: NSImage
    var containerWidth: CGFloat
    var colorScheme: ColorScheme

    nonisolated static let verticalPadding: CGFloat = 6

    init(preview: NSImage, containerWidth: CGFloat, scheme: ColorScheme) {
        self.previewImage = preview
        self.containerWidth = containerWidth
        self.colorScheme = scheme
        super.init(imageCell: nil)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var displaySize: NSSize {
        let maxWidth = max(48, containerWidth)
        let src = previewImage.size
        guard src.width > 0, src.height > 0 else { return NSSize(width: 160, height: 96) }
        let scale = min(1, maxWidth / src.width, 360 / src.height)
        return NSSize(width: round(src.width * scale), height: round(src.height * scale))
    }

    nonisolated override func cellSize() -> NSSize {
        MainActor.assumeIsolated {
            let size = displaySize
            return NSSize(width: size.width, height: size.height + Self.verticalPadding * 2)
        }
    }

    nonisolated override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: -Self.verticalPadding)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let size = displaySize
        let rect = NSRect(
            x: cellFrame.minX,
            y: cellFrame.minY + Self.verticalPadding,
            width: size.width,
            height: size.height
        )
        let clip = NSBezierPath(roundedRect: rect, xRadius: DSRadius.md, yRadius: DSRadius.md)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        let loading = NotepadImages.loadingPlaceholder
        let broken = NotepadImages.brokenPlaceholder
        if previewImage === loading || previewImage === broken {
            NSColor(DSColor.Surface.controlFill).setFill()
            clip.fill()
            let icon = MingCute.image("photo", size: 22)
            let iconRect = NSRect(x: round(rect.midX - 11), y: round(rect.midY - 11), width: 22, height: 22)
            let tint = NSColor(previewImage === broken ? DSColor.Icon.tertiary : DSColor.Icon.secondary)
            let tinted = NSImage(size: iconRect.size, flipped: false) { drawRect in
                icon.draw(in: drawRect)
                tint.setFill()
                drawRect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if previewImage === broken {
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
            previewImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        if let editor = controlView as? NotepadTextView, let owner, editor.isAttachmentSelected(owner) {
            let accent = NSColor(DSColor.Surface.brand(colorScheme))
            accent.withAlphaComponent(0.18).setFill()
            clip.fill()
            let radius = DSRadius.concentric(outer: DSRadius.md, inset: DSBorderWidth.regular)
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
            border.lineWidth = 2
            accent.withAlphaComponent(0.85).setStroke()
            border.stroke()
        }
    }
}

@MainActor
final class NotepadDividerAttachment: NSTextAttachment {
    var containerWidth: CGFloat {
        didSet { dividerCell.containerWidth = containerWidth }
    }
    var colorScheme: ColorScheme {
        didSet { dividerCell.colorScheme = colorScheme }
    }
    private let dividerCell: NotepadDividerAttachmentCell

    init(containerWidth: CGFloat, scheme: ColorScheme) {
        self.containerWidth = containerWidth
        self.colorScheme = scheme
        self.dividerCell = NotepadDividerAttachmentCell(containerWidth: containerWidth, scheme: scheme)
        super.init(data: nil, ofType: nil)
        self.attachmentCell = dividerCell
    }

    required init?(coder: NSCoder) { nil }
}

final class NotepadDividerAttachmentCell: NSTextAttachmentCell {
    var containerWidth: CGFloat
    var colorScheme: ColorScheme

    init(containerWidth: CGFloat, scheme: ColorScheme) {
        self.containerWidth = containerWidth
        self.colorScheme = scheme
        super.init(imageCell: nil)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }

    nonisolated override func cellSize() -> NSSize {
        MainActor.assumeIsolated {
            NSSize(width: max(48, containerWidth), height: 18)
        }
    }

    nonisolated override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: -4)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let color = NSColor(DSColor.Border.default)
        color.setFill()
        NSRect(x: cellFrame.minX, y: round(cellFrame.midY), width: cellFrame.width, height: 1).fill()
    }
}

// MARK: - Bidirectional Markdown <-> Semantic NSAttributedString Codec

@MainActor
enum NotepadDocumentCodec {
    private static let objectReplacement = "\u{FFFC}"

    // MARK: Deserialize (Markdown -> Semantic NSAttributedString)

    static func deserialize(
        _ markdown: String,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast,
        images: NotepadImages?,
        editor: NotepadTextView?,
        containerWidth: CGFloat
    ) -> NSMutableAttributedString {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.isEmpty else {
            return NSMutableAttributedString()
        }

        let result = NSMutableAttributedString()
        let lines = splitLines(normalized)
        var index = 0

        func appendNewline() {
            result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: NotepadBlockStyle.body]))
        }

        func appendParagraph(_ content: NSAttributedString, block: NotepadBlockStyle, needsLeadingNewline: Bool) {
            if needsLeadingNewline { appendNewline() }
            let start = result.length
            result.append(content)
            let range = NSRange(location: start, length: result.length - start)
            if range.length > 0 {
                result.addAttribute(.notepadBlock, value: block, range: range)
            } else {
                // Empty styled line (e.g. empty heading / list / code line): tag its trailing newline or anchor later.
                let nlStart = result.length
                result.append(NSAttributedString(string: "", attributes: [.notepadBlock: block]))
                _ = nlStart
            }
        }

        // Track block tag on each paragraph's trailing newline so empty lines inside code blocks / lists keep their block style.
        var paragraphBlocks: [(range: NSRange, block: NotepadBlockStyle)] = []

        while index < lines.count {
            let rawLine = lines[index]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            // 1. Fenced code block (``` or ~~~)
            if let fence = parseOpeningFence(rawLine) {
                let blockID = UUID().uuidString
                let blockStyle = NotepadBlockStyle(.codeBlock(id: blockID, language: fence.language))
                var codeLines: [String] = []
                index += 1
                var closed = false
                while index < lines.count {
                    let candidate = lines[index]
                    if isClosingFence(candidate, char: fence.char, minCount: fence.count) {
                        closed = true
                        index += 1
                        break
                    }
                    codeLines.append(candidate)
                    index += 1
                }
                if codeLines.isEmpty { codeLines = [""] }
                for codeLine in codeLines {
                    if !paragraphBlocks.isEmpty {
                        result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
                    }
                    let lineStart = result.length
                    result.append(NSAttributedString(string: codeLine, attributes: [.notepadBlock: blockStyle]))
                    paragraphBlocks.append((NSRange(location: lineStart, length: result.length - lineStart), blockStyle))
                }
                _ = closed
                continue
            }

            // 2. Thematic break (---, ***, ___) on its own line
            if isThematicBreak(trimmed) {
                if !paragraphBlocks.isEmpty {
                    result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
                }
                let lineStart = result.length
                let divider = NotepadDividerAttachment(containerWidth: containerWidth, scheme: scheme)
                result.append(NSAttributedString(attachment: divider))
                paragraphBlocks.append((NSRange(location: lineStart, length: 1), .body))
                index += 1
                continue
            }

            // 3. Standalone managed image: `![alt](NotepadImages/UUID.ext)`
            if let img = parseManagedImageLine(trimmed, images: images) {
                if !paragraphBlocks.isEmpty {
                    result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
                }
                let lineStart = result.length
                let preview = images?.preview(for: img.path, in: editor) ?? NotepadImages.brokenPlaceholder
                let attachment = NotepadImageAttachment(
                    path: img.path,
                    alt: img.alt,
                    preview: preview,
                    containerWidth: containerWidth,
                    scheme: scheme
                )
                result.append(NSAttributedString(attachment: attachment))
                paragraphBlocks.append((NSRange(location: lineStart, length: 1), .body))
                index += 1
                continue
            }

            // 4. ATX Heading: `# `..`###### `
            if let heading = parseHeading(rawLine) {
                if !paragraphBlocks.isEmpty {
                    result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
                }
                let blockStyle = NotepadBlockStyle(.heading(level: heading.level))
                let lineStart = result.length
                result.append(parseInline(heading.body, block: blockStyle))
                paragraphBlocks.append((NSRange(location: lineStart, length: result.length - lineStart), blockStyle))
                index += 1
                continue
            }

            // 5. Blockquote: `> ` (supports nested `> > `)
            if let quote = parseQuote(rawLine) {
                if !paragraphBlocks.isEmpty {
                    result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
                }
                let blockStyle = NotepadBlockStyle(.quote(depth: quote.depth))
                let lineStart = result.length
                result.append(parseInline(quote.body, block: blockStyle))
                paragraphBlocks.append((NSRange(location: lineStart, length: result.length - lineStart), blockStyle))
                index += 1
                continue
            }

            // 6. List item (task / bullet / ordered — including 4-space indented nested lists!)
            if let list = parseListLine(rawLine) {
                if !paragraphBlocks.isEmpty {
                    result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
                }
                let blockStyle = NotepadBlockStyle(list.kind)
                let lineStart = result.length
                result.append(parseInline(list.body, block: blockStyle))
                paragraphBlocks.append((NSRange(location: lineStart, length: result.length - lineStart), blockStyle))
                index += 1
                continue
            }

            // 7. Blank line or normal body paragraph
            if !paragraphBlocks.isEmpty {
                result.append(NSAttributedString(string: "\n", attributes: [.notepadBlock: paragraphBlocks.last!.block]))
            }
            let lineStart = result.length
            if !rawLine.isEmpty {
                result.append(parseInline(rawLine, block: .body))
            }
            paragraphBlocks.append((NSRange(location: lineStart, length: result.length - lineStart), .body))
            index += 1
        }

        // Preserve block style on each paragraph including its trailing newline so empty lines
        // (empty headings, empty list items, empty lines inside code blocks) keep their exact semantics.
        for (idx, item) in paragraphBlocks.enumerated() {
            let hasNewline = idx + 1 < paragraphBlocks.count
            let fullLen = item.range.length + (hasNewline ? 1 : 0)
            if fullLen > 0, item.range.location + fullLen <= result.length {
                result.addAttribute(.notepadBlock, value: item.block, range: NSRange(location: item.range.location, length: fullLen))
            }
        }
        return result
    }

    // MARK: Serialize (Semantic NSAttributedString -> Canonical Markdown)

    static func serialize(_ storage: NSAttributedString) -> String {
        guard storage.length > 0 else { return "" }
        let nsText = storage.string as NSString
        var outputLines: [String] = []

        var activeCodeID: String?
        func closeCodeIfOpen() {
            if activeCodeID != nil {
                outputLines.append("```")
                activeCodeID = nil
            }
        }

        var offset = 0
        var lastEndedWithNewline = false
        while offset < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            let lineEnd = NSMaxRange(lineRange)
            var contentEnd = lineEnd
            lastEndedWithNewline = false
            if contentEnd > lineRange.location, nsText.character(at: contentEnd - 1) == 10 {
                contentEnd -= 1
                lastEndedWithNewline = true
            }
            if contentEnd > lineRange.location, nsText.character(at: contentEnd - 1) == 13 {
                contentEnd -= 1
            }
            let contentRange = NSRange(location: lineRange.location, length: contentEnd - lineRange.location)
            let probe = lineRange.location < storage.length ? lineRange.location : max(0, storage.length - 1)
            let block = (storage.attribute(.notepadBlock, at: probe, effectiveRange: nil) as? NotepadBlockStyle) ?? .body

            switch block.kind {
            case let .codeBlock(id, language):
                if activeCodeID != id {
                    closeCodeIfOpen()
                    let lang = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    outputLines.append("```" + lang)
                    activeCodeID = id
                }
                outputLines.append(nsText.substring(with: contentRange))

            default:
                closeCodeIfOpen()
                if contentRange.length == 1,
                   let attachment = storage.attribute(.attachment, at: contentRange.location, effectiveRange: nil) {
                    if let img = attachment as? NotepadImageAttachment {
                        outputLines.append("![\(img.alt)](\(img.path))")
                    } else if attachment is NotepadDividerAttachment {
                        outputLines.append("---")
                    } else {
                        outputLines.append("")
                    }
                } else {
                    let body = serializeInline(storage, in: contentRange)
                    switch block.kind {
                    case .body:
                        outputLines.append(body)
                    case let .heading(level):
                        let clamped = max(1, min(6, level))
                        outputLines.append(String(repeating: "#", count: clamped) + " " + body)
                    case let .bullet(level):
                        outputLines.append(String(repeating: "  ", count: max(0, level)) + "- " + body)
                    case let .ordered(level, number):
                        outputLines.append(String(repeating: "  ", count: max(0, level)) + "\(max(1, number)). " + body)
                    case let .task(level, checked):
                        let mark = checked ? "x" : " "
                        outputLines.append(String(repeating: "  ", count: max(0, level)) + "- [\(mark)] " + body)
                    case let .quote(depth):
                        outputLines.append(String(repeating: "> ", count: max(1, depth)) + body)
                    case .codeBlock:
                        break
                    }
                }
            }

            if lineEnd <= offset { break }
            offset = lineEnd
        }
        closeCodeIfOpen()
        var joined = outputLines.joined(separator: "\n")
        if lastEndedWithNewline {
            joined.append("\n")
        }
        return joined
    }

    // MARK: Inline Parsing (cmark-gfm -> Semantic Inline Runs)

    static func parseInline(_ text: String, block: NotepadBlockStyle) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString() }
        // Fast path when no inline Markdown trigger characters are present.
        if !text.contains(where: { $0 == "*" || $0 == "_" || $0 == "~" || $0 == "`" || $0 == "[" }) {
            return NSAttributedString(string: text, attributes: [.notepadBlock: block])
        }
        guard let root = NotepadMarkdown.document(for: text) else {
            return NSAttributedString(string: text, attributes: [.notepadBlock: block])
        }
        defer { cmark_node_free(root) }

        let out = NSMutableAttributedString()
        var boldDepth = 0
        var italicDepth = 0
        var strikeDepth = 0
        var linkStack: [String] = []

        func currentAttrs(inlineCode: Bool = false) -> [NSAttributedString.Key: Any] {
            var attrs: [NSAttributedString.Key: Any] = [.notepadBlock: block]
            if boldDepth > 0 { attrs[.notepadBold] = true }
            if italicDepth > 0 { attrs[.notepadItalic] = true }
            if strikeDepth > 0 { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if inlineCode { attrs[.notepadInlineCode] = true }
            if let url = linkStack.last { attrs[.notepadLink] = url }
            return attrs
        }

        func walk(_ node: UnsafeMutablePointer<cmark_node>) {
            let type = cmark_node_get_type(node)
            let typeName = String(cString: cmark_node_get_type_string(node))
            switch type {
            case CMARK_NODE_TEXT:
                if let literal = cmark_node_get_literal(node) {
                    out.append(NSAttributedString(string: String(cString: literal), attributes: currentAttrs()))
                }
                return
            case CMARK_NODE_CODE:
                if let literal = cmark_node_get_literal(node) {
                    out.append(NSAttributedString(string: String(cString: literal), attributes: currentAttrs(inlineCode: true)))
                }
                return
            case CMARK_NODE_HTML_INLINE:
                if let literal = cmark_node_get_literal(node) {
                    out.append(NSAttributedString(string: String(cString: literal), attributes: currentAttrs()))
                }
                return
            case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK:
                out.append(NSAttributedString(string: " ", attributes: currentAttrs()))
                return
            case CMARK_NODE_STRONG:
                boldDepth += 1
                walkChildren(node)
                boldDepth -= 1
                return
            case CMARK_NODE_EMPH:
                italicDepth += 1
                walkChildren(node)
                italicDepth -= 1
                return
            case CMARK_NODE_LINK:
                let dest = cmark_node_get_url(node).map { String(cString: $0) } ?? ""
                if !dest.isEmpty { linkStack.append(dest) }
                walkChildren(node)
                if !dest.isEmpty { linkStack.removeLast() }
                return
            case CMARK_NODE_IMAGE:
                // Inline (non-standalone) image stays literal safe text.
                let alt = cmark_node_first_child(node).flatMap { cmark_node_get_literal($0) }.map { String(cString: $0) } ?? ""
                let dest = cmark_node_get_url(node).map { String(cString: $0) } ?? ""
                out.append(NSAttributedString(string: "![\(alt)](\(dest))", attributes: currentAttrs()))
                return
            default:
                if typeName == "strikethrough" {
                    strikeDepth += 1
                    walkChildren(node)
                    strikeDepth -= 1
                    return
                }
                walkChildren(node)
            }
        }

        func walkChildren(_ parent: UnsafeMutablePointer<cmark_node>) {
            var child = cmark_node_first_child(parent)
            while let current = child {
                walk(current)
                child = cmark_node_next(current)
            }
        }

        walk(root)
        return out.length > 0 ? out : NSAttributedString(string: text, attributes: [.notepadBlock: block])
    }

    // MARK: Inline Serialization

    private static func serializeInline(_ storage: NSAttributedString, in range: NSRange) -> String {
        guard range.length > 0 else { return "" }
        struct InlineFlags: Equatable {
            let bold: Bool
            let italic: Bool
            let strike: Bool
            let code: Bool
            let link: String?
        }

        let nsText = storage.string as NSString
        var result = ""
        var pendingFlags: InlineFlags?
        var pendingText = ""

        func flushPending() {
            guard let flags = pendingFlags, !pendingText.isEmpty else {
                pendingFlags = nil
                pendingText = ""
                return
            }
            var formatted = pendingText
            if flags.code {
                var ticks = "`"
                while formatted.contains(ticks) { ticks += "`" }
                let pad = (formatted.hasPrefix("`") || formatted.hasSuffix("`")) ? " " : ""
                formatted = "\(ticks)\(pad)\(formatted)\(pad)\(ticks)"
            }
            if flags.strike {
                formatted = "~~\(formatted)~~"
            }
            if flags.bold && flags.italic {
                formatted = "***\(formatted)***"
            } else if flags.bold {
                formatted = "**\(formatted)**"
            } else if flags.italic {
                formatted = "*\(formatted)*"
            }
            if let link = flags.link, !link.isEmpty {
                formatted = "[\(formatted)](\(link))"
            }
            result += formatted
            pendingFlags = nil
            pendingText = ""
        }

        // Coalesce adjacent attribute runs sharing identical semantic inline flags so pure-visual
        // attributes (such as `.kern` or font fallback splits) never fragment inline Markdown spans.
        storage.enumerateAttributes(in: range, options: []) { attrs, runRange, _ in
            if let attachment = attrs[.attachment] {
                flushPending()
                if let img = attachment as? NotepadImageAttachment {
                    result += "![\(img.alt)](\(img.path))"
                } else if attachment is NotepadDividerAttachment {
                    result += "---"
                }
                return
            }
            let raw = nsText.substring(with: runRange)
            guard !raw.isEmpty else { return }
            let rawLink = attrs[.notepadLink] as? String
            let flags = InlineFlags(
                bold: (attrs[.notepadBold] as? Bool) == true,
                italic: (attrs[.notepadItalic] as? Bool) == true,
                strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0,
                code: (attrs[.notepadInlineCode] as? Bool) == true,
                link: (rawLink?.isEmpty == false) ? rawLink : nil
            )
            if pendingFlags == flags {
                pendingText += raw
            } else {
                flushPending()
                pendingFlags = flags
                pendingText = raw
            }
        }
        flushPending()
        return result
    }

    // MARK: Line Parsers

    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var start = text.startIndex
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "\n" {
                lines.append(String(text[start..<idx]))
                idx = text.index(after: idx)
                start = idx
            } else {
                idx = text.index(after: idx)
            }
        }
        lines.append(String(text[start..<text.endIndex]))
        return lines
    }

    private static func parseOpeningFence(_ line: String) -> (char: Character, count: Int, language: String?)? {
        let stripped = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = stripped.first, first == "`" || first == "~" else { return nil }
        let count = stripped.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        let info = stripped.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        let token = info.split(whereSeparator: { $0.isWhitespace || $0 == "{" }).first.map(String.init)
        let lang = (token?.isEmpty == false && token?.lowercased() != "auto") ? token : nil
        return (first, count, lang)
    }

    private static func isClosingFence(_ line: String, char: Character, minCount: Int) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= minCount && trimmed.allSatisfy { $0 == char }
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, ["-", "*", "_"].contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseManagedImageLine(_ trimmed: String, images: NotepadImages?) -> (alt: String, path: String)? {
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"),
              let mid = trimmed.range(of: "](") else { return nil }
        let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<mid.lowerBound])
        let path = String(trimmed[mid.upperBound..<trimmed.index(before: trimmed.endIndex)])
        guard !alt.contains("\n"), !path.contains("\n"),
              images?.isManagedPath(path) == true || NotepadImages.isValidManagedPath(path) else { return nil }
        return (alt, path)
    }

    private static func parseHeading(_ line: String) -> (level: Int, body: String)? {
        let trimmed = line.drop(while: { $0 == " " })
        guard trimmed.first == "#" else { return nil }
        let level = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let after = trimmed.dropFirst(level)
        guard let sep = after.first, sep == " " || sep == "\t" else { return nil }
        return (level, String(after.dropFirst()))
    }

    private static func parseQuote(_ line: String) -> (depth: Int, body: String)? {
        var rest = line[...]
        var depth = 0
        while true {
            let trimmed = rest.drop(while: { $0 == " " })
            guard trimmed.first == ">" else { break }
            let after = trimmed.dropFirst()
            if let first = after.first, first == " " || first == "\t" {
                depth += 1
                rest = after.dropFirst()
            } else if after.isEmpty {
                depth += 1
                rest = after
                break
            } else {
                break
            }
        }
        guard depth > 0 else { return nil }
        return (min(6, depth), String(rest))
    }

    private static func parseListLine(_ line: String) -> (kind: NotepadBlockStyle.Kind, body: String)? {
        var columns = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " { columns += 1 } else if ch == "\t" { columns += 2 } else { break }
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }
        let level = min(6, columns / 2)
        let rest = line[idx...]

        if let first = rest.first, first == "-" || first == "*" || first == "+" {
            let afterBullet = rest.dropFirst()
            guard let sep = afterBullet.first, sep == " " || sep == "\t" else { return nil }
            let afterSpace = afterBullet.dropFirst()
            if afterSpace.count >= 4 {
                let s0 = afterSpace.startIndex
                let s1 = afterSpace.index(after: s0)
                let s2 = afterSpace.index(after: s1)
                let s3 = afterSpace.index(after: s2)
                if afterSpace[s0] == "[", afterSpace[s2] == "]",
                   afterSpace[s1] == " " || afterSpace[s1] == "x" || afterSpace[s1] == "X",
                   afterSpace[s3] == " " || afterSpace[s3] == "\t" {
                    let checked = afterSpace[s1] != " "
                    let body = String(afterSpace[afterSpace.index(after: s3)...])
                    return (.task(level: level, checked: checked), body)
                }
            }
            return (.bullet(level: level), String(afterSpace))
        }

        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 9, let num = Int(digits) {
            let afterDigits = rest.dropFirst(digits.count)
            if let delim = afterDigits.first, delim == "." || delim == ")" {
                let afterDelim = afterDigits.dropFirst()
                if let sep = afterDelim.first, sep == " " || sep == "\t" {
                    return (.ordered(level: level, number: max(1, num)), String(afterDelim.dropFirst()))
                }
            }
        }
        return nil
    }
}
