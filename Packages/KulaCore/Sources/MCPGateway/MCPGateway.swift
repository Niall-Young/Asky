import Foundation
import Darwin
import CryptoKit
import Security
import os
import Contracts
import LocalStore
import ToolService
import MCPLink

/// Host-supplied snapshots for read-only MCP resources exposed by `MCPGateway`.
public struct MCPResourceContext: Sendable {
    public var settingsSnapshot: @Sendable () -> JSONValue
    public var quicklinks: @Sendable () -> JSONValue
    public var memoryIndex: @Sendable () -> String
    public var runtimeStatus: @Sendable () async -> JSONValue

    public init(
        settingsSnapshot: @escaping @Sendable () -> JSONValue = { .object([:]) },
        quicklinks: @escaping @Sendable () -> JSONValue = { .array([]) },
        memoryIndex: @escaping @Sendable () -> String = { "" },
        runtimeStatus: @escaping @Sendable () async -> JSONValue = { .object([:]) }
    ) {
        self.settingsSnapshot = settingsSnapshot
        self.quicklinks = quicklinks
        self.memoryIndex = memoryIndex
        self.runtimeStatus = runtimeStatus
    }
}

/// External MCP instances: registration, credential check, per-instance capability gating,
/// and read-only MCP resources. Every capability starts OFF for newly registered instances;
/// writes always go through native confirmation.
public struct MCPGateway: Sendable {
    /// High-sensitivity personal data sources that require explicit per-instance opt-in
    /// and are visually highlighted in MCP settings.
    public static let sensitiveSources: Set<DataSourceID> = [.memory, .clipboard, .conversations, .terminal]

    private let store: LocalStore
    private let instances: MCPInstanceStore
    private let tools: ToolService
    private let resources: MCPResourceContext

    public init(store: LocalStore, tools: ToolService, resources: MCPResourceContext = .init()) {
        self.store = store
        instances = MCPInstanceStore(store)
        self.tools = tools
        self.resources = resources
    }

    /// Creates a disabled, read-only instance with no capabilities enabled.
    /// The credential is returned once and only its hash is stored.
    public func register(name: String) throws -> (MCPInstance, credential: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ToolError(.adapterFailure, CoreLocalization.text("无法生成凭据"))
        }
        let credential = "kmcp_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let inst = MCPInstance(name: name)
        try instances.save(inst, credentialHash: Self.hash(credential))
        return (inst, credential)
    }

    public static func hash(_ credential: String) -> String {
        SHA256.hash(data: Data(credential.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Looks the instance up on every call so edits and revocation apply immediately.
    public func authenticate(_ credential: String) -> MCPInstance? {
        instances.instance(credentialHash: Self.hash(credential))
    }

    public func listTools(credential: String) async -> [ToolDefinition]? {
        guard let inst = authenticate(credential), inst.enabled else { return nil }
        return await tools.definitions(for: .mcp(instanceID: inst.id))
    }

    /// Writes from MCP always go through native confirmation (ToolService policy); client-declared
    /// confirmation fields are stripped by `ActionRequest`.
    public func call(credential: String, tool: String, arguments: JSONValue) async -> ExecutionResult {
        let requestID = UUID().uuidString
        guard let inst = authenticate(credential), inst.enabled else {
            return .failure(requestID, .permissionDenied, CoreLocalization.text("MCP 实例未启用或已撤销"), status: .rejected)
        }
        let req = ActionRequest(requestID: requestID, tool: tool, arguments: arguments,
                                origin: .mcp(instanceID: inst.id), intent: .explicitRequest)
        return await tools.submit(req)
    }

    public func listResources(credential: String) async -> [MCPResourceDescriptor]? {
        guard let inst = authenticate(credential), inst.enabled else { return nil }
        let origin = CallerOrigin.mcp(instanceID: inst.id)
        var out: [MCPResourceDescriptor] = []

        if await tools.isSourceAllowed(.askySettings, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://status",
                name: CoreLocalization.text("Asky 运行状态"),
                description: CoreLocalization.text("Asky 运行概况、各模块计数与近期使用统计"),
                mimeType: "application/json",
                source: .askySettings
            ))
            out.append(MCPResourceDescriptor(
                uri: "asky://settings",
                name: CoreLocalization.text("Asky 当前配置"),
                description: CoreLocalization.text("Asky 快捷键、指令词、数据源与通用设置快照（不含密钥）"),
                mimeType: "application/json",
                source: .askySettings
            ))
        }
        if await tools.isSourceAllowed(.notepad, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://notepad",
                name: CoreLocalization.text("Asky 记事本目录"),
                description: CoreLocalization.text("Asky 内置记事本的所有笔记索引"),
                mimeType: "application/json",
                source: .notepad
            ))
            for note in NotepadStore(store).notes().prefix(30) {
                let title = note.derivedTitle?.isEmpty == false ? note.derivedTitle! : note.id
                out.append(MCPResourceDescriptor(
                    uri: "asky://notepad/\(note.id)",
                    name: title,
                    description: CoreLocalization.text("Asky 记事本 Markdown 笔记"),
                    mimeType: "text/markdown",
                    source: .notepad
                ))
            }
        }
        if await tools.isSourceAllowed(.snippets, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://snippets",
                name: CoreLocalization.text("Asky 文本片段"),
                description: CoreLocalization.text("所有已保存的文本片段模板与关键词"),
                mimeType: "application/json",
                source: .snippets
            ))
        }
        if await tools.isSourceAllowed(.quicklinks, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://quicklinks",
                name: CoreLocalization.text("Asky 快速链接"),
                description: CoreLocalization.text("所有已配置的快速链接模板"),
                mimeType: "application/json",
                source: .quicklinks
            ))
        }
        if await tools.isSourceAllowed(.conversations, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://conversations",
                name: CoreLocalization.text("Asky 历史对话"),
                description: CoreLocalization.text("近期保存的 Asky AI 对话列表"),
                mimeType: "application/json",
                source: .conversations
            ))
        }
        if await tools.isSourceAllowed(.memory, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://memory/index",
                name: CoreLocalization.text("Asky 个人记忆索引"),
                description: CoreLocalization.text("个人记忆主索引文件内容"),
                mimeType: "text/markdown",
                source: .memory
            ))
        }
        return out
    }

    public func readResource(credential: String, uri: String) async -> Result<MCPResourceContent, ToolError> {
        guard let inst = authenticate(credential), inst.enabled else {
            return .failure(ToolError(.permissionDenied, CoreLocalization.text("MCP 实例未启用或已撤销")))
        }
        let origin = CallerOrigin.mcp(instanceID: inst.id)
        let iso = ISO8601DateFormatter()

        func encodeJSON(_ value: JSONValue) -> String {
            String(decoding: value.canonicalData(), as: UTF8.self)
        }

        if uri == "asky://status" {
            guard await tools.isSourceAllowed(.askySettings, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            var obj: [String: JSONValue] = [
                "counts": [
                    "notepadNotes": .number(Double(NotepadStore(store).notes().count)),
                    "snippets": .number(Double(SnippetStore(store).all().count)),
                    "conversations": .number(Double(ConversationStore(store).list(limit: 500).count)),
                ],
            ]
            if case .object(let extra) = await resources.runtimeStatus() {
                for (k, v) in extra { obj[k] = v }
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.object(obj))))
        }

        if uri == "asky://settings" {
            guard await tools.isSourceAllowed(.askySettings, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(resources.settingsSnapshot())))
        }

        if uri == "asky://notepad" {
            guard await tools.isSourceAllowed(.notepad, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let items: [JSONValue] = NotepadStore(store).notes().map { note in
                [
                    "id": .string(note.id),
                    "uri": .string("asky://notepad/\(note.id)"),
                    "title": .string(note.derivedTitle ?? ""),
                    "pinned": .bool(note.isPinned),
                    "updatedAt": .string(iso.string(from: note.updatedAt)),
                ]
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.array(items))))
        }

        if uri.hasPrefix("asky://notepad/") {
            guard await tools.isSourceAllowed(.notepad, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let id = String(uri.dropFirst("asky://notepad/".count))
            guard let note = NotepadStore(store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
                return .failure(ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "text/markdown", text: note.content))
        }

        if uri == "asky://snippets" {
            guard await tools.isSourceAllowed(.snippets, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let items: [JSONValue] = SnippetStore(store).all().map { item in
                [
                    "id": .string(item.id),
                    "name": .string(item.name),
                    "keyword": .string(item.normalizedKeyword),
                    "enabled": .bool(item.enabled),
                    "content": .string(item.content),
                ]
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.array(items))))
        }

        if uri == "asky://quicklinks" {
            guard await tools.isSourceAllowed(.quicklinks, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(resources.quicklinks())))
        }

        if uri == "asky://conversations" {
            guard await tools.isSourceAllowed(.conversations, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let items: [JSONValue] = ConversationStore(store).list(limit: 50).map { conv in
                [
                    "id": .string(conv.id),
                    "title": .string(conv.title),
                    "updatedAt": .string(iso.string(from: conv.updatedAt)),
                ]
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.array(items))))
        }

        if uri == "asky://memory/index" {
            guard await tools.isSourceAllowed(.memory, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "text/markdown", text: resources.memoryIndex()))
        }

        return .failure(ToolError(.targetNotFound, CoreLocalization.format("未找到资源：%@", uri)))
    }
}

/// Listens on a same-user Unix socket for bridge connections. Bounded connections and frames.
public final class MCPLinkServer: Sendable {
    public static let maxConnections = 8

    private let path: String
    private let gateway: MCPGateway
    private struct State {
        var listenFD: Int32 = -1
        var source: DispatchSourceRead?
        var connections: [Int32: Connection] = [:]
    }
    private let lifecycle = NSLock()
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "asky.mcp.link")
    private let activity = OSAllocatedUnfairLock<(inFlight: Int, last: Date)>(initialState: (0, .distantPast))

    public init(socketPath: String = MCPLink.defaultSocketPath(), gateway: MCPGateway) {
        path = socketPath
        self.gateway = gateway
    }

    deinit { stop() }

    public func start() throws {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        stopLocked()
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if path == MCPLink.defaultSocketPath() {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        let rc = withUnixAddress(path) { bind(fd, $0, $1) }
        guard rc == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            let e = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EADDRINUSE)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptPending(fd) }
        src.setCancelHandler { close(fd) }
        state.withLock { $0 = State(listenFD: fd, source: src) }
        src.activate()
    }

    /// Stops listening and removes the socket, so bridges report the app as unavailable.
    public func stop() {
        lifecycle.withLock { stopLocked() }
    }

    private func stopLocked() {
        let old = state.withLock { current in
            defer { current = State() }
            return current
        }
        guard let source = old.source else { return }
        source.cancel()
        unlink(path)
        for connection in old.connections.values { connection.stop() }
    }

    private func acceptPending(_ listenFD: Int32) {
        while true {
            let c = accept(listenFD, nil, nil)
            guard c >= 0 else { return }
            _ = fcntl(c, F_SETNOSIGPIPE, 1)
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) & ~O_NONBLOCK)
            guard Self.peerIsCurrentUser(c) else { close(c); continue }
            let connection = makeConnection(c)
            let admitted = state.withLock { s -> Bool in
                guard s.listenFD == listenFD, s.connections.count < Self.maxConnections else { return false }
                s.connections[c] = connection
                connection.start()
                return true
            }
            if !admitted { close(c) }
        }
    }

    /// True while a bridge request is being handled or one finished within `window`.
    /// Open but idle connections do not count: bridges reconnect after the app restarts.
    public func isBusy(within window: TimeInterval) -> Bool {
        activity.withLock { $0.inFlight > 0 || Date().timeIntervalSince($0.last) < window }
    }

    static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    private func makeConnection(_ fd: Int32) -> Connection {
        Connection(fd: fd, gateway: gateway, onActivity: { [weak self] began in
            self?.activity.withLock {
                $0.inFlight += began ? 1 : -1
                $0.last = Date()
            }
        }) { [weak self] in
            self?.state.withLock { $0.connections[fd] = nil }
        }
    }
}

/// One bridge connection: frames handled strictly in order on an async loop.
private final class Connection: @unchecked Sendable {
    let fd: Int32
    let gateway: MCPGateway
    let onActivity: @Sendable (Bool) -> Void
    let onClose: @Sendable () -> Void
    private var credential: String?
    private struct State {
        var source: DispatchSourceRead?
        var work: Task<Void, Never>?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(fd: Int32, gateway: MCPGateway, onActivity: @escaping @Sendable (Bool) -> Void,
         onClose: @escaping @Sendable () -> Void) {
        self.fd = fd
        self.gateway = gateway
        self.onActivity = onActivity
        self.onClose = onClose
    }

    func stop() {
        state.withLock { current in
            guard let source = current.source else { return }
            current.source = nil
            current.work?.cancel()
            // Wake blocked writes immediately. The source closes the descriptor only after
            // the suspended batch has resumed, so it cannot write to a reused descriptor.
            shutdown(fd, SHUT_RDWR)
            source.cancel()
        }
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "asky.mcp.connection"))
        let framer = ConnectionFramer()
        state.withLock { $0.source = source }
        source.setCancelHandler { [fd, onClose] in onClose(); close(fd) }
        source.setEventHandler { [self] in
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            let n = Darwin.read(fd, &bytes, bytes.count)
            if n < 0, errno == EINTR { return }
            guard n > 0 else { stop(); return }
            var oversized = false
            let lines = framer.value.push(Data(bytes[..<n])) { oversized = true }
            guard !oversized else { stop(); return }
            guard !lines.isEmpty else { return }
            // Pause reads while the batch is handled. The socket supplies backpressure.
            state.withLock { current in
                guard current.source != nil else { return }
                source.suspend()
                current.work = Task { [self] in
                    defer {
                        state.withLock { $0.work = nil }
                        source.resume()
                    }
                    for line in lines {
                        guard !Task.isCancelled else { return }
                        onActivity(true)
                        let keep = await handle(line)
                        onActivity(false)
                        if !keep { stop(); return }
                    }
                }
            }
        }
        source.activate()
    }

    // Confined to the serial read-source queue.
    private final class ConnectionFramer: @unchecked Sendable { var value = LineFramer() }

    /// Returns false to drop the connection.
    private func handle(_ line: Data) async -> Bool {
        guard let frame = try? JSONDecoder().decode(MCPLink.ClientFrame.self, from: line) else { return false }
        switch frame {
        case .hello(let version, let cred):
            guard credential == nil else { return false }
            guard version == MCPLink.version else { return reply(.denied(message: CoreLocalization.text("协议版本不匹配"))) && false }
            guard let inst = gateway.authenticate(cred), inst.enabled else {
                return reply(.denied(message: CoreLocalization.text("凭据无效或实例未启用"))) && false
            }
            credential = cred
            return reply(.welcome(instance: inst.name))
        case .listTools(let id):
            guard let cred = credential else { return false }
            guard let tools = await gateway.listTools(credential: cred) else {
                return reply(.denied(message: CoreLocalization.text("MCP 实例未启用或已撤销"))) && false
            }
            return reply(.tools(id: id, tools: tools))
        case .call(let id, let tool, let args):
            guard let cred = credential else { return false }
            return reply(.result(id: id, result: await gateway.call(credential: cred, tool: tool, arguments: args)))
        case .listResources(let id):
            guard let cred = credential else { return false }
            guard let items = await gateway.listResources(credential: cred) else {
                return reply(.denied(message: CoreLocalization.text("MCP 实例未启用或已撤销"))) && false
            }
            return reply(.resources(id: id, resources: items))
        case .readResource(let id, let uri):
            guard let cred = credential else { return false }
            switch await gateway.readResource(credential: cred, uri: uri) {
            case .success(let content):
                return reply(.resourceContent(id: id, content: content))
            case .failure(let error):
                if error.code == .permissionDenied, gateway.authenticate(cred)?.enabled != true {
                    return reply(.denied(message: error.message)) && false
                }
                return reply(.failure(id: id, message: error.message))
            }
        }
    }

    private func reply(_ f: MCPLink.ServerFrame) -> Bool {
        guard let d = try? MCPLink.encode(f) else { return false }
        if d.count - 1 > MCPLink.maxFrameBytes {
            let id: Int
            switch f {
            case .result(let request, _), .tools(let request, _), .resources(let request, _), .resourceContent(let request, _): id = request
            default: return false
            }
            return reply(.failure(id: id, message: CoreLocalization.text("模型响应超过大小上限")))
        }
        return writeAll(fd, d)
    }
}
