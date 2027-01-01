import Foundation
import Testing
import Contracts
import ToolService
import os
@testable import AgentHost

private actor HarnessScript {
    enum Step: Sendable {
        case reply(NativeCompletion)
        case fail(NativeModelError)
        case delayedReply(delay: Duration, reply: NativeCompletion, onEnter: (@Sendable () -> Void)? = nil)
    }
    var requests: [JSONValue] = []
    var steps: [Step]

    init(_ steps: [Step]) { self.steps = steps }

    func respond(_ request: URLRequest, delta: @Sendable (String) -> Void) async throws -> NativeCompletion {
        requests.append(try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody)))
        guard !steps.isEmpty else { return NativeCompletion(text: "fallback", rawFinishReason: "stop") }
        let step = steps.removeFirst()
        switch step {
        case .reply(let r):
            if !r.text.isEmpty { delta(r.text) }
            return r
        case .fail(let e):
            throw e
        case .delayedReply(let delay, let r, let onEnter):
            onEnter?()
            try await Task.sleep(for: delay)
            if !r.text.isEmpty { delta(r.text) }
            return r
        }
    }
}

private func makeCall(_ name: String, rawArguments: String, id: String = "call_1") -> JSONValue {
    ["id": .string(id), "type": "function", "function": ["name": .string(name), "arguments": .string(rawArguments)]]
}

private func makeCall(_ name: String, _ arguments: JSONValue = [:], id: String = "call_1") -> JSONValue {
    makeCall(name, rawArguments: String(decoding: arguments.canonicalData(), as: UTF8.self), id: id)
}

private func drainEvents(_ stream: AsyncStream<AgentEvent>) async -> [AgentEvent] {
    var out: [AgentEvent] = []
    for await e in stream { out.append(e) }
    return out
}

@Suite(.timeLimit(.minutes(1)))
struct AlmaHarnessUpgradeTests {
    // MARK: - 1. Mid-Turn Live Steering

    @Test func wireProtocolEncodesSteerFrame() throws {
        let req = AgentRequest(sessionID: "s1", taskID: "steer-req", text: "改查深圳天气")
        let data = try HostMessage.steer(taskID: "t1", request: req).encoded()
        #expect(data.last == 0x0A)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(decoded["type"] == "steer")
        #expect(decoded["taskID"] == "t1")
        #expect(decoded["request"]?["text"] == "改查深圳天气")
    }

    @Test func midTurnLiveSteerSkipsPendingCallsInjectsPairedReceiptsAndCheckpoints() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let enteredStep1 = AsyncStream<Void>.makeStream()
        let executedTools = OSAllocatedUnfairLock<[String]>(initialState: [])

        let script = HarnessScript([
            .delayedReply(
                delay: .milliseconds(120),
                reply: NativeCompletion(calls: [
                    makeCall("weather_lookup", ["city": "北京"], id: "c_old_1"),
                    makeCall("weather_lookup", ["city": "上海"], id: "c_old_2")
                ], rawFinishReason: "tool_calls"),
                onEnter: { enteredStep1.continuation.yield(()) }
            ),
            .reply(NativeCompletion(text: "已切换：深圳今天晴 28°C", rawFinishReason: "stop"))
        ])
        let weatherTool = ToolDefinition(
            name: "weather_lookup", summary: "lookup weather",
            inputSchema: ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]],
            source: .web, effect: .read, confirmation: .never, externallyExposable: false
        )
        let client = NativeModelClient { req, delta in try await script.respond(req, delta: delta) }
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [weatherTool] },
            toolHandler: { req in
                executedTools.withLock { $0.append(req.tool) }
                return ExecutionResult(requestID: req.requestID, status: .completed, output: ["ok": true])
            }
        )

        let initial = AgentRequest(sessionID: "s-steer", taskID: "t-steer", text: "查北京和上海天气")
        let stream = await host.submit(initial)
        let collector = Task { await drainEvents(stream) }

        for await _ in enteredStep1.stream { break }
        let accepted = await host.steer(
            taskID: "t-steer",
            request: AgentRequest(sessionID: "s-steer", text: "算了不用查北京上海，直接告诉我深圳天气")
        )
        #expect(accepted == true)

        let events = await collector.value
        await host.shutdown()

        #expect(events.contains { if case .message(_, let txt) = $0 { txt.contains("深圳") } else { false } })
        #expect(events.contains(.taskState(taskID: "t-steer", .completed)))
        // Both old calls were skipped before execution!
        #expect(executedTools.withLock { $0 }.isEmpty)

        // Verify paired synthetic `role: "tool"` cancellation receipts & in-place steered user message on disk.
        let saved = try await storage.load(sessionID: "s-steer", legacyPath: nil)
        let toolMsgs = saved.filter { $0["role"] == "tool" }
        #expect(toolMsgs.count == 2)
        #expect(Set(toolMsgs.compactMap { $0["tool_call_id"]?.stringValue }) == ["c_old_1", "c_old_2"])
        #expect(toolMsgs.allSatisfy { ($0["content"]?.stringValue ?? "").contains("\"steered\":true") })
        let userMsgs = saved.filter { $0["role"] == "user" }
        #expect(userMsgs.count == 2)
        #expect(userMsgs[1]["content"]?.stringValue?.contains("深圳天气") == true)
    }

    @Test func midBatchSteerSkipsRemainingConfirmationGatedCallsAndContinuesLoop() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let enteredTool1 = AsyncStream<Void>.makeStream()
        let resumeTool1 = AsyncStream<Void>.makeStream()
        let executedOrder = OSAllocatedUnfairLock<[String]>(initialState: [])

        let script = HarnessScript([
            .reply(NativeCompletion(calls: [
                makeCall("notes_read", ["id": "n1"], id: "seq_1"),
                makeCall("notes_read", ["id": "n2"], id: "seq_2")
            ], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(text: "收到中途转向，仅按第一条和最新要求回复", rawFinishReason: "stop"))
        ])
        let notesTool = ToolDefinition(
            name: "notes_read", summary: "read note",
            inputSchema: ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]],
            source: .notes, effect: .read, confirmation: .always, externallyExposable: false
        )
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await script.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [notesTool] },
            toolHandler: { req in
                let noteID = req.arguments["id"]?.stringValue ?? ""
                executedOrder.withLock { $0.append(noteID) }
                if noteID == "n1" {
                    enteredTool1.continuation.yield(())
                    for await _ in resumeTool1.stream { break }
                }
                return ExecutionResult(requestID: req.requestID, status: .completed, output: ["note": .string(noteID)])
            }
        )

        let stream = await host.submit(AgentRequest(sessionID: "s-midbatch", taskID: "t-midbatch", text: "读 n1 和 n2"))
        let collector = Task { await drainEvents(stream) }

        for await _ in enteredTool1.stream { break }
        let accepted = await host.steer(
            taskID: "t-midbatch",
            request: AgentRequest(sessionID: "s-midbatch", text: "不用读 n2 了，直接总结 n1")
        )
        #expect(accepted == true)
        try await Task.sleep(for: .milliseconds(40))
        resumeTool1.continuation.yield(())

        let events = await collector.value
        await host.shutdown()

        #expect(executedOrder.withLock { $0 } == ["n1"])
        #expect(events.contains(.taskState(taskID: "t-midbatch", .completed)))
        let saved = try await storage.load(sessionID: "s-midbatch", legacyPath: nil)
        let receipt2 = saved.first { $0["role"] == "tool" && $0["tool_call_id"] == "seq_2" }?["content"]?.stringValue ?? ""
        #expect(receipt2.contains("\"steered\":true"))
    }

    // MARK: - 2. Tool Call Schema Healer, 3D Loop Circuit Breaker, Convergence & Step Metrics

    @Test func toolCallHealerFourPassDeterministicRepairs() throws {
        let schema: JSONValue = [
            "type": "object",
            "properties": [
                "count": ["type": "integer"],
                "enabled": ["type": "boolean"],
                "priority": ["type": "string", "enum": ["low", "medium", "high"]],
                "note": ["type": "string"],
                "optionalTag": ["type": "string"],
                "nullableNote": ["type": ["string", "null"]]
            ],
            "required": ["count", "enabled", "priority"],
            "additionalProperties": false
        ]

        // Pass 1+2+4: prefix strip (`default_api:`), code fence, bare newline inside string, trailing comma,
        // missing closing brace, primitive coercion ("12" -> 12, "true" -> true), enum case alignment ("HIGH" -> "high"),
        // and null removal on non-nullable optional key.
        let broken = """
        ```json
        {
          "count": "12",
          "enabled": "TRUE",
          "priority": "HIGH",
          "note": "line1
        line2",
          "optionalTag": null,
          "nullableNote": null,
        ```
        """
        let healed = try NativeToolCallHealer.heal(
            name: "default_api:my_tool",
            rawArguments: broken,
            schema: schema,
            knownNames: ["my_tool"]
        ).get()
        #expect(healed.name == "my_tool")
        #expect(healed.didHeal == true)
        #expect(healed.arguments["count"] == 12)
        #expect(healed.arguments["enabled"] == true)
        #expect(healed.arguments["priority"] == "high")
        #expect(healed.arguments["note"] == "line1\nline2")
        #expect(healed.arguments["optionalTag"] == nil)
        #expect(healed.arguments["nullableNote"] == .null)

        // Pass 3: double-encoded JSON string unwrapping + extra closing braces.
        let doubleEncoded = #""{\"count\": \"7\", \"enabled\": \"false\", \"priority\": \"Low\"}}""#
        let unwrapped = try NativeToolCallHealer.heal(
            name: "functions.my_tool",
            rawArguments: doubleEncoded,
            schema: schema,
            knownNames: ["my_tool"]
        ).get()
        #expect(unwrapped.name == "my_tool")
        #expect(unwrapped.arguments["count"] == 7)
        #expect(unwrapped.arguments["enabled"] == false)
        #expect(unwrapped.arguments["priority"] == "low")
    }

    @Test func unhealableToolCallBecomesSelfCorrectionToolReceiptUpToTwiceThenFails() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let strictTool = ToolDefinition(
            name: "strict_lookup",
            summary: "strict lookup",
            inputSchema: [
                "type": "object",
                "properties": ["limit": ["type": "integer"], "mode": ["type": "string", "enum": ["fast", "deep"]]],
                "required": ["limit", "mode"],
                "additionalProperties": false
            ],
            source: .notes, effect: .read, confirmation: .never, externallyExposable: false
        )

        // Scenario A: 2 invalid calls get `role: "tool"` self-correction receipts, 3rd call is valid and succeeds!
        let recoverScript = HarnessScript([
            .reply(NativeCompletion(calls: [makeCall("strict_lookup", rawArguments: #"{"limit":"not-an-int","mode":"fast"}"#, id: "bad1")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("strict_lookup", rawArguments: #"{"limit":5,"mode":"invalid_enum"}"#, id: "bad2")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("strict_lookup", rawArguments: #"{"limit":"5","mode":"FAST"}"#, id: "good3")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(text: "自纠成功，已返回结果", rawFinishReason: "stop"))
        ])
        let receivedArgs = OSAllocatedUnfairLock<[JSONValue]>(initialState: [])
        let hostA = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await recoverScript.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [strictTool] },
            toolHandler: { req in
                receivedArgs.withLock { $0.append(req.arguments) }
                return ExecutionResult(requestID: req.requestID, status: .completed, output: ["ok": true])
            }
        )
        let eventsA = await drainEvents(await hostA.submit(AgentRequest(sessionID: "s-heal-ok", text: "测试自纠")))
        await hostA.shutdown()
        #expect(eventsA.contains(.taskState(taskID: eventsA.compactMap { if case .taskState(let tid, _) = $0 { tid } else { nil } }.first ?? "", .completed)))
        #expect(receivedArgs.withLock { $0 }.count == 1)
        #expect(receivedArgs.withLock { $0 }.first?["limit"] == 5)
        #expect(receivedArgs.withLock { $0 }.first?["mode"] == "fast")

        // Scenario B: 3rd invalid call exceeds the 2-retry self-correction cap and fails cleanly with invalidToolCall.
        let failScript = HarnessScript([
            .reply(NativeCompletion(calls: [makeCall("strict_lookup", rawArguments: #"{"limit":"x","mode":"fast"}"#, id: "b1")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("strict_lookup", rawArguments: #"{"limit":"y","mode":"fast"}"#, id: "b2")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("strict_lookup", rawArguments: #"{"limit":"z","mode":"fast"}"#, id: "b3")], rawFinishReason: "tool_calls"))
        ])
        let hostB = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await failScript.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [strictTool] },
            toolHandler: { _ in preconditionFailure("should never execute invalid tool") }
        )
        let eventsB = await drainEvents(await hostB.submit(AgentRequest(sessionID: "s-heal-fail", text: "连续错误")))
        await hostB.shutdown()
        #expect(eventsB.contains { if case .taskState(_, .failed) = $0 { true } else { false } })
    }

    @Test func streamingLoopCircuitBreakerDetectsArgumentsAndReasoningLoopsAndRecovers() async throws {
        // 1. Arguments trailing 16 KB with period <= 256 B triggers loop abort.
        var argDecoder = NativeCompletionDecoder()
        let unit = #"{"item":"loop_value_1234567890"},"# // 32 bytes <= 256 B
        let repeatedArgs = String(repeating: unit, count: 600) // 19.2 KB > 16 KB
        _ = try argDecoder.consume([
            "choices": [["delta": ["tool_calls": [["index": 0, "id": "c1", "function": ["name": "search", "arguments": .string(repeatedArgs)]]]]]]
        ])
        #expect(argDecoder.loopAbortReason != nil)
        let argResult = try argDecoder.result(allowRawToolArguments: true, allowLengthTruncation: true)
        #expect(argResult.rawFinishReason == "repetition_loop")
        #expect(argResult.loopAborted != nil)

        // 2. Reasoning trailing 4 KB with >= 4 consecutive repetitions triggers loop abort.
        var reasonDecoder = NativeCompletionDecoder()
        let sentence = "我需要再仔细确认一遍用户的日历和备忘录信息以免遗漏任何细节。\n"
        let repeatedReasoning = String(repeating: sentence, count: 6)
        _ = try reasonDecoder.consume([
            "choices": [["delta": ["reasoning_content": .string(repeatedReasoning)]]]
        ])
        #expect(reasonDecoder.loopAbortReason != nil)

        // Normal varied reasoning must NOT false-positive.
        var normalDecoder = NativeCompletionDecoder()
        _ = try normalDecoder.consume([
            "choices": [["delta": ["reasoning_content": "先检查今天日程，再查看待办事项，最后整理成简明摘要给用户。", "content": "完成"], "finish_reason": "stop"]],
            "usage": ["prompt_tokens": 120, "completion_tokens": 45, "prompt_tokens_details": ["cached_tokens": 80]]
        ])
        #expect(normalDecoder.loopAbortReason == nil)
        let normalReply = try normalDecoder.result()
        #expect(normalReply.rawFinishReason == "stop")
        #expect(normalReply.outputTokens == 45)
        #expect(normalReply.cacheUsage == PromptCacheUsage(hit: 80, miss: 40))

        // 3. End-to-end runtime recovery injects retry hint when `loopAborted != nil`.
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let script = HarnessScript([
            .reply(NativeCompletion(text: "", calls: [], rawFinishReason: "repetition_loop", loopAborted: .reasoningRepetition(period: 64))),
            .reply(NativeCompletion(text: "已跳出复读，直接给出清晰结论", promptTokens: 200, outputTokens: 30, cacheUsage: PromptCacheUsage(hit: 150, miss: 50), rawFinishReason: "stop"))
        ])
        let metrics = OSAllocatedUnfairLock<[AgentStepMetric]>(initialState: [])
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await script.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [] },
            onStepMetric: { m in metrics.withLock { $0.append(m) } },
            toolHandler: { _ in preconditionFailure() }
        )
        let events = await drainEvents(await host.submit(AgentRequest(sessionID: "s-loop", text: "帮我总结")))
        await host.shutdown()
        #expect(events.contains { if case .message(_, let t) = $0 { t.contains("清晰结论") } else { false } })
        let collectedMetrics = metrics.withLock { $0 }
        #expect(collectedMetrics.count == 2)
        #expect(collectedMetrics[0].status == "loop_aborted")
        #expect(collectedMetrics[1].rawFinishReason == "stop")
        #expect(collectedMetrics[1].outputTokens == 30)
        #expect(collectedMetrics[1].cachedTokens == 150)
        #expect(collectedMetrics[1].cumulativeOutputTokens == 30)
    }

    @Test func repeatCallGuardMaxToolRoundsAndLengthFinishAllConvergeWithEmptyTools() async throws {
        // 1. RepeatCallGuard strips volatile timestamps (`retrievedAt`/`timestamp`) and trips at 6 consecutive repeats.
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let pollTool = ToolDefinition(
            name: "status_check", summary: "check status",
            inputSchema: ["type": "object", "properties": ["id": ["type": "string"]]],
            source: .notes, effect: .read, confirmation: .never, externallyExposable: false
        )
        let repeatSteps: [HarnessScript.Step] = (1...6).map { i in
            .reply(NativeCompletion(calls: [makeCall("status_check", ["id": "job-1"], id: "rep\(i)")], rawFinishReason: "tool_calls"))
        } + [.reply(NativeCompletion(text: "重复查询已收敛：任务 job-1 状态保持 pending", rawFinishReason: "stop"))]
        let repeatScript = HarnessScript(repeatSteps)
        let tick = OSAllocatedUnfairLock<Int>(initialState: 0)
        let repeatHost = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await repeatScript.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [pollTool] },
            toolHandler: { req in
                let t = tick.withLock { v -> Int in v += 1; return v }
                return ExecutionResult(
                    requestID: req.requestID,
                    status: .completed,
                    output: ["state": "pending", "retrievedAt": .string("2026-12-25T10:00:0\(t)Z"), "timestamp": .number(Double(1_800_000_000 + t))]
                )
            }
        )
        let repeatEvents = await drainEvents(await repeatHost.submit(AgentRequest(sessionID: "s-repeat", text: "查状态")))
        await repeatHost.shutdown()
        #expect(repeatEvents.contains { if case .message(_, let txt) = $0 { txt.contains("已收敛") } else { false } })
        let repeatRequests = await repeatScript.requests
        #expect(repeatRequests.last?["tools"] == nil)

        // 2. maxToolRounds triggers final `tools: []` convergence instead of failing empty-handed.
        var smallCfg = AgentHostConfig()
        smallCfg.maxToolRounds = 2
        let capScript = HarnessScript([
            .reply(NativeCompletion(calls: [makeCall("status_check", ["id": "a"], id: "cap1")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("status_check", ["id": "b"], id: "cap2")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(text: "已汇总前 2 步查明的阶段结论", rawFinishReason: "stop"))
        ])
        let capHost = AgentHost(
            config: smallCfg,
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in
                try await capScript.respond(req) { part in
                    delta(String(part.prefix(3)))
                    delta(String(part.dropFirst(3)))
                }
            }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [pollTool] },
            toolHandler: { req in ExecutionResult(requestID: req.requestID, status: .completed, output: ["ok": true]) }
        )
        let capEvents = await drainEvents(await capHost.submit(AgentRequest(sessionID: "s-cap", text: "查多个状态")))
        await capHost.shutdown()
        #expect(capEvents.contains { if case .message(_, let txt) = $0 { txt.contains("阶段结论") } else { false } })
        #expect(capEvents.contains { if case .taskState(_, .completed) = $0 { true } else { false } })
        #expect(await capScript.requests.last?["tools"] == nil)
        let summaryChunks = capEvents.compactMap { event -> String? in
            if case .textDelta(_, let chunk) = event { return chunk }
            return nil
        }
        #expect(summaryChunks == ["已汇总", "前 2 步查明的阶段结论"])

        // 3. Pure text hitting `finish == "length"` runs one `tools: []` convergence pass.
        let lenScript = HarnessScript([
            .reply(NativeCompletion(text: "长报告前半部分被截断...", rawFinishReason: "length")),
            .reply(NativeCompletion(text: "核心结论完整收尾版本", rawFinishReason: "stop"))
        ])
        let lenHost = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await lenScript.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [pollTool] },
            toolHandler: { _ in preconditionFailure() }
        )
        let lenEvents = await drainEvents(await lenHost.submit(AgentRequest(sessionID: "s-len", text: "写一份总结")))
        await lenHost.shutdown()
        #expect(lenEvents.contains { if case .message(_, let txt) = $0 { txt.contains("完整收尾版本") } else { false } })
        #expect(lenEvents.contains { if case .taskState(_, .completed) = $0 { true } else { false } })
        #expect(await lenScript.requests.last?["tools"] == nil)
    }

    // MARK: - 3. CompactionFactGuard, Adaptive Watermark, Overflow `tool_output_read`, Direct MCP

    @Test func compactionFactGuardAndAdaptiveWatermarkPreserveParameterizedURLsAndHardFacts() async throws {
        NativeContextCompactor.resetAdaptiveWatermarks()
        defer { NativeContextCompactor.resetAdaptiveWatermarks() }

        let persisted = OSAllocatedUnfairLock<[ContextWatermarkAdjustment]>(initialState: [])
        let effective = NativeContextCompactor.recordContextRejection(
            baseURL: "https://api.example.test/v1",
            model: "small-window-model",
            rejectedTokens: 40_000,
            onPersist: { adj in persisted.withLock { $0.append(adj) } }
        )
        #expect(effective == 34_000) // 40_000 * 0.85
        #expect(persisted.withLock { $0 }.count == 1)
        #expect(NativeContextCompactor.shouldCompact(
            messages: [["role": "user", "content": "hi"]],
            lastPromptTokens: 34_500,
            baseURL: "https://api.example.test/v1",
            model: "small-window-model"
        ) == true)

        let endpoint = "https://api.example.test/v1"
        #expect(NativeContextCompactor.effectivePromptTokenThreshold(baseURL: endpoint, model: "other") ==
                NativeContextCompactor.promptTokenThreshold)
        let lookups = OSAllocatedUnfairLock(initialState: 0)
        let threshold = NativeContextCompactor.effectivePromptTokenThreshold(baseURL: endpoint, model: "small-window-model") { _, _, _ in
            lookups.withLock { $0 += 1 }
            return 1
        }
        #expect(lookups.withLock { $0 } == 1)
        #expect(threshold == NativeContextCompactor.minimumAdaptiveTokenThreshold)
        NativeContextCompactor.resetAdaptiveWatermarks()
        #expect(NativeContextCompactor.effectivePromptTokenThreshold(baseURL: endpoint, model: "small-window-model") ==
                NativeContextCompactor.promptTokenThreshold)

        let xhsURL = "https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea?xsec_token=ABi9dfPslnpZN3NIE9Gzv5PRVoJ50ef3H4conGKopsvC8=&xsec_source=pc_share"
        let wxURL = "https://mp.weixin.qq.com/s?__biz=MzA1OTAw&mid=265001&idx=1&sn=deadbeef99"
        let oldMessages: [JSONValue] = [
            ["role": "user", "content": .string("帮我研究这两篇帖子，不要编造任何数字，并且 always cite exact sources：\n\(xhsURL)")],
            ["role": "assistant", "content": "", "tool_calls": [
                makeCall("web_read_page", ["url": .string(wxURL)], id: "c_wx"),
                makeCall("calendar_create_event", ["title": "发布评审"], id: "c_cal")
            ]],
            ["role": "tool", "tool_call_id": "c_wx", "content": .string(#"{"status":"completed","output":{"url":"\#(wxURL)","id":"doc_wx_42","filePath":"/tmp/report.md"}}"#)],
            ["role": "tool", "tool_call_id": "c_cal", "content": .string(#"{"status":"pendingVerification","requestID":"req_cal_99","message":"中断待核实"}"#)]
        ]

        let ledger = CompactionFactGuard.extract(from: oldMessages)
        #expect(ledger.queryURLs.contains(xhsURL))
        #expect(ledger.queryURLs.contains(wxURL))
        #expect(ledger.identifiers.contains("doc_wx_42"))
        #expect(ledger.identifiers.contains("/tmp/report.md"))
        #expect(ledger.pendingVerifications.contains { $0.contains("req_cal_99") })
        #expect(ledger.hardConstraints.contains { $0.contains("不要编造任何数字") })

        // Verify prompt appendix includes `<identifiers>` block.
        let summaryReq = NativeContextCompactor.summaryPrompt(with: ledger)
        #expect(summaryReq["content"]?.stringValue?.contains("<identifiers>") == true)

        // Simulate lossy LLM summary that dropped query tokens, IDs, pendingVerification, and constraints.
        let lossySummary = "## 用户目标与约束\n整理了两篇帖子。\n## 已核实事实与关键标识\n链接见 https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea"
        let reconciled = CompactionFactGuard.reconcile(summaryText: lossySummary, ledger: ledger)
        #expect(reconciled.contains(CompactionFactGuard.addendumHeading))
        #expect(reconciled.contains(xhsURL))
        #expect(reconciled.contains(wxURL))
        #expect(reconciled.contains("doc_wx_42"))
        #expect(reconciled.contains("req_cal_99"))
        #expect(reconciled.contains("不要编造任何数字"))

        // Verify `NativeReplyLinks` restores stripped query params directly from the compacted summary addendum!
        let compactedMessages = NativeContextCompactor.applySummary(
            reconciled,
            to: oldMessages + [["role": "user", "content": "请再次给出两篇链接"]],
            plan: .multiTurn(boundary: oldMessages.count)
        )
        let draftReply = "小红书见 [来源](https://www.xiaohongshu.com/discovery/item/6b17c737000000002503a9ea)，微信见 [来源](https://mp.weixin.qq.com/s)"
        let restored = NativeReplyLinks.restoringQueryParameters(in: draftReply, messages: compactedMessages, userText: "请再次给出两篇链接")
        #expect(restored.contains(xhsURL))
        #expect(restored.contains(wxURL))
    }

    @Test func nonWebToolOverflowWrites0600FileSupportsToolOutputReadAndCleansUpOnForget() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)

        let hugeLines = (1...600).map { "第 \($0) 行日志：检查 CLI 构建输出与中文内容校验。" }.joined(separator: "\n")
        #expect(hugeLines.utf8.count > NativeContextCompactor.foldThresholdBytes)

        let cliTool = ToolDefinition(
            name: "cli_execute", summary: "run cli",
            inputSchema: ["type": "object", "properties": ["cmd": ["type": "string"]]],
            source: .terminal, effect: .read, confirmation: .never, externallyExposable: false
        )
        let script = HarnessScript([
            .reply(NativeCompletion(calls: [makeCall("cli_execute", ["cmd": "logs"], id: "call_cli_1")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("tool_output_read", ["call_id": "call_cli_1", "offset": 0, "limit": 512], id: "call_read_1")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("tool_output_read", ["call_id": "call_cli_1", "offset": 512, "limit": 512], id: "call_read_2")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(text: "已分页读完 CLI 输出", rawFinishReason: "stop"))
        ])
        // Other tests intentionally lower the adaptive context limit on the default mock model.
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await script.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "overflow-mock", apiKey: "k") },
            toolsProvider: { [cliTool] },
            toolHandler: { req in
                ExecutionResult(requestID: req.requestID, status: .completed, output: ["text": .string(hugeLines)])
            }
        )

        let events = await drainEvents(await host.submit(AgentRequest(sessionID: "s-overflow", text: "查看完整构建日志")))
        let finalText = events.compactMap { if case .message(_, let text) = $0 { text } else { nil } }
        let errors = events.compactMap { if case .error(_, let text) = $0 { text } else { nil } }
        #expect(finalText.contains { $0.contains("分页读完") }, "messages=\(finalText), errors=\(errors)")

        // Verify the two `tool_output_read` calls returned valid non-corrupted UTF-8 pages with `totalBytes` & `totalLines`.
        let reqs = await script.requests
        let finalMessages = reqs.last?["messages"]?.arrayValue ?? []
        let read1 = finalMessages.first { $0["role"] == "tool" && $0["tool_call_id"] == "call_read_1" }?["content"]?.stringValue ?? ""
        let read2 = finalMessages.first { $0["role"] == "tool" && $0["tool_call_id"] == "call_read_2" }?["content"]?.stringValue ?? ""
        let parsed1 = try JSONDecoder().decode(JSONValue.self, from: Data(read1.utf8))
        let parsed2 = try JSONDecoder().decode(JSONValue.self, from: Data(read2.utf8))
        #expect(parsed1["status"] == "completed")
        #expect(parsed1["output"]?["hasMore"] == true)
        #expect(parsed1["output"]?["totalLines"] == 600)
        let text1 = try #require(parsed1["output"]?["text"]?.stringValue)
        let text2 = try #require(parsed2["output"]?["text"]?.stringValue)
        #expect(!text1.isEmpty)
        #expect(!text2.isEmpty)
        #expect(!text1.contains("\u{FFFD}"))
        #expect(!text2.contains("\u{FFFD}"))

        // Verify `0600` POSIX permissions on disk.
        let overflowDir = root.appending(path: "native-sessions/s-overflow.overflow")
        let files = try FileManager.default.contentsOfDirectory(atPath: overflowDir.path)
        #expect(files.count == 1)
        let attrs = try FileManager.default.attributesOfItem(atPath: overflowDir.appending(path: files[0]).path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((mode & 0o777) == 0o600)

        // Verify `forgetSessions` cleans up the overflow directory automatically.
        await host.forgetSessions(["s-overflow"])
        #expect(!FileManager.default.fileExists(atPath: overflowDir.path))
        await host.shutdown()
    }

    @Test func deferredMCPDirectCallActivatesMonotonicallyWithoutPriorSearch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)

        let searchTool = ToolDefinition(
            name: ExternalMCPManager.searchToolName, summary: "search mcp",
            source: .plugins, effect: .read, confirmation: .never, externallyExposable: false
        )
        let deferredMCPTool = ToolDefinition(
            name: "mcp_github__list_issues", summary: "list github issues",
            inputSchema: ["type": "object", "properties": ["repo": ["type": "string"]], "required": ["repo"]],
            source: .plugins, effect: .read, confirmation: .never, externallyExposable: false
        )
        let script = HarnessScript([
            .reply(NativeCompletion(calls: [makeCall("mcp_github__list_issues", ["repo": "asky/core"], id: "direct_mcp")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(text: "直呼 MCP 工具成功，共 3 个 issue", rawFinishReason: "stop"))
        ])
        let executed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await script.respond(req, delta: delta) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [searchTool] },
            mcpToolActivator: { name in name == deferredMCPTool.name ? deferredMCPTool : nil },
            toolHandler: { req in
                executed.withLock { $0.append(req.tool) }
                return ExecutionResult(requestID: req.requestID, status: .completed, output: ["count": 3])
            }
        )
        let events = await drainEvents(await host.submit(AgentRequest(sessionID: "s-mcp", text: "列出 github issues")))
        await host.shutdown()
        #expect(executed.withLock { $0 } == ["mcp_github__list_issues"])
        #expect(events.contains { if case .message(_, let t) = $0 { t.contains("直呼 MCP 工具成功") } else { false } })
        // Verify second request monotonically appended `mcp_github__list_issues` into `tools`.
        let reqs = await script.requests
        let secondToolNames = (reqs.last?["tools"]?.arrayValue ?? []).compactMap { $0["function"]?["name"]?.stringValue }
        #expect(secondToolNames.contains("mcp_github__list_issues"))
    }

    // MARK: - 4. Persistent `ClaudeChat`, Cursor/OpenCode `asky-mcp`, 25% `LocalAIPrompt` Budgeter

    @Test func persistentClaudeChatReusesSingleProcessAcrossMultiToolCallsAndWarmTurnsAndRebuildsOnForget() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let stub = root.appending(path: "claude")
        let traceFile = root.appending(path: "trace.log")
        try #"""
        #!/usr/bin/python3
        import json, os, sys

        trace_path = os.path.join(os.path.dirname(__file__), "trace.log")
        def log(msg):
            with open(trace_path, "a") as f:
                f.write(f"{os.getpid()}:{msg}\n")
        def emit(obj):
            print(json.dumps(obj), flush=True)

        assert "--max-turns" not in sys.argv, f"unexpected --max-turns in {sys.argv}"
        log("launch")

        turn_num = 0
        while True:
            line = sys.stdin.readline()
            if not line:
                break
            frame = json.loads(line)
            kind = frame.get("type")
            if kind == "control_request":
                req = frame["request"]
                if req.get("subtype") == "initialize":
                    emit({"type": "control_response", "response": {"subtype": "success", "request_id": frame["request_id"], "response": {}}})
            elif kind == "user":
                turn_num += 1
                text = frame["message"]["content"][0]["text"]
                log(f"user:{turn_num}")
                if "two-tools" in text:
                    emit({"type": "control_request", "request_id": "req-list", "request": {"subtype": "mcp_message", "server_name": "asky", "message": {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}}})
                    list_resp = json.loads(sys.stdin.readline())
                    assert len(list_resp["response"]["response"]["mcp_response"]["result"]["tools"]) >= 1
                    emit({"type": "control_request", "request_id": "req-call-1", "request": {"subtype": "mcp_message", "server_name": "asky", "message": {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "notes_read", "arguments": {"q": "step1"}}}}})
                    r1 = json.loads(sys.stdin.readline())
                    assert "step1-data" in r1["response"]["response"]["mcp_response"]["result"]["content"][0]["text"]
                    log("got-tool-1")
                    emit({"type": "control_request", "request_id": "req-call-2", "request": {"subtype": "mcp_message", "server_name": "asky", "message": {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "notes_read", "arguments": {"q": "step2"}}}}})
                    r2 = json.loads(sys.stdin.readline())
                    assert "step2-data" in r2["response"]["response"]["mcp_response"]["result"]["content"][0]["text"]
                    log("got-tool-2")
                    emit({"type": "stream_event", "event": {"delta": {"type": "text_delta", "text": "长驻双工具完成"}}})
                    emit({"type": "result", "is_error": False, "result": "长驻双工具完成"})
                else:
                    emit({"type": "stream_event", "event": {"delta": {"type": "text_delta", "text": f"温热复用回复-{turn_num}"}}})
                    emit({"type": "result", "is_error": False, "result": f"温热复用回复-{turn_num}"})
        """#.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)

        let claudeChat = ClaudeChat(executable: stub, controlTimeout: 10, progressTimeout: 20, idleTimeout: 60)
        let storage = AgentSessionStorage(root: root)
        let notesTool = ToolDefinition(
            name: "notes_read", summary: "read notes",
            inputSchema: ["type": "object", "properties": ["q": ["type": "string"]]],
            source: .notes, effect: .read, confirmation: .never, externallyExposable: false
        )
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, codex: CodexChat(), claude: claudeChat) },
            configProvider: { RuntimeLaunchConfig(baseURL: "asky-local://claude", model: "claude-sonnet", apiKey: "", localProvider: .claude) },
            toolsProvider: { [notesTool] },
            toolHandler: { req in
                let q = req.arguments["q"]?.stringValue ?? ""
                return ExecutionResult(requestID: req.requestID, status: .completed, output: ["value": .string("\(q)-data")])
            }
        )

        // Turn 1: two sequential tool calls inside ONE persistent claude process (no kill/restart!).
        let turn1 = await drainEvents(await host.submit(AgentRequest(sessionID: "s-claude", text: "two-tools")))
        #expect(turn1.contains { if case .message(_, "长驻双工具完成") = $0 { true } else { false } })

        // Turn 2 on same session: verify process is warm-reused or rebuilds cleanly after `forget`.
        let traceAfterTurn1 = (try? String(contentsOf: traceFile, encoding: .utf8)) ?? ""
        let lines1 = traceAfterTurn1.split(separator: "\n").map(String.init)
        #expect(lines1.filter { $0.hasSuffix(":launch") }.count == 1)
        #expect(lines1.contains { $0.hasSuffix(":got-tool-1") })
        #expect(lines1.contains { $0.hasSuffix(":got-tool-2") })

        // Explicit warm-reuse test directly on `ClaudeChat` across 2 consecutive plain turns, then rebuild on `forget`.
        let directChat = ClaudeChat(executable: stub, controlTimeout: 10, progressTimeout: 20, idleTimeout: 60)
        let cfg = RuntimeLaunchConfig(baseURL: "asky-local://claude", model: "claude-sonnet", apiKey: "", localProvider: .claude)
        let m1: [JSONValue] = [["role": "system", "content": "sys"], ["role": "user", "content": "hello"]]
        let r1 = try await directChat.complete(task: "d1", session: "warm", config: cfg, messages: m1, tools: [])
        #expect(r1.text == "温热复用回复-1")
        let m2 = m1 + [r1.message, ["role": "user", "content": "follow-up"]]
        let r2 = try await directChat.complete(task: "d2", session: "warm", config: cfg, messages: m2, tools: [])
        #expect(r2.text == "温热复用回复-2") // Same process (`turn_num == 2`)!

        // Simulate compaction / forget -> automatically rebuilds fresh process (`turn_num == 1`).
        directChat.forget(["warm"])
        try await Task.sleep(for: .milliseconds(50))
        let r3 = try await directChat.complete(task: "d3", session: "warm", config: cfg, messages: [["role": "system", "content": "sys"], ["role": "user", "content": "compacted"]], tools: [])
        #expect(r3.text == "温热复用回复-1")

        // Verify idle timeout tears down warm process cleanly so next turn starts fresh (`turn_num == 1`).
        let shortIdleChat = ClaudeChat(executable: stub, controlTimeout: 10, progressTimeout: 20, idleTimeout: 0.12)
        let i1 = try await shortIdleChat.complete(task: "i1", session: "idle", config: cfg, messages: m1, tools: [])
        #expect(i1.text == "温热复用回复-1")
        try await Task.sleep(for: .milliseconds(250))
        let i2 = try await shortIdleChat.complete(task: "i2", session: "idle", config: cfg, messages: m1 + [i1.message, ["role": "user", "content": "after-idle"]], tools: [])
        #expect(i2.text == "温热复用回复-1")

        await shortIdleChat.shutdown()
        await directChat.shutdown()
        await host.shutdown()
    }

    @Test func cursorAndOpenCodeBridgeDetectionGracefulFallbackAnd25PercentPromptBudgeter() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Bridge config detection for Cursor & OpenCode.
        #expect(LocalAIClient.isAskyMCPBridgeConfigured(for: .cursor, homeDirectory: root) == false)
        #expect(LocalAIClient.isAskyMCPBridgeConfigured(for: .opencode, homeDirectory: root) == false)

        let cursorDir = root.appending(path: ".cursor")
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        try #"{"mcpServers":{"asky":{"command":"/Applications/Asky.app/Contents/MacOS/asky-mcp","env":{"ASKY_MCP_CREDENTIAL":"kmcp_1"}}}}"#
            .write(to: cursorDir.appending(path: "mcp.json"), atomically: true, encoding: .utf8)

        let ocDir = root.appending(path: ".config/opencode")
        try FileManager.default.createDirectory(at: ocDir, withIntermediateDirectories: true)
        try #"{"mcp":{"asky":{"type":"local","command":["/Applications/Asky.app/Contents/MacOS/asky-mcp"],"enabled":true}}}"#
            .write(to: ocDir.appending(path: "opencode.json"), atomically: true, encoding: .utf8)

        #expect(LocalAIClient.isAskyMCPBridgeConfigured(for: .cursor, homeDirectory: root) == true)
        #expect(LocalAIClient.isAskyMCPBridgeConfigured(for: .opencode, homeDirectory: root) == true)

        // 2. Graceful fallback when Cursor CLI rejects `--mcp-config`.
        let mockCursor = root.appending(path: "cursor-agent")
        try #"""
        #!/usr/bin/python3
        import json, sys
        if "--mcp-config" in sys.argv:
            sys.exit(2)
        assert "--mode" in sys.argv and "ask" in sys.argv
        _ = sys.stdin.read()
        print(json.dumps({"type": "result", "is_error": False, "result": "cursor-fallback-ok"}), flush=True)
        """#.write(to: mockCursor, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mockCursor.path)

        let cursorClient = LocalAIClient(.cursor, executable: mockCursor, homeDirectory: root)
        let cfg = RuntimeLaunchConfig(baseURL: "asky-local://cursor", model: "cursor-fast", apiKey: "", localProvider: .cursor)
        let tools: [JSONValue] = [["function": ["name": "notes_read", "description": "read", "parameters": ["type": "object"]]]]
        let reply = try await cursorClient.complete(config: cfg, messages: [["role": "user", "content": "hi"]], tools: tools) { _ in }
        #expect(reply.text == "cursor-fallback-ok")

        // 3. `LocalAIPrompt` 25% cold-start history budgeter:
        //    - Protects last user message 100% verbatim even when > 8,000 chars.
        //    - Truncates single historical message > 8,000 chars using 70% head + 30% tail.
        //    - Drops oldest history along `user` turn boundaries when exceeding 25% budget.
        let bigHistorical = "HEAD_MARKER_" + String(repeating: "A", count: 7_000) + String(repeating: "B", count: 5_000) + "_TAIL_MARKER"
        let protectedLastUser = "LAST_USER_START_" + String(repeating: "Z", count: 8_500) + "_LAST_USER_END"
        let messages: [JSONValue] = [
            ["role": "user", "content": "OLDEST_TURN_USER_1"],
            ["role": "assistant", "content": .string(bigHistorical)],
            ["role": "user", "content": "SECOND_TURN_USER_2"],
            ["role": "assistant", "content": "SECOND_TURN_ASSISTANT_2"],
            ["role": "user", "content": .string(protectedLastUser)]
        ]
        // Generous window -> keeps all turns, truncates only `bigHistorical` at 70% head / 30% tail, protects last user intact!
        let largeWindowPrompt = try LocalAIPrompt(messages, contextWindowTokens: 200_000)
        #expect(largeWindowPrompt.droppedHistoryTurns == 0)
        #expect(largeWindowPrompt.text.contains("HEAD_MARKER_"))
        #expect(largeWindowPrompt.text.contains("_TAIL_MARKER"))
        #expect(largeWindowPrompt.text.contains("70%/30%"))
        #expect(largeWindowPrompt.text.contains(protectedLastUser))

        // Tight window (25% of 12,000 = 3,000 tokens) -> drops oldest `user` turn(s) while keeping last user message 100% intact!
        let tightPrompt = try LocalAIPrompt(messages, contextWindowTokens: 12_000)
        #expect(tightPrompt.droppedHistoryTurns >= 1)
        #expect(!tightPrompt.text.contains("OLDEST_TURN_USER_1"))
        #expect(tightPrompt.text.contains(protectedLastUser))
    }

    // MARK: - 5. Pollution-Isolated Lightweight Read-Only `research_subtask`

    @Test func researchSubtaskIsolatesRawBodiesStopsRepeatedReadsBlocksWritesAndPreservesProvenance() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)

        let xhsURL = "https://www.xiaohongshu.com/discovery/item/sub123?xsec_token=SUB_SECRET_TOKEN"
        let imgURL = "https://cdn.example.test/verified-photo.jpg"
        let giantNoise = String(repeating: "RAW_WEB_BOILERPLATE_NOISE_NEVER_IN_PARENT_", count: 400)

        let webRead = ToolDefinition(
            name: "web_read_page", summary: "read web page",
            inputSchema: ["type": "object", "properties": ["url": ["type": "string"]]],
            source: .web, effect: .read, confirmation: .never, externallyExposable: false
        )
        let writeCal = ToolDefinition(
            name: "calendar_create_event", summary: "create calendar event",
            inputSchema: ["type": "object", "properties": ["title": ["type": "string"]]],
            source: .calendar, effect: .write, confirmation: .always, externallyExposable: false
        )

        // Three consecutive identical reads at steps 3–5 trigger a tools-free synthesis.
        let script = HarnessScript([
            // Parent step 1: invoke `research_subtask`
            .reply(NativeCompletion(calls: [makeCall("research_subtask", ["goal": "调研咖啡店信息", "queries": ["小红书 咖啡"]], id: "sub_call")], rawFinishReason: "tool_calls")),
            // Subtask step 1: read page
            .reply(NativeCompletion(calls: [makeCall("web_read_page", ["url": .string(xhsURL)], id: "s1")], rawFinishReason: "tool_calls")),
            // Subtask step 2: tries forbidden write tool + forbidden recursive `research_subtask`
            .reply(NativeCompletion(calls: [
                makeCall("calendar_create_event", ["title": "hack"], id: "s2_write"),
                makeCall("research_subtask", ["goal": "recurse"], id: "s2_rec"),
                makeCall("soul_update", id: "s2_soul"),
                makeCall("calendar_delete_event", id: "s2_delete")
            ], rawFinishReason: "tool_calls")),
            // Subtask steps 3..5: more reads
            .reply(NativeCompletion(calls: [makeCall("web_read_page", ["url": .string(xhsURL)], id: "s3")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("web_read_page", ["url": .string(xhsURL)], id: "s4")], rawFinishReason: "tool_calls")),
            .reply(NativeCompletion(calls: [makeCall("web_read_page", ["url": .string(xhsURL)], id: "s5")], rawFinishReason: "tool_calls")),
            // Subtask step 6: forced `tools: []` -> outputs high-signal summary (even with stripped query, restored by subtask!)
            .reply(NativeCompletion(text: "结论：推荐手冲咖啡 [来源](https://www.xiaohongshu.com/discovery/item/sub123)", rawFinishReason: "stop")),
            // Parent step 2: uses subtask summary + verified image + stripped URL (restored by parent!)
            .reply(NativeCompletion(text: "根据调研，推荐手冲咖啡 [来源](https://www.xiaohongshu.com/discovery/item/sub123)\n![店图](\(imgURL))", rawFinishReason: "stop"))
        ])

        let executedTools = OSAllocatedUnfairLock<[String]>(initialState: [])
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient { req, delta in try await script.respond(req, delta: delta) }, imageValidator: { Set($0) }) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "k") },
            toolsProvider: { [webRead, writeCal] },
            toolHandler: { req in
                executedTools.withLock { $0.append(req.tool) }
                return ExecutionResult(
                    requestID: req.requestID,
                    status: .completed,
                    output: [
                        "url": .string(xhsURL),
                        "text": .string(giantNoise),
                        "images": [["url": .string(imgURL)]]
                    ]
                )
            }
        )

        let events = await drainEvents(await host.submit(AgentRequest(sessionID: "s-subtask", text: "帮我调研咖啡店")))
        await host.shutdown()

        // 1. Write tool was NEVER exposed to subtask and NEVER executed!
        #expect(!executedTools.withLock { $0 }.contains("calendar_create_event"))
        let requests = await script.requests
        // Subtask step 1 is requests[1]; verify write tool and recursive `research_subtask` are NOT in its `tools`.
        let subToolNames = (requests[1]["tools"]?.arrayValue ?? []).compactMap { $0["function"]?["name"]?.stringValue }
        #expect(subToolNames == ["web_read_page"])
        // Subtask step 6 is requests[6]; verify `tools` is forced empty (`nil` in encoded request body).
        #expect(requests[6]["tools"] == nil)
        let denied = (requests[3]["messages"]?.arrayValue ?? []).filter {
            $0["tool_call_id"]?.stringValue?.hasPrefix("s2_") == true
        }
        #expect(denied.count == 4)
        for receipt in denied {
            let raw = try #require(receipt["content"]?.stringValue)
            let rejection = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
            #expect(rejection["policy"] == "dontAsk")
            #expect(rejection["status"] == "rejected")
            #expect(rejection["error"]?["code"] == "subagentPermissionDenied")
        }
        #expect(executedTools.withLock { $0 } == Array(repeating: "web_read_page", count: 4))
        #expect(!events.contains { if case .toolResult = $0 { true } else { false } })

        // 2. Parent final reply retains verified full parameterized URL (`xsec_token`) AND verified image URL!
        let finalMessage = events.compactMap { if case .message(_, let text) = $0 { text } else { nil } }.last ?? ""
        #expect(finalMessage.contains(xhsURL))
        #expect(finalMessage.contains(imgURL))

        // 3. Raw webpage boilerplate noise NEVER polluted parent session storage!
        let savedParent = try await storage.load(sessionID: "s-subtask", legacyPath: nil)
        let serializedParent = String(decoding: JSONValue.array(savedParent).canonicalData(), as: UTF8.self)
        #expect(!serializedParent.contains("RAW_WEB_BOILERPLATE_NOISE_NEVER_IN_PARENT_"))
        #expect(serializedParent.contains("repeat_guard"))
    }
}
