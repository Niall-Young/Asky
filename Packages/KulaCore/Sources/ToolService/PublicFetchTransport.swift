import Foundation
import CFNetwork
import Security
import Darwin

public enum PublicFetchProxyKind: String, Sendable, Equatable {
    case http
    case socks5
}

/// One approved connection destination. The socket is opened to `socketAddress` — never to a
/// hostname — so the address the policy approved is the address the connection uses, while
/// `tlsServerName` keeps the original host as the TLS identity.
public struct PublicFetchRoute: Sendable, Equatable {
    public let socketAddress: ResolvedAddress
    public let socketPort: UInt16
    public let authority: String
    public let tlsServerName: String?
    public let proxy: PublicFetchProxyKind?
    public let proxyTarget: String?
    public let absoluteForm: Bool
    public let targetAddress: ResolvedAddress
    public let targetPort: UInt16

    public init(socketAddress: ResolvedAddress, socketPort: UInt16, authority: String, tlsServerName: String?,
                proxy: PublicFetchProxyKind? = nil, proxyTarget: String? = nil, absoluteForm: Bool = false,
                targetAddress: ResolvedAddress, targetPort: UInt16) {
        self.socketAddress = socketAddress
        self.socketPort = socketPort
        self.authority = authority
        self.tlsServerName = tlsServerName
        self.proxy = proxy
        self.proxyTarget = proxyTarget
        self.absoluteForm = absoluteForm
        self.targetAddress = targetAddress
        self.targetPort = targetPort
    }

    static func target(_ url: URL) throws -> (host: String, port: UInt16, authority: String, tls: Bool) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else { throw URLError(.badURL) }
        let defaultPort: UInt16 = scheme == "https" ? 443 : 80
        let port = url.port.flatMap { UInt16(exactly: $0) } ?? defaultPort
        let authority = port == defaultPort ? host : "\(host):\(port)"
        return (host, port, authority, scheme == "https")
    }

    public static func direct(url: URL, address: ResolvedAddress) throws -> PublicFetchRoute {
        let target = try target(url)
        return PublicFetchRoute(socketAddress: address, socketPort: target.port, authority: target.authority,
                                tlsServerName: target.tls ? target.host : nil,
                                targetAddress: address, targetPort: target.port)
    }

    public static func proxied(url: URL, target targetAddress: ResolvedAddress, proxyAddress: ResolvedAddress,
                               proxyPort: UInt16, kind: PublicFetchProxyKind) throws -> PublicFetchRoute {
        let target = try target(url)
        let plainThroughHttpProxy = kind == .http && !target.tls
        return PublicFetchRoute(socketAddress: proxyAddress, socketPort: proxyPort, authority: target.authority,
                                tlsServerName: target.tls ? target.host : nil, proxy: kind,
                                proxyTarget: "\(target.host):\(target.port)", absoluteForm: plainThroughHttpProxy,
                                targetAddress: targetAddress, targetPort: target.port)
    }
}

public protocol PublicFetchConnection: Sendable {
    func send(_ data: Data) async throws
    /// Returns nil at end of stream; a read timeout throws instead of blocking forever.
    func receive(maxBytes: Int, timeout: Duration) async throws -> Data?
    /// Start TLS on the established socket, validating the certificate for `serverName`.
    func upgradeTLS(serverName: String, timeout: Duration) async throws
    func close()
}

public protocol PublicFetchConnecting: Sendable {
    func connect(_ route: PublicFetchRoute, timeout: Duration) async throws -> any PublicFetchConnection
}

public struct SystemFetchConnector: PublicFetchConnecting {
    public init() {}

    public func connect(_ route: PublicFetchRoute, timeout: Duration) async throws -> any PublicFetchConnection {
        let connection = try SocketFetchConnection(route: route, timeout: timeout)
        return connection
    }
}

/// Socket connected to an approved address. TLS uses the system trust evaluation with the original
/// host as peer domain name, so certificate validation stays the platform default.
final class SocketFetchConnection: PublicFetchConnection, @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "asky.public-fetch.socket")
    private var ssl: SSLContext?
    private var closed = false

    init(route: PublicFetchRoute, timeout: Duration) throws {
        let family = route.socketAddress.family == .ipv4 ? AF_INET : AF_INET6
        let descriptor = socket(family, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw URLError(.cannotConnectToHost) }
        fd = descriptor
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var sendTimeout = Self.timeval(timeout)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        var receiveTimeout = Self.timeval(timeout)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))

        let connected: Int32
        switch route.socketAddress.family {
        case .ipv4:
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = route.socketPort.bigEndian
            withUnsafeMutableBytes(of: &address.sin_addr.s_addr) { $0.copyBytes(from: route.socketAddress.bytes) }
            connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        case .ipv6:
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = route.socketPort.bigEndian
            withUnsafeMutableBytes(of: &address.sin6_addr) { $0.copyBytes(from: route.socketAddress.bytes) }
            connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        guard connected == 0 else {
            Darwin.close(descriptor)
            throw URLError(errno == ETIMEDOUT ? .timedOut : .cannotConnectToHost)
        }
    }

    private static func timeval(_ duration: Duration) -> Darwin.timeval {
        let components = duration.components
        let microseconds = min(components.attoseconds / 1_000_000_000_000_000, 999_999)
        return Darwin.timeval(tv_sec: Int(components.seconds), tv_usec: Int32(microseconds))
    }

    private func perform<T>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try body()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func applyTimeout(_ duration: Duration) {
        var value = Self.timeval(duration)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    func upgradeTLS(serverName: String, timeout: Duration) async throws {
        try await perform {
            guard let context = SSLCreateContext(kCFAllocatorDefault, .clientSide, .streamType) else {
                throw URLError(.secureConnectionFailed)
            }
            self.applyTimeout(timeout)
            SSLSetPeerDomainName(context, serverName, serverName.utf8.count)
            SSLSetIOFuncs(context, askySocketRead, askySocketWrite)
            SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque())
            var status = SSLHandshake(context)
            while status == errSSLWouldBlock {
                guard ContinuousClock.now < ContinuousClock.now.advanced(by: timeout) else {
                    throw URLError(.timedOut)
                }
                status = SSLHandshake(context)
            }
            guard status == noErr else { throw URLError(.secureConnectionFailed) }
            self.ssl = context
        }
    }

    func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try await perform {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written: Int
                    if let context = self.ssl {
                        var processed = 0
                        let status = SSLWrite(context, base.advanced(by: offset), raw.count - offset, &processed)
                        guard status == noErr, processed > 0 else { throw URLError(.cannotWriteToFile) }
                        written = processed
                    } else {
                        written = Darwin.write(self.fd, base.advanced(by: offset), raw.count - offset)
                    }
                    guard written > 0 else { throw URLError(.cannotWriteToFile) }
                    offset += written
                }
            }
        }
    }

    func receive(maxBytes: Int, timeout: Duration) async throws -> Data? {
        try await perform {
            let limit = max(1, maxBytes)
            var buffer = [UInt8](repeating: 0, count: limit)
            let count: Int = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                if let context = self.ssl {
                    var processed = 0
                    let status = SSLRead(context, base, limit, &processed)
                    if status == noErr || status == errSSLClosedGraceful { return processed }
                    return status == errSSLWouldBlock ? -2 : -1
                }
                self.applyTimeout(timeout)
                return Darwin.read(self.fd, base, limit)
            }
            if count > 0 { return Data(buffer.prefix(count)) }
            if count == 0 { return nil }
            if count == -2 || errno == EAGAIN || errno == EWOULDBLOCK { throw URLError(.timedOut) }
            throw URLError(.networkConnectionLost)
        }
    }

    func close() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            if let context = self.ssl {
                SSLClose(context)
                self.ssl = nil
            }
            Darwin.close(self.fd)
        }
    }

    fileprivate func rawRead(_ buffer: UnsafeMutableRawPointer, _ length: Int) -> Int {
        Darwin.read(fd, buffer, length)
    }

    fileprivate func rawWrite(_ buffer: UnsafeRawPointer, _ length: Int) -> Int {
        Darwin.write(fd, buffer, length)
    }
}

private func askySocketRead(_ connection: SSLConnectionRef, _ data: UnsafeMutableRawPointer,
                            _ dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    let socket = Unmanaged<SocketFetchConnection>.fromOpaque(connection).takeUnretainedValue()
    let wanted = dataLength.pointee
    let count = socket.rawRead(data, wanted)
    if count > 0 { dataLength.pointee = count; return noErr }
    dataLength.pointee = 0
    if count == 0 { return errSSLClosedGraceful }
    return (errno == EAGAIN || errno == EWOULDBLOCK) ? errSSLWouldBlock : errSecIO
}

private func askySocketWrite(_ connection: SSLConnectionRef, _ data: UnsafeRawPointer,
                             _ dataLength: UnsafeMutablePointer<Int>) -> OSStatus {
    let socket = Unmanaged<SocketFetchConnection>.fromOpaque(connection).takeUnretainedValue()
    let wanted = dataLength.pointee
    let count = socket.rawWrite(data, wanted)
    if count > 0 { dataLength.pointee = count; return noErr }
    dataLength.pointee = 0
    return (errno == EAGAIN || errno == EWOULDBLOCK) ? errSSLWouldBlock : errSecIO
}

/// Per-request transport contract carried on the URLRequest so a URLProtocol instance can reach the
/// policy, the connector and the size/time limits of the caller.
public struct PublicFetchStamp: Sendable {
    public static let propertyKey = "AskyPublicFetchStamp"

    public let policy: PublicFetchPolicy
    public let connector: any PublicFetchConnecting
    public let proxyResolver: any PublicFetchProxyResolving
    public let maxBodyBytes: Int
    public let timeout: Duration
    public let maxRedirects: Int

    public init(policy: PublicFetchPolicy = .shared,
                connector: any PublicFetchConnecting = SystemFetchConnector(),
                proxyResolver: any PublicFetchProxyResolving = SystemProxyResolver(),
                maxBodyBytes: Int = 12 * 1024 * 1024,
                timeout: Duration = .seconds(20),
                maxRedirects: Int = 5) {
        self.policy = policy
        self.connector = connector
        self.proxyResolver = proxyResolver
        self.maxBodyBytes = maxBodyBytes
        self.timeout = timeout
        self.maxRedirects = maxRedirects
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
    /// The body stopped at the caller's budget; a truncated read is still a usable response.
    let truncated: Bool
}

public struct PublicFetchProxyEndpoint: Sendable, Equatable {
    public let kind: PublicFetchProxyKind
    public let addresses: [ResolvedAddress]
    public let port: UInt16

    public init(kind: PublicFetchProxyKind, addresses: [ResolvedAddress], port: UInt16) {
        self.kind = kind
        self.addresses = addresses
        self.port = port
    }
}

public enum PublicFetchProxyRoute: Sendable, Equatable {
    case direct
    case proxy(PublicFetchProxyEndpoint)
    /// A proxy mode the pinned transport cannot honour; it fails closed instead of resolving by name.
    case unsupported(String)
}

public protocol PublicFetchProxyResolving: Sendable {
    func route(for url: URL) -> PublicFetchProxyRoute
}

/// Reads the user's proxy configuration without changing it, and pins the proxy's own addresses.
public struct SystemProxyResolver: PublicFetchProxyResolving {
    public init() {}

    public func route(for url: URL) -> PublicFetchProxyRoute {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return .direct }
        if let exceptions = settings["ExceptionsList"] as? [String] {
            for entry in exceptions.map({ $0.lowercased() }) where host == entry || host.hasSuffix("." + entry) {
                return .direct
            }
        }
        if (settings["ExcludeSimpleHostnames"] as? Bool) == true, !host.contains(".") { return .direct }
        if (settings["ProxyAutoConfigEnable"] as? Bool) == true {
            return .unsupported("PAC 代理需要脚本求值，固定地址传输不支持")
        }
        let key = scheme == "https" ? "HTTPS" : "HTTP"
        var candidate: (PublicFetchProxyKind, String, UInt16)?
        if (settings["\(key)Enable"] as? Bool) == true,
           let proxyHost = settings["\(key)Proxy"] as? String, !proxyHost.isEmpty {
            let port = (settings["\(key)Port"] as? Int).flatMap { UInt16(exactly: $0) } ?? (scheme == "https" ? 443 : 80)
            candidate = (.http, proxyHost.lowercased(), port)
        } else if (settings["SOCKSEnable"] as? Bool) == true,
                  let proxyHost = settings["SOCKSProxy"] as? String, !proxyHost.isEmpty {
            let port = (settings["SOCKSPort"] as? Int).flatMap { UInt16(exactly: $0) } ?? 1080
            candidate = (.socks5, proxyHost.lowercased(), port)
        }
        guard let (kind, proxyHost, port) = candidate else { return .direct }
        let addresses = SystemHostResolver().addresses(for: proxyHost)
        guard !addresses.isEmpty else { return .unsupported("无法解析代理主机 \(proxyHost)") }
        return .proxy(PublicFetchProxyEndpoint(kind: kind, addresses: addresses, port: port))
    }
}

/// Bounded incremental chunked decoder: it never holds more than the bytes it was handed plus
/// one incomplete chunk, and it never waits on a declared size it cannot yet satisfy.
struct ChunkedDecoder {
    private var buffer = Data()
    private var finished = false

    mutating func consume(_ data: Data) -> Data {
        guard !finished else { return Data() }
        buffer.append(data)
        let terminator = Data("\r\n".utf8)
        var out = Data()
        while true {
            let base = buffer.startIndex
            guard let lineEnd = buffer.range(of: terminator) else { return out }
            let sizeLine = buffer.subdata(in: base..<lineEnd.lowerBound)
            let text = String(decoding: sizeLine, as: UTF8.self).split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(text.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                out.append(buffer)
                buffer.removeAll()
                return out
            }
            if size == 0 {
                finished = true
                buffer.removeAll()
                return out
            }
            let start = lineEnd.upperBound
            guard let end = buffer.index(start, offsetBy: size, limitedBy: buffer.endIndex),
                  buffer.distance(from: end, to: buffer.endIndex) >= 2 else { return out }
            out.append(buffer.subdata(in: start..<end))
            buffer.removeSubrange(base..<buffer.index(end, offsetBy: 2))
        }
    }
}

enum PublicFetchExchange {
    private static let headerLimit = 64 * 1024
    private static let tunnelHeaderLimit = 16 * 1024
    private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

    /// Runs one stamped request. Every hop — the first request and each redirect — resolves through
    /// the policy, tries each approved address, and stops at the caller's body budget.
    static func perform(_ request: URLRequest, stamp: PublicFetchStamp,
                        onResponse: @Sendable (HTTPURLResponse) async -> Void = { _ in },
                        onBody: @Sendable (Data) async -> Void = { _ in }) async throws -> PublicHTTPResult {
        var current = request
        var hops = 0
        while true {
            let result = try await hop(current, stamp: stamp, redirectsRemaining: stamp.maxRedirects - hops,
                                       onResponse: onResponse, onBody: onBody)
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

    private static func hop(_ request: URLRequest, stamp: PublicFetchStamp, redirectsRemaining: Int,
                            onResponse: @Sendable (HTTPURLResponse) async -> Void,
                            onBody: @Sendable (Data) async -> Void) async throws -> PublicHTTPResult {
        guard let url = request.url else { throw URLError(.badURL) }
        let decision = stamp.policy.decision(for: url)
        guard decision.isAllowed, !decision.addresses.isEmpty else {
            throw URLError(decision.denial == .unresolvedHost ? .cannotFindHost : .unsupportedURL)
        }
        let deadline = ContinuousClock.now.advanced(by: stamp.timeout)
        var routes: [PublicFetchRoute] = []
        switch stamp.proxyResolver.route(for: url) {
        case .direct:
            routes = decision.addresses.compactMap { try? PublicFetchRoute.direct(url: url, address: $0) }
        case .unsupported(let reason):
            throw URLError(.unsupportedURL, userInfo: [NSLocalizedDescriptionKey: reason])
        case .proxy(let endpoint):
            // The proxy is the user's own configured destination: its addresses are pinned but not
            // subject to the public-address gate, and the approved target address is still what the
            // proxy is asked to reach.
            guard !endpoint.addresses.isEmpty else { throw URLError(.cannotFindHost) }
            routes = decision.addresses.flatMap { target in
                endpoint.addresses.compactMap { proxyAddress in
                    try? PublicFetchRoute.proxied(url: url, target: target, proxyAddress: proxyAddress,
                                                  proxyPort: endpoint.port, kind: endpoint.kind)
                }
            }
        }
        guard !routes.isEmpty else { throw URLError(.cannotFindHost) }

        var lastError: Error = URLError(.cannotConnectToHost)
        for route in routes {
            if Task.isCancelled { throw CancellationError() }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { throw URLError(.timedOut) }
            do {
                let connection = try await stamp.connector.connect(route, timeout: remaining)
                do {
                    let result = try await withTaskCancellationHandler {
                        try await exchange(request, url: url, route: route, connection: connection, stamp: stamp,
                                           deadline: deadline, redirectsRemaining: redirectsRemaining,
                                           onResponse: onResponse, onBody: onBody)
                    } onCancel: {
                        connection.close()
                    }
                    connection.close()
                    return result
                } catch {
                    connection.close()
                    throw error
                }
            } catch {
                if error is CancellationError { throw error }
                lastError = error
                continue
            }
        }
        throw lastError
    }

    private static func exchange(_ request: URLRequest, url: URL, route: PublicFetchRoute,
                                 connection: any PublicFetchConnection, stamp: PublicFetchStamp,
                                 deadline: ContinuousClock.Instant, redirectsRemaining: Int,
                                 onResponse: @Sendable (HTTPURLResponse) async -> Void,
                                 onBody: @Sendable (Data) async -> Void) async throws -> PublicHTTPResult {
        try await establish(route: route, connection: connection, deadline: deadline)
        try await connection.send(requestHead(request, url: url, route: route))

        let message = CFHTTPMessageCreateEmpty(kCFAllocatorDefault, false).takeRetainedValue()
        var appended = 0
        var rawDelivered = 0
        var delivered = 0
        var decoder = ChunkedDecoder()
        var isChunked = false
        var body = Data()
        var response: HTTPURLResponse?
        var suppressed = false
        var truncated = false

        while true {
            if Task.isCancelled { throw CancellationError() }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { throw URLError(.timedOut) }
            guard let chunk = try await connection.receive(maxBytes: 32 * 1024, timeout: remaining) else { break }
            guard !chunk.isEmpty else { continue }

            // Bound every append by the quota that is still left, so nothing buffers past the budget.
            let allowance = response == nil ? headerLimit - appended : stamp.maxBodyBytes - delivered + 4096
            let take = min(chunk.count, max(0, allowance))
            if take > 0 {
                chunk.withUnsafeBytes { raw in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    _ = CFHTTPMessageAppendBytes(message, base, take)
                }
                appended += take
            }

            if response == nil, CFHTTPMessageIsHeaderComplete(message) {
                let status = CFHTTPMessageGetResponseStatusCode(message)
                let fields = (CFHTTPMessageCopyAllHeaderFields(message)?.takeRetainedValue() as? [String: String]) ?? [:]
                guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: fields) else { throw URLError(.badServerResponse) }
                response = http
                isChunked = http.value(forHTTPHeaderField: "Transfer-Encoding")?.lowercased().contains("chunked") == true
                if redirectsRemaining > 0, redirectStatuses.contains(status),
                   let location = http.value(forHTTPHeaderField: "Location"), !location.isEmpty {
                    // Only the target matters for a hop we are about to follow.
                    suppressed = true
                } else {
                    await onResponse(http)
                }
            }

            if suppressed { break }
            if response != nil, try await deliver(message, rawDelivered: &rawDelivered, decoder: &decoder,
                                                  isChunked: isChunked, into: &body, delivered: &delivered,
                                                  budget: stamp.maxBodyBytes, onBody: onBody) {
                truncated = true
                break
            }
            if delivered >= stamp.maxBodyBytes || take < chunk.count {
                truncated = true
                break
            }
        }

        if response != nil, !suppressed, !truncated {
            _ = try await deliver(message, rawDelivered: &rawDelivered, decoder: &decoder,
                                  isChunked: isChunked, into: &body, delivered: &delivered,
                                  budget: stamp.maxBodyBytes, onBody: onBody)
        }
        guard let response else { throw URLError(.badServerResponse) }
        return PublicHTTPResult(response: response, body: body, truncated: truncated)
    }

    /// Streams newly decoded body bytes, never exceeding the budget. Returns true when it truncated.
    private static func deliver(_ message: CFHTTPMessage, rawDelivered: inout Int, decoder: inout ChunkedDecoder,
                                isChunked: Bool, into body: inout Data, delivered: inout Int,
                                budget: Int, onBody: @Sendable (Data) async -> Void) async throws -> Bool {
        guard let current = CFHTTPMessageCopyBody(message)?.takeRetainedValue() as Data?,
              current.count > rawDelivered else { return false }
        let raw = current.subdata(in: rawDelivered..<current.count)
        rawDelivered = current.count
        let decoded = isChunked ? decoder.consume(raw) : raw
        guard !decoded.isEmpty else { return false }
        let room = max(0, budget - delivered)
        let allowed = Data(decoded.prefix(room))
        delivered += allowed.count
        body.append(allowed)
        if !allowed.isEmpty { await onBody(allowed) }
        return allowed.count < decoded.count
    }

    private static func establish(route: PublicFetchRoute, connection: any PublicFetchConnection,
                                  deadline: ContinuousClock.Instant) async throws {
        switch route.proxy {
        case .none:
            if let serverName = route.tlsServerName {
                try await connection.upgradeTLS(serverName: serverName, timeout: remaining(deadline))
            }
        case .socks5:
            try await socksHandshake(route: route, connection: connection, deadline: deadline)
            if let serverName = route.tlsServerName {
                try await connection.upgradeTLS(serverName: serverName, timeout: remaining(deadline))
            }
        case .http:
            guard let serverName = route.tlsServerName, let target = route.proxyTarget else { return }
            try await connection.send(Data("CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n".utf8))
            let message = CFHTTPMessageCreateEmpty(kCFAllocatorDefault, false).takeRetainedValue()
            var appended = 0
            while !CFHTTPMessageIsHeaderComplete(message) {
                guard let chunk = try await connection.receive(maxBytes: 8 * 1024, timeout: remaining(deadline)) else {
                    throw URLError(.badServerResponse)
                }
                guard !chunk.isEmpty else { continue }
                appended += chunk.count
                guard appended <= tunnelHeaderLimit else { throw URLError(.badServerResponse) }
                chunk.withUnsafeBytes { raw in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    _ = CFHTTPMessageAppendBytes(message, base, chunk.count)
                }
            }
            guard (200..<300).contains(CFHTTPMessageGetResponseStatusCode(message)) else {
                throw URLError(.badServerResponse)
            }
            try await connection.upgradeTLS(serverName: serverName, timeout: remaining(deadline))
        }
    }

    private static func socksHandshake(route: PublicFetchRoute, connection: any PublicFetchConnection,
                                       deadline: ContinuousClock.Instant) async throws {
        try await connection.send(Data([0x05, 0x01, 0x00]))
        let greeting = try await readExactly(2, connection: connection, deadline: deadline)
        guard greeting.count == 2, greeting[0] == 0x05, greeting[1] == 0x00 else { throw URLError(.badServerResponse) }

        var request = Data([0x05, 0x01, 0x00])
        switch route.targetAddress.family {
        case .ipv4:
            request.append(0x01)
            request.append(contentsOf: route.targetAddress.bytes)
        case .ipv6:
            request.append(0x04)
            request.append(contentsOf: route.targetAddress.bytes)
        }
        request.append(UInt8((route.targetPort >> 8) & 0xff))
        request.append(UInt8(route.targetPort & 0xff))
        try await connection.send(request)

        let head = try await readExactly(4, connection: connection, deadline: deadline)
        guard head.count == 4, head[0] == 0x05, head[1] == 0x00 else { throw URLError(.badServerResponse) }
        switch head[3] {
        case 0x01: _ = try await readExactly(6, connection: connection, deadline: deadline)
        case 0x04: _ = try await readExactly(18, connection: connection, deadline: deadline)
        case 0x03:
            let length = try await readExactly(1, connection: connection, deadline: deadline)
            _ = try await readExactly(Int(length[0]) + 2, connection: connection, deadline: deadline)
        default: throw URLError(.badServerResponse)
        }
    }

    /// Bounded read: never buffers more than the requested count.
    private static func readExactly(_ count: Int, connection: any PublicFetchConnection,
                                    deadline: ContinuousClock.Instant) async throws -> Data {
        var buffer = Data()
        while buffer.count < count {
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { throw URLError(.timedOut) }
            guard let chunk = try await connection.receive(maxBytes: count - buffer.count, timeout: remaining) else {
                throw URLError(.badServerResponse)
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private static func remaining(_ deadline: ContinuousClock.Instant) -> Duration {
        max(.zero, deadline - ContinuousClock.now)
    }

    static func requestHead(_ request: URLRequest, url: URL, route: PublicFetchRoute) -> Data {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var target = components?.percentEncodedPath.isEmpty == false ? components!.percentEncodedPath : "/"
        if let query = components?.percentEncodedQuery, !query.isEmpty { target += "?" + query }
        if route.absoluteForm {
            target = (url.scheme?.lowercased() ?? "http") + "://" + route.authority + target
        }
        var head = "\(request.httpMethod ?? "GET") \(target) HTTP/1.1\r\n"
        head += "Host: \(route.authority)\r\n"
        // Identity encoding keeps the streamed response readable without a decompressor.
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
}

/// Sendable bridge so the async exchange reports back to the URLProtocol client.
private final class PublicFetchProtocolSink: @unchecked Sendable {
    private weak var owner: PinnedPublicFetchProtocol?

    init(owner: PinnedPublicFetchProtocol) { self.owner = owner }

    func headers(_ response: HTTPURLResponse) {
        guard let owner, let client = owner.client else { return }
        client.urlProtocol(owner, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func body(_ chunk: Data) {
        guard let owner, let client = owner.client else { return }
        client.urlProtocol(owner, didLoad: chunk)
    }

    func finish() {
        guard let owner, let client = owner.client else { return }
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
              URLProtocol.property(forKey: PublicFetchStamp.propertyKey, in: request) as? PublicFetchStamp != nil else {
            return false
        }
        return true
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
                _ = try await PublicFetchExchange.perform(outgoing, stamp: stamp,
                                                         onResponse: { sink.headers($0) },
                                                         onBody: { sink.body($0) })
                guard !Task.isCancelled else { return }
                sink.finish()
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
