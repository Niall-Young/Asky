import Foundation
import Testing
import Contracts
import ToolService
@testable import AgentHost

@Suite
struct ModelHTTPParametersTests {
    @Test func openAIChatCompletionsParametersMatchModelCapabilities() async throws {
        let openAI = try ModelHTTPConnection.endpoint("https://api.openai.com/v1")
        #expect(ModelHTTPConnection.usesMaxCompletionTokens(endpoint: openAI, model: "gpt-6-luna"))
        #expect(ModelHTTPConnection.usesMaxCompletionTokens(endpoint: openAI, model: "gpt-5.6-sol"))
        #expect(ModelHTTPConnection.usesMaxCompletionTokens(endpoint: openAI, model: "gpt-5.4"))
        #expect(!ModelHTTPConnection.usesMaxCompletionTokens(endpoint: openAI, model: "gpt-4.1"))
        #expect(ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: openAI, model: "gpt-6-luna"))
        #expect(ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: openAI, model: "gpt-5.6-terra"))
        #expect(ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: openAI, model: "gpt-5.4"))
        #expect(!ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: openAI, model: "gpt-6.2-sol"))
        #expect(!ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: openAI, model: "gpt-4.1"))

        let proxy = try ModelHTTPConnection.endpoint("https://proxy.example/v1")
        #expect(!ModelHTTPConnection.usesMaxCompletionTokens(endpoint: proxy, model: "gpt-6-luna"))
        #expect(!ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: proxy, model: "gpt-6-luna"))
        #expect(!ModelHTTPConnection.supportsStreamIncludeUsage(endpoint: proxy))

        let miniMaxCN = try ModelHTTPConnection.endpoint("https://api.minimax.cn/v1")
        let miniMaxIO = try ModelHTTPConnection.endpoint("https://api.minimax.io/v1")
        let deepSeek = try ModelHTTPConnection.endpoint("https://api.deepseek.com")
        #expect(ModelHTTPConnection.supportsStreamIncludeUsage(endpoint: openAI))
        #expect(ModelHTTPConnection.supportsStreamIncludeUsage(endpoint: miniMaxCN))
        #expect(ModelHTTPConnection.supportsStreamIncludeUsage(endpoint: miniMaxIO))
        #expect(ModelHTTPConnection.supportsStreamIncludeUsage(endpoint: deepSeek))

        actor BodyCapture {
            var bodies: [JSONValue] = []
            func record(_ request: URLRequest) throws {
                if let data = request.httpBody {
                    bodies.append(try JSONDecoder().decode(JSONValue.self, from: data))
                }
            }
        }
        let capture = BodyCapture()
        let client = NativeModelClient { request, _ in
            try await capture.record(request)
            return NativeCompletion(text: "ok")
        }

        let openAIConfig = RuntimeLaunchConfig(baseURL: "https://api.openai.com/v1", model: "gpt-6-luna", apiKey: "k")
        _ = try await client.complete(config: openAIConfig, messages: [["role": "user", "content": "hi"]],
                                      tools: [], phase: .initial) { _ in }
        let legacyConfig = RuntimeLaunchConfig(baseURL: "https://api.openai.com/v1", model: "gpt-4.1", apiKey: "k")
        _ = try await client.complete(config: legacyConfig, messages: [["role": "user", "content": "hi"]],
                                      tools: [], phase: .initial) { _ in }
        let deepSeekConfig = RuntimeLaunchConfig(baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "k")
        _ = try await client.complete(config: deepSeekConfig, messages: [["role": "user", "content": "hi"]],
                                      tools: [], phase: .initial) { _ in }
        let miniMaxConfig = RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M3.1-Flash", apiKey: "k")
        _ = try await client.complete(config: miniMaxConfig, messages: [["role": "user", "content": "hi"]],
                                      tools: [], phase: .initial) { _ in }
        let customConfig = RuntimeLaunchConfig(baseURL: "https://proxy.example/v1", model: "MiniMax-M3.1-Flash", apiKey: "k")
        _ = try await client.complete(config: customConfig, messages: [["role": "user", "content": "hi"]],
                                      tools: [], phase: .initial) { _ in }

        let bodies = await capture.bodies
        #expect(bodies.count == 5)
        #expect(bodies[0]["max_tokens"] == nil)
        #expect(bodies[0]["max_completion_tokens"] == 8192)
        #expect(bodies[0]["reasoning_effort"] == "none")
        #expect(bodies[0]["stream_options"] == ["include_usage": true])

        #expect(bodies[1]["max_tokens"] == 8192)
        #expect(bodies[1]["max_completion_tokens"] == nil)
        #expect(bodies[1]["reasoning_effort"] == nil)
        #expect(bodies[1]["stream_options"] == ["include_usage": true])

        #expect(bodies[2]["max_tokens"] == 8192)
        #expect(bodies[2]["thinking"] == ["type": "disabled"])
        #expect(bodies[2]["reasoning_effort"] == nil)
        #expect(bodies[2]["stream_options"] == ["include_usage": true])

        #expect(bodies[3]["max_tokens"] == 8192)
        #expect(bodies[3]["thinking"] == nil)
        #expect(bodies[3]["reasoning_effort"] == "low")
        #expect(bodies[3]["stream_options"] == ["include_usage": true])

        #expect(bodies[4]["max_tokens"] == 8192)
        #expect(bodies[4]["reasoning_effort"] == nil)
        #expect(bodies[4]["stream_options"] == nil)
    }

    @Test func reasoningEffortParametersAcrossProviders() async throws {
        // Matrix of reasoningControl support & supported effort options across official providers.
        let deepSeek = ModelHTTPConnection.reasoningControl(baseURL: "https://api.deepseek.com", model: "deepseek-v4-pro")
        #expect(deepSeek == .deepSeekThinking)
        #expect(deepSeek.supportedEfforts == [.off, .low, .high, .max])

        let miniMaxM4 = ModelHTTPConnection.reasoningControl(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4")
        #expect(miniMaxM4 == .miniMaxReasoningEffort)
        #expect(miniMaxM4.supportedEfforts == [.low, .medium, .high, .xhigh, .max])
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M3.1-Flash") == .miniMaxReasoningEffort)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M3") == .unsupported)

        let glm = ModelHTTPConnection.reasoningControl(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4")
        #expect(glm == .standardReasoningEffort)
        #expect(glm.supportedEfforts == [.low, .high, .max])

        let kimi = ModelHTTPConnection.reasoningControl(baseURL: "https://api.moonshot.ai/v1", model: "kimi-k3.1-pro")
        #expect(kimi == .standardReasoningEffort)
        #expect(kimi.supportedEfforts == [.low, .high, .max])

        let qwen = ModelHTTPConnection.reasoningControl(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max")
        #expect(qwen == .qwenEnableThinking)
        #expect(qwen.supportedEfforts == [.off, .on])

        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.openai.com/v1", model: "gpt-6-luna") == .unsupported)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://proxy.example/v1", model: "MiniMax-M4") == .unsupported)

        // Normalization when switching between models with different effort sets.
        #expect(glm.resolvedEffort(.medium) == .high)
        #expect(glm.resolvedEffort(.xhigh) == .max)
        #expect(glm.resolvedEffort(.off) == .low)
        #expect(qwen.resolvedEffort(.high) == .on)
        #expect(qwen.resolvedEffort(.off) == .off)

        actor BodyCapture {
            var bodies: [JSONValue] = []
            func record(_ request: URLRequest) throws {
                if let data = request.httpBody {
                    bodies.append(try JSONDecoder().decode(JSONValue.self, from: data))
                }
            }
        }
        let capture = BodyCapture()
        let client = NativeModelClient { request, _ in
            try await capture.record(request)
            return NativeCompletion(text: "ok")
        }

        let cases: [RuntimeLaunchConfig] = [
            RuntimeLaunchConfig(baseURL: "https://api.deepseek.com", model: "deepseek-v4-pro", apiKey: "k", reasoningEffort: .high),
            RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4", apiKey: "k", reasoningEffort: .low),
            RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4", apiKey: "k", reasoningEffort: .medium),
            RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4", apiKey: "k", reasoningEffort: .xhigh),
            RuntimeLaunchConfig(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4", apiKey: "k", reasoningEffort: .low),
            RuntimeLaunchConfig(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4", apiKey: "k", reasoningEffort: .max),
            RuntimeLaunchConfig(baseURL: "https://api.moonshot.ai/v1", model: "kimi-k3.1-pro", apiKey: "k", reasoningEffort: .high),
            RuntimeLaunchConfig(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max", apiKey: "k", reasoningEffort: .off),
            RuntimeLaunchConfig(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max", apiKey: "k", reasoningEffort: .on),
        ]
        for cfg in cases {
            _ = try await client.complete(config: cfg, messages: [["role": "user", "content": "hi"]],
                                          tools: [], phase: .initial) { _ in }
        }

        let bodies = await capture.bodies
        #expect(bodies.count == cases.count)
        // DeepSeek high
        #expect(bodies[0]["thinking"] == ["type": "enabled"])
        #expect(bodies[0]["reasoning_effort"] == "high")
        // MiniMax-M4 low / medium / xhigh
        #expect(bodies[1]["reasoning_effort"] == "low")
        #expect(bodies[1]["thinking"] == nil)
        #expect(bodies[2]["reasoning_effort"] == "medium")
        #expect(bodies[3]["reasoning_effort"] == "xhigh")
        // GLM-5.4 low / max
        #expect(bodies[4]["reasoning_effort"] == "low")
        #expect(bodies[4]["thinking"] == nil)
        #expect(bodies[5]["reasoning_effort"] == "max")
        // Kimi-K3.1-pro high
        #expect(bodies[6]["reasoning_effort"] == "high")
        // Qwen4-max off / on
        #expect(bodies[7]["enable_thinking"] == false)
        #expect(bodies[8]["enable_thinking"] == true)

        // Legacy ModelConfiguration JSON compatibility.
        let legacyNone = #"{"baseURL":"https://api.minimax.cn/v1","modelName":"MiniMax-M4","credentialRef":"key"}"#
        #expect(try JSONDecoder().decode(ModelConfiguration.self, from: Data(legacyNone.utf8)).reasoningEffort == nil)
        let legacyEnabled = #"{"baseURL":"https://api.minimax.cn/v1","modelName":"MiniMax-M4","credentialRef":"key","reasoningEnabled":true}"#
        #expect(try JSONDecoder().decode(ModelConfiguration.self, from: Data(legacyEnabled.utf8)).reasoningEffort == .high)
    }
}
