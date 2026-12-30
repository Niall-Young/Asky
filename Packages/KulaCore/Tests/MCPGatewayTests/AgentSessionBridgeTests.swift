import Contracts
import Foundation
import LocalStore
import MCPLink
import os
import Testing
@testable import MCPGateway

@Suite(.timeLimit(.minutes(1)))
struct AgentSessionBridgeTests {
    private let tools: [JSONValue] = [
        ["function": ["name": "lookup", "description": "read", "parameters": ["type": "object"]]]
    ]

    @Test func privateEndpointRejectsReplaysAndUnlistedTools() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let endpoint = AgentSessionEndpoint(token: "test", tools: tools) { _, _ in
            calls.withLock { $0 += 1 }
            return ["isError": false]
        }
        #expect(!endpoint.claim("other"))
        #expect(endpoint.claim("test"))
        #expect(!endpoint.claim("test"))
        let request: JSONValue = ["jsonrpc": "2.0", "id": "one", "method": "tools/call",
                                  "params": ["name": "lookup", "arguments": [:]]]
        let first = await endpoint.respond(request)
        #expect(first["result"]?["isError"] == false)
        let duplicate = await endpoint.respond(request)
        #expect(duplicate["error"] != nil)
        let invalid = await endpoint.respond(["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                              "params": ["name": "unlisted", "arguments": [:]]])
        #expect(invalid["error"] != nil)
        let resources = await endpoint.respond(["jsonrpc": "2.0", "id": 3, "method": "resources/list"])
        #expect(resources["error"] != nil)
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func privateSocketIsSingleUseAndRevocable() async throws {
        let tools = tools
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                done.resume(with: Result {
                    let bridge = try AgentSessionBridgeServer(executable: "/usr/bin/true", tools: tools) { _, _ in [:] }
                    defer { bridge.stop() }
                    let env = try #require(bridge.server["env"]?.arrayValue)
                    let path = try #require(env.first?["value"]?.stringValue)
                    let token = try #require(env.last?["value"]?.stringValue)
                    let parent = URL(filePath: path).deletingLastPathComponent().path
                    let fm = FileManager.default
                    #expect(try fm.attributesOfItem(atPath: parent)[.posixPermissions] as? Int == 0o700)
                    #expect(try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
                    #expect(throws: MCPLinkError.self) { try MCPLinkClient(socketPath: path, credential: "other") }
                    let client = try MCPLinkClient(socketPath: path, credential: token)
                    #expect(throws: MCPLinkError.self) { try MCPLinkClient(socketPath: path, credential: token) }
                    let list: JSONValue = ["jsonrpc": "2.0", "method": "tools/list", "id": 1]
                    let response = try client.agentRequest(list)
                    #expect(response["result"]?["tools"]?.arrayValue?.first?["name"] == "lookup")
                    bridge.stop()
                    #expect(!fm.fileExists(atPath: parent))
                    #expect(throws: MCPLinkError.self) { try client.agentRequest(list) }
                })
            }
        }
        #expect(Keychain.systemOperationCount == 0)
    }
}
