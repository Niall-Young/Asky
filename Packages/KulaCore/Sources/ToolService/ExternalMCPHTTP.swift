import Contracts
import Foundation

/// Prevent redirects from forwarding configured headers or RPC arguments to another host.
final class MCPRedirectPolicy: NSObject, URLSessionTaskDelegate {
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: MCPRedirectPolicy(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct MCPEvent: Sendable {
    let name: String
    let data: String
}

private struct MCPEventDecoder {
    private var line = Data()
    private var event = ""
    private var fields: [String] = []
    private var count = 0
    private var lastWasCR = false

    mutating func push(_ byte: UInt8) throws -> MCPEvent? {
        if lastWasCR && byte == 10 { lastWasCR = false; return nil }
        lastWasCR = byte == 13
        count += 1
        guard count <= mcpMessageLimit else { throw mcpConnectionError }
        guard byte == 10 || byte == 13 else { line.append(byte); return nil }
        let text = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if text.isEmpty {
            defer { fields.removeAll(); event = ""; count = 0 }
            return fields.isEmpty ? nil : MCPEvent(name: event, data: fields.joined(separator: "\n"))
        }
        if text.hasPrefix("event:") { event = text.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        if text.hasPrefix("data:") { fields.append(String(text.dropFirst(text.hasPrefix("data: ") ? 6 : 5))) }
        return nil
    }
}

actor MCPHTTP: ExternalMCPTransport {
    typealias TokenProvider = @Sendable (_ rejectedToken: String?) async throws -> ExternalMCPOAuthCredential?
    // Scoped only to synchronous connection construction. Each transport captures its own provider.
    @TaskLocal static var constructingWith: TokenProvider?
    private let tokenProvider: TokenProvider?
    private var credential: ExternalMCPOAuthCredential?
    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private let onExit: @Sendable () -> Void
    private var sessionID: String?
    private var endpoint: URL?
    private var streamTask: Task<Void, Never>?
    private var closed = false
    private let events = AsyncThrowingStream<MCPEvent, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))

    init(_ server: ParsedExternalMCPServer, onExit: @escaping @Sendable () -> Void) throws {
        self.onExit = onExit
        guard let url = URL(string: server.config.url) else { throw ExternalMCPConfigJSON.invalid }
        self.url = url
        headers = server.secrets.headers
        tokenProvider = headers.keys.contains { $0.lowercased() == "authorization" } ? nil : Self.constructingWith
        session = MCPRedirectPolicy.session()
    }

    deinit { session.invalidateAndCancel() }

    func close() {
        closed = true
        streamTask?.cancel()
        events.continuation.finish()
        session.invalidateAndCancel()
    }

    func isAlive() -> Bool { !closed }

    private func request(_ target: URL, version: String, message: JSONValue? = nil) -> URLRequest {
        var request = URLRequest(url: target)
        let reserved = ["host", "content-type", "accept", "content-length", "transfer-encoding",
                        "connection", "mcp-protocol-version", "mcp-session-id"]
        for (key, value) in headers where !reserved.contains(key.lowercased()) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        if let message {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = message.canonicalData()
        } else {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 86400
        }
        return request
    }

    func exchange(_ message: JSONValue, version: String) async throws -> JSONValue? {
        guard !closed else { throw mcpConnectionError }
        do {
            return try await withTaskCancellationHandler {
                let response = try await post(message, version: version)
                // The connection's original secrets snapshot predates any token rotation.
                guard let credential, var fields = response?.objectValue else { return response }
                let secrets = ExternalMCPServerSecrets(oauth: credential)
                for key in ["result", "error"] { fields[key] = fields[key].map(secrets.redacting) }
                return .object(fields)
            } onCancel: {
                // AsyncBytes may still be waiting on an open SSE body.
                self.session.invalidateAndCancel()
            }
        } catch {
            if Task.isCancelled || error is URLError { close() }
            throw error
        }
    }

    private func send(_ original: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        var request = original
        var current = try await tokenProvider?(nil)
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard !closed else { throw mcpConnectionError }
            credential = current
            if let current { request.setValue("Bearer " + current.accessToken, forHTTPHeaderField: "Authorization") }
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 401 || (http.statusCode == 403 &&
                      http.value(forHTTPHeaderField: "WWW-Authenticate")?.lowercased().contains("bearer") == true)
            else { return (bytes, response) }
            bytes.task.cancel()
            let required = ExternalMCPAuthRequiredError(http.value(forHTTPHeaderField: "WWW-Authenticate"))
            guard http.statusCode == 401, attempt == 0, let rejected = current?.accessToken, let tokenProvider else { throw required }
            do {
                current = try await tokenProvider(rejected)
                guard current != nil else { throw required }
            } catch {
                try Task.checkCancellation()
                throw required
            }
        }
        throw mcpConnectionError
    }

    private func post(_ message: JSONValue, version: String) async throws -> JSONValue? {
        let (bytes, response) = try await send(request(endpoint ?? url, version: version, message: message))
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw mcpConnectionError }
        if message["method"] == "initialize", endpoint == nil, [400, 404, 405].contains(http.statusCode) {
            bytes.task.cancel()
            try await startLegacy()
            return try await post(message, version: "2024-11-05")
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 404 || http.statusCode == 410 { closed = true }
            throw ToolError(.adapterFailure, "MCP · HTTP \(http.statusCode)")
        }
        if let id = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = id }
        guard let id = message["id"] else { return nil }
        if endpoint != nil {
            for try await event in events.stream {
                if let response = matching(event, id: id) { return response }
            }
            throw mcpConnectionError
        }
        if http.mimeType == "text/event-stream" {
            var decoder = MCPEventDecoder()
            for try await byte in bytes {
                if let event = try decoder.push(byte), let response = matching(event, id: id) { return response }
            }
            throw mcpConnectionError
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < mcpMessageLimit else { throw mcpConnectionError }
            data.append(byte)
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func matching(_ event: MCPEvent, id: JSONValue) -> JSONValue? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(event.data.utf8)),
              message["method"] == nil, message["id"] == id else { return nil }
        return message
    }

    private func legacyEnded() {
        guard !closed else { return }
        close()
        onExit()
    }

    // Only the configured origin may receive credentials and tool arguments.
    static func legacyEndpoint(_ data: String, relativeTo url: URL) throws -> URL {
        func effectivePort(_ url: URL) -> Int {
            url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        }
        let address = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, let target = URL(string: address, relativeTo: url)?.absoluteURL,
              target.scheme?.lowercased() == url.scheme?.lowercased(),
              target.host?.lowercased() == url.host?.lowercased(),
              effectivePort(target) == effectivePort(url),
              target.user == nil, target.password == nil else { throw mcpConnectionError }
        return target
    }

    private func startLegacy() async throws {
        let (bytes, response) = try await send(request(url, version: "2024-11-05"))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "text/event-stream" else {
            bytes.task.cancel()
            throw mcpConnectionError
        }
        let sink = events.continuation
        streamTask = Task { [weak self] in
            var decoder = MCPEventDecoder()
            do {
                for try await byte in bytes {
                    if let event = try decoder.push(byte) {
                        guard case .enqueued = sink.yield(event) else { break }
                    }
                }
            } catch {}
            sink.finish(throwing: mcpConnectionError)
            await self?.legacyEnded()
        }
        for try await event in events.stream where event.name == "endpoint" {
            endpoint = try Self.legacyEndpoint(event.data, relativeTo: url)
            return
        }
        throw mcpConnectionError
    }
}
