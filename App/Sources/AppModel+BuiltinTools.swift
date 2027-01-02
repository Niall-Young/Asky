import Adapters
import Contracts
import DirectActions
import Foundation
import LocalStore
import ToolService

extension AppModel {
    nonisolated static func makeBuiltinToolsConfig(
        store: LocalStore,
        reader: SettingsReader,
        exchange: ExchangeRateService,
        tools: ToolService,
        host: BuiltinToolHostBox
    ) -> AskyBuiltinToolsConfig {
        let loadPrefs: @Sendable () -> SettingsPreferences = {
            store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self) ?? SettingsPreferences()
        }
        let mutatePrefs: @Sendable ((inout SettingsPreferences) -> Void) throws -> Void = { edit in
            let prefs = try store.db.transaction {
                guard let raw = try store.readSetting(SettingsPreferences.key) else { throw CocoaError(.fileReadCorruptFile) }
                var prefs = try JSONDecoder().decode(SettingsPreferences.self, from: Data(raw.utf8))
                edit(&prefs)
                let encoded = try JSONEncoder().encode(prefs)
                try store.replaceSettings([(SettingsPreferences.key, String(decoding: encoded, as: UTF8.self))])
                return prefs
            }
            Task { @MainActor in
                host.onPreferencesChanged()?(prefs)
            }
        }
        let preferencesBridge = AppPreferencesBridge(
            store: store,
            readLive: { host.readPreferences()?() },
            applyLive: { updated in
                guard let apply = host.applyPreferences() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持偏好读写"))
                }
                return try apply(updated)
            }
        )
        return AskyBuiltinToolsConfig(
            store: store,
            exchange: exchange,
            quicklinks: { loadPrefs().quicklinks },
            windowRooms: { loadPrefs().enabledWindowRooms },
            windowTilingOptions: { loadPrefs().windowTilingOptions },
            enabledSystemActions: {
                let prefs = loadPrefs()
                let disabled = prefs.disabledSystemActions
                return Set(SystemActionID.allCases.filter { !disabled.contains($0.rawValue) })
            },
            systemActionPreferences: {
                let prefs = loadPrefs()
                return SystemActionPreferencesSnapshot(
                    volumeStep: prefs.systemActionVolumeStep,
                    excludedBundleIdentifiers: prefs.systemActionExcludedApps,
                    ejectScope: prefs.systemActionEjectScope
                )
            },
            enabledSystemSettings: {
                let prefs = loadPrefs()
                let disabled = prefs.disabledSystemSettings
                return Set(SystemSettingID.allCases.filter { !disabled.contains($0.rawValue) })
            },
            preferences: preferencesBridge,
            desktopBridges: DesktopBridges(target: DesktopTargets(
                files: {
                    let settings = reader.load()
                    return DesktopFileSettings(scopes: settings.fileScopes.map { URL(fileURLWithPath: $0, isDirectory: true) },
                        excluded: settings.excludedDirectories, respectGitignore: settings.respectsGitignore,
                        allowProtected: MessagesHistoryReader().isReadable, index: host.fileIndex())
                },
                enabled: { id in
                    let prefs = loadPrefs()
                    if id == "files" && (!prefs.fileSearchEnabled || reader.load().fileScopes.isEmpty) { return false }
                    if id == "windowManagement" { return prefs.windowManagementEnabled && !prefs.disabledSearchCommands.contains(id) }
                    if let command = WindowTilingCommandID(rawValue: id) { return prefs.isWindowCommandVisibleInLauncher(command) }
                    return !prefs.disabledSearchCommands.contains(id)
                },
                hidden: { loadPrefs().isApplicationHidden(path: $0) },
                previous: { WindowPresentation.shared.previousExternalApplication }
            ), capture: DesktopCaptureBridge { host.captureHost }, operations: DesktopOperations(
                settings: { store.codableSetting(BrowserSearchSettings.key, as: BrowserSearchSettings.self) ?? .init() },
                grant: { reader.load().chromeBookmarkFolderAccess },
                terminal: { reader.load().terminalApplicationID.flatMap(LauncherTerminalApplication.init(rawValue:)) ?? .system },
                enabled: { id in
                    let prefs = loadPrefs()
                    return !prefs.disabledSearchCommands.contains(id) && !prefs.disabledBuiltInCommands.contains(id)
                },
                clipRetention: { reader.load().clipboardRetention },
                retention: { reader.load().calculatorHistoryRetention },
                host: { host.operationHost }
            )),
            snippetFormats: { SnippetRenderContext().formats },
            settingsSnapshot: {
                let s = reader.load()
                let p = loadPrefs()
                let shortcuts: [String: JSONValue] = [
                    "launcher": .string(p.hotKeyLabel),
                    "agentChat": .string(p.agentHotKeyLabel),
                    "clipboardHistory": .string(p.clipboardHotKeyLabel),
                    "windowSearch": .string(p.windowSearchHotKeyLabel),
                    "menuSearch": .string(p.menuSearchHotKey?.label ?? ""),
                    "snippets": .string(p.snippetsHotKey?.label ?? ""),
                    "notepad": .string(p.notepadHotKey?.label ?? ""),
                    "windowManagement": .string(p.windowManagementHotKey?.label ?? ""),
                    "systemActions": .string(p.systemActionsHotKey?.label ?? ""),
                    "systemSettings": .string(p.systemSettingsHotKey?.label ?? ""),
                ]
                var defaultKeywords: [String: String] = [
                    "clipboard": "cb",
                    "snippets": "sn",
                    "notepad": "note",
                    "notepad-create": "nc",
                    "notepad-search": "ns",
                    "windowSearch": "sw",
                    "windowManagement": "wm",
                    "systemActions": "sa",
                    "systemSettings": "ss",
                    "menuItems": "menu",
                    "files": "file",
                    "apps": "app",
                    "quicklinks": "ql",
                    "shortcuts": "sc",
                    "calculatorHistory": "calc",
                    "math": "math",
                    "unit": "unit",
                    "currency": "fx",
                    "terminal": s.terminalCommandKeyword,
                ]
                if p.contactsEnabled {
                    for command in ContactsCommand.allCases where !p.disabledSearchCommands.contains(command.rawValue) {
                        defaultKeywords[command.rawValue] = command.entry.2
                    }
                }
                for feature in BuiltInSearchFeature.allCases where p[keyPath: feature.enabledKey] {
                    if feature == .browserSearch && !s.enabledSources.contains(.chrome) { continue }
                    for id in feature.commandIDs {
                        defaultKeywords[id] = Self.searchCommands.first { $0.0 == id }?.2
                    }
                }
                var keywordsObj: [String: JSONValue] = [:]
                for (key, fallback) in defaultKeywords {
                    keywordsObj[key] = .string(p.commandKeywords[key] ?? fallback)
                }
                var general: [String: JSONValue] = [
                    "appearance": .string(p.appearance),
                    "brandColor": .string(p.brandColor),
                    "language": .string(p.language.rawValue),
                    "defaultCurrency": .string(p.defaultCurrencyCode),
                    "defaultTimeZone": .string(p.defaultTimeZoneIdentifier),
                    "useNumberGroupingSeparator": .bool(p.useNumberGroupingSeparator),
                    "clipboardRecordingEnabled": .bool(s.clipboardEnabled),
                    "clipboardRetentionHours": .number(Double(s.clipboardRetention.rawValue)),
                    "calculatorHistoryRetentionDays": .number(Double(s.calculatorHistoryRetention.rawValue)),
                    "snippetAutoExpandEnabled": .bool(p.snippetAutoExpandEnabled),
                ]
                if ToolAccess.denial(for: .quicklinks) == nil { general["quicklinksCount"] = .number(Double(p.quicklinks.count)) }
                if p.windowManagementEnabled && ToolAccess.denial(for: .windowManagement) == nil {
                    general["windowRoomsCount"] = .number(Double(p.windowRooms.count))
                }
                if p.snippetsEnabled && ToolAccess.denial(for: .snippets) == nil {
                    general["snippetsCount"] = .number(Double(SnippetStore(store).all().count))
                }
                if p.notepadEnabled && ToolAccess.denial(for: .notepad) == nil {
                    general["notepadCount"] = .number(Double(NotepadStore(store).notes().count))
                }
                let sources = p.activeSources(in: s.enabledSources).map(\.rawValue).sorted().map(JSONValue.string)
                return [
                    "shortcuts": .object(shortcuts),
                    "keywords": .object(keywordsObj),
                    "general": .object(general),
                    "sources": .array(sources),
                ]
            },
            onSnippetsChanged: {
                Task { @MainActor in
                    NotificationCenter.default.post(name: .askySnippetsDidChangeFromTool, object: nil)
                }
            },
            onNotepadChanged: {
                Task { @MainActor in
                    host.onNotepadChanged()?()
                }
            },
            saveQuicklink: { quicklink in
                try mutatePrefs { prefs in
                    if let idx = prefs.quicklinks.firstIndex(where: { $0.id == quicklink.id }) {
                        prefs.quicklinks[idx] = quicklink
                    } else {
                        prefs.quicklinks.append(quicklink)
                    }
                }
            },
            deleteQuicklink: { id in
                var removed = false
                try mutatePrefs { prefs in
                    let before = prefs.quicklinks.count
                    prefs.quicklinks.removeAll { $0.id == id }
                    removed = prefs.quicklinks.count < before
                }
                return removed
            },
            saveWindowRoom: { room in
                try mutatePrefs { prefs in
                    if let idx = prefs.windowRooms.firstIndex(where: { $0.id == room.id }) {
                        prefs.windowRooms[idx] = room
                    } else {
                        prefs.windowRooms.append(room)
                    }
                }
            },
            searchApps: { query, limit in
                guard let handler = host.searchApps() else { return [] }
                return await handler(query, limit)
            },
            enableFeature: { feature in
                guard let handler = host.enableFeature() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
                }
                try handler(feature)
            },
            openRoute: { rawURL in
                guard let handler = host.openRoute() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
                }
                return await handler(rawURL)
            },
            openChat: { prompt, convID, startNew in
                guard let handler = host.openChat() else {
                    throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持打开 AI 对话"))
                }
                let ok = await handler(prompt, convID, startNew)
                guard ok else {
                    throw ToolError(.adapterFailure, CoreLocalization.text("无法打开 AI 对话窗口"))
                }
                var out: [String: JSONValue] = ["opened": true, "newConversation": .bool(startNew)]
                if let convID { out["conversationID"] = .string(convID) }
                if let prompt { out["prompt"] = .string(prompt) }
                return .object(out)
            },
            runtimeStatus: {
                let s = reader.load()
                let p = loadPrefs()
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
                let listening = await MainActor.run { host.isMCPListening()?() ?? false }
                var status: [String: JSONValue] = [
                    "appVersion": .string(version),
                    "mcpListening": .bool(listening),
                    "enabledSources": .array(p.activeSources(in: s.enabledSources).map(\.rawValue).sorted().map(JSONValue.string)),
                ]
                if p.pluginsEnabled && ToolAccess.denial(for: .plugins) == nil {
                    status["pluginsCount"] = .number(Double(await tools.plugins.installed().count))
                    status["enabledSkillsCount"] = .number(Double(await tools.capabilities.skills().filter(\.enabled).count))
                }
                return .object(status)
            },
            pluginsCatalog: {
                let installedPlugins = await tools.plugins.installed()
                let skills = await tools.capabilities.skills()
                let pluginRows: [JSONValue] = installedPlugins.map { plugin in
                    let toolNames = plugin.manifest.tools.map { "plugin_\(plugin.id)__\($0.name)" }
                    return [
                        "id": .string(plugin.id),
                        "name": .string(plugin.manifest.name),
                        "version": .string(plugin.manifest.version),
                        "enabled": .bool(plugin.enabled),
                        "needsConfiguration": .bool(plugin.needsConfiguration),
                        "tools": .array(toolNames.map(JSONValue.string)),
                    ]
                }
                let skillRows: [JSONValue] = skills.map { skill in
                    [
                        "name": .string(skill.name),
                        "summary": .string(skill.summary),
                        "enabled": .bool(skill.enabled),
                    ]
                }
                return [
                    "plugins": .array(pluginRows),
                    "skills": .array(skillRows),
                ]
            }
        )
    }
}

final class BuiltinToolHostBox: @unchecked Sendable {
    @MainActor init() {}
    @MainActor weak var operationHost: (any LauncherOperationHost)?
    @MainActor weak var captureHost: (any DesktopCaptureHost)?
    typealias EnableFeature = @MainActor @Sendable (AskyFeature) throws -> Void
    private var _enableFeature: EnableFeature?
    func setEnableFeature(_ f: @escaping EnableFeature) { lock.withLock { _enableFeature = f } }
    func enableFeature() -> EnableFeature? { lock.withLock { _enableFeature } }

    private let lock = NSLock()
    private weak var index: LocalFileIndex?
    func setFileIndex(_ value: LocalFileIndex) { lock.withLock { index = value } }
    func fileIndex() -> LocalFileIndex? { lock.withLock { index } }
    private var _openRoute: (@MainActor @Sendable (String) async -> OpenRouteOutcome)?
    private var _openChat: (@MainActor @Sendable (String?, String?, Bool) -> Bool)?
    private var _searchApps: (@MainActor @Sendable (String, Int) async -> [JSONValue])?
    private var _onNotepadChanged: (@MainActor @Sendable () -> Void)?
    private var _onPreferencesChanged: (@MainActor @Sendable (SettingsPreferences) -> Void)?
    private var _readPreferences: (@MainActor @Sendable () -> SettingsPreferences?)?
    private var _applyPreferences: (@MainActor @Sendable (SettingsPreferences) throws -> SettingsPreferences)?
    private var _isMCPListening: (@MainActor @Sendable () -> Bool)?

    func setOpenRoute(_ f: (@MainActor @Sendable (String) async -> OpenRouteOutcome)?) { lock.withLock { _openRoute = f } }
    func openRoute() -> (@MainActor @Sendable (String) async -> OpenRouteOutcome)? { lock.withLock { _openRoute } }

    func setOpenChat(_ f: (@MainActor @Sendable (String?, String?, Bool) -> Bool)?) { lock.withLock { _openChat = f } }
    func openChat() -> (@MainActor @Sendable (String?, String?, Bool) -> Bool)? { lock.withLock { _openChat } }

    func setSearchApps(_ f: (@MainActor @Sendable (String, Int) async -> [JSONValue])?) { lock.withLock { _searchApps = f } }
    func searchApps() -> (@MainActor @Sendable (String, Int) async -> [JSONValue])? { lock.withLock { _searchApps } }

    func setOnNotepadChanged(_ f: (@MainActor @Sendable () -> Void)?) { lock.withLock { _onNotepadChanged = f } }
    func onNotepadChanged() -> (@MainActor @Sendable () -> Void)? { lock.withLock { _onNotepadChanged } }

    func setOnPreferencesChanged(_ f: (@MainActor @Sendable (SettingsPreferences) -> Void)?) { lock.withLock { _onPreferencesChanged = f } }
    func onPreferencesChanged() -> (@MainActor @Sendable (SettingsPreferences) -> Void)? { lock.withLock { _onPreferencesChanged } }

    func setReadPreferences(_ f: (@MainActor @Sendable () -> SettingsPreferences?)?) { lock.withLock { _readPreferences = f } }
    func readPreferences() -> (@MainActor @Sendable () -> SettingsPreferences?)? { lock.withLock { _readPreferences } }

    func setApplyPreferences(_ f: (@MainActor @Sendable (SettingsPreferences) throws -> SettingsPreferences)?) { lock.withLock { _applyPreferences = f } }
    func applyPreferences() -> (@MainActor @Sendable (SettingsPreferences) throws -> SettingsPreferences)? { lock.withLock { _applyPreferences } }

    func setIsMCPListening(_ f: (@MainActor @Sendable () -> Bool)?) { lock.withLock { _isMCPListening = f } }
    func isMCPListening() -> (@MainActor @Sendable () -> Bool)? { lock.withLock { _isMCPListening } }
}
