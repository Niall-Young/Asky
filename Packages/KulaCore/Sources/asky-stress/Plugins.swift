import Contracts
import DirectActions
import Foundation
import LocalStore
import MCPGateway
import ToolService

private struct StressAdapter: ToolAdapter {
    let definition = ToolDefinition(name: "cal_list", summary: "Local fixture", source: .calendar,
                                    effect: .read, confirmation: .never, externallyExposable: true)
    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        AdapterOutput(output: ["ok": true])
    }
}

// Run on a GCD queue. The nested sleep deliberately inherits ignored TERM.
private func mockPlugin(_ root: URL, timeout: Bool) throws -> Double {
    let marker = root.appending(path: "plugin.pid")
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.currentDirectoryURL = root
    process.arguments = ["-c", """
        echo $$ > plugin.pid
        trap '' TERM
        /bin/sleep 15 &
        echo $! >> plugin.pid
        wait
        """]
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    let id = process.processIdentifier
    let identity = PluginProcessTree.identity(of: id)
    defer {
        if process.isRunning { PluginProcessTree.terminate(process, launched: identity, wait: true) }
        try? FileManager.default.removeItem(at: marker)
    }
    let launched = Tick.now
    var pids = [pid_t]()
    while pids.count < 2 {
        if elapsed(launched) > 2000 { throw StressFailure("Plugin fixture failed to start") }
        usleep(2000)
        pids = (try? String(contentsOf: marker, encoding: .utf8))?.split(separator: "\n").compactMap { pid_t($0) } ?? []
    }
    guard pids.first == id, getpgid(pids[1]) == id else { throw StressFailure("Plugin group mismatch") }
    let start = Tick.now
    if timeout, exited.wait(timeout: .now() + .milliseconds(100)) != .timedOut {
        throw StressFailure("Hanging plugin exited before timeout")
    }
    PluginProcessTree.terminate(process, launched: identity, wait: true)
    while pids.contains(where: { getpgid($0) == id }) {
        if elapsed(start) > 2_000 { throw StressFailure("Plugin process survived teardown") }
        usleep(5000)
    }
    return elapsed(start)
}

extension StressRun {
    func plugins() async throws {
        let items = (0..<10_000).map { ["id": String($0), "title": "Project \($0)", "copy": "Value \($0)"] }
        let payload = try JSONEncoder().encode(items)
        try await engine("items", count: full ? 10 : 2) { _ in
            let decoded = try JSONDecoder().decode([JSONValue].self, from: payload)
            let filtered = decoded.filter { $0["title"]?.stringValue?.contains("Project") == true }
                .sorted { ($0["title"]?.stringValue ?? "") < ($1["title"]?.stringValue ?? "") }
            let results = try PluginLauncherOutput.results(["items": .array(filtered)], commandID: "mock")
            guard filtered.count == 10_000, results.count == 200 else { throw StressFailure("Plugin list") }
            return results.count
        }
        let root = root
        for timeout in [false, true] {
            let probe = StressProbe(ping: false)
            var values = [Double]()
            for _ in 0..<(full ? 5 : 1) {
                values.append(try await background { try mockPlugin(root, timeout: timeout) })
            }
            rows.append(try await probe.finish(timeout ? "timeout" : "cancel", values, ["survivors": 0]))
        }

        let store = try LocalStore(inMemoryWithRoot: root)
        let instances = MCPInstanceStore(store)
        let service = ToolService(store: store, policy: {
            PolicySnapshot(enabledSources: [.calendar],
                           mcpInstances: Dictionary(uniqueKeysWithValues: instances.all().map { ($0.id, $0) }))
        }, presenter: { _ in .rejected })
        await service.register(StressAdapter())
        let gateway = MCPGateway(store: store, tools: service)
        let (instance, credential) = try gateway.register(name: "Benchmark")
        var enabled = instance
        enabled.enabled = true
        enabled.sources = [.calendar]
        try instances.update(enabled)
        let probe = StressProbe(ping: false)
        let count = full ? 50 : 10
        var calls = [Double](), catalogs = [Double]()
        try await withThrowingTaskGroup(of: (Bool, [Double]).self) { group in
            for i in 0..<8 {
                group.addTask {
                    var times = [Double]()
                    for _ in 0..<count {
                        let start = Tick.now
                        if i < 6 {
                            let result = await gateway.call(credential: credential, tool: "cal_list", arguments: [:])
                            guard result.status == .completed, result.output?["ok"] == .bool(true)
                            else { throw StressFailure("MCP call \(result.status)") }
                        } else {
                            guard let tools = await gateway.listTools(credential: credential), !tools.isEmpty
                            else { throw StressFailure("Empty MCP catalog") }
                        }
                        times.append(elapsed(start))
                    }
                    return (i < 6, times)
                }
            }
            for try await (call, times) in group {
                if call { calls += times } else { catalogs += times }
            }
        }
        let row = try await probe.finish("mcp.call", calls)
        rows.append(row)
        rows.append(StressRow(name: "mcp.catalog", latency: StressMetrics(catalogs), startMB: row.startMB,
                              peakMB: row.peakMB, endMB: row.endMB, deltaMB: row.deltaMB, hitch: nil, details: [:]))
    }
}
