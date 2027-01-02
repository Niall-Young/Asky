import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import Router
import ScreenshotCore
import ToolService

extension ScreenshotBeautifySettings {
    // The preference is a style recipe. Only the editor can enable it for a capture.
    var preferredStyle: Self {
        var style = self
        style.isEnabled = false
        return style
    }
}

enum FolderBackspaceBehavior: String, Codable, Sendable { case parent, exitNavigation }
enum LauncherWindowMode: String, Codable, CaseIterable, Sendable { case compact, expanded }
enum LauncherPopToRootBehavior: String, Codable, CaseIterable, Sendable {
    case immediately
    case oneMinute
    case fiveMinutes
    case tenMinutes
    case never

    var timeout: TimeInterval? {
        switch self {
        case .immediately: 0
        case .oneMinute: 60
        case .fiveMinutes: 5 * 60
        case .tenMinutes: 10 * 60
        case .never: nil
        }
    }
}

struct SettingsPreferences: Codable, Equatable, Sendable {
    var folderBackspaceBehavior: FolderBackspaceBehavior = .parent
    var fileSearchEnabled = true
    var terminalEnabled = true
    var showFilesInRootSearch = true
    var includesRootFiles: Bool { fileSearchEnabled && showFilesInRootSearch }
    var launcherWindowMode: LauncherWindowMode = .compact
    var launcherPopToRootBehavior: LauncherPopToRootBehavior = .fiveMinutes
    var launcherInputSourceID: String?
    var colorPickerEnabled = true
    var screenshotBeautifySettings = ScreenshotBeautifySettings()
    var screenshotEnabled = true
    var screenshotExportFormat: ScreenshotExportFormat = .png
    var screenshotSaveDirectoryPath: String?

    var resolvedScreenshotSaveDirectory: URL {
        guard let path = screenshotSaveDirectoryPath, !path.isEmpty else { return .downloadsDirectory }
        return URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .isDirectory).standardizedFileURL
    }

    var screenshotDefaultAction: ScreenshotDefaultAction = .copyOnly
    var screenshotIncludeWindowShadow = true
    var screenshotIncludeCursor = false
    var screenshotPreviewPosition: ScreenshotPreviewPosition = .bottomLeft {
        didSet { screenshotShowPreviewOverlay = screenshotPreviewPosition.isEnabled }
    }
    // Older clients and backups only know the switch. Preserve an already enabled corner.
    var screenshotShowPreviewOverlay = true {
        didSet {
            if screenshotShowPreviewOverlay != screenshotPreviewPosition.isEnabled {
                screenshotPreviewPosition = screenshotShowPreviewOverlay ? .bottomLeft : .off
            }
        }
    }
    var screenshotPreviewAutoDismissSeconds: Double = 6.0
    var browserSearchEnabled = true
    var screenColorFormat: ScreenColorFormat = .hex
    var defaultCurrencyCode = CurrencyPresentation.defaultCode
    var defaultTimeZoneIdentifier = TimeZonePresentation.defaultIdentifier
    var useNumberGroupingSeparator = false
    // Absent in older selective backups and until the first search shortcut is assigned.
    var searchCommandHotKeys: [String: LauncherActionShortcut]?
    var terminalHotKey: LauncherActionShortcut?
    var systemActionHotKeys: [String: LauncherActionShortcut]?
    var quicklinkHotKeys: [String: LauncherActionShortcut]?
    var calculationHotKeys: [String: LauncherActionShortcut] = [:]
    var brandColor = BrandColor.purple.rawValue
    var agentAvatar = AgentAvatar.defaultPreset.rawValue
    var customAgentAvatar: AgentAvatarImage?
    var appearance = "system"
    var showMenuBarIcon = true
    var showDockIcon = false
    var hasInitializedLoginItem = false
    var liquidGlass = true
    var automaticUpdates = true
    var language = ApplicationLanguage.system
    var provider = "custom"
    var hotKeyCode: UInt32 = UInt32(kVK_Space)
    var hotKeyModifiers: UInt32 = UInt32(optionKey)
    var hotKeyLabel = "⌥ Space"
    var windowSearchHotKeyCode: UInt32 = Self.defaultWindowSearchHotKey.code
    var windowSearchHotKeyModifiers: UInt32 = Self.defaultWindowSearchHotKey.modifiers
    var windowSearchHotKeyLabel = Self.defaultWindowSearchHotKey.label
    var clipboardHotKeyCode: UInt32 = Self.defaultClipboardHotKey.code
    var clipboardHotKeyModifiers: UInt32 = Self.defaultClipboardHotKey.modifiers
    var clipboardHotKeyLabel = Self.defaultClipboardHotKey.label
    var voiceGlowStyle: VoiceGlowStyle = .aurora
    var voiceModel = VoiceModelSettings()
    var voiceInputEnabled = true
    var voiceInputHotKey = Self.defaultVoiceInputHotKey
    var agentHotKeyCode: UInt32 = Self.defaultAgentHotKey.code
    var agentHotKeyModifiers: UInt32 = Self.defaultAgentHotKey.modifiers
    var agentHotKeyLabel = Self.defaultAgentHotKey.label
    var revealInFinderHotKey = LauncherActionShortcut.revealInFinder
    var copyPathHotKey = LauncherActionShortcut.copyPath
    var localShortcuts: [String: LauncherActionShortcut] = [:]
    var aliases: [LauncherAlias] = []
    var applicationHotKeyMode: ApplicationHotKeyMode = .toggleVisibility
    var addedApplicationPaths: Set<String> = []
    var applicationHotKeys: [String: LauncherActionShortcut] = [:]
    var hiddenApplicationPaths: Set<String> = []
    var hiddenShortcutNames: Set<String> = []
    var quickActions = QuickActionSettings()
    var quicklinks: [Quicklink] = []

    // Only explicit Settings choices disable records. Legacy payloads used
    // enabled=false for records that have since been restored to service.
    enum RecordID: Hashable, Codable, Sendable {
        case snippet(String), script(UUID), quicklink(UUID), quickAction(String)
    }
    var disabledRecords: Set<RecordID> = []

    var activeQuicklinks: [Quicklink] {
        disabledRecords.isEmpty ? quicklinks : quicklinks.filter { !disabledRecords.contains(.quicklink($0.id)) }
    }

    mutating func setRecord(_ id: RecordID, enabled: Bool) {
        if enabled { disabledRecords.remove(id) } else { disabledRecords.insert(id) }
        if case .quickAction(let key) = id {
            quickActions.update(key) { $0.enabled = enabled }
        }
    }
    var commandKeywords: [String: String] = [:]
    static let defaultDisabledBuiltInCommands: Set<String> = ["ds", "yt", "bd", "hb", "zh", "xhs", "wb"]
    var disabledBuiltInCommands = Self.defaultDisabledBuiltInCommands
    /// Search commands (screen picker, tabs, categories…) stay enabled by default.
    var disabledSearchCommands: Set<String> = []
    var windowManagementEnabled = false
    var windowDragSnapEnabled = true
    var windowManagementShowInLauncher = true
    var windowGap = 0
    var windowScreenGap = 0
    var windowCycleMode: WindowCycleMode = .largerFirst
    var windowWrapsDisplays = true
    var windowKeepsProportions = true
    var windowMoveCreatesSpace = true
    // Custom (nil) can retain every key from a preset. Only explicit application selects a preset.
    var windowShortcutPreset: WindowShortcutPreset?
    var windowCommandHotKeys: [String: LauncherActionShortcut] = [:] {
        didSet {
            guard windowShortcutPreset != nil else { return }
            if oldValue.count != windowCommandHotKeys.count || oldValue.contains(where: { id, old in
                windowCommandHotKeys[id]?.hasSameKeys(as: old) != true
            }) {
                windowShortcutPreset = nil
            }
        }
    }
    var disabledWindowCommands: Set<String> = []
    var windowCommandAliases: [String: String] = [:]
    /// Master switch for all installed plugins.
    var pluginsEnabled = true
    /// Plugin command shortcuts keyed by plugin ID and command name.
    var pluginHotKeys: [String: LauncherActionShortcut] = [:]
    /// Optional global hotkey for the launcher plugin search panel.
    var pluginsHotKey: LauncherActionShortcut? = nil
    var contactsEnabled = true
    var snippetsEnabled = true
    var notepadEnabled = false
    var showNotepadMenuBarIcon = false
    var notepadHotKey: LauncherActionShortcut? = .defaultNotepad
    var snippetPreviewEnabled: Bool {
        get { snippetLayoutSettings["show_preview"] != "false" }
        set { snippetLayoutSettings["show_preview"] = String(newValue) }
    }
    var snippetLayoutSettings: [String: String] = [:]
    var snippetHotKeys: [String: LauncherActionShortcut] = [:]
    /// Global keyword auto-expansion for Snippets (default OFF; never installs CGEventTap while OFF).
    var snippetAutoExpandEnabled = false
    var windowRooms: [WindowRoom] = []
    var systemActionsEnabled = false
    var showSystemActionsMenuBarIcon = false
    /// Ordered `SystemActionID.rawValue` entries shown in the System Actions menu bar popover.
    /// `nil` means the user has not customized the list yet and uses `defaultSystemActionsMenuBarIDs`.
    var systemActionsMenuBarItems: [String]? = nil
    var disabledSystemActions: Set<String> = []
    var systemActionAliases: [String: String] = [:]
    var systemActionConfirmationOverrides: [String: Bool] = [:]
    var systemActionVolumeStep: Int = 10
    var systemActionExcludedApps: Set<String> = []
    var systemActionEjectScope: SystemActionEjectScope = .allRemovable
    var systemActionsNowPlayingEnabled = true
    var systemSettingsEnabled = false
    var disabledSystemSettings: Set<String> = []
    var systemSettingAliases: [String: String] = [:]
    var systemSettingHotKeys: [String: LauncherActionShortcut] = [:]
    var systemSettingsHotKey: LauncherActionShortcut? = nil
    // Legacy backup fields. These bindings are never registered while Script Commands is retired.
    var scriptAliases: [String: String] = [:]
    var scriptHotKeys: [String: LauncherActionShortcut] = [:]
    /// Launcher aliases, global hotkeys and launcher visibility for opening individual Settings pages, keyed by `SettingsTab.rawValue`.
    var settingsPageAliases: [String: String] = [:]
    var settingsPageHotKeys: [String: LauncherActionShortcut] = [:]
    var disabledSettingsPageCommands: Set<String> = []
    /// Optional global hotkey for foreground Application Menu Search (defaults to unset).
    var menuSearchHotKey: LauncherActionShortcut? = nil
    /// Optional global hotkeys for opening the three built-in panels directly (default to unset).
    var snippetsHotKey: LauncherActionShortcut? = nil
    var snippetCreateHotKey: LauncherActionShortcut?
    var snippetManageHotKey: LauncherActionShortcut?
    var windowManagementHotKey: LauncherActionShortcut? = nil
    var systemActionsHotKey: LauncherActionShortcut? = nil
    static let key = "app.preferences.v1"
    // Local onboarding state. Only a fresh install opts in, so even legacy users
    // who explicitly cleared every binding keep their existing setup undisturbed.
    static let shortcutBannerDismissedKey = "settings.shortcutBannerDismissed"

    /// Keep this check in SQLite so an older binary opening the same store cannot
    /// replace current settings with its defaults after failing to decode a newer enum.
    static func loadForLaunch(in store: LocalStore) throws -> Self {
        try store.db.transaction {
            try migrateBuiltInFeatures(in: store)
            guard let raw = try store.readSetting(key) else { throw CocoaError(.fileReadCorruptFile) }
            let preferences = try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
            // fileSearchEnabled is always encoded since Settings 2.0. Do not rewrite
            // untouched legacy rows just to add a marker.
            try store.db.execute("""
                CREATE TRIGGER IF NOT EXISTS prevent_preferences_downgrade
                BEFORE UPDATE OF value ON settings
                WHEN OLD.key = 'app.preferences.v1'
                  AND json_type(OLD.value, '$.fileSearchEnabled') IS NOT NULL
                  AND json_type(NEW.value, '$.fileSearchEnabled') IS NULL
                BEGIN
                    SELECT RAISE(ABORT, 'Incompatible Asky preferences writer');
                END;
                """)
            return preferences
        }
    }

    /// Run before the first settings write and before PluginManager takes its snapshot.
    static func migrateBuiltInFeatures(in store: LocalStore) throws {
        let marker = "migration.builtInFeatures.v2"
        guard try store.readSetting(marker) == nil else {
            // A pre-preset installation may never have edited its implicit shortcuts.
            if try store.readSetting(key) == nil {
                let legacy = try JSONEncoder().encode(Self(legacyShortcuts: true))
                try store.replaceSettings([(key, String(decoding: legacy, as: UTF8.self))])
            }
            return
        }
        let previous = "migration.builtInFeatures.v1"
        let installedKey = "plugins.installed"
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let existing = try store.readSetting(key)
        let installed = try store.readSetting(installedKey)
        var updates: [(key: String, value: String?)] = [(marker, "1"), (previous, "1")]
        if try existing != nil || installed != nil || store.readSetting(AppSettings.key) != nil || store.readSetting(previous) != nil {
            var prefs = try existing.map { try decoder.decode(Self.self, from: Data($0.utf8)) } ?? Self(legacyShortcuts: true)
            var records = try installed.map { try decoder.decode([InstalledPlugin].self, from: Data($0.utf8)) } ?? []
            let enabled = Set(records.filter(\.enabled).map(\.id))
            // Direct upgrades from the plugin era also need the first migration.
            if try store.readSetting(previous) == nil {
                prefs.snippetsEnabled = enabled.contains("asky-snippets")
                prefs.windowManagementEnabled = enabled.contains("asky-window-management")
                prefs.systemActionsEnabled = enabled.contains("asky-system-actions")
            }
            prefs.colorPickerEnabled = enabled.contains("asky-color-picker")
            prefs.browserSearchEnabled = enabled.contains("asky-chrome")
            updates.append((key, String(decoding: try encoder.encode(prefs), as: UTF8.self)))
            if records.contains(where: { PluginManifest.retiredIDs.contains($0.id) }) {
                records.removeAll { PluginManifest.retiredIDs.contains($0.id) }
                updates.append((installedKey, String(decoding: try encoder.encode(records), as: UTF8.self)))
            }
        } else {
            // Persist cleared slots atomically with the first-run marker, even if Settings never opens.
            updates.append((key, String(decoding: try encoder.encode(Self()), as: UTF8.self)))
            updates.append((shortcutBannerDismissedKey, "0"))
        }
        try store.replaceSettings(updates)
    }

    func activeSources(in enabled: Set<DataSourceID>) -> Set<DataSourceID> {
        enabled.subtracting(disabledFeatureSources)
    }

    var disabledFeatures: Set<AskyFeature> {
        Set(AskyFeature.allCases.filter { !self[keyPath: $0.enabledKey] })
    }

    var disabledFeatureSources: Set<DataSourceID> {
        Set(disabledFeatures.compactMap(\.source))
    }

    static let defaultWindowSearchHotKey = (code: UInt32(kVK_ANSI_W), modifiers: UInt32(controlKey | shiftKey), label: "⌃⇧ W")
    static let defaultClipboardHotKey = (code: UInt32(kVK_ANSI_C), modifiers: UInt32(controlKey | shiftKey), label: "⌃⇧ C")

    static let defaultVoiceInputHotKey = LauncherActionShortcut(
        code: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey), label: "⌃⇧ Space"
    )
    static let defaultAgentHotKey = (code: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | shiftKey), label: "⌃⇧ A")

    // Adding or renaming an unbound record must not count as recording a shortcut.
    func embeddedShortcutsDiffer(from other: Self) -> Bool {
        func bindings<T: Identifiable, Key: Equatable>(_ records: [T], _ key: KeyPath<T, Key?>) -> [T.ID: Key] {
            var result = [T.ID: Key]()
            for record in records { result[record.id] = record[keyPath: key] }
            return result
        }
        return (aliases != other.aliases && bindings(aliases, \.hotKey) != bindings(other.aliases, \.hotKey))
            || (windowRooms != other.windowRooms && bindings(windowRooms, \.hotKey) != bindings(other.windowRooms, \.hotKey))
            || (quickActions.actions != other.quickActions.actions &&
                bindings(quickActions.actions, \.shortcut) != bindings(other.quickActions.actions, \.shortcut))
    }

    var launcherHotKey: LauncherActionShortcut {
        .init(code: hotKeyCode, modifiers: hotKeyModifiers, label: hotKeyLabel)
    }

    var windowSearchHotKey: LauncherActionShortcut {
        .init(code: windowSearchHotKeyCode, modifiers: windowSearchHotKeyModifiers, label: windowSearchHotKeyLabel)
    }

    var clipboardHotKey: LauncherActionShortcut {
        .init(code: clipboardHotKeyCode, modifiers: clipboardHotKeyModifiers, label: clipboardHotKeyLabel)
    }

    var agentHotKey: LauncherActionShortcut {
        .init(code: agentHotKeyCode, modifiers: agentHotKeyModifiers, label: agentHotKeyLabel)
    }

    var windowTilingOptions: WindowTilingOptions {
        WindowTilingOptions(
            gap: windowGap, screenGap: windowScreenGap,
            cycle: windowCycleMode,
            wrapsDisplays: windowWrapsDisplays,
            keepsProportions: windowKeepsProportions,
            createsSpaceAtEnd: windowMoveCreatesSpace
        )
    }

    func windowHotKey(for command: WindowTilingCommandID) -> LauncherActionShortcut? {
        windowCommandHotKeys[command.rawValue]
    }

    var windowShortcutSpecs: [WindowTilingCommandID: WindowShortcutSpec] {
        var result: [WindowTilingCommandID: WindowShortcutSpec] = [:]
        for (raw, shortcut) in windowCommandHotKeys {
            guard let id = WindowTilingCommandID(rawValue: raw) else { continue }
            result[id] = WindowShortcutSpec(code: shortcut.code, modifiers: shortcut.modifiers, label: shortcut.label)
        }
        return result
    }

    func isWindowCommandVisibleInLauncher(_ command: WindowTilingCommandID) -> Bool {
        !disabledWindowCommands.contains(command.rawValue)
    }

    func windowCommandAlias(_ command: WindowTilingCommandID) -> String {
        windowCommandAliases[command.rawValue] ?? ""
    }

    var enabledWindowRooms: [WindowRoom] { windowRooms.filter(\.isEnabled) }

    func windowRoom(id: UUID) -> WindowRoom? {
        windowRooms.first { $0.id == id }
    }

    func enabledWindowRoom(id: UUID) -> WindowRoom? {
        guard let room = windowRoom(id: id), room.isEnabled else { return nil }
        return room
    }

    func windowRoomHotKey(for roomID: UUID) -> LauncherActionShortcut? {
        guard let spec = enabledWindowRoom(id: roomID)?.hotKey else { return nil }
        return LauncherActionShortcut(code: spec.code, modifiers: spec.modifiers, label: spec.label)
    }

    mutating func upsertWindowRoom(_ room: WindowRoom) {
        if let index = windowRooms.firstIndex(where: { $0.id == room.id }) {
            windowRooms[index] = room
        } else {
            windowRooms.append(room)
        }
    }

    mutating func removeWindowRoom(id: UUID) {
        windowRooms.removeAll { $0.id == id }
    }

    static let defaultSystemActionsMenuBarIDs: [SystemActionID] = [
        .hideDesktopIcons,
        .darkMode,
        .keepAwake,
        .bluetoothHeadphones,
        .focusMode,
        .nightShift,
        .screenSaver,
        .trueTone,
    ]

    /// System actions that can be triggered directly from the menu bar popover (excludes inline-argument commands).
    static var menuBarEligibleSystemActions: [SystemAction] {
        SystemActionCatalog.all.filter { !$0.acceptsVolumeArgument }
    }

    var resolvedSystemActionsMenuBarIDs: [SystemActionID] {
        guard let rawItems = systemActionsMenuBarItems else {
            return Self.defaultSystemActionsMenuBarIDs
        }
        var seen: Set<SystemActionID> = []
        return rawItems.compactMap { raw in
            guard let id = SystemActionID(rawValue: raw),
                  !SystemActionCatalog.action(for: id).acceptsVolumeArgument,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }

    var resolvedSystemActionsMenuBarActions: [SystemAction] {
        resolvedSystemActionsMenuBarIDs.map(SystemActionCatalog.action(for:))
    }

    func isSystemActionEnabled(_ action: SystemActionID) -> Bool {
        !disabledSystemActions.contains(action.rawValue)
    }

    func systemActionAlias(_ action: SystemActionID) -> String {
        systemActionAliases[action.rawValue] ?? ""
    }

    func systemActionRequiresConfirmation(_ action: SystemAction) -> Bool {
        guard action.supportsConfirmationToggle else { return action.needsConfirmation }
        return systemActionConfirmationOverrides[action.id.rawValue] ?? action.needsConfirmation
    }

    func systemActionExecutionOptions(volumePercent: Int? = nil) -> SystemActionExecutionOptions {
        SystemActionExecutionOptions(
            volumePercent: volumePercent,
            volumeStep: systemActionVolumeStep,
            excludedBundleIdentifiers: systemActionExcludedApps,
            ejectScope: systemActionEjectScope
        )
    }

    var disabledSystemActionIDs: Set<SystemActionID> {
        Set(disabledSystemActions.compactMap(SystemActionID.init(rawValue:)))
    }

    var systemActionAliasMap: [SystemActionID: String] {
        var result: [SystemActionID: String] = [:]
        for (raw, value) in systemActionAliases {
            guard let id = SystemActionID(rawValue: raw) else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { result[id] = trimmed }
        }
        return result
    }

    func isSystemSettingEnabled(_ id: SystemSettingID) -> Bool {
        !disabledSystemSettings.contains(id.rawValue)
    }

    func systemSettingAlias(_ id: SystemSettingID) -> String {
        systemSettingAliases[id.rawValue] ?? ""
    }

    func systemSettingHotKey(_ id: SystemSettingID) -> LauncherActionShortcut? {
        systemSettingHotKeys[id.rawValue]
    }

    var disabledSystemSettingIDs: Set<SystemSettingID> {
        Set(disabledSystemSettings.compactMap(SystemSettingID.init(rawValue:)))
    }

    var systemSettingAliasMap: [SystemSettingID: String] {
        var result: [SystemSettingID: String] = [:]
        for (raw, value) in systemSettingAliases {
            guard let id = SystemSettingID(rawValue: raw) else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { result[id] = trimmed }
        }
        return result
    }

    enum CodingKeys: String, CodingKey {
        case fileSearchEnabled, terminalEnabled
        case folderBackspaceBehavior, showFilesInRootSearch, launcherWindowMode, launcherPopToRootBehavior, launcherInputSourceID
        case colorPickerEnabled, browserSearchEnabled, screenColorFormat
        case screenshotBeautifySettings, screenshotEnabled, screenshotExportFormat, screenshotSaveDirectoryPath
        case screenshotDefaultAction, screenshotIncludeWindowShadow, screenshotIncludeCursor
        case screenshotShowPreviewOverlay, screenshotPreviewPosition, screenshotPreviewAutoDismissSeconds
        case defaultCurrencyCode, defaultTimeZoneIdentifier, useNumberGroupingSeparator
        case searchCommandHotKeys, terminalHotKey, systemActionHotKeys, quicklinkHotKeys, calculationHotKeys
        case brandColor, agentAvatar, customAgentAvatar, appearance, showMenuBarIcon, showDockIcon
        case hasInitializedLoginItem, liquidGlass, automaticUpdates, language, provider
        case hotKeyCode, hotKeyModifiers, hotKeyLabel
        case windowSearchHotKeyCode, windowSearchHotKeyModifiers, windowSearchHotKeyLabel
        case clipboardHotKeyCode, clipboardHotKeyModifiers, clipboardHotKeyLabel
        case voiceModel, voiceInputEnabled, voiceInputHotKey, voiceGlowStyle
        case agentHotKeyCode, agentHotKeyModifiers, agentHotKeyLabel
        case applicationHotKeyMode, addedApplicationPaths
        case revealInFinderHotKey, copyPathHotKey, localShortcuts, aliases, applicationHotKeys
        case hiddenApplicationPaths, hiddenShortcutNames, quickActions, quicklinks, commandKeywords, disabledRecords
        case disabledBuiltInCommands, disabledSearchCommands
        case windowManagementEnabled, windowDragSnapEnabled, windowManagementShowInLauncher, windowGap, windowScreenGap, windowCycleMode
        case windowWrapsDisplays, windowKeepsProportions, windowMoveCreatesSpace, windowCommandHotKeys, windowShortcutPreset, disabledWindowCommands
        case windowCommandAliases, pluginsEnabled, pluginHotKeys, pluginsHotKey
        case contactsEnabled, snippetsEnabled, notepadEnabled, showNotepadMenuBarIcon, notepadHotKey
        case snippetLayoutSettings, snippetHotKeys, snippetAutoExpandEnabled, windowRooms
        case systemActionsEnabled, showSystemActionsMenuBarIcon, systemActionsMenuBarItems
        case disabledSystemActions, systemActionAliases
        case systemActionConfirmationOverrides, systemActionVolumeStep, systemActionExcludedApps
        case systemActionEjectScope, systemActionsNowPlayingEnabled
        case systemSettingsEnabled, disabledSystemSettings, systemSettingAliases
        case systemSettingHotKeys, systemSettingsHotKey
        case scriptAliases, scriptHotKeys
        case settingsPageAliases, settingsPageHotKeys, disabledSettingsPageCommands
        case menuSearchHotKey, snippetsHotKey, snippetCreateHotKey, snippetManageHotKey
        case windowManagementHotKey, systemActionsHotKey
    }

    init(legacyShortcuts: Bool = false) {
        guard !legacyShortcuts else { return }
        for slot in RecommendedShortcuts.globalSlots {
            slot.write(.unassignedGlobal, into: &self)
        }
        notepadHotKey = nil
    }

    // Saved preferences from older builds lack newer fields; fill defaults instead of discarding everything.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SettingsPreferences(legacyShortcuts: true)
        folderBackspaceBehavior = try c.decodeIfPresent(FolderBackspaceBehavior.self, forKey: .folderBackspaceBehavior) ?? d.folderBackspaceBehavior
        fileSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .fileSearchEnabled) ?? d.fileSearchEnabled
        terminalEnabled = try c.decodeIfPresent(Bool.self, forKey: .terminalEnabled) ?? d.terminalEnabled
        showFilesInRootSearch = try c.decodeIfPresent(Bool.self, forKey: .showFilesInRootSearch) ?? d.showFilesInRootSearch
        launcherWindowMode = try c.decodeIfPresent(LauncherWindowMode.self, forKey: .launcherWindowMode) ?? d.launcherWindowMode
        launcherPopToRootBehavior = try c.decodeIfPresent(LauncherPopToRootBehavior.self, forKey: .launcherPopToRootBehavior) ?? d.launcherPopToRootBehavior
        launcherInputSourceID = try c.decodeIfPresent(String.self, forKey: .launcherInputSourceID)
        colorPickerEnabled = try c.decodeIfPresent(Bool.self, forKey: .colorPickerEnabled) ?? d.colorPickerEnabled
        let beautify = try c.decodeIfPresent(ScreenshotBeautifySettings.self, forKey: .screenshotBeautifySettings)
        screenshotBeautifySettings = beautify?.preferredStyle ?? d.screenshotBeautifySettings
        screenshotEnabled = try c.decodeIfPresent(Bool.self, forKey: .screenshotEnabled) ?? d.screenshotEnabled
        screenshotExportFormat = try c.decodeIfPresent(ScreenshotExportFormat.self, forKey: .screenshotExportFormat) ?? d.screenshotExportFormat
        screenshotSaveDirectoryPath = try c.decodeIfPresent(String.self, forKey: .screenshotSaveDirectoryPath)
        screenshotDefaultAction = try c.decodeIfPresent(ScreenshotDefaultAction.self, forKey: .screenshotDefaultAction) ?? d.screenshotDefaultAction
        screenshotIncludeWindowShadow = try c.decodeIfPresent(Bool.self, forKey: .screenshotIncludeWindowShadow) ?? d.screenshotIncludeWindowShadow
        screenshotIncludeCursor = try c.decodeIfPresent(Bool.self, forKey: .screenshotIncludeCursor) ?? d.screenshotIncludeCursor
        let showPreview = try c.decodeIfPresent(Bool.self, forKey: .screenshotShowPreviewOverlay) ?? d.screenshotShowPreviewOverlay
        screenshotPreviewPosition = try c.decodeIfPresent(ScreenshotPreviewPosition.self, forKey: .screenshotPreviewPosition)
            ?? (showPreview ? .bottomLeft : .off)
        screenshotShowPreviewOverlay = screenshotPreviewPosition.isEnabled
        screenshotPreviewAutoDismissSeconds = try c.decodeIfPresent(Double.self, forKey: .screenshotPreviewAutoDismissSeconds) ?? d.screenshotPreviewAutoDismissSeconds
        browserSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .browserSearchEnabled) ?? d.browserSearchEnabled
        let savedFormat = try c.decodeIfPresent(String.self, forKey: .screenColorFormat)
        screenColorFormat = savedFormat.flatMap(ScreenColorFormat.init(rawValue:)) ?? d.screenColorFormat
        let savedCurrency = try c.decodeIfPresent(String.self, forKey: .defaultCurrencyCode)
        defaultCurrencyCode = savedCurrency.map(CurrencyPresentation.normalizedCode) ?? d.defaultCurrencyCode
        let savedTimeZone = try c.decodeIfPresent(String.self, forKey: .defaultTimeZoneIdentifier)
        defaultTimeZoneIdentifier = savedTimeZone.map(TimeZonePresentation.normalizedIdentifier) ?? d.defaultTimeZoneIdentifier
        searchCommandHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .searchCommandHotKeys)
        terminalHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .terminalHotKey)
        systemActionHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .systemActionHotKeys)
        quicklinkHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .quicklinkHotKeys)
        calculationHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .calculationHotKeys) ?? [:]
        useNumberGroupingSeparator = try c.decodeIfPresent(Bool.self, forKey: .useNumberGroupingSeparator) ?? d.useNumberGroupingSeparator
        brandColor = try c.decodeIfPresent(String.self, forKey: .brandColor) ?? d.brandColor
        agentAvatar = try c.decodeIfPresent(String.self, forKey: .agentAvatar) ?? d.agentAvatar
        customAgentAvatar = try c.decodeIfPresent(AgentAvatarImage.self, forKey: .customAgentAvatar)
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? d.appearance
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? d.showMenuBarIcon
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? d.showDockIcon
        // Existing installations retain their system login-item choice.
        hasInitializedLoginItem = try c.decodeIfPresent(Bool.self, forKey: .hasInitializedLoginItem) ?? true
        liquidGlass = try c.decodeIfPresent(Bool.self, forKey: .liquidGlass) ?? d.liquidGlass
        automaticUpdates = try c.decodeIfPresent(Bool.self, forKey: .automaticUpdates) ?? d.automaticUpdates
        let savedLanguage = try c.decodeIfPresent(String.self, forKey: .language)
        language = savedLanguage.flatMap(ApplicationLanguage.init(rawValue:)) ?? .system
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? d.provider
        hotKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .hotKeyCode) ?? d.hotKeyCode
        hotKeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .hotKeyModifiers) ?? d.hotKeyModifiers
        hotKeyLabel = try c.decodeIfPresent(String.self, forKey: .hotKeyLabel) ?? d.hotKeyLabel
        windowSearchHotKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .windowSearchHotKeyCode) ?? d.windowSearchHotKeyCode
        windowSearchHotKeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .windowSearchHotKeyModifiers) ?? d.windowSearchHotKeyModifiers
        windowSearchHotKeyLabel = try c.decodeIfPresent(String.self, forKey: .windowSearchHotKeyLabel) ?? d.windowSearchHotKeyLabel
        clipboardHotKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .clipboardHotKeyCode) ?? d.clipboardHotKeyCode
        clipboardHotKeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .clipboardHotKeyModifiers) ?? d.clipboardHotKeyModifiers
        clipboardHotKeyLabel = try c.decodeIfPresent(String.self, forKey: .clipboardHotKeyLabel) ?? d.clipboardHotKeyLabel
        voiceModel = try c.decodeIfPresent(VoiceModelSettings.self, forKey: .voiceModel) ?? d.voiceModel
        voiceGlowStyle = try c.decodeIfPresent(String.self, forKey: .voiceGlowStyle).flatMap(VoiceGlowStyle.init(rawValue:)) ?? d.voiceGlowStyle
        voiceInputEnabled = try c.decodeIfPresent(Bool.self, forKey: .voiceInputEnabled) ?? d.voiceInputEnabled
        voiceInputHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .voiceInputHotKey) ?? d.voiceInputHotKey
        agentHotKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .agentHotKeyCode) ?? d.agentHotKeyCode
        agentHotKeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .agentHotKeyModifiers) ?? d.agentHotKeyModifiers
        agentHotKeyLabel = try c.decodeIfPresent(String.self, forKey: .agentHotKeyLabel) ?? d.agentHotKeyLabel
        revealInFinderHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .revealInFinderHotKey) ?? d.revealInFinderHotKey
        copyPathHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .copyPathHotKey) ?? d.copyPathHotKey
        localShortcuts = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .localShortcuts) ?? [:]
        aliases = try c.decodeIfPresent([LauncherAlias].self, forKey: .aliases) ?? d.aliases
        applicationHotKeyMode = try c.decodeIfPresent(ApplicationHotKeyMode.self, forKey: .applicationHotKeyMode) ?? .toggleVisibility
        addedApplicationPaths = try c.decodeIfPresent(Set<String>.self, forKey: .addedApplicationPaths) ?? []
        applicationHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .applicationHotKeys) ?? [:]
        hiddenShortcutNames = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenShortcutNames) ?? []
        hiddenApplicationPaths = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenApplicationPaths) ?? []
        quickActions = try c.decodeIfPresent(QuickActionSettings.self, forKey: .quickActions) ?? QuickActionSettings()
        disabledRecords = try c.decodeIfPresent(Set<RecordID>.self, forKey: .disabledRecords) ?? []
        for index in quickActions.actions.indices {
            let id = quickActions.actions[index].id
            quickActions.actions[index].enabled = !disabledRecords.contains(.quickAction(id))
        }
        quicklinks = try c.decodeIfPresent([Quicklink].self, forKey: .quicklinks) ?? d.quicklinks
        commandKeywords = try c.decodeIfPresent([String: String].self, forKey: .commandKeywords) ?? [:]
        disabledBuiltInCommands = try c.decodeIfPresent(Set<String>.self, forKey: .disabledBuiltInCommands) ?? d.disabledBuiltInCommands
        disabledSearchCommands = try c.decodeIfPresent(Set<String>.self, forKey: .disabledSearchCommands) ?? d.disabledSearchCommands
        commandKeywords.removeValue(forKey: "quickActions")
        disabledSearchCommands.remove("quickActions")
        windowManagementEnabled = try c.decodeIfPresent(Bool.self, forKey: .windowManagementEnabled) ?? d.windowManagementEnabled
        windowDragSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .windowDragSnapEnabled) ?? d.windowDragSnapEnabled
        windowManagementShowInLauncher = try c.decodeIfPresent(Bool.self, forKey: .windowManagementShowInLauncher) ?? d.windowManagementShowInLauncher
        let savedGap = try c.decodeIfPresent(Int.self, forKey: .windowGap) ?? d.windowGap
        windowGap = min(max(savedGap, WindowTilingEngine.gapRange.lowerBound), WindowTilingEngine.gapRange.upperBound)
        // Previously the window gap also controlled the screen inset.
        let edge = try c.decodeIfPresent(Int.self, forKey: .windowScreenGap) ?? windowGap
        windowScreenGap = min(max(edge, 0), WindowTilingEngine.gapRange.upperBound)
        windowCycleMode = try c.decodeIfPresent(WindowCycleMode.self, forKey: .windowCycleMode) ?? d.windowCycleMode
        windowWrapsDisplays = try c.decodeIfPresent(Bool.self, forKey: .windowWrapsDisplays) ?? d.windowWrapsDisplays
        windowKeepsProportions = try c.decodeIfPresent(Bool.self, forKey: .windowKeepsProportions) ?? d.windowKeepsProportions
        windowMoveCreatesSpace = try c.decodeIfPresent(Bool.self, forKey: .windowMoveCreatesSpace) ?? d.windowMoveCreatesSpace
        windowCommandHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .windowCommandHotKeys) ?? [:]
        disabledWindowCommands = try c.decodeIfPresent(Set<String>.self, forKey: .disabledWindowCommands) ?? []
        windowCommandAliases = try c.decodeIfPresent([String: String].self, forKey: .windowCommandAliases) ?? [:]
        pluginsEnabled = try c.decodeIfPresent(Bool.self, forKey: .pluginsEnabled) ?? d.pluginsEnabled
        pluginHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .pluginHotKeys) ?? [:]
        pluginsHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .pluginsHotKey) ?? d.pluginsHotKey
        contactsEnabled = try c.decodeIfPresent(Bool.self, forKey: .contactsEnabled) ?? d.contactsEnabled
        snippetsEnabled = try c.decodeIfPresent(Bool.self, forKey: .snippetsEnabled) ?? d.snippetsEnabled
        notepadEnabled = try c.decodeIfPresent(Bool.self, forKey: .notepadEnabled) ?? d.notepadEnabled
        showNotepadMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showNotepadMenuBarIcon) ?? d.showNotepadMenuBarIcon
        if c.contains(.notepadHotKey) {
            notepadHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .notepadHotKey)
        } else {
            notepadHotKey = d.notepadHotKey
        }
        snippetLayoutSettings = try c.decodeIfPresent([String: String].self, forKey: .snippetLayoutSettings) ?? [:]
        snippetHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .snippetHotKeys) ?? [:]
        snippetAutoExpandEnabled = try c.decodeIfPresent(Bool.self, forKey: .snippetAutoExpandEnabled) ?? d.snippetAutoExpandEnabled
        windowRooms = try c.decodeIfPresent([WindowRoom].self, forKey: .windowRooms) ?? []
        systemActionsEnabled = try c.decodeIfPresent(Bool.self, forKey: .systemActionsEnabled) ?? d.systemActionsEnabled
        showSystemActionsMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showSystemActionsMenuBarIcon) ?? d.showSystemActionsMenuBarIcon
        if c.contains(.systemActionsMenuBarItems) {
            systemActionsMenuBarItems = try c.decodeIfPresent([String].self, forKey: .systemActionsMenuBarItems)
        } else {
            systemActionsMenuBarItems = d.systemActionsMenuBarItems
        }
        disabledSystemActions = try c.decodeIfPresent(Set<String>.self, forKey: .disabledSystemActions) ?? []
        systemActionAliases = try c.decodeIfPresent([String: String].self, forKey: .systemActionAliases) ?? [:]
        systemActionConfirmationOverrides = try c.decodeIfPresent([String: Bool].self, forKey: .systemActionConfirmationOverrides) ?? [:]
        let savedStep = try c.decodeIfPresent(Int.self, forKey: .systemActionVolumeStep) ?? d.systemActionVolumeStep
        systemActionVolumeStep = min(max(savedStep, 1), 50)
        systemActionExcludedApps = try c.decodeIfPresent(Set<String>.self, forKey: .systemActionExcludedApps) ?? []
        systemActionEjectScope = try c.decodeIfPresent(SystemActionEjectScope.self, forKey: .systemActionEjectScope) ?? d.systemActionEjectScope
        systemActionsNowPlayingEnabled = try c.decodeIfPresent(Bool.self, forKey: .systemActionsNowPlayingEnabled) ?? d.systemActionsNowPlayingEnabled
        systemSettingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .systemSettingsEnabled) ?? d.systemSettingsEnabled
        disabledSystemSettings = try c.decodeIfPresent(Set<String>.self, forKey: .disabledSystemSettings) ?? []
        systemSettingAliases = try c.decodeIfPresent([String: String].self, forKey: .systemSettingAliases) ?? [:]
        systemSettingHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .systemSettingHotKeys) ?? [:]
        systemSettingsHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .systemSettingsHotKey) ?? d.systemSettingsHotKey
        scriptAliases = try c.decodeIfPresent([String: String].self, forKey: .scriptAliases) ?? [:]
        scriptHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .scriptHotKeys) ?? [:]
        settingsPageAliases = try c.decodeIfPresent([String: String].self, forKey: .settingsPageAliases) ?? [:]
        settingsPageHotKeys = try c.decodeIfPresent([String: LauncherActionShortcut].self, forKey: .settingsPageHotKeys) ?? [:]
        disabledSettingsPageCommands = try c.decodeIfPresent(Set<String>.self, forKey: .disabledSettingsPageCommands) ?? []
        menuSearchHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .menuSearchHotKey) ?? d.menuSearchHotKey
        snippetCreateHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .snippetCreateHotKey)
        snippetManageHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .snippetManageHotKey)
        snippetsHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .snippetsHotKey) ?? d.snippetsHotKey
        windowManagementHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .windowManagementHotKey) ?? d.windowManagementHotKey
        systemActionsHotKey = try c.decodeIfPresent(LauncherActionShortcut.self, forKey: .systemActionsHotKey) ?? d.systemActionsHotKey
        migrateRetiredDisplaySearchCommands()
        if let raw = try c.decodeIfPresent(String.self, forKey: .windowShortcutPreset),
           let preset = WindowShortcutPreset(rawValue: raw),
           WindowShortcutPreset.matching(windowShortcutSpecs) == preset {
            windowShortcutPreset = preset
        }
        // Move saved legacy defaults without overwriting custom bindings or creating conflicts.
        if let saved = localShortcuts[LocalShortcutAction.askAI.rawValue],
           saved.code == 36, [UInt32(256), UInt32(4096)].contains(saved.modifiers) {
            _ = setShortcut(.askAI, LocalShortcutAction.askAI.defaultShortcut)
        }
        if revealInFinderHotKey.hasSameKeys(as: .init(code: UInt32(kVK_Return), modifiers: UInt32(cmdKey), label: "")) {
            _ = setShortcut(.reveal, .revealInFinder)
        }
    }

    /// The display moves once had a duplicate search command. Carry custom bindings over to the window command.
    mutating func migrateRetiredDisplaySearchCommands() {
        for (legacy, raw) in AskyCommandLink.retiredDisplayCommandIDs {
            guard let command = WindowTilingCommandID(rawValue: raw) else { continue }
            disabledSearchCommands.remove(legacy)
            if let trigger = commandKeywords.removeValue(forKey: legacy)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trigger.isEmpty, windowCommandAliases[raw] == nil,
               trigger.caseInsensitiveCompare(WindowTilingCatalog.defaultAliases[command] ?? "") != .orderedSame {
                windowCommandAliases[raw] = trigger
            }
            if let shortcut = searchCommandHotKeys?.removeValue(forKey: legacy), windowCommandHotKeys[raw] == nil,
               !windowCommandHotKeys.values.contains(where: { $0.hasSameKeys(as: shortcut) }) {
                windowCommandHotKeys[raw] = shortcut
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(folderBackspaceBehavior, forKey: .folderBackspaceBehavior)
        try c.encode(fileSearchEnabled, forKey: .fileSearchEnabled)
        try c.encode(terminalEnabled, forKey: .terminalEnabled)
        try c.encode(showFilesInRootSearch, forKey: .showFilesInRootSearch)
        try c.encode(launcherWindowMode, forKey: .launcherWindowMode)
        try c.encode(launcherPopToRootBehavior, forKey: .launcherPopToRootBehavior)
        try c.encodeIfPresent(launcherInputSourceID, forKey: .launcherInputSourceID)
        try c.encode(colorPickerEnabled, forKey: .colorPickerEnabled)
        try c.encode(screenshotBeautifySettings.preferredStyle, forKey: .screenshotBeautifySettings)
        try c.encode(screenshotEnabled, forKey: .screenshotEnabled)
        try c.encode(screenshotExportFormat, forKey: .screenshotExportFormat)
        try c.encodeIfPresent(screenshotSaveDirectoryPath, forKey: .screenshotSaveDirectoryPath)
        try c.encode(screenshotDefaultAction, forKey: .screenshotDefaultAction)
        try c.encode(screenshotIncludeWindowShadow, forKey: .screenshotIncludeWindowShadow)
        try c.encode(screenshotIncludeCursor, forKey: .screenshotIncludeCursor)
        try c.encode(screenshotPreviewPosition, forKey: .screenshotPreviewPosition)
        try c.encode(screenshotPreviewPosition.isEnabled, forKey: .screenshotShowPreviewOverlay)
        try c.encode(screenshotPreviewAutoDismissSeconds, forKey: .screenshotPreviewAutoDismissSeconds)
        try c.encode(browserSearchEnabled, forKey: .browserSearchEnabled)
        try c.encode(screenColorFormat, forKey: .screenColorFormat)
        try c.encode(defaultCurrencyCode, forKey: .defaultCurrencyCode)
        try c.encode(defaultTimeZoneIdentifier, forKey: .defaultTimeZoneIdentifier)
        try c.encode(useNumberGroupingSeparator, forKey: .useNumberGroupingSeparator)
        try c.encodeIfPresent(searchCommandHotKeys, forKey: .searchCommandHotKeys)
        try c.encodeIfPresent(terminalHotKey, forKey: .terminalHotKey)
        try c.encodeIfPresent(systemActionHotKeys, forKey: .systemActionHotKeys)
        try c.encodeIfPresent(quicklinkHotKeys, forKey: .quicklinkHotKeys)
        try c.encode(calculationHotKeys, forKey: .calculationHotKeys)
        try c.encode(brandColor, forKey: .brandColor)
        try c.encode(agentAvatar, forKey: .agentAvatar)
        try c.encodeIfPresent(customAgentAvatar, forKey: .customAgentAvatar)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(showMenuBarIcon, forKey: .showMenuBarIcon)
        try c.encode(showDockIcon, forKey: .showDockIcon)
        try c.encode(hasInitializedLoginItem, forKey: .hasInitializedLoginItem)
        try c.encode(liquidGlass, forKey: .liquidGlass)
        try c.encode(automaticUpdates, forKey: .automaticUpdates)
        try c.encode(language, forKey: .language)
        try c.encode(provider, forKey: .provider)
        try c.encode(hotKeyCode, forKey: .hotKeyCode)
        try c.encode(hotKeyModifiers, forKey: .hotKeyModifiers)
        try c.encode(hotKeyLabel, forKey: .hotKeyLabel)
        try c.encode(windowSearchHotKeyCode, forKey: .windowSearchHotKeyCode)
        try c.encode(windowSearchHotKeyModifiers, forKey: .windowSearchHotKeyModifiers)
        try c.encode(windowSearchHotKeyLabel, forKey: .windowSearchHotKeyLabel)
        try c.encode(clipboardHotKeyCode, forKey: .clipboardHotKeyCode)
        try c.encode(clipboardHotKeyModifiers, forKey: .clipboardHotKeyModifiers)
        try c.encode(clipboardHotKeyLabel, forKey: .clipboardHotKeyLabel)
        try c.encode(voiceModel, forKey: .voiceModel)
        try c.encode(voiceGlowStyle, forKey: .voiceGlowStyle)
        try c.encode(voiceInputEnabled, forKey: .voiceInputEnabled)
        try c.encode(voiceInputHotKey, forKey: .voiceInputHotKey)
        try c.encode(agentHotKeyCode, forKey: .agentHotKeyCode)
        try c.encode(agentHotKeyModifiers, forKey: .agentHotKeyModifiers)
        try c.encode(agentHotKeyLabel, forKey: .agentHotKeyLabel)
        try c.encode(revealInFinderHotKey, forKey: .revealInFinderHotKey)
        try c.encode(copyPathHotKey, forKey: .copyPathHotKey)
        try c.encode(localShortcuts, forKey: .localShortcuts)
        try c.encode(aliases, forKey: .aliases)
        try c.encode(applicationHotKeyMode, forKey: .applicationHotKeyMode)
        try c.encode(addedApplicationPaths.sorted(), forKey: .addedApplicationPaths)
        try c.encode(applicationHotKeys, forKey: .applicationHotKeys)
        try c.encode(hiddenApplicationPaths, forKey: .hiddenApplicationPaths)
        try c.encode(hiddenShortcutNames, forKey: .hiddenShortcutNames)
        try c.encode(quickActions, forKey: .quickActions)
        try c.encode(quicklinks, forKey: .quicklinks)
        try c.encode(disabledRecords, forKey: .disabledRecords)
        try c.encode(commandKeywords, forKey: .commandKeywords)
        try c.encode(disabledBuiltInCommands, forKey: .disabledBuiltInCommands)
        try c.encode(disabledSearchCommands, forKey: .disabledSearchCommands)
        try c.encode(windowManagementEnabled, forKey: .windowManagementEnabled)
        try c.encode(windowDragSnapEnabled, forKey: .windowDragSnapEnabled)
        try c.encode(windowManagementShowInLauncher, forKey: .windowManagementShowInLauncher)
        try c.encode(windowGap, forKey: .windowGap)
        try c.encode(windowScreenGap, forKey: .windowScreenGap)
        try c.encode(windowCycleMode, forKey: .windowCycleMode)
        try c.encode(windowWrapsDisplays, forKey: .windowWrapsDisplays)
        try c.encode(windowKeepsProportions, forKey: .windowKeepsProportions)
        try c.encode(windowMoveCreatesSpace, forKey: .windowMoveCreatesSpace)
        try c.encode(windowCommandHotKeys, forKey: .windowCommandHotKeys)
        try c.encodeIfPresent(windowShortcutPreset?.rawValue, forKey: .windowShortcutPreset)
        try c.encode(disabledWindowCommands, forKey: .disabledWindowCommands)
        try c.encode(windowCommandAliases, forKey: .windowCommandAliases)
        try c.encode(pluginsEnabled, forKey: .pluginsEnabled)
        try c.encode(pluginHotKeys, forKey: .pluginHotKeys)
        try c.encodeIfPresent(pluginsHotKey, forKey: .pluginsHotKey)
        try c.encode(contactsEnabled, forKey: .contactsEnabled)
        try c.encode(snippetsEnabled, forKey: .snippetsEnabled)
        try c.encode(notepadEnabled, forKey: .notepadEnabled)
        try c.encode(showNotepadMenuBarIcon, forKey: .showNotepadMenuBarIcon)
        // Encode explicit null when cleared so missing keys in older configs still load the default.
        if let notepadHotKey {
            try c.encode(notepadHotKey, forKey: .notepadHotKey)
        } else {
            try c.encodeNil(forKey: .notepadHotKey)
        }
        try c.encode(snippetLayoutSettings, forKey: .snippetLayoutSettings)
        try c.encode(snippetHotKeys, forKey: .snippetHotKeys)
        try c.encode(snippetAutoExpandEnabled, forKey: .snippetAutoExpandEnabled)
        try c.encode(windowRooms, forKey: .windowRooms)
        try c.encode(systemActionsEnabled, forKey: .systemActionsEnabled)
        try c.encode(showSystemActionsMenuBarIcon, forKey: .showSystemActionsMenuBarIcon)
        if let systemActionsMenuBarItems {
            try c.encode(systemActionsMenuBarItems, forKey: .systemActionsMenuBarItems)
        } else {
            try c.encodeNil(forKey: .systemActionsMenuBarItems)
        }
        try c.encode(disabledSystemActions, forKey: .disabledSystemActions)
        try c.encode(systemActionAliases, forKey: .systemActionAliases)
        try c.encode(systemActionConfirmationOverrides, forKey: .systemActionConfirmationOverrides)
        try c.encode(systemActionVolumeStep, forKey: .systemActionVolumeStep)
        try c.encode(systemActionExcludedApps, forKey: .systemActionExcludedApps)
        try c.encode(systemActionEjectScope, forKey: .systemActionEjectScope)
        try c.encode(systemActionsNowPlayingEnabled, forKey: .systemActionsNowPlayingEnabled)
        try c.encode(systemSettingsEnabled, forKey: .systemSettingsEnabled)
        try c.encode(disabledSystemSettings, forKey: .disabledSystemSettings)
        try c.encode(systemSettingAliases, forKey: .systemSettingAliases)
        try c.encode(systemSettingHotKeys, forKey: .systemSettingHotKeys)
        try c.encodeIfPresent(systemSettingsHotKey, forKey: .systemSettingsHotKey)
        try c.encode(scriptAliases, forKey: .scriptAliases)
        try c.encode(scriptHotKeys, forKey: .scriptHotKeys)
        try c.encode(settingsPageAliases, forKey: .settingsPageAliases)
        try c.encode(settingsPageHotKeys, forKey: .settingsPageHotKeys)
        try c.encode(disabledSettingsPageCommands, forKey: .disabledSettingsPageCommands)
        try c.encodeIfPresent(menuSearchHotKey, forKey: .menuSearchHotKey)
        try c.encodeIfPresent(snippetsHotKey, forKey: .snippetsHotKey)
        try c.encodeIfPresent(snippetCreateHotKey, forKey: .snippetCreateHotKey)
        try c.encodeIfPresent(snippetManageHotKey, forKey: .snippetManageHotKey)
        try c.encodeIfPresent(windowManagementHotKey, forKey: .windowManagementHotKey)
        try c.encodeIfPresent(systemActionsHotKey, forKey: .systemActionsHotKey)
    }

    var savedApplicationPaths: Set<String> {
        hiddenApplicationPaths.union(applicationHotKeys.keys).union(addedApplicationPaths)
            .union(aliases.compactMap { $0.kind == "app" ? $0.target : nil })
    }

    static func normalizedApplicationPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    func isAliasEnabled(_ item: LauncherAlias) -> Bool {
        guard !item.alias.isEmpty else { return false }
        switch item.kind {
        case "app": return !isApplicationHidden(path: item.target)
        case "shortcut": return !hiddenShortcutNames.contains(item.target)
        default: return true
        }
    }

    func hasApplicationAlias(forPath path: String) -> Bool {
        let normalized = Self.normalizedApplicationPath(path)
        return aliases.contains {
            $0.kind == "app" && ($0.target == path || Self.normalizedApplicationPath($0.target) == normalized)
        }
    }

    func applicationHotKey(forPath path: String) -> LauncherActionShortcut? {
        if let direct = applicationHotKeys[path] { return direct }
        let normalized = Self.normalizedApplicationPath(path)
        if let hit = applicationHotKeys[normalized] { return hit }
        return applicationHotKeys.first { Self.normalizedApplicationPath($0.key) == normalized }?.value
    }

    mutating func setApplicationHotKey(_ shortcut: LauncherActionShortcut?, forPath path: String) {
        let normalized = Self.normalizedApplicationPath(path)
        let matchingKeys = applicationHotKeys.keys.filter {
            $0 == path || Self.normalizedApplicationPath($0) == normalized
        }
        for key in matchingKeys {
            applicationHotKeys.removeValue(forKey: key)
        }
        if let shortcut {
            applicationHotKeys[path] = shortcut
        }
    }

    func isApplicationHidden(path: String) -> Bool {
        guard !hiddenApplicationPaths.isEmpty else { return false }
        if hiddenApplicationPaths.contains(path) { return true }
        let normalized = Self.normalizedApplicationPath(path)
        return hiddenApplicationPaths.contains(normalized)
            || hiddenApplicationPaths.contains { Self.normalizedApplicationPath($0) == normalized }
    }

    mutating func hideApplication(path: String) {
        hiddenApplicationPaths.insert(path)
    }

    mutating func unhideApplication(path: String) {
        let normalized = Self.normalizedApplicationPath(path)
        hiddenApplicationPaths = hiddenApplicationPaths.filter {
            $0 != path && Self.normalizedApplicationPath($0) != normalized
        }
    }
}

/// Local launcher actions share the recorder's Carbon representation, without global registration.
struct LauncherActionShortcut: Codable, Equatable, Sendable {
    var code: UInt32
    var modifiers: UInt32
    var label: String

    // The original global slots store a nonoptional code. Missing keys load the factory
    // binding, so an explicitly cleared slot needs a code outside the hardware key range.
    static let unassignedGlobal = Self(code: .max, modifiers: 0, label: "")

    static let revealInFinder = Self(code: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey), label: "⌘ F")
    static let copyPath = Self(code: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey | cmdKey), label: "⌥⌘ C")
    static let defaultNotepad = Self(code: UInt32(kVK_ANSI_N), modifiers: UInt32(optionKey), label: "⌥ N")

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for (carbon, flag) in [(cmdKey, NSEvent.ModifierFlags.command), (optionKey, .option), (controlKey, .control), (shiftKey, .shift)] {
            if modifiers & UInt32(carbon) != 0 { flags.insert(flag) }
        }
        return flags
    }

    func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown && (UInt32(event.keyCode) == code || (code == 36 && event.keyCode == 76))
            && event.modifierFlags.intersection([.command, .option, .control, .shift]) == modifierFlags
    }
}

struct LauncherAlias: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var alias: String
    var kind: String
    var target: String
    var hotKey: LauncherActionShortcut?
}

/// One credential read per account per app session; concurrent users share the read.
actor ModelCredentialSession {
    private var values: [String: String] = [:]
    private var generations: [String: Int] = [:]
    private var pending: [String: Task<String?, Error>] = [:]

    func remember(_ value: String, account: String) {
        generations[account, default: 0] += 1
        values[account] = value
    }

    func forget(account: String) {
        generations[account, default: 0] += 1
        values.removeValue(forKey: account)
    }

    func read(account: String, keychain: Keychain,
              started: @escaping @Sendable () async -> Void,
              finished: @escaping @Sendable () async -> Void) async throws -> String? {
        if let value = values[account] { return value }
        if let task = pending[account] {
            let value = try await task.value
            return values[account] ?? value
        }
        let generation = generations[account, default: 0]
        let task = Task.detached { () throws -> String? in
            do { return try keychain.read(account: account, allowInteraction: false) }
            catch let error as Keychain.KeychainError where error.requiresAuthentication {
                await started()
                do {
                    let value = try keychain.read(account: account, allowInteraction: true)
                    await finished()
                    return value
                } catch {
                    await finished()
                    throw error
                }
            }
        }
        pending[account] = task
        defer { pending[account] = nil }
        let value = try await task.value
        if generation != generations[account, default: 0] { return values[account] }
        if let value { values[account] = value }
        return value
    }
}

extension AskyFeature {
    var enabledKey: WritableKeyPath<SettingsPreferences, Bool> {
        switch self {
        case .notepad: \.notepadEnabled
        case .snippets: \.snippetsEnabled
        case .windowManagement: \.windowManagementEnabled
        case .systemActions: \.systemActionsEnabled
        case .systemSettings: \.systemSettingsEnabled
        case .browserSearch: \.browserSearchEnabled
        case .colorPicker: \.colorPickerEnabled
        case .screenshot: \.screenshotEnabled
        case .contacts: \.contactsEnabled
        case .plugins: \.pluginsEnabled
        case .quickActions: \.quickActions.enabled
        }
    }
}
