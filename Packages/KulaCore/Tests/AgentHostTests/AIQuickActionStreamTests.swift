import Foundation
import Testing
import Contracts
@testable import AgentHost

@Suite
struct AIQuickActionStreamTests {
    @Test func streamTextSendsSystemAndUserPromptsWithoutTools() async throws {
        let collector = DeltaCollector()
        let client = NativeModelClient { request, delta in
            let bodyData = try #require(request.httpBody)
            let payload = try JSONDecoder().decode(JSONValue.self, from: bodyData)
            #expect(payload["model"] == .string("gpt-4o-mini"))
            #expect(payload["stream"] == .bool(true))
            #expect(payload["tools"] == nil)
            let messages = try #require(payload["messages"]?.arrayValue)
            #expect(messages.count == 2)
            #expect(messages[0]["role"] == .string("system"))
            #expect(messages[0]["content"] == .string("sys prompt"))
            #expect(messages[1]["role"] == .string("user"))
            #expect(messages[1]["content"] == .string("user prompt"))

            delta("你好")
            delta("世界")
            return NativeCompletion(text: "你好世界")
        }

        let config = RuntimeLaunchConfig(
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            apiKey: "sk-test"
        )
        let reply = try await client.streamText(
            config: config,
            systemPrompt: "sys prompt",
            userPrompt: "user prompt"
        ) { chunk in
            collector.append(chunk)
        }

        #expect(reply.text == "你好世界")
        #expect(collector.chunks == ["你好", "世界"])
    }
}

private final class DeltaCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.withLock { values.append(value) }
    }

    var chunks: [String] {
        lock.withLock { values }
    }
}
