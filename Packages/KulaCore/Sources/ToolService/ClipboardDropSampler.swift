import CoreGraphics
import Foundation
import os

/// One instance per drag generation. The event tap seals it at physical mouse-up,
/// before the destination can insert text and before AppKit calls endedAt.
final class ClipboardDropSampler<Snapshot: Sendable>: Sendable {
    private struct State {
        var sealed = false
        var running = false
        var firstPending: CGPoint?
        var latest: CGPoint?
        var snapshot: Snapshot?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let capture: @Sendable (CGPoint) -> Snapshot?

    init(capture: @escaping @Sendable (CGPoint) -> Snapshot?) {
        self.capture = capture
    }

    func move(to point: CGPoint) {
        let start = state.withLock { state in
            guard !state.sealed, state.snapshot == nil else { return false }
            if !state.running {
                state.running = true
                return true
            }
            // Keep the first crossing of a narrow editor even if more moves arrive
            // during the current AX call. Coalesce the rest to the newest point.
            if state.firstPending == nil { state.firstPending = point }
            else { state.latest = point }
            return false
        }
        if start { ClipboardDropTarget.queue.async { self.drain(point) } }
    }

    private func drain(_ initial: CGPoint) {
        var next: CGPoint? = initial
        while let point = next, !state.withLock({ $0.sealed }) {
            let result = capture(point)
            next = state.withLock { state in
                guard !state.sealed else { return nil }
                if let result {
                    state.snapshot = result
                    return nil
                }
                let pending = state.firstPending
                state.firstPending = state.latest
                state.latest = nil
                state.running = pending != nil
                return pending
            }
        }
    }

    func seal() { state.withLock { $0.sealed = true } }

    func finish(released: Bool) -> Snapshot? {
        state.withLock { state in
            state.sealed = true
            defer { state.snapshot = nil }
            return released ? state.snapshot : nil
        }
    }
}
