import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Contracts
import os

public enum ApplicationMenuSearchError: Error, Equatable, Sendable {
    case accessibility
    case unavailable
    case actionFailed
    case forbiddenTarget(String)
}

/// Bounds for Accessibility menu-tree traversal so oversized menus (History, Bookmarks, Fonts)
/// never stall or starve sibling top-level menus.
public struct ApplicationMenuTraversalLimits: Sendable, Equatable {
    public let maxDepth: Int
    public let maxNodes: Int
    public let maxItems: Int
    public let maxChildrenPerMenu: Int
    public let messagingTimeout: Float

    public init(
        maxDepth: Int = 5,
        maxNodes: Int = 1200,
        maxItems: Int = 800,
        maxChildrenPerMenu: Int = 150,
        messagingTimeout: Float = 0.25
    ) {
        self.maxDepth = max(1, maxDepth)
        self.maxNodes = max(1, maxNodes)
        self.maxItems = max(1, maxItems)
        self.maxChildrenPerMenu = max(1, maxChildrenPerMenu)
        self.messagingTimeout = max(0.05, messagingTimeout)
    }

    public static let `default` = ApplicationMenuTraversalLimits()
}

/// Raw Accessibility shortcut attributes attached to an `AXMenuItem`.
public struct ApplicationMenuShortcutSpec: Sendable, Equatable {
    public let cmdChar: String?
    public let modifiers: Int?
    public let virtualKey: Int?
    public let glyph: Int?

    public init(
        cmdChar: String? = nil,
        modifiers: Int? = nil,
        virtualKey: Int? = nil,
        glyph: Int? = nil
    ) {
        self.cmdChar = cmdChar
        self.modifiers = modifiers
        self.virtualKey = virtualKey
        self.glyph = glyph
    }
}

/// Formats macOS Accessibility menu-item shortcut attributes into display symbols (e.g. `⇧⌘E`).
///
/// `kAXMenuItemCmdModifiersAttribute` uses Carbon Menu Manager bitmasks where Command (`⌘`)
/// is implicit unless bit 3 (`kMenuNoCommandModifier = 8`) is set.
public enum ApplicationMenuShortcutFormatter {
    public static let shiftModifierMask = 1 << 0       // kMenuShiftModifier
    public static let optionModifierMask = 1 << 1      // kMenuOptionModifier
    public static let controlModifierMask = 1 << 2     // kMenuControlModifier
    public static let noCommandModifierMask = 1 << 3   // kMenuNoCommandModifier
    public static let functionModifierMask = 1 << 4    // macOS Globe/Fn modifier in AXMenuItemCmdModifiers

    public static func format(_ spec: ApplicationMenuShortcutSpec?) -> String? {
        guard let spec else { return nil }
        guard let key = resolveKey(spec) else { return nil }
        let mask = spec.modifiers ?? 0
        var prefix = ""
        if (mask & functionModifierMask) != 0 { prefix.append("🌐") }
        if (mask & controlModifierMask) != 0 { prefix.append("⌃") }
        if (mask & optionModifierMask) != 0 { prefix.append("⌥") }
        if (mask & shiftModifierMask) != 0 { prefix.append("⇧") }
        if (mask & noCommandModifierMask) == 0 { prefix.append("⌘") }
        return prefix + key
    }

    private static func resolveKey(_ spec: ApplicationMenuShortcutSpec) -> String? {
        if let glyph = spec.glyph, glyph > 0, let mapped = glyphSymbol(glyph) {
            return mapped
        }
        if let rawChar = spec.cmdChar, !rawChar.isEmpty, let mapped = commandCharSymbol(rawChar) {
            return mapped
        }
        if let virtualKey = spec.virtualKey, virtualKey > 0, let mapped = virtualKeySymbol(virtualKey) {
            return mapped
        }
        return nil
    }

    private static func glyphSymbol(_ glyph: Int) -> String? {
        switch glyph {
        case 0x02: "⇥"       // kMenuTabRightGlyph
        case 0x03: "⇤"       // kMenuTabLeftGlyph
        case 0x04: "⌤"       // kMenuEnterGlyph
        case 0x09: "Space"   // kMenuSpaceGlyph
        case 0x0A: "⌦"       // kMenuDeleteRightGlyph
        case 0x0B, 0x0C, 0x0D: "↩" // kMenuReturnGlyph / R2L / Nonmarking
        case 0x17: "⌫"       // kMenuDeleteLeftGlyph
        case 0x1B: "⎋"       // kMenuEscapeGlyph
        case 0x1C: "⌧"       // kMenuClearGlyph
        case 0x62: "⇞"       // kMenuPageUpGlyph
        case 0x64: "←"       // kMenuLeftArrowGlyph
        case 0x65: "→"       // kMenuRightArrowGlyph
        case 0x66: "↖"       // kMenuNorthwestArrowGlyph
        case 0x68: "↑"       // kMenuUpArrowGlyph
        case 0x69: "↘"       // kMenuSoutheastArrowGlyph
        case 0x6A: "↓"       // kMenuDownArrowGlyph
        case 0x6B: "⇟"       // kMenuPageDownGlyph
        case 0x6F...0x7A: "F\(glyph - 0x6E)" // kMenuF1Glyph...kMenuF12Glyph
        case 0x87...0x89: "F\(glyph - 0x87 + 13)" // kMenuF13Glyph...kMenuF15Glyph
        default: nil
        }
    }

    private static func commandCharSymbol(_ raw: String) -> String? {
        switch raw {
        case "\r", "\n": return "↩"
        case "\t": return "⇥"
        case "\u{08}", "\u{7F}": return "⌫"
        case "\u{1B}": return "⎋"
        case " ": return "Space"
        case "\u{F700}": return "↑"
        case "\u{F701}": return "↓"
        case "\u{F702}": return "←"
        case "\u{F703}": return "→"
        case "\u{F728}": return "⌦"
        case "\u{F729}": return "↖"
        case "\u{F72B}": return "↘"
        case "\u{F72C}": return "⇞"
        case "\u{F72D}": return "⇟"
        default: break
        }
        if let scalar = raw.unicodeScalars.first, raw.unicodeScalars.count == 1 {
            if (0xF704...0xF712).contains(scalar.value) {
                return "F\(scalar.value - 0xF704 + 1)"
            }
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        let trimmed = raw.trimmingCharacters(in: .controlCharacters.union(.newlines))
        guard !trimmed.isEmpty else { return nil }
        return trimmed.uppercased()
    }

    private static func virtualKeySymbol(_ code: Int) -> String? {
        switch code {
        case kVK_Return, kVK_ANSI_KeypadEnter: "↩"
        case kVK_Tab: "⇥"
        case kVK_Space: "Space"
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_Escape: "⎋"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_DownArrow: "↓"
        case kVK_UpArrow: "↑"
        case kVK_Home: "↖"
        case kVK_End: "↘"
        case kVK_PageUp: "⇞"
        case kVK_PageDown: "⇟"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: nil
        }
    }
}

/// Extracts tab-delimited shortcut suffixes embedded inside `AXTitle` by Electron/custom apps
/// (e.g. `"强制重新加载\t⌘⇧R"`, `"设置\t⌘,"`, `"放大\t⌘=, ⌘⇧+, ⌘Numpad +"`).
public enum ApplicationMenuTitleParser {
    public struct Parsed: Sendable, Equatable {
        public let title: String
        public let embeddedShortcut: String?
    }

    private struct ParsedShortcut {
        var hasGlobe = false
        var hasControl = false
        var hasOption = false
        var hasShift = false
        var hasCommand = false
        var key: String

        var hasAnyModifier: Bool {
            hasGlobe || hasControl || hasOption || hasShift || hasCommand
        }

        var formatted: String {
            var prefix = ""
            if hasGlobe { prefix.append("🌐") }
            if hasControl { prefix.append("⌃") }
            if hasOption { prefix.append("⌥") }
            if hasShift { prefix.append("⇧") }
            if hasCommand { prefix.append("⌘") }
            return prefix + key
        }
    }

    public static func parse(_ rawTitle: String) -> Parsed {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tabIndex = trimmed.firstIndex(of: "\t") else {
            return Parsed(title: trimmed, embeddedShortcut: nil)
        }

        let lhs = trimmed[..<tabIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = trimmed[trimmed.index(after: tabIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lhs.isEmpty else {
            let collapsed = trimmed.replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Parsed(title: collapsed, embeddedShortcut: nil)
        }
        guard !rhs.isEmpty else {
            return Parsed(title: lhs, embeddedShortcut: nil)
        }

        if let shortcut = parseEmbeddedShortcutList(rhs) {
            return Parsed(title: lhs, embeddedShortcut: shortcut)
        }

        let cleanedRHS = rhs.replacingOccurrences(of: "\t", with: " ")
        return Parsed(title: "\(lhs) \(cleanedRHS)", embeddedShortcut: nil)
    }

    private static func parseEmbeddedShortcutList(_ raw: String) -> String? {
        if let single = parseSingleShortcut(raw) {
            return single.formatted
        }
        guard raw.contains(", ") else { return nil }
        let segments = raw.components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard segments.count >= 2 else { return nil }
        var parsed: [ParsedShortcut] = []
        for segment in segments {
            guard let item = parseSingleShortcut(segment) else { return nil }
            parsed.append(item)
        }
        return parsed.first?.formatted
    }

    private static func parseSingleShortcut(_ raw: String) -> ParsedShortcut? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Symbol-prefixed shortcuts: e.g. "⌘⇧R", "⌘,", "⌘=", "⌘Numpad +", "🌐⌃F"
        var index = trimmed.startIndex
        var parsed = ParsedShortcut(key: "")
        while index < trimmed.endIndex {
            let ch = trimmed[index]
            if ch.isWhitespace {
                index = trimmed.index(after: index)
                continue
            }
            switch ch {
            case "🌐": parsed.hasGlobe = true
            case "⌃": parsed.hasControl = true
            case "⌥": parsed.hasOption = true
            case "⇧": parsed.hasShift = true
            case "⌘": parsed.hasCommand = true
            default:
                break
            }
            if "🌐⌃⌥⇧⌘".contains(ch) {
                index = trimmed.index(after: index)
                continue
            }
            break
        }

        if parsed.hasAnyModifier {
            let remainder = trimmed[index...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = normalizeKey(remainder, hasModifier: true) else { return nil }
            parsed.key = key
            return parsed
        }

        // Word/plus-delimited shortcuts: e.g. "Cmd+Shift+R", "Ctrl+Alt+I"
        if trimmed.contains("+") {
            let parts = splitPlusSeparatedShortcut(trimmed)
            guard parts.count >= 2 else { return nil }
            for modifierPart in parts.dropLast() {
                switch modifierPart.lowercased() {
                case "fn", "globe", "🌐": parsed.hasGlobe = true
                case "ctrl", "control", "⌃": parsed.hasControl = true
                case "opt", "option", "alt", "⌥": parsed.hasOption = true
                case "shift", "⇧": parsed.hasShift = true
                case "cmd", "command", "meta", "super", "⌘": parsed.hasCommand = true
                default: return nil
                }
            }
            guard parsed.hasAnyModifier,
                  let key = normalizeKey(parts.last ?? "", hasModifier: true) else {
                return nil
            }
            parsed.key = key
            return parsed
        }

        // Unmodified special keys only (e.g. "F12", "Esc", "↩", "⌫")
        if let key = normalizeKey(trimmed, hasModifier: false) {
            return ParsedShortcut(key: key)
        }
        return nil
    }

    private static func splitPlusSeparatedShortcut(_ raw: String) -> [String] {
        // Handle trailing literal "+" key such as "Cmd+Shift++" or "Cmd++".
        if raw.hasSuffix("++") {
            let prefix = String(raw.dropLast(2))
            let head = prefix.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return head + ["+"]
        }
        return raw.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func normalizeKey(_ raw: String, hasModifier: Bool) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        switch lowered {
        case "return", "enter", "↩", "↵", "⏎": return "↩"
        case "tab", "⇥": return "⇥"
        case "backtab", "⇤": return "⇤"
        case "space", "spacebar": return "Space"
        case "delete", "backspace", "del", "⌫": return "⌫"
        case "forwarddelete", "forward delete", "⌦": return "⌦"
        case "esc", "escape", "⎋": return "⎋"
        case "up", "uparrow", "↑": return "↑"
        case "down", "downarrow", "↓": return "↓"
        case "left", "leftarrow", "←": return "←"
        case "right", "rightarrow", "→": return "→"
        case "home", "↖": return "↖"
        case "end", "↘": return "↘"
        case "pageup", "page up", "pgup", "⇞": return "⇞"
        case "pagedown", "page down", "pgdn", "⇟": return "⇟"
        case "plus": return hasModifier ? "+" : nil
        case "minus": return hasModifier ? "-" : nil
        default: break
        }

        if lowered.hasPrefix("f"), let number = Int(lowered.dropFirst()), (1...24).contains(number) {
            return "F\(number)"
        }

        guard hasModifier else { return nil }

        if lowered.hasPrefix("numpad ") || lowered.hasPrefix("num ") {
            let suffix = trimmed.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
            guard !suffix.isEmpty, suffix.count <= 6 else { return nil }
            return trimmed
        }

        guard trimmed.count == 1, let scalar = trimmed.unicodeScalars.first, scalar.value >= 0x21, scalar.value < 0x7F else {
            return nil
        }
        return trimmed.uppercased()
    }
}

/// Shared filtering rules for live AX menu traversal and pure unit-test trees.
public enum ApplicationMenuFilter {
    private static let appleMenuTitles: Set<String> = ["apple", "", "\u{F8FF}"]

    private static let servicesMenuTitles: Set<String> = [
        "services",
        "服务", "服務",
        "サービス",
        "서비스",
        "servicios",
        "serviços",
        "dienste",
        "servizi",
    ]

    public static func isAppleMenu(title: String) -> Bool {
        appleMenuTitles.contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isServicesMenu(title: String) -> Bool {
        servicesMenuTitles.contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isSeparator(title: String, subrole: String? = nil, roleDescription: String? = nil) -> Bool {
        if subrole == "AXMenuItemSeparator" { return true }
        if let desc = roleDescription?.lowercased(), desc == "separator" { return true }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "-"
    }

    static func normalizeTitleForComparison(_ title: String) -> String {
        var value = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix("…") {
            value.removeLast()
        }
        while value.hasSuffix("...") {
            value.removeLast(3)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Panel-scoped snapshot of a foreground application's executable menu-bar items, retaining
/// exact `AXUIElement` targets so `Return` triggers the exact item without re-walking the tree.
public final class ApplicationMenuSnapshot: @unchecked Sendable {
    public struct Entry: Sendable, Equatable {
        public let id: String
        public let title: String
        public let path: [String]
        public let shortcut: String?
        public let applicationName: String
        public let applicationPath: String
        public let processIdentifier: pid_t

        let normalizedTitle: String
        let normalizedTitleWithoutEllipsis: String
        let normalizedBreadcrumb: String
        let normalizedFullPath: String
        let titlePinyin: PinyinCandidate?
        let breadcrumbPinyin: PinyinCandidate?
        let fullPathPinyin: PinyinCandidate?

        public var breadcrumb: String {
            path.joined(separator: " › ")
        }

        public var fullPath: String {
            path.isEmpty ? title : "\(breadcrumb) › \(title)"
        }

        public init(
            id: String,
            title: String,
            path: [String],
            shortcut: String? = nil,
            applicationName: String = "",
            applicationPath: String = "",
            processIdentifier: pid_t = 0
        ) {
            self.id = id
            self.title = title
            self.path = path
            self.shortcut = shortcut
            self.applicationName = applicationName
            self.applicationPath = applicationPath
            self.processIdentifier = processIdentifier
            let crumb = path.joined(separator: " › ")
            let full = path.isEmpty ? title : "\(crumb) › \(title)"
            self.normalizedTitle = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            self.normalizedTitleWithoutEllipsis = ApplicationMenuFilter.normalizeTitleForComparison(title)
            self.normalizedBreadcrumb = crumb.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            self.normalizedFullPath = full.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            self.titlePinyin = PinyinCandidate(title)
            self.breadcrumbPinyin = crumb.isEmpty ? nil : PinyinCandidate(crumb)
            self.fullPathPinyin = PinyinCandidate(full)
        }
    }

    public let applicationName: String
    public let applicationPath: String
    public let processIdentifier: pid_t
    public let entries: [Entry]
    public let isTruncated: Bool
    private let entriesByID: [String: Entry]
    private let targets: [String: AXUIElement]

    public init(
        applicationName: String,
        applicationPath: String,
        processIdentifier: pid_t,
        entries: [Entry],
        isTruncated: Bool = false
    ) {
        self.applicationName = applicationName
        self.applicationPath = applicationPath
        self.processIdentifier = processIdentifier
        self.entries = entries
        self.isTruncated = isTruncated
        self.entriesByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.targets = [:]
    }

    private init(
        applicationName: String,
        applicationPath: String,
        processIdentifier: pid_t,
        entries: [Entry],
        targets: [String: AXUIElement],
        isTruncated: Bool
    ) {
        self.applicationName = applicationName
        self.applicationPath = applicationPath
        self.processIdentifier = processIdentifier
        self.entries = entries
        self.entriesByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.targets = targets
        self.isTruncated = isTruncated
    }

    public func entry(for id: String) -> Entry? {
        entriesByID[id]
    }

    /// Filters and ranks menu entries by title, parent breadcrumb path, Chinese Pinyin (full and initials),
    /// and multi-term queries.
    public static func results(from entries: [Entry], query: String) -> [SearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return entries.enumerated().map { index, entry in
                SearchResult(
                    source: .keyword,
                    target: TargetRef(kind: "application-menu-item", identifier: entry.id),
                    title: entry.title,
                    subtitle: entry.breadcrumb,
                    actions: [.open],
                    score: Double(max(1, entries.count - index))
                )
            }
        }

        let normalizedFullQuery = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let fullQueryPinyin = PinyinMatcher.normalizeQuery(trimmed)
        let rawTerms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        let terms: [(normalized: String, pinyin: [UInt8]?)] = rawTerms.map { term in
            (
                term.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil),
                PinyinMatcher.normalizeQuery(term)
            )
        }

        var ranked: [(index: Int, score: Double, entry: Entry)] = []
        ranked.reserveCapacity(min(entries.count, 64))

        for (index, entry) in entries.enumerated() {
            guard let score = matchScore(
                entry: entry,
                normalizedFullQuery: normalizedFullQuery,
                fullQueryPinyin: fullQueryPinyin,
                terms: terms
            ) else { continue }
            ranked.append((index, score, entry))
        }

        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.path.count != rhs.entry.path.count {
                return lhs.entry.path.count < rhs.entry.path.count
            }
            if lhs.entry.title.count != rhs.entry.title.count {
                return lhs.entry.title.count < rhs.entry.title.count
            }
            return lhs.index < rhs.index
        }

        return ranked.map { item in
            SearchResult(
                source: .keyword,
                target: TargetRef(kind: "application-menu-item", identifier: item.entry.id),
                title: item.entry.title,
                subtitle: item.entry.breadcrumb,
                actions: [.open],
                score: item.score
            )
        }
    }

    private static func matchScore(
        entry: Entry,
        normalizedFullQuery: String,
        fullQueryPinyin: [UInt8]?,
        terms: [(normalized: String, pinyin: [UInt8]?)]
    ) -> Double? {
        var totalScore: Double = 0
        var titleHits = 0

        for term in terms {
            let titleScore = scoreTitle(term: term.normalized, pinyin: term.pinyin, entry: entry)
            let crumbScore = scoreBreadcrumb(term: term.normalized, pinyin: term.pinyin, entry: entry)
            if let titleScore {
                titleHits += 1
                totalScore += max(titleScore, crumbScore ?? 0)
            } else if let crumbScore {
                totalScore += crumbScore
            } else if terms.count == 1, let fullScore = scoreFullPath(term: term.normalized, pinyin: term.pinyin, entry: entry) {
                totalScore += fullScore
            } else {
                return nil
            }
        }

        // Normalize multi-term average so direct title matches consistently outrank breadcrumb-only hits.
        var score = totalScore / Double(terms.count)

        if terms.count > 1 && titleHits > 0 {
            score += Double(titleHits) * 8.0
        }

        // Bonus for full-query match directly against the menu item title.
        if entry.normalizedTitle == normalizedFullQuery || entry.normalizedTitleWithoutEllipsis == normalizedFullQuery {
            score += 45
        } else if entry.normalizedTitle.hasPrefix(normalizedFullQuery) {
            score += 30
        } else if entry.normalizedTitle.contains(normalizedFullQuery) {
            score += 18
        } else if let fullQueryPinyin, let titlePinyin = entry.titlePinyin,
                  let py = PinyinMatcher.score(queryBytes: fullQueryPinyin, in: titlePinyin) {
            score += 12 + py * 12
        }

        return score
    }

    private static func scoreTitle(term: String, pinyin: [UInt8]?, entry: Entry) -> Double? {
        if entry.normalizedTitle == term || entry.normalizedTitleWithoutEllipsis == term {
            return 100
        }
        if entry.normalizedTitle.hasPrefix(term) {
            return 90
        }
        if let range = entry.normalizedTitle.range(of: term) {
            let isWordStart: Bool
            if range.lowerBound == entry.normalizedTitle.startIndex {
                isWordStart = true
            } else {
                let prev = entry.normalizedTitle[entry.normalizedTitle.index(before: range.lowerBound)]
                isWordStart = !prev.isLetter && !prev.isNumber
            }
            return isWordStart ? 84 : 78
        }
        if let pinyin, let candidate = entry.titlePinyin,
           let pyScore = PinyinMatcher.score(queryBytes: pinyin, in: candidate) {
            return 60 + pyScore * 20
        }
        if term.count >= 2, subsequenceMatches(term, in: entry.normalizedTitle) {
            return 50
        }
        return nil
    }

    private static func scoreBreadcrumb(term: String, pinyin: [UInt8]?, entry: Entry) -> Double? {
        guard !entry.normalizedBreadcrumb.isEmpty else { return nil }
        for segment in entry.path {
            let folded = segment.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            if folded == term { return 48 }
            if folded.hasPrefix(term) { return 44 }
        }
        if entry.normalizedBreadcrumb.contains(term) {
            return 38
        }
        if let pinyin, let candidate = entry.breadcrumbPinyin,
           let pyScore = PinyinMatcher.score(queryBytes: pinyin, in: candidate) {
            return 24 + pyScore * 14
        }
        return nil
    }

    private static func scoreFullPath(term: String, pinyin: [UInt8]?, entry: Entry) -> Double? {
        if entry.normalizedFullPath.contains(term) {
            return 32
        }
        if let pinyin, let candidate = entry.fullPathPinyin,
           let pyScore = PinyinMatcher.score(queryBytes: pinyin, in: candidate) {
            return 22 + pyScore * 12
        }
        if term.count >= 3, subsequenceMatches(term, in: entry.normalizedFullPath) {
            return 20
        }
        return nil
    }

    private static func subsequenceMatches(_ query: String, in text: String) -> Bool {
        var qIdx = query.startIndex
        var tIdx = text.startIndex
        while qIdx < query.endIndex && tIdx < text.endIndex {
            if query[qIdx] == text[tIdx] {
                qIdx = query.index(after: qIdx)
            }
            tIdx = text.index(after: tIdx)
        }
        return qIdx == query.endIndex
    }

    // MARK: - Live AX Capture & Execution

    private nonisolated(unsafe) static let menuBarItemAttributeNames: CFArray = [
        kAXRoleAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXEnabledAttribute as CFString,
        kAXChildrenAttribute as CFString,
    ] as CFArray

    private nonisolated(unsafe) static let menuItemAttributeNames: CFArray = [
        kAXRoleAttribute as CFString,
        kAXSubroleAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXEnabledAttribute as CFString,
        kAXMenuItemCmdCharAttribute as CFString,
        kAXMenuItemCmdModifiersAttribute as CFString,
        kAXMenuItemCmdVirtualKeyAttribute as CFString,
        kAXMenuItemCmdGlyphAttribute as CFString,
        kAXChildrenAttribute as CFString,
    ] as CFArray

    private struct CapturedMenus: @unchecked Sendable {
        let entries: [Entry]
        let targets: [String: AXUIElement]
        let isTruncated: Bool
    }

    fileprivate static func capture(
        processIdentifier pid: pid_t,
        limits: ApplicationMenuTraversalLimits = .default
    ) async throws -> ApplicationMenuSnapshot {
        guard AXIsProcessTrusted() else { throw ApplicationMenuSearchError.accessibility }
        guard pid > 0, pid != getpid() else { throw ApplicationMenuSearchError.unavailable }
        let appInfo: (name: String, path: String, bundleID: String?, isForbidden: Bool)? = await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
                return nil
            }
            return (
                app.localizedName ?? "",
                app.bundleURL?.path ?? "",
                app.bundleIdentifier,
                ForbiddenAutomationTargets.isForbidden(application: app)
            )
        }
        guard let appInfo else { throw ApplicationMenuSearchError.unavailable }
        if appInfo.isForbidden {
            throw ApplicationMenuSearchError.forbiddenTarget(appInfo.bundleID ?? appInfo.name)
        }

        let captured = try await captureOnGCD(
            pid: pid,
            applicationName: appInfo.name,
            applicationPath: appInfo.path,
            limits: limits
        )

        return ApplicationMenuSnapshot(
            applicationName: appInfo.name,
            applicationPath: appInfo.path,
            processIdentifier: pid,
            entries: captured.entries,
            targets: captured.targets,
            isTruncated: captured.isTruncated
        )
    }

    /// Captures the menu tree of a specific background `NSRunningApplication` on GCD
    /// without activating or bringing its windows to the foreground.
    fileprivate static func captureBackground(
        application: NSRunningApplication,
        limits: ApplicationMenuTraversalLimits = .default
    ) async throws -> ApplicationMenuSnapshot {
        if ForbiddenAutomationTargets.isForbidden(application: application) {
            throw ApplicationMenuSearchError.forbiddenTarget(
                application.bundleIdentifier ?? application.localizedName ?? "\(application.processIdentifier)"
            )
        }
        guard AXIsProcessTrusted() else { throw ApplicationMenuSearchError.accessibility }
        let pid = application.processIdentifier
        guard pid > 0, pid != getpid(), !application.isTerminated else {
            throw ApplicationMenuSearchError.unavailable
        }
        let appName = application.localizedName ?? ""
        let appPath = application.bundleURL?.path ?? ""

        let captured = try await captureOnGCD(
            pid: pid,
            applicationName: appName,
            applicationPath: appPath,
            limits: limits
        )

        return ApplicationMenuSnapshot(
            applicationName: appName,
            applicationPath: appPath,
            processIdentifier: pid,
            entries: captured.entries,
            targets: captured.targets,
            isTruncated: captured.isTruncated
        )
    }

    private static func captureOnGCD(
        pid: pid_t,
        applicationName: String,
        applicationPath: String,
        limits: ApplicationMenuTraversalLimits
    ) async throws -> CapturedMenus {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result = try captureOnBackgroundThread(
                            pid: pid,
                            applicationName: applicationName,
                            applicationPath: applicationPath,
                            limits: limits,
                            isCancelled: { cancelled.withLock { $0 } }
                        )
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func captureOnBackgroundThread(
        pid: pid_t,
        applicationName: String,
        applicationPath: String,
        limits: ApplicationMenuTraversalLimits,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> CapturedMenus {
        if isCancelled() { throw CancellationError() }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, limits.messagingTimeout)

        var menuBarRef: CFTypeRef?
        let barStatus = AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef)
        guard barStatus == .success, let menuBarRef, CFGetTypeID(menuBarRef) == AXUIElementGetTypeID() else {
            return CapturedMenus(entries: [], targets: [:], isTruncated: false)
        }
        let menuBar = menuBarRef as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBar, limits.messagingTimeout)

        var topChildrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &topChildrenRef) == .success,
              let topItems = topChildrenRef as? [AXUIElement] else {
            return CapturedMenus(entries: [], targets: [:], isTruncated: false)
        }

        var entries: [Entry] = []
        var targets: [String: AXUIElement] = [:]
        var visitedNodes = 0
        var isTruncated = false

        func axRole(of element: AXUIElement) -> String? {
            AXUIElementSetMessagingTimeout(element, limits.messagingTimeout)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &ref) == .success else { return nil }
            return ref as? String
        }

        func axChildren(of element: AXUIElement) -> [AXUIElement] {
            AXUIElementSetMessagingTimeout(element, limits.messagingTimeout)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
                  let list = ref as? [AXUIElement] else { return [] }
            return list
        }

        func walkMenu(_ menuElement: AXUIElement, path: [String], depth: Int, inAppMenu: Bool) throws {
            if isCancelled() { throw CancellationError() }
            let children = axChildren(of: menuElement)
            if children.count > limits.maxChildrenPerMenu {
                isTruncated = true
            }
            for child in children.prefix(limits.maxChildrenPerMenu) {
                if isCancelled() { throw CancellationError() }
                if visitedNodes >= limits.maxNodes || entries.count >= limits.maxItems {
                    isTruncated = true
                    return
                }
                visitedNodes += 1
                AXUIElementSetMessagingTimeout(child, limits.messagingTimeout)
                var valuesRef: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(child, menuItemAttributeNames, [], &valuesRef) == .success,
                      let values = valuesRef as? [AnyObject], values.count >= 9 else { continue }

                guard (values[0] as? String) == (kAXMenuItemRole as String) else { continue }
                if let enabled = values[3] as? Bool, !enabled { continue }

                let subrole = values[1] as? String
                let rawTitle = (values[2] as? String) ?? ""
                let parsedTitle = ApplicationMenuTitleParser.parse(rawTitle)
                let title = parsedTitle.title
                if ApplicationMenuFilter.isSeparator(title: title, subrole: subrole) { continue }

                let nestedChildren = (values[8] as? [AXUIElement]) ?? []
                if let submenu = nestedChildren.first(where: { axRole(of: $0) == (kAXMenuRole as String) }) {
                    if inAppMenu && depth == 1 && ApplicationMenuFilter.isServicesMenu(title: title) {
                        continue
                    }
                    if depth >= limits.maxDepth {
                        isTruncated = true
                        continue
                    }
                    try walkMenu(submenu, path: path + [title], depth: depth + 1, inAppMenu: inAppMenu)
                    continue
                }

                let shortcutSpec = ApplicationMenuShortcutSpec(
                    cmdChar: values[4] as? String,
                    modifiers: (values[5] as? NSNumber)?.intValue,
                    virtualKey: (values[6] as? NSNumber)?.intValue,
                    glyph: (values[7] as? NSNumber)?.intValue
                )
                let shortcut = ApplicationMenuShortcutFormatter.format(shortcutSpec) ?? parsedTitle.embeddedShortcut
                let id = UUID().uuidString
                entries.append(Entry(
                    id: id,
                    title: title,
                    path: path,
                    shortcut: shortcut,
                    applicationName: applicationName,
                    applicationPath: applicationPath,
                    processIdentifier: pid
                ))
                targets[id] = child
            }
        }

        var nonAppleMenuIndex = 0
        for topItem in topItems {
            if isCancelled() { throw CancellationError() }
            if visitedNodes >= limits.maxNodes || entries.count >= limits.maxItems {
                isTruncated = true
                break
            }
            visitedNodes += 1
            AXUIElementSetMessagingTimeout(topItem, limits.messagingTimeout)
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(topItem, menuBarItemAttributeNames, [], &valuesRef) == .success,
                  let values = valuesRef as? [AnyObject], values.count >= 4 else { continue }
            guard (values[0] as? String) == (kAXMenuBarItemRole as String) else { continue }
            if let enabled = values[2] as? Bool, !enabled { continue }
            let topTitle = ((values[1] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !topTitle.isEmpty else { continue }
            // Skip macOS's global Apple menu so search only exposes the active application's own menus.
            if ApplicationMenuFilter.isAppleMenu(title: topTitle) { continue }
            let topChildren = (values[3] as? [AXUIElement]) ?? []
            guard let dropdown = topChildren.first(where: { axRole(of: $0) == (kAXMenuRole as String) }) else { continue }
            let isAppMenu = nonAppleMenuIndex == 0
                || (!applicationName.isEmpty && topTitle.caseInsensitiveCompare(applicationName) == .orderedSame)
            nonAppleMenuIndex += 1
            try walkMenu(dropdown, path: [topTitle], depth: 1, inAppMenu: isAppMenu)
        }

        return CapturedMenus(entries: entries, targets: targets, isTruncated: isTruncated)
    }

    @MainActor
    fileprivate func perform(_ id: String) async throws {
        guard AXIsProcessTrusted() else { throw ApplicationMenuSearchError.accessibility }
        guard let element = targets[id],
              processIdentifier > 0,
              processIdentifier != getpid(),
              let app = NSRunningApplication(processIdentifier: processIdentifier),
              !app.isTerminated else {
            throw ApplicationMenuSearchError.unavailable
        }

        AXUIElementSetMessagingTimeout(element, 1.0)
        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           (enabledRef as? Bool) == false {
            throw ApplicationMenuSearchError.unavailable
        }

        let axApp = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 1.0)
        app.unhide()
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        _ = app.activate(options: [])

        // Briefly wait for the target app to own the active menu bar after the launcher hides.
        for _ in 0..<6 {
            if app.isActive { break }
            try await Task.sleep(for: .milliseconds(25))
            if app.isTerminated { throw ApplicationMenuSearchError.unavailable }
        }

        let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard status == .success else {
            throw ApplicationMenuSearchError.actionFailed
        }
    }

    /// Triggers `kAXPressAction` against a menu item on GCD without activating, unhiding,
    /// or bringing the target application to the foreground.
    fileprivate func performInBackground(_ id: String) async throws {
        guard AXIsProcessTrusted() else { throw ApplicationMenuSearchError.accessibility }
        guard let element = targets[id],
              processIdentifier > 0,
              processIdentifier != getpid(),
              let app = NSRunningApplication(processIdentifier: processIdentifier),
              !app.isTerminated else {
            throw ApplicationMenuSearchError.unavailable
        }
        if ForbiddenAutomationTargets.isForbidden(application: app) {
            throw ApplicationMenuSearchError.forbiddenTarget(
                app.bundleIdentifier ?? app.localizedName ?? "\(processIdentifier)"
            )
        }
        let box = SendableAXElement(element)
        try await blockingWork {
            let target = box.element
            AXUIElementSetMessagingTimeout(target, 1.0)
            var enabledRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(target, kAXEnabledAttribute as CFString, &enabledRef) == .success,
               (enabledRef as? Bool) == false {
                throw ApplicationMenuSearchError.unavailable
            }
            let status = AXUIElementPerformAction(target, kAXPressAction as CFString)
            guard status == .success else {
                throw ApplicationMenuSearchError.actionFailed
            }
        }
    }

    private final class SendableAXElement: @unchecked Sendable {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
    }
}

extension ToolService {
    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public static func applicationMenuSnapshot(
        for processIdentifier: pid_t,
        limits: ApplicationMenuTraversalLimits = .default
    ) async throws -> ApplicationMenuSnapshot {
        try await ApplicationMenuSnapshot.capture(processIdentifier: processIdentifier, limits: limits)
    }

    /// Captures a menu snapshot of a background `NSRunningApplication` without activating it.
    public static func backgroundApplicationMenuSnapshot(
        for application: NSRunningApplication,
        limits: ApplicationMenuTraversalLimits = .default
    ) async throws -> ApplicationMenuSnapshot {
        try await ApplicationMenuSnapshot.captureBackground(application: application, limits: limits)
    }

    @MainActor
    public static func performApplicationMenuItem(
        _ id: String,
        in snapshot: ApplicationMenuSnapshot
    ) async throws {
        try await snapshot.perform(id)
    }

    /// Executes a menu item silently in the background via `kAXPressAction` without activating the app.
    public static func performBackgroundApplicationMenuItem(
        _ id: String,
        in snapshot: ApplicationMenuSnapshot
    ) async throws {
        try await snapshot.performInBackground(id)
    }

    /// Resolves a running background application by PID, bundle identifier, or localized name,
    /// enforcing `ForbiddenAutomationTargets` before returning it.
    public static func resolveBackgroundApplication(
        bundleIdentifier: String? = nil,
        appName: String? = nil,
        processIdentifier: pid_t? = nil
    ) throws -> NSRunningApplication {
        if let bundleIdentifier {
            try ForbiddenAutomationTargets.validate(bundleIdentifier: bundleIdentifier)
        }
        let selfPID = getpid()
        if let pid = processIdentifier {
            guard pid > 0, pid != selfPID,
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated else {
                throw ToolError(.targetNotFound, CoreLocalization.text("目标应用未运行"))
            }
            try ForbiddenAutomationTargets.validate(application: app)
            return app
        }
        let running = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.processIdentifier != selfPID
        }
        if let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bundle.isEmpty {
            guard let app = running.first(where: {
                $0.bundleIdentifier?.caseInsensitiveCompare(bundle) == .orderedSame
            }) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("目标应用未运行"))
            }
            try ForbiddenAutomationTargets.validate(application: app)
            return app
        }
        if let name = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            let exact = running.first {
                $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
                    || $0.bundleURL?.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
            }
            let partial = exact ?? running.first {
                $0.localizedName?.localizedStandardContains(name) == true
            }
            guard let app = partial else {
                throw ToolError(.targetNotFound, CoreLocalization.text("目标应用未运行"))
            }
            try ForbiddenAutomationTargets.validate(application: app)
            return app
        }
        throw ToolError(.invalidArguments, CoreLocalization.format("缺少参数 %@", "bundleID / appName / pid"))
    }
}
