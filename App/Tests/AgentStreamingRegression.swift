import AppKit
import Contracts
import LocalStore
import ToolService

extension ParallelLanesRegression {
    @MainActor private final class FrameClock {
        private var waits: [CheckedContinuation<Void, Never>] = []
        private(set) var ticks = 0
        var pending: Int { waits.count }

        func sleep(_ duration: Duration) async throws {
            await withCheckedContinuation { waits.append($0) }
            try Task.checkCancellation()
            ticks += 1
        }

        func advance() {
            let ready = waits
            waits.removeAll()
            for wait in ready { wait.resume() }
        }
    }

    static func streamingLifecycle() async throws {
        for size in [1, 7, 128] { try await replay(chunkSize: size) }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try check(app.keychain.isIsolated)
        app.settings.memoryExtractionPaused = true
        try await visibilityAndLayout(app)
        try await idleTeardown(app)
        try await handoff(app)
        try check(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        try check(Keychain.systemOperationCount == 0)
        print("PASS streaming lifecycle isActive=\(NSApp.isActive) Keychain.systemOperationCount=\(Keychain.systemOperationCount)")
    }

    private static func replay(chunkSize: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try check(app.keychain.isIsolated)
        app.settings.memoryExtractionPaused = true
        let model = AgentModel(app: app)
        let cid = try model.store.create(title: "Replay")
        await model.open(cid)
        let lane = model.beginResponse(taskID: "replay")
        var ordinal = 0
        lane.replyStream.makeID = { ordinal += 1; return "bubble-\(ordinal)" }
        let narration = "先查看 workspace 🧑🏽‍💻。"
        let final = """
        已找到 result
        ```swift
        let marker = "<asky-split/>"
        ```
        <asky-split/>
        <asky-form>
        {"id":"title","type":"text","label":"标题"}
        </asky-form>
        """
        var deltas = 0
        func send(_ source: String) throws {
            var rest = source[...]
            while !rest.isEmpty {
                let chunk = rest.prefix(chunkSize)
                model.handle(.textDelta(taskID: lane.taskID, String(chunk)), conversationID: cid)
                rest = rest.dropFirst(chunk.count)
                deltas += 1
            }
            try check(lane.streaming.utf8.elementsEqual(source.utf8))
        }
        try send(narration)
        try check(lane.previewCount == 0)
        let request = ActionRequest(requestID: "lookup", tool: "web_search", arguments: [:],
                                    origin: .agent(sessionID: cid), intent: .explicitRequest)
        model.handle(.toolCall(taskID: lane.taskID, request), conversationID: cid)
        try check(lane.previewCount == 1 && lane.ledger.entries.first?.text == narration)
        model.handle(.toolResult(taskID: lane.taskID, ExecutionResult(requestID: "lookup", status: .completed)), conversationID: cid)
        try send(final)
        model.handle(.message(taskID: lane.taskID, final), conversationID: cid)
        model.handle(.taskState(taskID: lane.taskID, .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        try check(lane.previewCount == 2 && (chunkSize == 128 || lane.previewCount * 5 < deltas))
        let expected = AgentMessageSplit.split(final)
        try check(expected.count == 1 && ChatReplyContent.resolve(expected[0]).form != nil)
        try check(model.items.map(\.kind) == [.toolNarration, .tool(.completed), .assistant])
        try check(model.items.map(\.id) == ["bubble-2", "lookup", "bubble-3"])
        try check(model.items.first?.text == narration && model.items.last?.text == expected[0])
        let saved = model.store.messages(conversationID: cid, limit: 10)
        try check(saved.map(\.id) == model.items.map(\.id) && saved.map(\.text) == model.items.map(\.text))
        print("PASS replay chunk=\(chunkSize) deltas=\(deltas) previews=\(lane.previewCount) ids=\(saved.map(\.id))")

        for boundary in ["pause", "stop", "error", "clarify", "exit"] {
            let next = model.beginResponse(taskID: boundary)
            model.handle(.textDelta(taskID: boundary, "pending"), conversationID: cid)
            switch boundary {
            case "pause": model.handle(.taskState(taskID: boundary, .awaitingInput), conversationID: cid)
            case "stop": model.stop(taskID: boundary)
            case "error": model.handle(.error(taskID: boundary, "error"), conversationID: cid)
            case "clarify": model.handle(.clarification(taskID: boundary, question: "which?"), conversationID: cid)
            default: model.handle(.runtimeExited(code: 1), conversationID: cid)
            }
            try check(next.previewCount == 1)
            model.stop(taskID: boundary)
            model.finishTask(conversationID: cid)
            try check(next.previewCount == 1 && !next.replyStream.isPresenting)
        }
    }

    private static func visibilityAndLayout(_ app: AppModel) async throws {
        let model = AgentModel(app: app)
        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        let cid = try model.store.create(title: "Parallel")
        controller.prewarmIfNeeded()
        await model.open(cid)
        guard let window = controller.window else { throw Failure(line: #line) }
        controller.windowDidPresent()
        app.settings.agentReplyNotifications = true
        var notified: [String] = []
        model.onReplyCompleted = { notified.append($0) }
        let clock = FrameClock()
        let a = model.beginResponse(taskID: "a")
        let b = model.beginResponse(taskID: "b")
        let lanes = [a, b]
        let cache = TranscriptLayoutCache()
        var history = (0..<110).map { i in
            ChatItem(id: "history-\(i)", kind: i.isMultiple(of: 3) ? .user : .assistant,
                     text: "history \(i)", agentReaction: i == 3 ? "👍" : nil, userReaction: i == 4 ? "❤️" : nil)
        }
        history += [
            ChatItem(id: "n1", kind: .toolNarration, text: "first", responseID: "a"),
            ChatItem(id: "n2", kind: .toolNarration, text: "other", responseID: "b"),
            ChatItem(id: "n3", kind: .toolNarration, text: "last", responseID: "a")
        ]
        func compare(line: Int = #line) throws {
            let result = cache.resolve(history, model: model)
            let baseline = Transcript.makeGroups(from: history, model: model)
            try check(result.groups == baseline && result.layouts == ChatTranscriptBubbleLayout.resolve(baseline), line: line)
        }
        for lane in lanes { lane.replyStream.sleep = clock.sleep }
        for frame in 1...60 {
            for lane in lanes {
                model.handle(.textDelta(taskID: lane.taskID, lane.taskID), conversationID: cid)
            }
            try await until { clock.pending == 2 }
            clock.advance()
            try await until { lanes.allSatisfy { $0.replyStream.visible.first?.text.count == frame } }
            try compare()
        }
        try check(cache.rebuildCount == 1 && lanes.allSatisfy { $0.previewCount == 60 })
        print("PASS 110 history items + 3 interleaved segments, 60 parallel frames, rebuilds=\(cache.rebuildCount)")
        history[1].userReaction = "👍"
        try compare()
        history[1].cardReactions["link"] = "❤️"
        history[1].userReaction = nil
        history.removeFirst()
        try compare()
        try check(cache.rebuildCount == 3)
        let ids = lanes.map { $0.replyStream.visible.first?.id }
        for lane in lanes { model.handle(.textDelta(taskID: lane.taskID, "more"), conversationID: cid) }
        try await until { clock.pending == 2 }
        NotificationCenter.default.post(name: NSWindow.willMiniaturizeNotification, object: window)
        let before = clock.ticks
        clock.advance()
        let counts = lanes.map(\.previewCount)
        for _ in 0..<2000 {
            for lane in lanes { model.handle(.textDelta(taskID: lane.taskID, "文"), conversationID: cid) }
        }
        await Task.yield()
        try check(lanes.map(\.previewCount) == counts)
        try check(clock.pending == 0 && clock.ticks == before && lanes.allSatisfy { !$0.replyStream.isPresenting })
        controller.windowDidPresent()
        for (i, lane) in lanes.enumerated() {
            try check(lane.replyStream.visible.first?.id == ids[i] && lane.replyStream.visible.first?.text == lane.streaming)
        }
        try compare()
        model.handle(.textDelta(taskID: "a", AgentMessageSplit.marker + "new"), conversationID: cid)
        try await until { clock.pending == 1 }
        clock.advance()
        try await until { a.replyStream.visible.count == 2 }
        try compare()
        model.handle(.message(taskID: "a", a.streaming + String(repeating: "a", count: 200)), conversationID: cid)
        model.handle(.taskState(taskID: "a", .completed), conversationID: cid)
        model.finishTask(conversationID: cid, taskID: "a")
        try compare()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        let atClose = clock.ticks
        try check(model.finishingStreams.isEmpty && !model.replyPresentationVisible)
        for _ in 0..<2000 { model.handle(.textDelta(taskID: "b", "B"), conversationID: cid) }
        model.handle(.taskState(taskID: "b", .completed), conversationID: cid)
        model.finishTask(conversationID: cid, taskID: "b")
        model.finishTask(conversationID: cid, taskID: "b")
        await Task.yield()
        clock.advance()
        await Task.yield()
        try check(clock.ticks == atClose && model.finishingStreams.isEmpty)
        controller.windowDidPresent()
        await model.open(cid)
        let saved = model.items.filter { $0.responseID == "b" }
        try check(saved.count == 1 && saved[0].text == b.streaming && notified == [saved[0].id])
        try check(model.items.filter { $0.responseID == "a" }.map(\.text) == AgentMessageSplit.split(a.streaming))
        try compare()
        try check(!window.isVisible && !NSApp.isActive)
        controller.releaseIfIdle()
        print("PASS 6000 hidden deltas, hidden ticks=0, terminal commits=\(saved.count), notifications=\(notified.count)")
    }

    private static func idleTeardown(_ app: AppModel) async throws {
        for protection in ["running", "draft", "insertion", "reopen", "earlyReopen"] {
            let model = AgentModel(app: app)
            let controller = AgentWindowController(model: model, presentation: WindowPresentation(),
                                                   idleTeardownDelay: .milliseconds(10))
            controller.prewarmIfNeeded()
            guard let window = controller.window else { throw Failure(line: #line) }
            controller.windowDidPresent()
            let cid = try model.store.create(title: protection)
            await model.open(cid)
            if protection == "running" {
                model.beginResponse(taskID: "one")
                model.beginResponse(taskID: "two")
            }
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
            if protection == "draft" || protection == "reopen" { model.draft = "keep" }
            if protection == "insertion" { model.pendingTextInsertions = [.init(text: "OCR")] }
            if protection == "earlyReopen" { controller.windowDidPresent() }
            try await Task.sleep(for: .milliseconds(60))
            try check(controller.window === window && window.contentView != nil)
            if protection == "running" {
                // Repeated memory pressure must neither release early nor lose the pending retry.
                controller.releaseIfIdle()
                controller.releaseIfIdle()
                for id in ["one", "two"] {
                    try check(controller.hasLoadedWindow)
                    model.handle(.taskState(taskID: id, .completed), conversationID: cid)
                    model.finishTask(conversationID: cid, taskID: id)
                    await Task.yield()
                }
            }
            if protection == "reopen" { controller.windowDidPresent() }
            model.draft = ""
            model.pendingTextInsertions = []
            if protection == "reopen" || protection == "earlyReopen" {
                try await Task.sleep(for: .milliseconds(30))
                try check(controller.window === window && window.contentView != nil)
                controller.releaseIfIdle()
            }
            try await until { !controller.hasLoadedWindow && window.contentView == nil }
            try check(!window.isVisible && !NSApp.isActive)
        }
        print("PASS idle teardown retries=3 reopen cancellations=2")
    }

    private static func handoff(_ app: AppModel) async throws {
        // The runner injects an isolated TMPDIR for this process. Also use it as
        // the workspace so both possible locations for an orphan are covered.
        let directory = FileManager.default.temporaryDirectory
        let model = AgentModel(app: app)
        let brief = "任务 brief"
        let tool = AgentWorkflowActions.CodingAssistantCLI(name: "orca", displayName: "Orca",
                                                          executable: directory.appending(path: "orca"))
        for scenario in ["installed", "missing", "launchFailed", "copyOnly", "failed"] {
            var calls: [String] = []
            await AgentWorkflowActions.deliverCodingBrief(brief, workspace: directory, in: model,
                copy: { text in
                    precondition(text == brief)
                    calls.append("copy")
                    return scenario != "failed"
                },
                detect: {
                    calls.append("detect")
                    return scenario == "missing" ? nil : tool
                },
                terminal: { .iTerm },
                launch: { command, url, application in
                    try check(url == directory && command == tool.name && application == .iTerm)
                    calls.append("launch")
                    if scenario != "installed" { throw CocoaError(.fileNoSuchFile) }
                },
                openDirectory: { url, application in
                    precondition(url == directory && application == .iTerm)
                    calls.append("folder")
                    return scenario == "missing" || scenario == "launchFailed"
                })
            var expected = ["copy", "detect"]
            if scenario != "missing" { expected.append("launch") }
            if scenario != "installed" { expected.append("folder") }
            try check(calls == expected)
            try check(model.toast?.kind == (scenario == "failed" ? .error : .success))
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            try check(!files.contains { $0.hasPrefix("asky-handoff-") && $0.hasSuffix(".md") })
            model.clearToast()
        }
        print("PASS handoff paths=5 orphan files=0")
    }
}
