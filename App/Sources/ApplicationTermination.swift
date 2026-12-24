import AppKit
import Carbon

/// Keeps asynchronous cleanup outside AppKit's terminateLater nested event loop.
@MainActor
final class ApplicationTermination {
    private enum State { case running, cleaningUp, ready }
    private var state = State.running
    private var cleanup: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?

    static var quitReason: OSType? {
        NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue
    }

    static func isSystemQuit(_ reason: OSType?) -> Bool {
        guard let reason else { return false }
        return [kAEReallyLogOut, kAELogOut, kAEShowRestartDialog, kAEShowShutdownDialog,
                kAERestart, kAEShutDown].contains(reason)
    }

    func request(reason: OSType? = quitReason, timeout: Duration = .seconds(3),
                 prepare: () -> Void = {},
                 shutdown: @escaping @MainActor () async -> Void) -> NSApplication.TerminateReply {
        if state == .ready { return .terminateNow }
        // A cancellation here would also cancel loginwindow's logout or restart.
        if Self.isSystemQuit(reason) {
            let needsPreparation = state == .running
            state = .ready
            watchdog?.cancel()
            cleanup?.cancel()
            if needsPreparation { prepare() }
            return .terminateNow
        }
        guard state == .running else { return .terminateCancel }
        state = .cleaningUp
        prepare()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.cleanup?.cancel()
            self?.finish()
        }
        cleanup = Task { [weak self] in
            await shutdown()
            self?.finish()
        }
        return .terminateCancel
    }

    private func finish() {
        guard state == .cleaningUp else { return }
        state = .ready
        watchdog?.cancel()
        watchdog = nil
        cleanup = nil
        NSApp.terminate(nil)
    }
}
