import Contracts
import Foundation
import ToolService

/// Raycast-style "open a specific Settings page" commands: each sidebar page can be searched in the
/// Launcher, given a custom alias, bound to a global hotkey, or hidden from root search.
enum SettingsPageCommands {
    static let resultKind = "settings-page"

    /// Sidebar order, so the Settings list and Launcher results read the same way as the Settings window.
    /// The command list itself is available separately by its full name.
    static var allTabs: [SettingsTab] {
        SettingsSidebarGroup.allCases.flatMap(\.tabs).filter { $0 != .settingsPages }
    }

    static var groupTitle: String { L10n.text("Asky 设置") }

    /// Generic words that list every Settings page in the Launcher.
    static let groupTriggers = ["设置", "偏好设置", "settings", "preferences"]

    @MainActor
    static func open(_ tab: SettingsTab, in app: AppModel) {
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
        tab != .scriptCommands && !disabledSettingsPageCommands.contains(tab.rawValue)
    }
}

extension AppModel {
    /// Returns a localized problem for a Settings page alias, or `nil` when it can be saved.
    func settingsPageAliasProblem(_ value: String, excluding tab: SettingsTab) -> String? {
        commandCoordinator.validateKeyword(value, for: .settingsPage(tab.rawValue))
    }

    @discardableResult
    func setSettingsPageAlias(_ raw: String, for tab: SettingsTab) -> String? {
        if case .failure(let error) = commandCoordinator.saveAlias(raw, for: .settingsPage(tab.rawValue)) {
            return error.message
        }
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
        let result = validateHotKey(.settingsPage(tab.rawValue), code: code, modifiers: modifiers)
        guard result == .accepted else { return result }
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
        func matchesPinyin(_ title: String) -> Bool {
            guard let pinyinQuery, pinyinQuery.count >= 2, let candidate = PinyinCandidate(title) else { return false }
            return PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: candidate)
        }
        let group = SettingsPageCommands.groupTitle
        let matchesGroup = [group, "asky settings", "asky 设置"].contains { $0.caseInsensitiveCompare(query) == .orderedSame }
        let showAll = matchesGroup || SettingsPageCommands.groupTriggers.contains { $0.caseInsensitiveCompare(query) == .orderedSame }
            || (query.count >= 2 && group.localizedCaseInsensitiveContains(query))
        var tabs = SettingsPageCommands.allTabs
        func exactAlias(_ tab: SettingsTab) -> Bool {
            let alias = app.preferences.settingsPageAlias(tab)
            return !alias.isEmpty && alias.caseInsensitiveCompare(query) == .orderedSame
        }
        if matchesGroup || exactAlias(.settingsPages) { tabs.insert(.settingsPages, at: 0) }
        // The retired page remains addressable only by its saved alias.
        if exactAlias(.commands) { tabs.append(.commands) }
        // An old alias can coexist with a separate Browser Search alias. Keep both bindings.
        let legacy = app.preferences.settingsPageAlias(.builtIn)
        if !showAll && (SettingsTab.builtIn.title.localizedStandardContains(query)
            || (!legacy.isEmpty && legacy.localizedStandardContains(query))) {
            tabs.append(.builtIn)
        }
        return tabs.compactMap { tab in
            guard app.preferences.isSettingsPageCommandVisible(tab) else { return nil }
            let title = tab.title
            let alias = app.preferences.settingsPageAlias(tab)
            let exact = exactAlias(tab)
            let matches = exact || showAll
                || title.localizedStandardContains(query)
                || (!alias.isEmpty && alias.localizedStandardContains(query))
                || matchesPinyin(title)
            guard matches else { return nil }
            return SearchResult(
                source: .keyword,
                target: TargetRef(kind: SettingsPageCommands.resultKind, identifier: tab.rawValue),
                title: tab == .commands ? SettingsTab.shortcuts.title : tab == .builtIn ? SettingsTab.chrome.title : title,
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
        return LauncherAction(title: "打开", icon: "arrow.up.right", actionIcon: .asky,
                              shortcut: model.actionPreferences.shortcut(.execute).label, kind: .result(action))
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        result.target.kind == SettingsPageCommands.resultKind ? [] : nil
    }
}
