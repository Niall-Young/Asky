import Contracts
import Foundation
import ToolService

/// Low-level HTTP discovery for OpenAI-compatible `/models` endpoints.
public enum ModelEndpointDiscovery {
    public enum Failure: Error, Equatable, Sendable {
        case invalidAddress
        case missingKey
        case http(Int)
        case invalidResponse
        case empty
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static func fetch(
        address: String,
        apiKey: String,
        transport: Transport = send
    ) async throws -> [String] {
        guard let chat = try? ModelHTTPConnection.endpoint(address),
              let host = chat.host, !host.isEmpty else {
            throw Failure.invalidAddress
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Failure.missingKey
        }
        let url = chat.deletingLastPathComponent().deletingLastPathComponent().appending(path: "models")
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = body["data"] as? [Any] else {
            throw Failure.invalidResponse
        }
        var seen = Set<String>()
        var uniqueNames: [String] = []
        for row in rows {
            guard let raw = (row as? [String: Any])?["id"] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.count <= 512,
                  trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
                  trimmed != key,
                  seen.insert(trimmed).inserted else { continue }
            uniqueNames.append(trimmed)
        }
        guard !uniqueNames.isEmpty else { throw Failure.empty }
        return uniqueNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let connection = ModelHTTPConnection(timeouts: .init(stall: 12, total: 20))
        defer { connection.session.finishTasksAndInvalidate() }
        return try await connection.session.data(for: request)
    }
}

/// Low-level HTTP capability probing (text, tool calling, image input) for chat completions endpoints.
public enum ModelEndpointCapabilityProbe {
    public enum ProbeFailure: Equatable, Sendable {
        case invalidAddress
        case invalidResponse
        case http(statusCode: Int, detail: String?)
        case connectionFailed(String)
    }

    public struct Outcome: Sendable {
        public let capabilities: ModelCapabilities
        public let textFailure: ProbeFailure?
        public let toolsFailure: ProbeFailure?
        public let imageFailure: ProbeFailure?
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static func run(
        baseURL: URL,
        model: String,
        apiKey: String,
        transport: Transport = { try await ModelHTTPConnection.data(for: $0) }
    ) async -> Outcome {
        let endpoint = (try? ModelHTTPConnection.endpoint(baseURL.absoluteString)) ?? baseURL
        func requestBody(_ messages: [[String: Any]], maxTokens: Int, tools: [[String: Any]]? = nil) -> [String: Any] {
            let tokenKey = ModelHTTPConnection.usesMaxCompletionTokens(endpoint: endpoint, model: model)
                ? "max_completion_tokens" : "max_tokens"
            var body: [String: Any] = ["model": model, tokenKey: maxTokens, "messages": messages]
            if ModelHTTPConnection.usesOpenAIReasoningEffortNone(endpoint: endpoint, model: model) {
                body["reasoning_effort"] = "none"
            } else {
                switch ModelHTTPConnection.reasoningControl(endpoint: endpoint, model: model) {
                case .deepSeekThinking:
                    body["thinking"] = ["type": "disabled"]
                case .qwenEnableThinking:
                    body["enable_thinking"] = false
                case .miniMaxReasoningEffort, .standardReasoningEffort:
                    body["reasoning_effort"] = "low"
                case .unsupported:
                    break
                }
            }
            if let tools { body["tools"] = tools }
            return body
        }

        let text = await probe(baseURL, apiKey, transport, requestBody([["role": "user", "content": "ping"]], maxTokens: 4))
        let tools = await probe(baseURL, apiKey, transport, requestBody(
            [["role": "user", "content": "call noop"]], maxTokens: 16,
            tools: [["type": "function", "function": ["name": "noop", "description": "no-op",
                                                      "parameters": ["type": "object", "properties": [String: String]()]]]]
        ))
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let image = await probe(baseURL, apiKey, transport, requestBody([
            ["role": "user", "content": [
                ["type": "text", "text": "color?"],
                ["type": "image_url", "image_url": ["url": "data:image/png;base64,\(png)"]],
            ]],
        ], maxTokens: 4))

        return Outcome(
            capabilities: ModelCapabilities(
                text: text == nil ? .available : .unknown,
                image: image == nil ? .available : .unknown,
                tools: tools == nil ? .available : .unknown,
                checkedAt: Date()
            ),
            textFailure: text,
            toolsFailure: tools,
            imageFailure: image
        )
    }

    private static func probe(
        _ base: URL,
        _ key: String,
        _ transport: Transport,
        _ body: [String: Any]
    ) async -> ProbeFailure? {
        guard let endpoint = try? ModelHTTPConnection.endpoint(base.absoluteString) else {
            return .invalidAddress
        }
        var req = URLRequest(url: endpoint, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await transport(req)
            guard let response = response as? HTTPURLResponse else {
                return .invalidResponse
            }
            guard !(200..<300).contains(response.statusCode) else { return nil }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let nested = json?["error"] as? [String: Any]
            let detail = nested?["message"] as? String ?? json?["message"] as? String
            // Never show request headers or unstructured response bodies; redact echoed credentials.
            let safeDetail = detail.map { String($0.replacingOccurrences(of: key, with: "[redacted]").prefix(500)) }
            return .http(statusCode: response.statusCode, detail: safeDetail)
        } catch {
            return .connectionFailed(error.localizedDescription.replacingOccurrences(of: key, with: "[redacted]"))
        }
    }
}
