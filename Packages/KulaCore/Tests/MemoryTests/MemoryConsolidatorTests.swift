import Foundation
import LocalStore
import Testing
import ToolService
@testable import Memory

@Suite struct MemoryConsolidatorTests {
    private func setup() throws -> (LocalStore, MemoryFolder) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try LocalStore(inMemoryWithRoot: root)
        let memory = MemoryFolder(store)
        try memory.replaceFile("MEMORY.md", content: """
            # Asky Memory

            ## About Me
            - Fact: 住在杭州
            - Fact: 居住地是杭州
            - Lesson: café  ☕️
            - Fact: 昨天的日历名称
            - Fact: 用 Swift
            - Fact: 東京
            - Fact: Berlin
            ## Preferences
            - Rule: 先说结论
            - Prefers: 深色
            - Decided: 使用 Swift
            - Niemals löschen
            - 必ず確認
            ## Topic Files
            """)
        return (store, memory)
    }

    @Test func verifiedOpsKeepExactTextAndArchiveOnlyAuthorizedEntries() async throws {
        let (store, memory) = try setup()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let before = memory.read()
        let rows = MemoryLineAddress.entries(in: before, file: "MEMORY.md")
        let reply = #"""
            <think>review</think>
            {"ops":[
              {"op":"merge","file":"MEMORY.md","keep":"\#(rows[0].id)","archive":["\#(rows[1].id)"]},
              {"op":"demote","file":"MEMORY.md","target":"\#(rows[2].id)","toFile":"coffee.md","keywords":["咖啡"]},
              {"op":"retire","file":"MEMORY.md","target":"\#(rows[3].id)"},
              {"op":"retire","file":"MEMORY.md","target":"\#(rows[4].id)x"},
              {"op":"retire","file":"MEMORY.md","target":"\#(rows[0].id)"}
            ]}
            """#
        var c = MemoryConsolidator(store: store, memory: memory) { _, user in
            #expect(user.contains("[\(rows[0].id)] [Fact]"))
            #expect(user.contains("[PROTECTED:Rule]"))
            return reply
        }
        #expect(await !c.run())
        MemoryConsolidator.markDirty(store)
        #expect(await c.run())
        #expect(memory.read().contains(rows[0].raw))
        #expect(memory.read().contains(rows[4].raw))
        #expect(!memory.read().contains(rows[2].raw))
        #expect(memory.read("coffee.md").contains(rows[2].raw))
        #expect(memory.read().contains("[coffee.md](coffee.md)"))
        #expect(memory.topicMetadata("coffee.md").keywords.contains("coffee"))
        #expect(Set(memory.listArchived().map(\.content)) == [rows[1].raw, rows[3].raw])
        #expect(try String(contentsOf: memory.root.appendingPathComponent(".previous/MEMORY.md"), encoding: .utf8) == before)
        MemoryConsolidator.markDirty(store)
        #expect(!c.isDue())
        c.minInterval = 0
        #expect(c.isDue())
    }

    @Test func protectedLinesResistMaliciousOperations() async throws {
        let (store, memory) = try setup()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let before = memory.read()
        let rows = MemoryLineAddress.entries(in: before, file: "MEMORY.md")
        let ops = rows.suffix(5).map {
            #"{"op":"retire","file":"MEMORY.md","target":"\#($0.id)"}"#
        } + [#"{"op":"merge","file":"MEMORY.md","keep":"\#(rows[7].id)","archive":["\#(rows[8].id)"]}"#,
             #"{"op":"demote","file":"MEMORY.md","target":"\#(rows[9].id)","toFile":"work.md"}"#]
        MemoryConsolidator.markDirty(store)
        let c = MemoryConsolidator(store: store, memory: memory) { _, _ in
            #"{"ops":[\#(ops.joined(separator: ","))]}"#
        }
        #expect(await c.run())
        #expect(memory.read() == before)
        #expect(memory.topicFiles().isEmpty && memory.listArchived().isEmpty)
    }

    @Test func overQuarterAndMalformedPlansFailWithoutWrites() async throws {
        let (store, memory) = try setup()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let before = memory.read()
        let rows = MemoryLineAddress.entries(in: before, file: "MEMORY.md")
        let ops = rows.prefix(4).map { #"{"op":"retire","file":"MEMORY.md","target":"\#($0.id)"}"# }
        MemoryConsolidator.markDirty(store)
        for reply in [#"{"ops":[\#(ops.joined(separator: ","))]}"#, "not JSON",
                      #"{"files":[{"name":"MEMORY.md","content":"translated"}]}"#, #"{"ops":[{"op":"rewrite"}]}"#] {
            var c = MemoryConsolidator(store: store, memory: memory) { _, _ in reply }
            c.minInterval = 0
            #expect(await !c.run())
            #expect(memory.read() == before)
            #expect(memory.listArchived().isEmpty && store.setting(MemoryConsolidator.dirtyKey) == "1")
        }
    }

    @Test func oneQuarterAllowedButNeverDeleteAWholeSmallFolder() async throws {
        let (store, memory) = try setup()
        defer { try? FileManager.default.removeItem(at: store.root) }
        try memory.replaceFile("MEMORY.md", content: "## About Me\n- Fact: café\n- Fact: A\n- Fact: B\n- Fact: C\n")
        let row = try #require(MemoryLineAddress.entries(in: memory.read(), file: "MEMORY.md").first)
        #expect(row.lineNumber == 2 && row.id.count == 7)
        let reply = #"{"ops":[{"op":"retire","file":"MEMORY.md","target":"\#(row.id)"}]}"#
        MemoryConsolidator.markDirty(store)
        var c = MemoryConsolidator(store: store, memory: memory) { _, _ in reply }
        c.minInterval = 0
        #expect(await c.run())
        #expect(!memory.read().contains("café") && memory.listArchived().count == 1)
        try memory.replaceFile("MEMORY.md", content: "## About Me\n- Fact: café\n")
        MemoryConsolidator.markDirty(store)
        #expect(await !c.run())
        #expect(memory.read().contains("café"))
    }

    @Test func concurrentEditSurvivesConsolidation() async throws {
        let (store, memory) = try setup()
        defer { try? FileManager.default.removeItem(at: store.root) }
        MemoryConsolidator.markDirty(store)
        let c = MemoryConsolidator(store: store, memory: memory) { _, _ in
            try memory.add("新偏好", section: "Preferences")
            return #"{"ops":[]}"#
        }
        #expect(await !c.run())
        #expect(memory.read().contains("新偏好"))
        #expect(store.setting(MemoryConsolidator.dirtyKey) == "1")
    }

    @Test func guardRestoresSectionAnchorsAndHonorsManualEdits() throws {
        let (store, memory) = try setup()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let before = memory.read()
        let damaged = before.replacingOccurrences(of: "- Fact: 居住地是杭州\n- Lesson: café  ☕️\n", with: "")
            .replacingOccurrences(of: "- Rule: 先说结论\n", with: "")
        let result = MemoryPutBackGuard.putBackDroppedLines(before: before, after: damaged, file: "MEMORY.md")
        #expect(result.reconciled == before && result.restoredLines.count == 3)
        try memory.replaceFile("MEMORY.md", content: damaged, ifMatching: before, authorizedRemovals: [])
        #expect(memory.read() == before)
        try memory.replaceFile("MEMORY.md", content: damaged)
        #expect(memory.read() == damaged)
    }
}
