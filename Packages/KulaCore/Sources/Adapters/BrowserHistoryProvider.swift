import Contracts
import Foundation
import Search
import ToolService

public struct BrowserHistoryProvider: SearchProvider {
    public let source = SearchSource.browserHistory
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
        var matches: [(entry: BrowserHistoryEntry, score: Double)] = []
        for entry in entries {
            guard !Task.isCancelled else { return [] }
            if let web {
                guard let score = FuzzyMatch.webScore(web, title: .init(entry.title),
                                                      normalizedURL: FuzzyMatch.normalize(entry.url.absoluteString)) else { continue }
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
