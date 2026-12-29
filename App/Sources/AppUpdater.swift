import AppKit
import CoreGraphics
import ToolService

/// Shared update state for the About page and silent background updates.
/// With automatic updates on, new releases are downloaded and verified in the background, then
/// installed by a silent relaunch once Asky is not in use, or by the swap helper when the user quits.
/// Nothing is announced; the About page shows a staged release for users who look.
@MainActor @Observable
final class AppUpdater {
    enum Status: Equatable {
        case idle, checking, upToDate
        case downloading(String, AppUpdateProgress)
        #if DEBUG
        case previewReady
        #endif
        case ready(StagedAppUpdate)
        case installing
        case failed(String)
    }

    typealias CheckOperation = @Sendable () async throws -> AppRelease?
    typealias StageOperation = @Sendable (AppRelease, @escaping @Sendable (AppUpdateProgress) async -> Void) async throws -> StagedAppUpdate

    private(set) var status = Status.idle {
        didSet {
            // Manual downloads and cancellation can change readiness during a long automatic sleep.
            if !activeIsAutomatic, status.isReady != oldValue.isReady { scheduleNextWake() }
        }
    }
    /// Set by the app delegate: true only when restarting cannot interrupt anything the user sees.
    @ObservationIgnored var isQuiet: () -> Bool = { false }
    @ObservationIgnored private let checkOperation: CheckOperation
    @ObservationIgnored private let stageOperation: StageOperation
    @ObservationIgnored private var nextCheck: Date?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var activeOperationID: UInt64 = 0
    @ObservationIgnored private var activeIsAutomatic = false
    @ObservationIgnored private var restingStatus = Status.idle
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastUsed = Date()
    @ObservationIgnored private var screenSaverRunning = false

    static let launchDelay: TimeInterval = 120
    static let checkInterval: TimeInterval = 6 * 3600
    static let idlePoll: Duration = .seconds(60)
    /// Asky itself has not been opened for this long…
    static let unusedFor: TimeInterval = 30 * 60
    /// …and the Mac saw no input for this long, so a hotkey press is not about to land mid-restart.
    static let inputIdleFor: TimeInterval = 2 * 60

    init(checkOperation: @escaping CheckOperation, stageOperation: @escaping StageOperation) {
        self.checkOperation = checkOperation
        self.stageOperation = stageOperation
    }

    convenience init() {
        #if DEBUG
        // Neither debug path can produce an installable bundle or contact GitHub.
        self.init(checkOperation: { nil }, stageOperation: { _, _ in throw AppUpdateError.invalidBundle })
        #else
        self.init(checkOperation: { try await ToolService.checkForAppUpdate() },
                  stageOperation: { release, progress in
            guard await Self.isSupported else { throw AppUpdateError.translocated }
            return try await ToolService.stageAppUpdate(release, progress: progress)
        })
        #endif
    }

    static var isSupported: Bool {
        #if DEBUG
        false
        #else
        Bundle.main.object(forInfoDictionaryKey: "KHSourceRoot") == nil && !ToolService.appInstallationRequired
        #endif
    }

    var isBusy: Bool {
        switch status {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    var canCancel: Bool {
        switch status {
        case .checking, .downloading: true
        default: false
        }
    }

    func setAutomatic(_ enabled: Bool) {
        loop?.cancel()
        loop = nil
        nextCheck = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        if !enabled, activeIsAutomatic {
            cancel()
        }
        guard enabled, Self.isSupported else { return }
        observe()
        nextCheck = Date().addingTimeInterval(Self.launchDelay)
        scheduleNextWake()
    }

    static func wakeDelay(ready: Bool, remaining: TimeInterval) -> (delay: Duration, tolerance: Duration) {
        let untilCheck = Duration.seconds(min(checkInterval, max(0, remaining)))
        if ready { return (min(idlePoll, untilCheck), .seconds(15)) }
        return (untilCheck, min(.seconds(300), untilCheck / 8))
    }

    private func scheduleNextWake() {
        guard let nextCheck else { return }
        loop?.cancel()
        let sleep = Self.wakeDelay(ready: status.isReady, remaining: nextCheck.timeIntervalSinceNow)
        loop = Task { [weak self] in
            do { try await Task.sleep(for: sleep.delay, tolerance: sleep.tolerance) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            if Date() >= nextCheck {
                self.nextCheck = Date().addingTimeInterval(Self.checkInterval)
                await self.runAutomaticCheck()
                guard !Task.isCancelled else { return }
            }
            self.restartIfUnused()
            self.scheduleNextWake()
        }
    }

    private func runAutomaticCheck() async {
        await startCheck(automatic: true)?.value
    }

    /// Any Asky window taking focus counts as use; lock, screen saver and wake re-evaluate at once.
    private func observe() {
        let local = NotificationCenter.default
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        let add: (NotificationCenter, Notification.Name, @escaping @MainActor (AppUpdater) -> Void) -> Void = { [weak self] center, name, handler in
            guard let self else { return }
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handler(self) } }
            }
            self.observers.append((center, token))
        }
        add(local, NSWindow.didBecomeKeyNotification) { $0.lastUsed = Date() }
        add(distributed, .init("com.apple.screensaver.didstart")) { $0.screenSaverRunning = true; $0.restartIfUnused() }
        add(distributed, .init("com.apple.screensaver.didstop")) { $0.screenSaverRunning = false }
        add(distributed, .init("com.apple.screenIsLocked")) { $0.restartIfUnused() }
        add(workspace, NSWorkspace.didWakeNotification) { $0.restartIfUnused() }
    }

    /// Relaunch only when nothing in Asky is open or working, and the user is either away
    /// (screen locked or saver running) or has not opened Asky for a while and is not typing.
    private func restartIfUnused() {
        guard case .ready = status else { return }
        guard isQuiet() else { lastUsed = Date(); return }
        let away = screenSaverRunning || Self.screenIsLocked
        let unused = Date().timeIntervalSince(lastUsed) >= Self.unusedFor && Self.systemIdleSeconds >= Self.inputIdleFor
        if away || unused { restartToInstall() }
    }

    /// The automatic preference schedules checks. An explicit check always stages a newer release.
    @discardableResult
    func startCheck(automatic: Bool = false) -> Task<Void, Never>? {
        guard !isBusy, !status.isReady || automatic else { return nil }
        activeIsAutomatic = automatic
        restingStatus = status.isReady ? status : .idle
        activeOperationID &+= 1
        let id = activeOperationID
        status = .checking
        let task = Task { [weak self] in
            guard let self else { return }
            await self.check(id: id, automatic: automatic)
        }
        activeTask = task
        return task
    }

    func cancel() {
        guard canCancel else { return }
        activeOperationID &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeIsAutomatic = false
        status = restingStatus
    }

    private func check(id: UInt64, automatic: Bool) async {
        defer {
            if id == activeOperationID {
                activeTask = nil
                activeIsAutomatic = false
            }
        }
        let feedback = SettingsRefreshFeedback()
        do {
            let release = try await checkOperation()
            if !automatic { await feedback.waitIfNeeded() }
            guard id == activeOperationID else { return }
            if case .ready(let staged) = restingStatus {
                if staged.release.version == release?.version {
                    status = restingStatus
                    return
                }
                ToolService.discardStagedAppUpdate(staged)
                restingStatus = .idle
            }
            guard let release else {
                status = automatic ? .idle : .upToDate
                return
            }
            status = .downloading(release.version, .transferring(percent: nil))
            let staged = try await stageOperation(release) { [weak self] step in
                await self?.advance(step, id: id)
            }
            guard id == activeOperationID else {
                ToolService.discardStagedAppUpdate(staged)
                return
            }
            status = .ready(staged)
        } catch {
            if !automatic { await feedback.waitIfNeeded() }
            guard id == activeOperationID else { return }
            status = automatic || AppUpdate.isCancellation(error) ? restingStatus : .failed(error.localizedDescription)
        }
    }

    // A delegate callback already enqueued when verification starts must not rewind the display.
    private func advance(_ step: AppUpdateProgress, id: UInt64) {
        guard id == activeOperationID, case .downloading(let version, let current) = status else { return }
        if case .transferring(let next) = step {
            guard case .transferring(let previous) = current, (next ?? -1) > (previous ?? -1) else { return }
        }
        status = .downloading(version, step)
    }

    #if DEBUG
    private(set) var previewing = false

    @discardableResult
    func previewDownload(wait: @escaping @MainActor (ContinuousClock.Instant) async throws -> Void = {
        try await Task.sleep(until: $0)
    }) -> Task<Void, Never>? {
        guard !isBusy, !previewing else { return nil }
        previewing = true
        status = .checking
        activeTask = Task {
            defer {
                previewing = false
                status = .idle
                activeTask = nil
            }
            let start = ContinuousClock.now
            do {
                try await wait(start + .milliseconds(450))
                for percent in 0...100 {
                    try await wait(start + .milliseconds(450 + percent * 19))
                    status = .downloading("0.5.0", .transferring(percent: percent))
                }
                status = .downloading("0.5.0", .verifying)
                try await wait(start + .milliseconds(2770))
                status = .previewReady
                try await wait(start + .milliseconds(3500))
            } catch {}
        }
        return activeTask
    }
    #endif

    /// Swap now and reopen Asky in the background without taking focus.
    func restartToInstall() {
        guard Self.isSupported, case .ready(let staged) = status else { return }
        do {
            try ToolService.installStagedAppUpdate(staged, relaunch: true)
            status = .installing
            NSApp.terminate(nil)
        } catch {
            ToolService.discardStagedAppUpdate(staged)
            status = .failed(error.localizedDescription)
        }
    }

    /// Called while quitting: a downloaded update replaces the app after exit without reopening it.
    func installOnQuit() {
        guard Self.isSupported, case .ready(let staged) = status else { return }
        status = .installing
        if (try? ToolService.installStagedAppUpdate(staged, relaunch: false)) == nil {
            ToolService.discardStagedAppUpdate(staged)
        }
    }

    static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    static var systemIdleSeconds: TimeInterval {
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return types
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .filter(\.isFinite)
            .min() ?? 0
    }
}

extension AppUpdater.Status {
    var isReady: Bool {
        #if DEBUG
        if case .previewReady = self { return true }
        #endif
        if case .ready = self { return true }
        return false
    }
}
