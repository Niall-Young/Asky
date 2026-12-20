import Foundation
import Contracts
import os

/// A local search source. Must honour cancellation and return a bounded batch.
public protocol SearchProvider: Sendable {
    var source: SearchSource { get }
    func search(_ query: String, limit: Int) async -> [SearchResult]
    func search(_ query: String, limit: Int, onPreview: @escaping @Sendable ([SearchResult]) async -> Void) async -> [SearchResult]
}

public extension SearchProvider {
    func search(_ query: String, limit: Int, onPreview: @escaping @Sendable ([SearchResult]) async -> Void) async -> [SearchResult] {
        await search(query, limit: limit)
    }
}

/// Fans a query out to providers, tags batches with a monotonically increasing QueryID and
/// drops late batches from superseded queries. The previous query's tasks are cancelled on each keystroke.
public final class SearchCoordinator: Sendable {
    public typealias BatchHandler = @Sendable @MainActor (SearchBatch) -> Void

    private let providers: [any SearchProvider]
    private let perProviderLimit: Int
    private let state = LockedState()

    public init(providers: [any SearchProvider], perProviderLimit: Int = 8) {
        self.providers = providers
        self.perProviderLimit = perProviderLimit
    }

    /// Starts a new query; returns its ID. Batches for older IDs are never delivered.
    @discardableResult
    public func query(
        _ text: String,
        excluding: Set<SearchSource> = [],
        allowEmpty: Bool = false,
        onPreview: BatchHandler? = nil,
        onBatch: @escaping BatchHandler
    ) -> QueryID {
        let (id, old) = state.next()
        old.forEach { $0.cancel() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmpty || !trimmed.isEmpty else { return id }
        var tasks: [Task<Void, Never>] = []
        for p in providers where !excluding.contains(p.source) {
            let limit = perProviderLimit
            tasks.append(Task.detached(priority: .userInitiated) { [state] in
                let results = await p.search(trimmed, limit: limit) { preview in
                    guard let onPreview, !preview.isEmpty, !Task.isCancelled, state.isCurrent(id) else { return }
                    let batch = SearchBatch(queryID: id, provider: p.source, results: Array(preview.prefix(limit)))
                    await MainActor.run {
                        guard state.isCurrent(id) else { return }
                        onPreview(batch)
                    }
                }
                guard !Task.isCancelled, state.isCurrent(id) else { return }
                let batch = SearchBatch(queryID: id, provider: p.source, results: Array(results.prefix(limit)))
                await MainActor.run {
                    guard state.isCurrent(id) else { return }
                    onBatch(batch)
                }
            })
        }
        state.setTasks(tasks, for: id)
        return id
    }

    public func cancel() {
        let (_, old) = state.next()
        old.forEach { $0.cancel() }
    }

    public func isCurrent(_ id: QueryID) -> Bool { state.isCurrent(id) }
}

final class LockedState: Sendable {
    private struct S {
        var current: UInt64 = 0
        var tasks: [Task<Void, Never>] = []
    }
    private let m = OSAllocatedUnfairLock(initialState: S())

    func next() -> (QueryID, [Task<Void, Never>]) {
        m.withLock { s in
            s.current += 1
            defer { s.tasks = [] }
            return (QueryID(s.current), s.tasks)
        }
    }

    func setTasks(_ t: [Task<Void, Never>], for id: QueryID) {
        let stale = m.withLock { s -> Bool in
            guard id.value == s.current else { return true }
            s.tasks = t
            return false
        }
        if stale { t.forEach { $0.cancel() } }
    }

    func isCurrent(_ id: QueryID) -> Bool { m.withLock { id.value == $0.current } }
}

/// Merges batches for display: dedupes by result id and orders by score, then source priority.
public struct ResultMerger: Sendable {
    public static let sourceOrder: [SearchSource] = [
        .calculator, .conversion, .currency, .timeZone, .keyword, .terminal, .link, .app, .contact, .bookmark, .browserHistory, .chromeTab, .shortcut, .file, .clipboard, .askAI,
    ]

    public static func merge(_ batches: [SearchBatch], limit: Int = 40) -> [SearchResult] {
        var seen = Set<String>()
        var all: [SearchResult] = []
        for b in batches { for r in b.results where seen.insert(r.id).inserted { all.append(r) } }
        let rank = Dictionary(uniqueKeysWithValues: sourceOrder.enumerated().map { ($1, $0) })
        return Array(all.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return (rank[$0.source] ?? 99) < (rank[$1.source] ?? 99)
        }.prefix(limit))
    }
}

/// Simple subsequence / prefix fuzzy scorer for app and tab titles (case, diacritic, and Pinyin insensitive).
public enum FuzzyMatch {
    /// Pre-normalized candidate representation to avoid repeated Unicode folding on every keystroke.
    public struct PreparedCandidate: Sendable, Equatable {
        let normalized: String
        let words: [String]
        let initials: String
        let count: Int
        let pinyin: PinyinCandidate?

        public init(_ candidate: String) {
            self.init(candidate, includePinyin: true)
        }

        fileprivate init(_ candidate: String, includePinyin: Bool) {
            let c = FuzzyMatch.normalize(candidate)
            self.normalized = c
            let w = c.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." }).map(String.init)
            self.words = w
            self.initials = String(w.compactMap(\.first))
            self.count = c.count
            self.pinyin = includePinyin ? PinyinCandidate(candidate) : nil
        }
    }

    public static func score(_ query: String, in candidate: String) -> Double? {
        let q = normalize(query)
        guard !q.isEmpty else { return nil }
        return score(normalizedQuery: q, pinyinQuery: PinyinMatcher.normalizeQuery(query), in: candidate)
    }

    public static func score(normalizedQuery q: String, pinyinQuery: [UInt8]?, in candidate: String) -> Double? {
        guard !q.isEmpty else { return nil }
        let prepared = PreparedCandidate(candidate, includePinyin: false)
        let direct = directScore(normalizedQuery: q, in: prepared)
        if direct == 1.0 { return 1.0 }
        let pinyinScore: Double?
        if let pinyinQuery, let pinyin = PinyinCandidate(candidate) {
            pinyinScore = PinyinMatcher.score(queryBytes: pinyinQuery, in: pinyin)
        } else {
            pinyinScore = nil
        }
        switch (direct, pinyinScore) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }

    public static func score(normalizedQuery q: String, in candidate: PreparedCandidate) -> Double? {
        score(normalizedQuery: q, pinyinQuery: PinyinMatcher.normalizeQuery(q), in: candidate)
    }

    public static func score(normalizedQuery q: String, pinyinQuery: [UInt8]?, in candidate: PreparedCandidate) -> Double? {
        guard !q.isEmpty else { return nil }
        let direct = directScore(normalizedQuery: q, in: candidate)
        if direct == 1.0 { return 1.0 }
        let pinyinScore: Double?
        if let pinyinQuery, let pinyin = candidate.pinyin {
            pinyinScore = PinyinMatcher.score(queryBytes: pinyinQuery, in: pinyin)
        } else {
            pinyinScore = nil
        }
        switch (direct, pinyinScore) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }

    private static func directScore(normalizedQuery q: String, in candidate: PreparedCandidate) -> Double? {
        let c = candidate.normalized
        if c == q { return 1.0 }
        if c.hasPrefix(q) { return 0.9 }
        if candidate.words.contains(where: { $0.hasPrefix(q) }) { return 0.8 }
        if candidate.initials.hasPrefix(q) { return 0.75 }
        if c.contains(q) { return 0.6 }
        var it = c.makeIterator()
        var matched = 0
        outer: for ch in q {
            while let x = it.next() {
                if x == ch { matched += 1; continue outer }
            }
            return nil
        }
        return matched == q.count ? 0.4 * Double(q.count) / Double(max(candidate.count, 1)) + 0.2 : nil
    }

    /// Pre-normalized query for web bookmark / tab matching without arbitrary character-subsequence jumps.
    public struct WebQuery: Sendable {
        struct Token: Sendable {
            let normalized: String
            let pinyin: [UInt8]?
        }
        let fullNormalized: String
        let fullPinyin: [UInt8]?
        let tokens: [Token]

        public init?(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let full = FuzzyMatch.normalize(trimmed)
            guard !full.isEmpty else { return nil }
            self.fullNormalized = full
            self.fullPinyin = PinyinMatcher.normalizeQuery(trimmed)
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            if parts.count > 1 {
                self.tokens = parts.compactMap { part in
                    let sub = String(part)
                    let norm = FuzzyMatch.normalize(sub)
                    guard !norm.isEmpty else { return nil }
                    return Token(normalized: norm, pinyin: PinyinMatcher.normalizeQuery(sub))
                }
            } else {
                self.tokens = []
            }
        }
    }

    /// Scores a web page / bookmark candidate by contiguous title substring, word prefix, URL substring, or Pinyin,
    /// without scattered character-subsequence or English acronym false positives across long page titles.
    public static func webScore(_ query: WebQuery, title: PreparedCandidate, normalizedURL: String) -> Double? {
        if let fullScore = singleWebTokenScore(
            normalized: query.fullNormalized,
            pinyin: query.fullPinyin,
            title: title,
            normalizedURL: normalizedURL
        ) {
            return fullScore
        }
        guard !query.tokens.isEmpty else { return nil }
        var sum = 0.0
        for token in query.tokens {
            guard let tokenScore = singleWebTokenScore(
                normalized: token.normalized,
                pinyin: token.pinyin,
                title: title,
                normalizedURL: normalizedURL
            ) else {
                return nil
            }
            sum += tokenScore
        }
        return (sum / Double(query.tokens.count)) * 0.85
    }

    public static func webMatches(_ query: WebQuery, title: String, url: String) -> Bool {
        webScore(query, title: PreparedCandidate(title), normalizedURL: normalize(url)) != nil
    }

    private static func singleWebTokenScore(
        normalized q: String,
        pinyin: [UInt8]?,
        title: PreparedCandidate,
        normalizedURL: String
    ) -> Double? {
        let c = title.normalized
        let direct: Double?
        if c == q {
            direct = 1.0
        } else if c.hasPrefix(q) {
            direct = 0.9
        } else if title.words.contains(where: { $0.hasPrefix(q) }) {
            direct = 0.8
        } else if c.contains(q) {
            direct = 0.7
        } else {
            direct = nil
        }
        if direct == 1.0 { return 1.0 }
        let pinyinScore: Double?
        if let pinyin, let candidatePinyin = title.pinyin {
            pinyinScore = PinyinMatcher.score(queryBytes: pinyin, in: candidatePinyin)
        } else {
            pinyinScore = nil
        }
        let urlScore: Double? = normalizedURL.contains(q) ? 0.5 : nil
        var best: Double? = direct
        if let pinyinScore { best = max(best ?? 0, pinyinScore) }
        if let urlScore { best = max(best ?? 0, urlScore) }
        return best
    }

    public static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
