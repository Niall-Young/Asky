import SwiftUI

/// Declarative registration contract owned by each Settings extension module.
/// Adding a new built-in extension requires implementing this descriptor in the module's own file
/// and registering one entry in `SettingsExtensionRegistry.all`, without editing centralized switches
/// in `SettingsTab`, `SettingsRouter`, `SettingsSearchIndex`, or `ExtensionsHubView`.
@MainActor
protocol SettingsExtensionDescriptor {
    var id: SettingsExtensionID { get }
    var titleKey: String { get }
    var subtitleKey: String { get }
    var localizationTable: AppStringsTable { get }
    var iconAsset: String { get }
    var isBuiltIn: Bool { get }

    func legacyTabID(router: SettingsRouter) -> String
    func hubSummary(app: AppModel, installedPluginCount: Int) -> String
    func hubToggleBinding(app: AppModel) -> Binding<Bool>?
    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem]
    func makeRootView(app: AppModel, onBack: @escaping () -> Void) -> AnyView
    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView?
    func subpageTitle(for route: SettingsExtensionRoute) -> String?
}

extension SettingsExtensionDescriptor {
    var localizationTable: AppStringsTable { .localizable }
    var isBuiltIn: Bool { true }

    var title: String {
        L10n.text(titleKey, table: localizationTable)
    }

    var subtitle: String {
        L10n.text(subtitleKey, table: localizationTable)
    }

    func legacyTabID(router: SettingsRouter) -> String {
        id.rawValue
    }

    func hubToggleBinding(app: AppModel) -> Binding<Bool>? {
        nil
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        []
    }

    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView? {
        nil
    }

    func subpageTitle(for route: SettingsExtensionRoute) -> String? {
        nil
    }

    func moduleBreadcrumb(hubBreadcrumb: String) -> String {
        "\(hubBreadcrumb) › \(title)"
    }
}

/// Central registry of all Settings extension descriptors.
@MainActor
enum SettingsExtensionRegistry {
    static let all: [any SettingsExtensionDescriptor] = [
        SearchExtensionDescriptor(),
        ClipboardExtensionDescriptor(),
        SnippetsExtensionDescriptor(),
        WindowManagementExtensionDescriptor(),
        SystemActionsExtensionDescriptor(),
        QuickActionsExtensionDescriptor(),
        CommandsAndAliasesExtensionDescriptor(),
        TerminalExtensionDescriptor(),
        PluginExtensionDescriptor(),
    ]

    private static let byID: [SettingsExtensionID: any SettingsExtensionDescriptor] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static var builtIn: [any SettingsExtensionDescriptor] {
        all.filter(\.isBuiltIn)
    }

    static func descriptor(for id: SettingsExtensionID) -> any SettingsExtensionDescriptor {
        guard let descriptor = byID[id] else {
            preconditionFailure("Missing SettingsExtensionDescriptor for \(id.rawValue)")
        }
        return descriptor
    }

    static func detailView(
        for route: SettingsExtensionRoute,
        app: AppModel,
        onBack: @escaping () -> Void
    ) -> AnyView {
        if case .module(let id) = route {
            return descriptor(for: id).makeRootView(app: app, onBack: onBack)
        }
        for item in all {
            if let view = item.makeSubpageView(for: route, app: app, onBack: onBack) {
                return view
            }
        }
        return AnyView(EmptyView())
    }

    static func routeTitle(for route: SettingsExtensionRoute) -> String? {
        if case .module(let id) = route {
            return descriptor(for: id).title
        }
        for item in all {
            if let title = item.subpageTitle(for: route) {
                return title
            }
        }
        return nil
    }

    static func legacyTabID(for route: SettingsExtensionRoute?, router: SettingsRouter) -> String {
        if case .module(let id) = route {
            return descriptor(for: id).legacyTabID(router: router)
        }
        return SettingsTab.extensions.rawValue
    }

    static func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        var items: [SettingsSearchItem] = []
        for descriptor in all {
            items.append(SettingsSearchItem(
                id: "ext-\(descriptor.id.rawValue)",
                title: descriptor.title,
                breadcrumb: hubBreadcrumb,
                iconAsset: descriptor.iconAsset,
                keywords: [descriptor.titleKey, descriptor.subtitle, descriptor.id.rawValue],
                destination: .extensionModule(descriptor.id)
            ))
            items += descriptor.searchItems(app: app, hubBreadcrumb: hubBreadcrumb)
        }
        return items
    }
}
