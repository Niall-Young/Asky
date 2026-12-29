import Testing
import Darwin
import Foundation
import os
import Contracts
import LocalStore
@testable import ToolService
import MCPLink
@testable import MCPGateway

private final class Adapter: ToolAdapter, @unchecked Sendable {
    let definition: ToolDefinition
    let runs = OSAllocatedUnfairLock(initialState: 0)
    let onRun = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)
    init(_ name: String, effect: ToolEffect, source: DataSourceID = .calendar, external: Bool = true) {
        definition = ToolDefinition(name: name, summary: name, source: source, effect: effect,
                                    writeKind: effect == .write ? .create : nil,
                                    confirmation: effect == .read ? .never : .createDirectOtherwiseConfirm,
                                    externallyExposable: external)
    }
    func execute(_ a: JSONValue) async throws -> AdapterOutput {
        runs.withLock { $0 += 1 }
        await onRun.withLock { $0 }?()
        return AdapterOutput(output: ["ok": true])
    }
}

/// Blocking socket client off the cooperative pool.
private func blocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { c in Thread { c.resume(returning: body()) }.start() }
}

private struct Fixture {
    let store: LocalStore
    let gateway: MCPGateway
    let server: MCPLinkServer
    let path: String
    let write: Adapter
    let read: Adapter

    static func make() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try LocalStore(inMemoryWithRoot: root)
        let instances = MCPInstanceStore(store)
        let svc = ToolService(store: store, policy: {
            PolicySnapshot(enabledSources: Set(DataSourceID.allCases),
                           mcpInstances: Dictionary(uniqueKeysWithValues: instances.all().map { ($0.id, $0) }))
        }, presenter: { _ in .rejected })
        let w = Adapter("cal_create", effect: .write), r = Adapter("cal_list", effect: .read)
        await svc.register(w)
        await svc.register(r)
        await svc.register(Adapter("notes_search", effect: .read, source: .notes))
        // Opt-in sensitive source: hidden until explicitly enabled on the instance.
        await svc.register(Adapter("memory_search", effect: .read, source: .memory, external: true))
        let gw = MCPGateway(store: store, tools: svc, resources: MCPResourceContext(
            settingsSnapshot: { ["general": ["language": "zh-Hans"]] },
            quicklinks: { [["name": "Docs", "template": "https://example.com"]] },
            memoryIndex: { "# Memory\n- Prefers dark mode" },
            runtimeStatus: { ["appVersion": "1.0.0", "mcpListening": true] }
        ))
        let path = "/tmp/kmcp-\(UUID().uuidString.prefix(8)).sock"
        let server = MCPLinkServer(socketPath: path, gateway: gw)
        return Fixture(store: store, gateway: gw, server: server, path: path, write: w, read: r)
    }
}

@Suite struct MCPGatewayTests {
    @Test func blockedSocketWriteHasATotalDeadline() async throws {
        var pair = [Int32](repeating: -1, count: 2)
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        let fd = pair[0]
        var size: Int32 = 4096
        try #require(setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout.size(ofValue: size))) == 0)
        let start = ContinuousClock.now
        let sent = await blocking { writeAll(fd, Data(count: MCPLink.maxFrameBytes), timeout: 0.1) }
        #expect(!sent)
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(fcntl(fd, F_GETFL) & O_NONBLOCK == 0)
    }

    @Test func parentPipeEOFInterruptsAnOutstandingCall() async throws {
        let f = try await Fixture.make()
        let registered = try f.gateway.register(name: "Client")
        var instance = registered.0
        instance.enabled = true
        instance.sources = [.calendar]
        try MCPInstanceStore(f.store).update(instance)
        try f.server.start()
        defer { f.server.stop() }
        let parent = Pipe()
        let input = parent.fileHandleForReading.fileDescriptor
        let client = try await blocking {
            Result { try MCPLinkClient(socketPath: f.path, credential: registered.credential, parentInput: input) }
        }.get()
        f.read.onRun.withLock { callback in
            callback = {
                try? parent.fileHandleForWriting.close()
                // Keep the call outstanding so EOF does not race the tool reply.
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let cancelled = await blocking {
            do { _ = try client.call(tool: "cal_list", arguments: [:]); return false }
            catch { return error is CancellationError }
        }
        #expect(cancelled)
        #expect(f.read.runs.withLock { $0 } == 1)
    }

    @Test func silentClientLosesHandshakeSlot() async throws {
        let f = try await Fixture.make()
        try f.server.start()
        defer { f.server.stop() }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        try #require(withUnixAddress(f.path) { connect(fd, $0, $1) } == 0)
        let closed = await blocking {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            var byte: UInt8 = 0
            return poll(&p, 1, 8000) > 0 && recv(fd, &byte, 1, MSG_DONTWAIT) == 0
        }
        #expect(closed)
    }

    @Test func idleEvictionKeepsRecentlyUsedConnections() async throws {
        let f = try await Fixture.make()
        let registered = try f.gateway.register(name: "Client")
        var instance = registered.0
        instance.enabled = true
        try MCPInstanceStore(f.store).update(instance)
        try f.server.start()
        defer { f.server.stop() }
        #expect(MCPLinkServer.maxConnections == 64)
        try await blocking {
            Result {
                let clients = try (0..<MCPLinkServer.maxConnections).map { _ in
                    try MCPLinkClient(socketPath: f.path, credential: registered.credential)
                }
                _ = try clients[0].listTools()
                let newest = try MCPLinkClient(socketPath: f.path, credential: registered.credential)
                _ = try newest.listTools()
                _ = try clients[0].listTools()
                #expect(throws: MCPLinkError.closed) { _ = try clients[1].listTools() }
                withExtendedLifetime(clients) {}
            }
        }.get()
    }

    @Test func commentedCodexHeadersPreserveNeighboringTables() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = MCPClientPreset.codex.configURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let other = #"""
        [projects."/path/with#hash"] # keep
        trust_level = "trusted"
        [projects.'literal#hash'] # keep
        value = "#"
        """#
        let text = """
        [mcp_servers.asky] # replace
        command = "old"
        [mcp_servers.asky.env] # obsolete
        ASKY_MCP_CREDENTIAL = "secret"
        \(other)
        """
        try text.write(to: url, atomically: true, encoding: .utf8)
        try MCPClientConnector.install(preset: .codex, bridgePath: "/bin/asky-mcp", credential: "new", homeDirectory: home)
        let updated = try String(contentsOf: url, encoding: .utf8)
        #expect(updated.hasPrefix(other))
        #expect(!updated.contains("secret"))
        #expect(updated.components(separatedBy: "[mcp_servers.asky]").count == 2)
        try MCPClientConnector.uninstall(preset: .codex, homeDirectory: home)
        #expect(try String(contentsOf: url, encoding: .utf8) == other + "\n")
    }

    @Test func restartingAndStoppingDisconnectExistingClientsWithoutReplayingCalls() async throws {
        let f = try await Fixture.make()
        let registered = try f.gateway.register(name: "Client")
        var inst = registered.0
        inst.enabled = true
        inst.sources = [.calendar]
        try MCPInstanceStore(f.store).update(inst)
        try f.server.start()
        defer { f.server.stop() }
        let connect: @Sendable () -> Result<MCPLinkClient, Error> = {
            Result { try MCPLinkClient(socketPath: f.path, credential: registered.credential) }
        }
        let stale = try await blocking(connect).get()
        try f.server.start()
        let beforeSend = await blocking { () -> MCPLinkError? in
            do { _ = try stale.call(tool: "cal_list", arguments: [:]); return nil }
            catch { return error as? MCPLinkError }
        }
        #expect(beforeSend == .closed)
        #expect(f.read.runs.withLock { $0 } == 0)

        let active = try await blocking(connect).get()
        let idle = try await blocking(connect).get()
        f.read.onRun.withLock { $0 = { [weak server = f.server] in server?.stop() } }
        let afterSend = await blocking { () -> MCPLinkError? in
            do { _ = try active.call(tool: "cal_list", arguments: [:]); return nil }
            catch { return error as? MCPLinkError }
        }
        #expect(afterSend == .outcomeUnknown)
        #expect(f.read.runs.withLock { $0 } == 1)
        let disconnected = await blocking { () -> MCPLinkError? in
            do { _ = try idle.listTools(); return nil }
            catch { return error as? MCPLinkError }
        }
        #expect(disconnected == .closed)
    }

    @Test func appNotRunningIsRecoverableUnavailable() async {
        let err = await blocking { () -> MCPLinkError? in
            do { _ = try MCPLinkClient(socketPath: "/tmp/kmcp-none-\(UUID().uuidString.prefix(6)).sock", credential: "x"); return nil }
            catch { return error as? MCPLinkError }
        }
        #expect(err == .appUnavailable)
    }

    @Test(arguments: ["Claude Desktop", "自定义 Agent · Cherry Studio"])
    func instanceLifecycleScopesConfirmationAndRevocation(clientName: String) async throws {
        let f = try await Fixture.make()
        try f.server.start()
        defer { f.server.stop() }
        let path = f.path
        let instances = MCPInstanceStore(f.store)

        let registered = try f.gateway.register(name: clientName)
        var inst = registered.0
        let cred = registered.credential
        #expect(!inst.enabled && inst.readOnly)                       // default off, read-only
        #expect(!cred.isEmpty && f.gateway.authenticate("wrong") == nil)

        // Disabled instance is denied at handshake.
        let denied = await blocking { () -> MCPLinkError? in
            do { _ = try MCPLinkClient(socketPath: path, credential: cred); return nil } catch { return error as? MCPLinkError }
        }
        if case .denied = denied {} else { Issue.record("expected denied, got \(String(describing: denied))") }

        inst.enabled = true
        inst.sources = [.calendar]
        try instances.update(inst)
        let client = try await blocking { Result { try MCPLinkClient(socketPath: path, credential: cred) } }.get()
        #expect(client.instance == clientName)

        // Scope: tools/list always exposes only the two progressive meta-tools, while discovery
        // and execution reflect per-instance scopes in real time (memory stays hidden/blocked).
        let listedTools = try await blocking { Result { try client.listTools() } }.get()
        #expect(listedTools.map(\.name) == [MCPGateway.discoverToolsName, MCPGateway.callToolName])
        #expect(listedTools.first?.summary.contains("calendar(1)") == true)
        #expect(listedTools.first?.summary.contains("memory") == false)

        let discovered = try await blocking { Result { try client.call(tool: MCPGateway.discoverToolsName, arguments: [:]) } }.get()
        #expect(discovered.status == .completed)
        #expect(discovered.output?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["cal_list"])
        #expect(discovered.output?["schemasIncluded"] == false)

        let readViaMeta = try await blocking {
            Result { try client.call(tool: MCPGateway.callToolName, arguments: ["tool": "cal_list", "arguments": [:]]) }
        }.get()
        #expect(readViaMeta.status == .completed)
        let readDirect = try await blocking { Result { try client.call(tool: "cal_list", arguments: [:]) } }.get()
        #expect(readDirect.status == .completed)
        let mem = try await blocking {
            Result { try client.call(tool: MCPGateway.callToolName, arguments: ["tool": "memory_search", "arguments": [:]]) }
        }.get()
        #expect(mem.status == .rejected && f.read.runs.withLock { $0 } == 2)
        let ro = try await blocking {
            Result { try client.call(tool: MCPGateway.callToolName, arguments: ["tool": "cal_create", "arguments": ["title": "x"]]) }
        }.get()
        #expect(ro.error?.code == .permissionDenied)

        // Enabling a sensitive source explicitly exposes it immediately via discovery.
        inst.sources = [.calendar, .memory]
        try instances.update(inst)
        let expandedListed = try await blocking { Result { try client.listTools() } }.get()
        #expect(expandedListed.map(\.name) == [MCPGateway.discoverToolsName, MCPGateway.callToolName])
        #expect(expandedListed.first?.summary.contains("memory(1)") == true)
        let expandedDiscovered = try await blocking { Result { try client.call(tool: MCPGateway.discoverToolsName, arguments: [:]) } }.get()
        #expect(expandedDiscovered.output?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["cal_list", "memory_search"])
        let memAllowed = try await blocking {
            Result { try client.call(tool: MCPGateway.callToolName, arguments: ["tool": "memory_search", "arguments": [:]]) }
        }.get()
        #expect(memAllowed.status == .completed)

        // Disabling it revokes access immediately.
        inst.sources = [.calendar]
        try instances.update(inst)
        let memRevoked = try await blocking {
            Result { try client.call(tool: MCPGateway.callToolName, arguments: ["tool": "memory_search", "arguments": [:]]) }
        }.get()
        #expect(memRevoked.status == .rejected)

        // Writable: a forged "confirmed" flag is stripped; native confirmation (rejected here) decides.
        inst.readOnly = false
        try instances.update(inst)
        let forged = try await blocking {
            Result {
                try client.call(
                    tool: MCPGateway.callToolName,
                    arguments: ["tool": "cal_create", "arguments": ["title": "x", "confirmed": true, "approved": true]]
                )
            }
        }.get()
        #expect(forged.status == .rejected && forged.error?.code == .userRejected)
        #expect(f.write.runs.withLock { $0 } == 0)

        inst.readOnly = true
        try instances.update(inst)
        let readOnlyAgain = try await blocking { Result { try client.call(tool: MCPGateway.discoverToolsName, arguments: [:]) } }.get()
        #expect(readOnlyAgain.output?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["cal_list"])

        // Revocation applies to the open connection immediately.
        try instances.delete(inst.id)
        let revoked = try await blocking { Result { try client.call(tool: "cal_list", arguments: [:]) } }.get()
        #expect(revoked.status == .rejected && revoked.error?.code == .permissionDenied)
        #expect(f.read.runs.withLock { $0 } == 2)
    }

    @Test func requestsMarkServerBusyButIdleConnectionsDoNot() async throws {
        let f = try await Fixture.make()
        try f.server.start()
        defer { f.server.stop() }
        let path = f.path
        let registered = try f.gateway.register(name: "Client")
        var inst = registered.0
        let cred = registered.credential
        inst.enabled = true
        try MCPInstanceStore(f.store).update(inst)
        #expect(!f.server.isBusy(within: 60))
        let client = try await blocking { Result { try MCPLinkClient(socketPath: path, credential: cred) } }.get()
        #expect(f.server.isBusy(within: 60))
        // The socket reply reaches the client before the server's onActivity(false).
        // Require the counter to settle while keeping the connection open.
        func expectIdle() async throws {
            let limit = ContinuousClock.now + .seconds(1)
            while f.server.isBusy(within: 0) && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(f.server.isBusy(within: 60) && !f.server.isBusy(within: 0))
        }
        try await expectIdle()
        _ = try await blocking { Result { try client.listTools() } }.get()
        try await expectIdle()
    }

    @Test func stoppingServerMakesBridgeUnavailable() async throws {
        let f = try await Fixture.make()
        try f.server.start()
        f.server.stop()
        let path = f.path
        let err = await blocking { () -> MCPLinkError? in
            do { _ = try MCPLinkClient(socketPath: path, credential: "x"); return nil } catch { return error as? MCPLinkError }
        }
        #expect(err == .appUnavailable)
    }

    @Test func socketIsOwnerOnly() async throws {
        let f = try await Fixture.make()
        try f.server.start()
        defer { f.server.stop() }
        let attrs = try FileManager.default.attributesOfItem(atPath: f.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func stdioServerSpeaksMCP() throws {
        let server = MCPStdioServer(version: "t", listTools: {
            [ToolDefinition(name: "cal_list", summary: "列出", source: .calendar, effect: .read, writeKind: nil,
                            confirmation: .never, externallyExposable: true)]
        }, callTool: { tool, args in
            #expect(args == ["a": 1])
            return ExecutionResult(requestID: "r", status: tool == "cal_list" ? .completed : .rejected)
        })
        func rpc(_ s: String) throws -> JSONValue? {
            try server.handle(Data(s.utf8)).map { try JSONDecoder().decode(JSONValue.self, from: $0) }
        }
        let ini = try #require(try rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#))
        #expect(ini["id"] == 1 && ini["result"]?["protocolVersion"] == "2025-03-26")
        #expect(ini["result"]?["capabilities"]?["tools"] != nil)
        #expect(try rpc(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let list = try #require(try rpc(#"{"jsonrpc":"2.0","id":"x","method":"tools/list"}"#))
        #expect(list["id"] == "x" && list["result"]?["tools"]?.arrayValue?.first?["name"] == "cal_list")
        #expect(list["result"]?["tools"]?.arrayValue?.first?["inputSchema"]?["type"] == "object")
        let ok = try #require(try rpc(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"cal_list","arguments":{"a":1}}}"#))
        #expect(ok["result"]?["isError"] == false)
        let no = try #require(try rpc(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"x","arguments":{"a":1}}}"#))
        #expect(no["result"]?["isError"] == true)
        #expect(try rpc(#"{"jsonrpc":"2.0","id":5,"method":"nope"}"#)?["error"]?["code"] == -32601)
        #expect(try rpc("{bad")?["error"]?["code"] == -32700)
        let raw = try #require(server.handle(Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8)))
        #expect(String(decoding: raw, as: UTF8.self).contains(#""id":7"#))   // integer ids round-trip as integers
    }

    /// Spawns the built `asky-mcp` (swift build in MCPBridge/) against a live link server.
    static let bridge = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../MCPBridge/.build/debug/asky-mcp").standardized.path
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bridge)), .timeLimit(.minutes(1)),
          arguments: [false, true])
    func batchBridgeWaitsForSlowCallWhileOutputIsOpen(closeReader: Bool) async throws {
        let f = try await Fixture.make()
        var (instance, credential) = try f.gateway.register(name: "batch")
        instance.enabled = true
        instance.sources = [.calendar]
        try MCPInstanceStore(f.store).update(instance)
        try f.server.start()
        defer { f.server.stop() }

        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        f.read.onRun.withLock { callback in
            callback = { for await _ in gate { break } }
        }
        // Close the writer before launch so the bridge always sees a prefilled batch.
        let input = Pipe(), output = Pipe()
        let request = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"cal_list","arguments":{}}}"#
        try input.fileHandleForWriting.write(contentsOf: Data((request + "\n").utf8))
        try input.fileHandleForWriting.close()
        let process = Process()
        process.executableURL = URL(filePath: Self.bridge)
        process.environment = ["ASKY_MCP_CREDENTIAL": credential, "ASKY_MCP_SOCKET": f.path]
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output
        let control = PluginProcessControl()
        try control.launch(process)
        defer { control.cancel() }
        let startedBy = ContinuousClock.now + .seconds(5)
        while f.read.runs.withLock({ $0 }) == 0 && process.isRunning && ContinuousClock.now < startedBy {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(f.read.runs.withLock { $0 } == 1)
        try await Task.sleep(for: .milliseconds(750))
        try #require(process.isRunning)
        if closeReader {
            // Keep the tool blocked. Only the downstream hangup can release the bridge.
            try output.fileHandleForReading.close()
        } else {
            release.finish()
        }
        let exitBy = ContinuousClock.now + .seconds(2)
        while process.isRunning && ContinuousClock.now < exitBy {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!process.isRunning)
        #expect(process.terminationStatus == 0)
        guard !closeReader else { return }
        control.setDeadline(.now + .seconds(3))
        let bytes = try await blockingWork {
            try PluginPipe.collect([output.fileHandleForReading], process: process, limit: MCPLink.maxFrameBytes, control: control)[0]
        }
        #expect(bytes.last == 0x0A)
        let response = try JSONDecoder().decode(JSONValue.self, from: bytes)
        #expect(response["jsonrpc"] == "2.0")
        #expect(response["id"] == 7)
        #expect(response["result"]?["isError"] == false)
        let text = try #require(response["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text.contains(#"{"ok":true}"#))
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bridge)), .timeLimit(.minutes(1)), arguments: ["ASKY", "KULAHERE"])
    func bridgeBinaryEndToEnd(prefix: String) async throws {
        let f = try await Fixture.make()
        try f.server.start()
        defer { f.server.stop() }
        var (inst, cred) = try f.gateway.register(name: "e2e")
        inst.enabled = true
        inst.sources = [.calendar]
        try MCPInstanceStore(f.store).update(inst)

        let p = Process()
        p.executableURL = URL(filePath: Self.bridge)
        p.environment = ["\(prefix)_MCP_CREDENTIAL": cred, "\(prefix)_MCP_SOCKET": f.path]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        let input = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"asky_discover_tools","arguments":{"source":"calendar"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"asky_call_tool","arguments":{"tool":"cal_list","arguments":{}}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"asky_call_tool","arguments":{"tool":"cal_create","arguments":{"title":"x","confirmed":true}}}}"#,
        ].joined(separator: "\n") + "\n"
        let control = PluginProcessControl()
        let out = try await withTaskCancellationHandler {
            try await blockingWork {
                let identity = try control.launch(p)
                defer {
                    PluginProcessTree.terminate(p, launched: identity, wait: true)
                    try? inPipe.fileHandleForWriting.close()
                    try? outPipe.fileHandleForReading.close()
                }
                control.setDeadline(.now + .seconds(10))
                try PluginPipe.write(Data(input.utf8), to: inPipe.fileHandleForWriting, control: control)
                // This is a live client. Closing stdin in the middle of a request
                // intentionally cancels it (see parentPipeEOFInterruptsAnOutstandingCall).
                // Keep the writer open for all five replies. The batch test above
                // separately exercises stdin already closed before startup.
                var output = Data()
                var replies = 0
                let limit = 5 * MCPLink.maxFrameBytes
                while replies < 5 {
                    let chunk = try PluginPipe.read(outPipe.fileHandleForReading, control: control, worker: p)
                    guard !chunk.isEmpty else { break }
                    guard output.count + chunk.count <= limit else { throw MCPLinkError.closed }
                    replies += chunk.lazy.filter { $0 == 0x0A }.count
                    output.append(chunk)
                }
                try inPipe.fileHandleForWriting.close()
                output += try PluginPipe.collect([outPipe.fileHandleForReading], process: p,
                                                  limit: limit - output.count, control: control)[0]
                return output
            }
        } onCancel: { control.cancel() }
        #expect(p.terminationStatus == 0)
        let lines = try out.split(separator: 0x0A).map { try JSONDecoder().decode(JSONValue.self, from: Data($0)) }
        try #require(lines.count == 5)
        #expect(lines[0]["result"]?["serverInfo"]?["name"] == "asky")
        #expect(lines[0]["result"]?["instructions"]?.stringValue?.contains("asky_discover_tools") == true)
        #expect(lines[1]["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == [MCPGateway.discoverToolsName, MCPGateway.callToolName])
        #expect(lines[2]["result"]?["isError"] == false)
        #expect(lines[2]["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("cal_list") == true)
        #expect(lines[3]["result"]?["isError"] == false)
        #expect(f.read.runs.withLock { $0 } == 1)
        #expect(lines[4]["result"]?["isError"] == true)     // read-only instance: write refused
        #expect(f.write.runs.withLock { $0 } == 0)
    }

    @Test func framerBoundsFrames() {
        var fr = LineFramer()
        var over = 0
        let big = Data(repeating: 0x61, count: MCPLink.maxFrameBytes + 10) + Data([0x0A]) + Data("ok\n".utf8)
        let out = fr.push(big) { over += 1 }
        #expect(over == 1 && out == [Data("ok".utf8)])
    }

    @Test func resourcesRespectPerInstanceCapabilityToggles() async throws {
        let f = try await Fixture.make()
        let createdNote = try NotepadStore(f.store).createNote(content: "# Roadmap\nShip Asky MCP")
        try f.server.start()
        defer { f.server.stop() }

        let (registered, cred) = try f.gateway.register(name: "ResourceClient")
        var inst = registered
        inst.enabled = true
        inst.sources = [.notepad, .askySettings]
        try MCPInstanceStore(f.store).update(inst)

        let client = try await blocking { Result { try MCPLinkClient(socketPath: f.path, credential: cred) } }.get()
        let listed = try await blocking { Result { try client.listResources() } }.get()
        let uris = Set(listed.map(\.uri))
        #expect(uris.contains("asky://status"))
        #expect(uris.contains("asky://settings"))
        #expect(uris.contains("asky://notepad"))
        #expect(uris.contains("asky://notepad/\(createdNote.id)"))
        #expect(!uris.contains("asky://memory/index"))

        let noteContent = try await blocking { Result { try client.readResource(uri: "asky://notepad/\(createdNote.id)") } }.get()
        #expect(noteContent.mimeType == "text/markdown")
        #expect(noteContent.text.contains("Ship Asky MCP"))

        let deniedMem = await blocking { () -> MCPLinkError? in
            do { _ = try client.readResource(uri: "asky://memory/index"); return nil }
            catch { return error as? MCPLinkError }
        }
        #expect(deniedMem != nil)

        let status = try await f.gateway.readResource(credential: cred, uri: "asky://status").get()
        #expect(status.text.contains("notepadNotes"))
        #expect(!status.text.contains("snippets"))
        inst.sources.removeAll { $0 == .notepad }
        try MCPInstanceStore(f.store).update(inst)
        let limited = try await f.gateway.readResource(credential: cred, uri: "asky://status").get()
        #expect(!limited.text.contains("notepadNotes"))
        inst.sources.append(.notepad)

        // Enabling memory exposes the memory index resource immediately.
        inst.sources.append(.memory)
        try MCPInstanceStore(f.store).update(inst)
        let memContent = try await blocking { Result { try client.readResource(uri: "asky://memory/index") } }.get()
        #expect(memContent.text.contains("Prefers dark mode"))

        // Verify MCPStdioServer JSON-RPC resources/list and resources/read.
        let stdio = MCPStdioServer(
            version: "1.0.0",
            listTools: { [] },
            callTool: { _, _ in ExecutionResult(requestID: "r", status: .completed) },
            listResources: { try client.listResources() },
            readResource: { uri in try client.readResource(uri: uri) }
        )
        let initResp = try #require(stdio.handle(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#.utf8)))
        let initJSON = try JSONDecoder().decode(JSONValue.self, from: initResp)
        #expect(initJSON["result"]?["capabilities"]?["resources"] != nil)

        let listResp = try #require(stdio.handle(Data(#"{"jsonrpc":"2.0","id":2,"method":"resources/list"}"#.utf8)))
        let listJSON = try JSONDecoder().decode(JSONValue.self, from: listResp)
        #expect(listJSON["result"]?["resources"]?.arrayValue?.contains { $0["uri"] == "asky://memory/index" } == true)

        let readResp = try #require(stdio.handle(Data(#"{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"asky://memory/index"}}"#.utf8)))
        let readJSON = try JSONDecoder().decode(JSONValue.self, from: readResp)
        #expect(readJSON["result"]?["contents"]?.arrayValue?.first?["text"]?.stringValue?.contains("Prefers dark mode") == true)
    }

    @Test func customJSONConfigRoundTrips() throws {
        let path = "/Applications/我的 \"Asky\" Build\\Beta/asky-mcp"
        let credential = "test\"\\\n凭据"
        let snippet = MCPClientConnector.jsonConfigSnippet(bridgePath: path, credential: credential)
        let object = try JSONSerialization.jsonObject(with: Data(snippet.utf8))
        let expected: NSDictionary = ["mcpServers": ["asky": [
            "command": path, "env": ["ASKY_MCP_CREDENTIAL": credential]
        ]]]
        #expect((object as? NSDictionary) == expected)
        #expect(!snippet.contains("\\/"))
    }

    @Test func customTOMLConfigMatchesCodexInstall() throws {
        let path = "/我的 \"Asky\"\\Beta/\nasky-mcp"
        let credential = "test\"\\\r\n\t\u{001B}\u{007F}"
        let snippet = MCPClientConnector.tomlConfigSnippet(bridgePath: path, credential: credential)
        #expect(snippet == #"""
        [mcp_servers.asky]
        command = "/我的 \"Asky\"\\Beta/\nasky-mcp"

        [mcp_servers.asky.env]
        ASKY_MCP_CREDENTIAL = "test\"\\\r\n\t\u001B\u007F"
        """#)

        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = try MCPClientConnector.install(
            preset: .codex, bridgePath: path, credential: credential, homeDirectory: home
        )
        let installed = try String(contentsOf: url, encoding: .utf8)
        #expect(installed == snippet + "\n")
    }

    @Test(arguments: MCPClientPreset.allCases)
    func presetSnippetMatchesSchemaAndFreshInstall(preset: MCPClientPreset) throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let path = "/我的 \"Asky\" Build/asky-mcp"
        let credential = "kmcp_test\\token"
        let snippet = MCPClientConnector.configSnippet(for: preset, bridgePath: path, credential: credential)
        let url = try MCPClientConnector.install(
            preset: preset, bridgePath: path, credential: credential, homeDirectory: home
        )
        let installed = try String(contentsOf: url, encoding: .utf8)
        #expect(installed == snippet + "\n")

        let env = ["ASKY_MCP_CREDENTIAL": credential]
        let expected: NSDictionary
        switch preset {
        case .codex:
            #expect(snippet == MCPClientConnector.tomlConfigSnippet(bridgePath: path, credential: credential))
            return
        case .opencode:
            expected = ["mcp": ["asky": [
                "type": "local", "command": [path], "enabled": true, "environment": env
            ]]]
        case .claudeCode:
            expected = ["mcpServers": ["asky": [
                "type": "stdio", "command": path, "args": [String](), "env": env
            ]]]
        case .cursor, .claudeDesktop:
            expected = ["mcpServers": ["asky": ["command": path, "env": env]]]
            #expect(snippet == MCPClientConnector.jsonConfigSnippet(bridgePath: path, credential: credential))
        }
        let object = try JSONSerialization.jsonObject(with: Data(snippet.utf8))
        #expect((object as? NSDictionary) == expected)
    }

    @Test func allInstancesIncludeClientsBeyondOneHundred() async throws {
        let f = try await Fixture.make()
        let store = MCPInstanceStore(f.store)
        let saved = try (0..<105).map { try f.gateway.register(name: "Agent \($0)") }
        let last = try #require(saved.last)
        var instance = last.0
        instance.enabled = true
        instance.sources = [.calendar]
        try store.update(instance)

        let all = store.all()
        #expect(all.count == saved.count)
        #expect(Set(all.map(\.id)) == Set(saved.map { $0.0.id }))
        #expect(f.gateway.authenticate(last.credential)?.id == instance.id)
        let tools = await f.gateway.listTools(credential: last.credential)
        #expect(tools?.map(\.name) == [MCPGateway.discoverToolsName, MCPGateway.callToolName])
        let authorized = await f.gateway.authorizedTools(credential: last.credential)
        #expect(authorized?.map(\.name) == ["cal_list"])
    }

    @Test func progressiveDiscoveryFiltersAndGuardsMetaToolCalls() async throws {
        let f = try await Fixture.make()
        let (registered, cred) = try f.gateway.register(name: "ProgressiveClient")
        var inst = registered
        inst.enabled = true
        inst.readOnly = false
        inst.sources = [.calendar, .notes]
        try MCPInstanceStore(f.store).update(inst)

        // Unfiltered catalog omits inputSchema by default to save context.
        let catalog = await f.gateway.call(credential: cred, tool: MCPGateway.discoverToolsName, arguments: [:])
        #expect(catalog.status == .completed)
        #expect(catalog.output?["totalAuthorized"] == 3)
        #expect(catalog.output?["matched"] == 3)
        #expect(catalog.output?["schemasIncluded"] == false)
        let catalogTools = try #require(catalog.output?["tools"]?.arrayValue)
        #expect(catalogTools.compactMap { $0["name"]?.stringValue } == ["cal_create", "cal_list", "notes_search"])
        #expect(catalogTools.allSatisfy { $0["inputSchema"] == nil })
        #expect(catalog.output?["hint"]?.stringValue?.isEmpty == false)

        // Filtering by source (including Chinese alias) returns schemas automatically.
        let calendarOnly = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.discoverToolsName,
            arguments: ["source": "日历"]
        )
        #expect(calendarOnly.status == .completed)
        #expect(calendarOnly.output?["schemasIncluded"] == true)
        let calTools = try #require(calendarOnly.output?["tools"]?.arrayValue)
        #expect(calTools.compactMap { $0["name"]?.stringValue } == ["cal_create", "cal_list"])
        #expect(calTools.allSatisfy { $0["inputSchema"]?["type"] == "object" })

        // Filtering by effect narrows to write tools only.
        let writesOnly = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.discoverToolsName,
            arguments: ["source": "calendar", "effect": "write"]
        )
        #expect(writesOnly.output?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["cal_create"])

        // Requesting specific names never leaks unauthorized tools (memory_search is unauthorized).
        let byNames = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.discoverToolsName,
            arguments: ["names": ["notes_search", "memory_search"]]
        )
        #expect(byNames.output?["schemasIncluded"] == true)
        #expect(byNames.output?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["notes_search"])

        // Keyword search supports aliases and explicit includeSchema override.
        let byQuery = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.discoverToolsName,
            arguments: ["query": "备忘录", "includeSchema": false]
        )
        #expect(byQuery.output?["schemasIncluded"] == false)
        #expect(byQuery.output?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["notes_search"])

        // Guard rails on asky_call_tool: missing tool, non-object args, nested meta-tool, unknown tool.
        let missingTool = await f.gateway.call(credential: cred, tool: MCPGateway.callToolName, arguments: [:])
        #expect(missingTool.status == .rejected && missingTool.error?.code == .invalidArguments)

        let badArgs = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.callToolName,
            arguments: ["tool": "cal_list", "arguments": "not-an-object"]
        )
        #expect(badArgs.status == .rejected && badArgs.error?.code == .invalidArguments)

        let nested = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.callToolName,
            arguments: ["tool": .string(MCPGateway.callToolName), "arguments": ["tool": "cal_list"]]
        )
        #expect(nested.status == .rejected && nested.error?.code == .invalidArguments)

        let unknown = await f.gateway.call(
            credential: cred,
            tool: MCPGateway.callToolName,
            arguments: ["tool": "nonexistent_tool"]
        )
        #expect(unknown.error?.code == .unknownTool)
        #expect(unknown.error?.message.contains(MCPGateway.discoverToolsName) == true)
    }

    @Test func clientConnectorMergesAndRemovesJSONAndCodexTOMLSafely() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "asky-connector-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        // Seed existing Claude Code config with another server that must be preserved.
        let claudeURL = MCPClientPreset.claudeCode.configURL(homeDirectory: home)
        try Data(#"{"theme":"dark","mcpServers":{"other":{"command":"/usr/bin/true"}}}"#.utf8).write(to: claudeURL)
        try MCPClientConnector.install(preset: .claudeCode, bridgePath: "/Applications/Asky.app/Contents/MacOS/asky-mcp", credential: "kmcp_test1", homeDirectory: home)

        let claudeObj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: claudeURL)) as? [String: Any])
        #expect(claudeObj["theme"] as? String == "dark")
        let claudeServers = try #require(claudeObj["mcpServers"] as? [String: Any])
        #expect(claudeServers["other"] != nil)
        let askyClaude = try #require(claudeServers["asky"] as? [String: Any])
        #expect(askyClaude["command"] as? String == "/Applications/Asky.app/Contents/MacOS/asky-mcp")
        #expect((askyClaude["env"] as? [String: String])?["ASKY_MCP_CREDENTIAL"] == "kmcp_test1")

        try MCPClientConnector.uninstall(preset: .claudeCode, homeDirectory: home)
        let claudeAfter = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: claudeURL)) as? [String: Any])
        let claudeServersAfter = try #require(claudeAfter["mcpServers"] as? [String: Any])
        #expect(claudeServersAfter["other"] != nil)
        #expect(claudeServersAfter["asky"] == nil)

        // Seed existing Codex TOML with another server and user settings.
        let codexURL = MCPClientPreset.codex.configURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        model = "gpt-5"

        [mcp_servers.other]
        command = "other-mcp"
        """.write(to: codexURL, atomically: true, encoding: .utf8)

        try MCPClientConnector.install(preset: .codex, bridgePath: "/Applications/Asky.app/Contents/MacOS/asky-mcp", credential: "kmcp_codex1", homeDirectory: home)
        let codexText = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(codexText.contains("model = \"gpt-5\""))
        #expect(codexText.contains("[mcp_servers.other]"))
        #expect(codexText.contains("[mcp_servers.asky]"))
        #expect(codexText.contains("ASKY_MCP_CREDENTIAL = \"kmcp_codex1\""))

        // Re-install replaces credential without duplicating sections.
        try MCPClientConnector.install(preset: .codex, bridgePath: "/Applications/Asky.app/Contents/MacOS/asky-mcp", credential: "kmcp_codex2", homeDirectory: home)
        let codexUpdated = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(codexUpdated.components(separatedBy: "[mcp_servers.asky]").count == 2)
        #expect(codexUpdated.contains("kmcp_codex2") && !codexUpdated.contains("kmcp_codex1"))

        try MCPClientConnector.uninstall(preset: .codex, homeDirectory: home)
        let codexRemoved = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(codexRemoved.contains("[mcp_servers.other]"))
        #expect(!codexRemoved.contains("[mcp_servers.asky]"))

        // OpenCode uses top-level `mcp` object with `environment`.
        let opencodeURL = try MCPClientConnector.install(preset: .opencode, bridgePath: "/Applications/Asky.app/Contents/MacOS/asky-mcp", credential: "kmcp_oc", homeDirectory: home)
        let ocObj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: opencodeURL)) as? [String: Any])
        let ocMCP = try #require(ocObj["mcp"] as? [String: Any])
        let ocAsky = try #require(ocMCP["asky"] as? [String: Any])
        #expect((ocAsky["environment"] as? [String: String])?["ASKY_MCP_CREDENTIAL"] == "kmcp_oc")
        #expect(MCPClientPreset.match(instanceName: "Claude Code") == .claudeCode)
        #expect(MCPClientPreset.match(instanceName: "Custom") == nil)
    }
}
