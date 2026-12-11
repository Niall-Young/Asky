import Foundation

/// A built-in or user-defined AI Quick Action operating on selected or manually entered text.
public struct QuickActionDefinition: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var promptTemplate: String
    public var sfSymbol: String
    public var keywords: [String]
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        promptTemplate: String,
        sfSymbol: String = "sparkles",
        keywords: [String] = [],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.title = title
        self.promptTemplate = promptTemplate
        self.sfSymbol = sfSymbol
        self.keywords = keywords
        self.isBuiltIn = isBuiltIn
    }
}

/// Curated SF Symbols offered in Settings when creating or editing custom AI Quick Actions.
public enum QuickActionIconCatalog {
    public static let curatedSymbols: [String] = [
        "sparkles",
        "globe",
        "wand.and.stars",
        "checkmark.bubble",
        "text.alignleft",
        "lightbulb",
        "arrow.triangle.2.circlepath",
        "doc.text",
        "envelope",
        "chevron.left.forwardslash.chevron.right",
        "list.bullet",
        "quote.bubble",
    ]
}

/// Built-in AI Quick Actions catalog, resolution, and keyword/Pinyin search filtering.
public enum QuickActionCatalog {
    public static let selectionPlaceholder = "{{selection}}"

    public static let translateID = "builtin.translate"
    public static let polishID = "builtin.polish"
    public static let fixGrammarID = "builtin.fix_grammar"
    public static let summarizeID = "builtin.summarize"
    public static let explainID = "builtin.explain"

    public static let builtIn: [QuickActionDefinition] = [
        QuickActionDefinition(
            id: translateID,
            title: "翻译",
            promptTemplate: "如果以下文本主要是中文，请将其翻译为自然地道的英文；如果是其他语言，请将其翻译为流畅准确的简体中文。只输出译文结果，不要添加解释或引号。\n\n{{selection}}",
            sfSymbol: "globe",
            keywords: ["translate", "translation", "en", "zh", "fanyi", "fy", "中英互译", "译文"],
            isBuiltIn: true
        ),
        QuickActionDefinition(
            id: polishID,
            title: "润色改写",
            promptTemplate: "请润色并改写以下文本，使其表达更清晰、自然、专业，同时保持原意和原有语言不变。只输出改写后的文本，不要添加额外说明。\n\n{{selection}}",
            sfSymbol: "wand.and.stars",
            keywords: ["polish", "rewrite", "improve", "refine", "runse", "gaixie", "rs", "gx", "优化表达"],
            isBuiltIn: true
        ),
        QuickActionDefinition(
            id: fixGrammarID,
            title: "语法纠错",
            promptTemplate: "请检查并修正以下文本中的拼写、语法、用词与标点错误，尽量保留作者原有的表达风格、语气与格式。只输出修正后的文本。\n\n{{selection}}",
            sfSymbol: "checkmark.bubble",
            keywords: ["grammar", "fix", "proofread", "spell", "yufa", "jiucuo", "jc", "拼写检查", "校对"],
            isBuiltIn: true
        ),
        QuickActionDefinition(
            id: summarizeID,
            title: "精简总结",
            promptTemplate: "请用与原文相同的语言对以下文本进行精简总结，提炼核心要点与关键结论，保持简洁清晰。\n\n{{selection}}",
            sfSymbol: "text.alignleft",
            keywords: ["summarize", "summary", "tldr", "zongjie", "jingjian", "zj", "摘要", "要点"],
            isBuiltIn: true
        ),
        QuickActionDefinition(
            id: explainID,
            title: "解释说明",
            promptTemplate: "请用通俗清晰的方式解释以下内容的核心含义、背景或关键概念，使用与原文一致的语言（若为代码或英文术语，优先用简体中文解释）。\n\n{{selection}}",
            sfSymbol: "lightbulb",
            keywords: ["explain", "meaning", "what", "jieshi", "shuoming", "js", "解读", "原理"],
            isBuiltIn: true
        ),
    ]

    /// Combines enabled built-in actions with normalized custom actions (built-in first, then user custom actions).
    public static func resolveActions(
        disabledBuiltInIDs: Set<String> = [],
        customActions: [QuickActionDefinition] = []
    ) -> [QuickActionDefinition] {
        let enabledBuiltIn = builtIn.filter { !disabledBuiltInIDs.contains($0.id) }
        let normalizedCustom = customActions.compactMap { action -> QuickActionDefinition? in
            let title = action.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = action.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !prompt.isEmpty else { return nil }
            var copy = action
            copy.title = title
            copy.promptTemplate = prompt
            copy.sfSymbol = action.sfSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "sparkles" : action.sfSymbol
            copy.keywords = action.keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            copy.isBuiltIn = false
            return copy
        }
        return enabledBuiltIn + normalizedCustom
    }

    /// Parses comma/semicolon/whitespace separated keyword input into deduplicated tokens.
    public static func parseKeywords(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;；\n\t ")
        var seen: Set<String> = []
        var result: [String] = []
        for piece in raw.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Filters and ranks actions by title, keywords, and Chinese Pinyin matching.
    public static func filter(
        _ actions: [QuickActionDefinition],
        query: String,
        localize: (String) -> String = { $0 }
    ) -> [QuickActionDefinition] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return actions }

        var ranked: [(rank: Int, score: Double, order: Int, action: QuickActionDefinition)] = []
        for (index, action) in actions.enumerated() {
            let localizedTitle = localize(action.title)
            if let match = matchRank(term: term, rawTitle: action.title, localizedTitle: localizedTitle, keywords: action.keywords) {
                ranked.append((match.rank, match.score, index, action))
            }
        }
        return ranked.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }.map(\.action)
    }

    private static func matchRank(
        term: String,
        rawTitle: String,
        localizedTitle: String,
        keywords: [String]
    ) -> (rank: Int, score: Double)? {
        if localizedTitle.caseInsensitiveCompare(term) == .orderedSame
            || rawTitle.caseInsensitiveCompare(term) == .orderedSame {
            return (0, 1.0)
        }
        if keywords.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
            return (1, 1.0)
        }
        if localizedTitle.localizedStandardContains(term) || rawTitle.localizedStandardContains(term) {
            return (2, 1.0)
        }
        let titlePinyin = [PinyinMatcher.score(term, in: localizedTitle), PinyinMatcher.score(term, in: rawTitle)]
            .compactMap { $0 }
            .max()
        if let titlePinyin {
            return (3, titlePinyin)
        }
        if keywords.contains(where: { $0.localizedStandardContains(term) }) {
            return (4, 1.0)
        }
        if let keywordPinyin = keywords.compactMap({ PinyinMatcher.score(term, in: $0) }).max() {
            return (5, keywordPinyin)
        }
        return nil
    }
}

/// Builds system/user prompts for Quick Actions and AI chat handoff.
public enum QuickActionPromptBuilder {
    public struct PromptPair: Equatable, Sendable {
        public let systemPrompt: String
        public let userPrompt: String

        public init(systemPrompt: String, userPrompt: String) {
            self.systemPrompt = systemPrompt
            self.userPrompt = userPrompt
        }
    }

    public static let defaultSystemPrompt = """
    You are Asky's inline AI Quick Action assistant. Follow the user's requested transformation carefully and return clean, directly usable text without unnecessary conversational filler unless explanation is requested. Preserve original formatting and line breaks where appropriate.
    """

    public static func build(for action: QuickActionDefinition, selectionText: String) -> PromptPair {
        let trimmedSelection = selectionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let template = action.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt: String
        if template.contains(QuickActionCatalog.selectionPlaceholder) {
            userPrompt = template.replacingOccurrences(of: QuickActionCatalog.selectionPlaceholder, with: trimmedSelection)
        } else {
            userPrompt = "\(template)\n\n\(trimmedSelection)"
        }
        return PromptPair(systemPrompt: defaultSystemPrompt, userPrompt: userPrompt)
    }

    public static func buildAdHoc(instruction: String, selectionText: String) -> PromptPair {
        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSelection = selectionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt = trimmedSelection.isEmpty
            ? trimmedInstruction
            : "\(trimmedInstruction)\n\n\(trimmedSelection)"
        return PromptPair(systemPrompt: defaultSystemPrompt, userPrompt: userPrompt)
    }

    /// Formats a clean context handoff prompt when the user continues a Quick Action result in Asky AI chat.
    public static func continueInChatPrompt(actionTitle: String, selectionText: String, resultText: String) -> String {
        let source = selectionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [String] = []
        if !source.isEmpty {
            sections.append("原始选区文本：\n\(source)")
        }
        if !result.isEmpty {
            sections.append("已执行「\(actionTitle)」的结果：\n\(result)")
        } else {
            sections.append("请帮我执行「\(actionTitle)」")
        }
        sections.append("请基于以上内容，准备回答我的进一步追问或修改需求。")
        return sections.joined(separator: "\n\n")
    }
}

/// Editability of the focused target captured before opening the AI Quick Actions panel.
public enum QuickActionTargetEditability: Equatable, Sendable {
    case editable
    case readOnly
    case unknown

    public var allowsPasteBack: Bool {
        self != .readOnly
    }
}

/// Primary result action triggered by pressing Return on a completed Quick Action.
public enum QuickActionPrimaryOperation: Equatable, Sendable {
    case replaceSelection
    case copyResult
}

/// Explicit state machine for a Quick Action session.
public enum QuickActionSessionState: Equatable, Sendable {
    case selectingAction
    case streaming(actionTitle: String, output: String)
    case completed(actionTitle: String, output: String)
    case cancelled(actionTitle: String, partialOutput: String)
    case failed(actionTitle: String, message: String, partialOutput: String)

    public var isSelecting: Bool {
        if case .selectingAction = self { return true }
        return false
    }

    public var isStreaming: Bool {
        if case .streaming = self { return true }
        return false
    }

    public var activeActionTitle: String? {
        switch self {
        case .selectingAction: nil
        case .streaming(let title, _), .completed(let title, _), .cancelled(let title, _), .failed(let title, _, _): title
        }
    }

    public var outputText: String {
        switch self {
        case .selectingAction: ""
        case .streaming(_, let output), .completed(_, let output): output
        case .cancelled(_, let partial), .failed(_, _, let partial): partial
        }
    }

    public var hasUsableOutput: Bool {
        !outputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var errorMessage: String? {
        if case .failed(_, let message, _) = self { return message }
        return nil
    }
}

/// Pure helpers governing Quick Action target behavior and safe payload construction.
public enum QuickActionSessionLogic {
    /// Editable targets with captured focus default to replacing the selection; read-only targets (e.g. web/PDF)
    /// or manual-input sessions without a target default to copying the result.
    public static func primaryOperation(
        editability: QuickActionTargetEditability,
        hasTargetAppOrEditor: Bool,
        isManualInputOnly: Bool
    ) -> QuickActionPrimaryOperation {
        guard hasTargetAppOrEditor, !isManualInputOnly, editability.allowsPasteBack else {
            return .copyResult
        }
        return .replaceSelection
    }

    /// Combines the original selected text with the generated result so "Insert Below" can be applied via
    /// one atomic paste without synthesizing a Return key (which could accidentally send chat messages).
    public static func insertBelowPayload(originalSelection: String, generatedText: String) -> String {
        guard !originalSelection.isEmpty else { return generatedText }
        guard !generatedText.isEmpty else { return originalSelection }
        if originalSelection.hasSuffix("\n") {
            return originalSelection + generatedText
        }
        return originalSelection + "\n" + generatedText
    }
}
