import Foundation
import CFNetwork
import CurlShim

// MARK: - System proxy configuration (read only, never modified)

public enum PublicFetchProxyKind: String, Sendable, Equatable {
    case http
    case socks5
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
    /// Explicit settings for tests; `nil` reads the live system configuration.
    private let injected: ProxySettingsBox?

    public init() { injected = nil }

    /// Decides against an explicit settings dictionary instead of the live system configuration.
    public init(settings: [String: Any]) { injected = ProxySettingsBox(settings) }

    /// Bounds how long one PAC evaluation may hold the caller.
    private static let pacTimeout = Duration.seconds(2)

    private enum Outcome {
        case direct
        case proxy(PublicFetchProxyEndpoint)
        case unresolved(String)
        case notApplicable
    }

    public func route(for url: URL) -> PublicFetchProxyRoute {
        let settings: [String: Any]
        if let injected {
            settings = injected.settings
        } else if let live = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            settings = live
        } else {
            return .direct
        }
        // CFNetwork's own per-URL decision keeps the exception list, the per-scheme proxies and the
        // PAC/WPAD entries exactly as the system applies them; nothing here re-implements that logic.
        // The Copy APIs hand back an unmanaged array: it must be retained before it can be bridged.
        let decided = CFNetworkCopyProxiesForURL(url as CFURL, settings as CFDictionary).takeRetainedValue()
        guard let entries = decided as? [[String: Any]] else { return .direct }
        for entry in entries {
            switch Self.outcome(for: entry, target: url, depth: 0) {
            case .direct: return .direct
            case .proxy(let endpoint): return .proxy(endpoint)
            case .unresolved(let reason): return .unsupported(reason)
            case .notApplicable: continue
            }
        }
        // Auto-discovery resolves a name this transport cannot pin: never mistake it for a direct route.
        if (settings[kCFNetworkProxiesProxyAutoDiscoveryEnable as String] as? Bool) == true {
            return .unsupported("WPAD 自动发现无法固定代理地址")
        }
        return .direct
    }

    private static func outcome(for entry: [String: Any], target: URL, depth: Int) -> Outcome {
        guard let type = entry[kCFProxyTypeKey as String] as? String else { return .notApplicable }
        if type == (kCFProxyTypeNone as String) { return .direct }
        if type == (kCFProxyTypeHTTP as String) || type == (kCFProxyTypeHTTPS as String) {
            return endpoint(kind: .http, entry: entry)
        }
        if type == (kCFProxyTypeSOCKS as String) { return endpoint(kind: .socks5, entry: entry) }
        if type == (kCFProxyTypeAutoConfigurationURL as String) || type == (kCFProxyTypeAutoConfigurationJavaScript as String) {
            guard depth < 2 else { return .unresolved("PAC 代理嵌套过深") }
            guard let resolved = autoConfiguration(for: entry, target: target) else {
                return .unresolved("PAC 脚本无法求值")
            }
            for inner in resolved {
                let inner = Self.outcome(for: inner, target: target, depth: depth + 1)
                if case .notApplicable = inner { continue }
                return inner
            }
            return .unresolved("PAC 脚本没有给出可用代理")
        }
        return .notApplicable
    }

    private static func endpoint(kind: PublicFetchProxyKind, entry: [String: Any]) -> Outcome {
        guard let host = entry[kCFProxyHostNameKey as String] as? String, !host.isEmpty else {
            return .unresolved("代理缺少主机")
        }
        guard let port = (entry[kCFProxyPortNumberKey as String] as? Int).flatMap({ UInt16(exactly: $0) }) else {
            return .unresolved("代理端口无效")
        }
        let addresses = SystemHostResolver().addresses(for: host.lowercased())
        guard !addresses.isEmpty else { return .unresolved("无法解析代理主机 \(host)") }
        return .proxy(PublicFetchProxyEndpoint(kind: kind, addresses: addresses, port: port))
    }

    /// Evaluates a PAC entry for this exact URL, the way the system would.
    private static func autoConfiguration(for entry: [String: Any], target: URL) -> [[String: Any]]? {
        if let script = entry[kCFProxyAutoConfigurationJavaScriptKey as String] as? String, !script.isEmpty {
            var error: Unmanaged<CFError>?
            guard let list = CFNetworkCopyProxiesForAutoConfigurationScript(script as CFString, target as CFURL, &error) else {
                return nil
            }
            return list.takeRetainedValue() as? [[String: Any]]
        }
        let pacURL: URL?
        if let value = entry[kCFProxyAutoConfigurationURLKey as String] as? URL {
            pacURL = value
        } else if let text = entry[kCFProxyAutoConfigurationURLKey as String] as? String {
            pacURL = URL(string: text)
        } else {
            pacURL = nil
        }
        guard let pacURL else { return nil }
        return execute(pacURL: pacURL, target: target)
    }

    private static func execute(pacURL: URL, target: URL) -> [[String: Any]]? {
        let box = PACResultBox()
        var context = CFStreamClientContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                return UnsafeMutableRawPointer(Unmanaged<PACResultBox>.fromOpaque(ptr).retain().toOpaque())
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<PACResultBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )
        let callback: CFProxyAutoConfigurationResultCallback = { client, proxyList, _ in
            Unmanaged<PACResultBox>.fromOpaque(client).takeUnretainedValue().store(proxyList as? [[String: Any]])
        }
        let source = CFNetworkExecuteProxyAutoConfigurationURL(pacURL as CFURL, target as CFURL, callback, &context)
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .defaultMode)
        let deadline = ContinuousClock.now.advanced(by: pacTimeout)
        // A PAC evaluation that never answers must not hang the fetch: the wait is bounded.
        while ContinuousClock.now < deadline, !box.isFinished {
            CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
        CFRunLoopRemoveSource(runLoop, source, .defaultMode)
        CFRunLoopSourceInvalidate(source)
        return box.isFinished ? box.list : nil
    }
}

/// Holds an explicit proxy settings dictionary for tests.
private final class ProxySettingsBox: @unchecked Sendable {
    let settings: [String: Any]

    init(_ settings: [String: Any]) { self.settings = settings }
}

/// Carries a PAC result across the CFNetwork callback.
private final class PACResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String: Any]]?
    private var finished = false

    func store(_ list: [[String: Any]]?) {
        lock.withLock {
            stored = list
            finished = true
        }
    }

    var list: [[String: Any]]? { lock.withLock { stored } }
    var isFinished: Bool { lock.withLock { finished } }
}

// MARK: - One approved hop

/// The proxy address a single attempt dials. The proxy is the user's own configured destination, so
/// its addresses are pinned but not judged by the public-address gate.
public struct PublicFetchProxyHop: Sendable, Equatable {
    public let kind: PublicFetchProxyKind
    public let address: ResolvedAddress
    public let port: UInt16

    public init(kind: PublicFetchProxyKind, address: ResolvedAddress, port: UInt16) {
        self.kind = kind
        self.address = address
        self.port = port
    }
}

/// Everything the system HTTP client needs for one hop, already approved by the policy. The URL keeps
/// the original host — that is the TLS identity and the Host header — while `address` is the only
/// destination the connection, the proxy tunnel and the SOCKS handshake may reach.
public struct PublicFetchAttempt: Sendable, Equatable {
    public let url: URL
    public let method: String
    fileprivate var oauthBasic: String?
    public let headers: [String: String]
    public let body: Data?
    public let address: ResolvedAddress
    public let proxy: PublicFetchProxyHop?
    public let maxBodyBytes: Int
    public let timeout: Duration
    /// When true, advertises `gzip, deflate` and lets libcurl transparently decompress the stream
    /// while `maxBodyBytes` continues to bound the decompressed payload.
    public let acceptsCompression: Bool
    /// Test-only trust anchor; `nil` keeps the system trust store.
    public let caBundlePath: String?

    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                address: ResolvedAddress, proxy: PublicFetchProxyHop? = nil, maxBodyBytes: Int,
                timeout: Duration, acceptsCompression: Bool = false, caBundlePath: String? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.address = address
        self.proxy = proxy
        self.maxBodyBytes = maxBodyBytes
        self.timeout = timeout
        self.acceptsCompression = acceptsCompression
        self.caBundlePath = caBundlePath
    }
}

public struct PublicHTTPResult: Sendable {
    public let response: HTTPURLResponse
    public let body: Data
    /// The body stopped at the caller's budget; a truncated read is still a usable response.
    public let truncated: Bool

    public init(response: HTTPURLResponse, body: Data, truncated: Bool) {
        self.response = response
        self.body = body
        self.truncated = truncated
    }
}

/// One hop against the system HTTP client. `streamsBody` lets the caller suppress a body it is about
/// to discard, such as the response of a redirect hop it will follow itself.
public protocol PublicFetchTransferring: Sendable {
    func perform(_ attempt: PublicFetchAttempt,
                 onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
                 streamsBody: @escaping @Sendable (HTTPURLResponse) -> Bool,
                 onBody: @escaping @Sendable (Data) -> Void) async throws -> PublicHTTPResult
}

/// libcurl-backed transfer: the mature system client does the protocol work, and this type only
/// binds it to an approved address, the user's proxy route and the caller's limits.
public struct SystemFetchTransfer: PublicFetchTransferring {
    /// Test seam: observes the option names and values handed to libcurl. Unused in production.
    private let optionObserver: (@Sendable (String, String) -> Void)?

    public init() { optionObserver = nil }

    public init(optionObserver: @escaping @Sendable (String, String) -> Void) {
        self.optionObserver = optionObserver
    }

    public func perform(_ attempt: PublicFetchAttempt,
                        onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
                        streamsBody: @escaping @Sendable (HTTPURLResponse) -> Bool,
                        onBody: @escaping @Sendable (Data) -> Void) async throws -> PublicHTTPResult {
        let run = CurlRun(attempt: attempt, onResponse: onResponse, streamsBody: streamsBody,
                          onBody: onBody, optionObserver: optionObserver)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PublicHTTPResult, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try run.execute() })
                }
            }
        } onCancel: {
            run.cancel()
        }
    }
}

// MARK: - libcurl driver

private final class CurlRun: @unchecked Sendable {
    private let attempt: PublicFetchAttempt
    private let onResponse: @Sendable (HTTPURLResponse) -> Void
    private let streamsBody: @Sendable (HTTPURLResponse) -> Bool
    private let onBody: @Sendable (Data) -> Void
    private let optionObserver: (@Sendable (String, String) -> Void)?
    private let deadline: ContinuousClock.Instant
    private let lock = NSLock()
    private var cancelled = false
    private var statusLine: String?
    private var headerLines: [String] = []
    private var response: HTTPURLResponse?
    private var streaming = true
    private var suppressed = false
    private var delivered = 0
    private var truncated = false
    private var body = Data()

    init(attempt: PublicFetchAttempt, onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
         streamsBody: @escaping @Sendable (HTTPURLResponse) -> Bool,
         onBody: @escaping @Sendable (Data) -> Void,
         optionObserver: (@Sendable (String, String) -> Void)?) {
        self.attempt = attempt
        self.onResponse = onResponse
        self.streamsBody = streamsBody
        self.onBody = onBody
        self.optionObserver = optionObserver
        deadline = ContinuousClock.now.advanced(by: attempt.timeout)
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    func execute() throws -> PublicHTTPResult {
        if lock.withLock({ cancelled }) { throw CancellationError() }
        asky_curl_global_init()
        guard let handle = asky_curl_new() else { throw URLError(.cannotConnectToHost) }
        defer { asky_curl_free(handle) }
        try configure(handle)
        let outcome = asky_curl_perform(handle)
        let snapshot: (response: HTTPURLResponse?, body: Data, truncated: Bool, suppressed: Bool, cancelled: Bool) = lock.withLock {
            (response, body, truncated, suppressed, cancelled)
        }
        // A budget stop, or a stop on a hop the caller follows itself, aborts the transfer on purpose:
        // both are usable results, not failures (over HTTP/2 curl may also report a stream error).
        let endedEarly = snapshot.truncated || snapshot.suppressed
        if outcome == ASKY_CURL_OK || (endedEarly && !snapshot.cancelled && snapshot.response != nil) {
            guard let response = snapshot.response else { throw URLError(.badServerResponse) }
            return PublicHTTPResult(response: response, body: snapshot.body, truncated: snapshot.truncated)
        }
        throw Self.failure(outcome, cancelled: snapshot.cancelled, expired: ContinuousClock.now >= deadline)
    }

    private func configure(_ handle: OpaquePointer) throws {
        let target = try PublicFetchTarget(url: attempt.url)
        var url = attempt.url.absoluteString
        var extraHeaders: [String] = []
        if let basic = attempt.oauthBasic, target.isTLS {
            extraHeaders.append("Authorization: \(basic)")
        }
        // Plain HTTP through an HTTP proxy uses absolute form; sending the approved address there
        // keeps the proxy from resolving the domain a second time.
        let plainThroughHttpProxy = attempt.proxy?.kind == .http && !target.isTLS
        if plainThroughHttpProxy {
            url = target.pinnedURLString(address: attempt.address)
            extraHeaders.append("Host: \(target.authority)")
        } else {
            let entry = "\(target.host):\(target.port):\(attempt.address.curlLiteral):\(target.port)"
            try apply(asky_curl_set_connect_to(handle, entry))
        }
        try apply(asky_curl_set_url(handle, url))

        if let proxy = attempt.proxy {
            let scheme = proxy.kind == .http ? "http" : "socks5"
            let proxyURL = "\(scheme)://\(proxy.address.curlLiteral):\(proxy.port)"
            note("PROXY", proxyURL)
            try apply(asky_curl_set_proxy(handle, proxyURL))
            // CURLPROXY_SOCKS5 hands the proxy an address, never a name to resolve.
            try apply(asky_curl_set_proxy_type(handle, proxy.kind == .http ? ASKY_PROXY_HTTP : ASKY_PROXY_SOCKS5))
            // The route came from the system decision, so an inherited no_proxy/NO_PROXY must not skip it.
            note("NOPROXY", "")
            try apply(asky_curl_set_no_proxy(handle, ""))
        } else {
            // An empty proxy keeps curl from picking one up from the environment.
            note("PROXY", "")
            try apply(asky_curl_set_proxy(handle, ""))
        }

        // Redirects are never followed by the client: every hop is re-approved by the policy.
        try apply(asky_curl_set_follow_location(handle, 0))
        // The certificate is validated for the original host, with the system trust store.
        try apply(asky_curl_set_ssl_verify(handle, 1, 2))
        if let caBundlePath = attempt.caBundlePath {
            try apply(asky_curl_set_ca_info(handle, caBundlePath))
        }
        try apply(asky_curl_set_suppress_connect_headers(handle, 1))
        try apply(asky_curl_set_no_signal(handle, 1))
        try apply(asky_curl_set_path_as_is(handle, 1))
        try apply(asky_curl_set_protocols(handle, "http,https"))
        // Identity keeps raw bytes untouched for existing callers; opt-in gzip/deflate lets libcurl
        // decompress transparently while `maxBodyBytes` still bounds the decompressed output.
        let encoding = attempt.acceptsCompression ? "gzip, deflate" : "identity"
        try apply(asky_curl_set_accept_encoding(handle, encoding))

        let milliseconds = Int(max(1, attempt.timeout.components.seconds * 1000
                                  + attempt.timeout.components.attoseconds / 1_000_000_000_000_000))
        try apply(asky_curl_set_timeouts(handle, milliseconds, milliseconds))

        if attempt.method.uppercased() != "GET" {
            try apply(asky_curl_set_custom_request(handle, attempt.method))
        }
        if let body = attempt.body, !body.isEmpty {
            let code = body.withUnsafeBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return asky_curl_set_post_fields(handle, UnsafeMutableRawPointer(mutating: base), body.count)
            }
            try apply(code)
        }

        let blocked: Set<String> = ["host", "connection", "accept-encoding", "content-length",
                                    "transfer-encoding", "cookie", "authorization"]
        var hasUserAgent = false
        for (name, value) in attempt.headers.sorted(by: { $0.key < $1.key })
        where !blocked.contains(name.lowercased()) {
            guard !name.contains("\r"), !name.contains("\n"),
                  !value.contains("\r"), !value.contains("\n") else { continue }
            if name.lowercased() == "user-agent" { hasUserAgent = true }
            extraHeaders.append("\(name): \(value)")
        }
        if !hasUserAgent {
            // No caller agent means no agent header at all, never curl's own.
            try apply(asky_curl_set_user_agent(handle, ""))
        }
        for line in extraHeaders {
            try apply(asky_curl_add_header(handle, line))
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        try apply(asky_curl_set_callbacks(handle, curlWriteCallback, curlHeaderCallback, curlProgressCallback, context))
    }

    private func note(_ name: String, _ value: String) {
        optionObserver?(name, value)
    }

    private func apply(_ code: Int32) throws {
        guard code == 0 else {
            throw URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "系统 HTTP 客户端配置失败（\(code)）"])
        }
    }

    private static func failure(_ outcome: Int32, cancelled: Bool, expired: Bool) -> Error {
        if cancelled { return CancellationError() }
        switch outcome {
        case ASKY_CURL_TIMED_OUT: return URLError(.timedOut)
        case ASKY_CURL_CANNOT_CONNECT: return URLError(.cannotConnectToHost)
        case ASKY_CURL_CANNOT_RESOLVE: return URLError(.cannotFindHost)
        case ASKY_CURL_TLS_FAILED: return URLError(.secureConnectionFailed)
        case ASKY_CURL_ABORTED: return URLError(expired ? .timedOut : .cancelled)
        case ASKY_CURL_WRITE_ERROR: return URLError(.cannotWriteToFile)
        default: return URLError(.badServerResponse)
        }
    }

    // MARK: curl callbacks

    func write(_ pointer: UnsafeMutablePointer<CChar>, count: Int) -> Int {
        let chunk = Data(bytes: pointer, count: count)
        var slice: Data?
        var result = count
        lock.lock()
        if !streaming {
            // The caller follows this hop itself: stop here instead of downloading a body nobody
            // reads, which would burn the byte budget and the overall deadline before the redirect.
            lock.unlock()
            return 0
        }
        let room = attempt.maxBodyBytes - delivered
        if room <= 0 {
            truncated = true
            lock.unlock()
            return 0
        }
        let take = min(count, room)
        let prefix = chunk.prefix(take)
        delivered += take
        body.append(prefix)
        slice = Data(prefix)
        if take < count {
            truncated = true
            result = 0
        }
        lock.unlock()
        if let slice, !slice.isEmpty { onBody(slice) }
        return result
    }

    func header(_ pointer: UnsafeMutablePointer<CChar>, count: Int) -> Int {
        let line = String(decoding: UnsafeRawBufferPointer(start: pointer, count: count), as: UTF8.self)
        if line.hasPrefix("HTTP/") {
            lock.withLock {
                statusLine = line
                headerLines.removeAll()
            }
            return count
        }
        if line == "\r\n" || line == "\n" {
            let parsed: (String?, [String]) = lock.withLock { (statusLine, headerLines) }
            finishHeaders(statusLine: parsed.0, lines: parsed.1)
            // A hop the caller follows itself is complete at its headers: end the transfer here
            // instead of waiting for the next progress or body callback.
            if lock.withLock({ suppressed }) { return 0 }
            return count
        }
        lock.withLock { headerLines.append(line) }
        return count
    }

    private func finishHeaders(statusLine: String?, lines: [String]) {
        guard let statusLine else { return }
        let trimmedStatus = statusLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmedStatus.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let status = Int(parts[1]) else { return }
        // An informational block is not the response the caller asked for.
        if (100..<200).contains(status), status != 101 {
            lock.withLock {
                self.statusLine = nil
                headerLines.removeAll()
            }
            return
        }
        var fields: [String: String] = [:]
        for line in lines {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = String(line[line.startIndex..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if let existing = fields[name] {
                fields[name] = existing + ", " + value
            } else {
                fields[name] = value
            }
        }
        if attempt.acceptsCompression {
            let contentEncodingKey = fields.keys.first { $0.lowercased() == "content-encoding" }
            if let key = contentEncodingKey,
               let raw = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               ["gzip", "x-gzip", "deflate"].contains(raw) {
                fields.removeValue(forKey: key)
                if let lengthKey = fields.keys.first(where: { $0.lowercased() == "content-length" }) {
                    fields.removeValue(forKey: lengthKey)
                }
            }
        }
        guard let response = HTTPURLResponse(url: attempt.url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: fields) else { return }
        let streams = streamsBody(response)
        lock.withLock {
            self.response = response
            streaming = streams
            suppressed = !streams
        }
        onResponse(response)
    }

    func progress() -> Int32 {
        let stop: Bool = lock.withLock { cancelled || suppressed }
        if stop { return 1 }
        return ContinuousClock.now >= deadline ? 1 : 0
    }
}

func curlCallbackByteCount(size: Int, count: Int) -> Int? {
    guard size >= 0, count >= 0 else { return nil }
    let (bytes, overflow) = size.multipliedReportingOverflow(by: count)
    return overflow ? nil : bytes
}

private let curlWriteCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, Int, UnsafeMutableRawPointer?) -> Int = { pointer, size, count, userdata in
    guard let pointer, let userdata, let bytes = curlCallbackByteCount(size: size, count: count) else { return 0 }
    let run = Unmanaged<CurlRun>.fromOpaque(userdata).takeUnretainedValue()
    return run.write(pointer, count: bytes)
}

private let curlHeaderCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, Int, UnsafeMutableRawPointer?) -> Int = { pointer, size, count, userdata in
    guard let pointer, let userdata, let bytes = curlCallbackByteCount(size: size, count: count) else { return 0 }
    let run = Unmanaged<CurlRun>.fromOpaque(userdata).takeUnretainedValue()
    return run.header(pointer, count: bytes)
}

private let curlProgressCallback: @convention(c) (UnsafeMutableRawPointer?, Int, Int, Int, Int) -> Int32 = { userdata, _, _, _, _ in
    guard let userdata else { return 1 }
    let run = Unmanaged<CurlRun>.fromOpaque(userdata).takeUnretainedValue()
    return run.progress()
}

// MARK: - Request shape

struct PublicFetchTarget {
    let url: URL
    let scheme: String
    let host: String
    let port: UInt16
    let isTLS: Bool

    var authority: String { port == (isTLS ? 443 : 80) ? host : "\(host):\(port)" }

    init(url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let raw = url.host?.lowercased(), !raw.isEmpty else { throw URLError(.badURL) }
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // A zone identifier must never reach the connection.
        guard !host.isEmpty, !host.contains("%") else { throw URLError(.badURL) }
        let isTLS = scheme == "https"
        self.url = url
        self.scheme = scheme
        self.host = host
        self.isTLS = isTLS
        port = url.port.flatMap { UInt16(exactly: $0) } ?? (isTLS ? 443 : 80)
    }

    /// Absolute-form request target whose host is the approved address, so a proxy never resolves a name.
    func pinnedURLString(address: ResolvedAddress) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath.isEmpty == false ? components!.percentEncodedPath : "/"
        var text = "\(scheme)://\(address.curlLiteral):\(port)" + path
        if let query = components?.percentEncodedQuery, !query.isEmpty { text += "?" + query }
        return text
    }
}

extension ResolvedAddress {
    /// Textual form curl accepts in URLs and CONNECT_TO entries; IPv6 stays bracketed.
    var curlLiteral: String { family == .ipv6 ? "[\(text)]" : text }
}

// MARK: - Stamp

/// Per-request transport contract carried on the URLRequest so a URLProtocol instance can reach the
/// policy, the transfer and the size/time limits of the caller.
public struct PublicFetchStamp: Sendable {
    public static let propertyKey = "AskyPublicFetchStamp"

    public let policy: PublicFetchPolicy
    public let transfer: any PublicFetchTransferring
    public let proxyResolver: any PublicFetchProxyResolving
    public let maxBodyBytes: Int
    public let timeout: Duration
    public let maxRedirects: Int
    public let acceptsCompression: Bool
    public let caBundlePath: String?

    public init(policy: PublicFetchPolicy = .shared,
                transfer: any PublicFetchTransferring = SystemFetchTransfer(),
                proxyResolver: any PublicFetchProxyResolving = SystemProxyResolver(),
                maxBodyBytes: Int = 12 * 1024 * 1024,
                timeout: Duration = .seconds(20),
                maxRedirects: Int = 5,
                acceptsCompression: Bool = false,
                caBundlePath: String? = nil) {
        self.policy = policy
        self.transfer = transfer
        self.proxyResolver = proxyResolver
        self.maxBodyBytes = maxBodyBytes
        self.timeout = timeout
        self.maxRedirects = maxRedirects
        self.acceptsCompression = acceptsCompression
        self.caBundlePath = caBundlePath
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

// MARK: - Exchange

enum PublicFetchExchange {
    // Only a single pinned HTTPS hop may carry OAuth credentials. Never forward them on redirects.
    static func oauth(_ request: URLRequest, basic: String?) async throws -> PublicHTTPResult {
        let stamp = PublicFetchStamp(maxBodyBytes: 1_048_576, maxRedirects: 0, acceptsCompression: true)
        return try await hop(request, stamp: stamp, deadline: .now.advanced(by: stamp.timeout),
                             redirectsRemaining: 0, oauthBasic: basic, onResponse: { _ in }, onBody: { _ in })
    }

    private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

    /// Runs one stamped request. Every hop — the first request and each redirect — is approved by the
    /// policy immediately before it connects, and the system client never follows a hop on its own.
    static func perform(_ request: URLRequest, stamp: PublicFetchStamp,
                        onResponse: @escaping @Sendable (HTTPURLResponse) -> Void = { _ in },
                        onBody: @escaping @Sendable (Data) -> Void = { _ in }) async throws -> PublicHTTPResult {
        var current = request
        var hops = 0
        // One deadline spans the whole exchange, redirects included.
        let deadline = ContinuousClock.now.advanced(by: stamp.timeout)
        while true {
            let result = try await hop(current, stamp: stamp, deadline: deadline,
                                       redirectsRemaining: stamp.maxRedirects - hops,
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

    private static func hop(_ request: URLRequest, stamp: PublicFetchStamp, deadline: ContinuousClock.Instant,
                            redirectsRemaining: Int, oauthBasic: String? = nil,
                            onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
                            onBody: @escaping @Sendable (Data) -> Void) async throws -> PublicHTTPResult {
        guard let url = request.url else { throw URLError(.badURL) }
        // Resolve once per hop. A second PAC lookup could change the approved route to DIRECT.
        try Task.checkCancellation()
        let (route, decision) = try await blockingWork {
            lazy var route = stamp.proxyResolver.route(for: url)
            let decision = stamp.policy.decision(for: url, route: route)
            guard decision.isAllowed, !decision.addresses.isEmpty else {
                throw URLError(decision.denial == .unresolvedHost ? .cannotFindHost : .unsupportedURL)
            }
            return (route, decision)
        }
        let proxyHops: [PublicFetchProxyHop?]
        switch route {
        case .direct:
            proxyHops = [nil]
        case .unsupported(let reason):
            // No silent fallback to name resolution: an unsupported proxy mode never connects.
            throw URLError(.unsupportedURL, userInfo: [NSLocalizedDescriptionKey: reason])
        case .proxy(let endpoint):
            guard !endpoint.addresses.isEmpty else { throw URLError(.cannotFindHost) }
            proxyHops = endpoint.addresses.map {
                PublicFetchProxyHop(kind: endpoint.kind, address: $0, port: endpoint.port)
            }
        }

        var lastError: Error = URLError(.cannotConnectToHost)
        for proxy in proxyHops {
            for address in decision.addresses {
                if Task.isCancelled { throw CancellationError() }
                let remaining = deadline - ContinuousClock.now
                guard remaining > .zero else { throw URLError(.timedOut) }
                var attempt = PublicFetchAttempt(url: url, method: request.httpMethod ?? "GET",
                                                 headers: request.allHTTPHeaderFields ?? [:],
                                                 body: request.httpBody, address: address, proxy: proxy,
                                                 maxBodyBytes: stamp.maxBodyBytes, timeout: remaining,
                                                 acceptsCompression: stamp.acceptsCompression,
                                                 caBundlePath: stamp.caBundlePath)
                attempt.oauthBasic = oauthBasic
                // A hop this exchange is about to follow must not leak its body to the caller.
                let follows: @Sendable (HTTPURLResponse) -> Bool = { response in
                    redirectsRemaining > 0 && redirectStatuses.contains(response.statusCode)
                        && (response.value(forHTTPHeaderField: "Location").map { !$0.isEmpty } ?? false)
                }
                let published = PublishedFlag()
                do {
                    return try await stamp.transfer.perform(attempt,
                                                            onResponse: { response in
                                                                guard !follows(response) else { return }
                                                                published.mark()
                                                                onResponse(response)
                                                            },
                                                            streamsBody: { !follows($0) },
                                                            onBody: { chunk in
                                                                published.mark()
                                                                onBody(chunk)
                                                            })
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled {
                        throw CancellationError()
                    }
                    // The caller already saw a response or body bytes: a retry would splice two
                    // responses together, so this attempt's failure is final.
                    if published.isPublished { throw error }
                    lastError = error
                    continue
                }
            }
        }
        throw lastError
    }
}

/// Tracks whether an attempt already told the caller anything, which makes a retry unsafe.
private final class PublishedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func mark() { lock.withLock { value = true } }
    var isPublished: Bool { lock.withLock { value } }
}

// MARK: - URLProtocol bridge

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

/// Pinned transport for stamped public fetches: the connection only ever reaches an approved address.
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
