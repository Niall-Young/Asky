import Foundation
import NaturalLanguage
import Contracts

/// Lexical coverage diagnostics and ranking for hosted search tool results.
/// This is not semantic verification: callers still have to read and assess sources.
struct WebSearchQuality {
    let query: String
    let terms: [String]
    let domains: [String]
    let excludedDomains: [String]
    let subjects: [String]
    private let termRegexes: [String: [NSRegularExpression]]
    private let calendarTerms: Set<String>
    private let comparison: Bool
    private let wantsLLMsTxt: Bool

    init(query: String) {
        self.query = query
        comparison = query.range(of: #"(?i)\b(?:vs|versus|compare|comparison|OR)\b|对比|比较"#, options: .regularExpression) != nil
        wantsLLMsTxt = query.lowercased().contains("llms")
        excludedDomains = Self.matches(#"(?i)(?:^|\s)-site:([a-z0-9.-]+)"#, query).map { $0.lowercased() }
        var withoutSites = query.replacingOccurrences(of: #"(?i)(?:^|\s)-site:[a-z0-9.-]+"#, with: " ", options: .regularExpression)
        domains = Self.matches(#"(?i)(?:^|\s)site:([a-z0-9.-]+)"#, withoutSites).map { $0.lowercased() }
        withoutSites = withoutSites.replacingOccurrences(of: #"(?i)(?:^|\s)site:[a-z0-9.-]+"#, with: " ", options: .regularExpression)
        withoutSites = withoutSites
            .replacingOccurrences(of: #"(?i)\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(?:january|february|march|april|may|june|july|august|september|october|november|december)\s+\d{1,2}\b"#, with: " ", options: .regularExpression)
        calendarTerms = Set(Self.matches(#"((?:19|20)\d{2})年"#, withoutSites)
            + Self.matches(#"(\d{1,2})月"#, withoutSites) + Self.matches(#"(\d{1,2})日"#, withoutSites))
        // Tokenize each script separately: automatic language detection can split 谷歌 into 谷/歌.
        // Keep dotted/hyphenated model identifiers intact (K3.1, SWE-bench, gemini-4-carbon).
        var words: [String] = []
        for span in Self.matches(#"([a-zA-Z0-9]+(?:[.\-+][a-zA-Z0-9]+)*|[\p{Han}]+|[\p{L}\p{N}]+)"#, withoutSites) {
            if span.range(of: #"\p{Han}"#, options: .regularExpression) == nil {
                words.append(span.lowercased())
            } else {
                let tokenizer = NLTokenizer(unit: .word)
                tokenizer.setLanguage(.simplifiedChinese)
                tokenizer.string = span
                tokenizer.enumerateTokens(in: span.startIndex..<span.endIndex) { range, _ in
                    words.append(String(span[range]))
                    return true
                }
            }
        }
        var seen = Set<String>()
        terms = words.filter { !Self.queryWords.contains($0) && seen.insert($0).inserted }
        let dates = calendarTerms
        subjects = terms.filter { Self.facet($0) == nil && !Self.isDate($0) && !dates.contains($0) && !Self.isMeasurement($0) }
        var compiled: [String: [NSRegularExpression]] = [:]
        for term in terms {
            compiled[term] = (Self.facet(term) ?? [term]).compactMap(Self.compileRegex)
        }
        termRegexes = compiled
    }

    func matchedTerms(in results: [JSONValue]) -> [String] {
        let texts = results.map(Self.searchable)
        return terms.filter { term in
            let regexes = termRegexes[term] ?? []
            return texts.contains { text in
                let range = NSRange(location: 0, length: (text as NSString).length)
                return regexes.contains { $0.firstMatch(in: text, range: range) != nil }
            }
        }
    }

    func relevant(_ result: JSONValue) -> Bool { rejectionReason(result) == nil }

    func rejectionReason(_ result: JSONValue) -> String? {
        if !excludedDomains.isEmpty,
           let value = result["url"]?.stringValue,
           let host = URL(string: value)?.host?.lowercased(),
           excludedDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return "excluded_site"
        }
        if !domains.isEmpty {
            guard let value = result["url"]?.stringValue, let host = URL(string: value)?.host?.lowercased(),
                  domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return "outside_site_scope" }
        }
        if let link = result["url"]?.stringValue, let url = URL(string: link) {
            let path = "/" + url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let wantsLogin = query.range(of: #"(?i)login|sign.?in|登录|登陆"#, options: .regularExpression) != nil
            if !wantsLogin && ["/login", "/signin", "/ssb/signin", "/client"].contains(path) { return "navigation_page" }
        }
        let matched = matchedTerms(in: [result])
        // Brand AND model/version must occur in the same source. A collection of portal pages is not evidence.
        let subjectMatches = subjects.filter { matched.contains($0) }.count
        let minimum = comparison ? max(1, Int(ceil(Double(subjects.count) * 0.6))) : subjects.count
        if subjectMatches < minimum { return "missing_subject_terms" }
        // A single ambiguous brand plus an explicit model context needs that context.
        let contexts = terms.filter { Self.facet($0)?.first == "model" }
        if subjects.count == 1 && subjects[0].allSatisfy({ $0.isLetter }) && !contexts.isEmpty && !contexts.contains(where: { matched.contains($0) }) {
            return "missing_context"
        }
        if subjects.isEmpty && !terms.isEmpty && matched.isEmpty { return "no_keyword_overlap" }
        return nil
    }

    /// Positive tier penalty applied during ranking to demote content farms, JS-challenge shells, and llms.txt dumps.
    func rankPenalty(for result: JSONValue) -> Int {
        var penalty = 0
        if let rawURL = result["url"]?.stringValue, let url = URL(string: rawURL) {
            let host = (url.host ?? "").lowercased()
            let targeted = !domains.isEmpty && domains.contains(where: { host == $0 || host.hasSuffix("." + $0) })
            if !targeted && Self.defaultDemoteHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                penalty += 2
            }
            let path = url.path.lowercased()
            if !wantsLLMsTxt && !targeted && (path.hasSuffix("/llms.txt") || path.hasSuffix("/llms-full.txt") || path.hasSuffix("/llms-small.txt")) {
                penalty += 2
            }
        }
        if Self.isShellText(result["title"]?.stringValue ?? "") {
            penalty += 3
        } else if Self.isShellText(result["snippet"]?.stringValue ?? "") {
            penalty += 1
        }
        return penalty
    }

    /// Canonicalizes URLs across providers so tracking parameters, http/https, and www. do not create duplicate hits.
    static func normalizedDedupURL(_ rawURL: String) -> String {
        guard var components = URLComponents(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              var host = components.host?.lowercased() else {
            return rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        components.scheme = "https"
        components.host = host
        components.fragment = nil
        if components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        if let items = components.queryItems {
            let filtered = items.filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !trackingQueryParams.contains(name)
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        return components.string ?? rawURL
    }

    static func isShellText(_ text: String) -> Bool {
        let norm = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!… "))
        return !norm.isEmpty && shellTexts.contains(norm)
    }

    private static let defaultDemoteHosts: [String] = [
        "csdn.net", "jb51.net", "codenong.com", "iter01.com",
        "programmersought.com", "codeleading.com", "developpaper.com", "twblogs.net"
    ]

    private static let trackingQueryParams: Set<String> = [
        "fbclid", "gclid", "mc_cid", "mc_eid", "ref", "spm", "from"
    ]

    private static let shellTexts: Set<String> = [
        "loading", "loading please wait", "please wait", "just a moment", "one moment please",
        "redirecting", "attention required cloudflare", "checking your browser before accessing",
        "checking if the site connection is secure",
        "verifying you are human this may take a few seconds",
        "enable javascript and cookies to continue", "javascript is required",
        "请稍候", "加载中", "正在加载"
    ]

    private static func facet(_ term: String) -> [String]? {
        facets.first { $0.contains(term) }
    }

    private static func compileRegex(_ term: String) -> NSRegularExpression? {
        // Latin terms need word boundaries (e.g. Go must not match Google); CJK words can be adjacent.
        let latin = term.unicodeScalars.allSatisfy { $0.isASCII }
        let escaped = NSRegularExpression.escapedPattern(for: term)
            .replacingOccurrences(of: "-", with: #"[\s_-]+"#)
        let pattern = latin ? "(?<![a-z0-9])" + escaped + "(?![a-z0-9])" : escaped
        return try? NSRegularExpression(pattern: pattern)
    }

    private static func isMeasurement(_ term: String) -> Bool {
        term.range(of: #"^\d+(?:\.\d+)?(?:k|m|b|gb|mb|tokens)$"#, options: .regularExpression) != nil
    }

    private static func isDate(_ term: String) -> Bool {
        dateWords.contains(term) || term.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil
            || ["年", "月", "日"].contains(term)
    }

    // Generic intent equivalents affect coverage/ranking; they are never substituted for product identities.
    private static let facets: [[String]] = [
        ["review", "reviews", "评测", "评价", "口碑", "实测"],
        ["benchmark", "benchmarks", "跑分", "基准", "基准测试"],
        ["company", "公司", "企业", "corporation", "business"],
        ["model", "models", "模型", "llm", "ai", "人工智能"],
        ["developer", "developers", "开发者"],
        ["coding", "编程", "code"],
        ["release", "released", "发布"],
        ["swe-bench", "swe bench"]
    ]

    private static func searchable(_ value: JSONValue) -> String {
        ["title", "snippet", "url"].compactMap { value[$0]?.stringValue }.joined(separator: " ").lowercased()
    }

    private static func matches(_ pattern: String, _ value: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = value as NSString
        return regex.matches(in: value, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range(at: 1)) }
    }

    // Query instructions are not subject identities. No product/vendor/model names belong here.
    private static let queryWords: Set<String> = [
        "a", "an", "the", "is", "are", "was", "were", "of", "for", "to", "in", "on", "at", "and", "or", "with", "by", "from",
        "what", "which", "how", "when", "why", "does", "do", "can", "please", "search", "find", "about", "vs", "versus",
        "introducing", "new", "latest", "comparison", "compare",
        "photo", "photos", "picture", "pictures", "portrait", "image", "images", "照片", "图片", "人像",
        "区别", "特点", "特色", "看点", "差异", "difference", "differences", "features",
        "official", "documentation", "blog", "context", "window", "id",
        "的", "了", "是", "吗", "什么", "怎么", "如何", "为什么", "请", "帮", "我", "查", "搜索", "查询", "介绍", "最新", "新", "一", "代", "新一代", "开放", "旗舰", "对比", "比较", "官方", "文档"
    ]
    private static let dateWords: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
}
