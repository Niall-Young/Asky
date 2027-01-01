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
            if text.hasSuffix("interactive calendar form") {
                return NativeCompletion(text: """
                    <asky-form>
                    {"title":"Planning"}
                    {"id":"title","type":"text","label":"Title","required":true}
                    {"id":"when","type":"radio","label":"Time","options":["AM","PM"],"required":true}
                    {"id":"who","type":"multi","label":"Team","options":["Design","Support"],"required":true}
                    </asky-form>
                    """)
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
            if CommandLine.arguments.contains("--interactions") {
                try await run(interactive: true)
                print("PASS offline Agent controls and panel teardown")
                return
            }
            try await streamingLifecycle()
            try await streamingAndWaiting()
            try await run()
            try check(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            try check(Keychain.systemOperationCount == 0)
            print("PASS parallel lanes, targeted correction, cold form and clarification resume")
        } catch {
            print("FAIL parallel lanes", error)
            exit(1)
        }
    }

    static func streamingAndWaiting() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.settings.memoryExtractionPaused = true
        app.modelConfiguration = ModelConfiguration(baseURL: URL(string: "https://example.test/v1")!, modelName: "mock", credentialRef: "mock")
        let storage = AgentSessionStorage(root: root.appending(path: "runtime"))
        let script = ParallelModelScript()
        let first = "甲的第一条回复正在实时增长，每次只多几个字"
        let second = "乙的第一条回复同样逐步呈现，两个回答各自独立"
        let tail = "接下来是独立的第二条气泡，仍然应当平滑显示，直到最后一个字"
        let client = NativeModelClient(transport: { request, delta in
            let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data())
            let prompt = body["messages"]?.arrayValue?.last(where: { $0["role"] == "user" })?["content"]?.stringValue ?? ""
            let name = prompt.hasSuffix("stream-A") ? "A" : "B"
            let text = name == "A" ? first : second
            // Neither transport can finish until both drafts have rendered each checkpoint.
            for i in 0..<3 {
                delta(String(text.dropFirst(i * 3).prefix(3)))
                while !(await script.released.contains("frame-\(i)")) { try await Task.sleep(for: .milliseconds(5)) }
            }
            while !(await script.released.contains(name)) { try await Task.sleep(for: .milliseconds(5)) }
            let rest = String(text.dropFirst(9)) + AgentMessageSplit.marker + name + tail
            delta(rest)
            return NativeCompletion(text: String(text.prefix(9)) + rest)
        })
        let host = AgentHost(launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "mock") },
            toolsProvider: { [] }, toolHandler: { _ in preconditionFailure("Unexpected tool") })
        app.replaceAgentForTesting(host)
        let model = AgentModel(app: app)
        func groups() -> [ChatResponseGroup] { Transcript.makeGroups(from: model.items, model: model) }
        model.submitPrompt("stream-A")
        guard let a = model.latestLane else { throw Failure(line: #line) }
        model.submitPrompt("stream-B")
        guard let b = model.latestLane else { throw Failure(line: #line) }
        try check(groups().filter(\.showsThinkingIndicator).count == 1 && model.longWaitStatus == nil)
        var liveIDs: [String] = []
        for i in 0..<3 {
            let prefixes = [first, second].map { String($0.prefix((i + 1) * 3)) }
            try await until { groups().flatMap(\.content).filter(\.isStreaming).map(\.text) == prefixes }
            let frame = groups()
            try check(frame.map(\.id) == [a.userMessageID, a.taskID, b.userMessageID, b.taskID])
            try check(frame.filter(\.isRunning).count == 2 && !frame.contains(where: \.showsThinkingIndicator))
            let replies = frame.flatMap(\.content).filter(\.isStreaming)
            try check(replies.compactMap(\.responseID) == [a.taskID, b.taskID])
            if i == 0 { liveIDs = replies.map(\.id) }
            try check(replies.map(\.id) == liveIDs && !model.items.contains { $0.kind == .assistant })
            await script.release("frame-\(i)")
        }

        await script.release("B")
        try await until { model.runningLaneIDs == [a.taskID] }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated {
            var lengths = Set<Int>()
            try await until {
                let bubble = groups().first { $0.id == b.taskID }?.content.first
                if let bubble, bubble.isStreaming, second.hasPrefix(bubble.text), bubble.text.count < second.count {
                    lengths.insert(bubble.text.count)
                }
                return lengths.count >= 3
            }
        }
        await script.release("A")
        try await until { !model.isRunning }
        if animated {
            try check(model.finishingStreams.count == 2)
            let third = model.beginResponse(taskID: "third")
            let frame = groups()
            try check(frame.last?.showsThinkingIndicator == true && model.longWaitStatus == nil)
            try check(frame.flatMap(\.content).filter(\.isStreaming).map(\.id) == Array(liveIDs.reversed()))
            model.stop(taskID: third.taskID)
            model.finishTask(conversationID: third.conversationID, taskID: third.taskID)
            try await until {
                groups().filter { $0.streamingReply.count == 2 && $0.content == $0.streamingReply }.count == 2
            }
        }
        try await until { model.finishingStreams.isEmpty && !model.isCleaningHistory }
        let saved = groups().flatMap(\.content).filter { $0.kind == .assistant }
        try check(saved.map(\.text) == [second, "B" + tail, first, "A" + tail] && saved.allSatisfy { !$0.isStreaming })
        await host.shutdown()

        let cid = try model.store.create(title: "Parallel wait")
        await model.open(cid)
        if animated {
            // A tool narration and final answer can straddle a different lane's stored reply.
            let narration = "我先找一下相关的网页资料，然后整理成要点"
            model.beginResponse(taskID: "lookup")
            model.handle(.textDelta(taskID: "lookup", narration), conversationID: cid)
            model.handle(.toolCall(taskID: "lookup", ActionRequest(requestID: "lookup-call", tool: "web_search",
                arguments: [:], origin: .agent(sessionID: cid), intent: .explicitRequest)), conversationID: cid)
            model.beginResponse(taskID: "peer")
            for id in ["peer", "lookup"] {
                model.handle(.message(taskID: id, id + tail), conversationID: cid)
                model.handle(.taskState(taskID: id, .completed), conversationID: cid)
                model.finishTask(conversationID: cid, taskID: id)
            }
            let frame = groups()
            try check(frame.map(\.id) == ["lookup", "peer"])
            try check(frame.first?.content.count == 1 && frame.first?.content.first?.kind == .toolNarration)
            try check(frame.first?.content.first?.text != narration && frame.flatMap(\.content).allSatisfy(\.isStreaming))
            guard let peerID = frame.last?.content.first?.id else { throw Failure(line: #line) }
            try check(model.revealReply(peerID))
            try check(model.finishingStreams.count == 1 && model.finishingStreams["lookup"] != nil)
            await model.open(cid)
            try check(model.finishingStreams.isEmpty)
        }

        model.longWaitInitialDelay = .milliseconds(60)
        model.longWaitToolStallThreshold = 0.35
        let web = model.beginResponse(taskID: "web")
        model.handle(.toolCall(taskID: web.taskID, ActionRequest(requestID: "search", tool: "web_search",
            arguments: [:], origin: .agent(sessionID: cid), intent: .explicitRequest)), conversationID: cid)
        try await Task.sleep(for: .milliseconds(20))
        let other = model.beginResponse(taskID: "other")
        try check(model.longWaitStatus == nil && groups().last?.longWaitStatus == nil)
        try await until { web.longWaitStatus != nil }
        let expected = AgentLongWaitNarration.status(for: .webResearch, style: app.settings.agentPromptStyle)
        try check(model.longWaitStatus == expected && groups().last?.longWaitStatus == expected)
        try await until { other.longWaitStatus != nil }
        try check(model.longWaitStatus == expected && groups().filter(\.showsThinkingIndicator).count == 1)
        try await until {
            model.handle(.heartbeat(taskID: other.taskID), conversationID: cid)
            return model.longWaitStatus?.kind == .suspectedStall
        }
        try check(groups().last?.longWaitStatus == web.longWaitStatus && other.longWaitStatus?.kind == .working)
        model.handle(.heartbeat(taskID: web.taskID), conversationID: cid)
        try check(model.longWaitStatus?.kind == .working)
        model.stop(taskID: web.taskID)
        try check(model.longWaitStatus == other.longWaitStatus)
        model.stop(taskID: other.taskID)
        for lane in [web, other] { model.finishTask(conversationID: cid, taskID: lane.taskID) }
        try check(model.longWaitStatus == nil && !groups().contains(where: \.showsThinkingIndicator))
        try await until { !model.isCleaningHistory }
        print("PASS parallel live deltas, split replies, overlapping finishes and long-wait narration")
    }

    static func run(interactive: Bool = false) async throws {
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
        if interactive {
            try await exerciseControls(model: model, snapshots: snapshots)
            await host.shutdown()
            return
        }
        model.submitPrompt("calendar form")
        let released = { [weak original = model.latestLane] in original == nil }
        try await until { !model.isRunning && !model.isCleaningHistory && released() }
        try check(model.activeLanes.isEmpty && app.activeConversationIDs.isEmpty && model.replyStream.visible.isEmpty)
        guard let formID = model.items.last?.id, let saved = snapshots.snapshot(formMessageID: formID) else { throw Failure(line: #line) }
        try check(JSONText.encode(saved.contextDelta).contains("calendar-real-42"))
        model.setFormAnswers(["title": ["Planning"]], for: formID)
        try await until { snapshots.snapshot(formMessageID: formID)?.draftAnswers?["title"] == ["Planning"] }
        model.formValues.removeAll()
        await model.resumeTimeline()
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
        while model.hasOlder && !model.formIsActive(formID) { await model.loadOlder() }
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
        // History maintenance may start while the main actor is yielded to the script.
        try await until { !model.isCleaningHistory }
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
        await model.resumeTimeline()
        // Cancellation schedules cleanup which may start while the snapshot is being read.
        try await until { !model.isCleaningHistory }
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
