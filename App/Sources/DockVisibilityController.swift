import AppKit

/// Dock visibility follows the user's preference, and is temporarily forced on
/// while Settings or onboarding is open (including minimized) so it can be found again.
@MainActor
final class DockVisibilityController {
    var showDockIcon = false { didSet { update() } }
    var onboardingOpen = false { didSet { update() } }
    var settingsOpen = false { didSet { update() } }
    private var onboardingLauncherOpen = false
    /// Called right before downgrading from `.regular` to `.accessory` so foreground
    /// window requests can recover from macOS's asynchronous deactivation.
    var onDowngradeToAccessory: (() -> Void)?

    /// Switching to accessory deactivates the app asynchronously. Keep the temporary
    /// Dock icon through the first launcher session so that deactivation can't dismiss it.
    func handOffToLauncher(closeOnboarding: () -> Void, showLauncher: (@escaping () -> Void) -> Void) {
        onboardingLauncherOpen = true
        closeOnboarding()
        showLauncher { [weak self] in
            self?.onboardingLauncherOpen = false
            self?.update()
        }
    }

    private func update() {
        let needsDock = showDockIcon || settingsOpen || onboardingOpen || onboardingLauncherOpen
        let target: NSApplication.ActivationPolicy = needsDock ? .regular : .accessory
        let previous = NSApp.activationPolicy()
        guard previous != target else { return }
        if previous == .regular && target == .accessory {
            onDowngradeToAccessory?()
        }
        NSApp.setActivationPolicy(target)
    }
}
