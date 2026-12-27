import Foundation
import Contracts

public enum MemoryEntryKind: String, CaseIterable, Codable, Sendable {
    case rule = "Rule", prefers = "Prefers", decided = "Decided", lesson = "Lesson", fact = "Fact"

    public var canonicalPrefix: String { rawValue + ": " }
    public var isProtectedFromAutoEviction: Bool { self == .rule || self == .prefers || self == .decided }

    public func localizedTitle(language: String? = nil) -> String {
        switch self {
        case .rule: CoreLocalization.text("memory.kind.rule", language: language)
        case .prefers: CoreLocalization.text("memory.kind.prefers", language: language)
        case .decided: CoreLocalization.text("memory.kind.decided", language: language)
        case .lesson: CoreLocalization.text("memory.kind.lesson", language: language)
        case .fact: CoreLocalization.text("memory.kind.fact", language: language)
        }
    }
}

public struct ParsedMemoryBullet: Equatable, Sendable {
    public var day: String? = nil
    public let kind: MemoryEntryKind
    public let hasExplicitTag: Bool
    public let body: String
    public var canonicalLine: String { kind.canonicalPrefix + body }
    public var isProtected: Bool { kind.isProtectedFromAutoEviction }
}

public enum MemoryLineKindParser {
    private static let aliases: [String: MemoryEntryKind] = {
        let names: [MemoryEntryKind: String] = [
            .rule: "规则 規則 ルール 규칙 Regel Règle Regla Regra",
            .prefers: "偏好 好み 선호 Preference Präferenz Préférence Preferencia Preferência",
            .decided: "决定 決定 决策 決策 결정 Decision Entscheidung Décision Decisión Decisão",
            .lesson: "经验 經驗 教训 教訓 교훈 Lektion Leçon Lección Lição",
            .fact: "事实 事實 事実 사실 Fakt Tatsache Fait Dato Hecho Fato"
        ]
        var result = [String: MemoryEntryKind]()
        for (kind, aliases) in names {
            result[kind.rawValue.lowercased()] = kind
            for alias in aliases.split(separator: " ") { result[alias.lowercased()] = kind }
        }
        return result
    }()

    private static let patterns: [(MemoryEntryKind, NSRegularExpression)] = {
        let expressions: [(MemoryEntryKind, String)] = [
            (.rule, #"必须|严禁|禁止|一律|永远不要|绝不|千万别|以后都|每次都|务必|必須|嚴禁|永遠不要|絕不|千萬別|以後都|務必|必ず|絶対に|常に|今後は|(?:絶対|今後).*しないで|반드시|절대|금지|항상|앞으로는|무조건|\b(?:always|never|must|strictly|do not ever|don['’]t ever|from now on|under no circumstances|immer|niemals|auf keinen fall|stets|ab jetzt|unter keinen umständen|toujours|jamais|strictement|dorénavant|impérativement|siempre|nunca|jamás|estrictamente|a partir de ahora|sempre|estritamente|daqui para frente)\b"#),
            (.prefers, #"喜欢|喜歡|偏好|倾向于|傾向於|更爱|更愛|好み|好き|を好む|선호|좋아|\b(?:prefers?|likes?|bevorzuge?n?|bevorzugt|lieber|préfère|préfère[ns]t|prefiero|prefiere|prefiro|prefere|gosto de)\b"#),
            (.decided, #"决定|決定|拍板|敲定|決めた|결정|\b(?:decided|agreed|beschlossen|entschieden|décidé|decidí|decidi|decidiu)\b"#),
            (.lesson, #"教训|教訓|踩坑|经验|經驗|교훈|\b(?:lesson|learned|learnt|gelernt|leçon|lección|lição)\b"#)
        ]
        return expressions.map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: .caseInsensitive)) }
    }()

    public static func parse(_ rawLine: String) -> ParsedMemoryBullet {
        var text = MarkdownMemoryFolder.oneLine(rawLine)
        var day: String?
        if let prefix = text.range(of: #"^(?:\[\d{4}-\d\d-\d\d\]|\d{4}-\d\d-\d\d)\s+"#, options: .regularExpression) {
            day = text[prefix].trimmingCharacters(in: CharacterSet(charactersIn: "[] \t"))
            text.removeSubrange(prefix)
        }
        if let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }),
           let kind = aliases[text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] {
            return .init(day: day, kind: kind, hasExplicitTag: true,
                         body: text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        let range = NSRange(text.startIndex..., in: text)
        let kind = patterns.first { $0.1.firstMatch(in: text, range: range) != nil }?.0 ?? .fact
        return .init(day: day, kind: kind, hasExplicitTag: false, body: text)
    }

    public static func normalizeForStorage(_ rawLine: String, defaultSection: String? = nil) -> String {
        let parsed = parse(rawLine)
        if !parsed.hasExplicitTag && parsed.kind == .fact && ["preferences", "偏好"].contains(defaultSection?.lowercased() ?? "") {
            return MemoryEntryKind.prefers.canonicalPrefix + parsed.body
        }
        return parsed.canonicalLine
    }
}
