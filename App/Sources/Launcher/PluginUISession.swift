import AppKit
import Contracts
import ToolService

/// One request at a time. XPC can report an interruption after a proxy error.
@MainActor @Observable
final class PluginUISession {
    let command: PluginLauncherCommand
    private(set) var page: PluginPage?
    private(set) var rows: [PluginPage.Item] = []
    private(set) var generation = UUID()
    private(set) var busy = false
    var values: [String: String] = [:]
    var validation: String?
    private var source: PluginUISource?
    private var connection: NSXPCConnection?
    private var reply: CheckedContinuation<Data?, Never>?
    private var requestToken = UUID()
    private var deadline: Task<Void, Never>?
    private var pendingSearch = false
    private var started = false
    private weak var model: LauncherModel?

    init(_ command: PluginLauncherCommand, model: LauncherModel) {
        self.command = command
        self.model = model
    }

    func close() {
        connection?.invalidate()
        connection = nil
        finish(nil)
        model = nil
    }

    private func finish(_ result: Data?) {
        deadline?.cancel()
        deadline = nil
        let continuation = reply
        reply = nil
        continuation?.resume(returning: result)
    }

    private func render(_ program: Data, input: Data) async throws -> PluginPage {
        let service = connection ?? NSXPCConnection(serviceName: "app.kulahere.KulaHere.PluginRuntime")
        if connection == nil {
            service.remoteObjectInterface = NSXPCInterface(with: PluginRuntimeProtocol.self)
            service.interruptionHandler = { [weak self] in Task { @MainActor in self?.finish(nil) } }
            service.resume()
            connection = service
        }
        let token = UUID()
        requestToken = token
        let result = await withCheckedContinuation { continuation in
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(14)) } catch { return }
                guard let self, self.requestToken == token else { return }
                self.finish(nil)
            }
            reply = continuation
            let proxy = service.remoteObjectProxyWithErrorHandler { [weak self] _ in
                Task { @MainActor in if self?.requestToken == token { self?.finish(nil) } }
            }
            guard let runtime = proxy as? PluginRuntimeProtocol else { finish(nil); return }
            runtime.render(started ? nil : program, event: input) { [weak self] result in
                Task { @MainActor in if self?.requestToken == token { self?.finish(result) } }
            }
            started = true
        }
        guard let result else { throw CocoaError(.executableLoad) }
        return try await Task.detached { try PluginPage.decode(result) }.value
    }

    func send(_ type: String, value: String = "") {
        guard let model else { return }
        if busy {
            if type == "search" { pendingSearch = true }
            return
        }
        busy = true
        model.closeActionsMenu()
        model.isSearching = true
        let query = model.pluginText, selected = model.selection
        let submitting = type == "action"
        let fields = submitting ? values : [:]
        values.removeValue(forKey: "clipboard")
        Task {
            defer {
                busy = false
                if pendingSearch {
                    pendingSearch = false
                    send("search")
                }
            }
            let manager = model.app.tools.plugins
            do {
                if source == nil { source = try await manager.uiSource(command) }
                guard let source, model.pluginUI === self else { return }
                let result: PluginPage
                let isStatic = source.plugin.manifest.entry.hasSuffix(".json")
                if isStatic {
                    if let page { result = page }
                    else { result = try await Task.detached { try PluginPage.decode(source.data) }.value }
                } else {
                    let allowedKeys = Set((source.plugin.manifest.configuration ?? []).map(\.key))
                    let event: JSONValue = [
                        "command": .string(command.command.name), "settings": .object(source.plugin.configuration.filter { allowedKeys.contains($0.key) }),
                        "state": started ? .null : source.state, "type": .string(type),
                        "value": .string(value), "query": .string(query), "selection": .number(Double(selected)),
                        "locale": .string(Locale.preferredLanguages.first ?? "en"),
                        "values": .object(fields.mapValues(JSONValue.string))
                    ]
                    result = try await render(source.data, input: event.canonicalData())
                }
                guard model.pluginUI === self else { return }
                try await manager.validateSession(source.plugin, saving: type == "action" ? result.state : nil)
                guard model.pluginUI === self, !pendingSearch else { return }
                let newForm = page?.depth != result.depth || page?.type != result.type
                page = result
                generation = UUID()
                if newForm || result.type != "form" {
                    values = Dictionary(uniqueKeysWithValues: (result.fields ?? []).map {
                        ($0.id, $0.initial ?? $0.options?.first ?? ($0.type == "toggle" ? "false" : ""))
                    })
                }
                validation = result.error
                rows = (result.items ?? []).filter { row in
                    !isStatic || query.isEmpty || [row.title, row.subtitle ?? ""].contains { $0.localizedStandardContains(query) }
                }
                model.pluginText = result.query ?? query
                model.direct = rows.map {
                    SearchResult(source: .keyword, target: TargetRef(kind: "plugin-page", identifier: $0.id),
                                 title: $0.title, subtitle: $0.subtitle ?? "", actions: [.open], score: 100)
                }
                model.status = result.type == "form" ? nil : result.error
                model.isSearching = false
                model.publish()
                model.selection = min(max(0, result.selection ?? 0), max(0, rows.count - 1))
                if let toast = result.toast { model.showToast(toast, kind: .success) }
            } catch {
                guard model.pluginUI === self else { return }
                connection?.invalidate()
                connection = nil
                started = false
                source = nil
                rows = []
                page = nil
                model.isSearching = false
                model.direct = []
                model.status = error.localizedDescription
                model.publish()
            }
        }
    }

    var actions: [PluginPage.Action] {
        guard let model, !busy else { return [] }
        let row = rows.indices.contains(model.selection) ? rows[model.selection].actions : nil
        return (row ?? []) + (page?.actions ?? [])
    }

    func launcherAction(_ index: Int) -> LauncherAction? {
        guard actions.indices.contains(index) else { return nil }
        let action = actions[index]
        let icon = switch action.type {
        case "copy": "doc.on.clipboard"
        case "open": "link"
        default: action.confirm == nil ? "tool" : "trash"
        }
        return LauncherAction(title: action.title, icon: icon,
                              shortcut: index == 0 ? "↵" : action.shortcut?.replacingOccurrences(of: "cmd+", with: "⌘").uppercased(),
                              kind: .pluginUI(generation, index))
    }

    func invoke(_ index: Int) {
        guard let model, let source, actions.indices.contains(index) else { return }
        let action = actions[index], revision = generation, selected = model.selection
        if page?.type == "form" {
            for field in page?.fields ?? [] {
                let text = values[field.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                if (field.required == true && text.isEmpty) || (field.type == "number" && !text.isEmpty && Double(text) == nil) {
                    validation = field.label
                    return
                }
            }
        }
        model.closeActionsMenu()
        Task {
            if action.type == "clipboard.read" || action.type == "paste" {
                guard source.plugin.manifest.capabilities?.contains(action.type) == true else {
                    model.status = L10n.text("操作未完成", table: .plugins)
                    return
                }
            }
            if let message = action.type == "clipboard.read" ? L10n.text("读取剪贴板") : action.confirm {
                let alert = AppDialog.make()
                alert.messageText = source.plugin.manifest.name
                alert.informativeText = message
                alert.addButton(withTitle: L10n.text("确定"))
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard let window = NSApp.keyWindow,
                      await AppDialog.present(alert, for: window) == .alertFirstButtonReturn else { return }
            }
            guard (try? await model.app.tools.plugins.validateSession(source.plugin)) != nil,
                  model.pluginUI === self, generation == revision, selected == model.selection, !busy else { return }
            switch action.type {
            case "copy":
                if ToolService.copyPluginText(action.value) { model.onHide() }
            case "open":
                if let url = URL(string: action.value), ToolService.openLauncherURL(url) { model.onHide() }
            case "paste" where source.plugin.manifest.capabilities?.contains("paste") == true:
                model.deliver(SnippetRenderResult(text: action.value), to: model.snippetPasteTarget, copy: false)
            case "clipboard.read" where source.plugin.manifest.capabilities?.contains("clipboard.read") == true:
                values["clipboard"] = NSPasteboard.general.string(forType: .string) ?? ""
                send("action", value: action.value)
            case "callback": send("action", value: action.value)
            default: model.status = L10n.text("操作未完成", table: .plugins)
            }
        }
    }
}
