import Foundation
import Network
import Security
import CFNetwork

/// One approved connection destination. The socket is opened to `socketAddress` — never to a
/// hostname — so the address the policy approved is the address the connection uses, while
/// `tlsServerName` keeps the original host as the TLS identity.
public struct PublicFetchRoute: Sendable, Equatable {
    public let socketAddress: ResolvedAddress
    public let socketPort: UInt16
    public let authority: String
    public let tlsServerName: String?

    public var usesTLS: Bool { tlsServerName != nil }

    public init(socketAddress: ResolvedAddress, socketPort: UInt16, authority: String, tlsServerName: String?) {
        self.socketAddress = socketAddress
        self.socketPort = socketPort
        self.authority = authority
        self.tlsServerName = tlsServerName
    }

    public init(url: URL, address: ResolvedAddress) throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else { throw URLError(.badURL) }
        let defaultPort: UInt16 = scheme == "https" ? 443 : 80
        let port = url.port.flatMap { UInt16(exactly: $0) } ?? defaultPort
        self.socketAddress = address
        self.socketPort = port
        self.authority = port == defaultPort ? host : "\(host):\(port)"
        self.tlsServerName = scheme == "https" ? host : nil
    }
}

public protocol PublicFetchConnection: Sendable {
    func send(_ data: Data) async throws
    /// Returns nil at end of stream.
    func receive(maxBytes: Int) async throws -> Data?
    func close()
}

public protocol PublicFetchConnecting: Sendable {
    func connect(_ route: PublicFetchRoute, timeout: Duration) async throws -> any PublicFetchConnection
}

/// Production connector: a TCP connection to the approved address, TLS with the original host as
/// server name and the system trust evaluation left untouched.
public struct SystemFetchConnector: PublicFetchConnecting {
    public init() {}

    public func connect(_ route: PublicFetchRoute, timeout: Duration) async throws -> any PublicFetchConnection {
        let connection = try NWFetchConnection(route: route)
        try await connection.start(timeout: timeout)
        return connection
    }
}

final class NWFetchConnection: PublicFetchConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "asky.public-fetch.connection")

    init(route: PublicFetchRoute) throws {
        guard let port = NWEndpoint.Port(rawValue: route.socketPort) else { throw URLError(.badURL) }
        let host = NWEndpoint.Host(route.socketAddress.text)
        if let serverName = route.tlsServerName {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, serverName)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            connection = NWConnection(host: host, port: port, using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        } else {
            connection = NWConnection(host: host, port: port, using: NWParameters(tls: nil, tcp: NWProtocolTCP.Options()))
        }
    }

    func start(timeout: Duration) async throws {
        let ready = OneShotResume()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.finish(.success(()))
            case .failed(let error): ready.finish(.failure(error))
            case .waiting(let error): ready.finish(.failure(error))
            case .cancelled: ready.finish(.failure(URLError(.cancelled)))
            default: break
            }
        }
        connection.start(queue: queue)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await ready.wait() }
            group.addTask {
                try await Task.sleep(for: timeout)
                ready.finish(.failure(URLError(.timedOut)))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive(maxBytes: Int) async throws -> Data? {
        while true {
            let (data, complete) = try await receiveChunk(maxBytes: maxBytes)
            if let data, !data.isEmpty { return data }
            if complete { return nil }
        }
    }

    private func receiveChunk(maxBytes: Int) async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max(1, maxBytes)) { data, _, isComplete, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: (data, isComplete))
            }
        }
    }

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

final class OneShotResume: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var result: Result<Void, Error>?

    func wait() async throws {
        try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let result {
                lock.unlock()
                pending.resume(with: result)
                return
            }
            continuation = pending
            lock.unlock()
        }
    }

    func finish(_ value: Result<Void, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = value
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: value)
    }
}

/// Per-request transport contract carried on the URLRequest so a URLProtocol instance can reach the
/// policy, the connector and the size/time limits of the caller.
public struct PublicFetchStamp: Sendable {
    public static let propertyKey = "AskyPublicFetchStamp"

    public let policy: PublicFetchPolicy
    public let connector: any PublicFetchConnecting
    public let maxBodyBytes: Int
    public let timeout: Duration
    public let maxRedirects: Int
    /// A system proxy owns destination resolution, so production leaves the system transport in
    /// place for those requests. Offline verification disables that escape hatch.
    public let honorsSystemProxy: Bool

    public init(policy: PublicFetchPolicy = .shared,
                connector: any PublicFetchConnecting = SystemFetchConnector(),
                maxBodyBytes: Int = 12 * 1024 * 1024,
                timeout: Duration = .seconds(20),
                maxRedirects: Int = 5,
                honorsSystemProxy: Bool = true) {
        self.policy = policy
        self.connector = connector
        self.maxBodyBytes = maxBodyBytes
        self.timeout = timeout
        self.maxRedirects = maxRedirects
        self.honorsSystemProxy = honorsSystemProxy
    }
}

public extension URLRequest {
    /// Mark this request as a public fetch whose connection must use approved addresses only.
    func stamped(_ stamp: PublicFetchStamp) -> URLRequest {
        guard let mutable = (self as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return self }
        URLProtocol.setProperty(stamp, forKey: PublicFetchStamp.propertyKey, in: mutable)
        return mutable as URLRequest
    }
}

struct PublicHTTPResult: Sendable {
    let response: HTTPURLResponse
    let body: Data
}

enum PublicFetchExchange {
    private static let headerLimit = 64 * 1024
    private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

    /// Runs one stamped request. Every hop — the first request and each redirect — resolves through
    /// the policy and connects to an approved address only.
    static func perform(_ request: URLRequest, stamp: PublicFetchStamp) async throws -> PublicHTTPResult {
        var current = request
        var hops = 0
        while true {
            let result = try await hop(current, stamp: stamp)
            guard hops < stamp.maxRedirects,
                  let base = current.url,
                  redirectStatuses.contains(result.response.statusCode),
                  let location = result.response.value(forHTTPHeaderField: "Location"), !location.isEmpty,
                  let next = URL(string: location, relativeTo: base)?.absoluteURL else { return result }
            hops += 1
            var redirected = URLRequest(url: next)
            redirected.httpMethod = "GET"
            for (name, value) in current.allHTTPHeaderFields ?? [:] {
                redirected.setValue(value, forHTTPHeaderField: name)
            }
            current = redirected
        }
    }

    private static func hop(_ request: URLRequest, stamp: PublicFetchStamp) async throws -> PublicHTTPResult {
        guard let url = request.url else { throw URLError(.badURL) }
        let decision = stamp.policy.decision(for: url)
        guard decision.isAllowed, let address = decision.addresses.first else {
            throw URLError(decision.denial == .unresolvedHost ? .cannotFindHost : .unsupportedURL)
        }
        let route = try PublicFetchRoute(url: url, address: address)
        let connection = try await stamp.connector.connect(route, timeout: stamp.timeout)
        do {
            let result = try await withTaskCancellationHandler {
                try await exchange(request, url: url, route: route, connection: connection, stamp: stamp)
            } onCancel: {
                connection.close()
            }
            connection.close()
            return result
        } catch {
            connection.close()
            throw error
        }
    }

    private static func exchange(_ request: URLRequest, url: URL, route: PublicFetchRoute,
                                 connection: any PublicFetchConnection, stamp: PublicFetchStamp) async throws -> PublicHTTPResult {
        try await connection.send(requestHead(request, url: url, authority: route.authority))
        var stream = ByteStream(connection: connection)
        let head = try await stream.readHeaderBlock(limit: headerLimit)
        let parsed = try parseHead(head)
        let declaredLength = headerValue(parsed.headers, "content-length").flatMap { Int($0) }
        if let declaredLength, declaredLength > stamp.maxBodyBytes {
            throw URLError(.dataLengthExceedsMaximum)
        }
        let body: Data
        if parsed.status == 204 || parsed.status == 304 {
            body = Data()
        } else if headerValue(parsed.headers, "transfer-encoding")?.lowercased().contains("chunked") == true {
            body = try await stream.readChunked(limit: stamp.maxBodyBytes)
        } else if let declaredLength {
            body = try await stream.readExactly(declaredLength)
        } else {
            body = try await stream.readToEOF(limit: stamp.maxBodyBytes)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: parsed.status, httpVersion: "HTTP/1.1",
                                             headerFields: parsed.headers) else { throw URLError(.badServerResponse) }
        return PublicHTTPResult(response: response, body: body)
    }

    static func requestHead(_ request: URLRequest, url: URL, authority: String) -> Data {
        var path = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty { path += "?" + query }
        var head = "\(request.httpMethod ?? "GET") \(path) HTTP/1.1\r\n"
        head += "Host: \(authority)\r\n"
        // Identity encoding keeps the response readable without a decompressor.
        head += "Accept-Encoding: identity\r\n"
        head += "Connection: close\r\n"
        let blocked: Set<String> = ["host", "connection", "accept-encoding", "content-length",
                                    "transfer-encoding", "cookie", "authorization"]
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key })
        where !blocked.contains(name.lowercased()) {
            head += "\(name): \(value)\r\n"
        }
        if let body = request.httpBody, !body.isEmpty {
            head += "Content-Length: \(body.count)\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        if let body = request.httpBody, !body.isEmpty { data.append(body) }
        return data
    }

    static func parseHead(_ data: Data) throws -> (status: Int, headers: [String: String]) {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { throw URLError(.badServerResponse) }
        let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, let status = Int(parts[1]) else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        return (status, headers)
    }

    static func headerValue(_ headers: [String: String], _ name: String) -> String? {
        headers.first { $0.key.lowercased() == name }?.value
    }
}

struct ByteStream {
    let connection: any PublicFetchConnection
    private var buffer = Data()
    private var reachedEOF = false

    mutating func fill() async throws -> Bool {
        if reachedEOF { return false }
        guard let chunk = try await connection.receive(maxBytes: 32 * 1024) else {
            reachedEOF = true
            return false
        }
        buffer.append(chunk)
        return true
    }

    mutating func readHeaderBlock(limit: Int) async throws -> Data {
        let terminator = Data("\r\n\r\n".utf8)
        while true {
            if let range = buffer.range(of: terminator) {
                let head = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return head
            }
            guard buffer.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            guard try await fill() else { throw URLError(.badServerResponse) }
        }
    }

    mutating func readLine() async throws -> Data {
        let terminator = Data("\r\n".utf8)
        while true {
            if let range = buffer.range(of: terminator) {
                let line = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return line
            }
            guard try await fill() else { throw URLError(.badServerResponse) }
        }
    }

    mutating func readExactly(_ count: Int) async throws -> Data {
        while buffer.count < count {
            guard try await fill() else { break }
        }
        guard buffer.count >= count else { throw URLError(.networkConnectionLost) }
        let out = Data(buffer.prefix(count))
        buffer.removeFirst(count)
        return out
    }

    mutating func readToEOF(limit: Int) async throws -> Data {
        while try await fill() {
            guard buffer.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        }
        let out = buffer
        buffer.removeAll()
        return out
    }

    mutating func readChunked(limit: Int) async throws -> Data {
        var body = Data()
        while true {
            let line = try await readLine()
            let sizeText = String(decoding: line, as: UTF8.self).split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else {
                throw URLError(.badServerResponse)
            }
            if size == 0 {
                _ = try? await readLine()
                return body
            }
            let chunk = try await readExactly(size)
            guard body.count + chunk.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            body.append(chunk)
            _ = try await readLine()
        }
    }
}

/// System proxy detection. A configured proxy owns destination resolution, so those requests keep
/// the system transport instead of a pinned socket.
enum SystemProxy {
    static func applies(to url: URL) -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        let schemeEnabled = (settings[scheme == "https" ? "HTTPSEnable" : "HTTPEnable"] as? Bool) == true
        let schemeProxy = settings[scheme == "https" ? "HTTPSProxy" : "HTTPProxy"] as? String
        let socks = (settings["SOCKSEnable"] as? Bool) == true
        let pac = (settings["ProxyAutoConfigEnable"] as? Bool) == true
        guard schemeEnabled || socks || pac else { return false }
        if schemeEnabled, (schemeProxy?.isEmpty ?? true), !socks, !pac { return false }
        if let exceptions = settings["ExceptionsList"] as? [String] {
            for entry in exceptions.map({ $0.lowercased() }) where host == entry || host.hasSuffix("." + entry) {
                return false
            }
        }
        if (settings["ExcludeSimpleHostnames"] as? Bool) == true, !host.contains(".") { return false }
        return true
    }
}

/// Sendable bridge so the async exchange reports back to the URLProtocol client.
private final class PublicFetchProtocolSink: @unchecked Sendable {
    private weak var owner: PinnedPublicFetchProtocol?

    init(owner: PinnedPublicFetchProtocol) { self.owner = owner }

    func succeed(_ result: PublicHTTPResult) {
        guard let owner, let client = owner.client else { return }
        client.urlProtocol(owner, didReceive: result.response, cacheStoragePolicy: .notAllowed)
        if !result.body.isEmpty { client.urlProtocol(owner, didLoad: result.body) }
        client.urlProtocolDidFinishLoading(owner)
    }

    func fail(_ error: Error) {
        guard let owner, let client = owner.client else { return }
        client.urlProtocol(owner, didFailWithError: error)
    }
}

/// Pinned transport for stamped public fetches: the socket only ever reaches an approved address.
final class PinnedPublicFetchProtocol: URLProtocol, @unchecked Sendable {
    private let running = NSLock()
    private var runningTask: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let stamp = URLProtocol.property(forKey: PublicFetchStamp.propertyKey, in: request) as? PublicFetchStamp else {
            return false
        }
        return !stamp.honorsSystemProxy || !SystemProxy.applies(to: url)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let stamp = URLProtocol.property(forKey: PublicFetchStamp.propertyKey, in: request) as? PublicFetchStamp else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let outgoing = request
        let sink = PublicFetchProtocolSink(owner: self)
        let started = Task {
            do {
                let result = try await PublicFetchExchange.perform(outgoing, stamp: stamp)
                guard !Task.isCancelled else { return }
                sink.succeed(result)
            } catch is CancellationError {
                sink.fail(URLError(.cancelled))
            } catch {
                sink.fail(error)
            }
        }
        running.lock()
        runningTask = started
        running.unlock()
    }

    override func stopLoading() {
        running.lock()
        let started = runningTask
        runningTask = nil
        running.unlock()
        started?.cancel()
    }
}
