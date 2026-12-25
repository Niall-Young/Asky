import AppKit
import Contracts
import Foundation

/// Hard blocklist of high-risk macOS system security surfaces, TCC authorization daemons,
/// password vaults, and desktop shell processes that background GUI/menu automation must never drive.
public enum ForbiddenAutomationTargets {
    /// Canonical list of forbidden bundle identifiers (matched case-insensitively with exact equality).
    public static let bundleList: [String] = [
        // Privacy, permissions & system settings
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "com.apple.preference.general",
        "com.apple.security.pluginkit",
        "com.apple.security-notification",

        // Login, unlock & authentication agents
        "com.apple.loginwindow",
        "com.apple.SecurityAgent",
        "com.apple.PassphraseAgent",
        "com.apple.PasswordBreachAgent",
        "com.apple.CoreAuthentication.daemon",
        "com.apple.LocalAuthentication.UIAgent",

        // TCC & authorization consent UI
        "com.apple.tccd",
        "com.apple.tcc.AuthorizationPromptService",
        "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.universalaccessAuthWarn",
        "com.apple.security.Keychain-Circle-Notification",
        "com.apple.UserNotificationCenter",

        // System & third-party password managers / credential vaults
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane",
        "com.dashlane.dashlanephonefinal",
        "in.sinew.Enpass-Desktop",
        "in.sinew.Enpass",
        "com.lastpass.LastPass",
        "me.proton.pass.electron",
        "com.nordpass.macos",

        // OS compositor, desktop shell & screen lock surfaces
        "com.apple.WindowServer",
        "com.apple.dock",
        "com.apple.launchpad",
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        "com.apple.Spotlight",
        "com.apple.ScreenSaver.Engine",
        "com.apple.ScreenSaverEngine",
    ]

    /// Lowercased exact-match lookup table.
    public static let bundleIdentifiers: Set<String> = Set(bundleList.map { $0.lowercased() })

    /// Case-insensitive exact bundle-identifier check.
    public static func isForbidden(bundleIdentifier: String?) -> Bool {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        return bundleIdentifiers.contains(raw.lowercased())
    }

    /// Checks a running application's bundle identifier and executable name against the blocklist.
    public static func isForbidden(application: NSRunningApplication) -> Bool {
        if isForbidden(bundleIdentifier: application.bundleIdentifier) {
            return true
        }
        if let execName = application.executableURL?.lastPathComponent.lowercased(),
           execName == "windowserver" || execName == "tccd" || execName == "securityagent" {
            return true
        }
        return false
    }

    /// Throws `.permissionDenied` if `bundleIdentifier` belongs to the high-risk blocklist.
    public static func validate(bundleIdentifier: String?) throws {
        if isForbidden(bundleIdentifier: bundleIdentifier) {
            let label = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ToolError(
                .permissionDenied,
                CoreLocalization.format("%@：%@", CoreLocalization.text("macOS 拒绝了此操作"), label)
            )
        }
    }

    /// Throws `.permissionDenied` if `application` belongs to the high-risk blocklist.
    public static func validate(application: NSRunningApplication) throws {
        if isForbidden(application: application) {
            let label = application.bundleIdentifier ?? application.localizedName ?? "\(application.processIdentifier)"
            throw ToolError(
                .permissionDenied,
                CoreLocalization.format("%@：%@", CoreLocalization.text("macOS 拒绝了此操作"), label)
            )
        }
    }
}
