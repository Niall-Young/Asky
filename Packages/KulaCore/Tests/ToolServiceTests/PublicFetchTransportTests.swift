import CFNetwork
import Darwin
import Foundation
import Testing
@testable import ToolService

// MARK: - Plan layer doubles

/// Records every attempt the exchange hands to the transport and replays scripted results, so the
/// approval plan can be inspected without a single byte leaving the process.
private final class RecordingTransfer: PublicFetchTransferring, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [PublicFetchAttempt] = []
    private let handler: @Sendable (PublicFetchAttempt, Int) throws -> PublicHTTPResult

    init(handler: @escaping @Sendable (PublicFetchAttempt, Int) throws -> PublicHTTPResult) {
        self.handler = handler
    }

    func perform(_ attempt: PublicFetchAttempt,
                 onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
                 streamsBody: @escaping @Sendable (HTTPURLResponse) -> Bool,
                 onBody: @escaping @Sendable (Data) -> Void) async throws -> PublicHTTPResult {
        let index: Int = lock.withLock {
            attempts.append(attempt)
            return attempts.count - 1
        }
        let result = try handler(attempt, index)
        onResponse(result.response)
        if streamsBody(result.response) { onBody(result.body) }
        return result
    }

    var recordedAttempts: [PublicFetchAttempt] { lock.withLock { attempts } }
}

/// Publishes a response and body to the caller and only then fails: a retry would splice two
/// responses together, so this attempt has to be the last one.
private final class PublishingThenFailingTransfer: PublicFetchTransferring, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [PublicFetchAttempt] = []
    private let response: HTTPURLResponse

    init(response: HTTPURLResponse) { self.response = response }

    func perform(_ attempt: PublicFetchAttempt,
                 onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
                 streamsBody: @escaping @Sendable (HTTPURLResponse) -> Bool,
                 onBody: @escaping @Sendable (Data) -> Void) async throws -> PublicHTTPResult {
        lock.withLock { attempts.append(attempt) }
        onResponse(response)
        onBody(Data("partial".utf8))
        throw URLError(.networkConnectionLost)
    }

    var recordedAttempts: [PublicFetchAttempt] { lock.withLock { attempts } }
}

/// Thread-safe list of the events a caller was told about.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func record(_ event: String) { lock.withLock { events.append(event) } }
    var all: [String] { lock.withLock { events } }
}

private struct HostTableResolver: PublicHostResolving {
    let table: [String: [ResolvedAddress]]
    func addresses(for host: String) -> [ResolvedAddress] { table[host] ?? [] }
}

/// Resolver that remembers which hosts it was asked about, so a cached approval would show up.
private final class CountingHostResolver: PublicHostResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [String] = []
    private let table: [String: [ResolvedAddress]]

    init(table: [String: [ResolvedAddress]]) { self.table = table }

    func addresses(for host: String) -> [ResolvedAddress] {
        lock.withLock { hosts.append(host) }
        return table[host] ?? []
    }

    var consulted: [String] { lock.withLock { hosts } }
}

struct FixedRouteProxyResolver: PublicFetchProxyResolving {
    let route: PublicFetchProxyRoute
    func route(for url: URL) -> PublicFetchProxyRoute { route }
}

private func stubResult(_ status: Int, headers: [String: String] = [:], body: String = "",
                        url: URL = URL(string: "https://stub.example.com/")!) -> PublicHTTPResult {
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                   headerFields: headers)!
    return PublicHTTPResult(response: response, body: Data(body.utf8), truncated: false)
}

private func failure(_ body: () async throws -> Void) async -> Error? {
    do { try await body(); return nil } catch { return error }
}

// MARK: - Service wiring doubles

private final class CapturedRequestStore: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func record(_ request: URLRequest) { lock.withLock { requests.append(request) } }
    /// Tests run in parallel, so every read is filtered by the host the test owns.
    func requests(for host: String) -> [URLRequest] {
        lock.withLock { requests.filter { $0.url?.host == host } }
    }
}

/// Captures the stamped request a service hands to its session and answers with a canned page.
private final class CaptureProtocol: URLProtocol, @unchecked Sendable {
    static let store = CapturedRequestStore()
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jhV8AAAAASUVORK5CYII=")!
    private static let html = Data("<html><head><title>标题</title></head><body><img src=\"/photo.jpg\" alt=\"照片\"></body></html>".utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.store.record(request)
        let isImage = ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased())
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": isImage ? "image/png" : "text/html; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: isImage ? Self.png : Self.html)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - Loopback servers

private func readExactly(_ fd: Int32, _ count: Int) -> [UInt8]? {
    guard count > 0 else { return [] }
    var bytes = [UInt8]()
    var chunk = [UInt8](repeating: 0, count: count)
    while bytes.count < count {
        let received = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, count - bytes.count) }
        if received <= 0 { return nil }
        bytes.append(contentsOf: chunk[0..<received])
    }
    return bytes
}

private func readHead(_ fd: Int32) -> String? {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while buffer.count < 512 * 1024 {
        let received = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, 4096) }
        if received <= 0 { break }
        buffer.append(contentsOf: chunk[0..<received])
        let text = String(decoding: buffer, as: UTF8.self)
        if text.contains("\r\n\r\n") { return text }
    }
    return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
}

private func writeAll(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
            let written = write(fd, base.advanced(by: offset), raw.count - offset)
            if written <= 0 { break }
            offset += written
        }
    }
}

private func openLoopbackListener() throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw URLError(.cannotConnectToHost) }
    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0, listen(fd, 16) == 0 else {
        close(fd)
        throw URLError(.cannotConnectToHost)
    }
    return fd
}

private func boundPort(of fd: Int32) -> UInt16 {
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    return UInt16(bigEndian: address.sin_port)
}

private func connectLoopback(_ port: UInt16) -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard result == 0 else {
        close(fd)
        return -1
    }
    return fd
}

private func copyBytes(from source: Int32, to destination: Int32) {
    var chunk = [UInt8](repeating: 0, count: 16 * 1024)
    let capacity = chunk.count
    while true {
        let received = chunk.withUnsafeMutableBytes { read(source, $0.baseAddress, capacity) }
        if received <= 0 { break }
        var offset = 0
        while offset < received {
            let written = chunk.withUnsafeBytes {
                write(destination, $0.baseAddress!.advanced(by: offset), received - offset)
            }
            if written <= 0 { return }
            offset += written
        }
    }
    // The half close travels with the data: the peer has to see the end of the stream.
    shutdown(destination, SHUT_WR)
}

/// A blocking accept loop holds the fixture and a global worker forever,
/// even if the async block entered it via weak self. Only accept ready sockets.
private final class FixtureListener {
    let port: UInt16
    private let source: DispatchSourceRead

    init() throws {
        let fd = try openLoopbackListener()
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            close(fd)
            throw URLError(.cannotConnectToHost)
        }
        port = boundPort(of: fd)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        source.setCancelHandler { close(fd) }
    }

    func start(_ acceptClient: @escaping @Sendable (Int32) -> Void) {
        let fd = source.handle
        source.setEventHandler {
            let client = accept(Int32(fd), nil, nil)
            guard client >= 0 else { return }
            guard fcntl(client, F_SETFL, 0) == 0 else { close(client); return }
            limitSocketWait(client)
            acceptClient(client)
        }
        source.activate()
    }

    deinit { source.cancel() }
}

private func limitSocketWait(_ fd: Int32) {
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
        setsockopt(fd, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
}

/// Minimal loopback HTTP server: it records exactly what arrived on the wire and replays a
/// scripted answer, so the transport's own bytes can be asserted offline.
private final class LoopbackServer: @unchecked Sendable {
    private let listener: FixtureListener
    private let lock = NSLock()
    private var requestHeads: [String] = []
    private var connections = 0
    private let responder: @Sendable (Int, String) -> Data?

    init(responder: @escaping @Sendable (Int, String) -> Data?) throws {
        self.responder = responder
        listener = try FixtureListener()
        listener.start { [weak self] client in
            guard let self else { close(client); return }
            self.accepted(client)
        }
    }

    var port: UInt16 { listener.port }
    var recordedRequestHeads: [String] { lock.withLock { requestHeads } }
    var connectionCount: Int { lock.withLock { connections } }

    private func accepted(_ client: Int32) {
        let index: Int = lock.withLock {
            connections += 1
            return connections - 1
        }
        DispatchQueue.global().async { self.handle(client, index: index) }
    }

    private func handle(_ client: Int32, index: Int) {
        let head = readHead(client) ?? ""
        lock.withLock { requestHeads.append(head) }
        if let response = responder(index, head) {
            writeAll(client, response)
            Thread.sleep(forTimeInterval: 0.05)
        } else {
            // A server that never answers keeps the connection open so the client has to time out.
            Thread.sleep(forTimeInterval: 5)
        }
        close(client)
    }
}

/// Fake HTTP proxy: it records the request line it received, answers plain requests directly and
/// opens a tunnel to a local upstream for CONNECT requests.
private final class LoopbackProxyServer: @unchecked Sendable {
    private let listener: FixtureListener
    private let lock = NSLock()
    private var requestHeads: [String] = []
    private let upstreamPort: UInt16?
    private let directResponse: Data

    init(upstreamPort: UInt16? = nil, directResponse: Data = Data()) throws {
        self.upstreamPort = upstreamPort
        self.directResponse = directResponse
        listener = try FixtureListener()
        listener.start { [weak self] client in
            guard let self else { close(client); return }
            self.accepted(client)
        }
    }

    var port: UInt16 { listener.port }
    var recordedRequestHeads: [String] { lock.withLock { requestHeads } }

    private func accepted(_ client: Int32) {
        DispatchQueue.global().async { self.handle(client) }
    }

    private func handle(_ client: Int32) {
        let head = readHead(client) ?? ""
        lock.withLock { requestHeads.append(head) }
        if head.hasPrefix("CONNECT ") {
            writeAll(client, Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
            if let upstreamPort {
                let upstream = connectLoopback(upstreamPort)
                if upstream >= 0 {
                    relay(client, upstream)
                    return
                }
            }
        } else {
            writeAll(client, directResponse)
            Thread.sleep(forTimeInterval: 0.05)
        }
        close(client)
    }

    private func relay(_ client: Int32, _ upstream: Int32) {
        limitSocketWait(upstream)
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            copyBytes(from: client, to: upstream)
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            copyBytes(from: upstream, to: client)
            group.leave()
        }
        group.notify(queue: .global()) {
            close(client)
            close(upstream)
        }
    }
}

/// Fake SOCKS5 proxy: it records the connect request (address type and address bytes) and then
/// answers with a canned HTTP response.
private final class LoopbackSOCKS5Server: @unchecked Sendable {
    private let listener: FixtureListener
    private let lock = NSLock()
    private var connectRequests: [[UInt8]] = []
    private let response: Data

    init(response: Data) throws {
        self.response = response
        listener = try FixtureListener()
        listener.start { [weak self] client in
            guard let self else { close(client); return }
            self.accepted(client)
        }
    }

    var port: UInt16 { listener.port }
    /// The raw connect request: version, command, reserved, address type and the address bytes.
    var recordedConnectRequests: [[UInt8]] { lock.withLock { connectRequests } }

    private func accepted(_ client: Int32) {
        DispatchQueue.global().async { self.handle(client) }
    }

    private func handle(_ client: Int32) {
        guard let greeting = readExactly(client, 2), greeting.count == 2 else { close(client); return }
        _ = readExactly(client, Int(greeting[1]))
        writeAll(client, Data([0x05, 0x00]))
        guard let header = readExactly(client, 4), header.count == 4 else { close(client); return }
        var addressBytes: [UInt8] = []
        switch header[3] {
        case 0x01: addressBytes = readExactly(client, 4) ?? []
        case 0x03:
            if let length = readExactly(client, 1)?.first { addressBytes = readExactly(client, Int(length)) ?? [] }
        case 0x04: addressBytes = readExactly(client, 16) ?? []
        default: break
        }
        _ = readExactly(client, 2)
        lock.withLock { connectRequests.append(header + addressBytes) }
        writeAll(client, Data([0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]))
        _ = readHead(client)
        writeAll(client, response)
        Thread.sleep(forTimeInterval: 0.05)
        close(client)
    }
}

// MARK: - TLS fixture

@discardableResult
private func runProcess(_ executable: String, _ arguments: [String]) throws -> String {
    let result = try PluginProcess.commandSync(executable, arguments, cwd: nil, seconds: 10,
                                               control: PluginProcessControl())
    guard result.exitCode == 0 else {
        throw URLError(.cannotConnectToHost,
                       userInfo: [NSLocalizedDescriptionKey: "\(executable) failed: \(result.stderr)"])
    }
    return result.stdout
}

/// Self-signed certificate generated on the fly; it is the trust anchor for the TLS cases.
private struct TLSCertificateFixture {
    let directory: URL
    let certificatePath: String
    let keyPath: String

    static func make(commonName: String, san: String) throws -> TLSCertificateFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("asky-public-fetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = """
        [req]
        distinguished_name = dn
        x509_extensions = ext
        prompt = no
        [dn]
        CN = \(commonName)
        [ext]
        subjectAltName = DNS:\(san)
        basicConstraints = critical,CA:TRUE
        """
        let configURL = directory.appendingPathComponent("openssl.cnf")
        try Data(config.utf8).write(to: configURL)
        let keyURL = directory.appendingPathComponent("key.pem")
        let certificateURL = directory.appendingPathComponent("cert.pem")
        try runProcess("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes",
                                            "-keyout", keyURL.path, "-out", certificateURL.path,
                                            "-days", "1", "-config", configURL.path])
        return TLSCertificateFixture(directory: directory, certificatePath: certificateURL.path,
                                     keyPath: keyURL.path)
    }
}

/// Loopback TLS server driven by the system openssl; it logs the negotiated server name.
private final class OpenSSLTLSServer: @unchecked Sendable {
    private let process: Process
    private let control = PluginProcessControl()
    private let logURL: URL
    private let directory: URL
    let port: UInt16

    init(certificate: TLSCertificateFixture, port: UInt16) throws {
        self.port = port
        self.directory = certificate.directory
        let logURL = certificate.directory.appendingPathComponent("s-server.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["s_server", "-accept", String(port), "-cert", certificate.certificatePath,
                              "-key", certificate.keyPath, "-www", "-tlsextdebug"]
        process.standardOutput = handle
        process.standardError = handle
        try control.launch(process)
        self.process = process
        self.logURL = logURL
    }

    /// Hex bytes of every TLS extension dump in the server log, in the order the server logged them.
    var loggedExtensionBytes: String {
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        var hex = ""
        for line in log.split(separator: "\n") {
            guard let marker = line.range(of: " - ") else { continue }
            let offset = line[line.startIndex..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
            guard offset.count == 4, offset.allSatisfy({ $0.isHexDigit }) else { continue }
            let rest = line[marker.upperBound...]
            // The hex bytes come first; the printable column follows after a run of spaces.
            let hexPart = rest.split(separator: "   ", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            hex += hexPart.filter { $0.isHexDigit }
        }
        return hex
    }

    func stop() {
        control.cancel()
        // The certificate and the log live in the system temporary directory and go away with it.
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Hexadecimal form of a hostname, as openssl prints the server name extension.
private func hexBytes(_ text: String) -> String {
    text.utf8.map { String(format: "%02x", $0) }.joined()
}

private func waitForPort(_ port: UInt16, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        let fd = connectLoopback(port)
        if fd >= 0 {
            close(fd)
            return true
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return false
}

/// Reserves a loopback port and releases it again, so the caller can hand it to an external server.
private func reserveLoopbackPort() throws -> UInt16 {
    let fd = try openLoopbackListener()
    let port = boundPort(of: fd)
    close(fd)
    return port
}

private func httpResponse(_ status: Int, headers: [String: String] = [:], body: String = "",
                          declaredLength: Int? = nil) -> Data {
    var text = "HTTP/1.1 \(status) Status\r\n"
    for (name, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
    text += "Content-Length: \(declaredLength ?? body.utf8.count)\r\n\r\n" + body
    return Data(text.utf8)
}

private func chunkedHTTPResponse(_ body: String) -> Data {
    let payload = Data(body.utf8)
    var data = Data("HTTP/1.1 200 Status\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
    let half = payload.count / 2
    for part in [payload.prefix(half), payload.suffix(payload.count - half)] {
        data.append(Data(String(format: "%x\r\n", part.count).utf8))
        data.append(part)
        data.append(Data("\r\n".utf8))
    }
    data.append(Data("0\r\n\r\n".utf8))
    return data
}

/// The host part of a Host header value, without the optional port.
private func hostComponent(_ value: String) -> String {
    value.split(separator: ":", maxSplits: 1).first.map(String.init) ?? value
}

/// The value of one header field of a recorded request head.
private func headerValue(_ head: String, _ name: String) -> String? {
    for line in head.split(separator: "\r\n") {
        guard let separator = line.firstIndex(of: ":") else { continue }
        let field = String(line[line.startIndex..<separator]).trimmingCharacters(in: .whitespaces)
        guard field.lowercased() == name.lowercased() else { continue }
        return String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
    }
    return nil
}

// MARK: - Tests

@Suite struct PublicFetchTransportTests {
    @Test func curlCallbackRejectsOverflowAndSignedSizeValues() {
        #expect(curlCallbackByteCount(size: 4, count: 12) == 48)
        #expect(curlCallbackByteCount(size: 0, count: .max) == 0)
        #expect(curlCallbackByteCount(size: .max, count: 1) == .max)
        #expect(curlCallbackByteCount(size: .max, count: 2) == nil)
        #expect(curlCallbackByteCount(size: .max, count: .max) == nil)
        #expect(curlCallbackByteCount(size: -1, count: -1) == nil)
        #expect(curlCallbackByteCount(size: 1, count: .min) == nil)
        #expect(curlCallbackByteCount(size: -1, count: 0) == nil)
    }

    private static let approved = PublicFetchFixture.publicAddress
    private static let second = ResolvedAddress(literal: "1.1.1.1")!
    private static let privateAddress = PublicFetchFixture.privateAddress
    private static let proxyAddress = ResolvedAddress(literal: "203.0.113.10")!

    private static func policy(_ table: [String: [ResolvedAddress]]) -> PublicFetchPolicy {
        PublicFetchPolicy(resolver: HostTableResolver(table: table))
    }

    private static func request(_ value: String) throws -> URLRequest {
        URLRequest(url: try #require(URL(string: value), Comment(rawValue: value)))
    }

    private static func stamp(_ policy: PublicFetchPolicy, _ transfer: any PublicFetchTransferring,
                              proxy: PublicFetchProxyRoute = .direct,
                              maxBodyBytes: Int = 4 * 1024 * 1024,
                              timeout: Duration = .seconds(5)) -> PublicFetchStamp {
        PublicFetchStamp(policy: policy, transfer: transfer,
                         proxyResolver: FixedRouteProxyResolver(route: proxy),
                         maxBodyBytes: maxBodyBytes, timeout: timeout)
    }

    private static func uniqueHost(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.lowercased()).example.com"
    }

    // MARK: Plan layer

    @Test func planFirstRequestReachesOnlyTheApprovedAddressAndKeepsTheOriginalHost() async throws {
        let transfer = RecordingTransfer { attempt, _ in
            stubResult(200, headers: ["Content-Type": "text/html"], body: "<html>ok</html>", url: attempt.url)
        }
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), transfer)
        var request = try Self.request("https://page.example.com/article")
        request.setValue("Asky/1.0", forHTTPHeaderField: "User-Agent")

        let result = try await PublicFetchExchange.perform(request, stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(String(decoding: result.body, as: UTF8.self) == "<html>ok</html>")
        #expect(!result.truncated)

        let attempts = transfer.recordedAttempts
        #expect(attempts.count == 1)
        let attempt = try #require(attempts.first)
        #expect(attempt.address == Self.approved, "the attempt may only carry the approved address")
        #expect(attempt.url.host == "page.example.com", "the URL keeps the original domain")
        #expect(attempt.url.absoluteString == "https://page.example.com/article")
        #expect(attempt.proxy == nil, "a direct route leaves the attempt without a proxy hop")
        #expect(attempt.method == "GET")
    }

    @Test func planDeniedTargetsNeverReachTheTransfer() async throws {
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
        let stamp = Self.stamp(Self.policy(["intranet.example.com": [Self.privateAddress]]), transfer)

        let privateTarget = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://intranet.example.com/p"), stamp: stamp)
        }
        #expect(privateTarget != nil, "a private address must be refused")

        let unresolvedTarget = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://nx.example.com/p"), stamp: stamp)
        }
        #expect(unresolvedTarget != nil, "a host that does not resolve must be refused")

        let loopbackTarget = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("http://127.0.0.1/p"), stamp: stamp)
        }
        #expect(loopbackTarget != nil, "a loopback literal must be refused")

        let fileTarget = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("file:///etc/passwd"), stamp: stamp)
        }
        #expect(fileTarget != nil, "a non http(s) scheme must be refused")

        #expect(transfer.recordedAttempts.isEmpty, "a denied target must never reach the transport")
    }

    @Test func planEveryRedirectHopIsApprovedAgainAndPinnedToItsOwnAddress() async throws {
        let resolver = CountingHostResolver(table: ["page.example.com": [Self.approved],
                                                     "cdn.example.com": [Self.second]])
        let policy = PublicFetchPolicy(resolver: resolver)
        let transfer = RecordingTransfer { attempt, _ in
            if attempt.url.host == "page.example.com" {
                return stubResult(302, headers: ["Location": "https://cdn.example.com/next"], url: attempt.url)
            }
            return stubResult(200, body: "second", url: attempt.url)
        }
        let stamp = Self.stamp(policy, transfer)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/article"),
                                                           stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(result.response.url?.absoluteString == "https://cdn.example.com/next")

        let attempts = transfer.recordedAttempts
        #expect(attempts.count == 2)
        #expect(attempts.map(\.address) == [Self.approved, Self.second],
                "each hop uses the address approved for its own host")
        #expect(attempts.compactMap { $0.url.host } == ["page.example.com", "cdn.example.com"])
        #expect(resolver.consulted == ["page.example.com", "cdn.example.com"],
                "the second hop is resolved again instead of reusing the first approval")
    }

    @Test func planRedirectToAnInternalTargetNeverOpensAConnection() async throws {
        let transfer = RecordingTransfer { attempt, _ in
            if attempt.url.host == "page.example.com" {
                return stubResult(302, headers: ["Location": "https://intranet.example.com/next"], url: attempt.url)
            }
            return stubResult(200, url: attempt.url)
        }
        let policy = Self.policy(["page.example.com": [Self.approved],
                                  "intranet.example.com": [Self.privateAddress]])
        let stamp = Self.stamp(policy, transfer)

        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/article"), stamp: stamp)
        }
        #expect(error != nil)
        #expect(transfer.recordedAttempts.count == 1, "only the first hop may connect")
        #expect(!transfer.recordedAttempts.contains { $0.address == Self.privateAddress },
                "the internal target is never dialled")
    }

    @Test func planCandidateAddressesFallBackInApprovalOrder() async throws {
        let transfer = RecordingTransfer { attempt, _ in
            if attempt.address == Self.second { throw URLError(.cannotConnectToHost) }
            return stubResult(200, body: "ok", url: attempt.url)
        }
        let policy = Self.policy(["page.example.com": [Self.second, Self.approved]])
        let stamp = Self.stamp(policy, transfer)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "ok")
        #expect(transfer.recordedAttempts.map(\.address) == [Self.second, Self.approved],
                "the next approved address is tried after a failure")
    }

    @Test func planProxyRouteCarriesItsOwnApprovedAddressWhileTheTargetKeepsItsOwn() async throws {
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, body: "proxied", url: attempt.url) }
        let route = PublicFetchProxyRoute.proxy(PublicFetchProxyEndpoint(kind: .http,
                                                                        addresses: [Self.proxyAddress],
                                                                        port: 3128))
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), transfer, proxy: route)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "proxied")
        let attempt = try #require(transfer.recordedAttempts.first)
        #expect(attempt.proxy == PublicFetchProxyHop(kind: .http, address: Self.proxyAddress, port: 3128),
                "the attempt carries the approved proxy address")
        #expect(attempt.address == Self.approved, "the target keeps its own approved address")
    }

    @Test func planAFailureAfterTheCallerSawTheResponseNeverFallsBack() async throws {
        let response = HTTPURLResponse(url: URL(string: "https://page.example.com/a")!,
                                       statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        let transfer = PublishingThenFailingTransfer(response: response)
        let policy = Self.policy(["page.example.com": [Self.second, Self.approved]])
        let stamp = Self.stamp(policy, transfer)
        let events = EventLog()

        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp,
                                                      onResponse: { _ in events.record("response") },
                                                      onBody: { _ in events.record("body") })
        }
        #expect(error != nil, "the failure of a published attempt is reported to the caller")
        #expect(transfer.recordedAttempts.map(\.address) == [Self.second],
                "a second address would splice two responses together")
        #expect(events.all == ["response", "body"], "the caller saw the first attempt's bytes")
    }

    @Test func planUnsupportedProxyModeFailsClosedWithoutAnyConnection() async throws {
        for route in [PublicFetchProxyRoute.unsupported("PAC 代理需要脚本求值，固定地址传输不支持"),
                      PublicFetchProxyRoute.proxy(PublicFetchProxyEndpoint(kind: .http, addresses: [],
                                                                             port: 3128))] {
            let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
            let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), transfer, proxy: route)
            let error = await failure {
                _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
            }
            #expect(error != nil)
            #expect(transfer.recordedAttempts.isEmpty,
                    "an unsupported or unresolvable proxy must never fall back to name resolution")
        }
    }

    @Test func planPercentEncodedPathReachesTheAttemptUnchanged() async throws {
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), transfer)

        let value = "https://page.example.com/%E4%B8%AD%E6%96%87%20a?b=%26c"
        _ = try await PublicFetchExchange.perform(try Self.request(value), stamp: stamp)
        let attempt = try #require(transfer.recordedAttempts.first)
        #expect(attempt.url.absoluteString == value)
        let components = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
        #expect(components.percentEncodedPath == "/%E4%B8%AD%E6%96%87%20a")
        #expect(components.percentEncodedQuery == "b=%26c")
    }

    @Test func planOnlyStampedHttpRequestsUseThePinnedProtocol() throws {
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), transfer)

        let plain = try Self.request("https://page.example.com/article")
        #expect(!PinnedPublicFetchProtocol.canInit(with: plain),
                "an unstamped request keeps the system transport")
        #expect(PinnedPublicFetchProtocol.canInit(with: plain.stamped(stamp)))
        #expect(PinnedPublicFetchProtocol.canInit(with: try Self.request("http://page.example.com/article").stamped(stamp)))
        #expect(!PinnedPublicFetchProtocol.canInit(with: try Self.request("file:///etc/passwd").stamped(stamp)))
    }

    @Test func planChatImageServiceStampsItsRequestWithTheInjectedTransfer() async throws {
        let host = Self.uniqueHost("images")
        let url = try #require(URL(string: "https://\(host)/photo.png"), Comment(rawValue: host))
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
        let policy = Self.policy([host: [Self.approved]])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CaptureProtocol.self]
        let session = URLSession(configuration: configuration)

        let service = ChatImageService(session: session, policy: policy, transfer: transfer)
        let data = try await service.imageData(from: url)
        #expect(!data.isEmpty)

        let captured = try #require(CaptureProtocol.store.requests(for: host).first)
        let stamp = try #require(URLProtocol.property(forKey: PublicFetchStamp.propertyKey, in: captured)
                                 as? PublicFetchStamp)
        #expect(stamp.maxBodyBytes == 10 * 1024 * 1024)
        #expect(stamp.policy.allows(url))
        #expect((stamp.transfer as AnyObject) === (transfer as AnyObject),
                "the injected transfer travels with the stamp")
    }

    @Test func planWebPageImageServiceStampsItsRequestWithTheInjectedTransfer() async throws {
        let host = Self.uniqueHost("page")
        let page = try #require(URL(string: "https://\(host)/article"), Comment(rawValue: host))
        let photo = try #require(URL(string: "https://\(host)/photo.jpg"), Comment(rawValue: host))
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
        let policy = Self.policy([host: [Self.approved]])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CaptureProtocol.self]
        let session = URLSession(configuration: configuration)

        let images = try await WebPageImageService.images(from: page.absoluteString, session: session,
                                                          policy: policy, transfer: transfer, probe: { _ in
            [photo: ChatImageService.ImageDimensions(width: 1280, height: 853)]
        })
        #expect(images.map(\.url) == [photo.absoluteString])

        let captured = try #require(CaptureProtocol.store.requests(for: host).first)
        let stamp = try #require(URLProtocol.property(forKey: PublicFetchStamp.propertyKey, in: captured)
                                 as? PublicFetchStamp)
        #expect(stamp.maxBodyBytes == 2 * 1024 * 1024)
        #expect(stamp.policy.allows(page))
        #expect((stamp.transfer as AnyObject) === (transfer as AnyObject))
    }

    @Test func planWebPageImageServiceServesItsPageThroughThePinnedTransport() async throws {
        let host = Self.uniqueHost("page")
        let page = try #require(URL(string: "https://\(host)/article"), Comment(rawValue: host))
        let photo = try #require(URL(string: "https://\(host)/photo.jpg"), Comment(rawValue: host))
        let transfer = RecordingTransfer { attempt, _ in
            stubResult(200, headers: ["Content-Type": "text/html; charset=utf-8"],
                       body: "<html><head><title>标题</title></head><body><img src=\"/photo.jpg\" alt=\"照片\"></body></html>",
                       url: attempt.url)
        }
        let policy = Self.policy([host: [Self.approved]])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PinnedPublicFetchProtocol.self]
        let session = URLSession(configuration: configuration)

        let images = try await WebPageImageService.images(from: page.absoluteString, session: session,
                                                          policy: policy, transfer: transfer, probe: { _ in
            [photo: ChatImageService.ImageDimensions(width: 1280, height: 853)]
        })
        #expect(images.map(\.url) == [photo.absoluteString])

        let attempt = try #require(transfer.recordedAttempts.first)
        #expect(attempt.address == Self.approved, "the page is fetched from the approved address")
        #expect(attempt.url.host == host, "the page keeps its original host")
    }

    // MARK: System proxy decisions

    @Test func systemProxyDecisionFollowsCFNetworkForTheURL() throws {
        let port: UInt16 = 18490
        let settings: [String: Any] = [
            kCFNetworkProxiesHTTPEnable as String: true,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            // CFNetwork only honours a numeric proxy port; a string port falls back to 80.
            kCFNetworkProxiesHTTPPort as String: Int(port),
        ]
        let url = try #require(URL(string: "http://page.example.com/a"))
        let route = SystemProxyResolver(settings: settings).route(for: url)
        guard case .proxy(let endpoint) = route else {
            Issue.record("the per-URL decision must follow CFNetwork, got \(route)")
            return
        }
        #expect(endpoint.kind == .http)
        #expect(endpoint.port == port)
        #expect(endpoint.addresses == [ResolvedAddress(literal: "127.0.0.1")!],
                "a literal proxy address is pinned as it is, without a name lookup")
    }

    @Test func pacSettingsAreEvaluatedForTheURL() throws {
        let port: UInt16 = 18491
        let script = "function FindProxyForURL(url, host) { return \"PROXY 127.0.0.1:\(port)\"; }"
        let settings: [String: Any] = [
            kCFNetworkProxiesProxyAutoConfigEnable as String: true,
            kCFNetworkProxiesProxyAutoConfigJavaScript as String: script,
        ]
        let url = try #require(URL(string: "http://page.example.com/a"))
        let route = SystemProxyResolver(settings: settings).route(for: url)
        guard case .proxy(let endpoint) = route else {
            Issue.record("the PAC script must be evaluated, got \(route)")
            return
        }
        #expect(endpoint.kind == .http)
        #expect(endpoint.port == port)
        #expect(endpoint.addresses == [ResolvedAddress(literal: "127.0.0.1")!])
    }

    @Test func proxyExceptionsStillBypassTheProxy() throws {
        let settings: [String: Any] = [
            kCFNetworkProxiesHTTPEnable as String: true,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: 18492,
            kCFNetworkProxiesExceptionsList as String: ["page.example.com"],
        ]
        let url = try #require(URL(string: "http://page.example.com/a"))
        let route = SystemProxyResolver(settings: settings).route(for: url)
        #expect(route == PublicFetchProxyRoute.direct, "an excepted host keeps its direct route")
    }

    @Test func proxyExceptionsAndDirectHopsNeverInheritFakeIPAllowance() async throws {
        let resolver = SystemProxyResolver(settings: [
            kCFNetworkProxiesHTTPEnable as String: true,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: 8080,
            kCFNetworkProxiesExceptionsList as String: ["except.example.com"]
        ])
        let transfer = RecordingTransfer { attempt, _ in stubResult(200, url: attempt.url) }
        let request = try Self.request("http://page.example.com/a")
        let excepted = try #require(URL(string: "http://except.example.com/a"))
        for ip in ["127.0.0.1", "::1", "10.0.1.2", "192.168.1.1", "169.254.169.254", "198.18.0.1"] {
            let address = try #require(ResolvedAddress(literal: ip))
            let policy = PublicFetchPolicy(resolver: FixedResolver(values: [address]), proxyResolver: resolver)
            #expect(!policy.allows(excepted))
            #expect(!PublicPageRedirects(policy: policy).allowsRedirect(to: URLRequest(url: excepted)))
            if ip != "198.18.0.1" {
                let proxy = resolver.route(for: try #require(request.url))
                let proxied = Self.stamp(policy, transfer, proxy: proxy)
                await #expect(throws: URLError.self) { try await PublicFetchExchange.perform(request, stamp: proxied) }
            }
            // The exchange must use its actual route, even when the policy alone would see a proxy.
            let direct = Self.stamp(policy, transfer, proxy: .direct)
            await #expect(throws: URLError.self) { try await PublicFetchExchange.perform(request, stamp: direct) }
        }
        #expect(transfer.recordedAttempts.isEmpty)
        let fake = try #require(ResolvedAddress(literal: "198.18.0.1"))
        let proxy = resolver.route(for: try #require(request.url))
        let stamp = Self.stamp(Self.policy(["page.example.com": [fake]]), transfer, proxy: proxy)
        _ = try await PublicFetchExchange.perform(request, stamp: stamp)
        #expect(transfer.recordedAttempts.first?.address == fake)
        #expect(transfer.recordedAttempts.first?.proxy != nil)
    }

    // MARK: Wire level

    @Test func wirePinnedAddressKeepsTheOriginalHostAndTheEncodedPath() async throws {
        let server = try LoopbackServer { _, _ in httpResponse(200, body: "pinned") }
        let url = try #require(URL(string: "http://page.example.com:\(server.port)/%E4%B8%AD%E6%96%87%20a?b=%26c"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200)
        #expect(String(decoding: result.body, as: UTF8.self) == "pinned")

        let head = try #require(server.recordedRequestHeads.first)
        #expect(head.hasPrefix("GET /%E4%B8%AD%E6%96%87%20a?b=%26c HTTP/1.1\r\n"),
                "the path stays percent-encoded")
        let hostValue = try #require(headerValue(head, "host"))
        #expect(hostComponent(hostValue) == "page.example.com",
                "the Host header keeps the original domain, not the approved address")
        #expect(server.connectionCount == 1, "the connection landed on the approved address")
    }

    @Test func wireOversizedBodyIsTruncatedInsteadOfFailing() async throws {
        let payload = "<html>" + String(repeating: "a", count: 64 * 1024)
        let server = try LoopbackServer { _, _ in
            httpResponse(200, body: payload, declaredLength: 1_000_000)
        }
        let url = try #require(URL(string: "http://page.example.com:\(server.port)/big"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200, "a large page still delivers its head")
        #expect(result.truncated, "an over-budget body is truncated, not a failure")
        #expect(result.body.count <= 1024)
        #expect(String(decoding: result.body.prefix(6), as: UTF8.self) == "<html>")
    }

    @Test func wireChunkedResponseIsDecodedByTheClient() async throws {
        let server = try LoopbackServer { _, _ in chunkedHTTPResponse("chunked-body") }
        let url = try #require(URL(string: "http://page.example.com:\(server.port)/chunked"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        let text = String(decoding: result.body, as: UTF8.self)
        #expect(text == "chunked-body", Comment(rawValue: "body=\(text)"))
    }

    @Test func wireReadTimeoutFailsWithATimedOutError() async throws {
        let server = try LoopbackServer { _, _ in nil }
        let url = try #require(URL(string: "http://page.example.com:\(server.port)/slow"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(1))

        let error = await failure {
            _ = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                        streamsBody: { _ in true }, onBody: { _ in })
        }
        #expect((error as? URLError)?.code == .timedOut)
    }

    @Test func wireRedirectsAreNotFollowedByTheClient() async throws {
        let server = try LoopbackServer { _, _ in
            httpResponse(302, headers: ["Location": "http://other.example.com/next"], body: "moved")
        }
        let url = try #require(URL(string: "http://page.example.com:\(server.port)/redirect"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 302, "the client reports the redirect instead of following it")
        #expect(server.connectionCount == 1, "the redirect is not followed on its own")
    }

    @Test func wireProxyTunnelAsksForTheApprovedAddress() async throws {
        let proxy = try LoopbackProxyServer(directResponse: httpResponse(200, body: "tunnelled"))
        let url = try #require(URL(string: "https://page.example.com/tunnel"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         proxy: PublicFetchProxyHop(kind: .http,
                                                                   address: ResolvedAddress(literal: "127.0.0.1")!,
                                                                   port: proxy.port),
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let error = await failure {
            _ = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                        streamsBody: { _ in true }, onBody: { _ in })
        }
        #expect(error != nil, "the tunnel to a plain server cannot carry a TLS handshake")

        let head = try #require(proxy.recordedRequestHeads.first)
        #expect(head.hasPrefix("CONNECT 127.0.0.1:443 HTTP/1.1\r\n"),
                "the tunnel asks for the approved address, not the domain")
        #expect(!head.contains("page.example.com"), "the proxy never receives a name to resolve")
    }

    @Test func wirePlainHTTPThroughAProxyUsesAbsoluteFormWithTheApprovedAddress() async throws {
        let proxy = try LoopbackProxyServer(directResponse: httpResponse(200, body: "proxied"))
        let url = try #require(URL(string: "http://page.example.com/plain"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         proxy: PublicFetchProxyHop(kind: .http,
                                                                   address: ResolvedAddress(literal: "127.0.0.1")!,
                                                                   port: proxy.port),
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200)
        #expect(String(decoding: result.body, as: UTF8.self) == "proxied")

        let head = try #require(proxy.recordedRequestHeads.first)
        #expect(head.hasPrefix("GET http://127.0.0.1/plain HTTP/1.1\r\n"),
                "the absolute-form request line carries the approved address")
        let hostValue = try #require(headerValue(head, "host"))
        #expect(hostComponent(hostValue) == "page.example.com",
                "the original domain stays in the Host header")
    }

    @Test func wireSocksProxyAsksForTheApprovedAddress() async throws {
        let socks = try LoopbackSOCKS5Server(response: httpResponse(200, body: "socks"))
        let url = try #require(URL(string: "http://page.example.com/socks"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         proxy: PublicFetchProxyHop(kind: .socks5,
                                                                   address: ResolvedAddress(literal: "127.0.0.1")!,
                                                                   port: socks.port),
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200)

        let request = try #require(socks.recordedConnectRequests.first)
        #expect(request.count == 8)
        #expect(request[3] == 0x01, "the proxy is asked for an IPv4 address")
        #expect(Array(request[4..<8]) == [127, 0, 0, 1], "the address bytes are the approved address")
    }

    @Test func wireSocksProxyAsksForTheApprovedIPv6Address() async throws {
        let socks = try LoopbackSOCKS5Server(response: httpResponse(200, body: "socks"))
        let url = try #require(URL(string: "http://page.example.com/socks"))
        let approved = ResolvedAddress(literal: "::1")!
        let attempt = PublicFetchAttempt(url: url, address: approved,
                                         proxy: PublicFetchProxyHop(kind: .socks5,
                                                                   address: ResolvedAddress(literal: "127.0.0.1")!,
                                                                   port: socks.port),
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200)

        let request = try #require(socks.recordedConnectRequests.first)
        #expect(request.count == 20)
        #expect(request[3] == 0x04, "the proxy is asked for an IPv6 address")
        #expect(Array(request[4..<20]) == approved.bytes, "the address bytes are the approved address")
    }

    // MARK: TLS identity

    @Test func wireCertificateIsValidatedForTheOriginalDomain() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl") else { return }
        let fixture = try TLSCertificateFixture.make(commonName: "page.example.com", san: "page.example.com")
        let server = try OpenSSLTLSServer(certificate: fixture, port: try reserveLoopbackPort())
        defer { server.stop() }
        #expect(waitForPort(server.port, timeout: 10))

        let url = try #require(URL(string: "https://page.example.com:\(server.port)/hello"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 256 * 1024, timeout: .seconds(20),
                                         caBundlePath: fixture.certificatePath)

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200)
        #expect(server.loggedExtensionBytes.contains(hexBytes("page.example.com")),
                "the client announced the original domain as its TLS identity")
    }

    @Test func wireCertificateForAnotherDomainIsRejected() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl") else { return }
        let fixture = try TLSCertificateFixture.make(commonName: "other.example.com", san: "other.example.com")
        let server = try OpenSSLTLSServer(certificate: fixture, port: try reserveLoopbackPort())
        defer { server.stop() }
        #expect(waitForPort(server.port, timeout: 10))

        let url = try #require(URL(string: "https://page.example.com:\(server.port)/hello"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 256 * 1024, timeout: .seconds(20),
                                         caBundlePath: fixture.certificatePath)

        let error = await failure {
            _ = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                        streamsBody: { _ in true }, onBody: { _ in })
        }
        #expect(error != nil, "a certificate for another domain must not be accepted")
        #expect((error as? URLError)?.code == .secureConnectionFailed)
    }

    @Test func wireSelfSignedCertificateIsRejectedWithoutATrustAnchor() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl") else { return }
        let fixture = try TLSCertificateFixture.make(commonName: "page.example.com", san: "page.example.com")
        let server = try OpenSSLTLSServer(certificate: fixture, port: try reserveLoopbackPort())
        defer { server.stop() }
        #expect(waitForPort(server.port, timeout: 10))

        let url = try #require(URL(string: "https://page.example.com:\(server.port)/hello"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 256 * 1024, timeout: .seconds(20))

        let error = await failure {
            _ = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                        streamsBody: { _ in true }, onBody: { _ in })
        }
        #expect(error != nil, "a self-signed certificate must not pass the system trust store")
        #expect((error as? URLError)?.code == .secureConnectionFailed)
    }

    @Test func wireProxyTunnelKeepsTheOriginalCertificateIdentity() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl") else { return }
        let fixture = try TLSCertificateFixture.make(commonName: "page.example.com", san: "page.example.com")
        let server = try OpenSSLTLSServer(certificate: fixture, port: try reserveLoopbackPort())
        defer { server.stop() }
        #expect(waitForPort(server.port, timeout: 10))

        let proxy = try LoopbackProxyServer(upstreamPort: server.port)
        let url = try #require(URL(string: "https://page.example.com/tunnel"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         proxy: PublicFetchProxyHop(kind: .http,
                                                                   address: ResolvedAddress(literal: "127.0.0.1")!,
                                                                   port: proxy.port),
                                         maxBodyBytes: 256 * 1024, timeout: .seconds(20),
                                         caBundlePath: fixture.certificatePath)

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200, "the tunnel still presents the original identity")
        #expect(server.loggedExtensionBytes.contains(hexBytes("page.example.com")),
                "the client announced the original domain inside the tunnel")

        let head = try #require(proxy.recordedRequestHeads.first)
        #expect(head.hasPrefix("CONNECT 127.0.0.1:443 HTTP/1.1\r\n"),
                "the tunnel asks for the approved address, not the domain")
    }

    @Test func wireASuppressedHopEndsOnItsHeadersInsteadOfReadingTheBody() async throws {
        // The caller follows this hop itself, so the transfer must stop at the redirect headers.
        // The server declares far more body than it sends: reading it to the end would fail.
        let server = try LoopbackServer { _, _ in
            httpResponse(302, headers: ["Location": "http://other.example.com/next"],
                         body: "moved", declaredLength: 1_000_000)
        }
        let url = try #require(URL(string: "http://page.example.com:\(server.port)/redirect"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))

        let result = try await SystemFetchTransfer().perform(attempt, onResponse: { _ in },
                                                             streamsBody: { _ in false }, onBody: { _ in })
        #expect(result.response.statusCode == 302, "a followed hop still reports its redirect")
        #expect(result.response.value(forHTTPHeaderField: "Location") == "http://other.example.com/next",
                "CRLF-terminated response headers must survive into HTTPURLResponse")
        #expect(result.body.isEmpty, "no body is read for a hop the caller follows itself")
        #expect(!result.truncated, "stopping on the headers is not a budget truncation")
    }

    @Test func wireHeadersSurviveCRLFAndRedirectsFollowLocation() async throws {
        let server = try LoopbackServer { _, head in
            if head.contains("/old HTTP/") {
                return httpResponse(301, headers: ["Location": "/new", "Content-Type": "text/html; charset=utf-8"], body: "")
            }
            return httpResponse(200, headers: ["Content-Type": "text/html; charset=utf-8"],
                                body: "<html><head><title>Redirected</title></head></html>")
        }
        let loopback = try #require(ResolvedAddress(literal: "127.0.0.1"))
        // The loopback fixture acts as a real HTTP proxy, never a direct target.
        let policy = Self.policy(["page.example.com": [Self.approved]])
        let route = PublicFetchProxyRoute.proxy(.init(kind: .http, addresses: [loopback], port: UInt16(server.port)))
        let stamp = PublicFetchStamp(policy: policy, transfer: SystemFetchTransfer(),
                                     proxyResolver: FixedRouteProxyResolver(route: route),
                                     maxBodyBytes: 64 * 1024, timeout: .seconds(10))
        let request = URLRequest(url: try #require(URL(string: "http://page.example.com:\(server.port)/old")))

        let result = try await PublicFetchExchange.perform(request, stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(result.response.url?.path == "/new")
        #expect(result.response.mimeType == "text/html")
        #expect(result.response.textEncodingName?.lowercased() == "utf-8")
        #expect(String(decoding: result.body, as: UTF8.self).contains("Redirected"))
    }

    @Test func wireAnExplicitProxySetsAnEmptyNoProxyList() async throws {
        // No environment variable is touched: the option handed to libcurl is asserted directly, so
        // concurrent cases keep the process environment they started with.
        let proxy = try LoopbackProxyServer(directResponse: httpResponse(200, body: "proxied"))
        let url = try #require(URL(string: "http://page.example.com/a"))
        let attempt = PublicFetchAttempt(url: url, address: ResolvedAddress(literal: "127.0.0.1")!,
                                         proxy: PublicFetchProxyHop(kind: .http,
                                                                   address: ResolvedAddress(literal: "127.0.0.1")!,
                                                                   port: proxy.port),
                                         maxBodyBytes: 64 * 1024, timeout: .seconds(10))
        let options = RecordedOptions()
        let transfer = SystemFetchTransfer(optionObserver: { name, value in options.append("\(name)=\(value)") })

        let result = try await transfer.perform(attempt, onResponse: { _ in },
                                                streamsBody: { _ in true }, onBody: { _ in })
        #expect(result.response.statusCode == 200, "the loopback proxy still carries the request")
        let head = try #require(proxy.recordedRequestHeads.first)
        #expect(head.hasPrefix("GET http://127.0.0.1"),
                "the proxy is asked for the approved address, never the domain")
        #expect(head.contains("Host: page.example.com"), "the original host stays in the Host header")
        #expect(options.all.contains("NOPROXY="),
                Comment(rawValue: "an inherited no_proxy must not skip the decided proxy: \(options.all)"))
    }
}

/// Records the option names and values a transfer handed to libcurl.
private final class RecordedOptions: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}
