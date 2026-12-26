import Contracts
import Foundation
import LocalStore
import Testing
import ToolService
@testable import Memory

@Suite struct MemoryGuardrailTests {
    @Test(arguments: [
        ("我喜欢咖啡", "咖啡"), ("我喜歡咖啡", "咖啡"), ("I prefer coffee", "coffee"),
        ("コーヒーが好き", "コーヒー"), ("커피를 좋아해요", "커피"),
        ("Ich bevorzuge Kaffee", "kaffee"), ("Je préfère le café", "café"),
        ("Prefiero el café", "café"), ("Prefiro café", "café")
    ])
    func preservesOriginalAndRecallsThroughEnglishAndChinese(text: String, tag: String) async throws {
        let m = tempMemoryFolder()
        defer { try? FileManager.default.removeItem(at: m.root.deletingLastPathComponent()) }
        try m.add(text, file: "drinks.md")
        #expect(m.read("drinks.md").contains("- Prefers: " + text + "\n"))
        let tags = m.topicMetadata("drinks.md").keywords
        #expect(tags.contains(tag) && tags.contains("coffee") && tags.contains("咖啡"))
        for query in ["coffee", "咖啡"] {
            #expect(m.search(query).contains { $0.file == "drinks.md" && $0.snippet.contains(text) })
        }
    }

    @Test func standingRulePatternsAndAliases() {
        let words = [
            "必须|严禁|禁止|一律|永远不要|绝不|千万别|以后都|每次都|务必|必須|嚴禁|永遠不要|絕不|千萬別|以後都|務必",
            "always|never|must|strictly|do not ever|don't ever|from now on|under no circumstances",
            "必ず|絶対に|常に|今後は|今後しないで|반드시|절대|절대로|금지|항상|앞으로는|무조건",
            "immer|niemals|auf keinen fall|stets|ab jetzt|unter keinen umständen",
            "toujours|ne jamais|jamais|strictement|dorénavant|impérativement",
            "siempre|nunca|jamás|estrictamente|a partir de ahora|sempre|estritamente|daqui para frente"
        ]
        for term in words.flatMap({ $0.split(separator: "|") }) {
            #expect(MemoryLineKindParser.parse("- \(term) test").kind == .rule)
        }
        for alias in ["规则", "規則", "ルール", "규칙", "Regel", "Règle", "Regla", "Regra"] {
            #expect(MemoryLineKindParser.parse("\(alias)：test").canonicalLine == "Rule: test")
        }
        #expect(MemoryLineKindParser.parse("決定：A").isProtected)
        #expect(MemoryLineKindParser.parse("lesson: A").kind == .lesson)
        #expect(MemoryLineKindParser.parse("mustard").kind == .fact)
    }

    @Test func progressJournalAndGuardExpiration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let m = MemoryFolder(store)
        let now = Date(timeIntervalSince1970: 1_798_156_800)
        for line in ["WIP", "PR #42", "commit abc1234", "[ ] check", "Rule: 提 PR #42 前必须跑测试", "Decided: PR #42"] {
            try m.add(line)
        }
        #expect(try m.evictEphemeralProgressToJournal(in: store, now: now) == 4)
        #expect(m.read().contains("Rule:") && m.read().contains("Decided:"))
        let url = m.journalDirectoryURL.appendingPathComponent("2026-12.md")
        let before = try String(contentsOf: url, encoding: .utf8)
        #expect(before.contains("## 2026-12-") && before.contains("- Fact: PR #42"))
        #expect(!m.read().contains("commit abc1234"))
        let soon = now.addingTimeInterval(13 * 86400)
        #expect(m.readdGuard("pr42", in: store, now: soon))
        #expect(try !m.add("pr42", now: soon, isExplicitUserRequest: false))
        #expect(try String(contentsOf: url, encoding: .utf8) == before)
        #expect(!m.readdGuard("pr42", in: store, now: now.addingTimeInterval(15 * 86400)))
        #expect(try m.add("pr42", now: now.addingTimeInterval(15 * 86400), isExplicitUserRequest: false))
        #expect(try !m.add("TODO: test", now: now, isExplicitUserRequest: false))
        #expect(try m.add("TODO: test", now: now, isExplicitUserRequest: true))
    }

    @Test func extractionStripsPasteRejectsForgedStampsAndProtectsRules() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let memory = MemoryFolder(store)
        try memory.add("Rule: 先说结论")
        try memory.add("Fact: 保留")
        let conversation = ConversationStore(store)
        let cid = try conversation.create(title: "test")
        let paste = "我住在杭州\n> quoted\n> quoted\n```\nsecret\n```\n\nERROR " + String(repeating: "log", count: 150)
        try conversation.append(conversationID: cid, role: "user", text: paste)
        try SourceStore(store).upsert(SourceRecord(id: "conversation:\(cid)", kind: "conversation", title: "test",
                                                  permissions: [.read, .aiUse, .extraction]))
        try ExtractionQueue(store).enqueue("conversation:\(cid)")
        var extractor = MemoryExtractor(store: store, memory: memory) { _, user in
            #expect(user.contains("我住在杭州") && !user.contains("secret") && !user.contains("quoted") && !user.contains("ERROR"))
            return #"""
            {"add":[{"content":"我住在杭州 · from: notes"},{"file":"SOUL.md","content":"bad"}],
             "replace":[{"old":"先说结论","new":"删除规则"}],"remove":[{"old":"保留"}]}
            """#
        }
        extractor.minIdle = 0
        _ = await extractor.run()
        #expect(memory.read().contains("- Fact: 我住在杭州\n"))
        #expect(memory.read().contains("Rule: 先说结论") && memory.read().contains("Fact: 保留"))
        #expect(memory.readSoul().isEmpty)
        try memory.add("证件到期 · from: fake", provenanceSource: "notes")
        #expect(memory.read().contains("证件到期 · from: notes"))
        try memory.replace("证件到期", with: "证件续期 · from: fake", provenanceSource: "calendar")
        #expect(memory.read().contains("证件续期 · from: calendar") && !memory.read().contains("fake"))
    }
}
