import Foundation

/// FIFO permits. A research job owns one subagent slot and borrows leaf slots
/// only while executing a model step or tool. Never acquire in reverse order.
public actor ConcurrencyLimiter {
    public static let globalSubagentSlots = ConcurrencyLimiter(limit: 4)
    public static let globalLeafExecutionSlots = ConcurrencyLimiter(limit: 4)

    private struct Waiter {
        let id: UUID
        let resume: @Sendable (Bool) -> Void
    }
    private let limit: Int
    private var waiters: [Waiter] = []
    public private(set) var activeCount = 0
    public private(set) var peakActiveCount = 0
    var waitingCount: Int { waiters.count }

    public init(limit: Int) { self.limit = max(1, limit) }

    public func resetPeakActiveCount() { peakActiveCount = activeCount }

    private func takeAvailableSlot() -> Bool {
        guard activeCount < limit else { return false }
        activeCount += 1
        peakActiveCount = max(peakActiveCount, activeCount)
        return true
    }

    public func acquire() async {
        guard !takeAvailableSlot() else { return }
        await withCheckedContinuation { continuation in
            waiters.append(Waiter(id: UUID()) { _ in continuation.resume() })
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).resume(false)
    }

    public func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume(true)
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }

    public func withPermit<T: Sendable>(_ op: @Sendable () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await op()
    }

    public func withCancellablePermit<T: Sendable>(_ op: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if !takeAvailableSlot() {
            let id = UUID()
            let granted = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    waiters.append(Waiter(id: id) { continuation.resume(returning: $0) })
                }
            } onCancel: {
                Task { await self.cancel(id) }
            }
            guard granted else { throw CancellationError() }
        }
        // Cancellation may race a successful handoff. Return that permit too.
        defer { release() }
        try Task.checkCancellation()
        return try await op()
    }
}
