import Foundation

extension MemoryCrossLingualQuery {
    /// Exact concepts for cross-script matches when a system embedding is missing.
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

    static func conceptTerms(in text: String, tokens: [String]) -> [String] {
        let words = Set(tokens)
        return concepts.flatMap { group -> [String] in
            let matches = group.filter { term in
                words.contains(term) || ((term.contains(" ") || term.count >= 4 || term.unicodeScalars.contains { $0.value >= 0x3000 })
                    && text.contains(term))
            }
            guard !matches.isEmpty else { return [] }
            return group
        }
    }
}
