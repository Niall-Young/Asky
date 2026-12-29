import Foundation
import LocalStore

/// Local to this installation. Importing or syncing settings must not reset the tour.
@MainActor
struct OnboardingLaunch {
    private static let key = "hasCompletedOnboarding"
    private let defaults: UserDefaults

    /// Run before AppModel creates kulahere.sqlite and migrates SettingsPreferences.
    static func pending(root: URL = LocalStore.defaultRoot, defaults: UserDefaults = .standard,
                        domain: String? = Bundle.main.bundleIdentifier,
                        arguments: [String] = CommandLine.arguments,
                        isolated: Bool = Keychain().isIsolated) -> Self? {
        // The app's isolation check also covers XCTest, regression bundles, temporary
        // homes, stress runs and ASKY_TEST_MODE. Do not consume their first launch.
        guard !isolated, let domain,
              !arguments.contains(where: { $0 == "--offscreen" || $0.hasPrefix("--test-") || $0.hasPrefix("--diagnose-") })
        else { return nil }

        if defaults.object(forKey: key) == nil {
            let existing = defaults.persistentDomain(forName: domain) ?? [:]
            let preferenceKeys = [SettingsPreferences.key, AppSettings.key, "AppleLanguages",
                                  "AskyCommandLinkGrants.v1", "about.starredRepository", "asky.systemActions.previousInputVolume"]
            let upgrading = FileManager.default.fileExists(atPath: root.appending(path: "kulahere.sqlite").path)
                || preferenceKeys.contains { existing[$0] != nil }
            // Explicit false distinguishes an interrupted first run from an upgrade
            // once the new installation has created its database.
            defaults.set(upgrading, forKey: key)
        }
        return defaults.bool(forKey: key) ? nil : Self(defaults: defaults)
    }

    func complete() {
        defaults.set(true, forKey: Self.key)
    }
}
