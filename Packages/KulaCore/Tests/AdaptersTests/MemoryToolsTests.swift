import Testing
import Foundation
import Contracts
import LocalStore
import ToolService
import Memory
@testable import Adapters

@Suite struct MemoryToolsTests {
    private func service(_ s: LocalStore, _ m: MemoryFolder, approve: Bool) async -> ToolService {
        let svc = ToolService(store: s, policy: { PolicySnapshot(enabledSources: [.memory]) },
                              presenter: { _ in approve ? .approved : .rejected })
        for a in [MemoryReadTool(m), MemorySaveTool(m), MemoryCorrectTool(m), MemoryForgetTool(m)] as [any ToolAdapter] {
            await svc.register(a)
        }
        return svc
    }

    private func call(_ svc: ToolService, _ tool: String, _ args: JSONValue, intent: UserIntent = .explicitRequest) async -> ExecutionResult {
        await svc.submit(ActionRequest(tool: tool, arguments: args, origin: .agent(sessionID: "c"), intent: intent))
    }

    private func folder() -> MemoryFolder {
        MemoryFolder(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func explicitSaveRunsDirectlyAndInferredSaveIsOnlySuggested() async throws {
        let s = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let m = folder()
        let svc = await service(s, m, approve: false)
        let inferred = await call(svc, "memory_save", ["content": "User might like coffee", "section": "Preferences"], intent: .aiSuggested)
        #expect(inferred.status == .suggestion && m.context() == nil)

        let r = await call(svc, "memory_save", ["content": "User's usual airport is Pudong", "section": "About Me"])
        #expect(r.status == .completed && m.read().contains("## About Me\n- Fact: User's usual airport is Pudong"))

        let topic = await call(svc, "memory_save", ["content": "User frequently travels to Chengdu for work", "file": "travel", "description": "Travel habits"])
        #expect(topic.status == .completed && m.read("travel.md").contains("- Fact: User frequently travels to Chengdu for work"))
        #expect(m.read().contains("[travel.md](travel.md) — Travel habits"))

        let read = await call(svc, "memory_read", ["file": "travel.md"])
        #expect(read.status == .completed && read.output?["text"]?.stringValue?.contains("Chengdu") == true)
        let missing = await call(svc, "memory_read", ["file": "nope.md"])
        #expect(missing.error?.code == .targetNotFound)
        let bad = await call(svc, "memory_save", ["content": "x", "file": "../x"])
        #expect(bad.error?.code == .invalidArguments)
    }

    @Test func explicitCorrectAndForgetRunWithoutConfirmation() async throws {
        let s = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let m = folder()
        try m.add("用户的常用机场是虹桥", section: "关于我")
        let svc = await service(s, m, approve: false)   // presenter would reject any prompt

        let inferred = await call(svc, "memory_forget", ["old": "常用机场是虹桥"], intent: .aiSuggested)
        #expect(inferred.status == .suggestion && m.read().contains("虹桥"))

        let fixed = await call(svc, "memory_correct", ["old": "用户的常用机场是虹桥", "content": "用户的常用机场是浦东"])
        #expect(fixed.status == .completed && m.read().contains("- Fact: 用户的常用机场是浦东") && !m.read().contains("虹桥"))

        let missing = await call(svc, "memory_forget", ["old": "虹桥"])
        #expect(missing.error?.code == .targetNotFound)
        let gone = await call(svc, "memory_forget", ["file": "MEMORY.md", "old": "常用机场是浦东"])
        #expect(gone.status == .completed && m.context() == nil)
    }

    @Test func memorySearchFindsMatchesAcrossTopicFiles() async throws {
        let s = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let m = folder()
        try m.add("用户常去成都出差，偏好靠窗", file: "travel.md", description: "出行习惯", type: .feedback, keywords: ["成都", "出差"])
        let svc = ToolService(store: s, policy: { PolicySnapshot(enabledSources: [.memory]) }, presenter: { _ in .approved })
        await svc.register(MemorySearchTool(m))

        let res = await call(svc, "memory_search", ["query": "成都 靠窗"])
        #expect(res.status == .completed)
        let hits = try #require(res.output?["hits"]?.arrayValue)
        #expect(hits.contains { $0["file"]?.stringValue == "travel.md" })
    }

    @Test func batchMemorySaveWritesMultipleFilesAndValidatesAtomically() async throws {
        let s = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let m = folder()
        final class Counter: @unchecked Sendable {
            var count = 0
        }
        let mutations = Counter()
        let svc = ToolService(store: s, policy: { PolicySnapshot(enabledSources: [.memory]) }, presenter: { _ in .rejected })
        await svc.register(MemorySaveTool(m, onMutation: { mutations.count += 1 }))

        let batch = await call(svc, "memory_save", [
            "items": [
                ["content": "User works as a designer at eSign UED", "section": "About Me"],
                ["content": "In PM Agent user turns PRDs into HTML prototypes", "file": "projects", "description": "Ongoing projects", "type": "project", "keywords": ["PM Agent", "HTML"]],
                ["content": "User builds Asky as a SwiftUI macOS assistant", "file": "projects.md"]
            ]
        ])
        #expect(batch.status == .completed)
        #expect(mutations.count == 1)
        #expect(batch.output?["count"]?.numberValue == 3)
        #expect(batch.output?["file"]?.stringValue == "MEMORY.md")
        #expect(batch.output?["files"]?.arrayValue?.compactMap(\.stringValue) == ["MEMORY.md", "projects.md"])
        #expect(batch.output?["items"]?.arrayValue?.count == 3)
        #expect(batch.readback?["saved"]?.boolValue == true)
        #expect(m.read().contains("- Fact: User works as a designer at eSign UED"))
        #expect(m.read("projects.md").contains("- Fact: In PM Agent user turns PRDs into HTML prototypes"))
        #expect(m.read("projects.md").contains("- Fact: User builds Asky as a SwiftUI macOS assistant"))

        let sameFile = await call(svc, "memory_save", [
            "file": "habits",
            "description": "Work habits",
            "items": [
                ["content": "User prefers morning deep work"],
                ["content": "User avoids meetings before 10am"]
            ]
        ])
        #expect(sameFile.status == .completed)
        #expect(sameFile.output?["file"]?.stringValue == "habits.md")
        #expect(m.read("habits.md").contains("- Prefers: User prefers morning deep work"))
        #expect(m.read("habits.md").contains("- Fact: User avoids meetings before 10am"))

        let atomicFail = await call(svc, "memory_save", [
            "items": [
                ["content": "Should not be written when later item fails", "file": "atomic"],
                ["content": "Bad target", "file": "../escape"]
            ]
        ])
        #expect(atomicFail.error?.code == .invalidArguments)
        #expect(m.read("atomic.md").isEmpty)

        let empty = await call(svc, "memory_save", ["items": []])
        #expect(empty.error?.code == .invalidArguments)
    }
}
