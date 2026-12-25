import Foundation

/// Markdown formatting toolbar / shortcut actions supported by the built-in Notepad.
public enum NotepadMarkdownAction: String, CaseIterable, Sendable {
    case heading1
    case heading2
    case heading3
    case heading
    case bold
    case italic
    case strikethrough
    case inlineCode
    case codeBlock
    case unorderedList
    case orderedList
    case taskList
    case link
}

/// Resulting text and UTF-16 selection range after applying a Markdown formatting action.
public struct NotepadMarkdownEdit: Equatable, Sendable {
    public let text: String
    public let selectedRange: NSRange

    public init(text: String, selectedRange: NSRange) {
        self.text = text
        self.selectedRange = selectedRange
    }
}

/// Pure Markdown formatting engine using UTF-16 `NSRange` compatible with `NSTextView`.
public enum NotepadMarkdownFormatter {
    public static func apply(
        _ action: NotepadMarkdownAction,
        to text: String,
        selectedRange: NSRange
    ) -> NotepadMarkdownEdit {
        let clamped = clampRange(selectedRange, in: text)

        switch action {
        case .bold:
            return applyInline(marker: "**", isItalic: false, to: text, range: clamped)
        case .italic:
            return applyInline(marker: "*", isItalic: true, to: text, range: clamped)
        case .strikethrough:
            return applyInline(marker: "~~", isItalic: false, to: text, range: clamped)
        case .inlineCode:
            return applyInline(marker: "`", isItalic: false, to: text, range: clamped)
        case .codeBlock:
            return applyCodeBlock(to: text, range: clamped)
        case .heading1:
            return applyLinePrefix(.headingLevel(1), to: text, range: clamped)
        case .heading2:
            return applyLinePrefix(.headingLevel(2), to: text, range: clamped)
        case .heading3:
            return applyLinePrefix(.headingLevel(3), to: text, range: clamped)
        case .heading:
            return applyLinePrefix(.headingCycle, to: text, range: clamped)
        case .unorderedList:
            return applyLinePrefix(.unorderedList, to: text, range: clamped)
        case .orderedList:
            return applyLinePrefix(.orderedList, to: text, range: clamped)
        case .taskList:
            return applyLinePrefix(.taskList, to: text, range: clamped)
        case .link:
            return applyLink(to: text, range: clamped)
        }
    }

    // MARK: - Range Clamping

    private static func clampRange(_ range: NSRange, in text: String) -> NSRange {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard range.location != NSNotFound else {
            return NSRange(location: totalLength, length: 0)
        }
        let rawStart = max(0, min(range.location, totalLength))
        let rawEnd = max(rawStart, min(rawStart + max(0, range.length), totalLength))
        if rawStart == rawEnd {
            if rawStart > 0 && rawStart < totalLength {
                let seq = nsText.rangeOfComposedCharacterSequence(at: rawStart)
                if rawStart > seq.location && rawStart < NSMaxRange(seq) {
                    return NSRange(location: NSMaxRange(seq), length: 0)
                }
            }
            return NSRange(location: rawStart, length: 0)
        }
        let alignedStart: Int
        if rawStart > 0 && rawStart < totalLength {
            let seq = nsText.rangeOfComposedCharacterSequence(at: rawStart)
            alignedStart = rawStart > seq.location ? seq.location : rawStart
        } else {
            alignedStart = rawStart
        }
        let alignedEnd: Int
        if rawEnd > 0 && rawEnd < totalLength {
            let seq = nsText.rangeOfComposedCharacterSequence(at: rawEnd)
            alignedEnd = rawEnd > seq.location ? NSMaxRange(seq) : rawEnd
        } else {
            alignedEnd = rawEnd
        }
        return NSRange(location: alignedStart, length: max(0, alignedEnd - alignedStart))
    }

    // MARK: - Inline Styles

    private static func applyInline(
        marker: String,
        isItalic: Bool,
        to text: String,
        range: NSRange
    ) -> NotepadMarkdownEdit {
        let nsText = text as NSString
        let totalLength = nsText.length
        let markerLength = (marker as NSString).length

        // Collapsed cursor: toggle empty paired markers if caret sits directly between them,
        // otherwise insert paired markers and place caret between them.
        if range.length == 0 {
            if isImmediatelySurrounded(
                marker: marker,
                isItalic: isItalic,
                nsText: nsText,
                range: range,
                totalLength: totalLength
            ) {
                let outerRange = NSRange(location: range.location - markerLength, length: markerLength * 2)
                let updated = nsText.replacingCharacters(in: outerRange, with: "")
                return NotepadMarkdownEdit(
                    text: updated,
                    selectedRange: NSRange(location: range.location - markerLength, length: 0)
                )
            }
            let insertion = marker + marker
            let updated = nsText.replacingCharacters(in: range, with: insertion)
            return NotepadMarkdownEdit(
                text: updated,
                selectedRange: NSRange(location: range.location + markerLength, length: 0)
            )
        }

        let selectedText = nsText.substring(with: range)

        // 1. Unwrap when markers immediately surround the selection.
        if isImmediatelySurrounded(
            marker: marker,
            isItalic: isItalic,
            nsText: nsText,
            range: range,
            totalLength: totalLength
        ) {
            let outerRange = NSRange(
                location: range.location - markerLength,
                length: range.length + markerLength * 2
            )
            let updated = nsText.replacingCharacters(in: outerRange, with: selectedText)
            return NotepadMarkdownEdit(
                text: updated,
                selectedRange: NSRange(location: range.location - markerLength, length: range.length)
            )
        }

        // 2. Unwrap when the selection itself includes leading and trailing markers.
        if isWrappedInsideSelection(
            marker: marker,
            isItalic: isItalic,
            selectedText: selectedText,
            nsText: nsText,
            range: range
        ) {
            let innerRange = NSRange(
                location: range.location + markerLength,
                length: range.length - markerLength * 2
            )
            let innerText = nsText.substring(with: innerRange)
            let updated = nsText.replacingCharacters(in: range, with: innerText)
            return NotepadMarkdownEdit(
                text: updated,
                selectedRange: NSRange(location: range.location, length: innerRange.length)
            )
        }

        // 2b. Unwrap when selection partially grabbed one hidden delimiter (common when dragging
        // across collapsed `**` / `*` / `~~` / `` ` `` syntax).
        let end = NSMaxRange(range)
        if range.length > markerLength {
            let selectedNS = selectedText as NSString
            if selectedNS.hasPrefix(marker), end + markerLength <= totalLength,
               nsText.substring(with: NSRange(location: end, length: markerLength)) == marker {
                let innerRange = NSRange(location: range.location + markerLength, length: range.length - markerLength)
                if isImmediatelySurrounded(marker: marker, isItalic: isItalic, nsText: nsText,
                                           range: innerRange, totalLength: totalLength) {
                    let outerRange = NSRange(location: range.location, length: range.length + markerLength)
                    let innerText = nsText.substring(with: innerRange)
                    let updated = nsText.replacingCharacters(in: outerRange, with: innerText)
                    return NotepadMarkdownEdit(
                        text: updated,
                        selectedRange: NSRange(location: range.location, length: innerRange.length)
                    )
                }
            }
            if selectedNS.hasSuffix(marker), range.location >= markerLength,
               nsText.substring(with: NSRange(location: range.location - markerLength, length: markerLength)) == marker {
                let innerRange = NSRange(location: range.location, length: range.length - markerLength)
                if isImmediatelySurrounded(marker: marker, isItalic: isItalic, nsText: nsText,
                                           range: innerRange, totalLength: totalLength) {
                    let outerRange = NSRange(location: range.location - markerLength, length: range.length + markerLength)
                    let innerText = nsText.substring(with: innerRange)
                    let updated = nsText.replacingCharacters(in: outerRange, with: innerText)
                    return NotepadMarkdownEdit(
                        text: updated,
                        selectedRange: NSRange(location: range.location - markerLength, length: innerRange.length)
                    )
                }
            }
        }

        // 3. Wrap selection and keep inner text selected.
        let replacement = marker + selectedText + marker
        let updated = nsText.replacingCharacters(in: range, with: replacement)
        return NotepadMarkdownEdit(
            text: updated,
            selectedRange: NSRange(location: range.location + markerLength, length: range.length)
        )
    }

    private static func isImmediatelySurrounded(
        marker: String,
        isItalic: Bool,
        nsText: NSString,
        range: NSRange,
        totalLength: Int
    ) -> Bool {
        let markerLength = (marker as NSString).length
        let end = NSMaxRange(range)
        guard range.location >= markerLength, end + markerLength <= totalLength else {
            return false
        }
        let before = nsText.substring(with: NSRange(location: range.location - markerLength, length: markerLength))
        let after = nsText.substring(with: NSRange(location: end, length: markerLength))
        guard before == marker, after == marker else { return false }

        if isItalic {
            let leftStars = countRepeating(unit: 0x2A /* '*' */, backwardFrom: range.location, in: nsText)
            let rightStars = countRepeating(unit: 0x2A /* '*' */, forwardFrom: end, in: nsText)
            return leftStars % 2 == 1 && rightStars % 2 == 1
        }
        if marker == "`" {
            let leftTicks = countRepeating(unit: 0x60 /* '`' */, backwardFrom: range.location, in: nsText)
            let rightTicks = countRepeating(unit: 0x60 /* '`' */, forwardFrom: end, in: nsText)
            return leftTicks == 1 && rightTicks == 1
        }
        return true
    }

    private static func isWrappedInsideSelection(
        marker: String,
        isItalic: Bool,
        selectedText: String,
        nsText: NSString,
        range: NSRange
    ) -> Bool {
        let markerLength = (marker as NSString).length
        guard range.length >= markerLength * 2 else { return false }
        let selectedNS = selectedText as NSString
        guard selectedNS.hasPrefix(marker), selectedNS.hasSuffix(marker) else { return false }

        if isItalic {
            let leftStars = countRepeating(unit: 0x2A /* '*' */, forwardFrom: range.location, in: nsText, limit: NSMaxRange(range))
            let rightStars = countRepeating(unit: 0x2A /* '*' */, backwardFrom: NSMaxRange(range), in: nsText, limit: range.location)
            guard leftStars % 2 == 1 && rightStars % 2 == 1 else { return false }
        }
        if marker == "`" {
            let leftTicks = countRepeating(unit: 0x60 /* '`' */, forwardFrom: range.location, in: nsText, limit: NSMaxRange(range))
            let rightTicks = countRepeating(unit: 0x60 /* '`' */, backwardFrom: NSMaxRange(range), in: nsText, limit: range.location)
            guard leftTicks == 1 && rightTicks == 1 else { return false }
        }

        let innerLength = range.length - markerLength * 2
        if innerLength > 0 {
            let inner = selectedNS.substring(with: NSRange(location: markerLength, length: innerLength))
            if !isItalic, inner.contains(marker) {
                return false
            }
        }
        return true
    }

    private static func countRepeating(
        unit: unichar,
        backwardFrom position: Int,
        in nsText: NSString,
        limit: Int = 0
    ) -> Int {
        var count = 0
        var idx = position - 1
        while idx >= limit, nsText.character(at: idx) == unit {
            count += 1
            idx -= 1
        }
        return count
    }

    private static func countRepeating(
        unit: unichar,
        forwardFrom position: Int,
        in nsText: NSString,
        limit: Int? = nil
    ) -> Int {
        let upper = limit ?? nsText.length
        var count = 0
        var idx = position
        while idx < upper, nsText.character(at: idx) == unit {
            count += 1
            idx += 1
        }
        return count
    }

    // MARK: - Code Block

    private static func applyCodeBlock(to text: String, range: NSRange) -> NotepadMarkdownEdit {
        let nsText = text as NSString
        let totalLength = nsText.length
        let end = NSMaxRange(range)

        if range.length > 0 {
            let selectedText = nsText.substring(with: range)

            // Unwrap if immediately surrounded by ```\n and \n```.
            let openFence = "```\n"
            let closeFence = "\n```"
            let openLen = (openFence as NSString).length
            let closeLen = (closeFence as NSString).length
            if range.location >= openLen,
               end + closeLen <= totalLength,
               nsText.substring(with: NSRange(location: range.location - openLen, length: openLen)) == openFence,
               nsText.substring(with: NSRange(location: end, length: closeLen)) == closeFence {
                let outerRange = NSRange(
                    location: range.location - openLen,
                    length: range.length + openLen + closeLen
                )
                let updated = nsText.replacingCharacters(in: outerRange, with: selectedText)
                return NotepadMarkdownEdit(
                    text: updated,
                    selectedRange: NSRange(location: range.location - openLen, length: range.length)
                )
            }

            // Unwrap if selection itself is a fenced code block (```\n...\n```).
            if selectedText.hasPrefix(openFence), selectedText.hasSuffix(closeFence),
               range.length >= openLen + closeLen {
                let innerRange = NSRange(
                    location: range.location + openLen,
                    length: range.length - openLen - closeLen
                )
                let inner = nsText.substring(with: innerRange)
                let updated = nsText.replacingCharacters(in: range, with: inner)
                return NotepadMarkdownEdit(
                    text: updated,
                    selectedRange: NSRange(location: range.location, length: innerRange.length)
                )
            }

            let needsLeadingNewline = range.location > 0 && !isNewlineUnit(nsText.character(at: range.location - 1))
            let needsTrailingNewline = end < totalLength && !isNewlineUnit(nsText.character(at: end))
            let prefix = (needsLeadingNewline ? "\n" : "") + "```\n"
            let suffix = "\n```" + (needsTrailingNewline ? "\n" : "")
            let replacement = prefix + selectedText + suffix
            let updated = nsText.replacingCharacters(in: range, with: replacement)
            return NotepadMarkdownEdit(
                text: updated,
                selectedRange: NSRange(
                    location: range.location + (prefix as NSString).length,
                    length: range.length
                )
            )
        }

        // Empty selection: insert fenced block on its own lines with caret on the inner line.
        let needsLeadingNewline = range.location > 0 && !isNewlineUnit(nsText.character(at: range.location - 1))
        let needsTrailingNewline = end < totalLength && !isNewlineUnit(nsText.character(at: end))
        let prefix = (needsLeadingNewline ? "\n" : "") + "```\n"
        let suffix = "\n```" + (needsTrailingNewline ? "\n" : "")
        let replacement = prefix + suffix
        let updated = nsText.replacingCharacters(in: range, with: replacement)
        return NotepadMarkdownEdit(
            text: updated,
            selectedRange: NSRange(location: range.location + (prefix as NSString).length, length: 0)
        )
    }

    private static func isNewlineUnit(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D
    }

    // MARK: - Line Prefix Actions

    private enum LinePrefixKind {
        case headingLevel(Int)
        case headingCycle
        case unorderedList
        case orderedList
        case taskList
    }

    private enum ExistingBlockPrefix: Equatable {
        case none
        case heading(level: Int, utf16Length: Int)
        case unorderedList(utf16Length: Int)
        case orderedList(utf16Length: Int)
        case taskList(utf16Length: Int)

        var utf16Length: Int {
            switch self {
            case .none: 0
            case .heading(_, let len),
                 .unorderedList(let len),
                 .orderedList(let len),
                 .taskList(let len):
                len
            }
        }
    }

    private struct LineRecord {
        let contentRange: NSRange
        let fullRange: NSRange
        let text: String
        let lineEnding: String
        let indentUTF16Length: Int
        let existingPrefix: ExistingBlockPrefix
    }

    private static func applyLinePrefix(
        _ kind: LinePrefixKind,
        to text: String,
        range: NSRange
    ) -> NotepadMarkdownEdit {
        let records = parseLines(in: text)
        let touched = touchedLineIndices(for: range, in: records)
        let touchedRecords = touched.map { records[$0] }

        // When multiple lines are touched and at least one is non-empty, skip completely blank lines.
        let hasNonEmpty = touchedRecords.contains { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let targetIndices: [Int]
        if touched.count > 1 && hasNonEmpty {
            targetIndices = touched.filter { !records[$0].text.trimmingCharacters(in: .whitespaces).isEmpty }
        } else {
            targetIndices = Array(touched)
        }

        let targetRecords = targetIndices.map { records[$0] }
        let toggleOff: Bool
        let cycleTargetLevel: Int?

        switch kind {
        case .headingLevel(let level):
            toggleOff = targetRecords.allSatisfy {
                if case .heading(let existing, _) = $0.existingPrefix { return existing == level }
                return false
            }
            cycleTargetLevel = level
        case .headingCycle:
            let levels: [Int?] = targetRecords.map {
                if case .heading(let level, _) = $0.existingPrefix { return level }
                return nil
            }
            if let first = levels.first, let level = first, levels.allSatisfy({ $0 == level }) {
                if level >= 3 {
                    toggleOff = true
                    cycleTargetLevel = nil
                } else {
                    toggleOff = false
                    cycleTargetLevel = level + 1
                }
            } else {
                toggleOff = false
                cycleTargetLevel = 1
            }
        case .unorderedList:
            toggleOff = targetRecords.allSatisfy {
                if case .unorderedList = $0.existingPrefix { return true }
                return false
            }
            cycleTargetLevel = nil
        case .orderedList:
            toggleOff = targetRecords.allSatisfy {
                if case .orderedList = $0.existingPrefix { return true }
                return false
            }
            cycleTargetLevel = nil
        case .taskList:
            toggleOff = targetRecords.allSatisfy {
                if case .taskList = $0.existingPrefix { return true }
                return false
            }
            cycleTargetLevel = nil
        }

        let targetSet = Set(targetIndices)
        var updatedLines = records.map(\.text)
        var lineDeltas = Array(repeating: 0, count: records.count)
        var newPrefixLengths = records.map(\.existingPrefix.utf16Length)
        var orderCounter = 1

        for idx in targetIndices {
            let record = records[idx]
            let lineNS = record.text as NSString
            let indent = lineNS.substring(to: record.indentUTF16Length)
            let oldPrefixLen = record.existingPrefix.utf16Length
            let remainder = lineNS.substring(from: record.indentUTF16Length + oldPrefixLen)

            let newPrefix: String
            if toggleOff {
                newPrefix = ""
            } else {
                switch kind {
                case .headingLevel(let level):
                    newPrefix = String(repeating: "#", count: level) + " "
                case .headingCycle:
                    let level = cycleTargetLevel ?? 1
                    newPrefix = String(repeating: "#", count: level) + " "
                case .unorderedList:
                    newPrefix = "- "
                case .orderedList:
                    newPrefix = "\(orderCounter). "
                    orderCounter += 1
                case .taskList:
                    newPrefix = "- [ ] "
                }
            }

            let newLine = indent + newPrefix + remainder
            updatedLines[idx] = newLine
            let newPrefixUTF16 = (newPrefix as NSString).length
            newPrefixLengths[idx] = newPrefixUTF16
            lineDeltas[idx] = newPrefixUTF16 - oldPrefixLen
        }

        var result = ""
        result.reserveCapacity(text.count + 32)
        for idx in records.indices {
            result.append(updatedLines[idx])
            result.append(records[idx].lineEnding)
        }

        let mappedSelection = mapSelectionAfterLineEdits(
            range: range,
            records: records,
            targetSet: targetSet,
            lineDeltas: lineDeltas,
            newPrefixLengths: newPrefixLengths,
            touched: touched
        )
        return NotepadMarkdownEdit(text: result, selectedRange: mappedSelection)
    }

    private static func mapSelectionAfterLineEdits(
        range: NSRange,
        records: [LineRecord],
        targetSet: Set<Int>,
        lineDeltas: [Int],
        newPrefixLengths: [Int],
        touched: ClosedRange<Int>
    ) -> NSRange {
        func cumulativeDelta(before lineIndex: Int) -> Int {
            guard lineIndex > 0 else { return 0 }
            var total = 0
            for i in 0..<lineIndex {
                total += lineDeltas[i]
            }
            return total
        }

        func mapOffset(_ offset: Int, on lineIndex: Int) -> Int {
            let record = records[lineIndex]
            let priorDelta = cumulativeDelta(before: lineIndex)
            guard targetSet.contains(lineIndex) else {
                return offset + priorDelta
            }
            let changeStart = record.contentRange.location + record.indentUTF16Length
            let oldPrefixEnd = changeStart + record.existingPrefix.utf16Length
            let newPrefixEnd = changeStart + newPrefixLengths[lineIndex]
            if offset < changeStart {
                return offset + priorDelta
            } else if offset < oldPrefixEnd {
                return newPrefixEnd + priorDelta
            } else {
                return offset + priorDelta + lineDeltas[lineIndex]
            }
        }

        if range.length == 0 {
            let lineIndex = touched.lowerBound
            let newCaret = mapOffset(range.location, on: lineIndex)
            return NSRange(location: max(0, newCaret), length: 0)
        }

        let startLine = touched.lowerBound
        let endLine = touched.upperBound
        let oldEnd = NSMaxRange(range)

        let newStart: Int
        if startLine < endLine && range.location == records[startLine].contentRange.location {
            // Keep whole multi-line selections anchored at the start of the first touched line.
            newStart = range.location + cumulativeDelta(before: startLine)
        } else {
            newStart = mapOffset(range.location, on: startLine)
        }

        let newEnd: Int
        if oldEnd > NSMaxRange(records[endLine].contentRange) {
            // Selection ended after the line's trailing newline.
            newEnd = oldEnd + cumulativeDelta(before: endLine) + lineDeltas[endLine]
        } else {
            newEnd = mapOffset(oldEnd, on: endLine)
        }

        let safeStart = max(0, newStart)
        let safeLength = max(0, newEnd - safeStart)
        return NSRange(location: safeStart, length: safeLength)
    }

    private static func parseLines(in text: String) -> [LineRecord] {
        let nsText = text as NSString
        let totalLength = nsText.length
        if totalLength == 0 {
            return [
                LineRecord(
                    contentRange: NSRange(location: 0, length: 0),
                    fullRange: NSRange(location: 0, length: 0),
                    text: "",
                    lineEnding: "",
                    indentUTF16Length: 0,
                    existingPrefix: .none
                )
            ]
        }

        var records: [LineRecord] = []
        var lineStart = 0

        while lineStart < totalLength {
            var idx = lineStart
            var endingLength = 0
            while idx < totalLength {
                let unit = nsText.character(at: idx)
                if unit == 0x0D { // '\r'
                    endingLength = (idx + 1 < totalLength && nsText.character(at: idx + 1) == 0x0A) ? 2 : 1
                    break
                } else if unit == 0x0A { // '\n'
                    endingLength = 1
                    break
                }
                idx += 1
            }

            let contentRange = NSRange(location: lineStart, length: idx - lineStart)
            let fullRange = NSRange(location: lineStart, length: (idx - lineStart) + endingLength)
            let lineText = nsText.substring(with: contentRange)
            let lineEnding = endingLength > 0 ? nsText.substring(with: NSRange(location: idx, length: endingLength)) : ""
            let (indentLen, prefix) = parsePrefix(in: lineText)

            records.append(
                LineRecord(
                    contentRange: contentRange,
                    fullRange: fullRange,
                    text: lineText,
                    lineEnding: lineEnding,
                    indentUTF16Length: indentLen,
                    existingPrefix: prefix
                )
            )
            lineStart = NSMaxRange(fullRange)
        }

        // Trailing newline produces a final empty line so caret at end-of-document maps cleanly.
        if let last = records.last, !last.lineEnding.isEmpty {
            let endLoc = NSMaxRange(last.fullRange)
            records.append(
                LineRecord(
                    contentRange: NSRange(location: endLoc, length: 0),
                    fullRange: NSRange(location: endLoc, length: 0),
                    text: "",
                    lineEnding: "",
                    indentUTF16Length: 0,
                    existingPrefix: .none
                )
            )
        }

        return records
    }

    private static func touchedLineIndices(for range: NSRange, in records: [LineRecord]) -> ClosedRange<Int> {
        func lineIndex(at offset: Int) -> Int {
            for (idx, record) in records.enumerated() {
                if offset >= record.contentRange.location && offset <= NSMaxRange(record.contentRange) {
                    return idx
                }
                if offset >= record.fullRange.location && offset < NSMaxRange(record.fullRange) {
                    return idx
                }
            }
            return max(0, records.count - 1)
        }

        let startIndex = lineIndex(at: range.location)
        guard range.length > 0 else {
            return startIndex...startIndex
        }

        let endOffset = max(range.location, NSMaxRange(range) - 1)
        let endIndex = max(startIndex, lineIndex(at: endOffset))
        return startIndex...endIndex
    }

    private static func parsePrefix(in line: String) -> (indentUTF16Length: Int, prefix: ExistingBlockPrefix) {
        let ns = line as NSString
        let len = ns.length
        var indent = 0
        while indent < len {
            let unit = ns.character(at: indent)
            if unit == 0x20 || unit == 0x09 { // space or tab
                indent += 1
            } else {
                break
            }
        }
        guard indent < len else { return (indent, .none) }

        let first = ns.character(at: indent)

        // Heading: `#`..`######` + one or more spaces/tabs.
        if first == 0x23 { // '#'
            var hashes = 0
            while indent + hashes < len, ns.character(at: indent + hashes) == 0x23, hashes < 7 {
                hashes += 1
            }
            if (1...6).contains(hashes), indent + hashes < len {
                let wsStart = indent + hashes
                var wsEnd = wsStart
                while wsEnd < len, ns.character(at: wsEnd) == 0x20 || ns.character(at: wsEnd) == 0x09 {
                    wsEnd += 1
                }
                if wsEnd > wsStart {
                    return (indent, .heading(level: hashes, utf16Length: wsEnd - indent))
                }
            }
        }

        // Task list / unordered list: `-`, `*`, `+` + horizontal whitespace.
        if first == 0x2D || first == 0x2A || first == 0x2B {
            let afterBullet = indent + 1
            if afterBullet < len, ns.character(at: afterBullet) == 0x20 || ns.character(at: afterBullet) == 0x09 {
                var wsAfterBullet = afterBullet
                while wsAfterBullet < len,
                      ns.character(at: wsAfterBullet) == 0x20 || ns.character(at: wsAfterBullet) == 0x09 {
                    wsAfterBullet += 1
                }
                // Check for `[ ] ` / `[x] ` / `[X] `.
                if wsAfterBullet + 3 <= len,
                   ns.character(at: wsAfterBullet) == 0x5B, // '['
                   ns.character(at: wsAfterBullet + 2) == 0x5D { // ']'
                    let stateUnit = ns.character(at: wsAfterBullet + 1)
                    if stateUnit == 0x20 || stateUnit == 0x78 || stateUnit == 0x58 {
                        let afterBracket = wsAfterBullet + 3
                        if afterBracket < len,
                           ns.character(at: afterBracket) == 0x20 || ns.character(at: afterBracket) == 0x09 {
                            var wsEnd = afterBracket
                            while wsEnd < len,
                                  ns.character(at: wsEnd) == 0x20 || ns.character(at: wsEnd) == 0x09 {
                                wsEnd += 1
                            }
                            return (indent, .taskList(utf16Length: wsEnd - indent))
                        }
                    }
                }
                return (indent, .unorderedList(utf16Length: wsAfterBullet - indent))
            }
        }

        // Ordered list: ASCII digits + `.` or `)` + horizontal whitespace.
        if first >= 0x30 && first <= 0x39 {
            var digitEnd = indent
            while digitEnd < len {
                let u = ns.character(at: digitEnd)
                if u >= 0x30 && u <= 0x39 {
                    digitEnd += 1
                } else {
                    break
                }
            }
            if digitEnd < len {
                let delim = ns.character(at: digitEnd)
                if delim == 0x2E || delim == 0x29 { // '.' or ')'
                    let afterDelim = digitEnd + 1
                    if afterDelim < len,
                       ns.character(at: afterDelim) == 0x20 || ns.character(at: afterDelim) == 0x09 {
                        var wsEnd = afterDelim
                        while wsEnd < len,
                              ns.character(at: wsEnd) == 0x20 || ns.character(at: wsEnd) == 0x09 {
                            wsEnd += 1
                        }
                        return (indent, .orderedList(utf16Length: wsEnd - indent))
                    }
                }
            }
        }

        return (indent, .none)
    }

    // MARK: - Link

    private static func applyLink(to text: String, range: NSRange) -> NotepadMarkdownEdit {
        let nsText = text as NSString

        if range.length == 0 {
            let insertion = "[](url)"
            let updated = nsText.replacingCharacters(in: range, with: insertion)
            return NotepadMarkdownEdit(
                text: updated,
                selectedRange: NSRange(location: range.location + 1, length: 0)
            )
        }

        let selectedText = nsText.substring(with: range)
        let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let looksLikeURL = (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
            && !selectedText.contains(where: \.isWhitespace)

        if looksLikeURL {
            let replacement = "[title](\(selectedText))"
            let updated = nsText.replacingCharacters(in: range, with: replacement)
            return NotepadMarkdownEdit(
                text: updated,
                selectedRange: NSRange(location: range.location + 1, length: 5)
            )
        }

        let replacement = "[\(selectedText)](url)"
        let updated = nsText.replacingCharacters(in: range, with: replacement)
        return NotepadMarkdownEdit(
            text: updated,
            selectedRange: NSRange(location: range.location + range.length + 3, length: 3)
        )
    }
}
