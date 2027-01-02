import Contracts
import Foundation
import Testing
import os
@testable import AgentHost

@Suite(.timeLimit(.minutes(1)))
struct ChatStartupTests {
    enum Finish: CaseIterable { case reply, cancel, shutdown }

    // Both protocols emit a delta and a final result. Pause the real serial I/O queue
    // at the first activity callback, without sleeping on Swift's cooperative pool.
    private func makeStub(in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appending(path: "chat")
        try #"""
        #!/usr/bin/python3
        import json, sys
        def emit(x): print(json.dumps(x), flush=True)
        for line in sys.stdin:
            x = json.loads(line)
            if x.get("type") == "control_request":
                emit(dict(type="control_response", response=dict(subtype="success", request_id=x["request_id"], response={})))
            elif x.get("type") == "user":
                emit(dict(type="stream_event", event=dict(delta=dict(type="text_delta", text="ok"))))
                emit(dict(type="result", is_error=False, result="ok"))
            elif "id" in x:
                m = x.get("method")
                r = {"config/read": dict(config=dict(mcp_servers={})), "account/read": dict(account=dict(type="chatgpt")),
                     "thread/start": dict(thread=dict(id="t")), "turn/start": dict(turn=dict(id="u"))}
                emit(dict(id=x["id"], result=r.get(m, {})))
                if m == "turn/start":
                    emit(dict(method="item/agentMessage/delta", params=dict(threadId="t", turnId="u", delta="ok")))
                    emit(dict(method="turn/completed", params=dict(threadId="t", turnId="u", turn=dict(id="u", status="completed"))))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable
    }

    @Test func claimCancellationAndCloseCompeteForOneContinuation() async throws {
        for _ in 0..<100 {
            let pending = OSAllocatedUnfairLock(initialState: PendingChatStartups())
            let (stream, ready) = AsyncStream<ChatStartup>.makeStream()
            let result = Task<NativeCompletion, Error> {
                try await withCheckedThrowingContinuation { waiter in
                    let startup = ChatStartup(waiter)
                    #expect(pending.withLock { $0.register(startup, for: "task") })
                    ready.yield(startup)
                    ready.finish()
                }
            }
            for await startup in stream {
                await confirmation(expectedCount: 1) { won in
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            if let waiter = pending.withLock({ $0.claim(startup, for: "task") }) {
                                won()
                                waiter.resume(returning: NativeCompletion(text: "ok"))
                            }
                        }
                        group.addTask {
                            if let cancelled = pending.withLock({ $0.withdraw("task") }) {
                                won()
                                cancelled.cancel()
                            }
                        }
                        group.addTask {
                            for cancelled in pending.withLock({ $0.close() }) {
                                won()
                                cancelled.cancel()
                            }
                        }
                    }
                }
                startup.cancel() // A stale cancellation cannot resume a transferred waiter.
            }
            do {
                let reply = try await result.value
                #expect(reply.text == "ok")
            } catch is CancellationError {}
        }
    }

    @available(macOS 26.0, *)
    @Test(arguments: [LocalAIProvider.claude, .codex], Finish.allCases)
    func queuedAndActiveWaitersResumeOnce(provider: LocalAIProvider, finish: Finish) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeStub(in: root)
        let claude = ClaudeChat(executable: executable)
        let codex = CodexChat(executable: executable)
        let config = RuntimeLaunchConfig(baseURL: "", model: "test", apiKey: "", localProvider: provider)
        let messages: [JSONValue] = [["role": "user", "content": "hello"]]
        let blocked = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let activity: @Sendable () -> Void = {
            guard blocked.withLock({ flag in defer { flag = true }; return !flag }) else { return }
            #expect(release.wait(timeout: .now() + 10) == .success)
        }
        @Sendable func shutdown() async {
            if provider == .claude { await claude.shutdown() } else { await codex.shutdown() }
        }
        @Sendable func run(_ id: String) async throws -> String {
            if provider == .claude {
                return try await claude.complete(task: id, session: id, config: config, messages: messages,
                                                 tools: [], onActivity: activity).text
            }
            return try await codex.complete(task: id, session: id, config: config, messages: messages,
                                           tools: [], onActivity: activity).text
        }

        // CheckedContinuation traps on a second resume. Count both exits and drain the
        // queue before ending the confirmation so a lost or late waiter also fails.
        try await confirmation(expectedCount: 2) { finished in
            let active = Task { defer { finished() }; return try await run("active") }
            for _ in 0..<500 {
                if blocked.withLock({ $0 }) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(blocked.withLock { $0 })
            // Run synchronously to the first suspension (the registered continuation).
            let queued = Task.immediate { defer { finished() }; return try await run("queued") }
            let closing = finish == .shutdown ? Task.immediate { await shutdown() } : nil
            if closing == nil { queued.cancel() }
            await #expect(throws: CancellationError.self) { _ = try await queued.value }
            release.signal()
            if finish == .cancel { active.cancel() }
            do {
                let text = try await active.value
                #expect(text == "ok")
            } catch is CancellationError {
                #expect(finish != .reply)
            }
            if let closing { await closing.value } else { await shutdown() }
            await #expect(throws: CancellationError.self) { _ = try await run("closed") }
        }
    }
}
