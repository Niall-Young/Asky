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
        #expect(await manager.definitions().isEmpty)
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

    @Test func localSystemPluginInstallUpdateRollbackAndRejectUnknownID() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let localSource = FileManager.default.temporaryDirectory.appending(path: "local-quick-actions-\(UUID().uuidString)")
        let unknownSource = FileManager.default.temporaryDirectory.appending(path: "local-unknown-v3-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: localSource)
            try? FileManager.default.removeItem(at: unknownSource)
        }
        try FileManager.default.createDirectory(at: localSource, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unknownSource, withIntermediateDirectories: true)

        let manifest = """
        {"id":"asky-ai-quick-actions","name":"AI 快捷动作","apiVersion":3,"version":"1.0.0","entry":"rules.json","tools":[]}
        """
        let rulesV1 = """
        {"templates":[{"id":"builtin.translate","title":"翻译","promptTemplate":"V1 {{selection}}","sfSymbol":"globe","keywords":["translate"],"isBuiltIn":true}]}
        """
        let rulesV2 = """
        {"templates":[{"id":"builtin.translate","title":"翻译","promptTemplate":"V2 {{selection}}","sfSymbol":"globe","keywords":["translate"],"isBuiltIn":true}]}
        """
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
        #expect(installed.systemPlugin == .quickActions)
        #expect(await manager.systemPlugins().installed(.quickActions))
        #expect(await !manager.systemPlugins().active(.quickActions))

        await manager.setEnabled(SystemPlugin.quickActions.id, true)
        #expect(await manager.systemPlugins().active(.quickActions))
        #expect(await manager.systemPlugins().quickActions.first?.promptTemplate == "V1 {{selection}}")

        try rulesV2.write(to: localSource.appending(path: "rules.json"), atomically: true, encoding: .utf8)
        try await manager.update(SystemPlugin.quickActions.id)
        #expect(await manager.systemPlugins().quickActions.first?.promptTemplate == "V2 {{selection}}")

        try await manager.rollback(SystemPlugin.quickActions.id)
        #expect(await manager.systemPlugins().quickActions.first?.promptTemplate == "V1 {{selection}}")

        try await manager.uninstall(SystemPlugin.quickActions.id)
        #expect(await !manager.systemPlugins().installed(.quickActions))
        #expect(FileManager.default.fileExists(atPath: localSource.appending(path: "rules.json").path))
    }
}
