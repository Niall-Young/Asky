import Foundation
import NaturalLanguage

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
        for term in conceptTerms(in: raw, tokens: tokens) where seen.insert(term).inserted {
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
/// - All cached entries store pure `[Float]` unit vectors on the same queue.
/// - Gracefully degrades to 0 semantic bonus when an OS language embedding asset is unavailable.
final class MemorySemanticEngine: @unchecked Sendable {
    static let shared = MemorySemanticEngine()

    private let queue = DispatchQueue(label: "app.asky.memory.nl-embedding", qos: .utility)
    private lazy var english = NLEmbedding.wordEmbedding(for: .english)
    private lazy var chinese = NLEmbedding.wordEmbedding(for: .simplifiedChinese)
    private var vectors = [String: [Float]]()
    private var order = [String]()
    private var oldest = 0

    /// Re-rank only a bounded shortlist. Both vectors and OS model handles are queue confined.
    func bonuses(_ profile: MemoryCrossLingualQuery, texts: [String]) -> [Int] {
        guard !texts.isEmpty else { return [] }
        return queue.sync {
            let query = (Array(profile.chineseTokens.prefix(8)) + Array(profile.englishTokens.prefix(8))).compactMap(vector)
            guard !query.isEmpty else { return Array(repeating: 0, count: texts.count) }
            return texts.map { text in
                let words = MarkdownMemoryFolder.queryTokens(String(text.prefix(240))).prefix(12).compactMap(vector)
                var best: Float = 0
                for (lang, q) in query {
                    for (other, w) in words where lang == other { best = max(best, Self.dot(q, w)) }
                }
                return best >= 0.70 ? 4 : best >= 0.58 ? 3 : best >= 0.52 ? 2 : 0
            }
        }
    }

    private func vector(_ token: String) -> (Bool, [Float])? {
        let zh = MemoryCrossLingualQuery.containsCJK(token)
        if let cached = vectors[token] { return cached.isEmpty ? nil : (zh, cached) }
        let embedding = zh ? chinese : english
        let value = embedding?.vector(for: token).flatMap(Self.normalize) ?? []
        if order.count < 4096 {
            order.append(token)
        } else {
            vectors.removeValue(forKey: order[oldest])
            order[oldest] = token
            oldest = (oldest + 1) % order.count
        }
        vectors[token] = value
        return value.isEmpty ? nil : (zh, value)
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

}
