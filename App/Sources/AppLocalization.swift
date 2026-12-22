import Foundation

/// Feature-scoped `.strings` tables under `App/Resources/<lang>.lproj/`.
/// Adding a new feature domain only requires adding a case here and creating
/// matching `<Table>.strings` files across the 8 bundled languages.
enum AppStringsTable: String, CaseIterable, Sendable {
    case localizable = "Localizable"
    case launcher = "Launcher"
    case clipboard = "Clipboard"
    case plugins = "Plugins"
    case systemActions = "SystemActions"
    case systemSettings = "SystemSettings"
    case windowManagement = "WindowManagement"
    case snippets = "Snippets"
    case notepad = "Notepad"
    case quickActions = "QuickActions"
    case commands = "Commands"
    #if DEBUG
    case onboarding = "Onboarding"
    #endif

    var tableName: String? {
        self == .localizable ? nil : rawValue
    }
}

/// Unified App-layer localization lookup helper supporting feature-scoped `.strings` tables.
enum L10n {
    nonisolated static func text(
        _ key: String,
        table: AppStringsTable = .localizable,
        bundle: Bundle = .main,
        comment: String = ""
    ) -> String {
        NSLocalizedString(key, tableName: table.tableName, bundle: bundle, value: key, comment: comment)
    }

    nonisolated static func format(
        _ key: String,
        table: AppStringsTable = .localizable,
        bundle: Bundle = .main,
        comment: String = "",
        _ args: CVarArg...
    ) -> String {
        String(format: text(key, table: table, bundle: bundle, comment: comment), arguments: args)
    }
}
