import Contracts
import Foundation

enum AliasKind: String {
    case app, shortcut
    var title: String { L10n.text(self == .app ? "应用" : "快捷指令") }
}

struct LauncherCatalogItem: Identifiable, Equatable {
    let kind: AliasKind
    let target: String
    let title: String
    let key: String
    let bindingID = UUID()
    var alias: LauncherAlias?
    var hotKey: LauncherActionShortcut?
    var enabled = true
    private var duplicateSuffix = ""
    var id: String { kind.rawValue + "-" + key + duplicateSuffix }
    var aliasID: UUID { alias?.id ?? bindingID }
    var highlightID: String { alias.map { "alias-" + $0.id.uuidString } ?? id }

    init(kind: AliasKind, target: String, title: String? = nil, resolvedPath: String? = nil) {
        self.kind = kind
        self.target = target
        self.title = title ?? AliasDraft.displayName(kind: kind.rawValue, target: target)
        key = kind == .app ? (resolvedPath ?? SettingsPreferences.normalizedApplicationPath(target)) : target
    }

    static func rows(_ installed: [Self], kind: AliasKind, preferences: SettingsPreferences,
                     query: String, resolvedPaths: [String: String]? = nil) -> [Self] {
        // Retain saved targets outside standard installation folders and during refresh failures.
        var targets: [String: Self] = [:]
        for item in installed where targets[item.key] == nil { targets[item.key] = item }
        var saved: [String: [LauncherAlias]] = [:]
        func key(for target: String) -> String {
            if targets[target] != nil { return target }
            let item = Self(kind: kind, target: target, resolvedPath: resolvedPaths.map { $0[target] ?? target })
            if targets[item.key] == nil { targets[item.key] = item }
            return item.key
        }
        for item in preferences.aliases where item.kind == kind.rawValue {
            saved[key(for: item.target), default: []].append(item)
        }
        if kind == .shortcut {
            for name in preferences.hiddenShortcutNames { _ = key(for: name) }
        }
        var hotKeys: [String: LauncherActionShortcut] = [:]
        var hidden = preferences.hiddenShortcutNames
        if kind == .app {
            for path in preferences.addedApplicationPaths { _ = key(for: path) }
            for (path, shortcut) in preferences.applicationHotKeys { hotKeys[key(for: path)] = shortcut }
            hidden = Set(preferences.hiddenApplicationPaths.map { key(for: $0) })
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [Self] = []
        for var item in targets.values {
            item.enabled = !hidden.contains(item.key)
            // Older configurations may have several separate aliases for the same target.
            let aliases = saved[item.key] ?? []
            for index in 0..<max(1, aliases.count) {
                item.alias = aliases.isEmpty ? nil : aliases[index]
                item.duplicateSuffix = index == 0 ? "" : "-" + aliases[index].id.uuidString
                item.hotKey = kind == .app ? hotKeys[item.key] : item.alias?.hotKey
                if item.matches(term) { result.append(item) }
            }
        }
        return result.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.target < $1.target : order == .orderedAscending
        }
    }

    func matches(_ term: String) -> Bool {
        term.isEmpty || title.localizedStandardContains(term) || target.localizedStandardContains(term)
            || alias?.alias.localizedStandardContains(term) == true
            || hotKey?.label.localizedStandardContains(term) == true
            || hotKey?.label.replacingOccurrences(of: " ", with: "").localizedStandardContains(term) == true
            || PinyinMatcher.matches(term, in: title)
            || PinyinMatcher.matches(term, in: alias?.alias ?? "")
    }

    func setEnabled(_ enabled: Bool, in preferences: inout SettingsPreferences) {
        switch kind {
        case .app:
            if enabled { preferences.unhideApplication(path: target) }
            else { preferences.hideApplication(path: target) }
        case .shortcut:
            if enabled { preferences.hiddenShortcutNames.remove(target) }
            else { preferences.hiddenShortcutNames.insert(target) }
        }
    }

    @MainActor
    func saveAlias(_ raw: String, in app: AppModel) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, let problem = app.commandCoordinator.aliasProblem(value, excludingAliasID: aliasID) {
            return .failure(.invalid(problem))
        }
        if let index = app.preferences.aliases.firstIndex(where: { $0.id == aliasID }) {
            if value.isEmpty && app.preferences.aliases[index].hotKey == nil {
                app.preferences.aliases.remove(at: index)
            } else {
                app.preferences.aliases[index].alias = value
            }
        } else if alias == nil && !value.isEmpty {
            app.preferences.aliases.append(LauncherAlias(id: aliasID, alias: value, kind: kind.rawValue, target: target))
        }
        return .success(value)
    }
}

/// Reuse sorted rows and binding identities while only the search text changes.
/// Each page owns one cache per source and releases it on dismissal.
@MainActor
final class LauncherCatalogCache {
    private struct Input: Equatable {
        let installed: [LauncherCatalogItem]
        let kind: AliasKind
        let aliases: [LauncherAlias]
        let added, hidden: Set<String>
        let hotKeys: [String: LauncherActionShortcut]
        let resolvedPaths: [String: String]?
    }

    private var input: Input?
    private var catalog: [LauncherCatalogItem] = []

    func rows(_ installed: [LauncherCatalogItem], kind: AliasKind, preferences: SettingsPreferences,
              query: String, resolvedPaths: [String: String]? = nil) -> [LauncherCatalogItem] {
        let next = Input(installed: installed, kind: kind, aliases: preferences.aliases,
                         added: kind == .app ? preferences.addedApplicationPaths : [],
                         hidden: kind == .app ? preferences.hiddenApplicationPaths : preferences.hiddenShortcutNames,
                         hotKeys: kind == .app ? preferences.applicationHotKeys : [:], resolvedPaths: resolvedPaths)
        if next != input {
            catalog = LauncherCatalogItem.rows(installed, kind: kind, preferences: preferences,
                                               query: "", resolvedPaths: resolvedPaths)
            input = next
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? catalog : catalog.filter { $0.matches(term) }
    }
}
