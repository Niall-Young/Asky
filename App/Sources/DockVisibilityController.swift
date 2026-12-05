import AppKit

/// Dock visibility follows the user's preference, and is temporarily forced on
/// while the Settings window is open (including minimized) so it can be found again.
@MainActor
final class DockVisibilityController {
    var showDockIcon = false { didSet { update() } }
    var settingsOpen = false { didSet { update() } }

    private func update() {
        NSApp.setActivationPolicy(showDockIcon || settingsOpen ? .regular : .accessory)
    }
}
