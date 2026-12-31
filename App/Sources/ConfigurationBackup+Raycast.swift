import Contracts
import DirectActions
import Foundation
import LocalStore
import ToolService

extension RaycastImport {
    static func title(_ section: BackupSection) -> String {
        switch section {
        case .commands: L10n.text("别名与快捷键")
        case .clipboard: L10n.text("剪贴板文本")
        default: section.title
        }
    }

    func summary(_ section: BackupSection) -> String {
        let read = readCounts[section, default: 0]
        let available = counts[section, default: 0]
        return L10n.format("已读取 %d 条，可导入 %d 条，跳过 %d 条", read, available, read - available)
    }

    struct Result {
        var counts: [BackupSection: Int] = [:]
        var conflicts = 0
        var skipped = 0

        var message: String {
            var details = BackupSection.allCases.compactMap { section -> String? in
                guard let count = counts[section], count > 0 else { return nil }
                return L10n.format("%@ %d 项", RaycastImport.title(section), count)
            }
            if skipped > 0 {
                let summary = L10n.format("跳过 %d 条", skipped)
                guard !details.isEmpty else { return summary }
                details.append(summary)
            }
            if conflicts > 0 {
                let skipped = L10n.format("跳过 %d 项冲突", conflicts)
                guard !details.isEmpty else { return skipped }
                details.append(skipped)
            }
            guard !details.isEmpty else { return L10n.text("没有可导入的项目") }
            return L10n.format("已从 Raycast 导入 %@", ListFormatter.localizedString(byJoining: details))
        }
    }
}

extension ConfigurationBackupService {
    /// Build from the current state at confirmation, so a stale preview cannot roll back intervening edits.
    static func applyRaycast(_ incoming: RaycastImport, mode: ConfigurationImportMode, into app: AppModel,
                             selection: Set<BackupSection>, preparedRollback: PreparedRollback? = nil,
                             beforeCommit: (() throws -> Void)? = nil) throws -> RaycastImport.Result {
        guard !selection.isEmpty, selection.isSubset(of: Set(incoming.counts.keys)) else {
            throw ConfigurationBackupError.invalidValue("sections")
        }
        var preferences = app.preferences
        var snippets = app.snippets
        var result = RaycastImport.Result()
        let replace = mode == .replace
        let limit = ConfigurationBackupCodec.maxCollectionCount
        for section in selection {
            result.skipped += incoming.readCounts[section, default: 0] - incoming.counts[section, default: 0]
        }
        if replace, selection.contains(.snippets) {
            snippets = []
            preferences.snippetHotKeys = [:]
        }
        if replace, selection.contains(.quicklinks) {
            preferences.quicklinks = []
            preferences.quicklinkHotKeys = nil
        }
        var used = Set(snippets.map { $0.normalizedKeyword.lowercased() })
        func reserve(_ names: [String]) { used.formUnion(names.map { $0.lowercased() }) }
        reserve(preferences.aliases.map(\.alias))
        reserve(app.uiPlugins.flatMap(\.availableCommands).compactMap(\.command.keyword))
        reserve(preferences.quicklinks.compactMap(\.normalizedKeyword))
        reserve(preferences.windowRooms.compactMap(\.keyword))
        reserve(preferences.quickActions.actions.map(\.alias))
        reserve(AppModel.searchCommands.map { app.commandKeyword($0.0) })
        reserve(app.keywords.commands.map(\.keyword) + [app.settings.terminalCommandKeyword])
        for map in [preferences.windowCommandAliases, preferences.settingsPageAliases, preferences.systemActionAliases,
                    preferences.systemSettingAliases, preferences.scriptAliases, preferences.commandKeywords] {
            reserve(Array(map.values))
        }
        func claim(_ raw: String?, occupied: Bool = false) -> String? {
            guard let raw, !raw.isEmpty else { return nil }
            guard (!occupied || replace), used.insert(raw.lowercased()).inserted else {
                result.conflicts += 1
                return nil
            }
            return raw
        }
        if selection.contains(.snippets) {
            var existing = Set(snippets.map(RaycastImport.identity))
            for var snippet in incoming.snippets {
                guard snippets.count < limit else { result.skipped += 1; continue }
                if !existing.insert(RaycastImport.identity(snippet)).inserted {
                    result.conflicts += 1
                    continue
                }
                snippet.keyword = claim(snippet.normalizedKeyword) ?? ""
                snippets.append(snippet)
                result.counts[.snippets, default: 0] += 1
            }
            try ConfigurationBackupCodec.validateSnippets(snippets)
        }
        if selection.contains(.quicklinks) {
            var existing = Set(preferences.quicklinks.map(RaycastImport.identity))
            for var link in incoming.links {
                guard preferences.quicklinks.count < limit else { result.skipped += 1; continue }
                if !existing.insert(RaycastImport.identity(link)).inserted {
                    result.conflicts += 1
                    continue
                }
                link.keyword = claim(link.keyword)
                preferences.quicklinks.append(link)
                result.counts[.quicklinks, default: 0] += 1
            }
        }
        if selection.contains(.commands) {
            for command in incoming.commands {
                let current = command.values(in: preferences)
                var alias = command.alias
                var keyToImport = command.shortcut
                if current.alias == nil, alias != nil, !command.hasAliasCapacity(in: preferences, limit: limit) {
                    alias = nil
                    result.skipped += 1
                }
                if case .applicationHotKey = command.target, current.shortcut == nil,
                   keyToImport != nil, preferences.applicationHotKeys.count >= limit {
                    keyToImport = nil
                    if alias != nil || command.alias == nil { result.skipped += 1 }
                }
                alias = claim(alias, occupied: current.alias != nil)
                var shortcut: LauncherActionShortcut?
                if let key = keyToImport {
                    // Include disabled features so re-enabling them cannot create a conflict later.
                    var all = preferences
                    all.windowManagementEnabled = true
                    all.notepadEnabled = true
                    all.systemSettingsEnabled = true
                    all.pluginsEnabled = true
                    if (replace || current.shortcut == nil || current.shortcut == .unassignedGlobal),
                       ShortcutCoordinator.conflictingTitle(in: all, for: command.target, code: key.code, modifiers: key.modifiers) == nil,
                       app.shortcutCoordinator.validateHotKey(command.target, code: key.code, modifiers: key.modifiers) == .accepted {
                        shortcut = key
                    } else {
                        result.conflicts += 1
                    }
                }
                guard alias != nil || shortcut != nil else { continue }
                command.write(alias: alias, shortcut: shortcut, into: &preferences)
                result.counts[.commands, default: 0] += 1
            }
        }
        try ConfigurationBackupCodec.validatePreferences(preferences)
        let encoded = try JSONEncoder().encode(preferences)
        _ = writeRollbackSnapshotIfPossible(from: app, prepared: preparedRollback)
        try app.store.replaceSettings([(SettingsPreferences.key, String(decoding: encoded, as: UTF8.self))]) {
            if selection.contains(.snippets) { try app.snippetStore.replaceAll(snippets) }
            if selection.contains(.clipboard) {
                result.counts[.clipboard] = try app.clipboardStore.importText(incoming.clips, replacing: replace)
                result.conflicts += incoming.clips.count - (result.counts[.clipboard] ?? 0)
            }
            try beforeCommit?()
        }
        app.applyImportedConfiguration(settings: app.settings, preferences: preferences)
        if selection.contains(.snippets) { app.cloudSync.notifyLocalChange(.snippets) }
        app.cloudSync.notifyLocalChange(.settings)
        return result
    }
}

private extension RaycastImport.Command {
    func hasAliasCapacity(in prefs: SettingsPreferences, limit: Int) -> Bool {
        switch target {
        case .applicationHotKey: prefs.aliases.count < limit
        case .windowCommand: prefs.windowCommandAliases.count < limit
        case .panel, .global: prefs.commandKeywords.count < limit
        default: false
        }
    }

    func values(in prefs: SettingsPreferences) -> (alias: String?, shortcut: LauncherActionShortcut?) {
        switch target {
        case .applicationHotKey(let path):
            (prefs.hasApplicationAlias(forPath: path) ? path : nil, prefs.applicationHotKey(forPath: path))
        case .windowCommand(let id): (prefs.windowCommandAliases[id.rawValue], prefs.windowHotKey(for: id))
        case .global(let slot): (prefs.commandKeywords[slot.rawValue], slot.shortcut(in: prefs))
        case .panel(let panel): (prefs.commandKeywords[panel.id], panel.hotKey(in: prefs))
        default: (nil, nil)
        }
    }

    func write(alias: String?, shortcut: LauncherActionShortcut?, into prefs: inout SettingsPreferences) {
        switch target {
        case .applicationHotKey(let path):
            if let alias {
                let normalized = SettingsPreferences.normalizedApplicationPath(path)
                prefs.aliases.removeAll { $0.kind == "app" && SettingsPreferences.normalizedApplicationPath($0.target) == normalized }
                prefs.aliases.append(LauncherAlias(alias: alias, kind: "app", target: path))
            }
            if let shortcut { prefs.setApplicationHotKey(shortcut, forPath: path) }
        case .windowCommand(let id):
            if let alias { prefs.windowCommandAliases[id.rawValue] = alias }
            if let shortcut { prefs.windowCommandHotKeys[id.rawValue] = shortcut }
        case .global(let slot):
            if let alias { prefs.commandKeywords[slot.rawValue] = alias }
            if let shortcut { slot.write(shortcut, into: &prefs) }
        case .panel(let panel):
            if let alias { prefs.commandKeywords[panel.id] = alias }
            if let shortcut { panel.writeHotKey(shortcut, into: &prefs) }
        default: break
        }
    }
}
