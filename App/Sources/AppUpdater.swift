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
        case available(AppRelease)
        case downloading(AppRelease, String)
        case ready(StagedAppUpdate)
        case installing
        case failed(String)
    }

    typealias CheckOperation = @Sendable () async throws -> AppRelease?
    typealias StageOperation = @Sendable (AppRelease, @escaping @Sendable (String) async -> Void) async throws -> StagedAppUpdate

    private(set) var status = Status.idle {
        didSet {
            // Manual downloads and cancellation can change readiness during a long automatic sleep.
            if !activeIsAutomatic, status.isReady != oldValue.isReady { scheduleNextWake() }
        }
    }
    /// Set by the app delegate: true only when restarting cannot interrupt anything the user sees.
    @ObservationIgnored var isQuiet: () -> Bool = { false }
    /// Called immediately before installing a staged release so the relaunched app can show its changelog.
    @ObservationIgnored var onWillInstallRelease: (AppRelease) -> Void = { _ in }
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

    init(checkOperation: @escaping CheckOperation = { try await ToolService.checkForAppUpdate() },
         stageOperation: @escaping StageOperation = { release, progress in
             try await ToolService.stageAppUpdate(release, progress: progress)
         }) {
        self.checkOperation = checkOperation
        self.stageOperation = stageOperation
    }

    /// Source builds run from DerivedData and must never replace themselves.
    static var isSupported: Bool {
        Bundle.main.object(forInfoDictionaryKey: "KHSourceRoot") == nil && !ToolService.appInstallationRequired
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
        guard !isBusy else { return }
        activeIsAutomatic = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.check(stage: true, silent: true)
        }
        activeTask = task
        await task.value
        if activeTask == task {
            activeTask = nil
            activeIsAutomatic = false
        }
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

    /// Starts a user-initiated check owned by the updater so it can be cancelled from the UI.
    func startCheck(stage: Bool, silent: Bool = false) {
        guard !isBusy else { return }
        activeIsAutomatic = false
        let task = Task { [weak self] in
            guard let self else { return }
            await self.check(stage: stage, silent: silent)
        }
        activeTask = task
    }

    /// Starts a user-initiated download owned by the updater so it can be cancelled from the UI.
    func startDownload(_ release: AppRelease, silent: Bool = false) {
        guard !isBusy else { return }
        activeIsAutomatic = false
        let task = Task { [weak self] in
            guard let self else { return }
            await self.download(release, silent: silent)
        }
        activeTask = task
    }

    /// Cancels an in-flight check or download and restores an actionable state immediately.
    func cancel() {
        guard canCancel else { return }
        activeOperationID &+= 1
        let task = activeTask
        activeTask = nil
        activeIsAutomatic = false
        task?.cancel()
        switch status {
        case .downloading(let release, _):
            status = .available(release)
            restingStatus = .available(release)
        case .checking:
            status = restingStatus
        default:
            break
        }
    }

    /// `stage` downloads right away; `silent` keeps transient failures out of the UI.
    func check(stage: Bool, silent: Bool = false) async {
        guard !isBusy else { return }
        let previous = status.restingState
        restingStatus = previous
        activeOperationID &+= 1
        let operationID = activeOperationID
        status = .checking
        defer {
            if operationID == activeOperationID {
                activeTask = nil
                activeIsAutomatic = false
            }
        }
        do {
            guard let release = try await checkOperation() else {
                guard operationID == activeOperationID else { return }
                if case .ready(let staged) = previous { ToolService.discardStagedAppUpdate(staged) }
                status = .upToDate
                restingStatus = .upToDate
                return
            }
            guard operationID == activeOperationID else { return }
            if case .ready(let staged) = previous {
                if staged.release.version == release.version {
                    status = previous
                    restingStatus = previous
                    return
                }
                ToolService.discardStagedAppUpdate(staged)
            }
            status = .available(release)
            restingStatus = .available(release)
            if stage { await runDownload(release, silent: silent, operationID: operationID) }
        } catch {
            guard operationID == activeOperationID else { return }
            if AppUpdate.isCancellation(error) {
                status = previous
            } else {
                status = silent ? previous : .failed(error.localizedDescription)
            }
        }
    }

    func download(_ release: AppRelease, silent: Bool = false) async {
        if case .downloading = status { return }
        guard !isBusy else { return }
        activeOperationID &+= 1
        let operationID = activeOperationID
        restingStatus = .available(release)
        defer {
            if operationID == activeOperationID {
                activeTask = nil
                activeIsAutomatic = false
            }
        }
        await runDownload(release, silent: silent, operationID: operationID)
    }

    private func runDownload(_ release: AppRelease, silent: Bool, operationID: UInt64) async {
        status = .downloading(release, NSLocalizedString("正在准备…", comment: ""))
        do {
            let staged = try await stageOperation(release) { [weak self] step in
                await MainActor.run {
                    guard let self, self.activeOperationID == operationID,
                          case .downloading = self.status else { return }
                    self.status = .downloading(release, step)
                }
            }
            guard operationID == activeOperationID else {
                ToolService.discardStagedAppUpdate(staged)
                return
            }
            status = .ready(staged)
            restingStatus = .ready(staged)
        } catch {
            guard operationID == activeOperationID else { return }
            if AppUpdate.isCancellation(error) {
                status = .available(release)
                restingStatus = .available(release)
            } else {
                status = silent ? .available(release) : .failed(error.localizedDescription)
            }
        }
    }

    /// Swap now and reopen Asky in the background without taking focus.
    func restartToInstall() {
        guard case .ready(let staged) = status else { return }
        do {
            onWillInstallRelease(staged.release)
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
        guard case .ready(let staged) = status else { return }
        onWillInstallRelease(staged.release)
        status = .installing
        if (try? ToolService.installStagedAppUpdate(staged, relaunch: false)) == nil {
            ToolService.discardStagedAppUpdate(staged)
        }
    }

    static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    static var systemIdleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

private extension AppUpdater.Status {
    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    /// Background failures fall back to the last state the user could act on.
    var restingState: Self {
        switch self {
        case .checking, .downloading, .installing: .idle
        default: self
        }
    }
}
