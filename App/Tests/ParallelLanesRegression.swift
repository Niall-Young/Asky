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

    func respond(_ request: URLRequest) async throws -> NativeCompletion {
        let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data())
        requests.append(body)
        let messages = body["messages"]?.arrayValue ?? []
        let text = messages.last(where: { $0["role"] == "user" })?["content"]?.stringValue ?? ""
        if text.contains("source=\"resumed-form\"") {
            let hasReceipt = messages.contains { $0["role"] == "tool" && $0["content"]?.stringValue?.contains("calendar-real-42") == true }
            return NativeCompletion(text: hasReceipt ? "resumed with ID" : "resumed from question")
        }
        if text.contains("source=\"corrected-request\"") { return NativeCompletion(text: "corrected") }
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
        for name in ["slow", "calendar search", "weather search", "third"] where text.hasSuffix(name) {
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
        toolHandler: { ExecutionResult(requestID: $0.requestID, status: .completed, output: ["id": "calendar-real-42"]) })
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
        await host.shutdown()
    }
}
