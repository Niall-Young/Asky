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
        case .all: NSLocalizedString("全部", comment: "")
        case .builtIn: NSLocalizedString("内置功能", comment: "")
        case .plugins: NSLocalizedString("插件", comment: "")
        }
    }
}

/// Unified Extensions Hub (Raycast Extensions-inspired):
/// Centralizes Search & Navigation, Clipboard, Window Management, Commands & Aliases, Terminal, and Plugins
/// with instant cross-extension command search and smooth `SettingsSubpageStack` drill-down.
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
    @Environment(\.colorScheme) private var scheme

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var filterIndex: Int? {
        isSearching ? nil : ExtensionsHubFilter.allCases.firstIndex(of: filter)
    }

    private var builtInExtensions: [SettingsExtensionID] {
        SettingsExtensionID.allCases.filter(\.isBuiltIn)
    }

    var body: some View {
        @Bindable var router = app.settingsRouter
        SettingsSubpageStack(path: $router.extensionPath) {
            hubRootView
        } detail: { route in
            detailView(for: route)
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
                    crossExtensionSearchResults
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
            Section(NSLocalizedString("内置功能", comment: "")) {
                ForEach(builtInExtensions) { ext in
                    extensionCatalogRow(ext)
                }
            }
        }
        if filter == .all || filter == .plugins {
            Section(NSLocalizedString("插件", comment: "")) {
                SettingsNavigationRow(
                    NSLocalizedString("插件管理", comment: ""),
                    subtitle: SettingsExtensionID.plugins.subtitle,
                    value: String(format: NSLocalizedString("已安装 %d 个", comment: ""), installedPlugins.count)
                ) {
                    app.settingsRouter.extensionPath.append(.module(.plugins))
                } leading: {
                    extensionIconPlate(asset: SettingsExtensionID.plugins.iconAsset)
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
                                    SettingsStatusBadge(title: NSLocalizedString("官方", comment: ""))
                                }
                            }
                            Text("v\(plugin.installedVersion)")
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                        }
                        Spacer(minLength: 12)
                        Toggle(NSLocalizedString("启用", comment: ""), isOn: Binding(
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
        HStack(spacing: SettingsMetrics.rowSpacing) {
            Button {
                app.settingsRouter.extensionPath.append(.module(ext))
            } label: {
                HStack(spacing: SettingsMetrics.rowSpacing) {
                    extensionIconPlate(asset: ext.iconAsset)
                    SettingsRowLabel(title: ext.title, subtitle: ext.subtitle)
                    Spacer(minLength: 12)
                    Text(extensionSummary(ext))
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)

            if ext == .clipboard {
                Toggle(ext.title, isOn: $app.settings.clipboardEnabled)
                    .labelsHidden()
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                    .controlSize(.small)
                    .fixedSize()
            } else if ext == .windows {
                Toggle(ext.title, isOn: $app.preferences.windowManagementEnabled)
                    .labelsHidden()
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                    .controlSize(.small)
                    .fixedSize()
            } else if ext == .systemActions {
                Toggle(ext.title, isOn: $app.preferences.systemActionsEnabled)
                    .labelsHidden()
                    .toggleStyle(.settingsSwitch(showsLabel: false))
                    .controlSize(.small)
                    .fixedSize()
            } else if ext == .quickActions {
                Toggle(ext.title, isOn: $app.preferences.quickActionsEnabled)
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
            .accessibilityLabel(ext.title)
        }
        .accessibilityIdentifier("extension-row-\(ext.rawValue)")
    }

    private func extensionIconPlate(asset: String) -> some View {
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

    private func extensionSummary(_ ext: SettingsExtensionID) -> String {
        switch ext {
        case .search:
            return String(format: NSLocalizedString("%d 个文件夹", comment: ""), app.settings.fileScopes.count)
        case .clipboard:
            return app.settings.clipboardEnabled
                ? NSLocalizedString("已启用", comment: "")
                : NSLocalizedString("已停用", comment: "")
        case .snippets:
            return String(format: NSLocalizedString("%d 个片段", comment: ""), app.snippets.count)
        case .windows:
            if !app.preferences.windowManagementEnabled {
                return NSLocalizedString("已停用", comment: "")
            }
            let roomCount = app.preferences.windowRooms.count
            let hotKeyCount = app.preferences.windowCommandHotKeys.count
            if roomCount > 0 {
                return String(format: NSLocalizedString("%d 个场景 · %d 项快捷键", comment: ""), roomCount, hotKeyCount)
            }
            return String(format: NSLocalizedString("已设 %d 项快捷键", comment: ""), hotKeyCount)
        case .systemActions:
            if !app.preferences.systemActionsEnabled {
                return NSLocalizedString("已停用", comment: "")
            }
            let enabledCount = SystemActionCatalog.all.count - app.preferences.disabledSystemActionIDs.count
            return String(format: NSLocalizedString("已启用 %d 项", comment: ""), enabledCount)
        case .quickActions:
            if !app.preferences.quickActionsEnabled {
                return NSLocalizedString("已停用", comment: "")
            }
            let totalCount = app.preferences.resolvedQuickActions.count
            return String(format: NSLocalizedString("已启用 %d 项", comment: ""), totalCount)
        case .commands:
            let totalCommands = AppModel.searchCommands.count + KeywordCommand.builtIn.count
            let totalAliases = app.preferences.aliases.count
            return String(format: NSLocalizedString("%d 项指令 · %d 个别名", comment: ""), totalCommands, totalAliases)
        case .terminal:
            return app.settings.terminalCommandKeyword
        case .plugins:
            return String(format: NSLocalizedString("已安装 %d 个", comment: ""), installedPlugins.count)
        }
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

    // MARK: - Cross-Extension Instant Search

    private var matchingModules: [SettingsExtensionID] {
        SettingsExtensionID.allCases.filter { ext in
            ext.title.localizedStandardContains(trimmedQuery)
                || ext.subtitle.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: ext.title)
                || PinyinMatcher.matches(trimmedQuery, in: ext.subtitle)
        }
    }

    private var matchingSearchCommands: [(String, String, String)] {
        AppModel.searchCommands.filter { item in
            let localized = NSLocalizedString(item.1, comment: "")
            return app.commandKeyword(item.0).localizedStandardContains(trimmedQuery)
                || item.0.localizedStandardContains(trimmedQuery)
                || localized.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: localized)
        }
    }

    private var matchingBuiltInCommands: [KeywordCommand] {
        KeywordCommand.builtIn.filter { cmd in
            let localized = NSLocalizedString(cmd.name, comment: "")
            return app.commandKeyword(cmd.keyword).localizedStandardContains(trimmedQuery)
                || cmd.keyword.localizedStandardContains(trimmedQuery)
                || localized.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: localized)
        }
    }

    private var matchingClipboardCommands: [(id: String, title: String, defaultKeyword: String)] {
        AppModel.clipboardSearchCommands.filter { item in
            let localized = NSLocalizedString(item.title, tableName: "Clipboard", comment: "")
            return app.clipboardCommandKeyword(item.id).localizedStandardContains(trimmedQuery)
                || item.id.localizedStandardContains(trimmedQuery)
                || localized.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: localized)
        }
    }

    private var matchingWindowRooms: [WindowRoom] {
        WindowRoomMatcher.match(query: trimmedQuery, in: app.preferences.windowRooms).map(\.room)
    }

    private var matchingWindowCommands: [WindowTilingCommand] {
        WindowTilingCatalog.all.filter { cmd in
            let localized = NSLocalizedString(cmd.titleKey, comment: "")
            let alias = app.preferences.windowCommandAlias(cmd.id)
            return localized.localizedStandardContains(trimmedQuery)
                || cmd.englishTitle.localizedStandardContains(trimmedQuery)
                || alias.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: localized)
        }
    }

    private var matchingSnippets: [Snippet] {
        SnippetSearch.search(trimmedQuery, in: app.snippets, includeDisabled: true).map(\.snippet)
    }

    private var matchingSystemActions: [SystemAction] {
        SystemActionCatalog.all.filter { action in
            let localized = NSLocalizedString(action.titleKey, comment: "")
            let alias = app.preferences.systemActionAlias(action.id)
            return localized.localizedStandardContains(trimmedQuery)
                || action.titleKey.localizedStandardContains(trimmedQuery)
                || action.englishTitle.localizedStandardContains(trimmedQuery)
                || alias.localizedStandardContains(trimmedQuery)
                || action.defaultSearchAliases.contains(where: { $0.localizedStandardContains(trimmedQuery) })
                || PinyinMatcher.matches(trimmedQuery, in: localized)
                || PinyinMatcher.matches(trimmedQuery, in: action.titleKey)
        }
    }

    private var matchingPlugins: [InstalledPlugin] {
        installedPlugins.filter { PluginSettingsCategory.matches($0, query: trimmedQuery) }
    }

    private var hasAnySearchMatches: Bool {
        !matchingModules.isEmpty
            || !matchingSearchCommands.isEmpty
            || !matchingBuiltInCommands.isEmpty
            || !matchingClipboardCommands.isEmpty
            || !matchingWindowRooms.isEmpty
            || !matchingWindowCommands.isEmpty
            || !matchingSnippets.isEmpty
            || !matchingSystemActions.isEmpty
            || !matchingPlugins.isEmpty
    }

    @ViewBuilder
    private var crossExtensionSearchResults: some View {
        if !hasAnySearchMatches {
            Section {
                Text(NSLocalizedString("未找到匹配的功能或指令", comment: ""))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
        } else {
            if !matchingModules.isEmpty {
                Section(NSLocalizedString("功能模块", comment: "")) {
                    ForEach(matchingModules) { ext in
                        if ext == .plugins {
                            SettingsNavigationRow(ext.title, subtitle: ext.subtitle) {
                                app.settingsRouter.extensionPath.append(.module(.plugins))
                            } leading: {
                                extensionIconPlate(asset: ext.iconAsset)
                            }
                        } else {
                            extensionCatalogRow(ext)
                        }
                    }
                }
            }

            if !matchingSearchCommands.isEmpty {
                Section(NSLocalizedString("搜索指令", comment: "")) {
                    ForEach(matchingSearchCommands, id: \.0) { item in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: NSLocalizedString("触发指令", comment: ""),
                                accessibilityLabel: NSLocalizedString("触发指令", comment: ""),
                                identifier: "hub-search-cmd-\(item.0)",
                                initialValue: app.commandKeyword(item.0),
                                width: SettingsMetrics.keywordInputWidth,
                                focus: $focusedSearchCommand,
                                focusValue: item.0,
                                onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: item.0) },
                                onReset: { app.commandCoordinator.resetLauncherKeyword(for: item.0) }
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Toggle(NSLocalizedString(item.1, comment: ""), isOn: Binding(
                                    get: { app.isSearchCommandEnabled(item.0) },
                                    set: { enabled in
                                        if enabled { app.preferences.disabledSearchCommands.remove(item.0) }
                                        else { app.preferences.disabledSearchCommands.insert(item.0) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                LauncherFunctionIcon(kind: .searchCommand(item.0))
                                    .accessibilityHidden(true)
                                Text(NSLocalizedString(item.1, comment: ""))
                            }
                        }
                    }
                }
            }

            if !matchingBuiltInCommands.isEmpty {
                Section(NSLocalizedString("内置指令", comment: "")) {
                    ForEach(matchingBuiltInCommands) { command in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: NSLocalizedString("触发指令", comment: ""),
                                accessibilityLabel: NSLocalizedString("触发指令", comment: ""),
                                identifier: "hub-builtin-cmd-\(command.keyword)",
                                initialValue: app.commandKeyword(command.keyword),
                                width: SettingsMetrics.keywordInputWidth,
                                focus: $focusedSearchCommand,
                                focusValue: command.keyword,
                                onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: command.keyword) },
                                onReset: { app.commandCoordinator.resetLauncherKeyword(for: command.keyword) }
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Toggle(NSLocalizedString(command.name, comment: ""), isOn: Binding(
                                    get: { !app.preferences.disabledBuiltInCommands.contains(command.keyword) },
                                    set: { enabled in
                                        if enabled { app.preferences.disabledBuiltInCommands.remove(command.keyword) }
                                        else { app.preferences.disabledBuiltInCommands.insert(command.keyword) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                CommandIcon(keyword: command.keyword)
                                    .accessibilityHidden(true)
                                Text(NSLocalizedString(command.name, comment: ""))
                            }
                        }
                    }
                }
            }

            if !matchingClipboardCommands.isEmpty {
                Section(NSLocalizedString("剪贴板指令", comment: "")) {
                    ForEach(matchingClipboardCommands, id: \.id) { item in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: NSLocalizedString("触发指令", comment: ""),
                                accessibilityLabel: NSLocalizedString("触发指令", comment: ""),
                                identifier: "hub-clipboard-cmd-\(item.id)",
                                initialValue: app.clipboardCommandKeyword(item.id),
                                width: SettingsMetrics.keywordInputWidth,
                                focus: $focusedClipboardCommand,
                                focusValue: item.id,
                                onCommit: { app.commandCoordinator.saveClipboardKeyword($0, for: item.id) },
                                onReset: { app.commandCoordinator.resetClipboardKeyword(for: item.id) }
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Toggle(NSLocalizedString(item.title, tableName: "Clipboard", comment: ""), isOn: Binding(
                                    get: { app.isClipboardCommandEnabled(item.id) },
                                    set: { enabled in
                                        if enabled { app.preferences.disabledClipboardCommands.remove(item.id) }
                                        else { app.preferences.disabledClipboardCommands.insert(item.id) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                LauncherFunctionIcon(kind: .clipboardCommand(item.id))
                                    .accessibilityHidden(true)
                                Text(NSLocalizedString(item.title, tableName: "Clipboard", comment: ""))
                            }
                        }
                    }
                }
            }

            if !matchingWindowRooms.isEmpty {
                Section(NSLocalizedString("多窗口场景（Rooms）", comment: "")) {
                    ForEach(matchingWindowRooms) { room in
                        SettingsNavigationRow(
                            room.name,
                            subtitle: String(format: NSLocalizedString("%d 个窗口", comment: ""), room.items.count),
                            value: room.hotKey?.label ?? ""
                        ) {
                            app.settingsRouter.navigate(
                                to: .extensionModule(.windows, highlightID: "window-room-\(room.id.uuidString)")
                            )
                        } leading: {
                            LauncherFunctionIcon(kind: .windowTiling(room.iconSymbol))
                                .accessibilityHidden(true)
                        }
                    }
                }
            }

            if !matchingWindowCommands.isEmpty {
                Section(NSLocalizedString("分屏指令与快捷键", comment: "")) {
                    ForEach(matchingWindowCommands) { command in
                        WindowCommandSettingsRow(
                            app: app,
                            command: command,
                            featureEnabled: app.preferences.windowManagementEnabled,
                            showsInLauncher: app.preferences.windowManagementShowInLauncher,
                            aliasFocus: $focusedWindowAlias
                        )
                    }
                }
            }

            if !matchingSnippets.isEmpty {
                Section(SettingsExtensionID.snippets.title) {
                    ForEach(matchingSnippets) { snippet in
                        SettingsNavigationRow(
                            snippet.name,
                            subtitle: snippet.previewLine,
                            value: snippet.hasKeyword ? snippet.normalizedKeyword : ""
                        ) {
                            app.settingsRouter.navigate(to: .extensionModule(.snippets, highlightID: "snippet-\(snippet.id)"))
                        } leading: {
                            extensionIconPlate(asset: SettingsExtensionID.snippets.iconAsset)
                        }
                    }
                }
            }

            if !matchingSystemActions.isEmpty {
                Section(SettingsExtensionID.systemActions.title) {
                    ForEach(matchingSystemActions) { action in
                        SystemActionSettingsRow(
                            app: app,
                            action: action,
                            featureEnabled: app.preferences.systemActionsEnabled,
                            aliasFocus: $focusedSystemActionAlias
                        )
                    }
                }
            }

            if !matchingPlugins.isEmpty {
                Section(NSLocalizedString("插件", comment: "")) {
                    ForEach(matchingPlugins) { plugin in
                        SettingsNavigationRow(plugin.manifest.name, subtitle: "v\(plugin.installedVersion)") {
                            app.settingsRouter.extensionPath.append(.module(.plugins))
                        } leading: {
                            pluginHubIcon(plugin)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Subpage Router

    private func popTop() {
        guard !app.settingsRouter.extensionPath.isEmpty else { return }
        app.settingsRouter.extensionPath.removeLast()
    }

    @ViewBuilder
    private func detailView(for route: SettingsExtensionRoute) -> some View {
        switch route {
        case .module(.search):
            SearchExtensionSettingsView(app: app, onBack: popTop)
        case .searchIncludedFolders:
            SettingsEditableListSubpage(
                title: NSLocalizedString("包含的文件夹", comment: ""),
                emptyText: NSLocalizedString("尚未添加搜索目录", comment: ""),
                systemImage: "folder",
                items: $app.settings.fileScopes,
                onBack: popTop
            ) {
                await ToolService.chooseLauncherSearchFolder()?.path
            }
        case .searchExcludedDirectories:
            SettingsEditableListSubpage(
                title: NSLocalizedString("排除的目录名", comment: ""),
                emptyText: NSLocalizedString("暂无排除项", comment: ""),
                systemImage: nil,
                items: $app.settings.excludedDirectories,
                onBack: popTop
            ) {
                await ToolService.chooseSettingsExclusion(.directory)
            }
        case .module(.clipboard):
            ClipboardExtensionSettingsView(app: app, onBack: popTop)
        case .module(.snippets):
            SnippetsExtensionSettingsView(app: app, onBack: popTop)
        case .clipboardExcludedApps:
            SettingsEditableListSubpage(
                title: NSLocalizedString("排除的应用 Bundle ID", comment: ""),
                emptyText: NSLocalizedString("暂无排除项", comment: ""),
                systemImage: nil,
                items: $app.settings.clipboardExcludedApps,
                onBack: popTop
            ) {
                await ToolService.chooseSettingsExclusion(.application)
            }
        case .module(.windows):
            WindowManagementSettingsView(app: app, onBack: popTop)
        case .windowTilingCommands:
            WindowTilingCommandsSubpage(app: app, onBack: popTop)
        case .module(.systemActions):
            SystemActionsSettingsView(app: app, onBack: popTop)
        case .module(.quickActions):
            QuickActionsSettingsView(app: app, onBack: popTop)
        case .module(.commands):
            CommandsAndAliasesSettingsView(app: app, onBack: popTop)
        case .module(.terminal):
            TerminalExtensionSettingsView(app: app, onBack: popTop)
        case .module(.plugins):
            PluginExtensionSettingsView(app: app, onBack: popTop)
        }
    }
}
