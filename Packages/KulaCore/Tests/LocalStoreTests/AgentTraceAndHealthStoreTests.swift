import Testing
import Foundation
import Contracts
@testable import LocalStore

private func makeTraceStore() throws -> LocalStore {
    try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory
        .appendingPathComponent("asky-trace-\(UUID().uuidString)", isDirectory: true))
}

@Suite struct AgentTraceAndHealthStoreTests {

    // MARK: - 1. Step-Boundary Turn & Step Execution Traces

    @Test func turnLifecycleRecordsSentinelStepsAndIdempotentFinalization() throws {
        let store = try makeTraceStore()
        let traces = AgentTraceStore(store)
        let conv = ConversationStore(store)
        let cid = try conv.create(title: "Debug Session")
        let t0 = Date(timeIntervalSince1970: 1_798_156_800)

        // Start turn writes `'running'` / `'unrecorded'` sentinel immediately.
        let started = try traces.startTurn(turnID: "turn-1", conversationID: cid, model: "deepseek-chat", now: t0)
        #expect(started.status == .running)
        #expect(started.turnEndReason == "unrecorded")
        #expect(started.completedAt == nil)
        #expect(traces.unrecordedTurns().map(\.turnID) == ["turn-1"])

        // Record steps across all 5 phases with automatic cumulative token accumulation.
        let s0 = try traces.recordStep(
            turnID: "turn-1",
            phase: .initial,
            durationMs: 420,
            rawFinishReason: "tool_calls",
            promptTokens: 1200,
            cachedTokens: 800,
            outputTokens: 90,
            toolNames: ["web_search", "memory_search"],
            status: .succeeded,
            now: t0.addingTimeInterval(0.42)
        )
        let s1 = try traces.recordStep(
            turnID: "turn-1",
            phase: .continuation,
            durationMs: 310,
            rawFinishReason: "tool_calls",
            promptTokens: 2100,
            cachedTokens: 1500,
            outputTokens: 60,
            toolNames: ["calendar_list"],
            status: .succeeded,
            now: t0.addingTimeInterval(0.73)
        )
        _ = try traces.recordStep(
            turnID: "turn-1",
            phase: .compaction,
            durationMs: 500,
            rawFinishReason: "stop",
            promptTokens: 2500,
            cachedTokens: 0,
            outputTokens: 320,
            toolNames: [],
            status: .succeeded,
            now: t0.addingTimeInterval(1.23)
        )
        let s3 = try traces.recordStep(
            turnID: "turn-1",
            phase: .correction,
            durationMs: 180,
            rawFinishReason: "tool_calls",
            promptTokens: 900,
            cachedTokens: 400,
            outputTokens: 45,
            toolNames: ["notes_read"],
            status: .failed,
            now: t0.addingTimeInterval(1.41)
        )
        let s4 = try traces.recordStep(
            turnID: "turn-1",
            phase: .finalSummary,
            durationMs: 650,
            rawFinishReason: "stop",
            promptTokens: 1100,
            cachedTokens: 700,
            outputTokens: 280,
            toolNames: [],
            status: .succeeded,
            now: t0.addingTimeInterval(2.06)
        )

        #expect(s0.stepIndex == 0 && s4.stepIndex == 4)
        #expect(s0.cumulativePromptTokens == 1200 && s1.cumulativePromptTokens == 3300)
        #expect(s4.cumulativePromptTokens == 7800)
        #expect(s4.cumulativeCachedTokens == 3400)
        #expect(s4.cumulativeOutputTokens == 795)
        #expect(s0.toolNames == ["web_search", "memory_search"])
        #expect(s3.status == .failed)

        let fetchedSteps = traces.steps(turnID: "turn-1")
        #expect(fetchedSteps.map(\.phase) == [.initial, .continuation, .compaction, .correction, .finalSummary])

        let midTurn = try #require(traces.turn(turnID: "turn-1"))
        #expect(midTurn.stepCount == 5)
        #expect(midTurn.totalPromptTokens == 7800)
        #expect(midTurn.totalCachedTokens == 3400)
        #expect(midTurn.totalOutputTokens == 795)
        #expect(midTurn.totalDurationMs == 2060)

        // Finalize turn transitions sentinel -> completed.
        let tDone = t0.addingTimeInterval(3)
        let finalized = try #require(try traces.finalizeTurn(turnID: "turn-1", status: .completed, endReason: "stop", now: tDone))
        #expect(finalized.status == .completed)
        #expect(finalized.turnEndReason == "stop")
        #expect(finalized.completedAt == tDone)
        #expect(traces.unrecordedTurns().isEmpty)

        // Idempotent replay & late teardown cancellation must not overwrite already-finalized state or timestamp.
        let replay = try #require(try traces.finalizeTurn(
            turnID: "turn-1",
            status: .cancelled,
            endReason: "late_cancel",
            now: tDone.addingTimeInterval(5)
        ))
        #expect(replay.status == .completed)
        #expect(replay.turnEndReason == "stop")
        #expect(replay.completedAt == tDone)

        // Verify cancelled and failed finalizations too.
        _ = try traces.startTurn(turnID: "turn-cancel", conversationID: cid, model: "gpt-5", now: t0)
        let cancelled = try #require(try traces.finalizeTurn(turnID: "turn-cancel", status: .cancelled, endReason: "user_stop", now: tDone))
        #expect(cancelled.status == .cancelled && cancelled.turnEndReason == "user_stop")

        _ = try traces.startTurn(turnID: "turn-fail", conversationID: cid, model: "gpt-5", now: t0)
        let failed = try #require(try traces.finalizeTurn(turnID: "turn-fail", status: .failed, endReason: "timeout", errorCategory: "timeout", now: tDone))
        #expect(failed.status == .failed && failed.errorCategory == "timeout")
    }

    @Test func conversationDeletionAutomaticallyCleansUpTurnAndStepTraces() throws {
        let store = try makeTraceStore()
        let conv = ConversationStore(store)
        let traces = AgentTraceStore(store)

        let cid1 = try conv.create(title: "Conv 1")
        let cid2 = try conv.create(title: "Conv 2")

        _ = try traces.startTurn(turnID: "t-c1", conversationID: cid1, model: "m1")
        _ = try traces.recordStep(turnID: "t-c1", phase: .initial, durationMs: 100, promptTokens: 500, outputTokens: 50)
        _ = try traces.startTurn(turnID: "t-c2", conversationID: cid2, model: "m2")
        _ = try traces.recordStep(turnID: "t-c2", phase: .initial, durationMs: 200, promptTokens: 700, outputTokens: 70)

        // Deleting cid1 through ConversationStore triggers automatic SQLite cleanup of traces + cascaded steps.
        try conv.delete(cid1)
        #expect(traces.turn(turnID: "t-c1") == nil)
        #expect(traces.steps(turnID: "t-c1").isEmpty)
        #expect(traces.turns(conversationID: cid1).isEmpty)

        // cid2 remains intact until explicitly cleared.
        #expect(traces.turn(turnID: "t-c2") != nil)
        #expect(traces.steps(turnID: "t-c2").count == 1)

        #expect(try traces.deleteTraces(conversationID: cid2) == 1)
        #expect(traces.turn(turnID: "t-c2") == nil)
        #expect(traces.steps(turnID: "t-c2").isEmpty)
    }

    @Test func traceTablesNeverStoreAPIKeysOrDialogueText() throws {
        let store = try makeTraceStore()
        let traces = AgentTraceStore(store)

        // Verify schema has no prompt/reply/key columns.
        let turnCols = try store.db.query("PRAGMA table_info(agent_turn_traces)").compactMap { $0.string("name") }
        let stepCols = try store.db.query("PRAGMA table_info(agent_step_traces)").compactMap { $0.string("name") }
        for forbidden in ["prompt", "content", "message", "api_key", "secret", "arguments", "output"] {
            #expect(!turnCols.contains(forbidden))
            #expect(!stepCols.contains(forbidden))
        }

        // Verify secret & argument sanitization if a misbehaving caller passes noisy strings.
        let started = try traces.startTurn(
            turnID: "t-sec",
            conversationID: "c-sec",
            model: "deepseek Bearer eyJhbGciOiJIUzI1NiJ9"
        )
        #expect(!started.model.contains("eyJhbGciOiJIUzI1NiJ9"))

        let step = try traces.recordStep(
            turnID: "t-sec",
            phase: .initial,
            durationMs: 50,
            rawFinishReason: "error sk-live-secret987654321",
            toolNames: ["web_search {\"query\":\"private\"}", "sk-live-secret987654321", "memory_read"]
        )
        #expect(step.rawFinishReason?.contains("sk-live-secret987654321") != true)
        #expect(step.toolNames == ["web_search", "memory_read"])
    }

    // MARK: - 2. Background Memory Maintenance Health Store

    @Test func memoryMaintenanceHealthStorePersistsReasonsFailuresAndLiveQueueDepth() throws {
        let store = try makeTraceStore()
        let health = MemoryMaintenanceHealthStore(store)
        let t0 = Date(timeIntervalSince1970: 1_798_156_800)

        // Initial default state.
        let initial = health.snapshot()
        #expect(initial.lastReason == .healthy)
        #expect(initial.consecutiveFailures == 0)
        #expect(initial.pendingQueueCount == 0)
        #expect(initial.lastExtractionSucceededAt == nil)

        // Enqueue 2 items (plus 1 deleted item that should be ignored in pending count).
        try store.db.run("INSERT INTO extraction_queue(source_id, enqueued_at) VALUES(?, ?)", ["conversation:c1", t0])
        try store.db.run("INSERT INTO extraction_queue(source_id, enqueued_at) VALUES(?, ?)", ["conversation:c2", t0])
        try store.db.run("INSERT INTO extraction_queue(source_id, enqueued_at) VALUES(?, ?)", ["conversation:deleted", t0])
        try store.db.run("INSERT INTO deletion_markers(source_id, deleted_at) VALUES(?, ?)", ["conversation:deleted", t0])

        try health.recordSuccess(now: t0)
        let afterSuccess = health.snapshot()
        #expect(afterSuccess.lastExtractionSucceededAt == t0)
        #expect(afterSuccess.pendingQueueCount == 2)
        #expect(afterSuccess.consecutiveFailures == 0)
        #expect(afterSuccess.lastReason == .healthy)

        // Simulate Keychain blocked -> missing config -> requestFailed with secret redaction.
        try health.recordStatus(.keychainInteractionBlocked, now: t0.addingTimeInterval(60))
        let blocked = health.snapshot()
        #expect(blocked.lastReason == .keychainInteractionBlocked)
        #expect(blocked.consecutiveFailures == 1)
        #expect(blocked.lastExtractionSucceededAt == t0)

        try health.recordStatus(.missingModelConfig, now: t0.addingTimeInterval(120))
        #expect(health.snapshot().lastReason == .missingModelConfig)
        #expect(health.snapshot().consecutiveFailures == 2)

        try health.recordStatus(.requestFailed("HTTP 401 invalid Bearer tok_abc123456"), now: t0.addingTimeInterval(180))
        let failed = health.snapshot()
        #expect(failed.consecutiveFailures == 3)
        if case .requestFailed(let msg) = failed.lastReason {
            #expect(msg.contains("HTTP 401"))
            #expect(!msg.contains("tok_abc123456"))
        } else {
            Issue.record("Expected .requestFailed, got \(failed.lastReason)")
        }

        // Subsequent success resets consecutive failures and restores .healthy.
        let tRecover = t0.addingTimeInterval(300)
        try health.recordSuccess(now: tRecover)
        let recovered = health.snapshot()
        #expect(recovered.lastReason == .healthy)
        #expect(recovered.consecutiveFailures == 0)
        #expect(recovered.lastExtractionSucceededAt == tRecover)
    }

    // MARK: - 3. Adaptive Model Context Watermark Store

    @Test func modelContextWatermarkLearnsPerEndpointAndModelAndRecovers() throws {
        let store = try makeTraceStore()
        let watermarks = ModelContextWatermarkStore(store)
        let defaultThreshold = 96_000

        let endpointA = "https://api.deepseek.com/v1"
        let endpointAFull = "https://api.deepseek.com/v1/chat/completions"
        let endpointB = "https://proxy.example.org/v1"

        // Cold start uses default threshold.
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 96_000)

        // Small acceptance keeps default threshold intact.
        try watermarks.recordAcceptance(endpoint: endpointA, model: "deepseek-chat", promptTokens: 8_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 96_000)

        // Rejection at 40,000 tokens lowers effective compaction threshold to 40,000 * 0.85 = 34,000.
        try watermarks.recordRejection(endpoint: endpointAFull, model: "deepseek-chat", promptTokens: 40_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 34_000)

        // Tighter rejection at 30,000 lowers further to 25,500.
        try watermarks.recordRejection(endpoint: endpointA, model: "deepseek-chat", promptTokens: 30_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 25_500)

        // Other models on same endpoint and same model on different endpoint remain completely isolated.
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-reasoner", defaultThreshold: defaultThreshold) == 96_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointB, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 96_000)

        // Acceptance below prior rejection ceiling keeps the safe ceiling in place.
        try watermarks.recordAcceptance(endpoint: endpointA, model: "deepseek-chat", promptTokens: 20_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 25_500)

        // Provider upgrade: acceptance >= prior minRejected (30,000) clears stale ceiling.
        try watermarks.recordAcceptance(endpoint: endpointA, model: "deepseek-chat", promptTokens: 64_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointA, model: "deepseek-chat", defaultThreshold: defaultThreshold) == 96_000)

        // Proven large context acceptance above default adapts threshold upward cleanly.
        try watermarks.recordAcceptance(endpoint: endpointB, model: "large-ctx", promptTokens: 140_000)
        #expect(watermarks.effectiveCompactionThreshold(endpoint: endpointB, model: "large-ctx", defaultThreshold: defaultThreshold) == 126_000)

        // URL credentials & query tokens are stripped from stored endpoint_key.
        try watermarks.recordRejection(
            endpoint: "https://user:secretpass@gateway.test/v1/chat/completions?api_key=sk-leak999",
            model: "small-model",
            promptTokens: 500
        )
        let record = try #require(watermarks.watermark(endpoint: "https://gateway.test/v1", model: "small-model"))
        #expect(record.endpointKey == "https://gateway.test/v1")
        #expect(!record.endpointKey.contains("secretpass"))
        #expect(!record.endpointKey.contains("sk-leak999"))
        // Tiny prompt rejection clamps at minimumThreshold (2,048).
        #expect(watermarks.effectiveCompactionThreshold(endpoint: "https://gateway.test/v1", model: "small-model", defaultThreshold: defaultThreshold) == ModelContextWatermarkStore.minimumThreshold)
    }
}
