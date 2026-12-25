import AppKit
import SwiftUI
import Contracts
import LocalStore
import MarkdownUI
import Theme
import ToolService

struct ComposerQuotePreviewContent: Equatable {
    let inlineMarkdown: String
    let plainText: String
    let isMarkdown: Bool
}

enum ComposerTextPreview {
    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func replySummary(_ text: String) -> ComposerQuotePreviewContent {
        let segments = ChatFormParser.parse(text, streaming: false).compactMap { part -> String? in
            switch part.content {
            case .markdown(let body):
                let normalized = normalizeMarkdownBlocks(body)
                return normalized.isEmpty ? nil : normalized
            case .form(let form):
                let summary = singleLine(form.title ?? form.fields.map(\.label).joined(separator: "、"))
                return summary.isEmpty ? nil : escapeInlineMarkdown(summary)
            }
        }
        let inlineMarkdown = singleLine(segments.joined(separator: " "))
        guard !inlineMarkdown.isEmpty else {
            return ComposerQuotePreviewContent(inlineMarkdown: "", plainText: "", isMarkdown: false)
        }
        let plainText = extractPlainText(fromInlineMarkdown: inlineMarkdown)
        return ComposerQuotePreviewContent(
            inlineMarkdown: inlineMarkdown,
            plainText: plainText,
            isMarkdown: true
        )
    }

    static func quotePreviewContent(_ quote: MessageQuote) -> ComposerQuotePreviewContent {
        if quote.kind == .reply {
            let summary = replySummary(quote.text)
            if !summary.plainText.isEmpty { return summary }
            let fallback = NSLocalizedString("回复消息", comment: "")
            return ComposerQuotePreviewContent(inlineMarkdown: fallback, plainText: fallback, isMarkdown: false)
        }
        let plain = singleLine(quote.text)
        if !plain.isEmpty {
            return ComposerQuotePreviewContent(inlineMarkdown: plain, plainText: plain, isMarkdown: false)
        }
        let fallback = NSLocalizedString("引用内容", comment: "")
        return ComposerQuotePreviewContent(inlineMarkdown: fallback, plainText: fallback, isMarkdown: false)
    }

    static func fileExtensionLabel(_ path: String) -> String? {
        let ext = URL(filePath: path).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ext.isEmpty else { return nil }
        return String(ext.prefix(5)).uppercased()
    }

    // MARK: - Block-level Markdown Normalization

    private static func normalizeMarkdownBlocks(_ markdown: String) -> String {
        let normalizedNewlines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var segments: [String] = []
        var index = 0

        while index < lines.count {
            let rawLine = lines[index]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isHTMLCommentLine(trimmed) {
                index += 1
                continue
            }

            if let fence = parseFenceStart(trimmed) {
                index += 1
                var firstCodeLine: String?
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if isFenceClose(candidate, char: fence.char, minLength: fence.length) {
                        index += 1
                        break
                    }
                    if firstCodeLine == nil, !candidate.isEmpty {
                        firstCodeLine = singleLine(candidate)
                    }
                    index += 1
                }
                if let codeLine = firstCodeLine, !codeLine.isEmpty {
                    segments.append(inlineCodeSpan(codeLine))
                } else {
                    segments.append(NSLocalizedString("代码块", comment: ""))
                }
                continue
            }

            if trimmed.hasPrefix("$$") {
                let afterOpen = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if afterOpen.hasSuffix("$$"), afterOpen.count >= 2 {
                    let inner = singleLine(String(afterOpen.dropLast(2)))
                    if !inner.isEmpty { segments.append("$\(inner)$") }
                    index += 1
                } else {
                    var mathParts: [String] = afterOpen.isEmpty ? [] : [String(afterOpen)]
                    index += 1
                    while index < lines.count {
                        let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                        index += 1
                        if candidate.hasSuffix("$$") {
                            let beforeClose = candidate.dropLast(2).trimmingCharacters(in: .whitespaces)
                            if !beforeClose.isEmpty { mathParts.append(String(beforeClose)) }
                            break
                        }
                        if !candidate.isEmpty { mathParts.append(candidate) }
                    }
                    let joined = singleLine(mathParts.joined(separator: " "))
                    if !joined.isEmpty { segments.append("$\(joined)$") }
                }
                continue
            }

            if trimmed.hasPrefix("\\[") {
                let afterOpen = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if afterOpen.hasSuffix("\\]"), afterOpen.count >= 2 {
                    let inner = singleLine(String(afterOpen.dropLast(2)))
                    if !inner.isEmpty { segments.append("$\(inner)$") }
                    index += 1
                } else {
                    var mathParts: [String] = afterOpen.isEmpty ? [] : [String(afterOpen)]
                    index += 1
                    while index < lines.count {
                        let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                        index += 1
                        if candidate.hasSuffix("\\]") {
                            let beforeClose = candidate.dropLast(2).trimmingCharacters(in: .whitespaces)
                            if !beforeClose.isEmpty { mathParts.append(String(beforeClose)) }
                            break
                        }
                        if !candidate.isEmpty { mathParts.append(candidate) }
                    }
                    let joined = singleLine(mathParts.joined(separator: " "))
                    if !joined.isEmpty { segments.append("$\(joined)$") }
                }
                continue
            }

            if index + 1 < lines.count,
               isTableHeaderRow(trimmed),
               isTableDelimiterRow(lines[index + 1].trimmingCharacters(in: .whitespaces)) {
                let headers = parseTableCells(trimmed)
                    .map { normalizeInlineLine($0, allowImageFallback: false) }
                    .filter { !$0.isEmpty }
                index += 2
                var rowSummaries: [String] = []
                while index < lines.count {
                    let rowTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") || parseFenceStart(rowTrimmed) != nil {
                        break
                    }
                    if isTableDelimiterRow(rowTrimmed) {
                        index += 1
                        continue
                    }
                    if rowSummaries.count < 4 {
                        let cells = parseTableCells(rowTrimmed)
                            .map { normalizeInlineLine($0, allowImageFallback: false) }
                            .filter { !$0.isEmpty }
                        if !cells.isEmpty {
                            rowSummaries.append(cells.joined(separator: " · "))
                        }
                    }
                    index += 1
                }
                let headerSummary = headers.joined(separator: " · ")
                let bodySummary = rowSummaries.joined(separator: "；")
                if !headerSummary.isEmpty && !bodySummary.isEmpty {
                    segments.append("\(headerSummary) — \(bodySummary)")
                } else if !headerSummary.isEmpty {
                    segments.append(headerSummary)
                } else if !bodySummary.isEmpty {
                    segments.append(bodySummary)
                }
                continue
            }

            if isTableDelimiterRow(trimmed) || isThematicBreak(trimmed) {
                index += 1
                continue
            }

            let cleanedLine = stripBlockPrefixes(trimmed)
            let normalized = normalizeInlineLine(cleanedLine, allowImageFallback: true)
            if !normalized.isEmpty {
                segments.append(normalized)
            }
            index += 1
        }

        return singleLine(segments.joined(separator: " "))
    }

    private static func isHTMLCommentLine(_ line: String) -> Bool {
        line.hasPrefix("<!--") && line.hasSuffix("-->")
    }

    private static func parseFenceStart(_ trimmed: String) -> (char: Character, length: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = trimmed.dropFirst(count)
        if first == "`" && rest.contains("`") { return nil }
        return (first, count)
    }

    private static func isFenceClose(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        let count = trimmed.prefix(while: { $0 == char }).count
        return count >= minLength && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func isTableHeaderRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("|"), !isTableDelimiterRow(trimmed) else { return false }
        return !parseTableCells(trimmed).isEmpty
    }

    private static func isTableDelimiterRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("-") else { return false }
        var body = trimmed[...]
        let hasPipe = body.contains("|")
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        let parts = body.split(separator: "|", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        if parts.count == 1 && !hasPipe { return false }
        return parts.allSatisfy { rawCell in
            let cell = rawCell.trimmingCharacters(in: .whitespaces)
            guard !cell.isEmpty else { return false }
            var slice = cell[...]
            if slice.hasPrefix(":") { slice = slice.dropFirst() }
            if slice.hasSuffix(":") { slice = slice.dropLast() }
            return !slice.isEmpty && slice.allSatisfy { $0 == "-" }
        }
    }

    private static func parseTableCells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var idx = line.startIndex
        var inCodeTicks = 0

        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\\" && inCodeTicks == 0 {
                let next = line.index(after: idx)
                if next < line.endIndex, line[next] == "|" {
                    current.append("|")
                    idx = line.index(after: next)
                    continue
                }
            }
            if ch == "`" {
                var end = idx
                var count = 0
                while end < line.endIndex, line[end] == "`" {
                    count += 1
                    end = line.index(after: end)
                }
                if inCodeTicks == 0 {
                    inCodeTicks = count
                } else if inCodeTicks == count {
                    inCodeTicks = 0
                }
                current.append(contentsOf: line[idx..<end])
                idx = end
                continue
            }
            if ch == "|" && inCodeTicks == 0 {
                cells.append(current)
                current = ""
                idx = line.index(after: idx)
                continue
            }
            current.append(ch)
            idx = line.index(after: idx)
        }
        cells.append(current)

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !cells.isEmpty { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " && $0 != "\t" }
        guard stripped.count >= 3, let first = stripped.first,
              first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private static func stripBlockPrefixes(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        while text.hasPrefix(">") {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        var hashes = 0
        var idx = text.startIndex
        while idx < text.endIndex, text[idx] == "#", hashes < 6 {
            hashes += 1
            idx = text.index(after: idx)
        }
        if hashes > 0, idx < text.endIndex, text[idx] == " " || text[idx] == "\t" {
            text = String(text[idx...]).trimmingCharacters(in: .whitespaces)
            while text.hasSuffix(" #") || text == "#" {
                text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
            }
        }
        // Strip unordered list marker (-, *, +)
        if text.count >= 2, let first = text.first, first == "-" || first == "*" || first == "+" {
            let second = text[text.index(after: text.startIndex)]
            if second == " " || second == "\t" {
                text = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                text = stripTaskCheckbox(text)
                return text
            }
        }
        // Strip ordered list marker (e.g. "1. " or "1) ")
        var numEnd = text.startIndex
        var digits = 0
        while numEnd < text.endIndex, text[numEnd].isASCII, text[numEnd].isNumber, digits < 9 {
            digits += 1
            numEnd = text.index(after: numEnd)
        }
        if digits > 0, numEnd < text.endIndex, (text[numEnd] == "." || text[numEnd] == ")") {
            let afterDelim = text.index(after: numEnd)
            if afterDelim < text.endIndex, text[afterDelim] == " " || text[afterDelim] == "\t" {
                text = String(text[text.index(after: afterDelim)...]).trimmingCharacters(in: .whitespaces)
                text = stripTaskCheckbox(text)
            }
        }
        return text
    }

    private static func stripTaskCheckbox(_ text: String) -> String {
        for prefix in ["[ ] ", "[x] ", "[X] "] where text.hasPrefix(prefix) {
            return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// Rewrites Markdown links `[label](url)` and images `![alt](url)` outside inline code spans
    /// so compact quote previews never display raw URLs or image syntax.
    private static func normalizeInlineLine(_ line: String, allowImageFallback: Bool) -> String {
        var result = ""
        var idx = line.startIndex
        var inCodeTicks = 0
        var sawImage = false

        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "`" {
                var end = idx
                var count = 0
                while end < line.endIndex, line[end] == "`" {
                    count += 1
                    end = line.index(after: end)
                }
                if inCodeTicks == 0 {
                    inCodeTicks = count
                } else if inCodeTicks == count {
                    inCodeTicks = 0
                }
                result.append(contentsOf: line[idx..<end])
                idx = end
                continue
            }

            if inCodeTicks == 0 && (ch == "!" || ch == "[") {
                let isImage = ch == "!"
                let openBracket: String.Index
                if isImage {
                    let next = line.index(after: idx)
                    guard next < line.endIndex, line[next] == "[" else {
                        result.append(ch)
                        idx = next
                        continue
                    }
                    openBracket = next
                } else {
                    openBracket = idx
                }
                if let parsed = parseBracketedLink(in: line, from: openBracket) {
                    if isImage { sawImage = true }
                    let label = parsed.label.trimmingCharacters(in: .whitespaces)
                    if !label.isEmpty {
                        result.append(label)
                    }
                    idx = parsed.endIndex
                    continue
                }
            }

            result.append(ch)
            idx = line.index(after: idx)
        }

        let cleaned = singleLine(result)
        if cleaned.isEmpty && sawImage && allowImageFallback {
            return NSLocalizedString("[图片]", comment: "")
        }
        return cleaned
    }

    private static func parseBracketedLink(in text: String, from openBracket: String.Index) -> (label: String, endIndex: String.Index)? {
        var cursor = text.index(after: openBracket)
        var bracketDepth = 1
        var closeBracket: String.Index?
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "\\" {
                let next = text.index(after: cursor)
                cursor = next < text.endIndex ? text.index(after: next) : next
                continue
            }
            if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth -= 1
                if bracketDepth == 0 {
                    closeBracket = cursor
                    break
                }
            }
            cursor = text.index(after: cursor)
        }
        guard let closeBracket else { return nil }
        let afterClose = text.index(after: closeBracket)
        guard afterClose < text.endIndex, text[afterClose] == "(" else { return nil }
        var parenCursor = text.index(after: afterClose)
        var parenDepth = 1
        while parenCursor < text.endIndex {
            let ch = text[parenCursor]
            if ch == "\\" {
                let next = text.index(after: parenCursor)
                parenCursor = next < text.endIndex ? text.index(after: next) : next
                continue
            }
            if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth -= 1
                if parenDepth == 0 {
                    let label = String(text[text.index(after: openBracket)..<closeBracket])
                    return (label, text.index(after: parenCursor))
                }
            }
            parenCursor = text.index(after: parenCursor)
        }
        return nil
    }

    private static func inlineCodeSpan(_ code: String) -> String {
        var maxRun = 0
        var currentRun = 0
        for ch in code {
            if ch == "`" {
                currentRun += 1
                maxRun = max(maxRun, currentRun)
            } else {
                currentRun = 0
            }
        }
        let ticks = String(repeating: "`", count: maxRun + 1)
        let needsSpace = code.hasPrefix("`") || code.hasSuffix("`")
            || (code.hasPrefix(" ") && code.hasSuffix(" ") && !code.trimmingCharacters(in: .whitespaces).isEmpty)
        return needsSpace ? "\(ticks) \(code) \(ticks)" : "\(ticks)\(code)\(ticks)"
    }

    private static func escapeInlineMarkdown(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "\\", "`", "*", "_", "~", "[", "]":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return escaped
    }

    private static func extractPlainText(fromInlineMarkdown markdown: String) -> String {
        let withMath = ChatMath.markdown(markdown)
        if let parsed = try? AttributedString(
            markdown: withMath,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            var plain = ""
            for run in parsed.runs {
                if let url = run.imageURL, let formula = ChatMath.formula(url) {
                    plain.append(formula.source)
                } else {
                    plain.append(contentsOf: parsed[run.range].characters)
                }
            }
            return singleLine(plain)
        }
        return singleLine(MarkdownContent(markdown).renderPlainText())
    }
}

// MARK: - Rich Quote Preview Text (Inline Code Pills + Inline Formatting)

private extension NSAttributedString.Key {
    static let quoteInlineCode = NSAttributedString.Key("AskyQuoteInlineCode")
}

private final class QuotePreviewLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, !textContainers.isEmpty else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(.quoteInlineCode, in: characters) { value, range, _ in
            guard let color = value as? NSColor else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, container, lineGlyphs, _ in
                var visibleLineGlyphs = lineGlyphs
                let truncated = self.truncatedGlyphRange(inLineFragmentForGlyphAt: lineGlyphs.location)
                if truncated.location != NSNotFound, truncated.length > 0 {
                    let visibleLength = max(0, truncated.location - lineGlyphs.location)
                    visibleLineGlyphs = NSRange(location: lineGlyphs.location, length: visibleLength)
                }
                let segment = NSIntersectionRange(glyphs, visibleLineGlyphs)
                guard segment.length > 0 else { return }
                let horizontalBounds = self.boundingRect(forGlyphRange: segment, in: container)
                guard horizontalBounds.width > 0 else { return }
                let baseline = fragment.minY + self.location(forGlyphAt: segment.location).y
                let pill = NSRect(
                    x: horizontalBounds.minX + origin.x,
                    y: baseline - font.ascender - 1 + origin.y,
                    width: horizontalBounds.width,
                    height: ceil(font.ascender - font.descender) + 2
                )
                color.setFill()
                NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

private final class QuotePreviewNSView: NSView {
    static let verticalPad: CGFloat = 1.5

    private let storage = NSTextStorage()
    private let layoutManager = QuotePreviewLayoutManager()
    private let textContainer = NSTextContainer(size: .zero)
    private var maxLines: Int = 2
    private var lastRenderKey: RenderKey?

    struct RenderKey: Equatable {
        let content: ComposerQuotePreviewContent
        let fontSize: CGFloat
        let lineLimit: Int
        let lineSpacing: CGFloat
        let foreground: NSColor
        let codeBackground: NSColor
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byTruncatingTail
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(textContainer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Never intercept pointer events so parent SwiftUI buttons handle clicks and hovers.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(key: RenderKey) {
        guard lastRenderKey != key else { return }
        lastRenderKey = key
        maxLines = key.lineLimit
        textContainer.maximumNumberOfLines = key.lineLimit
        textContainer.lineBreakMode = .byTruncatingTail
        storage.setAttributedString(Self.buildAttributedString(for: key))
        needsDisplay = true
    }

    func measureNaturalWidth() -> CGFloat {
        textContainer.maximumNumberOfLines = 1
        textContainer.containerSize = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let width = ceil(layoutManager.usedRect(for: textContainer).width) + 2
        textContainer.maximumNumberOfLines = maxLines
        return max(1, width)
    }

    func measureHeight(forWidth width: CGFloat) -> CGFloat {
        textContainer.maximumNumberOfLines = maxLines
        textContainer.containerSize = NSSize(width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).height
        if usedHeight > 0 { return ceil(usedHeight + Self.verticalPad * 2) }
        let fallbackFont = NSFont.systemFont(ofSize: lastRenderKey?.fontSize ?? 13, weight: .regular)
        return ceil(fallbackFont.ascender - fallbackFont.descender + Self.verticalPad * 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        textContainer.maximumNumberOfLines = maxLines
        textContainer.containerSize = NSSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(for: textContainer)
        let origin = NSPoint(x: 0, y: Self.verticalPad)
        layoutManager.drawBackground(forGlyphRange: glyphRange, at: origin)
        layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: origin)
    }

    private static func buildAttributedString(for key: RenderKey) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = key.lineSpacing
        paragraph.lineBreakMode = key.lineLimit == 1 ? .byTruncatingTail : .byWordWrapping

        let baseFont = NSFont.systemFont(ofSize: key.fontSize, weight: .regular)
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: key.foreground,
            .paragraphStyle: paragraph
        ]

        guard key.content.isMarkdown else {
            return NSAttributedString(string: key.content.plainText, attributes: baseAttributes)
        }

        let mathPrepared = ChatMath.markdown(key.content.inlineMarkdown)
            .replacingOccurrences(of: "\n\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let parsed = (try? AttributedString(
            markdown: mathPrepared,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(key.content.plainText)

        let result = NSMutableAttributedString()
        let codeFont = NSFont.monospacedSystemFont(ofSize: max(11, key.fontSize - 1), weight: .regular)
        let maxInlineMathHeight: CGFloat = key.lineLimit == 1 ? ceil(key.fontSize * 1.45) : ceil(key.fontSize * 1.9)
        for run in parsed.runs {
            if let url = run.imageURL, let formula = ChatMath.formula(url) {
                let inlineFormula = ChatMath.Formula(source: formula.source, display: false)
                if let rendered = ChatMathRenderer.render(inlineFormula, color: key.foreground, fontSize: key.fontSize) {
                    let rawSize = rendered.image.size
                    let scale = rawSize.height > maxInlineMathHeight
                        ? (maxInlineMathHeight / max(1, rawSize.height))
                        : 1.0
                    let attachment = NSTextAttachment()
                    attachment.image = rendered.image
                    attachment.bounds = NSRect(
                        x: 0,
                        y: -rendered.descent * scale,
                        width: rawSize.width * scale,
                        height: rawSize.height * scale
                    )
                    let fragment = NSMutableAttributedString(attachment: attachment)
                    fragment.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: fragment.length))
                    result.append(fragment)
                } else {
                    result.append(NSAttributedString(string: formula.source, attributes: baseAttributes))
                }
                continue
            }
            let intent = run.inlinePresentationIntent ?? []
            var text = String(parsed[run.range].characters)
            var attributes = baseAttributes
            if intent.contains(.code) {
                text = "\u{00A0}" + text + "\u{00A0}"
                attributes[.font] = codeFont
                attributes[.quoteInlineCode] = key.codeBackground
            } else {
                var font = intent.contains(.stronglyEmphasized)
                    ? NSFont.systemFont(ofSize: key.fontSize, weight: .bold)
                    : baseFont
                if intent.contains(.emphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                attributes[.font] = font
            }
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        return result
    }
}

private struct QuotePreviewText: NSViewRepresentable {
    let content: ComposerQuotePreviewContent
    let fontSize: CGFloat
    let lineLimit: Int
    var lineSpacing: CGFloat = 2.5
    var shrinkToFit: Bool = true
    let foreground: NSColor
    let codeBackground: NSColor

    func makeNSView(context: Context) -> QuotePreviewNSView {
        QuotePreviewNSView()
    }

    func updateNSView(_ nsView: QuotePreviewNSView, context: Context) {
        nsView.update(key: .init(
            content: content,
            fontSize: fontSize,
            lineLimit: lineLimit,
            lineSpacing: lineSpacing,
            foreground: foreground,
            codeBackground: codeBackground
        ))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: QuotePreviewNSView, context: Context) -> CGSize? {
        if proposal.width == 0 { return .zero }
        nsView.update(key: .init(
            content: content,
            fontSize: fontSize,
            lineLimit: lineLimit,
            lineSpacing: lineSpacing,
            foreground: foreground,
            codeBackground: codeBackground
        ))
        let naturalWidth = nsView.measureNaturalWidth()
        let width: CGFloat
        if shrinkToFit {
            width = min(proposal.width ?? naturalWidth, naturalWidth)
        } else if let proposed = proposal.width, proposed.isFinite {
            width = proposed
        } else {
            width = naturalWidth
        }
        guard width > 0 else { return nil }
        let height = nsView.measureHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }
}

// MARK: - Muse-style Composer Quote Banner

enum ComposerCardMetrics {
    static let outerPadding: CGFloat = 8
    static let innerCornerRadius: CGFloat = max(6, AgentLayout.composerCornerRadius - outerPadding)
    static let quoteRowHeight: CGFloat = 62
    static let maxVisibleQuoteRows: CGFloat = 2.35
    static let mediaCardWidth: CGFloat = 84
    static let pastedTextCardWidth: CGFloat = 116
    static let mediaCardHeight: CGFloat = 76
    static let sectionSpacing: CGFloat = 8

    static func quoteBannerHeight(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        if count == 1 { return quoteRowHeight }
        let total = CGFloat(count) * quoteRowHeight + CGFloat(count - 1)
        return min(total, floor(quoteRowHeight * maxVisibleQuoteRows))
    }

    static func queuedFollowUpBannerHeight(count: Int) -> CGFloat {
        quoteBannerHeight(count: count)
    }

    static func mediaTrayHeight(itemCount: Int) -> CGFloat {
        itemCount > 0 ? mediaCardHeight : 0
    }

    static func extraComposerHeight(quoteCount: Int, mediaCount: Int, queuedFollowUpCount: Int = 0) -> CGFloat {
        var extra: CGFloat = 0
        let queuedHeight = queuedFollowUpBannerHeight(count: queuedFollowUpCount)
        let quoteHeight = quoteBannerHeight(count: quoteCount)
        let mediaHeight = mediaTrayHeight(itemCount: mediaCount)
        if queuedHeight > 0 { extra += queuedHeight + sectionSpacing }
        if quoteHeight > 0 { extra += quoteHeight + sectionSpacing }
        if mediaHeight > 0 { extra += mediaHeight + sectionSpacing }
        return extra
    }
}

enum ComposerCardMotion {
    static func heightAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(response: 0.28, dampingFraction: 0.88)
    }

    static func dismissOpacityAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .easeOut(duration: 0.18)
    }

    static func rowAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(response: 0.26, dampingFraction: 0.88)
    }

    static func dismissScale(isVisible: Bool, reduceMotion: Bool) -> CGFloat {
        (isVisible || reduceMotion) ? 1.0 : 0.97
    }

    static func dismissCleanupDelay(reduceMotion: Bool) -> Duration {
        reduceMotion ? .milliseconds(160) : .milliseconds(300)
    }
}

struct ComposerQuoteBanner: View {
    let quotes: [MessageQuote]
    let titleForQuote: (MessageQuote, Int) -> String
    let onRemove: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var surfaceFill: Color {
        SolidWindowPalette.composerSurfaceFill(colorScheme, reduceTransparency: reduceTransparency)
    }

    private var borderStroke: Color {
        SolidWindowPalette.composerSurfaceBorder(colorScheme)
    }

    private var dividerColor: Color {
        SolidWindowPalette.composerSurfaceDivider(colorScheme)
    }

    var body: some View {
        let bannerHeight = ComposerCardMetrics.quoteBannerHeight(count: quotes.count)
        let needsScroll = quotes.count > 2
        let quoteIDs = quotes.map(\.id)
        AskyScrollView(.vertical) {
            rows
        }
        .scrollDisabled(!needsScroll)
        .frame(height: bannerHeight, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
                .fill(surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
                .strokeBorder(borderStroke, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous))
        .animation(ComposerCardMotion.rowAnimation(reduceMotion: reduceMotion), value: quoteIDs)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(quotes.enumerated()), id: \.element.id) { index, quote in
                VStack(spacing: 0) {
                    ComposerQuoteRow(
                        title: titleForQuote(quote, index),
                        fileDisplayName: quote.lineQuoteDisplayName,
                        lineRangeLabel: quote.lineRangeLabel,
                        preview: ComposerTextPreview.quotePreviewContent(quote),
                        onRemove: { onRemove(quote.id) }
                    )
                    if index + 1 < quotes.count {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 1)
                            .padding(.horizontal, 12)
                    }
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                )
            }
        }
    }
}

private struct ComposerQuoteRow: View {
    let title: String
    var fileDisplayName: String? = nil
    var lineRangeLabel: String? = nil
    let preview: ComposerQuotePreviewContent
    let onRemove: () -> Void
    @State private var hoveringClose = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var codeBackground: NSColor {
        colorScheme == .dark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.065)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                if let fileDisplayName {
                    HStack(alignment: .center, spacing: 5) {
                        Text(fileDisplayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                            .fileNameLineLimit(1)
                        if let lineRangeLabel {
                            Text(lineRangeLabel)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                } else {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: onRemove) {
                    Image(mingCute: "xmark", size: 9.5)
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.86) : Color.black.opacity(0.68))
                        .frame(width: 20, height: 20)
                        .background(
                            Circle().fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(hoveringClose ? 0.2 : 0.12)
                                    : Color.black.opacity(hoveringClose ? 0.14 : 0.08)
                            )
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveringClose)
                }
                .buttonStyle(.pressScale)
                .actionArrowCursor()
                .onHover { hoveringClose = $0 }
                .accessibilityLabel(NSLocalizedString("移除引用", comment: ""))
            }
            QuotePreviewText(
                content: preview,
                fontSize: 13.5,
                lineLimit: 1,
                lineSpacing: 0,
                shrinkToFit: false,
                foreground: NSColor(ThemeColor.kText.color(for: colorScheme)),
                codeBackground: codeBackground
            )
            .padding(.trailing, 2)
            .accessibilityLabel(preview.plainText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(height: ComposerCardMetrics.quoteRowHeight)
        .help(String(preview.plainText.prefix(180)))
    }
}

// MARK: - Queued Follow-Up Strip (Reuses ComposerQuoteBanner Surface & Row Geometry)

struct ComposerQueuedFollowUpBanner: View {
    let items: [QueuedFollowUpItem]
    let isRunning: Bool
    let onEdit: (String) -> Void
    let onSteer: (String) -> Void
    let onRemove: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var surfaceFill: Color {
        SolidWindowPalette.composerSurfaceFill(colorScheme, reduceTransparency: reduceTransparency)
    }

    private var borderStroke: Color {
        SolidWindowPalette.composerSurfaceBorder(colorScheme)
    }

    private var dividerColor: Color {
        SolidWindowPalette.composerSurfaceDivider(colorScheme)
    }

    var body: some View {
        let bannerHeight = ComposerCardMetrics.queuedFollowUpBannerHeight(count: items.count)
        let needsScroll = items.count > 2
        let itemIDs = items.map(\.id)
        AskyScrollView(.vertical) {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    VStack(spacing: 0) {
                        ComposerQueuedFollowUpRow(
                            item: item,
                            index: index,
                            totalCount: items.count,
                            isRunning: isRunning,
                            onEdit: { onEdit(item.id) },
                            onSteer: { onSteer(item.id) },
                            onRemove: { onRemove(item.id) }
                        )
                        if index + 1 < items.count {
                            Rectangle()
                                .fill(dividerColor)
                                .frame(height: 1)
                                .padding(.horizontal, 12)
                        }
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                    )
                }
            }
        }
        .scrollDisabled(!needsScroll)
        .frame(height: bannerHeight, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
                .fill(surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
                .strokeBorder(borderStroke, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous))
        .animation(ComposerCardMotion.rowAnimation(reduceMotion: reduceMotion), value: itemIDs)
        .accessibilityIdentifier("composer-queued-followup-banner")
    }
}

private struct ComposerQueuedFollowUpRow: View {
    let item: QueuedFollowUpItem
    let index: Int
    let totalCount: Int
    let isRunning: Bool
    let onEdit: () -> Void
    let onSteer: () -> Void
    let onRemove: () -> Void

    @State private var hoveringSteer = false
    @State private var hoveringClose = false
    @Environment(\.colorScheme) private var colorScheme

    private var titleText: String {
        let base = totalCount > 1
            ? String(format: NSLocalizedString("待发追问 · %d", comment: ""), index + 1)
            : NSLocalizedString("待发追问", comment: "")
        guard !item.attachments.isEmpty else { return base }
        let suffix = String(format: NSLocalizedString("含 %d 个附件", comment: ""), item.attachments.count)
        return "\(base) · \(suffix)"
    }

    private var previewLine: String {
        ComposerTextPreview.singleLine(item.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                Text(titleText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onSteer) {
                    HStack(spacing: 4) {
                        Text(isRunning
                             ? NSLocalizedString("立即转向", comment: "")
                             : NSLocalizedString("立即发送", comment: ""))
                            .font(.system(size: 11, weight: .medium))
                        if isRunning && index == 0 {
                            Text("⌘↵")
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                        }
                    }
                    .foregroundStyle(hoveringSteer
                                     ? ThemeColor.kText.color(for: colorScheme)
                                     : ThemeColor.kTextSubtle.color(for: colorScheme))
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(hoveringSteer ? 0.18 : 0.10)
                                    : Color.black.opacity(hoveringSteer ? 0.12 : 0.06)
                            )
                    )
                }
                .buttonStyle(.pressless)
                .onHover { hoveringSteer = $0 }
                .accessibilityIdentifier("composer-steer-followup-" + item.id)

                Button(action: onRemove) {
                    Image(mingCute: "xmark", size: 9.5)
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.86) : Color.black.opacity(0.68))
                        .frame(width: 20, height: 20)
                        .background(
                            Circle().fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(hoveringClose ? 0.2 : 0.12)
                                    : Color.black.opacity(hoveringClose ? 0.14 : 0.08)
                            )
                        )
                }
                .buttonStyle(.pressless)
                .onHover { hoveringClose = $0 }
                .accessibilityLabel(NSLocalizedString("移除待发追问", comment: ""))
                .accessibilityIdentifier("composer-remove-followup-" + item.id)
            }

            Button(action: onEdit) {
                Text(previewLine)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .help(NSLocalizedString("点击回填编辑", comment: ""))
            .accessibilityLabel(previewLine)
            .accessibilityIdentifier("composer-edit-followup-" + item.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(height: ComposerCardMetrics.quoteRowHeight)
        .help(String(previewLine.prefix(180)))
    }
}

// MARK: - Muse-style Composer Media / File / Pasted Text Tray

enum ComposerTrayItem: Identifiable, Equatable {
    case attachment(AttachmentRef)
    case pastedText(MessagePastedText)

    var id: String {
        switch self {
        case .attachment(let ref): "attachment:\(ref.id)"
        case .pastedText(let snippet): "pasted:\(snippet.id)"
        }
    }
}

struct ComposerMediaTray: View {
    let attachments: [AttachmentRef]
    let thumbnails: [String: Data]
    let pastedTexts: [MessagePastedText]
    var linkedSources: [String: LinkedAttachmentSource] = [:]
    let onRemoveAttachment: (AttachmentRef) -> Void
    let onRemovePastedText: (String) -> Void
    let onExpandPastedText: (MessagePastedText) -> Void

    private var items: [ComposerTrayItem] {
        attachments.map { .attachment($0) } + pastedTexts.map { .pastedText($0) }
    }

    var body: some View {
        AskyScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    switch item {
                    case .attachment(let ref):
                        if ref.kind == .image {
                            MuseImageTile(
                                attachment: ref,
                                thumbnail: thumbnails[ref.id],
                                linkedSource: linkedSources[ref.id],
                                onRemove: { onRemoveAttachment(ref) }
                            )
                        } else {
                            MuseFileTile(
                                attachment: ref,
                                onRemove: { onRemoveAttachment(ref) }
                            )
                        }
                    case .pastedText(let snippet):
                        MusePastedTextTile(
                            snippet: snippet,
                            onRemove: { onRemovePastedText(snippet.id) },
                            onExpandToDraft: { onExpandPastedText(snippet) }
                        )
                    }
                }
            }
        }
        .frame(height: ComposerCardMetrics.mediaCardHeight)
    }
}

private struct TileCloseBadge: View {
    let accessibilityLabel: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(mingCute: "xmark", size: 9.5)
                .foregroundStyle(.white.opacity(0.94))
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(Color.black.opacity(hovering ? 0.72 : 0.52))
                        .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        }
        .buttonStyle(.pressScale)
        .actionArrowCursor()
        .onHover { hovering = $0 }
        .padding(5)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct LinkedAppSourceBadge: View {
    let source: LinkedAttachmentSource
    @State private var loadedIcon: NSImage?

    var body: some View {
        let request = source.bundleIdentifier.map { LauncherArtworkRequest.application(bundleID: $0) }
        let warm = request.flatMap { ToolService.cachedLauncherPresentation(for: $0)?.icon }
        let icon = warm ?? loadedIcon
        Group {
            if let icon {
                Image(nsImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(mingCute: "macwindow", size: 11)
                    .foregroundStyle(.white.opacity(0.92))
            }
        }
        .frame(width: 16, height: 16)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.52))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(.white.opacity(0.2), lineWidth: 0.5)
                )
        )
        .padding(5)
        .task(id: source.bundleIdentifier) {
            guard let request, warm == nil else { return }
            loadedIcon = await ToolService.loadLauncherPresentation(for: request)?.icon
        }
        .help(source.windowTitle.isEmpty ? source.appName : "\(source.appName) · \(source.windowTitle)")
        .accessibilityLabel(source.appName)
    }
}

private struct MuseImageTile: View {
    let attachment: AttachmentRef
    let thumbnail: Data?
    var linkedSource: LinkedAttachmentSource? = nil
    let onRemove: () -> Void
    @State private var loadedImage: NSImage?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
        let previewImage = loadedImage ?? thumbnail.flatMap(NSImage.init(data:))
        ZStack {
            if let image = previewImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                Image(mingCute: "photo", size: 22)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            }
        }
        .frame(width: ComposerCardMetrics.mediaCardWidth, height: ComposerCardMetrics.mediaCardHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.1) : .black.opacity(0.08), lineWidth: 0.5))
        .contentShape(shape)
        .onTapGesture {
            AttachmentPreviewOpener.openImage(attachment, fallbackImage: loadedImage, fallbackData: thumbnail)
        }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: String(format: NSLocalizedString("删除附件：%@", comment: ""), fileName),
                action: onRemove
            )
        }
        .overlay(alignment: .bottomTrailing) {
            if let linkedSource {
                LinkedAppSourceBadge(source: linkedSource)
            }
        }
        .task(id: "\(attachment.id)#\(attachment.path)#\(displayScale)") {
            guard thumbnail == nil, loadedImage == nil else { return }
            loadedImage = await AttachmentThumbnailLoader.load(
                for: attachment,
                pointSize: CGSize(
                    width: ComposerCardMetrics.mediaCardWidth,
                    height: ComposerCardMetrics.mediaCardHeight
                ),
                displayScale: displayScale
            )
        }
        .help(fileName)
    }
}

private struct MuseFileTile: View {
    let attachment: AttachmentRef
    let onRemove: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }

    private var surfaceFill: Color {
        SolidWindowPalette.composerSurfaceFill(
            colorScheme,
            reduceTransparency: reduceTransparency,
            hovered: hovering
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
        VStack(spacing: 6) {
            Spacer(minLength: 10)
            Image(mingCute: "doc", size: 22)
                .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            Text(fileName)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .fileNameLineLimit(1)
                .padding(.horizontal, 7)
            Spacer(minLength: 6)
        }
        .frame(width: ComposerCardMetrics.mediaCardWidth, height: ComposerCardMetrics.mediaCardHeight)
        .background(shape.fill(surfaceFill))
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.06), lineWidth: 0.5))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture {
            AttachmentPreviewOpener.openFile(attachment)
        }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: String(format: NSLocalizedString("删除附件：%@", comment: ""), fileName),
                action: onRemove
            )
        }
        .help("\(fileName) (\(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteSize), countStyle: .file)))")
    }
}

private struct MusePastedTextTile: View {
    let snippet: MessagePastedText
    let onRemove: () -> Void
    let onExpandToDraft: () -> Void
    @State private var hovering = false
    @State private var showingPopover = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var surfaceFill: Color {
        SolidWindowPalette.composerSurfaceFill(
            colorScheme,
            reduceTransparency: reduceTransparency,
            hovered: hovering,
            lighterFallback: true
        )
    }

    private var trimmedSnippet: String {
        snippet.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerCardMetrics.innerCornerRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            Text(trimmedSnippet)
                .font(.system(size: 11, weight: .regular))
                .lineSpacing(2)
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 8)
                .padding(.leading, 9)
                .padding(.trailing, 26)
                .padding(.bottom, 25)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.58),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            Text(String(format: NSLocalizedString("%d 字", comment: ""), snippet.text.count))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06))
                )
                .padding(.leading, 8)
                .padding(.bottom, 6)
        }
        .frame(width: ComposerCardMetrics.pastedTextCardWidth, height: ComposerCardMetrics.mediaCardHeight)
        .background(shape.fill(surfaceFill))
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.09) : .black.opacity(0.07), lineWidth: 0.5))
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture { showingPopover = true }
        .overlay(alignment: .topTrailing) {
            TileCloseBadge(
                accessibilityLabel: NSLocalizedString("移除粘贴文本", comment: ""),
                action: onRemove
            )
        }
        .popover(isPresented: $showingPopover, arrowEdge: .top) {
            PastedTextPreviewPopover(
                snippet: snippet,
                onExpandToDraft: {
                    showingPopover = false
                    onExpandToDraft()
                }
            )
        }
        .help(String(ComposerTextPreview.singleLine(snippet.text).prefix(140)))
    }
}

// MARK: - Shared Attachment Preview Routing

enum AttachmentThumbnailLoader {
    static func load(for attachment: AttachmentRef, pointSize: CGSize, displayScale: CGFloat) async -> NSImage? {
        let scale = max(displayScale, 1)
        let targetPixelSize = CGSize(width: pointSize.width * scale, height: pointSize.height * scale)
        return await Task.detached(priority: .utility) { () -> NSImage? in
            if let cgImage = ComposerAttachmentService.thumbnailCGImage(
                for: attachment,
                targetPixelSize: targetPixelSize
            ) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            return NSImage(contentsOfFile: attachment.path)
        }.value
    }
}

@MainActor
private enum AttachmentPreviewOpener {
    static func openImage(_ attachment: AttachmentRef, fallbackImage: NSImage? = nil, fallbackData: Data? = nil) {
        let url = URL(filePath: attachment.path)
        let fileName = url.lastPathComponent
        let file = PreviewFile.image(url)
        if file.isAvailable {
            ContentPreviewWindow.shared.show(file: file, label: fileName)
        } else if let image = fallbackImage ?? fallbackData.flatMap(NSImage.init(data:)) {
            ContentPreviewWindow.shared.show(image: image, label: fileName)
        }
    }

    static func openImageGallery(_ attachments: [AttachmentRef], initialIndex: Int,
                                 fallbackImages: [String: NSImage] = [:]) {
        let items = attachments.map { attachment -> PreviewGalleryItem in
            let url = URL(filePath: attachment.path)
            let fileName = url.lastPathComponent
            let file = PreviewFile.image(url)
            return PreviewGalleryItem(
                id: attachment.id,
                label: fileName,
                file: file.isAvailable ? file : nil,
                fallbackImage: fallbackImages[attachment.id]
            )
        }
        ContentPreviewWindow.shared.show(gallery: items, initialIndex: initialIndex)
    }

    static func openFile(_ attachment: AttachmentRef) {
        let url = URL(filePath: attachment.path)
        if let preview = PreviewFile(url: url), preview.isAvailable {
            ContentPreviewWindow.shared.show(file: preview, label: url.lastPathComponent)
        } else if FileManager.default.fileExists(atPath: url.path) {
            ToolService.revealInFinder(url)
        }
    }
}

private struct PastedTextPreviewPopover: View {
    let snippet: MessagePastedText
    var onExpandToDraft: (() -> Void)? = nil
    @State private var copied = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(mingCute: "doc.on.clipboard", size: 14)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
                Text(String(format: NSLocalizedString("粘贴文本 · %d 字", comment: ""), snippet.text.count))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                Spacer(minLength: 12)
                if let onExpandToDraft, AgentModel.canExpandPastedText(snippet) {
                    Button(NSLocalizedString("展开到输入框", comment: ""), action: onExpandToDraft)
                        .buttonStyle(SolidActionButtonStyle(radius: 6, horizontalPadding: 8, minHeight: 24))
                }
                Button(copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制", comment: "")) {
                    if MessageClipboard.copy(snippet.text) {
                        copied = true
                    }
                }
                .buttonStyle(SolidActionButtonStyle(radius: 6, horizontalPadding: 8, minHeight: 24))
            }
            .font(.system(size: 12))
            AskyScrollView {
                Text(snippet.text)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
        }
        .padding(14)
        .frame(width: 380)
    }
}

// MARK: - Creative Sent Message Presentation

private struct QuoteNaturalHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct QuotePreviewHeightClampLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let width = proposal.width.map { min(natural.width, $0) } ?? natural.width
        return CGSize(width: width, height: min(natural.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let natural = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        content.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: natural.height)
        )
    }
}

private struct SentReplyMarkdownPreview: View {
    let text: String
    var maxHeight: CGFloat = 132
    @State private var isOverflowing = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let parts = ChatFormParser.parse(text, streaming: false)
        let content = Group {
            if parts.isEmpty {
                Text(NSLocalizedString("回复消息", comment: ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(parts) { part in
                        switch part.content {
                        case .markdown(let body):
                            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                ChatMarkdownView(text: trimmed, compactQuote: true)
                                    .environment(\.chatMarkdownInBubble, true)
                            }
                        case .form(let form):
                            let summary = ComposerTextPreview.singleLine(
                                form.title ?? form.fields.map(\.label).joined(separator: "、")
                            )
                            if !summary.isEmpty {
                                Text(summary)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        }

        let clamped = QuotePreviewHeightClampLayout(maxHeight: maxHeight) {
            content
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: QuoteNaturalHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .clipped()
        .onPreferenceChange(QuoteNaturalHeightKey.self) { height in
            let next = height > maxHeight + 1
            if isOverflowing != next { isOverflowing = next }
        }

        if isOverflowing {
            clamped.mask(
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                }
            )
        } else {
            clamped
        }
    }
}

/// Muse-style sent quote card designed to sit tucked right behind the user's reply bubble.
struct SentQuoteBubbleCard: View {
    let quotes: [MessageQuote]
    let overlapsBelow: Bool
    let canRevealReply: (String) -> Bool
    let onRevealReply: (MessageQuote) -> Void
    @State private var activeFullQuote: MessageQuote?
    @Environment(\.colorScheme) private var colorScheme

    private var surfaceFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045)
    }

    private var codeBackground: NSColor {
        colorScheme == .dark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.065)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(quotes) { quote in
                let isReply = quote.kind == .reply
                let disabled = isReply && !canRevealReply(quote.sourceMessageID)
                let preview = ComposerTextPreview.quotePreviewContent(quote)
                Button {
                    if isReply {
                        onRevealReply(quote)
                    } else {
                        activeFullQuote = quote
                    }
                } label: {
                    Group {
                        if isReply, !quote.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            SentReplyMarkdownPreview(text: quote.text)
                        } else {
                            QuotePreviewText(
                                content: preview,
                                fontSize: 13,
                                lineLimit: 2,
                                lineSpacing: 3,
                                shrinkToFit: true,
                                foreground: NSColor(ThemeColor.kTextSubtle.color(for: colorScheme)),
                                codeBackground: codeBackground
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .allowsHitTesting(false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .disabled(disabled)
                .pointingHandCursor(enabled: !disabled)
                .help(String(preview.plainText.prefix(180)))
                .accessibilityLabel(isReply ? NSLocalizedString("查看原回复", comment: "") : preview.plainText)
                .accessibilityIdentifier(isReply ? "reply-reference-" + quote.id : "quote-reference-" + quote.id)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, overlapsBelow ? 20 : 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(surfaceFill)
        )
        .popover(item: $activeFullQuote, arrowEdge: .top) { quote in
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString("引用内容", comment: ""))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                AskyScrollView {
                    Text(quote.text)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
            .padding(12)
            .frame(width: 340)
        }
        .frame(maxWidth: AgentLayout.userBubbleMaxWidth, alignment: .trailing)
    }
}

/// Sent attachments separated by media type:
/// - Images render in a Muse-style photo grid capped at 9 tiles (`+N` scrim on the 9th tile when overflowing)
///   that opens the multi-image preview window on click.
/// - Files and pasted notes render below as clean right-aligned cards.
struct SentAttachmentDeck: View {
    let attachments: [AttachmentRef]
    let pastedTexts: [MessagePastedText]

    private var imageAttachments: [AttachmentRef] {
        attachments.filter { $0.kind == .image }
    }

    private var nonImageItems: [ComposerTrayItem] {
        attachments.filter { $0.kind != .image }.map { .attachment($0) }
            + pastedTexts.map { .pastedText($0) }
    }

    var body: some View {
        let images = imageAttachments
        let others = nonImageItems
        if !images.isEmpty || !others.isEmpty {
            VStack(alignment: .trailing, spacing: 8) {
                if images.count == 1, let only = images.first {
                    SentHeroImageCard(attachment: only)
                } else if images.count > 1 {
                    SentImageGrid(attachments: images)
                }

                if !others.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(others) { item in
                            switch item {
                            case .attachment(let ref):
                                SentTactileFileCard(attachment: ref, compact: false)
                            case .pastedText(let snippet):
                                SentDogEarNoteCard(snippet: snippet, compact: false)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Muse-style square photo grid capped at 9 visible tiles (`+N` scrim on the 9th tile when overflowing).
/// Clicking any tile opens the full multi-image preview starting at that index.
private struct SentImageGrid: View {
    let attachments: [AttachmentRef]

    private static let maxVisible = 9
    private static let spacing: CGFloat = 3
    private static let outerRadius: CGFloat = 16
    private static let innerRadius: CGFloat = 4

    @State private var loadedImages: [String: NSImage] = [:]

    private var visibleCount: Int { min(attachments.count, Self.maxVisible) }
    private var overflowCount: Int { max(0, attachments.count - Self.maxVisible) }
    private var columns: Int { (visibleCount == 2 || visibleCount == 4) ? 2 : 3 }
    private var tileSize: CGFloat { columns == 2 ? 128.5 : 86 }

    private var rows: [[Int]] {
        var result: [[Int]] = []
        var idx = 0
        while idx < visibleCount {
            let end = min(idx + columns, visibleCount)
            result.append(Array(idx..<end))
            idx = end
        }
        return result
    }

    private func occupiedPositions(for gridRows: [[Int]]) -> Set<GridPosition> {
        var set: Set<GridPosition> = []
        for (rowIdx, row) in gridRows.enumerated() {
            let colOffset = columns - row.count
            for (localCol, _) in row.enumerated() {
                set.insert(GridPosition(row: rowIdx, col: colOffset + localCol))
            }
        }
        return set
    }

    private func cornerRadii(row: Int, col: Int, occupied: Set<GridPosition>) -> RectangleCornerRadii {
        let hasTop = occupied.contains(GridPosition(row: row - 1, col: col))
        let hasBottom = occupied.contains(GridPosition(row: row + 1, col: col))
        let hasLeft = occupied.contains(GridPosition(row: row, col: col - 1))
        let hasRight = occupied.contains(GridPosition(row: row, col: col + 1))

        return RectangleCornerRadii(
            topLeading: (!hasTop && !hasLeft) ? Self.outerRadius : Self.innerRadius,
            bottomLeading: (!hasBottom && !hasLeft) ? Self.outerRadius : Self.innerRadius,
            bottomTrailing: (!hasBottom && !hasRight) ? Self.outerRadius : Self.innerRadius,
            topTrailing: (!hasTop && !hasRight) ? Self.outerRadius : Self.innerRadius
        )
    }

    var body: some View {
        let gridRows = rows
        let occupied = occupiedPositions(for: gridRows)

        VStack(alignment: .trailing, spacing: Self.spacing) {
            ForEach(Array(gridRows.enumerated()), id: \.offset) { rowIdx, row in
                let colOffset = columns - row.count
                HStack(spacing: Self.spacing) {
                    ForEach(Array(row.enumerated()), id: \.element) { localCol, itemIndex in
                        let attachment = attachments[itemIndex]
                        let col = colOffset + localCol
                        let isOverflowTile = (itemIndex == Self.maxVisible - 1) && overflowCount > 0
                        SentGridImageTile(
                            attachment: attachment,
                            size: tileSize,
                            radii: cornerRadii(row: rowIdx, col: col, occupied: occupied),
                            overflowCount: isOverflowTile ? overflowCount : 0,
                            onLoaded: { image in loadedImages[attachment.id] = image },
                            onTap: {
                                AttachmentPreviewOpener.openImageGallery(
                                    attachments,
                                    initialIndex: itemIndex,
                                    fallbackImages: loadedImages
                                )
                            }
                        )
                    }
                }
            }
        }
    }
}

private struct GridPosition: Hashable {
    let row: Int
    let col: Int
}

private struct SentGridImageTile: View {
    let attachment: AttachmentRef
    let size: CGFloat
    let radii: RectangleCornerRadii
    let overflowCount: Int
    let onLoaded: (NSImage) -> Void
    let onTap: () -> Void

    @State private var loadedImage: NSImage?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
        ZStack {
            if let image = loadedImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
            } else {
                Rectangle().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                Image(mingCute: "photo", size: 22)
                    .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
            }

            if overflowCount > 0 {
                Color.black.opacity(0.54)
                Text("+\(overflowCount)")
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08), lineWidth: 0.75))
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            overflowCount > 0
                ? String(format: NSLocalizedString("查看全部图片，还有 %d 张", comment: ""), overflowCount)
                : URL(filePath: attachment.path).lastPathComponent
        )
        .task(id: "\(attachment.id)#\(attachment.path)#\(Int(size.rounded()))#\(displayScale)") {
            let image = await AttachmentThumbnailLoader.load(
                for: attachment,
                pointSize: CGSize(width: size, height: size),
                displayScale: displayScale
            )
            if let image {
                loadedImage = image
                onLoaded(image)
            }
        }
    }
}

private struct SentHeroImageCard: View {
    let attachment: AttachmentRef
    @State private var loadedImage: NSImage?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if let image = loadedImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 168, height: 126)
            } else {
                ZStack {
                    Rectangle().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                    Image(mingCute: "photo", size: 28)
                        .foregroundStyle(ThemeColor.kIconSubtle.color(for: colorScheme))
                }
                .frame(width: 168, height: 126)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08), lineWidth: 0.75))
        .contentShape(shape)
        .onTapGesture {
            AttachmentPreviewOpener.openImage(attachment, fallbackImage: loadedImage)
        }
        .task(id: "\(attachment.path)#\(displayScale)") {
            loadedImage = await AttachmentThumbnailLoader.load(
                for: attachment,
                pointSize: CGSize(width: 168, height: 126),
                displayScale: displayScale
            )
        }
    }
}

private struct SentTactileFileCard: View {
    let attachment: AttachmentRef
    let compact: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fileName: String { URL(filePath: attachment.path).lastPathComponent }
    private var fileExt: String? { ComposerTextPreview.fileExtensionLabel(attachment.path) }
    private var fileSize: String { ByteCountFormatter.string(fromByteCount: Int64(attachment.byteSize), countStyle: .file) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let cardFill = SolidWindowPalette.sentFileCardFill(colorScheme, hovered: hovering)
        let neutralIconColor = ThemeColor.kIconSubtle.color(for: colorScheme)
        let neutralBadgeTextColor = ThemeColor.kTextSubtle.color(for: colorScheme)
        let neutralBadgeFill = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)

        Group {
            if compact {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(mingCute: "doc", size: 18)
                            .foregroundStyle(neutralIconColor)
                        Spacer(minLength: 0)
                        if let fileExt {
                            Text(fileExt)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(neutralBadgeTextColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(neutralBadgeFill, in: .capsule)
                        }
                    }
                    Spacer(minLength: 2)
                    Text(fileName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                        .fileNameLineLimit(2)
                }
                .padding(10)
                .frame(width: 94, height: 86, alignment: .topLeading)
            } else {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                        Image(mingCute: "doc", size: 20)
                            .foregroundStyle(neutralIconColor)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(fileName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                            .fileNameLineLimit(1)
                        HStack(spacing: 5) {
                            if let fileExt {
                                Text(fileExt)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(neutralBadgeTextColor)
                            }
                            Text(fileSize)
                                .font(.system(size: 11.5))
                                .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                        }
                    }
                    .frame(maxWidth: 160, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
        .background(shape.fill(cardFill))
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.08), lineWidth: 0.75))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture {
            AttachmentPreviewOpener.openFile(attachment)
        }
        .help("\(fileName) (\(fileSize))")
    }
}

/// A miniature dog-eared paper manuscript card for sent long pasted text.
private struct SentDogEarNoteCard: View {
    let snippet: MessagePastedText
    let compact: Bool
    @State private var showingPopover = false
    @State private var isOverflowing = false
    @Environment(\.colorScheme) private var colorScheme

    private var trimmed: String {
        snippet.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let width: CGFloat = compact ? 116 : 224
        let height: CGFloat = compact ? 90 : 114
        let dogEarSize: CGFloat = compact ? 15 : 18
        let textPadding = EdgeInsets(
            top: compact ? 9 : 11,
            leading: compact ? 10 : 12,
            bottom: compact ? 28 : 34,
            trailing: dogEarSize + 6
        )
        let maxTextHeight = height - textPadding.top - textPadding.bottom
        let shape = DogEarCardShape(cornerRadius: 14, foldSize: dogEarSize)
        let paperFill = SolidWindowPalette.sentNoteCardFill(colorScheme)

        // Clamp the manuscript to the space above the character count and only fade the last
        // few points when the text is actually cut off, matching the sent quote card.
        let clamped = QuotePreviewHeightClampLayout(maxHeight: maxTextHeight) {
            Text(trimmed)
                .font(.system(size: compact ? 11 : 12.5, weight: .regular))
                .lineSpacing(compact ? 2 : 2.5)
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: QuoteNaturalHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .clipped()
        .onPreferenceChange(QuoteNaturalHeightKey.self) { natural in
            let next = natural > maxTextHeight + 1
            if isOverflowing != next { isOverflowing = next }
        }

        ZStack(alignment: .bottomLeading) {
            Group {
                if isOverflowing {
                    clamped.mask(
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 24)
                        }
                    )
                } else {
                    clamped
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(textPadding)

            Text(String(format: NSLocalizedString("%d 字", comment: ""), snippet.text.count))
                .font(.system(size: compact ? 10.5 : 11.5, weight: .regular))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                .padding(.leading, compact ? 10 : 12)
                .padding(.bottom, compact ? 8 : 10)
        }
        .frame(width: width, height: height)
        .background(shape.fill(paperFill))
        .overlay(alignment: .topTrailing) {
            DogEarFlapShape(foldSize: dogEarSize)
                .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07))
                .frame(width: dogEarSize, height: dogEarSize)
        }
        .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.09), lineWidth: 0.75))
        .contentShape(shape)
        .onTapGesture { showingPopover = true }
        .popover(isPresented: $showingPopover, arrowEdge: .leading) {
            PastedTextPreviewPopover(snippet: snippet)
        }
        .help(String(ComposerTextPreview.singleLine(snippet.text).prefix(140)))
    }
}

private struct DogEarCardShape: InsettableShape {
    let cornerRadius: CGFloat
    let foldSize: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> DogEarCardShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let cr = max(0, min(cornerRadius - insetAmount, min(r.width, r.height) / 2))
        let fold = max(0, foldSize - insetAmount * 0.5)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + cr, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
        path.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr,
                    startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: r.minX + cr, y: r.maxY))
        path.addArc(center: CGPoint(x: r.minX + cr, y: r.maxY - cr), radius: cr,
                    startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + cr))
        path.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

private struct DogEarFlapShape: Shape {
    let foldSize: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + 4, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - 4),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}
