import Contracts
import Foundation
import LocalStore
import Testing
@testable import ToolService

@Suite struct PluginUITests {
    private var repository: URL {
        (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    }

    @Test func isolatedStateConfigurationUpdateAndRollback() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        let source = root.appending(path: "source")
        try FileManager.default.copyItem(at: repository.appending(path: "examples/plugins/symbols"), to: source)
        try await manager.install(localDirectory: source.path)
        #expect(await manager.launcherCommands().isEmpty)
        await manager.setEnabled("symbols", true)
        let entry = try #require(await manager.launcherCommands().first)
        let loaded = try await manager.uiSource(entry)
        #expect(try PluginPage.decode(loaded.data).items?.count == 5)
        try await manager.validateSession(loaded.plugin, saving: ["count": 1])
        try await manager.configure("symbols", values: ["$keyword.main": "abc"])
        await #expect(throws: Error.self) { try await manager.validateSession(loaded.plugin, saving: [:]) }
        await #expect(throws: Error.self) { try await manager.uiSource(entry) }
        let next = try #require(await manager.launcherCommands().first)
        #expect(next.command.keyword == "abc")
        #expect(try await manager.uiSource(next).state["count"] == 1)
        let manifest = source.appending(path: "asky-plugin.json")
        var metadata = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: manifest)).objectValue)
        metadata["capabilities"] = ["clipboard.read"]
        try JSONValue.object(metadata).canonicalData().write(to: manifest)
        try await manager.install(localDirectory: source.path)
        #expect(await manager.launcherCommands().isEmpty)
        try await manager.rollback("symbols")
        await manager.setEnabled("symbols", true)
        let restored = try #require(await manager.launcherCommands().first)
        #expect(try await manager.uiSource(restored).state["count"] == 1)
        try await manager.uninstall("symbols")
        await #expect(throws: Error.self) { try await manager.uiSource(restored) }
        try await manager.install(localDirectory: source.path)
        await manager.setEnabled("symbols", true)
        let fresh = try #require(await manager.launcherCommands().first)
        #expect(try await manager.uiSource(fresh).state == [:])
    }

    @Test func boundedNativePages() throws {
        for json in [
            #"{"type":"html"}"#,
            #"{"type":"form","fields":[{"type":"shell","id":"x","label":"Run"}]}"#,
            #"{"type":"list","items":[{"id":"1","title":"a"},{"id":"1","title":"b"}]}"#,
            #"{"type":"list","actions":[{"type":"open","title":"Open","value":"file:///tmp/demo"}]}"#,
            #"{"type":"detail","actions":[{"type":"open","title":"Open","value":"https://user:password@example.org"}]}"#,
            #"{"type":"detail","actions":[{"type":"exec","title":"Exec","value":"test"}]}"#
        ] {
            #expect(throws: Error.self) { try PluginPage.decode(Data(json.utf8)) }
        }
        #expect(throws: Error.self) { try PluginPage.decode(Data(count: 1_048_577)) }
    }

    @Test func reservedIDsAndUnknownCapabilitiesAreRejected() throws {
        let directory = repository.appending(path: "examples/plugins/symbols")
        var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: directory.appending(path: "asky-plugin.json")))
        try manifest.validate(at: directory)
        manifest.capabilities = ["network"]
        #expect(throws: Error.self) { try manifest.validate(at: directory) }
        manifest.capabilities = nil
        manifest.id = SystemPlugin.snippets.id
        #expect(throws: Error.self) { try manifest.validate(at: directory) }
    }
}
