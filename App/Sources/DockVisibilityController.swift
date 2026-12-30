import AppKit

/// Dock visibility follows the user's preference, and is temporarily forced on
/// while Settings or the Debug gallery is open (including minimized) so it can be found again.
@MainActor
final class DockVisibilityController {
    var showDockIcon = false { didSet { update() } }
    var settingsOpen = false { didSet { update() } }
    #if DEBUG
    var storybookOpen = false { didSet { update() } }
    #endif
    /// Called right before downgrading from `.regular` to `.accessory` so foreground
    /// window requests can recover from macOS's asynchronous deactivation.
    var onDowngradeToAccessory: (() -> Void)?

    private func update() {
        var visible = showDockIcon || settingsOpen
        #if DEBUG
        visible = visible || storybookOpen
        #endif
        let target: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        let previous = NSApp.activationPolicy()
        guard previous != target else { return }
        if previous == .regular && target == .accessory {
            onDowngradeToAccessory?()
        }
        NSApp.setActivationPolicy(target)
    }
}
