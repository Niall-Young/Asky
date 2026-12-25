import Contracts
import Observation
import SwiftUI
import MarkdownUI
import Theme
import ToolService

/// Canonical share Markdown can contain quoted fences. Tilde escaping only tracks
/// top-level fences and accepts a carriage return after the closing marker.
struct ChatMarkdownFenceTracker {
    private let includesBlockquotes: Bool
    private var current: (character: Character, count: Int)?

    init(includesBlockquotes: Bool = false) {
        self.includesBlockquotes = includesBlockquotes
    }

    mutating func consumes(_ line: String) -> Bool {
        let marker = fenceMarker(in: line)
        if let open = current {
            if let marker, marker.character == open.character, marker.count >= open.count,
               includesBlockquotes ? marker.rest.trimmingCharacters(in: .whitespaces).isEmpty
                   : marker.rest.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                current = nil
            }
            return true
        }
        guard let marker, !(marker.character == "`" && marker.rest.contains("`")) else { return false }
        current = (marker.character, marker.count)
        return true
    }

    private func fenceMarker(in line: String) -> (character: Character, count: Int, rest: Substring)? {
        var rest = line[...]
        while true {
            var spaces = 0
            while spaces < 3, rest.first == " " {
                rest = rest.dropFirst()
                spaces += 1
            }
            if includesBlockquotes, rest.first == ">" {
                rest = rest.dropFirst()
                if rest.first == " " { rest = rest.dropFirst() }
            } else {
                break
            }
        }
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let count = rest.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        return (first, count, rest.dropFirst(count))
    }
}

/// The file preview and the editable Notepad use the same typography at their own reading sizes.
struct MarkdownTextStyle {
    static let preview = MarkdownTextStyle(fontSize: 14)
    let fontSize: CGFloat

    static let headingWeight: NSFont.Weight = .semibold
    static let headingTop: CGFloat = 16
    static let headingBottom: CGFloat = 6
    static let paragraphGap: CGFloat = 12
    static let listGap: CGFloat = 8
    static let bulletWidth: CGFloat = 12
    static let markerGap: CGFloat = 5
    static let quoteWidth: CGFloat = 3
    static let quoteGap: CGFloat = 12
    static let blockInset: CGFloat = 14
    static let blockVerticalInset: CGFloat = 12
    static let blockRadius: CGFloat = 12

    var lineSpacing: CGFloat {
        TextStyle(size: fontSize, weight: 400, mode: .default).lineHeight - fontSize * 1.2
    }
    var codeSize: CGFloat { max(11, fontSize - 0.5) }
    var inlineCodeSize: CGFloat { max(11, fontSize - 1) }
    var inlineCodeFont: NSFont { .monospacedSystemFont(ofSize: inlineCodeSize, weight: .regular) }
    var headingFont: NSFont { .systemFont(ofSize: fontSize, weight: Self.headingWeight) }

    func paragraph(monospaced: Bool = false) -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = fontSize < 13.5 ? 3 : (monospaced ? 4 : lineSpacing)
        return paragraph
    }

    static func highlight(_ text: String, as language: SyntaxLanguage, in styled: NSMutableAttributedString,
                          offset: Int = 0, scheme: ColorScheme) {
        for token in SyntaxHighlighter.highlight(text, as: language) {
            let range = NSRange(location: offset + token.location, length: token.length)
            guard NSMaxRange(range) <= styled.length else { continue }
            let color = ChatSyntaxPalette.color(for: token.kind, isDark: scheme == .dark)
            styled.addAttribute(.foregroundColor, value: color, range: range)
        }
    }
}

/// Each streaming view retains completed source blocks. Only the unfinished
/// suffix needs scanning and parsing on append. Preserve those same native
/// views on completion unless a document-wide Markdown construct needs resolving.
@MainActor
final class StreamingMarkdownBlocks {
    private var completed: [String] = []
    private var prefix: Substring = ""

    static func matchesPrefix(_ prefix: Substring, in source: String) -> Bool {
        guard !prefix.isEmpty else { return true }
        let length = prefix.utf8.count
        guard source.utf8.count >= length else { return false }
        return source.utf8.withContiguousStorageIfAvailable { bytes in
            prefix.utf8.withContiguousStorageIfAvailable { expected in
                memcmp(bytes.baseAddress!, expected.baseAddress!, length) == 0
            } ?? source.utf8.starts(with: prefix.utf8)
        } ?? source.utf8.starts(with: prefix.utf8)
    }

    func canReuse(for source: String) -> Bool {
        // References, HTML and adjacent image galleries need the whole document.
        !completed.isEmpty && Self.matchesPrefix(prefix, in: source)
            && !source.contains("]:") && !source.contains("![") && !source.contains("<")
    }

    private static func startsListItem(_ line: Substring) -> Bool {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        let rest = line[digits.endIndex...]
        guard let marker = rest.first, (digits.isEmpty ? "-*+" : ".)").contains(marker) else { return false }
        return rest.dropFirst().first?.isWhitespace ?? true
    }

    func split(_ source: String) -> [String] {
        if !Self.matchesPrefix(prefix, in: source) {
            completed.removeAll()
            prefix = ""
        }
        let start = source.utf8.index(source.startIndex, offsetBy: prefix.utf8.count)
        let tail = source[start...]
        guard tail.contains("\n\n") else { return completed + [String(tail)] }
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        var mathEnd: String?
        var blockStart = start
        var lineStart = start
        var blank = false
        var inList = false
        for line in tail.split(separator: "\n", omittingEmptySubsequences: false) {
            let value = String(line)
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            let listItem = Self.startsListItem(line)
            // A reveal tick can end mid-marker ("12" before "12. "). Don't
            // permanently cache the preceding list as a separate block yet.
            let continuesList = inList && (listItem || (line.endIndex == source.endIndex &&
                line.allSatisfy { $0.isASCII && $0.isNumber }))
            if blank && !trimmed.isEmpty && line.first?.isWhitespace != true && !continuesList {
                let block = String(source[blockStart..<lineStart]).trimmingCharacters(in: .newlines)
                if !block.isEmpty { completed.append(block) }
                blockStart = lineStart
                inList = false
            }
            blank = false
            if let end = mathEnd {
                if trimmed.contains(end) { mathEnd = nil }
            } else if !fence.consumes(value) {
                if trimmed.hasPrefix("$$"), !trimmed.dropFirst(2).contains("$$") { mathEnd = "$$" }
                else if trimmed.hasPrefix("\\["), !trimmed.contains("\\]") { mathEnd = "\\]" }
                else {
                    if listItem { inList = true }
                    blank = trimmed.isEmpty
                }
            }
            if line.endIndex < source.endIndex { lineStart = source.index(after: line.endIndex) }
        }
        if blockStart != start { prefix = source[..<blockStart] }
        return completed + [String(source[blockStart...])]
    }
}

// A standard VStack probes each Markdown view at several heights to distribute
// available space. A reply always wants its intrinsic height at the given width.
private struct MarkdownColumn: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposal = ProposedViewSize(width: proposal.width, height: nil)
        var size = CGSize.zero
        for child in subviews {
            let measured = child.sizeThatFits(proposal)
            size.width = max(size.width, measured.width)
            size.height += measured.height
        }
        size.height += CGFloat(max(0, subviews.count - 1)) * MarkdownTextStyle.paragraphGap
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let proposal = ProposedViewSize(width: proposal.width, height: nil)
        var y = bounds.minY
        for child in subviews {
            child.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: proposal)
            y += child.sizeThatFits(proposal).height + MarkdownTextStyle.paragraphGap
        }
    }
}

private struct ChatMarkdownEphemeralStreamingKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var chatMarkdownEphemeralStreaming: Bool {
        get { self[ChatMarkdownEphemeralStreamingKey.self] }
        set { self[ChatMarkdownEphemeralStreamingKey.self] = newValue }
    }
}

/// Single-slot local cache for an actively streaming, unfinished Markdown block so
/// 30fps temporary prefixes never thrash the global 256-slot `ChatMarkdownCache`.
@MainActor
private final class EphemeralBlockCache {
    private var galleryKey: String?
    private var galleryValue: [ChatGalleryPart] = []
    private var markdownKey: String?
    private var markdownValue: MarkdownContent?
    private var paragraphKey: String?
    private var paragraphValue: String?

    func markdownContent(for content: String) -> MarkdownContent {
        if markdownKey == content, let markdownValue { return markdownValue }
        let parsed = MarkdownContent(ChatMarkdownView.prepareMarkdown(content))
        markdownKey = content
        markdownValue = parsed
        return parsed
    }

    func galleryParts(for text: String) -> [ChatGalleryPart] {
        if galleryKey == text { return galleryValue }
        let mathMarkdown = ChatMarkdownView.prepareMath(text)
        let parts: [ChatGalleryPart]
        if mathMarkdown.contains("![") || mathMarkdown.contains("<!-- end list -->") {
            parts = ChatImageGalleryContent.parts(
                markdownContent(for: mathMarkdown).renderMarkdown()
            )
        } else {
            let trimmed = mathMarkdown.trimmingCharacters(in: .newlines)
            parts = trimmed.isEmpty ? [] : [.markdown(trimmed)]
        }
        galleryKey = text
        galleryValue = parts
        return parts
    }

    func paragraph(for source: String) -> String {
        if paragraphKey == source, let paragraphValue { return paragraphValue }
        let rendered = markdownContent(for: source).renderMarkdown()
        paragraphKey = source
        paragraphValue = rendered
        return rendered
    }
}

// Stable subtrees bound the diff to the last few blocks. Native selection still
// traverses every text view in document order, including across page boundaries.
private struct MarkdownPage: View, Equatable {
    let blocks: [String]
    let compactQuote: Bool
    var ephemeralLastBlock = false

    var body: some View {
        MarkdownColumn {
            ForEach(blocks.indices, id: \.self) { index in
                let ephemeral = ephemeralLastBlock && index == blocks.count - 1
                ChatMarkdownView(
                    text: blocks[index],
                    compactQuote: compactQuote,
                    isEphemeralStreaming: ephemeral
                )
                .equatable()
                .environment(\.chatMarkdownEphemeralStreaming, ephemeral)
            }
        }
    }
}

/// Shared by live replies, reopened history and local file previews; the stored content remains Markdown source.
struct ChatMarkdownView: View, Equatable {
    let text: String
    /// Set for local Markdown files: relative images resolve inside this directory,
    /// and chat-only rewrites (math, photo galleries) are skipped so file content renders as written.
    var fileDirectory: URL? = nil
    /// Compact non-interactive rendering used inside sent reply quote bubbles so formatted
    /// Markdown, LaTeX formulas, tables, and code blocks keep their real structure.
    var compactQuote: Bool = false
    var isStreaming = false
    var isEphemeralStreaming = false
    @State private var streamingBlocks = StreamingMarkdownBlocks()
    @State private var ephemeralCache = EphemeralBlockCache()
    @Environment(\.chatSelectionGroup) private var replySelection
    @State private var localSelection = ChatSelectionGroup()
    private var selectionGroup: ChatSelectionGroup { replySelection ?? localSelection }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatMarkdownInBubble) private var inBubble

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.fileDirectory == rhs.fileDirectory && lhs.compactQuote == rhs.compactQuote
            && lhs.isStreaming == rhs.isStreaming && lhs.isEphemeralStreaming == rhs.isEphemeralStreaming
    }

    private var resolvedFontSize: CGFloat { compactQuote ? 12.5 : MarkdownTextStyle.preview.fontSize }
    private var resolvedLineSpacing: CGFloat {
        compactQuote ? 3 : MarkdownTextStyle.preview.lineSpacing
    }
    private var resolvedForeground: ThemeColor {
        compactQuote ? ThemeColor("textSubtle") : ThemeColor("text")
    }

    private var galleryParts: [ChatGalleryPart] {
        if fileDirectory != nil {
            let trimmed = text.trimmingCharacters(in: .newlines)
            return trimmed.isEmpty ? [] : [.markdown(trimmed)]
        }
        if isEphemeralStreaming {
            return ephemeralCache.galleryParts(for: text)
        }
        return ChatMarkdownCache.shared.galleryParts(for: text)
    }

    var body: some View {
        if fileDirectory == nil, isStreaming || streamingBlocks.canReuse(for: text) {
            let blocks = streamingBlocks.split(text)
            let pageSize = 8
            let pageCount = (blocks.count + pageSize - 1) / pageSize
            MarkdownColumn {
                ForEach(0..<pageCount, id: \.self) { page in
                    let start = page * pageSize
                    let end = min(blocks.count, start + pageSize)
                    MarkdownPage(
                        blocks: Array(blocks[start..<end]),
                        compactQuote: compactQuote,
                        ephemeralLastBlock: isStreaming && end == blocks.count
                    ).equatable().geometryGroup()
                }
            }
            .environment(\.chatMarkdownInBubble, inBubble && blocks.count == 1)
            .environment(\.chatSelectionGroup, selectionGroup)
        } else if fileDirectory == nil, !compactQuote, Self.isProse(text) {
            // A single paragraph still goes through the same parser and the same
            // native selectable view as the MarkdownUI paragraph style.
            let paragraph = isEphemeralStreaming
                ? ephemeralCache.paragraph(for: text)
                : ChatMarkdownCache.shared.paragraph(for: text)
            ChatInlineText(markdown: paragraph)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(resolvedLineSpacing)
                .textSelection(.enabled)
                .environment(\.chatSelectionGroup, selectionGroup)
                .environment(\.chatInlineForeground, resolvedForeground)
                .environment(\.chatMarkdownEphemeralStreaming, isEphemeralStreaming)
        } else {
            rendered
                .environment(\.chatMarkdownEphemeralStreaming, isEphemeralStreaming)
        }
    }

    private static func isProse(_ text: String) -> Bool {
        guard let first = text.first, first.isLetter || first.isNumber,
              !text.contains("$"), !text.contains("\\"), !text.contains("!["),
              !text.contains("<"), !text.contains("\r") else { return false }
        // Reject any possible block boundary or list marker.
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let first = line.first, first.isLetter || first.isNumber else { return false }
            if first.isNumber {
                let rest = line.drop(while: { $0.isNumber })
                if rest.first == "." || rest.first == ")" { return false }
            }
        }
        return true
    }

    private var rendered: some View {
        let parts = galleryParts
        let standaloneCode = inBubble && fileDirectory == nil && parts.count == 1 && {
            if case .markdown(let content) = parts[0] {
                return Self.isStandaloneCodeBlock(content)
            }
            return false
        }()
        return Self.blocks(parts, spacing: compactQuote ? 8 : 14) { content in
            markdown(content, standaloneCodeBlock: standaloneCode)
        }
        .environment(\.openURL, OpenURLAction { url in
            ChatSourceTextView.isDirectOpenableLink(url) ? .systemAction : .discarded
        })
        .environment(\.chatSelectionGroup, compactQuote ? nil : selectionGroup)
        .environment(\.chatInlineForeground, resolvedForeground)
        .environment(\.chatMarkdownCompactQuote, compactQuote)
    }

    static func blocks<Content: View>(_ parts: [ChatGalleryPart], spacing: CGFloat,
                                     snapshot: ChatGallerySnapshot? = nil,
                                     @ViewBuilder markdown: @escaping (String) -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .markdown(let content): markdown(content)
                case .images(let images): ChatImageGallery(images: images, snapshot: snapshot)
                }
            }
        }
    }

    static func prepareMath(_ text: String) -> String {
        (text.contains("$") || text.contains("\\(") || text.contains("\\[")) ? ChatMath.markdown(text) : text
    }

    static func parsedMarkdown(_ content: String) -> MarkdownContent {
        ChatMarkdownCache.shared.markdownContent(for: content)
    }

    /// Prepares Markdown before GFM parsing so bare URLs stop before trailing CJK prose/punctuation
    /// and standalone single tildes are not misread as strikethrough.
    static func prepareMarkdown(_ markdown: String) -> String {
        escapeSingleTildes(delimitBareURLs(markdown))
    }

    /// Delimits bare `http(s)://` and `www.` URLs outside code, links, and HTML tags so `cmark-gfm`'s
    /// GFM autolink extension never swallows immediately following CJK text or punctuation.
    static func delimitBareURLs(_ markdown: String) -> String {
        guard markdown.range(of: "http", options: .caseInsensitive) != nil
            || markdown.range(of: "www.", options: .caseInsensitive) != nil else {
            return markdown
        }
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        var result: [String] = []
        result.reserveCapacity(lines.count)
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        for line in lines {
            let value = String(line)
            if fence.consumes(value) || isReferenceLinkDefinition(value) {
                result.append(value)
            } else {
                result.append(delimitBareURLsInLine(value))
            }
        }
        return result.joined(separator: "\n")
    }

    private static func isReferenceLinkDefinition(_ line: String) -> Bool {
        let chars = Array(line)
        var i = 0
        while i < chars.count, i < 3, chars[i] == " " { i += 1 }
        guard i < chars.count, chars[i] == "[" else { return false }
        guard let close = findClosingBracket(in: chars, openBracket: i),
              close > i + 1,
              close + 1 < chars.count, chars[close + 1] == ":" else {
            return false
        }
        return true
    }

    private struct MarkdownLineMemo {
        var failedBackticks = Set<Int>()
        var bracketMatches: [Int: Int]?
        var lastCloseAngle: Int?
        var lastCloseParen: Int?

        mutating func findClosingBackticks(in chars: [Character], from start: Int, length: Int) -> Int? {
            if failedBackticks.contains(length) { return nil }
            if let hit = ChatMarkdownView.findClosingBackticks(in: chars, from: start, length: length) {
                return hit
            }
            failedBackticks.insert(length)
            return nil
        }

        mutating func closingBracket(for openBracket: Int, in chars: [Character]) -> Int? {
            if bracketMatches == nil {
                var table: [Int: Int] = [:]
                var stack: [Int] = []
                var j = 0
                let count = chars.count
                while j < count {
                    let ch = chars[j]
                    if ch == "\\", j + 1 < count { j += 2; continue }
                    if ch == "`" {
                        var ticks = 0
                        while j + ticks < count, chars[j + ticks] == "`" { ticks += 1 }
                        if let closeStart = findClosingBackticks(in: chars, from: j + ticks, length: ticks) {
                            j = closeStart + ticks
                        } else {
                            j += ticks
                        }
                        continue
                    }
                    if ch == "[" { stack.append(j) }
                    else if ch == "]", let open = stack.popLast() { table[open] = j }
                    j += 1
                }
                bracketMatches = table
            }
            return bracketMatches?[openBracket]
        }

        mutating func hasCloseAngle(after index: Int, in chars: [Character]) -> Bool {
            if lastCloseAngle == nil {
                lastCloseAngle = chars.lastIndex(of: ">") ?? -1
            }
            return (lastCloseAngle ?? -1) > index
        }

        mutating func hasCloseParen(after index: Int, in chars: [Character]) -> Bool {
            if lastCloseParen == nil {
                lastCloseParen = chars.lastIndex(of: ")") ?? -1
            }
            return (lastCloseParen ?? -1) > index
        }
    }

    private static func delimitBareURLsInLine(_ line: String) -> String {
        guard line.range(of: "http", options: .caseInsensitive) != nil
            || line.range(of: "www.", options: .caseInsensitive) != nil else {
            return line
        }
        let chars = Array(line)
        let count = chars.count
        var out = ""
        out.reserveCapacity(count + 16)
        var memo = MarkdownLineMemo()
        var i = 0

        while i < count {
            let ch = chars[i]
            if ch == "\\", i + 1 < count {
                out.append(ch)
                out.append(chars[i + 1])
                i += 2
                continue
            }
            if ch == "`" {
                var ticks = 0
                while i + ticks < count, chars[i + ticks] == "`" { ticks += 1 }
                if let closeStart = memo.findClosingBackticks(in: chars, from: i + ticks, length: ticks) {
                    out.append(contentsOf: chars[i..<(closeStart + ticks)])
                    i = closeStart + ticks
                    continue
                }
                out.append(contentsOf: chars[i..<(i + ticks)])
                i += ticks
                continue
            }
            if ch == "<", memo.hasCloseAngle(after: i, in: chars) {
                if hasURLScheme(in: chars, at: i + 1) {
                    var j = i + 1
                    while j < count, chars[j] != ">", !chars[j].isWhitespace { j += 1 }
                    if j < count, chars[j] == ">" {
                        out.append(contentsOf: chars[i...j])
                        i = j + 1
                        continue
                    }
                } else if let tagEnd = findHTMLTagEnd(in: chars, from: i) {
                    out.append(contentsOf: chars[i...tagEnd])
                    i = tagEnd + 1
                    continue
                }
            }
            if (ch == "[" || (ch == "!" && i + 1 < count && chars[i + 1] == "[")) {
                let openBracket = ch == "!" ? i + 1 : i
                if let closeBracket = memo.closingBracket(for: openBracket, in: chars),
                   closeBracket + 1 < count, chars[closeBracket + 1] == "(",
                   memo.hasCloseParen(after: closeBracket + 1, in: chars),
                   let closeParen = findLinkDestinationEnd(in: chars, openParen: closeBracket + 1) {
                    out.append(contentsOf: chars[i...closeParen])
                    i = closeParen + 1
                    continue
                }
            }
            if let bare = bareURLEnd(in: chars, from: i) {
                let raw = String(chars[i..<bare.end])
                if bare.isWWW {
                    let destination = (raw.contains("(") || raw.contains(")"))
                        ? "<https://\(raw)>"
                        : "https://\(raw)"
                    out.append("[\(raw)](\(destination))")
                } else {
                    out.append("<\(raw)>")
                }
                i = bare.end
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    static func bareURLRawEnd(in chars: [Character], from start: Int) -> Int? {
        let count = chars.count
        guard start < count else { return nil }
        let ch = chars[start]
        if (ch == "h" || ch == "H"), hasBareHTTPURL(in: chars, at: start),
           start == 0 || !isASCIIAlphanumeric(chars[start - 1]) {
            var j = start
            while j < count, isBareURLTokenChar(chars[j]) { j += 1 }
            return j
        }
        if (ch == "w" || ch == "W"), hasPrefixCaseInsensitive("www.", in: chars, at: start),
           start == 0 || isAllowedBeforeWWW(chars[start - 1]) {
            var j = start
            while j < count, isBareURLTokenChar(chars[j]) { j += 1 }
            return j
        }
        return nil
    }

    static func isBareURLPrefixStart(in chars: [Character], at start: Int) -> Bool {
        guard start < chars.count, chars.count - start <= 8 else { return false }
        let tail = String(chars[start...]).lowercased()
        guard !tail.isEmpty else { return false }
        if start == 0 || !isASCIIAlphanumeric(chars[start - 1]) {
            if "https://".hasPrefix(tail) || "http://".hasPrefix(tail) { return true }
        }
        if start == 0 || isAllowedBeforeWWW(chars[start - 1]) {
            if "www.".hasPrefix(tail) { return true }
        }
        return false
    }

    static func bareURLEnd(in chars: [Character], from start: Int) -> (end: Int, isWWW: Bool)? {
        let count = chars.count
        guard start < count else { return nil }
        let ch = chars[start]
        if (ch == "h" || ch == "H"), hasBareHTTPURL(in: chars, at: start),
           start == 0 || !isASCIIAlphanumeric(chars[start - 1]) {
            var j = start
            while j < count, isBareURLTokenChar(chars[j]) { j += 1 }
            let end = trimBareURLTrailing(chars, start: start, end: j)
            let schemeLen = hasPrefixCaseInsensitive("https://", in: chars, at: start) ? 8 : 7
            guard end > start + schemeLen,
                  isValidHTTPHost(in: chars[(start + schemeLen)..<end]) else {
                return nil
            }
            return (end, false)
        }
        if (ch == "w" || ch == "W"), hasPrefixCaseInsensitive("www.", in: chars, at: start),
           start == 0 || isAllowedBeforeWWW(chars[start - 1]) {
            var j = start
            while j < count, isBareURLTokenChar(chars[j]) { j += 1 }
            let end = trimBareURLTrailing(chars, start: start, end: j)
            guard isValidWWWHost(in: chars[start..<end]) else { return nil }
            return (end, true)
        }
        return nil
    }

    private static func findClosingBracket(in chars: [Character], openBracket: Int) -> Int? {
        var j = openBracket + 1
        var depth = 1
        while j < chars.count {
            let ch = chars[j]
            if ch == "\\", j + 1 < chars.count { j += 2; continue }
            if ch == "`" {
                var ticks = 0
                while j + ticks < chars.count, chars[j + ticks] == "`" { ticks += 1 }
                if let closeStart = findClosingBackticks(in: chars, from: j + ticks, length: ticks) {
                    j = closeStart + ticks
                } else {
                    j += ticks
                }
                continue
            }
            if ch == "[" { depth += 1 }
            else if ch == "]" {
                depth -= 1
                if depth == 0 { return j }
            }
            j += 1
        }
        return nil
    }

    private static func findHTMLTagEnd(in chars: [Character], from start: Int) -> Int? {
        let count = chars.count
        guard start + 2 < count, chars[start] == "<" else { return nil }
        if hasPrefixCaseInsensitive("<!--", in: chars, at: start) {
            var j = start + 4
            while j + 2 < count {
                if chars[j] == "-", chars[j + 1] == "-", chars[j + 2] == ">" { return j + 2 }
                j += 1
            }
            return nil
        }
        var j = start + 1
        if chars[j] == "/" { j += 1 }
        guard j < count, isASCIILetter(chars[j]) else { return nil }
        while j < count, isASCIIAlphanumeric(chars[j]) || chars[j] == "-" { j += 1 }
        guard j < count, chars[j] == ">" || chars[j] == "/" || chars[j].isWhitespace else { return nil }
        var quote: Character?
        while j < count {
            let ch = chars[j]
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil }
            } else {
                if ch == "\"" || ch == "'" { quote = ch }
                else if ch == "<" { return nil }
                else if ch == ">" { return j }
            }
            j += 1
        }
        return nil
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func isASCIIAlphanumeric(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func isAllowedBeforeWWW(_ ch: Character) -> Bool {
        !isASCIIAlphanumeric(ch) && ![".", "/", ":", "-", "@"].contains(ch)
    }

    private static func isBareURLTokenChar(_ ch: Character) -> Bool {
        guard !ch.isWhitespace else { return false }
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return scalar.value >= 0x21 && scalar.value <= 0x7E
            && !["<", ">", "\"", "'", "`", "[", "]", "\\"].contains(ch)
    }

    private static func trimBareURLTrailing(_ chars: [Character], start: Int, end initialEnd: Int) -> Int {
        var end = initialEnd
        let trailingPunct: Set<Character> = [".", ",", ";", ":", "!", "?", "*", "_", "~"]
        while end > start {
            let last = chars[end - 1]
            if trailingPunct.contains(last) {
                end -= 1
                continue
            }
            if last == ")" {
                let slice = chars[start..<end]
                let openCount = slice.reduce(0) { $0 + ($1 == "(" ? 1 : 0) }
                let closeCount = slice.reduce(0) { $0 + ($1 == ")" ? 1 : 0) }
                if closeCount > openCount {
                    end -= 1
                    continue
                }
            }
            if last == "}" {
                let slice = chars[start..<end]
                let openCount = slice.reduce(0) { $0 + ($1 == "{" ? 1 : 0) }
                let closeCount = slice.reduce(0) { $0 + ($1 == "}" ? 1 : 0) }
                if closeCount > openCount {
                    end -= 1
                    continue
                }
            }
            break
        }
        return end
    }

    private static func isValidHTTPHost(in slice: ArraySlice<Character>) -> Bool {
        guard let first = slice.first, isASCIIAlphanumeric(first) || first == "[" else { return false }
        let host = slice.prefix { !["/", "?", "#"].contains($0) }
        return host.contains(where: isASCIIAlphanumeric)
    }

    private static func isValidWWWHost(in slice: ArraySlice<Character>) -> Bool {
        let host = slice.prefix { !["/", "?", "#", ":"].contains($0) }
        guard host.count > 4 else { return false }
        let labels = host.dropFirst(4).split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.first != "-", label.last != "-",
                  label.allSatisfy({ isASCIIAlphanumeric($0) || $0 == "-" }) else {
                return false
            }
        }
        guard let tld = labels.last, tld.count >= 2 else { return false }
        let tldString = String(tld).lowercased()
        return tld.allSatisfy(isASCIILetter) || (tldString.hasPrefix("xn--") && tldString.count > 4)
    }

    /// Escapes standalone single tildes (`~`) outside code blocks, inline code, and URLs so GFM
    /// parsers do not misinterpret numeric ranges like `16~20℃` as strikethrough while preserving
    /// standard `~~strikethrough~~` and tilde code fences.
    static func escapeSingleTildes(_ markdown: String) -> String {
        guard markdown.contains("~") else { return markdown }
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        var result: [String] = []
        result.reserveCapacity(lines.count)
        var fence = ChatMarkdownFenceTracker()
        for line in lines {
            let value = String(line)
            result.append(fence.consumes(value) ? value : escapeSingleTildesInLine(value))
        }
        return result.joined(separator: "\n")
    }

    private static func escapeSingleTildesInLine(_ line: String) -> String {
        guard line.contains("~") else { return line }
        let chars = Array(line)
        let count = chars.count
        var out = ""
        out.reserveCapacity(count + 8)
        var memo = MarkdownLineMemo()
        var i = 0

        while i < count {
            let ch = chars[i]
            // Preserve existing backslash escapes so `\~` is not double-escaped.
            if ch == "\\", i + 1 < count {
                out.append(ch)
                out.append(chars[i + 1])
                i += 2
                continue
            }
            // Preserve inline code spans (`...`).
            if ch == "`" {
                var ticks = 0
                while i + ticks < count, chars[i + ticks] == "`" { ticks += 1 }
                if let closeStart = memo.findClosingBackticks(in: chars, from: i + ticks, length: ticks) {
                    out.append(contentsOf: chars[i..<(closeStart + ticks)])
                    i = closeStart + ticks
                    continue
                }
                out.append(contentsOf: chars[i..<(i + ticks)])
                i += ticks
                continue
            }
            // Preserve autolinks (`<https://...>`, `<http://...>`, `<mailto:...>`).
            if ch == "<", memo.hasCloseAngle(after: i, in: chars), hasURLScheme(in: chars, at: i + 1) {
                var j = i + 1
                while j < count, chars[j] != ">", !chars[j].isWhitespace { j += 1 }
                if j < count, chars[j] == ">" {
                    out.append(contentsOf: chars[i...j])
                    i = j + 1
                    continue
                }
            }
            // Preserve Markdown link/image destinations `](...)`.
            if ch == "]", i + 1 < count, chars[i + 1] == "(", memo.hasCloseParen(after: i + 1, in: chars) {
                if let closeParen = findLinkDestinationEnd(in: chars, openParen: i + 1) {
                    out.append(contentsOf: chars[i...closeParen])
                    i = closeParen + 1
                    continue
                }
            }
            // Preserve bare URLs (`https://...` / `http://...`).
            if (ch == "h" || ch == "H"), hasBareHTTPURL(in: chars, at: i) {
                var j = i
                while j < count, isBareURLChar(chars[j]) { j += 1 }
                out.append(contentsOf: chars[i..<j])
                i = j
                continue
            }
            // Escape standalone single `~`, preserve `~~` and longer runs.
            if ch == "~" {
                var run = 0
                while i + run < count, chars[i + run] == "~" { run += 1 }
                if run == 1 {
                    out.append("\\~")
                } else {
                    out.append(contentsOf: chars[i..<(i + run)])
                }
                i += run
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    private static func findClosingBackticks(in chars: [Character], from start: Int, length: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "`" {
                var run = 0
                while j + run < chars.count, chars[j + run] == "`" { run += 1 }
                if run == length { return j }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }

    private static func findLinkDestinationEnd(in chars: [Character], openParen: Int) -> Int? {
        var j = openParen + 1
        var depth = 0
        var inAngle = false
        while j < chars.count {
            let ch = chars[j]
            if ch == "\\", j + 1 < chars.count { j += 2; continue }
            if !inAngle, ch == "<", j == openParen + 1 { inAngle = true; j += 1; continue }
            if inAngle {
                if ch == ">" { inAngle = false }
                j += 1
                continue
            }
            if ch == "(" { depth += 1 }
            else if ch == ")" {
                if depth == 0 { return j }
                depth -= 1
            }
            j += 1
        }
        return nil
    }

    private static func hasURLScheme(in chars: [Character], at index: Int) -> Bool {
        hasPrefixCaseInsensitive("https://", in: chars, at: index)
            || hasPrefixCaseInsensitive("http://", in: chars, at: index)
            || hasPrefixCaseInsensitive("mailto:", in: chars, at: index)
    }

    private static func hasBareHTTPURL(in chars: [Character], at index: Int) -> Bool {
        hasPrefixCaseInsensitive("https://", in: chars, at: index)
            || hasPrefixCaseInsensitive("http://", in: chars, at: index)
    }

    private static func hasPrefixCaseInsensitive(_ prefix: String, in chars: [Character], at index: Int) -> Bool {
        let target = Array(prefix)
        guard index + target.count <= chars.count else { return false }
        for offset in 0..<target.count {
            if chars[index + offset].lowercased() != String(target[offset]) { return false }
        }
        return true
    }

    private static func isBareURLChar(_ ch: Character) -> Bool {
        guard !ch.isWhitespace else { return false }
        if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
            return scalar.value >= 0x21 && scalar.value <= 0x7E
                && !["<", ">", "\"", "'", ")"].contains(ch)
        }
        return false
    }

    static func isStandaloneCodeBlock(_ markdown: String) -> Bool {
        let lines = markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        guard lines.count >= 2 else { return false }
        let first = lines[0].trimmingCharacters(in: .whitespaces)
        guard let fenceChar = first.first, fenceChar == "`" || fenceChar == "~" else { return false }
        let fenceLen = first.prefix(while: { $0 == fenceChar }).count
        guard fenceLen >= 3 else { return false }
        if fenceChar == "`" && first.dropFirst(fenceLen).contains("`") { return false }
        // Make sure the fence closes only on the final line (not mid-document).
        for idx in 1..<(lines.count - 1) {
            let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
            let count = candidate.prefix(while: { $0 == fenceChar }).count
            if count >= fenceLen && candidate.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                return false
            }
        }
        let last = lines[lines.count - 1].trimmingCharacters(in: .whitespaces)
        let closeCount = last.prefix(while: { $0 == fenceChar }).count
        return closeCount >= fenceLen && last.dropFirst(closeCount).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func markdown(_ content: String, standaloneCodeBlock: Bool = false) -> some View {
        let fileDirectory = fileDirectory
        let isCompact = compactQuote
        let streamingNow = isStreaming || isEphemeralStreaming || Self.hasUnclosedCodeFence(content)
        let fontSize = resolvedFontSize
        let lineSpacing = resolvedLineSpacing
        let foregroundTheme = resolvedForeground
        let parsed = isEphemeralStreaming
            ? ephemeralCache.markdownContent(for: content)
            : ChatMarkdownCache.shared.markdownContent(for: content)
        return Markdown(parsed, baseURL: fileDirectory, imageBaseURL: fileDirectory)
            // The default theme is basic; setting it here would override the block styles below.
            .markdownTextStyle {
                FontSize(fontSize)
                FontWeight(.regular)
                ForegroundColor(foregroundTheme.color(for: colorScheme))
            }
            .markdownBlockStyle(\.heading1) { Self.heading($0, compactQuote: isCompact) }
            .markdownBlockStyle(\.heading2) { Self.heading($0, compactQuote: isCompact) }
            .markdownBlockStyle(\.heading3) { Self.heading($0, compactQuote: isCompact) }
            .markdownBlockStyle(\.heading4) { Self.heading($0, compactQuote: isCompact) }
            .markdownBlockStyle(\.heading5) { Self.heading($0, compactQuote: isCompact) }
            .markdownBlockStyle(\.heading6) { Self.heading($0, compactQuote: isCompact) }
            .markdownBlockStyle(\.paragraph) { configuration in
                let rendered = configuration.content.renderMarkdown()
                Group {
                    // Local file images load through MarkdownUI's resolved URLs, not the chat image cache.
                    if rendered.contains("!["), fileDirectory != nil || ChatInlineText.isImageOnly(rendered) {
                        configuration.label
                    } else {
                        ChatInlineText(markdown: rendered, fontSize: fontSize, nonInteractive: isCompact)
                    }
                }
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(lineSpacing)
                    .markdownMargin(top: 0, bottom: isCompact ? 6 : MarkdownTextStyle.paragraphGap)
            }
            .markdownTextStyle(\.link) {
                ForegroundColor(ChatInlineText.linkSwiftUIColor(for: colorScheme))
                UnderlineStyle(.single)
            }
            .markdownBlockStyle(\.bulletedListMarker) { configuration in
                // A minimum-width frame can claim half the row; markers need a bounded column.
                ChatInlineText(markdown: "", literal: true, shrinkToFit: true,
                               bullet: .forLevel(configuration.listLevel),
                               fontSize: fontSize, nonInteractive: isCompact)
                    .frame(width: MarkdownTextStyle.bulletWidth, alignment: .trailing)
            }
            .markdownBlockStyle(\.numberedListMarker) { configuration in
                let marker = "\(configuration.itemNumber)."
                let width = ceil((marker as NSString).size(withAttributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
                ]).width) + 2
                ChatInlineText(markdown: marker, literal: true, monospacedDigits: true, shrinkToFit: true,
                               fontSize: fontSize, nonInteractive: isCompact)
                    .frame(width: width, alignment: .trailing)
            }
            .markdownBlockStyle(\.listItem) { configuration in
                configuration.label
                    .labelStyle(ChatListItemLabelStyle())
                    // Tight Markdown lists discard bottom margins between items.
                    // Keep items compactly grouped while leaving section headings distinct above them.
                    .markdownMargin(top: isCompact ? 3 : MarkdownTextStyle.listGap, bottom: isCompact ? 3 : MarkdownTextStyle.listGap)
            }
            .markdownBlockStyle(\.codeBlock) { configuration in
                ChatCodeBlock(
                    configuration: configuration,
                    standaloneInBubble: standaloneCodeBlock,
                    compactQuote: isCompact,
                    isStreaming: streamingNow
                )
                    .markdownMargin(top: 0, bottom: standaloneCodeBlock ? 0 : (isCompact ? 6 : 16))
            }
            .markdownTextStyle(\.code) {
                FontSize(MarkdownTextStyle(fontSize: fontSize).inlineCodeSize)
                FontFamilyVariant(.monospaced)
                BackgroundColor(ThemeColor("backgroundNeutral").color(for: colorScheme))
            }
            .markdownBlockStyle(\.blockquote) { configuration in
                HStack(spacing: isCompact ? 8 : MarkdownTextStyle.quoteGap) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(ThemeColor.kBorderIntense).frame(width: isCompact ? 2.5 : MarkdownTextStyle.quoteWidth)
                    configuration.label
                        .environment(\.chatInlineForeground, ThemeColor("textSubtle"))
                        .markdownTextStyle {
                            ForegroundColor(ThemeColor("textSubtle").color(for: colorScheme))
                        }
                }
                .fixedSize(horizontal: false, vertical: true)
                .markdownMargin(top: 0, bottom: isCompact ? 6 : 16)
            }
            .markdownBlockStyle(\.table) { configuration in
                let rawMarkdown = configuration.content.renderMarkdown()
                let tableLines = rawMarkdown.split(separator: "\n", omittingEmptySubsequences: true)
                let rowCount = max(1, tableLines.count - 1)
                let columnCount = Self.tableColumnCount(from: tableLines.first.map(String.init) ?? "")
                let tableData = isCompact ? nil : ChatMarkdownTableData.parse(rawMarkdown)
                ChatMarkdownTableBlock(tableData: tableData, nonInteractive: isCompact) {
                    configuration.label
                        .fixedSize(horizontal: false, vertical: true)
                        .markdownTableBorderStyle(.init(.horizontalBorders, color: .clear, width: 0))
                        .environment(\.chatTableRowCount, rowCount)
                        .environment(\.chatTableColumnCount, columnCount)
                        .markdownTableBackgroundStyle(.alternatingRows(Color.clear, Color.clear, header: Color.clear))
                }
                .markdownMargin(top: 0, bottom: isCompact ? 6 : 16)
            }
            .markdownBlockStyle(\.tableCell) { configuration in
                ChatTableCell(configuration: configuration, compactQuote: isCompact)
            }
            .markdownBlockStyle(\.thematicBreak) {
                Rectangle().fill(ThemeColor.kBorder).frame(height: 1)
                    .markdownMargin(top: isCompact ? 8 : 16, bottom: isCompact ? 8 : 16)
            }
            // Grid spacing is read by TableView before its themed label is built.
            .markdownTableBorderStyle(.init(.horizontalBorders,
                color: ThemeColor("border").color(for: colorScheme), width: 0))
            .markdownImageProvider(ChatImageProvider(
                fileDirectory: fileDirectory,
                compactQuote: isCompact,
                foreground: foregroundTheme
            ))
            .markdownInlineImageProvider(ChatInlineImageProvider(
                color: NSColor(foregroundTheme.color(for: colorScheme)),
                fileDirectory: fileDirectory,
                fontSize: fontSize
            ))
            .modifier(ChatMarkdownSelectionModifier(enabled: !isCompact))
            .environment(\.chatSelectionGroup, isCompact ? nil : selectionGroup)
    }

    // Headings stay at body size like prose, using semibold weight and clearer top rhythm for lightweight grouping.
    private static func heading(_ configuration: BlockConfiguration, compactQuote: Bool = false) -> some View {
        let fontSize: CGFloat = compactQuote ? 12.5 : MarkdownTextStyle.preview.fontSize
        let lineSpacing: CGFloat = compactQuote ? 3 : MarkdownTextStyle.preview.lineSpacing
        return ChatInlineText(
            markdown: stripHeadingPrefix(configuration.content.renderMarkdown()),
            weight: MarkdownTextStyle.headingWeight,
            fontSize: fontSize,
            nonInteractive: compactQuote
        )
            .markdownTextStyle {
                FontSize(fontSize)
                FontWeight(.semibold)
            }
            .lineSpacing(lineSpacing)
            .markdownMargin(top: compactQuote ? 6 : MarkdownTextStyle.headingTop, bottom: compactQuote ? 3 : MarkdownTextStyle.headingBottom)
    }

    static func stripHeadingPrefix(_ raw: String) -> String {
        var idx = raw.startIndex
        var hashes = 0
        while idx < raw.endIndex, raw[idx] == "#", hashes < 6 {
            idx = raw.index(after: idx)
            hashes += 1
        }
        guard hashes > 0, idx < raw.endIndex, raw[idx] == " " else { return raw }
        while idx < raw.endIndex, raw[idx] == " " {
            idx = raw.index(after: idx)
        }
        return String(raw[idx...])
    }

    static func hasUnclosedCodeFence(_ markdown: String) -> Bool {
        var tracker = ChatMarkdownFenceTracker(includesBlockquotes: true)
        var insideFence = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let value = String(line)
            let before = insideFence
            let consumed = tracker.consumes(value)
            if !before && consumed {
                insideFence = true
            } else if before && consumed {
                // Closing line is still consumed; check if a non-fence blank line would be consumed next.
                var probe = tracker
                insideFence = probe.consumes("")
            }
        }
        return insideFence
    }

    private static func tableColumnCount(from headerLine: String) -> Int {
        let trimmed = headerLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return 1 }
        var cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
        if trimmed.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !cells.isEmpty { cells.removeLast() }
        return max(1, cells.count)
    }

}

/// AppKit attachments and MarkdownUI values stay confined to the main actor.
/// Evict individual entries under memory pressure or when a cache reaches its limit.
@MainActor
final class ChatRenderCache<Key: Hashable, Value> {
    private final class CacheKey: NSObject {
        let value: Key
        init(_ value: Key) { self.value = value }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return value == other.value
        }
    }

    private final class Entry {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let cache = NSCache<CacheKey, Entry>()

    init(limit: Int) { cache.countLimit = limit }

    subscript(key: Key) -> Value? {
        get { cache.object(forKey: CacheKey(key))?.value }
        set {
            if let newValue { cache.setObject(Entry(newValue), forKey: CacheKey(key)) }
            else { cache.removeObject(forKey: CacheKey(key)) }
        }
    }

    func removeAll() { cache.removeAllObjects() }
}

@MainActor
private final class ChatMarkdownCache {
    static let shared = ChatMarkdownCache()

    private let galleryCache = ChatRenderCache<String, [ChatGalleryPart]>(limit: 256)
    private let markdownContentCache = ChatRenderCache<String, MarkdownContent>(limit: 256)
    private let paragraphs = ChatRenderCache<String, String>(limit: 256)
    private let inlineCache = ChatRenderCache<String, AttributedString>(limit: 1024)
    private let bulletCache = ChatRenderCache<BulletKey, NSTextAttachment>(limit: 32)

    private struct BulletKey: Hashable {
        let bullet: ChatListBullet
        let color: NSColor
    }

    func markdownContent(for content: String) -> MarkdownContent {
        if let hit = markdownContentCache[content] { return hit }
        let parsed = MarkdownContent(ChatMarkdownView.prepareMarkdown(content))
        markdownContentCache[content] = parsed
        return parsed
    }

    func galleryParts(for text: String) -> [ChatGalleryPart] {
        if let hit = galleryCache[text] { return hit }
        let mathMarkdown = ChatMarkdownView.prepareMath(text)
        let parts: [ChatGalleryPart]
        if mathMarkdown.contains("![") || mathMarkdown.contains("<!-- end list -->") {
            parts = ChatImageGalleryContent.parts(
                markdownContent(for: mathMarkdown).renderMarkdown()
            )
        } else {
            let trimmed = mathMarkdown.trimmingCharacters(in: .newlines)
            parts = trimmed.isEmpty ? [] : [.markdown(trimmed)]
        }
        galleryCache[text] = parts
        return parts
    }

    func paragraph(for source: String) -> String {
        if let cached = paragraphs[source] { return cached }
        let rendered = markdownContent(for: source).renderMarkdown()
        paragraphs[source] = rendered
        return rendered
    }

    func parsedInline(_ markdown: String) -> AttributedString {
        if let hit = inlineCache[markdown] { return hit }
        let parsed = parseInlineUncached(markdown)
        inlineCache[markdown] = parsed
        return parsed
    }

    func parseInlineUncached(_ markdown: String) -> AttributedString {
        let sanitized = ChatMarkdownView.prepareMarkdown(markdown)
        return (try? AttributedString(markdown: sanitized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(markdown)
    }

    func bulletAttachment(for bullet: ChatListBullet, color: NSColor) -> NSTextAttachment {
        let key = BulletKey(bullet: bullet, color: color)
        if let hit = bulletCache[key] { return hit }
        let attachment = bullet.attachment(color: color)
        bulletCache[key] = attachment
        return attachment
    }

    func purge() {
        paragraphs.removeAll()
        galleryCache.removeAll()
        markdownContentCache.removeAll()
        inlineCache.removeAll()
        bulletCache.removeAll()
    }
}

@MainActor
enum ChatMarkdownCaches {
    static func purge() {
        ChatMarkdownCache.shared.purge()
        ChatReplyContent.purge()
        ChatInlineTextMeasurer.shared.purge()
        ChatInlineNativeText.purgeViewPool()
    }
}

private struct ChatTableRowCountKey: EnvironmentKey {
    static let defaultValue = 1
}

private struct ChatTableColumnCountKey: EnvironmentKey {
    static let defaultValue = 1
}

private extension EnvironmentValues {
    var chatTableRowCount: Int {
        get { self[ChatTableRowCountKey.self] }
        set { self[ChatTableRowCountKey.self] = newValue }
    }

    var chatTableColumnCount: Int {
        get { self[ChatTableColumnCountKey.self] }
        set { self[ChatTableColumnCountKey.self] = newValue }
    }
}

private struct ChatListItemLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MarkdownTextStyle.markerGap) {
            configuration.icon
            configuration.title
        }
    }
}

/// Draws list bullets directly in the text view context using 14 pt prose line metrics
/// so bullets stay crisp across display scales and share the first line's text baseline.
private final class ChatListBulletAttachmentCell: NSTextAttachmentCell {
    private let bullet: ChatListBullet
    private let color: NSColor
    private let ascent: CGFloat
    private let descent: CGFloat
    private let width: CGFloat = 6

    init(bullet: ChatListBullet, color: NSColor) {
        self.bullet = bullet
        self.color = color
        let font = NSFont.systemFont(ofSize: 14, weight: .regular)
        self.ascent = ceil(font.ascender)
        self.descent = ceil(-font.descender)
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func cellSize() -> NSSize {
        NSSize(width: width, height: ascent + descent)
    }

    override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: -descent)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        guard let graphics = NSGraphicsContext.current else { return }
        let context = graphics.cgContext
        let deviceUnit = context.convertToDeviceSpace(CGSize(width: 1, height: 1))
        let scaleX = max(1, abs(deviceUnit.width))
        let scaleY = max(1, abs(deviceUnit.height))
        // Optical center of 14 pt mixed CJK/Latin glyphs sits ~4.8 pt above the baseline.
        let opticalAboveBaseline: CGFloat = 4.8
        let baselineY = graphics.isFlipped ? (cellFrame.maxY - descent) : (cellFrame.minY + descent)
        let rawCenterY = graphics.isFlipped ? (baselineY - opticalAboveBaseline) : (baselineY + opticalAboveBaseline)
        let centerX = round(cellFrame.midX * scaleX) / scaleX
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

enum ChatListBullet: Hashable {
    case disc, circle, square

    static func forLevel(_ level: Int) -> Self {
        [Self.disc, .circle, .square][min(max(level - 1, 0), 2)]
    }

    var selectionText: String {
        switch self {
        case .disc: "•"
        case .circle: "◦"
        case .square: "▪"
        }
    }

    @MainActor
    func attachment(color: NSColor) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ChatListBulletAttachmentCell(bullet: self, color: color)
        return attachment
    }
}

struct ChatTableScrollFade: Equatable, Sendable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    static func resolve(visibleMinX: CGFloat, visibleMaxX: CGFloat,
                        contentMinX: CGFloat, contentMaxX: CGFloat) -> Self {
        Self(
            leading: strength(for: max(0, visibleMinX - contentMinX)),
            trailing: strength(for: max(0, contentMaxX - visibleMaxX))
        )
    }

    private static func strength(for overflow: CGFloat) -> CGFloat {
        guard overflow > 0.5 else { return 0 }
        return min(1, (overflow - 0.5) / 8)
    }
}

struct ChatTableScrollAxisLock: Equatable, Sendable {
    enum Axis: Equatable, Sendable { case undecided, horizontal, vertical }
    enum Decision: Equatable, Sendable { case passThrough, lockHorizontal }

    private(set) var liveAxis: Axis = .undecided
    private(set) var momentumAxis: Axis = .undecided
    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0

    var isTrackingHorizontal: Bool { liveAxis == .horizontal || momentumAxis == .horizontal }

    mutating func reset() {
        liveAxis = .undecided
        momentumAxis = .undecided
        accumX = 0
        accumY = 0
    }

    mutating func evaluate(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase) -> Decision {
        if !momentumPhase.isEmpty {
            let decision: Decision
            switch momentumAxis {
            case .horizontal: decision = .lockHorizontal
            case .vertical: decision = .passThrough
            case .undecided: decision = abs(dx) > 0 && abs(dx) >= abs(dy) ? .lockHorizontal : .passThrough
            }
            if momentumPhase.contains(.ended) || momentumPhase.contains(.cancelled) {
                momentumAxis = .undecided
            }
            return decision
        }

        if phase.isEmpty {
            reset()
            return abs(dx) > 0 && abs(dx) >= abs(dy) ? .lockHorizontal : .passThrough
        }

        if phase.contains(.mayBegin) {
            reset()
            return .passThrough
        }

        if phase.contains(.began) {
            reset()
            accumX = abs(dx)
            accumY = abs(dy)
            if max(accumX, accumY) >= 2 {
                liveAxis = accumX >= accumY ? .horizontal : .vertical
            }
            return liveAxis == .horizontal || (liveAxis == .undecided && abs(dx) > 0 && abs(dx) >= abs(dy))
                ? .lockHorizontal : .passThrough
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            let lockedHorizontal = liveAxis == .horizontal
            momentumAxis = liveAxis
            liveAxis = .undecided
            accumX = 0
            accumY = 0
            return lockedHorizontal ? .lockHorizontal : .passThrough
        }

        if liveAxis == .undecided {
            accumX += abs(dx)
            accumY += abs(dy)
            if max(accumX, accumY) >= 2 {
                liveAxis = accumX >= accumY ? .horizontal : .vertical
            }
        }
        if liveAxis == .horizontal { return .lockHorizontal }
        if liveAxis == .undecided && abs(dx) > 0 && abs(dx) >= abs(dy) { return .lockHorizontal }
        return .passThrough
    }
}

@MainActor @Observable
private final class ChatTableScrollFadeState {
    var fade = ChatTableScrollFade()

    func update(_ updated: ChatTableScrollFade) {
        if abs(fade.leading - updated.leading) > 0.005
            || abs(fade.trailing - updated.trailing) > 0.005 {
            fade = updated
        }
    }
}

private struct ChatTableScrollFadeMask: View {
    let state: ChatTableScrollFadeState
    // Size-only tracking: a GeometryReader in scroll content re-evaluates on every scroll frame.
    @State private var width: CGFloat = 1

    var body: some View {
        let width = max(1, width)
        let fadeFraction = min(36, width * 0.2) / width
        let fade = state.fade
        LinearGradient(stops: [
            .init(color: .black.opacity(1 - fade.leading), location: 0),
            .init(color: .black.opacity(1 - fade.leading * 0.45), location: fadeFraction * 0.45),
            .init(color: .black, location: fadeFraction),
            .init(color: .black, location: 1 - fadeFraction),
            .init(color: .black.opacity(1 - fade.trailing * 0.45), location: 1 - fadeFraction * 0.45),
            .init(color: .black.opacity(1 - fade.trailing), location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { self.width = $0 }
    }
}

/// Parsed GFM table model enabling lossless TSV copy (Numbers / Excel) and sticky-header expansion.
struct ChatMarkdownTableData: Equatable {
    let headers: [String]
    let alignments: [HorizontalAlignment]
    let rows: [[String]]

    var tsvString: String {
        let allRows = [headers] + rows
        return allRows.map { row in
            row.map(Self.sanitizeTSVCell).joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func parse(_ markdown: String) -> ChatMarkdownTableData? {
        let rawLines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("|") }
        guard rawLines.count >= 2 else { return nil }

        let headerCells = splitPipeRow(rawLines[0]).map(plainCellText)
        guard !headerCells.isEmpty else { return nil }

        let separatorCells = splitPipeRow(rawLines[1])
        let isSeparator = !separatorCells.isEmpty && separatorCells.allSatisfy { cell in
            let stripped = cell.trimmingCharacters(in: .whitespaces)
            return !stripped.isEmpty && stripped.allSatisfy { $0 == "-" || $0 == ":" }
        }
        let alignments: [HorizontalAlignment] = (0..<headerCells.count).map { idx in
            guard isSeparator, idx < separatorCells.count else { return .leading }
            let token = separatorCells[idx].trimmingCharacters(in: .whitespaces)
            if token.hasPrefix(":") && token.hasSuffix(":") { return .center }
            if token.hasSuffix(":") { return .trailing }
            return .leading
        }

        let bodyStart = isSeparator ? 2 : 1
        let colCount = headerCells.count
        var rows: [[String]] = []
        for line in rawLines.dropFirst(bodyStart) {
            var cells = splitPipeRow(line).map(plainCellText)
            if cells.count < colCount {
                cells.append(contentsOf: Array(repeating: "", count: colCount - cells.count))
            } else if cells.count > colCount {
                cells = Array(cells.prefix(colCount))
            }
            rows.append(cells)
        }
        return ChatMarkdownTableData(headers: headerCells, alignments: alignments, rows: rows)
    }

    private static func splitPipeRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }

        var cells: [String] = []
        var current = ""
        var inCode = false
        let chars = Array(trimmed)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                current.append("|")
                i += 2
                continue
            }
            if ch == "`" {
                inCode.toggle()
                current.append(ch)
                i += 1
                continue
            }
            if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
                continue
            }
            current.append(ch)
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func plainCellText(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "<br/>", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: " ", options: .caseInsensitive)
        if let parsed = try? AttributedString(
            markdown: normalized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return String(parsed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitizeTSVCell(_ cell: String) -> String {
        cell
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Lightweight table wrapper reusing `ChatCodeBlock`'s existing header typography and `.pressless`
/// action styling (zero custom card borders or invented colors) to offer Expand & Copy TSV.
private struct ChatMarkdownTableBlock<Content: View>: View {
    let tableData: ChatMarkdownTableData?
    var nonInteractive = false
    @ViewBuilder let content: () -> Content

    @State private var copiedTSV = false
    @State private var copyHovered = false
    @State private var expandHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !nonInteractive, let tableData {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(mingCute: "rectangle.split.3x1", size: 12)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                        Text("\(tableData.headers.count) × \(tableData.rows.count)")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 4) {
                        Button {
                            copiedTSV = MessageClipboard.copy(tableData.tsvString)
                        } label: {
                            HStack(spacing: 4) {
                                Image(mingCute: copiedTSV ? "checkmark" : "copy", size: 12)
                                Text(copiedTSV ? L10n.text("已复制") : CaptureMermaidCopy.copyTSV)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(copyHovered || copiedTSV ? ThemeColor.kText : ThemeColor.kTextSubtle)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background {
                                if copyHovered {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(ThemeColor.kInteractionHover)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.pressless)
                        .onHover { copyHovered = $0 }
                        .help(CaptureMermaidCopy.copyTSV)

                        Button {
                            let label = tableData.headers.prefix(2).filter { !$0.isEmpty }.joined(separator: " · ")
                            ContentPreviewWindow.shared.showTable(
                                headers: tableData.headers,
                                alignments: tableData.alignments,
                                rows: tableData.rows,
                                tsv: tableData.tsvString,
                                label: label.isEmpty ? CaptureMermaidCopy.tablePreviewTitle : label
                            )
                        } label: {
                            HStack(spacing: 4) {
                                Image(mingCute: "arrow.up.left.and.arrow.down.right", size: 12)
                                Text(CaptureMermaidCopy.expandTable)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(expandHovered ? ThemeColor.kText : ThemeColor.kTextSubtle)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background {
                                if expandHovered {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(ThemeColor.kInteractionHover)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.pressless)
                        .onHover { expandHovered = $0 }
                        .help(CaptureMermaidCopy.expandTable)
                    }
                }
                .task(id: copiedTSV) {
                    guard copiedTSV else { return }
                    try? await Task.sleep(for: .milliseconds(800))
                    copiedTSV = false
                }
            }

            ChatMarkdownTable(nonInteractive: nonInteractive, content: content)
        }
    }
}

private struct ChatMarkdownTable<Content: View>: View {
    var nonInteractive = false
    @ViewBuilder let content: () -> Content
    @State private var fadeState = ChatTableScrollFadeState()
    @State private var contentFrame: CGRect = .zero
    @State private var indicatorTarget = ScrollIndicatorTarget()

    var body: some View {
        if nonInteractive {
            ViewThatFits(in: .horizontal) {
                content()
                    .fixedSize(horizontal: true, vertical: true)
                content()
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .mask(
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 32)
                        }
                    )
            }
        } else {
            ViewThatFits(in: .horizontal) {
                content()
                    .fixedSize(horizontal: true, vertical: true)
                ScrollView(.horizontal) {
                    content()
                        .onGeometryChange(for: CGRect.self) { content in
                            content.frame(in: .scrollView)
                        } action: { contentFrame = $0 }
                        .background {
                            ChatTableScrollObserver { updated in
                                fadeState.update(updated)
                            }
                        }
                        .background(ScrollIndicatorProbe(target: indicatorTarget))
                }
                .scrollIndicators(.never)
                .mask {
                    ChatTableScrollFadeMask(state: fadeState)
                }
                .overlay {
                    GeometryReader { viewport in
                        let size = viewport.size
                        let total = contentFrame.width
                        if ScrollIndicatorStyle.isScrollable(viewport: size.width, total: total) {
                            FadingScrollIndicator(offset: -contentFrame.minX, viewport: size.width,
                                                  total: total, axis: .horizontal, target: indicatorTarget)
                                .frame(width: size.width, height: size.height)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
        }
    }
}

@MainActor
private final class ChatTableScrollMonitor {
    static let shared = ChatTableScrollMonitor()
    private struct Entry { weak var observer: ChatTableScrollObserver.ObserverView? }
    private var entries: [Entry] = []
    private weak var activeObserver: ChatTableScrollObserver.ObserverView?
    nonisolated(unsafe) private var monitor: Any?

    func register(_ observer: ChatTableScrollObserver.ObserverView) {
        entries.removeAll { $0.observer == nil || $0.observer === observer }
        entries.append(Entry(observer: observer))
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    self?.handle(event) ?? false
                }
                return consumed ? nil : event
            }
        }
    }

    func unregister(_ observer: ChatTableScrollObserver.ObserverView) {
        entries.removeAll { $0.observer == nil || $0.observer === observer }
        if activeObserver === observer { activeObserver = nil }
        if entries.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        entries.removeAll { $0.observer == nil }
        if entries.isEmpty {
            activeObserver = nil
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            return false
        }
        guard let window = event.window else { return false }
        if let activeObserver, activeObserver.window === window, activeObserver.isTrackingHorizontal {
            let consumed = activeObserver.consumeScrollEvent(event)
            if !activeObserver.isTrackingHorizontal { self.activeObserver = nil }
            if consumed { return true }
        }
        let location = event.locationInWindow
        let hasCandidateInBounds = entries.contains { entry in
            guard let observer = entry.observer, observer.window === window,
                  let scroll = observer.enclosingScrollView else { return false }
            return scroll.convert(scroll.bounds, to: nil).contains(location)
        }
        guard hasCandidateInBounds,
              let hitView = window.contentView?.hitTest(location) else {
            return false
        }
        for entry in entries {
            guard let observer = entry.observer, observer.window === window,
                  let scroll = observer.enclosingScrollView,
                  hitView.isDescendant(of: scroll) else { continue }
            let consumed = observer.consumeScrollEvent(event, hitView: hitView)
            activeObserver = observer.isTrackingHorizontal ? observer : nil
            return consumed
        }
        return false
    }
}

/// Observes the enclosing horizontal ScrollView so edge fades track overflow and horizontal gestures stay vertically steady.
struct ChatTableScrollObserver: NSViewRepresentable {
    var onChange: (ChatTableScrollFade) -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
        if view.needsInitialAttach { view.scheduleUpdate() }
    }

    final class ObserverView: NSView {
        var onChange: ((ChatTableScrollFade) -> Void)?
        private weak var observedScroll: NSScrollView?
        private weak var observedDocument: NSView?
        private var updateScheduled = false
        private var axisLock = ChatTableScrollAxisLock()
        private var passingThroughVertical = false

        var needsInitialAttach: Bool { observedScroll == nil }
        var isTrackingHorizontal: Bool { axisLock.isTrackingHorizontal }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopScrollMonitor() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { ChatTableScrollMonitor.shared.register(self) }
            else { stopScrollMonitor() }
            scheduleUpdate()
        }

        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); scheduleUpdate() }
        override func layout() { super.layout(); scheduleUpdate() }

        private func stopScrollMonitor() {
            ChatTableScrollMonitor.shared.unregister(self)
            NotificationCenter.default.removeObserver(self)
            observedScroll = nil
            observedDocument = nil
            axisLock.reset()
            passingThroughVertical = false
        }

        /// Strips unintentional vertical wobble during locked horizontal table scrolling so the outer transcript stays still.
        func consumeScrollEvent(_ event: NSEvent, hitView overrideHitView: NSView? = nil) -> Bool {
            guard let scroll = enclosingScrollView,
                  let document = scroll.documentView else {
                axisLock.reset()
                passingThroughVertical = false
                return false
            }
            if overrideHitView == nil {
                guard let window, event.window === window else { return false }
            }
            let startsNewGesture = event.phase.contains(.mayBegin)
                || event.phase.contains(.began)
                || (event.phase.isEmpty && event.momentumPhase.isEmpty)
            if startsNewGesture || (!axisLock.isTrackingHorizontal && !passingThroughVertical) {
                let target = overrideHitView ?? window?.contentView?.hitTest(event.locationInWindow)
                guard let target, target.isDescendant(of: scroll) else {
                    if startsNewGesture {
                        axisLock.reset()
                        passingThroughVertical = false
                    }
                    return false
                }
            }
            if document.bounds.width <= scroll.documentVisibleRect.width + 0.5 {
                axisLock.reset()
                guard let outer = scroll.enclosingScrollView,
                      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) || abs(event.deltaY) > abs(event.deltaX) else {
                    return false
                }
                outer.scrollWheel(with: event)
                return true
            }
            let decision = axisLock.evaluate(
                dx: event.scrollingDeltaX,
                dy: event.scrollingDeltaY,
                phase: event.phase,
                momentumPhase: event.momentumPhase
            )
            if decision == .passThrough {
                if let outer = scroll.enclosingScrollView,
                   (event.scrollingDeltaY != 0 || event.deltaY != 0 || passingThroughVertical) {
                    if event.phase.contains(.ended) || event.phase.contains(.cancelled) || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                        passingThroughVertical = false
                    } else if event.scrollingDeltaY != 0 || event.deltaY != 0 {
                        passingThroughVertical = true
                    }
                    outer.scrollWheel(with: event)
                    return true
                }
                return false
            }
            passingThroughVertical = false
            guard event.scrollingDeltaY != 0 || event.deltaY != 0 else { return false }
            guard let horizontalOnly = Self.horizontalOnlyEvent(from: event) else { return false }
            scroll.scrollWheel(with: horizontalOnly)
            return true
        }

        static func horizontalOnlyEvent(from event: NSEvent) -> NSEvent? {
            guard let cgCopy = event.cgEvent?.copy() else { return nil }
            cgCopy.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
            cgCopy.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
            cgCopy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
            return NSEvent(cgEvent: cgCopy)
        }

        func scheduleUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                self.updateFade()
            }
        }

        @objc private func scrollChanged(_ notification: Notification) { scheduleUpdate() }

        private func updateFade() {
            guard window != nil, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            if observedScroll !== scroll || observedDocument !== document {
                NotificationCenter.default.removeObserver(self)
                observedScroll = scroll
                observedDocument = document
                scroll.contentView.postsBoundsChangedNotifications = true
                scroll.contentView.postsFrameChangedNotifications = true
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                    name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                    name: NSView.frameDidChangeNotification, object: scroll.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                    name: NSView.frameDidChangeNotification, object: document)
            }
            let visible = scroll.documentVisibleRect
            let content = document.bounds
            onChange?(ChatTableScrollFade.resolve(
                visibleMinX: visible.minX,
                visibleMaxX: visible.maxX,
                contentMinX: content.minX,
                contentMaxX: content.maxX
            ))
        }
    }
}

private struct ChatTableCell: View {
    let configuration: TableCellConfiguration
    var compactQuote = false
    @Environment(\.chatTableRowCount) private var rowCount
    @Environment(\.chatTableColumnCount) private var columnCount
    @Environment(\.colorScheme) private var colorScheme

    private var isHeader: Bool { configuration.row == 0 }
    private var isLastRow: Bool { configuration.row >= rowCount - 1 }
    private var isLastColumn: Bool { configuration.column >= columnCount - 1 }

    private var dividerColor: Color {
        if isHeader {
            return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)
        }
        return colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
    }

    var body: some View {
        ChatInlineText(
            markdown: configuration.content.renderMarkdown(),
            weight: isHeader ? .medium : .regular,
            fontSize: compactQuote ? 12.5 : 14,
            nonInteractive: compactQuote
        )
            .markdownTextStyle {
                if isHeader { FontWeight(.medium) }
                BackgroundColor(nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, isLastColumn ? 0 : (compactQuote ? 14 : 24))
            .padding(.top, isHeader ? (compactQuote ? 1 : 2) : (compactQuote ? 5 : 10))
            .padding(.bottom, isLastRow && !isHeader ? (compactQuote ? 1 : 2) : (compactQuote ? 5 : 10))
            .overlay(alignment: .bottom) {
                if !isLastRow {
                    Rectangle().fill(dividerColor).frame(height: 1)
                }
            }
    }
}

private struct ChatMarkdownCompactQuoteKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ChatMarkdownSelectionModifier: ViewModifier {
    let enabled: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

private struct ChatInlineForegroundKey: EnvironmentKey {
    static let defaultValue = ThemeColor("text")
}

private extension EnvironmentValues {
    var chatInlineForeground: ThemeColor {
        get { self[ChatInlineForegroundKey.self] }
        set { self[ChatInlineForegroundKey.self] = newValue }
    }

    var chatMarkdownCompactQuote: Bool {
        get { self[ChatMarkdownCompactQuoteKey.self] }
        set { self[ChatMarkdownCompactQuoteKey.self] = newValue }
    }
}

extension NSAttributedString.Key {
    static let chatInlineCode = NSAttributedString.Key("AskyInlineCode")
    static let chatMonochromeAttachment = NSAttributedString.Key("AskyMonochromeAttachment")
}

private final class ChatInlineLayoutManager: MarkdownLayoutManager {
    private var selection: (range: NSRange, fill: NSColor, ink: NSColor)? {
        guard let view = textContainers.first?.textView as? ChatSelectableTextView else { return nil }
        return MainActor.assumeIsolated {
            let range = view.selectedRange()
            guard range.length > 0,
                  let fill = view.selectedTextAttributes[.backgroundColor] as? NSColor,
                  let ink = view.selectedTextAttributes[.foregroundColor] as? NSColor else { return nil }
            return (range, fill, ink)
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let selection, let storage = textStorage, let container = textContainers.first,
              let context = NSGraphicsContext.current?.cgContext else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        // Tint only the visible ink of formula images and bullets, leaving photos and badges intact.
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let selected = NSIntersectionRange(visible, selection.range)
        var masks: [NSRect] = []
        if selected.length > 0 {
            storage.enumerateAttribute(.chatMonochromeAttachment, in: selected) { value, range, _ in
                guard value != nil else { return }
                let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = self.boundingRect(forGlyphRange: glyphs, in: container)
                masks.append(rect.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
        if !masks.isEmpty { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        if !masks.isEmpty {
            context.setBlendMode(.sourceAtop)
            context.setFillColor(selection.ink.cgColor)
            context.fill(masks)
            context.endTransparencyLayer()
        }
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
        forCharacterRange charRange: NSRange, color: NSColor) {
        guard let selection, NSIntersectionRange(selection.range, charRange).length > 0 else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        NSGraphicsContext.saveGraphicsState()
        selection.fill.setFill()
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: selection.fill)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Draw the same baseline-aligned inline code background in read-only and editable text.
class MarkdownLayoutManager: NSLayoutManager {
    /// Editable runs reserve part of each delimiter's advance outside the background.
    var inlineCodeOuterGap: CGFloat { 0 }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, !textContainers.isEmpty else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(.chatInlineCode, in: characters) { value, range, _ in
            guard let color = value as? NSColor else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                ?? MarkdownTextStyle.preview.inlineCodeFont
            enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, container, lineGlyphs, _ in
                let segment = NSIntersectionRange(glyphs, lineGlyphs)
                guard segment.length > 0 else { return }
                let horizontalBounds = self.boundingRect(forGlyphRange: segment, in: container)
                let baseline = fragment.minY + self.location(forGlyphAt: segment.location).y
                // Enclosing selection rects include line spacing and were clipped at the text view edge.
                // Draw against the font baseline so all four corners remain inside the text bounds.
                let pill = NSRect(x: horizontalBounds.minX + origin.x,
                    y: baseline - font.ascender - 1 + origin.y,
                    width: horizontalBounds.width, height: ceil(font.ascender - font.descender) + 2)
                color.setFill()
                let gap = self.inlineCodeOuterGap
                let left = segment.location == glyphs.location && segment.location != lineGlyphs.location ? gap : 0
                let right = NSMaxRange(segment) == NSMaxRange(glyphs) ? gap : 0
                let bounds = NSRect(x: pill.minX + left, y: pill.minY,
                                    width: max(0, pill.width - left - right), height: pill.height)
                NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

private final class ChatInlineBaselineBox {
    var firstBaseline: CGFloat = ceil(NSFont.systemFont(ofSize: 14).ascender)
}

/// Bridges the measured AppKit first-line baseline into SwiftUI's `.firstTextBaseline`
/// alignment synchronously during layout, including when source badges or CJK glyphs shift line 1.
private struct ChatInlineBaselineLayout: Layout {
    let baselineBox: ChatInlineBaselineBox

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline else { return nil }
        return baselineBox.firstBaseline
    }
}

private struct ChatInlineRun {
    let formula: ChatMath.Formula?
    let stronglyEmphasized: Bool
    let emphasized: Bool
    let strikethrough: Bool
    let code: Bool

    init(_ run: AttributedString.Runs.Run) {
        formula = ChatMath.formula(run.imageURL)
        let intent = run.inlinePresentationIntent ?? []
        stronglyEmphasized = intent.contains(.stronglyEmphasized)
        emphasized = intent.contains(.emphasized)
        strikethrough = intent.contains(.strikethrough)
        code = intent.contains(.code)
    }

    @MainActor static func render(_ formula: ChatMath.Formula, color: NSColor, fontSize: CGFloat) -> ChatMathRenderer.Rendered? {
        ChatMathRenderer.render(formula, color: color, fontSize: formula.display ? fontSize + 2.5 : fontSize)
    }

    @MainActor static func image(_ image: CGImage, height: CGFloat) -> NSImage {
        let width = height * CGFloat(max(1, image.width)) / CGFloat(max(1, image.height))
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
    }
}

private struct ChatSnapshotTextColorKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    var chatSnapshotTextColor: Color? {
        get { self[ChatSnapshotTextColorKey.self] }
        set { self[ChatSnapshotTextColorKey.self] = newValue }
    }
}

private struct ChatSnapshotMath: View {
    let formula: ChatMath.Formula
    let fallbackColor: Color
    @Environment(\.chatSnapshotTextColor) private var envTextColor

    var body: some View {
        let color = envTextColor ?? fallbackColor
        let fontSize: CGFloat = formula.display ? 17 : 14
        if let rendered = ChatMathRenderer.render(formula, color: NSColor(color), fontSize: fontSize) {
            Image(nsImage: rendered.image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: rendered.image.size.width, alignment: .leading)
                .accessibilityLabel(formula.source)
        } else {
            Text(formula.source)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(color)
        }
    }
}

/// ImageRenderer cannot draw NSTextView. Use the same parsed runs and formula metrics
/// as native chat, with SwiftUI Text for the synchronous, non-interactive output.
extension ChatInlineText {
    struct Snapshot: View {
        let markdown: String
        let fontSize: CGFloat
        let weight: Font.Weight
        let fallbackColor: Color
        let codeBackgroundColor: Color
        let images: [URL: CGImage]
        @Environment(\.chatSnapshotTextColor) private var envTextColor

        var body: some View {
            let textColor = envTextColor ?? fallbackColor
            let nsColor = NSColor(textColor)
            let parsed = ChatInlineText.parsed(markdown)
            let segments: [Text] = parsed.runs.compactMap { run in
                let style = ChatInlineRun(run)
                if let url = run.imageURL {
                    if let formula = style.formula {
                        if let rendered = ChatInlineRun.render(formula, color: nsColor, fontSize: fontSize) {
                            return Text(Image(nsImage: rendered.image)).baselineOffset(-rendered.descent)
                        }
                        return Text(formula.source)
                            .font(.system(size: fontSize, design: .monospaced))
                            .foregroundStyle(textColor)
                    }
                    guard let image = images[url] else { return nil }
                    return Text(Image(nsImage: ChatInlineRun.image(image, height: fontSize))).baselineOffset(-2)
                }

                let runText = String(parsed[run.range].characters)
                guard !runText.isEmpty else { return nil }
                if style.code {
                    var attr = AttributedString(runText)
                    attr.font = .system(size: max(11, fontSize - 1.5), design: .monospaced)
                    attr.foregroundColor = textColor
                    attr.backgroundColor = codeBackgroundColor
                    return Text(attr)
                }

                let resolvedWeight: Font.Weight = style.stronglyEmphasized ? .semibold : weight
                var segment = Text(runText)
                    .font(.system(size: fontSize, weight: resolvedWeight))
                    .foregroundStyle(textColor)
                if style.emphasized {
                    segment = segment.italic()
                }
                if style.strikethrough {
                    segment = segment.strikethrough()
                }
                return segment
            }
            segments.reduce(Text("")) { combined, segment in
                Text("\(combined)\(segment)")
            }
        }
    }
}

/// Native selectable text supplies inline padding, rounded backgrounds and attachment baselines.
struct ChatInlineText: View {
    let markdown: String
    var literal = false
    var monospaced = false
    var monospacedDigits = false
    var shrinkToFit = true
    var weight: NSFont.Weight = .regular
    var bullet: ChatListBullet? = nil
    var syntaxLanguage: SyntaxLanguage? = nil
    var monospacedMinWidth: CGFloat = 200
    var fontSize: CGFloat = 14
    var nonInteractive = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatInlineForeground) private var foreground
    @Environment(\.chatMarkdownEphemeralStreaming) private var isEphemeralStreaming
    @State private var images = ChatInlineImages()
    @State private var sourceNames: [URL: String] = [:]
    @State private var baselineBox = ChatInlineBaselineBox()

    @MainActor
    static func parsed(_ markdown: String) -> AttributedString {
        ChatMarkdownCache.shared.parsedInline(markdown)
    }

    static func isImageOnly(_ markdown: String) -> Bool {
        let content = parsed(markdown)
        return content.runs.contains { $0.imageURL != nil } && !content.runs.contains {
            $0.imageURL == nil && !String(content[$0.range].characters)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func linkNSColor(for colorScheme: ColorScheme) -> NSColor {
        ThemeColor.kTextLink.nsColor(for: colorScheme)
    }

    static func linkSwiftUIColor(for colorScheme: ColorScheme) -> Color {
        ThemeColor.kTextLink.color(for: colorScheme)
    }

    var body: some View {
        let content = literal
            ? AttributedString(markdown)
            : (isEphemeralStreaming ? ChatMarkdownCache.shared.parseInlineUncached(markdown) : Self.parsed(markdown))
        let mayHaveLinks = !literal && (markdown.contains("](") || markdown.contains("http"))
        let mayHaveImages = !literal && markdown.contains("![")
        let sources = mayHaveLinks ? ChatSourceTextView.sources(in: content) : []
        let imageURLs = mayHaveImages ? Array(Set(content.runs.compactMap(\.imageURL).filter { ChatMath.formula($0) == nil })).sorted { $0.absoluteString < $1.absoluteString } : []
        let resolvedSourceName = sources.first.flatMap { sourceNames[$0] ?? ChatLinkService.shared.cachedPreview(for: $0)?.siteName }
        ChatInlineBaselineLayout(baselineBox: baselineBox) {
            ChatInlineNativeText(content: content, monospaced: monospaced, monospacedDigits: monospacedDigits, shrinkToFit: shrinkToFit, weight: weight, bullet: bullet, syntaxLanguage: syntaxLanguage, monospacedMinWidth: monospacedMinWidth, fontSize: fontSize, nonInteractive: nonInteractive, colorScheme: colorScheme, baselineBox: baselineBox, images: images, sourceName: resolvedSourceName,
                foreground: foreground.nsColor(for: colorScheme),
                background: ThemeColor.kBackgroundNeutral.nsColor(for: colorScheme),
                linkColor: Self.linkNSColor(for: colorScheme))
        }
        .modifier(ChatInlineImageLoader(imageURLs: imageURLs, images: $images))
        .modifier(ChatInlineSourceLoader(sources: sources, sourceNames: $sourceNames))
    }
}

/// One revision per completed load, including replacements at the same URL and byte count.
private struct ChatInlineImages {
    let data: [URL: Data]
    let revision: UUID?

    init(_ data: [URL: Data] = [:]) {
        self.data = data
        revision = data.isEmpty ? nil : UUID()
    }
}

private struct ChatInlineImageLoader: ViewModifier {
    let imageURLs: [URL]
    @Binding var images: ChatInlineImages

    @ViewBuilder
    func body(content: Content) -> some View {
        if imageURLs.isEmpty {
            content
        } else {
            content.task(id: imageURLs) {
                var loaded: [URL: Data] = [:]
                for url in imageURLs {
                    guard !Task.isCancelled else { return }
                    if let data = try? await ChatImageService.shared.imageData(from: url) { loaded[url] = data }
                }
                guard !Task.isCancelled else { return }
                images = ChatInlineImages(loaded)
            }
        }
    }
}

private struct ChatInlineSourceLoader: ViewModifier {
    let sources: [URL]
    @Binding var sourceNames: [URL: String]

    @ViewBuilder
    func body(content: Content) -> some View {
        if sources.isEmpty {
            content
        } else {
            content.task(id: sources) {
                guard let first = sources.first else { return }
                await withTaskGroup(of: (URL, ChatLinkService.Preview?).self) { group in
                    var pending = sources.makeIterator()
                    func enqueue(_ url: URL) {
                        group.addTask {
                            let preview = try? await ChatLinkService.shared.preview(for: url) { partial in
                                guard url == first, let site = partial.siteName, !site.isEmpty else { return }
                                Task { @MainActor in
                                    if sourceNames[first] != site { sourceNames[first] = site }
                                }
                            }
                            return (url, preview)
                        }
                    }
                    for _ in 0..<min(4, sources.count) {
                        if let url = pending.next() { enqueue(url) }
                    }
                    for await (url, metadata) in group {
                        guard !Task.isCancelled else { group.cancelAll(); return }
                        if url == first, let site = metadata?.siteName, !site.isEmpty, sourceNames[first] != site {
                            sourceNames[first] = site
                        }
                        if let next = pending.next() { enqueue(next) }
                    }
                }
            }
        }
    }
}

@MainActor
private final class ChatInlineTextMeasurer {
    static let shared = ChatInlineTextMeasurer()

    struct RenderKey: Hashable {
        let content: AttributedString
        let monospaced: Bool
        let monospacedDigits: Bool
        let weightRaw: CGFloat
        let bullet: ChatListBullet?
        let syntaxLanguage: SyntaxLanguage?
        let fontSize: CGFloat
        let isDark: Bool
        let imageRevision: UUID?
        let sourceName: String?
        let foreground: NSColor
        let background: NSColor
        let linkColor: NSColor
        var badges: [String: SentCapabilityBadge] = [:]
        var contrast: ColorSchemeContrast = .standard

        init(content: AttributedString, monospaced: Bool, monospacedDigits: Bool,
             weight: NSFont.Weight, bullet: ChatListBullet?, syntaxLanguage: SyntaxLanguage?,
             fontSize: CGFloat, isDark: Bool, imageRevision: UUID?,
             sourceName: String?, foreground: NSColor, background: NSColor, linkColor: NSColor) {
            self.content = content
            self.monospaced = monospaced
            self.monospacedDigits = monospacedDigits
            self.weightRaw = weight.rawValue
            self.bullet = bullet
            self.syntaxLanguage = syntaxLanguage
            self.fontSize = fontSize
            self.isDark = isDark
            self.imageRevision = imageRevision
            self.sourceName = sourceName
            self.foreground = foreground
            self.background = background
            self.linkColor = linkColor
        }
    }

    final class Entry {
        let attributedString: NSAttributedString
        let hasSources: Bool
        var naturalWidth: CGFloat?
        var monospacedWidth: CGFloat?
        var cachedMeasurements: [(width: CGFloat, height: CGFloat, firstBaseline: CGFloat)] = []
        var cachedFirstBaseline: CGFloat = ceil(NSFont.systemFont(ofSize: 14).ascender)

        init(attributedString: NSAttributedString, hasSources: Bool) {
            self.attributedString = attributedString
            self.hasSources = hasSources
        }
    }

    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    private weak var loadedEntry: Entry?
    private let cache = ChatRenderCache<RenderKey, Entry>(limit: 512)

    private init() {
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
    }

    func entry(for key: RenderKey, build: () -> (NSAttributedString, Bool)) -> Entry {
        if let hit = cache[key] { return hit }
        let (attributed, hasSources) = build()
        let created = Entry(attributedString: attributed, hasSources: hasSources)
        cache[key] = created
        return created
    }

    private func loadIfNeeded(_ entry: Entry) {
        if loadedEntry === entry { return }
        storage.setAttributedString(entry.attributedString)
        loadedEntry = entry
    }

    func naturalWidth(for entry: Entry) -> CGFloat {
        if let width = entry.naturalWidth { return width }
        loadIfNeeded(entry)
        container.containerSize = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let width = ceil(manager.usedRect(for: container).width) + 2
        entry.naturalWidth = width
        return width
    }

    func monospacedWidth(for entry: Entry, minWidth: CGFloat = 200, fontSize: CGFloat = 13.5) -> CGFloat {
        if let width = entry.monospacedWidth { return max(minWidth, width) }
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let width = (entry.attributedString.string.components(separatedBy: "\n").map {
            ceil(($0 as NSString).size(withAttributes: [.font: font]).width)
        }.max() ?? 0) + 2
        entry.monospacedWidth = width
        return max(minWidth, width)
    }

    func height(for entry: Entry, width: CGFloat) -> CGFloat {
        if let hit = entry.cachedMeasurements.first(where: { abs($0.width - width) < 0.01 }) {
            entry.cachedFirstBaseline = hit.firstBaseline
            return hit.height
        }
        loadIfNeeded(entry)
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let usedHeight = manager.usedRect(for: container).height
        var opticalBottom: CGFloat = 1.5
        if manager.numberOfGlyphs > 0 {
            let lastLine = manager.lineFragmentRect(forGlyphAt: manager.numberOfGlyphs - 1, effectiveRange: nil)
            // Tall inline attachments (e.g. 24 pt source badges) already fill the line vertically.
            if lastLine.height >= 21.5 { opticalBottom = 0 }
        }
        let h = usedHeight > 0 ? max(ceil(usedHeight), round(usedHeight + opticalBottom)) : 0
        var baseline = ceil(NSFont.systemFont(ofSize: 14).ascender)
        if manager.numberOfGlyphs > 0 {
            let lineRect = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let location = manager.location(forGlyphAt: 0)
            baseline = lineRect.minY + location.y
            let charIndex = manager.characterIndexForGlyph(at: 0)
            if charIndex < storage.length,
               let attachment = storage.attribute(.attachment, at: charIndex, effectiveRange: nil) as? NSTextAttachment {
                if let cell = attachment.attachmentCell {
                    baseline += cell.cellBaselineOffset().y
                } else {
                    baseline += attachment.bounds.origin.y
                }
            }
        }
        if entry.cachedMeasurements.count >= 8 { entry.cachedMeasurements.removeFirst() }
        entry.cachedMeasurements.append((width: width, height: h, firstBaseline: baseline))
        entry.cachedFirstBaseline = baseline
        return h
    }

    func purge() {
        cache.removeAll()
        loadedEntry = nil
        storage.setAttributedString(NSAttributedString())
    }
}

private struct ChatInlineNativeText: NSViewRepresentable {
    let content: AttributedString
    var monospaced = false
    var monospacedDigits = false
    var shrinkToFit = false
    var weight: NSFont.Weight = .regular
    var bullet: ChatListBullet? = nil
    var syntaxLanguage: SyntaxLanguage? = nil
    var monospacedMinWidth: CGFloat = 200
    var fontSize: CGFloat = 14
    var nonInteractive = false
    let colorScheme: ColorScheme
    let baselineBox: ChatInlineBaselineBox
    @Environment(\.sentCapabilities) private var badges
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.chatQuoteAction) private var quoteAction
    @Environment(\.chatCopyFeedbackAction) private var copyFeedbackAction
    @Environment(\.chatBubbleContextActions) private var bubbleContextActions
    @Environment(\.chatSelectionGroup) private var selectionGroup
    @Environment(\.chatMarkdownEphemeralStreaming) private var isEphemeralStreaming
    let images: ChatInlineImages
    let sourceName: String?
    let foreground: NSColor
    let background: NSColor
    let linkColor: NSColor

    private var typography: MarkdownTextStyle { MarkdownTextStyle(fontSize: fontSize) }
    private var monospacedFontSize: CGFloat { typography.codeSize }

    @MainActor
    final class Measurement {
        var lastRenderKey: ChatInlineTextMeasurer.RenderKey?
        var entry: ChatInlineTextMeasurer.Entry?

        private struct StreamingCodeCache {
            let language: SyntaxLanguage
            let isDark: Bool
            let fontSize: CGFloat
            let foreground: NSColor
            var completedPrefix: String
            var completedStyled: NSAttributedString
        }
        private var streamingCodeCache: StreamingCodeCache?

        private static func hasMultilineDelimiter(_ text: String) -> Bool {
            text.contains("/*") || text.contains("*/") || text.contains("\"\"\"") || text.contains("'''") || text.contains("`")
        }

        /// Incrementally highlights growing streaming code blocks by reusing already-highlighted
        /// completed lines, avoiding O(N^2) full-block re-lexing on every 30fps streaming frame.
        func highlightStreamingCode(
            _ raw: String,
            language: SyntaxLanguage,
            font: NSFont,
            foreground: NSColor,
            paragraph: NSParagraphStyle,
            scheme: ColorScheme
        ) -> NSAttributedString {
            let isDark = scheme == .dark
            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: foreground,
                .paragraphStyle: paragraph
            ]
            if let cached = streamingCodeCache,
               cached.language == language,
               cached.isDark == isDark,
               cached.fontSize == font.pointSize,
               cached.foreground == foreground,
               !cached.completedPrefix.isEmpty,
               raw.hasPrefix(cached.completedPrefix) {
                let tail = String(raw.dropFirst(cached.completedPrefix.count))
                if !Self.hasMultilineDelimiter(tail) {
                    let combined = NSMutableAttributedString(attributedString: cached.completedStyled)
                    let tailStyled = NSMutableAttributedString(string: tail, attributes: baseAttrs)
                    if !tail.isEmpty {
                        MarkdownTextStyle.highlight(tail, as: language, in: tailStyled, scheme: scheme)
                        combined.append(tailStyled)
                    }
                    if let lastNewline = tail.lastIndex(of: "\n") {
                        let newCompletedLen = tail.distance(from: tail.startIndex, to: tail.index(after: lastNewline))
                        let completedTail = String(tail.prefix(newCompletedLen))
                        let nextPrefix = cached.completedPrefix + completedTail
                        let nextPrefixUTF16 = (nextPrefix as NSString).length
                        if nextPrefixUTF16 <= combined.length {
                            streamingCodeCache?.completedPrefix = nextPrefix
                            streamingCodeCache?.completedStyled = combined.attributedSubstring(
                                from: NSRange(location: 0, length: nextPrefixUTF16)
                            )
                        }
                    }
                    return combined
                }
            }

            let full = NSMutableAttributedString(string: raw, attributes: baseAttrs)
            MarkdownTextStyle.highlight(raw, as: language, in: full, scheme: scheme)
            if !Self.hasMultilineDelimiter(raw), let lastNewline = raw.lastIndex(of: "\n") {
                let prefix = String(raw[...lastNewline])
                let prefixUTF16 = (prefix as NSString).length
                if prefixUTF16 <= full.length {
                    streamingCodeCache = StreamingCodeCache(
                        language: language,
                        isDark: isDark,
                        fontSize: font.pointSize,
                        foreground: foreground,
                        completedPrefix: prefix,
                        completedStyled: full.attributedSubstring(from: NSRange(location: 0, length: prefixUTF16))
                    )
                }
            } else {
                streamingCodeCache = nil
            }
            return full
        }

        func clearStreamingCodeCache() {
            streamingCodeCache = nil
        }

        var naturalWidth: CGFloat {
            guard let entry else { return 2 }
            return ChatInlineTextMeasurer.shared.naturalWidth(for: entry)
        }

        func monospacedWidth(minWidth: CGFloat, fontSize: CGFloat) -> CGFloat {
            guard let entry else { return minWidth }
            return ChatInlineTextMeasurer.shared.monospacedWidth(for: entry, minWidth: minWidth, fontSize: fontSize)
        }

        func height(for width: CGFloat) -> CGFloat {
            guard let entry else { return 0 }
            return ChatInlineTextMeasurer.shared.height(for: entry, width: width)
        }

        var firstBaseline: CGFloat {
            entry?.cachedFirstBaseline ?? ceil(NSFont.systemFont(ofSize: 14).ascender)
        }
    }

    func makeCoordinator() -> Measurement { Measurement() }

@MainActor
private final class ChatSourceTextViewPool {
    static let shared = ChatSourceTextViewPool()
    private static let maxPoolSize = 96
    private var available: [ChatSourceTextView] = []

    func dequeue() -> ChatSourceTextView {
        if let reused = available.popLast() {
            return reused
        }
        let storage = NSTextStorage()
        let manager = ChatInlineLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        // SwiftUI supplies the paragraph width in sizeThatFits; avoid stale AppKit widths on resize.
        container.widthTracksTextView = false
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let view = ChatSourceTextView(frame: .zero, textContainer: container)
        view.delegate = view
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isHorizontallyResizable = false
        // Height is owned by SwiftUI sizeThatFits (including optical bottom padding);
        // allowing AppKit auto-resizing shrinks the view back to usedRect height and
        // anchors it to the bottom of the non-flipped AppKitPlatformViewHost.
        view.isVerticallyResizable = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func recycle(_ view: NSTextView) {
        guard let sourceView = view as? ChatSourceTextView else { return }
        sourceView.textStorage?.setAttributedString(NSAttributedString())
        sourceView.hasSourceBadges = false
        sourceView.quoteAction = nil
        sourceView.copyFeedbackAction = nil
        sourceView.contextActions = nil
        sourceView.selectionGroup = nil
        sourceView.isSelectable = true
        sourceView.setSelectedRange(NSRange(location: 0, length: 0))
        sourceView.frame = .zero
        sourceView.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        guard available.count < Self.maxPoolSize else { return }
        available.append(sourceView)
    }

    func purge() {
        available.removeAll()
    }
}

    static func purgeViewPool() {
        ChatSourceTextViewPool.shared.purge()
    }

    func makeNSView(context: Context) -> NSTextView {
        ChatSourceTextViewPool.shared.dequeue()
    }

    static func dismantleNSView(_ nsView: NSTextView, coordinator: Measurement) {
        coordinator.lastRenderKey = nil
        coordinator.entry = nil
        ChatSourceTextViewPool.shared.recycle(nsView)
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        view.isSelectable = !nonInteractive
        if let selectable = view as? ChatSelectableTextView {
            if nonInteractive {
                selectable.quoteAction = nil
                selectable.copyFeedbackAction = nil
                selectable.contextActions = nil
                selectable.selectionGroup = nil
            } else {
                selectable.quoteAction = quoteAction
                selectable.copyFeedbackAction = copyFeedbackAction
                selectable.contextActions = bubbleContextActions
                selectable.selectionGroup = selectionGroup
                selectionGroup?.register(selectable)
                selectable.selectedTextAttributes = ChatTextSelection.attributes(for: colorScheme)
            }
        }
        // Keep link cursors on individual runs (pointingHand for direct links, arrow for source badges);
        // putting .cursor in linkTextAttributes overrides .cursor on source badge attachments.
        view.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        var renderKey = ChatInlineTextMeasurer.RenderKey(
            content: content, monospaced: monospaced, monospacedDigits: monospacedDigits,
            weight: weight, bullet: bullet, syntaxLanguage: syntaxLanguage,
            fontSize: fontSize, isDark: colorScheme == .dark, imageRevision: images.revision, sourceName: sourceName,
            foreground: foreground, background: background, linkColor: linkColor
        )
        if !badges.isEmpty {
            renderKey.badges = badges
            renderKey.contrast = contrast
        }
        guard context.coordinator.lastRenderKey != renderKey else { return }
        context.coordinator.lastRenderKey = renderKey

        let buildAttributed: () -> (NSAttributedString, Bool) = {
            let result = NSMutableAttributedString()
            let paragraph = typography.paragraph(monospaced: monospaced)
            var hasSources = false
            if monospaced, let syntaxLanguage {
                let raw = String(content.characters)
                let font = NSFont.monospacedSystemFont(ofSize: monospacedFontSize, weight: .regular)
                if isEphemeralStreaming {
                    result.append(context.coordinator.highlightStreamingCode(
                        raw,
                        language: syntaxLanguage,
                        font: font,
                        foreground: foreground,
                        paragraph: paragraph,
                        scheme: colorScheme
                    ))
                } else {
                    context.coordinator.clearStreamingCodeCache()
                    let styled = NSMutableAttributedString(string: raw, attributes: [
                        .font: font,
                        .foregroundColor: foreground,
                        .paragraphStyle: paragraph
                    ])
                    MarkdownTextStyle.highlight(raw, as: syntaxLanguage, in: styled, scheme: colorScheme)
                    result.append(styled)
                }
            } else if let bullet {
                let attachment = ChatMarkdownCache.shared.bulletAttachment(for: bullet, color: foreground)
                let fragment = NSMutableAttributedString(attachment: attachment)
                fragment.addAttributes([
                    .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
                    .paragraphStyle: paragraph,
                    .chatMonochromeAttachment: true,
                    .chatSelectionText: bullet.selectionText
                ], range: NSRange(location: 0, length: fragment.length))
                result.append(fragment)
            } else {
                let runs = Array(content.runs)
                let tokens = ChatCitationStripper.runs(in: content)
                let layout = ChatCitationStripper.layout(for: tokens)
                var runTexts = layout.runTexts
                var skippedCitations = layout.skippedRuns
                ChatCitationStripper.removeWrappers(tokens, texts: &runTexts, skipped: &skippedCitations)
                let sources = ChatSourceTextView.sources(runs: runs, skippedRuns: layout.skippedRuns)
                while !sources.isEmpty, let lastVisible = runs.indices.last(where: { !skippedCitations[$0] }),
                      runs[lastVisible].link == nil, runs[lastVisible].imageURL == nil {
                    let trimmed = ChatCitationStripper.trimTrailingHorizontalSpace(runTexts[lastVisible])
                    runTexts[lastVisible] = trimmed
                    if trimmed.isEmpty {
                        skippedCitations[lastVisible] = true
                    } else {
                        break
                    }
                }
                for (runIndex, run) in runs.enumerated() {
                    let style = ChatInlineRun(run)
                    var font = monospaced ? NSFont.monospacedSystemFont(ofSize: monospacedFontSize, weight: .regular)
                        : monospacedDigits ? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
                        : NSFont.systemFont(ofSize: fontSize, weight: weight)
                    if style.stronglyEmphasized { font = NSFont.systemFont(ofSize: fontSize, weight: .bold) }
                    if style.emphasized { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                    var attributes: [NSAttributedString.Key: Any] = [
                        .font: font, .foregroundColor: foreground, .paragraphStyle: paragraph
                    ]
                    // Citation links collapse into the trailing source badge; all other links remain directly clickable in prose.
                    if skippedCitations[runIndex] { continue }
                    if run.imageURL == nil, let link = run.link, ChatSourceTextView.isDirectOpenableLink(link) {
                        attributes[.link] = link
                        attributes[.foregroundColor] = linkColor
                        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                        attributes[.cursor] = NSCursor.pointingHand
                    }
                    if style.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    if let url = run.imageURL {
                        if let formula = style.formula {
                            if let rendered = ChatInlineRun.render(formula, color: foreground, fontSize: fontSize) {
                                let attachment = NSTextAttachment()
                                attachment.image = rendered.image
                                attachment.bounds = NSRect(x: 0, y: -rendered.descent,
                                    width: rendered.image.size.width, height: rendered.image.size.height)
                                let fragment = NSMutableAttributedString(attachment: attachment)
                                fragment.addAttributes([.chatSelectionText: formula.source, .chatMonochromeAttachment: true],
                                                       range: NSRange(location: 0, length: fragment.length))
                                result.append(fragment)
                            } else {
                                result.append(NSAttributedString(string: formula.source, attributes: attributes))
                            }
                            continue
                        }
                        let image = images.data[url].flatMap(NSImage.init(data:)) ?? MingCute.image("photo")
                        let attachment = NSTextAttachment()
                        attachment.image = image
                        attachment.bounds = NSRect(x: 0, y: -2, width: min(120, fontSize * image.size.width / max(1, image.size.height)), height: fontSize)
                        let fragment = NSMutableAttributedString(attachment: attachment)
                        attributes[.chatSelectionText] = runTexts[runIndex]
                        fragment.addAttributes(attributes, range: NSRange(location: 0, length: fragment.length))
                        result.append(fragment)
                    } else {
                        var text = runTexts[runIndex]
                        if style.code {
                            text = " " + text + " "
                            attributes[.font] = typography.inlineCodeFont
                            attributes[.chatInlineCode] = background
                        }
                        result.append(NSAttributedString(string: text, attributes: attributes))
                    }
                }
                if let first = sources.first {
                    hasSources = true
                    if result.length > 0 {
                        result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: fontSize)]))
                    }
                    let name = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let attachment = ChatSourceTextView.badgeAttachment(
                        name: name.flatMap { $0.isEmpty ? nil : $0 } ?? ChatSourceTextView.domain(first),
                        count: sources.count, foreground: foreground, background: background)
                    let fragment = NSMutableAttributedString(attachment: attachment)
                    fragment.addAttributes([.link: first, .chatSources: sources, .cursor: NSCursor.arrow], range: NSRange(location: 0, length: fragment.length))
                    result.append(fragment)
                }
            }
            for (marker, badge) in badges {
                let range = (result.string as NSString).range(of: marker)
                guard range.location != NSNotFound else { continue }
                result.replaceCharacters(in: range, with: badge.fragment(scheme: colorScheme, contrast: contrast, paragraph: paragraph))
            }
            return (result, hasSources)
        }
        let entry: ChatInlineTextMeasurer.Entry
        if isEphemeralStreaming {
            let built = buildAttributed()
            entry = ChatInlineTextMeasurer.Entry(attributedString: built.0, hasSources: built.1)
        } else {
            entry = ChatInlineTextMeasurer.shared.entry(for: renderKey, build: buildAttributed)
        }
        context.coordinator.entry = entry
        if let sourceView = view as? ChatSourceTextView {
            sourceView.hasSourceBadges = entry.hasSources
        }
        if view.textStorage?.isEqual(to: entry.attributedString) != true {
            view.textStorage?.setAttributedString(entry.attributedString)
        }
        // Replacing the attributed string on a theme change clears temporary attributes.
        (view as? ChatSelectableTextView)?.applySelectionForeground()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        // SwiftUI probes minimum and maximum widths before choosing the actual paragraph width.
        // Falling back to NSTextView for the zero-width probe makes its current width a hard minimum.
        if proposal.width == 0 { return .zero }
        if !shrinkToFit, let width = proposal.width, !width.isFinite {
            return CGSize(width: 100_000, height: 0)
        }
        let proposedWidth: CGFloat?
        if monospaced {
            proposedWidth = context.coordinator.monospacedWidth(minWidth: monospacedMinWidth, fontSize: monospacedFontSize)
        } else if shrinkToFit {
            // Never measure natural width with the live NSTextView's layout manager:
            // AppKit can retain its rendered line width and add the 2 pt inset again
            // on every hover update. Measure immutable content in an independent stack.
            let natural = context.coordinator.naturalWidth
            proposedWidth = min(proposal.width ?? natural, natural)
        } else { proposedWidth = proposal.width }
        guard let width = proposedWidth, width > 0 else { return nil }
        let height = context.coordinator.height(for: width)
        baselineBox.firstBaseline = context.coordinator.firstBaseline
        return CGSize(width: width, height: height)
    }
}

enum ChatMarkdownSurface: Equatable {
    case solid
    case glass
}

private struct ChatMarkdownSurfaceKey: EnvironmentKey {
    static let defaultValue: ChatMarkdownSurface = .solid
}

private struct ChatMarkdownInBubbleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var chatMarkdownSurface: ChatMarkdownSurface {
        get { self[ChatMarkdownSurfaceKey.self] }
        set { self[ChatMarkdownSurfaceKey.self] = newValue }
    }

    var chatMarkdownInBubble: Bool {
        get { self[ChatMarkdownInBubbleKey.self] }
        set { self[ChatMarkdownInBubbleKey.self] = newValue }
    }
}

private enum ChatSyntaxPalette {
    private static let light: [SyntaxHighlight.Kind: NSColor] = [
        .comment: hex(0x5D6C79),
        .string: hex(0x1F7A35),
        .number: hex(0x1C00CF),
        .keyword: hex(0x9B2393),
        .literal: hex(0x9B2393),
        .type: hex(0x0B4F79),
        .function: hex(0x6C36A9),
        .attribute: hex(0x815F03),
        .property: hex(0x0F68A0),
        .tag: hex(0x9B2393),
        .inserted: hex(0x1F7A35),
        .deleted: hex(0xB3261E),
        .meta: hex(0x6C36A9)
    ]

    private static let dark: [SyntaxHighlight.Kind: NSColor] = [
        .comment: hex(0x7F8C98),
        .string: hex(0x81D88F),
        .number: hex(0xD0BF69),
        .keyword: hex(0xFC5FA3),
        .literal: hex(0xFC5FA3),
        .type: hex(0x5DD8FF),
        .function: hex(0xB281EB),
        .attribute: hex(0xFD8F3F),
        .property: hex(0x78C2E8),
        .tag: hex(0xFC5FA3),
        .inserted: hex(0x67D17E),
        .deleted: hex(0xFF7B72),
        .meta: hex(0xB281EB)
    ]

    static func color(for kind: SyntaxHighlight.Kind, isDark: Bool) -> NSColor {
        (isDark ? dark : light)[kind] ?? (isDark ? .white : .black)
    }

    private static func hex(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Lays out a code block header (leading language label, trailing copy button) above the code body
/// while shrinking to the wider of the header or code width when inside a standalone chat bubble.
private struct ChatCodeBlockLayout: Layout {
    var headerSpacing: CGFloat = 10
    var minHeaderGap: CGFloat = 24
    var fillsProposedWidth: Bool = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let leadingSize = subviews[0].sizeThatFits(.unspecified)
        let trailingSize = subviews[1].sizeThatFits(.unspecified)
        let headerMinWidth = leadingSize.width + minHeaderGap + trailingSize.width
        let maxWidth = proposal.width ?? .infinity
        let bodySize = subviews[2].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        let contentWidth = max(headerMinWidth, bodySize.width)
        let finalWidth: CGFloat
        if fillsProposedWidth, maxWidth.isFinite {
            finalWidth = maxWidth
        } else {
            finalWidth = min(maxWidth, contentWidth)
        }
        let headerHeight = max(leadingSize.height, trailingSize.height)
        return CGSize(width: finalWidth, height: headerHeight + headerSpacing + bodySize.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let leadingSize = subviews[0].sizeThatFits(.unspecified)
        let trailingSize = subviews[1].sizeThatFits(.unspecified)
        let headerHeight = max(leadingSize.height, trailingSize.height)
        let bodySize = subviews[2].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + (headerHeight - leadingSize.height) / 2),
            anchor: .topLeading,
            proposal: ProposedViewSize(leadingSize)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - trailingSize.width, y: bounds.minY + (headerHeight - trailingSize.height) / 2),
            anchor: .topLeading,
            proposal: ProposedViewSize(trailingSize)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + headerHeight + headerSpacing),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bodySize.height)
        )
    }
}

private struct ChatCodeBlock: View {
    let configuration: CodeBlockConfiguration
    var standaloneInBubble = false
    var compactQuote = false
    var isStreaming = false
    @State private var copied = false
    @State private var copiedPNG = false
    @State private var showingMermaidSource = false
    @State private var hoveredAction: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.chatMarkdownSurface) private var surface

    private var codeContent: String {
        var text = configuration.content
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    private var isMermaidFence: Bool {
        configuration.language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "mermaid"
    }

    private var parsedMermaid: MermaidDiagram? {
        guard !compactQuote, !isStreaming, isMermaidFence else { return nil }
        return MermaidDiagram.parse(codeContent)
    }

    private var syntaxLanguage: SyntaxLanguage? {
        configuration.language.flatMap(SyntaxLanguage.init(fenceLanguage:))
    }

    private var languageLabel: String {
        if isMermaidFence { return "Mermaid" }
        if let syntaxLanguage { return syntaxLanguage.displayName }
        if let raw = configuration.language?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        return NSLocalizedString("代码", comment: "Code block language fallback")
    }

    private var useTranslucentSurface: Bool {
        surface == .glass && !reduceTransparency && contrast != .increased
    }

    private var backgroundFill: Color {
        useTranslucentSurface
            ? ThemeColor.kBackgroundNeutral.color(for: scheme)
            : SolidWindowPalette.chatCodeBlock(scheme)
    }

    private var borderColor: Color {
        useTranslucentSurface
            ? ThemeColor.kBorder.color(for: scheme)
            : SolidWindowPalette.cardBorder(scheme, contrast: contrast)
    }

    @ViewBuilder
    private func headerIconButton(
        id: String,
        helpText: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        let hovered = hoveredAction == id
        Button(action: action) {
            icon()
                .frame(width: 16, height: 16)
                .padding(4)
                .foregroundStyle(hovered ? ThemeColor.kText : ThemeColor("iconSubtlest"))
                .background {
                    if hovered {
                        Circle().fill(ThemeColor.kInteractionHover)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .onHover { inside in
            if inside { hoveredAction = id } else if hoveredAction == id { hoveredAction = nil }
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private var mermaidModeToggle: some View {
        let trackShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        return HStack(spacing: 2) {
            modeSegmentButton(
                title: CaptureMermaidCopy.diagramTab,
                active: !showingMermaidSource,
                shape: thumbShape
            ) { showingMermaidSource = false }
            modeSegmentButton(
                title: CaptureMermaidCopy.sourceTab,
                active: showingMermaidSource,
                shape: thumbShape
            ) { showingMermaidSource = true }
        }
        .padding(2)
        .background(trackShape.fill(SolidWindowPalette.segmentedTrackBackground(scheme)))
        .overlay {
            trackShape.strokeBorder(SolidWindowPalette.segmentedTrackBorder(scheme, contrast: contrast), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func modeSegmentButton(
        title: String,
        active: Bool,
        shape: RoundedRectangle,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(active ? ThemeColor.kText : ThemeColor.kTextSubtle)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background {
                    if active {
                        shape.fill(SolidWindowPalette.segmentedThumbBackground(scheme))
                            .overlay {
                                shape.strokeBorder(SolidWindowPalette.segmentedThumbBorder(scheme, contrast: contrast), lineWidth: 0.5)
                            }
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.pressless)
    }

    var body: some View {
        if compactQuote {
            let compactBlock = VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                    Text(languageLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
                ChatMarkdownTable(nonInteractive: true) {
                    ChatInlineText(
                        markdown: codeContent,
                        literal: true,
                        monospaced: true,
                        syntaxLanguage: syntaxLanguage,
                        monospacedMinWidth: 0,
                        fontSize: 12.5,
                        nonInteractive: true
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if standaloneInBubble {
                compactBlock
            } else {
                compactBlock
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(backgroundFill.opacity(0.65))
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(borderColor.opacity(0.6), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            }
        } else {
        let mermaid = parsedMermaid
        let showingDiagram = mermaid != nil && !showingMermaidSource

        let block = ChatCodeBlockLayout(
            headerSpacing: 10,
            minHeaderGap: 24,
            fillsProposedWidth: !standaloneInBubble || showingDiagram
        ) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                Text(languageLabel)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                if let mermaid {
                    mermaidModeToggle
                    if !showingMermaidSource {
                        headerIconButton(
                            id: "mermaid-copy-png",
                            helpText: copiedPNG ? CaptureMermaidCopy.copiedPNG : CaptureMermaidCopy.copyPNG,
                            action: {
                                copiedPNG = ChatMermaidActions.copyPNG(diagram: mermaid, scheme: scheme, contrast: contrast)
                            }
                        ) {
                            if copiedPNG { Image(mingCute: "checkmark", size: 14) }
                            else { Image("ChatCopy").resizable().scaledToFit().frame(width: 14, height: 14) }
                        }
                        headerIconButton(
                            id: "mermaid-export-png",
                            helpText: CaptureMermaidCopy.exportPNG,
                            action: {
                                ChatMermaidActions.exportPNG(diagram: mermaid, scheme: scheme, contrast: contrast)
                            }
                        ) {
                            Image(mingCute: "arrow.down.to.line", size: 14)
                        }
                        headerIconButton(
                            id: "mermaid-zoom",
                            helpText: CaptureMermaidCopy.zoomPreview,
                            action: {
                                ChatMermaidActions.zoomInPreview(diagram: mermaid, scheme: scheme, contrast: contrast)
                            }
                        ) {
                            Image(mingCute: "arrow.up.left.and.arrow.down.right", size: 14)
                        }
                    }
                }
                if !showingDiagram {
                    headerIconButton(
                        id: "code-copy",
                        helpText: copied ? L10n.text("已复制代码") : L10n.text("复制代码"),
                        action: {
                            copied = MessageClipboard.copy(codeContent)
                        }
                    ) {
                        if copied { Image(mingCute: "checkmark", size: 14) }
                        else { Image("ChatCopy").resizable().scaledToFit().frame(width: 14, height: 14) }
                    }
                }
            }
            if let mermaid, !showingMermaidSource {
                ChatMermaidCanvasView(
                    diagram: mermaid,
                    onCopyPNG: {
                        copiedPNG = ChatMermaidActions.copyPNG(diagram: mermaid, scheme: scheme, contrast: contrast)
                    },
                    onExportPNG: {
                        ChatMermaidActions.exportPNG(diagram: mermaid, scheme: scheme, contrast: contrast)
                    },
                    onZoomPreview: {
                        ChatMermaidActions.zoomInPreview(diagram: mermaid, scheme: scheme, contrast: contrast)
                    },
                    onToggleSource: {
                        showingMermaidSource = true
                    }
                )
            } else {
                ChatMarkdownTable {
                    ChatInlineText(
                        markdown: codeContent,
                        literal: true,
                        monospaced: true,
                        syntaxLanguage: syntaxLanguage,
                        monospacedMinWidth: standaloneInBubble ? 0 : 200
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: copied) {
            guard copied else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
                copied = false
            } catch {}
        }
        .task(id: copiedPNG) {
            guard copiedPNG else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
                copiedPNG = false
            } catch {}
        }

        if standaloneInBubble {
            block
        } else {
            block
                .padding(.horizontal, MarkdownTextStyle.blockInset)
                .padding(.vertical, MarkdownTextStyle.blockVerticalInset)
                .background(backgroundFill)
                .clipShape(.rect(cornerRadius: MarkdownTextStyle.blockRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: MarkdownTextStyle.blockRadius)
                        .strokeBorder(borderColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
        }
        }
    }
}

struct ChatImageProvider: ImageProvider {
    var fileDirectory: URL? = nil
    var compactQuote: Bool = false
    var foreground: ThemeColor = ThemeColor("text")

    var snapshot: ChatGallerySnapshot? = nil
    var snapshotTextColor: Color = .primary

    @ViewBuilder func makeImage(url: URL?) -> some View {
        if let fileDirectory { PreviewMarkdownBlockImage(url: url, directory: fileDirectory) }
        else if let formula = ChatMath.formula(url) {
            if snapshot != nil {
                ChatSnapshotMath(formula: formula, fallbackColor: snapshotTextColor)
            } else {
                ChatMathBlock(
                    formula: formula,
                    fontSize: compactQuote ? (formula.display ? 15 : 12.5) : nil,
                    foreground: foreground,
                    scrollable: !compactQuote
                )
            }
        } else if let snapshot {
            snapshot.singleImage(url, maxHeight: 320, cornerRadius: 10, placeholderHeight: 140)
        } else if let url { ChatImageGallery(images: [ChatGalleryImage(url: url, label: "")]) }
    }
}

struct ChatInlineImageProvider: InlineImageProvider {
    let color: NSColor
    var fileDirectory: URL? = nil
    var fontSize: CGFloat = 14

    var preloaded: [URL: CGImage]? = nil

    func image(with url: URL, label: String) async throws -> Image {
        if let fileDirectory {
            guard let image = await PreviewFile.loadMarkdownImage(at: url, in: fileDirectory, maxPixelSize: 56) else {
                if Task.isCancelled { throw CancellationError() }
                return Image(mingCute: "photo")
            }
            let height: CGFloat = fontSize
            return Image(nsImage: NSImage(cgImage: image, size: NSSize(
                width: height * CGFloat(image.width) / CGFloat(max(1, image.height)), height: height)))
        }
        if let formula = ChatMath.formula(url) {
            return await MainActor.run {
                if let rendered = ChatInlineRun.render(formula, color: color, fontSize: fontSize) { return Image(nsImage: rendered.image) }
                return Image(nsImage: ChatMathRenderer.sourceImage(formula.source, color: color))
            }
        }
        if let preloaded {
            let image: CGImage
            if let cached = preloaded[url] {
                image = cached
            } else {
                let data = try await ChatImageService.shared.imageData(from: url)
                guard let decoded = ChatShareCardRenderer.decodeCGImage(from: data) else {
                    throw URLError(.cannotDecodeContentData)
                }
                image = decoded
            }
            return await MainActor.run { Image(nsImage: ChatInlineRun.image(image, height: fontSize)) }
        }
        do {
            let data = try await ChatImageService.shared.imageData(from: url)
            guard let image = NSImage(data: data) else { throw URLError(.cannotDecodeContentData) }
            // Inline images stay within the text line; standalone images use the full block.
            image.size = NSSize(width: fontSize * image.size.width / max(1, image.size.height), height: fontSize)
            return Image(nsImage: image)
        } catch {
            if Task.isCancelled { throw error }
            return Image(mingCute: "photo")
        }
    }
}

#Preview(NSLocalizedString("Markdown 回复", comment: "")) {
    ChatMarkdownView(text: """
    你好！我是 **Asky**，你的 macOS 个人助理。

    比如：
    - 查看或新建日程、提醒事项
    - 查找联系人、准备短信草稿
    - 搜索或新建备忘录
    - 运行快捷指令

    ## 更多格式
    1. **粗体**、*斜体*、`行内代码`
    2. [链接](https://example.com)
       - 嵌套列表

    > 引用内容

    ```swift
    let greeting = "你好"
    ```

    | 功能 | 状态 |
    | --- | --- |
    | Markdown | 支持 |
    """)
    .padding(24)
    .frame(width: 640)
}
