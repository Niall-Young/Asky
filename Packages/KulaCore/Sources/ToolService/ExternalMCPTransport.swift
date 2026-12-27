import Contracts
import Foundation
import os

let mcpMessageLimit = 8 * 1024 * 1024

extension JSONValue {
    // Budget decoded pages without sorting keys or allocating an encoded copy.
    var estimatedMCPBytes: Int {
        switch self {
        case .null: 4
        case .bool(let value): value ? 4 : 5
        case .number: 24
        case .string(let value): value.utf8.count + 2
        case .array(let values):
            values.reduce(2 + max(0, values.count - 1)) { $0 + $1.estimatedMCPBytes }
        case .object(let fields):
            fields.reduce(2 + max(0, fields.count - 1)) { $0 + $1.key.utf8.count + 3 + $1.value.estimatedMCPBytes }
        }
    }
}

var mcpConnectionError: ToolError {
    ToolError(.adapterFailure, CoreLocalization.text("MCP 连接失败，请检查服务配置或协议版本"))
}

protocol ExternalMCPTransport: Sendable {
    func exchange(_ message: JSONValue, version: String) async throws -> JSONValue?
    func close() async
    func isAlive() async -> Bool
}

actor ExternalMCPConnection {
    private let transport: any ExternalMCPTransport
    private let secrets: ExternalMCPServerSecrets
    private var version = "2025-06-18"
    private let serial = AsyncLock()

    init(_ server: ParsedExternalMCPServer, onExit: @escaping @Sendable () -> Void) throws {
        secrets = server.secrets
        switch server.config.kind {
        case .local: transport = try MCPStdio(server, onExit: onExit)
        case .remote: transport = try MCPHTTP(server, onExit: onExit)
        }
    }

    func close() async { await transport.close() }
    func isAlive() async -> Bool { await transport.isAlive() }

    private func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        try Task.checkCancellation()
        let id = JSONValue.string(UUID().uuidString)
        let message: JSONValue = ["jsonrpc": "2.0", "id": id, "method": .string(method), "params": params]
        guard let response = try await transport.exchange(message, version: version),
              response["id"] == id, response["jsonrpc"] == "2.0" else { throw mcpConnectionError }
        if let error = response["error"] {
            let detail = error["message"]?.stringValue ?? mcpConnectionError.message
            throw ToolError(.adapterFailure, String(secrets.redacting(detail).prefix(1024)))
        }
        guard let result = response["result"], result.objectValue != nil else { throw mcpConnectionError }
        return result
    }

    func discover() async throws -> [JSONValue] {
        let hello = try await request("initialize", [
            "protocolVersion": .string(version), "capabilities": .object([:]),
            "clientInfo": ["name": "Asky", "version": "1.0"]
        ])
        guard let negotiated = hello["protocolVersion"]?.stringValue,
              ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"].contains(negotiated) else {
            throw mcpConnectionError
        }
        version = negotiated
        _ = try await transport.exchange(["jsonrpc": "2.0", "method": "notifications/initialized"], version: version)
        var tools: [JSONValue] = []
        var cursors = Set<String>()
        var params = JSONValue.object([:])
        var remaining = mcpMessageLimit
        for _ in 0..<64 {
            let page = try await request("tools/list", params)
            guard let entries = page["tools"]?.arrayValue else { throw mcpConnectionError }
            guard tools.count + entries.count <= 1024 else {
                throw ToolError(.adapterFailure, CoreLocalization.text("单个 MCP 服务的工具数量超过 1024 个"))
            }
            remaining -= page.estimatedMCPBytes
            guard remaining >= 0 else {
                throw ToolError(.adapterFailure, CoreLocalization.text("MCP 工具目录大小超过 8 MB"))
            }
            tools += entries
            guard let cursor = page["nextCursor"]?.stringValue, !cursor.isEmpty else { return tools }
            guard cursors.insert(cursor).inserted else {
                throw ToolError(.adapterFailure, CoreLocalization.text("MCP 工具目录返回了重复的分页游标（nextCursor）"))
            }
            params = ["cursor": .string(cursor)]
        }
        throw ToolError(.adapterFailure, CoreLocalization.text("MCP 工具目录超过 64 页"))
    }

    func call(_ name: String, arguments: JSONValue) async throws -> AdapterOutput {
        await serial.lock()
        defer { Task { await serial.unlock() } }
        let result = try await request("tools/call", ["name": .string(name), "arguments": arguments])
        var output: [String: JSONValue] = [:]
        if let blocks = result["content"]?.arrayValue {
            output["content"] = .array(blocks.map { block in
                if block["type"] == "text", let text = block["text"] { return text }
                if let type = block["type"]?.stringValue, ["image", "audio"].contains(type) {
                    return ["type": .string(type), "mimeType": block["mimeType"] ?? .null]
                }
                return block
            })
        }
        output["structuredContent"] = result["structuredContent"]
        let clean = JSONValue.object(output.mapValues(secrets.redacting))
        let bytes = clean.canonicalData()
        if result["isError"] == true {
            let message = clean["content"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "\n") ?? ""
            throw ToolError(.adapterFailure, message.isEmpty ? String(decoding: bytes.prefix(2048), as: UTF8.self) : String(message.prefix(2048)))
        }
        guard !output.isEmpty else { throw mcpConnectionError }
        if bytes.count <= 65536 { return AdapterOutput(output: clean) }
        return AdapterOutput(output: ["truncated": true, "preview": .string(String(decoding: bytes.prefix(30000), as: UTF8.self))])
    }
}

/// LocalAIProcess owns both pipe descriptors. All access runs on one queue, including cleanup.
private final class MCPStdio: ExternalMCPTransport, @unchecked Sendable {
    private let queue = DispatchQueue(label: "asky.external-mcp.stdio")
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private let diagnostics = OSAllocatedUnfairLock(initialState: Data())
    private let process: LocalAIProcess
    private let secrets: ExternalMCPServerSecrets
    private let errors = Pipe()

    deinit { errors.fileHandleForReading.readabilityHandler = nil }

    init(_ server: ParsedExternalMCPServer, onExit: @escaping @Sendable () -> Void) throws {
        let config = server.config
        secrets = server.secrets
        let path = (config.command as NSString).expandingTildeInPath
        let executable = path.hasPrefix("/") ? URL(fileURLWithPath: path) : AICapabilityManager.resolve(path)
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ToolError(.adapterFailure, CoreLocalization.text("找不到 MCP 命令，请检查可执行文件路径"))
        }
        process = try LocalAIProcess(executable, timeout: 60, cancelled: cancelled)
        errors.fileHandleForReading.readabilityHandler = { [diagnostics] handle in
            do {
                guard let data = try handle.read(upToCount: 65536), !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                diagnostics.withLock { buffer in
                    buffer.append(data)
                    if buffer.count > 4096 { buffer.removeFirst(buffer.count - 4096) }
                }
            } catch {
                handle.readabilityHandler = nil
            }
        }
        do { try process.start(config.args, environment: secrets.env, stderr: errors, onExit: onExit) }
        catch {
            errors.fileHandleForReading.readabilityHandler = nil
            throw mcpConnectionError
        }
    }

    func isAlive() async -> Bool {
        await withCheckedContinuation { reply in
            queue.async { reply.resume(returning: self.process.running && !self.cancelled.withLock { $0 }) }
        }
    }

    func close() async {
        cancelled.withLock { $0 = true }
        await withCheckedContinuation { reply in
            queue.async {
                self.process.cleanup()
                self.errors.fileHandleForReading.readabilityHandler = nil
                reply.resume()
            }
        }
    }

    func exchange(_ message: JSONValue, version: String) async throws -> JSONValue? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                queue.async { [self] in
                    do {
                        process.beginResponse(limit: mcpMessageLimit)
                        try process.send(message)
                        guard let id = message["id"] else { return reply.resume(returning: nil) }
                        while let frame = try process.next() {
                            if frame["id"] == id && frame["method"] == nil { return reply.resume(returning: frame) }
                            if frame["method"] == "ping", let ping = frame["id"] {
                                try process.send(["jsonrpc": "2.0", "id": ping, "result": .object([:])])
                            }
                        }
                        throw mcpConnectionError
                    } catch {
                        cancelled.withLock { $0 = true }
                        let raw = diagnostics.withLock { String(decoding: $0, as: UTF8.self) }
                        let detail = secrets.redacting(raw).trimmingCharacters(in: .whitespacesAndNewlines).suffix(320)
                        let reason = mcpConnectionError.message + (detail.isEmpty ? "" : "\n\(detail)")
                        process.cleanup()
                        errors.fileHandleForReading.readabilityHandler = nil
                        reply.resume(throwing: ToolError(.adapterFailure, reason))
                    }
                }
            }
        } onCancel: { self.cancelled.withLock { $0 = true } }
    }
}
