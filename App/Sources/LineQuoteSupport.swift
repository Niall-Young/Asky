import Foundation

/// Structured file/note line-range quote request posted from `ContentPreviewWindow` and
/// `NotepadTextView` when the user invokes "引用到 Asky 对话" via context menu or shortcut (`⇧⌘J`).
struct AskyLineQuoteRequest: Sendable, Equatable {
    enum Source: String, Sendable, Equatable {
        case filePreview
        case markdownPreview
        case notepad
    }

    let source: Source
    let filePath: String?
    let displayName: String
    let displayReference: String
    let startLine: Int
    let endLine: Int
    let selectedText: String

    var lineRange: ClosedRange<Int> { startLine...max(startLine, endLine) }
    var lineRangeLabel: String {
        startLine == endLine ? "L\(startLine)" : "L\(startLine)-L\(endLine)"
    }
}

@MainActor
enum AskyLineQuoteDispatcher {
    static let didRequestLineQuoteNotification = Notification.Name("AskyDidRequestFileLineQuote")
    static let requestUserInfoKey = "request"
    static var onQuoteRequest: (@MainActor (AskyLineQuoteRequest) -> Void)?

    static func post(_ request: AskyLineQuoteRequest) {
        let trimmed = request.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onQuoteRequest?(request)
        NotificationCenter.default.post(
            name: didRequestLineQuoteNotification,
            object: nil,
            userInfo: [
                requestUserInfoKey: request,
                "source": request.source.rawValue,
                "filePath": request.filePath as Any,
                "displayName": request.displayName,
                "displayReference": request.displayReference,
                "startLine": request.startLine,
                "endLine": request.endLine,
                "selectedText": request.selectedText,
            ]
        )
        WindowRoomHUD.shared.show(
            L10n.format("%@：%@", CaptureMermaidCopy.quotedToAskyChat, request.displayReference),
            kind: .success
        )
    }
}

/// Pure UTF-16-safe 1-based line-range calculation & middle-truncated path formatting (E11 / E22).
enum AskyLineRangeCalculator {
    static func lineRange(for utf16Selection: NSRange, in text: String) -> ClosedRange<Int> {
        let ns = text as NSString
        let total = ns.length
        guard total > 0 else { return 1...1 }
        let start = min(max(0, utf16Selection.location), total)
        let rawEnd = min(max(start, utf16Selection.location + max(0, utf16Selection.length)), total)

        // Trim a trailing line break included by triple-click line selection so line N stays N...N.
        var effectiveEnd = rawEnd
        if effectiveEnd > start, ns.character(at: effectiveEnd - 1) == 0x0A {
            effectiveEnd -= 1
            if effectiveEnd > start, ns.character(at: effectiveEnd - 1) == 0x0D {
                effectiveEnd -= 1
            }
        }

        let startLine = 1 + countLineBreaks(in: ns, from: 0, to: start)
        let endLine = startLine + countLineBreaks(in: ns, from: start, to: effectiveEnd)
        return startLine...max(startLine, endLine)
    }

    static func lineRange(ofExcerpt excerpt: String, in source: String) -> ClosedRange<Int> {
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !source.isEmpty else { return 1...1 }

        let nsSource = source as NSString
        let direct = nsSource.range(of: trimmed)
        if direct.location != NSNotFound {
            return lineRange(for: direct, in: source)
        }

        // Fallback: match the first and last non-empty lines of the selection against raw Markdown lines.
        let sourceLines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let excerptLines = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if let firstNeedle = excerptLines.first,
           let startIdx = sourceLines.firstIndex(where: { $0.localizedCaseInsensitiveContains(firstNeedle) }) {
            var endIdx = startIdx
            if excerptLines.count > 1, let lastNeedle = excerptLines.last {
                if let foundEnd = sourceLines[startIdx...].firstIndex(where: { $0.localizedCaseInsensitiveContains(lastNeedle) }) {
                    endIdx = foundEnd
                } else {
                    endIdx = min(sourceLines.count - 1, startIdx + excerptLines.count - 1)
                }
            }
            return (startIdx + 1)...(endIdx + 1)
        }
        return 1...1
    }

    static func middleTruncatedReference(
        filePath: String?,
        displayName: String,
        lineRange: ClosedRange<Int>,
        maxNameLength: Int = 36
    ) -> String {
        let rawName: String
        if let filePath, !filePath.isEmpty {
            let url = URL(filePath: filePath)
            let parent = url.deletingLastPathComponent().lastPathComponent
            let leaf = url.lastPathComponent
            rawName = parent.isEmpty || parent == "/" ? leaf : "\(parent)/\(leaf)"
        } else {
            rawName = displayName.isEmpty ? "Untitled" : displayName
        }

        let truncatedName: String
        if rawName.count <= maxNameLength {
            truncatedName = rawName
        } else {
            let keepTail = max(10, min(16, maxNameLength / 2))
            let keepHead = max(6, maxNameLength - keepTail - 1)
            truncatedName = "\(rawName.prefix(keepHead))…\(rawName.suffix(keepTail))"
        }
        let rangeText = lineRange.lowerBound == lineRange.upperBound
            ? "L\(lineRange.lowerBound)"
            : "L\(lineRange.lowerBound)-L\(lineRange.upperBound)"
        return "\(truncatedName):\(rangeText)"
    }

    private static func countLineBreaks(in ns: NSString, from start: Int, to end: Int) -> Int {
        guard end > start else { return 0 }
        var count = 0
        var i = start
        while i < end {
            let ch = ns.character(at: i)
            if ch == 0x0A {
                count += 1
            } else if ch == 0x0D {
                count += 1
                if i + 1 < end, ns.character(at: i + 1) == 0x0A {
                    i += 1
                }
            }
            i += 1
        }
        return count
    }
}

/// An item in a multi-image gallery presented by `ContentPreviewWindow`.
