import Foundation
import Contracts

/// Built-in or user-defined AI Quick Action applied to selected or manually entered text.
public struct AIQuickAction: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var promptTemplate: String
    public var icon: String
    public var keywords: [String]
    public var isBuiltIn: Bool
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        promptTemplate: String,
        icon: String = AIQuickActionCatalog.defaultIcon,
        keywords: [String] = [],
        isBuiltIn: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.promptTemplate = promptTemplate
        self.icon = AIQuickActionCatalog.sanitizedIcon(icon)
        self.keywords = keywords
        self.isBuiltIn = isBuiltIn
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, promptTemplate, icon, keywords, isBuiltIn, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        promptTemplate = try c.decode(String.self, forKey: .promptTemplate)
        let rawIcon = try c.decodeIfPresent(String.self, forKey: .icon) ?? AIQuickActionCatalog.defaultIcon
        icon = AIQuickActionCatalog.sanitizedIcon(rawIcon)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

/// Catalog, search filter (keyword + Pinyin), validation, and prompt assembly for AI Quick Actions.
public enum AIQuickActionCatalog {
    public static let textPlaceholder = "{{text}}"
    public static let defaultIcon = "sparkles"

    /// Curated MingCute icon keys safe to render in App UI without missing-asset crashes.
    public static let supportedIcons: [(symbol: String, title: String)] = [
        ("sparkles", "星芒"),
        ("globe", "翻译"),
        ("pencil", "编辑"),
        ("checklist", "校对"),
        ("text.document", "文档"),
        ("info.circle", "说明"),
        ("brain", "思考"),
        ("text.bubble", "对话"),
        ("star", "星标"),
        ("tool", "工具"),
    ]

    public static let supportedIconSymbols: Set<String> = Set(supportedIcons.map(\.symbol))

    public static func sanitizedIcon(_ raw: String) -> String {
        supportedIconSymbols.contains(raw) ? raw : defaultIcon
    }

    public static let builtIn: [AIQuickAction] = [
        AIQuickAction(
            id: "builtin.translate",
            title: "翻译",
            subtitle: "中英互译或将外文自然译为简体中文",
            promptTemplate: "请将以下文本准确、自然地翻译：若原文主要是中文，则翻译为地道英文；若原文主要是其他语言，则翻译为流畅的简体中文。保留原有段落结构和专有名词，仅直接输出翻译结果：\n\n{{text}}",
            icon: "globe",
            keywords: ["translate", "fanyi", "fy", "en", "zh", "中译英", "英译中"],
            isBuiltIn: true
        ),
        AIQuickAction(
            id: "builtin.polish",
            title: "润色改写",
            subtitle: "优化措辞与句式，使表达更清晰自然",
            promptTemplate: "请在不改变原意的前提下润色并改写以下文本，使其更清晰、流畅、自然得体，保持与原文相同的语言。仅直接输出润色后的文本：\n\n{{text}}",
            icon: "sparkles",
            keywords: ["polish", "rewrite", "runse", "gaixie", "优化", "润色", "改写"],
            isBuiltIn: true
        ),
        AIQuickAction(
            id: "builtin.grammar",
            title: "语法纠错",
            subtitle: "修正拼写、语法、标点与语病错误",
            promptTemplate: "请修正以下文本中的拼写、语法、标点符号和语病错误，尽量保留原有语气、格式与语言。仅直接输出修正后的文本：\n\n{{text}}",
            icon: "checklist",
            keywords: ["grammar", "fix", "proofread", "jiucuo", "yufa", "校对", "纠错"],
            isBuiltIn: true
        ),
        AIQuickAction(
            id: "builtin.summarize",
            title: "精简总结",
            subtitle: "提炼核心要点，输出简明摘要",
            promptTemplate: "请提炼以下文本的核心观点，输出精简清晰的摘要或要点（保持与原文相同的语言）。仅直接输出总结内容：\n\n{{text}}",
            icon: "text.document",
            keywords: ["summarize", "summary", "tldr", "zongjie", "zhaiyao", "总结", "摘要", "精简"],
            isBuiltIn: true
        ),
        AIQuickAction(
            id: "builtin.explain",
            title: "解释说明",
            subtitle: "用通俗语言解释含义、术语或逻辑",
            promptTemplate: "请用通俗易懂的语言解释以下内容的核心含义、关键术语或上下文逻辑（默认使用中文回答；如原文为外文，可附带关键术语原文）。直接输出解释内容：\n\n{{text}}",
            icon: "info.circle",
            keywords: ["explain", "meaning", "jieshi", "shuoming", "解释", "说明", "含义"],
            isBuiltIn: true
        ),
    ]

    public static func allActions(
        customActions: [AIQuickAction],
        disabledBuiltInIDs: Set<String> = []
    ) -> [AIQuickAction] {
        let builtIns = builtIn.map { action -> AIQuickAction in
            var copy = action
            copy.isEnabled = !disabledBuiltInIDs.contains(action.id)
            return copy
        }
        let customs = customActions.map { action -> AIQuickAction in
            var copy = action
            copy.isBuiltIn = false
            copy.icon = sanitizedIcon(action.icon)
            return copy
        }
        return builtIns + customs
    }

    public static func enabledActions(
        customActions: [AIQuickAction],
        disabledBuiltInIDs: Set<String> = []
    ) -> [AIQuickAction] {
        allActions(customActions: customActions, disabledBuiltInIDs: disabledBuiltInIDs).filter(\.isEnabled)
    }

    /// Filter actions by title, subtitle, keywords, and Chinese Pinyin (supports multi-token queries).
    public static func filter(_ actions: [AIQuickAction], query: String) -> [AIQuickAction] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return actions }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return actions }

        let ranked: [(rank: Int, order: Int, action: AIQuickAction)] = actions.enumerated().compactMap { index, action in
            var worstRank = 0
            for token in tokens {
                guard let tokenRank = matchRank(token: token, action: action) else { return nil }
                worstRank = max(worstRank, tokenRank)
            }
            return (worstRank, index, action)
        }
        return ranked.sorted { lhs, rhs in
            lhs.rank != rhs.rank ? lhs.rank < rhs.rank : lhs.order < rhs.order
        }.map(\.action)
    }

    private static func matchRank(token: String, action: AIQuickAction) -> Int? {
        let lower = token.lowercased()
        if action.title.caseInsensitiveCompare(token) == .orderedSame
            || action.keywords.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
            return 0
        }
        if action.title.lowercased().hasPrefix(lower)
            || action.keywords.contains(where: { $0.lowercased().hasPrefix(lower) }) {
            return 1
        }
        if action.title.localizedCaseInsensitiveContains(token)
            || action.keywords.contains(where: { $0.localizedCaseInsensitiveContains(token) }) {
            return 2
        }
        if PinyinMatcher.matches(token, in: action.title)
            || action.keywords.contains(where: { PinyinMatcher.matches(token, in: $0) }) {
            return 3
        }
        if action.subtitle.localizedCaseInsensitiveContains(token)
            || PinyinMatcher.matches(token, in: action.subtitle) {
            return 4
        }
        return nil
    }

    /// Builds system and user prompts for direct text processing via `NativeModelClient`.
    public static func buildMessages(action: AIQuickAction, selectedText: String) -> (system: String, user: String) {
        let system = "You are Asky's inline text assistant. Execute the user's text action accurately and concisely. Output the final result directly without unnecessary preamble, filler, or wrapping quotes unless explicitly requested."
        let template = action.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let user: String
        if template.isEmpty {
            user = selectedText
        } else if template.contains(textPlaceholder) {
            user = template.replacingOccurrences(of: textPlaceholder, with: selectedText)
        } else {
            user = "\(template)\n\n---\n\n\(selectedText)"
        }
        return (system, user)
    }

    /// Builds a self-contained handoff prompt when the user continues in the full Asky AI Chat window.
    public static func buildConversationHandoffPrompt(
        action: AIQuickAction,
        selectedText: String,
        resultText: String
    ) -> String {
        let trimmedOriginal = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedResult = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [String] = []
        sections.append("请基于以下快捷处理结果继续协助我（动作：\(action.title)）：")
        if !trimmedOriginal.isEmpty {
            sections.append("【原文】\n\(trimmedOriginal)")
        }
        if !trimmedResult.isEmpty {
            sections.append("【当前结果】\n\(trimmedResult)")
        }
        sections.append("请简短确认已理解上下文，并等待或提供下一步可改进方向。")
        return sections.joined(separator: "\n\n")
    }

    /// Parses comma- or space-separated keyword strings into deduplicated tokens.
    public static func parseKeywords(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n\t ")
        var seen = Set<String>()
        var result: [String] = []
        for piece in raw.components(separatedBy: separators) {
            let token = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            let key = token.lowercased()
            if seen.insert(key).inserted {
                result.append(token)
            }
        }
        return result
    }

    public static func formatKeywords(_ keywords: [String]) -> String {
        keywords.joined(separator: ", ")
    }

    /// Validates user-entered fields for custom quick actions. Returns `nil` when valid.
    public static func validateCustomAction(title: String, promptTemplate: String) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请输入动作名称"
        }
        if promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请输入提示词模板"
        }
        return nil
    }
}
