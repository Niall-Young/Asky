import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

/// Cross-extension instant search results rendered inside `ExtensionsHubView` when a search query is active.
struct ExtensionsHubSearchResultsView<ModuleRow: View, PluginIcon: View>: View {
    @Bindable var app: AppModel
    let trimmedQuery: String
    let installedPlugins: [InstalledPlugin]
    @FocusState.Binding var focusedSearchCommand: String?
    @FocusState.Binding var focusedClipboardCommand: String?
    @FocusState.Binding var focusedWindowAlias: WindowTilingCommandID?
    @FocusState.Binding var focusedSystemActionAlias: SystemActionID?
    @ViewBuilder let moduleRow: (SettingsExtensionID) -> ModuleRow
    @ViewBuilder let pluginIcon: (InstalledPlugin) -> PluginIcon

    private var matchingModules: [SettingsExtensionID] {
        SettingsExtensionRegistry.all.compactMap { descriptor in
            let matches = descriptor.title.localizedStandardContains(trimmedQuery)
                || descriptor.subtitle.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: descriptor.title)
                || PinyinMatcher.matches(trimmedQuery, in: descriptor.subtitle)
            return matches ? descriptor.id : nil
        }
    }

    private var matchingSearchCommands: [(String, String, String)] {
        AppModel.searchCommands.filter { item in
            let localized = L10n.text(item.1)
            return app.commandKeyword(item.0).localizedStandardContains(trimmedQuery)
                || item.0.localizedStandardContains(trimmedQuery)
                || localized.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: localized)
        }
    }

    private var matchingBuiltInCommands: [KeywordCommand] {
        KeywordCommand.builtIn.filter { cmd in
            let localized = L10n.text(cmd.name)
            return app.commandKeyword(cmd.keyword).localizedStandardContains(trimmedQuery)
                || cmd.keyword.localizedStandardContains(trimmedQuery)
                || localized.localizedStandardContains(trimmedQuery)
                || PinyinMatcher.matches(trimmedQuery, in: localized)
        }
    }

    private var matchingClipboardCommands: [(id: String, title: String, defaultKeyword: String)] {
        AppModel.clipboardSearchCommands.filter { item in
            let localized = L10n.text(item.title, table: .clipboard)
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
            let localized = L10n.text(cmd.titleKey, table: .windowManagement)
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
            let localized = L10n.text(action.titleKey, table: .systemActions)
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

    var body: some View {
        if !hasAnySearchMatches {
            Section {
                Text(L10n.text("未找到匹配的功能或指令"))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
        } else {
            if !matchingModules.isEmpty {
                Section(L10n.text("功能模块")) {
                    ForEach(matchingModules) { ext in
                        moduleRow(ext)
                    }
                }
            }

            if !matchingSearchCommands.isEmpty {
                Section(L10n.text("搜索指令")) {
                    ForEach(matchingSearchCommands, id: \.0) { item in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: L10n.text("触发指令"),
                                accessibilityLabel: L10n.text("触发指令"),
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
                                Toggle(L10n.text(item.1), isOn: Binding(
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
                                Text(L10n.text(item.1))
                            }
                        }
                    }
                }
            }

            if !matchingBuiltInCommands.isEmpty {
                Section(L10n.text("内置指令")) {
                    ForEach(matchingBuiltInCommands) { command in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: L10n.text("触发指令"),
                                accessibilityLabel: L10n.text("触发指令"),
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
                                Toggle(L10n.text(command.name), isOn: Binding(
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
                                Text(L10n.text(command.name))
                            }
                        }
                    }
                }
            }

            if !matchingClipboardCommands.isEmpty {
                Section(L10n.text("剪贴板指令")) {
                    ForEach(matchingClipboardCommands, id: \.id) { item in
                        LabeledContent {
                            SettingsKeywordField(
                                placeholder: L10n.text("触发指令"),
                                accessibilityLabel: L10n.text("触发指令"),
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
                                Toggle(L10n.text(item.title, table: .clipboard), isOn: Binding(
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
                                Text(L10n.text(item.title, table: .clipboard))
                            }
                        }
                    }
                }
            }

            if !matchingWindowRooms.isEmpty {
                Section(L10n.text("多窗口场景（Rooms）")) {
                    ForEach(matchingWindowRooms) { room in
                        SettingsNavigationRow(
                            room.name,
                            subtitle: L10n.format("%d 个窗口", room.items.count),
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
                Section(L10n.text("分屏指令与快捷键", table: .windowManagement)) {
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
                            ExtensionsHubIconPlate(asset: SettingsExtensionID.snippets.iconAsset)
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
                Section(L10n.text("插件")) {
                    ForEach(matchingPlugins) { plugin in
                        SettingsNavigationRow(plugin.manifest.name, subtitle: "v\(plugin.installedVersion)") {
                            app.settingsRouter.extensionPath.append(.module(.plugins))
                        } leading: {
                            pluginIcon(plugin)
                        }
                    }
                }
            }
        }
    }
}
