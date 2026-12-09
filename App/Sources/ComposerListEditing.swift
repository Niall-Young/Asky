import Foundation

/// Parsed Markdown list line metadata using UTF-16 ranges compatible with `NSTextView`.
enum ComposerListKind: Equatable, Sendable {
    case unordered(bullet: Character)
    case task(bullet: Character, checked: Bool)
    case ordered(number: Int, delimiter: Character)

    var isOrdered: Bool {
        if case .ordered = self { return true }
        return false
    }
}

struct ComposerListLine: Equatable, Sendable {
    /// UTF-16 range of the line excluding trailing newline characters.
    let lineRange: NSRange
    let indent: String
    let indentWidth: Int
    let kind: ComposerListKind
    /// UTF-16 range of the visible marker token (e.g. `-`, `1.`, `- [ ]`), excluding trailing space.
    let markerRange: NSRange
    /// UTF-16 length of `indent + marker + " "` from `lineRange.location`.
    let prefixUTF16Length: Int
    /// True when no non-whitespace content follows the list prefix.
    let isEmptyContent: Bool

    var indentUTF16Length: Int { (indent as NSString).length }
    var contentStartLocation: Int { lineRange.location + prefixUTF16Length }
}

struct ComposerListEdit: Equatable, Sendable {
    let replaceRange: NSRange
    let replacement: String
    let selectedRange: NSRange
}

struct ComposerParsedLine: Equatable, Sendable {
    /// UTF-16 range of the line excluding trailing newline characters.
    let contentRange: NSRange
    /// UTF-16 range of the line including trailing newline characters.
    let fullRange: NSRange
    let inCodeFence: Bool
    let list: ComposerListLine?
}

/// Pure Markdown list parser and editing engine for `ComposerTextEditor`.
/// Keeps underlying text as canonical Markdown (`- `, `1. `, `- [ ] `) while providing
/// auto-continuation, exit/outdent on empty items, Backspace cleanup, Tab nesting, and renumbering.
enum ComposerListEditing {
    static let indentUnit = "  "
    static let maxIndentWidth = 12

    private struct LineRecord {
        let range: NSRange          // UTF-16 range excluding newline
        let fullRange: NSRange      // UTF-16 range including newline
        let text: String
        let lineEnding: String
        let inCodeFence: Bool
        let list: ComposerListLine?
    }

    static func parseDocumentLines(in text: String) -> [ComposerParsedLine] {
        records(in: text).map {
            ComposerParsedLine(
                contentRange: $0.range,
                fullRange: $0.fullRange,
                inCodeFence: $0.inCodeFence,
                list: $0.list
            )
        }
    }

    static func parseLines(in text: String) -> [ComposerListLine] {
        records(in: text).compactMap(\.list)
    }

    static func listLine(at location: Int, in text: String) -> ComposerListLine? {
        let all = records(in: text)
        let clamped = max(0, min(location, (text as NSString).length))
        for record in all {
            if clamped >= record.range.location && clamped <= NSMaxRange(record.range) {
                return record.list
            }
        }
        return nil
    }

    static func handleNewline(in text: String, selectedRange: NSRange) -> ComposerListEdit? {
        let nsText = text as NSString
        guard selectedRange.location != NSNotFound,
              NSMaxRange(selectedRange) <= nsText.length else { return nil }

        let all = records(in: text)
        guard let lineIndex = lineIndex(containing: selectedRange.location, in: all),
              let list = all[lineIndex].list else { return nil }

        // Caret before or inside the list marker: preserve default newline behavior.
        if selectedRange.location < list.contentStartLocation {
            return nil
        }

        // Empty list item with collapsed selection: outdent nested item or exit top-level list.
        if selectedRange.length == 0 && list.isEmptyContent {
            var updated = all.map(\.text)
            let newCaret: Int
            if !list.indent.isEmpty {
                let reducedIndent = outdentedIndent(list.indent)
                let newIndentWidth = visualIndentWidth(reducedIndent)
                let replacementLine: String
                switch list.kind {
                case .unordered(let bullet):
                    replacementLine = "\(reducedIndent)\(bullet) "
                case .task(let bullet, _):
                    replacementLine = "\(reducedIndent)\(bullet) [ ] "
                case .ordered(_, let delimiter):
                    let nextNum = nextOrderedNumber(before: lineIndex, indentWidth: newIndentWidth, in: all)
                    replacementLine = "\(reducedIndent)\(nextNum)\(delimiter) "
                    updated[lineIndex] = replacementLine
                    renumberSubsequentSiblings(
                        after: lineIndex,
                        indentWidth: newIndentWidth,
                        startingAt: nextNum + 1,
                        records: all,
                        lines: &updated
                    )
                    renumberSubsequentSiblings(
                        after: lineIndex,
                        indentWidth: list.indentWidth,
                        startingAt: 1,
                        records: all,
                        lines: &updated
                    )
                }
                updated[lineIndex] = replacementLine
                newCaret = all[lineIndex].range.location + (replacementLine as NSString).length
            } else {
                updated[lineIndex] = ""
                newCaret = all[lineIndex].range.location
            }
            let newText = join(lines: updated, records: all)
            return minimalEdit(from: text, to: newText, selectedRange: NSRange(location: newCaret, length: 0))
        }

        // Non-empty list item: split at selection and continue list on the next line.
        let nextPrefix: String
        let nextOrderedStart: Int?
        switch list.kind {
        case .unordered(let bullet):
            nextPrefix = "\(list.indent)\(bullet) "
            nextOrderedStart = nil
        case .task(let bullet, _):
            nextPrefix = "\(list.indent)\(bullet) [ ] "
            nextOrderedStart = nil
        case .ordered(let number, let delimiter):
            let nextNumber = number + 1
            nextPrefix = "\(list.indent)\(nextNumber)\(delimiter) "
            nextOrderedStart = nextNumber + 1
        }

        let insertion = "\n" + nextPrefix
        let afterSplit = nsText.replacingCharacters(in: selectedRange, with: insertion)
        let newCaret = selectedRange.location + (insertion as NSString).length

        if let nextOrderedStart {
            let splitRecords = records(in: afterSplit)
            if let insertedLineIndex = Self.lineIndex(containing: newCaret, in: splitRecords) {
                var updated = splitRecords.map(\.text)
                renumberSubsequentSiblings(
                    after: insertedLineIndex,
                    indentWidth: list.indentWidth,
                    startingAt: nextOrderedStart,
                    records: splitRecords,
                    lines: &updated
                )
                let finalText = join(lines: updated, records: splitRecords)
                return minimalEdit(from: text, to: finalText, selectedRange: NSRange(location: newCaret, length: 0))
            }
        }

        return ComposerListEdit(
            replaceRange: selectedRange,
            replacement: insertion,
            selectedRange: NSRange(location: newCaret, length: 0)
        )
    }

    static func handleBackspace(in text: String, selectedRange: NSRange) -> ComposerListEdit? {
        let nsText = text as NSString
        guard selectedRange.location != NSNotFound,
              selectedRange.length == 0,
              selectedRange.location <= nsText.length else { return nil }

        let all = records(in: text)
        guard let lineIndex = lineIndex(containing: selectedRange.location, in: all),
              let list = all[lineIndex].list else { return nil }

        // Only intercept Backspace when caret sits immediately after the list prefix (`- |`, `1. |`).
        guard selectedRange.location == list.contentStartLocation else { return nil }

        let lineText = all[lineIndex].text
        let nsLine = lineText as NSString
        let content = nsLine.substring(from: list.prefixUTF16Length)

        var updated = all.map(\.text)
        let newCaret: Int

        if !list.indent.isEmpty {
            let reducedIndent = outdentedIndent(list.indent)
            let newIndentWidth = visualIndentWidth(reducedIndent)
            let newPrefix: String
            switch list.kind {
            case .unordered(let bullet):
                newPrefix = "\(reducedIndent)\(bullet) "
                updated[lineIndex] = newPrefix + content
            case .task(let bullet, let checked):
                let mark = checked ? "x" : " "
                newPrefix = "\(reducedIndent)\(bullet) [\(mark)] "
                updated[lineIndex] = newPrefix + content
            case .ordered(_, let delimiter):
                let nextNum = nextOrderedNumber(before: lineIndex, indentWidth: newIndentWidth, in: all)
                newPrefix = "\(reducedIndent)\(nextNum)\(delimiter) "
                updated[lineIndex] = newPrefix + content
                renumberSubsequentSiblings(
                    after: lineIndex,
                    indentWidth: newIndentWidth,
                    startingAt: nextNum + 1,
                    records: all,
                    lines: &updated
                )
                renumberSubsequentSiblings(
                    after: lineIndex,
                    indentWidth: list.indentWidth,
                    startingAt: 1,
                    records: all,
                    lines: &updated
                )
            }
            newCaret = all[lineIndex].range.location + (newPrefix as NSString).length
        } else {
            updated[lineIndex] = content
            newCaret = all[lineIndex].range.location
        }

        let newText = join(lines: updated, records: all)
        return minimalEdit(from: text, to: newText, selectedRange: NSRange(location: newCaret, length: 0))
    }

    static func handleTab(in text: String, selectedRange: NSRange, shift: Bool) -> ComposerListEdit? {
        let nsText = text as NSString
        guard selectedRange.location != NSNotFound,
              NSMaxRange(selectedRange) <= nsText.length else { return nil }

        let all = records(in: text)
        let startLocation = selectedRange.location
        let endLocation: Int
        if selectedRange.length == 0 {
            endLocation = startLocation
        } else {
            // Avoid including the trailing line when selection ends right at a newline boundary.
            let rawEnd = NSMaxRange(selectedRange)
            if rawEnd > startLocation && nsText.character(at: rawEnd - 1) == 0x0A {
                endLocation = rawEnd - 1
            } else {
                endLocation = rawEnd
            }
        }

        guard let firstIndex = lineIndex(containing: startLocation, in: all),
              let lastIndex = lineIndex(containing: endLocation, in: all) else { return nil }

        // Only handle Tab / Shift-Tab when every touched line is a list item.
        for idx in firstIndex...lastIndex {
            guard all[idx].list != nil else { return nil }
        }

        var workingLines = all.map(\.text)
        var selectionStart = selectedRange.location
        var selectionEnd = NSMaxRange(selectedRange)
        var cumulativeDelta = 0
        var changedAny = false
        var touchedOldIndentWidths: Set<Int> = []
        var touchedNewIndentWidths: Set<Int> = []

        for idx in firstIndex...lastIndex {
            guard let list = all[idx].list else { continue }
            let oldIndent = list.indent
            let newIndent: String
            if shift {
                guard !oldIndent.isEmpty else { continue }
                newIndent = outdentedIndent(oldIndent)
            } else {
                guard list.indentWidth < maxIndentWidth else { continue }
                newIndent = indentUnit + oldIndent
            }
            guard newIndent != oldIndent else { continue }
            changedAny = true

            let oldIndentWidth = list.indentWidth
            let newIndentWidth = visualIndentWidth(newIndent)
            touchedOldIndentWidths.insert(oldIndentWidth)
            touchedNewIndentWidths.insert(newIndentWidth)

            let lineText = workingLines[idx]
            let nsLine = lineText as NSString
            let content = nsLine.substring(from: list.prefixUTF16Length)

            let oldPrefixLen = list.prefixUTF16Length
            let newPrefix: String
            switch list.kind {
            case .unordered(let bullet):
                newPrefix = "\(newIndent)\(bullet) "
            case .task(let bullet, let checked):
                let mark = checked ? "x" : " "
                newPrefix = "\(newIndent)\(bullet) [\(mark)] "
            case .ordered(_, let delimiter):
                let currentRecords = records(in: join(lines: workingLines, records: all))
                let nextNum = nextOrderedNumber(before: idx, indentWidth: newIndentWidth, in: currentRecords)
                newPrefix = "\(newIndent)\(nextNum)\(delimiter) "
            }
            let newPrefixLen = (newPrefix as NSString).length
            let lineDelta = newPrefixLen - oldPrefixLen
            workingLines[idx] = newPrefix + content

            let origLineStart = all[idx].range.location + cumulativeDelta
            let origPrefixEnd = origLineStart + oldPrefixLen
            let newPrefixEnd = origLineStart + newPrefixLen

            if idx == firstIndex {
                if selectionStart >= origPrefixEnd {
                    selectionStart += lineDelta
                } else if selectionStart > origLineStart {
                    selectionStart = min(selectionStart + max(0, lineDelta), newPrefixEnd)
                }
            }
            if idx == lastIndex {
                if selectedRange.length == 0 {
                    selectionEnd = selectionStart
                } else if selectionEnd >= origPrefixEnd {
                    selectionEnd += lineDelta
                } else if selectionEnd > origLineStart {
                    selectionEnd = min(selectionEnd + max(0, lineDelta), newPrefixEnd)
                }
            } else if selectedRange.length > 0 {
                selectionEnd += lineDelta
            }
            cumulativeDelta += lineDelta
        }

        // Consume Shift+Tab on top-level list items as a no-op so focus never leaves the composer.
        guard changedAny else {
            return shift
                ? ComposerListEdit(replaceRange: NSRange(location: selectedRange.location, length: 0),
                                   replacement: "", selectedRange: selectedRange)
                : nil
        }

        // Renumber subsequent ordered siblings at both old and new indentation levels.
        let intermediate = join(lines: workingLines, records: all)
        let updatedRecords = records(in: intermediate)
        var finalLines = updatedRecords.map(\.text)
        let indentLevelsToRenumber = touchedOldIndentWidths.union(touchedNewIndentWidths).sorted()
        for level in indentLevelsToRenumber {
            let startNumber = nextOrderedNumber(before: lastIndex + 1, indentWidth: level, in: updatedRecords)
            renumberSubsequentSiblings(
                after: lastIndex,
                indentWidth: level,
                startingAt: startNumber,
                records: updatedRecords,
                lines: &finalLines
            )
        }

        let finalText = join(lines: finalLines, records: updatedRecords)
        let finalLength = (finalText as NSString).length
        let clampedStart = max(0, min(selectionStart, finalLength))
        let clampedEnd = max(clampedStart, min(selectionEnd, finalLength))
        return minimalEdit(
            from: text,
            to: finalText,
            selectedRange: NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        )
    }

    // MARK: - Internal Parsing & Helpers

    private static func records(in text: String) -> [LineRecord] {
        let nsText = text as NSString
        let totalLength = nsText.length
        if totalLength == 0 {
            return [LineRecord(range: NSRange(location: 0, length: 0),
                               fullRange: NSRange(location: 0, length: 0),
                               text: "", lineEnding: "", inCodeFence: false, list: nil)]
        }

        var result: [LineRecord] = []
        var activeFence: (char: Character, length: Int)?
        var cursor = 0

        while cursor < totalLength {
            let fullRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let rawLine = nsText.substring(with: fullRange)
            var contentLength = fullRange.length
            var ending = ""
            if rawLine.hasSuffix("\r\n") {
                contentLength -= 2
                ending = "\r\n"
            } else if rawLine.hasSuffix("\n") {
                contentLength -= 1
                ending = "\n"
            } else if rawLine.hasSuffix("\r") {
                contentLength -= 1
                ending = "\r"
            }
            let contentRange = NSRange(location: fullRange.location, length: contentLength)
            let lineText = nsText.substring(with: contentRange)

            let isInFence: Bool
            if let fence = activeFence {
                isInFence = true
                if isClosingFence(lineText, char: fence.char, minLength: fence.length) {
                    activeFence = nil
                }
            } else if let opening = openingFence(lineText) {
                activeFence = opening
                isInFence = true
            } else {
                isInFence = false
            }

            let parsed = isInFence ? nil : parseSingleLine(lineText, range: contentRange)
            result.append(LineRecord(
                range: contentRange,
                fullRange: fullRange,
                text: lineText,
                lineEnding: ending,
                inCodeFence: isInFence,
                list: parsed
            ))
            cursor = NSMaxRange(fullRange)
        }

        // Preserve trailing empty line after a final newline so caret at end of text resolves to it.
        if let last = result.last, !last.lineEnding.isEmpty {
            let endPos = NSMaxRange(last.fullRange)
            result.append(LineRecord(
                range: NSRange(location: endPos, length: 0),
                fullRange: NSRange(location: endPos, length: 0),
                text: "",
                lineEnding: "",
                inCodeFence: activeFence != nil,
                list: nil
            ))
        }

        return result
    }

    static func parseSingleLine(_ line: String, range: NSRange) -> ComposerListLine? {
        let chars = Array(line)
        let count = chars.count
        var i = 0
        while i < count && (chars[i] == " " || chars[i] == "\t") {
            i += 1
        }
        guard i < count else { return nil }

        let indent = String(chars[0..<i])
        let indentUTF16 = (indent as NSString).length
        let indentWidth = visualIndentWidth(indent)

        // Unordered or task list: `- `, `* `, `+ `, `- [ ] `, `- [x] `, `- [X] `
        let ch = chars[i]
        if (ch == "-" || ch == "*" || ch == "+"), i + 1 < count, chars[i + 1] == " " {
            if i + 5 < count,
               chars[i + 2] == "[",
               (chars[i + 3] == " " || chars[i + 3] == "x" || chars[i + 3] == "X"),
               chars[i + 4] == "]",
               chars[i + 5] == " " {
                let checked = chars[i + 3] != " "
                let markerRange = NSRange(location: range.location + indentUTF16, length: 5)
                let prefixLen = indentUTF16 + 6
                let remainder = String(chars[(i + 6)...])
                return ComposerListLine(
                    lineRange: range,
                    indent: indent,
                    indentWidth: indentWidth,
                    kind: .task(bullet: ch, checked: checked),
                    markerRange: markerRange,
                    prefixUTF16Length: prefixLen,
                    isEmptyContent: remainder.allSatisfy { $0 == " " || $0 == "\t" }
                )
            }
            let markerRange = NSRange(location: range.location + indentUTF16, length: 1)
            let prefixLen = indentUTF16 + 2
            let remainder = String(chars[(i + 2)...])
            return ComposerListLine(
                lineRange: range,
                indent: indent,
                indentWidth: indentWidth,
                kind: .unordered(bullet: ch),
                markerRange: markerRange,
                prefixUTF16Length: prefixLen,
                isEmptyContent: remainder.allSatisfy { $0 == " " || $0 == "\t" }
            )
        }

        // Ordered list: 1-9 ASCII digits followed by `. ` or `) `
        var digitEnd = i
        while digitEnd < count && digitEnd - i < 9 && chars[digitEnd].isASCII && chars[digitEnd].isNumber {
            digitEnd += 1
        }
        let digitCount = digitEnd - i
        if digitCount > 0,
           digitEnd + 1 < count,
           (chars[digitEnd] == "." || chars[digitEnd] == ")"),
           chars[digitEnd + 1] == " ",
           let number = Int(String(chars[i..<digitEnd])) {
            let delimiter = chars[digitEnd]
            let markerLength = digitCount + 1
            let markerRange = NSRange(location: range.location + indentUTF16, length: markerLength)
            let prefixLen = indentUTF16 + markerLength + 1
            let remainder = String(chars[(digitEnd + 2)...])
            return ComposerListLine(
                lineRange: range,
                indent: indent,
                indentWidth: indentWidth,
                kind: .ordered(number: number, delimiter: delimiter),
                markerRange: markerRange,
                prefixUTF16Length: prefixLen,
                isEmptyContent: remainder.allSatisfy { $0 == " " || $0 == "\t" }
            )
        }

        return nil
    }

    private static func lineIndex(containing location: Int, in records: [LineRecord]) -> Int? {
        for (idx, record) in records.enumerated() {
            if location >= record.range.location && location <= NSMaxRange(record.range) {
                return idx
            }
        }
        return nil
    }

    private static func visualIndentWidth(_ indent: String) -> Int {
        var width = 0
        for ch in indent {
            width += (ch == "\t") ? 2 : 1
        }
        return width
    }

    private static func outdentedIndent(_ indent: String) -> String {
        if indent.hasPrefix(indentUnit) {
            return String(indent.dropFirst(indentUnit.count))
        }
        if indent.hasPrefix("\t") || indent.hasPrefix(" ") {
            return String(indent.dropFirst())
        }
        return ""
    }

    private static func nextOrderedNumber(before index: Int, indentWidth: Int, in records: [LineRecord]) -> Int {
        var i = index - 1
        while i >= 0 {
            guard let list = records[i].list else { break }
            if list.indentWidth > indentWidth {
                i -= 1
                continue
            }
            if list.indentWidth < indentWidth {
                break
            }
            if case .ordered(let number, _) = list.kind {
                return number + 1
            }
            break
        }
        return 1
    }

    private static func renumberSubsequentSiblings(
        after index: Int,
        indentWidth: Int,
        startingAt startNumber: Int,
        records: [LineRecord],
        lines: inout [String]
    ) {
        var expected = startNumber
        var i = index + 1
        while i < records.count {
            guard let list = records[i].list else { break }
            if list.indentWidth > indentWidth {
                i += 1
                continue
            }
            if list.indentWidth < indentWidth {
                break
            }
            guard case .ordered(let current, let delimiter) = list.kind else { break }
            if current != expected {
                let nsLine = lines[i] as NSString
                let content = nsLine.substring(from: list.prefixUTF16Length)
                lines[i] = "\(list.indent)\(expected)\(delimiter) " + content
            }
            expected += 1
            i += 1
        }
    }

    private static func join(lines: [String], records: [LineRecord]) -> String {
        var out = ""
        for i in 0..<records.count {
            out += lines[i]
            out += records[i].lineEnding
        }
        return out
    }

    private static func minimalEdit(from oldText: String, to newText: String, selectedRange: NSRange) -> ComposerListEdit {
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length

        var prefix = 0
        let minLen = min(oldLen, newLen)
        while prefix < minLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }

        var oldEnd = oldLen
        var newEnd = newLen
        while oldEnd > prefix && newEnd > prefix && oldNS.character(at: oldEnd - 1) == newNS.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }

        let replaceRange = NSRange(location: prefix, length: oldEnd - prefix)
        let replacement = newNS.substring(with: NSRange(location: prefix, length: newEnd - prefix))
        return ComposerListEdit(replaceRange: replaceRange, replacement: replacement, selectedRange: selectedRange)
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
}
