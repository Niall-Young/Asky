import Foundation

/// Zero-dependency BM25 passage extractor (with English + CJK tokenization) for long webpages.
public enum WebObjectiveExtractor {
    public static func extract(from content: String, objective: String, maxChars: Int) -> (content: String, applied: Bool) {
        let queryTokens = tokenize(objective)
        guard !queryTokens.isEmpty else { return (content, false) }
        let chunks = splitChunks(content, targetChars: 700)
        guard chunks.count > 2 else { return (content, false) }

        var docs: [[String]] = []
        docs.reserveCapacity(chunks.count)
        var df: [String: Int] = [:]
        var totalLen = 0
        for chunk in chunks {
            let tokens = tokenize(chunk)
            docs.append(tokens)
            totalLen += tokens.count
            for token in Set(tokens) {
                df[token, default: 0] += 1
            }
        }
        let avgDL = Double(totalLen) / Double(chunks.count)
        guard avgDL > 0 else { return (content, false) }

        let k1 = 1.5
        let b = 0.75
        let nDocs = Double(chunks.count)

        var ranked: [(index: Int, score: Double)] = []
        for (index, tokens) in docs.enumerated() {
            var tf: [String: Int] = [:]
            for token in tokens { tf[token, default: 0] += 1 }
            let dl = Double(tokens.count)
            var score = 0.0
            for qt in queryTokens {
                let f = Double(tf[qt] ?? 0)
                if f == 0 { continue }
                let n = Double(df[qt] ?? 0)
                let idf = log((nDocs - n + 0.5) / (n + 0.5) + 1.0)
                score += idf * (f * (k1 + 1.0)) / (f + k1 * (1.0 - b + b * (dl / avgDL)))
            }
            if score > 0 {
                ranked.append((index: index, score: score))
            }
        }
        guard !ranked.isEmpty else { return (content, false) }

        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        let budget = maxChars > 0 ? maxChars : 8000
        var picked: [Int] = []
        var used = 0
        for item in ranked {
            let clen = chunks[item.index].count
            if used > 0 && used + clen + 6 > budget { continue }
            picked.append(item.index)
            used += clen + 6
            if used >= budget { break }
        }
        guard !picked.isEmpty else { return (content, false) }
        picked.sort()

        var out: [String] = []
        for (position, idx) in picked.enumerated() {
            if position > 0 && idx > picked[position - 1] + 1 {
                out.append("…")
            }
            out.append(chunks[idx])
        }
        return (out.joined(separator: "\n\n"), true)
    }

    private static func splitChunks(_ content: String, targetChars: Int) -> [String] {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        let paragraphs = normalized.components(separatedBy: "\n\n")
        var chunks: [String] = []
        var current: [String] = []
        var currentLen = 0
        for raw in paragraphs {
            let paragraph = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if paragraph.isEmpty { continue }
            let plen = paragraph.count
            if currentLen > 0 && currentLen + plen > targetChars {
                chunks.append(current.joined(separator: "\n\n"))
                current.removeAll(keepingCapacity: true)
                currentLen = 0
            }
            current.append(paragraph)
            currentLen += plen
        }
        if !current.isEmpty {
            chunks.append(current.joined(separator: "\n\n"))
        }
        return chunks
    }

    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var wordStart: String.Index?
        var cjkRun: [Character] = []

        func flushWord(endingAt end: String.Index) {
            guard let start = wordStart else { return }
            if text.index(after: start) != end {
                tokens.append(text[start..<end].lowercased())
            }
            wordStart = nil
        }
        func flushCJK() {
            for ch in cjkRun {
                tokens.append(String(ch))
            }
            if cjkRun.count >= 2 {
                for i in 0..<(cjkRun.count - 1) {
                    tokens.append(String(cjkRun[i]) + String(cjkRun[i + 1]))
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        for index in text.indices {
            let ch = text[index]
            if isCJK(ch) {
                flushWord(endingAt: index)
                cjkRun.append(ch)
            } else if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" {
                flushCJK()
                if wordStart == nil { wordStart = index }
            } else {
                flushWord(endingAt: index)
                flushCJK()
            }
        }
        flushWord(endingAt: text.endIndex)
        flushCJK()
        return tokens
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x3040 && v <= 0x30FF)
    }
}
