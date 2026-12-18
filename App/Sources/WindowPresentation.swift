import AppKit
import CoreGraphics

/// Foreground requests are one-shot. Ordinary windows never acquire a floating level.
@MainActor
final class WindowPresentation: NSObject {
    static let shared = WindowPresentation()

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

    private static let policyDowngradeGrace: TimeInterval = 1.5

    private weak var pendingWindow: NSWindow?
    private var pendingAlpha: CGFloat?
    private var pendingReveal: ((NSWindow, CGFloat) -> Void)?
    private var pendingBackgroundAnchors: [BackgroundWindowAnchor] = []
    /// The window most recently presented while transitioning from another app.
    private weak var presentedFromExternalAppWindow: NSWindow?
    /// The external app that was frontmost right before `presentedFromExternalAppWindow` activated Asky.
    private weak var previousExternalApp: NSRunningApplication?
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
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        activationWatchdog?.cancel()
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
        let windowID = ObjectIdentifier(window)
        managedWindows.add(window)
        Self.suppressedPromotionWindowIDs.remove(windowID)
        if pendingWindow !== window { cancelPending() }
        // Only snapshot background windows when transitioning from another app; when Asky is
        // already active, ordering `window` front does not pull background windows up.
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
        } else if window !== presentedFromExternalAppWindow {
            presentedFromExternalAppWindow = nil
            previousExternalApp = nil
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

    func yieldToAuthentication() {
        // A late activation notification must not take key focus from the
        // system password dialog once credential interaction has begun.
        clearPolicyReassertion()
        presentedFromExternalAppWindow = nil
        previousExternalApp = nil
        cancelPending()
    }

    @objc private func didBecomeActive() {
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
        guard let window else { return }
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
        clearPolicyReassertion()
        presentedFromExternalAppWindow = nil
        previousExternalApp = nil
        cancelPending()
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
        guard pendingWindow == nil,
              let keyWindow = notification.object as? NSWindow,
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

    /// Snapshots other visible normal-level windows of this app that are currently tucked
    /// behind an external app's window so activating the app for `target` does not pull
    /// unrelated background windows (such as Settings) up right beneath `target`.
    private func captureBackgroundWindowAnchors(excluding target: NSWindow) -> [BackgroundWindowAnchor] {
        Self.backgroundWindowAnchors(
            for: NSApp.windows,
            excluding: target,
            in: Self.currentWindowList()
        ).map { BackgroundWindowAnchor(window: $0.window, anchorWindowNumber: $0.anchorWindowNumber) }
    }

    private func restoreBackgroundWindows(_ anchors: [BackgroundWindowAnchor]) {
        for entry in anchors.reversed() {
            guard let other = entry.window,
                  other.isVisible,
                  !other.isMiniaturized,
                  !other.isKeyWindow else { continue }
            other.order(.below, relativeTo: entry.anchorWindowNumber)
        }
    }

    static func backgroundWindowAnchors(
        for candidates: [NSWindow],
        excluding target: NSWindow,
        in listing: [WindowListEntry],
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [(window: NSWindow, anchorWindowNumber: Int)] {
        var candidatesByNumber: [Int: NSWindow] = [:]
        for other in candidates where other !== target
            && other.isVisible
            && !other.isMiniaturized
            && other.level == .normal
            && other.parent == nil
            && !other.isSheet {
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

/// Handle settings before a non-activating panel forwards keys to its field editor.
enum SettingsShortcut {
    static func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
            && event.charactersIgnoringModifiers == ","
    }
}
