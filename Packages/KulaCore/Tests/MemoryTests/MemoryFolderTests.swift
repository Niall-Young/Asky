import Testing
import Foundation
import Contracts
import LocalStore
@testable import Memory

func tempMemoryFolder() -> MemoryFolder {
    MemoryFolder(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Memory"))
}

@Suite struct MemoryFolderTests {
    @Test func templateHasNoContextUntilSomethingIsWritten() throws {
        let m = tempMemoryFolder()
        #expect(m.read().isEmpty && m.context() == nil)
        try m.ensureExists()
        #expect(m.read().contains("## Preferences") && m.read().contains("## Topic Files") && m.context() == nil)
        try m.add("User prefers concise replies", section: "Preferences")
        #expect(m.context()?.contains("- Prefers: User prefers concise replies") == true)
    }

    @Test func addAppendsUnderSectionAndSkipsDuplicates() throws {
        let m = tempMemoryFolder()
        #expect(try m.add("User lives in Hangzhou", section: "About Me"))
        #expect(try m.add("User is a product manager", section: "About Me"))
        #expect(try m.add("User prefers window seats", section: "Preferences"))
        #expect(try !m.add("User lives in Hangzhou", section: "Preferences"))
        let text = m.read()
        let me = try #require(text.range(of: "## About Me")), pref = try #require(text.range(of: "## Preferences"))
        let hz = try #require(text.range(of: "- Fact: User lives in Hangzhou")), pm = try #require(text.range(of: "- Fact: User is a product manager"))
        #expect(me.upperBound < hz.lowerBound && hz.upperBound < pm.lowerBound && pm.upperBound < pref.lowerBound)
        #expect(text.components(separatedBy: "User lives in Hangzhou").count == 2)
        // Unknown sections fall back to the first one; headings the user deleted are recreated.
        try String("# My Memory\n- Handwritten line\n").write(to: m.indexURL, atomically: true, encoding: .utf8)
        try m.add("User has a cat", section: "Pets")
        #expect(m.read() == "# My Memory\n- Handwritten line\n\n## About Me\n- Fact: User has a cat\n")
        // Legacy Chinese headings in existing files are respected without duplicating sections.
        try String("# Asky 记忆\n\n## 关于我\n- Existing fact\n\n## 偏好\n").write(to: m.indexURL, atomically: true, encoding: .utf8)
        try m.add("User prefers dark mode", section: "Preferences")
        #expect(m.read().contains("## 偏好\n- Prefers: User prefers dark mode\n") && !m.read().contains("## Preferences"))
    }

    @Test func topicFilesAreRegisteredInIndexButNotInContext() throws {
        let m = tempMemoryFolder()
        try m.add("User is working on Project Orion targeting year-end launch", file: "projects", description: "Ongoing projects and goals")
        try m.add("Project Orion is written in Swift", file: "projects.md", description: "Other description")
        #expect(m.read("projects.md").hasSuffix("# projects\n\n- Fact: User is working on Project Orion targeting year-end launch\n- Fact: Project Orion is written in Swift\n"))
        let index = m.read()
        #expect(index.contains("## Topic Files\n- [projects.md](projects.md) — Ongoing projects and goals\n") && !index.contains("Other description"))
        let ctx = try #require(m.context())
        #expect(ctx.contains("projects.md") && !ctx.contains("year-end launch"))
        #expect(m.topicFiles() == ["projects.md"])
        #expect(throws: MemoryFolder.EditError.invalidFileName) { try m.add("x", file: "../secret") }
    }

    @Test func replaceAndRemoveNeedExactUniqueText() throws {
        let m = tempMemoryFolder()
        try m.add("User lives in Shanghai", section: "About Me")
        try m.add("User is working on Project Orion", file: "projects.md")
        try m.add("User works in Shanghai", section: "About Me")
        #expect(throws: MemoryFolder.EditError.notFound) { try m.replace("User lives in Beijing", with: "x") }
        #expect(throws: MemoryFolder.EditError.ambiguous) { try m.replace("Shanghai", with: "x") }
        #expect(throws: MemoryFolder.EditError.notFound) { try m.remove("Orion") }
        try m.replace("User lives in Shanghai", with: "User lives in Hangzhou")
        try m.remove("Orion", file: "projects.md")
        #expect(m.read().contains("- Fact: User lives in Hangzhou\n") && !m.read("projects.md").contains("Orion"))
    }

    @Test func longIndexIsTruncatedInContext() throws {
        let m = tempMemoryFolder()
        try m.ensureExists()
        try (m.read() + String(repeating: "- 很长的一行\n", count: 1000)).write(to: m.indexURL, atomically: true, encoding: .utf8)
        let ctx = try #require(m.context())
        let suffix = CoreLocalization.text("\n（记忆索引过长，后面的内容已省略）")
        #expect(ctx.count == MemoryFolder.maxIndexCharacters + suffix.count && ctx.hasSuffix(suffix))
    }

    @Test func legacyConfirmedMemoriesAreExportedOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let s = try LocalStore(inMemoryWithRoot: root)
        func row(_ content: String, _ kind: String, confirmed: Bool, pinned: Bool = false, permissions: Int = 3) throws {
            try s.db.run("""
                INSERT INTO memories(id, content, kind, status, source_ids, subjects, confirmed, pinned, permissions, created_at, updated_at)
                VALUES(?,?,?,'active','[]','[]',?,?,?,0,0)
                """, [UUID().uuidString, content, kind, confirmed, pinned, permissions])
        }
        try row("用户偏好中文回复", "preference", confirmed: true)
        try row("用户在做 Orion 项目", "episode", confirmed: false, pinned: true)
        try row("用户使用 Codex 工具进行开发", "fact", confirmed: false)
        try row("用户的病史", "fact", confirmed: true, permissions: 1)
        let m = MemoryFolder(s)
        m.migrateLegacy(s)
        let text = m.read()
        #expect(text.contains("## Preferences\n- Prefers: 用户偏好中文回复") && text.contains("[projects.md](projects.md)"))
        #expect(m.read("projects.md").contains("- Fact: 用户在做 Orion 项目"))
        #expect(!text.contains("Codex") && !text.contains("病史"))
        try m.remove("Orion", file: "projects.md")
        m.migrateLegacy(s)
        #expect(!m.read("projects.md").contains("Orion"))
    }

    @Test func soulFileIsProtectedFromMemoryOperationsAndSyncsSettings() throws {
        let m = tempMemoryFolder()
        try m.ensureSoulExists(style: "friendly", customInstructions: "Call me Alex")
        #expect(m.soulContext()?.contains("# Asky Soul (SOUL)") == true)
        #expect(m.soulContext()?.contains("## Custom Instructions") == true)
        #expect(m.soulContext()?.contains("Call me Alex") == true)
        #expect(m.topicFiles().isEmpty)
        #expect(throws: MemoryFolder.EditError.invalidFileName) { try m.add("x", file: "SOUL.md") }
        #expect(throws: MemoryFolder.EditError.invalidFileName) { try m.replace("Alex", with: "Bob", file: "soul.md") }
        #expect(m.read("SOUL.md").isEmpty)

        // replaceAll must never delete SOUL.md
        try m.add("User lives in Hangzhou", section: "About Me")
        try m.replaceAll(["MEMORY.md": "# Asky Memory\n\n## About Me\n- Fact: User lives in Hangzhou\n"])
        #expect(m.soulContext()?.contains("Call me Alex") == true)

        try m.syncSoulFromSettings(style: "friendly", customInstructions: "Call me Niall")
        #expect(m.soulContext()?.contains("Call me Niall") == true)

        // Legacy Chinese custom section in an existing SOUL.md is updated in place without duplicating headings.
        try m.writeSoul("# Asky 灵魂设定（SOUL）\n\n## 我的自定义要求\nOld custom\n")
        try m.syncSoulFromSettings(style: "friendly", customInstructions: "Keep it brief")
        let soul = m.readSoul()
        #expect(soul.contains("## 我的自定义要求\nKeep it brief\n") && !soul.contains("## Custom Instructions"))
    }

    @Test func topicFrontmatterSearchAndRelevantPreRecall() throws {
        let m = tempMemoryFolder()
        try m.add("用户自 2026年12月 起优化 Asky 记忆系统", file: "projects.md",
                  description: "长期项目", type: .project, keywords: ["Asky", "记忆", "Swift"])
        try m.add("用户偏好靠窗座位和早班高铁", file: "travel.md",
                  description: "出行习惯", type: .feedback, keywords: ["高铁", "出差", "靠窗"])
        let meta = m.topicMetadata("projects.md")
        #expect(meta.type == .project && meta.description == "长期项目" && meta.keywords.contains("Asky") && meta.updatedAt != nil)

        let hits = m.search("高铁")
        #expect(hits.contains { $0.file == "travel.md" && $0.snippet.contains("早班高铁") })

        let recalled = m.relevantTopics(for: "帮我看看 Asky 记忆系统下一步怎么做")
        #expect(recalled.first?.file == "projects.md")
        #expect(m.relevantTopics(for: "今天天气怎么样").isEmpty)
    }

    @Test func migratesLegacyChineseSoulAndIndexBoilerplateWithoutClobberingCustomEdits() throws {
        let m = tempMemoryFolder()
        let legacyFriendlySoul = """
            # Asky 灵魂设定（SOUL）

            这是你为 Asky 设定的性格、沟通风格和长期行为准则（类似 CLAUDE.md / AGENTS.md），每次对话都会遵循。
            你可以随时直接编辑此文件；后台自动记忆提炼与整理不会修改或覆盖它。

            ## 交流风格
            - 自然、简洁、直接，像熟悉对方、靠谱好沟通的朋友一样平等聊天，不摆架子、不奉承、不套客服模板。
            - 先说有用的话，先给判断再讲最关键的理由，不一次堆完所有维度；聊完就自然停住，不在结尾刻意反问。
            - 分享好消息时一起高兴，遇到烦心事时先接住情绪，讨论想法时直接说看法；真不知道就直接说不知道，做错干脆认。

            ## 做事原则
            - 理解我真正想达成什么，能直接查到或完成的事直接推进，少让我重复说明。
            - 优先记住我反复强调或纠正过的习惯，下次自动按我的方式来。
            - 遇到可能过时的信息优先核实，不把旧记忆当成最新事实。

            ## 我的自定义要求
            （可在这里补充你的称呼、回答篇幅偏好、语言习惯或长期原则，例如：叫我 Alex；技术问题优先给 Swift 示例）
            """
        try m.writeSoul(legacyFriendlySoul)
        try String("""
            # Asky 记忆

            这是记忆索引，由 Asky 自动维护，每次对话都会读取。只记以后对话仍然有用的长期信息，保持简短；
            某个主题的细节放在同目录的主题文件里，并在「主题文件」下用一行说明它记了什么。

            ## 关于我
            - 在杭州工作

            ## 偏好
            - 常用 Chrome

            ## 主题文件
            - [projects.md](projects.md) — 个人博客
            """).write(to: m.indexURL, atomically: true, encoding: .utf8)

        #expect(m.migrateLegacyChineseTemplatesIfNeeded())
        let soul = m.readSoul()
        #expect(soul.contains("# Asky Soul (SOUL)"))
        #expect(soul.contains("## Communication Style"))
        #expect(soul.contains("## Custom Instructions"))
        #expect(!soul.contains("我的自定义要求"))

        let index = m.read()
        #expect(index.contains("# Asky Memory"))
        #expect(index.contains("## About Me\n- 在杭州工作"))
        #expect(index.contains("## Preferences\n- 常用 Chrome"))
        #expect(index.contains("## Topic Files\n- [projects.md](projects.md) — 个人博客"))
        #expect(!m.migrateLegacyChineseTemplatesIfNeeded())

        // Rigorous legacy template with custom instructions preserves custom instructions.
        let legacyRigorousSoul = """
            # Asky 灵魂设定（SOUL）

            这是你为 Asky 设定的性格、沟通风格和长期行为准则（类似 CLAUDE.md / AGENTS.md），每次对话都会遵循。
            你可以随时直接编辑此文件；后台自动记忆提炼与整理不会修改或覆盖它。

            ## 交流风格
            - 客观、冷静、严谨、克制，直接切入问题核心，不寒暄、不奉承、不卖萌。
            - 注重事实准确性、逻辑严密性与前提边界；先给明确结论或方案，再精炼列出关键依据或风险。
            - 真不知道就直接说不知道，不硬编、不写冗长的免责声明；答完自然停住，不在结尾刻意反问。

            ## 做事原则
            - 理解我真正想达成什么，能直接查到或完成的事直接推进，少让我重复说明。
            - 优先记住我反复强调或纠正过的习惯，下次自动按我的方式来。
            - 遇到可能过时的信息优先核实，不把旧记忆当成最新事实。

            ## 我的自定义要求
            Call me Alex; prefer Swift examples.
            """
        try m.writeSoul(legacyRigorousSoul)
        #expect(m.migrateLegacyChineseTemplatesIfNeeded())
        let migratedRigorous = m.readSoul()
        #expect(migratedRigorous.contains(MemoryFolder.defaultSoulTemplate(style: "rigorous")))
        #expect(migratedRigorous.contains("## Custom Instructions\nCall me Alex; prefer Swift examples."))

        // User-customized SOUL.md prose outside `## 我的自定义要求` is left untouched.
        let customSoul = "# Asky 灵魂设定（SOUL）\n\n## 交流风格\n- 我自己写的风格\n\n## 我的自定义要求\n保持简短\n"
        try m.writeSoul(customSoul)
        #expect(!m.migrateLegacyChineseTemplatesIfNeeded())
        #expect(m.readSoul() == customSoul)
    }

    @Test func detectsCJKMemoryContentIgnoringFrontmatterKeywordsAndSoul() throws {
        let m = tempMemoryFolder()
        try m.ensureExists()
        try m.writeSoul("# 自定义灵魂\n- 中文内容\n")
        #expect(!m.hasCJKMemoryContent())

        try m.add("User is building Asky", file: "projects.md", description: "Ongoing projects", type: .project, keywords: ["Asky", "记忆", "Swift"])
        #expect(!m.hasCJKMemoryContent())

        try m.add("用户在杭州工作", section: "About Me")
        #expect(m.hasCJKMemoryContent())
    }
}
