import Foundation

/// Character offsets that the typewriter may skip in one step. Keep the original
/// Markdown intact so that the normal renderer owns links, badges and selection.
@MainActor
struct ReplyStreamMarkdown {
    private(set) var count = 0
    private var spans: [Range<Int>] = []

    var steps: Int { steps(after: 0) }

    func steps(after start: Int) -> Int {
        spans.reduce(count - start) { result, span in
            result - max(0, span.upperBound - max(start, span.lowerBound) - 1)
        }
    }

    func end(from start: Int, advancing steps: Int) -> Int {
        var end = start + steps
        for span in spans {
            if span.lowerBound >= end { break }
            if span.upperBound > start {
                end += span.upperBound - max(start, span.lowerBound) - 1
            }
        }
        return min(end, count)
    }

    // A trailing token can still change meaning. Only checkpoint complete
    // lines, carrying fence state and character offsets across provider ticks.
    private struct Checkpoint {
        var prefix: Substring
        var fence: ChatMarkdownFenceTracker
        var count: Int
        var spans: [Range<Int>]
    }
    private var checkpoint: Checkpoint?

    init(_ source: String, streaming: Bool, continuing previous: Self? = nil) {
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        var start = source.startIndex
        if let saved = previous?.checkpoint, StreamingMarkdownBlocks.matchesPrefix(saved.prefix, in: source),
           saved.prefix.last != "\r" {
            start = source.utf8.index(start, offsetBy: saved.prefix.utf8.count)
            count = saved.count
            spans = saved.spans
            fence = saved.fence
        }
        let lines = source[start...].split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, line) in lines.enumerated() {
            if index > 0 { count += 1 }
            if streaming && index == lines.count - 1 {
                checkpoint = Checkpoint(prefix: source[..<line.startIndex], fence: fence, count: count, spans: spans)
            }
            let text = String(line)
            if fence.consumes(text) {
                // Code is literal. Only the fence itself must not flash as inline syntax.
                if text.hasPrefix("```") || text.hasPrefix("~~~") { protect(count..<(count + text.count)) }
                count += text.count
            } else {
                appendLine(text, streaming: streaming && index == lines.count - 1)
            }
        }
        // Lookahead into a following word or citation rollback can leave spans past `count`.
        while let last = spans.last, last.upperBound > count {
            spans.removeLast()
            if last.lowerBound < count { protect(last.lowerBound..<count) }
        }
    }

    private mutating func protect(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        if let last = spans.last, last.upperBound >= range.lowerBound {
            spans[spans.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else {
            spans.append(range)
        }
    }

    private static func rawLength(_ run: ChatCitationStripper.InlineToken) -> Int {
        if case .link(let original, _, _) = run { return original.count }
        return run.text.count
    }

    private mutating func appendLine(_ line: String, streaming: Bool) {
        guard line.contains(where: { "[`!\\".contains($0) }) else {
            let start = count
            count += line.count
            appendProse(line, offset: start, streaming: streaming)
            return
        }
        let runs = ChatCitationStripper.tokenizeLine(line, streaming: streaming)
        var layout = ChatCitationStripper.layout(for: runs, markdown: true)
        ChatCitationStripper.removeWrappers(runs, texts: &layout.runTexts,
                                           skipped: &layout.skippedRuns, markdown: true)

        // While streaming, hold back a trailing citation group whenever its fate is still
        // ambiguous (named links that may stay inline if prose follows, dangling separators,
        // unclosed wrappers, or an incomplete token right after it) along with its prefix/opener.
        var holdFrom = runs.count
        if streaming {
            var cursor = runs.count - 1
            var sawLink = false
            var sawAmbiguousNamedLink = false
            var sawTrailingSeparator = false
            while cursor >= 0 {
                let run = runs[cursor]
                if layout.skippedRuns[cursor] {
                    if case .link(_, let label, _) = run {
                        sawLink = true
                        if !ChatSourceTextView.isCitation(label) { sawAmbiguousNamedLink = true }
                    }
                    cursor -= 1
                    continue
                }
                if run.isPlain,
                   layout.runTexts[cursor].trimmingCharacters(in: ChatCitationStripper.trailingWrapperSet).isEmpty {
                    if !sawLink { sawTrailingSeparator = true }
                    cursor -= 1
                    continue
                }
                break
            }
            let hasUnclosedOpener: Bool = {
                guard cursor >= 0, runs[cursor].isPlain else { return false }
                let prose = layout.runTexts[cursor]
                return ChatSourceTextView.trimTrailingCitationOpeners(prose).count < prose.count
            }()
            let consumedLength = runs.reduce(0) { $0 + Self.rawLength($1) }
            let hasIncompleteTail = consumedLength < line.count
            if sawLink && (sawAmbiguousNamedLink || sawTrailingSeparator || hasUnclosedOpener || hasIncompleteTail) {
                holdFrom = cursor + 1
            }
        }

        for index in 0..<holdFrom {
            let run = runs[index]
            let raw: String
            if case .link(let original, _, _) = run { raw = original } else { raw = run.text }
            let start = count
            count += raw.count
            guard run.isPlain, !layout.skippedRuns[index] else {
                protect(start..<count)
                // Named link(s) after a sentence terminator would briefly render as a source badge
                // if a frame ended before the rest of the sentence arrives.
                if case .link(_, let label, let url) = run, !layout.skippedRuns[index],
                   index > 0, index + 1 < holdFrom,
                   ChatSourceTextView.isTrailingCitationCandidate(label: label, url: url) {
                    let earlier = (0..<index).map { layout.skippedRuns[$0] ? "" : layout.runTexts[$0] }.joined()
                    let precededByBoundary = ChatSourceTextView.endsWithSentenceTerminator(
                        ChatSourceTextView.trimTrailingCitationOpeners(earlier)
                    ) || ChatSourceTextView.trailingCitationPrefixLength(in: earlier, markdown: true) != nil
                    if precededByBoundary {
                        var extraChars = 0
                        var scan = index + 1
                        while scan < holdFrom {
                            let nextRun = runs[scan]
                            if case .plain(let after) = nextRun {
                                if let next = after.rangeOfCharacter(from: ChatCitationStripper.trailingWrapperSet.inverted) {
                                    extraChars += after[..<next.upperBound].count
                                    protect(count..<(count + extraChars))
                                    break
                                }
                                extraChars += after.count
                            } else if case .link(_, let nextLabel, let nextURL) = nextRun,
                                      !layout.skippedRuns[scan],
                                      ChatSourceTextView.isTrailingCitationCandidate(label: nextLabel, url: nextURL) {
                                extraChars += Self.rawLength(nextRun)
                            } else {
                                break
                            }
                            scan += 1
                        }
                    }
                }
                continue
            }
            // Prefixes and parentheses removed by the badge renderer belong to the
            // same step as the source link, never to a preceding frame of prose.
            let prose = layout.runTexts[index]
            let leading = prose.isEmpty ? 0 : (raw.range(of: prose).map { raw.distance(from: raw.startIndex, to: $0.lowerBound) } ?? 0)
            let holdingAfterThisRun = holdFrom < runs.count && index == holdFrom - 1
            if holdingAfterThisRun {
                let kept = ChatSourceTextView.trimTrailingCitationOpeners(prose)
                protect(start..<(start + leading))
                count = start + leading + kept.count
                appendProse(kept, offset: start + leading, streaming: false)
                break
            }
            protect(start..<(start + leading))
            appendProse(prose, offset: start + leading, streaming: streaming && index == runs.count - 1)
            let end = start + leading + prose.count
            if end < count { protect(end..<count) }
        }
    }

    private mutating func appendProse(_ text: String, offset: Int, streaming: Bool) {
        let chars = Array(text)
        let n = chars.count
        var i = 0

        while i < n {
            let ch = chars[i]

            // Angle-bracket autolinks: `<https://...>`, `<http://...>`, `<mailto:...>`.
            if ch == "<" {
                if Self.hasAngleAutolinkScheme(in: chars, at: i + 1) {
                    var j = i + 1
                    while j < n, chars[j] != ">", !chars[j].isWhitespace { j += 1 }
                    if j < n, chars[j] == ">" {
                        protect((offset + i)..<(offset + j + 1))
                        i = j + 1
                        continue
                    }
                    if streaming, j == n {
                        count = offset + i
                        return
                    }
                } else if streaming, Self.isPartialAngleAutolink(in: chars, from: i) {
                    count = offset + i
                    return
                }
            }

            // Bare `http(s)://` and `www.` URLs.
            if let rawEnd = ChatMarkdownView.bareURLRawEnd(in: chars, from: i) {
                if streaming, rawEnd == n {
                    count = offset + i
                    return
                }
                if let bare = ChatMarkdownView.bareURLEnd(in: chars, from: i) {
                    protect((offset + i)..<(offset + bare.end))
                    i = bare.end
                    continue
                }
            } else if streaming, ChatMarkdownView.isBareURLPrefixStart(in: chars, at: i) {
                count = offset + i
                return
            }

            // Paired inline emphasis / strikethrough (`**...**`, `__...__`, `~~...~~`).
            if ch == "*" || ch == "_" || ch == "~" {
                if i + 1 < n, chars[i + 1] == ch {
                    if i + 2 < n, !chars[i + 2].isWhitespace {
                        if let close = Self.findClosingDoubleDelimiter(in: chars, from: i + 2, marker: ch) {
                            protect((offset + i)..<(offset + close + 2))
                            i = close + 2
                            continue
                        }
                        if streaming {
                            count = offset + i
                            return
                        }
                    } else if streaming, i + 2 == n {
                        count = offset + i
                        return
                    }
                } else if streaming, i + 1 == n {
                    count = offset + i
                    return
                }
            }

            i += 1
        }

        guard streaming else { return }
        if let length = ChatSourceTextView.trailingCitationPrefixLength(in: text, markdown: true) {
            let beforeLabel = (text as NSString).substring(to: text.utf16.count - length)
            count = offset + ChatSourceTextView.trimTrailingCitationOpeners(beforeLabel).count
        }
    }

    private static func hasAngleAutolinkScheme(in chars: [Character], at start: Int) -> Bool {
        hasPrefix("https://", in: chars, at: start)
            || hasPrefix("http://", in: chars, at: start)
            || hasPrefix("mailto:", in: chars, at: start)
    }

    private static func isPartialAngleAutolink(in chars: [Character], from start: Int) -> Bool {
        guard start < chars.count, chars.count - start <= 9, chars[start] == "<" else { return false }
        let tail = String(chars[(start + 1)...]).lowercased()
        if tail.isEmpty { return true }
        return "https://".hasPrefix(tail) || "http://".hasPrefix(tail) || "mailto:".hasPrefix(tail)
    }

    private static func hasPrefix(_ prefix: String, in chars: [Character], at start: Int) -> Bool {
        let target = Array(prefix)
        guard start + target.count <= chars.count else { return false }
        for offset in 0..<target.count {
            if chars[start + offset].lowercased() != String(target[offset]) { return false }
        }
        return true
    }

    private static func findClosingDoubleDelimiter(in chars: [Character], from start: Int, marker: Character) -> Int? {
        var j = start + 1
        while j + 1 < chars.count {
            if chars[j] == marker, chars[j + 1] == marker, !chars[j - 1].isWhitespace {
                return j
            }
            j += 1
        }
        return nil
    }
}
