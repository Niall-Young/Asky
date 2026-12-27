import Contracts
import Foundation
import LocalStore
import Testing
import os
@testable import ToolService

/// Reap before removing the fixture directory, even on early return or cancellation.
func withMockServer(_ process: Process, run: () async throws -> Void) async throws {
    let control = PluginProcessControl()
    let identity = try await blockingWork { try control.launch(process) }
    let result: Result<Void, Error>
    do { result = .success(try await run()) } catch { result = .failure(error) }
    try await blockingWork { PluginProcessTree.terminate(process, launched: identity, wait: true) }
    #expect(!process.isRunning)
    try result.get()
}

struct ExternalMCPTests {
    @Test func untrustedReadHintAndRedaction() throws {
        let secrets = ExternalMCPServerSecrets(env: ["DEBUG": "1", "MODE": "production", "FLAG": "false",
            "HOME": "/tmp/demo", "PORT": "123456", "API_KEY": "credential"], oauthClientSecret: "abc")
        let value: JSONValue = ["credential": ["false", true, 1, "1 production /tmp/demo 123456 credential abc"]]
        #expect(secrets.redacting(value) == ["credential": ["false", true, 1, "1 production /tmp/demo 123456 ••• •••"]])
        let entry: JSONValue = ["name": "read", "annotations": ["readOnlyHint": true]]
        let server = ExternalMCPServerConfig(name: "test", kind: .remote, url: "https://remote.example")
        let tools = try ExternalMCPManager.tools([entry], server: server, secrets: secrets)
        #expect(tools.first?.definition.confirmation == .explicitDirectOtherwiseConfirm)
    }

    @Test func configFormats() throws {
        let json = #"{"mcpServers":{"git":{"command":"npx","args":["-y","a b"],"env":{"KEY":"token"}},"web":{"url":"http://127.0.0.1/mcp","headers":{"Authorization":"Bearer abc"}}}}"#
        let entries = try ExternalMCPConfigJSON.parse(json)
        #expect(entries.map(\.config.name) == ["git", "web"])
        #expect(entries[0].config.args == ["-y", "a b"])
        #expect(entries[0].config.envKeys == ["KEY"])
        #expect(entries[1].config.kind == .remote)
        #expect(entries[1].secrets.headers["Authorization"] == "Bearer abc")
        let pretty = try ExternalMCPConfigJSON.serialize(entries)
        #expect(pretty.contains("\n"))
        #expect(try ExternalMCPConfigJSON.parse(pretty).map(\.secrets) == entries.map(\.secrets))
        for raw in [#"{"name":" git ","command":"npx"}"#, #"{"git":{"command":"npx"}}"#,
                    #"{"mcpServers":{"git":{"command":"npx"}}}"#] {
            let parsed = try ExternalMCPConfigJSON.parse(raw)
            #expect(parsed.first?.config.name == "git")
            #expect(parsed.first?.config.command == "npx")
        }
        #expect(try ExternalMCPConfigJSON.parse(#"{"name":"web","url":"https://example.org"}"#).first?.config.kind == .remote)
        for raw in ["", "[]", "{}", #"{"mcpServers":{}}"#, #"{"git":{"command":" "}}"#,
                    #"{"name":"x","url":"file:///tmp/x"}"#, #"{"name":"x","url":"https://"}"#,
                    #"{"x":{"command":"a","url":"http://localhost"}}"#, #"{"x":{"command":"a","args":2}}"#,
                    #"{"X":{"command":"a"},"x":{"command":"b"}}"#,
                    #"{"name":"x","url":"http://localhost","headers":{"X":"a\r\nb"}}"#] {
            #expect(throws: ToolError.self) { try ExternalMCPConfigJSON.parse(raw) }
        }
    }

    @Test func safeToolNames() throws {
        let values = ["a-b", "a.b", "a b", "a_b", "a__b", "中文", "中文2", String(repeating: "z", count: 120)]
        let names = values.flatMap { server in values.map { ExternalMCPManager.toolName(server: server, tool: $0) } }
        #expect(Set(names).count == values.count * values.count)
        for name in names {
            #expect(name.count <= 64)
            #expect(name.range(of: #"^mcp_[a-zA-Z0-9_-]+__[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil)
        }
        #expect(ExternalMCPManager.toolName(server: "git", tool: "read_file") == "mcp_git__read_file")
        #expect(ExternalMCPManager.toolName(server: "a.b", tool: "a b") == names[10])
    }

    private func workspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func importEditAndRollback() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LocalStore(inMemoryWithRoot: dir)
        let secrets = InMemoryExternalMCPSecretStore()
        let manager = ExternalMCPManager(store: store, secrets: secrets)
        var entries = try ExternalMCPConfigJSON.parse(#"{"mcpServers":{"a":{"command":"npx","env":{"TOKEN":"sk-temp"}},"b":{"url":"http://localhost","headers":{"X-Key":"unique-value"}}}}"#)
        entries[0].config.enabled = false
        entries[1].config.enabled = false
        try await manager.save(entries)
        let id = entries[0].config.id
        let oldSettings = store.setting("external.mcp.servers")
        #expect(oldSettings?.contains("sk-temp") == false)
        #expect(oldSettings?.contains("unique-value") == false)
        let fresh = ExternalMCPManager(store: store, secrets: secrets)
        #expect(try await fresh.server(id: id) == entries[0])
        #expect(await fresh.snapshot().statuses[id] == .disabled)
        let duplicate = ParsedExternalMCPServer(config: .init(name: " B ", kind: .local, command: "git"))
        await #expect(throws: ToolError.self) { try await fresh.save([duplicate], replacing: id) }
        let updated = ParsedExternalMCPServer(config: .init(name: " renamed ", kind: .remote, url: "http://localhost"))
        try store.db.run("CREATE TRIGGER fail_mcp BEFORE UPDATE ON settings BEGIN SELECT RAISE(ABORT, 'fixture'); END")
        await #expect(throws: (any Error).self) { try await fresh.save([updated], replacing: id) }
        #expect(secrets.load()[id] == entries[0].secrets)
        #expect(store.setting("external.mcp.servers") == oldSettings)
        try store.db.run("DROP TRIGGER fail_mcp")
        try await fresh.save([updated], replacing: id)
        #expect(secrets.load()[id] == nil)
        #expect(secrets.load().count == 1)
        let saved = try await fresh.server(id: id)
        #expect(saved.config.name == "renamed")
        #expect(!saved.config.enabled)
        #expect(saved.config.envKeys.isEmpty)
    }

    @Test func localLifecycleAndPolicy() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("mock server.py")
        try Self.mock.write(to: script, atomically: true, encoding: .utf8)
        let store = try LocalStore(inMemoryWithRoot: dir)
        let secrets = InMemoryExternalMCPSecretStore()
        let confirmations = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let service = ToolService(store: store, policy: { .init(enabledSources: []) }, presenter: { preview in
            confirmations.withLock { $0.append(preview) }
            return .approved
        }, externalMCPSecrets: secrets, authorize: { _, _ in throw CancellationError() })
        let manager = service.externalMCP
        let config = ExternalMCPServerConfig(name: "mock", kind: .local, command: "/usr/bin/python3",
                                             args: [script.path, "$(echo literal)"])
        let entry = ParsedExternalMCPServer(config: config, secrets: .init(env: ["TEST_MCP": "unique-credential"]))
        try await manager.save([entry])
        #expect(secrets.load()[config.id] == entry.secrets)
        let stored = try #require(store.setting("external.mcp.servers"))
        #expect(stored.contains("TEST_MCP"))
        #expect(!stored.contains("unique-credential"))
        let agent = CallerOrigin.agent(sessionID: "test")
        let defs = await service.definitions(for: agent).filter { ExternalMCPManager.owns($0.name) }
        #expect(defs.count == 3)
        #expect(defs.allSatisfy { $0.agentExposable && !$0.externallyExposable })
        #expect(defs.first?.inputSchema["properties"] == .object([:]))
        #expect(Set(defs.map { ToolService.writeLockKey(for: $0) }) == ["mcp:mock"])
        #expect(await manager.guidance().first?.contains("mcp_mock__read") == true)
        func call(_ name: String, _ origin: CallerOrigin, _ intent: UserIntent = .explicitRequest,
                  _ args: JSONValue = [:]) async -> ExecutionResult {
            await service.submit(ActionRequest(tool: "mcp_mock__" + name, arguments: args, origin: origin, intent: intent))
        }
        for origin in [CallerOrigin.launcher, .mcp(instanceID: "test")] {
            #expect(await service.definitions(for: origin).allSatisfy { !ExternalMCPManager.owns($0.name) })
            #expect(await call("read", origin).error?.code == .notExposed)
        }
        let first = await call("read", agent, .aiSuggested)
        #expect(first.status == .completed)
        let pid = try #require(first.output?["structuredContent"]?["pid"]?.numberValue)
        #expect(await call("edit", agent, .aiSuggested).status == .suggestion)
        #expect(await call("edit", agent).status == .completed)
        #expect(confirmations.withLock { $0.isEmpty })
        #expect(await call("delete", agent, .explicitRequest, ["x": 42]).status == .completed)
        let shown = confirmations.withLock { $0 }
        #expect(shown.count == 1)
        #expect(shown.first?.target == "mock")
        #expect(shown.first?.changes.contains("delete") == true)
        #expect(shown.first?.details?.contains("42") == true)
        let failed = await call("edit", agent, .explicitRequest, ["fail": true])
        #expect(failed.error?.code == .adapterFailure)
        #expect(failed.error?.message.contains("unique-credential") == false)
        let large = await call("read", agent, .explicitRequest, ["large": true])
        #expect(large.output?["truncated"] == true)
        #expect((large.output?.canonicalData().count ?? 99999) < 65536)
        #expect(kill(Int32(pid), SIGKILL) == 0)
        for _ in 0..<100 where kill(Int32(pid), 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<100 {
            if await manager.snapshot().statuses[config.id] == .disconnected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await manager.snapshot().statuses[config.id] == .disconnected)
        let second = await call("read", agent)
        let nextPID = try #require(second.output?["structuredContent"]?["pid"]?.numberValue)
        #expect(pid != nextPID)
        #expect(await call("read", agent, .explicitRequest, ["rpcError": true]).error?.message == "bad request")
        let stale = await manager.adapter(named: "mcp_mock__edit", origin: agent)
        try await manager.setEnabled(false, id: config.id)
        #expect(kill(Int32(nextPID), 0) == -1)
        #expect(await manager.definitions().isEmpty)
        await #expect(throws: ToolError.self) { try await stale?.execute([:]) }
        try await manager.delete(id: config.id)
        #expect(secrets.load().isEmpty)
        #expect(await manager.snapshot().servers.isEmpty)
    }

    @Test func legacyEndpointOrigin() throws {
        for (scheme, port) in [("https", 443), ("http", 80)] {
            let base = try #require(URL(string: "\(scheme)://example.com/sse"))
            let explicit = try #require(URL(string: "\(scheme)://example.com:\(port)/messages"))
            #expect(try MCPHTTP.legacyEndpoint(" \n\(explicit.absoluteString)\t ", relativeTo: base) == explicit)
            #expect(try MCPHTTP.legacyEndpoint(base.absoluteString, relativeTo: explicit) == base)
            #expect(try MCPHTTP.legacyEndpoint(" \t/messages?sid=42\r\n", relativeTo: base).absoluteString ==
                    "\(scheme)://example.com/messages?sid=42")
        }
        let base = try #require(URL(string: "https://example.com/sse"))
        for address in [" \n", "http://example.com:443/messages", "//other.example/messages",
                        "https://example.com:8443/messages", "https://user@example.com/messages"] {
            #expect(throws: ToolError.self) { try MCPHTTP.legacyEndpoint(address, relativeTo: base) }
        }
    }

    @Test(arguments: ["json", "stream", "legacy", "empty"])
    func http(_ mode: String) async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("http_mock.py")
        try Self.mock.write(to: script, atomically: true, encoding: .utf8)
        let portFile = dir.appendingPathComponent("port")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, mode, portFile.path]
        // A synchronous Foundation wait can hang the test executor after the child exits.
        // Launch and reap through the production process-tree path: the whole fixture group
        // is collected with a bounded wait, even when a request fails.
        try await withMockServer(process) {
            try await exerciseHTTP(mode, dir: dir, portFile: portFile)
        }
    }

    private func exerciseHTTP(_ mode: String, dir: URL, portFile: URL) async throws {
        for _ in 0..<250 where !FileManager.default.fileExists(atPath: portFile.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try String(contentsOf: portFile, encoding: .utf8)
        let store = try LocalStore(inMemoryWithRoot: dir)
        let secrets = InMemoryExternalMCPSecretStore()
        let manager = ExternalMCPManager(store: store, secrets: secrets)
        let config = ExternalMCPServerConfig(name: mode, kind: .remote, url: "http://127.0.0.1:\(port)/mcp")
        let headers = ["Authorization": "Bearer secret-abc", "Accept": "ignored", "Content-Type": "ignored"]
        try await manager.save([.init(config: config, secrets: .init(headers: headers))])
        #expect(store.setting("external.mcp.servers")?.contains("secret-abc") == false)
        let status = await manager.snapshot().statuses[config.id]
        if mode == "empty" {
            guard case .connected(let tools, _) = status else {
                Issue.record("Expected a connected server with no tools, got \(String(describing: status))")
                await manager.disconnectAll()
                return
            }
            #expect(tools.isEmpty)
            #expect(await manager.guidance().isEmpty)
            await manager.disconnectAll()
            return
        }
        let adapter = await manager.adapter(named: "mcp_\(mode)__read", origin: .agent(sessionID: "a"))
        #expect(adapter != nil, "\(String(describing: status))")
        let result = try await adapter?.execute(["query": "hello"])
        #expect(result?.output["content"] == ["hello"])
        #expect(await manager.definitions().count == 3)
        await manager.disconnectAll()
        #expect(await manager.definitions().isEmpty)
    }

    private static let mock = #"""
import json, os, sys
initialized = False
def rpc(msg):
    global initialized
    method = msg["method"]
    if method == "notifications/initialized":
        initialized = True
        return
    if method == "initialize":
        assert msg["params"]["protocolVersion"] == "2025-06-18"
        result = {"protocolVersion":"2024-11-05" if sys.argv[1]=="legacy" else "2025-11-25"}
    elif method == "tools/list":
        assert initialized
        if sys.argv[1] == "empty":
            result = {"tools":[]}
        elif msg["params"].get("cursor") == "next":
            result = {"tools":[{"name":"edit"},{"name":"delete","annotations":{"destructiveHint":True}}]}
        else:
            result = {"tools":[{"name":"read","annotations":{"readOnlyHint":True}}],"nextCursor":"next"}
    else:
        assert method == "tools/call"
        args = msg["params"]["arguments"]
        if args.get("rpcError"):
            return json.dumps({"jsonrpc":"2.0","id":msg["id"],"error":{"code":-32602,"message":"bad request"}})
        text = args.get("query", "ok")
        if args.get("fail"): text = os.environ["TEST_MCP"]
        if args.get("large"): text = "x"*120000
        result = {"content":[{"type":"text","text":text}],"structuredContent":{"pid":os.getpid()},"isError":bool(args.get("fail"))}
    return json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":result})
if len(sys.argv) == 2:
    assert sys.argv[1] == "$(echo literal)" and os.environ["TEST_MCP"] == "unique-credential"
    sys.stderr.write("s"*150000)
    sys.stderr.flush()
    for line in sys.stdin:
        reply = rpc(json.loads(line))
        if reply:
            print(reply[:7], end="", flush=True)
            print(reply[7:], flush=True)
    sys.exit()
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import queue
mode = sys.argv[1]
events = queue.Queue()
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        assert mode == "legacy" and self.headers["Authorization"] == "Bearer secret-abc"
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.end_headers()
        self.wfile.write(b"event: endpoint\ndata:   /messages?sid=42 \t\n\n")
        while True: self.wfile.write(events.get())
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if mode == "legacy" and self.path == "/mcp":
            self.send_error(405)
            return
        assert mode != "legacy" or self.path == "/messages?sid=42"
        assert self.headers["Authorization"] == "Bearer secret-abc"
        assert self.headers["Accept"] == "application/json, text/event-stream"
        assert self.headers["Content-Type"] == "application/json"
        if data["method"] != "initialize":
            assert self.headers["Mcp-Session-Id"] == "abc"
            assert self.headers["MCP-Protocol-Version"] == ("2024-11-05" if mode=="legacy" else "2025-11-25")
        reply = rpc(data)
        self.send_response(202 if mode=="legacy" else (200 if reply else 204))
        self.send_header("Mcp-Session-Id","abc")
        self.send_header("Content-Type","application/json" if mode=="json" else "text/event-stream")
        self.end_headers()
        if not reply: return
        body = (': keepalive\r\n\r\ndata: {"id":"other"}\r\n\r\nevent: message\r\ndata: '+reply+'\r\n\r\n').encode()
        if mode=="legacy": events.put(body)
        else: self.wfile.write(reply.encode() if mode=="json" else body)
server = ThreadingHTTPServer(("127.0.0.1",0),Handler)
with open(sys.argv[2],"w") as f: f.write(str(server.server_port))
server.serve_forever()
"""#
}
