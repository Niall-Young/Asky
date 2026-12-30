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
    var focusedField: String?
    private var transient: [String:String] = [:]
    private var pendingFields = Set<String>()
    private var pendingSubmit: Int?
    private var pendingBack = false
    private var changing = false
    private var drafts: [Int: [String: String]] = [:]

    func change(_ field: PluginPage.Field, to value: String) {
        guard values[field.id] != value else { return }
        values[field.id] = value
        validation = nil
        if field.onChange != nil {
            pendingFields.insert(field.id)
            flushChanges()
        }
    }

    private func flushChanges() {
        guard !busy, !pendingFields.isEmpty else { return }
        let fields = pendingFields.sorted()
        pendingFields.removeAll()
        send("change", value: String(decoding: JSONValue.array(fields.map(JSONValue.string)).canonicalData(), as: UTF8.self))
    }

    /// A headless command can update its own state and return a message. Never execute a page action implicitly.
    func runHeadless(background: Bool = false, expected: InstalledPlugin? = nil) async throws -> String? {
        guard let manager = model?.app.tools.plugins,
              command.command.mode == .noView || (background && command.command.mode == .menuBar) else { return nil }
        defer { close() }
        let source = try await manager.uiSource(command)
        if let expected, expected != source.plugin { throw ToolError(.conflict, command.id) }
        try Task.checkCancellation()
        if background {
            guard command.command.supportsBackground,
                  source.plugin.configuration["$background." + command.command.name]?.boolValue == true else { return nil }
        }
        let keys = Set((source.plugin.manifest.configuration ?? []).map(\.key))
        let event: JSONValue = [
            "type":.string(background ? "refresh" : "run"), "command":.string(command.command.name), "state":source.state,
            "settings":.object(source.plugin.configuration.filter { keys.contains($0.key) }),
            "query":"", "selection":0, "values":[:], "locale":.string(Locale.preferredLanguages.first ?? "en")
        ]
        let result = try await render(source.data, event: event)
        try Task.checkCancellation()
        try await manager.validateSession(source.plugin, saving: result.state, expectedState: source.state)
        return command.command.mode == .menuBar ? result.title : result.toast
    }

    private var lastState: JSONValue?
    private var source: PluginUISource?
    private(set) var connection: NSXPCConnection?
    private var connectionID = UUID()
    private var invoking = false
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
        disconnect()
        model = nil
    }

    private func disconnect() {
        connectionID = UUID()
        connection?.invalidate()
        connection = nil
        started = false
        finish(nil)
    }

    private func finish(_ result: Data?) {
        deadline?.cancel()
        deadline = nil
        let continuation = reply
        reply = nil
        continuation?.resume(returning: result)
    }

    private struct ScriptError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Response: Decodable {
        enum Status: String, Decodable { case ok, jsError, notLoaded, tooLarge }
        let status: Status
        let message: String
        let page: String
    }

    private func render(_ program: Data, event: JSONValue, retry: Bool = true) async throws -> PluginPage {
        try Task.checkCancellation()
        let service = connection ?? NSXPCConnection(serviceName: "app.kulahere.KulaHere.PluginRuntime")
        if connection == nil {
            service.remoteObjectInterface = NSXPCInterface(with: PluginRuntimeProtocol.self)
            let id = connectionID
            let reset: @Sendable () -> Void = { [weak self] in
                Task { @MainActor in
                    guard let self, self.connectionID == id else { return }
                    self.disconnect()
                }
            }
            service.interruptionHandler = reset
            service.invalidationHandler = reset
            connection = service
            service.resume()
        }
        let token = UUID()
        requestToken = token
        // An interrupted VM has lost its navigation stack and callback table. Refresh
        // the root instead of replaying a stale callback against an unrelated action.
        var input = event.objectValue ?? [:]
        if !started, let lastState {
            input["state"] = lastState
            if page != nil {
                input["type"] = "search"
                input["values"] = [:]
                input["capability"] = [:]
            }
        }
        let data = JSONValue.object(input).canonicalData()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reply = continuation
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(14)) } catch { return }
                    guard let self, self.requestToken == token else { return }
                    self.disconnect()
                }
                let proxy = service.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
                    Task { @MainActor in if self?.requestToken == token { self?.disconnect() } }
                }
                guard let runtime = proxy as? PluginRuntimeProtocol else { disconnect(); return }
                runtime.render(started ? nil : program, event: data) { @Sendable [weak self] result in
                    Task { @MainActor in if self?.requestToken == token { self?.finish(result) } }
                }
                started = true
            }
        } onCancel: { [weak self] in
            Task { @MainActor in if self?.requestToken == token { self?.disconnect() } }
        }
        try Task.checkCancellation()
        guard let result else { throw CocoaError(.xpcConnectionInterrupted) }
        let response = try JSONDecoder().decode(Response.self, from: result)
        switch response.status {
        case .ok:
            return try await Task.detached { try PluginPage.decode(Data(response.page.utf8)) }.value
        case .notLoaded:
            disconnect()
            guard retry else { throw CocoaError(.executableLoad) }
            return try await render(program, event: event, retry: false)
        case .jsError: throw ScriptError(message: response.message)
        case .tooLarge: throw CocoaError(.fileReadTooLarge)
        }
    }

    // Agent-owned sessions never publish into Launcher or retry an interrupted callback.
    func renderOperation(_ source: PluginUISource, event: JSONValue) async throws -> PluginPage {
        guard event["type"] != "action" || started else { throw CocoaError(.xpcConnectionInterrupted) }
        if source.plugin.manifest.entry.hasSuffix(".json") {
            return try await Task.detached { try PluginPage.decode(source.data) }.value
        }
        return try await render(source.data, event: event, retry: false)
    }

    func send(_ type: String, value: String = "") {
        guard let model else { return }
        if busy {
            if type == "search" { pendingSearch = true }
            if type == "back" { pendingBack = true }
            return
        }
        busy = true
        model.closeActionsMenu()
        changing = type == "change"
        model.isSearching = !changing
        let query = model.pluginText, selected = model.selection
        let submitting = type == "action" || changing
        let fields = submitting ? values : [:]
        let capability = type == "action" ? transient : [:]
        if type == "action" {
            transient.removeAll()
        }
        Task {
            defer {
                busy = false
                changing = false
                if pendingBack {
                    pendingBack = false
                    pendingFields.removeAll()
                    pendingSubmit = nil
                    send("back")
                } else if !pendingFields.isEmpty { flushChanges() }
                else if let index = pendingSubmit {
                    pendingSubmit = nil
                    invoke(index)
                } else if pendingSearch {
                    pendingSearch = false
                    send("search")
                }
            }
            let manager = model.app.tools.plugins
            do {
                if source == nil { source = try await manager.uiSource(command); lastState = source?.state }
                guard let source, model.pluginUI === self else { return }
                let result: PluginPage
                let isStatic = source.plugin.manifest.entry.hasSuffix(".json")
                if isStatic {
                    if let page { result = page }
                    else { result = try await Task.detached { try PluginPage.decode(source.data) }.value }
                } else {
                    let allowedKeys = Set((source.plugin.manifest.configuration ?? []).map(\.key))
                    let event: JSONValue = [
                        "command": .string(command.command.entryName),
                        "recordID": command.command.indexedID.map(JSONValue.string) ?? .null, "settings": .object(source.plugin.configuration.filter { allowedKeys.contains($0.key) }),
                        "state": started ? .null : source.state, "type": .string(type),
                        "value": .string(value), "query": .string(query), "selection": .number(Double(selected)),
                        "locale": .string(Locale.preferredLanguages.first ?? "en"),
                        "values": .object(fields.mapValues(JSONValue.string)),
                        "capability": .object(capability.mapValues(JSONValue.string))
                    ]
                    result = try await render(source.data, event: event)
                }
                guard model.pluginUI === self else { return }
                let write = type == "action" ? result.state : nil
                try await manager.validateSession(source.plugin, saving: write, expectedState: lastState)
                if let write { lastState = write }
                guard model.pluginUI === self, type != "search" || !pendingSearch else { return }
                let newForm = page?.depth != result.depth || page?.type != result.type
                let depth = result.depth ?? 0
                if page?.type == "form", depth > (page?.depth ?? 0) { drafts[page?.depth ?? 0] = values }
                if newForm { values = drafts[depth] ?? [:] }
                drafts = drafts.filter { $0.key < depth }
                page = result
                generation = UUID()
                let inputs = result.inputs
                let existing = values
                values = Dictionary(uniqueKeysWithValues: inputs.map { field in
                    let value = pendingFields.contains(field.id) ? existing[field.id] : field.value ?? existing[field.id]
                    return (field.id, value ?? field.defaultValue)
                })
                if newForm { focusedField = inputs.first(where: { $0.autoFocus == true })?.id ?? inputs.first?.id }
                if let focus = result.focus, values[focus] != nil { focusedField = focus }
                validation = result.error
                rows = (result.items ?? []).filter { row in
                    !isStatic || query.isEmpty || [row.title, row.subtitle ?? ""].contains { $0.localizedStandardContains(query) }
                }
                if !pendingSearch { model.pluginText = result.query ?? query }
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
                // A thrown handler does not invalidate the VM. Keep its storage and
                // script globals, but never expose the failed render's old actions.
                if !(error is ScriptError) {
                    disconnect()
                    source = nil
                }
                rows = []
                page = nil
                pendingFields.removeAll()
                pendingBack = false
                pendingSubmit = nil
                model.isSearching = false
                model.direct = []
                model.status = error.localizedDescription
                model.publish()
            }
        }
    }

    var actions: [PluginPage.Action] {
        guard let model, !busy || changing else { return [] }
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
                              actionIcon: .command(model?.pluginIcon(command) ?? .plugin),
                              shortcut: index == 0 ? "↵" : action.shortcut.map(PluginShortcut.label),
                              kind: .pluginUI(generation, index), searchKeywords: action.section.map { [$0] } ?? [])
    }

    func handleFieldKey(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        guard let inputs = page?.inputs, !inputs.isEmpty else { return false }
        let index = inputs.firstIndex { $0.id == focusedField } ?? 0
        if event.keyCode == 48, flags == [] || flags == .shift {
            focusedField = inputs[(index + (flags == .shift ? -1 : 1) + inputs.count) % inputs.count].id
            return true
        }
        let field = inputs[index]
        if field.type == "choices", flags.isEmpty, [125,126].contains(event.keyCode),
           let options = field.options, !options.isEmpty {
            let position = options.firstIndex(of: values[field.id] ?? "") ?? 0
            change(field, to: options[min(options.count - 1, max(0, position + (event.keyCode == 125 ? 1 : -1)))])
            return true
        }
        return false
    }

    func invoke(_ index: Int) {
        guard !invoking else { return }
        if changing { pendingSubmit = index; return }
        guard let model, let source, actions.indices.contains(index) else { return }
        let action = actions[index], revision = generation, selected = model.selection
        if page?.type == "form", action.type == "callback", index == 0 {
            for field in page?.inputs ?? [] {
                if !field.acceptsFormValue(values[field.id, default: ""]) {
                    focusedField = field.id
                    validation = field.label
                    return
                }
            }
        }
        model.closeActionsMenu()
        invoking = true
        Task {
            defer { invoking = false }
            let reads = ["selection.read":"读取选中文本", "clipboard.read":"读取剪贴板",
                         "clipboard.history":"读取剪贴板历史", "application.read":"读取应用名称"]
            if reads[action.type] != nil || action.type == "paste" {
                guard source.plugin.manifest.capabilities?.contains(action.type) == true else {
                    model.status = L10n.text("操作未完成", table: .plugins)
                    return
                }
            }
            if let message = reads[action.type].map({ L10n.text($0) }) ?? action.confirm {
                let alert = AppDialog.make()
                alert.messageText = source.plugin.manifest.name
                alert.informativeText = message
                alert.addButton(withTitle: L10n.text("确定"))
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard await AppDialog.present(alert, for: NSApp.keyWindow) == .alertFirstButtonReturn else { return }
            }
            guard (try? await model.app.tools.plugins.validateSession(source.plugin)) != nil,
                  model.pluginUI === self, generation == revision, selected == model.selection, !busy else { return }
            switch action.type {
            case "copy":
                if ToolService.copyPluginText(action.value) { model.onHide() }
            case "open":
                if let url = URL(string: action.value), ToolService.openLauncherURL(url) { model.onHide() }
            case "paste" where source.plugin.manifest.capabilities?.contains("paste") == true:
                let trailing = action.cursor.map { action.value.dropFirst($0) }
                let rendered = SnippetRenderResult(text: action.value, cursorStepsFromEnd: trailing?.count,
                    cursorUTF16Offset: action.cursor.map { action.value.prefix($0).utf16.count },
                    trailingUTF16Count: trailing?.utf16.count)
                model.deliver(rendered, to: model.snippetPasteTarget, copy: false)
            case "selection.read" where source.plugin.manifest.capabilities?.contains("selection.read") == true:
                transient["selection"] = model.snippetPasteTarget.selectedText()
                send("action", value: action.value)
            case "clipboard.read" where source.plugin.manifest.capabilities?.contains("clipboard.read") == true:
                transient["clipboard"] = ClipboardAccess.currentPlainText()
                send("action", value: action.value)
            case "clipboard.history":
                guard let offset = action.offset, (1...20).contains(offset) else { return }
                let store = model.app.clipboardStore
                let skip = store.textClip(at: 0) == ClipboardAccess.currentPlainText() ? 1 : 0
                transient["clipboard"] = store.textClip(at: offset - 1 + skip) ?? ""
                send("action", value: action.value)
            case "application.read":
                transient["application"] = model.snippetPasteTarget.destinationName ?? ""
                send("action", value: action.value)
            case "callback": send("action", value: action.value)
            default: model.status = L10n.text("操作未完成", table: .plugins)
            }
        }
    }
}
