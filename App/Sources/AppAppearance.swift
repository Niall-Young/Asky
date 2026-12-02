import AppKit
import CoreFoundation

/// Resolves and applies Asky's appearance preference while guarding against
/// pre-macOS 26 accessory-app desyncs where `NSApp.appearance = nil` can resolve
/// to Dark Aqua even though macOS global appearance is Light.
@MainActor
enum AppAppearance {
    /// Reads macOS's global `AppleInterfaceStyle` domain directly (`"Dark"` when dark,
    /// absent/nil when light in both manual Light/Dark and Auto modes).
    static func systemPrefersDark() -> Bool {
        CFPreferencesSynchronize(kCFPreferencesAnyApplication,
                                 kCFPreferencesCurrentUser,
                                 kCFPreferencesAnyHost)
        let style = CFPreferencesCopyValue("AppleInterfaceStyle" as CFString,
                                           kCFPreferencesAnyApplication,
                                           kCFPreferencesCurrentUser,
                                           kCFPreferencesAnyHost) as? String
        return style?.caseInsensitiveCompare("Dark") == .orderedSame
    }

    static func explicitAppearance(dark: Bool) -> NSAppearance? {
        NSAppearance(named: dark ? .darkAqua : .aqua)
    }

    /// Computes the `NSApp.appearance` value for a preference.
    /// For `"system"`, keeps `nil` (native inheritance) whenever AppKit's inherited
    /// effective appearance agrees with macOS's global `AppleInterfaceStyle`, and falls
    /// back to an explicit matching appearance if they disagree.
    static func resolvedAppAppearance(
        for preference: String,
        nativeSystemIsDark: Bool,
        globalSystemIsDark: Bool
    ) -> NSAppearance? {
        switch preference {
        case "light":
            return explicitAppearance(dark: false)
        case "dark":
            return explicitAppearance(dark: true)
        default:
            if nativeSystemIsDark == globalSystemIsDark {
                return nil
            }
            return explicitAppearance(dark: globalSystemIsDark)
        }
    }

    /// Window-level override: explicit for forced light/dark, `nil` for `"system"` so windows
    /// always inherit `NSApp.appearance` (whether `nil` or a reconciled system fallback).
    static func windowAppearance(for preference: String) -> NSAppearance? {
        switch preference {
        case "light": explicitAppearance(dark: false)
        case "dark": explicitAppearance(dark: true)
        default: nil
        }
    }

    static func apply(_ preference: String) {
        switch preference {
        case "light":
            NSApp.appearance = explicitAppearance(dark: false)
        case "dark":
            NSApp.appearance = explicitAppearance(dark: true)
        default:
            // Reset to nil first so AppKit evaluates its own native system appearance.
            NSApp.appearance = nil
            let nativeIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let globalIsDark = systemPrefersDark()
            if let fallback = resolvedAppAppearance(for: preference,
                                                    nativeSystemIsDark: nativeIsDark,
                                                    globalSystemIsDark: globalIsDark) {
                NSApp.appearance = fallback
            }
        }
    }
}

/// Keeps `system` appearance reconciled across live Light/Dark switches, Auto schedule
/// transitions, sleep/wake, and accessibility contrast toggles in accessory mode.
@MainActor
final class AppAppearanceObserver {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var followUpTask: Task<Void, Never>?

    init(onChange: @escaping @MainActor () -> Void) {
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        let add: (NotificationCenter, Notification.Name, Bool) -> Void = { [weak self] center, name, needsFollowUp in
            guard let self else { return }
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    onChange()
                    guard needsFollowUp, let self else { return }
                    self.followUpTask?.cancel()
                    self.followUpTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        guard !Task.isCancelled else { return }
                        onChange()
                    }
                }
            }
            self.observers.append((center, token))
        }
        add(distributed, Notification.Name("AppleInterfaceThemeChangedNotification"), true)
        add(workspace, NSWorkspace.didWakeNotification, true)
        add(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, false)
    }

    func stop() {
        followUpTask?.cancel()
        followUpTask = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
    }
}
