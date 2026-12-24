import AppKit
import Contracts
import CoreGraphics
import CoreText
import Foundation

/// Native document renderer that turns Markdown or raw text into PDF, DOCX, RTF, HTML, CSV, or plain files
/// without external binaries or WebKit IPC, safe for both the macOS app and headless Swift tests.
public enum DocumentFileGenerator {
    // file_create writes without a prompt. Unknown types must never fall through to plain text.
    static func validateExtension(_ ext: String) throws {
        switch ext.lowercased() {
        case "pdf", "docx", "rtf", "html", "htm", "md", "markdown", "txt", "csv", "tsv",
             "json", "jsonl", "yaml", "yml", "xml", "toml", "ini", "cfg", "conf", "log", "sql",
             "tex", "bib", "ics", "vcf", "diff", "patch", "swift", "c", "h", "cpp", "hpp", "m",
             "mm", "rs", "go", "java", "kt", "ts", "tsx", "jsx", "css", "scss", "less", "vue",
             "svelte", "graphql", "proto":
            return
        default:
            throw ToolError(.invalidArguments, CoreLocalization.text("文件名无效，请提供不含路径分隔符的合法文件名"))
        }
    }

    public struct Output: Sendable {
        public let data: Data
        public let pageCount: Int?
    }

    public enum GenerationError: Error, LocalizedError {
        case emptyContent
        case pdfContextFailed
        case richExportFailed

        public var errorDescription: String? {
            switch self {
            case .emptyContent: return "File content cannot be empty"
            case .pdfContextFailed: return "Failed to create PDF context"
            case .richExportFailed: return "Failed to export rich document"
            }
        }
    }

    public static func generate(
        content: String,
        fileExtension: String,
        title: String? = nil
    ) throws -> Output {
        try validateExtension(fileExtension)
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GenerationError.emptyContent
        }

        let ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch ext {
        case "pdf":
            let blocks = MarkdownDocumentParser.parse(normalized)
            return try DocumentPDFRenderer.render(blocks: blocks, title: title)
        case "docx":
            let blocks = MarkdownDocumentParser.parse(normalized)
            let data = try RichDocumentRenderer.render(blocks: blocks, type: .officeOpenXML, title: title)
            return Output(data: data, pageCount: nil)
        case "rtf":
            let blocks = MarkdownDocumentParser.parse(normalized)
            let data = try RichDocumentRenderer.render(blocks: blocks, type: .rtf, title: title)
            return Output(data: data, pageCount: nil)
        case "html", "htm":
            let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("<!doctype") || trimmed.hasPrefix("<html") {
                return Output(data: Data(normalized.utf8), pageCount: nil)
            }
            let blocks = MarkdownDocumentParser.parse(normalized)
            let html = HTMLDocumentRenderer.render(blocks: blocks, title: title)
            return Output(data: Data(html.utf8), pageCount: nil)
        case "csv":
            // Prefix UTF-8 BOM so Microsoft Excel on macOS/Windows decodes Chinese/UTF-8 CSVs cleanly.
            let withBOM = normalized.hasPrefix("\u{FEFF}") ? normalized : ("\u{FEFF}" + normalized)
            return Output(data: Data(withBOM.utf8), pageCount: nil)
        default:
            return Output(data: Data(normalized.utf8), pageCount: nil)
        }
    }
}

// MARK: - Lightweight Markdown Block & Inline Parser

enum DocumentBlock: Equatable {
    case heading(level: Int, inlines: [DocumentInline])
    case paragraph([DocumentInline])
    case bulletItem(indent: Int, marker: String, inlines: [DocumentInline])
    case blockquote([DocumentInline])
    case codeBlock(language: String?, code: String)
    case table(headers: [[DocumentInline]], rows: [[[DocumentInline]]])
    case horizontalRule
}

enum DocumentInline: Equatable {
    case text(String)
    case bold(String)
    case italic(String)
    case boldItalic(String)
    case code(String)
    case strikethrough(String)
    case link(label: String, url: String)

    static func allowedLink(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }
}

enum MarkdownDocumentParser {
    static func parse(_ source: String) -> [DocumentBlock] {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [DocumentBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if let fence = parseFenceStart(trimmed) {
                i += 1
                var codeLines: [String] = []
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if isFenceClose(candidate, char: fence.char, minLength: fence.length) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // ATX heading
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, inlines: parseInlines(heading.text)))
                i += 1
                continue
            }

            // Horizontal rule
            if isHorizontalRule(trimmed) {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }

            // GFM table
            if i + 1 < lines.count,
               isTableHeader(trimmed),
               isTableDelimiter(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let headerCells = splitTableRow(trimmed).map { parseInlines($0) }
                i += 2
                var bodyRows: [[[DocumentInline]]] = []
                while i < lines.count {
                    let rowTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") || parseFenceStart(rowTrimmed) != nil {
                        break
                    }
                    if isTableDelimiter(rowTrimmed) {
                        i += 1
                        continue
                    }
                    var cells = splitTableRow(rowTrimmed).map { parseInlines($0) }
                    while cells.count < headerCells.count { cells.append([]) }
                    if cells.count > headerCells.count { cells = Array(cells.prefix(headerCells.count)) }
                    bodyRows.append(cells)
                    i += 1
                }
                blocks.append(.table(headers: headerCells, rows: bodyRows))
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let current = lines[i].trimmingCharacters(in: .whitespaces)
                    guard current.hasPrefix(">") else { break }
                    var stripped = String(current.dropFirst())
                    if stripped.hasPrefix(" ") { stripped.removeFirst() }
                    quoteLines.append(stripped)
                    i += 1
                }
                blocks.append(.blockquote(parseInlines(quoteLines.joined(separator: "\n"))))
                continue
            }

            // List item (unordered, ordered, or task checkbox)
            if let item = parseListItem(line) {
                blocks.append(.bulletItem(indent: item.indent, marker: item.marker, inlines: parseInlines(item.text)))
                i += 1
                continue
            }

            // Paragraph (accumulate consecutive plain lines)
            var paraLines: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let nextLine = lines[i]
                let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty
                    || parseFenceStart(nextTrimmed) != nil
                    || parseHeading(nextTrimmed) != nil
                    || isHorizontalRule(nextTrimmed)
                    || nextTrimmed.hasPrefix(">")
                    || parseListItem(nextLine) != nil {
                    break
                }
                if i + 1 < lines.count,
                   isTableHeader(nextTrimmed),
                   isTableDelimiter(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                    break
                }
                paraLines.append(nextTrimmed)
                i += 1
            }
            blocks.append(.paragraph(parseInlines(paraLines.joined(separator: " "))))
        }

        return blocks
    }

    static func parseInlines(_ text: String) -> [DocumentInline] {
        var result: [DocumentInline] = []
        var buffer = ""
        let chars = Array(text)
        let n = chars.count
        var i = 0

        func flush() {
            if !buffer.isEmpty {
                result.append(.text(buffer))
                buffer = ""
            }
        }

        while i < n {
            let ch = chars[i]

            // Backslash escape
            if ch == "\\", i + 1 < n {
                buffer.append(chars[i + 1])
                i += 2
                continue
            }

            // Inline code `...`
            if ch == "`" {
                var ticks = 0
                while i + ticks < n, chars[i + ticks] == "`" { ticks += 1 }
                if let close = findRepeat(chars, char: "`", count: ticks, from: i + ticks) {
                    flush()
                    let inner = String(chars[(i + ticks)..<close]).trimmingCharacters(in: .whitespaces)
                    result.append(.code(inner))
                    i = close + ticks
                    continue
                }
            }

            // Link [label](url)
            if ch == "[" {
                if let link = parseLink(chars, from: i) {
                    flush()
                    result.append(.link(label: link.label, url: link.url))
                    i = link.nextIndex
                    continue
                }
            }

            // Bold-italic ***...***
            if ch == "*", i + 2 < n, chars[i + 1] == "*", chars[i + 2] == "*" {
                if let close = findRepeat(chars, char: "*", count: 3, from: i + 3), close > i + 3 {
                    flush()
                    result.append(.boldItalic(String(chars[(i + 3)..<close])))
                    i = close + 3
                    continue
                }
            }

            // Bold **...** or __...__
            if (ch == "*" || ch == "_"), i + 1 < n, chars[i + 1] == ch {
                if let close = findRepeat(chars, char: ch, count: 2, from: i + 2), close > i + 2 {
                    flush()
                    result.append(.bold(String(chars[(i + 2)..<close])))
                    i = close + 2
                    continue
                }
            }

            // Strikethrough ~~...~~
            if ch == "~", i + 1 < n, chars[i + 1] == "~" {
                if let close = findRepeat(chars, char: "~", count: 2, from: i + 2), close > i + 2 {
                    flush()
                    result.append(.strikethrough(String(chars[(i + 2)..<close])))
                    i = close + 2
                    continue
                }
            }

            // Italic *...*
            if ch == "*", i + 1 < n, chars[i + 1] != " " {
                if let close = findSingleDelimiter(chars, char: "*", from: i + 1), close > i + 1 {
                    flush()
                    result.append(.italic(String(chars[(i + 1)..<close])))
                    i = close + 1
                    continue
                }
            }

            buffer.append(ch)
            i += 1
        }
        flush()
        return result
    }

    private static func findRepeat(_ chars: [Character], char: Character, count: Int, from start: Int) -> Int? {
        var j = start
        while j + count <= chars.count {
            var matched = true
            for k in 0..<count {
                if chars[j + k] != char { matched = false; break }
            }
            if matched { return j }
            j += 1
        }
        return nil
    }

    private static func findSingleDelimiter(_ chars: [Character], char: Character, from start: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "\\", j + 1 < chars.count { j += 2; continue }
            if chars[j] == char {
                let prevIsSpace = j > start && chars[j - 1] == " "
                if !prevIsSpace { return j }
            }
            j += 1
        }
        return nil
    }

    private static func parseLink(_ chars: [Character], from start: Int) -> (label: String, url: String, nextIndex: Int)? {
        var j = start + 1
        while j < chars.count, chars[j] != "]" {
            if chars[j] == "\n" { return nil }
            j += 1
        }
        guard j < chars.count, chars[j] == "]", j + 1 < chars.count, chars[j + 1] == "(" else { return nil }
        let label = String(chars[(start + 1)..<j])
        var k = j + 2
        var depth = 1
        while k < chars.count {
            if chars[k] == "\n" { return nil }
            if chars[k] == "(" { depth += 1 }
            else if chars[k] == ")" {
                depth -= 1
                if depth == 0 {
                    let url = String(chars[(j + 2)..<k]).trimmingCharacters(in: .whitespaces)
                    return (label, url, k + 1)
                }
            }
            k += 1
        }
        return nil
    }

    private static func parseFenceStart(_ trimmed: String) -> (char: Character, length: Int, language: String?)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`", rest.contains("`") { return nil }
        return (first, count, rest.isEmpty ? nil : rest)
    }

    private static func isFenceClose(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        let count = trimmed.prefix(while: { $0 == char }).count
        return count >= minLength && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        var text = String(rest).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix(" #") || text == "#" {
            text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return (hashes, text)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " && $0 != "\t" }
        guard stripped.count >= 3, let first = stripped.first,
              first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseListItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indent = leadingSpaces.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
        let trimmed = String(line.dropFirst(leadingSpaces.count))

        // Unordered: - / * / +
        if trimmed.count >= 2, let first = trimmed.first, first == "-" || first == "*" || first == "+" {
            let second = trimmed[trimmed.index(after: trimmed.startIndex)]
            if second == " " || second == "\t" {
                let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("[ ] ") {
                    return (indent, "☐", String(body.dropFirst(4)))
                }
                if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
                    return (indent, "☑", String(body.dropFirst(4)))
                }
                return (indent, "•", body)
            }
        }

        // Ordered: 1. or 1)
        let digits = trimmed.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 4 {
            let afterDigits = trimmed.dropFirst(digits.count)
            if let punct = afterDigits.first, punct == "." || punct == ")" {
                let afterPunct = afterDigits.dropFirst()
                if afterPunct.first == " " || afterPunct.first == "\t" {
                    let body = String(afterPunct).trimmingCharacters(in: .whitespaces)
                    return (indent, "\(digits).", body)
                }
            }
        }
        return nil
    }

    private static func isTableHeader(_ trimmed: String) -> Bool {
        trimmed.contains("|") && !isTableDelimiter(trimmed) && !splitTableRow(trimmed).isEmpty
    }

    private static func isTableDelimiter(_ trimmed: String) -> Bool {
        guard trimmed.contains("-") else { return false }
        var body = trimmed[...]
        let hasPipe = body.contains("|")
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        let parts = body.split(separator: "|", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        if parts.count == 1 && !hasPipe { return false }
        return parts.allSatisfy { raw in
            var s = raw.trimmingCharacters(in: .whitespaces)[...]
            guard !s.isEmpty else { return false }
            if s.hasPrefix(":") { s = s.dropFirst() }
            if s.hasSuffix(":") { s = s.dropLast() }
            return !s.isEmpty && s.allSatisfy { $0 == "-" }
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - CoreText Paginated A4 PDF Renderer

enum DocumentPDFRenderer {
    private static let pageWidth: CGFloat = 595.28   // A4 width in pt
    private static let pageHeight: CGFloat = 841.89  // A4 height in pt
    private static let marginX: CGFloat = 54
    private static let marginTop: CGFloat = 56
    private static let marginBottom: CGFloat = 58
    private static var contentWidth: CGFloat { pageWidth - marginX * 2 }
    private static var contentTopY: CGFloat { pageHeight - marginTop }
    private static var contentBottomY: CGFloat { marginBottom }

    private static let textColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1)
    private static let subtleColor = NSColor(srgbRed: 0.36, green: 0.39, blue: 0.44, alpha: 1)
    private static let mutedColor = NSColor(srgbRed: 0.52, green: 0.55, blue: 0.60, alpha: 1)
    private static let linkColor = NSColor(srgbRed: 0.13, green: 0.40, blue: 0.78, alpha: 1)
    private static let ruleColor = NSColor(srgbRed: 0.86, green: 0.88, blue: 0.90, alpha: 1)
    private static let codeFillColor = NSColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 1)
    private static let quoteFillColor = NSColor(srgbRed: 0.965, green: 0.97, blue: 0.98, alpha: 1)
    private static let quoteBarColor = NSColor(srgbRed: 0.72, green: 0.76, blue: 0.82, alpha: 1)
    private static let tableHeaderFill = NSColor(srgbRed: 0.945, green: 0.955, blue: 0.97, alpha: 1)
    private static let tableBorderColor = NSColor(srgbRed: 0.83, green: 0.85, blue: 0.88, alpha: 1)

    static func render(blocks: [DocumentBlock], title: String?) throws -> DocumentFileGenerator.Output {
        // Two-pass rendering: first lay out / render into an in-memory PDF to know exact total pages,
        // or collect per-page drawing closures so footers can display "1 / N".
        var pages: [[(CGContext) -> Void]] = [[]]
        var cursorY = contentTopY

        func startNewPage() {
            pages.append([])
            cursorY = contentTopY
        }

        func addCommand(_ command: @escaping (CGContext) -> Void) {
            pages[pages.count - 1].append(command)
        }

        func ensureSpace(_ needed: CGFloat) {
            if cursorY - needed < contentBottomY, !pages[pages.count - 1].isEmpty {
                startNewPage()
            }
        }

        func drawPaginatedAttributedString(
            _ attributed: NSAttributedString,
            x: CGFloat,
            width: CGFloat,
            beforeSpacing: CGFloat = 0,
            afterSpacing: CGFloat = 8,
            keepTogetherIfSmall: CGFloat? = nil
        ) {
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let totalLength = attributed.length
            guard totalLength > 0 else { return }

            if !pages[pages.count - 1].isEmpty {
                cursorY -= beforeSpacing
            }

            if let keepHeight = keepTogetherIfSmall {
                let measured = measureHeight(framesetter: framesetter, width: width)
                if measured <= keepHeight {
                    ensureSpace(measured)
                }
            }

            var location = 0
            while location < totalLength {
                let availableHeight = cursorY - contentBottomY
                if availableHeight < 18 {
                    startNewPage()
                    continue
                }
                let range = CFRange(location: location, length: 0)
                let rect = CGRect(x: x, y: contentBottomY, width: width, height: availableHeight)
                let path = CGPath(rect: rect, transform: nil)
                let frame = CTFramesetterCreateFrame(framesetter, range, path, nil)
                let visible = CTFrameGetVisibleStringRange(frame)
                if visible.length == 0 {
                    if !pages[pages.count - 1].isEmpty {
                        startNewPage()
                        continue
                    } else {
                        break
                    }
                }
                let lines = CTFrameGetLines(frame) as! [CTLine]
                var origins = [CGPoint](repeating: .zero, count: lines.count)
                CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
                var usedHeight: CGFloat = 0
                if let lastLine = lines.last, let lastOrigin = origins.last {
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    CTLineGetTypographicBounds(lastLine, &ascent, &descent, &leading)
                    usedHeight = availableHeight - (lastOrigin.y - descent)
                }
                addCommand { ctx in
                    ctx.saveGState()
                    ctx.textMatrix = .identity
                    CTFrameDraw(frame, ctx)
                    ctx.restoreGState()
                }
                cursorY -= max(usedHeight, 14)
                location += visible.length
                if location < totalLength {
                    startNewPage()
                }
            }
            cursorY -= afterSpacing
        }

        for (index, block) in blocks.enumerated() {
            switch block {
            case .heading(let level, let inlines):
                let fontSize: CGFloat = switch level {
                case 1: 20
                case 2: 15.5
                case 3: 13
                default: 11.5
                }
                let before: CGFloat = index == 0 ? 0 : (level == 1 ? 16 : 12)
                let after: CGFloat = level == 1 ? 10 : 6
                let attr = buildAttributedString(
                    inlines: inlines,
                    baseSize: fontSize,
                    weight: .semibold,
                    color: textColor,
                    lineSpacing: 4
                )
                let framesetter = CTFramesetterCreateWithAttributedString(attr)
                let headingHeight = measureHeight(framesetter: framesetter, width: contentWidth)
                // Keep heading together with at least ~36 pt of following content.
                ensureSpace(before + headingHeight + 36)
                drawPaginatedAttributedString(attr, x: marginX, width: contentWidth, beforeSpacing: before, afterSpacing: level == 1 ? 5 : after)
                if level == 1 {
                    let ruleY = cursorY
                    addCommand { ctx in
                        ctx.saveGState()
                        ctx.setStrokeColor(Self.ruleColor.cgColor)
                        ctx.setLineWidth(0.75)
                        ctx.move(to: CGPoint(x: Self.marginX, y: ruleY))
                        ctx.addLine(to: CGPoint(x: Self.pageWidth - Self.marginX, y: ruleY))
                        ctx.strokePath()
                        ctx.restoreGState()
                    }
                    cursorY -= 10
                }

            case .paragraph(let inlines):
                let attr = buildAttributedString(inlines: inlines, baseSize: 10.5, weight: .regular, color: textColor, lineSpacing: 5)
                drawPaginatedAttributedString(attr, x: marginX, width: contentWidth, afterSpacing: 8)

            case .bulletItem(let indent, let marker, let inlines):
                let indentOffset = CGFloat(min(indent, 4)) * 16
                let markerWidth: CGFloat = max(16, CGFloat(marker.count) * 7 + 6)
                let bodyX = marginX + indentOffset + markerWidth
                let bodyWidth = max(120, contentWidth - indentOffset - markerWidth)
                let attr = buildAttributedString(inlines: inlines, baseSize: 10.5, weight: .regular, color: textColor, lineSpacing: 4.5)
                let markerAttr = NSAttributedString(string: marker, attributes: [
                    .font: font(size: 10.5, weight: .medium),
                    .foregroundColor: subtleColor
                ])
                ensureSpace(18)
                let markerTopY = cursorY
                let markerX = marginX + indentOffset
                addCommand { ctx in
                    ctx.saveGState()
                    ctx.textMatrix = .identity
                    let fs = CTFramesetterCreateWithAttributedString(markerAttr)
                    let rect = CGRect(x: markerX, y: markerTopY - 18, width: markerWidth, height: 18)
                    let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
                    CTFrameDraw(frame, ctx)
                    ctx.restoreGState()
                }
                drawPaginatedAttributedString(attr, x: bodyX, width: bodyWidth, afterSpacing: 4)

            case .blockquote(let inlines):
                let attr = buildAttributedString(inlines: inlines, baseSize: 10, weight: .regular, color: subtleColor, lineSpacing: 4.5)
                let padX: CGFloat = 12
                let padY: CGFloat = 8
                let boxWidth = contentWidth
                let textWidth = boxWidth - padX * 2 - 4
                let fs = CTFramesetterCreateWithAttributedString(attr)
                let textHeight = measureHeight(framesetter: fs, width: textWidth)
                let boxHeight = textHeight + padY * 2
                if boxHeight <= contentTopY - contentBottomY {
                    ensureSpace(boxHeight + 8)
                    let topY = cursorY
                    let rect = CGRect(x: marginX, y: topY - boxHeight, width: boxWidth, height: boxHeight)
                    addCommand { ctx in
                        ctx.saveGState()
                        ctx.setFillColor(Self.quoteFillColor.cgColor)
                        let bgPath = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
                        ctx.addPath(bgPath)
                        ctx.fillPath()
                        ctx.setFillColor(Self.quoteBarColor.cgColor)
                        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height))
                        ctx.restoreGState()
                    }
                    cursorY -= padY
                    drawPaginatedAttributedString(attr, x: marginX + padX + 3, width: textWidth, afterSpacing: padY + 8)
                } else {
                    drawPaginatedAttributedString(attr, x: marginX + padX, width: textWidth, afterSpacing: 8)
                }

            case .codeBlock(_, let code):
                let mono = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 3
                let attr = NSAttributedString(string: code, attributes: [
                    .font: mono,
                    .foregroundColor: textColor,
                    .paragraphStyle: style
                ])
                let padX: CGFloat = 10
                let padY: CGFloat = 8
                let textWidth = contentWidth - padX * 2
                let fs = CTFramesetterCreateWithAttributedString(attr)
                let measuredHeight = measureHeight(framesetter: fs, width: textWidth)
                let boxHeight = measuredHeight + padY * 2

                if boxHeight <= contentTopY - contentBottomY {
                    ensureSpace(boxHeight + 8)
                    let topY = cursorY
                    let rect = CGRect(x: marginX, y: topY - boxHeight, width: contentWidth, height: boxHeight)
                    addCommand { ctx in
                        ctx.saveGState()
                        ctx.setFillColor(Self.codeFillColor.cgColor)
                        let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                        ctx.addPath(path)
                        ctx.fillPath()
                        ctx.setStrokeColor(Self.ruleColor.cgColor)
                        ctx.setLineWidth(0.5)
                        ctx.addPath(path)
                        ctx.strokePath()
                        ctx.restoreGState()
                    }
                    cursorY -= padY
                    drawPaginatedAttributedString(attr, x: marginX + padX, width: textWidth, afterSpacing: padY + 8)
                } else {
                    drawPaginatedAttributedString(attr, x: marginX + padX, width: textWidth, afterSpacing: 10)
                }

            case .horizontalRule:
                ensureSpace(16)
                cursorY -= 6
                let y = cursorY
                addCommand { ctx in
                    ctx.saveGState()
                    ctx.setStrokeColor(Self.ruleColor.cgColor)
                    ctx.setLineWidth(0.75)
                    ctx.move(to: CGPoint(x: Self.marginX, y: y))
                    ctx.addLine(to: CGPoint(x: Self.pageWidth - Self.marginX, y: y))
                    ctx.strokePath()
                    ctx.restoreGState()
                }
                cursorY -= 10

            case .table(let headers, let rows):
                let colCount = max(1, headers.count)
                let colWidth = contentWidth / CGFloat(colCount)
                let cellPadX: CGFloat = 7
                let cellPadY: CGFloat = 6

                func drawRow(_ cells: [[DocumentInline]], isHeader: Bool) {
                    let attrs = cells.map {
                        buildAttributedString(
                            inlines: $0,
                            baseSize: 9.5,
                            weight: isHeader ? .semibold : .regular,
                            color: textColor,
                            lineSpacing: 3
                        )
                    }
                    let cellTextWidth = max(24, colWidth - cellPadX * 2)
                    let rowTextHeight = attrs.map {
                        measureHeight(framesetter: CTFramesetterCreateWithAttributedString($0), width: cellTextWidth)
                    }.max() ?? 14
                    let rowHeight = max(22, rowTextHeight + cellPadY * 2)

                    ensureSpace(rowHeight + 2)
                    let rowTopY = cursorY
                    let rowBottomY = rowTopY - rowHeight

                    addCommand { ctx in
                        ctx.saveGState()
                        let rowRect = CGRect(x: Self.marginX, y: rowBottomY, width: Self.contentWidth, height: rowHeight)
                        if isHeader {
                            ctx.setFillColor(Self.tableHeaderFill.cgColor)
                            ctx.fill(rowRect)
                        }
                        ctx.setStrokeColor(Self.tableBorderColor.cgColor)
                        ctx.setLineWidth(0.5)
                        ctx.stroke(rowRect)

                        for col in 0..<colCount {
                            let cellX = Self.marginX + CGFloat(col) * colWidth
                            if col > 0 {
                                ctx.move(to: CGPoint(x: cellX, y: rowBottomY))
                                ctx.addLine(to: CGPoint(x: cellX, y: rowTopY))
                                ctx.strokePath()
                            }
                            if col < attrs.count, attrs[col].length > 0 {
                                ctx.saveGState()
                                ctx.textMatrix = .identity
                                let fs = CTFramesetterCreateWithAttributedString(attrs[col])
                                let textRect = CGRect(
                                    x: cellX + cellPadX,
                                    y: rowBottomY + cellPadY,
                                    width: cellTextWidth,
                                    height: rowHeight - cellPadY * 2
                                )
                                let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: textRect, transform: nil), nil)
                                CTFrameDraw(frame, ctx)
                                ctx.restoreGState()
                            }
                        }
                        ctx.restoreGState()
                    }
                    cursorY = rowBottomY
                }

                cursorY -= 4
                drawRow(headers, isHeader: true)
                for row in rows {
                    drawRow(row, isHeader: false)
                }
                cursorY -= 10
            }
        }

        // Write PDF bytes
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else {
            throw DocumentFileGenerator.GenerationError.pdfContextFailed
        }
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        var auxiliary: [CFString: Any] = [kCGPDFContextCreator: "Asky"]
        if let title, !title.isEmpty {
            auxiliary[kCGPDFContextTitle] = title
        }
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, auxiliary as CFDictionary) else {
            throw DocumentFileGenerator.GenerationError.pdfContextFailed
        }

        let totalPages = pages.count
        for (pageIndex, commands) in pages.enumerated() {
            context.beginPDFPage(nil)
            // White page background
            context.setFillColor(NSColor.white.cgColor)
            context.fill(mediaBox)

            for command in commands {
                command(context)
            }

            // Subtle centered page footer
            let footerText = "\(pageIndex + 1) / \(totalPages)"
            let footerStyle = NSMutableParagraphStyle()
            footerStyle.alignment = .center
            let footerAttr = NSAttributedString(string: footerText, attributes: [
                .font: font(size: 9, weight: .regular),
                .foregroundColor: mutedColor,
                .paragraphStyle: footerStyle
            ])
            let fs = CTFramesetterCreateWithAttributedString(footerAttr)
            let footerRect = CGRect(x: marginX, y: 24, width: contentWidth, height: 16)
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: footerRect, transform: nil), nil)
            context.saveGState()
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.restoreGState()

            context.endPDFPage()
        }
        context.closePDF()

        return DocumentFileGenerator.Output(data: pdfData as Data, pageCount: totalPages)
    }

    private static func measureHeight(framesetter: CTFramesetter, width: CGFloat) -> CGFloat {
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
            nil
        )
        return ceil(size.height) + 2
    }

    private static func font(size: CGFloat, weight: NSFont.Weight, italic: Bool = false) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if italic {
            return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        }
        return base
    }

    static func buildAttributedString(
        inlines: [DocumentInline],
        baseSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping

        let result = NSMutableAttributedString()
        let baseFont = font(size: baseSize, weight: weight)
        let boldFont = font(size: baseSize, weight: .semibold)
        let italicFont = font(size: baseSize, weight: weight, italic: true)
        let boldItalicFont = font(size: baseSize, weight: .semibold, italic: true)
        let codeFont = NSFont.monospacedSystemFont(ofSize: max(8.5, baseSize - 1), weight: .regular)

        for inline in inlines {
            switch inline {
            case .text(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: baseFont, .foregroundColor: color, .paragraphStyle: style
                ]))
            case .bold(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: boldFont, .foregroundColor: color, .paragraphStyle: style
                ]))
            case .italic(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: italicFont, .foregroundColor: color, .paragraphStyle: style
                ]))
            case .boldItalic(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: boldItalicFont, .foregroundColor: color, .paragraphStyle: style
                ]))
            case .code(let s):
                result.append(NSAttributedString(string: " \(s) ", attributes: [
                    .font: codeFont,
                    .foregroundColor: color,
                    .backgroundColor: codeFillColor,
                    .paragraphStyle: style
                ]))
            case .strikethrough(let s):
                result.append(NSAttributedString(string: s, attributes: [
                    .font: baseFont,
                    .foregroundColor: subtleColor,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .paragraphStyle: style
                ]))
            case .link(let label, let url):
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: baseFont,
                    .foregroundColor: color,
                    .paragraphStyle: style
                ]
                if let parsed = DocumentInline.allowedLink(url) {
                    attrs[.foregroundColor] = linkColor
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.link] = parsed
                }
                result.append(NSAttributedString(string: label.isEmpty ? url : label, attributes: attrs))
            }
        }
        return result
    }
}

// MARK: - DOCX / RTF Renderer (AppKit Native)

enum RichDocumentRenderer {
    static func render(
        blocks: [DocumentBlock],
        type: NSAttributedString.DocumentType,
        title: String?
    ) throws -> Data {
        let document = NSMutableAttributedString()
        let textColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1)
        let subtleColor = NSColor(srgbRed: 0.36, green: 0.39, blue: 0.44, alpha: 1)

        func appendBlock(_ attr: NSAttributedString, spaceBefore: CGFloat = 0, spaceAfter: CGFloat = 8) {
            let copy = NSMutableAttributedString(attributedString: attr)
            let range = NSRange(location: 0, length: copy.length)
            if range.length > 0 {
                let existing = (copy.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                    ?? NSMutableParagraphStyle()
                existing.paragraphSpacingBefore = spaceBefore
                existing.paragraphSpacing = spaceAfter
                copy.addAttribute(.paragraphStyle, value: existing, range: range)
            }
            document.append(copy)
            document.append(NSAttributedString(string: "\n"))
        }

        for (index, block) in blocks.enumerated() {
            switch block {
            case .heading(let level, let inlines):
                let size: CGFloat = switch level {
                case 1: 22
                case 2: 17
                case 3: 14
                default: 12.5
                }
                let attr = DocumentPDFRenderer.buildAttributedString(
                    inlines: inlines, baseSize: size, weight: .bold, color: textColor, lineSpacing: 4
                )
                appendBlock(attr, spaceBefore: index == 0 ? 0 : 12, spaceAfter: 6)

            case .paragraph(let inlines):
                let attr = DocumentPDFRenderer.buildAttributedString(
                    inlines: inlines, baseSize: 11.5, weight: .regular, color: textColor, lineSpacing: 5
                )
                appendBlock(attr, spaceAfter: 8)

            case .bulletItem(let indent, let marker, let inlines):
                let combined: [DocumentInline] = [.text("\(marker) ")] + inlines
                let attr = NSMutableAttributedString(
                    attributedString: DocumentPDFRenderer.buildAttributedString(
                        inlines: combined, baseSize: 11.5, weight: .regular, color: textColor, lineSpacing: 4
                    )
                )
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 4
                style.firstLineHeadIndent = CGFloat(min(indent, 4)) * 18
                style.headIndent = style.firstLineHeadIndent + 16
                style.paragraphSpacing = 4
                attr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: attr.length))
                document.append(attr)
                document.append(NSAttributedString(string: "\n"))

            case .blockquote(let inlines):
                let attr = NSMutableAttributedString(
                    attributedString: DocumentPDFRenderer.buildAttributedString(
                        inlines: inlines, baseSize: 11, weight: .regular, color: subtleColor, lineSpacing: 4
                    )
                )
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = 16
                style.headIndent = 16
                style.lineSpacing = 4
                style.paragraphSpacing = 8
                attr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: attr.length))
                document.append(attr)
                document.append(NSAttributedString(string: "\n"))

            case .codeBlock(_, let code):
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = 10
                style.headIndent = 10
                style.lineSpacing = 3
                style.paragraphSpacing = 8
                let attr = NSAttributedString(string: code, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                    .foregroundColor: textColor,
                    .backgroundColor: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1),
                    .paragraphStyle: style
                ])
                document.append(attr)
                document.append(NSAttributedString(string: "\n"))

            case .horizontalRule:
                let attr = NSAttributedString(string: "────────────────────────────────────────", attributes: [
                    .font: NSFont.systemFont(ofSize: 10),
                    .foregroundColor: NSColor(srgbRed: 0.80, green: 0.82, blue: 0.86, alpha: 1)
                ])
                appendBlock(attr, spaceBefore: 4, spaceAfter: 8)

            case .table(let headers, let rows):
                let table = NSTextTable()
                table.numberOfColumns = max(1, headers.count)
                table.collapsesBorders = true
                table.hidesEmptyCells = false
                let allRows: [([[DocumentInline]], Bool)] = [(headers, true)] + rows.map { ($0, false) }
                for (rowIdx, (cells, isHeader)) in allRows.enumerated() {
                    for colIdx in 0..<table.numberOfColumns {
                        let block = NSTextTableBlock(table: table, startingRow: rowIdx, rowSpan: 1, startingColumn: colIdx, columnSpan: 1)
                        block.setWidth(0.5, type: .absoluteValueType, for: .border)
                        block.setBorderColor(NSColor(srgbRed: 0.82, green: 0.84, blue: 0.88, alpha: 1))
                        block.setWidth(6, type: .absoluteValueType, for: .padding)
                        if isHeader {
                            block.backgroundColor = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)
                        }
                        let cellInlines = colIdx < cells.count ? cells[colIdx] : []
                        let cellAttr = NSMutableAttributedString(
                            attributedString: DocumentPDFRenderer.buildAttributedString(
                                inlines: cellInlines,
                                baseSize: 10.5,
                                weight: isHeader ? .semibold : .regular,
                                color: textColor,
                                lineSpacing: 3
                            )
                        )
                        if cellAttr.length == 0 {
                            cellAttr.append(NSAttributedString(string: " "))
                        }
                        let style = NSMutableParagraphStyle()
                        style.textBlocks = [block]
                        style.lineSpacing = 3
                        cellAttr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cellAttr.length))
                        cellAttr.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
                        document.append(cellAttr)
                    }
                }
                document.append(NSAttributedString(string: "\n"))
            }
        }

        var attrs: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: type]
        if let title, !title.isEmpty {
            attrs[.title] = title
        }
        let range = NSRange(location: 0, length: document.length)
        guard let data = try? document.data(from: range, documentAttributes: attrs), !data.isEmpty else {
            throw DocumentFileGenerator.GenerationError.richExportFailed
        }
        return data
    }
}

// MARK: - Standalone Styled HTML Renderer

enum HTMLDocumentRenderer {
    static func render(blocks: [DocumentBlock], title: String?) -> String {
        let escapedTitle = escape(title ?? "Document")
        var body = ""
        for block in blocks {
            switch block {
            case .heading(let level, let inlines):
                let tag = "h\(min(max(level, 1), 6))"
                body += "<\(tag)>\(renderInlines(inlines))</\(tag)>\n"
            case .paragraph(let inlines):
                body += "<p>\(renderInlines(inlines))</p>\n"
            case .bulletItem(let indent, let marker, let inlines):
                let pad = min(indent, 4) * 20
                body += "<p class=\"list-item\" style=\"padding-left:\(pad)px\"><span class=\"marker\">\(escape(marker))</span> \(renderInlines(inlines))</p>\n"
            case .blockquote(let inlines):
                body += "<blockquote>\(renderInlines(inlines))</blockquote>\n"
            case .codeBlock(_, let code):
                body += "<pre><code>\(escape(code))</code></pre>\n"
            case .horizontalRule:
                body += "<hr>\n"
            case .table(let headers, let rows):
                body += "<table><thead><tr>"
                for h in headers { body += "<th>\(renderInlines(h))</th>" }
                body += "</tr></thead><tbody>"
                for row in rows {
                    body += "<tr>"
                    for cell in row { body += "<td>\(renderInlines(cell))</td>" }
                    body += "</tr>"
                }
                body += "</tbody></table>\n"
            }
        }
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>\(escapedTitle)</title>
        <style>
        body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif; max-width: 780px; margin: 40px auto; padding: 0 24px; color: #1c1e24; line-height: 1.7; }
        h1 { border-bottom: 1px solid #e2e5ea; padding-bottom: 8px; }
        code { background: #f3f5f8; padding: 2px 5px; border-radius: 4px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.9em; }
        pre { background: #f5f7fa; border: 1px solid #e4e7ec; border-radius: 8px; padding: 14px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { border-left: 3px solid #bcc4d0; background: #f7f8fa; margin: 12px 0; padding: 8px 14px; color: #555c68; border-radius: 0 6px 6px 0; }
        table { border-collapse: collapse; width: 100%; margin: 14px 0; }
        th, td { border: 1px solid #d5d9e0; padding: 8px 10px; text-align: left; }
        th { background: #f2f4f8; font-weight: 600; }
        .list-item { margin: 4px 0; }
        .marker { color: #667085; margin-right: 4px; }
        </style>
        </head>
        <body>
        \(body)</body>
        </html>
        """
    }

    private static func renderInlines(_ inlines: [DocumentInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let s): escape(s)
            case .bold(let s): "<strong>\(escape(s))</strong>"
            case .italic(let s): "<em>\(escape(s))</em>"
            case .boldItalic(let s): "<strong><em>\(escape(s))</em></strong>"
            case .code(let s): "<code>\(escape(s))</code>"
            case .strikethrough(let s): "<del>\(escape(s))</del>"
            case .link(let label, let url):
                if let parsed = DocumentInline.allowedLink(url) {
                    "<a href=\"\(escape(parsed.absoluteString))\" rel=\"noopener noreferrer\">\(escape(label.isEmpty ? url : label))</a>"
                } else {
                    escape(label.isEmpty ? url : label)
                }
            }
        }.joined()
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
