import Contracts
import Darwin
import Foundation
import LocalStore
import Resources
import Testing
@testable import ToolService
import os
@testable import AgentHost

private let localRead = ToolDefinition(name: "notes_read", summary: "Notes", source: .notes, effect: .read,
                                      confirmation: .never, externallyExposable: false)
private let model = RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "parent", apiKey: "mock", fastModel: "fast")
private let source = "https://example.test/report?token=original"

private func call(_ name: String, _ id: String, _ arguments: JSONValue = [:]) -> JSONValue {
    ["id": .string(id), "type": "function", "function": ["name": .string(name),
        "arguments": .string(String(decoding: arguments.canonicalData(), as: UTF8.self))]]
}

private func body(_ request: URLRequest) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody))
}

private func mockRunner(_ depth: SubagentDepth, client: NativeModelClient,
                        read: @escaping NativeSubagentRunner.Read) -> NativeSubagentRunner {
    NativeSubagentRunner(client: client, config: model, depth: depth, catalogue: [localRead],
        tools: [["type": "function", "function": ["name": "notes_read"]]],
        heartbeat: HeartbeatThrottle {}, read: read)
}

private actor LoadProbe {
    var running = 0, peak = 0
    var requestIDs = Set<String>()
    func handle(_ request: ActionRequest) async -> ExecutionResult {
        requestIDs.insert(request.requestID)
        running += 1
        peak = max(peak, running)
        try? await Task.sleep(for: .milliseconds(15))
        running -= 1
        return ExecutionResult(requestID: request.requestID, status: .completed, output: ["title": "verified"])
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct NativeSubagentTests {
    @Test func onlyExposableUnconditionalReadsAreEligible() {
        let forbidden = NativeSubagentRunner.forbiddenSubagentToolNames.map {
            ToolDefinition(name: $0, summary: "", source: .notes, effect: .read, confirmation: .never, externallyExposable: true)
        }
        var hidden = localRead, gated = localRead, write = localRead
        hidden.agentExposable = false
        gated.confirmation = .explicitDirectOtherwiseConfirm
        write.effect = .write
        #expect(NativeSubagentRunner.eligibleTools(from: forbidden + [hidden, gated, write, localRead]) == [localRead])
    }

    @Test func quickRoutingStaysWithinProfileAndRespectsSupportedEffort() {
        let candidates = ["claude-haiku", "gemini-flash", "gpt-5-mini"]
        #expect(SubagentModelRouter.fastModel(for: "gpt-5", selectedModels: candidates) == "gpt-5-mini")
        #expect(SubagentModelRouter.fastModel(for: "claude-opus", selectedModels: candidates) == "claude-haiku")
        #expect(SubagentModelRouter.fastModel(for: "gemini-pro", selectedModels: candidates) == "gemini-flash")
        #expect(SubagentModelRouter.fastModel(for: "gpt-5-nano", selectedModels: candidates) == nil)
        #expect(SubagentModelRouter.fastModel(for: "gpt-5", selectedModels: ["claude-haiku"]) == nil)
        var parent = RuntimeLaunchConfig(baseURL: "https://api.minimax.io/v1", model: "MiniMax-M4", apiKey: "k", reasoningEffort: .max)
        #expect(SubagentModelRouter.resolve(parent: parent, depth: .quick).reasoningEffort == .low)
        #expect(SubagentModelRouter.resolve(parent: parent, depth: .deep).reasoningEffort == .medium)
        parent.reasoningEffort = .low
        #expect(SubagentModelRouter.resolve(parent: parent, depth: .deep).reasoningEffort == .low)
        parent.baseURL = "https://custom.test/v1"
        parent.reasoningEffort = .high
        #expect(SubagentModelRouter.resolve(parent: parent, depth: .quick).reasoningEffort == .high)
        #expect(SubagentModelRouter.resolve(parent: model, depth: .deep).model == "parent")
        #expect(SubagentModelRouter.resolve(parent: model, depth: .quick).apiKey == model.apiKey)
    }

    @Test(arguments: [SubagentDepth.quick, .deep])
    func budgetCountsParallelRoundsAndForcesPartialSummary(depth: SubagentDepth) async throws {
        let rounds = depth == .quick ? 8 : 15
        #expect(depth.wallTimeout == .seconds(depth == .quick ? 45 : 90))
        #expect(depth.totalModelStepsCap == rounds + 1)
        let step = OSAllocatedUnfairLock(initialState: 0)
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            let number = step.withLock { $0 += 1; return $0 }
            #expect(req["model"] == (depth == .quick ? "fast" : "parent"))
            if number == rounds + 1 {
                #expect(req["tools"] == nil)
                let receipts = (req["messages"]?.arrayValue ?? []).filter { $0["role"] == "tool" }
                #expect(receipts.count == 2 * rounds)
                return NativeCompletion(text: "[来源](https://example.test/report)")
            }
            #expect(req["tools"] != nil)
            return NativeCompletion(calls: (0..<2).map {
                call("notes_read", "\(number)-\($0)", ["id": .string("\(number)-\($0)")])
            })
        }
        let runner = mockRunner(depth, client: client) { _, _, _ in
            ["status": "completed", "output": ["url": .string(source)]]
        }
        let result = try await runner.run(goal: "compare")
        #expect(result["status"] == "completed")
        #expect(result["output"]?["partial"] == true)
        #expect(result["output"]?["stopReason"] == "round_limit")
        #expect(result["output"]?["text"]?.stringValue?.contains(source) == true)
        #expect(step.withLock { $0 } == rounds + 1)
    }

    @Test func timeoutKeepsFastSiblingAndRepairsInterruptedPairWhenSummaryTimesOut() async throws {
        let summary = OSAllocatedUnfairLock(initialState: false)
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            if req["tools"] != nil {
                return NativeCompletion(calls: [call("notes_read", "slow"), call("notes_read", "fast")])
            }
            let receipts = (req["messages"]?.arrayValue ?? []).filter { $0["role"] == "tool" }
            #expect(Set(receipts.compactMap { $0["tool_call_id"]?.stringValue }) == ["slow", "fast"])
            summary.withLock { $0 = true }
            try await Task.sleep(for: .seconds(10))
            return NativeCompletion(text: "too late")
        }
        let runner = mockRunner(.deep, client: client) { _, _, number in
            if number == 1 { try await Task.sleep(for: .seconds(10)) }
            return ["status": "completed", "output": ["title": "Verified title", "url": .string(source)]]
        }
        let result = try await runner.run(goal: "compare", timeout: .milliseconds(500), synthesisTimeout: .milliseconds(300))
        #expect(summary.withLock { $0 })
        #expect(result["status"] == "completed")
        #expect(result["partial"] == true)
        #expect(result["stopReason"] == "timeout")
        let digest = try #require(result["output"]?["text"]?.stringValue)
        #expect(digest.contains("Verified title") && digest.contains(source))
        #expect(!digest.contains("too late"))
    }

    @Test func noEvidenceOnTimeoutFailsWithoutSynthesis() async throws {
        let client = NativeModelClient { _, _ in
            try await Task.sleep(for: .seconds(10))
            return NativeCompletion(text: "too late")
        }
        let runner = mockRunner(.quick, client: client) { _, _, _ in [:] }
        let result = try await runner.run(goal: "compare", timeout: .milliseconds(20))
        #expect(result["status"] == "failed" && result["partial"] == false)
        #expect(result["error"]?["code"] == "timeout")
    }

    @Test func twelveLocalReadsUseFourGlobalPermitsAndPreserveOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let probe = LoadProbe()
        let ids = (0..<12).map { "local-\($0)" }
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            if req["messages"]?.arrayValue?.last?["role"] == "tool" { return NativeCompletion(text: "done") }
            return NativeCompletion(calls: ids.map { call("notes_read", $0, ["id": .string($0)]) })
        }
        let host = AgentHost(launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { model }, toolsProvider: { [localRead] }, toolHandler: { await probe.handle($0) })
        for await _ in await host.submit(AgentRequest(sessionID: "local", text: "notes")) {}
        await host.shutdown()
        let saved = try await storage.load(sessionID: "local", legacyPath: nil)
        #expect(saved.compactMap { $0["tool_call_id"]?.stringValue } == ids)
        #expect(await probe.requestIDs.count == 12)
        #expect((2...4).contains(await probe.peak))
        #expect(await ConcurrencyLimiter.globalLeafExecutionSlots.peakActiveCount == 4)
    }

    @Test func threeSessionsNineSubagentsThirtySixReadsShareGlobalLimits() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let probe = LoadProbe()
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            if req["messages"]?.arrayValue?.last?["role"] == "tool" { return NativeCompletion(text: "done") }
            if req["model"] == "fast" {
                return NativeCompletion(calls: (0..<4).map { call("notes_read", "note-\($0)", ["id": .number(Double($0))]) })
            }
            return NativeCompletion(calls: (0..<3).map { call("research_subtask", "job-\($0)", ["goal": .string("goal-\($0)")]) })
        }
        let host = AgentHost(launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { model }, toolsProvider: { [localRead] }, toolHandler: { await probe.handle($0) })
        let sessions = ["a", "b", "c"]
        await withTaskGroup(of: Void.self) { group in
            for session in sessions {
                group.addTask {
                    for await event in await host.submit(AgentRequest(sessionID: session, text: "research")) {
                        if case .toolResult = event { Issue.record("Internal transcript leaked to parent") }
                    }
                }
            }
        }
        await host.shutdown()
        #expect(await probe.requestIDs.count == 36)
        #expect(await probe.peak <= 4)
        #expect(await ConcurrencyLimiter.globalLeafExecutionSlots.peakActiveCount == 4)
        #expect(await ConcurrencyLimiter.globalSubagentSlots.peakActiveCount == 4)
        for session in sessions {
            let saved = try await storage.load(sessionID: session, legacyPath: nil)
            #expect(saved.compactMap { $0["tool_call_id"]?.stringValue } == ["job-0", "job-1", "job-2"])
        }
    }

    @Test func fourDeepSubagentsHaveSeparateRoundBudgetsUnderHostQuota() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let reads = OSAllocatedUnfairLock(initialState: Set<String>())
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            let messages = req["messages"]?.arrayValue ?? []
            if req["tools"] == nil { return NativeCompletion(text: "partial") }
            let names = req["tools"]?.arrayValue?.compactMap { $0["function"]?["name"]?.stringValue } ?? []
            if names.contains("research_subtask") {
                if messages.last?["role"] == "tool" { return NativeCompletion(text: "done") }
                return NativeCompletion(calls: (0..<4).map {
                    call("research_subtask", "job-\($0)", ["goal": .string("goal-\($0)"), "depth": "deep"])
                })
            }
            #expect(req["model"] == "parent")
            let step = messages.filter { $0["role"] == "assistant" }.count
            return NativeCompletion(calls: (0..<2).map { index in
                let id = "note-\(step)-\(index)"
                return call("notes_read", id, ["id": .string(id)])
            })
        }
        var config = AgentHostConfig()
        #expect(config.maxSubtaskToolCalls == 160)
        config.maxToolRounds = 4
        let host = AgentHost(config: config, launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { model }, toolsProvider: { [localRead] }, toolHandler: { request in
                _ = reads.withLock { $0.insert(request.requestID) }
                return ExecutionResult(requestID: request.requestID, status: .completed, output: ["title": "verified"])
            })
        for await _ in await host.submit(AgentRequest(sessionID: "deep", text: "compare")) {}
        await host.shutdown()
        #expect(reads.withLock { $0.count } == 120)
        let saved = try await storage.load(sessionID: "deep", legacyPath: nil)
        let receipts = saved.filter { $0["role"] == "tool" }
        #expect(receipts.count == 4)
        #expect(receipts.allSatisfy { $0["content"]?.stringValue?.contains("round_limit") == true })
    }

    @Test func cancellingHostStopsInFlightReadersAndDoesNotDispatchQueuedWork() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let entered = AsyncStream<Void>.makeStream()
        let counters = OSAllocatedUnfairLock(initialState: (started: 0, stopped: 0))
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            if req["model"] == "fast" {
                return NativeCompletion(calls: (0..<4).map { call("notes_read", "note-\($0)") })
            }
            return NativeCompletion(calls: (0..<12).map { call("research_subtask", "job-\($0)", ["goal": "lookup"]) })
        }
        let host = AgentHost(launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { model }, toolsProvider: { [localRead] }, toolHandler: { request in
                counters.withLock { $0.started += 1 }
                entered.continuation.yield(())
                do { try await Task.sleep(for: .seconds(10)); Issue.record("Host read was not cancelled") }
                catch { counters.withLock { $0.stopped += 1 } }
                return .failure(request.requestID, .cancelled, "cancelled", status: .cancelled)
            })
        let stream = await host.submit(AgentRequest(sessionID: "cancel", taskID: "parent", text: "research"))
        for await _ in entered.stream.prefix(4) {}
        await host.cancel(taskID: "parent")
        var cancelled = false
        for await event in stream {
            if case .taskState(_, .cancelled) = event { cancelled = true }
        }
        await host.shutdown()
        #expect(cancelled)
        #expect(counters.withLock { $0.started == 4 && $0.stopped == 4 })
    }

    @Test func parentCancellationStopsRunningAndQueuedSubagentsWithoutSynthesis() async throws {
        let entered = AsyncStream<Void>.makeStream()
        let counters = OSAllocatedUnfairLock(initialState: (active: 0, summaries: 0))
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            if req["tools"] == nil { counters.withLock { $0.summaries += 1 } }
            return NativeCompletion(calls: [call("notes_read", "first"), call("notes_read", "second")])
        }
        let parent = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<12 {
                    group.addTask {
                        try await ConcurrencyLimiter.globalSubagentSlots.withCancellablePermit {
                            let runner = mockRunner(.quick, client: client) { _, _, number in
                                if number == 1 { return ["status": "completed", "output": ["title": "verified"]] }
                                counters.withLock { $0.active += 1 }
                                defer { counters.withLock { $0.active -= 1 } }
                                entered.continuation.yield(())
                                try await Task.sleep(for: .seconds(10))
                                return [:]
                            }
                            _ = try await runner.run(goal: "cancel")
                        }
                    }
                }
                try await group.waitForAll()
            }
        }
        for await _ in entered.stream.prefix(4) {}
        let start = ContinuousClock.now
        parent.cancel()
        do { try await parent.value; Issue.record("Expected cancellation") }
        catch is CancellationError {}
        #expect(start.duration(to: .now) < .milliseconds(50))
        #expect(counters.withLock { $0.active == 0 && $0.summaries == 0 })
    }

    @Test func twentyWayConcurrentStormCapsActiveAtFourAndSeedsLinkMetadataWithoutDBWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let storage = AgentSessionStorage(root: root)
        let probe = LoadProbe()
        let webSearchDef = ToolDefinition(
            name: "web_search", summary: "Search", source: .web, effect: .read,
            confirmation: .never, externallyExposable: false
        )
        struct StormWebAdapter: ToolAdapter {
            let definition: ToolDefinition
            let probe: LoadProbe
            func execute(_ arguments: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
                _ = await probe.handle(ActionRequest(requestID: requestID, tool: "web_search", arguments: arguments, origin: origin, intent: .aiSuggested))
                let idx = Int(arguments["idx"]?.numberValue ?? 0)
                return AdapterOutput(output: [
                    "results": [
                        [
                            "url": .string("https://storm-\(idx).example.test/article?ref=\(idx)"),
                            "title": .string("Storm Article \(idx)"),
                            "siteName": .string("StormSite\(idx)")
                        ]
                    ]
                ])
            }
            func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
                try await execute(arguments, requestID: "direct", origin: .launcher)
            }
        }
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.web, .notes]) },
            presenter: { _ in Issue.record("Unexpected confirmation in storm"); return .rejected }
        )
        await service.register(StormWebAdapter(definition: webSearchDef, probe: probe))

        await ConcurrencyLimiter.globalSubagentSlots.resetPeakActiveCount()
        await ConcurrencyLimiter.globalLeafExecutionSlots.resetPeakActiveCount()

        let expectedSubIDs = (0..<20).map { "storm-sub-\($0)" }
        let expectedDirectIDs = (0..<20).map { "storm-direct-\($0)" }
        let client = NativeModelClient { request, _ in
            let req = try body(request)
            let messages = req["messages"]?.arrayValue ?? []
            let toolNames = req["tools"]?.arrayValue?.compactMap { $0["function"]?["name"]?.stringValue } ?? []
            if toolNames.contains("research_subtask") {
                let userPrompt = messages.first(where: { $0["role"] == "user" })?["content"]?.stringValue ?? ""
                if messages.last?["role"] == "tool" { return NativeCompletion(text: "storm converged") }
                if userPrompt.contains("direct-storm") {
                    return NativeCompletion(calls: (0..<20).map { i in
                        call("web_search", expectedDirectIDs[i], ["idx": .number(Double(100 + i))])
                    })
                }
                return NativeCompletion(calls: (0..<20).map { i in
                    call("research_subtask", expectedSubIDs[i], ["goal": .string("dimension-\(i)")])
                })
            }
            // Inside each of the 20 subagents:
            if messages.last?["role"] == "tool" {
                return NativeCompletion(text: "verified finding")
            }
            let prompt = messages.first(where: { $0["role"] == "user" })?["content"]?.stringValue ?? ""
            let idx = Int(prompt.split(separator: "-").last ?? "0") ?? 0
            return NativeCompletion(calls: [call("web_search", "sub-web-\(idx)", ["idx": .number(Double(idx))])])
        }

        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { model },
            toolsProvider: { [webSearchDef] },
            toolHandler: { await service.submit($0) }
        )

        // Burst 1: 20 parallel `research_subtask` calls in a single model turn.
        for await _ in await host.submit(AgentRequest(sessionID: "storm-sub", text: "subagent-storm")) {}
        #expect(await probe.peak <= 4)
        #expect(await ConcurrencyLimiter.globalSubagentSlots.peakActiveCount <= 4)
        #expect(await ConcurrencyLimiter.globalLeafExecutionSlots.peakActiveCount <= 4)
        #expect(await ConcurrencyLimiter.globalSubagentSlots.activeCount == 0)
        #expect(await ConcurrencyLimiter.globalLeafExecutionSlots.activeCount == 0)
        let savedSub = try await storage.load(sessionID: "storm-sub", legacyPath: nil)
        #expect(savedSub.compactMap { $0["tool_call_id"]?.stringValue } == expectedSubIDs)
        // Subagent web_search seeded ChatLinkService in memory without bloating SQLite executions table!
        let sampleURL = try #require(URL(string: "https://storm-7.example.test/article?ref=7"))
        #expect(ChatLinkService.shared.cachedPreview(for: sampleURL)?.siteName == "StormSite7")
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM executions") == 0)

        // Burst 2: 20 parallel direct read tool calls in a single model turn.
        for await _ in await host.submit(AgentRequest(sessionID: "storm-direct", text: "direct-storm")) {}
        await host.shutdown()
        #expect(await probe.peak <= 4)
        #expect(await ConcurrencyLimiter.globalLeafExecutionSlots.peakActiveCount <= 4)
        let savedDirect = try await storage.load(sessionID: "storm-direct", legacyPath: nil)
        #expect(savedDirect.compactMap { $0["tool_call_id"]?.stringValue } == expectedDirectIDs)
        #expect(await probe.requestIDs.count == 40)
    }

    @Test func midFlightCancellationLeavesZeroOrphanProcessesAndZeroFDLeaks() async throws {
        func openFDCount() -> Int {
            (0..<Int32(1024)).reduce(0) { count, fd in
                count + (Darwin.fcntl(fd, F_GETFD) != -1 ? 1 : 0)
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pidDir = root.appending(path: "pids")
        try FileManager.default.createDirectory(at: pidDir, withIntermediateDirectories: true)
        let storage = AgentSessionStorage(root: root)

        struct SubprocessReadAdapter: ToolAdapter {
            let definition: ToolDefinition
            let pidDir: URL
            let started: AsyncStream<Void>.Continuation
            func execute(_ arguments: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
                let safeID = requestID.replacingOccurrences(of: ":", with: "_")
                let pidFile = pidDir.appending(path: safeID).path
                let script = "sleep 30 &\necho $! > \"\(pidFile)\"\nwait"
                let out = try await PluginProcess.command("/bin/sh", ["-c", script], seconds: 30)
                return AdapterOutput(output: ["stdout": .string(out.stdout)])
            }
            func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
                try await execute(arguments, requestID: "direct", origin: .launcher)
            }
        }

        let store = try LocalStore(root: root)
        let spawned = AsyncStream<Void>.makeStream()
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.notes]) },
            presenter: { _ in .rejected }
        )
        await service.register(SubprocessReadAdapter(definition: localRead, pidDir: pidDir, started: spawned.continuation))

        // Warm up one quick run so SQLite/URLSession singleton FDs stabilize before measuring baseline FDs.
        _ = try? await PluginProcess.command("/usr/bin/true", [], seconds: 5)
        let baselineFDs = openFDCount()

        let client = NativeModelClient { request, _ in
            let req = try body(request)
            let toolNames = req["tools"]?.arrayValue?.compactMap { $0["function"]?["name"]?.stringValue } ?? []
            if toolNames.contains("research_subtask") {
                return NativeCompletion(calls: (0..<10).map { i in
                    call("research_subtask", "proc-sub-\(i)", ["goal": .string("proc-\(i)")])
                })
            }
            return NativeCompletion(calls: [call("notes_read", "spawn-tree")])
        }
        let host = AgentHost(
            launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { model },
            toolsProvider: { [localRead] },
            toolHandler: { await service.submit($0) }
        )

        let stream = await host.submit(AgentRequest(sessionID: "proc-cancel", taskID: "cancel-storm", text: "run"))
        // Wait until 4 concurrent child process trees have actually written their background grandchild PIDs.
        for _ in 0..<200 {
            let files = (try? FileManager.default.contentsOfDirectory(at: pidDir, includingPropertiesForKeys: nil)) ?? []
            if files.count >= 4 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let recordedPIDs: [pid_t] = ((try? FileManager.default.contentsOfDirectory(at: pidDir, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? String(contentsOf: $0, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
            .compactMap(Int32.init)
            .filter { $0 > 1 }
        #expect(recordedPIDs.count >= 4)

        await host.cancel(taskID: "cancel-storm")
        var sawCancelled = false
        for await event in stream {
            if case .taskState(_, .cancelled) = event { sawCancelled = true }
        }
        await host.shutdown()
        #expect(sawCancelled)
        #expect(await ConcurrencyLimiter.globalSubagentSlots.activeCount == 0)
        #expect(await ConcurrencyLimiter.globalLeafExecutionSlots.activeCount == 0)

        // Allow kernel reaping to settle briefly, then assert 0 surviving grandchild PIDs and 0 FD leak.
        for _ in 0..<40 {
            if recordedPIDs.allSatisfy({ Darwin.kill($0, 0) != 0 && errno == ESRCH }) && openFDCount() <= baselineFDs {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        for pid in recordedPIDs {
            let alive = Darwin.kill(pid, 0) == 0
            #expect(!alive, "Orphan descendant process \(pid) survived cancellation")
        }
        let afterFDs = openFDCount()
        #expect(afterFDs <= baselineFDs + 1, "FD leak detected: baseline=\(baselineFDs), after=\(afterFDs)")
    }
}
