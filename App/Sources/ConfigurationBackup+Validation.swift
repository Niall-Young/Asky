import Foundation
import MCPGateway
import ToolService
import DirectActions

extension ConfigurationBackupCodec {
    private static let maxCollectionCount = 2_000

    static func validateCollectionCount(_ count: Int, field: String) throws {
        guard count <= maxCollectionCount else {
            throw ConfigurationBackupError.invalidValue(field)
        }
    }

    static func validateApplicationSelections(_ backup: AskyConfigurationBackup) throws {
        if let browser = backup.webSearchBrowserID {
            try validateShortString(browser, field: "webSearchBrowserID", allowEmpty: true)
        }
        if backup.availableSections.contains(.mcp), backup.mcpApplications == nil {
            throw ConfigurationBackupError.missingRequiredField("mcpApplications")
        }
        if let clients = backup.mcpApplications {
            try validateCollectionCount(clients.count, field: "mcpApplications")
            var ids = Set<String>()
            for client in clients {
                guard UUID(uuidString: client.id) != nil, ids.insert(client.id).inserted,
                      MCPClientPreset.match(instanceName: client.name) == nil else {
                    throw ConfigurationBackupError.invalidValue("mcpApplications")
                }
                try validateShortString(client.name, field: "mcpApplications.name", allowEmpty: false)
                if let path = client.appPath {
                    try validateSafePath(path, field: "mcpApplications.appPath")
                    guard path.hasPrefix("/"), path.lowercased().hasSuffix(".app") else {
                        throw ConfigurationBackupError.invalidValue("mcpApplications.appPath")
                    }
                }
                if let bundle = client.bundleIdentifier {
                    try validateShortString(bundle, field: "mcpApplications.bundleIdentifier", allowEmpty: false)
                }
            }
        }
    }

    static func validateCommandShortcut(_ shortcut: LauncherActionShortcut, _ field: String) throws {
        guard (shortcut.code <= 127 && !shortcut.modifierFlags.isEmpty)
                || DoubleTapModifier(keyCode: shortcut.code, modifiers: shortcut.modifiers) != nil else {
            throw ConfigurationBackupError.invalidValue(field + ".shortcut")
        }
        try validateShortString(shortcut.label, field: field + ".label", allowEmpty: false)
    }

    static func validateShortcutPreferences(_ preferences: SettingsPreferences) throws {
        try validateShortString(preferences.hotKeyLabel, field: "preferences.hotKeyLabel", allowEmpty: false)
        try validateShortString(preferences.windowSearchHotKeyLabel, field: "preferences.windowSearchHotKeyLabel",
                                allowEmpty: preferences.windowSearchHotKey == .unassignedGlobal)
        try validateShortString(preferences.clipboardHotKeyLabel, field: "preferences.clipboardHotKeyLabel",
                                allowEmpty: preferences.clipboardHotKey == .unassignedGlobal)
        try validateShortString(preferences.agentHotKeyLabel, field: "preferences.agentHotKeyLabel",
                                allowEmpty: preferences.agentHotKey == .unassignedGlobal)
        try validateShortString(preferences.revealInFinderHotKey.label, field: "preferences.revealInFinderHotKey.label", allowEmpty: false)
        try validateShortString(preferences.copyPathHotKey.label, field: "preferences.copyPathHotKey.label", allowEmpty: false)
        if preferences.voiceInputHotKey != .unassignedGlobal {
            try validateCommandShortcut(preferences.voiceInputHotKey, "preferences.voiceInputHotKey")
        }
        try validateCollectionCount(preferences.pluginHotKeys.count, field: "preferences.pluginHotKeys")
        for (id, shortcut) in preferences.pluginHotKeys {
            try validateShortString(id, field: "preferences.pluginHotKeys.key", allowEmpty: false)
            let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
                  shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else {
                throw ConfigurationBackupError.invalidValue("preferences.pluginHotKeys")
            }
            try validateShortString(shortcut.label, field: "preferences.pluginHotKeys.label", allowEmpty: false)
        }
        for (id, shortcut) in preferences.searchCommandHotKeys ?? [:] {
            guard PanelCommand.keywordCommands.contains(where: { $0.id == id }) else {
                throw ConfigurationBackupError.invalidValue("preferences.searchCommandHotKeys.key")
            }
            try validateCommandShortcut(shortcut, "preferences.searchCommandHotKeys")
        }
        if let shortcut = preferences.terminalHotKey {
            try validateCommandShortcut(shortcut, "preferences.terminalHotKey")
        }
        for (id, shortcut) in preferences.systemActionHotKeys ?? [:] {
            guard SystemActionID(rawValue: id) != nil else {
                throw ConfigurationBackupError.invalidValue("preferences.systemActionHotKeys.key")
            }
            try validateCommandShortcut(shortcut, "preferences.systemActionHotKeys")
        }
        try validateCollectionCount(preferences.systemActionConfirmationOverrides.count, field: "preferences.systemActionConfirmationOverrides")
        for key in preferences.systemActionConfirmationOverrides.keys {
            try validateShortString(key, field: "preferences.systemActionConfirmationOverrides.key", allowEmpty: false)
        }
        guard (1...50).contains(preferences.systemActionVolumeStep) else {
            throw ConfigurationBackupError.invalidValue("preferences.systemActionVolumeStep")
        }
        try validateStringSet(preferences.systemActionExcludedApps, field: "preferences.systemActionExcludedApps")
        let linkIDs = Set(preferences.quicklinks.map { $0.id.uuidString })
        for (id, shortcut) in preferences.quicklinkHotKeys ?? [:] {
            guard linkIDs.contains(id) else {
                throw ConfigurationBackupError.invalidValue("preferences.quicklinkHotKeys.key")
            }
            try validateCommandShortcut(shortcut, "preferences.quicklinkHotKeys")
        }
        for (id, shortcut) in preferences.calculationHotKeys {
            try validateShortString(id, field: "preferences.calculationHotKeys.key", allowEmpty: false)
            try validateShortString(shortcut.label, field: "preferences.calculationHotKeys.label", allowEmpty: false)
        }
        if let menuSearchHotKey = preferences.menuSearchHotKey {
            try validateShortString(menuSearchHotKey.label, field: "preferences.menuSearchHotKey.label", allowEmpty: false)
        }
        if let shortcut = preferences.snippetCreateHotKey {
            try validateShortString(shortcut.label, field: "preferences.snippetCreateHotKey.label", allowEmpty: false)
        }
        if let shortcut = preferences.snippetManageHotKey {
            try validateShortString(shortcut.label, field: "preferences.snippetManageHotKey.label", allowEmpty: false)
        }
        if let snippetsHotKey = preferences.snippetsHotKey {
            try validateShortString(snippetsHotKey.label, field: "preferences.snippetsHotKey.label", allowEmpty: false)
        }
        if let notepadHotKey = preferences.notepadHotKey {
            try validateCommandShortcut(notepadHotKey, "preferences.notepadHotKey")
        }
        if let windowManagementHotKey = preferences.windowManagementHotKey {
            try validateShortString(windowManagementHotKey.label, field: "preferences.windowManagementHotKey.label", allowEmpty: false)
        }
        if let systemActionsHotKey = preferences.systemActionsHotKey {
            try validateShortString(systemActionsHotKey.label, field: "preferences.systemActionsHotKey.label", allowEmpty: false)
        }
        if let menuBarItems = preferences.systemActionsMenuBarItems {
            try validateCollectionCount(menuBarItems.count, field: "preferences.systemActionsMenuBarItems")
            for item in menuBarItems {
                try validateShortString(item, field: "preferences.systemActionsMenuBarItems.item", allowEmpty: false)
            }
        }
        if let systemSettingsHotKey = preferences.systemSettingsHotKey {
            try validateShortString(systemSettingsHotKey.label, field: "preferences.systemSettingsHotKey.label", allowEmpty: false)
        }
        if let pluginsHotKey = preferences.pluginsHotKey {
            guard pluginsHotKey.code <= 127, !pluginsHotKey.modifierFlags.isEmpty else {
                throw ConfigurationBackupError.invalidValue("preferences.pluginsHotKey")
            }
            try validateShortString(pluginsHotKey.label, field: "preferences.pluginsHotKey.label", allowEmpty: false)
        }

        try validateCollectionCount(preferences.localShortcuts.count, field: "preferences.localShortcuts")
        for (key, shortcut) in preferences.localShortcuts {
            try validateShortString(key, field: "preferences.localShortcuts.key", allowEmpty: false)
            try validateShortString(shortcut.label, field: "preferences.localShortcuts.label", allowEmpty: false)
        }
    }
}
