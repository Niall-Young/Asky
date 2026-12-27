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
        #expect(m.context() == nil)
        try m.add("User prefers concise replies", section: "Preferences")
        #expect(m.context()?.contains("Prefers: User prefers concise replies") == true)
    }

    @Test func newestFirstWithLegacyDatesAndOriginalLanguage() throws {
        let m = tempMemoryFolder()
        defer { try? FileManager.default.removeItem(at: m.root.deletingLastPathComponent()) }
        try m.add("- [2025-02-03] Rule: 用中文")
        try m.add("我住杭州", file: "projects.md")
        #expect(try !m.add("Rule: 用中文"))
        #expect(m.read().hasSuffix("Fact: 我住杭州\n- [2025-02-03] Rule: 用中文\n"))
        #expect(!FileManager.default.fileExists(atPath: m.root.appendingPathComponent("projects.md").path))
        #expect(throws: MemoryFolder.EditError.invalidFileName) { try m.add("x", file: "../secret") }
    }

    @Test func replaceAndRemoveNeedExactUniqueText() throws {
        let m = tempMemoryFolder()
        try m.add("User lives in Shanghai", section: "About Me")
        try m.add("User is working on Project Orion", file: "projects.md")
        try m.add("User works in Shanghai", section: "About Me")
        #expect(throws: MemoryFolder.EditError.notFound) { try m.replace("User lives in Beijing", with: "x") }
        #expect(throws: MemoryFolder.EditError.ambiguous) { try m.replace("Shanghai", with: "x") }
        try m.replace("User lives in Shanghai", with: "User lives in Hangzhou")
        try m.remove("Orion", file: "projects.md")
        #expect(m.read().contains("Fact: User lives in Hangzhou\n") && !m.read("projects.md").contains("Orion"))
    }

    @Test func longDocumentRemainsInContext() throws {
        let m = tempMemoryFolder()
        try m.ensureExists()
        try (m.read() + String(repeating: "- 很长的一行\n", count: 1000)).write(to: m.indexURL, atomically: true, encoding: .utf8)
        let ctx = try #require(m.context())
        #expect(ctx == m.read().trimmingCharacters(in: .whitespacesAndNewlines))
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
        #expect(text.contains("Prefers: 用户偏好中文回复") && !text.contains("projects.md"))
        #expect(m.read("projects.md").contains("Fact: 用户在做 Orion 项目"))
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
        #expect(throws: MemoryFolder.EditError.invalidFileName) { try m.add("x", file: "SOUL.md") }
        #expect(throws: MemoryFolder.EditError.invalidFileName) { try m.replace("Alex", with: "Bob", file: "soul.md") }
        #expect(m.read("SOUL.md").isEmpty)

        try m.add("User lives in Hangzhou")
        #expect(m.soulContext()?.contains("Call me Alex") == true)

        try m.syncSoulFromSettings(style: "friendly", customInstructions: "Call me Niall")
        #expect(m.soulContext()?.contains("Call me Niall") == true)

        // Legacy Chinese custom section in an existing SOUL.md is updated in place without duplicating headings.
        try m.writeSoul("# Asky 灵魂设定（SOUL）\n\n## 我的自定义要求\nOld custom\n")
        try m.syncSoulFromSettings(style: "friendly", customInstructions: "Keep it brief")
        let soul = m.readSoul()
        #expect(soul.contains("## 我的自定义要求\nKeep it brief\n") && !soul.contains("## Custom Instructions"))
    }
}
