import Foundation
import os
import Contracts
import Search
import ToolService

public struct ChromeBookmarksProvider: SearchProvider {
    public let source = SearchSource.bookmark
    private struct PreparedBookmark: Sendable {
        let title: FuzzyMatch.PreparedCandidate
        let normalizedURL: String
    }
    private struct PreparedCache: Sendable {
        var bookmarks: [ChromeBookmark] = []
        var prepared: [PreparedBookmark] = []
    }
    private let preparedCache = OSAllocatedUnfairLock(initialState: PreparedCache())
    private let load: @Sendable () throws -> [ChromeBookmark]
    private let onFailure: @Sendable (String, ChromeBookmarkService.ReadFailure) -> Void

    public init(load: @escaping @Sendable () throws -> [ChromeBookmark] = { try ChromeBookmarkService.read() },
                onFailure: @escaping @Sendable (String, ChromeBookmarkService.ReadFailure) -> Void = { _, _ in }) {
        self.load = load
        self.onFailure = onFailure
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !Task.isCancelled else { return [] }
        let bookmarks: [ChromeBookmark]
        do { bookmarks = try load() }
        catch {
            guard !Task.isCancelled else { return [] }
            onFailure(q, error as? ChromeBookmarkService.ReadFailure ?? .unreadable)
            return []
        }
        func result(for bookmark: ChromeBookmark, score: Double) -> SearchResult {
            let url = bookmark.url.absoluteString
            return SearchResult(source: .bookmark, target: TargetRef(kind: "bookmark." + bookmark.browser.rawValue, identifier: url),
                                   title: bookmark.title, subtitle: url,
                                   actions: [.openURL(bookmark.url), .copy(url)], score: score)
        }
        if q.isEmpty {
            return bookmarks.sorted {
                ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast)
            }.prefix(limit).map { result(for: $0, score: 1) }
        }
        guard let webQuery = FuzzyMatch.WebQuery(q) else { return [] }
        let prepared: [PreparedBookmark] = preparedCache.withLock { state in
            if state.bookmarks == bookmarks {
                return state.prepared
            }
            let built = bookmarks.map {
                PreparedBookmark(
                    title: FuzzyMatch.PreparedCandidate($0.title),
                    normalizedURL: FuzzyMatch.normalize($0.url.absoluteString)
                )
            }
            state.bookmarks = bookmarks
            state.prepared = built
            return built
        }
        var matches: [SearchResult] = []
        for idx in bookmarks.indices {
            guard !Task.isCancelled else { return [] }
            guard let score = FuzzyMatch.webScore(
                webQuery,
                title: prepared[idx].title,
                normalizedURL: prepared[idx].normalizedURL
            ) else { continue }
            matches.append(result(for: bookmarks[idx], score: score))
        }
        return matches.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }.prefix(limit).map { $0 }
    }
}
