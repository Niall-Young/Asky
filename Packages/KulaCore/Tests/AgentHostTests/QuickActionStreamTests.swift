import Foundation
import os
import Testing
@testable import AgentHost
@testable import Contracts

@Suite
struct QuickActionStreamTests {
    @Test func streamQuickActionSendsMessagesWithoutToolsAndDeliversDeltas() async throws {
        let capturedRequest = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
        let client = NativeModelClient { request, delta in
            capturedRequest.withLock { $0 = request }
            delta("你好，")
            delta("世界")
            return NativeCompletion(text: "你好，世界")
        }

        let config = RuntimeLaunchConfig(
            baseURL: "https://api.example.com/v1",
            model: "test-model",
            apiKey: "sk-secret-key-123"
        )
        let received = OSAllocatedUnfairLock<[String]>(initialState: [])
        let completion = try await client.streamQuickAction(
            config: config,
            systemPrompt: QuickActionPromptBuilder.defaultSystemPrompt,
            userPrompt: "Translate: Hello, world"
        ) { chunk in
            received.withLock { $0.append(chunk) }
        }

        #expect(completion.text == "你好，世界")
        #expect(received.withLock { $0 } == ["你好，", "世界"])

        let request = try #require(capturedRequest.withLock { $0 })
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-secret-key-123")
        let bodyData = try #require(request.httpBody)
        let payload = try JSONDecoder().decode(JSONValue.self, from: bodyData)
        #expect(payload["model"]?.stringValue == "test-model")
        #expect(payload["stream"]?.boolValue == true)
        #expect(payload["tools"] == nil)
        let messages = try #require(payload["messages"]?.arrayValue)
        #expect(messages.count == 2)
        #expect(messages[0]["role"]?.stringValue == "system")
        #expect(messages[1]["role"]?.stringValue == "user")
        #expect(messages[1]["content"]?.stringValue == "Translate: Hello, world")
    }

    @Test func streamQuickActionPropagatesCancellation() async {
        let client = NativeModelClient { _, _ in
            try await Task.sleep(for: .seconds(10))
            return NativeCompletion(text: "unreachable")
        }
        let config = RuntimeLaunchConfig(
            baseURL: "https://api.example.com/v1",
            model: "test-model",
            apiKey: "sk-test"
        )

        let task = Task {
            try await client.streamQuickAction(
                config: config,
                systemPrompt: "sys",
                userPrompt: "user",
                delta: { _ in }
            )
        }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
