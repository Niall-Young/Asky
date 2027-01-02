import os

/// Before the serial I/O queue claims a turn, cancellation can withdraw its
/// continuation even while that queue is blocked in process initialization.
final class ChatStartup: Sendable {
    typealias Waiter = CheckedContinuation<NativeCompletion, Error>
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    private let waiter: OSAllocatedUnfairLock<Waiter?>

    init(_ waiter: Waiter) { self.waiter = OSAllocatedUnfairLock(initialState: waiter) }

    fileprivate func take() -> Waiter? {
        waiter.withLock { current in
            defer { current = nil }
            return current
        }
    }

    func cancel() {
        guard let waiter = take() else { return }
        cancelled.withLock { $0 = true }
        waiter.resume(throwing: CancellationError())
    }
}

/// Access only under the owning chat's lifecycle lock. Removing the entry
/// transfers exclusive responsibility for resuming it to the winning caller.
struct PendingChatStartups {
    private var closed = false
    private var entries: [String: ChatStartup] = [:]

    mutating func register(_ startup: ChatStartup, for task: String) -> Bool {
        guard !closed, !Task.isCancelled, entries[task] == nil else { return false }
        entries[task] = startup
        return true
    }

    func contains(_ startup: ChatStartup, for task: String) -> Bool {
        entries[task] === startup
    }

    mutating func claim(_ startup: ChatStartup, for task: String) -> ChatStartup.Waiter? {
        guard contains(startup, for: task) else { return nil }
        return withdraw(task)?.take()
    }

    mutating func withdraw(_ task: String) -> ChatStartup? {
        entries.removeValue(forKey: task)
    }

    mutating func close() -> [ChatStartup] {
        closed = true
        defer { entries.removeAll() }
        return Array(entries.values)
    }
}
