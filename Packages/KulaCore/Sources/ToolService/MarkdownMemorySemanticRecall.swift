import Darwin
import Foundation
import NaturalLanguage
import os
import Contracts
import LocalStore

// MARK: - Hybrid Cross-Lingual & Native NaturalLanguage Semantic Recall

struct MemoryCrossLingualQuery: Sendable {
    let raw: String
    let directTokens: [String]
    let englishStems: [String]
    let bridgedTokens: [String]
    let chineseTokens: [String]
    let englishTokens: [String]

    var isEmpty: Bool {
        directTokens.isEmpty && bridgedTokens.isEmpty
    }

    init(query: String) {
        self.raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = MarkdownMemoryFolder.queryTokens(query)
        self.directTokens = tokens

        var zh: [String] = []
        var en: [String] = []
        var stems: [String] = []
        var seenStems: Set<String> = []

        for token in tokens {
            if Self.containsCJK(token) {
                zh.append(token)
            } else {
                en.append(token)
                let stemmed = Self.englishStem(token)
                if stemmed.count >= 4, stemmed != token, seenStems.insert(stemmed).inserted {
                    stems.append(stemmed)
                }
            }
        }

        let bridged = Self.expandCrossLingual(raw: self.raw.lowercased(), tokens: tokens)
        var seenEN = Set(en)
        var seenZH = Set(zh)
        for term in bridged {
            if Self.containsCJK(term) {
                if seenZH.insert(term).inserted { zh.append(term) }
            } else {
                if seenEN.insert(term).inserted { en.append(term) }
            }
        }

        self.englishStems = stems
        self.bridgedTokens = bridged
        self.chineseTokens = Array(zh.prefix(24))
        self.englishTokens = Array(en.prefix(24))
    }

    static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }
    }

    /// Lightweight morphological English stemmer so inflected forms (`prefers`, `flights`, `allergic`) match cleanly.
    static func englishStem(_ word: String) -> String {
        let w = word.lowercased()
        guard w.count >= 5, w.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic }) else { return w }
        if w.hasSuffix("ies"), w.count > 5 { return String(w.dropLast(3)) + "y" }
        if w.hasSuffix("ing"), w.count > 6 { return String(w.dropLast(3)) }
        if w.hasSuffix("ied"), w.count > 5 { return String(w.dropLast(3)) + "y" }
        if w.hasSuffix("ed"), w.count > 5 { return String(w.dropLast(2)) }
        if w.hasSuffix("es"), w.count > 5 { return String(w.dropLast(2)) }
        if w.hasSuffix("s"), !w.hasSuffix("ss"), w.count > 4 { return String(w.dropLast()) }
        if w.hasSuffix("ly"), w.count > 5 { return String(w.dropLast(2)) }
        return w
    }

    /// High-precision bidirectional ZH ↔ EN concept bridge for graceful fallback when system embeddings are absent
    /// and for bridging pure Chinese colloquial queries into English-only memory files.
    private static let conceptGroups: [(zh: [String], en: [String])] = [
        (["咖啡", "拿铁", "美式", "意式", "冷萃", "饮品", "饮料", "奶茶", "喝茶"],
         ["coffee", "latte", "espresso", "americano", "tea", "drink", "beverage", "oat milk", "milk"]),
        (["牛奶", "燕麦奶", "燕麦", "豆浆", "奶制品", "乳糖", "乳糖不耐", "鲜奶"],
         ["milk", "oat", "oat milk", "lactose", "dairy", "intolerant", "soy"]),
        (["忌口", "过敏", "不吃", "饮食", "口味", "素食", "香菜", "吃辣", "海鲜", "坚果", "花生"],
         ["diet", "dietary", "allergy", "allergic", "intolerant", "lactose", "food", "avoid", "vegetarian", "vegan", "spicy", "peanut", "seafood"]),
        (["出差", "旅行", "旅游", "出行", "行程", "机票", "飞机", "航班", "机场", "航司"],
         ["travel", "trip", "flight", "airline", "airport", "plane", "seat", "aisle", "window"]),
        (["高铁", "火车", "动车", "车票", "座位", "靠窗", "过道", "早班", "晚班"],
         ["train", "rail", "high-speed", "ticket", "seat", "window", "aisle", "morning", "commute"]),
        (["酒店", "住宿", "房间", "宾馆", "民宿"],
         ["hotel", "stay", "room", "quiet", "booking", "accommodation"]),
        (["工作", "职业", "职位", "公司", "上班", "团队", "同事", "老板", "职业规划"],
         ["work", "job", "role", "career", "company", "team", "manager", "engineer", "architect"]),
        (["代码", "编程", "开发", "技术", "项目", "架构", "重构", "调试", "仓库", "前端", "后端"],
         ["code", "coding", "programming", "developer", "software", "project", "architecture", "refactor", "swift", "debug", "repo"]),
        (["回复", "回答", "总结", "周报", "汇报", "篇幅", "简洁", "精简", "结论", "风格", "语气", "格式", "语言"],
         ["reply", "response", "summary", "report", "weekly", "concise", "brief", "conclusion", "style", "tone", "format", "language"]),
        (["偏好", "习惯", "喜欢", "不喜欢", "要求", "原则"],
         ["prefer", "preference", "habit", "like", "dislike", "style", "rule"]),
        (["住在", "居住", "城市", "搬家", "老家", "定居", "地址"],
         ["live", "lives", "city", "home", "location", "moved", "reside"]),
        (["上海"], ["shanghai"]),
        (["北京"], ["beijing"]),
        (["杭州"], ["hangzhou"]),
        (["深圳"], ["shenzhen"]),
        (["广州"], ["guangzhou"]),
        (["成都"], ["chengdu"]),
        (["东京"], ["tokyo"]),
        (["新加坡"], ["singapore"]),
        (["纽约"], ["new york"]),
        (["家人", "家庭", "父母", "老婆", "妻子", "老公", "丈夫", "孩子", "女儿", "儿子", "伴侣", "朋友"],
         ["family", "parents", "wife", "husband", "partner", "child", "kids", "daughter", "son", "friend"]),
        (["宠物", "养猫", "养狗", "猫咪", "小狗"],
         ["pet", "cat", "dog"]),
        (["日程", "会议", "作息", "早起", "熬夜", "睡眠", "健身", "运动", "跑步", "健康", "生日"],
         ["schedule", "meeting", "routine", "morning", "night", "sleep", "fitness", "workout", "exercise", "health", "birthday"]),
        (["设备", "电脑", "手机", "浏览器", "编辑器", "工具", "键盘", "快捷键"],
         ["device", "mac", "macos", "iphone", "browser", "editor", "tool", "keyboard", "shortcut"]),
        (["记忆", "笔记", "备忘", "文档", "资料"],
         ["memory", "note", "notes", "document", "reference"]),
    ]

    static func expandCrossLingual(raw: String, tokens: [String]) -> [String] {
        var expanded: [String] = []
        var seen = Set(tokens)
        let tokenSet = Set(tokens)
        for term in conceptTerms(in: raw, tokens: tokens, expand: true) where seen.insert(term).inserted {
            expanded.append(term)
        }
        for group in conceptGroups {
            let hitZH = group.zh.contains { term in
                tokenSet.contains(term) || raw.contains(term)
            }
            let hitEN = group.en.contains { term in
                tokenSet.contains(term) || (term.count >= 4 && raw.contains(term))
            }
            if hitZH {
                for en in group.en where seen.insert(en).inserted {
                    expanded.append(en)
                }
            }
            if hitEN {
                for zh in group.zh where seen.insert(zh).inserted {
                    expanded.append(zh)
                }
            }
        }
        return Array(expanded.prefix(32))
    }
}

/// Thread-safe, non-blocking `NaturalLanguage` (`NLEmbedding`) semantic scoring & vector cache.
/// - All `NLEmbedding` loading and vector extraction runs strictly on a dedicated serial GCD queue (`.utility`),
///   ensuring zero Swift 6 data races and zero main-thread / cooperative-pool blocking (E27 / E30).
/// - All cached entries store pure `[Float]` unit vectors inside `OSAllocatedUnfairLock`.
/// - Gracefully degrades to 0 semantic bonus when an OS language embedding asset is unavailable.
final class MemorySemanticEngine: @unchecked Sendable {
    static let shared = MemorySemanticEngine()

    struct FileVectorCache: Sendable {
        var contentHash: UInt64
        var enKeywordVectors: [[Float]]
        var zhKeywordVectors: [[Float]]
        var enSentenceVector: [Float]?
        var lineWordVectorsEN: [Int: [[Float]]]
        var lineWordVectorsZH: [Int: [[Float]]]
        var lineVectorsPopulated: Bool
    }

    struct QueryVectorCache: Sendable {
        var enWordVectors: [[Float]]
        var zhWordVectors: [[Float]]
        var enSentenceVector: [Float]?
    }

    private struct CacheState: Sendable {
        var files: [String: FileVectorCache] = [:]
        var queries: [String: QueryVectorCache] = [:]
        var warmUpInFlight: Set<String> = []
    }

    private let cache = OSAllocatedUnfairLock(initialState: CacheState())
    private let queue = DispatchQueue(label: "app.asky.memory.nl-embedding", qos: .utility)

    // Accessed ONLY on `queue`.
    // Note: macOS `NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)` is strongly anisotropic
    // on short phrases (unrelated pairs score ~0.88–0.92), whereas `.english` sentence embeddings and
    // both `.english` and `.simplifiedChinese` word embeddings have clean cosine separation and sub-ms lookup.
    private var embeddingsLoaded = false
    private var enWord: NLEmbedding?
    private var zhWord: NLEmbedding?
    private var enSentence: NLEmbedding?

    private static let maxCachedFiles = 128
    private static let maxCachedQueries = 128

    private init() {}

    func invalidate(rootPath: String, file: String) {
        let key = "\(rootPath)/\(file)"
        cache.withLock { state in
            _ = state.files.removeValue(forKey: key)
        }
    }

    func invalidateAll(rootPath: String) {
        let prefix = rootPath + "/"
        cache.withLock { state in
            state.files = state.files.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    func scheduleWarmUp(
        rootPath: String,
        files: [(String, String, MarkdownMemoryFolder.TopicMetadata)],
        query: MemoryCrossLingualQuery? = nil
    ) {
        let shouldLaunch = cache.withLock { state -> Bool in
            let needsQuery = query.map { state.queries[$0.raw.lowercased()] == nil } ?? false
            let needsAnyFile = files.contains { file, text, _ in
                let key = "\(rootPath)/\(file)"
                guard let entry = state.files[key] else { return true }
                return entry.contentHash != Self.fnv1a64(text) || !entry.lineVectorsPopulated
            }
            guard needsQuery || needsAnyFile else { return false }
            guard state.warmUpInFlight.insert(rootPath).inserted else { return false }
            return true
        }
        guard shouldLaunch else { return }
        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.cache.withLock { _ = $0.warmUpInFlight.remove(rootPath) }
            }
            self.loadEmbeddingsOnQueueIfNeeded()
            if let query {
                _ = self.computeAndStoreQueryCacheOnQueue(query)
            }
            for (file, text, meta) in files {
                let bodyLines = Self.extractBodyLines(from: text)
                _ = self.computeAndStoreFileCacheOnQueue(
                    rootPath: rootPath,
                    file: file,
                    text: text,
                    description: meta.description,
                    keywords: meta.keywords,
                    bodyLines: bodyLines
                )
            }
        }
    }

    /// Prepares file + batched line vectors and query vectors for `performSearch`.
    /// - When `allowSynchronousEmbedding == false`: reads strictly from `OSAllocatedUnfairLock` (0 blocking).
    /// - When `allowSynchronousEmbedding == true` (only inside GCD `blockingWork`): computes all missing
    ///   file, line, and query vectors in a SINGLE `queue.sync` batch per file (never per line).
    func prepareFileSearchBatch(
        rootPath: String,
        file: String,
        text: String,
        description: String,
        keywords: [String],
        bodyLines: [(index: Int, trimmed: String)],
        query: MemoryCrossLingualQuery,
        allowSynchronousEmbedding: Bool
    ) -> (fileCache: FileVectorCache?, queryCache: QueryVectorCache?) {
        let fileKey = "\(rootPath)/\(file)"
        let queryKey = query.raw.lowercased()
        let hash = Self.fnv1a64(text)

        let cached = cache.withLock { state -> (FileVectorCache?, QueryVectorCache?) in
            let f = state.files[fileKey].flatMap { $0.contentHash == hash ? $0 : nil }
            let q = state.queries[queryKey]
            return (f, q)
        }
        let hasCompleteFile = cached.0?.lineVectorsPopulated == true
        if hasCompleteFile, cached.1 != nil {
            return cached
        }
        guard allowSynchronousEmbedding else {
            return cached
        }
        return queue.sync {
            self.loadEmbeddingsOnQueueIfNeeded()
            let resolvedQuery = cached.1 ?? self.computeAndStoreQueryCacheOnQueue(query)
            let resolvedFile: FileVectorCache
            if let existing = cached.0, existing.lineVectorsPopulated {
                resolvedFile = existing
            } else {
                resolvedFile = self.computeAndStoreFileCacheOnQueue(
                    rootPath: rootPath,
                    file: file,
                    text: text,
                    description: description,
                    keywords: keywords,
                    bodyLines: bodyLines
                )
            }
            return (resolvedFile, resolvedQuery)
        }
    }

    static func fileTopicBoost(
        metaText: String,
        query: MemoryCrossLingualQuery,
        fileCache: FileVectorCache?,
        queryCache: QueryVectorCache?
    ) -> Int {
        var score = 0
        for token in query.directTokens where metaText.contains(token) {
            score += token.count >= 3 ? 2 : 1
        }
        for bridged in query.bridgedTokens where metaText.contains(bridged) {
            score += 2
        }
        score += topicSemanticScore(fileCache: fileCache, queryCache: queryCache)
        return score
    }

    func topicSemanticScore(
        rootPath: String,
        file: String,
        text: String,
        description: String,
        keywords: [String],
        query: MemoryCrossLingualQuery,
        allowSynchronousEmbedding: Bool
    ) -> Int {
        let fileKey = "\(rootPath)/\(file)"
        let queryKey = query.raw.lowercased()
        let hash = Self.fnv1a64(text)
        let cached = cache.withLock { state -> (FileVectorCache?, QueryVectorCache?) in
            let f = state.files[fileKey].flatMap { $0.contentHash == hash ? $0 : nil }
            let q = state.queries[queryKey]
            return (f, q)
        }
        let resolved: (FileVectorCache?, QueryVectorCache?)
        if cached.0 != nil && cached.1 != nil {
            resolved = cached
        } else if allowSynchronousEmbedding {
            resolved = queue.sync {
                self.loadEmbeddingsOnQueueIfNeeded()
                let q = cached.1 ?? self.computeAndStoreQueryCacheOnQueue(query)
                let f = cached.0 ?? self.computeAndStoreFileCacheOnQueue(
                    rootPath: rootPath,
                    file: file,
                    text: text,
                    description: description,
                    keywords: keywords,
                    bodyLines: nil
                )
                return (f, q)
            }
        } else {
            return 0
        }
        return Self.topicSemanticScore(fileCache: resolved.0, queryCache: resolved.1)
    }

    static func topicSemanticScore(fileCache: FileVectorCache?, queryCache: QueryVectorCache?) -> Int {
        guard let fileCache, let queryCache else { return 0 }
        var bestWordSim: Float = 0
        for qv in queryCache.zhWordVectors {
            for fv in fileCache.zhKeywordVectors {
                bestWordSim = max(bestWordSim, Self.dot(qv, fv))
            }
        }
        for qv in queryCache.enWordVectors {
            for fv in fileCache.enKeywordVectors {
                bestWordSim = max(bestWordSim, Self.dot(qv, fv))
            }
        }

        var bestSentenceSim: Float = 0
        if let qSent = queryCache.enSentenceVector, let fSent = fileCache.enSentenceVector {
            bestSentenceSim = max(bestSentenceSim, Self.dot(qSent, fSent))
        }

        var bonus = 0
        if bestWordSim >= 0.70 { bonus += 4 }
        else if bestWordSim >= 0.58 { bonus += 3 }
        else if bestWordSim >= 0.52 { bonus += 2 }

        if bestSentenceSim >= 0.58 { bonus += 3 }
        else if bestSentenceSim >= 0.48 { bonus += 2 }
        return bonus
    }

    /// Pure lock-free cosine similarity over pre-fetched line & query `[Float]` vectors (zero `queue.sync` per line).
    static func lineSemanticBonus(
        lineIndex: Int,
        fileCache: FileVectorCache?,
        queryCache: QueryVectorCache?
    ) -> Int {
        guard let fileCache, let queryCache else { return 0 }
        let lineEN = fileCache.lineWordVectorsEN[lineIndex] ?? []
        let lineZH = fileCache.lineWordVectorsZH[lineIndex] ?? []
        guard !lineEN.isEmpty || !lineZH.isEmpty else { return 0 }

        var bestSim: Float = 0
        for qv in queryCache.enWordVectors {
            for lv in lineEN {
                bestSim = max(bestSim, Self.dot(qv, lv))
            }
        }
        for qv in queryCache.zhWordVectors {
            for lv in lineZH {
                bestSim = max(bestSim, Self.dot(qv, lv))
            }
        }
        if bestSim >= 0.70 { return 4 }
        if bestSim >= 0.58 { return 3 }
        if bestSim >= 0.52 { return 2 }
        return 0
    }

    private func loadEmbeddingsOnQueueIfNeeded() {
        guard !embeddingsLoaded else { return }
        embeddingsLoaded = true
        enWord = NLEmbedding.wordEmbedding(for: .english)
        zhWord = NLEmbedding.wordEmbedding(for: .simplifiedChinese)
        enSentence = NLEmbedding.sentenceEmbedding(for: .english)
    }

    private func computeAndStoreQueryCacheOnQueue(_ query: MemoryCrossLingualQuery) -> QueryVectorCache {
        let key = query.raw.lowercased()
        let enWords = query.englishTokens.prefix(12).compactMap { self.wordVectorOnQueue($0, embedding: self.enWord) }
        let zhWords = query.chineseTokens.prefix(12).compactMap { self.wordVectorOnQueue($0, embedding: self.zhWord) }
        let enQueryText = query.englishTokens.prefix(10).joined(separator: " ")
        let enSent = enQueryText.isEmpty ? nil : self.sentenceVectorOnQueue(enQueryText, embedding: self.enSentence)
        let built = QueryVectorCache(
            enWordVectors: enWords,
            zhWordVectors: zhWords,
            enSentenceVector: enSent
        )
        cache.withLock { state in
            if state.queries.count >= Self.maxCachedQueries {
                state.queries.removeAll(keepingCapacity: true)
            }
            state.queries[key] = built
        }
        return built
    }

    private func computeAndStoreFileCacheOnQueue(
        rootPath: String,
        file: String,
        text: String,
        description: String,
        keywords: [String],
        bodyLines: [(index: Int, trimmed: String)]?
    ) -> FileVectorCache {
        let key = "\(rootPath)/\(file)"
        let hash = Self.fnv1a64(text)

        var enTerms: [String] = []
        var zhTerms: [String] = []
        for kw in keywords {
            if MemoryCrossLingualQuery.containsCJK(kw) {
                zhTerms.append(kw)
            } else {
                enTerms.append(contentsOf: kw.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            }
        }
        // Also extract top body words so English-only files without Chinese keywords get semantic vectors.
        let bodyTokens = MarkdownMemoryFolder.queryTokens(description + " " + String(text.prefix(1200)))
        for token in bodyTokens.prefix(20) {
            if MemoryCrossLingualQuery.containsCJK(token) {
                if !zhTerms.contains(token) { zhTerms.append(token) }
            } else {
                if !enTerms.contains(token) { enTerms.append(token) }
            }
        }

        let enWordVecs = Array(enTerms.prefix(16)).compactMap { wordVectorOnQueue($0, embedding: enWord) }
        let zhWordVecs = Array(zhTerms.prefix(16)).compactMap { wordVectorOnQueue($0, embedding: zhWord) }

        let enSummary = ([description] + enTerms.prefix(12)).filter { !$0.isEmpty }.joined(separator: " ")
        let enSentVec = enSummary.isEmpty ? nil : sentenceVectorOnQueue(enSummary, embedding: enSentence)

        var lineWordEN: [Int: [[Float]]] = [:]
        var lineWordZH: [Int: [[Float]]] = [:]
        if let bodyLines {
            for (idx, trimmed) in bodyLines {
                let tokens = MarkdownMemoryFolder.queryTokens(trimmed)
                var enVecs: [[Float]] = []
                var zhVecs: [[Float]] = []
                for token in tokens.prefix(12) {
                    if MemoryCrossLingualQuery.containsCJK(token) {
                        if let v = wordVectorOnQueue(token, embedding: zhWord) { zhVecs.append(v) }
                    } else {
                        if let v = wordVectorOnQueue(token, embedding: enWord) { enVecs.append(v) }
                    }
                }
                if !enVecs.isEmpty { lineWordEN[idx] = enVecs }
                if !zhVecs.isEmpty { lineWordZH[idx] = zhVecs }
            }
        }

        let entry = FileVectorCache(
            contentHash: hash,
            enKeywordVectors: enWordVecs,
            zhKeywordVectors: zhWordVecs,
            enSentenceVector: enSentVec,
            lineWordVectorsEN: lineWordEN,
            lineWordVectorsZH: lineWordZH,
            lineVectorsPopulated: bodyLines != nil
        )
        cache.withLock { state in
            if state.files.count >= Self.maxCachedFiles {
                state.files.removeAll(keepingCapacity: true)
            }
            state.files[key] = entry
        }
        return entry
    }

    private static func extractBodyLines(from text: String) -> [(index: Int, trimmed: String)] {
        let lines = text.components(separatedBy: "\n")
        var out: [(index: Int, trimmed: String)] = []
        var inFrontmatter = false
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if idx == 0 && trimmed == "---" {
                inFrontmatter = true
                continue
            }
            if inFrontmatter {
                if trimmed == "---" { inFrontmatter = false }
                continue
            }
            guard !trimmed.isEmpty, trimmed != "---" else { continue }
            out.append((idx, trimmed))
        }
        return out
    }

    private func wordVectorOnQueue(_ word: String, embedding: NLEmbedding?) -> [Float]? {
        guard let embedding, !word.isEmpty, let raw = embedding.vector(for: word) else { return nil }
        return Self.normalize(raw)
    }

    private func sentenceVectorOnQueue(_ text: String, embedding: NLEmbedding?) -> [Float]? {
        guard let embedding, !text.isEmpty, let raw = embedding.vector(for: text) else { return nil }
        return Self.normalize(raw)
    }

    private static func normalize(_ raw: [Double]) -> [Float]? {
        guard !raw.isEmpty else { return nil }
        var sumSq: Double = 0
        for v in raw { sumSq += v * v }
        let norm = sqrt(sumSq)
        guard norm > 1e-9 else { return nil }
        return raw.map { Float($0 / norm) }
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum: Float = 0
        for i in 0..<a.count { sum += a[i] * b[i] }
        return sum
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 {
            h = (h ^ UInt64(b)) &* 0x100_0000_01b3
        }
        return h
    }
}
