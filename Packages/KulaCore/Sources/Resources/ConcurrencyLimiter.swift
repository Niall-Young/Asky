/// Async semaphore limiting concurrent work (e.g. image decodes).
public actor ConcurrencyLimiter {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int) { self.limit = max(1, limit) }

    public func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    public func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            running = max(0, running - 1)
        }
    }

    public func withPermit<T: Sendable>(_ op: @Sendable () async throws -> T) async rethrows -> T {
        await acquire()
        do {
            let r = try await op()
            release()
            return r
        } catch {
            release()
            throw error
        }
    }
}
