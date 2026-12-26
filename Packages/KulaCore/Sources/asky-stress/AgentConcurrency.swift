import AgentHost
import Contracts
import Foundation
import Resources
import ToolService
import os

private func toolCall(_ tool: String, _ id: String, _ argument: String) -> JSONValue {
    let args: JSONValue = .object([argument: .string(id)])
    return ["id": .string(id), "type": "function", "function": [
        "name": .string(tool), "arguments": .string(String(decoding: args.canonicalData(), as: UTF8.self))]]
}

extension StressRun {
    func concurrentAgent() async throws {
        let probe = StressProbe(ping: false)
        var times = [Double]()
        let slots = ConcurrencyLimiter.globalSubagentSlots
        let leaves = ConcurrencyLimiter.globalLeafExecutionSlots
        let read = ToolDefinition(name: "notes_read", summary: "Notes", source: .notes, effect: .read,
                                  confirmation: .never, externallyExposable: false)
        let client = NativeModelClient { request, _ in
            let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data())
            if body["messages"]?.arrayValue?.last?["role"] == "tool" { return NativeCompletion(text: "done") }
            if body["model"] == "fast" {
                return NativeCompletion(calls: (0..<4).map { toolCall("notes_read", "note-\($0)", "id") })
            }
            return NativeCompletion(calls: (0..<3).map { toolCall("research_subtask", "job-\($0)", "goal") })
        }
        for i in 0..<(full ? 30 : 5) {
            let storage = AgentSessionStorage(root: root.appending(path: "jobs-\(i)"))
            let reads = OSAllocatedUnfairLock(initialState: Set<String>())
            let host = AgentHost(launcher: { NativeRuntime(storage: storage, client: client) },
                configProvider: { RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "parent",
                                                      apiKey: "mock", fastModel: "fast") },
                toolsProvider: { [read] }, toolHandler: { request in
                    _ = reads.withLock { $0.insert(request.requestID) }
                    try? await Task.sleep(for: .milliseconds(3))
                    return ExecutionResult(requestID: request.requestID, status: .completed, output: ["title": "test"])
                })
            await slots.resetPeakActiveCount()
            await leaves.resetPeakActiveCount()
            let start = Tick.now
            await withTaskGroup(of: Void.self) { group in
                for id in ["a", "b", "c"] {
                    group.addTask {
                        for await _ in await host.submit(AgentRequest(sessionID: id, text: "research")) {}
                    }
                }
            }
            times.append(elapsed(start))
            await host.shutdown()
            guard await slots.peakActiveCount == 4, await leaves.peakActiveCount <= 4,
                  await slots.activeCount == 0, await leaves.activeCount == 0, reads.withLock({ $0.count }) == 36
            else { throw StressFailure("Subagent saturation, permit cleanup or read count failed") }
            for id in ["a", "b", "c"] {
                let log = try await storage.load(sessionID: id, legacyPath: nil)
                guard log.compactMap({ $0["tool_call_id"]?.stringValue }) == ["job-0", "job-1", "job-2"]
                else { throw StressFailure("Subagent result ordering") }
            }
        }
        rows.append(try await probe.finish("subagents", times, [
            "peakConcurrent": Double(await slots.peakActiveCount), "readsPerBatch": 36]))
        let forms = StressProbe(ping: false)
        var resume = [Double](), sweep = [Double]()
        let count = full ? 100 : 20
        for i in 0..<(full ? 30 : 5) {
            let path = root.appending(path: "forms-\(i)")
            let sample = try await background { try formCycle(root: path, count: count) }
            resume.append(sample.resume)
            sweep.append(sample.sweep)
        }
        let row = try await forms.finish("forms.resume", resume)
        rows.append(row)
        rows.append(StressRow(name: "forms.sweep", latency: StressMetrics(sweep), startMB: row.startMB,
                              peakMB: row.peakMB, endMB: row.endMB, deltaMB: row.deltaMB, hitch: nil,
                              details: ["purged": Double(count + 1)]))
    }
}
