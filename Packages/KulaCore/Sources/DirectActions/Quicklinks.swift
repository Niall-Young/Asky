import Contracts
import Foundation
import os

public enum QuicklinkTargetKind: String, Sendable, Equatable, Hashable, Codable {
    case web
    case deeplink
    case localPath
}

public enum QuicklinkError: Error, Equatable, Sendable {
    case emptyTemplate
    case whitespaceInURL
    case unsafeScheme(String)
    case invalidURL
    case invalidLocalPath
    case pathTraversal
}

public struct QuicklinkContext: Sendable, Equatable {
    public var query: String
    public var clipboard: String
    public var homeDirectory: String
    public var date: Date { didSet { clock = Clock(initialState: ClockState()) } }
    public var timeZone: TimeZone { didSet { clock = Clock(initialState: ClockState()) } }

    // Copies passed to search hits share one lazy rendering. Changing a copy detaches its clock.
    private struct ClockState: Sendable {
        var values: [String: String]?
        var formatCount = 0
    }
    private typealias Clock = OSAllocatedUnfairLock<ClockState>
    private var clock = Clock(initialState: ClockState())

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.query == rhs.query && lhs.clipboard == rhs.clipboard && lhs.date == rhs.date
            && lhs.timeZone == rhs.timeZone && lhs.homeDirectory == rhs.homeDirectory
    }

    var clockFormatCount: Int { clock.withLock { $0.formatCount } }

    fileprivate func placeholders(in template: String) -> [String: String] {
        var values = ["{query}": query, "{clipboard}": clipboard]
        guard template.contains("{date}") || template.contains("{time}") || template.contains("{datetime}") else {
            return values
        }
        let rendered = clock.withLock { cached -> [String: String] in
            if let values = cached.values { return values }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            let stamp = formatter.string(from: date)
            let result = ["{datetime}": stamp, "{date}": String(stamp.dropLast(9)), "{time}": String(stamp.suffix(8))]
            cached.formatCount += 1
            cached.values = result
            return result
        }
        values.merge(rendered) { _, new in new }
        return values
    }

    public init(
        query: String = "",
        clipboard: String = "",
        date: Date = Date(),
        timeZone: TimeZone = .current,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.query = query
        self.clipboard = clipboard
        self.date = date
        self.timeZone = timeZone
        self.homeDirectory = homeDirectory
    }
}

public struct QuicklinkResolution: Sendable, Equatable {
    public let kind: QuicklinkTargetKind
    public let url: URL
    /// POSIX path for `.localPath`; absolute URL string for `.web` and `.deeplink`.
    public let displayTarget: String

    public init(kind: QuicklinkTargetKind, url: URL, displayTarget: String) {
        self.kind = kind
        self.url = url
        self.displayTarget = displayTarget
    }
}

/// User-defined launcher Quicklink supporting web URLs, app deeplinks, local file/folder paths,
/// and placeholder templates (`{query}`, `{clipboard}`, `{date}`, `{time}`, `{datetime}`).
public struct Quicklink: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let supportedPlaceholders = ["{query}", "{clipboard}", "{date}", "{time}", "{datetime}"]

    /// Schemes blocked to prevent script/code/data injection.
    public static let blockedSchemes: Set<String> = [
        "javascript", "vbscript", "data", "blob", "about",
        "filesystem", "jar", "view-source", "osascript", "applescript",
    ]

    public var id: UUID
    public var name: String
    public var template: String
    public var keyword: String?
    /// Optional absolute path to a `.app` bundle used to open the resolved target.
    public var applicationPath: String?
    /// Optional glyph override for the default link icon.
    public var iconSymbol: String?
    public var tag: String?

    public init(
        id: UUID = UUID(),
        name: String,
        template: String,
        keyword: String? = nil,
        applicationPath: String? = nil,
        iconSymbol: String? = nil,
        tag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.template = template
        self.keyword = Self.normalizeOptional(keyword)
        self.applicationPath = Self.normalizeOptional(applicationPath)
        self.iconSymbol = Self.normalizeOptional(iconSymbol)
        self.tag = Self.normalizeOptional(tag)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        template = try container.decode(String.self, forKey: .template)
        keyword = Self.normalizeOptional(try container.decodeIfPresent(String.self, forKey: .keyword))
        applicationPath = Self.normalizeOptional(try container.decodeIfPresent(String.self, forKey: .applicationPath))
        iconSymbol = Self.normalizeOptional(try container.decodeIfPresent(String.self, forKey: .iconSymbol))
        tag = Self.normalizeOptional(try container.decodeIfPresent(String.self, forKey: .tag))
    }

    public var normalizedKeyword: String? {
        Self.normalizeOptional(keyword)
    }

    public var normalizedApplicationPath: String? {
        Self.normalizeOptional(applicationPath)
    }

    public var supportsQuery: Bool {
        template.contains("{query}")
    }

    public var usesClipboard: Bool {
        template.contains("{clipboard}")
    }

    public var targetKind: QuicklinkTargetKind? {
        try? Self.validateTemplate(template).get()
    }

    public func resolve(with context: QuicklinkContext = QuicklinkContext()) -> Result<QuicklinkResolution, QuicklinkError> {
        Self.resolve(template: template, context: context)
    }

    /// Validates a template's target type and safety without needing live user input.
    public static func validateTemplate(_ rawTemplate: String) -> Result<QuicklinkTargetKind, QuicklinkError> {
        let probe = QuicklinkContext(
            query: "query",
            clipboard: "clipboard",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            timeZone: TimeZone(secondsFromGMT: 0) ?? .current,
            homeDirectory: "/Users/asky"
        )
        return resolve(template: rawTemplate, context: probe).map(\.kind)
    }

    /// Encodes a placeholder argument for URLs/deeplinks, preserving `%2B` for literal `+`.
    public static func percentEncodeArgument(_ value: String) -> String? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    public static func resolve(
        template rawTemplate: String,
        context: QuicklinkContext = QuicklinkContext()
    ) -> Result<QuicklinkResolution, QuicklinkError> {
        let trimmed = rawTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyTemplate) }
        guard !containsControlCharacters(trimmed) else { return .failure(.invalidURL) }

        switch classifyTemplate(trimmed) {
        case .failure(let error):
            return .failure(error)
        case .success(.localPath(let pathTemplate)):
            return resolveLocalPath(pathTemplate, context: context)
        case .success(.web(let urlTemplate)):
            return resolveURL(urlTemplate, kind: .web, expectedScheme: nil, context: context)
        case .success(.deeplink(let urlTemplate, let scheme)):
            return resolveURL(urlTemplate, kind: .deeplink, expectedScheme: scheme, context: context)
        }
    }

    // MARK: - Classification

    private enum ClassifiedTemplate {
        case web(String)
        case deeplink(String, scheme: String)
        case localPath(String)
    }

    private static func classifyTemplate(_ template: String) -> Result<ClassifiedTemplate, QuicklinkError> {
        if template.hasPrefix("/") || template == "~" || template.hasPrefix("~/") {
            return .success(.localPath(template))
        }
        if template.hasPrefix("~") {
            return .failure(.invalidLocalPath)
        }

        if let scheme = leadingScheme(in: template) {
            if blockedSchemes.contains(scheme) {
                return .failure(.unsafeScheme(scheme))
            }
            if scheme == "file" {
                return localPathFromFileURLTemplate(template)
            }
            guard !template.contains(where: \.isWhitespace) else {
                return .failure(.whitespaceInURL)
            }
            if scheme == "http" || scheme == "https" {
                return .success(.web(template))
            }
            return .success(.deeplink(template, scheme: scheme))
        }

        if template.hasPrefix(".") {
            return .failure(.invalidLocalPath)
        }
        guard !template.contains(where: \.isWhitespace) else {
            return .failure(.whitespaceInURL)
        }
        if looksLikeBareWebAddress(template) {
            return .success(.web("https://" + template))
        }
        return .failure(.invalidURL)
    }

    private static func leadingScheme(in text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let prefix = text[..<colon]
        guard let first = prefix.first, first.isASCII, first.isLetter else { return nil }
        guard prefix.allSatisfy({ ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "+" || ch == "-" || ch == ".")
        }) else { return nil }
        return prefix.lowercased()
    }

    private static func localPathFromFileURLTemplate(_ template: String) -> Result<ClassifiedTemplate, QuicklinkError> {
        let lower = template.lowercased()
        let prefix: String
        if lower.hasPrefix("file:///") {
            prefix = String(template.dropFirst("file://".count))
        } else if lower.hasPrefix("file://localhost/") {
            prefix = String(template.dropFirst("file://localhost".count))
        } else {
            return .failure(.invalidLocalPath)
        }
        guard let decoded = prefix.removingPercentEncoding else {
            return .failure(.invalidLocalPath)
        }
        return .success(.localPath(decoded))
    }

    private static func looksLikeBareWebAddress(_ template: String) -> Bool {
        let authorityEnd = template.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? template.endIndex
        let authority = String(template[..<authorityEnd])
        guard !authority.isEmpty, !authority.contains("@"), !authority.contains("{") else { return false }
        let host: String
        if let colon = authority.lastIndex(of: ":") {
            let portPart = authority[authority.index(after: colon)...]
            guard !portPart.isEmpty, let port = Int(portPart), (1...65535).contains(port) else { return false }
            host = String(authority[..<colon])
        } else {
            host = authority
        }
        if host.lowercased() == "localhost" { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              labels.allSatisfy({ label in
                  !label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }),
              let suffix = labels.last, suffix.count >= 2, suffix.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return false
        }
        return true
    }

    // MARK: - Resolution

    private static func resolveURL(
        _ template: String,
        kind: QuicklinkTargetKind,
        expectedScheme: String?,
        context: QuicklinkContext
    ) -> Result<QuicklinkResolution, QuicklinkError> {
        guard !template.contains(where: \.isWhitespace) else {
            return .failure(.whitespaceInURL)
        }
        let values = context.placeholders(in: template)
        var encodedValues: [String: String] = [:]
        for (token, raw) in values where template.contains(token) {
            guard !containsControlCharacters(raw),
                  let encoded = percentEncodeArgument(raw) else {
                return .failure(.invalidURL)
            }
            encodedValues[token] = encoded
        }
        let expanded = expandPlaceholders(in: template, replacements: encodedValues)
        guard !expanded.contains(where: \.isWhitespace),
              let url = URL(string: expanded),
              let scheme = url.scheme?.lowercased(),
              !blockedSchemes.contains(scheme) else {
            return .failure(.invalidURL)
        }

        switch kind {
        case .web:
            guard (scheme == "http" || scheme == "https"),
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else {
                return .failure(.invalidURL)
            }
            return .success(QuicklinkResolution(kind: .web, url: url, displayTarget: url.absoluteString))
        case .deeplink:
            guard scheme == expectedScheme else { return .failure(.invalidURL) }
            let afterColon = expanded.dropFirst(scheme.count + 1)
            let stripped = afterColon.hasPrefix("//") ? afterColon.dropFirst(2) : afterColon
            guard !stripped.isEmpty else { return .failure(.invalidURL) }
            return .success(QuicklinkResolution(kind: .deeplink, url: url, displayTarget: url.absoluteString))
        case .localPath:
            return .failure(.invalidLocalPath)
        }
    }

    private static func resolveLocalPath(
        _ template: String,
        context: QuicklinkContext
    ) -> Result<QuicklinkResolution, QuicklinkError> {
        guard !containsControlCharacters(template) else {
            return .failure(.invalidLocalPath)
        }
        if hasParentDirectorySegment(template) {
            return .failure(.pathTraversal)
        }

        let values = context.placeholders(in: template)
        for token in ["{query}", "{clipboard}"] where template.contains(token) {
            let value = values[token] ?? ""
            if containsControlCharacters(value) {
                return .failure(.invalidLocalPath)
            }
            if hasParentDirectorySegment(value) {
                return .failure(.pathTraversal)
            }
        }

        let home = context.homeDirectory.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.path
            : context.homeDirectory
        let normalizedHome = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home

        let baseDirectory = staticBaseDirectory(for: template, homeDirectory: normalizedHome)
        let expandedRaw = expandPlaceholders(in: template, replacements: values)
        let expandedPath: String
        if expandedRaw == "~" {
            expandedPath = normalizedHome
        } else if expandedRaw.hasPrefix("~/") {
            expandedPath = normalizedHome + String(expandedRaw.dropFirst(1))
        } else {
            expandedPath = expandedRaw
        }

        guard expandedPath.hasPrefix("/") else {
            return .failure(.invalidLocalPath)
        }
        if hasParentDirectorySegment(expandedPath) {
            return .failure(.pathTraversal)
        }

        let url = URL(fileURLWithPath: expandedPath).standardizedFileURL
        let standardized = url.path

        if let baseDirectory {
            let standardizedBase = URL(fileURLWithPath: baseDirectory).standardizedFileURL.path
            let withinBase = standardized == standardizedBase
                || (standardizedBase == "/" ? standardized.hasPrefix("/") : standardized.hasPrefix(standardizedBase + "/"))
            guard withinBase else {
                return .failure(.pathTraversal)
            }
        }

        return .success(QuicklinkResolution(kind: .localPath, url: url, displayTarget: standardized))
    }

    private static func staticBaseDirectory(for template: String, homeDirectory: String) -> String? {
        guard let firstPlaceholder = supportedPlaceholders.compactMap({ template.range(of: $0)?.lowerBound }).min() else {
            return nil
        }
        let prefix = String(template[..<firstPlaceholder])
        let expandedPrefix: String
        if prefix == "~" {
            expandedPrefix = homeDirectory
        } else if prefix.hasPrefix("~/") {
            expandedPrefix = homeDirectory + String(prefix.dropFirst(1))
        } else {
            expandedPrefix = prefix
        }
        guard expandedPrefix.hasPrefix("/") else { return nil }
        if expandedPrefix.hasSuffix("/") {
            return expandedPrefix
        }
        return URL(fileURLWithPath: expandedPrefix).deletingLastPathComponent().path
    }

    private static func hasParentDirectorySegment(_ text: String) -> Bool {
        text.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }

    private static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
        }
    }

    // MARK: - Placeholders

    /// Single-pass scanner so substituted values containing placeholder text are never re-expanded.
    private static func expandPlaceholders(in template: String, replacements: [String: String]) -> String {
        var output = ""
        output.reserveCapacity(template.count)
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{" {
                var matched = false
                for token in supportedPlaceholders {
                    if template[index...].hasPrefix(token) {
                        output.append(replacements[token] ?? "")
                        index = template.index(index, offsetBy: token.count)
                        matched = true
                        break
                    }
                }
                if matched { continue }
            }
            output.append(template[index])
            index = template.index(after: index)
        }
        return output
    }

    private static func normalizeOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Active user-defined Quicklinks with keyword scope matching and Pinyin/name search.
public struct QuicklinkRegistry: Sendable, Equatable {
    public struct SearchHit: Sendable, Equatable {
        public let quicklink: Quicklink
        public let score: Double
        public let isExactKeyword: Bool

        public init(quicklink: Quicklink, score: Double, isExactKeyword: Bool) {
            self.quicklink = quicklink
            self.score = score
            self.isExactKeyword = isExactKeyword
        }
    }

    public let quicklinks: [Quicklink]
    private let names: [PinyinCandidate?]
    private let tags: [PinyinCandidate?]

    public init(quicklinks: [Quicklink] = []) {
        self.quicklinks = quicklinks
        names = quicklinks.map { PinyinCandidate($0.name) }
        tags = quicklinks.map { $0.tag.flatMap { PinyinCandidate($0) } }
    }

    /// Matches `<keyword> <query>` when the quicklink defines a keyword and accepts `{query}`.
    public func matchInput(_ input: String) -> (Quicklink, String)? {
        let trimmed = String(input.drop(while: { $0.isWhitespace }))
        guard let space = trimmed.firstIndex(where: { $0.isWhitespace }) else { return nil }
        let token = String(trimmed[..<space])
        let query = String(trimmed[trimmed.index(after: space)...])
        guard let quicklink = quicklinks.first(where: {
            $0.supportsQuery && $0.normalizedKeyword?.caseInsensitiveCompare(token) == .orderedSame
        }) else { return nil }
        return (quicklink, query)
    }

    public func exactKeywordMatch(_ input: String) -> Quicklink? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return quicklinks.first { $0.normalizedKeyword?.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public func search(_ query: String, includeAllWhenEmpty: Bool = false) -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard includeAllWhenEmpty else { return [] }
            return quicklinks.map { SearchHit(quicklink: $0, score: 50, isExactKeyword: false) }
        }

        let lowered = trimmed.lowercased()
        let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
        var hits: [SearchHit] = []

        for (index, quicklink) in quicklinks.enumerated() {
            if let kw = quicklink.normalizedKeyword, kw.caseInsensitiveCompare(trimmed) == .orderedSame {
                hits.append(SearchHit(quicklink: quicklink, score: 100, isExactKeyword: true))
                continue
            }

            var bestScore: Double?
            if quicklink.name.caseInsensitiveCompare(trimmed) == .orderedSame {
                bestScore = 98
            } else if quicklink.name.lowercased().hasPrefix(lowered) {
                bestScore = 92
            } else if quicklink.name.localizedStandardContains(trimmed) {
                bestScore = 85
            }

            if let pinyinQuery, let candidate = names[index],
               let pinyinScore = PinyinMatcher.score(queryBytes: pinyinQuery, in: candidate) {
                let mapped = 70 + pinyinScore * 20
                bestScore = max(bestScore ?? 0, mapped)
            }

            if let kw = quicklink.normalizedKeyword {
                let kwLower = kw.lowercased()
                if kwLower.hasPrefix(lowered) {
                    bestScore = max(bestScore ?? 0, 82)
                } else if kw.localizedStandardContains(trimmed) {
                    bestScore = max(bestScore ?? 0, 75)
                }
            }

            let tagMatches = pinyinQuery.map { bytes in
                tags[index].map { PinyinMatcher.matches(queryBytes: bytes, in: $0) } ?? false
            } ?? false
            if tagMatches || quicklink.tag?.localizedStandardContains(trimmed) == true {
                bestScore = max(bestScore ?? 0, 65)
            }

            if bestScore == nil, trimmed.count >= 2, quicklink.template.localizedStandardContains(trimmed) {
                bestScore = 60
            }

            if let score = bestScore {
                hits.append(SearchHit(quicklink: quicklink, score: score, isExactKeyword: false))
            }
        }

        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.quicklink.name.localizedCompare(rhs.quicklink.name) == .orderedAscending
        }
    }
}
