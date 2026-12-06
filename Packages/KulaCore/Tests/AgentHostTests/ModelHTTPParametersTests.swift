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

    @Test func reasoningToggleParametersAcrossProviders() async throws {
        // Matrix of reasoningControl support across official providers.
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.deepseek.com", model: "deepseek-flash") == .deepSeekThinking)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.deepseek.com", model: "deepseek-v4-pro") == .deepSeekThinking)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4") == .reasoningEffortLowOrDefault)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M3.1-Flash") == .reasoningEffortLowOrDefault)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M3") == .unsupported)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.3-flash") == .reasoningEffortLowOrDefault)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4") == .reasoningEffortLowOrDefault)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.moonshot.ai/v1", model: "kimi-k3.1-pro") == .reasoningEffortLowOrDefault)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max") == .qwenEnableThinking)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-plus") == .qwenEnableThinking)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://api.openai.com/v1", model: "gpt-6-luna") == .unsupported)
        #expect(ModelHTTPConnection.reasoningControl(baseURL: "https://proxy.example/v1", model: "MiniMax-M4") == .unsupported)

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
            RuntimeLaunchConfig(baseURL: "https://api.deepseek.com", model: "deepseek-v4-pro", apiKey: "k", reasoningEnabled: true),
            RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4", apiKey: "k", reasoningEnabled: false),
            RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M4", apiKey: "k", reasoningEnabled: true),
            RuntimeLaunchConfig(baseURL: "https://api.minimax.cn/v1", model: "MiniMax-M3", apiKey: "k", reasoningEnabled: false),
            RuntimeLaunchConfig(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4", apiKey: "k", reasoningEnabled: false),
            RuntimeLaunchConfig(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-5.4", apiKey: "k", reasoningEnabled: true),
            RuntimeLaunchConfig(baseURL: "https://api.moonshot.ai/v1", model: "kimi-k3.1-pro", apiKey: "k", reasoningEnabled: false),
            RuntimeLaunchConfig(baseURL: "https://api.moonshot.ai/v1", model: "kimi-k3.1-pro", apiKey: "k", reasoningEnabled: true),
            RuntimeLaunchConfig(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max", apiKey: "k", reasoningEnabled: false),
            RuntimeLaunchConfig(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen4-max", apiKey: "k", reasoningEnabled: true),
        ]
        for cfg in cases {
            _ = try await client.complete(config: cfg, messages: [["role": "user", "content": "hi"]],
                                          tools: [], phase: .initial) { _ in }
        }

        let bodies = await capture.bodies
        #expect(bodies.count == cases.count)
        // DeepSeek ON
        #expect(bodies[0]["thinking"] == ["type": "enabled"])
        // MiniMax-M4 OFF -> low, ON -> omitted (default max)
        #expect(bodies[1]["reasoning_effort"] == "low")
        #expect(bodies[1]["thinking"] == nil)
        #expect(bodies[2]["reasoning_effort"] == nil)
        // MiniMax-M3 unsupported -> no reasoning flags
        #expect(bodies[3]["reasoning_effort"] == nil)
        #expect(bodies[3]["thinking"] == nil)
        // GLM-5.4 OFF -> low, ON -> omitted
        #expect(bodies[4]["reasoning_effort"] == "low")
        #expect(bodies[4]["thinking"] == nil)
        #expect(bodies[5]["reasoning_effort"] == nil)
        // Kimi-K3.1-pro OFF -> low, ON -> omitted
        #expect(bodies[6]["reasoning_effort"] == "low")
        #expect(bodies[7]["reasoning_effort"] == nil)
        // Qwen4-max OFF -> enable_thinking=false, ON -> enable_thinking=true
        #expect(bodies[8]["enable_thinking"] == false)
        #expect(bodies[9]["enable_thinking"] == true)

        // Legacy ModelConfiguration JSON without `reasoningEnabled` decodes as false.
        let legacyJSON = #"{"baseURL":"https://api.minimax.cn/v1","modelName":"MiniMax-M4","credentialRef":"key"}"#
        let decoded = try JSONDecoder().decode(ModelConfiguration.self, from: Data(legacyJSON.utf8))
        #expect(decoded.reasoningEnabled == false)
    }
}
