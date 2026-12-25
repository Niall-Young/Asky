import Foundation

enum ComposerLinkKind: Equatable, Sendable {
    /// A bare `http://` or `https://` URL.
    case bareURL
    /// A Markdown inline link `[label](url)` with UTF-16 subranges for label and URL.
    case markdown(labelRange: NSRange, urlRange: NSRange)
}

struct ComposerLinkMatch: Equatable, Sendable {
    /// Full UTF-16 range of the matched link token (bare URL or `[label](...)`).
    let range: NSRange
    let kind: ComposerLinkKind
}

/// Pure UTF-16 link parser for `ComposerTextEditor`.
/// Recognizes bare `http://` / `https://` URLs and Markdown inline links `[label](url)`
/// while skipping fenced code blocks, inline code spans, and Markdown image syntax `![alt](url)`.
enum ComposerLinkParsing {
    static func parseLinks(in text: String, lines: [ComposerParsedLine]? = nil) -> [ComposerLinkMatch] {
        guard !text.isEmpty else { return [] }
        let parsedLines = lines ?? ComposerListEditing.parseDocumentLines(in: text)
        let nsText = text as NSString
        var matches: [ComposerLinkMatch] = []

        for line in parsedLines where !line.inCodeFence && line.contentRange.length > 0 {
            let lineEnd = NSMaxRange(line.contentRange)
            let scanStart = min(line.list?.contentStartLocation ?? line.contentRange.location, lineEnd)
            guard scanStart < lineEnd else { continue }
            scanLine(in: nsText, start: scanStart, end: lineEnd, into: &matches)
        }
        return matches
    }

    private struct LineMemo {
        var failedBackticks = Set<Int>()
        var bracketMatches: [Int: Int]?
        var lastCloseParen: Int?

        mutating func closingBracket(for openBracket: Int, in text: NSString, lineStart: Int, lineEnd: Int) -> Int? {
            if bracketMatches == nil {
                var table: [Int: Int] = [:]
                var stack: [Int] = []
                var j = lineStart
                while j < lineEnd {
                    let ch = text.character(at: j)
                    if ch == 0x5C, j + 1 < lineEnd { // backslash escape
                        j += 2
                        continue
                    }
                    if ch == 0x60 { // inline code span
                        let tickCount = ComposerLinkParsing.countRepeating(0x60, in: text, from: j, end: lineEnd)
                        if let closingEnd = findClosingBackticks(in: text, from: j + tickCount, end: lineEnd, count: tickCount) {
                            j = closingEnd
                        } else {
                            j += tickCount
                        }
                        continue
                    }
                    if ch == 0x5B { // [
                        stack.append(j)
                    } else if ch == 0x5D { // ]
                        if let open = stack.popLast() {
                            table[open] = j
                        }
                    }
                    j += 1
                }
                bracketMatches = table
            }
            return bracketMatches?[openBracket]
        }

        mutating func findClosingBackticks(in text: NSString, from start: Int, end: Int, count: Int) -> Int? {
            if failedBackticks.contains(count) { return nil }
            if let hit = ComposerLinkParsing.findClosingBackticks(in: text, from: start, end: end, count: count) {
                return hit
            }
            failedBackticks.insert(count)
            return nil
        }

        mutating func hasCloseParen(after index: Int, in text: NSString, lineStart: Int, lineEnd: Int) -> Bool {
            if lastCloseParen == nil {
                var last = -1
                var j = lineEnd - 1
                while j >= lineStart {
                    if text.character(at: j) == 0x29 {
                        last = j
                        break
                    }
                    j -= 1
                }
                lastCloseParen = last
            }
            return (lastCloseParen ?? -1) > index
        }
    }

    private static func scanLine(
        in text: NSString,
        start: Int,
        end: Int,
        into matches: inout [ComposerLinkMatch]
    ) {
        var memo = LineMemo()
        var i = start
        while i < end {
            let unit = text.character(at: i)

            // 1. Inline code span (`...`, ``...``, etc.)
            if unit == 0x60, !isEscaped(at: i, start: start, in: text) { // `
                let tickCount = countRepeating(0x60, in: text, from: i, end: end)
                if let closingEnd = memo.findClosingBackticks(in: text, from: i + tickCount, end: end, count: tickCount) {
                    i = closingEnd
                } else {
                    i += tickCount
                }
                continue
            }

            // 2. Markdown image syntax `![alt](url)` — skip so it is not styled as a link.
            if unit == 0x21, i + 1 < end, text.character(at: i + 1) == 0x5B, // ![
               !isEscaped(at: i, start: start, in: text),
               let imageEnd = matchMarkdownBracketParenEnd(in: text, openBracket: i + 1, lineStart: start, end: end, memo: &memo) {
                i = imageEnd
                continue
            }

            // 3. Markdown inline link `[label](url)`
            if unit == 0x5B, // [
               !isEscaped(at: i, start: start, in: text),
               let link = matchMarkdownLink(in: text, openBracket: i, lineStart: start, end: end, memo: &memo) {
                matches.append(link)
                i = NSMaxRange(link.range)
                continue
            }

            // 4. Bare `http://` or `https://` URL
            if (unit == 0x68 || unit == 0x48), // h or H
               let schemeLength = matchWebSchemeLength(in: text, at: i, end: end),
               (i == start || !isASCIIAlphanumeric(text.character(at: i - 1))) {
                var j = i + schemeLength
                while j < end && isBareURLUnit(text.character(at: j)) {
                    j += 1
                }
                let trimmedEnd = trimTrailingPunctuationEnd(in: text, start: i, end: j)
                if trimmedEnd > i + schemeLength {
                    let range = NSRange(location: i, length: trimmedEnd - i)
                    let candidate = text.substring(with: range)
                    if isValidWebURL(candidate) {
                        matches.append(ComposerLinkMatch(range: range, kind: .bareURL))
                        i = trimmedEnd
                        continue
                    }
                }
            }

            i += 1
        }
    }

    private static func matchMarkdownLink(
        in text: NSString,
        openBracket: Int,
        lineStart: Int,
        end: Int,
        memo: inout LineMemo
    ) -> ComposerLinkMatch? {
        guard let closeBracket = memo.closingBracket(for: openBracket, in: text, lineStart: lineStart, lineEnd: end),
              closeBracket + 1 < end,
              text.character(at: closeBracket + 1) == 0x28, // (
              memo.hasCloseParen(after: closeBracket + 1, in: text, lineStart: lineStart, lineEnd: end) else {
            return nil
        }

        let labelRange = NSRange(location: openBracket + 1, length: closeBracket - (openBracket + 1))
        guard labelRange.length > 0,
              !text.substring(with: labelRange).trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }

        guard let (urlRange, closeParen) = parseMarkdownDestination(in: text, openParen: closeBracket + 1, end: end) else {
            return nil
        }
        let urlString = text.substring(with: urlRange)
        guard isValidWebURL(urlString) else { return nil }

        let fullRange = NSRange(location: openBracket, length: closeParen + 1 - openBracket)
        return ComposerLinkMatch(
            range: fullRange,
            kind: .markdown(labelRange: labelRange, urlRange: urlRange)
        )
    }

    private static func matchMarkdownBracketParenEnd(
        in text: NSString,
        openBracket: Int,
        lineStart: Int,
        end: Int,
        memo: inout LineMemo
    ) -> Int? {
        guard let closeBracket = memo.closingBracket(for: openBracket, in: text, lineStart: lineStart, lineEnd: end),
              closeBracket + 1 < end,
              text.character(at: closeBracket + 1) == 0x28, // (
              memo.hasCloseParen(after: closeBracket + 1, in: text, lineStart: lineStart, lineEnd: end) else {
            return nil
        }
        var j = closeBracket + 2
        var parenDepth = 0
        while j < end {
            let ch = text.character(at: j)
            if ch == 0x5C, j + 1 < end { // backslash escape
                j += 2
                continue
            }
            if ch == 0x28 { // (
                parenDepth += 1
            } else if ch == 0x29 { // )
                if parenDepth == 0 {
                    return j + 1
                }
                parenDepth -= 1
            }
            j += 1
        }
        return nil
    }

    private static func parseMarkdownDestination(
        in text: NSString,
        openParen: Int,
        end: Int
    ) -> (urlRange: NSRange, closeParen: Int)? {
        var j = openParen + 1
        while j < end && isInlineSpace(text.character(at: j)) {
            j += 1
        }
        guard j < end else { return nil }

        let urlStart: Int
        let urlEnd: Int
        if text.character(at: j) == 0x3C { // <
            urlStart = j + 1
            j += 1
            while j < end {
                let ch = text.character(at: j)
                if ch == 0x3E { // >
                    break
                }
                if ch == 0x3C { // nested < is invalid
                    return nil
                }
                j += 1
            }
            guard j < end, text.character(at: j) == 0x3E else { return nil }
            urlEnd = j
            j += 1
        } else {
            urlStart = j
            var parenDepth = 0
            while j < end {
                let ch = text.character(at: j)
                if isInlineSpace(ch) {
                    break
                }
                if ch == 0x28 { // (
                    parenDepth += 1
                } else if ch == 0x29 { // )
                    if parenDepth == 0 {
                        break
                    }
                    parenDepth -= 1
                }
                j += 1
            }
            urlEnd = j
        }

        guard urlEnd > urlStart else { return nil }

        // Skip optional whitespace and optional title ("...", '...', or (...)) before closing `)`.
        while j < end && isInlineSpace(text.character(at: j)) {
            j += 1
        }
        guard j < end else { return nil }
        if text.character(at: j) == 0x29 {
            return (NSRange(location: urlStart, length: urlEnd - urlStart), j)
        }

        let quote = text.character(at: j)
        let closingQuote: unichar
        if quote == 0x22 || quote == 0x27 { // " or '
            closingQuote = quote
        } else if quote == 0x28 { // (
            closingQuote = 0x29
        } else {
            return nil
        }

        j += 1
        while j < end {
            let ch = text.character(at: j)
            if ch == 0x5C, j + 1 < end {
                j += 2
                continue
            }
            if ch == closingQuote {
                j += 1
                break
            }
            j += 1
        }
        while j < end && isInlineSpace(text.character(at: j)) {
            j += 1
        }
        guard j < end, text.character(at: j) == 0x29 else { return nil }
        return (NSRange(location: urlStart, length: urlEnd - urlStart), j)
    }

    private static func countRepeating(_ target: unichar, in text: NSString, from start: Int, end: Int) -> Int {
        var j = start
        while j < end && text.character(at: j) == target {
            j += 1
        }
        return j - start
    }

    private static func findClosingBackticks(in text: NSString, from start: Int, end: Int, count: Int) -> Int? {
        var j = start
        while j < end {
            if text.character(at: j) == 0x60 {
                let run = countRepeating(0x60, in: text, from: j, end: end)
                if run == count {
                    return j + run
                }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }

    private static func isEscaped(at index: Int, start: Int, in text: NSString) -> Bool {
        var backslashes = 0
        var j = index - 1
        while j >= start && text.character(at: j) == 0x5C {
            backslashes += 1
            j -= 1
        }
        return backslashes % 2 == 1
    }

    private static func matchWebSchemeLength(in text: NSString, at index: Int, end: Int) -> Int? {
        if hasASCIICaseInsensitivePrefix("https://", in: text, at: index, end: end) {
            return 8
        }
        if hasASCIICaseInsensitivePrefix("http://", in: text, at: index, end: end) {
            return 7
        }
        return nil
    }

    private static func hasASCIICaseInsensitivePrefix(
        _ prefix: StaticString,
        in text: NSString,
        at index: Int,
        end: Int
    ) -> Bool {
        let count = prefix.utf8CodeUnitCount
        guard index + count <= end else { return false }
        return prefix.withUTF8Buffer { buffer in
            for offset in 0..<count {
                var unit = text.character(at: index + offset)
                if unit >= 0x41 && unit <= 0x5A { // A-Z -> a-z
                    unit += 32
                }
                if unit != UInt16(buffer[offset]) {
                    return false
                }
            }
            return true
        }
    }

    private static func isInlineSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09
    }

    private static func isASCIIAlphanumeric(_ unit: unichar) -> Bool {
        (unit >= 0x30 && unit <= 0x39)
            || (unit >= 0x41 && unit <= 0x5A)
            || (unit >= 0x61 && unit <= 0x7A)
    }

    /// ASCII RFC-3986 URL characters so immediately-following CJK prose/punctuation (without a space)
    /// is never swallowed into the URL.
    private static func isBareURLUnit(_ unit: unichar) -> Bool {
        if isASCIIAlphanumeric(unit) { return true }
        switch unit {
        case 0x2D, 0x2E, 0x5F, 0x7E, // - . _ ~
             0x3A, 0x2F, 0x3F, 0x23, 0x40, // : / ? # @
             0x21, 0x24, 0x26, 0x27, 0x28, 0x29, // ! $ & ' ( )
             0x2A, 0x2B, 0x2C, 0x3B, 0x3D, 0x25: // * + , ; = %
            return true
        default:
            return false
        }
    }

    /// Strips sentence-ending punctuation and unmatched closing parentheses while keeping balanced
    /// parentheses such as Wikipedia article URLs intact.
    private static func trimTrailingPunctuationEnd(in text: NSString, start: Int, end: Int) -> Int {
        var currentEnd = end
        while currentEnd > start {
            let last = text.character(at: currentEnd - 1)
            if last == 0x29 { // )
                var opens = 0
                var closes = 0
                for idx in start..<currentEnd {
                    let ch = text.character(at: idx)
                    if ch == 0x28 { opens += 1 }
                    else if ch == 0x29 { closes += 1 }
                }
                if closes > opens {
                    currentEnd -= 1
                    continue
                }
                break
            }
            switch last {
            case 0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x3F, 0x27: // . , ; : ! ? '
                currentEnd -= 1
                continue
            default:
                return currentEnd
            }
        }
        return currentEnd
    }

    private static func isValidWebURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              host.contains(where: { $0.isLetter || $0.isNumber }) else {
            return false
        }
        return true
    }
}
