import AppKit
import Contracts
import CryptoKit
import DirectActions
import Router
import ScreenshotCore
import ToolService

/// Local grants are deliberately outside SettingsPreferences and configuration backups.
@MainActor @Observable
final class CommandLinkGrants {
    private let defaults: UserDefaults
    private static let key = "AskyCommandLinkGrants.v1"
    private(set) var labels: [String: String] {
        didSet { defaults.set(labels, forKey: Self.key) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        labels = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    func allow(_ key: String, title: String) { labels[key] = title }
    func revoke(_ key: String) { labels.removeValue(forKey: key) }
}

@MainActor
struct CommandLinkDispatcher {
    let app: AppModel
    let model: LauncherModel
    let launcher: LauncherController
    var contactLookup: (@Sendable (String) throws -> SearchResult?)?
    var shortcutNames: @Sendable () async -> [String] = { await ToolService.listLauncherShortcuts() }
    let performWindowCommand: (WindowTilingCommandID) -> Void

    /// Resolve a second time after the dialog. Changing a target while it is open
    /// must never apply consent to its replacement.
    struct Command {
        let title: String
        let revision: Data
        let run: @MainActor () -> Void

        init(_ title: String, revision: some Encodable = "", run: @escaping @MainActor () -> Void) {
            self.title = title
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            self.revision = (try? encoder.encode(revision)) ?? Data(UUID().uuidString.utf8)
            self.run = run
        }

        func key(for url: URL) -> String {
            var digest = SHA256()
            digest.update(data: Data(url.absoluteString.utf8))
            digest.update(data: Data([0]))
            digest.update(data: revision)
            return Data(digest.finalize()).base64EncodedString()
        }
    }

    func open(_ link: AskyCommandLink) async {
        do {
            let command = try await authorizedCommand(link, grants: app.commandLinkGrants, request: Self.askConsent)
            command?.run()
        } catch {
            WindowRoomHUD.shared.show(L10n.text("指令不可用或已停用"), kind: .warning)
        }
    }

    enum Failure: Error { case unavailable }

    func authorizedCommand(_ link: AskyCommandLink, grants: CommandLinkGrants,
                           request: @MainActor (String, URL, String?) async -> NSApplication.ModalResponse) async throws -> Command? {
        guard model.activeForm == nil, !model.isConfirmingPluginCommand,
              let url = link.url, let command = await resolve(link) else { throw Failure.unavailable }
        let key = command.key(for: url)
        guard Self.requiresConsent(link), grants.labels[key] == nil else { return command }
        let response = await request(command.title, url, link.query)
        guard response == .alertSecondButtonReturn || response == .alertThirdButtonReturn else { return nil }
        guard model.activeForm == nil, !model.isConfirmingPluginCommand,
              let current = await resolve(link), current.key(for: url) == key else { throw Failure.unavailable }
        if response == .alertThirdButtonReturn {
            let label = String(current.title.prefix { !$0.isNewline })
            grants.allow(key, title: label)
        }
        return current
    }

    static func requiresConsent(_ link: AskyCommandLink) -> Bool {
        link.requiresConsent || (link.kind == .command && (
            link.id == "colorPicker" || link.id == "notepad-create" || ScreenshotCommand(rawValue: link.id) != nil
        ))
    }

    private static func askConsent(title: String, url: URL, query: String?) async -> NSApplication.ModalResponse {
        let alert = AppDialog.make()
        alert.messageText = L10n.text("允许外部链接运行此指令？")
        alert.informativeText = [title, url.absoluteString, query,
                                 L10n.text("始终允许后，任何应用或网页都能使用此链接")]
            .compactMap { $0 }.joined(separator: "\n\n")
        // The shared presenter routes Return to the first button.
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.text("仅运行一次"))
        alert.addButton(withTitle: L10n.text("始终允许"))
        return await AppDialog.present(alert)
    }

    private struct ApplicationRevision: Encodable, Sendable {
        let path: String
        let resolvedPath: String
        let bundleID: String
        let modificationDate: Date?
    }

    func resolve(_ link: AskyCommandLink) async -> Command? {
        let id = link.id
        let text = link.query ?? ""
        let preferences = app.preferences
        switch link.kind {
        case .command:
            return resolveBuiltIn(id, text: text)
        case .application:
            let provider = model.apps
            let aliases = preferences.aliases.filter { $0.kind == "app" && preferences.isAliasEnabled($0) }.map(\.target)
            let entry = await Task.detached(priority: .userInitiated) { () -> ApplicationRevision? in
                let catalog = provider.applicationCatalog()
                let path = catalog.first { AskyCommandLink.catalogID($0.path) == id }?.path
                    ?? aliases.first { AskyCommandLink.catalogID($0) == id }
                guard let path, path.hasSuffix(".app"), let bundle = Bundle(path: path),
                      let bundleID = bundle.bundleIdentifier, let executable = bundle.executableURL else { return nil }
                return ApplicationRevision(path: path, resolvedPath: executable.resolvingSymlinksInPath().path,
                    bundleID: bundleID, modificationDate: try? executable.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            }.value
            guard let entry, !app.preferences.isApplicationHidden(path: entry.path) else { return nil }
            let path = entry.path
            let result = SearchResult(source: .app, target: TargetRef(kind: "app", identifier: path),
                                      title: (path as NSString).lastPathComponent, actions: [.open], score: 100)
            return Command(result.title + "\n" + path, revision: entry) {
                model.openApplication(result)
            }
        case .fileSearch:
            // Only locate an exact hit in the configured search provider. Never open a supplied path.
            guard app.isSearchCommandEnabled("files"), !text.isEmpty, !text.contains("/"),
                  let hit = await model.files.search(text, limit: LauncherFilter.categoryLimit).first(where: {
                      AskyCommandLink.catalogID($0.target.identifier) == id
                  }) else { return nil }
            return Command(hit.title, revision: hit.target.identifier) {
                launcher.showLauncherFilter(.files, query: text)
                model.searchTask?.cancel()
                model.coordinator.cancel()
                model.isSearching = false
                model.remainingSearchProviders = 0
                model.batches = []
                model.direct = [hit]
                model.selection = 0
                model.publish()
            }
        case .aiExtension:
            guard let item = AICapabilitiesLauncherDomain.entries(in: model).first(where: { $0.id == id }) else { return nil }
            return Command(item.askTitle) {
                launcher.showSearch(query: item.handleDisplay + (text.isEmpty ? "" : " " + text))
            }
        case .windowCommand:
            guard app.preferences.windowManagementEnabled, let item = WindowTilingCatalog.command(rawValue: id),
                  preferences.isWindowCommandVisibleInLauncher(item.id) else { return nil }
            return Command(L10n.text(item.titleKey, table: .windowManagement)) {
                performWindowCommand(item.id)
            }
        case .windowRoom:
            guard app.preferences.windowManagementEnabled, let uuid = UUID(uuidString: id),
                  let room = preferences.windowRoom(id: uuid) else { return nil }
            return Command(room.name, revision: room) {
                model.executeWindowRoom(row(link.kind.rawValue, id, room.name))
            }
        case .systemAction:
            guard app.preferences.systemActionsEnabled, let item = SystemActionCatalog.action(rawValue: id),
                  preferences.isSystemActionEnabled(item.id) else { return nil }
            let title = L10n.text(item.titleKey, table: .systemActions)
            return Command(title) {
                if item.acceptsVolumeArgument {
                    var queryVol: Int?
                    if let rawQuery = link.query?.trimmingCharacters(in: .whitespacesAndNewlines), !rawQuery.isEmpty {
                        let cleaned = rawQuery.hasSuffix("%") ? String(rawQuery.dropLast()) : rawQuery
                        if let parsed = Int(cleaned), (0...100).contains(parsed) {
                            queryVol = parsed
                        }
                    }
                    if let queryVol {
                        if !launcher.isVisible {
                            model.recordBehindLauncherTarget(ownWindow: nil, externalPID: ToolService.frontmostExternalApplicationPID())
                        }
                        model.executeSystemAction(
                            row(link.kind.rawValue, id, title),
                            fromLink: !launcher.isVisible,
                            explicitVolume: queryVol
                        )
                        return
                    }
                    launcher.showCommand(query: title + " ")
                    return
                }
                if !launcher.isVisible {
                    model.recordBehindLauncherTarget(ownWindow: nil, externalPID: ToolService.frontmostExternalApplicationPID())
                }
                model.executeSystemAction(row(link.kind.rawValue, id, title), fromLink: !launcher.isVisible)
            }
        case .systemSetting:
            guard preferences.systemSettingsEnabled, let item = SystemSettingCatalog.pane(rawValue: id),
                  preferences.isSystemSettingEnabled(item.id) else { return nil }
            let title = L10n.text(item.titleKey, table: .systemSettings)
            return Command(title) {
                model.executeSystemSetting(row(link.kind.rawValue, id, title), fromLink: !launcher.isVisible)
            }
        case .quickAction:
            guard let action = preferences.quickActions.active(id) else { return nil }
            return Command(action.title, revision: action) {
                app.quickActionRunner.dismiss()
                let target = launcher.isVisible ? model.snippetPasteTarget : ClipboardPasteTarget.capture()
                model.runQuickAction(id: id, target: target)
            }
        case .contact:
            guard model.canAccessContacts, text.isEmpty else { return nil }
            let bridge = app.native.contacts
            let lookup = contactLookup
            guard let result = try? await Task.detached(priority: .userInitiated, operation: {
                if let lookup { return try lookup(id) }
                return try bridge.launcherContact(id: id)
            }).value, model.canAccessContacts else { return nil }
            // Keep private display names out of stored command link grants.
            return Command(L10n.text("搜索联系人"), revision: id) {
                guard model.canAccessContacts else { return }
                launcher.showLauncherFilter(.contacts, query: result.title)
                model.showLinkedContact(result)
            }
        case .snippet:
            guard app.preferences.snippetsEnabled,
                  let snippet = app.snippets.first(where: { $0.id == id && $0.enabled }) else { return nil }
            return Command(snippet.name, revision: snippet) {
                if !launcher.isVisible { model.capturePasteTarget(ClipboardPasteTarget.capture()) }
                model.runSnippet(snippet, direct: !launcher.isVisible)
                if model.snippetForm != nil { launcher.showCommand() }
            }
        case .script:
            guard let uuid = UUID(uuidString: id),
                  let item = app.scriptCommands.first(where: { $0.id == uuid && $0.isEnabled }),
                  item.requiresArgument || text.isEmpty else { return nil }
            return Command(item.title + "\n" + item.effectiveInterpreter, revision: item) {
                if item.requiresArgument && text.isEmpty {
                    launcher.showCommand(query: "")
                    model.enterScript(item, text: "")
                } else {
                    model.runDesktopScript(item, argument: item.requiresArgument ? text : nil)
                }
            }
        case .quicklinkSelection:
            guard let uuid = UUID(uuidString: id),
                  let item = preferences.quicklinks.first(where: { $0.id == uuid }),
                  item.supportsQuery || text.isEmpty else { return nil }
            return Command(item.name, revision: item) {
                launcher.showCommand(query: "")
                model.enterQuicklink(item, text: text)
            }
        case .quicklink:
            guard let uuid = UUID(uuidString: id),
                  let item = preferences.quicklinks.first(where: { $0.id == uuid }),
                  item.supportsQuery || text.isEmpty,
                  item.canOpenFromCommandLink
            else { return nil }
            return Command(item.name + "\n" + item.template, revision: item) {
                launcher.showCommand(query: "")
                if item.supportsQuery && text.isEmpty { model.enterQuicklink(item, text: "") }
                else { model.openQuicklink(item, query: text) }
            }
        case .plugin:
            guard app.preferences.pluginsEnabled,
                  let entry = await app.tools.plugins.launcherCommands().first(where: { $0.id == id }),
                  [.view,.menuBar].contains(entry.command.mode) || entry.command.queryArgument != nil || text.isEmpty,
                  let plugin = await app.tools.plugins.installed().first(where: { $0.id == entry.pluginID && $0.enabled })
            else { return nil }
            return Command(entry.pluginName + " › " + entry.command.title, revision: plugin) {
                if entry.command.mode != .noView { launcher.showCommand(query: "") }
                model.enterPlugin(entry, text: text)
                if entry.command.mode == .action && (entry.command.queryArgument == nil || !text.isEmpty) {
                    model.runPlugin(entry)
                }
            }
        case .shortcut, .shortcutID:
            guard let name = await shortcutNames().first(where: {
                      link.kind == .shortcut ? $0 == id : AskyCommandLink.catalogID($0) == id
                  }), !app.preferences.hiddenShortcutNames.contains(name) else { return nil }
            // Launcher search remains available when external execution is disabled.
            // A grant to locate a shortcut must not become permission to run it later.
            let canRun = app.settings.enabledSources.contains(.shortcuts) && !name.hasPrefix("-")
            return Command(L10n.text("快捷指令") + " › " + name, revision: [name, canRun ? "run" : "locate"]) {
                if canRun { model.runShortcut(name) }
                else { launcher.showLauncherFilter(.shortcuts, query: name) }
            }
        }
    }

    private func row(_ kind: String, _ id: String, _ title: String) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: kind, identifier: id), title: title, actions: [.open], score: 100)
    }

    private func resolveBuiltIn(_ id: String, text: String) -> Command? {
        switch id {
        case AppModel.quicklinkCreate.0:
            guard app.isSearchCommandEnabled(id), text.isEmpty else { return nil }
            return Command(L10n.text(AppModel.quicklinkCreate.1)) {
                launcher.showCommand(query: "")
                model.activeForm = .quicklink(QuicklinkForm(direct: false))
            }
        case "quit-asky":
            guard text.isEmpty else { return nil }
            return Command(QuitAskyCommand.result.title) { launcher.showSearch(query: "asky") }
        case "terminal-entry":
            guard text.isEmpty else { return nil }
            return Command(L10n.text("终端指令")) {
                launcher.showCommand(query: "")
                model.execute(row("terminal-command", app.settings.terminalCommandKeyword, ""), action: .open)
            }
        case AppModel.scriptCreate.0:
            guard app.isSearchCommandEnabled(id), text.isEmpty else { return nil }
            return Command(L10n.text(AppModel.scriptCreate.1)) {
                guard app.isSearchCommandEnabled(id) else { return }
                app.openScriptEditor()
            }
        case "contacts-create":
            guard app.isSearchCommandEnabled(id), text.isEmpty else { return nil }
            return Command(L10n.text(ContactsCommand.create.entry.1)) {
                launcher.showCommand(query: "")
                model.createContact(direct: false)
            }
        case "contacts-manage":
            guard app.isSearchCommandEnabled(id), text.isEmpty else { return nil }
            return Command(L10n.text(ContactsCommand.manage.entry.1)) { model.manageContacts() }
        case "snippet-create":
            guard app.isSearchCommandEnabled(id) else { return nil }
            return Command(L10n.text(SnippetCommand.create.entry.1)) {
                launcher.showCommand(query: "")
                model.editSnippet(nil, text: text, direct: false)
            }
        case "snippet-manage":
            guard app.isSearchCommandEnabled(id), text.isEmpty else { return nil }
            return Command(L10n.text(SnippetCommand.manage.entry.1)) { model.manageSnippets() }
        case "notepad", "notepad-create":
            guard let notepadCommand = NotepadCommand(rawValue: id),
                  app.isSearchCommandEnabled(id), text.isEmpty else { return nil }
            return Command(L10n.text(notepadCommand.entry.1)) {
                model.onHide()
                model.onOpenNotepad?(notepadCommand)
            }
        case "window-room-capture":
            guard app.preferences.windowManagementEnabled, text.isEmpty else { return nil }
            return Command(L10n.text("捕获当前窗口为场景")) {
                launcher.showCommand(query: "")
                model.activeForm = .capture(WindowRoomCaptureForm(app: model.app, direct: false))
            }
        default: break
        }
        if let entry = AppModel.searchCommands.first(where: { $0.0 == id }) {
            guard app.isSearchCommandEnabled(id),
                  id != "browserHistory" || app.hasBrowserHistory,
                  id != "bookmark" || model.canSearchBookmarks else { return nil }
            let title = L10n.text(entry.1)
            if let calendar = CalendarCommand(rawValue: id) {
                return Command(title) {
                    launcher.showCommand(query: "")
                    model.openCalendar(calendar, text: text, direct: false)
                }
            }
            if id == "newChat" {
                guard text.isEmpty else { return nil }
                return Command(title) { model.onOpenNewChat?() }
            }
            if id == "clipboard" {
                return Command(title) {
                    launcher.showClipboard(query: text.isEmpty ? nil : text, scope: .all, openedDirectly: true)
                }
            }
            if ["tabs", "bookmark", "browserHistory"].contains(id) {
                return Command(title) {
                    launcher.showCommand(query: "")
                    model.enterBrowserSearch(id, query: text)
                }
            }
            if let filter = LauncherFilter(commandID: id) {
                return Command(title) {
                    if filter == .windows {
                        launcher.showWindowSearch(query: text)
                    } else if filter == .notepadSearch || filter == .scriptSearch || filter == .scriptHistory || PanelCommand.tools.contains(where: { $0.filter == filter }) {
                        launcher.showLauncherFilter(filter, query: text)
                    } else {
                        if filter == .menuItems { launcher.showCommand(query: "") }
                        else { launcher.showSearch(query: "") }
                        model.setFilter(filter, query: text)
                    }
                }
            }
            if let screenshotCommand = ScreenshotCommand(rawValue: id) {
                guard text.isEmpty else { return nil }
                return Command(title) {
                    model.onExecuteScreenshot?(screenshotCommand, false, nil)
                }
            }
            if ["colorPicker", "windowPreviousDisplay", "windowNextDisplay"].contains(id) {
                guard text.isEmpty else { return nil }
                return Command(title) {
                    if !launcher.isVisible {
                        model.recordBehindLauncherTarget(ownWindow: nil, externalPID: ToolService.frontmostExternalApplicationPID())
                    }
                    model.executeSearchCommand(row("search-command", id, title))
                }
            }
            guard id == "link" || id == "ai" else { return nil }
            return scopedCommand(id, title, text)
        }
        guard let preset = KeywordCommand.builtIn.first(where: { $0.keyword == id }),
              !app.preferences.disabledBuiltInCommands.contains(id) else { return nil }
        return scopedCommand(id, L10n.text(preset.name), text)
    }

    private func scopedCommand(_ id: String, _ title: String, _ text: String) -> Command? {
        return Command(title) {
            launcher.showCommand(query: "")
            model.enterScopedCommand(id, query: text)
        }
    }
}
