import Contracts
import Foundation
import MCPLink
import os

public final class AgentSessionBridgeServer: AgentSessionBridge {
    public let server: JSONValue
    private let link: MCPLinkServer
    private let directory: String

    public init(executable: String, tools: [JSONValue], call: @escaping AgentToolHandler) throws {
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else {
            throw LocalAIError.unavailable
        }
        let directory = "/tmp/asky-" + UUID().uuidString
        guard mkdir(directory, 0o700) == 0 else { throw LocalAIError.unavailable }
        self.directory = directory
        let path = directory + "/m"
        let token = UUID().uuidString + UUID().uuidString
        let session = AgentSessionEndpoint(token: token, tools: tools, call: call)
        link = MCPLinkServer(socketPath: path, session: session)
        server = [
            "name": .string(session.name), "command": .string(executable), "args": ["--agent-session"],
            "env": [
                ["name": "ASKY_MCP_SOCKET", "value": .string(path)],
                ["name": "ASKY_MCP_CREDENTIAL", "value": .string(token)]
            ]
        ]
        do { try link.start() } catch {
            unlink(path)
            rmdir(directory)
            throw LocalAIError.unavailable
        }
    }

    deinit { stop() }

    public func stop() {
        link.stop()
        rmdir(directory)
    }
}

final class AgentSessionEndpoint: Sendable {
    let name = "asky_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let credential: OSAllocatedUnfairLock<String?>
    private let seen = OSAllocatedUnfairLock(initialState: Set<JSONValue>())
    private let entries: [JSONValue]
    private let call: AgentToolHandler

    init(token: String, tools: [JSONValue], call: @escaping AgentToolHandler) {
        credential = OSAllocatedUnfairLock(initialState: token)
        entries = tools.compactMap { tool in
            guard let function = tool["function"], let name = function["name"] else { return nil }
            return ["name": name, "description": function["description"] ?? "",
                    "inputSchema": function["parameters"] ?? ["type": "object"]]
        }
        self.call = call
    }

    func claim(_ token: String) -> Bool {
        credential.withLock {
            guard $0 == token else { return false }
            $0 = nil
            return true
        }
    }

    func respond(_ request: JSONValue) async -> JSONValue {
        let id = request["id"] ?? .null
        func error(_ code: JSONValue) -> JSONValue {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": "Invalid agent session request"]]
        }
        guard request["jsonrpc"] == "2.0", id.numberValue != nil || id.stringValue != nil,
              id.canonicalData().count <= 256, !Task.isCancelled else { return error(-32600) }
        let params = request["params"] ?? [:]
        let result: JSONValue
        switch request["method"] {
        case "initialize":
            let versions = MCPStdioServer.supportedProtocolVersions
            let version = params["protocolVersion"]?.stringValue ?? ""
            result = ["protocolVersion": .string(versions.contains(version) ? version : versions[0]),
                      "capabilities": ["tools": [:]], "serverInfo": ["name": .string(name), "version": "1"]]
        case "ping": result = [:]
        case "tools/list": result = ["tools": .array(entries)]
        case "tools/call":
            let args = params["arguments"] ?? [:]
            guard let tool = params["name"]?.stringValue, entries.contains(where: { $0["name"] == .string(tool) }),
                  args.objectValue != nil, seen.withLock({ $0.count < 4096 && $0.insert(id).inserted }) else {
                return error(-32602)
            }
            result = await call(tool, args)
        default: return error(-32601)
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}
