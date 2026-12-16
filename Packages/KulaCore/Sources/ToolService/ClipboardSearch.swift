import Foundation
import Contracts
import LocalStore
import UniformTypeIdentifiers

extension ClipboardAccess {
    public enum SearchScope: String, CaseIterable, Sendable {
        case all
        case text
        case image
        case file
        case link
        case email
        case video
        case source
    }

    public struct SearchSource: Identifiable, Hashable, Sendable {
        public let name: String
        public let bundleID: String?
        public let count: Int

        public var id: String {
            if let bundleID, !bundleID.isEmpty { return bundleID }
            return name.lowercased()
        }

        public init(name: String, bundleID: String? = nil, count: Int = 0) {
            self.name = name
            self.bundleID = bundleID
            self.count = count
        }

        nonisolated public func matches(_ item: ClipboardItem) -> Bool {
            if let bundleID, !bundleID.isEmpty, let itemBundleID = item.sourceBundleID, !itemBundleID.isEmpty {
                return itemBundleID == bundleID
            }
            guard let itemSource = item.sourceApp, !itemSource.isEmpty else { return false }
            return itemSource.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    public struct SearchPage: Sendable {
        public let items: [ClipboardItem]
        public let cursor: ClipboardItem?
        public let hasMore: Bool
    }

    private struct QueryToken {
        let raw: String
        let pinyin: [UInt8]?
    }

    /// True when the clipboard item represents a single video file.
    nonisolated public static func isVideo(_ item: ClipboardItem) -> Bool {
        guard item.kind == .file, item.filePaths.count == 1, let path = item.filePaths.first else { return false }
        let ext = URL(filePath: path).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            return type.conforms(to: .movie)
        }
        let url = URL(filePath: path)
        return (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .movie) == true
    }

    /// List distinct source apps that have at least one available clipboard item, ordered by recency.
    nonisolated public static func searchSources(in store: ClipboardStore, query: String = "",
        limit: Int = 100) -> [SearchSource] {
        guard limit > 0 else { return [] }
        let tokens = FTSQuery.tokens(query).map { QueryToken(raw: $0, pinyin: PinyinMatcher.normalizeQuery($0)) }
        var order: [String] = []
        var names: [String: String] = [:]
        var bundleIDs: [String: String] = [:]
        var counts: [String: Int] = [:]
        var nameToKey: [String: String] = [:]
        var cursor: ClipboardItem?
        while !Task.isCancelled {
            let batch = store.page(limit: 128, before: cursor)
            for item in batch {
                guard !Task.isCancelled else { return [] }
                cursor = item
                guard let sourceApp = item.sourceApp?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !sourceApp.isEmpty else { continue }
                if !tokens.isEmpty, !matchesTokens(tokens, in: sourceApp) { continue }
                guard isAvailable(item) else { continue }
                let normalizedName = sourceApp.lowercased()
                let normalizedBundle = item.sourceBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
                let bundleKey = (normalizedBundle?.isEmpty == false) ? normalizedBundle : nil
                let key: String
                if let bundleKey, counts[bundleKey] != nil {
                    key = bundleKey
                } else if let existing = nameToKey[normalizedName] {
                    key = existing
                    if let bundleKey, bundleIDs[key] == nil {
                        bundleIDs[key] = bundleKey
                    }
                } else {
                    key = bundleKey ?? normalizedName
                    order.append(key)
                    names[key] = sourceApp
                    if let bundleKey { bundleIDs[key] = bundleKey }
                    nameToKey[normalizedName] = key
                }
                counts[key, default: 0] += 1
            }
            if batch.count < 128 { break }
        }
        guard !Task.isCancelled else { return [] }
        return order.prefix(limit).compactMap { key in
            guard let name = names[key] else { return nil }
            return SearchSource(name: name, bundleID: bundleIDs[key], count: counts[key] ?? 0)
        }
    }

    /// Scan bounded database batches on the caller's executor, checking cancellation between rows.
    /// The cursor tracks scanned rows, including unavailable and unmatched records.
    nonisolated public static func searchPage(in store: ClipboardStore, query: String,
        scope: SearchScope = .all, source: SearchSource? = nil, limit: Int = 40,
        before: ClipboardItem? = nil) -> SearchPage {
        guard limit > 0 else { return SearchPage(items: [], cursor: before, hasMore: false) }
        let tokens = FTSQuery.tokens(query).map { QueryToken(raw: $0, pinyin: PinyinMatcher.normalizeQuery($0)) }
        var result: [ClipboardItem] = []
        var cursor = before
        while !Task.isCancelled {
            let batch = store.page(limit: 128, before: cursor)
            for item in batch {
                guard !Task.isCancelled else { return SearchPage(items: [], cursor: before, hasMore: false) }
                cursor = item
                // Filter in-memory text/metadata before touching the filesystem for availability.
                guard matches(item, tokens: tokens, scope: scope, source: source), isAvailable(item) else { continue }
                result.append(item)
                if result.count == limit { return SearchPage(items: result, cursor: cursor, hasMore: true) }
            }
            if batch.count < 128 { break }
        }
        return SearchPage(items: result, cursor: cursor, hasMore: false)
    }

    nonisolated public static func search(in store: ClipboardStore, query: String,
        scope: SearchScope = .all, source: SearchSource? = nil, limit: Int = 100) -> [ClipboardItem] {
        searchPage(in: store, query: query, scope: scope, source: source, limit: limit).items
    }

    nonisolated private static func matches(_ item: ClipboardItem, tokens: [QueryToken],
        scope: SearchScope, source: SearchSource?) -> Bool {
        if let source {
            guard source.matches(item) else { return false }
        }
        switch scope {
        case .all:
            break
        case .text:
            guard item.kind == .text else { return false }
        case .image:
            guard item.kind == .image else { return false }
        case .file:
            guard item.kind == .file, !isVideo(item) else { return false }
        case .link, .email:
            guard item.kind == .text, let text = item.text else { return false }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.contains(where: \.isWhitespace) else { return false }
            if scope == .email {
                guard value.contains("@"),
                      value.wholeMatch(of: /[\w.%+-]+@[\w-]+(?:\.[\w-]+)+/) != nil else { return false }
            } else {
                let address = value.lowercased().hasPrefix("www.") ? "https://" + value : value
                guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
                      url.host?.isEmpty == false else { return false }
            }
        case .video:
            guard isVideo(item) else { return false }
        case .source:
            break
        }
        guard !tokens.isEmpty else { return true }

        let fields: [String]
        switch scope {
        case .source where source == nil:
            guard let sourceApp = item.sourceApp, !sourceApp.isEmpty else { return false }
            fields = [sourceApp]
        case .all, .text, .image, .file, .link, .email, .video, .source:
            fields = contentFields(for: item)
        }
        let haystack = fields.joined(separator: " ")
        guard !haystack.isEmpty else { return false }
        return matchesTokens(tokens, in: haystack)
    }

    nonisolated private static func contentFields(for item: ClipboardItem) -> [String] {
        switch item.kind {
        case .text:
            return [item.text].compactMap { $0 }
        case .image:
            return [item.imageTitle, item.ocrText].compactMap { $0 }
        case .file:
            let names = item.filePaths.map { URL(filePath: $0).lastPathComponent }
            return names + [item.text].compactMap { $0 }
        }
    }

    nonisolated private static func matchesTokens(_ tokens: [QueryToken], in haystack: String) -> Bool {
        var unmatched = tokens.filter { !haystack.localizedCaseInsensitiveContains($0.raw) }
        if unmatched.isEmpty { return true }
        guard unmatched.contains(where: { $0.pinyin != nil }),
              let candidate = PinyinCandidate(haystack, maxSegments: 512) else { return false }
        unmatched.removeAll { entry in
            guard let q = entry.pinyin else { return false }
            return PinyinMatcher.matches(queryBytes: q, in: candidate)
        }
        return unmatched.isEmpty
    }
}
