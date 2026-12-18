import Contracts
import os

/// Shared only by one host invocation and its ToolService task. Stopping and
/// entering the write section are ordered even when the service actor is busy.
public final class ToolExecutionProgress: Sendable {
    @TaskLocal public static var current: ToolExecutionProgress?
    private struct State {
        var stopped = false
        var writing: Bool
        var result: ExecutionResult?
    }
    private let state: OSAllocatedUnfairLock<State>

    public init(assumeWriting: Bool) {
        state = OSAllocatedUnfairLock(initialState: State(writing: assumeWriting))
    }

    func beginWrite() -> Bool {
        state.withLock {
            guard !$0.stopped else { return false }
            $0.writing = true
            return true
        }
    }

    func finished(_ result: ExecutionResult) {
        state.withLock { $0.result = result }
    }

    public func stop(requestID: String) -> ExecutionResult {
        state.withLock {
            $0.stopped = true
            return $0.result ?? ExecutionResult(requestID: requestID, status: $0.writing ? .pendingVerification : .cancelled)
        }
    }
}
