import Foundation
import Testing
import Contracts
@testable import ToolService
@testable import AgentHost

private actor ModelScript {
    var requests: [JSONValue] = []
    var replies: [NativeCompletion]
    init(_ replies: [NativeCompletion]) { self.replies = replies }
    func respond(_ request: URLRequest, delta: @Sendable (String) -> Void) throws -> NativeCompletion {
        requests.append(try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody)))
        let reply = replies.removeFirst(); delta(reply.text); return reply
    }
}
private func call(_ name: String, _ arguments: JSONValue = [:], id: String = "call_1") -> JSONValue {
    ["id": .string(id), "type": "function", "function": ["name": .string(name), "arguments": .string(String(decoding: arguments.canonicalData(), as: UTF8.self))]]
}
private func collect(_ host: AgentHost, _ request: AgentRequest) async -> [AgentEvent] {
    var events: [AgentEvent] = []
    for await event in await host.submit(request) { events.append(event) }
    return events
}
private func host(root: URL, script: ModelScript, tools: [ToolDefinition] = [],
                  handler: @escaping AgentHost.ToolHandler = { .failure($0.requestID, .adapterFailure, "unexpected tool") },
                  imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL> = { Set($0) }) -> AgentHost {
    let storage = AgentSessionStorage(root: root)
    return AgentHost(launcher: { NativeRuntime(storage: storage, client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) }), imageValidator: imageValidator) },
        configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret-not-persisted") },
        toolsProvider: { tools }, toolHandler: handler)
}

@Suite(.timeLimit(.minutes(1))) struct NativeRuntimeTests {
    @Test func stablePrefixAcrossSubmissionsAndToolContinuation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([NativeCompletion(text: "四"), NativeCompletion(calls: [call("lookup")]),
                                  NativeCompletion(text: "六")])
        let definition = ToolDefinition(name: "lookup", summary: "read", source: .web, effect: .read,
                                        confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: ["value": 6])
        }
        let history = ContextSnippet(sourceID: "history", text: "此前的对话")
        _ = await collect(agent, AgentRequest(sessionID: "a", text: "二加二", context: [history]))
        _ = await collect(agent, AgentRequest(sessionID: "b", text: "三加三", context: [history]))
        let requests = await script.requests
        await agent.shutdown()
        try #require(requests.count == 3)
        let first = try #require(requests[0]["messages"]?.arrayValue)
        let next = try #require(requests[1]["messages"]?.arrayValue)
        let continuation = try #require(requests[2]["messages"]?.arrayValue)
        #expect(first.first == next.first)
        #expect(first.first?["content"]?.stringValue?.contains("当前本地时间：") == false)
        #expect(requests[0]["tools"] == requests[1]["tools"])
        #expect(requests[0]["stream_options"] == nil) // Custom endpoints retain their existing wire options.
        #expect(continuation.starts(with: next))
        #expect(continuation.last?["role"] == "tool")

        let storage = AgentSessionStorage(root: root)
        let submission = AgentRequest(sessionID: "fixed", text: "明天下午", context: [history])
        let firstTime = Date(timeIntervalSince1970: 1_800_000_000)
        let firstText = try #require(try await storage.input(submission, now: firstTime).stringValue)
        let laterText = try #require(try await storage.input(submission, now: firstTime.addingTimeInterval(60)).stringValue)
        #expect(firstText != laterText)
        let clock = try #require(firstText.range(of: "本轮提交时间："))
        #expect(firstText[..<clock.lowerBound].contains(history.text))
        #expect(laterText.hasPrefix(String(firstText[..<clock.upperBound])))
        #expect(firstText.hasSuffix(submission.text))
    }

    @Test(arguments: [true, false]) func cacheUsageSurvivesFinalStreamChunk(separate: Bool) throws {
        let usage: JSONValue = ["prompt_cache_hit_tokens": 0, "prompt_cache_miss_tokens": 2048]
        var decoder = NativeCompletionDecoder()
        _ = try decoder.consume(["choices": [["delta": ["content": "ok"], "finish_reason": "stop"]],
                                 "usage": separate ? .null : usage])
        if separate { _ = try decoder.consume(["choices": [], "usage": usage]) }
        let reply = try decoder.result()
        #expect(reply.cacheUsage?.hit == 0)
        #expect(reply.cacheUsage?.miss == 2048)
        #expect(reply.message == ["role": "assistant", "content": "ok"])
        #expect(PromptCacheUsage(["prompt_cache_miss_tokens": 1]) == nil)
        #expect(PromptCacheUsage(["prompt_tokens": 1200, "prompt_tokens_details": ["cached_tokens": 800]]) == PromptCacheUsage(hit: 800, miss: 400))
        #expect(PromptCacheUsage(["prompt_tokens": 1200, "prompt_tokens_details": ["cached_tokens": 1300]]) == nil)
        #expect(PromptCacheUsage(["prompt_tokens": 1000, "cache_read_input_tokens": 650]) == PromptCacheUsage(hit: 650, miss: 350))
        #expect(PromptCacheUsage(["input_tokens": 200, "cache_creation_input_tokens": 100, "cache_read_input_tokens": 700]) == PromptCacheUsage(hit: 700, miss: 300))
    }

    @Test func toolFreeProseStreamsBeforeCompletionAndImagesWaitForValidation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (resume, signal) = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            signal.finish()
        }
        defer { timeout.cancel() }
        let reply = "第一条<asky-split/>第二条"
        let client = NativeModelClient(transport: { _, delta in
            delta("第一条")
            // A buffered implementation cannot pass this gate.
            for await _ in resume { break }
            delta("<asky-split/>第二条!")
            delta("[图](https://example.com/invalid.jpg)")
            return NativeCompletion(text: reply + "![图](https://example.com/invalid.jpg)")
        })
        let agent = AgentHost(launcher: { NativeRuntime(storage: AgentSessionStorage(root: root), client: client) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "test") },
            toolsProvider: { [] }, toolHandler: { _ in preconditionFailure("Unexpected tool") })
        var chunks: [String] = []
        var final: String?
        for await event in await agent.submit(AgentRequest(sessionID: "s", taskID: "t", text: "分条")) {
            switch event {
            case .textDelta(_, let part):
                chunks.append(part)
                signal.yield(())
            case .message(_, let text): final = text
            default: break
            }
        }
        await agent.shutdown()
        #expect(chunks == ["第一条", "<asky-split/>第二条"])
        #expect(final == reply)
    }

    @Test func inventedImageDraftIsCorrectedOnceBeforePublication() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bad = "![捏造](https://example.com/fake.jpg)"
        let good = "珠峰正文\n\n![照片](https://example.com/real.jpg)"
        let script = ModelScript([NativeCompletion(text: bad), NativeCompletion(calls: [call("web_read_page")]), NativeCompletion(text: good)])
        let definition = ToolDefinition(name: "web_read_page", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { request in
            ExecutionResult(requestID: request.requestID, status: .completed, output: ["images": [["url": "https://example.com/real.jpg"]]])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "介绍珠峰"))
        #expect(events.compactMap { if case .message(_, let text) = $0 { text } else { nil } } == [good])
        #expect(!events.contains { if case .textDelta(_, let text) = $0 { text.contains("fake.jpg") } else { false } })
        let saved = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(!saved.contains { $0["content"] == .string(bad) })
        #expect(await script.requests.count == 3)
        await agent.shutdown()
    }

    @Test func repeatedInventedImagesAreRemovedWithoutFurtherModelRounds() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let reply = "保留**正文**。\n\n![假的](https://example.com/fake.jpg)"
        let script = ModelScript([NativeCompletion(text: reply), NativeCompletion(text: reply)])
        let definition = ToolDefinition(name: "web_read_page", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition], imageValidator: { urls in
            Issue.record("Invented URLs must never be downloaded"); return Set(urls)
        })
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "介绍"))
        #expect(events.contains { if case .message(_, "保留**正文**。\n\n") = $0 { true } else { false } })
        #expect(await script.requests.count == 2)
        await agent.shutdown()
    }

    @Test func brokenSourcedImagesAreRemovedAndValidSiblingsSurvive() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let reply = "正文\n![好图](https://example.com/good.jpg)\n![坏图](https://example.com/broken.jpg)"
        let script = ModelScript([NativeCompletion(text: reply)])
        let agent = host(root: root, script: script, imageValidator: { urls in
            #expect(urls.count == 2)
            return Set(urls.filter { $0.lastPathComponent == "good.jpg" })
        })
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "查看 https://example.com/good.jpg 和 https://example.com/broken.jpg"))
        #expect(events.contains { if case .message(_, "正文\n![好图](https://example.com/good.jpg)\n") = $0 { true } else { false } })
        await agent.shutdown()
    }

    @Test func terminalImageBatchAllowsOneURLCorrectionWithoutReopeningWebTools() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let good = "![山峰](https://example.com/original.jpg)"
        let script = ModelScript([NativeCompletion(calls: [call("web_read_page", ["imagesOnly": true])]),
            NativeCompletion(text: "![山峰](https://example.com/resized.jpg)"), NativeCompletion(text: good)])
        let definition = ToolDefinition(name: "web_read_page", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { request in
            ExecutionResult(requestID: request.requestID, status: .completed, output: ["images": [["url": "https://example.com/original.jpg"]]])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "介绍珠峰"))
        #expect(events.filter { if case .toolCall = $0 { true } else { false } }.count == 1)
        #expect(events.contains { if case .message(_, good) = $0 { true } else { false } })
        let requests = await script.requests
        #expect(requests.first?["tools"] == requests.last?["tools"], "Tools stay frozen to preserve prompt cache")
        await agent.shutdown()
    }

    @Test func forcedShutdownDoesNotJoinUncooperativeValidation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let script = ModelScript([NativeCompletion(text: "![图](https://example.com/photo.jpg)")])
        let agent = host(root: root, script: script, imageValidator: { urls in
            signal.finish()
            // This callback deliberately ignores cancellation until explicitly released.
            await Task.detached { for await _ in release {} }.value
            return Set(urls)
        })
        let task = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查看 https://example.com/photo.jpg")) }
        for await _ in started {}
        let fallback = Task { try await Task.sleep(for: .seconds(5)); gate.finish() }
        defer { fallback.cancel() }
        let start = ContinuousClock.now
        await agent.shutdown(grace: .milliseconds(20))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(await agent.state == .notRunning)
        gate.finish()
        #expect(!(await task.value).contains { if case .message = $0 { true } else { false } })
    }

    @Test func cancellingImageValidationDoesNotPublishTheDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (started, signal) = AsyncStream<Void>.makeStream()
        let script = ModelScript([NativeCompletion(text: "![图](https://example.com/photo.jpg)")])
        let agent = host(root: root, script: script, imageValidator: { urls in
            signal.yield(())
            try await Task.sleep(for: .seconds(30))
            return Set(urls)
        })
        let task = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查看 https://example.com/photo.jpg")) }
        for await _ in started { break }
        await agent.cancel(taskID: "t")
        #expect(!(await task.value).contains { if case .message = $0 { true } else { false } })
        await agent.shutdown()
    }

    @Test func imageOnlyBatchEndsWebResearchEvenWhenOptionalImagesAreMissing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([
            NativeCompletion(calls: [call("web_read_page", ["imagesOnly": true], id: "photo-a"),
                call("web_read_page", ["imagesOnly": true], id: "photo-b")]),
            NativeCompletion(calls: [call("web_search", id: "unnecessary-research")]),
            NativeCompletion(text: "文字资料支持的区别")])
        let definitions = ["web_read_page", "web_search"].map {
            ToolDefinition(name: $0, summary: $0, source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        }
        let agent = host(root: root, script: script, tools: definitions) { request in
            #expect(request.tool == "web_read_page")
            if request.requestID.hasSuffix(":1") {
                return ExecutionResult(requestID: request.requestID, status: .completed,
                    output: ["status": "images_found", "images": [["url": "https://example.com/a.jpg"]], "contentType": "image_metadata"])
            }
            return ExecutionResult(requestID: request.requestID, status: .completed,
                output: ["status": "images_not_found", "images": [], "contentType": "image_metadata"])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "比较这些景点"))
        #expect(events.filter { if case .toolCall = $0 { true } else { false } }.count == 2)
        let requests = await script.requests
        #expect(requests[1]["tools"] == requests[0]["tools"], "Tools stay frozen to preserve prompt cache")
        #expect(events.contains { if case .message(_, "文字资料支持的区别") = $0 { true } else { false } })
        await agent.shutdown()
    }

    @Test func emptyImageOnlyBatchAllowsOneBoundedFallbackThenStops() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([
            NativeCompletion(calls: [call("web_read_page", ["imagesOnly": true], id: "photo-1")]),
            NativeCompletion(calls: [call("web_search", ["query": "王楚然 照片"], id: "fallback-search")]),
            NativeCompletion(calls: [call("web_search", ["query": "重复搜图"], id: "blocked-second-search")]),
            NativeCompletion(calls: [call("web_read_page", ["imagesOnly": true], id: "fallback-photo")]),
            NativeCompletion(calls: [call("web_search", ["query": "再次追搜"], id: "blocked-after-fallback")]),
            NativeCompletion(text: "![王楚然](https://example.com/portrait.jpg)")])
        let definitions = ["web_read_page", "web_search"].map {
            ToolDefinition(name: $0, summary: $0, source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        }
        let agent = host(root: root, script: script, tools: definitions) { request in
            switch request.tool {
            case "web_search":
                return ExecutionResult(requestID: request.requestID, status: .completed,
                    output: ["status": "matched", "results": [["url": "https://baike.baidu.com/item/王楚然"]]])
            case "web_read_page":
                if request.requestID.hasSuffix(":1") {
                    return ExecutionResult(requestID: request.requestID, status: .completed,
                        output: ["status": "images_unavailable", "images": [], "contentType": "image_metadata"])
                }
                return ExecutionResult(requestID: request.requestID, status: .completed,
                    output: ["status": "images_found", "images": [["url": "https://example.com/portrait.jpg"]], "contentType": "image_metadata"])
            default:
                return ExecutionResult(requestID: request.requestID, status: .failed, error: ToolError(.invalidArguments, "unexpected"))
            }
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "王楚然是谁"))
        let toolCalls = events.compactMap { event -> String? in
            if case .toolCall(_, let action) = event { return action.tool }
            return nil
        }
        #expect(toolCalls == ["web_read_page", "web_search", "web_read_page"])
        #expect(events.contains { if case .message(_, "![王楚然](https://example.com/portrait.jpg)") = $0 { true } else { false } })
        await agent.shutdown()
    }

    @Test func pendingWebReadDoesNotHoldBackNextIndependentRead() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = RollingWebProbe()
        let script = ModelScript([NativeCompletion(calls: (0..<4).map {
            call("web_search", ["n": .number(Double($0))], id: "read-\($0)")
        }), NativeCompletion(text: "完成")])
        let definition = ToolDefinition(name: "web_search", summary: "read", source: .web,
            effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { await probe.run($0) }
        _ = await collect(agent, AgentRequest(sessionID: "s", text: "查询四个对象"))
        #expect(await probe.fourthStartedBeforeSlowReadFinished)
        await agent.shutdown()
    }

    @Test func exhaustedWebSourcesStopFurtherNetworkCallsForThisTurn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([NativeCompletion(calls: [call("web_search")]),
            NativeCompletion(calls: [call("web_read_page", id: "ignored-capability")]), NativeCompletion(text: "已有资料")])
        let definitions = ["web_search", "web_read_page"].map {
            ToolDefinition(name: $0, summary: $0, source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        }
        let agent = host(root: root, script: script, tools: definitions) { request in
            #expect(request.tool == "web_search", "A model ignoring the removed capability must not reach the network")
            return ExecutionResult(requestID: request.requestID, status: .completed, output: ["status": "rate_limited",
                "attempts": [["provider": "Parallel", "skipped": true, "stage": "cooldown"]]])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "介绍"))
        #expect(events.filter { if case .toolCall = $0 { true } else { false } }.count == 1)
        let requests = await script.requests
        #expect(requests[1]["tools"] == requests[0]["tools"], "Tools stay frozen to preserve prompt cache")
        #expect(events.contains { if case .message(_, "已有资料") = $0 { true } else { false } })
        await agent.shutdown()
    }

    @Test func cancellingParallelReadsStopsBeforeFollowingWrite() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (started, signal) = AsyncStream<String>.makeStream()
        let script = ModelScript([NativeCompletion(calls: [call("web_search", id: "a"),
            call("web_read_page", id: "b"), call("write", id: "w")])])
        let definitions = ["web_search", "web_read_page", "write"].map {
            ToolDefinition(name: $0, summary: $0, source: .web, effect: $0 == "write" ? .write : .read,
                confirmation: $0 == "write" ? .always : .never, externallyExposable: false)
        }
        let agent = host(root: root, script: script, tools: definitions) { request in
            #expect(request.tool != "write")
            signal.yield(request.tool)
            do { try await Task.sleep(for: .seconds(30)) } catch { }
            return .failure(request.requestID, .cancelled, "cancelled", status: .cancelled)
        }
        let task = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查询")) }
        var count = 0
        for await _ in started { count += 1; if count == 2 { break } }
        await agent.cancel(taskID: "t")
        let events = await task.value
        #expect(events.filter { if case .toolCall = $0 { true } else { false } }.count == 2)
        #expect(await script.requests.count == 1)
        await agent.shutdown()
        let saved = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(saved.filter { $0["role"] == "tool" }.count == 3, "Restore must close every interrupted tool pair without replay")
    }

    @Test func webProjectionLeavesWritesAndSearchSourcesIntact() throws {
        let text = String(repeating: "资料🙂", count: 10_000)
        let output: JSONValue = ["status": "completed", "output": ["results": .array((0..<5).map { i in
            ["url": .string("https://example.com/\(i)"), "snippet": .string(text)] as JSONValue
        })]]
        let raw = String(decoding: output.canonicalData(), as: UTF8.self)
        let messages: [JSONValue] = [NativeCompletion(calls: [call("web_search")]).message,
            ["role": "tool", "tool_call_id": "call_1", "content": .string(raw)],
            NativeCompletion(calls: [call("write")]).message,
            ["role": "tool", "tool_call_id": "call_1", "content": .string(raw)]]
        let projected = NativeWebContext.messages(messages)
        #expect(projected[3] == messages[3], "Reused model call IDs cannot cause write results to be shortened")
        let result = try JSONDecoder().decode(JSONValue.self, from: Data(try #require(projected[1]["content"]?.stringValue).utf8))
        let rows = try #require(result["output"]?["results"]?.arrayValue)
        #expect(rows.count == 5)
        #expect(rows.allSatisfy { $0["truncated"] == true && $0["url"] != nil })
        #expect(rows.reduce(0) { $0 + ($1["snippet"]?.stringValue?.utf8.count ?? 0) } <= NativeWebContext.perResultBudget)
    }

    @Test func webReadsOverlapButWritesAndClarificationRemainBarriers() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = WebOverlapProbe()
        let reads = (0..<4).map { call("web_search", ["n": .number(Double($0))], id: "r\($0)") }
        let script = ModelScript([NativeCompletion(calls: reads + [call("write", id: "w"),
            call("web_read_page", id: "page"), call("ask_user", ["question": "哪一天？"], id: "q"),
            call("write", id: "must-not-run")])])
        let definitions = ["web_search", "web_read_page", "write"].map {
            ToolDefinition(name: $0, summary: $0, source: .web, effect: $0 == "write" ? .write : .read,
                confirmation: $0 == "write" ? .always : .never, externallyExposable: false)
        }
        let agent = host(root: root, script: script, tools: definitions) { await probe.run($0) }
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "查询后写入"))
        #expect((2...4).contains(await probe.peak))
        #expect(await probe.writes == 1)
        #expect(events.contains { if case .clarification = $0 { true } else { false } })
        let saved = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(saved.filter { $0["role"] == "tool" }.compactMap { $0["tool_call_id"]?.stringValue }
            == ["r0", "r1", "r2", "r3", "w", "page", "q", "must-not-run"])
        await agent.shutdown()
    }

    @Test func requestBoundsSingleTurnWebProseWithoutChangingStoredEvidence() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = (0..<10).map { call("web_read_page", id: "p\($0)") }
        let script = ModelScript([NativeCompletion(calls: calls), NativeCompletion(text: "完成")])
        let definition = ToolDefinition(name: "web_read_page", summary: "read", source: .web,
            effect: .read, confirmation: .never, externallyExposable: false)
        let original = String(repeating: "完整网页中文内容🙂", count: 8000)
        let agent = host(root: root, script: script, tools: [definition]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: ["text": .string(original),
                "url": "https://example.com/page", "images": [["url": "https://example.com/photo.jpg"]], "truncated": false])
        }
        _ = await collect(agent, AgentRequest(sessionID: "s", text: "比较这些页面"))
        let requests = await script.requests
        #expect(requests.count == 2, "No extra summarization round should delay a single user turn")
        let sent = try #require(requests.last?["messages"]?.arrayValue)
        var prose = 0
        for message in sent where message["role"] == "tool" {
            let data = Data(try #require(message["content"]?.stringValue).utf8)
            let output = try JSONDecoder().decode(JSONValue.self, from: data)["output"]
            prose += output?["text"]?.stringValue?.utf8.count ?? 0
            #expect(output?["truncated"] == true)
            #expect(output?["images"]?.arrayValue?.first?["url"] == "https://example.com/photo.jpg")
            #expect(output?["text"]?.stringValue?.contains("�") == false)
        }
        #expect(prose <= NativeWebContext.proseBudget)
        let saved = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        let content = try #require(saved.first { $0["role"] == "tool" }?["content"]?.stringValue)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))["output"]?["text"] == .string(original))
        await agent.shutdown()
    }

    @Test(arguments: [true, false]) func currentImageCapabilityFollowsHistoryWithoutPersisting(hasPageReader: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = hasPageReader ? "web_read_page" : "lookup"
        let script = ModelScript([NativeCompletion(calls: [call(name)]), NativeCompletion(text: "回复")])
        let definition = ToolDefinition(name: name, summary: "Read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { ExecutionResult(requestID: $0.requestID, status: .completed) }
        _ = await collect(agent, AgentRequest(sessionID: "s", text: "介绍一位演员",
            context: [ContextSnippet(sourceID: "history", text: "此前助手错误地说不能展示图片。")]))
        let requests = await script.requests
        #expect(requests.count == 2)
        for request in requests {
            let messages = try #require(request["messages"]?.arrayValue)
            #expect(messages.filter { $0["role"] == "system" }.count == 1)
            #expect(messages.first?["role"] == "system")
            let systemContent = try #require(messages.first?["content"]?.stringValue)
            #expect(systemContent.contains("本轮配图能力提醒：") == hasPageReader)
            #expect(systemContent.contains("<images>") == hasPageReader)
        }
        #expect(requests[0]["messages"]?.arrayValue?.first == requests[1]["messages"]?.arrayValue?.first)
        let stored = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(!stored.contains { $0["role"] == "system" })
        #expect(stored.last?["content"] == "回复")
        await agent.shutdown()
    }

    @Test func webBudgetKeepsNewestEvidenceWhenResultsExceedTheProseBudget() throws {
        let pageText = String(repeating: "甲", count: NativeWebContext.perResultBudget / 3)
        #expect(pageText.utf8.count == NativeWebContext.perResultBudget)
        let capacity = NativeWebContext.proseBudget / NativeWebContext.perResultBudget
        let totalRounds = capacity + 1
        func makeRound(_ id: String) -> [JSONValue] {
            let output: JSONValue = ["status": "completed",
                "output": ["text": .string(pageText), "url": .string("https://example.com/\(id)"),
                           "images": .array([["url": .string("https://example.com/\(id).jpg")]])]]
            return [
                NativeCompletion(calls: [call("web_read_page", id: id)]).message,
                ["role": "tool", "tool_call_id": .string(id), "content": .string(String(decoding: output.canonicalData(), as: UTF8.self))]
            ]
        }
        func webOutput(_ projected: [JSONValue], _ id: String) throws -> JSONValue {
            let message = try #require(projected.first { $0["role"] == "tool" && $0["tool_call_id"]?.stringValue == id })
            let content = try #require(message["content"]?.stringValue)
            return try #require(JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))["output"])
        }
        let ids = (0..<totalRounds).map { "p\($0)" }
        let rounds = ids.flatMap { makeRound($0) }
        let projected = NativeWebContext.messages(rounds)
        var prose = 0
        for id in ids {
            let output = try webOutput(projected, id)
            prose += output["text"]?.stringValue?.utf8.count ?? 0
            #expect(output["url"]?.stringValue == "https://example.com/\(id)", "Source URLs survive every budget decision")
            #expect(output["images"]?.arrayValue?.first?["url"]?.stringValue == "https://example.com/\(id).jpg",
                    "Image candidates survive every budget decision")
        }
        #expect(prose <= NativeWebContext.proseBudget)
        for id in ids.dropFirst() {
            #expect(try webOutput(projected, id)["text"] == .string(pageText),
                    "The newest results within capacity keep their full excerpt")
        }
        let newest = try webOutput(projected, try #require(ids.last))
        #expect(newest["contextTruncated"] == nil, "Untouched newest evidence stays byte-identical")
        #expect(projected.last == rounds.last, "The newest result is never rewritten by older ones")
        let oldest = try webOutput(projected, "p0")
        #expect(oldest["text"] == .string(""))
        #expect(oldest["truncated"] == true)
        #expect(oldest["contextTruncated"] == true)
        #expect(oldest["contextNotice"]?.stringValue == NativeWebContext.contextNotice)
    }

    @Test func appendedWebResultYieldsBudgetFromTheOldestEvidence() throws {
        let longText = String(repeating: "网页正文片段。", count: 4_000) // 84,000 bytes > perResultBudget
        #expect(longText.utf8.count > NativeWebContext.perResultBudget)
        let capacity = NativeWebContext.proseBudget / NativeWebContext.perResultBudget
        func makeRound(_ id: String) -> [JSONValue] {
            let output: JSONValue = ["status": "completed", "output": ["text": .string(longText), "url": .string("https://example.com/\(id)")]]
            return [
                NativeCompletion(calls: [call("web_read_page", id: id)]).message,
                ["role": "tool", "tool_call_id": .string(id), "content": .string(String(decoding: output.canonicalData(), as: UTF8.self))]
            ]
        }
        func text(_ projected: [JSONValue], _ id: String) throws -> String {
            let message = try #require(projected.first { $0["role"] == "tool" && $0["tool_call_id"]?.stringValue == id })
            let content = try #require(message["content"]?.stringValue)
            return try #require(JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))["output"]?["text"]?.stringValue)
        }
        let initial = (0..<capacity).flatMap { makeRound("p\($0)") }
        let extraID = "p\(capacity)"
        let projectedInitial = NativeWebContext.messages(initial)
        let projectedExpanded = NativeWebContext.messages(initial + makeRound(extraID))
        #expect(try text(projectedInitial, "p0").utf8.count == NativeWebContext.perResultBudget)
        #expect(try text(projectedExpanded, "p0").utf8.count == 0, "The oldest excerpt yields its budget to the newest evidence")
        #expect(try text(projectedExpanded, extraID).utf8.count == NativeWebContext.perResultBudget)
        #expect(projectedExpanded.last == NativeWebContext.messages(makeRound(extraID)).last,
                "Older results never shorten the newest evidence beyond its own per-result allowance")
    }

    @Test func webSearchSnippetsShareTheResultBudgetWithoutWastingShortRows() throws {
        let short = String(repeating: "短", count: 30) // 90 bytes
        let long = String(repeating: "长", count: NativeWebContext.perResultBudget / 3 + 5_000)
        let rows: [JSONValue] = [
            ["url": .string("https://example.com/a"), "title": .string("A"), "snippet": .string(short)],
            ["url": .string("https://example.com/b"), "title": .string("B"), "snippet": .string(short)],
            ["url": .string("https://example.com/c"), "title": .string("C"), "snippet": .string(long)]
        ]
        let output: JSONValue = ["status": "matched", "output": ["results": .array(rows)]]
        let messages: [JSONValue] = [NativeCompletion(calls: [call("web_search")]).message,
            ["role": "tool", "tool_call_id": "call_1", "content": .string(String(decoding: output.canonicalData(), as: UTF8.self))]]
        let projected = NativeWebContext.messages(messages)
        let content = try #require(projected[1]["content"]?.stringValue)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))
        let kept = try #require(decoded["output"]?["results"]?.arrayValue)
        #expect(kept.count == 3)
        #expect(kept[0]["snippet"] == .string(short))
        #expect(kept[1]["snippet"] == .string(short))
        #expect(kept[0]["truncated"] == nil && kept[1]["truncated"] == nil)
        #expect(kept[2]["truncated"] == true)
        #expect(kept[2]["url"]?.stringValue == "https://example.com/c")
        #expect(kept[2]["title"]?.stringValue == "C")
        let total = kept.reduce(0) { $0 + ($1["snippet"]?.stringValue?.utf8.count ?? 0) }
        #expect(total == NativeWebContext.perResultBudget, "Budget left by short rows flows to the row that needs it")
        #expect(decoded["output"]?["truncated"] == true)
        #expect(decoded["output"]?["contextTruncated"] == true)
        #expect(decoded["output"]?["contextNotice"]?.stringValue == NativeWebContext.contextNotice)
    }

    @Test func webSnippetsReserveShortRowsBeforeSharingTheSurplus() throws {
        let shortSize = 6_000
        let mediumSize = 30_000
        let longSize = NativeWebContext.perResultBudget - shortSize
        let long = String(repeating: "a", count: longSize)
        let short = String(repeating: "b", count: shortSize)
        let medium = String(repeating: "c", count: mediumSize)
        func row(_ url: String, _ snippet: String) -> JSONValue {
            ["url": .string(url), "snippet": .string(snippet)]
        }
        func project(_ rows: [JSONValue]) throws -> JSONValue {
            let output: JSONValue = ["status": "matched", "output": ["results": .array(rows)]]
            let messages: [JSONValue] = [NativeCompletion(calls: [call("web_search")]).message,
                ["role": "tool", "tool_call_id": "call_1", "content": .string(String(decoding: output.canonicalData(), as: UTF8.self))]]
            let projected = NativeWebContext.messages(messages)
            let content = try #require(projected[1]["content"]?.stringValue)
            return try #require(JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))["output"])
        }
        // longSize + shortSize fits the per-result allowance in either order, so nothing may be cut at all.
        let orders: [[JSONValue]] = [[row("https://example.com/a", long), row("https://example.com/b", short)],
                                     [row("https://example.com/b", short), row("https://example.com/a", long)]]
        for rows in orders {
            let output = try project(rows)
            #expect(output["contextTruncated"] == nil, "A result that fits its budget is never rewritten")
            #expect(output["results"]?.arrayValue?.count == 2)
        }
        // Over budget: rows that fit keep their full snippet and only the longest row is capped.
        let output = try project([row("https://example.com/a", long), row("https://example.com/b", short),
                                  row("https://example.com/c", medium)])
        let kept = try #require(output["results"]?.arrayValue)
        #expect(kept[1]["snippet"] == .string(short))
        #expect(kept[2]["snippet"] == .string(medium))
        #expect(kept[1]["truncated"] == nil && kept[2]["truncated"] == nil)
        #expect(kept[0]["truncated"] == true)
        #expect(kept[0]["snippet"]?.stringValue?.utf8.count == NativeWebContext.perResultBudget - shortSize - mediumSize)
        #expect(kept.reduce(0) { $0 + ($1["snippet"]?.stringValue?.utf8.count ?? 0) } == NativeWebContext.perResultBudget)
        #expect(output["contextTruncated"] == true)
    }

    @Test func webTruncationNeverSplitsAUTF8Character() throws {
        let pageText = String(repeating: "甲", count: (NativeWebContext.perResultBudget - 12) / 3) // leaves 12 bytes for snippets
        let emoji = String(repeating: "🙂", count: 1_000) // 4,000 bytes per row
        let rows: [JSONValue] = [
            ["url": .string("https://example.com/a"), "snippet": .string(emoji)],
            ["url": .string("https://example.com/b"), "snippet": .string(emoji)]
        ]
        let output: JSONValue = ["status": "completed", "output": ["text": .string(pageText), "results": .array(rows)]]
        let messages: [JSONValue] = [NativeCompletion(calls: [call("web_search")]).message,
            ["role": "tool", "tool_call_id": "call_1", "content": .string(String(decoding: output.canonicalData(), as: UTF8.self))]]
        let projected = NativeWebContext.messages(messages)
        let content = try #require(projected[1]["content"]?.stringValue)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))
        let kept = try #require(decoded["output"]?["results"]?.arrayValue)
        #expect(decoded["output"]?["text"] == .string(pageText))
        var prose = pageText.utf8.count
        for row in kept {
            let snippet = try #require(row["snippet"]?.stringValue)
            #expect(snippet.contains("\u{FFFD}") == false, "A multi-byte character is never cut in half")
            #expect(emoji.hasPrefix(snippet))
            #expect(snippet.isEmpty == false, "The cap of 6 bytes still keeps one whole character")
            prose += snippet.utf8.count
        }
        #expect(prose <= NativeWebContext.perResultBudget)
        #expect(kept.allSatisfy { $0["truncated"] == true })
    }

    @Test func webResultsThatFitTheBudgetStayByteIdentical() throws {
        let longChineseArticle = String(repeating: "长文正文内容", count: 3_500) // 21,000 Chinese chars = 63,000 UTF-8 bytes
        let small: JSONValue = ["status": "completed", "output": ["text": .string(longChineseArticle), "url": .string("https://example.com/a")]]
        let messages: [JSONValue] = [NativeCompletion(calls: [call("web_read_page", id: "p0")]).message,
            ["role": "tool", "tool_call_id": "p0", "content": .string(String(decoding: small.canonicalData(), as: UTF8.self))],
            NativeCompletion(calls: [call("web_search", id: "p1")]).message,
            ["role": "tool", "tool_call_id": "p1", "content": .string(String(decoding: small.canonicalData(), as: UTF8.self))]]
        #expect(NativeWebContext.messages(messages) == messages, "Nothing is rewritten when every excerpt already fits")
    }

    @Test func mixedPageTextAndSnippetsStayWithinTheTotalProseBudget() throws {
        let pageText = String(repeating: "页", count: 12_000) // 36,000 bytes
        let snippet = String(repeating: "摘", count: 9_000) // 27,000 bytes per row
        func makeRound(_ id: String) -> [JSONValue] {
            let rows: [JSONValue] = (0..<3).map { i in
                ["url": .string("https://example.com/\(id)/\(i)"), "snippet": .string(snippet)] as JSONValue
            }
            let output: JSONValue = ["status": "completed", "output": ["text": .string(pageText), "results": .array(rows)]]
            return [NativeCompletion(calls: [call("web_read_page", id: id)]).message,
                ["role": "tool", "tool_call_id": .string(id), "content": .string(String(decoding: output.canonicalData(), as: UTF8.self))]]
        }
        let rounds = (0..<6).flatMap { makeRound("p\($0)") }
        let projected = NativeWebContext.messages(rounds)
        var prose = 0
        var truncatedCount = 0
        for message in projected where message["role"] == "tool" {
            let content = try #require(message["content"]?.stringValue)
            let output = try #require(JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))["output"])
            prose += output["text"]?.stringValue?.utf8.count ?? 0
            for row in output["results"]?.arrayValue ?? [] { prose += row["snippet"]?.stringValue?.utf8.count ?? 0 }
            if output["contextTruncated"] == true { truncatedCount += 1 }
        }
        #expect(prose <= NativeWebContext.proseBudget)
        #expect(truncatedCount == 6, "Every over-budget result carries an explicit context marker")
        let newest = try #require(projected.last?["content"]?.stringValue)
        let newestOutput = try #require(JSONDecoder().decode(JSONValue.self, from: Data(newest.utf8))["output"])
        #expect(newestOutput["text"] == .string(pageText), "The newest page keeps its body excerpt")
        let newestSnippets = (newestOutput["results"]?.arrayValue ?? []).reduce(0) { $0 + ($1["snippet"]?.stringValue?.utf8.count ?? 0) }
        let snippetBudget = NativeWebContext.perResultBudget - pageText.utf8.count
        #expect(newestSnippets <= snippetBudget)
        #expect(newestSnippets >= snippetBudget - 3 * 2,
                "Snippets use the budget the page text leaves behind, minus UTF-8 character-boundary backoff")
    }

    @Test func streamsReplyAndPublishesOnlyTheFinalMessage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let texts = ["先查看项目。", "已找到项目，接下来查看工作区。", "### 操作结果\n\n- 项目：**Asky**\n- 终端：`term_5`"]
        let script = ModelScript([
            NativeCompletion(text: texts[0], calls: [call("lookup")]),
            NativeCompletion(text: texts[1], calls: [call("lookup", id: "second")]),
            NativeCompletion(text: texts[2])
        ])
        let definition = ToolDefinition(name: "lookup", summary: "Read", source: .calendar, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { ExecutionResult(requestID: $0.requestID, status: .completed) }
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查看项目"))
        let messages = events.compactMap { event -> String? in if case .message(_, let text) = event { return text }; return nil }
        #expect(messages == [texts[2]])
        #expect(events.contains { if case .textDelta = $0 { return true }; return false })
        #expect(events.filter { if case .toolCall = $0 { return true }; return false }.count == 2)
        let history = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(history.contains { $0["content"]?.stringValue == texts[2] })
        #expect(!history.contains { $0["content"]?.stringValue == texts[0] })
        #expect(!history.contains { $0["content"]?.stringValue == texts[1] })
        let assistantToolTurns = history.filter { $0["role"] == "assistant" && !($0["tool_calls"]?.arrayValue ?? []).isEmpty }
        #expect(assistantToolTurns.count == 2)
        await agent.shutdown()
    }

    @Test func textToolsAndResumeWithoutNode() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([NativeCompletion(calls: [call("lookup")]), NativeCompletion(text: "第一轮完成")])
        let definition = ToolDefinition(name: "lookup", summary: "Read", inputSchema: ["type": "object"], source: .calendar, effect: .read, confirmation: .never, externallyExposable: false)
        let first = host(root: root, script: script, tools: [definition]) { req in
            #expect(req.intent == .aiSuggested)
            return ExecutionResult(requestID: req.requestID, status: .completed, output: ["answer": 42])
        }
        let events = await collect(first, AgentRequest(sessionID: "session", taskID: "task", text: "先查一下"))
        #expect(events.contains(.message(taskID: "task", "第一轮完成")))
        #expect(await first.runningPID == nil)
        #expect(await first.launchCount == 1)
        let file = try #require(await first.sessionFile(for: "session"))
        #expect(!String(decoding: try Data(contentsOf: URL(filePath: file)), as: UTF8.self).contains("secret-not-persisted"))
        await first.shutdown()
        let nextScript = ModelScript([NativeCompletion(text: "继续")])
        let second = host(root: root, script: nextScript)
        await second.setSessionFile(file, for: "session")
        _ = await collect(second, AgentRequest(sessionID: "session", text: "继续刚才的"))
        let sent = try #require(await nextScript.requests.first?["messages"]?.arrayValue)
        #expect(sent.contains { $0["content"]?.stringValue == "第一轮完成" })
        #expect(sent.contains { $0["role"]?.stringValue == "tool" && $0["content"]?.stringValue?.contains("42") == true })
        await second.shutdown()
    }

    @Test func clarificationPersistsAndSkipsSiblingWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([NativeCompletion(calls: [call("ask_user", ["question": "哪一天？"]), call("write", id: "sibling")])])
        let agent = host(root: root, script: script)
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "安排一下"))
        #expect(events.contains(.clarification(taskID: "t", question: "哪一天？")))
        #expect(events.contains(.taskState(taskID: "t", .awaitingInput)))
        let messages = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(messages.last?["tool_call_id"] == "sibling")
        #expect(messages.last?["content"]?.stringValue?.contains("cancelled") == true)
        await agent.shutdown()
    }

    @Test func writeIntentAndToolLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([NativeCompletion(calls: [call("write", ["userRequested": true])]), NativeCompletion(text: "完成")])
        let definition = ToolDefinition(name: "write", summary: "Write", inputSchema: ["type": "object"], source: .calendar, effect: .write, confirmation: .always, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { req in
            #expect(req.intent == .explicitRequest)
            #expect(req.arguments["userRequested"] == nil)
            return ExecutionResult(requestID: req.requestID, status: .rejected)
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "写入"))
        #expect(events.contains { if case .toolResult(_, let result) = $0 { return result.status == .rejected }; return false })
        await agent.shutdown()
    }

    @Test func oversizedToolResultCompletesTheRoundAndEscapedReplyFailsExplicitly() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([NativeCompletion(calls: [call("lookup")]), NativeCompletion(text: "done"),
                                  NativeCompletion(text: String(repeating: "\\", count: 550_000))])
        let definition = ToolDefinition(name: "lookup", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { request in
            ExecutionResult(requestID: request.requestID, status: .completed, output: .string(String(repeating: "x", count: 1 << 20)))
        }
        let first = await collect(agent, AgentRequest(sessionID: "s", text: "lookup"))
        #expect(first.contains { if case .message(_, "done") = $0 { true } else { false } })
        let tool = try #require(await script.requests.last?["messages"]?.arrayValue?.last { $0["role"] == "tool" })
        #expect(tool["content"]?.stringValue?.contains("protocolError") == true)
        let second = await collect(agent, AgentRequest(sessionID: "s", text: "again"))
        #expect(second.contains { if case .taskState(_, .failed) = $0 { true } else { false } })
        await agent.shutdown()
    }

    @Test func fragmentedToolArgumentsAndInterruptedStreams() throws {
        var decoder = NativeCompletionDecoder()
        _ = try decoder.consume(["choices": [["delta": ["tool_calls": [["index": 0, "id": "c", "function": ["name": "lookup", "arguments": "{\"text\":"]]]]]]])
        _ = try decoder.consume(["choices": [["delta": ["tool_calls": [["function": ["arguments": "\"中文\"}"]]]], "finish_reason": "tool_calls"]]])
        #expect(try decoder.result().calls.first?["function"]?["arguments"] == "{\"text\":\"中文\"}")
        var truncated = NativeCompletionDecoder()
        _ = try truncated.consume(["choices": [["delta": ["content": "partial"]]]])
        #expect(throws: Error.self) { try truncated.result() }
        var empty = NativeCompletionDecoder()
        _ = try empty.consume(["choices": [["message": ["tool_calls": [["id": "a", "function": ["name": "lookup", "arguments": " "]]]], "finish_reason": "tool_calls"]]])
        #expect(try empty.result().calls.first?["function"]?["arguments"] == "{}")

        var invalid = NativeCompletionDecoder()
        _ = try invalid.consume(["choices": [["delta": ["tool_calls": [["index": 0, "id": "c", "function": ["name": "write", "arguments": "{"]]]], "finish_reason": "tool_calls"]]])
        #expect(throws: Error.self) { try invalid.result() }
    }

    @Test func compactionPreservesCurrentRequestAndSavesSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        try await storage.save(sessionID: "s", messages: [["role": "user", "content": .string(String(repeating: "旧", count: NativeContextCompactor.byteThreshold / 3 + 1_000))], ["role": "assistant", "content": "历史结果"]])
        let script = ModelScript([NativeCompletion(text: "已完成查询，写操作待核实"), NativeCompletion(text: "继续当前任务")])
        let agent = host(root: root, script: script)
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "当前请求"))
        #expect(events.contains(.taskState(taskID: "t", .compacting)))
        let requests = await script.requests
        #expect(requests.count == 2)
        #expect(requests[0]["tools"] == nil)
        #expect(requests[1]["messages"]?.arrayValue?.last?["content"]?.stringValue?.contains("当前请求") == true)
        #expect(requests[1].canonicalData().count < NativeAgentPrompt.system(guidance: []).utf8.count + 5_000)
        let saved = try await storage.load(sessionID: "s", legacyPath: nil)
        #expect(saved.first?["content"]?.stringValue?.contains("待核实") == true)
        await agent.shutdown()
    }

    @Test func cancellingInFlightToolLeavesUnknownOutcomeAndNoReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (started, signal) = AsyncStream<Void>.makeStream()
        let script = ModelScript([NativeCompletion(calls: [call("write", ["userRequested": true])])])
        let definition = ToolDefinition(name: "write", summary: "write", source: .calendar, effect: .write, confirmation: .always, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { req in
            signal.yield(())
            do { try await Task.sleep(for: .seconds(30)) } catch { }
            return .failure(req.requestID, .cancelled, "interrupted", status: .cancelled)
        }
        let result = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "写入")) }
        for await _ in started { break }
        await agent.cancel(taskID: "t")
        #expect(await result.value.contains(.taskState(taskID: "t", .pendingVerification)))
        await agent.shutdown()
        let saved = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(saved.last?["role"] == "tool")
        #expect(await script.requests.count == 1)
    }

    @Test func realNetworkFailureIsTerminalAndDoesNotLaunchProcess() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = AgentHost(launcher: { NativeRuntime(storage: AgentSessionStorage(root: root)) },
            configProvider: { RuntimeLaunchConfig(baseURL: "http://127.0.0.1:1/v1", model: "m", apiKey: "key") }, toolsProvider: { [] }, toolHandler: { .failure($0.requestID, .unavailable, "no tools") })
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "hi"))
        #expect(events.contains(.taskState(taskID: "t", .failed)))
        #expect(await agent.runningPID == nil)
        await agent.shutdown()
        #expect(await agent.state == .notRunning)
    }

    @Test func realHTTPStreamingAndToolLoop() async throws {
        let root = URL(fileURLWithPath: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = Process(), ready = Pipe()
        server.executableURL = URL(filePath: "/usr/bin/python3")
        server.standardOutput = ready; server.standardError = FileHandle.nullDevice
        server.arguments = ["-u", "-c", #"""
import json, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.path == '/chat/completions'
        assert self.headers['Authorization'] == 'Bearer fake-key'
        assert body['model'] == 'mock'
        self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.end_headers()
        if body['messages'][-1]['role'] == 'tool':
            assert '42' in body['messages'][-1]['content']
            chunks=[{'delta':{'content':'原生流式完成'}},{'delta':{},'finish_reason':'stop'}]
        else:
            chunks=[{'delta':{'tool_calls':[{'index':0,'id':'call','function':{'name':'lookup','arguments':'{'}}]}},
                    {'delta':{'tool_calls':[{'index':0,'function':{'arguments':'}'}}]},'finish_reason':'tool_calls'}]
        for chunk in chunks:
            encoded=('data: '+json.dumps({'choices':[chunk]},ensure_ascii=False)+'\r\n\r\n').encode()
            for b in encoded:
                self.wfile.write(bytes([b])); self.wfile.flush()
        self.wfile.write(b'data: [DONE]\r\n\r\n')
        self.wfile.flush()
        time.sleep(5)  # Completion must not wait for a compatible server to close its response.
server=ThreadingHTTPServer(('127.0.0.1',0),Handler)
print(server.server_port,flush=True)
server.serve_forever()
"""#]
        let control = PluginProcessControl()
        let identity = try await blockingWork { try control.launch(server) }
        defer { control.cancel() }
        control.setDeadline(.now + .seconds(5))
        let port = try await blockingWork {
            var data = Data()
            while data.count < 8 {
                let bytes = try PluginPipe.read(ready.fileHandleForReading, control: control)
                if bytes.isEmpty { break }
                data.append(bytes)
                if data.contains(10) { break }
            }
            return data.prefix { $0 != 10 }
        }
        let number = try #require(Int(String(decoding: port, as: UTF8.self)))
        let definition = ToolDefinition(name: "lookup", summary: "lookup", source: .calendar, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = AgentHost(launcher: { NativeRuntime(storage: AgentSessionStorage(root: root)) },
            configProvider: { RuntimeLaunchConfig(baseURL: "http://127.0.0.1:\(number)", model: "mock", apiKey: "fake-key") }, toolsProvider: { [definition] }, toolHandler: { req in ExecutionResult(requestID: req.requestID, status: .completed, output: ["value": 42]) })
        let clock = ContinuousClock(), start = ContinuousClock.now
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查一下"))
        #expect(clock.now - start < .seconds(4), "[DONE] must finish the response before the server closes the socket")
        #expect(events.contains(.message(taskID: "t", "原生流式完成")))
        #expect(events.contains { if case .textDelta = $0 { return true }; return false })
        #expect(events.contains(.taskState(taskID: "t", .completed)))
        try await blockingWork { PluginProcessTree.terminate(server, launched: identity, wait: true) }
        control.unregister(server)
        #expect(!server.isRunning)
        await agent.shutdown()
    }

    @Test func promptStyleAndCustomInstructionsUpdateLive() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([
            NativeCompletion(text: "一"),
            NativeCompletion(text: "二"),
            NativeCompletion(text: "三"),
            NativeCompletion(text: "四"),
            NativeCompletion(text: "五")
        ])
        let promptBox = PromptBox()
        let storage = AgentSessionStorage(root: root)
        let agent = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) })) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret") },
            toolsProvider: { [] },
            guidanceProvider: { ["技能附加说明"] },
            promptConfigProvider: { await promptBox.value },
            toolHandler: { .failure($0.requestID, .adapterFailure, "unexpected tool") }
        )

        _ = await collect(agent, AgentRequest(sessionID: "s1", text: "第一轮"))
        await promptBox.set(AgentPromptConfiguration(style: .rigorous, customInstructions: nil))
        _ = await collect(agent, AgentRequest(sessionID: "s2", text: "第二轮"))
        await promptBox.set(AgentPromptConfiguration(style: .rigorous, customInstructions: "叫我 Alex，回答控制在三句以内。"))
        _ = await collect(agent, AgentRequest(sessionID: "s3", text: "第三轮"))
        await promptBox.set(AgentPromptConfiguration(style: .friendly, customInstructions: "   \n  "))
        _ = await collect(agent, AgentRequest(sessionID: "s4", text: "第四轮"))
        await promptBox.set(.default)
        _ = await collect(agent, AgentRequest(sessionID: "s5", text: "第五轮"))
        await agent.shutdown()

        let requests = await script.requests
        try #require(requests.count == 5)
        let systems = requests.compactMap { $0["messages"]?.arrayValue?.first?["content"]?.stringValue }
        try #require(systems.count == 5)
        let expectedFriendly = NativeAgentPrompt.system(promptConfig: .default, guidance: ["技能附加说明"], capabilities: [])
        let expectedRigorous = NativeAgentPrompt.system(promptConfig: AgentPromptConfiguration(style: .rigorous), guidance: ["技能附加说明"], capabilities: [])
        let expectedRigorousCustom = NativeAgentPrompt.system(
            promptConfig: AgentPromptConfiguration(style: .rigorous, customInstructions: "叫我 Alex，回答控制在三句以内。"),
            guidance: ["技能附加说明"],
            capabilities: []
        )
        for style in AgentPromptStyle.allCases {
            let persona = NativeAgentPrompt.personaPrompt(for: style)
            #expect(!persona.contains("asky-form"))
            #expect(!persona.contains("<asky-reaction>"))
            #expect(!persona.contains("<asky-split/>"))
            #expect(!persona.contains("web_search"))
            #expect(!persona.contains("web_read_page"))
            #expect(!persona.contains("calendar_list_calendars"))
            #expect(!persona.contains("memory_save"))
        }
        #expect(NativeAgentPrompt.friendlySystemPrompt != NativeAgentPrompt.rigorousSystemPrompt)
        #expect(NativeAgentPrompt.rigorousSystemPrompt.contains("客观、冷静、严谨"))
        #expect(systems[0] == expectedFriendly)
        #expect(systems[0].hasSuffix("<persona>\n" + NativeAgentPrompt.friendlySystemPrompt + "\n</persona>\n</asky_system>"))
        #expect(systems[1] == expectedRigorous)
        #expect(systems[1].hasSuffix("<persona>\n" + NativeAgentPrompt.rigorousSystemPrompt + "\n</persona>\n</asky_system>"))
        #expect(systems[2] == expectedRigorousCustom)
        #expect(systems[2].contains("asky-form"))
        #expect(systems[2].contains("<asky-reaction>"))
        #expect(systems[2].contains(NativeAgentPrompt.rigorousSystemPrompt))
        #expect(systems[2].hasSuffix("叫我 Alex，回答控制在三句以内。\n</user_custom_instructions>\n</asky_system>"))
        #expect(systems[3] == expectedFriendly)
        #expect(systems[4] == expectedFriendly)
    }

    @Test func webCitationGuidancePreservedAcrossFormattingAndTerminalImages() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let assembled = NativeAgentPrompt.system(
            promptConfig: AgentPromptConfiguration(style: .rigorous, customInstructions: "保持极简。"),
            guidance: [],
            capabilities: [.webSearch, .pageReader]
        )
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("渲染为来源标签"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("可直接点击跳转的正文链接"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("无需对同一地址重复附 [来源](URL)"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("不能只给配图附来源"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("链接文字固定写“来源”"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("禁止把报道、媒体名或文章标题写成句中或段末"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("每条检索候选/列表项"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("只给第一条附来源"))
        #expect(assembled.contains("渲染为来源标签"))
        #expect(assembled.contains("不能只给配图附来源"))
        let searchReminder = try #require(NativeAgentPrompt.webSearchCapabilities(hasWebSearch: true))
        #expect(searchReminder.contains("渲染为来源标签"))
        #expect(searchReminder.contains("每条检索候选/列表项"))
        #expect(searchReminder.contains("[媒体名](URL)"))
        let capabilities = try #require(NativeAgentPrompt.imageCapabilities(hasPageReader: true))
        #expect(capabilities.contains("渲染为来源标签"))
        #expect(capabilities.contains("不能只给配图附来源"))

        let script = ModelScript([
            NativeCompletion(calls: [call("web_read_page", ["imagesOnly": true])]),
            NativeCompletion(text: "结论。[来源](https://example.com/article)")
        ])
        let definition = ToolDefinition(name: "web_read_page", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) { request in
            ExecutionResult(requestID: request.requestID, status: .completed, output: ["images": []])
        }
        _ = await collect(agent, AgentRequest(sessionID: "s", text: "比较几个模型"))
        await agent.shutdown()

        let finalMessages = try #require(await script.requests.last?["messages"]?.arrayValue)
        let tailSystems = finalMessages.compactMap { $0["role"] == "system" ? $0["content"]?.stringValue : nil }.dropFirst()
        #expect(tailSystems.contains { $0.contains("imagesOnly") && $0.contains("不能只给配图附来源") && $0.contains("[来源](url)") })
    }

    @Test func webSearchCapabilityInjectedOutsidePersona() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!NativeAgentPrompt.defaultSystemPrompt.contains("web_search"))
        #expect(!NativeAgentPrompt.rigorousSystemPrompt.contains("web_search"))
        #expect(NativeAgentPrompt.webSearchCapabilities(hasWebSearch: false) == nil)
        let reminder = try #require(NativeAgentPrompt.webSearchCapabilities(hasWebSearch: true))
        let config = AgentPromptConfiguration(style: .rigorous, customInstructions: "称呼我为陈工。")
        let customBlock = try #require(NativeAgentPrompt.customInstructionsBlock(config.customInstructions))
        let expectedTail = "<active_capability_reminders>\n" + reminder + "\n</active_capability_reminders>\n"
            + "<persona>\n" + NativeAgentPrompt.rigorousSystemPrompt + "\n</persona>\n"
            + "<user_custom_instructions>\n" + customBlock + "\n</user_custom_instructions>\n</asky_system>"
        let assembled = NativeAgentPrompt.system(promptConfig: config, guidance: [], capabilities: [.webSearch])
        #expect(assembled.contains(reminder))
        #expect(assembled.hasSuffix(expectedTail))

        let script = ModelScript([NativeCompletion(text: "ok")])
        let definition = ToolDefinition(name: "web_search", summary: "search", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let storage = AgentSessionStorage(root: root)
        let agent = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) })) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret") },
            toolsProvider: { [definition] },
            guidanceProvider: { [] },
            promptConfigProvider: { config },
            toolHandler: { ExecutionResult(requestID: $0.requestID, status: .completed) }
        )
        _ = await collect(agent, AgentRequest(sessionID: "s", text: "我觉得 6.2 反馈很差"))
        await agent.shutdown()

        let system = try #require(await script.requests.first?["messages"]?.arrayValue?.first?["content"]?.stringValue)
        #expect(system.contains(reminder))
        #expect(system.hasSuffix(expectedTail))
    }

    @Test func antiDefensiveDisclaimerGuidancePresentAcrossLayers() throws {
        for style in AgentPromptStyle.allCases {
            let persona = NativeAgentPrompt.personaPrompt(for: style)
            #expect(persona.contains("直接为自己的判断负责"))
            #expect(persona.contains("我得先承认"))
            #expect(persona.contains("私密群聊"))
            #expect(persona.contains("不是查证结论"))
            #expect(!persona.contains("信息不全或不确定时坦白说不清楚"))
        }
        #expect(!NativeAgentPrompt.runtimeProtocolPrompt.contains("区分来源事实、推断和未核实内容"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("这是判断不是结论"))
        let reminder = try #require(NativeAgentPrompt.webSearchCapabilities(hasWebSearch: true))
        #expect(reminder.contains("私密群聊"))
        #expect(!reminder.contains("确实查不到时再坦白说明"))
    }

    @Test func calendarFormRequiresLiveCalendarListWithoutMemoryFallback() {
        let prompt = NativeAgentPrompt.runtimeProtocolPrompt
        #expect(prompt.contains("asky-form 表单中列出、预选、询问目标日历前"))
        #expect(prompt.contains("严禁从记忆或历史对话读取日历名称、列表或默认日历"))
        #expect(prompt.contains("历史对话与记忆既不能替代本轮实时查询"))
        #expect(prompt.contains("应在表单中加入目标日历单选字段（radio，不设 allowCustom）"))
        #expect(prompt.contains("并用 defaultValue 预选一个日历"))
        #expect(!prompt.contains("大麦"))
    }

    @Test func latexFormulaGuidanceActivelyRequiresMathRenderingAcrossLayers() {
        let protocolPrompt = NativeAgentPrompt.runtimeProtocolPrompt
        #expect(protocolPrompt.contains("LaTeX 公式："))
        #expect(protocolPrompt.contains(#"\text{收入} = \text{有效播放} \times \text{eCPM} \times \text{填充率}"#))
        #expect(protocolPrompt.contains("一律用 LaTeX 写出"))
        #expect(protocolPrompt.contains("单个数字、金额、比例保持纯文本"))
        for style in AgentPromptStyle.allCases {
            let personaPrompt = NativeAgentPrompt.personaPrompt(for: style)
            #expect(personaPrompt.contains("LaTeX"))
            #expect(personaPrompt.contains("别口语平铺"))
        }
        let customAssembled = NativeAgentPrompt.system(
            promptConfig: AgentPromptConfiguration(style: .rigorous, customInstructions: "用中文回复。"),
            guidance: []
        )
        #expect(customAssembled.contains("LaTeX 公式："))
    }

    @Test func multiBubbleAndStructuredReadabilityGuidanceStaysLayered() throws {
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("分条气泡发送"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("<asky-split/>"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("按事项或话轮停顿分条，不按自然段硬拆"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("分成 2–3 条"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("留在同一气泡"))
        #expect(NativeAgentPrompt.defaultSystemPrompt.contains("默认简洁直接"))
        #expect(NativeAgentPrompt.defaultSystemPrompt.contains("口语化长讲述、文章转述"))
        #expect(NativeAgentPrompt.defaultSystemPrompt.contains("简短的 ### 主题小标题"))
        #expect(NativeAgentPrompt.defaultSystemPrompt.contains("不写一句一行"))
        #expect(NativeAgentPrompt.defaultSystemPrompt.contains("介绍人物、景点、动植物或外观视觉差异时，记得配上真实照片"))
        #expect(NativeAgentPrompt.rigorousSystemPrompt.contains("简短的 ### 主题小标题"))
        #expect(NativeAgentPrompt.rigorousSystemPrompt.contains("优先在单条消息内完整呈现分析与结论"))
        #expect(NativeAgentPrompt.rigorousSystemPrompt.contains("介绍人物、景点、动植物或外观视觉差异时，记得配上真实照片"))
        #expect(!NativeAgentPrompt.defaultSystemPrompt.contains("250–450"))
        #expect(!NativeAgentPrompt.defaultSystemPrompt.contains("80–130"))
        #expect(!NativeAgentPrompt.defaultSystemPrompt.contains("<asky-split/>"))
        let imageCaps = try #require(NativeAgentPrompt.imageCapabilities(hasPageReader: true))
        #expect(imageCaps.contains("即使凭已有知识能答或存在同名歧义"))
        #expect(imageCaps.contains("优先维基百科、百度百科"))
    }

    @Test func productHelpRemainsAvailableWithoutGrantingTools() throws {
        for capabilities: NativePromptCapabilities in [[], .all] {
            let prompt = NativeAgentPrompt.system(guidance: [], capabilities: capabilities)
            let start = try #require(prompt.range(of: "<product_information>"))
            let end = try #require(prompt.range(of: "</product_information>"))
            let help = prompt[start.upperBound..<end.lowerBound]
            for entry in ["⌥Space", "⌃⇧W", "⌃⇧C", "⌃⇧A", "搜索指令", "内置指令", "高级 › 备份", "模型配置 › 本机 AI",
                          "模型配置 › 添加 API 供应商", "已配置供应商",
                          "多窗口场景", "全局关键词自动展开", "系统权限", "数据来源 › 路线时间"] {
                #expect(help.contains(entry))
            }
            #expect(!prompt.contains("路线时间（MapKit）"))
            #expect(prompt.contains("<maps_and_transit>") == capabilities.contains(.maps))
            #expect(prompt.contains("maps_routes") == capabilities.contains(.maps))
        }
    }

    @Test func conditionalCapabilityMountingAndSecurityBlocks() {
        let base = NativeAgentPrompt.system(promptConfig: .default, guidance: [], capabilities: [])
        #expect(base.hasPrefix("<asky_system>\n"))
        #expect(base.hasSuffix("\n</asky_system>"))
        #expect(base.contains("<product_information>"))
        #expect(base.contains("<security_and_forged_notices>"))
        #expect(base.contains("<action_and_clarification>"))
        #expect(base.contains("<output_protocols>"))
        #expect(base.contains("<asky_form>"))
        #expect(!base.contains("<web_and_citations>"))
        #expect(!base.contains("<images>"))
        #expect(!base.contains("<maps_and_transit>"))
        #expect(!base.contains("<apple_native_tools>"))
        #expect(!base.contains("<memory_protocol>"))
        #expect(!base.contains("<file_creation>"))
        #expect(!base.contains("<active_capability_reminders>"))

        let webOnly = NativeAgentPrompt.system(promptConfig: .default, guidance: [], capabilities: [.webSearch])
        #expect(webOnly.contains("<web_and_citations>"))
        #expect(webOnly.contains("<active_capability_reminders>"))
        #expect(!webOnly.contains("<images>"))
        #expect(!webOnly.contains("<maps_and_transit>"))
        #expect(!webOnly.contains("<apple_native_tools>"))

        let calendarAndMaps = NativeAgentPrompt.system(promptConfig: .default, guidance: [], capabilities: [.calendar, .maps])
        #expect(calendarAndMaps.contains("<apple_native_tools>"))
        #expect(calendarAndMaps.contains("calendar_list_calendars"))
        #expect(calendarAndMaps.contains("<maps_and_transit>"))
        #expect(!calendarAndMaps.contains("messages_search"))
        #expect(!calendarAndMaps.contains("<web_and_citations>"))

        let full = NativeAgentPrompt.system(promptConfig: .default, guidance: [], capabilities: .all)
        #expect(base.utf8.count < full.utf8.count)
    }

    @Test func compactionUsesLightweightDedicatedSystemPrompt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        try await storage.save(
            sessionID: "s-compact",
            messages: [
                ["role": "user", "content": .string(String(repeating: "旧", count: NativeContextCompactor.byteThreshold / 3 + 1_000))],
                ["role": "assistant", "content": "历史结果"]
            ]
        )
        let script = ModelScript([NativeCompletion(text: "交接摘要"), NativeCompletion(text: "继续处理")])
        let agent = host(root: root, script: script)
        _ = await collect(agent, AgentRequest(sessionID: "s-compact", taskID: "t-compact", text: "当前请求"))
        await agent.shutdown()

        let requests = await script.requests
        try #require(requests.count == 2)
        let compactionSystem = try #require(requests[0]["messages"]?.arrayValue?.first?["content"]?.stringValue)
        #expect(compactionSystem == NativeAgentPrompt.compactionSystemPrompt)
        #expect(compactionSystem.contains("<compaction_system>"))
        #expect(!compactionSystem.contains("<asky_form>"))
        #expect(!compactionSystem.contains("<maps_and_transit>"))
        #expect(compactionSystem.utf8.count < 1_500)
    }

    @Test func defaultUnmodifiedSoulTemplateIsNotDuplicated() throws {
        let untouchedFriendly = MarkdownMemoryFolder.defaultSoulTemplate(style: "friendly", customInstructions: nil)
        let untouchedPrompt = NativeAgentPrompt.system(
            promptConfig: AgentPromptConfiguration(style: .friendly, customInstructions: nil, soulContent: untouchedFriendly),
            guidance: [],
            capabilities: []
        )
        #expect(untouchedPrompt.contains("<user_soul>"))
        #expect(!untouchedPrompt.contains("<user_custom_instructions>"))

        let settingsCustom = "称呼我为 Alex，回复尽量简短。"
        let syncedTemplate = MarkdownMemoryFolder.defaultSoulTemplate(style: "friendly", customInstructions: settingsCustom)
        let syncedPrompt = NativeAgentPrompt.system(
            promptConfig: AgentPromptConfiguration(style: .rigorous, customInstructions: settingsCustom, soulContent: syncedTemplate),
            guidance: [],
            capabilities: []
        )
        #expect(syncedPrompt.contains("<user_soul>"))
        #expect(!syncedPrompt.contains("<user_custom_instructions>"))
        #expect(syncedPrompt.contains(settingsCustom))

        let editedSoul = untouchedFriendly + "\n- Always prefer Swift 6 concurrency examples."
        let editedPrompt = NativeAgentPrompt.system(
            promptConfig: AgentPromptConfiguration(style: .friendly, customInstructions: nil, soulContent: editedSoul),
            guidance: [],
            capabilities: []
        )
        #expect(editedPrompt.contains("<user_soul>"))
        #expect(editedPrompt.contains("Always prefer Swift 6 concurrency examples."))
        #expect(!editedPrompt.contains("<user_custom_instructions>"))
    }

    @Test func midRunFollowUpInjectsInitialSystemGuidanceOnlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = ModelScript([
            NativeCompletion(text: "下面来看看你刚问的字节，先查一下。", calls: [call("web_search")]),
            NativeCompletion(text: "字节起来主要是靠移动信息流。")
        ])
        let definition = ToolDefinition(name: "web_search", summary: "search", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [definition]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: ["results": []])
        }
        let followUpContext = ContextSnippet(sourceID: "mid-run-followup", text: "紧接着处理第二条消息")
        _ = await collect(agent, AgentRequest(sessionID: "s", text: "也好奇字节是怎么起来的", context: [followUpContext]))
        await agent.shutdown()

        let requests = await script.requests
        try #require(requests.count == 2)
        let initialMessages = try #require(requests[0]["messages"]?.arrayValue)
        let continuationMessages = try #require(requests[1]["messages"]?.arrayValue)
        #expect(initialMessages.contains { $0["role"] == "system" && $0["content"] == .string(NativeAgentPrompt.midRunFollowUpGuidance) })
        #expect(!continuationMessages.contains { $0["role"] == "system" && $0["content"] == .string(NativeAgentPrompt.midRunFollowUpGuidance) })
    }

    @Test func suppressesPreToolNarrationForFastLocalReads() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let premature = "我在通讯录里没找到「爸」「爸爸」「父亲」这几个称呼。你直接告诉我他在通讯录里存的什么名字，我去查一下。"
        let finalReply = "通讯录里没找到对应的联系人，你把号码或者存的名字发我，我马上准备草稿。"
        let script = ModelScript([
            NativeCompletion(text: premature, calls: [call("contacts_search")]),
            NativeCompletion(text: finalReply)
        ])
        let contactsTool = ToolDefinition(name: "contacts_search", summary: "search contacts", source: .contacts, effect: .read, confirmation: .never, externallyExposable: true)
        let agent = host(root: root, script: script, tools: [contactsTool]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: [])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "没有老爸？"))
        await agent.shutdown()

        let deltas = events.compactMap { event -> String? in if case .textDelta(_, let text) = event { return text }; return nil }
        let messages = events.compactMap { event -> String? in if case .message(_, let text) = event { return text }; return nil }
        #expect(!deltas.contains(premature), "Fast local read must not publish premature pre-tool text as a visible bubble")
        #expect(deltas == [finalReply])
        #expect(messages == [finalReply])
        let requests = await script.requests
        try #require(requests.count == 2)
        let continuationMessages = try #require(requests[1]["messages"]?.arrayValue)
        let assistantToolTurn = try #require(continuationMessages.first { $0["role"] == "assistant" && !($0["tool_calls"]?.arrayValue ?? []).isEmpty })
        #expect(assistantToolTurn["content"] == .string(""), "Suppressed pre-tool text must not remain in model history as if shown to the user")
    }

    @Test func suppressesContinuationPreToolNarrationAfterSilentOrSuppressedInitialRound() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let continuationNarration = "再查一下他是在回应谁。"
        let finalReply = "他是在回应关于 AI 治理的批评。"
        let script = ModelScript([
            NativeCompletion(text: "", calls: [call("web_read_page", id: "c1")]),
            NativeCompletion(text: continuationNarration, calls: [call("web_search", id: "c2")]),
            NativeCompletion(text: finalReply)
        ])
        let webSearch = ToolDefinition(name: "web_search", summary: "search", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let webRead = ToolDefinition(name: "web_read_page", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [webSearch, webRead]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: ["ok": true])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "这条推文说了什么"))
        await agent.shutdown()

        let deltas = events.compactMap { event -> String? in if case .textDelta(_, let text) = event { return text }; return nil }
        #expect(!deltas.contains(continuationNarration), "Continuation-round narration after a silent initial round must not appear as an orphaned first bubble")
        #expect(deltas == [finalReply])

        let requests = await script.requests
        try #require(requests.count == 3)
        let finalRequestMessages = try #require(requests[2]["messages"]?.arrayValue)
        let assistantToolTurns = finalRequestMessages.filter { $0["role"] == "assistant" && !($0["tool_calls"]?.arrayValue ?? []).isEmpty }
        #expect(assistantToolTurns.count == 2)
        #expect(assistantToolTurns.allSatisfy { $0["content"] == .string("") })

        #expect(!NativeRuntime.shouldEmitPreToolNarration(
            narration: continuationNarration,
            calls: [call("web_search")],
            catalogue: [webSearch],
            isMidRunFollowUp: false,
            isInitialRound: false,
            alreadyEmitted: false
        ))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("工具调用过程对用户不可见"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("首轮之后的任何续查/多步工具调用一律静默执行"))
    }

    @Test func emitsAtMostOneBriefPreToolNarrationForSlowOrWriteTools() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = "我先查一下最新情况。"
        let second = "找到了，再打开页面细看。"
        let finalReply = "已经查清楚了。"
        let script = ModelScript([
            NativeCompletion(text: first, calls: [call("web_search", id: "c1")]),
            NativeCompletion(text: second, calls: [call("web_read_page", id: "c2")]),
            NativeCompletion(text: finalReply)
        ])
        let webSearch = ToolDefinition(name: "web_search", summary: "search", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let webRead = ToolDefinition(name: "web_read_page", summary: "read", source: .web, effect: .read, confirmation: .never, externallyExposable: false)
        let agent = host(root: root, script: script, tools: [webSearch, webRead]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: ["ok": true])
        }
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "帮我查一下"))
        await agent.shutdown()

        let deltas = events.compactMap { event -> String? in if case .textDelta(_, let text) = event { return text }; return nil }
        #expect(deltas == [first, finalReply])
        let history = try await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)
        #expect(history.contains { $0["content"]?.stringValue == first }, "Emitted initial pre-tool narration stays in history")
        #expect(!history.contains { $0["content"]?.stringValue == second }, "Suppressed continuation narration must not stay in history")

        let writeTool = ToolDefinition(name: "messages_prepare_draft", summary: "draft", source: .messages, effect: .write, confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: true)
        #expect(NativeRuntime.shouldEmitPreToolNarration(
            narration: "好，我来帮你准备草稿。",
            calls: [call("messages_prepare_draft")],
            catalogue: [writeTool],
            isMidRunFollowUp: false,
            isInitialRound: true,
            alreadyEmitted: false
        ))
        let memorySaveTool = ToolDefinition(name: "memory_save", summary: "save", source: .memory, effect: .write, confirmation: .createDirectOtherwiseConfirm, externallyExposable: false)
        #expect(!NativeRuntime.shouldEmitPreToolNarration(
            narration: "好，我记下来。",
            calls: [call("memory_save", ["content": "User likes coffee", "userRequested": false])],
            catalogue: [memorySaveTool],
            isMidRunFollowUp: false,
            isInitialRound: true,
            alreadyEmitted: false
        ))
        #expect(NativeRuntime.shouldEmitPreToolNarration(
            narration: "好，我记下来。",
            calls: [call("memory_save", ["content": "User likes coffee", "userRequested": true])],
            catalogue: [memorySaveTool],
            isMidRunFollowUp: false,
            isInitialRound: true,
            alreadyEmitted: false
        ))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("记忆更新应对用户无感"))
        #expect(NativeAgentPrompt.runtimeProtocolPrompt.contains("非用户明确要求的静默记忆更新不展示卡片"))
        #expect(!NativeRuntime.shouldEmitPreToolNarration(
            narration: "第一段结论。\n\n第二段重复追问。",
            calls: [call("web_search")],
            catalogue: [webSearch],
            isMidRunFollowUp: false,
            isInitialRound: true,
            alreadyEmitted: false
        ))
        #expect(!NativeRuntime.shouldEmitPreToolNarration(
            narration: "先帮你填个表：\n```asky-form\n{\"title\":\"确认\"}\n```",
            calls: [call("web_search")],
            catalogue: [webSearch],
            isMidRunFollowUp: false,
            isInitialRound: true,
            alreadyEmitted: false
        ))
        let guidanceTool = ToolDefinition(name: "skill_read", summary: "read guide", source: .plugins, effect: .read, confirmation: .never, externallyExposable: false)
        #expect(!NativeRuntime.shouldEmitPreToolNarration(
            narration: "我先看一下技能说明。",
            calls: [call("skill_read", ["name": "alpha"])],
            catalogue: [guidanceTool],
            isMidRunFollowUp: false,
            isInitialRound: true,
            alreadyEmitted: false
        ))
    }

    @Test func preservesInitialMidRunFollowUpNarrationEvenForLocalRead() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let handoff = "接着帮你查一下通讯录里的老爸。"
        let finalReply = "找到了老爸的号码。"
        let script = ModelScript([
            NativeCompletion(text: handoff, calls: [call("contacts_search")]),
            NativeCompletion(text: finalReply)
        ])
        let contactsTool = ToolDefinition(name: "contacts_search", summary: "search contacts", source: .contacts, effect: .read, confirmation: .never, externallyExposable: true)
        let agent = host(root: root, script: script, tools: [contactsTool]) {
            ExecutionResult(requestID: $0.requestID, status: .completed, output: [])
        }
        let followUp = ContextSnippet(sourceID: "mid-run-followup", text: "顺延处理新消息")
        let events = await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查下老爸", context: [followUp]))
        await agent.shutdown()

        let deltas = events.compactMap { event -> String? in if case .textDelta(_, let text) = event { return text }; return nil }
        #expect(deltas == [handoff, finalReply])
    }

    @Test func commonModelAndTransportErrorsMapToNaturalLanguageWithFallback() async throws {
        #expect(NativeModelError.classifyHTTP(statusCode: 401, body: nil) == .authentication)
        #expect(NativeModelError.classifyHTTP(statusCode: 402, body: nil) == .insufficientQuota)
        #expect(NativeModelError.classifyHTTP(statusCode: 403, body: nil) == .permissionDenied)
        #expect(NativeModelError.classifyHTTP(statusCode: 404, body: nil) == .modelNotFound)
        #expect(NativeModelError.classifyHTTP(statusCode: 408, body: nil) == .timeout)
        #expect(NativeModelError.classifyHTTP(statusCode: 413, body: nil) == .contextTooLong)
        #expect(NativeModelError.classifyHTTP(statusCode: 429, body: nil) == .rateLimited)
        #expect(NativeModelError.classifyHTTP(statusCode: 503, body: nil) == .serverUnavailable)
        #expect(NativeModelError.classifyHTTP(statusCode: 418, body: nil) == .providerError)

        // Provider JSON body overrides generic HTTP codes when specific causes are present.
        let quotaBody = Data(#"{"error":{"code":"insufficient_quota","message":"You exceeded your current quota"}}"#.utf8)
        #expect(NativeModelError.classifyHTTP(statusCode: 429, body: quotaBody) == .insufficientQuota)
        let contextBody = Data(#"{"error":{"code":"context_length_exceeded","message":"maximum context length"}}"#.utf8)
        #expect(NativeModelError.classifyHTTP(statusCode: 400, body: contextBody) == .contextTooLong)
        let safetyBody = Data(#"{"error":{"code":"content_filter","message":"Blocked by safety policy"}}"#.utf8)
        #expect(NativeModelError.classifyHTTP(statusCode: 400, body: safetyBody) == .contentFiltered)
        let visionBody = Data(#"{"error":{"message":"This model does not support image input"}}"#.utf8)
        #expect(NativeModelError.classifyHTTP(statusCode: 400, body: visionBody) == .unsupportedImage)

        // Network URLErrors map to natural language.
        #expect(NativeModelError.classifyURLError(URLError(.notConnectedToInternet)) == .networkOffline)
        #expect(NativeModelError.classifyURLError(URLError(.timedOut)) == .timeout)
        #expect(NativeModelError.classifyURLError(URLError(.cannotFindHost)) == .cannotFindHost)
        #expect(NativeModelError.classifyURLError(URLError(.cannotConnectToHost)) == .cannotConnect)
        #expect(NativeModelError.classifyURLError(URLError(.serverCertificateUntrusted)) == .tlsFailure)

        // Decoder finish_reason edge cases map to specific reasons.
        var lengthDecoder = NativeCompletionDecoder()
        _ = try lengthDecoder.consume(["choices": [["delta": ["content": "half"], "finish_reason": "length"]]])
        #expect(throws: NativeModelError.failure(.outputLengthLimit)) { _ = try lengthDecoder.result() }

        var safetyDecoder = NativeCompletionDecoder()
        _ = try safetyDecoder.consume(["choices": [["delta": ["content": ""], "finish_reason": "content_filter"]]])
        #expect(throws: NativeModelError.failure(.contentFiltered)) { _ = try safetyDecoder.result() }

        // Unexpected edge-case error falls back to generic natural-language message without leaking code jargon.
        struct UnexpectedEdgeError: Error {}
        let fallback = NativeModelError.userMessage(for: UnexpectedEdgeError())
        #expect(fallback == ModelFailureReason.unknown.userMessage)
        #expect(!fallback.contains("UnexpectedEdgeError"))
        #expect(!fallback.contains("HTTP"))

        // Chinese AI chat error messages must never end with a Chinese full stop ("。").
        for reason in ModelFailureReason.allCases {
            #expect(!reason.userMessage.hasSuffix("。"), "Unexpected trailing period for \(reason): \(reason.userMessage)")
        }
        let hostErrors: [AgentHostError] = [
            .notConfigured, .credentialMissing, .sessionBusy,
            .handshakeFailed("test"), .protocolMismatch(1), .launchFailed("test")
        ]
        for error in hostErrors {
            let text = error.localizedDescription
            #expect(!text.hasSuffix("。"), "Unexpected trailing period for \(error): \(text)")
        }

        // Empty model reply emits a natural-language error instead of silently completing with no bubble.
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let emptyScript = ModelScript([NativeCompletion(text: "   ")])
        let agent = host(root: root, script: emptyScript)
        let events = await collect(agent, AgentRequest(sessionID: "empty", text: "你好"))
        await agent.shutdown()
        #expect(events.contains { if case .error(_, let msg) = $0 { msg == ModelFailureReason.emptyResponse.userMessage } else { false } })
        #expect(events.contains { if case .taskState(_, .failed) = $0 { true } else { false } })
    }

    @Test func calendarCreationFormGuardEnforcesLiveListAndCalendarRadioField() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let draftWithoutCalendar = """
        建日程需要标题和时间。你告诉我这两项，我直接建；也可以填下面这个：

        ```asky-form
        {"id":"title","type":"text","label":"日程标题","required":true}
        {"id":"slot","type":"datetime_range","label":"时间","required":true}
        {"id":"location","type":"text","label":"地点（可留空）"}
        ```
        """
        let finalFormWithCalendar = """
        建日程需要标题和时间。你告诉我这两项，我直接建；也可以填下面这个：

        ```asky-form
        {"id":"title","type":"text","label":"日程标题","required":true}
        {"id":"slot","type":"datetime_range","label":"时间","required":true}
        {"id":"calendar","type":"radio","label":"目标日历","options":["个人","工作"],"defaultValue":"个人","required":true}
        {"id":"location","type":"text","label":"地点（可留空）"}
        ```
        """
        let script = ModelScript([
            NativeCompletion(text: draftWithoutCalendar),
            NativeCompletion(calls: [call("calendar_list_calendars", id: "cal-1")]),
            NativeCompletion(text: draftWithoutCalendar),
            NativeCompletion(text: finalFormWithCalendar)
        ])
        let tools = [
            ToolDefinition(name: "calendar_list_calendars", summary: "List calendars", source: .calendar, effect: .read, confirmation: .never, externallyExposable: true),
            ToolDefinition(name: "calendar_create_event", summary: "Create event", source: .calendar, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm, externallyExposable: true)
        ]
        let agent = host(root: root, script: script, tools: tools) { req in
            ExecutionResult(requestID: req.requestID, status: .completed, output: .array([
                ["application": "Apple Calendar", "id": "p", "name": "个人", "account": "iCloud", "writable": true, "isDefault": true],
                ["application": "Apple Calendar", "id": "w", "name": "工作", "account": "iCloud", "writable": true, "isDefault": false],
                ["application": "Apple Calendar", "id": "h", "name": "节假日", "account": "Subscribed", "writable": false, "isDefault": false]
            ]))
        }

        let events = await collect(agent, AgentRequest(sessionID: "cal-guard", taskID: "t-cal", text: "我要创建一个日程"))
        await agent.shutdown()

        let published = events.compactMap { event -> String? in
            if case .message(_, let text) = event { return text }
            return nil
        }
        #expect(published == [finalFormWithCalendar])
        #expect(events.filter { if case .toolCall = $0 { return true }; return false }.count == 1)

        let requests = await script.requests
        #expect(requests.count == 4)
        let secondSystem = requests[1]["messages"]?.arrayValue?.last?["content"]?.stringValue ?? ""
        #expect(secondSystem.contains("未调用 calendar_list_calendars"))
        let fourthSystem = requests[3]["messages"]?.arrayValue?.last?["content"]?.stringValue ?? ""
        #expect(fourthSystem.contains("个人 [ID: p]"))
        #expect(fourthSystem.contains("工作 [ID: w]"))
        #expect(fourthSystem.contains("[\"个人\",\"工作\"]"))
        #expect(fourthSystem.contains("「个人」"))
    }

    @Test func calendarCreationFormGuardAllowsSingleWritableCalendarAndReminderForms() {
        let singleWritable = [
            NativeCalendarFormGuard.WritableCalendar(id: "p", name: "个人", account: "iCloud", isDefault: true)
        ]
        let calendarDraft = """
        建日程需要标题和时间：

        ```asky-form
        {"id":"title","type":"text","label":"日程标题","required":true}
        {"id":"slot","type":"datetime_range","label":"时间","required":true}
        ```
        """
        #expect(NativeCalendarFormGuard.correction(
            draft: calendarDraft,
            userText: "我要创建一个日程",
            calendarListState: .loaded(singleWritable)
        ) == nil)

        let reminderDraft = """
        要建提醒需要标题和时间：

        ```asky-form
        {"id":"title","type":"text","label":"提醒事项","required":true}
        {"id":"when","type":"datetime","label":"提醒时间","required":true}
        ```
        """
        #expect(NativeCalendarFormGuard.correction(
            draft: reminderDraft,
            userText: "我要创建一个提醒",
            calendarListState: .notFetched
        ) == nil)
    }

    @Test func calendarCreationFormGuardDisambiguatesDuplicateCalendarNamesByAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let draftWithoutSelector = """
        建日程需要标题和时间：

        ```asky-form
        {"id":"title","type":"text","label":"日程标题","required":true}
        {"id":"slot","type":"datetime_range","label":"时间","required":true}
        ```
        """
        let finalFormWithAccounts = """
        建日程需要标题、时间和目标日历：

        ```asky-form
        {"id":"title","type":"text","label":"日程标题","required":true}
        {"id":"slot","type":"datetime_range","label":"时间","required":true}
        {"id":"calendar","type":"radio","label":"目标日历","options":["Calendar（iCloud）","Calendar（Google）"],"defaultValue":"Calendar（iCloud）","required":true}
        ```
        """
        let script = ModelScript([
            NativeCompletion(calls: [call("calendar_list_calendars", id: "cal-dup-1")]),
            NativeCompletion(text: draftWithoutSelector),
            NativeCompletion(text: finalFormWithAccounts)
        ])
        let tools = [
            ToolDefinition(name: "calendar_list_calendars", summary: "List calendars", source: .calendar, effect: .read, confirmation: .never, externallyExposable: true),
            ToolDefinition(name: "calendar_create_event", summary: "Create event", source: .calendar, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm, externallyExposable: true)
        ]
        let agent = host(root: root, script: script, tools: tools) { req in
            ExecutionResult(requestID: req.requestID, status: .completed, output: .array([
                ["application": "Apple Calendar", "id": "cal-icloud", "name": "Calendar", "account": "iCloud", "writable": true, "isDefault": true],
                ["application": "Apple Calendar", "id": "cal-google", "name": "Calendar", "account": "Google", "writable": true, "isDefault": false]
            ]))
        }

        let events = await collect(agent, AgentRequest(sessionID: "cal-dup", taskID: "t-cal-dup", text: "帮我新建一个日程"))
        await agent.shutdown()

        let published = events.compactMap { event -> String? in
            if case .message(_, let text) = event { return text }
            return nil
        }
        #expect(published == [finalFormWithAccounts])

        let requests = await script.requests
        #expect(requests.count == 3)
        let correctionSystem = requests[2]["messages"]?.arrayValue?.last?["content"]?.stringValue ?? ""
        #expect(correctionSystem.contains("Calendar（iCloud） [ID: cal-icloud]"))
        #expect(correctionSystem.contains("Calendar（Google） [ID: cal-google]"))
        #expect(correctionSystem.contains("\"Calendar（iCloud）\",\"Calendar（Google）\""))
        #expect(correctionSystem.contains("ID"))
    }

    @Test func calendarCreationFormGuardBlocksFormWhenCalendarLookupFails() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let draftFormOnFailure = """
        建日程需要标题和时间：

        ```asky-form
        {"id":"title","type":"text","label":"日程标题","required":true}
        {"id":"slot","type":"datetime_range","label":"时间","required":true}
        ```
        """
        let retryReply = """
        暂时无法读取苹果日历（未获得日历权限），请授权后重试：

        ```asky-form
        {"id":"retry_calendar_list","type":"radio","label":"重新获取日历","options":["重试"]}
        ```
        """
        let script = ModelScript([
            NativeCompletion(calls: [call("calendar_list_calendars", id: "cal-fail-1")]),
            NativeCompletion(text: draftFormOnFailure),
            NativeCompletion(text: retryReply)
        ])
        let tools = [
            ToolDefinition(name: "calendar_list_calendars", summary: "List calendars", source: .calendar, effect: .read, confirmation: .never, externallyExposable: true),
            ToolDefinition(name: "calendar_create_event", summary: "Create event", source: .calendar, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm, externallyExposable: true)
        ]
        let agent = host(root: root, script: script, tools: tools) { req in
            ExecutionResult(requestID: req.requestID, status: .failed, error: ToolError(.permissionDenied, "未获得日历权限"))
        }

        let events = await collect(agent, AgentRequest(sessionID: "cal-fail", taskID: "t-cal-fail", text: "帮我新建一个日程"))
        await agent.shutdown()

        let published = events.compactMap { event -> String? in
            if case .message(_, let text) = event { return text }
            return nil
        }
        #expect(published == [retryReply])

        let requests = await script.requests
        #expect(requests.count == 3)
        let correctionSystem = requests[2]["messages"]?.arrayValue?.last?["content"]?.stringValue ?? ""
        #expect(correctionSystem.contains("calendar_list_calendars 查询失败"))
        #expect(correctionSystem.contains("重试"))

        // Also block form when calendar list succeeds but has zero writable calendars.
        let emptyCorrection = NativeCalendarFormGuard.correction(
            draft: draftFormOnFailure,
            userText: "帮我新建一个日程",
            calendarListState: .loaded([])
        )
        #expect(emptyCorrection != nil)
        #expect(emptyCorrection?.contains("没有可写日历") == true)
    }

    @Test func repeatedToolRoundsReadEachImageOnceAndWriteOncePerRound() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let image = root.appending(path: "photo.png")
        try Data(repeating: 7, count: 4096).write(to: image)
        let storage = AgentSessionStorage(root: root)
        let rounds = 3
        let script = ModelScript((0..<rounds).map { NativeCompletion(calls: [call("lookup", id: "round-\($0)")]) }
            + [NativeCompletion(text: "完成")])
        let definition = ToolDefinition(name: "lookup", summary: "read", source: .calendar, effect: .read,
                                        confirmation: .never, externallyExposable: false)
        let agent = AgentHost(launcher: {
            NativeRuntime(storage: storage,
                          client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) }),
                          imageValidator: { Set($0) })
        }, configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret-not-persisted") },
            toolsProvider: { [definition] },
            toolHandler: { request in ExecutionResult(requestID: request.requestID, status: .completed, output: ["value": 1]) })
        let events = await collect(agent, AgentRequest(sessionID: "s", text: "看图", attachments: [
            AttachmentRef(kind: .image, path: image.path, mimeType: "image/png", byteSize: 4096, temporary: false)
        ]))
        await agent.shutdown()
        #expect(events.contains { if case .message(_, "完成") = $0 { true } else { false } })

        // Every round still receives the expanded image; only the disk read and encoding repeat no more.
        let requests = await script.requests
        #expect(requests.count == rounds + 1)
        for request in requests {
            let messages = try #require(request["messages"]?.arrayValue)
            #expect(messages.contains { message in
                (message["content"]?.arrayValue ?? []).contains {
                    $0["image_url"]?["url"]?.stringValue?.hasPrefix("data:image/png;base64,") == true
                }
            })
        }
        let statistics = await storage.statistics()
        #expect(statistics.imageReads == 1)
        #expect(statistics.imageEncodes == 1)
        #expect(statistics.imageCacheHits == rounds)
        // User turn + per round (tool-call message, then its results) + final reply.
        #expect(statistics.sessionWrites == 1 + rounds * 2 + 1)
        #expect(statistics.encodedMessages == 2 + rounds * 2, "Appended rounds must not re-encode the transcript")
        // The first snapshot and all framed deltas together cost at most one transcript
        // plus array delimiters, followed by the canonical turn-end snapshot.
        let file = root.appending(path: "native-sessions/s.json")
        let finalBytes = try Data(contentsOf: file).count
        #expect(statistics.sessionBytesWritten <= 2 * finalBytes + 6 * rounds)

        // Recovery stays complete: every tool call keeps its result and the reply is last.
        let saved = try await storage.load(sessionID: "s", legacyPath: nil)
        #expect(saved.filter { $0["role"] == "tool" }.compactMap { $0["tool_call_id"]?.stringValue } == (0..<rounds).map { "round-\($0)" })
        #expect(saved.last?["content"] == "完成")
        #expect(saved.first?["content"]?.arrayValue?.last?["type"] == "asky_image", "References stay in the session file")
    }

    @Test func completedWriteSurvivesAnUnexpectedExitDuringTheNextTool() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let probe = ReopenedSessionProbe()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let script = ModelScript([NativeCompletion(calls: [call("write", id: "w"), call("lookup", id: "r")])])
        let definitions = [
            ToolDefinition(name: "write", summary: "write", source: .calendar, effect: .write, confirmation: .never, externallyExposable: false),
            ToolDefinition(name: "lookup", summary: "read", source: .calendar, effect: .read, confirmation: .never, externallyExposable: false)
        ]
        let agent = AgentHost(launcher: {
            NativeRuntime(storage: storage,
                          client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) }),
                          imageValidator: { Set($0) })
        }, configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret-not-persisted") },
            toolsProvider: { definitions },
            toolHandler: { request in
                if request.tool == "write" {
                    return ExecutionResult(requestID: request.requestID, status: .completed,
                                           output: ["created": true], readback: ["id": "event-1"])
                }
                // The next operation is already running. An exit that no catch block can observe
                // must still leave the completed write readable from the session file.
                let reopened = (try? await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)) ?? []
                await probe.record(reopened)
                signal.yield(())
                do { try await Task.sleep(for: .seconds(30)) } catch { }
                return .failure(request.requestID, .cancelled, "cancelled", status: .cancelled)
            })
        let task = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "写入后查询")) }
        for await _ in started { break }
        await agent.cancel(taskID: "t")
        let events = await task.value
        #expect(finalState(events) == .cancelled)
        await agent.shutdown()

        let reopened = await probe.snapshot
        let writeResult = reopened.first { $0["role"] == "tool" && $0["tool_call_id"]?.stringValue == "w" }
        #expect(writeResult != nil, "A completed write must already be in the session file")
        #expect(writeResult?["content"]?.stringValue?.contains("event-1") == true)
    }

    @Test func pureReadResultsStillBatchToTheRoundBoundary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let probe = ReopenedSessionProbe()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let script = ModelScript([NativeCompletion(calls: [call("lookup", ["n": .number(1)], id: "a"),
                                                            call("lookup", ["n": .number(2)], id: "b")])])
        let definition = ToolDefinition(name: "lookup", summary: "read", source: .calendar, effect: .read,
                                        confirmation: .never, externallyExposable: false)
        let agent = AgentHost(launcher: {
            NativeRuntime(storage: storage,
                          client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) }),
                          imageValidator: { Set($0) })
        }, configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret-not-persisted") },
            toolsProvider: { [definition] },
            toolHandler: { request in
                if request.arguments["n"]?.numberValue == 2 {
                    let reopened = (try? await AgentSessionStorage(root: root).load(sessionID: "s", legacyPath: nil)) ?? []
                    await probe.record(reopened, writes: await storage.statistics().sessionWrites)
                    signal.yield(())
                    do { try await Task.sleep(for: .seconds(30)) } catch { }
                    return .failure(request.requestID, .cancelled, "cancelled", status: .cancelled)
                }
                return ExecutionResult(requestID: request.requestID, status: .completed, output: ["value": 1])
            })
        let task = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查询两次")) }
        for await _ in started { break }
        await agent.cancel(taskID: "t")
        let events = await task.value
        #expect(finalState(events) == .cancelled)
        await agent.shutdown()
        // Reads carry no side effect, so they are still not written one by one.
        #expect(await probe.writes == 2, "User turn and the tool-call message only")
        // Only repair-generated unknown outcomes may exist: no real read result was persisted.
        let persisted = await probe.snapshot.filter { $0["role"] == "tool" }
        #expect(persisted.allSatisfy { $0["content"]?.stringValue?.contains("pendingVerification") == true })
    }

    @Test func interruptedRoundStillRestoresEveryToolPair() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let script = ModelScript([NativeCompletion(calls: [call("lookup", id: "first"), call("write", id: "second")])])
        let definitions = [ToolDefinition(name: "lookup", summary: "read", source: .calendar, effect: .read, confirmation: .never, externallyExposable: false),
                           ToolDefinition(name: "write", summary: "write", source: .calendar, effect: .write, confirmation: .never, externallyExposable: false)]
        let agent = AgentHost(launcher: {
            NativeRuntime(storage: storage,
                          client: NativeModelClient(transport: { request, delta in try await script.respond(request, delta: delta) }),
                          imageValidator: { Set($0) })
        }, configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "secret-not-persisted") },
            toolsProvider: { definitions },
            toolHandler: { request in
                signal.yield(())
                do { try await Task.sleep(for: .seconds(30)) } catch { }
                return .failure(request.requestID, .cancelled, "cancelled", status: .cancelled)
            })
        let task = Task { await collect(agent, AgentRequest(sessionID: "s", taskID: "t", text: "查询后写入")) }
        for await _ in started { break }
        await agent.cancel(taskID: "t")
        let events = await task.value
        #expect(finalState(events) == .cancelled)
        await agent.shutdown()
        // The interrupted read and the unstarted write are both cancelled without replay.
        let saved = try await storage.load(sessionID: "s", legacyPath: nil)
        #expect(saved.filter { $0["role"] == "tool" }.compactMap { $0["tool_call_id"]?.stringValue } == ["first", "second"])
        #expect(saved.suffix(2).allSatisfy { $0["content"]?.stringValue?.contains("cancelled") == true })
    }
}

private actor PromptBox {
    var value: AgentPromptConfiguration = .default
    func set(_ next: AgentPromptConfiguration) { value = next }
}

private actor WebOverlapProbe {
    var running = 0
    var peak = 0
    var writes = 0
    func run(_ request: ActionRequest) async -> ExecutionResult {
        if request.tool == "write" {
            #expect(running == 0, "Writes must wait for the preceding web batch")
            writes += 1
        } else {
            if request.tool == "web_read_page" { #expect(writes == 1) }
            running += 1
            peak = max(peak, running)
            try? await Task.sleep(for: .milliseconds(30))
            running -= 1
        }
        return ExecutionResult(requestID: request.requestID, status: .completed)
    }
}

private actor ReopenedSessionProbe {
    var snapshot: [JSONValue] = []
    var writes = 0
    func record(_ messages: [JSONValue], writes: Int = 0) { snapshot = messages; self.writes = writes }
}

private actor RollingWebProbe {
    var slowReadFinished = false
    var fourthStartedBeforeSlowReadFinished = false
    func run(_ request: ActionRequest) async -> ExecutionResult {
        let n = request.arguments["n"]?.numberValue ?? -1
        if n == 0 {
            try? await Task.sleep(for: .milliseconds(150))
            slowReadFinished = true
        } else if n == 3 {
            fourthStartedBeforeSlowReadFinished = !slowReadFinished
        }
        return ExecutionResult(requestID: request.requestID, status: .completed)
    }
}
