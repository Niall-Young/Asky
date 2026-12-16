import Foundation
import os
import Contracts
import Search
import ToolService

public struct ChromeBookmarksProvider: SearchProvider {
    public let source = SearchSource.bookmark
    private struct PreparedCache: Sendable {
        var bookmarks: [ChromeBookmark] = []
        var preparedTitles: [FuzzyMatch.PreparedCandidate] = []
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
            return SearchResult(source: .bookmark, target: TargetRef(kind: "url", identifier: url),
                                   title: bookmark.title, subtitle: url,
                                   actions: [.openURL(bookmark.url), .copy(url)], score: score)
        }
        if q.isEmpty {
            return bookmarks.sorted {
                ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast)
            }.prefix(limit).map { result(for: $0, score: 1) }
        }
        let preparedTitles: [FuzzyMatch.PreparedCandidate] = preparedCache.withLock { state in
            if state.bookmarks == bookmarks {
                return state.preparedTitles
            }
            let built = bookmarks.map { FuzzyMatch.PreparedCandidate($0.title) }
            state.bookmarks = bookmarks
            state.preparedTitles = built
            return built
        }
        let normalizedQuery = FuzzyMatch.normalize(q)
        let pinyinQuery = PinyinMatcher.normalizeQuery(q)
        var matches: [SearchResult] = []
        for idx in bookmarks.indices {
            guard !Task.isCancelled else { return [] }
            let bookmark = bookmarks[idx]
            let titleScore: Double? = normalizedQuery.isEmpty
                ? nil
                : FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: preparedTitles[idx])
            let urlString = bookmark.url.absoluteString
            let urlScore = urlString.localizedCaseInsensitiveContains(q) ? 0.5 : 0.0
            let score = max(titleScore ?? 0, urlScore)
            guard score > 0 else { continue }
            matches.append(result(for: bookmark, score: score))
        }
        return matches.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }.prefix(limit).map { $0 }
    }
}
