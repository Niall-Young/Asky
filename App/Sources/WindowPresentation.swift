import AppKit
import CoreGraphics

/// Foreground requests are one-shot. Ordinary windows never acquire a floating level.
@MainActor
final class WindowPresentation: NSObject {
    private static let policyDowngradeGrace: TimeInterval = 1.5

    private weak var pendingWindow: NSWindow?
    private var pendingAlpha: CGFloat?
    private var pendingReveal: ((NSWindow, CGFloat) -> Void)?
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
    }

    /// Record a `.regular -> .accessory` policy downgrade so an immediately presented window
    /// survives the delayed deactivation that macOS delivers while removing the Dock icon.
    func notePolicyDowngradeToAccessory() {
        policyDowngradeDeadline = ProcessInfo.processInfo.systemUptime + Self.policyDowngradeGrace
    }

    func show(_ window: NSWindow, level: NSWindow.Level = .normal, reveal: ((NSWindow, CGFloat) -> Void)? = nil) {
        if pendingWindow !== window { cancelPending() }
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
        pendingWindow = window
        // Accessory-app activation needs an ordered window. Keep a newly opened
        // glass surface transparent until it has the active key appearance.
        if !window.isVisible && pendingAlpha == nil {
            pendingAlpha = window.alphaValue
            pendingReveal = reveal
            window.alphaValue = 0
            window.orderFrontRegardless()
        } else if afterPolicyDowngrade {
            window.orderFrontRegardless()
        }
        WindowDiagnostics.shared.record("wp-show", window: window, extra: [
            ("wasVis", wasVisible ? "1" : "0"),
            ("pendingAlpha", pendingAlpha != nil ? "1" : "0"),
            ("afterDowngrade", afterPolicyDowngrade ? "1" : "0"),
        ])
        // An explicit foreground request must also work from accessory mode.
        NSApp.activate(ignoringOtherApps: true)
        if NSApp.isActive { didBecomeActive() }
    }

    func yieldToAuthentication() {
        // A late activation notification must not take key focus from the
        // system password dialog once credential interaction has begun.
        clearPolicyReassertion()
        cancelPending()
    }

    @objc private func didBecomeActive() {
        let window = pendingWindow
        let alpha = pendingAlpha
        let reveal = pendingReveal
        pendingWindow = nil
        pendingAlpha = nil
        pendingReveal = nil
        guard let window else { return }
        WindowDiagnostics.shared.record("wp-did-become-active", window: window, extra: [
            ("hadAlpha", alpha != nil ? "1" : "0"),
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
    }

    @objc private func didResignActive() {
        let now = ProcessInfo.processInfo.systemUptime
        if let window = reassertWindow, now < reassertDeadline,
           window.isVisible, !window.isMiniaturized,
           !Self.hadMouseDown(after: reassertArmedAt, now: now) {
            clearPolicyReassertion()
            WindowDiagnostics.shared.record("wp-reassert-after-policy", window: window)
            if pendingWindow !== window {
                pendingWindow = window
            }
            window.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            if NSApp.isActive { didBecomeActive() }
            return
        }
        clearPolicyReassertion()
        cancelPending()
    }

    @objc private func cancelPending() {
        let window = pendingWindow
        let alpha = pendingAlpha
        pendingWindow = nil
        pendingAlpha = nil
        pendingReveal = nil
        if let window {
            WindowDiagnostics.shared.record("wp-cancel-pending", window: window, extra: [
                ("hadAlpha", alpha != nil ? "1" : "0"),
            ])
        }
        if let window, let alpha {
            window.orderOut(nil)
            window.alphaValue = alpha
        }
    }

    @objc private func windowDismissed(_ notification: Notification) {
        guard let dismissed = notification.object as? NSWindow else { return }
        if dismissed === reassertWindow {
            clearPolicyReassertion()
        }
        if dismissed === pendingWindow { cancelPending() }
    }

    private func clearPolicyReassertion() {
        reassertWindow = nil
        reassertArmedAt = 0
        reassertDeadline = 0
        policyDowngradeDeadline = 0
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
