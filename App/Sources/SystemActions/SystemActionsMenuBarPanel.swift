import AppKit
import SwiftUI
import ToolService

/// Borderless, non-activating popover panel anchored beneath the System Actions status bar icon.
final class SystemActionsPopoverPanel: NSPanel {
    var onEscape: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }
}

/// Live switch/action state displayed inside the System Actions menu bar popover.
@MainActor
@Observable
final class SystemActionsMenuBarModel {
    static let spinnerDelay: Duration = .milliseconds(450)
    static let minimumBounceDuration: Duration = .milliseconds(220)
    static let completionHoldAfterFinish: Duration = .milliseconds(450)
    static let minimumCompletionDuration: Duration = .milliseconds(650)

    var states: [SystemActionID: SystemActionState] = [:]
    var busyIDs: Set<SystemActionID> = []
    var spinnerIDs: Set<SystemActionID> = []
    var pendingTargets: [SystemActionID: Bool] = [:]
    var completedIDs: Set<SystemActionID> = []
    var isConfirming = false

    @ObservationIgnored private var generations: [SystemActionID: UInt64] = [:]
    @ObservationIgnored private var completionTasks: [SystemActionID: Task<Void, Never>] = [:]
    @ObservationIgnored private var spinnerTasks: [SystemActionID: Task<Void, Never>] = [:]
    @ObservationIgnored private var rollbackTasks: [SystemActionID: Task<Void, Never>] = [:]
    @ObservationIgnored private var followUpProbeTasks: [SystemActionID: Task<Void, Never>] = [:]
    @ObservationIgnored private var fastProbeTask: Task<Void, Never>?
    @ObservationIgnored private var slowProbeTask: Task<Void, Never>?

    func state(for id: SystemActionID) -> SystemActionState {
        states[id] ?? SystemActionState(enabled: false, available: true, known: false)
    }

    func isSwitchOn(for action: SystemAction) -> Bool {
        if let pending = pendingTargets[action.id] {
            return pending
        }
        return action.isToggle ? state(for: action.id).enabled : completedIDs.contains(action.id)
    }

    @discardableResult
    func bumpGeneration(_ id: SystemActionID) -> UInt64 {
        let next = (generations[id] ?? 0) &+ 1
        generations[id] = next
        return next
    }

    func beginExecution(_ id: SystemActionID, optimisticTarget: Bool?) {
        completionTasks[id]?.cancel()
        completionTasks.removeValue(forKey: id)
        rollbackTasks[id]?.cancel()
        rollbackTasks.removeValue(forKey: id)
        spinnerTasks[id]?.cancel()
        spinnerTasks.removeValue(forKey: id)
        completedIDs.remove(id)
        spinnerIDs.remove(id)
        busyIDs.insert(id)

        if let optimisticTarget {
            pendingTargets[id] = optimisticTarget
        }

        spinnerTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.spinnerDelay)
            guard !Task.isCancelled, let self, self.busyIDs.contains(id) else { return }
            self.spinnerIDs.insert(id)
            self.spinnerTasks.removeValue(forKey: id)
        }
    }

    func finishBusy(_ id: SystemActionID) {
        spinnerTasks[id]?.cancel()
        spinnerTasks.removeValue(forKey: id)
        spinnerIDs.remove(id)
        busyIDs.remove(id)
    }

    func settlePendingTarget(_ id: SystemActionID, startedAt: ContinuousClock.Instant, matchesTarget: Bool) {
        rollbackTasks[id]?.cancel()
        rollbackTasks.removeValue(forKey: id)
        guard pendingTargets[id] != nil else { return }
        if matchesTarget {
            pendingTargets.removeValue(forKey: id)
            return
        }
        let earliestRollback = startedAt + Self.minimumBounceDuration
        if ContinuousClock.now >= earliestRollback {
            pendingTargets.removeValue(forKey: id)
        } else {
            rollbackTasks[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(until: earliestRollback, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                self.pendingTargets.removeValue(forKey: id)
                self.rollbackTasks.removeValue(forKey: id)
            }
        }
    }

    func cancelProbes() {
        fastProbeTask?.cancel()
        fastProbeTask = nil
        slowProbeTask?.cancel()
        slowProbeTask = nil
        for task in followUpProbeTasks.values { task.cancel() }
        followUpProbeTasks.removeAll()
    }

    func probe(actions: [SystemAction]) {
        let toggleActions = actions.filter(\.isToggle)
        let fastIDs = toggleActions.filter { !$0.isSlowProbe && !busyIDs.contains($0.id) && pendingTargets[$0.id] == nil }.map(\.id)
        let slowIDs = toggleActions.filter { $0.isSlowProbe && !busyIDs.contains($0.id) && pendingTargets[$0.id] == nil }.map(\.id)

        fastProbeTask?.cancel()
        if !fastIDs.isEmpty {
            let captured = Dictionary(uniqueKeysWithValues: fastIDs.map { ($0, generations[$0] ?? 0) })
            fastProbeTask = Task { @MainActor [weak self] in
                let probed = await ToolService.probeSystemActionStates(for: fastIDs)
                guard !Task.isCancelled, let self else { return }
                for (id, state) in probed {
                    guard !self.busyIDs.contains(id),
                          self.pendingTargets[id] == nil,
                          (self.generations[id] ?? 0) == captured[id] else { continue }
                    self.states[id] = state
                }
            }
        }

        slowProbeTask?.cancel()
        if !slowIDs.isEmpty {
            let captured = Dictionary(uniqueKeysWithValues: slowIDs.map { ($0, generations[$0] ?? 0) })
            slowProbeTask = Task { @MainActor [weak self] in
                let probed = await ToolService.probeSystemActionStates(for: slowIDs)
                guard !Task.isCancelled, let self else { return }
                for (id, state) in probed {
                    guard !self.busyIDs.contains(id),
                          self.pendingTargets[id] == nil,
                          (self.generations[id] ?? 0) == captured[id] else { continue }
                    self.states[id] = state
                }
            }
        }
    }

    func probeSingle(_ id: SystemActionID, delay: Duration? = nil) {
        guard SystemActionCatalog.action(for: id).isToggle else { return }
        followUpProbeTasks[id]?.cancel()
        let captured = generations[id] ?? 0
        followUpProbeTasks[id] = Task { @MainActor [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, !self.busyIDs.contains(id), self.pendingTargets[id] == nil else { return }
            let probed = await ToolService.probeSystemActionStates(for: [id])
            guard !Task.isCancelled,
                  !self.busyIDs.contains(id),
                  self.pendingTargets[id] == nil,
                  (self.generations[id] ?? 0) == captured,
                  let state = probed[id] else { return }
            self.states[id] = state
        }
    }

    func markCompleted(
        _ id: SystemActionID,
        startedAt: ContinuousClock.Instant = ContinuousClock.now,
        holdAfterFinish: Duration = completionHoldAfterFinish,
        minimumTotal: Duration = minimumCompletionDuration
    ) {
        completionTasks[id]?.cancel()
        rollbackTasks[id]?.cancel()
        rollbackTasks.removeValue(forKey: id)
        completedIDs.insert(id)
        pendingTargets.removeValue(forKey: id)
        let finishDeadline = ContinuousClock.now + holdAfterFinish
        let totalDeadline = startedAt + minimumTotal
        let resetDeadline = finishDeadline > totalDeadline ? finishDeadline : totalDeadline
        completionTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(until: resetDeadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.completedIDs.remove(id)
            self.completionTasks.removeValue(forKey: id)
        }
    }
}

/// Manages lifecycle, positioning, outside-click dismissal, and live system observation
/// for the dedicated System Actions menu bar popover.
@MainActor
final class SystemActionsMenuBarController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 320
    static let cornerRadius = DSRadius.popover
    static let edgeInset = DSSpacing.accessoryGap
    static let hoverRadius = DSRadius.concentric(outer: cornerRadius, inset: edgeInset)
    // Reserve both line boxes even before a device probe supplies a subtitle.
    static let rowHeight = DSTypography.Token.cellTitle.lineHeight + DSTypography.Token.cellSubtitle.lineHeight + DSSpacing.xxs
    static let maxVisibleRows = 8
    static let emptyStateHeight: CGFloat = 148
    static let dividerHeight = DSBorderWidth.regular
    static let footerHeight = DSSizing.floatingToolbarHeight + 2 * edgeInset
    static let anchorGap: CGFloat = 6
    static let screenMargin: CGFloat = 8

    private let app: AppModel
    private let statusItemProvider: () -> NSStatusItem?
    private let onOpenLauncherSystemActions: () -> Void
    let stateModel = SystemActionsMenuBarModel()

    private var panel: SystemActionsPopoverPanel?
    private var hosting: NSHostingView<AnyView>?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var refreshTimer: Timer?
    private var bluetoothObserver: BluetoothAudioObserver?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var capturedFrontAppPID: pid_t?

    var isVisible: Bool { panel?.isVisible == true }

    init(
        app: AppModel,
        statusItemProvider: @escaping () -> NSStatusItem?,
        onOpenLauncherSystemActions: @escaping () -> Void
    ) {
        self.app = app
        self.statusItemProvider = statusItemProvider
        self.onOpenLauncherSystemActions = onOpenLauncherSystemActions
        super.init()
    }

    static func desiredHeight(forItemCount count: Int) -> CGFloat {
        let contentHeight: CGFloat
        if count <= 0 {
            contentHeight = emptyStateHeight
        } else {
            let visibleCount = min(count, maxVisibleRows)
            contentHeight = 2 * edgeInset + CGFloat(visibleCount) * rowHeight
        }
        return contentHeight + dividerHeight + footerHeight
    }

    static func panelFrame(
        forAnchor anchor: NSRect,
        visibleFrame: NSRect,
        desiredHeight: CGFloat
    ) -> NSRect {
        let clampedHeight = min(desiredHeight, max(160, visibleFrame.height - screenMargin * 2))
        let maxX = visibleFrame.maxX - panelWidth - screenMargin
        let minX = visibleFrame.minX + screenMargin
        let idealX = anchor.midX - panelWidth / 2
        let x = maxX >= minX ? min(max(idealX, minX), maxX) : visibleFrame.minX
        let idealY = anchor.minY - anchorGap - clampedHeight
        let y = max(visibleFrame.minY + screenMargin, idealY)
        return NSRect(x: x.rounded(), y: y.rounded(), width: panelWidth, height: clampedHeight.rounded())
    }

    #if DEBUG
    func preparePanelForTesting() -> SystemActionsPopoverPanel {
        ensurePanel()
    }
    #endif

    func toggle() {
        guard app.preferences.systemActionsEnabled else {
            hide()
            return
        }
        if !NSApp.isHidden && isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard app.preferences.systemActionsEnabled, WindowPresentation.prepareForPresentation() else { return }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            capturedFrontAppPID = front.processIdentifier
        } else {
            capturedFrontAppPID = nil
        }

        let panel = ensurePanel()
        WindowSurface.reconcile(panel)
        guard repositionPanel(panel) else { return }

        panel.contentView?.superview?.layoutSubtreeIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: Self.cornerRadius, circular: false)
        }
        panel.displayIfNeeded()
        panel.makeKeyAndOrderFront(nil)

        installDismissMonitors()
        startLiveObservation()
        stateModel.probe(actions: app.preferences.resolvedSystemActionsMenuBarActions)
    }

    func hide() {
        stopLiveObservation()
        removeDismissMonitors()
        stateModel.cancelProbes()
        panel?.orderOut(nil)
    }

    func refreshLayoutIfVisible() {
        guard let panel, panel.isVisible else { return }
        _ = repositionPanel(panel)
        if let surface = panel.contentView {
            WindowSurface.updateCorners(of: surface, radius: Self.cornerRadius, circular: false)
        }
        stateModel.probe(actions: app.preferences.resolvedSystemActionsMenuBarActions)
    }

    // MARK: - Panel Setup

    private func ensurePanel() -> SystemActionsPopoverPanel {
        if let panel { return panel }

        let initialHeight = Self.desiredHeight(forItemCount: app.preferences.resolvedSystemActionsMenuBarActions.count)
        let rect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: initialHeight)
        let panel = SystemActionsPopoverPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.onEscape = { [weak self] in
            self?.hide()
        }

        let rootView = SystemActionsMenuBarView(
            app: app,
            stateModel: stateModel,
            onTriggerAction: { [weak self] action in
                self?.trigger(action)
            },
            onOpenSettings: { [weak self] in
                self?.hide()
                self?.app.openSettings(.extensionModule(.systemActions, highlightID: "system-actions-menubar-items"))
            },
            onOpenAllActions: { [weak self] in
                self?.hide()
                self?.onOpenLauncherSystemActions()
            },
            onItemsChanged: { [weak self] in
                self?.refreshLayoutIfVisible()
            }
        )
        let host = NSHostingView(rootView: AnyView(rootView))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: rect.size)
        host.autoresizingMask = [.width, .height]
        let surface = WindowSurface.glassContentView(host, cornerRadius: Self.cornerRadius)
        panel.contentView = surface
        WindowSurface.updateCorners(of: surface, radius: Self.cornerRadius, circular: false)
        WindowSurface.register(panel)
        hosting = host
        self.panel = panel
        return panel
    }

    @discardableResult
    private func repositionPanel(_ panel: SystemActionsPopoverPanel) -> Bool {
        let count = app.preferences.resolvedSystemActionsMenuBarActions.count
        let desiredHeight = Self.desiredHeight(forItemCount: count)
        if let button = statusItemProvider()?.button, let buttonWindow = button.window {
            let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })
                ?? buttonWindow.screen
                ?? NSScreen.main
            guard let screen else { return false }
            let frame = Self.panelFrame(
                forAnchor: anchor,
                visibleFrame: screen.visibleFrame,
                desiredHeight: desiredHeight
            )
            panel.setFrame(frame, display: true)
            return true
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return false }
        let visible = screen.visibleFrame
        let fallbackAnchor = NSRect(x: visible.maxX - 36, y: visible.maxY, width: 24, height: 24)
        let frame = Self.panelFrame(
            forAnchor: fallbackAnchor,
            visibleFrame: visible,
            desiredHeight: desiredHeight
        )
        panel.setFrame(frame, display: true)
        return true
    }

    // MARK: - Dismiss Monitors & Live Observation

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                self?.hide()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if ScreenshotSelectionOverlaySession.isOverlayVisible { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.hide()
                return nil
            }
            if event.type != .keyDown {
                let statusWindow = self.statusItemProvider()?.button?.window
                if event.window !== panel && event.window !== statusWindow {
                    self.hide()
                }
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func startLiveObservation() {
        stopLiveObservation()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                self.stateModel.probe(actions: self.app.preferences.resolvedSystemActionsMenuBarActions)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer

        bluetoothObserver = ToolService.observeBluetoothAudioChanges { [weak self] in
            guard let self, self.isVisible else { return }
            self.stateModel.probeSingle(.bluetoothHeadphones)
        }

        let distCenter = DistributedNotificationCenter.default()
        let darkObs = distCenter.addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stateModel.probeSingle(.darkMode)
            }
        }
        let musicObs = distCenter.addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stateModel.probeSingle(.musicPlayback)
            }
        }
        let spotifyObs = distCenter.addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stateModel.probeSingle(.spotifyPlayback)
            }
        }
        distributedObservers = [darkObs, musicObs, spotifyObs]

        let powerObs = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stateModel.probeSingle(.lowPowerMode)
            }
        }
        observers = [powerObs]

        let wsCenter = NSWorkspace.shared.notificationCenter
        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.stateModel.probe(actions: self.app.preferences.resolvedSystemActionsMenuBarActions)
            }
        }
        let termObs = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if bundle == "com.apple.Music" {
                    self.stateModel.probeSingle(.musicPlayback)
                } else if bundle == "com.spotify.client" {
                    self.stateModel.probeSingle(.spotifyPlayback)
                }
            }
        }
        workspaceObservers = [wakeObs, termObs]
    }

    private func stopLiveObservation() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        bluetoothObserver?.stop()
        bluetoothObserver = nil
        let distCenter = DistributedNotificationCenter.default()
        for obs in distributedObservers { distCenter.removeObserver(obs) }
        distributedObservers.removeAll()
        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        observers.removeAll()
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { wsCenter.removeObserver(obs) }
        workspaceObservers.removeAll()
    }

    // MARK: - Action Execution

    private func trigger(_ action: SystemAction) {
        guard app.preferences.systemActionsEnabled,
              !stateModel.busyIDs.contains(action.id),
              !stateModel.isConfirming else {
            return
        }

        let localizedTitle = L10n.text(action.titleKey, table: .systemActions)
        let cachedState = stateModel.states[action.id]
        let currentState = (cachedState?.known == true) ? cachedState : nil
        let frontPID = capturedFrontAppPID
        let requiresConfirmation = app.preferences.systemActionRequiresConfirmation(action)
        let execOptions = app.preferences.systemActionExecutionOptions()
        let hidesBeforeRun = action.hidesLauncherBeforeExecution
        let optimisticTarget = action.isToggle ? !(cachedState?.enabled ?? false) : true
        let startedAt = ContinuousClock.now

        stateModel.bumpGeneration(action.id)
        if requiresConfirmation {
            stateModel.isConfirming = true
            hide()
        } else {
            stateModel.beginExecution(action.id, optimisticTarget: optimisticTarget)
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var closedPanelForExecution = requiresConfirmation
            var insertedBusy = !requiresConfirmation
            defer {
                if insertedBusy {
                    self.stateModel.finishBusy(action.id)
                }
            }

            if requiresConfirmation {
                defer { self.stateModel.isConfirming = false }
                let alert = AppDialog.systemActionConfirmation(action)
                guard await AppDialog.present(alert) == .alertFirstButtonReturn else {
                    return
                }
                self.stateModel.beginExecution(action.id, optimisticTarget: nil)
                insertedBusy = true
            }

            if hidesBeforeRun {
                closedPanelForExecution = true
                self.hide()
                try? await Task.sleep(for: .milliseconds(80))
            }

            if action.id == .bluetoothHeadphones {
                let authorized = await BluetoothActionAuthorization.ensureAccess()
                guard authorized else {
                    self.stateModel.settlePendingTarget(action.id, startedAt: startedAt, matchesTarget: false)
                    return
                }
                if self.isVisible && self.bluetoothObserver == nil {
                    self.bluetoothObserver = ToolService.observeBluetoothAudioChanges { [weak self] in
                        guard let self, self.isVisible else { return }
                        self.stateModel.probeSingle(.bluetoothHeadphones)
                    }
                }
            }

            do {
                guard self.app.preferences.systemActionsEnabled else {
                    self.stateModel.settlePendingTarget(action.id, startedAt: startedAt, matchesTarget: false)
                    return
                }
                let execution = try await ToolService.executeSystemAction(
                    action.id,
                    currentState: currentState,
                    frontApplicationPID: frontPID,
                    localizedTitle: localizedTitle,
                    options: execOptions
                )
                self.stateModel.bumpGeneration(action.id)
                self.stateModel.states[action.id] = execution.state
                if !action.isToggle {
                    if closedPanelForExecution {
                        self.stateModel.settlePendingTarget(action.id, startedAt: startedAt, matchesTarget: true)
                    } else {
                        self.stateModel.markCompleted(action.id, startedAt: startedAt)
                    }
                } else {
                    let matchesTarget = execution.state.enabled == optimisticTarget
                    self.stateModel.settlePendingTarget(action.id, startedAt: startedAt, matchesTarget: matchesTarget)
                    if self.isVisible {
                        self.stateModel.probeSingle(action.id, delay: .milliseconds(600))
                    }
                }
                if closedPanelForExecution && !Self.suppressesCompletionHUD(for: action.id, state: execution.state) {
                    WindowRoomHUD.shared.show(execution.feedbackMessage, kind: .success)
                }
            } catch {
                self.stateModel.bumpGeneration(action.id)
                if let sysError = error as? SystemActionError, sysError.code == .unavailable {
                    self.stateModel.states[action.id] = SystemActionState(enabled: false, available: false, known: true)
                }
                self.stateModel.settlePendingTarget(action.id, startedAt: startedAt, matchesTarget: false)
                if self.isVisible && action.isToggle {
                    self.stateModel.probeSingle(action.id, delay: .milliseconds(150))
                }
                if !Self.isUserCanceled(error) {
                    WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
                }
            }
        }
    }

    private static func suppressesCompletionHUD(for id: SystemActionID, state: SystemActionState) -> Bool {
        switch id {
        case .lockScreen, .displaySleep, .screenSaver, .sleep, .restart, .shutDown, .logOut:
            return true
        case .cleanScreen:
            return state.enabled
        default:
            return false
        }
    }

    private static func isUserCanceled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return error.localizedDescription.contains("(-128)")
    }
}

// MARK: - SwiftUI Popover Content

struct SystemActionsMenuBarView: View {
    @Bindable var app: AppModel
    var stateModel: SystemActionsMenuBarModel
    let onTriggerAction: (SystemAction) -> Void
    let onOpenSettings: () -> Void
    let onOpenAllActions: () -> Void
    var onItemsChanged: () -> Void = {}

    private typealias Layout = SystemActionsMenuBarController

    private var actions: [SystemAction] {
        app.preferences.resolvedSystemActionsMenuBarActions
    }

    var body: some View {
        let surfaceShape = DSRadius.shape(Layout.cornerRadius)
        VStack(spacing: 0) {
            if actions.isEmpty {
                emptyState
            } else {
                SearchResultsScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(actions) { action in
                            SystemActionsMenuBarRow(
                                action: action,
                                state: stateModel.state(for: action.id),
                                isOn: stateModel.isSwitchOn(for: action),
                                isBusy: stateModel.busyIDs.contains(action.id),
                                showsSpinner: stateModel.spinnerIDs.contains(action.id),
                                onTrigger: { onTriggerAction(action) }
                            )
                        }
                    }
                    .padding(Layout.edgeInset)
                }
                .frame(maxHeight: .infinity)
            }

            Rectangle()
                .fill(DSColor.Border.subtle)
                .frame(height: Layout.dividerHeight)
                .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)

            footer
        }
        .frame(width: Layout.panelWidth)
        .frame(maxHeight: .infinity)
        .windowSurfaceBackground(in: surfaceShape)
        .clipShape(surfaceShape)
        .onChange(of: actions.map(\.id)) { _, _ in
            onItemsChanged()
        }
    }

    private var emptyState: some View {
        VStack(spacing: DSSpacing.sm) {
            DSLabel(L10n.text("未选择菜单栏开关项", table: .systemActions))
                .dsTextStyle(.body, color: DSColor.Text.secondary)
            DSButton(title: L10n.text("自定义开关项", table: .systemActions), action: onOpenSettings)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Layout.emptyStateHeight)
    }

    private var footer: some View {
        HStack(spacing: DSSpacing.sm) {
            MenuBarPopoverFooterButton(
                icon: "gearshape",
                title: L10n.text("自定义", table: .systemActions),
                tooltip: L10n.text("自定义开关项…", table: .systemActions),
                action: onOpenSettings
            )
            .dsGeometrySample("popover-settings")
            .accessibilityIdentifier("system-actions-popover-settings")

            MenuBarPopoverFooterButton(
                icon: "magnifyingglass",
                title: L10n.text("全部动作", table: .systemActions),
                tooltip: L10n.text("在启动器中搜索系统动作", table: .systemActions),
                action: onOpenAllActions
            )
            .dsGeometrySample("popover-search")
            .accessibilityIdentifier("system-actions-popover-search")
        }
        .overlay {
            Rectangle()
                .fill(DSColor.Border.default)
                .frame(width: DSBorderWidth.regular, height: DSSizing.glyph)
                .dsGeometrySample("popover-divider")
                .allowsHitTesting(false)
        }
        .padding(Layout.edgeInset)
        .frame(height: Layout.footerHeight)
    }
}

private struct SystemActionsMenuBarRow: View {
    let action: SystemAction
    let state: SystemActionState
    let isOn: Bool
    let isBusy: Bool
    let showsSpinner: Bool
    let onTrigger: () -> Void

    @State private var isHovered = false
    private typealias Layout = SystemActionsMenuBarController

    private var title: String {
        L10n.text(action.titleKey, table: .systemActions)
    }

    private var detail: String {
        L10n.text(action.detailKey, table: .systemActions)
    }

    private var isUnavailable: Bool {
        action.isToggle && state.known && !state.available
    }

    private var subtitle: String? {
        if isUnavailable {
            return L10n.text("不可用", table: .launcher)
        }
        if action.id == .bluetoothHeadphones, let device = state.detail, !device.isEmpty {
            return device
        }
        return nil
    }

    var body: some View {
        HStack(spacing: DSSpacing.accessoryGap) {
            Button(action: onTrigger) {
                HStack(spacing: DSSizing.cellIconSpacing) {
                    LauncherFunctionIcon(kind: .systemAction(action))
                        .frame(width: LauncherIconTile.size)
                        .dsGeometrySample("popover-icon-\(action.id.rawValue)")

                    VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
                        DSLabel(title).dsTextStyle(.cellTitle).lineLimit(1)
                        if let subtitle {
                            DSLabel(subtitle).dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                // Keep the indicator slot inside the row button so the hit area stays continuous.
                .padding(.trailing, DSSizing.indicator + DSSpacing.accessoryGap)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if showsSpinner { DSLoadingIndicator(ink: DSColor.Icon.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .disabled(isBusy || isUnavailable)

            DSSwitch(title: title, isOn: Binding(get: { isOn }, set: { _ in onTrigger() }))
                .dsInteractionLocked(isUnavailable || isBusy || (!action.isToggle && isOn))
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding - Layout.edgeInset)
        .frame(height: Layout.rowHeight)
        .dsCommandAppearance(enabled: !isUnavailable)
        .background(isHovered && !isUnavailable ? DSColor.Interaction.hover : .clear,
                    in: DSRadius.shape(Layout.hoverRadius))
        .dsGeometrySample("popover-row-\(action.id.rawValue)")
        .onMenuPointerMove(index: 0) { if !isHovered { isHovered = true } }
        .onHover { if !$0 { isHovered = false } }
        .help(detail)
        .accessibilityIdentifier("system-actions-popover-row-\(action.id.rawValue)")
    }
}

private struct MenuBarPopoverFooterButton: View {
    let icon: String
    let title: String
    let tooltip: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = DSRadius.shape(SystemActionsMenuBarController.hoverRadius)
        Button(action: action) {
            HStack(spacing: DSSpacing.accessoryGap) {
                Image(mingCute: icon, size: DSSizing.compactIcon)
                    .foregroundStyle(isHovered ? DSColor.Icon.primary : DSColor.Icon.secondary)
                DSLabel(title)
                    .dsTextStyle(.button, color: isHovered ? DSColor.Text.primary : DSColor.Text.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(DSTypography.Token.caption.fontSize / DSTypography.Token.button.fontSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(isHovered ? DSColor.Interaction.hover : .clear))
            .contentShape(shape)
        }
        .buttonStyle(.pressScale)
        .animation(reduceMotion ? nil : DSSizing.feedback, value: isHovered)
        .onHover { isHovered = $0 }
        .help(tooltip)
        .accessibilityLabel(title)
    }
}
