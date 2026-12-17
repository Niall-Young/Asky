import AppKit
import Contracts
import SwiftUI
import ToolService

@main @MainActor
struct PluginUIRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            do {
                try await check()
                print("Plugin UI integration passed")
                exit(0)
            } catch { print("Plugin UI integration failed", error); exit(1) }
        }
        NSApp.run()
    }

    static func wait(_ model: LauncherModel, _ condition: () -> Bool, line: Int = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Timeout at", line, model.status ?? "", model.results.map(\.title))
        throw CocoaError(.coderReadCorrupt)
    }

    static func check() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        let manager = app.tools.plugins
        for id in ["symbols", "bookmarks"] {
            let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appending(path: "examples/plugins/\(id)/build/package")
            try await manager.install(localDirectory: url.path)
            await manager.setEnabled(id, true)
        }
        model.rebuildProviders()
        try await wait(model, { model.pluginCommands.count == 2 })
        model.query = "sym Command"
        try await wait(model, { model.pluginUI?.rows.first?.id == "command" && model.results.count == 1 })
        model.reset()
        model.query = "fav "
        try await wait(model, { model.pluginUI?.page?.type == "list" })
        guard let session = model.pluginUI else { throw CocoaError(.coderReadCorrupt) }
        model.submit(.executeSelection)
        try await wait(model, { session.page?.type == "form" })
        model.submit(.executeSelection)
        precondition(session.validation != nil)
        guard let name = session.page?.inputs.first(where: { $0.id == "name" }),
              let url = session.page?.inputs.first(where: { $0.id == "url" }) else { throw CocoaError(.coderReadCorrupt) }
        precondition(session.focusedField == "name")
        session.change(name, to: "T")
        session.change(name, to: "Te")
        session.change(name, to: "Test")
        session.change(url, to: "invalid")
        try await wait(model, { !session.busy && session.page?.fields?.first?.children?.last?.children?.first?.text == "Test\ninvalid" })
        model.submit(.executeSelection)
        try await wait(model, { session.validation != nil && session.focusedField == "url" })
        session.values["category"] = "Design"
        session.change(url, to: "https://example.com")
        model.submit(.executeSelection)
        try await wait(model, { model.results.first?.title == "Test" })
        precondition(session.rows.first?.metadata?.first?.value == "Design")
        precondition(model.toggleActionsMenu())
        model.closeActionsMenu()
        for scheme in [ColorScheme.light, .dark] {
            let view = PluginContentView(model: model, session: session, page: session.page!)
                .frame(width: 760, height: 420).background(scheme == .light ? Color.white : Color(white: 0.13)).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderReadCorrupt) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/plugin-ui-\(scheme).png"))
        }
        model.inputText = "none"
        model.inputText = "Tes"
        try await wait(model, { !session.busy && session.rows.count == 1 && session.page?.query == "Tes" })
        session.invoke(2)
        try await wait(model, { session.page?.type == "form" && session.values["name"] == "Test" })
        model.leaveCommand()
        try await wait(model, { session.page?.type == "list" && model.inputText == "Tes" })
        model.reset()
        model.rebuildProviders()
        try await wait(model, { model.pluginCommands.contains { $0.command.indexedID != nil } })
        guard let indexed = model.pluginCommands.first(where: { $0.command.indexedID != nil }) else { throw CocoaError(.coderReadCorrupt) }
        precondition(indexed.command.title == "Test")
        model.query = "Test"
        try await wait(model, { model.results.contains { $0.target.identifier == indexed.id } })
        let row = model.results.first { $0.target.identifier == indexed.id }!
        precondition(model.commandLink(for: row)?.url != nil)
        model.execute(row, action: .open)
        try await wait(model, { model.pluginUI?.rows.first?.id == indexed.command.indexedID && model.pluginUI?.rows.count == 1 })
        app.preferences.pluginHotKeys[indexed.id] = LauncherActionShortcut(code: 7, modifiers: 768, label: "⇧⌘ X")
        let prefs = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(prefs.pluginHotKeys[indexed.id]?.code == 7)
        let indexedSettings = await manager.installed()
        precondition(SettingsSearchIndex.search("Test", app: app, plugins: indexedSettings).contains { $0.title == "Test" })
        await manager.setEnabled("bookmarks", false)
        model.rebuildProviders()
        try await wait(model, { model.pluginUI == nil })
        let plugins = await manager.installed()
        precondition(SettingsSearchIndex.search("显示网址", app: app, plugins: plugins).contains { $0.id == "plugin-bookmarks" })
        let counter = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "examples/plugins/counter/build/package")
        try await manager.install(localDirectory: counter.path)
        await manager.setEnabled("counter", true)
        let installed = await manager.installed()
        precondition(PluginBackground.scheduled(installed).isEmpty)
        guard let increment = await manager.launcherCommands().first(where: { $0.id == "counter/increment" })
        else { throw CocoaError(.coderReadCorrupt) }
        let message = try await PluginUISession(increment, model: model).runHeadless()
        precondition(message == "1")
        try await manager.configure("counter", values: ["$background.count":true])
        let timers = PluginBackground.scheduled(await manager.installed())
        precondition(timers.count == 1 && timers.first?.command.interval == 60)
        let title = try await PluginUISession(timers[0], model: model).runHeadless(background: true)
        precondition(title == "1")
        await manager.setEnabled("counter", false)
        let remaining = await manager.installed()
        precondition(PluginBackground.scheduled(remaining).isEmpty)
        if let path = ProcessInfo.processInfo.environment["ASKY_SNIPPET_PACKAGE"] {
            try await checkCatalog(URL(fileURLWithPath: path), app: app, model: model, root: root)
        }
        precondition(NSApp.windows.allSatisfy { !$0.isVisible })
    }

    static func checkCatalog(_ package: URL, app: AppModel, model: LauncherModel, root: URL) async throws {
        let manager = app.tools.plugins
        let folder = root.appending(path: "catalog")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "rules.json")
        let manifest = folder.appending(path: "asky-plugin.json")
        let legacy: JSONValue = ["apiVersion":3, "id":"asky-snippets", "name":"Snippets",
                                 "version":"1", "entry":"rules.json", "tools":[]]
        try legacy.canonicalData().write(to: manifest)
        let original: JSONValue = ["resultLimit":8, "formats":["date":"yyyy","time":"HH","datetime":"yyyy HH"]]
        try original.canonicalData().write(to: file)
        try await manager.install(localDirectory: folder.path)
        await manager.setEnabled("asky-snippets", true)
        let record = Snippet(name: "Signature", content: "Asky")
        app.upsertSnippet(record)
        app.preferences.snippetHotKeys[record.id] = LauncherActionShortcut(code: 0, modifiers: 256, label: "⌘ A")
        for name in ["rules.json","asky-plugin.json"] {
            try Data(contentsOf: package.appending(path: name)).write(to: folder.appending(path: name))
        }
        try await manager.install(localDirectory: folder.path)
        try await wait(model, { app.systemPlugins.snippets?.interface?.form != nil && app.systemPlugins.active(.snippets) })
        model.setFilter(.snippets, query: "")
        model.editSnippet(app.snippets.first)
        guard let form = model.snippetForm else { throw CocoaError(.coderReadCorrupt) }
        let view = SnippetFormView(model: model, form: form)
        let inputs = view.nodes.flatMap(\.inputs)
        guard let field = inputs.first(where: { $0.id == "extra.category" }) else { throw CocoaError(.coderReadCorrupt) }
        form.binding(field).wrappedValue = "Eng-42"
        precondition(view.nodes.first?.children?.first?.children?.last?.text == "Asky")
        app.preferences.snippetLayoutSettings["show_preview"] = "false"
        precondition(view.nodes.first?.children?.first?.children?.count == 1)
        app.preferences.snippetLayoutSettings["show_preview"] = "true"
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: view.frame(width: 760, height: 420)
                .background(scheme == .light ? Color.white : Color(white: 0.13)).environment(\.colorScheme, scheme))
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderReadCorrupt) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/record-\(scheme).png"))
        }
        form.submit(model)
        model.inputText = "Eng-42"
        try await wait(model, { model.selectedSnippet?.id == record.id })
        guard let saved = app.snippets.first, saved.attributes?["extra.category"] == "Eng-42" else { throw CocoaError(.coderReadCorrupt) }
        precondition(SnippetBrowser(model: model).metadata(saved).contains { $0.value == "Eng-42" })
        precondition(SettingsSearchIndex.search("Eng-42", app: app).contains { $0.id == "snippet-" + record.id })
        try await manager.rollback("asky-snippets")
        try await wait(model, { app.systemPlugins.active(.snippets) && app.systemPlugins.snippets?.interface == nil })
        precondition(app.snippets.first == saved && app.preferences.snippetHotKeys[record.id]?.label == "⌘ A")
        print("Snippets v3 → v4 → v3 preserved data, shortcut, extra field, preview and search")
    }
}
