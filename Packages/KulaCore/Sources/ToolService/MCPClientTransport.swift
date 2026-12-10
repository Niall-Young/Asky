import Foundation
import Contracts

/// Result of an MCP `initialize` handshake.
public struct MCPInitializeInfo: Sendable, Equatable {
    public var protocolVersion: String
    public var serverName: String?
    public var serverVersion: String?
    public var instructions: String?
    public var supportsResources: Bool

    public init(
        protocolVersion: String,
        serverName: String? = nil,
        serverVersion: String? = nil,
        instructions: String? = nil,
        supportsResources: Bool = false
    ) {
        self.protocolVersion = protocolVersion
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.instructions = instructions
        self.supportsResources = supportsResources
    }
}

/// Decoded result of an MCP `tools/call` invocation.
public struct MCPToolCallOutput: Sendable, Equatable {
    public var output: JSONValue
    public var isError: Bool
    public var errorMessage: String?

    public init(output: JSONValue, isError: Bool, errorMessage: String? = nil) {
        self.output = output
        self.isError = isError
        self.errorMessage = errorMessage
    }
}

/// Abstract session for communicating with a single MCP server (stdio or HTTP/SSE).
public protocol MCPClientSession: Sendable {
    var isAlive: Bool { get async }
    func initialize() async throws -> MCPInitializeInfo
    func listTools() async throws -> [MCPDiscoveredTool]
    func callTool(name: String, arguments: JSONValue) async throws -> MCPToolCallOutput
    func listResources() async throws -> [MCPDiscoveredResource]
    func readResource(uri: String) async throws -> JSONValue
    func close() async
}

public extension MCPClientSession {
    func listResources() async throws -> [MCPDiscoveredResource] { [] }
    func readResource(uri: String) async throws -> JSONValue {
        throw ToolError(.unavailable, CoreLocalization.text("该 MCP 服务不支持读取资源"))
    }
}

/// Shared JSON-RPC 2.0 / MCP protocol helpers used by both stdio and HTTP/SSE transports.
enum MCPClientProtocol {
    static let protocolVersion = "2025-06-18"
    static let fallbackProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let clientName = "Asky"
    static let clientVersion = "1.0.0"
    static let maxOutputBytes = 512 * 1024
    static let maxPaginationPages = 20

    static func request(id: Int, method: String, params: JSONValue? = nil) -> JSONValue {
        var obj: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "id": .number(Double(id)),
            "method": .string(method),
        ]
        if let params { obj["params"] = params }
        return .object(obj)
    }

    static func notification(method: String, params: JSONValue? = nil) -> JSONValue {
        var obj: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "method": .string(method),
        ]
        if let params { obj["params"] = params }
        return .object(obj)
    }

    static func initializeParams(protocolVersion: String = MCPClientProtocol.protocolVersion) -> JSONValue {
        [
            "protocolVersion": .string(protocolVersion),
            "capabilities": [
                "roots": ["listChanged": false],
            ],
            "clientInfo": [
                "name": .string(clientName),
                "version": .string(clientVersion),
            ],
        ]
    }

    static func shouldRetryInitializeWithOlderVersion(_ error: Error) -> Bool {
        guard let toolError = error as? ToolError else { return false }
        let msg = toolError.message.lowercased()
        return msg.contains("protocol") && (msg.contains("version") || msg.contains("unsupported"))
    }

    static func matchesID(_ message: JSONValue, expected: Int) -> Bool {
        guard let id = message["id"] else { return false }
        if let num = id.numberValue {
            return Int(num) == expected && num.rounded() == num
        }
        if let str = id.stringValue {
            return str == String(expected)
        }
        return false
    }

    static func serverRequestReply(for message: JSONValue) -> JSONValue? {
        guard let method = message["method"]?.stringValue,
              let reqID = message["id"], reqID != .null else {
            return nil
        }
        switch method {
        case "ping":
            return ["jsonrpc": "2.0", "id": reqID, "result": [:]]
        case "roots/list":
            return ["jsonrpc": "2.0", "id": reqID, "result": ["roots": []]]
        default:
            return nil
        }
    }

    static func extractResult(from message: JSONValue) throws -> JSONValue {
        if let error = message["error"], error != .null {
            let msg = error["message"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = error["code"]?.numberValue.map { Int($0) }
            let detail: String
            if let msg, !msg.isEmpty {
                detail = msg
            } else if let code {
                detail = "JSON-RPC error \(code)"
            } else {
                detail = CoreLocalization.text("MCP 服务返回错误")
            }
            throw ToolError(.adapterFailure, detail)
        }
        guard let result = message["result"] else {
            throw ToolError(.protocolError, CoreLocalization.text("MCP 响应缺少 result 字段"))
        }
        return result
    }

    static func parseInitializeResult(_ result: JSONValue) -> MCPInitializeInfo {
        let negotiated = result["protocolVersion"]?.stringValue ?? protocolVersion
        let info = result["serverInfo"]
        let serverName = info?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverVersion = info?["version"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = result["instructions"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resourcesCap = result["capabilities"]?["resources"]
        let supportsResources = resourcesCap != nil && resourcesCap != .null
        return MCPInitializeInfo(
            protocolVersion: negotiated,
            serverName: serverName?.isEmpty == false ? serverName : nil,
            serverVersion: serverVersion?.isEmpty == false ? serverVersion : nil,
            instructions: instructions?.isEmpty == false ? String(instructions!.prefix(16_384)) : nil,
            supportsResources: supportsResources
        )
    }

    static func parseToolsListResult(_ result: JSONValue) -> (tools: [MCPDiscoveredTool], nextCursor: String?) {
        let rawTools = result["tools"]?.arrayValue ?? []
        var tools: [MCPDiscoveredTool] = []
        tools.reserveCapacity(rawTools.count)
        for item in rawTools {
            guard let name = item["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            let title = item["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let description = (item["description"]?.stringValue
                ?? title
                ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
            let schema = MCPToolNaming.normalizeInputSchema(item["inputSchema"] ?? [:])
            let annotations = item["annotations"]
            tools.append(MCPDiscoveredTool(
                name: name,
                title: title?.isEmpty == false ? title : nil,
                description: description.isEmpty ? name : description,
                inputSchema: schema,
                readOnlyHint: annotations?["readOnlyHint"]?.boolValue,
                destructiveHint: annotations?["destructiveHint"]?.boolValue,
                idempotentHint: annotations?["idempotentHint"]?.boolValue,
                openWorldHint: annotations?["openWorldHint"]?.boolValue
            ))
        }
        let cursor = result["nextCursor"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (tools, cursor?.isEmpty == false ? cursor : nil)
    }

    static func parseResourcesListResult(_ result: JSONValue) -> (resources: [MCPDiscoveredResource], nextCursor: String?) {
        let raw = result["resources"]?.arrayValue ?? []
        var resources: [MCPDiscoveredResource] = []
        resources.reserveCapacity(raw.count)
        for item in raw {
            guard let uri = item["uri"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !uri.isEmpty else { continue }
            let name = (item["name"]?.stringValue ?? uri).trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = item["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let mime = item["mimeType"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            resources.append(MCPDiscoveredResource(
                uri: uri,
                name: name.isEmpty ? uri : name,
                description: desc?.isEmpty == false ? desc : nil,
                mimeType: mime?.isEmpty == false ? mime : nil
            ))
        }
        let cursor = result["nextCursor"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (resources, cursor?.isEmpty == false ? cursor : nil)
    }

    static func parseReadResourceResult(_ result: JSONValue) -> JSONValue {
        let contents = result["contents"]?.arrayValue ?? []
        var textParts: [String] = []
        var items: [JSONValue] = []
        for entry in contents {
            let uri = entry["uri"]?.stringValue ?? ""
            let mime = entry["mimeType"]?.stringValue
            if let text = entry["text"]?.stringValue {
                textParts.append(text)
                var obj: [String: JSONValue] = ["uri": .string(uri), "text": .string(truncateUTF8(text, maxBytes: maxOutputBytes / 2))]
                if let mime { obj["mimeType"] = .string(mime) }
                items.append(.object(obj))
            } else if let blob = entry["blob"]?.stringValue {
                let label = "[\(mime ?? "application/octet-stream") blob, \(blob.count) base64 chars]"
                textParts.append(label)
                var obj: [String: JSONValue] = ["uri": .string(uri), "mimeType": .string(mime ?? "application/octet-stream"), "omittedBlob": true]
                if blob.count <= 16_384 { obj["blob"] = .string(blob); obj.removeValue(forKey: "omittedBlob") }
                items.append(.object(obj))
            } else {
                items.append(entry)
            }
        }
        var payload: [String: JSONValue] = ["contents": .array(items)]
        let joined = textParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
            payload["text"] = .string(truncateUTF8(joined, maxBytes: maxOutputBytes / 2))
        }
        return boundJSONOutput(.object(payload), fallbackText: joined)
    }

    static func parseToolCallResult(_ result: JSONValue) -> MCPToolCallOutput {
        let isError = result["isError"]?.boolValue == true
        let contentItems = result["content"]?.arrayValue ?? []
        var textParts: [String] = []
        var normalizedItems: [JSONValue] = []

        for item in contentItems {
            let type = item["type"]?.stringValue ?? "text"
            switch type {
            case "text":
                if let text = item["text"]?.stringValue {
                    textParts.append(text)
                    normalizedItems.append(["type": "text", "text": .string(text)])
                }
            case "resource":
                if let resource = item["resource"] {
                    if let text = resource["text"]?.stringValue {
                        textParts.append(text)
                    } else if let uri = resource["uri"]?.stringValue {
                        textParts.append(uri)
                    }
                    normalizedItems.append(item)
                }
            case "resource_link":
                let label = item["name"]?.stringValue ?? item["uri"]?.stringValue ?? ""
                if !label.isEmpty { textParts.append(label) }
                normalizedItems.append(item)
            case "image":
                let mime = item["mimeType"]?.stringValue ?? "image/png"
                textParts.append("[\(mime)]")
                var summary: [String: JSONValue] = ["type": "image", "mimeType": .string(mime)]
                if let data = item["data"]?.stringValue {
                    if data.count <= 32_768 {
                        summary["data"] = .string(data)
                    } else {
                        summary["omitted"] = true
                        summary["base64Length"] = .number(Double(data.count))
                    }
                }
                normalizedItems.append(.object(summary))
            case "audio":
                let mime = item["mimeType"]?.stringValue ?? "audio"
                textParts.append("[\(mime)]")
                normalizedItems.append(["type": "audio", "mimeType": .string(mime), "omitted": true])
            default:
                normalizedItems.append(item)
            }
        }

        let joinedText = textParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: JSONValue] = [:]
        if !joinedText.isEmpty {
            payload["text"] = .string(truncateUTF8(joinedText, maxBytes: maxOutputBytes / 2))
        }
        if let structured = result["structuredContent"], structured != .null {
            let structuredBytes = structured.canonicalData().count
            if structuredBytes <= maxOutputBytes / 2 {
                payload["structuredContent"] = structured
            }
        }
        if !normalizedItems.isEmpty && payload["text"] == nil && payload["structuredContent"] == nil {
            payload["content"] = .array(normalizedItems)
        }
        if payload.isEmpty {
            payload["result"] = result
        }

        let finalOutput = boundJSONOutput(.object(payload), fallbackText: joinedText)
        let errorMessage: String?
        if isError {
            errorMessage = joinedText.isEmpty ? CoreLocalization.text("MCP 工具执行失败") : String(joinedText.prefix(1000))
        } else {
            errorMessage = nil
        }
        return MCPToolCallOutput(output: finalOutput, isError: isError, errorMessage: errorMessage)
    }

    private static func boundJSONOutput(_ value: JSONValue, fallbackText: String) -> JSONValue {
        if value.canonicalData().count <= maxOutputBytes {
            return value
        }
        let clipped = truncateUTF8(fallbackText, maxBytes: maxOutputBytes - 512)
        return [
            "text": .string(clipped),
            "truncated": true,
        ]
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        let data = Data(text.utf8)
        guard data.count > maxBytes else { return text }
        var end = maxBytes
        while end > 0 && (data[end] & 0xC0) == 0x80 {
            end -= 1
        }
        return String(decoding: data[..<end], as: UTF8.self) + "\n…(truncated)"
    }
}

// MARK: - Stdio Transport

/// Persistent stdio MCP client session backed by a managed child process and process-group teardown.
public actor MCPStdioClientSession: MCPClientSession {
    private let config: MCPServerConfig
    private let requestTimeout: TimeInterval
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var control: PluginProcessControl?
    private var readBuffer = Data()
    private var nextID = 0
    private var initialized = false
    private let stderrLog = StderrTailBuffer()

    public init(config: MCPServerConfig, requestTimeout: TimeInterval = 45) {
        self.config = config
        self.requestTimeout = requestTimeout
    }

    public var isAlive: Bool {
        guard let process, process.isRunning, initialized else { return false }
        return true
    }

    public func initialize() async throws -> MCPInitializeInfo {
        var lastError: Error?
        for version in MCPClientProtocol.fallbackProtocolVersions {
            try ensureLaunched()
            do {
                let response = try await sendRequest(
                    method: "initialize",
                    params: MCPClientProtocol.initializeParams(protocolVersion: version)
                )
                let result = try MCPClientProtocol.extractResult(from: response)
                let info = MCPClientProtocol.parseInitializeResult(result)
                try await sendNotification(method: "notifications/initialized")
                initialized = true
                return info
            } catch {
                lastError = error
                if MCPClientProtocol.shouldRetryInitializeWithOlderVersion(error) {
                    continue
                }
                throw error
            }
        }
        throw lastError ?? ToolError(.adapterFailure, CoreLocalization.text("MCP 初始化失败"))
    }

    public func listTools() async throws -> [MCPDiscoveredTool] {
        if !initialized { _ = try await initialize() }
        var collected: [MCPDiscoveredTool] = []
        var cursor: String?
        for _ in 0..<MCPClientProtocol.maxPaginationPages {
            let params: JSONValue? = cursor.map { ["cursor": .string($0)] }
            let response = try await sendRequest(method: "tools/list", params: params)
            let result = try MCPClientProtocol.extractResult(from: response)
            let page = MCPClientProtocol.parseToolsListResult(result)
            collected.append(contentsOf: page.tools)
            guard let next = page.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return collected
    }

    public func callTool(name: String, arguments: JSONValue) async throws -> MCPToolCallOutput {
        if !initialized { _ = try await initialize() }
        let argsObj: JSONValue = arguments.objectValue != nil ? arguments : [:]
        let response = try await sendRequest(
            method: "tools/call",
            params: ["name": .string(name), "arguments": argsObj]
        )
        let result = try MCPClientProtocol.extractResult(from: response)
        return MCPClientProtocol.parseToolCallResult(result)
    }

    public func listResources() async throws -> [MCPDiscoveredResource] {
        if !initialized { _ = try await initialize() }
        var collected: [MCPDiscoveredResource] = []
        var cursor: String?
        for _ in 0..<MCPClientProtocol.maxPaginationPages {
            let params: JSONValue? = cursor.map { ["cursor": .string($0)] }
            let response = try await sendRequest(method: "resources/list", params: params)
            let result = try MCPClientProtocol.extractResult(from: response)
            let page = MCPClientProtocol.parseResourcesListResult(result)
            collected.append(contentsOf: page.resources)
            guard let next = page.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return collected
    }

    public func readResource(uri: String) async throws -> JSONValue {
        if !initialized { _ = try await initialize() }
        let response = try await sendRequest(method: "resources/read", params: ["uri": .string(uri)])
        let result = try MCPClientProtocol.extractResult(from: response)
        return MCPClientProtocol.parseReadResourceResult(result)
    }

    public func close() async {
        initialized = false
        readBuffer.removeAll(keepingCapacity: false)
        if let stdin = stdinPipe {
            try? stdin.fileHandleForWriting.close()
        }
        control?.cancel()
        control = nil
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
    }

    // MARK: Process Lifecycle

    private func ensureLaunched() throws {
        if let process, process.isRunning { return }
        guard let rawCommand = config.command?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCommand.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请填写本地启动命令"))
        }
        let env = Self.resolvedEnvironment(overrides: config.environment)
        let executablePath = try Self.resolveExecutable(rawCommand, pathEnv: env["PATH"] ?? "")

        let proc = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        proc.executableURL = URL(filePath: executablePath)
        proc.arguments = config.arguments
        proc.environment = env
        if let cwd = config.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines), !cwd.isEmpty {
            let expanded = (cwd as NSString).expandingTildeInPath
            let url = URL(filePath: expanded)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("工作目录不存在：%@", cwd))
            }
            proc.currentDirectoryURL = url
        }
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr

        let procControl = PluginProcessControl()
        try procControl.launch(proc)

        let stderrBuffer = stderrLog
        stderrBuffer.clear()
        let errHandle = stderr.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = errHandle.availableData
                if chunk.isEmpty { break }
                stderrBuffer.append(chunk)
            }
        }

        self.process = proc
        self.stdinPipe = stdin
        self.stdoutPipe = stdout
        self.control = procControl
        self.readBuffer = Data()
        self.initialized = false
    }

    private func sendNotification(method: String, params: JSONValue? = nil) async throws {
        guard let stdinPipe, let control else {
            throw ToolError(.unavailable, CoreLocalization.text("MCP 进程未启动"))
        }
        var raw = MCPClientProtocol.notification(method: method, params: params).canonicalData()
        raw.append(0x0A)
        let data = raw
        let writer = stdinPipe.fileHandleForWriting
        let timeout = requestTimeout
        try await runIO(control: control, timeout: timeout) { child in
            try PluginPipe.write(data, to: writer, control: child)
        }
    }

    private func sendRequest(method: String, params: JSONValue? = nil) async throws -> JSONValue {
        guard let stdinPipe, let stdoutPipe, let control else {
            throw ToolError(.unavailable, CoreLocalization.text("MCP 进程未启动"))
        }
        nextID += 1
        let requestID = nextID
        var rawOutbound = MCPClientProtocol.request(id: requestID, method: method, params: params).canonicalData()
        rawOutbound.append(0x0A)
        let outbound = rawOutbound

        let writer = stdinPipe.fileHandleForWriting
        let reader = stdoutPipe.fileHandleForReading
        let initialBuffer = readBuffer
        let stderrBuffer = stderrLog
        let timeout = requestTimeout

        do {
            let (response, remainingBuffer) = try await runIO(control: control, timeout: timeout) { child -> (JSONValue, Data) in
                try PluginPipe.write(outbound, to: writer, control: child)
                var buf = initialBuffer
                while true {
                    if let newline = buf.firstIndex(of: 0x0A) {
                        let line = buf[..<newline]
                        buf.removeSubrange(...newline)
                        let trimmed = Self.trimLine(Data(line))
                        guard !trimmed.isEmpty, trimmed.first == UInt8(ascii: "{") else { continue }
                        guard let msg = try? JSONDecoder().decode(JSONValue.self, from: trimmed) else { continue }
                        if let reply = MCPClientProtocol.serverRequestReply(for: msg) {
                            var replyData = reply.canonicalData()
                            replyData.append(0x0A)
                            try? PluginPipe.write(replyData, to: writer, control: child)
                            continue
                        }
                        if MCPClientProtocol.matchesID(msg, expected: requestID) {
                            return (msg, buf)
                        }
                        continue
                    }
                    let chunk = try PluginPipe.read(reader, control: child)
                    if chunk.isEmpty {
                        let detail = stderrBuffer.snapshot()
                        let message = detail.isEmpty
                            ? CoreLocalization.text("MCP 服务进程已意外退出")
                            : CoreLocalization.format("MCP 服务进程已退出：%@", detail)
                        throw ToolError(.adapterFailure, message)
                    }
                    guard buf.count + chunk.count <= 4 * 1024 * 1024 else {
                        throw ToolError(.protocolError, CoreLocalization.text("MCP 响应超过大小上限"))
                    }
                    buf.append(chunk)
                }
            }
            readBuffer = remainingBuffer
            return response
        } catch {
            await close()
            throw error
        }
    }

    private func runIO<T: Sendable>(
        control: PluginProcessControl,
        timeout: TimeInterval,
        operation: @escaping @Sendable (PluginProcessControl) throws -> T
    ) async throws -> T {
        let ioControl = PluginProcessControl()
        let timer = DispatchWorkItem { ioControl.cancel(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try control.check()
                return try operation(ioControl)
            }.value
        } onCancel: {
            ioControl.cancel()
        }
    }

    private static func trimLine(_ data: Data) -> Data {
        var slice = data
        while let last = slice.last, last == 0x0D || last == 0x20 || last == 0x09 {
            slice.removeLast()
        }
        while let first = slice.first, first == 0x20 || first == 0x09 {
            slice.removeFirst()
        }
        return slice
    }

    static func resolvedEnvironment(overrides: [String: String]) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        let home = current["HOME"] ?? NSHomeDirectory()
        var pathParts: [String] = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.volta/bin",
            "\(home)/.bun/bin",
            "\(home)/.deno/bin",
            "\(home)/.cargo/bin",
            "\(home)/.pyenv/shims",
            "\(home)/.asdf/shims",
            "\(home)/.local/share/mise/shims",
            "\(home)/.fnm/current/bin",
        ]
        // Include newest nvm node bin if present (common on macOS developer machines).
        let nvmVersions = URL(filePath: "\(home)/.nvm/versions/node")
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: nvmVersions.path) {
            for version in entries.sorted().reversed() {
                let binPath = nvmVersions.appending(path: version).appending(path: "bin").path
                if FileManager.default.fileExists(atPath: binPath) {
                    pathParts.append(binPath)
                    break
                }
            }
        }
        if let inherited = current["PATH"], !inherited.isEmpty {
            pathParts.append(contentsOf: inherited.split(separator: ":").map(String.init))
        }
        pathParts.append(contentsOf: ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        var seen: Set<String> = []
        let mergedPath = pathParts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")

        var env: [String: String] = [
            "PATH": mergedPath,
            "HOME": home,
            "TMPDIR": current["TMPDIR"] ?? NSTemporaryDirectory(),
            "LANG": current["LANG"] ?? "en_US.UTF-8",
            "USER": current["USER"] ?? NSUserName(),
        ]
        for proxyKey in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
                         "http_proxy", "https_proxy", "all_proxy", "no_proxy",
                         "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS"] {
            if let value = current[proxyKey], !value.isEmpty {
                env[proxyKey] = value
            }
        }
        for (key, value) in overrides {
            env[key] = value
        }
        return env
    }

    static func resolveExecutable(_ rawCommand: String, pathEnv: String) throws -> String {
        let expanded = (rawCommand as NSString).expandingTildeInPath
        if expanded.contains("/") {
            guard FileManager.default.isExecutableFile(atPath: expanded) else {
                throw ToolError(.unavailable, CoreLocalization.format("未找到可执行程序：%@", rawCommand))
            }
            return expanded
        }
        for dir in pathEnv.split(separator: ":") {
            let candidate = "\(dir)/\(expanded)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        throw ToolError(.unavailable, CoreLocalization.format("未找到可执行程序：%@", rawCommand))
    }
}

private final class StderrTailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit = 4096

    func clear() {
        lock.withLock { data.removeAll(keepingCapacity: false) }
    }

    func append(_ chunk: Data) {
        lock.withLock {
            data.append(chunk)
            if data.count > limit {
                data.removeFirst(data.count - limit)
            }
        }
    }

    func snapshot() -> String {
        lock.withLock {
            String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

// MARK: - Streamable HTTP + Legacy SSE Transport (with OAuth 2.1)

/// Remote MCP client session supporting Streamable HTTP (2025-03-26+), Legacy HTTP+SSE (2024-11-05),
/// and automatic OAuth 2.1 Bearer injection, reactive token refresh, and 401/403 challenge propagation.
public actor MCPHTTPClientSession: MCPClientSession {
    private enum Mode {
        case streamableHTTP
        case legacySSE
    }

    private enum InternalError: Error {
        case fallbackToLegacySSE
        case sessionExpired
    }

    private let config: MCPServerConfig
    private let endpointURL: URL
    private let session: URLSession
    private let oauth: MCPOAuthCoordinator?
    private let requestTimeout: TimeInterval

    private var mode: Mode = .streamableHTTP
    private var negotiatedProtocolVersion = MCPClientProtocol.protocolVersion
    private var sessionID: String?
    private var initialized = false
    private var nextID = 0

    // Legacy SSE state
    private var sseTask: Task<Void, Never>?
    private var sseMessageURL: URL?
    private var sseEndpointWaiters: [CheckedContinuation<URL, Error>] = []
    private var sseResponseWaiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var sseBufferedResponses: [Int: JSONValue] = [:]
    private var sseFailure: Error?

    public init(
        config: MCPServerConfig,
        session: URLSession? = nil,
        oauth: MCPOAuthCoordinator? = nil,
        requestTimeout: TimeInterval = 45
    ) throws {
        guard let rawURL = config.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请填写有效的 http 或 https 服务地址"))
        }
        self.config = config
        self.endpointURL = url
        self.oauth = oauth
        self.requestTimeout = requestTimeout
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = requestTimeout
            cfg.timeoutIntervalForResource = max(requestTimeout * 2, 120)
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: cfg)
        }
    }

    public var isAlive: Bool {
        switch mode {
        case .streamableHTTP:
            return initialized
        case .legacySSE:
            return initialized && sseTask != nil && sseFailure == nil
        }
    }

    public func initialize() async throws -> MCPInitializeInfo {
        sessionID = nil
        initialized = false
        if config.preferLegacySSE {
            return try await initializeLegacySSE()
        }
        mode = .streamableHTTP
        do {
            var lastError: Error?
            for version in MCPClientProtocol.fallbackProtocolVersions {
                do {
                    let response = try await sendStreamableRequest(
                        method: "initialize",
                        params: MCPClientProtocol.initializeParams(protocolVersion: version),
                        allowLegacyFallback: true,
                        includeProtocolHeader: false
                    )
                    let result = try MCPClientProtocol.extractResult(from: response)
                    let info = MCPClientProtocol.parseInitializeResult(result)
                    negotiatedProtocolVersion = info.protocolVersion
                    try await sendStreamableNotification(method: "notifications/initialized")
                    initialized = true
                    return info
                } catch InternalError.fallbackToLegacySSE {
                    throw InternalError.fallbackToLegacySSE
                } catch {
                    lastError = error
                    if MCPClientProtocol.shouldRetryInitializeWithOlderVersion(error) {
                        continue
                    }
                    throw error
                }
            }
            throw lastError ?? ToolError(.adapterFailure, CoreLocalization.text("MCP 初始化失败"))
        } catch InternalError.fallbackToLegacySSE {
            return try await initializeLegacySSE()
        }
    }

    public func listTools() async throws -> [MCPDiscoveredTool] {
        if !initialized { _ = try await initialize() }
        var collected: [MCPDiscoveredTool] = []
        var cursor: String?
        for _ in 0..<MCPClientProtocol.maxPaginationPages {
            let params: JSONValue? = cursor.map { ["cursor": .string($0)] }
            let response = try await sendRPC(method: "tools/list", params: params)
            let result = try MCPClientProtocol.extractResult(from: response)
            let page = MCPClientProtocol.parseToolsListResult(result)
            collected.append(contentsOf: page.tools)
            guard let next = page.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return collected
    }

    public func callTool(name: String, arguments: JSONValue) async throws -> MCPToolCallOutput {
        if !initialized { _ = try await initialize() }
        let argsObj: JSONValue = arguments.objectValue != nil ? arguments : [:]
        let response = try await sendRPC(
            method: "tools/call",
            params: ["name": .string(name), "arguments": argsObj]
        )
        let result = try MCPClientProtocol.extractResult(from: response)
        return MCPClientProtocol.parseToolCallResult(result)
    }

    public func listResources() async throws -> [MCPDiscoveredResource] {
        if !initialized { _ = try await initialize() }
        var collected: [MCPDiscoveredResource] = []
        var cursor: String?
        for _ in 0..<MCPClientProtocol.maxPaginationPages {
            let params: JSONValue? = cursor.map { ["cursor": .string($0)] }
            let response = try await sendRPC(method: "resources/list", params: params)
            let result = try MCPClientProtocol.extractResult(from: response)
            let page = MCPClientProtocol.parseResourcesListResult(result)
            collected.append(contentsOf: page.resources)
            guard let next = page.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return collected
    }

    public func readResource(uri: String) async throws -> JSONValue {
        if !initialized { _ = try await initialize() }
        let response = try await sendRPC(method: "resources/read", params: ["uri": .string(uri)])
        let result = try MCPClientProtocol.extractResult(from: response)
        return MCPClientProtocol.parseReadResourceResult(result)
    }

    public func close() async {
        if mode == .streamableHTTP, let sid = sessionID {
            var req = URLRequest(url: endpointURL)
            req.httpMethod = "DELETE"
            req.timeoutInterval = 5
            await applyHeaders(to: &req)
            req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
            req.setValue(negotiatedProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            _ = try? await session.data(for: req)
        }
        teardownSSE(error: CancellationError())
        sessionID = nil
        initialized = false
        session.invalidateAndCancel()
    }

    // MARK: Unified RPC Dispatch

    private func sendRPC(method: String, params: JSONValue?) async throws -> JSONValue {
        switch mode {
        case .streamableHTTP:
            do {
                return try await sendStreamableRequest(
                    method: method,
                    params: params,
                    allowLegacyFallback: false,
                    includeProtocolHeader: true
                )
            } catch InternalError.sessionExpired {
                _ = try await initialize()
                return try await sendStreamableRequest(
                    method: method,
                    params: params,
                    allowLegacyFallback: false,
                    includeProtocolHeader: true
                )
            }
        case .legacySSE:
            return try await sendLegacySSERequest(method: method, params: params)
        }
    }

    // MARK: Streamable HTTP

    private func sendStreamableNotification(method: String, params: JSONValue? = nil, retriedAuth: Bool = false) async throws {
        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = requestTimeout
        await applyHeaders(to: &req)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue(negotiatedProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID { req.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        req.httpBody = MCPClientProtocol.notification(method: method, params: params).canonicalData()
        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse {
            captureSessionID(from: http)
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 401 || http.statusCode == 403 {
                    if !retriedAuth, http.statusCode == 401, await trySilentRefresh() {
                        try await sendStreamableNotification(method: method, params: params, retriedAuth: true)
                        return
                    }
                    throw await makeAuthError(from: http)
                }
                return
            }
        }
    }

    private func sendStreamableRequest(
        method: String,
        params: JSONValue?,
        allowLegacyFallback: Bool,
        includeProtocolHeader: Bool,
        retriedAuth: Bool = false
    ) async throws -> JSONValue {
        nextID += 1
        let requestID = nextID
        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = requestTimeout
        await applyHeaders(to: &req)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if includeProtocolHeader {
            req.setValue(negotiatedProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        if let sessionID { req.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        req.httpBody = MCPClientProtocol.request(id: requestID, method: method, params: params).canonicalData()

        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ToolError(.protocolError, CoreLocalization.text("MCP 服务器返回了无效的 HTTP 响应"))
        }
        captureSessionID(from: http)

        if http.statusCode == 401 {
            if !retriedAuth, await trySilentRefresh() {
                return try await sendStreamableRequest(
                    method: method,
                    params: params,
                    allowLegacyFallback: allowLegacyFallback,
                    includeProtocolHeader: includeProtocolHeader,
                    retriedAuth: true
                )
            }
            throw await makeAuthError(from: http)
        }
        if http.statusCode == 403 {
            let challenge = WWWAuthenticateChallenge.parse(http.value(forHTTPHeaderField: "WWW-Authenticate"))
            if challenge?.error == "insufficient_scope" || challenge?.scope != nil || challenge?.resourceMetadataURL != nil {
                throw await makeAuthError(from: http)
            }
        }

        if allowLegacyFallback && [400, 404, 405, 406, 501].contains(http.statusCode) {
            throw InternalError.fallbackToLegacySSE
        }
        if !allowLegacyFallback && http.statusCode == 404 && sessionID != nil {
            sessionID = nil
            initialized = false
            throw InternalError.sessionExpired
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard (200..<300).contains(http.statusCode) else {
            let bodySnippet = await readBoundedBodyText(from: bytes, limit: 512)
            if http.statusCode == 403 {
                throw ToolError(.permissionDenied, CoreLocalization.format("MCP 认证失败（HTTP %d）", http.statusCode))
            }
            let detail = bodySnippet.isEmpty
                ? CoreLocalization.format("MCP 服务器返回错误（HTTP %d）", http.statusCode)
                : CoreLocalization.format("MCP 服务器返回错误（HTTP %d）：%@", http.statusCode, bodySnippet)
            throw ToolError(.adapterFailure, detail)
        }

        if contentType.contains("text/event-stream") {
            return try await readSSEMatch(from: bytes, expectedID: requestID)
        }

        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > 4 * 1024 * 1024 {
                throw ToolError(.protocolError, CoreLocalization.text("MCP 响应超过大小上限"))
            }
        }
        guard !data.isEmpty else {
            throw ToolError(.protocolError, CoreLocalization.text("MCP 服务器返回了空响应"))
        }
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        if let match = extractMatchingResponse(from: decoded, expectedID: requestID) {
            return match
        }
        return decoded
    }

    private func readSSEMatch(from bytes: URLSession.AsyncBytes, expectedID: Int) async throws -> JSONValue {
        var parser = SSELineParser()
        var lineBuffer = Data()
        for try await byte in bytes {
            if byte == 0x0A {
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                if let event = parser.feed(line: line),
                   let match = parseSSEResponse(event, expectedID: expectedID) {
                    return match
                }
            } else {
                lineBuffer.append(byte)
                if lineBuffer.count > 4 * 1024 * 1024 {
                    throw ToolError(.protocolError, CoreLocalization.text("MCP 响应超过大小上限"))
                }
            }
        }
        if !lineBuffer.isEmpty {
            let line = String(decoding: lineBuffer, as: UTF8.self)
            if let event = parser.feed(line: line),
               let match = parseSSEResponse(event, expectedID: expectedID) {
                return match
            }
        }
        if let trailing = parser.finish(),
           let match = parseSSEResponse(trailing, expectedID: expectedID) {
            return match
        }
        throw ToolError(.protocolError, CoreLocalization.text("MCP 流式响应中未找到对应的结果"))
    }

    private func parseSSEResponse(_ event: SSEEvent, expectedID: Int) -> JSONValue? {
        guard let data = event.data.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return nil
        }
        return extractMatchingResponse(from: decoded, expectedID: expectedID)
    }

    private func extractMatchingResponse(from value: JSONValue, expectedID: Int) -> JSONValue? {
        if MCPClientProtocol.matchesID(value, expected: expectedID) {
            return value
        }
        if let arr = value.arrayValue {
            return arr.first { MCPClientProtocol.matchesID($0, expected: expectedID) }
        }
        return nil
    }

    private func readBoundedBodyText(from bytes: URLSession.AsyncBytes, limit: Int) async -> String {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
        } catch { }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func captureSessionID(from response: HTTPURLResponse) {
        if let sid = response.value(forHTTPHeaderField: "Mcp-Session-Id"),
           !sid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sessionID = sid.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: Legacy HTTP+SSE (2024-11-05)

    private func initializeLegacySSE(retriedAuth: Bool = false) async throws -> MCPInitializeInfo {
        teardownSSE(error: nil)
        mode = .legacySSE
        sseFailure = nil
        sseMessageURL = nil
        do {
            await startSSEStream()
            _ = try await waitForSSEEndpoint()
            let response = try await sendLegacySSERequest(
                method: "initialize",
                params: MCPClientProtocol.initializeParams(protocolVersion: "2024-11-05")
            )
            let result = try MCPClientProtocol.extractResult(from: response)
            let info = MCPClientProtocol.parseInitializeResult(result)
            negotiatedProtocolVersion = info.protocolVersion
            try await sendLegacySSENotification(method: "notifications/initialized")
            initialized = true
            return info
        } catch let authErr as MCPAuthChallengeError where authErr.statusCode == 401 && !retriedAuth {
            if await trySilentRefresh() {
                return try await initializeLegacySSE(retriedAuth: true)
            }
            throw authErr
        }
    }

    private func startSSEStream() async {
        var req = URLRequest(url: endpointURL)
        req.httpMethod = "GET"
        req.timeoutInterval = max(requestTimeout * 4, 300)
        await applyHeaders(to: &req)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        sseTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (bytes, response) = try await self.session.bytes(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    let error: Error
                    if http.statusCode == 401 {
                        error = await self.makeAuthError(from: http)
                    } else if http.statusCode == 403 {
                        let challenge = WWWAuthenticateChallenge.parse(http.value(forHTTPHeaderField: "WWW-Authenticate"))
                        if challenge?.error == "insufficient_scope" || challenge?.scope != nil || challenge?.resourceMetadataURL != nil {
                            error = await self.makeAuthError(from: http)
                        } else {
                            error = ToolError(.permissionDenied, CoreLocalization.format("MCP 认证失败（HTTP %d）", http.statusCode))
                        }
                    } else {
                        error = ToolError(.adapterFailure, CoreLocalization.format("MCP SSE 连接失败（HTTP %d）", http.statusCode))
                    }
                    await self.handleSSEClosed(error: error)
                    return
                }
                var parser = SSELineParser()
                var lineBuffer = Data()
                for try await byte in bytes {
                    if byte == 0x0A {
                        let line = String(decoding: lineBuffer, as: UTF8.self)
                        lineBuffer.removeAll(keepingCapacity: true)
                        if let event = parser.feed(line: line) {
                            await self.handleSSEEvent(event)
                        }
                    } else {
                        lineBuffer.append(byte)
                        if lineBuffer.count > 4 * 1024 * 1024 {
                            await self.handleSSEClosed(error: ToolError(.protocolError, CoreLocalization.text("MCP 响应超过大小上限")))
                            return
                        }
                    }
                }
                if !lineBuffer.isEmpty {
                    let line = String(decoding: lineBuffer, as: UTF8.self)
                    if let event = parser.feed(line: line) {
                        await self.handleSSEEvent(event)
                    }
                }
                if let trailing = parser.finish() {
                    await self.handleSSEEvent(trailing)
                }
                await self.handleSSEClosed(error: ToolError(.unavailable, CoreLocalization.text("MCP SSE 连接已关闭")))
            } catch {
                await self.handleSSEClosed(error: error)
            }
        }
    }

    private func handleSSEEvent(_ event: SSEEvent) {
        let type = event.event?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "message"
        if type == "endpoint" {
            let raw = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
            if let resolved = URL(string: raw, relativeTo: endpointURL)?.absoluteURL {
                sseMessageURL = resolved
                let waiters = sseEndpointWaiters
                sseEndpointWaiters.removeAll()
                for waiter in waiters { waiter.resume(returning: resolved) }
            }
            return
        }
        guard let data = event.data.data(using: .utf8),
              let msg = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        if let idVal = msg["id"] {
            let intID: Int?
            if let n = idVal.numberValue, n.rounded() == n { intID = Int(n) }
            else if let s = idVal.stringValue { intID = Int(s) }
            else { intID = nil }
            if let intID {
                if let waiter = sseResponseWaiters.removeValue(forKey: intID) {
                    waiter.resume(returning: msg)
                } else {
                    sseBufferedResponses[intID] = msg
                }
            }
        }
    }

    private func handleSSEClosed(error: Error) {
        sseFailure = error
        let epWaiters = sseEndpointWaiters
        sseEndpointWaiters.removeAll()
        for waiter in epWaiters { waiter.resume(throwing: error) }

        let respWaiters = sseResponseWaiters
        sseResponseWaiters.removeAll()
        for (_, waiter) in respWaiters { waiter.resume(throwing: error) }
    }

    private func teardownSSE(error: Error?) {
        sseTask?.cancel()
        sseTask = nil
        sseMessageURL = nil
        sseBufferedResponses.removeAll()
        if let error {
            handleSSEClosed(error: error)
        } else {
            sseEndpointWaiters.removeAll()
            sseResponseWaiters.removeAll()
            sseFailure = nil
        }
    }

    private func waitForSSEEndpoint() async throws -> URL {
        if let existing = sseMessageURL { return existing }
        if let sseFailure { throw sseFailure }
        return try await withThrowingTaskGroup(of: URL.self) { group in
            group.addTask {
                try await self.awaitSSEEndpointContinuation()
            }
            group.addTask { [requestTimeout] in
                try await Task.sleep(for: .seconds(min(requestTimeout, 15)))
                throw ToolError(.timeout, CoreLocalization.text("等待 MCP SSE 端点超时"))
            }
            let url = try await group.next()!
            group.cancelAll()
            return url
        }
    }

    private func awaitSSEEndpointContinuation() async throws -> URL {
        if let existing = sseMessageURL { return existing }
        if let sseFailure { throw sseFailure }
        return try await withCheckedThrowingContinuation { continuation in
            sseEndpointWaiters.append(continuation)
        }
    }

    private func sendLegacySSENotification(method: String, params: JSONValue? = nil) async throws {
        guard let postURL = sseMessageURL else { return }
        var req = URLRequest(url: postURL)
        req.httpMethod = "POST"
        req.timeoutInterval = requestTimeout
        await applyHeaders(to: &req)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = MCPClientProtocol.notification(method: method, params: params).canonicalData()
        _ = try? await session.data(for: req)
    }

    private func sendLegacySSERequest(method: String, params: JSONValue?, retriedAuth: Bool = false) async throws -> JSONValue {
        guard let postURL = sseMessageURL else {
            throw ToolError(.unavailable, CoreLocalization.text("MCP SSE 连接未就绪"))
        }
        nextID += 1
        let requestID = nextID
        var req = URLRequest(url: postURL)
        req.httpMethod = "POST"
        req.timeoutInterval = requestTimeout
        await applyHeaders(to: &req)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = MCPClientProtocol.request(id: requestID, method: method, params: params).canonicalData()

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            sseBufferedResponses.removeValue(forKey: requestID)
            if http.statusCode == 401 {
                if !retriedAuth, await trySilentRefresh() {
                    return try await sendLegacySSERequest(method: method, params: params, retriedAuth: true)
                }
                throw await makeAuthError(from: http)
            }
            if http.statusCode == 403 {
                let challenge = WWWAuthenticateChallenge.parse(http.value(forHTTPHeaderField: "WWW-Authenticate"))
                if challenge?.error == "insufficient_scope" || challenge?.scope != nil || challenge?.resourceMetadataURL != nil {
                    throw await makeAuthError(from: http)
                }
                throw ToolError(.permissionDenied, CoreLocalization.format("MCP 认证失败（HTTP %d）", http.statusCode))
            }
            throw ToolError(.adapterFailure, CoreLocalization.format("MCP 服务器返回错误（HTTP %d）", http.statusCode))
        }
        if !data.isEmpty,
           let direct = try? JSONDecoder().decode(JSONValue.self, from: data),
           MCPClientProtocol.matchesID(direct, expected: requestID) {
            sseBufferedResponses.removeValue(forKey: requestID)
            return direct
        }

        return try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask { try await self.awaitSSEResponse(id: requestID) }
            group.addTask { [requestTimeout] in
                try await Task.sleep(for: .seconds(requestTimeout))
                await self.cancelSSEWaiter(id: requestID, error: ToolError(.timeout, CoreLocalization.text("MCP 工具调用超时")))
                throw ToolError(.timeout, CoreLocalization.text("MCP 工具调用超时"))
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func awaitSSEResponse(id: Int) async throws -> JSONValue {
        if let buffered = sseBufferedResponses.removeValue(forKey: id) {
            return buffered
        }
        if let sseFailure { throw sseFailure }
        return try await withCheckedThrowingContinuation { continuation in
            sseResponseWaiters[id] = continuation
        }
    }

    private func cancelSSEWaiter(id: Int, error: Error) {
        sseBufferedResponses.removeValue(forKey: id)
        if let waiter = sseResponseWaiters.removeValue(forKey: id) {
            waiter.resume(throwing: error)
        }
    }

    // MARK: Headers & OAuth Helpers

    private func applyHeaders(to request: inout URLRequest) async {
        for (key, value) in config.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if !config.hasExplicitAuthorizationHeader,
           let token = try? await oauth?.validAccessToken(for: config),
           !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    private func trySilentRefresh() async -> Bool {
        guard !config.hasExplicitAuthorizationHeader, let oauth else { return false }
        if let refreshed = try? await oauth.refreshAccessToken(for: config), !refreshed.isEmpty {
            return true
        }
        return false
    }

    private func makeAuthError(from http: HTTPURLResponse) async -> MCPAuthChallengeError {
        let challenge = WWWAuthenticateChallenge.parse(http.value(forHTTPHeaderField: "WWW-Authenticate"))
        await oauth?.recordChallenge(challenge, for: config.id)
        return MCPAuthChallengeError(statusCode: http.statusCode, challenge: challenge)
    }
}

// MARK: - SSE Line Parser

struct SSEEvent: Equatable, Sendable {
    var event: String?
    var data: String
}

/// Minimal WHATWG Server-Sent Events line parser for Streamable HTTP & legacy SSE responses.
struct SSELineParser: Sendable {
    private var currentEvent: String?
    private var dataLines: [String] = []

    mutating func feed(line rawLine: String) -> SSEEvent? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            return flush()
        }
        if line.hasPrefix(":") {
            return nil
        }
        let field: String
        let value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            var rest = line[line.index(after: colon)...]
            if rest.first == " " { rest = rest.dropFirst() }
            value = String(rest)
        } else {
            field = line
            value = ""
        }
        switch field {
        case "event":
            currentEvent = value
        case "data":
            dataLines.append(value)
        default:
            break
        }
        return nil
    }

    mutating func finish() -> SSEEvent? {
        flush()
    }

    private mutating func flush() -> SSEEvent? {
        guard !dataLines.isEmpty else {
            currentEvent = nil
            return nil
        }
        let event = SSEEvent(event: currentEvent, data: dataLines.joined(separator: "\n"))
        currentEvent = nil
        dataLines.removeAll(keepingCapacity: true)
        return event
    }
}
