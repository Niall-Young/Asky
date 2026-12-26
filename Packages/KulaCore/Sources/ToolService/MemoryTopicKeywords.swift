import Foundation

extension MemoryCrossLingualQuery {
    /// Exact concepts for cross-script matches when an embedding or model-supplied tag is missing.
    private static let concepts: [[String]] = [
        ["coffee", "咖啡", "コーヒー", "커피", "kaffee", "café", "cafe"],
        ["oat milk", "燕麦奶", "燕麥奶", "オーツミルク", "귀리 우유", "오트밀크", "hafermilch", "lait d’avoine", "lait d'avoine", "leche de avena", "leite de aveia"],
        ["lactose", "乳糖", "乳糖不耐", "유당", "laktose"],
        ["tea", "喝茶", "お茶", "녹차", "tee", "thé", "té", "chá"],
        ["travel", "旅行", "旅游", "旅遊", "여행", "reise", "voyage", "viaje", "viagem"],
        ["train", "火车", "火車", "高铁", "高鐵", "電車", "기차", "zug", "tren", "trem"],
        ["flight", "航班", "飞机", "飛機", "飛行機", "항공편", "flug", "vol", "vuelo", "voo"],
        ["airport", "机场", "機場", "空港", "공항", "flughafen", "aéroport", "aeropuerto", "aeroporto"],
        ["window", "靠窗", "窓側", "창가", "fenster", "fenêtre", "ventana", "janela"],
        ["hotel", "酒店", "旅館", "ホテル", "호텔", "hôtel"],
        ["project", "项目", "專案", "項目", "プロジェクト", "프로젝트", "projekt", "projet", "proyecto", "projeto"],
        ["code", "代码", "代碼", "程式碼", "コード", "코드", "código"],
        ["development", "开发", "開發", "開発", "개발", "entwicklung", "développement", "desarrollo", "desenvolvimento"],
        ["memory", "记忆", "記憶", "メモリ", "기억", "gedächtnis", "mémoire", "memoria", "memória"],
        ["reply", "回复", "回覆", "返信", "답변", "antwort", "réponse", "respuesta", "resposta"],
        ["concise", "简短", "簡短", "簡潔", "간결", "kurz", "bref", "breve"],
        ["family", "家庭", "家族", "가족", "familie", "famille", "familia", "família"],
        ["cat", "猫咪", "貓咪", "ねこ", "고양이", "katze", "chat", "gato"],
        ["work", "工作", "仕事", "직장", "arbeit", "travail", "trabajo", "trabalho"]
    ]

    static func conceptTerms(in text: String, tokens: [String], expand: Bool) -> [String] {
        let words = Set(tokens)
        return concepts.flatMap { group -> [String] in
            let matches = group.filter { term in
                words.contains(term) || ((term.contains(" ") || term.count >= 4 || term.unicodeScalars.contains { $0.value >= 0x3000 })
                    && text.contains(term))
            }
            guard !matches.isEmpty else { return [] }
            if expand { return group }
            return matches + [group[0], group[1]]
        }
    }

    static func autoBilingualKeywords(content: String, existing: [String]) -> [String] {
        let body = MemoryExtractionSanitizer.unstamped(MemoryLineKindParser.parse(content).body)
        let clean = existing.prefix(24).map { MarkdownMemoryFolder.oneLine($0) }.filter { !$0.isEmpty && $0.count <= 80 }
        let text = ([body] + clean).joined(separator: " ").lowercased()
        let tokens = MarkdownMemoryFolder.queryTokens(text)
        let specific = conceptTerms(in: text, tokens: tokens, expand: false)
        let bridge = expandCrossLingual(raw: text, tokens: tokens)
        var seen = Set<String>()
        let fallback = tokens.filter { !["user", "prefers", "prefer", "likes", "用户", "用戶"].contains($0) && $0.count <= 48 }
        let tags = clean + specific + (specific.isEmpty ? Array(bridge.prefix(3)) : []) + Array(fallback.prefix(4))
        return tags.filter { seen.insert($0.lowercased()).inserted }
    }
}

extension MarkdownMemoryFolder {
    /// Called for both model-assisted tagging and verbatim demotions. Never reserialize the body.
    public static func enrichTopic(_ text: inout String, file: String, content: String, keywords: [String],
                                   type: MemoryType? = nil, description: String? = nil, now: Date) {
        if text.isEmpty { text = "# \(file.dropLast(3))\n\n" }
        if frontmatter(in: text) == nil {
            var lines = ["---"]
            if let type { lines.append("type: " + type.rawValue) }
            let summary = oneLine(description ?? "")
            if !summary.isEmpty { lines.append("description: " + summary) }
            text = lines.joined(separator: "\n") + "\n---\n\n" + text
        }
        let tags = MemoryCrossLingualQuery.autoBilingualKeywords(content: content, existing: keywords)
        refreshFrontmatterUpdatedAt(&text, date: isoDay(now), mergeKeywords: tags)
    }

    public static func registerTopic(_ file: String, description: String?, in index: inout String) {
        guard !index.contains("(\(file))") else { return }
        let summary = oneLine(description ?? "")
        let entry = "- [\(file)](\(file))" + (summary.isEmpty ? "" : " — \(summary)")
        _ = append(entry, under: topicsSection, in: &index)
    }
}
