import AppKit

/// Dock visibility follows the user's preference, and is temporarily forced on
/// while Settings or onboarding is open (including minimized) so it can be found again.
@MainActor
final class DockVisibilityController {
    var showDockIcon = false { didSet { update() } }
    var onboardingOpen = false { didSet { update() } }
    var settingsOpen = false { didSet { update() } }
    /// Called right before downgrading from `.regular` to `.accessory` so foreground
    /// window requests can recover from macOS's asynchronous deactivation.
    var onDowngradeToAccessory: (() -> Void)?

    private func update() {
        let target: NSApplication.ActivationPolicy = (showDockIcon || settingsOpen || onboardingOpen) ? .regular : .accessory
        let previous = NSApp.activationPolicy()
        guard previous != target else { return }
        if previous == .regular && target == .accessory {
            onDowngradeToAccessory?()
        }
        NSApp.setActivationPolicy(target)
    }
}
