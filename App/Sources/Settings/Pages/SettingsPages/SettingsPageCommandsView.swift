import SwiftUI

extension SettingsTab {
    /// Keep both common search languages available even with a third display language.
    var catalogSearchTerms: [String] {
        let names: [String] = switch self {
        case .general: ["通用", "General"]
        case .shortcuts: ["快捷键", "Shortcuts", "Hotkeys"]
        case .permissions: ["系统权限", "System Permissions"]
        case .iCloudSync: ["iCloud 同步", "iCloud Sync"]
        case .apps: ["应用", "Applications"]
        case .systemActions: ["系统动作", "System Actions"]
        case .systemSettings: ["系统设置", "System Settings"]
        case .settingsPages: ["Asky 设置", "Asky Settings"]
        case .quicklinks: ["快速链接", "Quicklinks"]
        case .scriptCommands: ["快捷脚本", "Script Commands"]
        case .shortcutAliases: ["快捷指令", "Apple Shortcuts"]
        case .clipboard: ["剪贴板", "Clipboard"]
        case .screenshot: ["截图", "Screenshot"]
        case .snippets: ["文本片段", "Snippets"]
        case .notepad: ["记事本", "Notepad"]
        case .calendar: ["日历", "Calendar"]
        case .contacts: ["联系人", "Contacts"]
        case .colorPicker: ["屏幕取色", "Pick Screen Color", "Color Picker"]
        case .chrome: ["浏览器搜索", "Browser Search"]
        case .search: ["文件搜索", "File Search"]
        case .windows: ["窗口管理", "Window Management"]
        case .calculator: ["计算与换算", "Calculations and Conversions"]
        case .terminal: ["终端", "Terminal"]
        case .model: ["模型配置", "Model Configuration"]
        case .quickActions: ["快速操作", "Quick Actions"]
        case .agent: ["智能体", "Agent"]
        case .voiceInput: ["语音输入", "Voice Input"]
        case .aiCapabilities: ["AI 能力", "AI Capabilities"]
        case .dataAndMCP: ["数据来源", "Data Sources"]
        case .mcp: ["MCP"]
        case .extensions: ["插件", "Plugins"]
        case .usage: ["使用情况", "Usage"]
        case .backup: ["备份", "Backup"]
        case .about: ["关于", "About"]
        case .builtIn: ["内置指令", "Built-in Commands"]
        case .commands: ["搜索指令", "Search Commands"]
        }
        return names + [rawValue, title]
    }
}

struct SettingsPageCommandsView: View {
    @Bindable var app: AppModel
    @State private var query = ""

    private var groups: [(group: SettingsSidebarGroup, tabs: [SettingsTab])] {
        let search = SettingsCommandSearch(query)
        return SettingsSidebarGroup.allCases.compactMap { group in
            var entries = group.tabs
            // Old page IDs keep their own storage. Only reveal them for explicit
            // searches when a binding or hidden state actually exists.
            if group == .launcher || group == .features {
                let legacy: SettingsTab = group == .launcher ? .commands : .builtIn
                let saved = !app.preferences.settingsPageAlias(legacy).isEmpty
                    || app.preferences.settingsPageHotKey(legacy) != nil
                    || !app.preferences.isSettingsPageCommandVisible(legacy)
                if saved && (legacy == .builtIn || !search.term.isEmpty) { entries.append(legacy) }
            }
            let tabs = search.term.isEmpty ? entries : entries.filter { tab in
                search.matchesTitle(group.title) || tab.catalogSearchTerms.contains(where: search.matchesTitle)
                    || search.matchesTitle(app.preferences.settingsPageAlias(tab))
                    || search.matchesShortcut(app.preferences.settingsPageHotKey(tab)?.label ?? "")
            }
            return tabs.isEmpty ? nil : (group, tabs)
        }
    }

    var body: some View {
        let sections = groups
        LauncherCatalogPage(tab: .settingsPages, router: app.settingsRouter,
            search: .init(query: $query, prompt: L10n.text("搜索设置页面或别名"), identifier: "settings-page-search"),
            chords: app.preferences.settingsPageHotKeys.values.map(\.label)) {
            if sections.isEmpty { LauncherCatalogEmpty() }
            ForEach(sections, id: \.group) { section in
                DSCommandTableBlock.Module(title: section.group.title, followsHero: section.group == sections.first?.group) {
                    ForEach(section.tabs) { tab in
                        row(tab).settingsHighlightTarget("settings-page-" + tab.rawValue, router: app.settingsRouter)
                            .id("settings-page-" + tab.rawValue)
                    }
                }
            }
            if !sections.isEmpty {
                DSLabel(L10n.text("在启动器中输入页面名称或别名即可直接打开对应设置页，也可绑定全局快捷键"))
                    .dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary).padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
    }

    private func row(_ tab: SettingsTab) -> some View {
        let id = tab.rawValue
        let visible = Binding(get: { app.preferences.isSettingsPageCommandVisible(tab) },
                              set: { app.setSettingsPageCommandVisible(tab, $0) })
        let shortcut = LauncherCatalogShortcut(label: app.preferences.settingsPageHotKey(tab)?.label ?? "",
            identifier: "settings-page-hotkey-" + id, error: app.settingsPageHotKeyErrors[id],
            clear: { app.shortcutCoordinator.clearSettingsPageHotKey(tab) },
            apply: { app.shortcutCoordinator.applySettingsPageHotKey(tab, code: $0, modifiers: $1, label: $2) })
        return LauncherCatalogRow(app: app, title: tab.title, icon: .settingsPage(id),
            aliasID: "settings-page-alias-" + id, alias: app.preferences.settingsPageAlias(tab),
            save: { app.commandCoordinator.saveAlias($0, for: .settingsPage(id)) },
            shortcut: shortcut, visibility: visible, checkID: "settings-page-visible-" + id,
            checkHelp: L10n.text("在启动器中显示此设置入口"), editable: visible.wrappedValue) {
                SettingsSidebarIcon(tab: tab, size: LauncherIconTile.size)
            }
    }
}
