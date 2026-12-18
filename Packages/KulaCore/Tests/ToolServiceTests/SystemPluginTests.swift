import Contracts
import Foundation
import LocalStore
import Testing
@testable import ToolService

struct SystemPluginTests {
    private func configure(_ manager: PluginManager, plugin: SystemPlugin, rules: String, version: String = "1") async {
        await manager.setReleaseLookup { _ in nil }
        await manager.setInstallationCommand { _, _, _, _ in
            Issue.record("System plugin installation invoked Git")
            throw SystemPlugin.invalid
        }
        await manager.setReleaseDownloader { url, archive in
            #expect(url.host == "codeload.github.com")
            #expect(url.path.hasSuffix("/zip/refs/heads/main"))
            let root = archive.deletingLastPathComponent().appending(path: "fixture-main")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let manifest = """
            {"id":"\(plugin.id)","name":"test","apiVersion":3,"version":"\(version)","entry":"rules.json","tools":[]}
            """
            try manifest.write(to: root.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
            try rules.write(to: root.appending(path: "rules.json"), atomically: true, encoding: .utf8)
            let zip = try await PluginProcess.command("/usr/bin/ditto", ["-c", "-k", "--keepParent", root.path, archive.path], cwd: nil, seconds: 10)
            #expect(zip.exitCode == 0)
        }
    }

    @Test func standaloneCommandsStayWithinTheirOwnPlugin() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        let color = #"{"commands":{"colorPicker":{"keyword":"pick","aliases":["sample"]}}}"#
        let chrome = #"{"commands":{"bookmark":{"keyword":"bm","aliases":["bookmark"]},"tabs":{"keyword":"st","aliases":["tab"]}}}"#
        for (plugin, rules) in [(SystemPlugin.chrome, chrome), (.colorPicker, color)] {
            await configure(manager, plugin: plugin, rules: plugin == .chrome ? color : chrome)
            await #expect(throws: Error.self) { try await manager.install(repository: plugin.repository) }
            await configure(manager, plugin: plugin, rules: rules)
            try await manager.install(repository: plugin.repository)
            #expect(await !manager.systemPlugins().active(plugin))
            await manager.setEnabled(plugin.id, true)
        }
        let state = await manager.systemPlugins()
        #expect(state.commandRule("colorPicker")?.keyword == "pick")
        #expect(state.commandRule("colorHistory")?.keyword == "coh")
        #expect(SystemPlugin.owner(of: "colorHistory") == .colorPicker)
        #expect(state.commandRule("tabs")?.aliases == ["tab"])
        #expect(state.commandRule("link") == nil)
        await configure(manager, plugin: .chrome, rules: chrome.replacingOccurrences(of: "st", with: "bm"), version: "2")
        await #expect(throws: Error.self) { try await manager.update(SystemPlugin.chrome.id) }
        #expect(await manager.systemPlugins().commandRule("tabs")?.keyword == "st")
    }

    @Test func sourceAndLifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let manager = PluginManager(store: store)
        let plugin = SystemPlugin.snippets
        let rules = #"{"formats":{"date":"yyyy","time":"HH","datetime":"HH:mm"},"resultLimit":5}"#
        #expect(!manager.initialSystemPlugins.installed(plugin))
        await configure(manager, plugin: plugin, rules: rules)
        await #expect(throws: Error.self) { try await manager.install(repository: SystemPlugin.windows.repository) }
        try await manager.install(repository: plugin.repository.lowercased() + ".git")
        let manifest = try #require(await manager.installed().first?.manifest)
        #expect(throws: Error.self) {
            try SystemPlugin.checkSource("https://github.com/other/asky-plugin-snippets", manifest: manifest)
        }
        #expect(await manager.systemPlugins().installed(plugin))
        guard case .upToDate = try await manager.update(plugin.id) else {
            Issue.record("Identical rules should not replace the active version")
            return
        }
        #expect(await !manager.systemPlugins().active(plugin))
        await manager.setEnabled(plugin.id, true)
        #expect(PluginManager(store: store).initialSystemPlugins.active(plugin))
        #expect(await manager.launcherCommands().isEmpty)
        await configure(manager, plugin: plugin, rules: "{}", version: "bad")
        await #expect(throws: Error.self) { try await manager.update(plugin.id) }
        #expect(await manager.systemPlugins().snippets?.resultLimit == 5)
        await configure(manager, plugin: plugin, rules: rules.replacingOccurrences(of: ":5", with: ":8"), version: "2")
        try await manager.update(plugin.id)
        #expect(await manager.systemPlugins().snippets?.resultLimit == 8)
        try await manager.rollback(plugin.id)
        #expect(await manager.systemPlugins().snippets?.resultLimit == 5)
        #expect(await manager.systemPlugins().active(plugin))
        try FileManager.default.removeItem(at: root.appending(path: "plugins/\(plugin.id)/rules.json"))
        #expect(!PluginManager(store: store).initialSystemPlugins.active(plugin))
        try await manager.uninstall(plugin.id)
        #expect(await manager.installed().isEmpty)
    }

    @Test func systemActionRegistrationAndAliases() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        let plugin = SystemPlugin.systemActions
        await configure(manager, plugin: plugin, rules: #"{"actions":{"unknown":[]},"discovery":[]}"#)
        await #expect(throws: Error.self) { try await manager.install(repository: plugin.repository) }
        await configure(manager, plugin: plugin, rules: #"{"actions":{"empty-trash":["cleanup"]},"discovery":["discover"]}"#)
        try await manager.install(repository: plugin.repository)
        await manager.setEnabled(plugin.id, true)
        let state = await manager.systemPlugins()
        let matcher = SystemActionMatcher(actions: state.systemActions, discovery: try #require(state.actions?.discovery))
        #expect(matcher.match(query: "discover").count == 1)
        #expect(matcher.match(query: "cleanup").first?.action.needsConfirmation == true)
        #expect(matcher.match(query: "dark").isEmpty)
    }

    @Test func retiredQuickActionsCannotBeReinstalledOrRestoredOnStartup() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let source = root.appending(path: "local-source")
        let repository = "https://github.com/Niall-Young/asky-plugin-ai-quick-actions"
        let json = #"{"id":"asky-ai-quick-actions","name":"Quick Actions","apiVersion":3,"version":"1","entry":"rules.json","tools":[]}"#
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(json.utf8))
        #expect(!PluginManager.officialRepositories.contains(repository))
        #expect(throws: Error.self) { try SystemPlugin.checkSource(repository, manifest: manifest) }
        #expect(throws: Error.self) { try SystemPlugin.checkSource(source.path, manifest: manifest) }

        let retired = InstalledPlugin(manifest: manifest, repository: source.path, commit: "1", enabled: true, configuration: [:])
        var remaining = retired
        remaining.manifest.id = SystemPlugin.snippets.id
        remaining.repository = SystemPlugin.snippets.repository
        store.setCodableSetting("plugins.installed", [retired, remaining])
        let current = root.appending(path: "plugins/\(retired.id)")
        let previous = root.appending(path: "plugins/\(retired.id).previous")
        for directory in [source, current, previous] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try json.write(to: directory.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        }
        let manager = PluginManager(store: store)
        #expect(await manager.installed() == [remaining])
        #expect(store.codableSetting("plugins.installed", as: [InstalledPlugin].self) == [remaining])
        #expect(!FileManager.default.fileExists(atPath: current.path))
        #expect(!FileManager.default.fileExists(atPath: previous.path))
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "asky-plugin.json").path))
    }

    @Test func localSystemPluginInstallUpdateRollbackAndRejectUnknownID() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let localSource = FileManager.default.temporaryDirectory.appending(path: "local-snippets-\(UUID().uuidString)")
        let unknownSource = FileManager.default.temporaryDirectory.appending(path: "local-unknown-v3-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: localSource)
            try? FileManager.default.removeItem(at: unknownSource)
        }
        try FileManager.default.createDirectory(at: localSource, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unknownSource, withIntermediateDirectories: true)

        let manifest = """
        {"id":"asky-snippets","name":"Snippets","apiVersion":3,"version":"1.0.0","entry":"rules.json","tools":[]}
        """
        let rulesV1 = #"{"formats":{"date":"yyyy","time":"HH","datetime":"HH:mm"},"resultLimit":5}"#
        let rulesV2 = rulesV1.replacingOccurrences(of: ":5", with: ":8")
        try manifest.write(to: localSource.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        try rulesV1.write(to: localSource.appending(path: "rules.json"), atomically: true, encoding: .utf8)

        let unknownManifest = """
        {"id":"asky-unknown","name":"Unknown","apiVersion":3,"version":"1.0.0","entry":"rules.json","tools":[]}
        """
        try unknownManifest.write(to: unknownSource.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: unknownSource.appending(path: "rules.json"), atomically: true, encoding: .utf8)

        let store = try LocalStore(root: root)
        let manager = PluginManager(store: store)

        await #expect(throws: Error.self) {
            try await manager.install(localDirectory: unknownSource.path)
        }

        try await manager.install(localDirectory: localSource.path)
        let installed = try #require(await manager.installed().first)
        #expect(installed.isLocal == true)
        #expect(installed.isOfficial == false)
        #expect(installed.systemPlugin == .snippets)
        #expect(await manager.systemPlugins().installed(.snippets))
        #expect(await !manager.systemPlugins().active(.snippets))

        await manager.setEnabled(SystemPlugin.snippets.id, true)
        #expect(await manager.systemPlugins().active(.snippets))
        #expect(await manager.systemPlugins().snippets?.resultLimit == 5)

        try rulesV2.write(to: localSource.appending(path: "rules.json"), atomically: true, encoding: .utf8)
        try await manager.update(SystemPlugin.snippets.id)
        #expect(await manager.systemPlugins().snippets?.resultLimit == 8)

        try await manager.rollback(SystemPlugin.snippets.id)
        #expect(await manager.systemPlugins().snippets?.resultLimit == 5)

        try await manager.uninstall(SystemPlugin.snippets.id)
        #expect(await !manager.systemPlugins().installed(.snippets))
        #expect(FileManager.default.fileExists(atPath: localSource.appending(path: "rules.json").path))
    }
}
