import Foundation

/// Inline styling for a rich-text snippet run.
public struct SnippetTextStyle: Codable, Equatable, Hashable, Sendable {
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strikethrough: Bool
    public var link: String?

    public init(
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        strikethrough: Bool = false,
        link: String? = nil
    ) {
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
        self.link = link
    }

    public var isEmpty: Bool {
        !bold && !italic && !underline && !strikethrough && (link?.isEmpty ?? true)
    }

    /// Combines an outer (e.g. nested snippet reference) style with a run's own style.
    public func merged(with base: SnippetTextStyle?) -> SnippetTextStyle {
        guard let base else { return self }
        return SnippetTextStyle(
            bold: bold || base.bold,
            italic: italic || base.italic,
            underline: underline || base.underline,
            strikethrough: strikethrough || base.strikethrough,
            link: link ?? base.link
        )
    }
}

/// A UTF-16 range in a snippet template or rendered output with its inline style.
public struct SnippetTextStyleRun: Codable, Equatable, Hashable, Sendable {
    public var location: Int
    public var length: Int
    public var style: SnippetTextStyle

    public init(location: Int, length: Int, style: SnippetTextStyle) {
        self.location = location
        self.length = length
        self.style = style
    }
}

/// A reusable text template with an optional expansion keyword and dynamic placeholders.
public struct Snippet: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var content: String
    public var keyword: String
    public var enabled: Bool
    public var createdAt: Date
    public var updatedAt: Date
    /// Optional user fields declared by the installed layout. Older records have no extra fields.
    public var attributes: [String: String]?
    /// Optional inline rich-text styles for `content`. Ranges use UTF-16 offsets.
    public var textStyles: [SnippetTextStyleRun]?

    public init(
        id: String = UUID().uuidString,
        name: String,
        content: String,
        keyword: String = "",
        enabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        textStyles: [SnippetTextStyleRun]? = nil
    ) {
        self.id = id
        self.name = name
        self.content = content
        self.keyword = keyword
        self.enabled = enabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.textStyles = textStyles
    }

    public var normalizedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasKeyword: Bool {
        !normalizedKeyword.isEmpty
    }

    public var previewLine: String {
        content
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Environment inputs used to render snippet placeholders deterministically.
public struct SnippetRenderContext: Sendable {
    public var clipboardText: @Sendable () -> String
    public var selection = ""
    /// Positive offsets start at the clip immediately preceding the current pasteboard.
    public var history: [Int: String] = [:]
    public var arguments: [String: String] = [:]
    public var uuid: @Sendable () -> String = { UUID().uuidString }
    public var now: Date
    public var timeZone: TimeZone
    public var locale: Locale
    public var formats: [String: String]

    public init(
        clipboardText: @escaping @Sendable () -> String = { "" },
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = .current,
        formats: [String: String] = ["date": "yyyy-MM-dd", "time": "HH:mm", "datetime": "yyyy-MM-dd HH:mm"]
    ) {
        self.clipboardText = clipboardText
        self.now = now
        self.timeZone = timeZone
        self.locale = locale
        self.formats = formats
    }
}

public struct SnippetArgument: Equatable, Sendable {
    public let name: String
    public let options: [String]
}

/// Rendered snippet text plus optional cursor repositioning metadata.
public struct SnippetRenderResult: Equatable, Sendable {
    public var missingArguments: [SnippetArgument] = []
    public var historyOffsets: Set<Int> = []
    public var readsSelection = false
    public var readsClipboard = false
    public let text: String
    /// Number of grapheme-cluster steps from the end of `text` to reach `{cursor}`.
    public let cursorStepsFromEnd: Int?
    /// UTF-16 offset from the start of `text` to reach `{cursor}`.
    public let cursorUTF16Offset: Int?
    /// UTF-16 code units after `{cursor}` in `text`.
    public let trailingUTF16Count: Int?
    /// True if a cyclic or overly deep `{snippet:...}` reference was truncated.
    public let truncatedCycle: Bool
    /// True if output was bounded by `SnippetRenderer.maxOutputLength`.
    public let truncatedLength: Bool
    /// Inline rich-text styles mapped onto `text`; nil for plain snippets.
    public var styleRuns: [SnippetTextStyleRun]?

    public init(
        text: String,
        cursorStepsFromEnd: Int? = nil,
        cursorUTF16Offset: Int? = nil,
        trailingUTF16Count: Int? = nil,
        truncatedCycle: Bool = false,
        truncatedLength: Bool = false,
        styleRuns: [SnippetTextStyleRun]? = nil
    ) {
        self.text = text
        self.cursorStepsFromEnd = cursorStepsFromEnd
        self.cursorUTF16Offset = cursorUTF16Offset
        self.trailingUTF16Count = trailingUTF16Count
        self.truncatedCycle = truncatedCycle
        self.truncatedLength = truncatedLength
        self.styleRuns = styleRuns
    }
}

/// Renders `{clipboard}`, `{date}`, `{time}`, `{datetime}`, `{cursor}`, and nested `{snippet:...}` placeholders.
public enum SnippetRenderer {
    public static let maxDepth = 8
    public static let maxOutputLength = 100_000

    public static func render(
        _ snippet: Snippet,
        allSnippets: [Snippet] = [],
        context: SnippetRenderContext = SnippetRenderContext()
    ) -> SnippetRenderResult {
        render(
            template: snippet.content,
            allSnippets: allSnippets,
            context: context,
            initialVisitedIDs: [snippet.id],
            styles: snippet.textStyles
        )
    }

    public static func render(
        template: String,
        allSnippets: [Snippet] = [],
        context: SnippetRenderContext = SnippetRenderContext(),
        initialVisitedIDs: Set<String> = [],
        styles: [SnippetTextStyleRun]? = nil
    ) -> SnippetRenderResult {
        var state = RenderState(
            allSnippets: allSnippets,
            context: context
        )
        state.expand(template, visitedIDs: initialVisitedIDs, depth: 0, styles: styles, baseStyle: nil)
        let finalText = state.output
        let cursorStepsFromEnd: Int?
        let cursorUTF16Offset: Int?
        let trailingUTF16Count: Int?
        if let markerCharIndex = state.cursorCharacterIndex, let markerUTF16 = state.cursorUTF16Offset {
            let totalChars = finalText.count
            let clampedChar = min(markerCharIndex, totalChars)
            cursorStepsFromEnd = max(0, totalChars - clampedChar)
            let totalUTF16 = finalText.utf16.count
            let clampedUTF16 = min(markerUTF16, totalUTF16)
            cursorUTF16Offset = clampedUTF16
            trailingUTF16Count = max(0, totalUTF16 - clampedUTF16)
        } else {
            cursorStepsFromEnd = nil
            cursorUTF16Offset = nil
            trailingUTF16Count = nil
        }
        var result = SnippetRenderResult(
            text: finalText,
            cursorStepsFromEnd: cursorStepsFromEnd,
            cursorUTF16Offset: cursorUTF16Offset,
            trailingUTF16Count: trailingUTF16Count,
            truncatedCycle: state.truncatedCycle,
            truncatedLength: state.truncatedLength,
            styleRuns: state.styleRuns.isEmpty ? nil : state.styleRuns
        )
        result.missingArguments = state.missingArguments
        result.historyOffsets = state.historyOffsets
        result.readsSelection = state.readsSelection
        result.readsClipboard = state.cachedClipboard != nil
        return result
    }

    private struct RenderState {
        let allSnippets: [Snippet]
        let context: SnippetRenderContext
        var output = ""
        var characterCount = 0
        var utf16Count = 0
        var cursorCharacterIndex: Int?
        var cursorUTF16Offset: Int?
        var truncatedCycle = false
        var truncatedLength = false
        var missingArguments: [SnippetArgument] = []
        var historyOffsets: Set<Int> = []
        var readsSelection = false
        var cachedClipboard: String?
        var tokenBudget = 10_000
        var styleRuns: [SnippetTextStyleRun] = []

        mutating func clipboard() -> String {
            if let cachedClipboard { return cachedClipboard }
            let value = context.clipboardText()
            cachedClipboard = value
            return value
        }

        mutating func appendLiteral(_ fragment: String, style: SnippetTextStyle? = nil) {
            guard !fragment.isEmpty, !truncatedLength else { return }
            let remaining = SnippetRenderer.maxOutputLength - characterCount
            guard remaining > 0 else {
                truncatedLength = true
                return
            }
            let appended: String
            let fragmentCount = fragment.count
            if fragmentCount <= remaining {
                appended = fragment
                characterCount += fragmentCount
            } else {
                appended = String(fragment.prefix(remaining))
                characterCount = SnippetRenderer.maxOutputLength
                truncatedLength = true
            }
            let start = utf16Count
            output.append(appended)
            let length = appended.utf16.count
            utf16Count += length
            guard let style, !style.isEmpty, length > 0 else { return }
            if let last = styleRuns.last, last.style == style, last.location + last.length == start {
                styleRuns[styleRuns.count - 1].length += length
            } else {
                styleRuns.append(SnippetTextStyleRun(location: start, length: length, style: style))
            }
        }

        private func styleAt(
            _ offset: Int,
            styles: [SnippetTextStyleRun]?,
            base: SnippetTextStyle?
        ) -> SnippetTextStyle? {
            var result = base
            if let styles {
                for run in styles where offset >= run.location && offset < run.location + run.length && !run.style.isEmpty {
                    result = result.map { run.style.merged(with: $0) } ?? run.style
                    break
                }
            }
            return result?.isEmpty == true ? nil : result
        }

        private mutating func appendStyledSlice(
            _ fragment: String,
            templateStart: Int,
            styles: [SnippetTextStyleRun]?,
            baseStyle: SnippetTextStyle?
        ) {
            guard !fragment.isEmpty else { return }
            guard (styles?.contains { !$0.style.isEmpty } ?? false) || (baseStyle?.isEmpty == false) else {
                appendLiteral(fragment)
                return
            }
            let units = Array(fragment.utf16)
            let end = templateStart + units.count
            var boundaries = [templateStart, end]
            if let styles {
                for run in styles {
                    let start = max(templateStart, min(end, run.location))
                    let finish = max(templateStart, min(end, run.location + run.length))
                    if start > templateStart && start < end { boundaries.append(start) }
                    if finish > templateStart && finish < end { boundaries.append(finish) }
                }
            }
            boundaries.sort()
            var unique: [Int] = []
            for boundary in boundaries where unique.last != boundary { unique.append(boundary) }
            guard unique.count >= 2 else {
                appendLiteral(fragment, style: styleAt(templateStart, styles: styles, base: baseStyle))
                return
            }
            for index in 0..<(unique.count - 1) {
                let start = unique[index]
                let finish = unique[index + 1]
                guard finish > start else { continue }
                let localStart = start - templateStart
                let piece = String(decoding: units[localStart..<(localStart + finish - start)], as: UTF16.self)
                appendLiteral(piece, style: styleAt(start, styles: styles, base: baseStyle))
            }
        }

        mutating func expand(
            _ template: String,
            visitedIDs: Set<String>,
            depth: Int,
            styles: [SnippetTextStyleRun]? = nil,
            baseStyle: SnippetTextStyle? = nil
        ) {
            var index = template.startIndex
            while index < template.endIndex, !truncatedLength {
                let indexOffset = index.utf16Offset(in: template)
                guard let open = template[index...].firstIndex(of: "{") else {
                    appendStyledSlice(String(template[index...]), templateStart: indexOffset, styles: styles, baseStyle: baseStyle)
                    return
                }
                let openOffset = open.utf16Offset(in: template)
                if open > index {
                    appendStyledSlice(String(template[index..<open]), templateStart: indexOffset, styles: styles, baseStyle: baseStyle)
                    if truncatedLength { return }
                }
                let afterOpen = template.index(after: open)
                guard afterOpen < template.endIndex else {
                    appendLiteral("{", style: styleAt(openOffset, styles: styles, base: baseStyle))
                    return
                }
                // Find the nearest closing brace without crossing another `{` or newline.
                var scan = afterOpen
                var close: String.Index?
                while scan < template.endIndex {
                    let ch = template[scan]
                    if ch == "}" {
                        close = scan
                        break
                    }
                    if ch == "{" || ch == "\n" || ch == "\r" {
                        break
                    }
                    scan = template.index(after: scan)
                }
                guard let close else {
                    appendStyledSlice(String(template[open..<scan]), templateStart: openOffset, styles: styles, baseStyle: baseStyle)
                    index = scan
                    continue
                }
                guard tokenBudget > 0 else { truncatedLength = true; return }
                tokenBudget -= 1
                let token = String(template[afterOpen..<close])
                let tokenStyle = styleAt(openOffset, styles: styles, base: baseStyle)
                if !resolveToken(token, visitedIDs: visitedIDs, depth: depth, style: tokenStyle) {
                    appendStyledSlice(String(template[open...close]), templateStart: openOffset, styles: styles, baseStyle: baseStyle)
                }
                index = template.index(after: close)
            }
        }

        /// Returns true if the token was a recognized placeholder and handled.
        private mutating func resolveToken(
            _ rawToken: String,
            visitedIDs: Set<String>,
            depth: Int,
            style: SnippetTextStyle?
        ) -> Bool {
            let trimmed = rawToken.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }

            guard let token = SnippetToken(trimmed) else { return false }
            let kind = token.kind
            let argument = token.value
            let attributes = token.attributes
            var value: String
            switch kind {
            case "clipboard":
                guard let offset = Int(attributes["offset"] ?? argument ?? "0"), offset >= 0 else { return false }
                if offset > 0 { historyOffsets.insert(offset) }
                value = offset == 0 ? clipboard() : context.history[offset] ?? ""
            case "selection", "selectedtext":
                readsSelection = true
                value = context.selection
            case "uuid":
                value = context.uuid()
            case "argument":
                let name = attributes["name"] ?? argument ?? "Argument"
                if let supplied = context.arguments[name] ?? attributes["default"] {
                    value = supplied
                } else {
                    if !missingArguments.contains(where: { $0.name == name }) {
                        let options = (attributes["options"] ?? "").split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        missingArguments.append(SnippetArgument(name: name, options: options))
                    }
                    return false
                }
            case "cursor":
                guard argument == nil else { return false }
                if cursorCharacterIndex == nil {
                    cursorCharacterIndex = characterCount
                    cursorUTF16Offset = utf16Count
                }
                return true
            case "date", "time", "datetime", "day":
                guard let fallback = kind == "day" ? "EEEE" : context.formats[kind],
                      let date = token.shiftedDate(context.now, in: context.timeZone) else { return false }
                let format = attributes["format"] ?? argument ?? fallback
                value = formatDate(date, format: format.isEmpty ? fallback : format)
            case "snippet":
                guard let reference = attributes["name"] ?? argument, !reference.isEmpty,
                      let referenced = findSnippet(reference: reference) else { return false }
                if visitedIDs.contains(referenced.id) || depth >= SnippetRenderer.maxDepth {
                    truncatedCycle = true
                    return true
                }
                expand(
                    referenced.content,
                    visitedIDs: visitedIDs.union([referenced.id]),
                    depth: depth + 1,
                    styles: referenced.textStyles,
                    baseStyle: style
                )
                return true
            default:
                return false
            }
            appendLiteral(token.transform(value), style: style)
            return true
        }

        private func formatDate(_ date: Date, format: String) -> String {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = context.locale
            formatter.timeZone = context.timeZone
            formatter.dateFormat = format
            return formatter.string(from: date)
        }

        private func findSnippet(reference: String) -> Snippet? {
            if let hit = allSnippets.first(where: { $0.enabled && $0.hasKeyword && $0.normalizedKeyword.caseInsensitiveCompare(reference) == .orderedSame }) {
                return hit
            }
            if let hit = allSnippets.first(where: { $0.enabled && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(reference) == .orderedSame }) {
                return hit
            }
            if let hit = allSnippets.first(where: { $0.hasKeyword && $0.normalizedKeyword.caseInsensitiveCompare(reference) == .orderedSame }) {
                return hit
            }
            return allSnippets.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(reference) == .orderedSame })
        }
    }
}

/// Ranked search across snippets by keyword, name (including Pinyin), and content.
public enum SnippetSearch {
    public struct RankedMatch: Equatable, Sendable {
        public let snippet: Snippet
        public let score: Double
        public let isExactKeyword: Bool

        public init(snippet: Snippet, score: Double, isExactKeyword: Bool) {
            self.snippet = snippet
            self.score = score
            self.isExactKeyword = isExactKeyword
        }
    }

    public static func search(
        _ query: String,
        in snippets: [Snippet],
        includeDisabled: Bool = false,
        searchFields: [String] = []
    ) -> [RankedMatch] {
        let pool = includeDisabled ? snippets : snippets.filter(\.enabled)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return pool
                .sorted { lhs, rhs in
                    if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                    return lhs.name.localizedCompare(rhs.name) == .orderedAscending
                }
                .map { RankedMatch(snippet: $0, score: 100, isExactKeyword: false) }
        }

        let lowerQuery = trimmed.lowercased()
        var matches: [RankedMatch] = []
        for snippet in pool {
            let keyword = snippet.normalizedKeyword
            let lowerKeyword = keyword.lowercased()
            let lowerName = snippet.name.lowercased()
            var bestScore: Double = 0
            var exactKeyword = false

            if !lowerKeyword.isEmpty {
                if lowerKeyword == lowerQuery {
                    bestScore = max(bestScore, 1000)
                    exactKeyword = true
                } else if lowerKeyword.hasPrefix(lowerQuery) {
                    bestScore = max(bestScore, 850)
                } else if lowerKeyword.contains(lowerQuery) {
                    bestScore = max(bestScore, 650)
                }
            }

            if lowerName == lowerQuery {
                bestScore = max(bestScore, 800)
            } else if lowerName.hasPrefix(lowerQuery) {
                bestScore = max(bestScore, 700)
            } else if snippet.name.localizedStandardContains(trimmed) {
                bestScore = max(bestScore, 600)
            } else if PinyinMatcher.matches(trimmed, in: snippet.name) {
                bestScore = max(bestScore, 520)
            }

            if searchFields.contains(where: { snippet.attributes?[$0]?.localizedStandardContains(trimmed) == true }) {
                bestScore = max(bestScore, 540)
            }
            if bestScore == 0 {
                if snippet.content.localizedStandardContains(trimmed) {
                    bestScore = 350
                } else if PinyinMatcher.matches(trimmed, in: snippet.content) {
                    bestScore = 250
                }
            }

            if bestScore > 0 {
                matches.append(RankedMatch(snippet: snippet, score: bestScore, isExactKeyword: exactKeyword))
            }
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.snippet.updatedAt != rhs.snippet.updatedAt { return lhs.snippet.updatedAt > rhs.snippet.updatedAt }
            return lhs.snippet.name.localizedCompare(rhs.snippet.name) == .orderedAscending
        }
        return matches
    }
}

/// Candidate keyword registered for global suffix auto-expansion.
public struct SnippetKeywordCandidate: Equatable, Hashable, Sendable {
    public let id: String
    public let keyword: String

    public init(id: String, keyword: String) {
        self.id = id
        self.keyword = keyword
    }
}

/// Match emitted when the rolling suffix buffer ends with a registered keyword.
public struct SnippetKeywordMatch: Equatable, Sendable {
    public let snippetID: String
    public let keyword: String
    public let backspaceCount: Int

    public init(snippetID: String, keyword: String, backspaceCount: Int) {
        self.snippetID = snippetID
        self.keyword = keyword
        self.backspaceCount = backspaceCount
    }
}

/// Bounded in-memory-only rolling suffix buffer for global keyword expansion.
/// Never persists or logs typed characters, and clears aggressively on navigation, focus changes, or idle timeout.
public struct SnippetKeywordBuffer: Sendable {
    public static let maxAllowedLength = 64
    public static let defaultIdleTimeout: TimeInterval = 5.0

    public var idleTimeout: TimeInterval
    private var text = ""
    private var lastInputAt: Date?

    public init(idleTimeout: TimeInterval = Self.defaultIdleTimeout) {
        self.idleTimeout = idleTimeout
    }

    public var isEmpty: Bool { text.isEmpty }
    public var currentLength: Int { text.count }

    public mutating func clear() {
        text.removeAll(keepingCapacity: false)
        lastInputAt = nil
    }

    public mutating func handleBackspace(at now: Date = Date()) {
        if let lastInputAt, now.timeIntervalSince(lastInputAt) > idleTimeout {
            clear()
            return
        }
        guard !text.isEmpty else { return }
        text.removeLast()
        lastInputAt = text.isEmpty ? nil : now
    }

    /// Only a suffix that can still form a keyword merits a focus check.
    /// Never store unrelated input. A gap after a validated prefix lets Backspace
    /// correct a typo without retaining the mistyped character.
    package mutating func handleCandidate(
        _ input: String, at now: Date = Date(), prefixes: Set<String>,
        candidates: [SnippetKeywordCandidate], validateFocus: () -> Bool
    ) -> SnippetKeywordMatch? {
        if let lastInputAt, now.timeIntervalSince(lastInputAt) > idleTimeout { clear() }
        var suffix = (text + input).suffix(Self.maxAllowedLength)
        while !suffix.isEmpty && !prefixes.contains(String(suffix)) {
            suffix.removeFirst()
        }
        guard !suffix.isEmpty else {
            if !text.isEmpty {
                text = String((text + String(repeating: "\0", count: input.count)).suffix(Self.maxAllowedLength))
                if text.allSatisfy({ $0 == "\0" }) { clear() } else { lastInputAt = now }
            }
            return nil
        }
        guard validateFocus() else {
            clear()
            return nil
        }
        // Multi-character events can include unrelated text before the suffix.
        if suffix.count < input.count {
            let candidate = String(suffix)
            clear()
            return handleText(candidate, at: now, candidates: candidates)
        }
        return handleText(input, at: now, candidates: candidates)
    }

    public mutating func handleText(
        _ input: String,
        at now: Date = Date(),
        candidates: [SnippetKeywordCandidate]
    ) -> SnippetKeywordMatch? {
        guard !input.isEmpty else { return nil }
        let activeCandidates = candidates.filter { !$0.keyword.isEmpty }
        guard let longestKeyword = activeCandidates.map(\.keyword.count).max(), longestKeyword > 0 else {
            clear()
            return nil
        }
        let maxLength = min(Self.maxAllowedLength, longestKeyword)
        if let lastInputAt, now.timeIntervalSince(lastInputAt) > idleTimeout {
            clear()
        }
        text.append(input)
        lastInputAt = now
        if text.count > maxLength {
            text = String(text.suffix(maxLength))
        }

        var matched: SnippetKeywordCandidate?
        for candidate in activeCandidates {
            guard candidate.keyword.count <= maxLength, text.hasSuffix(candidate.keyword) else { continue }
            if let current = matched {
                if candidate.keyword.count > current.keyword.count {
                    matched = candidate
                }
            } else {
                matched = candidate
            }
        }
        guard let matched else { return nil }
        clear()
        return SnippetKeywordMatch(
            snippetID: matched.id,
            keyword: matched.keyword,
            backspaceCount: matched.keyword.count
        )
    }
}

/// Security & privacy exclusion policy for global snippet auto-expansion.
public struct SnippetExclusionPolicy: Equatable, Sendable {
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.apple.SecurityAgent"
    ]

    private let excludedBundleIDs: Set<String>

    public init(excludedBundleIDs: some Sequence<String> = Self.defaultExcludedBundleIDs) {
        var normalized = Set(excludedBundleIDs.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })
        normalized.insert("com.apple.securityagent")
        self.excludedBundleIDs = normalized
    }

    public func isExcluded(
        bundleID: String?,
        isSecureInputEnabled: Bool,
        focusedElementRole: String? = nil,
        focusedElementSubrole: String? = nil
    ) -> Bool {
        if isSecureInputEnabled { return true }
        if focusedElementSubrole == "AXSecureTextField" || focusedElementRole == "AXSecureTextField" {
            return true
        }
        if let bundleID {
            let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if excludedBundleIDs.contains(normalized) { return true }
        }
        return false
    }
}
