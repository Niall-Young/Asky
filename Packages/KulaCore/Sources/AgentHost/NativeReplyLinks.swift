import Foundation
import Contracts

/// Restores required URL query parameters (e.g. Xiaohongshu `xsec_token`, WeChat `sn`/`__biz`,
/// YouTube `v`) when an assistant reply trims them from an unambiguous URL present in the current
/// turn's user message or successful tool outputs.
enum NativeReplyLinks {
    private struct BaseKey: Hashable {
        let scheme: String
        let host: String
        let port: Int?
        let path: String
    }

    private struct CandidatePool {
        var exact: [BaseKey: [URL]] = [:]
        var hostNormalized: [BaseKey: [URL]] = [:]

        mutating func insert(_ url: URL) {
            guard let exactKey = baseKey(for: url, stripWWW: false),
                  let normalizedKey = baseKey(for: url, stripWWW: true) else { return }
            if !(exact[exactKey]?.contains(where: { $0.absoluteString == url.absoluteString }) ?? false) {
                exact[exactKey, default: []].append(url)
            }
            if !(hostNormalized[normalizedKey]?.contains(where: { $0.absoluteString == url.absoluteString }) ?? false) {
                hostNormalized[normalizedKey, default: []].append(url)
            }
        }

        func uniqueMatch(for url: URL) -> URL? {
            if let exactKey = baseKey(for: url, stripWWW: false),
               let matches = exact[exactKey] {
                return matches.count == 1 ? matches[0] : nil
            }
            if let normalizedKey = baseKey(for: url, stripWWW: true),
               let matches = hostNormalized[normalizedKey] {
                return matches.count == 1 ? matches[0] : nil
            }
            return nil
        }

        private func baseKey(for url: URL, stripWWW: Bool) -> BaseKey? {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  var host = components.host?.lowercased(), !host.isEmpty else {
                return nil
            }
            if stripWWW, host.hasPrefix("www.") {
                host.removeFirst(4)
            }
            var path = components.percentEncodedPath
            if path.isEmpty {
                path = "/"
            } else if path.count > 1, path.hasSuffix("/") {
                path.removeLast()
            }
            return BaseKey(scheme: scheme, host: host, port: components.port, path: path)
        }
    }

    private static let bareURLRegex = try! NSRegularExpression(
        pattern: #"https?://[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+"#
    )
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?]}»\"'")

    static func restoringQueryParameters(in text: String, messages: [JSONValue], userText: String) -> String {
        let (primary, secondary) = knownURLPools(messages: messages, userText: userText)
        return restoringQueryParameters(in: text, primary: primary, secondary: secondary)
    }

    static func restoringQueryParameters(in text: String, knownURLs: [URL]) -> String {
        var pool = CandidatePool()
        for url in knownURLs where hasNonEmptyQuery(url) {
            pool.insert(url)
        }
        return restoringQueryParameters(in: text, primary: pool, secondary: CandidatePool())
    }

    private static func restoringQueryParameters(
        in text: String,
        primary: CandidatePool,
        secondary: CandidatePool
    ) -> String {
        guard !text.isEmpty, !(primary.exact.isEmpty && secondary.exact.isEmpty) else { return text }

        func resolve(_ raw: String) -> String? {
            guard let url = URL(string: raw) else { return nil }
            let candidate = primary.uniqueMatch(for: url) ?? secondary.uniqueMatch(for: url)
            guard let candidate, shouldRestore(url, to: candidate) else { return nil }
            if let fragment = url.fragment, !fragment.isEmpty, (candidate.fragment ?? "").isEmpty {
                var components = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
                components?.fragment = fragment
                if let withFragment = components?.url?.absoluteString {
                    return withFragment
                }
            }
            return candidate.absoluteString
        }

        var output = ""
        output.reserveCapacity(text.count)
        var index = text.startIndex
        var atLineStart = true
        var activeFence: (char: Character, length: Int)?

        while index < text.endIndex {
            // Handle fenced code blocks line by line when at line start.
            if atLineStart {
                let lineEnd = text[index...].firstIndex(of: "\n") ?? text.endIndex
                let line = String(text[index..<lineEnd])
                if let fence = activeFence {
                    output += line
                    if isClosingFence(line, char: fence.char, minLength: fence.length) {
                        activeFence = nil
                    }
                    if lineEnd < text.endIndex {
                        output.append("\n")
                        index = text.index(after: lineEnd)
                    } else {
                        index = lineEnd
                    }
                    continue
                }
                if let opening = openingFence(line) {
                    activeFence = opening
                    output += line
                    if lineEnd < text.endIndex {
                        output.append("\n")
                        index = text.index(after: lineEnd)
                    } else {
                        index = lineEnd
                    }
                    continue
                }
                // Reference-style link definition: `[id]: https://...`
                if let rewritten = rewriteReferenceDefinition(line, resolve: resolve) {
                    output += rewritten
                    if lineEnd < text.endIndex {
                        output.append("\n")
                        index = text.index(after: lineEnd)
                    } else {
                        index = lineEnd
                    }
                    continue
                }
            }

            let ch = text[index]
            if ch == "\n" {
                output.append(ch)
                index = text.index(after: index)
                atLineStart = true
                continue
            }
            atLineStart = false

            if ch == "\\" {
                let next = text.index(after: index)
                if next < text.endIndex {
                    output.append(ch)
                    output.append(text[next])
                    index = text.index(after: next)
                } else {
                    output.append(ch)
                    index = next
                }
                continue
            }

            // Preserve inline code spans.
            if ch == "`" {
                let tickEnd = text[index...].firstIndex(where: { $0 != "`" }) ?? text.endIndex
                let marker = String(text[index..<tickEnd])
                if let close = text.range(of: marker, range: tickEnd..<text.endIndex) {
                    output += text[index..<close.upperBound]
                    index = close.upperBound
                    continue
                }
                output += marker
                index = tickEnd
                continue
            }

            // Preserve Markdown image syntax `![alt](...)` untouched.
            if ch == "!", text.index(after: index) < text.endIndex, text[text.index(after: index)] == "[" {
                let bracketStart = text.index(after: index)
                if let bracketEnd = closingDelimiter(in: text, from: bracketStart, open: "[", close: "]") {
                    let afterBracket = text.index(after: bracketEnd)
                    if afterBracket < text.endIndex, text[afterBracket] == "(",
                       let parenEnd = closingLinkParen(in: text, from: afterBracket) {
                        let end = text.index(after: parenEnd)
                        output += text[index..<end]
                        index = end
                        continue
                    }
                }
            }

            // Inline Markdown link `[label](destination ...)`.
            if ch == "[" {
                if let bracketEnd = closingDelimiter(in: text, from: index, open: "[", close: "]") {
                    let afterBracket = text.index(after: bracketEnd)
                    if afterBracket < text.endIndex, text[afterBracket] == "(",
                       let parenEnd = closingLinkParen(in: text, from: afterBracket) {
                        let inner = String(text[text.index(after: afterBracket)..<parenEnd])
                        let rewrittenInner = rewriteLinkDestination(inner, resolve: resolve)
                        output += text[index...afterBracket]
                        output += rewrittenInner
                        output.append(")")
                        index = text.index(after: parenEnd)
                        continue
                    }
                }
            }

            // Autolink `<https://...>`.
            if ch == "<", hasHTTPPrefix(in: text, at: text.index(after: index)) {
                let urlStart = text.index(after: index)
                if let closeAngle = text[urlStart...].firstIndex(where: { $0 == ">" || $0.isWhitespace }),
                   text[closeAngle] == ">" {
                    let raw = String(text[urlStart..<closeAngle])
                    output.append("<")
                    output += resolve(raw) ?? raw
                    output.append(">")
                    index = text.index(after: closeAngle)
                    continue
                }
            }

            // Bare URL `https://...` or `http://...`.
            if (ch == "h" || ch == "H"), hasHTTPPrefix(in: text, at: index) {
                let restNS = text[index...]
                let lineEnd = restNS.firstIndex(of: "\n") ?? text.endIndex
                let slice = String(text[index..<lineEnd])
                if let match = bareURLRegex.firstMatch(in: slice, range: NSRange(location: 0, length: (slice as NSString).length)),
                   match.range.location == 0,
                   let rawRange = Range(match.range, in: slice) {
                    let rawMatched = String(slice[rawRange])
                    let trimmed = trimTrailingPunctuation(rawMatched)
                    let suffixCount = rawMatched.count - trimmed.count
                    let rewritten = resolve(trimmed) ?? trimmed
                    output += rewritten
                    if suffixCount > 0 {
                        output += rawMatched.suffix(suffixCount)
                    }
                    index = text.index(index, offsetBy: rawMatched.count)
                    continue
                }
            }

            output.append(ch)
            index = text.index(after: index)
        }

        return output
    }

    private static func knownURLPools(messages: [JSONValue], userText: String) -> (CandidatePool, CandidatePool) {
        var primary = CandidatePool()
        var secondary = CandidatePool()

        func record(_ raw: String?, into pool: inout CandidatePool) {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  hasNonEmptyQuery(url) else { return }
            pool.insert(url)
        }

        func recordBareURLs(in text: String?, into pool: inout CandidatePool) {
            guard let text, !text.isEmpty else { return }
            let ns = text as NSString
            for match in bareURLRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let range = Range(match.range, in: text) else { continue }
                let trimmed = trimTrailingPunctuation(String(text[range]))
                record(trimmed, into: &pool)
            }
        }

        recordBareURLs(in: userText, into: &primary)

        for message in messages {
            let role = message["role"]?.stringValue ?? ""
            if role == "tool" {
                guard let raw = message["content"]?.stringValue,
                      let result = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)),
                      result["status"] == "completed",
                      let output = result["output"] else { continue }
                record(output["url"]?.stringValue, into: &primary)
                record(output["finalURL"]?.stringValue, into: &primary)
                record(output["finalUrl"]?.stringValue, into: &primary)
                if let rows = output["results"]?.arrayValue {
                    for row in rows {
                        record(row["url"]?.stringValue, into: &primary)
                    }
                }
                recordBareURLs(in: output["text"]?.stringValue, into: &secondary)
            } else if role == "user" {
                // Include URLs preserved in compaction handoffs (`此前会话摘要`/`此前执行进度摘要`,
                // especially `## 关键标识与硬约束补遗`) and earlier user turns.
                if let text = message["content"]?.stringValue {
                    let isHandoff = text.hasPrefix(NativeContextCompactor.historyPrefix)
                        || text.hasPrefix(NativeContextCompactor.progressPrefix)
                        || text.contains(CompactionFactGuard.addendumHeading)
                    if isHandoff {
                        recordBareURLs(in: text, into: &primary)
                    } else {
                        recordBareURLs(in: text, into: &secondary)
                    }
                } else if let parts = message["content"]?.arrayValue {
                    for part in parts where part["type"] == "text" {
                        recordBareURLs(in: part["text"]?.stringValue, into: &secondary)
                    }
                }
            } else if role == "assistant",
                      let text = message["content"]?.stringValue,
                      (text.hasPrefix(NativeContextCompactor.progressPrefix)
                       || text.contains(CompactionFactGuard.addendumHeading)) {
                // Runtime-generated progress handoff summaries & CompactionFactGuard addenda carry
                // verified parameterized URLs across multi-round compactions.
                recordBareURLs(in: text, into: &primary)
            }
        }

        return (primary, secondary)
    }

    private static func hasNonEmptyQuery(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return !(url.query ?? "").isEmpty
    }

    private static func shouldRestore(_ replyURL: URL, to knownURL: URL) -> Bool {
        guard hasNonEmptyQuery(knownURL) else { return false }
        if (replyURL.query ?? "").isEmpty { return true }
        guard let replyItems = URLComponents(url: replyURL, resolvingAgainstBaseURL: false)?.queryItems,
              let knownItems = URLComponents(url: knownURL, resolvingAgainstBaseURL: false)?.queryItems,
              knownItems.count > replyItems.count else {
            return false
        }
        return replyItems.allSatisfy { item in
            knownItems.contains { $0.name == item.name && $0.value == item.value }
        }
    }

    private static func rewriteLinkDestination(_ inner: String, resolve: (String) -> String?) -> String {
        let leadingSpaces = inner.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = inner.dropFirst(leadingSpaces.count)
        guard !rest.isEmpty else { return inner }

        if rest.first == "<" {
            let afterOpen = rest.dropFirst()
            guard let closeIdx = afterOpen.firstIndex(of: ">") else { return inner }
            let raw = String(afterOpen[..<closeIdx])
            guard let replacement = resolve(raw) else { return inner }
            let tail = afterOpen[afterOpen.index(after: closeIdx)...]
            return String(leadingSpaces) + "<" + replacement + ">" + String(tail)
        }

        // Unbracketed destination ends at first whitespace (optional title follows).
        let destEnd = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
        let raw = String(rest[..<destEnd])
        guard let replacement = resolve(raw) else { return inner }
        let tail = rest[destEnd...]
        let needsBrackets = replacement.contains("(") || replacement.contains(")") || replacement.contains(where: { $0.isWhitespace })
        let formatted = needsBrackets ? "<\(replacement)>" : replacement
        return String(leadingSpaces) + formatted + String(tail)
    }

    private static func rewriteReferenceDefinition(_ line: String, resolve: (String) -> String?) -> String? {
        guard let colonRange = line.range(of: #"^ {0,3}\[[^\]]+\]:[ \t]*"#, options: .regularExpression) else {
            return nil
        }
        let prefix = line[..<colonRange.upperBound]
        let rest = line[colonRange.upperBound...]
        guard !rest.isEmpty else { return nil }
        let rewritten = rewriteLinkDestination(String(rest), resolve: resolve)
        return String(prefix) + rewritten
    }

    private static func openingFence(_ line: String) -> (char: Character, length: Int)? {
        let leadingSpaces = line.prefix { $0 == " " }.count
        guard leadingSpaces <= 3 else { return nil }
        let rest = line.dropFirst(leadingSpaces)
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let count = rest.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        if first == "`", rest.dropFirst(count).contains("`") { return nil }
        return (first, count)
    }

    private static func isClosingFence(_ line: String, char: Character, minLength: Int) -> Bool {
        let leadingSpaces = line.prefix { $0 == " " }.count
        guard leadingSpaces <= 3 else { return false }
        let rest = line.dropFirst(leadingSpaces)
        let count = rest.prefix { $0 == char }.count
        guard count >= minLength else { return false }
        return rest.dropFirst(count).allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" }
    }

    private static func closingDelimiter(in text: String, from start: String.Index, open: Character, close: Character) -> String.Index? {
        var depth = 0
        var cursor = start
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "\\" {
                cursor = text.index(after: cursor)
                if cursor < text.endIndex { cursor = text.index(after: cursor) }
                continue
            }
            if ch == "\n" { return nil }
            if ch == open { depth += 1 }
            if ch == close {
                depth -= 1
                if depth == 0 { return cursor }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func closingLinkParen(in text: String, from openParen: String.Index) -> String.Index? {
        var cursor = text.index(after: openParen)
        var depth = 0
        var inAngle = false
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "\\" {
                cursor = text.index(after: cursor)
                if cursor < text.endIndex { cursor = text.index(after: cursor) }
                continue
            }
            if ch == "\n" { return nil }
            if !inAngle, ch == "<", cursor == text.index(after: openParen) {
                inAngle = true
                cursor = text.index(after: cursor)
                continue
            }
            if inAngle {
                if ch == ">" { inAngle = false }
                cursor = text.index(after: cursor)
                continue
            }
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                if depth == 0 { return cursor }
                depth -= 1
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func hasHTTPPrefix(in text: String, at index: String.Index) -> Bool {
        let rest = text[index...]
        return rest.prefix(8).lowercased() == "https://" || rest.prefix(7).lowercased() == "http://"
    }

    private static func trimTrailingPunctuation(_ candidate: String) -> String {
        var raw = candidate
        while let last = raw.last {
            if last == ")" {
                let opens = raw.filter { $0 == "(" }.count
                let closes = raw.filter { $0 == ")" }.count
                if closes > opens {
                    raw.removeLast()
                    continue
                }
                break
            }
            if let scalar = last.unicodeScalars.first, trailingPunctuation.contains(scalar) {
                raw.removeLast()
                continue
            }
            break
        }
        return raw
    }
}
