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

    init(_ source: String, streaming: Bool) {
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, line) in lines.enumerated() {
            if index > 0 { count += 1 }
            let text = String(line)
            if fence.consumes(text) {
                // Code is literal. Only the fence itself must not flash as inline syntax.
                if text.hasPrefix("```") || text.hasPrefix("~~~") { protect(count..<(count + text.count)) }
                count += text.count
            } else {
                appendLine(text, streaming: streaming && index == lines.count - 1)
            }
        }
        // Lookahead into a following word can reach an opener still in flight.
        if let last = spans.last, last.upperBound > count {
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
        for (index, run) in runs.enumerated() {
            let raw: String
            if case .link(let original, _, _) = run { raw = original } else { raw = run.text }
            let start = count
            count += raw.count
            guard run.isPlain, !layout.skippedRuns[index] else {
                // A trailing name can still become a normal link in the next chunk.
                if streaming, index == runs.count - 1, layout.skippedRuns[index],
                   case .link(_, let label, _) = run, !ChatSourceTextView.isCitation(label) {
                    count = start
                    break
                }
                protect(start..<count)
                // A named link after a period would briefly render as a source badge
                // if a frame ended just before the rest of the sentence.
                if case .link(_, let label, let url) = run, !layout.skippedRuns[index],
                   index > 0, index + 1 < runs.count,
                   case .plain(let before) = runs[index - 1], case .plain(let after) = runs[index + 1],
                   ChatSourceTextView.isTrailingCitationCandidate(label: label, url: url),
                   ChatSourceTextView.endsWithSentenceTerminator(ChatSourceTextView.trimTrailingCitationOpeners(before)),
                   let next = after.rangeOfCharacter(from: ChatCitationStripper.trailingWrapperSet.inverted) {
                    protect(count..<(count + after[..<next.upperBound].count))
                }
                continue
            }
            // Prefixes and parentheses removed by the badge renderer belong to the
            // same step as the source link, never to a preceding frame of prose.
            let prose = layout.runTexts[index]
            let leading = raw.range(of: prose).map { raw.distance(from: raw.startIndex, to: $0.lowerBound) } ?? 0
            protect(start..<(start + leading))
            appendProse(prose, offset: start + leading, streaming: streaming && index == runs.count - 1)
            let end = start + leading + prose.count
            if end < count { protect(end..<count) }
        }
    }

    private static let inline = try! NSRegularExpression(
        pattern: #"<(?:https?://|mailto:)[^\s<>]+>|https?://[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+|(\*\*|__|~~)(?=\S).+?\1"#,
        options: .caseInsensitive
    )

    private mutating func appendProse(_ text: String, offset: Int, streaming: Bool) {
        let full = NSRange(text.startIndex..., in: text)
        var cursor = text.startIndex
        var position = offset
        for match in Self.inline.matches(in: text, range: full) {
            guard let range = Range(match.range, in: text) else { continue }
            position += text.distance(from: cursor, to: range.lowerBound)
            let length = text[range].count
            if streaming, range.upperBound == text.endIndex, text[range.lowerBound].lowercased() == "h" {
                let angle = range.lowerBound > text.startIndex && text[text.index(before: range.lowerBound)] == "<"
                count = position - (angle ? 1 : 0)
                return
            }
            protect(position..<(position + length))
            position += length
            cursor = range.upperBound
        }
        guard streaming else { return }
        let tail = text[cursor...]
        // Keep a possible opener across provider callbacks. A final (even malformed)
        // message never takes this branch, so literal text cannot be lost.
        let openLink = #"(?i)(?:<(?:https?://|mailto:)[^\s<>]*|(?<![a-z0-9])<?(?:h|ht|htt|https?(?::/{0,2})?)|<(?:m|ma|mai|mail|mailt|mailto)?)$"#
        let openStyle = #"(?:(?:\*\*|~~|__)\S.*|\*\*?|~~?|__?)$"#
        if let partial = tail.range(of: openStyle, options: .regularExpression)
            ?? tail.range(of: openLink, options: .regularExpression) {
            count -= tail[partial].count
        } else if let length = ChatSourceTextView.trailingCitationPrefixLength(in: text) {
            let beforeLabel = (text as NSString).substring(to: text.utf16.count - length)
            count = offset + ChatSourceTextView.trimTrailingCitationOpeners(beforeLabel).count
        }
    }
}
