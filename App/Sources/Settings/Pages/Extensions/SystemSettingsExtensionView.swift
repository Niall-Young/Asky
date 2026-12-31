import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Built-in macOS System Settings panes with configurable aliases, global hotkeys, and Launcher visibility.
struct SystemSettingsExtensionView: View {
    @Bindable var app: AppModel
    @State private var query = ""

    private var enabled: Bool { app.preferences.systemSettingsEnabled }

    private static let groups = SystemSettingCatalog.grouped()

    private var filteredGroups: [(group: SystemSettingGroup, panes: [SystemSettingPane])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return Self.groups }
        return Self.groups.compactMap { section in
            if L10n.text(section.group.titleKey, table: .systemSettings).localizedStandardContains(term) { return section }
            let matches = section.panes.filter { pane in
                let localized = L10n.text(pane.titleKey, table: .systemSettings)
                let alias = app.preferences.systemSettingAlias(pane.id)
                let shortcut = app.preferences.systemSettingHotKey(pane.id)?.label ?? ""
                return pane.titleKey.localizedStandardContains(term)
                    || localized.localizedStandardContains(term)
                    || pane.englishTitle.localizedStandardContains(term)
                    || alias.localizedStandardContains(term)
                    || shortcut.localizedStandardContains(term)
                    || pane.defaultSearchAliases.contains(where: { $0.localizedStandardContains(term) })
                    || PinyinMatcher.matches(term, in: pane.titleKey)
                    || PinyinMatcher.matches(term, in: localized)
            }
            return matches.isEmpty ? nil : (section.group, matches)
        }
    }

    var body: some View {
        let groups = filteredGroups
        let search = SettingsCommandSearch(query)
        let command = search.matchesCommand("systemSettings", app: app)
        let chords = app.preferences.systemSettingHotKeys.values.map(\.label)
            + [CommandShortcut.launcher(app, commandID: "systemSettings").label]
        LauncherCatalogPage(tab: .systemSettings, router: app.settingsRouter,
            search: .init(query: $query, prompt: L10n.text("搜索系统设置项或别名", table: .systemSettings),
                          identifier: "system-setting-search"), chords: chords) {
            DSFormCardBlock {
                let title = L10n.text("启用系统设置", table: .systemSettings)
                DSCell(title: title) {
                    DSSwitch(title: title, isOn: $app.preferences.systemSettingsEnabled)
                        .accessibilityIdentifier("system-settings-enabled")
                }
            }
            if command { LauncherCatalogCommands(app: app, ids: ["systemSettings"]) }
            if groups.isEmpty && !command {
                LauncherCatalogEmpty(message: L10n.text("未找到匹配的系统设置项", table: .systemSettings))
            }
            ForEach(groups, id: \.group) { section in
                DSCommandTableBlock.Module(title: L10n.text(section.group.titleKey, table: .systemSettings)) {
                    ForEach(section.panes) { pane in
                        SystemSettingCommandRow(app: app, pane: pane)
                            .commandLinkMenu(app, .systemSetting, pane.id.rawValue)
                            .settingsHighlightTarget("sys-setting-" + pane.id.rawValue, router: app.settingsRouter)
                            .id("sys-setting-" + pane.id.rawValue)
                    }
                }.disabled(!enabled)
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
    }

}

struct SystemSettingCommandRow: View {
    let app: AppModel
    let pane: SystemSettingPane

    var body: some View {
        let id = pane.id.rawValue
        let visible = Binding(get: { app.preferences.isSystemSettingEnabled(pane.id) }, set: { value in
            if value { app.preferences.disabledSystemSettings.remove(id) }
            else { app.preferences.disabledSystemSettings.insert(id) }
        })
        let shortcut = LauncherCatalogShortcut(label: app.preferences.systemSettingHotKey(pane.id)?.label ?? "",
            identifier: "system-setting-hotkey-" + id, error: app.systemSettingHotKeyErrors[pane.id],
            clear: { app.shortcutCoordinator.clearSystemSettingHotKey(pane.id) },
            apply: { app.shortcutCoordinator.applySystemSettingHotKey(pane.id, code: $0, modifiers: $1, label: $2) })
        return LauncherCatalogRow(app: app, title: L10n.text(pane.titleKey, table: .systemSettings),
            icon: .systemSetting(pane), aliasID: "system-setting-alias-" + id,
            alias: app.preferences.systemSettingAlias(pane.id),
            save: { app.commandCoordinator.saveAlias($0, for: .systemSetting(id)) },
            shortcut: shortcut, visibility: visible, checkID: "system-setting-enabled-" + id,
            checkHelp: L10n.text("在启动器中显示此系统设置项", table: .systemSettings),
            nested: true, editable: visible.wrappedValue) {
                LauncherSystemArtwork.systemSetting(pane)
            }
    }
}

struct SystemSettingsExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.systemSettings
    let titleKey = "系统设置"
    let subtitleKey = "macOS 系统设置面板直达与全局快捷键"
    let localizationTable = AppStringsTable.systemSettings
    let iconAsset = "MingCute-tool"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return SystemSettingCatalog.all.map { pane in
            let localized = L10n.text(pane.titleKey, table: .systemSettings)
            let alias = app.preferences.systemSettingAlias(pane.id)
            let shortcut = app.preferences.systemSettingHotKey(pane.id)?.label ?? ""
            return SettingsSearchItem(
                id: "sys-setting-\(pane.id.rawValue)",
                title: localized,
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ([pane.englishTitle, pane.titleKey, alias, shortcut] + pane.defaultSearchAliases).filter { !$0.isEmpty },
                destination: .extensionModule(.systemSettings, highlightID: "sys-setting-\(pane.id.rawValue)")
            )
        }
    }
}
