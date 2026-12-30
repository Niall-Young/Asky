import AppKit
import CoreGraphics

/// Foreground requests are one-shot. Ordinary windows never acquire a floating level.
@MainActor
final class WindowPresentation: NSObject {
    static let shared = WindowPresentation()

    // A drag can cross into another app’s full-screen Space without activating
    // Asky again. Allow the owner there without pinning it to every desktop.
    static let crossDisplayBehavior: NSWindow.CollectionBehavior = [
        .moveToActiveSpace, .canJoinAllApplications, .fullScreenAuxiliary,
    ]

    /// Only explicit requests to present UI may undo a launch/login hide or ⌘H.
    /// Leave activation to the target: Launcher and capture must preserve the external app.
    static func prepareForPresentation(
        policy: NSApplication.ActivationPolicy = NSApp.activationPolicy(),
        isHidden: Bool = NSApp.isHidden,
        unhide: () -> Void = { NSApp.unhideWithoutActivation() }
    ) -> Bool {
        guard policy != .prohibited else { return false }
        if isHidden {
            WindowDiagnostics.shared.record("presentation-unhide")
            unhide()
        }
        return true
    }

    struct WindowListEntry {
        let windowNumber: Int
        let ownerPID: pid_t
        let layer: Int
        let alpha: Double
        let bounds: CGRect
    }

    private struct BackgroundWindowAnchor {
        weak var window: NSWindow?
        let anchorWindowNumber: Int
    }

    private struct ExternalActivationContext {
        let activatedAt: TimeInterval
        weak var previousExternalApp: NSRunningApplication?
        let inactiveAnchors: [BackgroundWindowAnchor]
    }

    private struct PendingReopen {
        let generation: Int
        let open: @MainActor () -> Void
        let anchors: [BackgroundWindowAnchor]
        let suppressedIDs: [ObjectIdentifier]
        var watchdog: Task<Void, Never>?
    }

    private struct PreActivationReopen {
        let armedAt: TimeInterval
        let generation: Int
        weak var previousExternalApp: NSRunningApplication?
        let anchors: [BackgroundWindowAnchor]
        let open: @MainActor () -> Void
    }

    private static let policyDowngradeGrace: TimeInterval = 1.5
    private static let reopenActivationGrace: TimeInterval = 0.6
    private static let preActivationReopenGrace: TimeInterval = 0.2
    private static let reopenYieldTimeout: Duration = .milliseconds(150)

    private weak var pendingWindow: NSWindow?
    private weak var lastKeyReopenWindow: NSWindow?
    private var pendingAlpha: CGFloat?
    private var pendingReveal: ((NSWindow, CGFloat) -> Void)?
    private var pendingBackgroundAnchors: [BackgroundWindowAnchor] = []
    /// The window most recently presented while transitioning from another app.
    private weak var presentedFromExternalAppWindow: NSWindow?
    /// The external app that was frontmost right before `presentedFromExternalAppWindow` activated Asky.
    private weak var previousExternalApp: NSRunningApplication?
    /// Tracks the latest external app active while Asky is inactive, together with a snapshot of
    /// which normal Asky windows were covered by external windows before an external activation
    /// (such as a Dock click) pulls them to the front.
    private weak var lastActiveExternalApp: NSRunningApplication?

    // Do not infer a replacement from the current window list when a snapshot expires.
    private(set) var previousExternalApplication: NSRunningApplication?

    /// Returns the most recently active external application (or frontmost external window's app)
    /// for features like AI chat's "链接 {App}" window snapshot action.
    var linkableExternalApplication: NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let preferred = previousExternalApp ?? lastActiveExternalApp,
           !preferred.isTerminated,
           preferred.processIdentifier != ownPID {
            return preferred
        }
        let primaryMaxY = ScreenshotCaptureEngine.primaryScreenMaxY(from: NSScreen.screens)
        if let frontWindow = ScreenshotCaptureEngine.currentWindowCandidates(
            primaryMaxY: primaryMaxY,
            excludingPIDs: [ownPID],
            excludingWindowIDs: []
        ).first,
           let running = NSRunningApplication(processIdentifier: frontWindow.ownerPID),
           !running.isTerminated {
            return running
        }
        return nil
    }
    private var inactiveBackgroundAnchors: [BackgroundWindowAnchor] = []
    private var inactiveSnapshotTask: Task<Void, Never>?
    private var externalActivationContext: ExternalActivationContext?
    private var consumingExternalActivationForReopen = false
    private var pendingReopen: PendingReopen?
    private var pendingPreActivationReopen: PreActivationReopen?
    private var reopenGeneration = 0
    /// Windows temporarily barred from AppKit's automatic key/main promotion while another
    /// window is dismissing, so background windows stay where they are instead of jumping front.
    private static var suppressedPromotionWindowIDs: Set<ObjectIdentifier> = []
    /// Tracks windows managed by this `WindowPresentation` instance so bystander instances
    /// never handle global `willCloseNotification` / `didBecomeKeyNotification` for foreign windows.
    private let managedWindows = NSHashTable<NSWindow>.weakObjects()
    private var activationWatchdog: Task<Void, Never>?
    /// Window presented while downgrading `.regular -> .accessory`. macOS asynchronously
    /// deactivates the app when removing the Dock icon and hands focus back to the previous
    /// regular app; reassert once if that happens without a new user click.
    private weak var reassertWindow: NSWindow?
    private var reassertArmedAt: TimeInterval = 0
    private var reassertDeadline: TimeInterval = 0
    private var policyDowngradeDeadline: TimeInterval = 0
    private var workspaceActivationObserver: NSObjectProtocol?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(didResignActive),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowDismissed(_:)),
                                                   name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.workspaceDidActivateApplication(app)
            }
        }
        if !NSApp.isActive {
            recordCurrentExternalFrontmostApp()
            captureInactiveBackgroundAnchors()
        }
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        if let workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivationObserver)
        }
        activationWatchdog?.cancel()
        inactiveSnapshotTask?.cancel()
        if let pendingReopen {
            pendingReopen.watchdog?.cancel()
            for id in pendingReopen.suppressedIDs {
                Self.suppressedPromotionWindowIDs.remove(id)
            }
        }
        if let pendingAlpha { pendingWindow?.alphaValue = pendingAlpha }
    }

    static func allowsAutomaticKeyPromotion(for window: NSWindow) -> Bool {
        !suppressedPromotionWindowIDs.contains(ObjectIdentifier(window))
    }

    /// Record a `.regular -> .accessory` policy downgrade so an immediately presented window
    /// survives the delayed deactivation that macOS delivers while removing the Dock icon.
    func notePolicyDowngradeToAccessory() {
        policyDowngradeDeadline = ProcessInfo.processInfo.systemUptime + Self.policyDowngradeGrace
    }

    func show(_ window: NSWindow, level: NSWindow.Level = .normal, reveal: ((NSWindow, CGFloat) -> Void)? = nil) {
        guard Self.prepareForPresentation() else { return }
        cancelPendingReopen()
        let windowID = ObjectIdentifier(window)
        managedWindows.add(window)
        Self.suppressedPromotionWindowIDs.remove(windowID)
        if pendingWindow !== window { cancelPending() }
        // Only snapshot background windows when transitioning from another app; when Asky is
        // already active, ordering `window` front does not pull background windows up —
        // except when a Dock reopen just activated Asky before presenting `window`.
        if !NSApp.isActive {
            if pendingBackgroundAnchors.isEmpty {
                pendingBackgroundAnchors = captureBackgroundWindowAnchors(excluding: window)
            }
            let currentPID = ProcessInfo.processInfo.processIdentifier
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.processIdentifier != currentPID {
                previousExternalApp = frontmost
            }
            presentedFromExternalAppWindow = window
        } else if consumingExternalActivationForReopen, let context = consumeFreshExternalActivationContext() {
            let listing = Self.currentWindowList()
            let targetApp = resolveExternalTargetApp(preferred: context.previousExternalApp, in: listing)
            pendingBackgroundAnchors = Self.reopenBackgroundWindowAnchors(
                for: NSApp.windows,
                excluding: window,
                in: listing,
                inactiveAnchors: context.inactiveAnchors.compactMap { entry in
                    entry.window.map { ($0, entry.anchorWindowNumber) }
                },
                previousExternalPID: targetApp?.processIdentifier
            ).map { BackgroundWindowAnchor(window: $0.window, anchorWindowNumber: $0.anchorWindowNumber) }
            previousExternalApp = targetApp
            presentedFromExternalAppWindow = window
        } else if window !== presentedFromExternalAppWindow {
            presentedFromExternalAppWindow = nil
            previousExternalApp = nil
        }
        // A Dock click brings the app's windows forward together. Unlike a hotkey,
        // it should not push the other open documents back behind an external app.
        if consumingExternalActivationForReopen {
            pendingBackgroundAnchors.removeAll { entry in
                guard let other = entry.window else { return true }
                return Self.isReopenWindow(other)
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let afterPolicyDowngrade = now < policyDowngradeDeadline
        if afterPolicyDowngrade {
            reassertWindow = window
            reassertArmedAt = now
            reassertDeadline = policyDowngradeDeadline
        } else if reassertWindow !== window {
            clearPolicyReassertion()
        }
        let wasVisible = window.isVisible
        window.level = level
        window.hidesOnDeactivate = false
        if window.isMiniaturized { window.deminiaturize(nil) }
        if prepareForActivation(window, reveal: reveal) || afterPolicyDowngrade {
            window.orderFrontRegardless()
        }
        WindowDiagnostics.shared.record("wp-show", window: window, extra: [
            ("wasVis", wasVisible ? "1" : "0"),
            ("pendingAlpha", pendingAlpha != nil ? "1" : "0"),
            ("afterDowngrade", afterPolicyDowngrade ? "1" : "0"),
            ("bgAnchors", "\(pendingBackgroundAnchors.count)"),
        ])
        // An explicit foreground request must also work from accessory mode.
        NSApp.activate(ignoringOtherApps: true)
        if NSApp.isActive { didBecomeActive() }
    }

    /// Returns whether the new surface needs ordering before the activation request.
    func prepareForActivation(_ window: NSWindow, reveal: ((NSWindow, CGFloat) -> Void)?) -> Bool {
        awaitActivation(of: window)
        guard !window.isVisible, pendingAlpha == nil else { return false }
        pendingAlpha = window.alphaValue
        pendingReveal = reveal
        window.alphaValue = 0
        return true
    }

    // macOS can deny activation without sending either application notification.
    // Release the pending request without making a late attempt to take key focus.
    private func awaitActivation(of window: NSWindow) {
        pendingWindow = window
        guard activationWatchdog == nil else { return }
        activationWatchdog = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self else { return }
            self.clearPolicyReassertion()
            self.presentedFromExternalAppWindow = nil
            self.previousExternalApp = nil
            self.cancelPending(orderOut: false)
        }
    }

    /// A pin, HUD, menu host or Launcher can make AppKit report visible windows.
    /// Only independent user windows participate, including the activating Notepad panel.
    private static func isReopenWindow(_ window: NSWindow) -> Bool {
        guard window.parent == nil, !window.isSheet else { return false }
        if window is NotepadPanel { return true }
        guard !(window is NSPanel) else { return false } // Includes transient quick previews.
        return window is AgentWindow || window is SettingsEditingWindow // Settings and onboarding
            || window is ScreenshotEditorWindow
            || window.windowController is ContentPreviewWindow
            || window.windowController is ChatShareWindowController
    }

    /// orderedWindows is front to back but can omit panels and minimized windows.
    /// Keep the last key window when a non-activating panel temporarily takes focus.
    func reopenTarget(in app: NSApplication) -> NSWindow? {
        let preferred = [app.keyWindow, lastKeyReopenWindow].compactMap { $0 }
        let candidates = preferred + app.orderedWindows + app.windows
        return candidates.first { $0.isVisible && !$0.isMiniaturized && Self.isReopenWindow($0) }
            ?? candidates.first { $0.isMiniaturized && Self.isReopenWindow($0) }
    }

    /// Marks an explicit window presentation triggered by `applicationShouldHandleReopen` so
    /// unrelated background windows raised by the Dock activation return below external windows.
    func reopenWindow(_ present: () -> Void) {
        cancelPendingReopen()
        consumingExternalActivationForReopen = true
        defer { consumingExternalActivationForReopen = false }
        present()
    }

    /// Handles `applicationShouldHandleReopen` when opening a non-activating floating surface
    /// such as Launcher. If the Dock click just activated Asky from an external app, tucked
    /// normal windows are returned below their covering external windows and
    /// activation yields back to the previous app before presenting the floating panel.
    func reopenNonActivatingSurface(open: @escaping @MainActor () -> Void) {
        cancelPendingReopen()
        guard NSApp.isActive else {
            let listing = Self.currentWindowList()
            let anchors = Self.backgroundWindowAnchors(for: NSApp.windows, excluding: nil, in: listing)
                .map { BackgroundWindowAnchor(window: $0.window, anchorWindowNumber: $0.anchorWindowNumber) }
            let previousApp = currentExternalFrontmostApp() ?? lastActiveExternalApp
            reopenGeneration &+= 1
            pendingPreActivationReopen = PreActivationReopen(
                armedAt: ProcessInfo.processInfo.systemUptime,
                generation: reopenGeneration,
                previousExternalApp: previousApp,
                anchors: anchors,
                open: open
            )
            open()
            return
        }
        guard let context = consumeFreshExternalActivationContext() else {
            open()
            return
        }
        reopenFromExternalActivation(
            previousExternalApp: context.previousExternalApp,
            inactiveAnchors: context.inactiveAnchors,
            open: open
        )
    }

    func yieldToAuthentication() {
        // A late activation notification must not take key focus from the
        // system password dialog once credential interaction has begun.
        clearPolicyReassertion()
        presentedFromExternalAppWindow = nil
        previousExternalApp = nil
        cancelPendingReopen()
        cancelPending()
    }

    @objc private func didBecomeActive() {
        previousExternalApplication = previousExternalApp ?? lastActiveExternalApp
        inactiveSnapshotTask?.cancel()
        inactiveSnapshotTask = nil
        let window = pendingWindow
        let alpha = pendingAlpha
        let reveal = pendingReveal
        let anchors = pendingBackgroundAnchors
        activationWatchdog?.cancel()
        activationWatchdog = nil
        pendingWindow = nil
        pendingAlpha = nil
        pendingReveal = nil
        pendingBackgroundAnchors = []
        guard let window else {
            if let pre = consumeFreshPreActivationReopen() {
                reopenFromExternalActivation(
                    previousExternalApp: pre.previousExternalApp,
                    inactiveAnchors: pre.anchors,
                    open: pre.open
                )
                return
            }
            externalActivationContext = ExternalActivationContext(
                activatedAt: ProcessInfo.processInfo.systemUptime,
                previousExternalApp: lastActiveExternalApp,
                inactiveAnchors: inactiveBackgroundAnchors
            )
            return
        }
        externalActivationContext = nil
        pendingPreActivationReopen = nil
        WindowDiagnostics.shared.record("wp-did-become-active", window: window, extra: [
            ("hadAlpha", alpha != nil ? "1" : "0"),
            ("restoredBg", "\(anchors.count)"),
        ])
        guard window.isVisible, !window.isMiniaturized else {
            if let alpha { window.alphaValue = alpha }
            return
        }
        if let alpha {
            window.makeKey()
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let reveal {
                reveal(window, alpha)
            } else {
                window.alphaValue = alpha
            }
        }
        window.makeKeyAndOrderFront(nil)
        restoreBackgroundWindows(anchors)
    }

    @objc private func didResignActive() {
        if let pending = pendingReopen {
            pending.watchdog?.cancel()
            pendingReopen = nil
            externalActivationContext = nil
            clearPolicyReassertion()
            presentedFromExternalAppWindow = nil
            previousExternalApp = nil
            cancelPending()
            recordCurrentExternalFrontmostApp()
            WindowDiagnostics.shared.record("wp-reopen-resigned", extra: [
                ("anchors", "\(pending.anchors.count)"),
            ])
            restoreBackgroundWindows(pending.anchors)
            let generation = pending.generation
            DispatchQueue.main.async { [weak self] in
                for id in pending.suppressedIDs {
                    Self.suppressedPromotionWindowIDs.remove(id)
                }
                guard let self else { return }
                self.restoreBackgroundWindows(pending.anchors)
                if !NSApp.isActive {
                    self.captureInactiveBackgroundAnchors()
                    self.scheduleInactiveBackgroundSnapshot()
                }
                guard self.reopenGeneration == generation else { return }
                pending.open()
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let window = reassertWindow, now < reassertDeadline,
           window.isVisible, !window.isMiniaturized,
           !Self.hadMouseDown(after: reassertArmedAt, now: now) {
            clearPolicyReassertion()
            WindowDiagnostics.shared.record("wp-reassert-after-policy", window: window)
            awaitActivation(of: window)
            if pendingBackgroundAnchors.isEmpty {
                pendingBackgroundAnchors = captureBackgroundWindowAnchors(excluding: window)
            }
            window.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            if NSApp.isActive { didBecomeActive() }
            return
        }
        externalActivationContext = nil
        clearPolicyReassertion()
        presentedFromExternalAppWindow = nil
        previousExternalApp = nil
        cancelPending()
        recordCurrentExternalFrontmostApp()
        captureInactiveBackgroundAnchors()
        scheduleInactiveBackgroundSnapshot()
    }

    private func workspaceDidActivateApplication(_ app: NSRunningApplication?) {
        guard let app,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        lastActiveExternalApp = app
        guard !NSApp.isActive else { return }
        captureInactiveBackgroundAnchors()
        scheduleInactiveBackgroundSnapshot()
    }

    private func cancelPending(orderOut: Bool = true) {
        let window = pendingWindow
        let alpha = pendingAlpha
        activationWatchdog?.cancel()
        activationWatchdog = nil
        pendingWindow = nil
        pendingAlpha = nil
        pendingReveal = nil
        pendingBackgroundAnchors = []
        if let window {
            WindowDiagnostics.shared.record("wp-cancel-pending", window: window, extra: [
                ("hadAlpha", alpha != nil ? "1" : "0"),
            ])
        }
        if let window, let alpha {
            if orderOut { window.orderOut(nil) }
            window.alphaValue = alpha
        }
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let keyWindow = notification.object as? NSWindow else { return }
        if Self.isReopenWindow(keyWindow) { lastKeyReopenWindow = keyWindow }
        guard pendingWindow == nil,
              managedWindows.contains(keyWindow),
              keyWindow !== presentedFromExternalAppWindow,
              keyWindow.level == .normal,
              keyWindow.parent == nil,
              !keyWindow.isSheet else { return }
        presentedFromExternalAppWindow = nil
        previousExternalApp = nil
    }

    @objc private func windowDismissed(_ notification: Notification) {
        guard let dismissed = notification.object as? NSWindow,
              managedWindows.contains(dismissed) else { return }
        if notification.name == NSWindow.willCloseNotification { managedWindows.remove(dismissed) }
        if dismissed === reassertWindow {
            clearPolicyReassertion()
        }
        if dismissed === pendingWindow { cancelPending() }
        preserveBackgroundWindowsOnDismiss(of: dismissed)
    }

    private func preserveBackgroundWindowsOnDismiss(of dismissed: NSWindow) {
        let wasPresentedFromExternalApp = (dismissed === presentedFromExternalAppWindow)
        let rememberedExternalApp = wasPresentedFromExternalApp ? previousExternalApp : nil
        if wasPresentedFromExternalApp {
            presentedFromExternalAppWindow = nil
            previousExternalApp = nil
        }

        guard NSApp.isActive,
              dismissed.parent == nil,
              !dismissed.isSheet,
              dismissed.isKeyWindow || dismissed.isMainWindow || wasPresentedFromExternalApp else { return }

        let otherVisibleNormalWindows = NSApp.windows.filter { other in
            other !== dismissed
                && other.isVisible
                && !other.isMiniaturized
                && other.level == .normal
                && other.parent == nil
                && !other.isSheet
        }
        guard !otherVisibleNormalWindows.isEmpty else { return }

        let listing = Self.currentWindowList()
        let anchors = Self.backgroundWindowAnchors(
            for: otherVisibleNormalWindows,
            excluding: dismissed,
            in: listing
        )
        guard Self.shouldSuppressBackgroundPromotionOnDismiss(
            wasPresentedFromExternalApp: wasPresentedFromExternalApp,
            otherVisibleNormalWindowCount: otherVisibleNormalWindows.count,
            anchoredBackgroundWindowCount: anchors.count
        ) else { return }

        let suppressedIDs = otherVisibleNormalWindows.map(ObjectIdentifier.init)
        Self.suppressedPromotionWindowIDs.formUnion(suppressedIDs)

        let targetApp: NSRunningApplication? = {
            if let rememberedExternalApp, !rememberedExternalApp.isTerminated {
                return rememberedExternalApp
            }
            guard let pid = Self.frontmostExternalOwnerPID(
                in: listing,
                isEligibleApp: { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }
            ) else { return nil }
            return NSRunningApplication(processIdentifier: pid)
        }()
        if let targetApp {
            NSApp.yieldActivation(to: targetApp)
            targetApp.activate()
        }

        WindowDiagnostics.shared.record("wp-dismiss-preserve-bg", window: dismissed, extra: [
            ("fromExt", wasPresentedFromExternalApp ? "1" : "0"),
            ("suppressed", "\(suppressedIDs.count)"),
            ("anchors", "\(anchors.count)"),
            ("yieldPID", targetApp.map { "\($0.processIdentifier)" } ?? "none"),
        ])

        let anchorEntries = anchors.map {
            BackgroundWindowAnchor(window: $0.window, anchorWindowNumber: $0.anchorWindowNumber)
        }
        DispatchQueue.main.async { [weak self] in
            for id in suppressedIDs {
                Self.suppressedPromotionWindowIDs.remove(id)
            }
            self?.restoreBackgroundWindows(anchorEntries)
        }
    }

    static func shouldSuppressBackgroundPromotionOnDismiss(
        wasPresentedFromExternalApp: Bool,
        otherVisibleNormalWindowCount: Int,
        anchoredBackgroundWindowCount: Int
    ) -> Bool {
        guard otherVisibleNormalWindowCount > 0 else { return false }
        return wasPresentedFromExternalApp || anchoredBackgroundWindowCount == otherVisibleNormalWindowCount
    }

    static func frontmostExternalOwnerPID(
        in listing: [WindowListEntry],
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        isEligibleApp: (pid_t) -> Bool = { _ in true }
    ) -> pid_t? {
        listing.first { entry in
            entry.layer == 0
                && entry.ownerPID != currentPID
                && entry.alpha > 0
                && entry.bounds.width > 0
                && entry.bounds.height > 0
                && isEligibleApp(entry.ownerPID)
        }?.ownerPID
    }

    private func clearPolicyReassertion() {
        reassertWindow = nil
        reassertArmedAt = 0
        reassertDeadline = 0
        policyDowngradeDeadline = 0
    }

    private func reopenFromExternalActivation(
        previousExternalApp: NSRunningApplication?,
        inactiveAnchors: [BackgroundWindowAnchor],
        open: @escaping @MainActor () -> Void
    ) {
        let listing = Self.currentWindowList()
        let targetApp = resolveExternalTargetApp(preferred: previousExternalApp, in: listing)
        let visibleNormalWindows = Self.normalLevelWindows(in: NSApp.windows, excluding: nil)
        let anchors = Self.reopenBackgroundWindowAnchors(
            for: visibleNormalWindows,
            excluding: nil,
            in: listing,
            inactiveAnchors: inactiveAnchors.compactMap { entry in
                entry.window.map { ($0, entry.anchorWindowNumber) }
            },
            previousExternalPID: targetApp?.processIdentifier
        ).map { BackgroundWindowAnchor(window: $0.window, anchorWindowNumber: $0.anchorWindowNumber) }

        WindowDiagnostics.shared.record("wp-reopen-nonactivating", extra: [
            ("normalWins", "\(visibleNormalWindows.count)"),
            ("anchors", "\(anchors.count)"),
            ("yieldPID", targetApp.map { "\($0.processIdentifier)" } ?? "none"),
        ])

        guard let targetApp else {
            open()
            restoreBackgroundWindows(anchors)
            return
        }

        reopenGeneration &+= 1
        let generation = reopenGeneration
        let suppressedIDs = visibleNormalWindows.map(ObjectIdentifier.init)
        Self.suppressedPromotionWindowIDs.formUnion(suppressedIDs)
        restoreBackgroundWindows(anchors, allowKeyWindow: true)

        let watchdog = Task { [weak self] in
            do { try await Task.sleep(for: Self.reopenYieldTimeout) } catch { return }
            guard let self, let pending = self.pendingReopen, pending.generation == generation else { return }
            self.finishPendingReopenFallback(pending)
        }
        pendingReopen = PendingReopen(
            generation: generation,
            open: open,
            anchors: anchors,
            suppressedIDs: suppressedIDs,
            watchdog: watchdog
        )
        NSApp.yieldActivation(to: targetApp)
        if !targetApp.activate(), let pending = pendingReopen, pending.generation == generation {
            finishPendingReopenFallback(pending)
        }
    }

    private func finishPendingReopenFallback(_ pending: PendingReopen) {
        pending.watchdog?.cancel()
        pendingReopen = nil
        for id in pending.suppressedIDs {
            Self.suppressedPromotionWindowIDs.remove(id)
        }
        pending.open()
        restoreBackgroundWindows(pending.anchors)
    }

    private func cancelPendingReopen() {
        reopenGeneration &+= 1
        pendingPreActivationReopen = nil
        if let pending = pendingReopen {
            pending.watchdog?.cancel()
            pendingReopen = nil
            for id in pending.suppressedIDs {
                Self.suppressedPromotionWindowIDs.remove(id)
            }
        }
    }

    private func consumeFreshExternalActivationContext() -> ExternalActivationContext? {
        guard let context = externalActivationContext else { return nil }
        externalActivationContext = nil
        let age = ProcessInfo.processInfo.systemUptime - context.activatedAt
        guard age >= 0, age <= Self.reopenActivationGrace else { return nil }
        return context
    }

    private func consumeFreshPreActivationReopen() -> PreActivationReopen? {
        guard let pending = pendingPreActivationReopen else { return nil }
        pendingPreActivationReopen = nil
        let age = ProcessInfo.processInfo.systemUptime - pending.armedAt
        guard age >= 0,
              age <= Self.preActivationReopenGrace,
              pending.generation == reopenGeneration,
              NSApp.currentEvent?.type != .leftMouseDown else {
            return nil
        }
        return pending
    }

    private func currentExternalFrontmostApp() -> NSRunningApplication? {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != currentPID else { return nil }
        return frontmost
    }

    private func recordCurrentExternalFrontmostApp() {
        if let frontmost = currentExternalFrontmostApp() {
            lastActiveExternalApp = frontmost
        }
    }

    private func resolveExternalTargetApp(
        preferred: NSRunningApplication?,
        in listing: [WindowListEntry]
    ) -> NSRunningApplication? {
        if let preferred, !preferred.isTerminated {
            return preferred
        }
        guard let pid = Self.frontmostExternalOwnerPID(
            in: listing,
            isEligibleApp: { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }
        ) else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    private func captureInactiveBackgroundAnchors() {
        inactiveBackgroundAnchors = captureBackgroundWindowAnchors(excluding: nil)
    }

    private func scheduleInactiveBackgroundSnapshot() {
        inactiveSnapshotTask?.cancel()
        inactiveSnapshotTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard let self, !NSApp.isActive else { return }
            self.captureInactiveBackgroundAnchors()
        }
    }

    /// Snapshots other visible normal-level windows of this app that are currently tucked
    /// behind an external app's window so activating the app for `target` does not pull
    /// unrelated background windows (such as Settings) up right beneath `target`.
    private func captureBackgroundWindowAnchors(excluding target: NSWindow?) -> [BackgroundWindowAnchor] {
        Self.backgroundWindowAnchors(
            for: NSApp.windows,
            excluding: target,
            in: Self.currentWindowList()
        ).map { BackgroundWindowAnchor(window: $0.window, anchorWindowNumber: $0.anchorWindowNumber) }
    }

    private func restoreBackgroundWindows(_ anchors: [BackgroundWindowAnchor], allowKeyWindow: Bool = false) {
        for entry in anchors.reversed() {
            guard let other = entry.window,
                  other.isVisible,
                  !other.isMiniaturized,
                  (allowKeyWindow || !other.isKeyWindow) else { continue }
            other.order(.below, relativeTo: entry.anchorWindowNumber)
        }
    }

    private static func normalLevelWindows(in candidates: [NSWindow], excluding target: NSWindow?) -> [NSWindow] {
        candidates.filter { other in
            other !== target
                && other.isVisible
                && !other.isMiniaturized
                && other.level == .normal
                && other.parent == nil
                && !other.isSheet
        }
    }

    static func backgroundWindowAnchors(
        for candidates: [NSWindow],
        excluding target: NSWindow? = nil,
        in listing: [WindowListEntry],
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [(window: NSWindow, anchorWindowNumber: Int)] {
        var candidatesByNumber: [Int: NSWindow] = [:]
        for other in normalLevelWindows(in: candidates, excluding: target) {
            candidatesByNumber[other.windowNumber] = other
        }
        guard !candidatesByNumber.isEmpty else { return [] }

        var externalEntries: [WindowListEntry] = []
        var anchors: [(window: NSWindow, anchorWindowNumber: Int)] = []
        for entry in listing where entry.layer == 0 {
            if let candidate = candidatesByNumber.removeValue(forKey: entry.windowNumber) {
                if let covering = externalEntries.last(where: { $0.bounds.intersects(entry.bounds) }) {
                    anchors.append((candidate, covering.windowNumber))
                }
                if candidatesByNumber.isEmpty { break }
            } else if entry.ownerPID != currentPID,
                      entry.alpha > 0,
                      entry.bounds.width > 0,
                      entry.bounds.height > 0 {
                externalEntries.append(entry)
            }
        }
        return anchors
    }

    /// Resolves background anchors after an external Dock/Finder activation may have already
    /// raised normal windows above the previous external app's windows in WindowServer.
    static func reopenBackgroundWindowAnchors(
        for candidates: [NSWindow],
        excluding target: NSWindow? = nil,
        in listing: [WindowListEntry],
        inactiveAnchors: [(window: NSWindow, anchorWindowNumber: Int)],
        previousExternalPID: pid_t?,
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [(window: NSWindow, anchorWindowNumber: Int)] {
        let normalCandidates = normalLevelWindows(in: candidates, excluding: target)
        guard !normalCandidates.isEmpty else { return [] }

        let liveAnchors = backgroundWindowAnchors(
            for: normalCandidates,
            excluding: target,
            in: listing,
            currentPID: currentPID
        )
        let resolvedByNumber: [Int: Int] = Dictionary(
            uniqueKeysWithValues: liveAnchors.map { ($0.window.windowNumber, $0.anchorWindowNumber) }
        )

        var candidateBoundsByNumber: [Int: CGRect] = [:]
        var externalEntriesByNumber: [Int: WindowListEntry] = [:]
        var previousExternalEntries: [WindowListEntry] = []
        let candidateNumbers = Set(normalCandidates.map(\.windowNumber))
        for entry in listing where entry.layer == 0 {
            if candidateNumbers.contains(entry.windowNumber) {
                candidateBoundsByNumber[entry.windowNumber] = entry.bounds
            } else if entry.ownerPID != currentPID,
                      entry.alpha > 0,
                      entry.bounds.width > 0,
                      entry.bounds.height > 0 {
                externalEntriesByNumber[entry.windowNumber] = entry
                if let previousExternalPID, entry.ownerPID == previousExternalPID {
                    previousExternalEntries.append(entry)
                }
            }
        }

        let inactiveAnchorByWindowNumber: [Int: Int] = Dictionary(
            inactiveAnchors.map { ($0.window.windowNumber, $0.anchorWindowNumber) },
            uniquingKeysWith: { first, _ in first }
        )

        var result: [(window: NSWindow, anchorWindowNumber: Int)] = []
        for candidate in normalCandidates {
            let number = candidate.windowNumber
            if let liveAnchor = resolvedByNumber[number] {
                result.append((candidate, liveAnchor))
                continue
            }
            guard let bounds = candidateBoundsByNumber[number] else { continue }
            if let cachedAnchorNumber = inactiveAnchorByWindowNumber[number],
               let anchorEntry = externalEntriesByNumber[cachedAnchorNumber],
               anchorEntry.bounds.intersects(bounds) {
                result.append((candidate, cachedAnchorNumber))
                continue
            }
            if let coveringPrevious = previousExternalEntries.first(where: { $0.bounds.intersects(bounds) }) {
                result.append((candidate, coveringPrevious.windowNumber))
            }
        }
        return result
    }

    private static func currentWindowList() -> [WindowListEntry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let listing = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return listing.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int else { return nil }
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
                .flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            return WindowListEntry(windowNumber: number, ownerPID: pid, layer: layer, alpha: alpha, bounds: bounds)
        }
    }

    private static func hadMouseDown(after armedAt: TimeInterval, now: TimeInterval) -> Bool {
        for type in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let age = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
            if age.isFinite, age >= 0, now - age > armedAt + 0.02 {
                return true
            }
        }
        return false
    }
}
