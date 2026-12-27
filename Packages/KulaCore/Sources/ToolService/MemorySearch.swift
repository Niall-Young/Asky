import Foundation
import LocalStore
import NaturalLanguage
import os

extension MarkdownMemoryFolder {
    /// Extracts meaningful Unicode words (>=2 chars), NLTokenizer segmented words, and CJK bigrams/chunks for local matching.
    static func queryTokens(_ query: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "have", "what", "when", "where", "how", "about",
            "一下", "什么", "怎么", "怎么样", "可以", "帮我", "请问", "今天", "明天", "现在", "我们", "你们", "他们",
            "这个", "那个", "有没有", "能不能", "行不行", "是不是", "需要注意", "注意"
        ]
        var result: [String] = []
        var seen: Set<String> = []
        func push(_ token: String) {
            let t = token.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 2, !stopWords.contains(t), seen.insert(t).inserted else { return }
            result.append(t)
        }

        // First collect linguistic word segments via macOS NaturalLanguage tokenizer so multi-char CJK words
        // (e.g. "燕麦奶", "乳糖不耐", "饮食", "禁忌") stay intact alongside bigrams.
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = query
        tokenizer.enumerateTokens(in: query.startIndex..<query.endIndex) { range, _ in
            push(String(query[range]))
            return true
        }

        var asciiBuf = ""
        var cjkBuf: [Character] = []
        func flushASCII() {
            if !asciiBuf.isEmpty { push(asciiBuf); asciiBuf = "" }
        }
        func flushCJK() {
            guard !cjkBuf.isEmpty else { return }
            if cjkBuf.count <= 4 || cjkBuf.contains(where: { $0.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) } }) {
                push(String(cjkBuf))
            }
            if cjkBuf.count >= 2 {
                for i in 0..<(cjkBuf.count - 1) {
                    push(String(cjkBuf[i...(i + 1)]))
                }
            }
            cjkBuf.removeAll()
        }
        for ch in query {
            if ch.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }) {
                flushASCII()
                cjkBuf.append(ch)
            } else if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" {
                flushCJK()
                asciiBuf.append(ch)
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()
        return Array(result.prefix(36))
    }

    private static func matchScore(lower: String, tokens: [String]) -> Int {
        var score = 0
        for token in tokens where lower.contains(token) {
            score += token.count >= 3 ? 2 : 1
        }
        return score
    }

    private static func hybridLexicalScore(lower: String, query: MemoryCrossLingualQuery) -> Int {
        var score = matchScore(lower: lower, tokens: query.directTokens)
        if !query.englishStems.isEmpty {
            for stem in query.englishStems where lower.contains(stem) {
                score += 1
            }
        }
        if !query.bridgedTokens.isEmpty {
            var bridgedHits = 0
            for bridged in query.bridgedTokens where lower.contains(bridged) {
                bridgedHits += 1
            }
            if bridgedHits > 0 {
                score += min(6, bridgedHits * 2)
            }
        }
        return score
    }


    public struct SearchHit: Equatable, Sendable {
        public var file: String
        public var lineNumber: Int
        public var snippet: String
        public var score: Int
        public var title: String = ""
        public var day: String = ""
        public var messageID: String?
    }

    public func search(_ query: String, limit: Int = 8, excludingConversationID: String? = nil,
                       excludingMessageIDs: Set<String> = [], includeDocuments: Bool = true,
                       includeHistory: Bool = true, includeSummary: Bool = true,
                       semantic: Bool = false) -> [SearchHit] {
        let profile = MemoryCrossLingualQuery(query: String(query.prefix(512)))
        guard !profile.isEmpty, limit > 0 else { return [] }
        var hits = [SearchHit]()
        let revision = localStore?.setting("history.revision")
        func append(_ value: String, file: String, line: Int, day: String = "", title: String = "", id: String? = nil) {
            let lower = value.lowercased()
            let score = Self.hybridLexicalScore(lower: lower, query: profile)
            guard score > 0 else { return }
            let terms = profile.directTokens + profile.englishStems + profile.bridgedTokens
            let center = terms.lazy.compactMap { value.range(of: $0, options: .caseInsensitive)?.lowerBound }.first ?? value.startIndex
            let start = value.index(center, offsetBy: -100, limitedBy: value.startIndex) ?? value.startIndex
            let snippet = String(value[start...].prefix(480))
            hits.append(SearchHit(file: file, lineNumber: line, snippet: snippet,
                                  score: score + (lower.contains(profile.raw.lowercased()) ? 8 : 0),
                                  title: String(title.prefix(120)), day: day, messageID: id))
        }
        if includeDocuments {
            let months = (try? FileManager.default.contentsOfDirectory(at: journalDirectoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? []
            for url in [indexURL] + months.sorted(by: { $0.path > $1.path }) {
                guard url == indexURL || url.lastPathComponent.range(of: #"^\d{4}-(0[1-9]|1[0-2])\.md$"#, options: .regularExpression) != nil,
                      let document = MemoryDocumentIndex.load(url) else { continue }
                let file = url == indexURL ? Self.indexName : "journal/" + url.lastPathComponent
                for row in document.candidates(for: profile) {
                    append(row.raw, file: file, line: row.number, day: row.day)
                }
            }
        }
        if includeHistory, let store = localStore {
            let filter = HistorySearchFilter(roles: ["user", "assistant"], excludingConversationID: excludingConversationID,
                                             excludingMessageIDs: excludingMessageIDs)
            let terms = profile.directTokens + profile.englishStems + profile.bridgedTokens
            let history = ConversationStore(store)
            for row in history.recall(terms: terms, filter: filter, limit: 64) {
                let message = row.message
                append(message.text, file: "conversation:" + message.conversationID, line: message.seq,
                       day: Self.isoDay(message.createdAt), title: row.title, id: message.id)
            }
            if includeSummary, let summary = store.setting(ConversationStore.historyRolloverSummarySettingKey),
               let data = store.setting(ConversationStore.summarySourcesKey)?.data(using: .utf8),
               let info = try? JSONDecoder().decode(ConversationStore.SummarySources.self, from: data),
               !info.conversations.contains(excludingConversationID ?? ""),
               let title = history.summaryTitle(for: info) {
                append(summary, file: "history/summary", line: 1, day: Self.isoDay(info.date), title: title)
            }
        }
        hits.sort { $0.score > $1.score }
        hits = Array(hits.prefix(max(24, limit)))
        if semantic {
            let scores = MemorySemanticEngine.shared.bonuses(profile, texts: hits.map(\.snippet))
            for i in hits.indices { hits[i].score += scores[i] }
            hits.sort { $0.score > $1.score }
        }
        if let store = localStore, includeHistory {
            let alive = ConversationStore(store).existingMessageIDs(hits.compactMap(\.messageID))
            let changed = revision != store.setting("history.revision")
            hits.removeAll { hit in
                if let id = hit.messageID { return changed || !alive.contains(id) }
                return changed && hit.file == "history/summary"
            }
        }
        return Array(hits.prefix(limit))
    }

    public func searchAsync(_ query: String, limit: Int = 8, excludingConversationID: String? = nil,
                            includeHistory: Bool = true) async -> [SearchHit] {
        (try? await blockingWork {
            search(query, limit: limit, excludingConversationID: excludingConversationID,
                   includeHistory: includeHistory, semantic: true)
        }) ?? []
    }
}

/// Bigrams cover CJK and partial matches. File stamps also detect an atomic Finder replacement.
private struct MemoryDocumentIndex: Sendable {
    struct Line: Sendable {
        let raw: String
        let number: Int
        let day: String
    }

    private struct Stamp: Equatable, Sendable {
        let modified: Date
        let bytes: Int
        let inode: UInt64
    }

    private static let cache = OSAllocatedUnfairLock(initialState: [String: MemoryDocumentIndex]())
    private let stamp: Stamp
    private var rows = [Line]()
    private var postings = [Substring: [Int]]()

    static func load(_ url: URL) -> Self? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let modified = attrs[.modificationDate] as? Date, let bytes = attrs[.size] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        let stamp = Stamp(modified: modified, bytes: bytes.intValue, inode: inode.uint64Value)
        let path = url.path
        if let cached = cache.withLock({ $0[path] }), cached.stamp == stamp { return cached }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var index = Self(stamp: stamp)
        var date = ""
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            if raw.hasPrefix("## ") {
                date = raw.range(of: #"^## \d{4}-\d\d-\d\d$"#, options: .regularExpression) == nil ? "" : String(raw.dropFirst(3))
            }
            guard !raw.isEmpty && !raw.hasPrefix("#") else { continue }
            let lower = raw.lowercased()
            let row = index.rows.count
            index.rows.append(Line(raw: raw, number: i + 1, day: MemoryLineKindParser.parse(raw).day ?? date))
            for offset in lower.indices.dropLast() {
                let term = lower[offset...].prefix(2)
                if index.postings[term]?.last != row { index.postings[term, default: []].append(row) }
            }
        }
        let built = index
        cache.withLock { entries in
            if entries.count >= 96, let victim = entries.keys.first { entries.removeValue(forKey: victim) }
            entries[path] = built
        }
        return index
    }

    func candidates(for query: MemoryCrossLingualQuery) -> [Line] {
        var matches = Set<Int>()
        for token in query.directTokens + query.englishStems + query.bridgedTokens {
            if let indices = postings[token.prefix(2)] { matches.formUnion(indices) }
        }
        return matches.sorted().map { rows[$0] }
    }
}
