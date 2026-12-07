import Foundation

/// Splits an assistant reply into natural IM-style chat bubbles:
/// - Explicit `<asky-split/>` markers outside fenced code blocks trigger a split (capped at `maxBubbles`).
/// - When `autoSplitLongProse` is enabled and no explicit marker is present, long pure-prose multi-paragraph
///   replies (without headings, lists, blockquotes, images, display math, code fences, or tables) are balanced
///   into 2–3 natural bubbles so conversational summaries read like IM messages rather than walls of text.
/// - Top-level fenced code blocks and Markdown tables are always extracted into their own standalone bubbles
///   so heavy structured blocks render cleanly like dedicated cards.
/// - Replies containing a top-level form (`asky-form` fence or `<asky-form>` XML block) always stay intact in a single bubble.
public enum AgentMessageSplit {
    public static let marker = "<asky-split/>"
    public static let maxBubbles = 4
    static let maxAutoProseBubbles = 3
    /// Visible weight: CJK/full-width = 2, non-space Latin/digit/punctuation = 1 (URLs excluded).
    /// 420 ≈ 210 Chinese characters; 110 ≈ 55 Chinese characters per auto-split bubble.
    static let minAutoProseTotalWeight = 420
    static let minAutoProseBubbleWeight = 110
    static let maxAutoProseRawParagraphs = 12
    static let maxAutoProseHeadings = 4

    public static func split(_ source: String, autoSplitLongProse: Bool = true) -> [String] {
        let cleaned = strippingEmptyFormTags(source)
        let trimmedSource = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else { return [] }

        if containsTopLevelForm(trimmedSource) {
            return [strippingMarkersOutsideFences(trimmedSource)]
        }

        let baseSegments: [String]
        if let explicit = splitByExplicitMarker(cleaned) {
            baseSegments = cap(explicit)
        } else if autoSplitLongProse, let proseParts = splitLongConversationalProse(trimmedSource) {
            baseSegments = proseParts
        } else {
            baseSegments = [trimmedSource]
        }

        return baseSegments.flatMap(extractHeavyBlocks)
    }

    /// Removes split markers and empty form tags from narration text shown before tool calls.
    public static func strippingMarkers(_ source: String) -> String {
        strippingEmptyFormTags(source)
            .replacingOccurrences(of: marker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips empty `<asky-form>` XML tags and empty ` ```asky-form ` fences outside ordinary
    /// fenced code blocks so hallucinated empty protocol tags never leak into stored messages.
    public static func strippingEmptyFormTags(_ source: String) -> String {
        guard source.contains("<asky-form")
                || source.contains("</asky-form>")
                || source.contains("```asky-form") else {
            return source
        }
        let lines = source.components(separatedBy: .newlines)
        var output: [String] = []
        var fenceMarker: (char: Character, length: Int)? = nil
        var insideXMLForm = false
        var strippedAny = false
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let stripped = line.trimmingCharacters(in: .whitespaces)

            if let fence = fenceMarker {
                output.append(line)
                if isClosingFence(stripped, char: fence.char, minLength: fence.length) {
                    fenceMarker = nil
                }
                index += 1
                continue
            }

            // A non-empty `<asky-form>` block is a real form: keep its body and closing tag,
            // otherwise the form would lose its terminator and never become submittable.
            if insideXMLForm {
                output.append(line)
                if stripped == "</asky-form>" { insideXMLForm = false }
                index += 1
                continue
            }

            if let opened = openingFence(stripped) {
                let info = stripped.dropFirst(opened.length).trimmingCharacters(in: .whitespaces).lowercased()
                if opened.length == 3 && info == "asky-form" {
                    var scan = index + 1
                    var bodyHasContent = false
                    var closed = false
                    while scan < lines.count {
                        let candidate = lines[scan].trimmingCharacters(in: .whitespaces)
                        if isClosingFence(candidate, char: opened.char, minLength: opened.length) {
                            closed = true
                            break
                        }
                        if !candidate.isEmpty { bodyHasContent = true }
                        scan += 1
                    }
                    if !bodyHasContent {
                        strippedAny = true
                        index = closed ? scan + 1 : lines.count
                        continue
                    }
                }
                fenceMarker = opened
                output.append(line)
                index += 1
                continue
            }

            if isInlineEmptyFormTag(stripped) || stripped == "</asky-form>" {
                strippedAny = true
                index += 1
                continue
            }

            if stripped == "<asky-form>" {
                var scan = index + 1
                var bodyHasContent = false
                var closed = false
                while scan < lines.count {
                    let candidate = lines[scan].trimmingCharacters(in: .whitespaces)
                    if candidate == "</asky-form>" {
                        closed = true
                        break
                    }
                    if !candidate.isEmpty { bodyHasContent = true }
                    scan += 1
                }
                if !bodyHasContent {
                    strippedAny = true
                    index = closed ? scan + 1 : lines.count
                    continue
                }
                insideXMLForm = true
            }

            output.append(line)
            index += 1
        }

        guard strippedAny else { return source }
        return output.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isInlineEmptyFormTag(_ trimmedLine: String) -> Bool {
        if trimmedLine == "<asky-form/>" || trimmedLine == "<asky-form />" { return true }
        guard trimmedLine.hasPrefix("<asky-form>"), trimmedLine.hasSuffix("</asky-form>") else { return false }
        let start = trimmedLine.index(trimmedLine.startIndex, offsetBy: "<asky-form>".count)
        let end = trimmedLine.index(trimmedLine.endIndex, offsetBy: -"</asky-form>".count)
        return trimmedLine[start..<end].trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func strippingMarkersOutsideFences(_ source: String) -> String {
        guard source.contains(marker) else { return source }
        var output: [String] = []
        var fenceMarker: (char: Character, length: Int)? = nil
        var insideXMLForm = false
        for line in source.components(separatedBy: .newlines) {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if let fence = fenceMarker {
                output.append(line)
                if isClosingFence(stripped, char: fence.char, minLength: fence.length) {
                    fenceMarker = nil
                }
                continue
            }
            // Field lines inside an XML form must never lose characters to marker stripping.
            if insideXMLForm {
                output.append(line)
                if stripped == "</asky-form>" { insideXMLForm = false }
                continue
            }
            if let opened = openingFence(stripped) {
                fenceMarker = opened
                output.append(line)
                continue
            }
            if stripped == "<asky-form>" {
                insideXMLForm = true
                output.append(line)
                continue
            }
            if stripped == marker { continue }
            output.append(line.replacingOccurrences(of: marker, with: ""))
        }
        return output.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cap(_ parts: [String]) -> [String] {
        guard parts.count > maxBubbles else { return parts }
        let head = Array(parts.prefix(maxBubbles - 1))
        let tail = parts.dropFirst(maxBubbles - 1).joined(separator: "\n\n")
        return head + [tail]
    }

    private static func splitByExplicitMarker(_ source: String) -> [String]? {
        guard source.contains(marker) else { return nil }

        var parts: [String] = []
        var currentLines: [String] = []
        var fenceMarker: (char: Character, length: Int)? = nil
        var foundExplicitMarker = false

        let lines = source.components(separatedBy: .newlines)
        for line in lines {
            let stripped = line.trimmingCharacters(in: .whitespaces)

            if let fence = fenceMarker {
                currentLines.append(line)
                if isClosingFence(stripped, char: fence.char, minLength: fence.length) {
                    fenceMarker = nil
                }
                continue
            }

            if let opened = openingFence(stripped) {
                fenceMarker = opened
                currentLines.append(line)
                continue
            }

            if stripped == marker {
                foundExplicitMarker = true
                flush(&currentLines, into: &parts)
                continue
            }

            if line.contains(marker) {
                foundExplicitMarker = true
                let inlineSegments = line.components(separatedBy: marker)
                for (index, segment) in inlineSegments.enumerated() {
                    if index > 0 {
                        flush(&currentLines, into: &parts)
                    }
                    if !segment.trimmingCharacters(in: .whitespaces).isEmpty {
                        currentLines.append(segment)
                    }
                }
                continue
            }

            currentLines.append(line)
        }
        guard foundExplicitMarker else { return nil }
        flush(&currentLines, into: &parts)
        return parts.isEmpty ? nil : parts
    }

    /// True when the reply carries a top-level form in either legal syntax: an `asky-form`
    /// fence or an `<asky-form>` XML block. Empty tags are already removed by `split`.
    private static func containsTopLevelForm(_ source: String) -> Bool {
        var fenceMarker: (char: Character, length: Int)? = nil
        for line in source.components(separatedBy: .newlines) {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if let fence = fenceMarker {
                if isClosingFence(stripped, char: fence.char, minLength: fence.length) {
                    fenceMarker = nil
                }
                continue
            }
            if stripped == "<asky-form>" { return true }
            if let opened = openingFence(stripped) {
                let info = stripped.dropFirst(opened.length).trimmingCharacters(in: .whitespaces).lowercased()
                if opened.length == 3 && info == "asky-form" {
                    return true
                }
                fenceMarker = opened
            }
        }
        return false
    }

    private static func extractHeavyBlocks(_ segment: String) -> [String] {
        let lines = segment.components(separatedBy: .newlines)
        var parts: [String] = []
        var proseLines: [String] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let stripped = line.trimmingCharacters(in: .whitespaces)

            // Top-level fenced code block (not indented inside a list item).
            if leadingSpaceCount(line) < 2, let opened = openingFence(stripped) {
                flush(&proseLines, into: &parts)
                var blockLines = [line]
                index += 1
                while index < lines.count {
                    let candidate = lines[index]
                    blockLines.append(candidate)
                    let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                    index += 1
                    if isClosingFence(candidateTrimmed, char: opened.char, minLength: opened.length) {
                        break
                    }
                }
                flush(&blockLines, into: &parts)
                continue
            }

            // Top-level GFM pipe table (header row + delimiter row + optional body rows).
            if index + 1 < lines.count,
               let tableEnd = topLevelTableEndIndex(in: lines, startingAt: index) {
                flush(&proseLines, into: &parts)
                var tableLines = Array(lines[index..<tableEnd])
                flush(&tableLines, into: &parts)
                index = tableEnd
                continue
            }

            proseLines.append(line)
            index += 1
        }

        flush(&proseLines, into: &parts)
        return parts
    }

    private static func leadingSpaceCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 4 }
            else { break }
        }
        return count
    }

    private static func topLevelTableEndIndex(in lines: [String], startingAt start: Int) -> Int? {
        guard start + 1 < lines.count else { return nil }
        let headerLine = lines[start]
        let delimiterLine = lines[start + 1]
        guard leadingSpaceCount(headerLine) < 2, leadingSpaceCount(delimiterLine) < 2 else { return nil }

        let trimmedHeader = headerLine.trimmingCharacters(in: .whitespaces)
        guard !trimmedHeader.isEmpty,
              trimmedHeader.contains("|"),
              !trimmedHeader.hasPrefix(">"),
              !trimmedHeader.hasPrefix("#"),
              !isListPrefix(trimmedHeader) else {
            return nil
        }

        guard let delimiterColumns = tableDelimiterColumnCount(delimiterLine),
              delimiterColumns > 0,
              tableRowColumnCount(trimmedHeader) == delimiterColumns else {
            return nil
        }

        var end = start + 2
        while end < lines.count {
            let row = lines[end]
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  leadingSpaceCount(row) < 2,
                  trimmed.contains("|"),
                  openingFence(trimmed) == nil,
                  !trimmed.hasPrefix(">"),
                  !trimmed.hasPrefix("#"),
                  !isThematicBreak(trimmed) else {
                break
            }
            end += 1
        }
        return end
    }

    private static func tableDelimiterColumnCount(_ line: String) -> Int? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.contains("-"), trimmed.contains("|") else { return nil }
        for ch in trimmed {
            guard ch == "|" || ch == "-" || ch == ":" || ch == " " || ch == "\t" else { return nil }
        }
        let cells = splitTableCells(trimmed)
        guard !cells.isEmpty else { return nil }
        for cell in cells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            var body = c[...]
            if body.first == ":" { body = body.dropFirst() }
            if body.last == ":" { body = body.dropLast() }
            guard !body.isEmpty, body.allSatisfy({ $0 == "-" }) else { return nil }
        }
        return cells.count
    }

    private static func tableRowColumnCount(_ trimmedLine: String) -> Int {
        splitTableCells(trimmedLine).count
    }

    private static func splitTableCells(_ trimmedLine: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in trimmedLine {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                current.append(ch)
                escaped = true
            } else if ch == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current)
        if trimmedLine.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if trimmedLine.hasSuffix("|"), !trimmedLine.hasSuffix("\\|"), !cells.isEmpty { cells.removeLast() }
        return cells
    }

    private static func isListPrefix(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") { return true }
        var idx = trimmed.startIndex
        var digits = 0
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber {
            digits += 1
            idx = trimmed.index(after: idx)
        }
        guard digits > 0, idx < trimmed.endIndex, trimmed[idx] == "." || trimmed[idx] == ")" else { return false }
        let next = trimmed.index(after: idx)
        return next < trimmed.endIndex && trimmed[next] == " "
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func flush(_ lines: inout [String], into parts: inout [String]) {
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        lines.removeAll(keepingCapacity: true)
        if !text.isEmpty {
            parts.append(text)
        }
    }

    private static func openingFence(_ trimmedLine: String) -> (char: Character, length: Int)? {
        guard let first = trimmedLine.first, first == "`" || first == "~" else { return nil }
        let count = trimmedLine.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = trimmedLine.dropFirst(count)
        if first == "`" && rest.contains("`") { return nil }
        return (first, count)
    }

    private static func isClosingFence(_ trimmedLine: String, char: Character, minLength: Int) -> Bool {
        let count = trimmedLine.prefix(while: { $0 == char }).count
        guard count >= minLength else { return false }
        return trimmedLine.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Long Conversational Prose Heuristic

    private enum ProseParagraphKind {
        case heading
        case headingWithBody
        case prose
    }

    private static func splitLongConversationalProse(_ source: String) -> [String]? {
        let lines = source.components(separatedBy: .newlines)
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if openingFence(trimmed) != nil { return nil }
            if index + 1 < lines.count, topLevelTableEndIndex(in: lines, startingAt: index) != nil {
                return nil
            }
        }

        var paragraphs: [String] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current.joined(separator: "\n"))
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            paragraphs.append(current.joined(separator: "\n"))
        }

        guard paragraphs.count >= 2, paragraphs.count <= maxAutoProseRawParagraphs else { return nil }

        var classified: [(text: String, kind: ProseParagraphKind)] = []
        classified.reserveCapacity(paragraphs.count)
        for paragraph in paragraphs {
            guard let kind = classifyConversationalParagraph(paragraph) else { return nil }
            classified.append((paragraph, kind))
        }

        let headingCount = classified.reduce(0) { count, entry in
            count + (entry.kind == .prose ? 0 : 1)
        }

        let semanticUnits: [String]
        if headingCount > 0 {
            guard headingCount <= maxAutoProseHeadings else { return nil }
            guard let sections = groupHeadingSections(classified) else { return nil }
            semanticUnits = sections
        } else {
            // Keep lead-in paragraphs ending with a colon attached to the paragraph they introduce.
            var mergedParagraphs: [String] = []
            var pendingPrefix: String? = nil
            for (idx, paragraph) in paragraphs.enumerated() {
                let combined = pendingPrefix.map { $0 + "\n\n" + paragraph } ?? paragraph
                pendingPrefix = nil
                let trimmedEnd = combined.trimmingCharacters(in: .whitespacesAndNewlines)
                if idx < paragraphs.count - 1, trimmedEnd.hasSuffix(":") || trimmedEnd.hasSuffix("：") {
                    pendingPrefix = combined
                } else {
                    mergedParagraphs.append(combined)
                }
            }
            if let leftover = pendingPrefix {
                mergedParagraphs.append(leftover)
            }
            semanticUnits = mergedParagraphs
        }

        guard semanticUnits.count >= 2 else { return nil }

        var groups = semanticUnits.map { (text: $0, weight: visibleProseWeight($0)) }
        let totalWeight = groups.reduce(0) { $0 + $1.weight }
        guard totalWeight >= minAutoProseTotalWeight else { return nil }

        // Merge overly short fragments into their lighter adjacent neighbor.
        while groups.count > 1,
              let smallestIdx = groups.indices.min(by: { groups[$0].weight < groups[$1].weight }),
              groups[smallestIdx].weight < minAutoProseBubbleWeight {
            let mergeLeft: Bool
            if smallestIdx == 0 {
                mergeLeft = false
            } else if smallestIdx == groups.count - 1 {
                mergeLeft = true
            } else {
                mergeLeft = groups[smallestIdx - 1].weight <= groups[smallestIdx + 1].weight
            }
            let targetIdx = mergeLeft ? smallestIdx - 1 : smallestIdx
            let combined = (
                text: groups[targetIdx].text + "\n\n" + groups[targetIdx + 1].text,
                weight: groups[targetIdx].weight + groups[targetIdx + 1].weight
            )
            groups.replaceSubrange(targetIdx...(targetIdx + 1), with: [combined])
        }

        // Balance down to at most `maxAutoProseBubbles` by merging the lightest adjacent pair.
        while groups.count > maxAutoProseBubbles {
            var bestPair = 0
            var bestWeight = Int.max
            for i in 0..<(groups.count - 1) {
                let pairWeight = groups[i].weight + groups[i + 1].weight
                if pairWeight < bestWeight {
                    bestWeight = pairWeight
                    bestPair = i
                }
            }
            let combined = (
                text: groups[bestPair].text + "\n\n" + groups[bestPair + 1].text,
                weight: bestWeight
            )
            groups.replaceSubrange(bestPair...(bestPair + 1), with: [combined])
        }

        guard groups.count >= 2,
              groups.allSatisfy({ $0.weight >= minAutoProseBubbleWeight }) else {
            return nil
        }
        return groups.map(\.text)
    }

    private static func groupHeadingSections(_ classified: [(text: String, kind: ProseParagraphKind)]) -> [String]? {
        var sections: [String] = []
        var currentParts: [String] = []
        var awaitingHeadingBody = false

        for entry in classified {
            switch entry.kind {
            case .heading:
                // Reject empty headings stacked back-to-back without body prose.
                if awaitingHeadingBody { return nil }
                if !currentParts.isEmpty {
                    sections.append(currentParts.joined(separator: "\n\n"))
                    currentParts.removeAll(keepingCapacity: true)
                }
                currentParts.append(entry.text)
                awaitingHeadingBody = true
            case .headingWithBody:
                if awaitingHeadingBody { return nil }
                if !currentParts.isEmpty {
                    sections.append(currentParts.joined(separator: "\n\n"))
                    currentParts.removeAll(keepingCapacity: true)
                }
                currentParts.append(entry.text)
                awaitingHeadingBody = false
            case .prose:
                currentParts.append(entry.text)
                awaitingHeadingBody = false
            }
        }

        // Reject a trailing orphan heading with no body prose.
        if awaitingHeadingBody { return nil }
        if !currentParts.isEmpty {
            sections.append(currentParts.joined(separator: "\n\n"))
        }
        return sections.count >= 2 ? sections : nil
    }

    private static func classifyConversationalParagraph(_ paragraph: String) -> ProseParagraphKind? {
        if paragraph.contains("![") || paragraph.contains("$$") || paragraph.contains("\\[") {
            return nil
        }
        let lines = paragraph.components(separatedBy: .newlines)
        // More than 2 hard-wrapped lines inside one paragraph usually indicates poetry, key-value rows, or structured specs.
        guard lines.count <= 2 else { return nil }

        if lines.count == 1 {
            let trimmed = lines[0].trimmingCharacters(in: .whitespaces)
            if isSectionHeadingLine(trimmed) { return .heading }
            return isNonProseLine(trimmed) ? nil : .prose
        }

        let first = lines[0].trimmingCharacters(in: .whitespaces)
        let second = lines[1].trimmingCharacters(in: .whitespaces)
        if isSectionHeadingLine(first) {
            guard !isSectionHeadingLine(second), !isNonProseLine(second) else { return nil }
            return .headingWithBody
        }
        guard !isSectionHeadingLine(second), !isNonProseLine(first), !isNonProseLine(second) else {
            return nil
        }
        return .prose
    }

    private static func isSectionHeadingLine(_ trimmed: String) -> Bool {
        isATXHeading(trimmed) || (trimmed.count <= 40 && isStandaloneBoldHeading(trimmed))
    }

    private static func isNonProseLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        return isSetextUnderline(trimmed)
            || isStructuredListPrefix(trimmed)
            || trimmed.hasPrefix(">")
            || isThematicBreak(trimmed)
    }

    private static func isATXHeading(_ trimmed: String) -> Bool {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return false }
        let rest = trimmed.dropFirst(hashes)
        return rest.first == " " || rest.first == "\t"
    }

    private static func isSetextUnderline(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3, let first = trimmed.first, first == "=" || first == "-" else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private static func isStructuredListPrefix(_ trimmed: String) -> Bool {
        if isListPrefix(trimmed) { return true }
        // Chinese numbered list: "1、" / "2、"
        var idx = trimmed.startIndex
        var digits = 0
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber {
            digits += 1
            idx = trimmed.index(after: idx)
        }
        if digits > 0, idx < trimmed.endIndex, trimmed[idx] == "、" {
            return true
        }
        // Parenthesized index "(1)" / "（1）" / "（一）" or circled numbers "①"..."⑩"
        if let first = trimmed.first {
            if ("①"..."⑩").contains(first) { return true }
            if first == "(" || first == "（" {
                let closing: Character = first == "(" ? ")" : "）"
                if let closeIdx = trimmed.dropFirst().firstIndex(of: closing) {
                    let inner = trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx]
                    if !inner.isEmpty, inner.count <= 3,
                       inner.allSatisfy({ ($0.isASCII && $0.isNumber) || "一二三四五六七八九十".contains($0) }) {
                        return true
                    }
                }
            }
            if "一二三四五六七八九十".contains(first) {
                let next = trimmed.index(after: trimmed.startIndex)
                if next < trimmed.endIndex, "、.．".contains(trimmed[next]) {
                    return true
                }
            }
        }
        return false
    }

    private static func isStandaloneBoldHeading(_ trimmed: String) -> Bool {
        guard trimmed.count > 4, trimmed.hasPrefix("**"), trimmed.hasSuffix("**") else { return false }
        let inner = trimmed.dropFirst(2).dropLast(2)
        return !inner.contains("**")
    }

    private static func visibleProseWeight(_ text: String) -> Int {
        var weight = 0
        var i = text.startIndex
        while i < text.endIndex {
            // Strip Markdown links [label](url): omit Asky's [来源](url) citation pills entirely,
            // and count only visible label text for regular inline links.
            if text[i] == "[",
               let closeBracket = text[text.index(after: i)...].firstIndex(of: "]"),
               text.index(after: closeBracket) < text.endIndex,
               text[text.index(after: closeBracket)] == "(" {
                let urlStart = text.index(closeBracket, offsetBy: 2)
                var scan = urlStart
                var depth = 1
                var foundCloseParen: String.Index? = nil
                while scan < text.endIndex {
                    let ch = text[scan]
                    if ch == "\n" { break }
                    if ch == "(" { depth += 1 }
                    else if ch == ")" {
                        depth -= 1
                        if depth == 0 {
                            foundCloseParen = scan
                            break
                        }
                    }
                    scan = text.index(after: scan)
                }
                if let closeParen = foundCloseParen {
                    let label = text[text.index(after: i)..<closeBracket]
                    if label != "来源" {
                        weight += scalarWeight(label)
                    }
                    i = text.index(after: closeParen)
                    continue
                }
            }
            weight += characterWeight(text[i])
            i = text.index(after: i)
        }
        return weight
    }

    private static func scalarWeight(_ slice: Substring) -> Int {
        var total = 0
        for ch in slice {
            total += characterWeight(ch)
        }
        return total
    }

    private static func characterWeight(_ ch: Character) -> Int {
        if ch.isWhitespace { return 0 }
        guard let v = ch.unicodeScalars.first?.value else { return 1 }
        switch v {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF00...0xFFEF:
            return 2
        default:
            return 1
        }
    }
}
