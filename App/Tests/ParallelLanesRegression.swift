import AppKit
import AgentHost
import Contracts
import LocalStore
import ToolService

private actor ParallelModelScript {
    var blocked = Set<String>()
    var released = Set<String>()
    var requests: [JSONValue] = []

    func release(_ name: String) { released.insert(name) }
    func resetGates() {
        blocked.removeAll()
        released.removeAll()
    }

    func respond(_ request: URLRequest) async throws -> NativeCompletion {
        let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data())
        requests.append(body)
        let messages = body["messages"]?.arrayValue ?? []
        let text = messages.last(where: { $0["role"] == "user" })?["content"]?.stringValue ?? ""
        if text.contains("source=\"resumed-form\"") {
            for idx in (1...10).reversed() where messages.contains(where: {
                $0["role"] == "tool" && $0["content"]?.stringValue?.contains("calendar-id-\(idx)\"") == true
            }) {
                return NativeCompletion(text: "resumed form #\(idx) with calendar-id-\(idx)")
            }
            let hasReceipt = messages.contains { $0["role"] == "tool" && $0["content"]?.stringValue?.contains("calendar-real-42") == true }
            return NativeCompletion(text: hasReceipt ? "resumed with ID" : "resumed from question")
        }
        if text.contains("source=\"corrected-request\"") { return NativeCompletion(text: "corrected") }
        if let slot = (1...10).reversed().first(where: { text.hasSuffix("muse-form-\($0)") }) {
            let suffix = String(slot)
            if !messages.contains(where: { $0["role"] == "tool" }) {
                return NativeCompletion(calls: [["id": .string("lookup-\(suffix)"), "type": "function",
                    "function": ["name": "calendar_list_calendars", "arguments": .string("{\"slot\":\"\(suffix)\"}")]]])
            }
            return NativeCompletion(text: """
                请确认第 \(suffix) 项日程安排：
                ```asky-form
                {"id":"title","type":"text","label":"日程标题 \(suffix)","required":true}
                ```
                """)
        }
        if text.hasSuffix("calendar form") {
            if !messages.contains(where: { $0["role"] == "tool" }) {
                return NativeCompletion(calls: [["id": "lookup", "type": "function",
                    "function": ["name": "calendar_list_calendars", "arguments": "{}"]]])
            }
            return NativeCompletion(text: """
                <asky-form>
                {"title":"Meeting"}
                {"id":"title","type":"text","label":"Title","required":true}
                </asky-form>
                """)
        }
        if text.hasSuffix("clarify") {
            return NativeCompletion(calls: [["id": "ask", "type": "function",
                "function": ["name": "ask_user", "arguments": "{\"question\":\"Which day?\"}"]]])
        }
        for name in ["slow", "calendar search", "weather search", "third", "rapid-1", "rapid-2", "rapid-3", "switch-1", "switch-2", "switch-3"]
        where text.hasSuffix(name) {
            blocked.insert(name)
            while !released.contains(name) { try await Task.sleep(for: .milliseconds(5)) }
            return NativeCompletion(text: name + " done")
        }
        return NativeCompletion(text: "quick answer")
    }
}

@main @MainActor
enum ParallelLanesRegression {
    struct Failure: Error { let line: Int }

    static func check(_ condition: Bool, line: Int = #line) throws {
        if !condition { throw Failure(line: line) }
    }

    static func until(line: Int = #line, _ done: () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(line: line)
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try await run()
            print("PASS parallel lanes, targeted correction, cold form and clarification resume")
        } catch {
            print("FAIL parallel lanes", error)
            exit(1)
        }
    }

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.settings.memoryExtractionPaused = true
        let storage = AgentSessionStorage(root: root.appending(path: "runtime"))
        let script = ParallelModelScript()
        let host = AgentHost(launcher: {
            NativeRuntime(storage: storage, client: NativeModelClient(transport: { request, _ in try await script.respond(request) }))
        }, configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "mock") },
        toolsProvider: { [ToolDefinition(name: "calendar_list_calendars", summary: "list", source: .calendar,
                                         effect: .read, confirmation: .never, externallyExposable: false)] },
        toolHandler: { req in
            let id = req.arguments["slot"]?.stringValue.map { "calendar-id-\($0)" } ?? "calendar-real-42"
            return ExecutionResult(requestID: req.requestID, status: .completed, output: ["id": .string(id)])
        })
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "https://example.test/v1")!, modelName: "mock", credentialRef: "mock")
        app.replaceAgentForTesting(host)
        let model = AgentModel(app: app)
        let snapshots = SuspendedTaskStore(app.store)
        model.submitPrompt("calendar form")
        let released = { [weak original = model.latestLane] in original == nil }
        try await until { !model.isRunning && !model.isCleaningHistory && released() }
        try check(model.activeLanes.isEmpty && app.activeConversationIDs.isEmpty && model.replyStream.visible.isEmpty)
        guard let formID = model.items.last?.id, let saved = snapshots.snapshot(formMessageID: formID) else { throw Failure(line: #line) }
        try check(JSONText.encode(saved.contextDelta).contains("calendar-real-42"))
        model.setFormAnswers(["title": ["Planning"]], for: formID)
        try await until { snapshots.snapshot(formMessageID: formID)?.draftAnswers?["title"] == ["Planning"] }
        model.formValues.removeAll()
        model.resumeTimeline()
        try check(model.formAnswers(formID)["title"] == ["Planning"])
        model.submitPrompt("slow")
        try await until { await script.blocked.contains("slow") }
        let slowID = model.taskID
        model.submitPrompt("fast")
        try check(model.activeLanes.count == 2 && model.formIsActive(formID))
        try await until { model.items.last?.text == "quick answer" && model.activeLanes.count == 1 }
        try check(model.taskID == slowID)
        model.submitPrompt("fast again")
        try await until { model.activeLanes.count == 1 }
        for index in 0..<61 {
            model.submitPrompt("fast #\(index)")
            try await until { model.activeLanes.count == 1 }
        }
        while model.hasOlder && !model.formIsActive(formID) { model.loadOlder() }
        try check(model.hasNewer && model.formIsActive(formID))
        try check(model.submitForm(formID))
        try check(!model.hasNewer && model.items.last?.quotes.first?.sourceMessageID == formID)
        try check(!model.submitForm(formID) && snapshots.snapshot(formMessageID: formID) == nil)
        try await until { model.items.last?.text == "resumed with ID" && model.activeLanes.count == 1 }
        await script.release("slow")
        try await until { !model.isRunning && !model.isCleaningHistory }
        try check(model.items.last?.text == "slow done")
        try check(model.store.timeline(limit: 1).first?.text == "slow done")

        model.submitPrompt("calendar search")
        let calendar = model.taskID
        model.submitPrompt("weather search")
        guard let weather = model.taskID else { throw Failure(line: #line) }
        model.submitPrompt("third")
        model.submitPrompt("queued fourth")
        try check(model.activeLanes.count == 3 && model.queuedFollowUps.count == 1)
        try check(!model.items.contains { $0.text == "queued fourth" })
        await script.release("third")
        try await until { model.activeLanes.count == 2 && model.queuedFollowUps.isEmpty }
        try check(model.items.filter { $0.text == "queued fourth" }.count == 1)
        try await until { await script.blocked.isSuperset(of: ["calendar search", "weather search"]) }
        model.submitPrompt("actually, calendar next Wednesday")
        try await until { model.items.last?.text == "corrected" }
        try check(calendar != nil && model.activeLaneOrder == [weather])
        try check(!model.items.contains { $0.text == "calendar search done" })
        model.submitPrompt("stop")
        try await until { !model.isRunning && !model.isCleaningHistory }
        model.submitPrompt("clarify")
        try await until { !model.isRunning && !model.isCleaningHistory }
        guard let question = model.items.last, question.text == "Which day?" else { throw Failure(line: #line) }
        try check(snapshots.snapshot(formMessageID: question.id) != nil)
        model.submitPrompt("Monday")
        try await until { !model.isRunning }
        try check(model.items.last?.text == "resumed from question" && snapshots.snapshot(formMessageID: question.id) == nil)
        try await until { !model.isCleaningHistory }
        model.submitPrompt("calendar form")
        try await until { !model.isRunning && !model.isCleaningHistory }
        guard let old = model.items.last?.id else { throw Failure(line: #line) }
        _ = try snapshots.purgeExpired(now: Date().addingTimeInterval(49 * 3600))
        model.setFormAnswers(["title": ["Tomorrow"]], for: old)
        try check(model.submitForm(old))
        try await until { !model.isRunning }
        try check(model.items.last?.text == "resumed from question")
        try await until { !model.isCleaningHistory }

        // Stress 1: Rapid 3-click Stop (0ms interval) + Mid-Flight Session Switch zero-residue test.
        func openFDCount() -> Int {
            (0..<Int32(1024)).reduce(0) { acc, fd in acc + (Darwin.fcntl(fd, F_GETFD) != -1 ? 1 : 0) }
        }
        func elapsedMs(since start: ContinuousClock.Instant) -> Double {
            let d = start.duration(to: .now).components
            return Double(d.seconds) * 1000.0 + Double(d.attoseconds) / 1_000_000_000_000_000.0
        }
        let baselineFDs = openFDCount()
        await script.resetGates()
        model.submitPrompt("rapid-1")
        model.submitPrompt("rapid-2")
        model.submitPrompt("rapid-3")
        try await until { await script.blocked.isSuperset(of: ["rapid-1", "rapid-2", "rapid-3"]) }
        try check(model.activeLanes.count == 3 && model.runningLaneIDs.count == 3)
        let rapidStopStart = ContinuousClock.now
        model.stop()
        model.stop()
        model.stop()
        // Immediate synchronous disarming on rapid multi-click without waiting for async stream drain!
        try check(model.runningLaneIDs.isEmpty)
        try await until { !model.isRunning && !model.isCleaningHistory }
        let rapidStopMs = elapsedMs(since: rapidStopStart)
        try check(model.activeLanes.isEmpty && app.activeConversationIDs.isEmpty)

        model.submitPrompt("switch-1")
        model.submitPrompt("switch-2")
        model.submitPrompt("switch-3")
        model.submitPrompt("switch-queued-4")
        try await until { await script.blocked.isSuperset(of: ["switch-1", "switch-2", "switch-3"]) }
        try check(model.activeLanes.count == 3 && model.queuedFollowUps.count == 1)
        await model.startNewConversation()
        try await until { !model.isCleaningHistory }
        try check(!model.isRunning && model.activeLanes.isEmpty && model.queuedFollowUps.isEmpty && app.activeConversationIDs.isEmpty)
        let afterSwitchFDs = openFDCount()
        try check(afterSwitchFDs <= baselineFDs + 2)

        // Stress 2: 10 Suspended Muse `asky-form` Zero-Residency + #3 & #8 Cold Wake-Up Stress Test.
        model.resumeTimeline()
        final class WeakLaneBox { weak var lane: ActiveTaskLane?; init(_ lane: ActiveTaskLane?) { self.lane = lane } }
        var weakLanes: [WeakLaneBox] = []
        var tenFormIDs: [String] = []
        for idx in 1...10 {
            model.submitPrompt("muse-form-\(idx)")
            if let lane = model.latestLane { weakLanes.append(WeakLaneBox(lane)) }
            try await until { !model.isRunning && !model.isCleaningHistory }
            guard let msg = model.items.last, msg.kind == .assistant, msg.text.contains("asky-form") else {
                throw Failure(line: #line)
            }
            tenFormIDs.append(msg.id)
        }
        try check(tenFormIDs.count == 10 && weakLanes.count == 10)
        // Assert 0 active coroutines / 0 resident lane objects in memory while all 10 forms sit suspended in SQLite!
        try check(model.activeLanes.isEmpty && model.runningLaneIDs.isEmpty && app.activeConversationIDs.isEmpty)
        try check(weakLanes.allSatisfy { $0.lane == nil })
        for idx in 0..<10 {
            guard let snap = snapshots.snapshot(formMessageID: tenFormIDs[idx]) else { throw Failure(line: #line) }
            try check(JSONText.encode(snap.contextDelta).contains("calendar-id-\(idx + 1)"))
        }

        // Interleave random unrelated chats after the 10 suspended forms.
        for chatIdx in 1...5 {
            model.submitPrompt("interleaved chat \(chatIdx)")
            try await until { !model.isRunning && !model.isCleaningHistory }
        }
        try check(model.activeLanes.isEmpty)

        // Cold-wake Form #3 (index 2) and Form #8 (index 7) and verify millisecond-level wake & isolated receipt recovery!
        let form3ID = tenFormIDs[2]
        let form8ID = tenFormIDs[7]
        try check(model.formIsActive(form3ID) && model.formIsActive(form8ID))

        model.setFormAnswers(["title": ["Review #3"]], for: form3ID)
        let wake3Start = ContinuousClock.now
        try check(model.submitForm(form3ID))
        let wake3DispatchMs = elapsedMs(since: wake3Start)
        try await until { !model.isRunning && !model.isCleaningHistory }
        let wake3TotalMs = elapsedMs(since: wake3Start)
        try check(model.items.last?.text == "resumed form #3 with calendar-id-3")

        model.setFormAnswers(["title": ["Review #8"]], for: form8ID)
        let wake8Start = ContinuousClock.now
        try check(model.submitForm(form8ID))
        let wake8DispatchMs = elapsedMs(since: wake8Start)
        try await until { !model.isRunning && !model.isCleaningHistory }
        let wake8TotalMs = elapsedMs(since: wake8Start)
        try check(model.items.last?.text == "resumed form #8 with calendar-id-8")
        try check(wake3DispatchMs < 50 && wake8DispatchMs < 50)

        // Remaining 8 forms stay suspended and interactive; #3 and #8 are consumed once.
        for idx in 0..<10 {
            let expectedSuspended = (idx != 2 && idx != 7)
            try check((snapshots.snapshot(formMessageID: tenFormIDs[idx]) != nil) == expectedSuspended)
            try check(model.formIsActive(tenFormIDs[idx]) == expectedSuspended)
        }
        print(String(format: "METRICS rapidStop=%.2fms fdBase=%d fdAfter=%d wake3=%.2fms/%.2fms wake8=%.2fms/%.2fms",
                     rapidStopMs, baselineFDs, afterSwitchFDs, wake3DispatchMs, wake3TotalMs, wake8DispatchMs, wake8TotalMs))
        await host.shutdown()
    }
}
