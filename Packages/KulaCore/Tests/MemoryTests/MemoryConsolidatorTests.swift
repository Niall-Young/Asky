import Testing
import Foundation
import LocalStore
@testable import Memory

@Suite struct MemoryConsolidatorTests {
    private func setup() throws -> (LocalStore, MemoryFolder) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let s = try LocalStore(inMemoryWithRoot: root)
        let m = MemoryFolder(s)
        try m.add("用户住在杭州", section: "关于我")
        try m.add("用户的居住地是杭州", section: "关于我")
        try m.add("用户在做 Orion 项目", file: "projects.md", description: "长期项目")
        try m.add("用户在做 Orion 项目，用 Swift 写", file: "old.md", description: "旧笔记")
        return (s, m)
    }

    @Test func rewritesFolderOnlyWhenDirtyAndDue() async throws {
        let (s, m) = try setup()
        let reply = #"""
            整理好了：{"files":[
              {"name":"MEMORY.md","content":"# Asky 记忆\n\n## 关于我\n- 用户住在杭州\n\n## 偏好\n\n## 主题文件\n- [projects.md](projects.md) — 长期项目"},
              {"name":"projects.md","content":"# projects\n\n- 用户在做 Orion 项目，用 Swift 写"}]}
            """#
        var c = MemoryConsolidator(store: s, memory: m) { _, user in
            #expect(user.contains("=== old.md ==="))
            return reply
        }
        // Nothing has changed since the last pass.
        #expect(await c.run() == false)

        MemoryConsolidator.markDirty(s)
        #expect(await c.run())
        #expect(m.read().components(separatedBy: "杭州").count == 2)
        #expect(m.topicFiles() == ["projects.md"] && m.read("projects.md").contains("Swift"))
        let backup = m.root.appendingPathComponent(".previous/old.md")
        #expect(FileManager.default.fileExists(atPath: backup.path))

        // Too soon after the last pass.
        MemoryConsolidator.markDirty(s)
        #expect(c.isDue() == false)
        c.minInterval = 0
        #expect(c.isDue())
    }

    @Test func concurrentEditSurvivesConsolidation() async throws {
        let (s, m) = try setup()
        MemoryConsolidator.markDirty(s)
        let consolidate = MemoryConsolidator(store: s, memory: m) { _, _ in
            try m.add("新偏好", section: "偏好")
            return #"{"files":[{"name":"MEMORY.md","content":"old summary"}]}"#
        }
        #expect(await !consolidate.run())
        #expect(m.read().contains("新偏好"))
        #expect(s.setting(MemoryConsolidator.dirtyKey) == "1")
    }

    @Test func invalidRepliesLeaveFilesUntouched() async throws {
        let (s, m) = try setup()
        let before = m.read()
        MemoryConsolidator.markDirty(s)
        let replies = [
            "不是 JSON",
            ##"{"files":[{"name":"projects.md","content":"# p"}]}"##,                                   // no index
            ##"{"files":[{"name":"MEMORY.md","content":"# 记忆"},{"name":"projects.md","content":"# p"}]}"##, // unlisted topic
            ##"{"files":[{"name":"MEMORY.md","content":"# 记忆"},{"name":"../x.md","content":"x"}]}"##,       // bad name
        ]
        for r in replies {
            var c = MemoryConsolidator(store: s, memory: m) { _, _ in r }
            c.minInterval = 0
            #expect(await c.run() == false)
        }
        #expect(m.read() == before && m.topicFiles().count == 2 && s.setting(MemoryConsolidator.dirtyKey) == "1")
    }

    @Test func promptPrunesVolatileSystemState() {
        #expect(MemoryConsolidator.systemPrompt.contains("current calendar name list"))
        #expect(MemoryConsolidator.systemPrompt.contains("system default calendar"))
        #expect(MemoryConsolidator.systemPrompt.contains("## About Me"))
        #expect(MemoryConsolidator.systemPrompt.contains("## Preferences"))
        #expect(MemoryConsolidator.systemPrompt.contains("## Topic Files"))
    }

    @Test func stripsThinkingAndNeverTouchesSoul() async throws {
        let (s, m) = try setup()
        try m.ensureSoulExists(style: "rigorous", customInstructions: "保持克制")
        MemoryConsolidator.markDirty(s)
        var c = MemoryConsolidator(store: s, memory: m) { _, _ in
            #"""
            <think>整理重复项</think>
            {"files":[
              {"name":"MEMORY.md","content":"# Asky 记忆\n\n## 关于我\n- 用户住在杭州\n\n## 偏好\n\n## 主题文件\n- [projects.md](projects.md) — 长期项目"},
              {"name":"projects.md","content":"# projects\n\n- 用户在做 Orion 项目"}]}
            """#
        }
        c.minInterval = 0
        #expect(await c.run())
        #expect(m.soulContext()?.contains("保持克制") == true)
    }

    @Test func schedulesOneTimeEnglishMigrationForExistingChineseMemories() async throws {
        let (s, m) = try setup()
        // Simulate a recent consolidation run so minInterval would normally block.
        s.setSetting(MemoryConsolidator.lastRunKey, String(Date().timeIntervalSince1970))
        #expect(MemoryConsolidator.scheduleEnglishMigrationIfNeeded(store: s, memory: m))
        #expect(s.setting(MemoryConsolidator.englishMigrationKey) == "pending")
        // Calling again while pending is a no-op.
        #expect(!MemoryConsolidator.scheduleEnglishMigrationIfNeeded(store: s, memory: m))

        let reply = #"""
            {"files":[
              {"name":"MEMORY.md","content":"# Asky Memory\n\n## About Me\n- Lives in Hangzhou\n\n## Preferences\n\n## Topic Files\n- [projects.md](projects.md) — Ongoing projects"},
              {"name":"projects.md","content":"---\ntype: project\nkeywords: Orion, 项目\n---\n\n# projects\n\n- Building Project Orion in Swift"}]}
            """#
        let c = MemoryConsolidator(store: s, memory: m) { _, _ in reply }
        #expect(c.isDue())
        #expect(await c.run())
        #expect(s.setting(MemoryConsolidator.englishMigrationKey) == "1")
        #expect(m.read().contains("- Lives in Hangzhou"))
        #expect(!MemoryConsolidator.scheduleEnglishMigrationIfNeeded(store: s, memory: m))

        // Already-English memory folder marks complete immediately without dirtying.
        let root2 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root2, withIntermediateDirectories: true)
        let s2 = try LocalStore(inMemoryWithRoot: root2)
        let m2 = MemoryFolder(s2)
        try m2.add("Lives in Hangzhou", section: "About Me")
        #expect(!MemoryConsolidator.scheduleEnglishMigrationIfNeeded(store: s2, memory: m2))
        #expect(s2.setting(MemoryConsolidator.englishMigrationKey) == "1")
        #expect(s2.setting(MemoryConsolidator.dirtyKey) == nil)
    }
}
