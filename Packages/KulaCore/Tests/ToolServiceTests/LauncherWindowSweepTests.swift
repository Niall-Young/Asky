import Foundation
import os
import Testing
@testable import ToolService

@Suite(.serialized)
struct LauncherWindowSweepTests {
    private typealias Snapshot = LauncherWindowSnapshot
    private var candidates: [Snapshot.Candidate] {
        [(getpid(), "Self", "", 0)] + (1...24).map { (getpid() + pid_t($0), "App\($0)", "", 25 - $0) }
    }

    @Test func boundedSweepKeepsAXOrderAndLetsTasksProgress() async throws {
        let activity = OSAllocatedUnfairLock(initialState: (running: 0, peak: 0, beats: 0))
        let heartbeat = Task.detached {
            while !Task.isCancelled {
                activity.withLock { if $0.running > 0 { $0.beats += 1 } }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { heartbeat.cancel() }
        let batches = try await Snapshot.sweep(candidates) { app, _ in
            #expect(app.pid != getpid())
            #expect(!Thread.isMainThread)
            withUnsafeCurrentTask { task in #expect(task == nil) }
            activity.withLock { $0.running += 1; $0.peak = max($0.running, $0.peak) }
            defer { activity.withLock { $0.running -= 1 } }
            Thread.sleep(forTimeInterval: Double(10 + app.rank % 4 * 5) / 1000)
            return [false, false, true].enumerated().map { offset, minimized in
                Snapshot.Entry(id: "\(app.rank)-\(offset)", title: "", application: app.name,
                               applicationPath: "", isMinimized: minimized, appRank: app.rank)
            }
        }
        let result = Snapshot.ordered(batches.flatMap { $0 }).map(\.id)
        let visible = (1...24).flatMap { ["\($0)-0", "\($0)-1"] }
        #expect(result == visible + (1...24).map { "\($0)-2" })
        let counts = activity.withLock { $0 }
        #expect((1...8).contains(counts.peak))
        #expect(counts.beats > 0)
    }

    @Test func cancellationStopsQueuedAppsAndSubsequentWindowReads() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [pid_t]())
        let release = DispatchSemaphore(value: 0)
        let task = Task {
            try await Snapshot.sweep(candidates) { candidate, cancelled in
                for _ in 0..<4 {
                    guard !cancelled.withLock({ $0 }) else { break }
                    calls.withLock { $0.append(candidate.pid) }
                    _ = release.wait(timeout: .now() + 2)
                }
                return candidate.pid
            }
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while calls.withLock({ $0.isEmpty }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        task.cancel()
        for _ in 0..<32 { release.signal() }
        await #expect(throws: CancellationError.self) { try await task.value }
        let pids = calls.withLock { $0 }
        #expect((1...8).contains(pids.count))
        #expect(Set(pids).count == pids.count)
        #expect(!pids.contains(getpid()))
    }
}
