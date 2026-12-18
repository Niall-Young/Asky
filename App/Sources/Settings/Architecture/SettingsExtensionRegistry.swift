import SwiftUI
import ToolService

extension SearchBrowser {
    static var keywords: [String] { allCases.map(\.name) + ["egolite"] }
}

extension SystemPlugin {
    var module: SettingsExtensionID {
        switch self {
        case .colorPicker: .colorPicker
        case .chrome: .chrome
        case .snippets: .snippets
        case .windows: .windows
        case .systemActions: .systemActions
        }
    }
}

extension SettingsExtensionID {
    var systemPlugin: SystemPlugin? { SystemPlugin.allCases.first { $0.module == self } }
}

extension AppModel {
    func pluginBinding(_ plugin: SystemPlugin) -> Binding<Bool> {
        Binding(get: { self.systemPlugins.active(plugin) }, set: { value in
            Task { await self.tools.plugins.setEnabled(plugin.id, value) }
        })
    }
}

/// Declarative registration contract owned by each Settings extension module.
@MainActor
protocol SettingsExtensionDescriptor {
    var id: SettingsExtensionID { get }
    var titleKey: String { get }
    var subtitleKey: String { get }
    var localizationTable: AppStringsTable { get }
    var iconAsset: String { get }
    var isBuiltIn: Bool { get }

    func legacyTabID(router: SettingsRouter) -> String
    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem]
    func makeSubpageView(for route: SettingsExtensionRoute, app: AppModel, onBack: @escaping () -> Void) -> AnyView?
    func subpageTitle(for route: SettingsExtensionRoute) -> String?
}

extension SettingsExtensionDescriptor {
    var localizationTable: AppStringsTable { .localizable }
    var isBuiltIn: Bool { id.systemPlugin == nil }

    var title: String {
        L10n.text(titleKey, table: localizationTable)
    }

    var subtitle: String {
        L10n.text(subtitleKey, table: localizationTable)
    }

    func legacyTabID(router: SettingsRouter) -> String {
        id.rawValue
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
        title
    }
}

/// Central registry of all Settings extension descriptors.
@MainActor
enum SettingsExtensionRegistry {
    static let all: [any SettingsExtensionDescriptor] = [
        SearchExtensionDescriptor(),
        ClipboardExtensionDescriptor(),
        SnippetsExtensionDescriptor(),
        CommandPluginDescriptor(id: .colorPicker, titleKey: "屏幕取色", subtitleKey: "拾取屏幕颜色并复制色值"),
        CommandPluginDescriptor(id: .chrome, titleKey: SettingsTab.chrome.title, subtitleKey: "搜索浏览器书签和已打开的标签页"),
        WindowManagementExtensionDescriptor(),
        SystemActionsExtensionDescriptor(),
        SystemSettingsExtensionDescriptor(),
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
        return SettingsPage.plugins.rawValue
    }

    static func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        var items: [SettingsSearchItem] = []
        for descriptor in all {
            let installed = descriptor.id.systemPlugin.map(app.systemPlugins.installed) ?? true
            let group = SettingsSidebarGroup.allCases.first { $0.tabs.contains(descriptor.id.sidebarTab) }
            items.append(SettingsSearchItem(
                id: "ext-\(descriptor.id.rawValue)",
                title: descriptor.title,
                breadcrumb: installed ? (group?.title ?? hubBreadcrumb) : hubBreadcrumb,
                iconAsset: descriptor.iconAsset,
                keywords: [descriptor.titleKey, descriptor.subtitleKey, descriptor.subtitle, descriptor.id.rawValue]
                    + (descriptor.id == .chrome ? SearchBrowser.keywords : []),
                destination: .extensionModule(descriptor.id)
            ))
            guard installed else { continue }
            items += descriptor.searchItems(app: app, hubBreadcrumb: hubBreadcrumb)
        }
        return items
    }
}
