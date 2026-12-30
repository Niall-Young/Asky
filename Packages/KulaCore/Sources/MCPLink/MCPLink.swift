import Foundation
import Darwin
import Contracts

/// Local link between the stdio MCP Bridge and the running app.
/// Transport: a same-user Unix domain socket (0600, in a 0700 directory) carrying JSON lines.
/// Every frame after `hello` is authorised against the instance credential again on the app side.
public enum MCPLink {
    public static let version = 1
    public static let maxFrameBytes = 1 << 20

    public static func defaultSocketPath(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let override = (environment["ASKY_MCP_SOCKET"] ?? environment["KULAHERE_MCP_SOCKET"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let fileName = bundleIdentifier?.hasSuffix(".Debug") == true ? "mcp-debug.sock" : "mcp.sock"
        return base.appending(path: "KulaHere/\(fileName)").path
    }

    public enum ClientFrame: Sendable, Codable, Equatable {
        case agent(request: JSONValue)
        case hello(version: Int, credential: String)
        case listTools(id: Int)
        case call(id: Int, tool: String, arguments: JSONValue)
        case listResources(id: Int)
        case readResource(id: Int, uri: String)
    }

    public enum ServerFrame: Sendable, Codable, Equatable {
        case agent(response: JSONValue)
        case welcome(instance: String)
        case denied(message: String)
        case tools(id: Int, tools: [ToolDefinition])
        case result(id: Int, result: ExecutionResult)
        case resources(id: Int, resources: [MCPResourceDescriptor])
        case resourceContent(id: Int, content: MCPResourceContent)
        case failure(id: Int, message: String)
    }

    public static func encode<T: Encodable>(_ v: T) throws -> Data {
        var d = try JSONEncoder().encode(v)
        d.append(0x0A)
        return d
    }
}

/// Splits a byte stream into newline-terminated frames; drops (and reports) oversized ones.
public struct LineFramer: Sendable {
    private var buffer = Data()
    private var discarding = false
    public init() {}

    public mutating func push(_ chunk: Data, onOversize: () -> Void = {}) -> [Data] {
        var out: [Data] = []
        for byte in chunk {
            if byte == 0x0A {
                if !discarding, !buffer.isEmpty { out.append(buffer) }
                buffer.removeAll(keepingCapacity: true)
                discarding = false
            } else if !discarding {
                buffer.append(byte)
                if buffer.count > MCPLink.maxFrameBytes {
                    buffer.removeAll()
                    discarding = true
                    onOversize()
                }
            }
        }
        return out
    }
}

public enum MCPLinkError: Error, Equatable, CustomStringConvertible {
    /// The app is not running (or not listening). Recoverable: start Asky and retry.
    case appUnavailable
    case denied(String)
    case closed
    /// A complete call frame was sent, but its reply was lost. Replaying may duplicate a write.
    case outcomeUnknown
    case protocolError(String)

    public var description: String {
        switch self {
        case .appUnavailable: CoreLocalization.text("Asky 未运行或未开启外部 MCP。请启动 Asky 后重试。")
        case .denied(let m): CoreLocalization.format("接入被拒绝：%@", String(describing: m))
        case .closed: CoreLocalization.text("与 Asky 的连接已断开。请重试。")
        case .outcomeUnknown: CoreLocalization.text("连接已断开，工具执行结果未知，请先核实执行状态")
        case .protocolError(let m): CoreLocalization.format("协议错误：%@", String(describing: m))
        }
    }
}

/// Blocking client used by the bridge. One request at a time.
public final class MCPLinkClient: @unchecked Sendable {
    private let fd: Int32
    private let parentWatch: pollfd?
    private var framer = LineFramer()
    private var pending: [Data] = []
    private var nextID = 0
    private let lock = NSLock()
    /// Display name of the authorised instance, as known by the app.
    public private(set) var instance = ""

    public init(socketPath: String = MCPLink.defaultSocketPath(), credential: String,
                parentInput: Int32? = nil, parentOutput: Int32? = nil) throws {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw MCPLinkError.appUnavailable }
        _ = fcntl(s, F_SETNOSIGPIPE, 1)
        guard withUnixAddress(socketPath, { connect(s, $0, $1) }) == 0 else {
            close(s)
            throw MCPLinkError.appUnavailable
        }
        parentWatch = watchParent(input: parentInput, output: parentOutput)
        fd = s
        try send(.hello(version: MCPLink.version, credential: credential))
        switch try receive(timeout: 15) {
        case .welcome(let name): instance = name
        case .denied(let m): throw MCPLinkError.denied(m)  // deinit closes fd
        default: throw MCPLinkError.protocolError(CoreLocalization.text("握手响应无效"))
        }
    }
    deinit { close(fd) }

    public func listTools() throws -> [ToolDefinition] {
        try lock.withLock {
            nextID += 1
            let id = nextID
            try send(.listTools(id: id))
            switch try receive() {
            case .tools(id, let tools): return tools
            case .failure(id, let m): throw MCPLinkError.protocolError(m)
            case .denied(let m): throw MCPLinkError.denied(m)
            default: throw MCPLinkError.protocolError(CoreLocalization.text("响应无效"))
            }
        }
    }

    public func listResources() throws -> [MCPResourceDescriptor] {
        try lock.withLock {
            nextID += 1
            let id = nextID
            try send(.listResources(id: id))
            switch try receive() {
            case .resources(id, let resources): return resources
            case .failure(id, let m): throw MCPLinkError.protocolError(m)
            case .denied(let m): throw MCPLinkError.denied(m)
            default: throw MCPLinkError.protocolError(CoreLocalization.text("响应无效"))
            }
        }
    }

    public func readResource(uri: String) throws -> MCPResourceContent {
        try lock.withLock {
            nextID += 1
            let id = nextID
            try send(.readResource(id: id, uri: uri))
            switch try receive() {
            case .resourceContent(id, let content): return content
            case .failure(id, let m): throw MCPLinkError.protocolError(m)
            case .denied(let m): throw MCPLinkError.denied(m)
            default: throw MCPLinkError.protocolError(CoreLocalization.text("响应无效"))
            }
        }
    }

    public func call(tool: String, arguments: JSONValue) throws -> ExecutionResult {
        try lock.withLock {
            nextID += 1
            let id = nextID
            // A Unix socket may still accept a write after the peer has shut down.
            // An EOF already visible before sending is safe to reconnect through.
            var byte: UInt8 = 0
            if recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0 { throw MCPLinkError.closed }
            try send(.call(id: id, tool: tool, arguments: arguments))
            let response: MCPLink.ServerFrame
            do { response = try receive() }
            catch MCPLinkError.closed { throw MCPLinkError.outcomeUnknown }
            switch response {
            case .result(id, let r): return r
            case .failure(id, let m): throw MCPLinkError.protocolError(m)
            case .denied(let m): throw MCPLinkError.denied(m)
            default: throw MCPLinkError.protocolError(CoreLocalization.text("响应无效"))
            }
        }
    }

    /// One authenticated socket for the entire session. Never reconnect or replay a lost call.
    public func agentRequest(_ request: JSONValue) throws -> JSONValue {
        try lock.withLock {
            try send(.agent(request: request))
            guard case .agent(let response) = try receive(), response["id"] == request["id"] else {
                throw MCPLinkError.outcomeUnknown
            }
            return response
        }
    }

    private func send(_ f: MCPLink.ClientFrame) throws {
        let data = try MCPLink.encode(f)
        guard data.count - 1 <= MCPLink.maxFrameBytes else { throw MCPLinkError.protocolError(CoreLocalization.text("模型响应超过大小上限")) }
        // A failed write cannot have delivered the final newline, so no call can be dispatched.
        try writeFrame(fd, data, timeout: 15, parentWatch: parentWatch)
    }

    private func receive(timeout: TimeInterval = 600) throws -> MCPLink.ServerFrame {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while pending.isEmpty {
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            try waitForIO(fd, event: Int16(POLLIN), deadline: deadline, parentWatch: parentWatch)
            let n = recv(fd, &buf, buf.count, MSG_DONTWAIT)
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            guard n > 0 else { throw MCPLinkError.closed }
            var oversized = false
            pending += framer.push(Data(buf[0..<n])) { oversized = true }
            if oversized { throw MCPLinkError.protocolError(CoreLocalization.text("模型响应超过大小上限")) }
        }
        let line = pending.removeFirst()
        do { return try JSONDecoder().decode(MCPLink.ServerFrame.self, from: line) } catch {
            throw MCPLinkError.protocolError(CoreLocalization.text("消息帧格式无效"))
        }
    }
}

// MARK: socket helpers

private func watchParent(input: Int32?, output: Int32?) -> pollfd? {
    guard let input else { return nil }
    // Darwin needs explicit POLLHUP interest on pipes. POLLIN would spin on
    // pipelined requests that the stdio loop has not yet consumed.
    let events = Int16(POLLHUP | POLLERR)
    var descriptor = pollfd(fd: input, events: events, revents: 0)
    while poll(&descriptor, 1, 0) < 0 && errno == EINTR {}
    // An already closed stdin is normal for a batch. The downstream reader
    // now owns the request lifetime, subject to the usual socket deadlines.
    if descriptor.revents & Int16(POLLHUP) != 0 {
        return output.map { pollfd(fd: $0, events: events, revents: 0) }
    }
    return descriptor
}

private func waitForIO(_ fd: Int32, event: Int16, deadline: TimeInterval, parentWatch: pollfd?) throws {
    var descriptors = [pollfd(fd: fd, events: event, revents: 0)]
    if let parentWatch { descriptors.append(parentWatch) }
    let count = nfds_t(descriptors.count)
    while true {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw MCPLinkError.closed }
        let ready = poll(&descriptors, count, Int32(clamping: Int(ceil(remaining * 1000))))
        if ready < 0, errno == EINTR { continue }
        if ready == 0 { continue }
        guard ready > 0 else { throw MCPLinkError.closed }
        if descriptors.count > 1, descriptors[1].revents != 0 { throw CancellationError() }
        // Drain readable data even when the server closed immediately after a reply.
        guard descriptors[0].revents & event != 0 else { throw MCPLinkError.closed }
        return
    }
}

@discardableResult
public func writeAll(_ fd: Int32, _ data: Data, timeout: TimeInterval = 15) -> Bool {
    do {
        try writeFrame(fd, data, timeout: timeout, parentWatch: nil)
        return true
    } catch { return false }
}

// Each writer owns its descriptor for this frame. POLLOUT alone cannot guarantee
// that a large blocking write will fit, especially for the bridge's stdout pipe.
private func writeFrame(_ fd: Int32, _ data: Data, timeout: TimeInterval, parentWatch: pollfd?) throws {
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0 else { throw MCPLinkError.closed }
    let restore = flags & O_NONBLOCK == 0
    if restore, fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0 { throw MCPLinkError.closed }
    defer { if restore { _ = fcntl(fd, F_SETFL, flags) } }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    try data.withUnsafeBytes { buf in
        var off = 0
        while off < buf.count {
            try waitForIO(fd, event: Int16(POLLOUT), deadline: deadline, parentWatch: parentWatch)
            let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            guard n > 0 else { throw MCPLinkError.closed }
            off += n
        }
    }
}

public func withUnixAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let cap = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < cap else { errno = ENAMETOOLONG; return -1 }
    withUnsafeMutableBytes(of: &addr.sun_path) { p in
        p.copyBytes(from: bytes)
        p[bytes.count] = 0
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}
