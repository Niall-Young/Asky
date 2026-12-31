import Contracts
import DirectActions
import Foundation
import Router

struct CommandsAndAliasesExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.commands
    let titleKey = "搜索指令"
    let subtitleKey = "搜索指令、内置网站指令、应用与快捷指令别名"
    var iconAsset: String { SettingsTab.shortcuts.iconAsset }

    func legacyTabID(router: SettingsRouter) -> String {
        (router.commandsTab == .app || router.commandsTab == .shortcut)
            ? SettingsPage.aliases.rawValue
            : SettingsPage.keywords.rawValue
    }

    // AppModel.editCommand still emits the historical .commands(.search) route.
    // Search results and those pending edits must resolve to the same owner.
    static func owner(_ id: String) -> SettingsTab? {
        if CalendarCommand(rawValue: id) != nil { return .calendar }
        switch id {
        case "applications", "menuItems": return .apps
        case "windowPreviousDisplay", "windowNextDisplay": return .windows
        case "link": return .chrome
        case "ai": return .agent
        default: return nil
        }
    }

    static func destination(_ id: String) -> SettingsDestination? {
        guard let tab = owner(id) else { return nil }
        if tab == .apps { return .commands(tab: .app, editCommandID: id) }
        return .tab(tab, highlightID: "command-" + id)
    }

    private func searchCommandPresentation(_ id: String, app: AppModel) -> (breadcrumb: String, iconAsset: String) {
        let launcherCrumb = SettingsSidebarGroup.launcher.title
        let featureCrumb = SettingsSidebarGroup.features.title
        if let tab = Self.owner(id) {
            let group = SettingsSidebarGroup.allCases.first { $0.tabs.contains(tab) }
            return ("\(group?.title ?? featureCrumb) › \(tab.title)", tab.iconAsset)
        }
        switch id {
        case "newChat": return (SettingsTab.agent.title, SettingsTab.agent.iconAsset)
        case "clipboard":
            return ("\(featureCrumb) › \(SettingsTab.clipboard.title)", SettingsTab.clipboard.iconAsset)
        case "files":
            return ("\(featureCrumb) › \(SettingsTab.search.title)", SettingsTab.search.iconAsset)
        case "calculator", "conversion", "currency", "calculatorHistory":
            return ("\(featureCrumb) › \(SettingsTab.calculator.title)", SettingsTab.calculator.iconAsset)
        case "contacts", "contacts-create", "contacts-manage":
            return ("\(featureCrumb) › \(SettingsTab.contacts.title)", SettingsTab.contacts.iconAsset)
        case _ where AppModel.scriptCommandIDs.contains(id):
            return ("\(launcherCrumb) › \(SettingsTab.scriptCommands.title)", SettingsTab.scriptCommands.iconAsset)
        case "snippets", "snippet-create", "snippet-manage":
            return ("\(featureCrumb) › \(SettingsTab.snippets.title)", SettingsTab.snippets.iconAsset)
        case "notepad", "notepad-create", "notepad-search":
            return ("\(featureCrumb) › \(SettingsTab.notepad.title)", SettingsTab.notepad.iconAsset)
        case "windowManagement", "windows":
            return ("\(featureCrumb) › \(SettingsTab.windows.title)", SettingsTab.windows.iconAsset)
        case "systemActions":
            return ("\(launcherCrumb) › \(SettingsTab.systemActions.title)", SettingsTab.systemActions.iconAsset)
        case "systemSettings":
            return ("\(launcherCrumb) › \(SettingsTab.systemSettings.title)", SettingsTab.systemSettings.iconAsset)
        case "colorPicker", "colorHistory":
            return ("\(featureCrumb) › \(SettingsTab.colorPicker.title)", SettingsTab.colorPicker.iconAsset)
        case "screenshotArea", "screenshotFullScreen", "screenshotScroll", "screenshotOCR", "screenshotPin", "screenshotAskAI":
            return ("\(featureCrumb) › \(SettingsTab.screenshot.title)", SettingsTab.screenshot.iconAsset)
        case "bookmark", "tabs", "browserHistory":
            return ("\(featureCrumb) › \(SettingsTab.chrome.title)", SettingsTab.chrome.iconAsset)
        case _ where AppModel.quicklinkCommandIDs.contains(id):
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.quicklinks.title)", SettingsTab.quicklinks.iconAsset)
        case "shortcuts":
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.shortcut.title)", SettingsTab.shortcutAliases.iconAsset)
        default:
            return ("\(launcherCrumb) › \(CommandsAndAliasesTab.search.title)", iconAsset)
        }
    }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = SettingsSidebarGroup.launcher.title
        var items: [SettingsSearchItem] = []
        for item in app.availableSearchCommands {
            let keyword = app.commandKeyword(item.0)
            let presentation = searchCommandPresentation(item.0, app: app)
            var keywords = [item.0, item.1, item.2, keyword]
            keywords += AppModel.commandAliases(for: item.0)
            if item.0 == "menuItems" { keywords += ["menu search", "Search Application Menu", app.preferences.menuSearchHotKey?.label ?? ""] }
            if item.0 == "script-history" { keywords.append("Script Run History") }
            if item.0 == "calculatorHistory" { keywords += LauncherModel.legacyHistoryTitles }
            if let calendar = CalendarCommand(rawValue: item.0) { keywords += calendar.aliases }
            if let panel = (PanelCommand.snippetCommands + PanelCommand.notepadCommands + PanelCommand.searches + PanelCommand.standalone + PanelCommand.calendarCommands).first(where: { $0.id == item.0 }) {
                keywords += [panel.localizedTitle, "快捷键", "hotkey", "shortcut"]
                if let shortcut = panel.hotKey(in: app.preferences) { keywords.append(shortcut.label) }
            }
            items.append(SettingsSearchItem(
                id: "cmd-search-\(item.0)",
                title: L10n.text(item.1),
                breadcrumb: presentation.breadcrumb,
                iconAsset: presentation.iconAsset,
                keywords: keywords,
                destination: Self.destination(item.0) ?? app.searchCommandDestination(item.0)
            ))
        }
        for tab in SettingsTab.allCases {
            let alias = app.preferences.settingsPageAlias(tab)
            let chord = app.preferences.settingsPageHotKey(tab)?.label ?? ""
            items.append(SettingsSearchItem(
                id: "settings-page-" + tab.rawValue, title: tab.title,
                breadcrumb: SettingsTab.settingsPages.title, iconAsset: tab.iconAsset,
                keywords: tab.catalogSearchTerms + [alias, chord].filter { !$0.isEmpty },
                destination: .tab(.settingsPages, highlightID: "settings-page-" + tab.rawValue)
            ))
        }
        for cmd in KeywordCommand.builtIn {
            let keyword = app.commandKeyword(cmd.keyword)
            items.append(SettingsSearchItem(
                id: "cmd-builtin-\(cmd.keyword)",
                title: L10n.text(cmd.name),
                breadcrumb: "\(SettingsTab.chrome.title) › \(L10n.text("内置网页搜索", table: .plugins))",
                iconAsset: SettingsTab.chrome.iconAsset,
                keywords: [cmd.keyword, cmd.name, keyword, "快捷键", "hotkey", "shortcut", app.preferences.searchCommandHotKeys?[cmd.keyword]?.label ?? ""],
                destination: .commands(tab: .builtIn, editCommandID: cmd.keyword)
            ))
        }
        items.append(SettingsSearchItem(
            id: "cmd-quicklinks",
            title: L10n.text("快速链接"),
            breadcrumb: "\(crumb) › \(CommandsAndAliasesTab.quicklinks.title)",
            iconAsset: SettingsTab.quicklinks.iconAsset,
            keywords: ["quicklink", "quicklinks", "url", "deeplink", "链接", "路径", "模板", "{query}", "{clipboard}", "{date}"],
            destination: .commands(tab: .quicklinks)
        ))
        for quicklink in app.preferences.quicklinks {
            items.append(SettingsSearchItem(
                id: "quicklink-\(quicklink.id.uuidString)",
                title: quicklink.normalizedKeyword.map { "\(quicklink.name) (\($0))" } ?? quicklink.name,
                breadcrumb: "\(crumb) › \(CommandsAndAliasesTab.quicklinks.title)",
                iconAsset: SettingsTab.quicklinks.iconAsset,
                keywords: [quicklink.name, quicklink.normalizedKeyword ?? "", app.preferences.quicklinkHotKeys?[quicklink.id.uuidString]?.label ?? "", quicklink.template, "quicklink", "快速链接"].filter { !$0.isEmpty },
                destination: .commands(tab: .quicklinks, editQuicklinkID: quicklink.id)
            ))
        }
        for alias in app.preferences.aliases {
            let display = alias.kind == "app"
                ? URL(filePath: alias.target).deletingPathExtension().lastPathComponent
                : alias.target
            let tab: CommandsAndAliasesTab = alias.kind == "app" ? .app : .shortcut
            let shortcut = alias.kind == "app" ? app.preferences.applicationHotKey(forPath: alias.target)?.label : alias.hotKey?.label
            items.append(SettingsSearchItem(
                id: "alias-\(alias.id.uuidString)",
                title: alias.alias.isEmpty ? display : "\(display) (\(alias.alias))",
                breadcrumb: "\(crumb) › \(tab.title)",
                iconAsset: tab.sidebarTab.iconAsset,
                keywords: [display, alias.alias, alias.kind, shortcut ?? "", shortcut?.replacingOccurrences(of: " ", with: "") ?? ""],
                destination: .commands(tab: tab, highlightID: "alias-" + alias.id.uuidString)
            ))
        }
        return items
    }

}
