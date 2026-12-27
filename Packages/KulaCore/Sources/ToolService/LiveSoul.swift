import Contracts
import Foundation

extension MarkdownMemoryFolder {
    public static let soulLanguages = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "pt"]
    public static let soulSections = ["Communication Style", "Principles", soulCustomSection]

    public static func defaultSoulTemplate(style: String = "friendly", customInstructions: String? = nil,
                                           language: String? = nil) -> String {
        let friendly: String, rigorous: String, principle: String
        switch CoreLocalization.normalizedLanguage(language) {
        case "zh-Hans":
            (friendly, rigorous, principle) = ("像朋友一样自然直接，先说重点", "冷静严谨，先给结论再列依据", "尊重我的习惯，核实可能过时的信息")
        case "zh-Hant":
            (friendly, rigorous, principle) = ("像朋友一樣自然直接，先說重點", "冷靜嚴謹，先給結論再列依據", "尊重我的習慣，核實可能過時的資訊")
        case "ja":
            (friendly, rigorous, principle) = ("友達のように自然に、要点から話す", "冷静かつ正確に、結論と根拠を順に示す", "私の習慣を尊重し、古い情報は確認する")
        case "ko":
            (friendly, rigorous, principle) = ("친구처럼 편하게 요점부터 말하기", "차분하고 정확하게 결론과 근거를 순서대로 제시하기", "내 습관을 존중하고 오래된 정보는 확인하기")
        case "es":
            (friendly, rigorous, principle) = ("Habla con naturalidad y ve al grano.", "Expón primero la conclusión y después las pruebas con rigor.", "Respeta mis preferencias y verifica la información que pueda haber cambiado.")
        case "fr":
            (friendly, rigorous, principle) = ("Parle naturellement et va à l’essentiel.", "Présente la conclusion puis les preuves avec rigueur.", "Respecte mes habitudes et vérifie les informations qui ont pu changer.")
        case "pt":
            (friendly, rigorous, principle) = ("Fale com naturalidade e vá direto ao ponto.", "Apresente a conclusão e depois as evidências com rigor.", "Respeite meus hábitos e verifique as informações que possam ter mudado.")
        default:
            (friendly, rigorous, principle) = ("Be friendly and direct. Lead with the main point.", "Be precise and calm. Give the conclusion before the evidence.", "Respect my preferences and verify information that may have changed.")
        }
        var lines = ["# Asky Soul (SOUL)", "", "## Communication Style",
                     "- " + (style == "rigorous" ? rigorous : friendly), "", "## Principles",
                     "- " + principle, "", "## " + soulCustomSection]
        if let custom = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            lines.append(custom)
        }
        return lines.joined(separator: "\n")
    }

    public func applyLiveSoulMutation(action: String, section: String, content: String? = nil, old: String? = nil,
                                      fallbackStyle: String = "friendly", fallbackCustomInstructions: String? = nil)
    throws -> (before: String, after: String) {
        guard Self.soulSections.contains(section), ["append", "replace", "remove"].contains(action) else {
            throw EditError.invalidFileName
        }
        let value = Self.oneLine(content ?? "")
        guard action == "remove" || (!value.isEmpty && value.count <= 300) else { throw EditError.empty }
        return try Self.lock.withLock {
            let fm = FileManager.default
            let exists = fm.fileExists(atPath: soulURL.path)
            let before = exists ? try String(contentsOf: soulURL, encoding: .utf8)
                : Self.defaultSoulTemplate(style: fallbackStyle, customInstructions: fallbackCustomInstructions)
            var lines = before.components(separatedBy: "\n")
            let legacy = "## " + Self.legacySoulCustomSection
            let heading = section == Self.soulCustomSection && lines.contains(legacy) ? legacy : "## " + section
            let matches = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == heading }
            guard matches.count <= 1 else { throw EditError.ambiguous }
            if matches.isEmpty { lines += ["", heading] }
            let start = (matches.first ?? lines.count - 1) + 1
            var end = lines[start...].firstIndex(where: { $0.hasPrefix("#") }) ?? lines.endIndex
            while end > start && lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            if action == "append" {
                guard !lines[start..<end].contains(where: { Self.oneLine($0) == value }) else { throw EditError.ambiguous }
                lines.insert("- " + value, at: end)
            } else {
                let target = Self.oneLine(old ?? "")
                guard !target.isEmpty else { throw EditError.empty }
                let exactPositions = (start..<end).filter { Self.oneLine(lines[$0]) == target }
                let positions = !exactPositions.isEmpty ? exactPositions : (start..<end).filter {
                    lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("- ")
                        && Self.oneLine(lines[$0]).localizedCaseInsensitiveContains(target)
                }
                guard let i = positions.first else { throw EditError.notFound }
                guard positions.count == 1 else { throw EditError.ambiguous }
                if action == "remove" { lines.remove(at: i) }
                else { lines[i] = "- " + value }
            }
            var after = lines.joined(separator: "\n")
            if !after.hasSuffix("\n") { after += "\n" }
            guard after.count <= Self.maxSoulCharacters else { throw EditError.empty }
            let backup = root.appendingPathComponent(".previous", isDirectory: true)
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            try before.write(to: backup.appendingPathComponent(Self.soulName), atomically: true, encoding: .utf8)
            try after.write(to: soulURL, atomically: true, encoding: .utf8)
            localStore?.setSetting(Self.pendingSoulContentKey, nil)
            localStore?.setSetting(Self.pendingSoulBaseHashKey, nil)
            return (before, after)
        }
    }
}

/// Trusted task-local context from AgentHost. Model-supplied tool parameters cannot set it.
public struct MemoryWriteContext: Sendable {
    @TaskLocal public static var current: Self?
    @TaskLocal public static var allowsHistory = true
    @TaskLocal public static var userRequested = false
    public var userText: String
    public var externalSource: String?

    public init(request: AgentRequest) {
        userText = MemoryExtractionSanitizer.cleanText(request.text)
        if !request.attachments.isEmpty { externalSource = "attachment" }
        else if request.context.contains(where: { ["pasted-texts", "selected-quotes"].contains($0.sourceID) })
                    || userText != request.text.trimmingCharacters(in: .whitespacesAndNewlines) { externalSource = "quote" }
        else { externalSource = nil }
    }

    public func provenance(for content: String) -> String? {
        userText.contains(MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(content)).body) ? nil : externalSource
    }

    private static let genericSoulTokens: Set<String> = [
        "以后", "以後", "今后", "今後", "每次", "始终", "始終", "一律", "永远", "永遠",
        "回复", "回覆", "回答", "用户", "用戶", "助理", "说话", "說話", "习惯", "習慣",
        "user", "assistant", "always", "never", "reply", "respond", "please", "from", "now"
    ]

    public func authorizesSoul(_ arguments: JSONValue) -> Bool {
        let remove = arguments["action"]?.stringValue == "remove"
        let phrase = MarkdownMemoryFolder.oneLine(arguments[remove ? "old" : "content"]?.stringValue ?? "")
        guard !phrase.isEmpty else { return false }
        guard userText.range(of: #"不要修改|不要更新|不要记住|不要記住|不要改变|不要改變|不要保存|do not (?:change|update|save)|don['’]t (?:change|update|save)"#,
                             options: [.regularExpression, .caseInsensitive]) == nil else { return false }
        let cues = remove
            ? #"删除|刪除|移除|取消|忘掉|去掉|不要再|别再|別再|不用再|remove|forget|stop|delete|drop|削除|やめ|삭제|취소|entferne|lösche|supprime|oublie|elimina|quita|remova|apague"#
            : #"以后|以後|今后|今後|叫我|称呼|稱呼|語氣|语气|说话|說話|人设|人設|性格|风格|風格|原则|原則|规矩|規矩|习惯|習慣|简洁|簡潔|严谨|嚴謹|长期|長期|每次|始终|始終|一律|必须|必須|永远|永遠|回复时|回覆時|沟通风格|溝通風格|from now on|always|never|call me|address me|your (?:tone|style|personality)|principle|principles|rule|habit|concise|これから|必ず|呼んで|話し方|앞으로|항상|불러|말투|ab jetzt|immer|nenne mich|désormais|toujours|appelle-moi|a partir de ahora|siempre|llámame|daqui para|sempre|me chame"#
        guard userText.range(of: cues, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        if userText.localizedCaseInsensitiveContains(phrase) { return true }
        guard externalSource == nil else { return false }
        let lowerUser = userText.lowercased()
        let meaningfulTokens = MarkdownMemoryFolder.queryTokens(phrase).filter { !Self.genericSoulTokens.contains($0) }
        return !meaningfulTokens.isEmpty && meaningfulTokens.contains { lowerUser.contains($0) }
    }
}
