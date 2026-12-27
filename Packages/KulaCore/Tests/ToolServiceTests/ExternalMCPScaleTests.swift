import Contracts
import Foundation
import LocalStore
import Testing
import os
@testable import ToolService

struct ExternalMCPScaleTests {
    private let agent = CallerOrigin.agent(sessionID: "scale")

    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func server(_ name: String, count: Int, page: Int = 40, mode: String = "") -> ParsedExternalMCPServer {
        .init(config: .init(name: name, kind: .local, command: "/usr/bin/python3",
                            args: ["-c", Self.mock, String(count), String(page), mode]))
    }

    private func connected(_ manager: ExternalMCPManager, _ id: String) async throws -> [ExternalMCPTool] {
        guard case .connected(let tools, _) = await manager.snapshot().statuses[id] else {
            throw ToolError(.adapterFailure, "Expected connected server")
        }
        return tools
    }

    @Test func paginatedDiscoveryAndOnDemandExecution() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let confirmations = OSAllocatedUnfairLock(initialState: [String]())
        let service = ToolService(store: try LocalStore(inMemoryWithRoot: root), policy: { .init(enabledSources: []) },
                                  presenter: { request in
                                      confirmations.withLock { $0.append(request.tool) }
                                      return .approved
                                  }, externalMCPSecrets: InMemoryExternalMCPSecretStore())
        let manager = service.externalMCP
        let entry = server("Atlas", count: 360)
        let duration = try await ContinuousClock().measure { try await manager.save([entry]) }
        let tools = try await connected(manager, entry.config.id)
        #expect(duration < .seconds(10))
        #expect(tools.count == 360)
        #expect(tools.last?.remoteName == "item_359")
        #expect(await manager.isDeferredToolLoadingActive())
        let guidance = await manager.guidance().joined()
        #expect(guidance.contains("Atlas (360)") && guidance.contains("mcp_search_tools"))
        #expect(!guidance.contains("item_"))
        let initial = await service.definitions(for: agent).filter { ExternalMCPManager.owns($0.name) }
        #expect(initial.map(\.name) == ["mcp_search_tools"])
        #expect(initial.first?.effect == .read && initial.first?.confirmation == .never)
        let initialBytes = try JSONEncoder().encode(initial).count
        let schemaBytes = JSONValue.array(tools.map(\.inputSchema)).canonicalData().count
        #expect(schemaBytes > 100_000)
        #expect(initialBytes < 1024)

        func call(_ name: String, _ arguments: JSONValue = [:], _ intent: UserIntent = .aiSuggested) async -> ExecutionResult {
            await service.submit(ActionRequest(tool: name, arguments: arguments, origin: agent, intent: intent))
        }
        for caller in [CallerOrigin.launcher, .mcp(instanceID: "external")] {
            let result = await service.submit(ActionRequest(tool: "mcp_search_tools", arguments: ["query": ""],
                                                            origin: caller, intent: .explicitRequest))
            #expect(result.error?.code == .notExposed)
        }
        let found = await call("mcp_search_tools", ["query": "AtLaS UniqueNeedle", "server": "atlas"])
        #expect(found.status == .completed)
        let rows = try #require(found.output?["tools"]?.arrayValue)
        try #require(rows.count == 1)
        let hit = rows[0]
        #expect(hit["serverName"] == "Atlas" && hit["remoteName"] == "item_359")
        #expect(hit["permission"] == "readOnly")
        #expect(hit["description"]?.stringValue == tools.last?.description)
        #expect(hit["inputSchema"] == tools.last?.inputSchema)
        let name = try #require(hit["exposedToolName"]?.stringValue)
        #expect(await manager.definitions().map(\.name) == ["mcp_search_tools", name])
        #expect(await call(name).output?["content"] == ["item_359"])
        #expect(await call("mcp_Atlas__item_001").status == .suggestion)
        #expect(await call("mcp_Atlas__item_001", [:], .explicitRequest).status == .completed)
        #expect(confirmations.withLock { $0.isEmpty })
        #expect(await call("mcp_Atlas__item_002", [:], .explicitRequest).status == .completed)
        #expect(confirmations.withLock { $0 } == ["mcp_Atlas__item_002"])

        let first = await call("mcp_search_tools", ["query": ""])
        let page = try #require(first.output?["tools"]?.arrayValue)
        #expect(page.count == 10)
        #expect(page[1]["permission"] == "write" && page[2]["permission"] == "destructive")
        let next = await call("mcp_search_tools", ["query": "item_1", "limit": 999])
        #expect(next.output?["tools"]?.arrayValue?.count == 20)
        let active = await manager.definitions()
        #expect(active.count == 25)
        #expect(!active.contains { $0.name == name })
        #expect(await call(name).status == .completed)
        let activeBytes = try JSONEncoder().encode(active).count
        #expect(activeBytes < 32 * 1024)
        print("MCP scale 360 tools / 9 pages: discovery \(duration), all schemas \(schemaBytes) B, initial definitions \(initialBytes) B, active definitions \(activeBytes) B")
        await manager.disconnectAll()
        #expect(await manager.definitions().isEmpty)
    }

    @Test func directExposureAndCompactSummary() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ExternalMCPManager(store: try LocalStore(inMemoryWithRoot: root),
                                         secrets: InMemoryExternalMCPSecretStore(), directExposureLimit: 3)
        let entry = server("Tiny", count: 3)
        try await manager.save([entry])
        let tools = try await connected(manager, entry.config.id)
        #expect(await manager.isDeferredToolLoadingActive() == false)
        let direct = await manager.definitions()
        #expect(direct.map(\.name) == tools.map(\.exposedToolName))
        let first = try #require(direct.first)
        #expect(first.summary.hasPrefix("Tiny › item_000 — Find records "))
        #expect(first.summary.count <= 280)
        #expect((tools.first?.description.count ?? 0) > 2048)
        #expect(await manager.adapter(named: "mcp_search_tools", origin: agent) == nil)
        try await manager.save([server("Extra", count: 1)])
        #expect(await manager.isDeferredToolLoadingActive())
        #expect(await manager.guidance().joined().contains("Extra (1)"))
        let search = try #require(await manager.adapter(named: "mcp_search_tools", origin: agent))
        let result = try await search.execute(["query": "item_000", "server": "Extra"])
        #expect(result.output["tools"]?.arrayValue?.map { $0["serverName"] } == ["Extra"])
        await manager.disconnectAll()
    }

    @Test func disablePersistEditAndRestore() async throws {
        let legacy = #"{"id":"old","name":"Old","enabled":true,"kind":"local","command":"npx","args":[],"envKeys":[],"url":"","headerKeys":[]}"#
        #expect(try JSONDecoder().decode(ExternalMCPServerConfig.self, from: Data(legacy.utf8)).disabledTools.isEmpty)
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(inMemoryWithRoot: root)
        let secrets = InMemoryExternalMCPSecretStore()
        let manager = ExternalMCPManager(store: store, secrets: secrets)
        let entry = server("Repo", count: 26), name = "mcp_Repo__item_002"
        let id = entry.config.id
        try await manager.save([entry])
        let stale = try #require(await manager.adapter(named: name, origin: agent))
        let search = try #require(await manager.adapter(named: "mcp_search_tools", origin: agent))
        _ = try await search.execute(["query": "item_002"])
        #expect(await manager.definitions().contains { $0.name == name })
        try await manager.setToolEnabled(false, remoteName: "item_002", serverID: id)
        #expect(try await connected(manager, id).count == 26)
        #expect(await manager.adapter(named: name, origin: agent) == nil)
        #expect(await manager.definitions().map(\.name) == ["mcp_search_tools"])
        #expect(await manager.guidance().joined().contains("Repo (25)"))
        #expect(try await search.execute(["query": "item_002"]).output["tools"] == [])
        await #expect(throws: ToolError.self) { try await stale.execute([:]) }
        try await manager.setDisabledTools(["item_002", "item_001"], serverID: id)
        #expect(await manager.definitions().count == 24)
        #expect(await manager.snapshot().deferredToolLoading == false)
        #expect(await manager.guidance().joined().contains("item_025"))
        #expect(await manager.guidance().joined().contains(name) == false)
        try await manager.save([server("Renamed", count: 26)], replacing: id)
        await manager.disconnectAll()
        let fresh = ExternalMCPManager(store: store, secrets: secrets)
        #expect(try await fresh.server(id: id).config.disabledTools == ["item_001", "item_002"])
        await fresh.connectAllEnabled()
        #expect(try await connected(fresh, id).count == 26)
        #expect(await fresh.adapter(named: "mcp_Renamed__item_002", origin: agent) == nil)
        #expect(await fresh.definitions().count == 24)
        try await fresh.setToolEnabled(true, remoteName: "item_002", serverID: id)
        #expect(await fresh.adapter(named: "mcp_Renamed__item_002", origin: agent) != nil)
        #expect(await fresh.isDeferredToolLoadingActive())
        #expect(await fresh.snapshot().deferredToolLoading)
        await fresh.disconnectAll()
    }

    @Test func largeSchemasEvictOlderActivationsWithoutSplittingResults() throws {
        let server = ExternalMCPServerConfig(name: "Large", kind: .local)
        let entries: [JSONValue] = (0..<30).map { index in
            ["name": .string("lookup_\(index)"),
             "inputSchema": ["description": .string(String(repeating: "x", count: 80 * 1024))]]
        }
        let tools = try ExternalMCPManager.tools(entries, server: server, secrets: .init())
        var catalog = ExternalMCPToolCatalog(directExposureLimit: 24)
        catalog.install(tools, server: server)
        let first = try catalog.search(["query": ""], servers: [server])
        #expect(first.output["tools"]?.arrayValue?.count == 3)
        #expect(first.output["tools"]?.arrayValue?.first?["inputSchema"] == tools[0].inputSchema)
        _ = try catalog.search(["query": "lookup_29"], servers: [server])
        let definitions = catalog.definitions
        #expect(definitions.map(\.name) == ["mcp_search_tools", "mcp_Large__lookup_1",
                                           "mcp_Large__lookup_2", "mcp_Large__lookup_29"])
        #expect(JSONValue.array(definitions.map(\.inputSchema)).canonicalData().count < 256 * 1024)
    }

    @Test(arguments: ["count", "pages", "cursor", "bytes"])
    func discoveryDiagnostics(_ mode: String) async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ExternalMCPManager(store: try LocalStore(inMemoryWithRoot: root), secrets: InMemoryExternalMCPSecretStore())
        let entry = server("Limit", count: 1025, page: mode == "count" ? 100 : 1, mode: mode)
        try await manager.save([entry])
        guard case .failed(let reason) = await manager.snapshot().statuses[entry.config.id] else {
            await manager.disconnectAll()
            Issue.record("Expected a discovery limit error")
            return
        }
        let hint = ["count": "1024", "pages": "64", "cursor": "nextCursor", "bytes": "8"]
        let fragment = try #require(hint[mode])
        #expect(reason.contains(fragment))
        #expect(await manager.definitions().isEmpty)
    }

    private static let mock = #"""
import json, sys
count, size, mode = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
def tool(i):
    name = "item_%03d" % i
    if mode: return {"name": name}
    return {"name": name,
            "description": "Find \n  \t records " + "detail " * 320 + ("UniqueNeedle" if i == 359 else ""),
            "inputSchema": {"type": "object", "required": ["id"],
                            "properties": {"id": {"type": "string", "description": name + "x"*256}}},
            "annotations": {"readOnlyHint": i != 1, "destructiveHint": i == 2}}
for line in sys.stdin:
    msg = json.loads(line)
    if "id" not in msg: continue
    params = msg["params"]
    if msg["method"] == "initialize":
        result = {"protocolVersion": params["protocolVersion"]}
    elif msg["method"] == "tools/list":
        start = int(params.get("cursor", 0))
        end = min(start + size, count)
        result = {"tools": [tool(i) for i in range(start, end)]}
        if end < count: result["nextCursor"] = "1" if mode == "cursor" else str(end)
        if mode == "bytes": result["padding"] = "x" * 1048576
    else:
        assert msg["method"] == "tools/call"
        result = {"content": [{"type": "text", "text": params["name"]}]}
    print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}), flush=True)
"""#
}
