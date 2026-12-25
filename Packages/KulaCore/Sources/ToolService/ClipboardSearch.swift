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

    /// The web URL represented by a clipboard text item that is exactly one http(s) link.
    /// A bare `www.` address is upgraded to https so it can be opened and looked up.
    nonisolated public static func linkURL(for item: ClipboardItem) -> URL? {
        guard item.kind == .text, !item.isTextPreview, let text = item.text else { return nil }
        return linkURL(from: text)
    }

    /// Parse a single copied link; surrounding whitespace is ignored, but embedded whitespace means plain text.
    nonisolated public static func linkURL(from text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = value.prefix(6).lowercased()
        let bare = prefix.hasPrefix("www.")
        guard bare || prefix.hasPrefix("http:") || prefix.hasPrefix("https:"),
              !value.contains(where: \.isWhitespace) else { return nil }
        let address = bare ? "https://" + value : value
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Scan bounded database batches on the caller's executor, checking cancellation between rows.
    /// The cursor tracks scanned rows, including unavailable and unmatched records.
    nonisolated public static func searchPage(in store: ClipboardStore, query: String,
        scope: SearchScope = .all, limit: Int = 40,
        before: ClipboardItem? = nil, isCancelled: () -> Bool = { Task.isCancelled }) -> SearchPage {
        guard limit > 0 else { return SearchPage(items: [], cursor: before, hasMore: false) }
        let tokens = FTSQuery.tokens(query).map { QueryToken(raw: $0, pinyin: PinyinMatcher.normalizeQuery($0)) }
        var result: [ClipboardItem] = []
        var cursor = before
        while !isCancelled() {
            let batch = store.pageIsolated(limit: 128, before: cursor)
            for item in batch {
                guard !isCancelled() else { return SearchPage(items: [], cursor: before, hasMore: false) }
                cursor = item
                // Filter in-memory text/metadata before touching the filesystem for availability.
                guard matches(item, tokens: tokens, scope: scope), isAvailable(item) else { continue }
                result.append(item)
                if result.count == limit { return SearchPage(items: result, cursor: cursor, hasMore: true) }
            }
            if batch.count < 128 { break }
        }
        return SearchPage(items: result, cursor: cursor, hasMore: false)
    }

    nonisolated public static func search(in store: ClipboardStore, query: String,
        scope: SearchScope = .all, limit: Int = 100) -> [ClipboardItem] {
        searchPage(in: store, query: query, scope: scope, limit: limit).items
    }

    nonisolated private static func matches(_ item: ClipboardItem, tokens: [QueryToken],
        scope: SearchScope) -> Bool {
        switch scope {
        case .all:
            break
        case .text:
            guard item.kind == .text else { return false }
        case .image:
            guard item.kind == .image else { return false }
        case .file:
            guard item.kind == .file, !isVideo(item) else { return false }
        case .link:
            guard linkURL(for: item) != nil else { return false }
        case .email:
            guard item.kind == .text, let text = item.text else { return false }
            guard text.withCString({ memchr($0, 64, text.utf8.count) != nil }) else { return false } // @
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.contains(where: \.isWhitespace), value.contains("@"),
                  value.wholeMatch(of: /[\w.%+-]+@[\w-]+(?:\.[\w-]+)+/) != nil else { return false }
        case .video:
            guard isVideo(item) else { return false }
        }
        guard !tokens.isEmpty else { return true }

        if item.kind == .text, let text = item.text { return matchesTokens(tokens, in: text) }
        let haystack = contentFields(for: item).joined(separator: " ")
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
        // Large logs often contain only ASCII. For ASCII words in these locales
        // byte matching is sufficient, with no Han characters to transliterate.
        if haystack.utf8.count > 32768,
           tokens.allSatisfy({ $0.raw.utf8.allSatisfy { $0 < 128 } }),
           let language = Locale.current.language.languageCode?.identifier,
           language == "en" || language == "zh",
           // Every non-ASCII scalar requires more UTF-8 than UTF-16 code units.
           haystack.utf8.count == haystack.utf16.count {
            let lower = haystack.lowercased()
            return tokens.allSatisfy { token in
                let needle = token.raw.lowercased()
                return lower.withCString { text in
                    needle.withCString { pattern in
                        memmem(text, lower.utf8.count, pattern, needle.utf8.count) != nil
                    }
                }
            }
        }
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
