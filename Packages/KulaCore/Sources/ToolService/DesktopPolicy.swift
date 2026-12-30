import Contracts
import Foundation

/// Names of the desktop domain tools. Kept in `ToolService` so policy never imports `Adapters`.
public enum DesktopToolNames {
    public static let system = "asky_system"
    public static let capture = "asky_capture"
    public static let preferences = "asky_preferences"

    public static let files = "asky_files"
    public static let apps = "asky_apps"
    public static let windows = "asky_windows"

    public static let browser = "asky_browser"
    public static let records = "asky_records"
    public static let commands = "asky_commands"
    public static let terminal = "asky_terminal"
    public static let contacts = "asky_contacts"
    public static let operations: Set<String> = [browser, records, commands, terminal, contacts]

    /// Legacy fine-grained tools a domain tool supersedes for the in-app Agent.
    /// They stay callable and stay visible to Launcher / external MCP callers.
    public static let supersededByDomainTool: [String: String] = [
        "chrome_list_tabs": browser, "chrome_activate_tab": browser,
        "chrome_search_bookmarks": browser, "chrome_open_url": browser,
        "contacts_search": contacts,
        "window_list": windows,
        "window_tile": windows,
        "window_capture_room": windows,
        "window_restore_room": windows,
        "system_actions_list": system,
        "system_actions_toggle": system,
        "system_actions_confirm_run": system,
    ]

    /// Tools that only Asky's own Agent may call at all.
    public static let agentOnly: Set<String> = operations.union([system, preferences, files, apps, windows, capture])
}

/// Frozen snapshot of the user's real System Actions preferences.
///
/// The AI path must build its plan from this snapshot, exactly like the Launcher does.
/// Arguments may only narrow what the user already allows; they can never widen it.
public struct SystemActionPreferencesSnapshot: Equatable, Sendable {
    public var volumeStep: Int
    public var excludedBundleIdentifiers: Set<String>
    public var ejectScope: SystemActionEjectScope

    public init(
        volumeStep: Int = 10,
        excludedBundleIdentifiers: Set<String> = [],
        ejectScope: SystemActionEjectScope = .allRemovable
    ) {
        self.volumeStep = min(max(volumeStep, 1), 50)
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.ejectScope = ejectScope
    }

    /// Builds execution options from the user's snapshot. Every caller-supplied value can only
    /// shrink the blast radius: a smaller step, extra excluded apps, a narrower eject scope.
    public func executionOptions(
        volumePercent: Int? = nil,
        requestedStep: Int? = nil,
        requestedExcludedBundleIdentifiers: Set<String>? = nil,
        requestedEjectScope: SystemActionEjectScope? = nil
    ) -> SystemActionExecutionOptions {
        let step = min(max(requestedStep ?? volumeStep, 1), volumeStep)
        var excluded = excludedBundleIdentifiers
        if let requestedExcludedBundleIdentifiers { excluded.formUnion(requestedExcludedBundleIdentifiers) }
        // `diskImagesOnly` is the narrow scope; a request may never widen the user's choice.
        let scope: SystemActionEjectScope
        switch (ejectScope, requestedEjectScope) {
        case (.diskImagesOnly, _): scope = .diskImagesOnly
        case (.allRemovable, .diskImagesOnly): scope = .diskImagesOnly
        case (.allRemovable, _): scope = .allRemovable
        }
        return SystemActionExecutionOptions(
            volumePercent: volumePercent,
            volumeStep: step,
            excludedBundleIdentifiers: excluded,
            ejectScope: scope
        )
    }
}

/// Risk classification for resolved desktop actions.
public enum DesktopActionPolicy {
    public static func requiresFreshApproval(tool: String, action: String, batch: Bool) -> Bool {
        switch tool {
        case DesktopToolNames.apps: ["quit", "forceQuit", "restart"].contains(action) || (action == "hide" && batch)
        case DesktopToolNames.windows: action == "close"
        default: false
        }
    }

    /// Actions whose real effect is destructive, session-ending or privacy-visible.
    /// These always need a one-by-one ConfirmationCenter approval, whatever route reached them
    /// (domain tool, legacy tool, `asky_open(url)`, or a feature enablement that chains into them).
    public static let highImpactSystemActions: Set<SystemActionID> = [
        .lockScreen, .displaySleep, .sleep,
        .emptyTrash, .clearDownloads, .cleanXcodeCache, .ejectDisks,
        .quitOtherApps, .quitAllApps, .restartFrontmostApp, .hideOtherApps,
        .cleanScreen, .cleanKeyboard, .dismissNotifications,
        .restart, .shutDown, .logOut,
    ]

    public static func requiresFreshApproval(_ id: SystemActionID) -> Bool {
        highImpactSystemActions.contains(id)
    }

    public static func requiresFreshApproval(actionID raw: String) -> Bool {
        guard let id = SystemActionID(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            return false
        }
        return requiresFreshApproval(id)
    }

    /// Resolves a free-form action reference (id, localized title or English title) to a catalog entry.
    public static func resolveAction(_ raw: String) -> SystemAction? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let action = SystemActionCatalog.action(rawValue: trimmed.lowercased()) { return action }
        return SystemActionCatalog.all.first {
            CoreLocalization.text($0.titleKey).caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.englishTitle.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    /// Maps a system action whose execution failed with `.permissionDenied` to the macOS permission it requires.
    public static func permission(for id: SystemActionID) -> DesktopPermission {
        switch id {
        case .toggleBluetooth, .bluetoothHeadphones:
            return .bluetooth
        case .dismissNotifications, .cleanKeyboard:
            return .accessibility
        case .clearDownloads, .cleanXcodeCache:
            return .fullDiskAccess
        default:
            return .automation
        }
    }
}
