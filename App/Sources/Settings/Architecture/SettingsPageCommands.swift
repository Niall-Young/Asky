import Contracts
import Foundation
import ToolService

/// Raycast-style "open a specific Settings page" commands: each sidebar page can be searched in the
/// Launcher, given a custom alias, bound to a global hotkey, or hidden from root search.
enum SettingsPageCommands {
    static let resultKind = "settings-page"

    /// Sidebar order, so the Settings list and Launcher results read the same way as the Settings window.
    /// The "Asky 设置" page itself is the list, not an entry in it.
    static var allTabs: [SettingsTab] {
        SettingsSidebarGroup.allCases.flatMap(\.tabs).filter { $0 != .settingsPages }
    }

    /// Pages backed by an uninstalled system plugin are hidden in the sidebar, so they cannot be opened either.
    @MainActor
    static func availableTabs(in app: AppModel) -> [SettingsTab] {
        allTabs.filter { $0.plugin.map(app.systemPlugins.installed) ?? true }
    }

    @MainActor
    static func isAvailable(_ tab: SettingsTab, in app: AppModel) -> Bool {
        tab.plugin.map(app.systemPlugins.installed) ?? true
    }

    static var groupTitle: String { L10n.text("Asky 设置") }

    /// Generic words that list every Settings page in the Launcher.
    static let groupTriggers = ["设置", "偏好设置", "settings", "preferences", "asky settings", "asky 设置"]

    @MainActor
    static func open(_ tab: SettingsTab, in app: AppModel) {
        guard isAvailable(tab, in: app) else { return }
        app.openSettings(.tab(tab))
    }
}

extension SettingsPreferences {
    func settingsPageAlias(_ tab: SettingsTab) -> String {
        settingsPageAliases[tab.rawValue] ?? ""
    }

    func settingsPageHotKey(_ tab: SettingsTab) -> LauncherActionShortcut? {
        settingsPageHotKeys[tab.rawValue]
    }

    func isSettingsPageCommandVisible(_ tab: SettingsTab) -> Bool {
        !disabledSettingsPageCommands.contains(tab.rawValue)
    }
}

extension AppModel {
    /// Returns a localized problem for a Settings page alias, or `nil` when it can be saved.
    func settingsPageAliasProblem(_ value: String, excluding tab: SettingsTab) -> String? {
        guard !value.isEmpty else { return nil }
        if value.contains(where: \.isWhitespace) {
            return NSLocalizedString("指令不能为空或包含空格。", comment: "")
        }
        let clashesWithPage = preferences.settingsPageAliases.contains {
            $0.key != tab.rawValue && $0.value.caseInsensitiveCompare(value) == .orderedSame
        }
        if clashesWithPage
            || preferences.windowCommandAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || preferences.systemActionAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
            || preferences.systemSettingAliases.values.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            return NSLocalizedString("这个别名或关键词已存在。", comment: "")
        }
        return commandCoordinator.launcherKeywordProblem(value, excludingCommandID: "")
    }

    @discardableResult
    func setSettingsPageAlias(_ raw: String, for tab: SettingsTab) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            preferences.settingsPageAliases.removeValue(forKey: tab.rawValue)
            return nil
        }
        if let problem = settingsPageAliasProblem(trimmed, excluding: tab) { return problem }
        preferences.settingsPageAliases[tab.rawValue] = trimmed
        return nil
    }

    func setSettingsPageCommandVisible(_ tab: SettingsTab, _ visible: Bool) {
        if visible {
            preferences.disabledSettingsPageCommands.remove(tab.rawValue)
        } else {
            preferences.disabledSettingsPageCommands.insert(tab.rawValue)
        }
    }
}

extension ShortcutCoordinator {
    @discardableResult
    func applySettingsPageHotKey(_ tab: SettingsTab, code: UInt32, modifiers: UInt32, label: String) -> HotKeyApplyResult {
        if let conflict = conflictMessage(for: .settingsPage(tab.rawValue), code: code, modifiers: modifiers) {
            return .rejected(conflict)
        }
        guard app.onHotKeyProbe?(code, modifiers) != false else {
            return .rejected(NSLocalizedString("组合键已被占用，请换一个", comment: ""))
        }
        app.preferences.settingsPageHotKeys[tab.rawValue] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
        return .accepted
    }

    func clearSettingsPageHotKey(_ tab: SettingsTab) {
        app.preferences.settingsPageHotKeys.removeValue(forKey: tab.rawValue)
        app.settingsPageHotKeyErrors.removeValue(forKey: tab.rawValue)
    }
}

struct SettingsPagesLauncherDomain: LauncherDomainHandler {
    func rootSearchResults(for query: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard !query.isEmpty else { return [] }
        let app = model.app
        let group = SettingsPageCommands.groupTitle
        let showAll = SettingsPageCommands.groupTriggers.contains { $0.caseInsensitiveCompare(query) == .orderedSame }
            || (query.count >= 2 && group.localizedCaseInsensitiveContains(query))
        return SettingsPageCommands.availableTabs(in: app).compactMap { tab in
            guard app.preferences.isSettingsPageCommandVisible(tab) else { return nil }
            let title = tab.title
            let alias = app.preferences.settingsPageAlias(tab)
            let exact = !alias.isEmpty && alias.caseInsensitiveCompare(query) == .orderedSame
            let matches = exact || showAll
                || title.localizedStandardContains(query)
                || (!alias.isEmpty && alias.localizedStandardContains(query))
                || PinyinMatcher.matchesCommandName(query, in: title)
            guard matches else { return nil }
            return SearchResult(
                source: .keyword,
                target: TargetRef(kind: SettingsPageCommands.resultKind, identifier: tab.rawValue),
                title: title,
                subtitle: group,
                actions: [.open],
                score: exact ? 1000 : (title.caseInsensitiveCompare(query) == .orderedSame ? 90 : 60)
            )
        }
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard result.target.kind == SettingsPageCommands.resultKind else { return false }
        guard let tab = SettingsTab(rawValue: result.target.identifier) else { return true }
        model.onHide()
        SettingsPageCommands.open(tab, in: model.app)
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard result.target.kind == SettingsPageCommands.resultKind else { return nil }
        return LauncherAction(title: "打开", icon: "arrow.up.right",
                              shortcut: model.actionPreferences.shortcut(.execute).label, kind: .result(action))
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        result.target.kind == SettingsPageCommands.resultKind ? [] : nil
    }
}
