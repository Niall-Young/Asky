import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

/// Filter categories for the unified Extensions Hub.
enum ExtensionsHubFilter: String, CaseIterable, Identifiable {
    case all
    case builtIn
    case plugins

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: L10n.text("全部")
        case .builtIn: L10n.text("内置功能")
        case .plugins: L10n.text("插件")
        }
    }
}

struct ExtensionsHubIconPlate: View {
    let asset: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 16, height: 16)
            .foregroundStyle(ThemeColor.kIconSubtle)
            .frame(width: 30, height: 30)
            .background(
                SolidWindowPalette.settingsButtonBackground(scheme),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// Unified Extensions Hub (Raycast Extensions-inspired):
/// Consumes `SettingsExtensionRegistry` for catalog rows, inline toggles, status summaries,
/// and `SettingsSubpageStack` detail routing.
struct ExtensionsHubView: View {
    @Bindable var app: AppModel
    @State private var filter: ExtensionsHubFilter = .all
    @State private var query = ""
    @State private var installedPlugins: [InstalledPlugin] = []
    @State private var pluginIcons: [String: NSImage] = [:]
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedSearchCommand: String?
    @FocusState private var focusedClipboardCommand: String?
    @FocusState private var focusedWindowAlias: WindowTilingCommandID?
    @FocusState private var focusedSystemActionAlias: SystemActionID?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var filterIndex: Int? {
        isSearching ? nil : ExtensionsHubFilter.allCases.firstIndex(of: filter)
    }

    private var builtInExtensions: [SettingsExtensionID] {
        SettingsExtensionRegistry.builtIn.map(\.id)
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsSubpageStack(path: $router.extensionPath) {
            hubRootView
        } detail: { route in
            SettingsExtensionRegistry.detailView(for: route, app: app, onBack: popTop)
        }
        .task {
            await reloadInstalledPlugins()
        }
        .onChange(of: router.extensionPath) { _, newPath in
            if newPath.isEmpty {
                Task { await reloadInstalledPlugins() }
            }
        }
    }

    // MARK: - Hub Root

    private var hubRootView: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.extensions.title)
        } content: {
            SettingsForm(slideIndex: filterIndex) {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索功能、指令、别名或插件",
                    searchIdentifier: "extensions-search"
                ) {
                    SettingsSegmentedControl(
                        selection: $filter,
                        options: ExtensionsHubFilter.allCases.map { ($0, $0.title) },
                        identifier: "extensions-filter",
                        accessibilityLabel: SettingsTab.extensions.title
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
            } content: {
                if isSearching {
                    ExtensionsHubSearchResultsView(
                        app: app,
                        trimmedQuery: trimmedQuery,
                        installedPlugins: installedPlugins,
                        focusedSearchCommand: $focusedSearchCommand,
                        focusedClipboardCommand: $focusedClipboardCommand,
                        focusedWindowAlias: $focusedWindowAlias,
                        focusedSystemActionAlias: $focusedSystemActionAlias,
                        moduleRow: { ext in
                            if ext == .plugins {
                                SettingsNavigationRow(ext.title, subtitle: ext.subtitle) {
                                    app.settingsRouter.extensionPath.append(.module(.plugins))
                                } leading: {
                                    ExtensionsHubIconPlate(asset: ext.iconAsset)
                                }
                            } else {
                                extensionCatalogRow(ext)
                            }
                        },
                        pluginIcon: { plugin in
                            pluginHubIcon(plugin)
                        }
                    )
                } else {
                    browseCatalogSections
                }
            }
        }
    }

    // MARK: - Default Catalog Browse Mode

    @ViewBuilder
    private var browseCatalogSections: some View {
        if filter == .all || filter == .builtIn {
            Section(L10n.text("内置功能")) {
                ForEach(builtInExtensions) { ext in
                    extensionCatalogRow(ext)
                }
            }
        }
        if filter == .all || filter == .plugins {
            Section(L10n.text("插件")) {
                SettingsNavigationRow(
                    L10n.text("插件管理"),
                    subtitle: SettingsExtensionID.plugins.subtitle,
                    value: SettingsExtensionRegistry.descriptor(for: .plugins).hubSummary(
                        app: app,
                        installedPluginCount: installedPlugins.count
                    )
                ) {
                    app.settingsRouter.extensionPath.append(.module(.plugins))
                } leading: {
                    ExtensionsHubIconPlate(asset: SettingsExtensionID.plugins.iconAsset)
                }
                .accessibilityIdentifier("extension-row-plugins")

                ForEach(installedPlugins) { plugin in
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        pluginHubIcon(plugin)
                        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                            HStack(spacing: 6) {
                                Text(plugin.manifest.name)
                                    .font(.system(size: SettingsMetrics.rowTitleSize))
                                    .lineLimit(1)
                                if plugin.isOfficial {
                                    SettingsStatusBadge(title: L10n.text("官方"))
                                }
                            }
                            Text("v\(plugin.installedVersion)")
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                        }
                        Spacer(minLength: 12)
                        Toggle(L10n.text("启用"), isOn: Binding(
                            get: { plugin.enabled },
                            set: { value in
                                Task {
                                    await app.tools.plugins.setEnabled(plugin.id, value)
                                    installedPlugins = await app.tools.plugins.installed()
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.settingsSwitch(showsLabel: false))
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func extensionCatalogRow(_ ext: SettingsExtensionID) -> some View {
        let descriptor = SettingsExtensionRegistry.descriptor(for: ext)
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Button {
                app.settingsRouter.extensionPath.append(.module(ext))
            } label: {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    ExtensionsHubIconPlate(asset: descriptor.iconAsset)
                    SettingsRowLabel(title: descriptor.title, subtitle: descriptor.subtitle)
                    Spacer(minLength: 12)
                    Text(descriptor.hubSummary(app: app, installedPluginCount: installedPlugins.count))
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)

            if let toggleBinding = descriptor.hubToggleBinding(app: app) {
                Toggle(descriptor.title, isOn: toggleBinding)
                    .labelsHidden()
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                    .controlSize(.small)
                    .fixedSize()
            }

            Button {
                app.settingsRouter.extensionPath.append(.module(ext))
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(width: 20, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .accessibilityLabel(descriptor.title)
        }
        .accessibilityIdentifier("extension-row-\(ext.rawValue)")
    }

    private func reloadInstalledPlugins() async {
        let installed = await app.tools.plugins.installed()
        var loadedIcons: [String: NSImage] = [:]
        for plugin in installed {
            if let data = await app.tools.plugins.iconData(for: plugin.id), let image = NSImage(data: data), image.isValid {
                loadedIcons[plugin.repository] = image
            } else {
                loadedIcons[plugin.repository] = ToolService.pluginApplicationIcon(repository: plugin.repository)
            }
        }
        pluginIcons = loadedIcons
        installedPlugins = installed
    }

    private func pluginHubIcon(_ plugin: InstalledPlugin) -> some View {
        Group {
            if let image = pluginIcons[plugin.repository] {
                Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image("Plugin").renderingMode(.original).resizable().scaledToFit()
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    private func popTop() {
        guard !app.settingsRouter.extensionPath.isEmpty else { return }
        app.settingsRouter.extensionPath.removeLast()
    }
}
