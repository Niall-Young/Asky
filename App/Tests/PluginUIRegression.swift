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
        session.values = ["name":"Test","url":"https://example.com","category":"Design"]
        model.submit(.executeSelection)
        try await wait(model, { model.results.first?.title == "Test" })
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
        await manager.setEnabled("bookmarks", false)
        model.rebuildProviders()
        try await wait(model, { model.pluginUI == nil })
        let plugins = await manager.installed()
        precondition(SettingsSearchIndex.search("显示网址", app: app, plugins: plugins).contains { $0.id == "plugin-bookmarks" })
        precondition(NSApp.windows.allSatisfy { !$0.isVisible })
    }
}
