import Foundation
import Testing
import Contracts
import ToolService
@testable import AgentHost

private actor OutcomeScript {
    enum Step: Sendable {
        case reply(NativeCompletion)
        case fail(NativeModelError)
    }
    var requests: [JSONValue] = []
    var steps: [Step]
    init(_ steps: [Step]) { self.steps = steps }
    func respond(_ request: URLRequest, delta: @Sendable (String) -> Void) throws -> NativeCompletion {
        requests.append(try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody)))
        let step = steps.removeFirst()
        switch step {
        case .reply(let reply):
            delta(reply.text)
            return reply
        case .fail(let error):
            throw error
        }
    }
}

private func toolCall(_ name: String, _ arguments: JSONValue = [:], id: String) -> JSONValue {
    [
        "id": .string(id),
        "type": "function",
        "function": [
            "name": .string(name),
            "arguments": .string(String(decoding: arguments.canonicalData(), as: UTF8.self))
        ]
    ]
}

private func collectEvents(_ host: AgentHost, _ request: AgentRequest) async -> [AgentEvent] {
    var events: [AgentEvent] = []
    for await event in await host.submit(request) { events.append(event) }
    return events
}

@Suite(.timeLimit(.minutes(1))) struct NativeContextCompactorTests {
    @Test func decoderParsesPromptTokensAcrossProviderFormats() throws {
        var openAI = NativeCompletionDecoder()
        _ = try openAI.consume([
            "choices": [["delta": ["content": "ok"], "finish_reason": "stop"]],
            "usage": ["prompt_tokens": 12_345]
        ])
        #expect(try openAI.result().promptTokens == 12_345)

        var deepSeek = NativeCompletionDecoder()
        _ = try deepSeek.consume([
            "choices": [["delta": ["content": "ok"], "finish_reason": "stop"]],
            "usage": ["prompt_cache_hit_tokens": 8_000, "prompt_cache_miss_tokens": 2_500]
        ])
        #expect(try deepSeek.result().promptTokens == 10_500)

        var anthropic = NativeCompletionDecoder()
        _ = try anthropic.consume([
            "choices": [["delta": ["content": "ok"], "finish_reason": "stop"]],
            "usage": ["input_tokens": 1_000, "cache_read_input_tokens": 5_000, "cache_creation_input_tokens": 500]
        ])
        #expect(try anthropic.result().promptTokens == 6_500)
    }

    @Test func sequentialNonWebToolBudgetPreservesPrefixAndVerificationStates() {
        let bigBody = String(repeating: "数", count: 10_000) // ~30 KB UTF-8
        let firstFour: [JSONValue] = [
            ["role": "user", "content": "查询备忘录"],
            ["role": "assistant", "content": "", "tool_calls": [toolCall("notes_read", id: "n1")]],
            ["role": "tool", "tool_call_id": "n1", "content": .string("{\"status\":\"succeeded\",\"output\":{\"text\":\"\(bigBody)\"}}")],
            ["role": "assistant", "content": "", "tool_calls": [toolCall("notes_write", id: "n2")]],
            ["role": "tool", "tool_call_id": "n2", "content": .string("{\"status\":\"pendingVerification\",\"output\":{\"text\":\"\(bigBody)\"}}")]
        ]
        let projectedFirst = NativeContextCompactor.projectForRequest(firstFour)
        let withExtra = firstFour + [
            ["role": "assistant", "content": "", "tool_calls": [toolCall("notes_read", id: "n3")]],
            ["role": "tool", "tool_call_id": "n3", "content": .string("{\"status\":\"succeeded\",\"output\":{\"text\":\"\(bigBody)\"}}")]
        ]
        let projectedWithExtra = NativeContextCompactor.projectForRequest(withExtra)

        // Earlier tool projections stay byte-identical so prompt prefix caching is preserved.
        #expect(Array(projectedWithExtra.prefix(firstFour.count)) == projectedFirst)
        // First read tool was bounded; pendingVerification write result was NOT truncated.
        let n1 = projectedFirst[2]["content"]?.stringValue ?? ""
        #expect(n1.contains("\"contextTruncated\":true"))
        #expect(n1.utf8.count < bigBody.utf8.count)
        #expect(projectedFirst[4]["content"]?.stringValue?.contains("pendingVerification") == true)
        #expect(projectedFirst[4]["content"]?.stringValue?.contains("contextTruncated") == false)
    }

    @Test func singleTurnToolChainCompactsOnPromptTokenThresholdAndPreservesOriginalRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = OutcomeScript([
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "1"], id: "c1")], promptTokens: 20_000)),
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "2"], id: "c2")], promptTokens: 50_000)),
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "3"], id: "c3")], promptTokens: 100_000)),
            // Compaction call (triggered because promptTokens >= 96_000 and 3 tool groups exist)
            .reply(NativeCompletion(text: "## 用户目标与约束\n整理三份会议记录\n## 已核实事实与关键标识\n已完成 id=1")),
            // Final reply after compaction
            .reply(NativeCompletion(text: "三份会议记录已整理完毕。"))
        ])
        let toolDef = ToolDefinition(name: "notes_read", summary: "read note", source: .notes, effect: .read,
                                     confirmation: .never, externallyExposable: false)
        let storage = AgentSessionStorage(root: root)
        let agent = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient(transport: { req, delta in try await script.respond(req, delta: delta) })) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [toolDef] },
            toolHandler: { req in
                ExecutionResult(requestID: req.requestID, status: .completed, output: ["note": .string(String(repeating: "甲", count: 800))])
            }
        )
        let events = await collectEvents(agent, AgentRequest(sessionID: "single-turn", taskID: "t1", text: "请帮我核对三份会议记录的截止日期"))
        await agent.shutdown()

        #expect(events.contains(.taskState(taskID: "t1", .compacting)))
        #expect(events.contains(.message(taskID: "t1", "三份会议记录已整理完毕。")))
        let requests = await script.requests
        try #require(requests.count == 5)
        // Request 3 (index 3) is the compaction call (tools omitted).
        #expect(requests[3]["tools"] == nil)
        // Request 4 (index 4) starts with system + compacted user handoff containing verbatim original prompt + last 2 tool groups.
        let finalMessages = try #require(requests[4]["messages"]?.arrayValue)
        let handoff = try #require(finalMessages[1]["content"]?.stringValue)
        #expect(finalMessages[1]["role"] == "user")
        #expect(handoff.contains("请帮我核对三份会议记录的截止日期"))
        #expect(handoff.contains("已完成 id=1"))
        // Last two tool calls (c2, c3) remain intact and paired.
        let remainingToolIDs = finalMessages.compactMap { $0["role"] == "tool" ? $0["tool_call_id"]?.stringValue : nil }
        #expect(remainingToolIDs == ["c2", "c3"])
    }

    @Test func reactiveFallbackFoldsOlderToolOutputsWithoutLLMCompaction() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = OutcomeScript([
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "1"], id: "c1")])),
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "2"], id: "c2")])),
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "3"], id: "c3")])),
            // Provider rejects with contextTooLong; Tier 1 zero-cost fold should recover without LLM compaction.
            .fail(.failure(.contextTooLong)),
            .reply(NativeCompletion(text: "降级折叠后顺利完成。"))
        ])
        let toolDef = ToolDefinition(name: "notes_read", summary: "read note", source: .notes, effect: .read,
                                     confirmation: .never, externallyExposable: false)
        let storage = AgentSessionStorage(root: root)
        let agent = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient(transport: { req, delta in try await script.respond(req, delta: delta) })) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [toolDef] },
            toolHandler: { req in
                ExecutionResult(requestID: req.requestID, status: .completed, output: ["note": .string(String(repeating: "乙", count: 1_000))])
            }
        )
        let events = await collectEvents(agent, AgentRequest(sessionID: "reactive-fold", taskID: "t2", text: "汇总记录"))
        await agent.shutdown()

        #expect(!events.contains(.taskState(taskID: "t2", .compacting)))
        #expect(events.contains(.message(taskID: "t2", "降级折叠后顺利完成。")))
        let requests = await script.requests
        try #require(requests.count == 5)
        let retriedMessages = try #require(requests[4]["messages"]?.arrayValue)
        let firstToolContent = retriedMessages.first { $0["tool_call_id"] == "c1" }?["content"]?.stringValue ?? ""
        #expect(firstToolContent.contains("\"folded\":true"))
        let latestToolContent = retriedMessages.first { $0["tool_call_id"] == "c3" }?["content"]?.stringValue ?? ""
        #expect(!latestToolContent.contains("\"folded\":true"))
    }

    @Test func reactiveFallbackEscalatesToLLMCompactionWhenFoldingIsNotEnough() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = OutcomeScript([
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "1"], id: "c1")])),
            .reply(NativeCompletion(calls: [toolCall("notes_read", ["id": "2"], id: "c2")])),
            // Only 2 tool groups so Tier 1 fold (keepRecentGroups: 2) cannot shrink; escalates to Tier 2 LLM compaction (aggressive keepGroups: 1).
            .fail(.failure(.contextTooLong)),
            .reply(NativeCompletion(text: "## 用户目标与约束\n核对记录\n## 已核实事实与关键标识\nc1 已读取")),
            .reply(NativeCompletion(text: "摘要兜底后回复成功。"))
        ])
        let toolDef = ToolDefinition(name: "notes_read", summary: "read note", source: .notes, effect: .read,
                                     confirmation: .never, externallyExposable: false)
        let storage = AgentSessionStorage(root: root)
        let agent = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient(transport: { req, delta in try await script.respond(req, delta: delta) })) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [toolDef] },
            toolHandler: { req in
                ExecutionResult(requestID: req.requestID, status: .completed, output: ["note": .string(String(repeating: "丙", count: 800))])
            }
        )
        let events = await collectEvents(agent, AgentRequest(sessionID: "reactive-llm", taskID: "t3", text: "核对两条记录"))
        await agent.shutdown()

        #expect(events.contains(.taskState(taskID: "t3", .compacting)))
        #expect(events.contains(.message(taskID: "t3", "摘要兜底后回复成功。")))
        let requests = await script.requests
        try #require(requests.count == 5)
        #expect(requests[3]["tools"] == nil)
        let finalMessages = try #require(requests[4]["messages"]?.arrayValue)
        let remainingToolIDs = finalMessages.compactMap { $0["role"] == "tool" ? $0["tool_call_id"]?.stringValue : nil }
        #expect(remainingToolIDs == ["c2"])
    }
}
