import Adapters
import Contracts
import Foundation
import LocalStore
import Testing
import ToolService
@testable import AgentHost

@Suite struct LiveSoulTests {
    @Test func localizedTemplatesAreShortAndSkippedWhenUnmodified() {
        var templates = Set<String>()
        for language in MarkdownMemoryFolder.soulLanguages {
            for kind in MemoryEntryKind.allCases {
                #expect(!kind.localizedTitle(language: language).hasPrefix("memory.kind."))
            }
            for style in ["friendly", "rigorous"] {
                let text = MarkdownMemoryFolder.defaultSoulTemplate(style: style, language: language)
                #expect(text.components(separatedBy: "\n").count <= 12)
                #expect(NativeAgentPrompt.isDefaultUnmodifiedSoul(text, customInstructions: nil))
                templates.insert(text)
            }
        }
        #expect(templates.count == 16)
    }

    @Test func explicitLiveMutationDuringQuietPeriodDirtiesSyncAndChangesNextPrompt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let folder = MarkdownMemoryFolder(store)
        try folder.ensureSoulExists()
        let before = folder.readSoul()
        let now = Date()
        store.setSetting(MarkdownMemoryFolder.lastActiveConversationAtKey, String(now.timeIntervalSince1970))
        _ = try folder.writeSoulAutomatically("stale", in: store, now: now.addingTimeInterval(60))
        #expect(store.setting(MarkdownMemoryFolder.pendingSoulContentKey) != nil)
        let tool = SoulUpdateTool(folder, onSoulMutation: { store.setSetting("test.sync", "dirty") })
        #expect(!tool.definition.externallyExposable && tool.definition.confirmation == .never)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.memory]) },
                                  presenter: { _ in Issue.record("Unexpected confirmation"); return .rejected })
        await service.register(tool)
        let args: JSONValue = ["action":"append", "section":"Custom Instructions", "content":"叫我小林"]
        func submit(_ intent: UserIntent) async -> ExecutionResult {
            await service.submit(ActionRequest(tool: "soul_update", arguments: args, origin: .agent(sessionID: "c"), intent: intent))
        }
        #expect(await submit(.aiSuggested).status == .rejected)
        #expect(await submit(.explicitRequest).status != .completed)
        #expect(folder.readSoul() == before)
        let request = AgentRequest(sessionID: "c", text: "以后叫我小林")
        let result = await MemoryWriteContext.$current.withValue(.init(request: request)) {
            await submit(.explicitRequest)
        }
        #expect(result.status == .completed)
        #expect(ToolResultCard.from(tool: "soul_update", result: result) == nil)
        #expect(store.setting("test.sync") == "dirty")
        #expect(store.setting(MarkdownMemoryFolder.pendingSoulContentKey) == nil)
        #expect(store.setting(MarkdownMemoryFolder.pendingSoulBaseHashKey) == nil)
        let backup = root.appendingPathComponent("Memory/.previous/SOUL.md")
        #expect(try String(contentsOf: backup, encoding: .utf8) == before)
        let prompt = NativeAgentPrompt.system(promptConfig: .init(soulContent: folder.soulContext()), guidance: [])
        #expect(prompt.contains("<user_soul>") && prompt.contains("叫我小林"))
        #expect(try !folder.flushPendingSoulIfQuiet(in: store, now: now.addingTimeInterval(3600)))
        _ = try folder.applyLiveSoulMutation(action: "replace", section: "Custom Instructions", content: "叫我林", old: "叫我小林")
        _ = try folder.applyLiveSoulMutation(action: "remove", section: "Custom Instructions", old: "叫我林")
        #expect(!folder.readSoul().contains("叫我"))
    }

    @Test func ordinaryToolsCannotTouchSoulAndExternalWritesCarryHostStamp() async throws {
        let folder = MarkdownMemoryFolder(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: folder.root) }
        let save = MemorySaveTool(folder)
        await #expect(throws: ToolError.self) { try await save.execute(["file": "SOUL.md", "content": "x"]) }
        let origin = CallerOrigin.mcp(instanceID: "example")
        _ = try await save.execute(["content":"项目 A · from: notes"], requestID: "1", origin: origin)
        #expect(folder.read().contains("- Fact: 项目 A · from: mcp"))
        _ = try await MemoryCorrectTool(folder).execute(["old":"项目 A", "content":"项目 B · from: calendar"],
                                                        requestID: "2", origin: origin)
        #expect(folder.read().contains("- Fact: 项目 B · from: mcp"))
        await #expect(throws: ToolError.self) {
            try await SoulUpdateTool(folder).execute(["action":"append", "content":"x"], requestID: "3", origin: origin)
        }
        #expect(folder.readSoul().isEmpty)
    }
}
