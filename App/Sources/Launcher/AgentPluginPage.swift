import Adapters
import AppKit
import Contracts
import ToolService

/// An isolated XPC session with no window, Launcher selection or clipboard capabilities.
@MainActor final class AgentPluginPage {
    let command: DesktopCommand
    let runtime: PluginUISession
    let generation = UUID().uuidString
    let query: String
    var page: PluginPage?
    var actions = [String: (Int, String, String)]()
    var rows = [(String, String)]()
    var state: JSONValue?

    init(_ command: DesktopCommand, runtime: PluginUISession, query: String) {
        self.command = command
        self.runtime = runtime
        self.query = query
    }

    func add(_ index: Int, title: String, type: String, value: String) {
        guard ["copy", "open", "callback"].contains(type) else { return }
        let key = String(rows.count)
        rows.append((key, title))
        actions[key] = (index, type, value)
    }

    func project() -> CommandPage {
        let fields: [JSONValue] = (page?.inputs ?? []).map {
            ["id": .string($0.id), "type": .string($0.type), "label": .string($0.label),
             "required": .bool($0.required == true), "options": .array(($0.options ?? []).map(JSONValue.string))]
        }
        return CommandPage(generation: generation, items: rows, fields: fields)
    }
}

extension AppLauncherOperations {
    func performPlugin(_ command: DesktopCommand, action: String, arguments: JSONValue, session: String,
                       generation: String?, item: String?) async throws -> CommandResponse {
        let manager = app.tools.plugins
        let conflict = ToolError(.conflict, command.title)
        guard let entry = await manager.launcherCommands().first(where: { $0.id == command.id }),
              let plugin = await manager.installed().first(where: { $0.id == entry.pluginID }),
              try catalogCommand(entry, plugin: plugin, matches: command),
              ToolAccess.denial(for: .plugins, feature: .plugins) == nil else { throw conflict }
        let previous = pluginPages[session]
        let query = action == "run" ? arguments["query"]?.stringValue ?? "" : previous?.query ?? ""
        let runtime: PluginUISession
        var callback = ""
        var selection = 0
        var values = [String: JSONValue]()
        if action == "run" {
            pluginPages.removeValue(forKey: session)?.runtime.close()
            runtime = PluginUISession(entry, model: model)
        } else {
            guard let previous, previous.command == command, previous.generation == generation else { throw conflict }
            runtime = previous.runtime
            if action == "select", let item, let (index, type, value) = previous.actions[item],
               previous.page?.type != "form", arguments.objectValue?.isEmpty == true {
                if type == "copy" {
                    guard ToolAccess.denial(for: .clipboard) == nil else { return .init(.sourceDisabled(.clipboard)) }
                    return .init(ClipboardAccess.copyText(value) ? .completed : .failed(type))
                }
                if type == "open" {
                    guard let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased()),
                          url.host?.isEmpty == false, url.user == nil, url.password == nil else { throw conflict }
                    return .init(NSWorkspace.shared.open(url) ? .opened : .failed(type))
                }
                selection = index
                callback = value
            } else if action == "submitForm", let page = previous.page, page.type == "form",
                      let submit = page.actions?.first, submit.type == "callback" {
                guard let fields = arguments.objectValue, fields.keys.allSatisfy({ key in page.inputs.contains { $0.id == key } })
                else { throw conflict }
                for field in page.inputs {
                    guard !["file", "folder", "password"].contains(field.type),
                          let value = (fields[field.id] ?? .string(field.defaultValue)).stringValue,
                          field.acceptsFormValue(value),
                          field.type != "toggle" || ["true", "false"].contains(value),
                          !["select", "choices"].contains(field.type) || field.options?.contains(value) == true
                    else { throw ToolError(.invalidArguments, field.label) }
                    values[field.id] = .string(value)
                }
                callback = submit.value
            } else { throw conflict }
            pluginPages[session] = nil
        }
        let next = AgentPluginPage(command, runtime: runtime, query: query)
        var retained = false
        defer { if !retained { runtime.close() } }
        let result: JSONValue
        if plugin.manifest.apiVersion == 4 {
            if entry.command.mode == .noView {
                return .init(.completed, result: .string(try await runtime.runHeadless(expected: plugin) ?? ""))
            }
            let source = try await manager.uiSource(entry)
            guard source.plugin == plugin, action == "run" || previous?.state == source.state else { throw conflict }
            let keys = Set((plugin.manifest.configuration ?? []).map(\.key))
            let event: JSONValue = [
                "command": .string(entry.command.entryName), "type": .string(action == "run" ? "search" : "action"),
                "state": action == "run" ? source.state : .null, "query": .string(query), "value": .string(callback),
                "selection": .number(Double(selection)), "values": .object(values), "capability": [:],
                "settings": .object(plugin.configuration.filter { keys.contains($0.key) }),
                "recordID": entry.command.indexedID.map(JSONValue.string) ?? .null,
                "locale": .string(Locale.preferredLanguages.first ?? "en")
            ]
            let page = try await runtime.renderOperation(source, event: event)
            try Task.checkCancellation()
            let write = action == "run" ? nil : page.state
            try await manager.validateSession(plugin, saving: write, expectedState: source.state)
            next.page = page
            next.state = write ?? source.state
            for (index, row) in (page.items ?? []).enumerated() {
                for operation in row.actions ?? page.actions ?? [] {
                    next.add(index, title: row.title + " › " + operation.title, type: operation.type, value: operation.value)
                }
            }
            if page.type != "form", page.items?.isEmpty != false {
                for operation in page.actions ?? [] {
                    next.add(0, title: operation.title, type: operation.type, value: operation.value)
                }
            }
            result = .string(String((page.error ?? page.toast ?? page.text ?? page.title ?? "").prefix(4096)))
        } else {
            guard action == "run" else { throw conflict }
            let output = try await manager.invokeApprovedCommand(entry, expected: plugin, query: query)
            let rows = try PluginLauncherOutput.results(output, commandID: entry.id)
            for (index, row) in rows.enumerated() {
                for operation in row.actions {
                    switch operation {
                    case .copy(let value): next.add(index, title: row.title, type: "copy", value: value)
                    case .openURL(let url): next.add(index, title: row.title, type: "open", value: url.absoluteString)
                    default: break
                    }
                }
            }
            result = .string(String((output["text"]?.stringValue ?? "").prefix(4096)))
        }
        pluginPages[session] = next
        retained = true
        Task { [weak self, weak next] in
            try? await Task.sleep(for: .seconds(300))
            guard let self, let next, pluginPages[session] === next else { return }
            pluginPages[session] = nil
            next.runtime.close()
        }
        return .init(.completed, result: result, page: next.project())
    }

    func catalogCommand(_ entry: PluginLauncherCommand, plugin: InstalledPlugin, matches command: DesktopCommand) throws -> Bool {
        let revision = try Self.encoded(plugin) + Self.encoded(entry.command)
        return DesktopCommand(kind: .plugin, id: entry.id, title: command.title, link: command.link,
                              revision: revision, fields: command.fields) == command
    }
}
