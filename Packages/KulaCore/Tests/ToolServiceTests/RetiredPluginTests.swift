import Contracts
import Foundation
import LocalStore
import Testing
@testable import ToolService

struct RetiredPluginTests {
    @Test func builtInCatalogsAreIndependentOfPlugins() throws {
        let matcher = SystemActionMatcher(discovery: SystemActionCatalog.discovery)
        #expect(matcher.match(query: "sys").count == SystemActionCatalog.all.count)
        #expect(matcher.match(query: "sp").contains { $0.action.id.rawValue == "lock-screen" })
        #expect(WindowTilingCatalog.defaultAliases[.leftHalf] == "left")
        for id in PluginManifest.retiredIDs {
            let json = """
            {"id":"\(id)","name":"Retired","apiVersion":3,"version":"1","entry":"rules.json","tools":[]}
            """
            let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(json.utf8))
            #expect(throws: Error.self) { try manifest.validate(at: FileManager.default.temporaryDirectory) }
        }
    }

    @Test func retiredQuickActionsCannotBeReinstalledOrRestoredOnStartup() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let source = root.appending(path: "local-source")
        let json = #"{"id":"asky-ai-quick-actions","name":"Quick Actions","apiVersion":3,"version":"1","entry":"rules.json","tools":[]}"#
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(json.utf8))
        let retired = InstalledPlugin(manifest: manifest, repository: source.path, commit: "1", enabled: true, configuration: [:])
        store.setCodableSetting("plugins.installed", [retired])
        let current = root.appending(path: "plugins/\(retired.id)")
        let previous = root.appending(path: "plugins/\(retired.id).previous")
        for directory in [source, current, previous] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try json.write(to: directory.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        }
        let manager = PluginManager(store: store)
        #expect(await manager.installed() == [])
        #expect(store.codableSetting("plugins.installed", as: [InstalledPlugin].self) == [])
        #expect(!FileManager.default.fileExists(atPath: current.path))
        #expect(!FileManager.default.fileExists(atPath: previous.path))
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "asky-plugin.json").path))
    }

    @Test func builtInsCannotReturnThroughLocalPackages() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manager = PluginManager(store: try LocalStore(root: root))
        let rules = #"{"commands":{"bookmark":{"keyword":"bm","aliases":[]},"tabs":{"keyword":"st","aliases":[]}}}"#
        try rules.write(to: source.appending(path: "rules.json"), atomically: true, encoding: .utf8)
        for id in ["asky-chrome", "asky-color-picker", "custom"] {
            let json = """
            {"id":"\(id)","name":"Old","apiVersion":3,"version":"1","entry":"rules.json","tools":[]}
            """
            try json.write(to: source.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
            await #expect(throws: Error.self) { try await manager.install(localDirectory: source.path) }
        }
        #expect(await manager.installed().isEmpty)
    }
}
