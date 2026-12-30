import Adapters
import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import Foundation
import LocalStore
import Router
import ToolService

@MainActor final class AppLauncherOperations: LauncherOperationHost {
    let dispatcher: CommandLinkDispatcher
    weak var agent: AgentModel?
    weak var capture: ScreenshotCoordinator?
    var app: AppModel { dispatcher.app }
    var model: LauncherModel { dispatcher.model }
    var pluginPages = [String: AgentPluginPage]()

    init(dispatcher: CommandLinkDispatcher, agent: AgentModel, capture: ScreenshotCoordinator) {
        self.dispatcher = dispatcher
        self.agent = agent
        self.capture = capture
    }

    func plainText(_ markdown: String) -> String { NotepadMarkdown.plainText(markdown) }

    func editScript(_ script: ScriptCommand) -> Bool {
        guard app.onOpenLauncherForm != nil else { return false }
        app.openScriptEditor(editing: script)
        return model.activeForm != nil
    }

    func attachRecord(text: String, clip: ClipboardItem?, file: (name: String, data: Data)?, session: String) async throws -> Bool {
        guard let agent, agent.conversationID == session else { return false }
        let directory = app.store.attachmentsDirectory
        let preview: ComposerAttachmentService.Preview
        if let clip, clip.kind == .image {
            guard let image = try await capture?.historyImage(itemRef: clip.id) else { return false }
            preview = try await Task.detached(priority: .utility) {
                try ComposerAttachmentService.importImage(image.data, into: directory)
            }.value
        } else {
            guard file != nil || (clip?.kind != .file && !text.isEmpty) else { return false }
            preview = try await Task.detached(priority: .utility) {
                let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: root) }
                let url = root.appendingPathComponent(file?.name ?? (clip == nil ? "Note.md" : "Clipboard.txt"))
                try (file?.data ?? Data(text.utf8)).write(to: url, options: .atomic)
                return try ComposerAttachmentService.importFile(url, into: directory)
            }.value
        }
        guard file == nil || ToolAccess.denial(for: .launcher) == nil,
              ToolAccess.denial(for: clip == nil ? .notepad : .clipboard) == nil,
              agent.attachRecord(preview, session: session) else {
            ComposerAttachmentService.removeDraft(preview.reference, from: directory)
            return false
        }
        return true
    }

    static func encoded(_ item: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(item)
    }

    func catalog(_ kind: CommandKind) async throws -> [DesktopCommand] {
        func make(_ id: String, _ title: String, _ link: AskyCommandLink, _ revision: Data = Data(),
                  fields: [String] = []) -> DesktopCommand? {
            guard let url = link.url, dispatcher.denial(.command(link)) == nil else { return nil }
            return DesktopCommand(kind: kind, id: id, title: title, link: url, revision: revision, fields: fields)
        }
        switch kind {
        case .script, .keyword: return []
        case .quickAction:
            let actions = app.preferences.quickActions
            return try actions.actions.filter { actions.active($0.id) != nil }.compactMap {
                make($0.id, $0.title, .init(.quickAction, $0.id), try Self.encoded($0))
            }
        case .aiExtension:
            return AICapabilitiesLauncherDomain.entries(in: model).compactMap {
                make($0.id, $0.askTitle, .init(.aiExtension, $0.id), Data($0.handle.utf8), fields: ["query"])
            }
        case .shortcut:
            let names = await dispatcher.shortcutNames()
            return names.filter { !$0.hasPrefix("-") && !app.preferences.hiddenShortcutNames.contains($0) }.compactMap {
                make($0, $0, .init(.shortcutID, AskyCommandLink.catalogID($0)), Data($0.utf8), fields: ["input"])
            }
        case .application:
            let apps = model.apps
            let entries = await Task.detached(priority: .utility) { apps.applicationCatalog() }.value
            return entries.filter { !app.preferences.isApplicationHidden(path: $0.path) }.compactMap {
                make($0.path, $0.name, .init(.application, AskyCommandLink.catalogID($0.path)), Data($0.path.utf8))
            }
        case .builtin:
            var rows = AppModel.searchCommands.compactMap { id, title, _ in
                make(id, L10n.text(title), .init(.command, id))
            }
            if let quit = make("quit-asky", QuitAskyCommand.result.title, .init(.command, "quit-asky")) { rows.append(quit) }
            return rows
        case .plugin:
            let plugins = await app.tools.plugins.installed()
            let entries = await app.tools.plugins.launcherCommands()
            return try entries.compactMap { entry in
                guard let plugin = plugins.first(where: { $0.id == entry.pluginID && $0.enabled }) else { return nil }
                return make(entry.id, entry.pluginName + " › " + entry.command.title, .init(.plugin, entry.id),
                            try Self.encoded(plugin) + Self.encoded(entry.command),
                            fields: entry.command.queryArgument != nil || entry.command.mode == .view ? ["query"] : [])
            }
        }
    }

    func generation(_ command: DesktopCommand, session: String) -> String? {
        guard let page = pluginPages[session], page.command == command else { return nil }
        return page.generation
    }

    func perform(_ command: DesktopCommand, action: String, arguments: JSONValue,
                 session: String, generation: String?, item: String?) async throws -> CommandResponse {
        let id = command.id
        if command.kind == .builtin && id == "quit-asky" {
            guard action == "run" else { throw ToolError(.invalidArguments, action) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
            return CommandResponse(.pending, result: ["scheduled": true])
        }
        if action == "pin" || action == "resetRank" {
            let kind: LauncherUsageItemKind
            switch command.kind {
            case .application: kind = .app
            case .shortcut: kind = .shortcut
            case .plugin: kind = .pluginCommand
            case .builtin: kind = .searchCommand
            default: throw ToolError(.invalidArguments, action)
            }
            if action == "pin" {
                app.launcherUsage.setPinned(true, kind: kind, targetID: id, title: command.title)
                guard app.launcherUsage.isPinned(kind: kind, targetID: id) else { return .init(.failed(action)) }
            } else {
                app.launcherUsage.resetRanking(kind: kind, targetID: id)
                guard !app.launcherUsage.hasRankingHistory(kind: kind, targetID: id) else { return .init(.failed(action)) }
            }
            return .init(.completed)
        }
        if action == "configure" || action == "disable" {
            try await configure(command, arguments: action == "disable" ? ["hidden": true] : arguments)
            return .init(.completed)
        }
        if command.kind == .plugin {
            return try await performPlugin(command, action: action, arguments: arguments, session: session, generation: generation, item: item)
        }
        guard action == "run", case .success(.command(let base)) = AskyURLRoute.parse(command.link.absoluteString) else {
            throw ToolError(.invalidArguments, action)
        }
        let link = AskyCommandLink(base.kind, base.id, query: arguments["query"]?.stringValue)
        if let denied = dispatcher.denial(.command(link)) { return .init(denied) }
        if let denied = await dispatcher.permissionDenial(link) { return .init(denied) }
        guard let current = await dispatcher.resolve(link), dispatcher.denial(.command(link)) == nil else { return .init(.notFound) }
        if command.kind == .quickAction, DesktopCommand(kind: command.kind, id: id, title: command.title,
            link: command.link, revision: current.revision) != command { throw ToolError(.conflict, id) }
        return .init(await current.run())
    }

    private func configure(_ command: DesktopCommand, arguments: JSONValue) async throws {
        let commands = CommandCoordinator(app: app)
        let id = command.id
        let invalid = ToolError(.invalidArguments, command.title)
        if let binding = arguments["hotKey"] {
            guard let key = binding["key"]?.stringValue?.lowercased(), let code = Self.keyCodes[key],
                  let modifiers = binding["modifiers"]?.arrayValue,
                  binding.objectValue?.count == 2 else { throw invalid }
            let mask: [(String, Int, String)] = [("ctrl", controlKey, "⌃"), ("alt", optionKey, "⌥"),
                                               ("shift", shiftKey, "⇧"), ("cmd", cmdKey, "⌘")]
            let flags = mask.filter { modifiers.contains(.string($0.0)) }
            guard flags.count == modifiers.count, flags.contains(where: { $0.0 != "shift" }) else { throw invalid }
            let bits = flags.reduce(UInt32(0)) { $0 | UInt32($1.1) }
            let label = flags.map(\.2).joined() + " " + key.uppercased()
            let shortcuts = ShortcutCoordinator(app: app)
            let result: HotKeyApplyResult
            switch command.kind {
            case .plugin: result = shortcuts.applyPluginHotKey(id, code: code, modifiers: bits, label: label)
            case .application:
                result = shortcuts.validateHotKey(.applicationHotKey(id), code: code, modifiers: bits)
                if result == .accepted { app.preferences.setApplicationHotKey(.init(code: code, modifiers: bits, label: label), forPath: id) }
            case .script:
                guard let uuid = UUID(uuidString: id) else { throw invalid }
                result = shortcuts.applyPanelHotKey(.script(uuid), code: code, modifiers: bits, label: label)
            case .builtin:
                let panel = PanelCommand.tools.first { $0.id == id } ?? .command(id: id, titleKey: command.title)
                result = shortcuts.applyPanelHotKey(panel, code: code, modifiers: bits, label: label)
            default: throw invalid
            }
            guard result == .accepted else { throw ToolError(.conflict, label) }
            return
        }
        let hidden = arguments["hidden"]?.boolValue
        let alias = arguments["alias"]?.stringValue
        if command.kind == .plugin {
            let manager = app.tools.plugins
            guard let entry = await manager.launcherCommands().first(where: { $0.id == id }),
                  let plugin = await manager.installed().first(where: { $0.id == entry.pluginID }),
                  plugin.manifest.apiVersion == 4, entry.command.indexedID == nil else { throw invalid }
            guard try catalogCommand(entry, plugin: plugin, matches: command) else { throw ToolError(.conflict, id) }
            if let hidden {
                try await manager.configureCommand(plugin, key: "$disabled." + entry.command.name, value: .bool(hidden))
            } else if let alias, commands.validateKeyword(alias, for: .plugin(id)) == nil {
                try await manager.configureCommand(plugin, key: "$keyword." + entry.command.name, value: .string(alias))
            } else { throw invalid }
        } else if let alias {
            switch command.kind {
            case .script: _ = try commands.saveAlias(alias, for: .script(id)).get()
            case .builtin, .keyword: _ = try commands.saveLauncherKeyword(alias, for: id).get()
            case .quickAction:
                guard let index = app.preferences.quickActions.actions.firstIndex(where: { $0.id == id }),
                      commands.quickActionAliasProblem(alias, excluding: id) == nil else { throw invalid }
                app.preferences.quickActions.actions[index].alias = alias
            default: throw invalid
            }
        } else if hidden == true {
            switch command.kind {
            case .application: app.preferences.hideApplication(path: id)
            case .builtin: app.preferences.disabledSearchCommands.insert(id)
            case .keyword: app.preferences.disabledBuiltInCommands.insert(id)
            case .shortcut: app.preferences.hiddenShortcutNames.insert(id)
            case .quickAction:
                guard let index = app.preferences.quickActions.actions.firstIndex(where: { $0.id == id }) else { throw invalid }
                app.preferences.quickActions.actions[index].enabled = false
            default: throw invalid
            }
        } else { throw invalid }
    }

    private static let keyCodes = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz".map(String.init),
        [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6].map(UInt32.init)))
}
