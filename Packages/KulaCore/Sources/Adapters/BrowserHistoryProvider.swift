import Contracts
import Foundation
import os
import Search
import ToolService

/// Retaining the array ensures its storage cannot be recycled or mutated in place.
final class PreparedWebSnapshot<Row: Sendable>: Sendable {
    struct Candidate: Sendable {
        let title: FuzzyMatch.PreparedCandidate
        let normalizedURL: String
    }

    private let cache = OSAllocatedUnfairLock(initialState: (rows: [Row](), candidates: [Candidate]()))
    var candidates: [Candidate] { cache.withLock { $0.candidates } }

    func prepare(_ rows: [Row], fields: (Row) -> (String, URL)) -> [Candidate]? {
        let previous = cache.withLock { $0 }
        if previous.rows.count == rows.count, previous.rows.withUnsafeBufferPointer({ lhs in
            rows.withUnsafeBufferPointer { $0.baseAddress == lhs.baseAddress }
        }) { return previous.candidates }

        var built: [Candidate] = []
        built.reserveCapacity(rows.count)
        for row in rows {
            guard !Task.isCancelled else { return nil }
            let (title, url) = fields(row)
            built.append(Candidate(title: .init(title), normalizedURL: FuzzyMatch.normalize(url.absoluteString)))
        }
        guard !Task.isCancelled else { return nil }
        let snapshot = (rows, built)
        cache.withLock { $0 = snapshot }
        return built
    }
}

public struct BrowserHistoryProvider: SearchProvider {
    public let source = SearchSource.browserHistory
    let preparedCache = PreparedWebSnapshot<BrowserHistoryEntry>()
    private let load: @Sendable () throws -> [BrowserHistoryEntry]
    private let onFailure: @Sendable (String, BrowserHistoryService.ReadFailure) -> Void

    public init(load: @escaping @Sendable () throws -> [BrowserHistoryEntry],
                onFailure: @escaping @Sendable (String, BrowserHistoryService.ReadFailure) -> Void = { _, _ in }) {
        self.load = load
        self.onFailure = onFailure
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let entries: [BrowserHistoryEntry]
        do { entries = try load() }
        catch {
            if !Task.isCancelled { onFailure(query, .unreadable) }
            return []
        }
        let web = FuzzyMatch.WebQuery(query)
        let prepared = web == nil ? [] : preparedCache.prepare(entries) { ($0.title, $0.url) }
        guard let prepared else { return [] }
        var matches: [(entry: BrowserHistoryEntry, score: Double)] = []
        for (index, entry) in entries.enumerated() {
            guard !Task.isCancelled else { return [] }
            if let web {
                guard let score = FuzzyMatch.webScore(web, title: prepared[index].title,
                                                      normalizedURL: prepared[index].normalizedURL) else { continue }
                matches.append((entry, score))
            } else { matches.append((entry, 1)) }
        }
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.entry.lastVisitedAt != $1.entry.lastVisitedAt { return $0.entry.lastVisitedAt > $1.entry.lastVisitedAt }
            if $0.entry.browser != $1.entry.browser { return $0.entry.browser.rawValue < $1.entry.browser.rawValue }
            return $0.entry.url.absoluteString < $1.entry.url.absoluteString
        }
        guard !Task.isCancelled else { return [] }
        return matches.prefix(limit).map { entry, score in
            let url = entry.url.absoluteString
            return SearchResult(source: source, target: .init(kind: "history." + entry.browser.rawValue, identifier: url),
                                title: entry.title, subtitle: url, actions: [.openURL(entry.url), .copy(url)], score: score)
        }
    }
}
