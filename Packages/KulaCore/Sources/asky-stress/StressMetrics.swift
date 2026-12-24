import Foundation
import Darwin
import os

struct StressFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

typealias Tick = ContinuousClock.Instant

func elapsed(_ start: Tick) -> Double {
    let c = start.duration(to: .now).components
    return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
}

func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let capacity = Int(count)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(status == KERN_SUCCESS)
    return Double(info.phys_footprint) / 1_048_576
}

struct StressMetrics: Encodable {
    let count: Int
    let minMs, p50Ms, p95Ms, p99Ms, maxMs, opsPerSec: Double

    init(_ samples: [Double]) {
        let sorted = samples.sorted()
        func percentile(_ p: Double) -> Double {
            sorted[Int(ceil(p * Double(sorted.count))) - 1]
        }
        count = sorted.count
        minMs = sorted[0]
        p50Ms = percentile(0.5)
        p95Ms = percentile(0.95)
        p99Ms = percentile(0.99)
        maxMs = sorted.last!
        opsPerSec = 1000 * Double(count) / max(0.000001, samples.reduce(0, +))
    }
}

struct StressRow: Encodable {
    let name: String
    let latency: StressMetrics
    let startMB, peakMB, endMB, deltaMB: Double
    let hitch: StressMetrics?
    let details: [String: Double]
}

// Sample memory even while the main thread is blocked. One outstanding ping avoids
// making a hitch worse by building up a queue of callbacks.
final class StressProbe: Sendable {
    private struct State {
        var stalls: [Double] = []
        var pending = false
        var peak: Double
    }
    private let state: OSAllocatedUnfairLock<State>
    private let queue = DispatchQueue(label: "stress.sampler", qos: .userInitiated)
    private let start: Double
    private let ping: Bool
    private let timer: DispatchSourceTimer

    init(ping: Bool) {
        self.ping = ping
        start = footprint()
        state = OSAllocatedUnfairLock(initialState: State(peak: start))
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5))
        timer.resume()
        sample()
    }

    private func sample() {
        let mb = footprint()
        let send = state.withLock { s in
            s.peak = max(mb, s.peak)
            if !ping || s.pending { return false }
            s.pending = true
            return true
        }
        if send {
            let sent = Tick.now
            DispatchQueue.main.async { [state] in
                let ms = elapsed(sent)
                state.withLock { $0.stalls.append(ms); $0.pending = false }
            }
        }
    }

    func finish(_ name: String, _ values: [Double], _ details: [String: Double] = [:]) async throws -> StressRow {
        timer.cancel()
        await withCheckedContinuation { done in
            queue.async { DispatchQueue.main.async { done.resume() } }
        }
        guard !values.isEmpty else { throw StressFailure("No samples for \(name)") }
        let end = footprint()
        return state.withLock { s in
            StressRow(name: name, latency: StressMetrics(values), startMB: start, peakMB: max(end, s.peak),
                      endMB: end, deltaMB: end - start, hitch: ping ? StressMetrics(s.stalls) : nil,
                      details: details)
        }
    }
}

@MainActor
final class StressRun {
    let full: Bool
    let suite: String
    let root: URL
    var rows: [StressRow] = []

    init() throws {
        let args = CommandLine.arguments
        guard args.count == 3, ["quick", "full"].contains(args[1]) else {
            throw StressFailure("Usage: <runner> quick|full <suite>")
        }
        full = args[1] == "full"
        suite = args[2]
        // AppKit may reset TMPDIR. Keep the store within the parent-owned directory
        // so even a crash or deadline cannot leave a database behind.
        let base = ProcessInfo.processInfo.environment["ASKY_STRESS_HOME"].map { URL(filePath: $0) }
            ?? FileManager.default.temporaryDirectory
        root = base.appending(path: "asky-stress-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func export() throws {
        let data = try JSONEncoder().encode(rows)
        print("ASKY_STRESS " + String(decoding: data, as: UTF8.self))
    }

    func engine(_ name: String, count: Int, _ operation: @escaping @Sendable (Int) throws -> Int) async throws {
        let probe = StressProbe(ping: false)
        let (values, checksum) = try await Task.detached {
            var values = [Double]()
            var checksum = 0
            for i in 0..<count {
                let start = Tick.now
                checksum &+= try operation(i)
                values.append(elapsed(start))
            }
            return (values, checksum)
        }.value
        rows.append(try await probe.finish(name, values, ["checksum": Double(checksum)]))
    }
}
