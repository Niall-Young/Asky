import Contracts
import Foundation
import ToolService

/// All I/O is confined to the owning chat lane's DispatchQueue.
final class AntigravityACP {
    let cli: LocalAIProcess
    private(set) var session: JSONValue = .null
    private var sequence = 0
    private var supportsClose = false
    private var serverName: String?
    private var expected: [String: String] = [:]

    init(_ cli: LocalAIProcess) { self.cli = cli }

    func start(_ config: RuntimeLaunchConfig, server: JSONValue?) throws {
        serverName = server?["name"]?.stringValue
        // agy 1.6.5 joins --gemini-dir to HOME. Keep CLI settings, hooks and conversation
        // storage private without copying credentials or changing its login identity.
        guard let home = ProcessInfo.processInfo.environment["HOME"], home.hasPrefix("/") else {
            throw LocalAIError.unavailable
        }
        let data = cli.workspace.appending(path: "state")
        let work = cli.workspace.appending(path: "work")
        let settings = data.appending(path: "antigravity-cli")
        for directory in [work, settings] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var deny: [JSONValue] = ["command(*)", "unsandboxed(*)", "read_file(*)", "write_file(*)",
                                 "read_url(*)", "execute_url(*)"]
        if server == nil { deny.append("mcp(*)") }
        let allow: [JSONValue] = serverName.map { [.string("mcp(\($0)/*)")] } ?? []
        let policy: JSONValue = ["toolPermission": "strict", "permissions": ["deny": .array(deny), "allow": .array(allow)]]
        try policy.canonicalData().write(to: settings.appending(path: "settings.json"))
        let relative = String(repeating: "../", count: home.split(separator: "/").count) + data.path.dropFirst()
        try cli.start(["acp", "--stdio", "--sandbox", "--include-default-customizations=false",
                       "--disable-telemetry", "--gemini-dir", relative], inheriting: AntigravityModels.environment)
        let hello = try control("initialize", ["protocolVersion": 1, "clientCapabilities": [:]])
        guard hello["protocolVersion"] == 1 else { throw LocalAIError.unavailable }
        supportsClose = hello["agentCapabilities"]?["sessionCapabilities"]?["close"]?.objectValue != nil
        let created = try control("session/new", ["cwd": .string(work.path), "mcpServers": .array([server].compactMap { $0 })])
        guard let id = created["sessionId"], id.stringValue?.isEmpty == false else { throw LocalAIError.disconnected }
        session = id
        var options = created["configOptions"]?.arrayValue ?? []
        var selections = [("mode", "default"), ("model", config.model)]
        if let effort = config.reasoningEffort { selections.append(("thought_level", effort.rawValue)) }
        for (key, value) in selections {
            let matches = options.filter { $0["id"] == .string(key) }
            guard matches.count == 1, let field = matches.first, field["type"] == "select",
                  field["options"]?.arrayValue?.filter({ $0["value"] == .string(value) }).count == 1 else {
                throw LocalAIError.unavailable
            }
            if field["currentValue"] != .string(value) {
                let result = try control("session/set_config_option", [
                    "sessionId": session, "configId": .string(key), "value": .string(value)
                ])
                options = result["configOptions"]?.arrayValue ?? []
            }
        }
        expected = Dictionary(uniqueKeysWithValues: selections)
        try validate(options)
    }

    func validate(_ options: [JSONValue]) throws {
        for (key, value) in expected {
            let matches = options.filter { $0["id"] == .string(key) }
            guard matches.count == 1, matches.first?["currentValue"] == .string(value) else {
                throw LocalAIError.unavailable
            }
        }
    }

    func send(_ method: String, _ params: JSONValue) throws -> JSONValue {
        sequence += 1
        let id = JSONValue.number(Double(sequence))
        cli.resetDeadline()
        try cli.send(["jsonrpc": "2.0", "method": .string(method), "params": params, "id": id])
        return id
    }

    private func control(_ method: String, _ params: JSONValue) throws -> JSONValue {
        let id = try send(method, params)
        while let frame = try cli.next() {
            if try handleRequest(frame, active: false) { continue }
            guard frame["id"] == id else { continue }
            return try Self.result(frame)
        }
        throw LocalAIError.disconnected
    }

    static func result(_ frame: JSONValue) throws -> JSONValue {
        if let error = frame["error"] {
            if error["code"] == -32000 { throw LocalAIError.signedOut }
            if error["code"] == -32002 { throw LocalAIError.disconnected }
            let message = error["message"]?.stringValue?.lowercased() ?? ""
            if message.contains("permission denied") || message.contains("permission_denied") {
                throw LocalAIError.permissionDenied
            }
            switch NativeModelError.classifyProviderError(error) {
            case .permissionDenied: throw LocalAIError.permissionDenied
            case .authentication: throw LocalAIError.signedOut
            case .providerError, .modelNotFound: throw LocalAIError.unavailable
            case let reason: throw NativeModelError.failure(reason)
            }
        }
        guard let result = frame["result"] else { throw NativeModelError.failure(.malformedResponse) }
        return result
    }

    /// The title, model-controlled arguments and displayed tool names are never proof of origin.
    static func permission(_ params: JSONValue, server: String?) -> JSONValue {
        let matches = server.map { params["toolCall"]?["_meta"]?["mcpServerName"] == .string($0) } ?? false
        let kind: JSONValue = matches ? "allow_once" : "reject_once"
        let options = params["options"]?.arrayValue ?? []
        guard let id = options.first(where: { $0["kind"] == kind })?["optionId"], id.stringValue != nil,
              options.filter({ $0["optionId"] == id }).count == 1 else {
            return ["outcome": ["outcome": "cancelled"]]
        }
        return ["outcome": ["outcome": "selected", "optionId": id]]
    }

    func handleRequest(_ frame: JSONValue, active: Bool) throws -> Bool {
        guard let method = frame["method"], let id = frame["id"] else { return false }
        if method == "session/request_permission", let params = frame["params"] {
            let server = active && params["sessionId"] == session ? serverName : nil
            try cli.send(["jsonrpc": "2.0", "id": id, "result": Self.permission(params, server: server)])
        } else {
            try cli.send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
        return true
    }

    func close(cancel: Bool) {
        if session != .null, cli.running {
            cli.resetDeadline()
            if cancel {
                try? cli.send(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": session]])
            }
            if supportsClose { _ = try? send("session/close", ["sessionId": session]) }
            cli.finishInput()
            // Give the server a bounded opportunity to consume cancellation before tree teardown.
            for _ in 0..<10 {
                guard cli.running else { break }
                usleep(10_000)
            }
        }
        cli.cleanup()
    }
}
