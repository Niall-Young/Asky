import Foundation
import Contracts
import LocalStore
import UniformTypeIdentifiers

extension ClipboardAccess {
    public struct SearchPage: Sendable {
        public let items: [ClipboardItem]
        public let cursor: ClipboardItem?
        public let hasMore: Bool
    }

    private struct QueryToken {
        let raw: String
        let pinyin: [UInt8]?
    }

    /// Scan bounded database batches on the caller's executor, checking cancellation between rows.
    /// The cursor tracks scanned rows, including unavailable and unmatched records.
    nonisolated public static func searchPage(in store: ClipboardStore, query: String,
        limit: Int = 40, before: ClipboardItem? = nil) -> SearchPage {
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
                guard matches(item, tokens: tokens), isAvailable(item) else { continue }
                result.append(item)
                if result.count == limit { return SearchPage(items: result, cursor: cursor, hasMore: true) }
            }
            if batch.count < 128 { break }
        }
        return SearchPage(items: result, cursor: cursor, hasMore: false)
    }

    nonisolated public static func search(in store: ClipboardStore, query: String, limit: Int = 100) -> [ClipboardItem] {
        searchPage(in: store, query: query, limit: limit).items
    }

    nonisolated private static func matches(_ item: ClipboardItem, tokens: [QueryToken]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let kindNames: String
        switch item.kind {
        case .text: kindNames = "文本 Text"
        case .image: kindNames = "图片 Image Images"
        case .file: kindNames = "文件 File Files"
        }
        let basic = [item.text, item.ocrText, item.kind == .image ? item.imageTitle : nil, item.sourceApp, kindNames]
            .compactMap { $0 }.joined(separator: " ")
        var unmatched = tokens.filter { !basic.localizedCaseInsensitiveContains($0.raw) }
        if unmatched.isEmpty { return true }
        if unmatched.contains(where: { $0.pinyin != nil }),
           let basicPinyin = PinyinCandidate(basic, maxSegments: 512) {
            unmatched.removeAll { entry in
                guard let q = entry.pinyin else { return false }
                return PinyinMatcher.matches(queryBytes: q, in: basicPinyin)
            }
        }
        if unmatched.isEmpty { return true }
        guard item.kind != .text else { return false }
        let paths = item.kind == .file ? item.filePaths : [item.filePath].compactMap { $0 }
        guard paths.count == 1, let path = paths.first else { return false }
        let extensionName = URL(filePath: path).pathExtension
        let type = extensionName.isEmpty ? nil : UTType(filenameExtension: extensionName)
        let typeName = type?.localizedDescription ?? information(for: item).typeName
        let names = [typeName, extensionName.isEmpty ? nil : extensionName,
                     type?.conforms(to: .movie) == true ? "视频 Video" : nil]
            .compactMap { $0 }.joined(separator: " ")
        var remaining = unmatched.filter { !names.localizedCaseInsensitiveContains($0.raw) }
        if remaining.isEmpty { return true }
        guard remaining.contains(where: { $0.pinyin != nil }),
              let namesPinyin = PinyinCandidate(names, maxSegments: 64) else { return false }
        remaining.removeAll { entry in
            guard let q = entry.pinyin else { return false }
            return PinyinMatcher.matches(queryBytes: q, in: namesPinyin)
        }
        return remaining.isEmpty
    }
}
