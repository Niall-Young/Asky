import Foundation

public final class ModelHTTPConnection: Sendable {
    /// Timeouts for a single model HTTP call.
    ///
    /// - `stall`: how long a call may stay idle without receiving new data. URLSession resets this
    ///   timer whenever new data arrives, so a reply that keeps producing data never trips it.
    /// - `total`: cap for the whole transfer, counted from the moment the request starts. `nil`
    ///   means no fixed cap, which is what streaming calls use: a healthy SSE reply that keeps
    ///   producing data must not be cut off after a fixed number of seconds. The stall timer and
    ///   explicit cancellation remain the only ways such a stream ends early.
    public struct Timeouts: Sendable, Equatable {
        public var stall: TimeInterval
        public var total: TimeInterval?

        public init(stall: TimeInterval, total: TimeInterval?) {
            self.stall = stall
            self.total = total
        }

        /// Buffered, non-streaming calls keep a finite budget for the whole transfer.
        public static let buffered = Timeouts(stall: 120, total: 120)
        /// Streaming SSE calls keep the stall timer and drop the fixed total cap.
        public static let streaming = Timeouts(stall: 120, total: nil)
    }

    /// URLSession's own default resource cap, used when a call has no total budget of its own.
    static let uncappedResourceTimeout: TimeInterval = 7 * 24 * 60 * 60

    public let session: URLSession
    public let timeouts: Timeouts

    public static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let connection = ModelHTTPConnection(timeouts: .buffered)
        defer { connection.session.finishTasksAndInvalidate() }
        return try await connection.session.data(for: request)
    }

    public static func endpoint(_ address: String) throws -> URL {
        guard var url = URLComponents(string: address), let host = url.host,
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw URLError(.badURL) }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "chat/completions" || path.hasSuffix("/chat/completions") {
            url.path = "/" + path
        } else {
            url.path = path.isEmpty ? "/chat/completions" : "/" + path + "/chat/completions"
        }
        guard let endpoint = url.url else { throw URLError(.badURL) }
        return endpoint
    }

    public static func usesMaxCompletionTokens(endpoint: URL, model: String) -> Bool {
        guard endpoint.host?.lowercased() == "api.openai.com" else { return false }
        let name = model.lowercased()
        return name.hasPrefix("gpt-5") || name.hasPrefix("gpt-6")
            || (name.hasPrefix("o") && name.dropFirst().first?.isNumber == true)
    }

    /// Describes whether a model exposes a safe reasoning/thinking toggle over Chat Completions.
    public enum ReasoningControl: Sendable, Equatable {
        /// No vendor reasoning toggle (unsupported model, custom endpoint, or fixed by API constraints).
        case unsupported
        /// Explicit on/off via DeepSeek `thinking: { "type": "enabled" | "disabled" }`.
        case deepSeekThinking
        /// Explicit on/off via DashScope `enable_thinking: true | false`.
        case qwenEnableThinking
        /// Always-on reasoning models that reject `disabled`/`none` and tune depth via `reasoning_effort`
        /// (`"low"` when disabled, vendor default when enabled).
        case reasoningEffortLowOrDefault

        public var isSupported: Bool { self != .unsupported }
    }

    /// OpenAI GPT-5.4+ and GPT-6 Luna require reasoning_effort="none" for Chat Completions tool calling.
    public static func usesOpenAIReasoningEffortNone(endpoint: URL, model: String) -> Bool {
        guard endpoint.host?.lowercased() == "api.openai.com" else { return false }
        let name = model.lowercased()
        return name == "gpt-6-luna" || name.hasPrefix("gpt-6-luna-")
            || name.hasPrefix("gpt-5.6") || name.hasPrefix("gpt-5.4")
    }

    public static func reasoningControl(baseURL: String, model: String) -> ReasoningControl {
        guard let endpoint = try? endpoint(baseURL) else { return .unsupported }
        return reasoningControl(endpoint: endpoint, model: model)
    }

    /// Returns the reasoning toggle mode supported by an official provider endpoint and model.
    public static func reasoningControl(endpoint: URL, model: String) -> ReasoningControl {
        guard let host = endpoint.host?.lowercased() else { return .unsupported }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return .unsupported }
        switch host {
        case "api.deepseek.com":
            return .deepSeekThinking
        case "api.minimax.cn", "api.minimaxi.com", "api.minimax.io":
            if name.hasPrefix("minimax-m4") || name.hasPrefix("minimax-m3.1-flash") {
                return .reasoningEffortLowOrDefault
            }
            return .unsupported
        case "open.bigmodel.cn":
            if name.hasPrefix("glm-5.4") || name.hasPrefix("glm-5.3") || name.hasPrefix("glm-5.2") {
                return .reasoningEffortLowOrDefault
            }
            return .unsupported
        case "api.moonshot.ai", "api.moonshot.cn":
            if name.hasPrefix("kimi-k3") {
                return .reasoningEffortLowOrDefault
            }
            return .unsupported
        case "dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com":
            if name.hasPrefix("qwen") {
                return .qwenEnableThinking
            }
            return .unsupported
        default:
            return .unsupported
        }
    }

    /// Official endpoints confirmed to support OpenAI-compatible `stream_options.include_usage`.
    public static func supportsStreamIncludeUsage(endpoint: URL) -> Bool {
        guard let host = endpoint.host?.lowercased() else { return false }
        return ["api.deepseek.com", "api.minimax.cn", "api.minimaxi.com", "api.minimax.io", "api.openai.com"].contains(host)
    }

    public init(timeouts: Timeouts = .buffered) {
        self.timeouts = timeouts
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        // The request timer only bounds idle time between data; the resource timer bounds the whole transfer.
        configuration.timeoutIntervalForRequest = timeouts.stall
        configuration.timeoutIntervalForResource = timeouts.total ?? Self.uncappedResourceTimeout
        session = URLSession(configuration: configuration, delegate: NoModelRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
}

private final class NoModelRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
