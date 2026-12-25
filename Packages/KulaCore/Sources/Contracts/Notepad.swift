import Foundation

/// A user note stored in the built-in Notepad.
public struct NoteItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var content: String
    public let createdAt: Date
    public var updatedAt: Date
    public var lastOpenedAt: Date?
    // Older notes have no pin field.
    private var pinned: Bool?
    public var isPinned: Bool {
        get { pinned == true }
        set { pinned = newValue ? true : nil }
    }

    public init(
        id: String = UUID().uuidString,
        content: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// First non-empty line with leading Markdown block markers stripped.
    /// Returns `nil` when the note has no visible title text so the UI can show a localized placeholder.
    public var derivedTitle: String? {
        guard !content.isEmpty else { return nil }
        var lineStart = content.startIndex
        var index = content.startIndex
        while index < content.endIndex {
            let ch = content[index]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                let trimmed = content[lineStart..<index].trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let stripped = Self.stripLeadingMarkdownBlockMarkers(trimmed)
                    if !stripped.isEmpty { return stripped }
                }
                index = content.index(after: index)
                lineStart = index
            } else {
                index = content.index(after: index)
            }
        }
        if lineStart < content.endIndex {
            let trimmed = content[lineStart..<content.endIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let stripped = Self.stripLeadingMarkdownBlockMarkers(trimmed)
                if !stripped.isEmpty { return stripped }
            }
        }
        return nil
    }

    /// Concise single-line summary derived from the remaining non-empty content lines
    /// (or the stripped body when single-line) for the `⌘P` note list.
    public var derivedExcerpt: String {
        let maxLength = 160
        var titleLineIndex: Int?
        var strippedLines: [String] = []

        for rawLine in Self.splitLines(content) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let stripped = Self.stripLeadingMarkdownBlockMarkers(trimmed)
            guard !stripped.isEmpty else { continue }
            if titleLineIndex == nil {
                titleLineIndex = strippedLines.count
            }
            strippedLines.append(stripped)
        }

        guard let titleIndex = titleLineIndex else { return "" }
        let bodyLines: ArraySlice<String>
        if strippedLines.count > titleIndex + 1 {
            bodyLines = strippedLines[(titleIndex + 1)...]
        } else {
            bodyLines = strippedLines[titleIndex...titleIndex]
        }

        let joined = bodyLines
            .map(Self.collapseWhitespace)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard joined.count > maxLength else { return joined }
        let prefix = joined.prefix(maxLength).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "…"
    }

    // MARK: - Markdown Block Stripping Helpers

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines: [String] = []
        var lineStart = text.startIndex
        var index = text.startIndex

        while index < text.endIndex {
            let ch = text[index]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                lines.append(String(text[lineStart..<index]))
                index = text.index(after: index)
                lineStart = index
            } else {
                index = text.index(after: index)
            }
        }
        lines.append(String(text[lineStart..<text.endIndex]))
        return lines
    }

    private static func isHorizontalWhitespace(_ ch: Character) -> Bool {
        ch == " " || ch == "\t"
    }

    private static func trimLeadingHorizontalWhitespace(_ slice: Substring) -> Substring {
        var index = slice.startIndex
        while index < slice.endIndex, isHorizontalWhitespace(slice[index]) {
            index = slice.index(after: index)
        }
        return slice[index...]
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func stripLeadingMarkdownBlockMarkers(_ rawLine: String) -> String {
        var remaining = rawLine[...]

        while true {
            remaining = trimLeadingHorizontalWhitespace(remaining)
            guard !remaining.isEmpty else { return "" }

            // Blockquote: `>` repeated with optional horizontal whitespace.
            if remaining.first == ">" {
                remaining = remaining.dropFirst()
                continue
            }

            // ATX heading: `#`..`######` followed by horizontal whitespace (or marker-only line).
            if remaining.first == "#" {
                var hashCount = 0
                var cursor = remaining.startIndex
                while cursor < remaining.endIndex, remaining[cursor] == "#", hashCount < 7 {
                    hashCount += 1
                    cursor = remaining.index(after: cursor)
                }
                if (1...6).contains(hashCount) {
                    if cursor == remaining.endIndex {
                        return ""
                    }
                    if isHorizontalWhitespace(remaining[cursor]) {
                        remaining = remaining[cursor...]
                        continue
                    }
                }
            }

            // Task list & unordered list markers (`-`, `*`, `+`).
            if let first = remaining.first, first == "-" || first == "*" || first == "+" {
                let afterBullet = remaining.index(after: remaining.startIndex)
                if afterBullet == remaining.endIndex {
                    return ""
                }
                if isHorizontalWhitespace(remaining[afterBullet]) {
                    var cursor = afterBullet
                    while cursor < remaining.endIndex, isHorizontalWhitespace(remaining[cursor]) {
                        cursor = remaining.index(after: cursor)
                    }
                    if cursor < remaining.endIndex, remaining[cursor] == "[" {
                        let stateIdx = remaining.index(after: cursor)
                        if stateIdx < remaining.endIndex {
                            let stateChar = remaining[stateIdx]
                            let closeIdx = remaining.index(after: stateIdx)
                            if (stateChar == " " || stateChar == "x" || stateChar == "X"),
                               closeIdx < remaining.endIndex,
                               remaining[closeIdx] == "]" {
                                let afterClose = remaining.index(after: closeIdx)
                                if afterClose == remaining.endIndex {
                                    return ""
                                }
                                if isHorizontalWhitespace(remaining[afterClose]) {
                                    remaining = remaining[afterClose...]
                                    continue
                                }
                            }
                        }
                    }
                    remaining = remaining[afterBullet...]
                    continue
                }
            }

            // Ordered list markers (`1.`, `2)` + horizontal whitespace).
            if let first = remaining.first, first.isASCII && first.isNumber {
                var cursor = remaining.startIndex
                while cursor < remaining.endIndex,
                      remaining[cursor].isASCII && remaining[cursor].isNumber {
                    cursor = remaining.index(after: cursor)
                }
                if cursor < remaining.endIndex,
                   remaining[cursor] == "." || remaining[cursor] == ")" {
                    let afterDelim = remaining.index(after: cursor)
                    if afterDelim == remaining.endIndex {
                        return ""
                    }
                    if isHorizontalWhitespace(remaining[afterDelim]) {
                        remaining = remaining[afterDelim...]
                        continue
                    }
                }
            }

            break
        }

        return String(remaining).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Platform-independent window geometry persisted for the Notepad window.
public struct NotepadWindowRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

/// Persisted state of the built-in Notepad.
public struct NotepadState: Codable, Equatable, Sendable {
    public var notes: [NoteItem]
    public var lastSelectedNoteID: String?
    public var windowFrame: NotepadWindowRect?

    public init(
        notes: [NoteItem] = [],
        lastSelectedNoteID: String? = nil,
        windowFrame: NotepadWindowRect? = nil
    ) {
        self.notes = notes
        self.lastSelectedNoteID = lastSelectedNoteID
        self.windowFrame = windowFrame
    }

    private enum CodingKeys: String, CodingKey {
        case notes
        case lastSelectedNoteID
        case windowFrame
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.notes = try container.decodeIfPresent([NoteItem].self, forKey: .notes) ?? []
        self.lastSelectedNoteID = try container.decodeIfPresent(String.self, forKey: .lastSelectedNoteID)
        self.windowFrame = try container.decodeIfPresent(NotepadWindowRect.self, forKey: .windowFrame)
    }
}

/// Pure window placement resolver that keeps the Notepad window fully inside visible screen bounds.
public enum NotepadWindowPlacement {
    public static func resolvedFrame(
        saved: NotepadWindowRect?,
        visibleScreens: [NotepadWindowRect],
        activeScreen: NotepadWindowRect?,
        defaultSize: (width: Double, height: Double) = (460, 520),
        minimumSize: (width: Double, height: Double) = (340, 320)
    ) -> NotepadWindowRect {
        let validScreens = visibleScreens.filter(\.isValid)
        let validActive = activeScreen?.isValid == true ? activeScreen : nil
        let screens = validScreens.isEmpty ? (validActive.map { [$0] } ?? []) : validScreens
        let fallbackScreen = validActive ?? screens.first

        guard let fallbackScreen else {
            let desiredWidth = saved?.isValid == true ? saved!.width : defaultSize.width
            let desiredHeight = saved?.isValid == true ? saved!.height : defaultSize.height
            let width = max(desiredWidth, minimumSize.width)
            let height = max(desiredHeight, minimumSize.height)
            let originX = saved?.isValid == true ? saved!.x : 0
            let originY = saved?.isValid == true ? saved!.y : 0
            return NotepadWindowRect(x: originX, y: originY, width: width, height: height)
        }

        guard let saved, saved.isValid else {
            return centeredFrame(size: defaultSize, in: fallbackScreen, minimumSize: minimumSize)
        }

        if let intersectingScreen = bestIntersectingScreen(for: saved, in: screens, preferred: validActive) {
            let size = clampedSize(
                desired: (saved.width, saved.height),
                in: intersectingScreen,
                minimumSize: minimumSize
            )
            return clampedOriginFrame(
                origin: (saved.x, saved.y),
                size: size,
                in: intersectingScreen
            )
        }

        // Saved frame is completely off-screen (e.g., external display disconnected):
        // relocate onto the active/primary screen while preserving clamped dimensions.
        return centeredFrame(size: (saved.width, saved.height), in: fallbackScreen, minimumSize: minimumSize)
    }

    private static func intersectionArea(_ lhs: NotepadWindowRect, _ rhs: NotepadWindowRect) -> Double {
        let overlapWidth = min(lhs.maxX, rhs.maxX) - max(lhs.minX, rhs.minX)
        let overlapHeight = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
        guard overlapWidth > 0, overlapHeight > 0 else { return 0 }
        return overlapWidth * overlapHeight
    }

    private static func bestIntersectingScreen(
        for frame: NotepadWindowRect,
        in screens: [NotepadWindowRect],
        preferred: NotepadWindowRect?
    ) -> NotepadWindowRect? {
        var bestScreen: NotepadWindowRect?
        var bestArea: Double = 0

        for screen in screens {
            let area = intersectionArea(frame, screen)
            guard area > 0 else { continue }
            if area > bestArea || (area == bestArea && screen == preferred) {
                bestArea = area
                bestScreen = screen
            }
        }
        return bestScreen
    }

    private static func clampedSize(
        desired: (width: Double, height: Double),
        in screen: NotepadWindowRect,
        minimumSize: (width: Double, height: Double)
    ) -> (width: Double, height: Double) {
        let minWidth = min(minimumSize.width, screen.width)
        let minHeight = min(minimumSize.height, screen.height)
        let width = min(screen.width, max(minWidth, desired.width))
        let height = min(screen.height, max(minHeight, desired.height))
        return (width, height)
    }

    private static func clampedOriginFrame(
        origin: (x: Double, y: Double),
        size: (width: Double, height: Double),
        in screen: NotepadWindowRect
    ) -> NotepadWindowRect {
        let maxOriginX = screen.x + max(0, screen.width - size.width)
        let maxOriginY = screen.y + max(0, screen.height - size.height)
        let clampedX = min(maxOriginX, max(screen.x, origin.x))
        let clampedY = min(maxOriginY, max(screen.y, origin.y))
        return NotepadWindowRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
    }

    private static func centeredFrame(
        size: (width: Double, height: Double),
        in screen: NotepadWindowRect,
        minimumSize: (width: Double, height: Double)
    ) -> NotepadWindowRect {
        let resolvedSize = clampedSize(desired: size, in: screen, minimumSize: minimumSize)
        let originX = screen.x + (screen.width - resolvedSize.width) / 2.0
        let originY = screen.y + (screen.height - resolvedSize.height) / 2.0
        return clampedOriginFrame(origin: (originX, originY), size: resolvedSize, in: screen)
    }
}
