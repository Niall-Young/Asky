import CryptoKit
import Foundation

public struct MemoryLineAddress: Sendable {
    public let lineNumber: Int
    public let raw: String
    public let section: String?
    public var parsed: ParsedMemoryBullet { MemoryLineKindParser.parse(raw) }
    public var id: String {
        let bytes = Data(raw.trimmingCharacters(in: .whitespaces).utf8)
        let hash = SHA256.hash(data: bytes).prefix(2).map { String(format: "%02x", $0) }.joined()
        return "L\(lineNumber)#\(hash)"
    }

    public static func entries(in text: String, file: String) -> [Self] {
        var section: String?
        var metadata = false
        var result = [Self]()
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if i == 0 && line == "---" { metadata = true; continue }
            if metadata {
                if line == "---" { metadata = false }
                continue
            }
            if line.hasPrefix("## ") { section = String(line.dropFirst(3)) }
            guard line.hasPrefix("- ") else { continue }
            if file == MarkdownMemoryFolder.indexName, section == "Topic Files" || section == "主题文件",
               line.hasPrefix("- ["), line.contains("](") { continue }
            result.append(Self(lineNumber: i + 1, raw: raw, section: section))
        }
        return result
    }
}

public enum MemoryPutBackGuard {
    /// Match occurrences, not just values. A surviving duplicate cannot hide a missing copy.
    public static func putBackDroppedLines(
        before: String, after: String, file: String,
        authorizedRemovals: Set<String> = [], relocatedLines: Set<String> = []
    ) -> (reconciled: String, restoredLines: [String]) {
        guard before != after else { return (after, []) }
        let old = MemoryLineAddress.entries(in: before, file: file)
        let current = MemoryLineAddress.entries(in: after, file: file)
        var available = Dictionary(grouping: current.reversed(), by: \.raw)
        var lines = after.components(separatedBy: "\n")
        var restored = [String]()
        var insertedAt = [Int]()
        var anchor: Int?
        var section: String?
        for entry in old {
            if entry.section != section {
                section = entry.section
                anchor = nil
            }
            let key = "\(file):\(entry.id)"
            if [key, entry.id, entry.raw].contains(where: { authorizedRemovals.contains($0) || relocatedLines.contains($0) }) {
                continue
            }
            if let match = available[entry.raw]?.popLast() {
                var position = match.lineNumber - 1
                for shift in insertedAt where shift <= position { position += 1 }
                anchor = position
                continue
            }
            if anchor == nil {
                if let section {
                    let heading = "## " + section
                    if let i = lines.firstIndex(of: heading) {
                        anchor = i
                    } else {
                        lines.append(heading)
                        anchor = lines.count - 1
                    }
                } else {
                    anchor = lines.firstIndex(where: { $0.hasPrefix("# ") })
                        ?? (lines.first == "---" ? lines.dropFirst().firstIndex(of: "---") : nil)
                }
            }
            let index = min((anchor ?? -1) + 1, lines.count)
            lines.insert(entry.raw, at: index)
            insertedAt.append(index)
            restored.append(entry.raw)
            anchor = index
        }
        return (lines.joined(separator: "\n"), restored)
    }
}

extension MarkdownMemoryFolder {
    /// Exact single-bullet edits only. Headings, frontmatter and adjacent facts are never valid targets.
    static func matchingEntry(_ old: String, in text: String, file: String) throws -> MemoryLineAddress {
        let needle = old.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { throw EditError.empty }
        let matches = MemoryLineAddress.entries(in: text, file: file).filter { $0.raw.contains(needle) }
        guard let match = matches.first else { throw EditError.notFound }
        guard matches.count == 1 else { throw EditError.ambiguous }
        return match
    }

    static func correctedLine(_ entry: MemoryLineAddress, old: String, new: String, source: String?) throws -> String {
        let original = entry.parsed
        let replacement = MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(new))
        guard !replacement.body.isEmpty else { throw EditError.empty }
        let needle = MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(old)).body
        var body = MemoryExtractionSanitizer.unstamped(original.body)
        let range = try uniqueRange(of: needle, in: body)
        body.replaceSubrange(range, with: replacement.body)
        let kind = replacement.hasExplicitTag ? replacement.kind : original.kind
        return "- " + (try MemoryExtractionSanitizer.stamped(kind.canonicalPrefix + body, source: source))
    }
}
