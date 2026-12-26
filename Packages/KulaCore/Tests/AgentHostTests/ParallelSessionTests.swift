import Foundation
import Testing
import Contracts
import ToolService
@testable import AgentHost

@Suite(.timeLimit(.minutes(1))) struct ParallelSessionTests {
    @Test func sameSessionCommitsFastReplyBeforeSteeredSlowTurn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let (started, start) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        let client = NativeModelClient(transport: { request, _ in
            let body = try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody))
            let messages = try #require(body["messages"]?.arrayValue)
            let text = messages.last(where: { $0["role"] == "user" })?["content"]?.stringValue ?? ""
            if text.hasSuffix("slow") {
                start.yield(())
                for await _ in release { break }
                return NativeCompletion(text: "obsolete")
            }
            if text.hasSuffix("corrected") {
                #expect(messages.last?["content"]?.stringValue == NativeAgentPrompt.parallelClosingGuidance)
                return NativeCompletion(text: "corrected result")
            }
            #expect(!messages.contains { $0["content"]?.stringValue?.hasSuffix("slow") == true })
            return NativeCompletion(text: "fast result")
        })
        let host = AgentHost(launcher: { NativeRuntime(storage: storage, client: client) },
            configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "mock") },
            toolsProvider: { [] }, toolHandler: { .failure($0.requestID, .adapterFailure, "unexpected tool") })
        let slow = await host.submit(.init(sessionID: "shared", taskID: "slow", text: "slow"))
        for await _ in started { break }
        let fast = await host.submit(.init(sessionID: "shared", taskID: "fast", text: "fast"))
        var replies: [String] = []
        for await event in fast {
            if case .message(_, let answer) = event { replies.append(answer) }
        }
        #expect(replies == ["fast result"])
        let between = try await storage.load(sessionID: "shared", legacyPath: nil)
        #expect(between.count == 2)
        #expect(between.last?["content"] == "fast result")
        #expect(await host.steer(taskID: "slow", request: .init(sessionID: "shared", text: "corrected")))
        resume.yield(())
        for await event in slow {
            if case .message(_, let answer) = event { replies.append(answer) }
        }
        #expect(replies == ["fast result", "corrected result"])
        let saved = try await storage.load(sessionID: "shared", legacyPath: nil)
        #expect(saved.starts(with: between))
        #expect(saved.last?["content"] == "corrected result")
        #expect(saved.filter { $0["role"] == "user" }.count == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "native-sessions").path) == ["shared.json"])
        await host.shutdown()
    }
    @Test func writeBoundaryRejectsRestartAndOnlySteersTarget() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (observed, record) = AsyncStream<String>.makeStream()
        let (host, _) = makeHost(script: { message, reply, _ in
            if message["type"] == "prompt", message["request"]?["taskID"] == "writer" {
                reply(["type": "toolCall", "taskID": "writer", "callID": "writer:1",
                       "tool": "notes_append", "arguments": [:], "intent": "explicitRequest"])
            } else if message["type"] == "steer", let target = message["taskID"]?.stringValue {
                record.yield(target)
            }
        }, tool: { request in
            signal.yield(())
            return .init(requestID: request.requestID, status: .completed, readback: ["id": "saved"])
        })
        let writer = await host.submit(.init(sessionID: "s", taskID: "writer", text: "save"))
        let reader = await host.submit(.init(sessionID: "s", taskID: "reader", text: "read"))
        for await _ in started { break }
        #expect(await !host.cancelIfReadOnly(taskID: "writer"))
        #expect(await host.steer(taskID: "writer", request: .init(sessionID: "s", text: "correct")))
        var iterator = observed.makeAsyncIterator()
        #expect(await iterator.next() == "writer")
        #expect(await host.steer(request: .init(sessionID: "s", text: "latest")))
        #expect(await iterator.next() == "reader")
        #expect(await host.cancelIfReadOnly(taskID: "reader"))
        #expect(finalState(await collect(reader)) == .cancelled)
        await host.shutdown()
        #expect(finalState(await collect(writer)) == .cancelled)
    }

}
