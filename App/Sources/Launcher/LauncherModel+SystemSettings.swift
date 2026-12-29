import AppKit
import Contracts
import ToolService

struct SystemSettingsLauncherDomain: LauncherDomainHandler {
    static let resultKind = "system-setting"

    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        model.matchSystemSettings(for: trimmedQuery)
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard result.target.kind == Self.resultKind else { return false }
        model.executeSystemSetting(result)
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard result.target.kind == Self.resultKind else { return nil }
        return LauncherAction(
            title: "打开系统设置",
            icon: "arrow.up.right",
            actionIcon: .application(bundleID: "com.apple.systempreferences"),
            shortcut: model.actionPreferences.shortcut(.execute).label,
            kind: .result(action)
        )
    }
}

extension LauncherModel {
    func searchSystemSettings() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.preferences.systemSettingsEnabled else {
            setFilter(.all, query: "")
            return
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let visiblePanes = SystemSettingCatalog.all.filter {
                app.preferences.isSystemSettingEnabled($0.id)
            }
            let subtitle = L10n.text("系统设置", table: .systemSettings)
            direct = visiblePanes.map { pane in
                SearchResult(
                    source: .keyword,
                    target: TargetRef(kind: SystemSettingsLauncherDomain.resultKind, identifier: pane.id.rawValue),
                    title: L10n.text(pane.titleKey, table: .systemSettings),
                    subtitle: subtitle,
                    actions: [.open],
                    score: 100
                )
            }
        } else {
            direct = matchSystemSettings(for: trimmed)
        }
        publish()
    }

    func matchSystemSettings(for trimmed: String) -> [SearchResult] {
        guard app.preferences.systemSettingsEnabled,
              let matcher = app.systemSettingMatcher,
              !trimmed.isEmpty else { return [] }
        let matches = matcher.match(
            query: trimmed,
            disabledIDs: app.preferences.disabledSystemSettingIDs,
            customAliases: app.preferences.systemSettingAliasMap
        )
        guard !matches.isEmpty else { return [] }
        let subtitle = L10n.text("系统设置", table: .systemSettings)
        return matches.map { match in
            SearchResult(
                source: .keyword,
                target: TargetRef(kind: SystemSettingsLauncherDomain.resultKind, identifier: match.pane.id.rawValue),
                title: L10n.text(match.pane.titleKey, table: .systemSettings),
                subtitle: subtitle,
                actions: [.open],
                score: match.score
            )
        }
    }

    @discardableResult
    func executeSystemSetting(_ r: SearchResult, fromLink: Bool = false) -> Bool {
        guard app.preferences.systemSettingsEnabled,
              let pane = SystemSettingCatalog.pane(rawValue: r.target.identifier),
              app.preferences.isSystemSettingEnabled(pane.id) else { return false }
        if !fromLink {
            onHide()
        }
        if !ToolService.openSystemSetting(pane.id) {
            WindowRoomHUD.shared.show(L10n.text("无法打开此系统设置项", table: .systemSettings), kind: .error)
            return false
        }
        return true
    }
}
