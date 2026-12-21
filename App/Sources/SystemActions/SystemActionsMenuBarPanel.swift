import AppKit
import SwiftUI
import Theme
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
    var states: [SystemActionID: SystemActionState] = [:]
    var busyIDs: Set<SystemActionID> = []
    var completedIDs: Set<SystemActionID> = []
    var isConfirming = false

    @ObservationIgnored private var completionTasks: [SystemActionID: Task<Void, Never>] = [:]
    @ObservationIgnored private var fastProbeTask: Task<Void, Never>?
    @ObservationIgnored private var slowProbeTask: Task<Void, Never>?

    func state(for id: SystemActionID) -> SystemActionState {
        states[id] ?? SystemActionState(enabled: false, available: true, known: false)
    }

    func cancelProbes() {
        fastProbeTask?.cancel()
        fastProbeTask = nil
        slowProbeTask?.cancel()
        slowProbeTask = nil
    }

    func probe(actions: [SystemAction]) {
        let toggleActions = actions.filter(\.isToggle)
        let fastIDs = toggleActions.filter { !$0.isSlowProbe }.map(\.id)
        let slowIDs = toggleActions.filter(\.isSlowProbe).map(\.id)

        fastProbeTask?.cancel()
        if !fastIDs.isEmpty {
            fastProbeTask = Task { @MainActor [weak self] in
                let probed = await ToolService.probeSystemActionStates(for: fastIDs)
                guard !Task.isCancelled, let self else { return }
                for (id, state) in probed where !self.busyIDs.contains(id) {
                    self.states[id] = state
                }
            }
        }

        slowProbeTask?.cancel()
        if !slowIDs.isEmpty {
            slowProbeTask = Task { @MainActor [weak self] in
                let probed = await ToolService.probeSystemActionStates(for: slowIDs)
                guard !Task.isCancelled, let self else { return }
                for (id, state) in probed where !self.busyIDs.contains(id) {
                    self.states[id] = state
                }
            }
        }
    }

    func probeSingle(_ id: SystemActionID) {
        guard SystemActionCatalog.action(for: id).isToggle, !busyIDs.contains(id) else { return }
        Task { @MainActor [weak self] in
            let probed = await ToolService.probeSystemActionStates(for: [id])
            guard let self, !self.busyIDs.contains(id), let state = probed[id] else { return }
            self.states[id] = state
        }
    }

    func markCompleted(_ id: SystemActionID) {
        completionTasks[id]?.cancel()
        completedIDs.insert(id)
        completionTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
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
    static let cornerRadius: CGFloat = 18
    static let rowHeight: CGFloat = 46
    static let maxVisibleRows = 8
    static let topListPadding: CGFloat = 8
    static let bottomListPadding: CGFloat = 6
    static let emptyStateHeight: CGFloat = 148
    static let dividerHeight: CGFloat = 1
    static let footerHeight: CGFloat = 44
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
    private var observers: [NSObjectProtocol] = []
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
            contentHeight = topListPadding + CGFloat(visibleCount) * rowHeight + bottomListPadding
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
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard app.preferences.systemActionsEnabled else { return }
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
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: Self.cornerRadius)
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
                self?.hide()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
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
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                self.stateModel.probe(actions: self.app.preferences.resolvedSystemActionsMenuBarActions)
            }
        }
        refreshTimer = timer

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
    }

    private func stopLiveObservation() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        let distCenter = DistributedNotificationCenter.default()
        for obs in distributedObservers { distCenter.removeObserver(obs) }
        distributedObservers.removeAll()
        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        observers.removeAll()
    }

    // MARK: - Action Execution

    private func trigger(_ action: SystemAction) {
        guard app.preferences.systemActionsEnabled,
              !stateModel.busyIDs.contains(action.id),
              !stateModel.isConfirming else { return }

        let localizedTitle = L10n.text(action.titleKey, table: .systemActions)
        let currentState = stateModel.states[action.id]
        let frontPID = capturedFrontAppPID
        let requiresConfirmation = app.preferences.systemActionRequiresConfirmation(action)
        let execOptions = app.preferences.systemActionExecutionOptions()
        let hidesBeforeRun = action.hidesLauncherBeforeExecution

        if requiresConfirmation {
            stateModel.isConfirming = true
            hide()
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var closedPanelForExecution = requiresConfirmation

            if requiresConfirmation {
                defer { self.stateModel.isConfirming = false }
                let alert = AppDialog.make()
                alert.messageText = L10n.text(action.confirmTitleKey ?? action.titleKey, table: .systemActions)
                alert.informativeText = L10n.text(action.confirmMessageKey ?? action.detailKey, table: .systemActions)
                let confirmTitle = action.confirmActionKey.map { L10n.text($0, table: .systemActions) } ?? L10n.text("确定")
                let confirm = alert.addButton(withTitle: confirmTitle)
                confirm.hasDestructiveAction = action.isDestructiveConfirmation
                confirm.keyEquivalent = "\r"
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
            }

            if hidesBeforeRun {
                closedPanelForExecution = true
                self.hide()
                try? await Task.sleep(for: .milliseconds(80))
            }

            if action.id == .bluetoothHeadphones {
                let authorized = await BluetoothActionAuthorization.ensureAccess()
                guard authorized else { return }
            }

            self.stateModel.busyIDs.insert(action.id)
            defer { self.stateModel.busyIDs.remove(action.id) }

            do {
                guard self.app.preferences.systemActionsEnabled else { return }
                let execution = try await ToolService.executeSystemAction(
                    action.id,
                    currentState: currentState,
                    frontApplicationPID: frontPID,
                    localizedTitle: localizedTitle,
                    options: execOptions
                )
                self.stateModel.states[action.id] = execution.state
                if !action.isToggle {
                    self.stateModel.markCompleted(action.id)
                }
                if closedPanelForExecution && !Self.suppressesCompletionHUD(for: action.id, state: execution.state) {
                    WindowRoomHUD.shared.show(execution.feedbackMessage, kind: .success)
                }
            } catch {
                if let sysError = error as? SystemActionError, sysError.code == .unavailable {
                    self.stateModel.states[action.id] = SystemActionState(enabled: false, available: false, known: true)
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

    @Environment(\.colorScheme) private var scheme

    private var actions: [SystemAction] {
        app.preferences.resolvedSystemActionsMenuBarActions
    }

    var body: some View {
        let _ = BrandTheme.shared.color
        VStack(spacing: 0) {
            if actions.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: actions.count > SystemActionsMenuBarController.maxVisibleRows) {
                    LazyVStack(spacing: 0) {
                        ForEach(actions) { action in
                            SystemActionsMenuBarRow(
                                action: action,
                                state: stateModel.state(for: action.id),
                                isBusy: stateModel.busyIDs.contains(action.id),
                                isCompleted: stateModel.completedIDs.contains(action.id),
                                onTrigger: { onTriggerAction(action) }
                            )
                        }
                    }
                    .padding(.top, SystemActionsMenuBarController.topListPadding)
                    .padding(.bottom, SystemActionsMenuBarController.bottomListPadding)
                    .padding(.horizontal, 6)
                }
                .frame(maxHeight: .infinity)
            }

            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(height: SystemActionsMenuBarController.dividerHeight)
                .padding(.horizontal, 12)

            footer
        }
        .frame(width: SystemActionsMenuBarController.panelWidth)
        .onChange(of: actions.map(\.id)) { _, _ in
            onItemsChanged()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text(L10n.text("未选择菜单栏开关项", table: .systemActions))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle)
            Button(action: onOpenSettings) {
                Text(L10n.text("自定义开关项", table: .systemActions))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(ThemeColor.kInteractionHover.color(for: scheme), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.pressless)
        }
        .frame(maxWidth: .infinity)
        .frame(height: SystemActionsMenuBarController.emptyStateHeight)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            MenuBarPopoverFooterButton(
                symbol: "gearshape",
                title: nil,
                tooltip: L10n.text("自定义开关项…", table: .systemActions),
                action: onOpenSettings
            )
            .accessibilityIdentifier("system-actions-popover-settings")

            Spacer(minLength: 0)

            MenuBarPopoverFooterButton(
                symbol: "magnifyingglass",
                title: L10n.text("全部动作", table: .systemActions),
                tooltip: L10n.text("在启动器中搜索系统动作", table: .systemActions),
                action: onOpenAllActions
            )
            .accessibilityIdentifier("system-actions-popover-search")
        }
        .padding(.horizontal, 10)
        .frame(height: SystemActionsMenuBarController.footerHeight)
    }
}

private struct SystemActionsMenuBarRow: View {
    let action: SystemAction
    let state: SystemActionState
    let isBusy: Bool
    let isCompleted: Bool
    let onTrigger: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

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
        let brandColor = BrandTheme.shared.color.color(for: scheme)
        HStack(spacing: 10) {
            Button(action: onTrigger) {
                HStack(spacing: 10) {
                    LauncherFunctionIcon(kind: .systemAction(action))
                        .opacity(isUnavailable ? 0.5 : 1)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(isUnavailable ? ThemeColor.kTextSubtle : ThemeColor.kText)
                            .lineLimit(1)
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .disabled(isBusy || isUnavailable)

            trailingControl(brandColor: brandColor)
        }
        .padding(.horizontal, 10)
        .frame(height: SystemActionsMenuBarController.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered && !isUnavailable ? ThemeColor.kInteractionHover.color(for: scheme) : .clear)
        )
        .onHover { isHovered = $0 }
        .help(detail)
        .accessibilityIdentifier("system-actions-popover-row-\(action.id.rawValue)")
    }

    @ViewBuilder
    private func trailingControl(brandColor: Color) -> some View {
        if isBusy {
            SettingsActivityIndicator(size: 14)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .frame(width: 36, alignment: .trailing)
        } else if action.isToggle {
            Toggle(title, isOn: Binding(
                get: { state.enabled },
                set: { _ in onTrigger() }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .tint(brandColor)
            .fixedSize()
            .disabled(isUnavailable)
            .accessibilityLabel(title)
        } else if isCompleted {
            Image(mingCute: "checkmark", size: 14)
                .foregroundStyle(ThemeColor.kTextPositive)
                .frame(width: 24, alignment: .trailing)
                .accessibilityHidden(true)
        } else {
            Button(action: onTrigger) {
                Image(mingCute: "chevron.right", size: 12)
                    .foregroundStyle(isHovered ? ThemeColor.kIcon : ThemeColor.kIconSubtle)
                    .frame(width: 24, height: 24, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .accessibilityHidden(true)
        }
    }
}

private struct MenuBarPopoverFooterButton: View {
    let symbol: String
    let title: String?
    let tooltip: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(mingCute: symbol, size: title == nil ? 14 : 13)
                    .foregroundStyle(isHovered ? ThemeColor.kIcon : ThemeColor.kIconSubtle)
                if let title {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isHovered ? ThemeColor.kText : ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, title == nil ? 0 : 9)
            .frame(minWidth: 28, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? ThemeColor.kInteractionHover.color(for: scheme) : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.pressless)
        .onHover { isHovered = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}
