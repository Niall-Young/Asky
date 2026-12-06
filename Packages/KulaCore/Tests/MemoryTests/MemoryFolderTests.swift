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
        #expect(m.context()?.contains("- User prefers concise replies") == true)
    }

    @Test func addAppendsUnderSectionAndSkipsDuplicates() throws {
        let m = tempMemoryFolder()
        #expect(try m.add("User lives in Hangzhou", section: "About Me"))
        #expect(try m.add("User is a product manager", section: "About Me"))
        #expect(try m.add("User prefers window seats", section: "Preferences"))
        #expect(try !m.add("User lives in Hangzhou", section: "Preferences"))
        let text = m.read()
        let me = try #require(text.range(of: "## About Me")), pref = try #require(text.range(of: "## Preferences"))
        let hz = try #require(text.range(of: "- User lives in Hangzhou")), pm = try #require(text.range(of: "- User is a product manager"))
        #expect(me.upperBound < hz.lowerBound && hz.upperBound < pm.lowerBound && pm.upperBound < pref.lowerBound)
        #expect(text.components(separatedBy: "User lives in Hangzhou").count == 2)
        // Unknown sections fall back to the first one; headings the user deleted are recreated.
        try String("# My Memory\n- Handwritten line\n").write(to: m.indexURL, atomically: true, encoding: .utf8)
        try m.add("User has a cat", section: "Pets")
        #expect(m.read() == "# My Memory\n- Handwritten line\n\n## About Me\n- User has a cat\n")
        // Legacy Chinese headings in existing files are respected without duplicating sections.
        try String("# Asky 记忆\n\n## 关于我\n- Existing fact\n\n## 偏好\n").write(to: m.indexURL, atomically: true, encoding: .utf8)
        try m.add("User prefers dark mode", section: "Preferences")
        #expect(m.read().contains("## 偏好\n- User prefers dark mode\n") && !m.read().contains("## Preferences"))
    }

    @Test func topicFilesAreRegisteredInIndexButNotInContext() throws {
        let m = tempMemoryFolder()
        try m.add("User is working on Project Orion targeting year-end launch", file: "projects", description: "Ongoing projects and goals")
        try m.add("Project Orion is written in Swift", file: "projects.md", description: "Other description")
        #expect(m.read("projects.md") == "# projects\n\n- User is working on Project Orion targeting year-end launch\n- Project Orion is written in Swift\n")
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
        #expect(m.read().contains("- User lives in Hangzhou\n") && !m.read("projects.md").contains("Orion"))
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
        #expect(text.contains("## Preferences\n- 用户偏好中文回复") && text.contains("[projects.md](projects.md)"))
        #expect(m.read("projects.md").contains("- 用户在做 Orion 项目"))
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
        try m.replaceAll(["MEMORY.md": "# Asky Memory\n\n## About Me\n- User lives in Hangzhou\n"])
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
}
