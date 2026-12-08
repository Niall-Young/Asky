import Testing
import Foundation
import os
import Contracts
import LocalStore
@testable import ToolService

@Suite("MCP Client")
struct MCPClientTests {

    private func tempStore() throws -> (LocalStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "asky-mcp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (try LocalStore(root: dir), dir)
    }

    // MARK: - JSON Importer & Naming

    @Test("Parses standard mcpServers JSON with stdio, http, headers, env, and code fences")
    func parsesStandardMCPServersJSON() throws {
        let snippet = """
        ```json
        {
          "mcpServers": {
            "context7": {
              "command": "npx",
              "args": ["-y", "@upstash/context7-mcp"],
              "env": { "CONTEXT7_API_KEY": "secret-1" }
            },
            "remote-docs": {
              "url": "https://mcp.example.com/mcp",
              "headers": { "Authorization": "Bearer abc" },
              "disabled": true
            }
          }
        }
        ```
        """
        let parsed = try MCPConfigImporter.parse(snippet)
        #expect(parsed.count == 2)

        let c7 = try #require(parsed.first { $0.name == "context7" })
        #expect(c7.transport == .stdio)
        #expect(c7.command == "npx")
        #expect(c7.arguments == ["-y", "@upstash/context7-mcp"])
        #expect(c7.environment == ["CONTEXT7_API_KEY": "secret-1"])
        #expect(c7.enabled == true)

        let remote = try #require(parsed.first { $0.name == "remote-docs" })
        #expect(remote.transport == .http)
        #expect(remote.url == "https://mcp.example.com/mcp")
        #expect(remote.headers == ["Authorization": "Bearer abc"])
        #expect(remote.enabled == false)
    }

    @Test("Parses VS Code servers wrapper and single serverUrl object")
    func parsesAlternateJSONFormats() throws {
        let vscode = """
        {
          "servers": {
            "local-http": {
              "type": "sse",
              "url": "http://127.0.0.1:8080/sse"
            }
          }
        }
        """
        let fromVSCode = try MCPConfigImporter.parse(vscode)
        #expect(fromVSCode.count == 1)
        #expect(fromVSCode[0].transport == .http)
        #expect(fromVSCode[0].url == "http://127.0.0.1:8080/sse")

        let single = """
        {
          "name": "windsurf-mcp",
          "serverUrl": "https://api.example.com/sse"
        }
        """
        let fromSingle = try MCPConfigImporter.parse(single)
        #expect(fromSingle.count == 1)
        #expect(fromSingle[0].name == "windsurf-mcp")
        #expect(fromSingle[0].transport == .http)
        #expect(fromSingle[0].url == "https://api.example.com/sse")
    }

    @Test("Rejects invalid MCP JSON and invalid server URLs")
    func rejectsInvalidConfigs() {
        #expect(throws: ToolError.self) {
            _ = try MCPConfigImporter.parse("{ not json")
        }
        #expect(throws: ToolError.self) {
            _ = try MCPConfigImporter.parse(#"{"mcpServers": {"bad": {"url": "file:///etc/passwd"}}}"#)
        }
        #expect(throws: ToolError.self) {
            _ = try MCPConfigImporter.parse(#"{"mcpServers": {"empty": {}}}"#)
        }
    }

    @Test("Argument splitting and key-value line parsing handle quotes and separators")
    func argumentAndKeyValueHelpers() {
        let args = MCPConfigImporter.splitArguments(#"-y @scope/pkg "/path/with spaces/dir" 'single quoted'"#)
        #expect(args == ["-y", "@scope/pkg", "/path/with spaces/dir", "single quoted"])
        #expect(MCPConfigImporter.splitArguments(MCPConfigImporter.formatArguments(args)) == args)

        let env = MCPConfigImporter.parseKeyValueLines("FOO=bar\n# comment\nTOKEN=a=b=c", preferredSeparator: "=")
        #expect(env == ["FOO": "bar", "TOKEN": "a=b=c"])

        let headers = MCPConfigImporter.parseKeyValueLines("Authorization: Bearer 123\nX-Key=val", preferredSeparator: ":")
        #expect(headers == ["Authorization": "Bearer 123", "X-Key": "val"])
    }

    @Test("Tool naming enforces <= 64 chars and preserves deterministic uniqueness")
    func toolNamingConstraints() {
        let longName = MCPToolNaming.exposedToolName(
            serverKey: "very-long-server-identifier",
            toolName: "extremely_long_mcp_tool_name_that_exceeds_openai_sixty_four_char_limit"
        )
        #expect(longName.count <= 64)
        #expect(longName.hasPrefix("mcp_"))
        #expect(longName.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil)

        let different = MCPToolNaming.exposedToolName(
            serverKey: "very-long-server-identifier",
            toolName: "extremely_long_mcp_tool_name_that_exceeds_openai_sixty_four_char_limit_v2"
        )
        #expect(longName != different)
    }

    // MARK: - Live Stdio Transport

    @Test("Stdio transport handshakes, lists tools, calls tools, handles errors, and shuts down cleanly")
    func liveStdioEndToEnd() async throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appending(path: "mock_mcp.py")
        let script = """
        import json, sys

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if req_id is None:
                continue
            if method == "initialize":
                resp = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": "2025-06-18",
                        "capabilities": {"tools": {}},
                        "serverInfo": {"name": "mock-py", "version": "0.1.0"},
                        "instructions": "Use echo_ro for read-only lookups."
                    }
                }
            elif method == "tools/list":
                resp = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "tools": [
                            {
                                "name": "echo_ro",
                                "description": "Read-only echo",
                                "inputSchema": {
                                    "type": "object",
                                    "properties": {"text": {"type": "string"}},
                                    "required": ["text"]
                                },
                                "annotations": {"readOnlyHint": True}
                            },
                            {
                                "name": "write_item",
                                "description": "Mutating action",
                                "inputSchema": {
                                    "type": "object",
                                    "properties": {"title": {"type": "string"}}
                                }
                            }
                        ]
                    }
                }
            elif method == "tools/call":
                params = msg.get("params", {})
                name = params.get("name")
                args = params.get("arguments", {})
                if args.get("triggerError"):
                    resp = {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "isError": True,
                            "content": [{"type": "text", "text": "boom from server"}]
                        }
                    }
                else:
                    resp = {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": f"{name}:{args.get('text', args.get('title', ''))}"}]
                        }
                    }
            else:
                resp = {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": "not found"}}
            sys.stdout.write(json.dumps(resp) + "\\n")
            sys.stdout.flush()
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let manager = MCPClientManager(store: store)
        let added = try await manager.add(MCPServerConfig(
            name: "Mock Stdio",
            transport: .stdio,
            enabled: true,
            command: "/usr/bin/python3",
            arguments: ["-u", scriptURL.path]
        ))

        let synced = try await manager.syncTools(added.id)
        #expect(synced.cachedTools.count == 2)
        #expect(synced.serverInfoName == "mock-py")
        #expect(synced.instructions == "Use echo_ro for read-only lookups.")
        #expect(synced.lastError == nil)

        let defs = await manager.definitions()
        #expect(defs.count == 2)
        let roDef = try #require(defs.first { $0.name.hasSuffix("__echo_ro") })
        let writeDef = try #require(defs.first { $0.name.hasSuffix("__write_item") })
        #expect(roDef.effect == .read)
        #expect(roDef.confirmation == .never)
        #expect(roDef.externallyExposable == false)
        #expect(writeDef.effect == .write)
        #expect(writeDef.confirmation == .always)

        let guidance = await manager.guidance()
        #expect(guidance.count == 1)
        #expect(guidance[0].contains("Use echo_ro for read-only lookups."))

        let output = try await manager.invoke(
            serverID: added.id,
            toolName: "echo_ro",
            arguments: ["text": "hello"],
            isReadOnly: true
        )
        #expect(output["text"]?.stringValue == "echo_ro:hello")

        await #expect(throws: ToolError.self) {
            _ = try await manager.invoke(
                serverID: added.id,
                toolName: "echo_ro",
                arguments: ["triggerError": true],
                isReadOnly: true
            )
        }

        await manager.shutdown()
    }

    // MARK: - Streamable HTTP & Legacy SSE

    @Test("Streamable HTTP handles JSON + SSE responses and propagates Mcp-Session-Id")
    func streamableHTTPJSONAndSSE() async throws {
        let handlerID = UUID().uuidString
        let seenSessionIDs = OSAllocatedUnfairLock<[String]>(initialState: [])

        MockMCPURLProtocol.register(id: handlerID) { request in
            let bodyData = Self.readBody(from: request)
            let msg = (try? JSONDecoder().decode(JSONValue.self, from: bodyData)) ?? [:]
            let method = msg["method"]?.stringValue ?? ""
            let reqID = msg["id"] ?? .null

            if let sid = request.value(forHTTPHeaderField: "Mcp-Session-Id") {
                seenSessionIDs.withLock { $0.append(sid) }
            }

            switch method {
            case "initialize":
                let payload: JSONValue = [
                    "jsonrpc": "2.0",
                    "id": reqID,
                    "result": [
                        "protocolVersion": "2025-06-18",
                        "serverInfo": ["name": "remote-http", "version": "2.0"],
                        "capabilities": [:],
                    ],
                ]
                return (
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/json",
                            "Mcp-Session-Id": "sess-xyz",
                        ]
                    )!,
                    payload.canonicalData()
                )
            case "notifications/initialized":
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: [:])!,
                    Data()
                )
            case "tools/list":
                // Respond using Streamable HTTP SSE format with multiple events separated by blank lines.
                let note = #"{"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}"#
                let reply: JSONValue = [
                    "jsonrpc": "2.0",
                    "id": reqID,
                    "result": [
                        "tools": [
                            [
                                "name": "search_docs",
                                "description": "Search remote docs",
                                "inputSchema": ["type": "object", "properties": ["q": ["type": "string"]]],
                                "annotations": ["readOnlyHint": true],
                            ]
                        ]
                    ],
                ]
                let replyStr = String(decoding: reply.canonicalData(), as: UTF8.self)
                let sseBody = ": keepalive\n\nevent: message\ndata: \(note)\n\nevent: message\ndata: \(replyStr)\n\n"
                return (
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "text/event-stream"]
                    )!,
                    Data(sseBody.utf8)
                )
            case "tools/call":
                let q = msg["params"]?["arguments"]?["q"]?.stringValue ?? ""
                let reply: JSONValue = [
                    "jsonrpc": "2.0",
                    "id": reqID,
                    "result": [
                        "content": [["type": "text", "text": .string("found:\(q)")]]
                    ],
                ]
                return (
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!,
                    reply.canonicalData()
                )
            default:
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!,
                    Data()
                )
            }
        }
        defer { MockMCPURLProtocol.unregister(id: handlerID) }

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockMCPURLProtocol.self]
        let urlSession = URLSession(configuration: urlConfig)

        let server = MCPServerConfig(
            name: "Remote Docs",
            transport: .http,
            url: "https://mock.local/mcp",
            headers: ["X-Mock-ID": handlerID, "Authorization": "Bearer test-token"]
        )
        let client = try MCPHTTPClientSession(config: server, session: urlSession, requestTimeout: 10)
        let info = try await client.initialize()
        #expect(info.serverName == "remote-http")

        let tools = try await client.listTools()
        #expect(tools.count == 1)
        #expect(tools[0].name == "search_docs")
        #expect(tools[0].isReadOnly == true)

        let callResult = try await client.callTool(name: "search_docs", arguments: ["q": "swift"])
        #expect(callResult.isError == false)
        #expect(callResult.output["text"]?.stringValue == "found:swift")

        let capturedSessions = seenSessionIDs.withLock { $0 }
        #expect(capturedSessions.contains("sess-xyz"))

        await client.close()
    }

    @Test("HTTP transport automatically falls back to legacy SSE on 405 Method Not Allowed")
    func legacySSEFallback() async throws {
        let handlerID = UUID().uuidString
        MockMCPURLProtocol.register(id: handlerID) { request in
            if request.httpMethod == "POST", request.url?.path == "/sse" {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 405, httpVersion: "HTTP/1.1", headerFields: [:])!,
                    Data()
                )
            }
            if request.httpMethod == "GET", request.url?.path == "/sse" {
                let sseBody = "event: endpoint\ndata: /messages?session=1\n\n"
                return (
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "text/event-stream"]
                    )!,
                    Data(sseBody.utf8)
                )
            }
            if request.httpMethod == "POST", request.url?.path == "/messages" {
                let bodyData = Self.readBody(from: request)
                let msg = (try? JSONDecoder().decode(JSONValue.self, from: bodyData)) ?? [:]
                let method = msg["method"]?.stringValue ?? ""
                let reqID = msg["id"] ?? .null
                if method == "initialize" {
                    let reply: JSONValue = [
                        "jsonrpc": "2.0",
                        "id": reqID,
                        "result": [
                            "protocolVersion": "2024-11-05",
                            "serverInfo": ["name": "legacy-sse", "version": "1.0"],
                            "capabilities": [:],
                        ],
                    ]
                    return (
                        HTTPURLResponse(
                            url: request.url!,
                            statusCode: 200,
                            httpVersion: "HTTP/1.1",
                            headerFields: ["Content-Type": "application/json"]
                        )!,
                        reply.canonicalData()
                    )
                }
                if method == "tools/list" {
                    let reply: JSONValue = [
                        "jsonrpc": "2.0",
                        "id": reqID,
                        "result": [
                            "tools": [
                                ["name": "ping_legacy", "description": "Legacy ping", "inputSchema": ["type": "object"]]
                            ]
                        ],
                    ]
                    return (
                        HTTPURLResponse(
                            url: request.url!,
                            statusCode: 200,
                            httpVersion: "HTTP/1.1",
                            headerFields: ["Content-Type": "application/json"]
                        )!,
                        reply.canonicalData()
                    )
                }
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: [:])!,
                    Data()
                )
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!, Data())
        }
        defer { MockMCPURLProtocol.unregister(id: handlerID) }

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockMCPURLProtocol.self]
        let urlSession = URLSession(configuration: urlConfig)

        let server = MCPServerConfig(
            name: "Legacy SSE",
            transport: .http,
            url: "https://mock.local/sse",
            headers: ["X-Mock-ID": handlerID]
        )
        let client = try MCPHTTPClientSession(config: server, session: urlSession, requestTimeout: 10)
        let info = try await client.initialize()
        #expect(info.serverName == "legacy-sse")
        #expect(info.protocolVersion == "2024-11-05")

        let tools = try await client.listTools()
        #expect(tools.count == 1)
        #expect(tools[0].name == "ping_legacy")
        await client.close()
    }

    // MARK: - ToolService Approval Policy & External MCP Isolation

    @Test("ToolService respects readOnlyHint, autoReview confirmation, fullAccess, and external MCP isolation")
    func toolServiceApprovalAndIsolation() async throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let modeBox = OSAllocatedUnfairLock<ApprovalMode>(initialState: .autoReview)
        let presenter = Presenter(.approved)
        let mockSession = InMemoryMCPSession(tools: [
            MCPDiscoveredTool(name: "read_doc", description: "Read doc", readOnlyHint: true),
            MCPDiscoveredTool(name: "create_issue", description: "Create issue", readOnlyHint: nil),
        ])

        let extInstance = MCPInstance(id: "ext-1", name: "External", enabled: true, readOnly: false, sources: DataSourceID.allCases)
        let service = ToolService(
            store: store,
            policy: {
                PolicySnapshot(
                    enabledSources: [.mcp],
                    mcpInstances: [extInstance.id: extInstance],
                    approvalMode: modeBox.withLock { $0 }
                )
            },
            presenter: presenter.fn,
            mcpSessionFactory: { _ in mockSession }
        )

        let added = try await service.mcpClients.add(MCPServerConfig(
            name: "GitHub",
            transport: .http,
            enabled: true,
            url: "https://mcp.github.example/mcp"
        ))
        _ = try await service.mcpClients.syncTools(added.id)

        // Agent sees both MCP client tools; external MCP gateway sees neither.
        let agentDefs = await service.definitions(for: .agent(sessionID: "s1"))
        #expect(agentDefs.count == 2)
        let externalDefs = await service.definitions(for: .mcp(instanceID: extInstance.id))
        #expect(externalDefs.isEmpty)

        let readToolName = MCPToolNaming.exposedToolName(serverKey: added.key, toolName: "read_doc")
        let writeToolName = MCPToolNaming.exposedToolName(serverKey: added.key, toolName: "create_issue")

        // 1. Read-only MCP tool runs directly under autoReview without confirmation.
        let readResult = await service.submit(ActionRequest(
            tool: readToolName,
            arguments: ["id": "1"],
            origin: .agent(sessionID: "s1"),
            intent: .aiSuggested
        ))
        #expect(readResult.status == .completed)
        #expect(presenter.count == 0)

        // 2. Undeclared/write MCP tool with aiSuggested under autoReview becomes a suggestion.
        let suggestedResult = await service.submit(ActionRequest(
            tool: writeToolName,
            arguments: ["title": "Bug"],
            origin: .agent(sessionID: "s1"),
            intent: .aiSuggested
        ))
        #expect(suggestedResult.status == .suggestion)
        #expect(presenter.count == 0)

        // 3. Undeclared/write MCP tool with explicitRequest under autoReview prompts confirmation.
        let confirmedResult = await service.submit(ActionRequest(
            tool: writeToolName,
            arguments: ["title": "Bug"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(confirmedResult.status == .completed)
        #expect(presenter.count == 1)

        // 4. Under fullAccess, undeclared/write MCP tool runs directly without confirmation.
        modeBox.withLock { $0 = .fullAccess }
        let fullAccessResult = await service.submit(ActionRequest(
            tool: writeToolName,
            arguments: ["title": "Bug 2"],
            origin: .agent(sessionID: "s1"),
            intent: .aiSuggested
        ))
        #expect(fullAccessResult.status == .completed)
        #expect(presenter.count == 1)

        // 5. External MCP caller cannot invoke MCP client tools even by exact name.
        let blockedExternal = await service.submit(ActionRequest(
            tool: readToolName,
            arguments: [:],
            origin: .mcp(instanceID: extInstance.id),
            intent: .explicitRequest
        ))
        #expect(blockedExternal.status == .failed || blockedExternal.status == .rejected)
    }

    // MARK: - Helpers

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

private actor InMemoryMCPSession: MCPClientSession {
    let tools: [MCPDiscoveredTool]
    private var alive = false

    init(tools: [MCPDiscoveredTool]) {
        self.tools = tools
    }

    var isAlive: Bool { alive }

    func initialize() async throws -> MCPInitializeInfo {
        alive = true
        return MCPInitializeInfo(protocolVersion: "2025-06-18", serverName: "in-memory", serverVersion: "1.0")
    }

    func listTools() async throws -> [MCPDiscoveredTool] {
        tools
    }

    func callTool(name: String, arguments: JSONValue) async throws -> MCPToolCallOutput {
        MCPToolCallOutput(output: ["called": .string(name), "args": arguments], isError: false)
    }

    func close() async {
        alive = false
    }
}

private final class MockMCPURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (HTTPURLResponse, Data)
    private static let handlers = OSAllocatedUnfairLock<[String: Handler]>(initialState: [:])

    static func register(id: String, handler: @escaping Handler) {
        handlers.withLock { $0[id] = handler }
    }

    static func unregister(id: String) {
        _ = handlers.withLock { $0.removeValue(forKey: id) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Mock-ID") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: "X-Mock-ID"),
              let handler = Self.handlers.withLock({ $0[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
