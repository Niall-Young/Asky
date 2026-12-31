import Contracts
import Foundation
import LocalStore
import Testing
@testable import ToolService

@Suite struct PluginUITests {
    private var repository: URL {
        (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    }

    @Test func sharedSDKValidationCases() throws {
        struct Fixture: Decodable {
            let name: String
            let valid: Bool
            let manifest: PluginManifest
            let page: JSONValue
        }
        let cases = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: repository.appending(path: "PluginSDK/test/parity.json")))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for sample in cases {
            try sample.page.canonicalData().write(to: directory.appending(path: sample.manifest.entry))
            let accepted = (try? sample.manifest.validate(at: directory)) != nil
            #expect(accepted == sample.valid, "\(sample.name)")
        }
    }

    @Test func formPickerComponentsAreBounded() {
        let kinds = ["date", "time", "datetime", "duration", "date_range", "time_range", "datetime_range"]
        #expect(PluginPage.validFields(kinds.map { .init($0, $0, $0) }))
        var clock = PluginPage.Field("clock", "time", "Time")
        clock.components = ["hour", "minute", "second"]
        #expect(PluginPage.validFields([clock]))
        for invalid in [[], ["day"], ["second", "hour"], ["minute", "minute"], ["second"]] {
            clock.components = invalid
            #expect(!PluginPage.validFields([clock]))
        }
        var duration = PluginPage.Field("countdown", "duration", "Duration")
        duration.components = ["second"]
        #expect(PluginPage.validFields([duration]))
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
        for id in ["asky-snippets", "asky-system-actions", "asky-window-management", "asky-chrome", "asky-color-picker"] {
            manifest.id = id
            #expect(throws: Error.self) { try manifest.validate(at: directory) }
        }
    }

    @Test func indexedItemsAreLocalAndRevocable() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(store: try LocalStore(root: root))
        let source = root.appending(path: "source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("function askyRender() {}".utf8).write(to: source.appending(path: "app.js"))
        try Data(#"""
        {"name":"Indexed","id":"indexed","apiVersion":4,"entry":"app.js","tools":[],"version":"1",
         "commands":[{"name":"list","title":"List","tool":"ui","mode":"view","indexKey":"rows"}]}
        """#.utf8).write(to: source.appending(path: "asky-plugin.json"))
        try await manager.install(localDirectory: source.path)
        await manager.setEnabled("indexed", true)
        let parent = try #require(await manager.launcherCommands().first)
        let sourceInfo = try await manager.uiSource(parent)
        let state: JSONValue = ["rows":[["id":"a","title":"First"],["id":"a","title":"Again"],["id":"../","title":"Bad"]]]
        try await manager.validateSession(sourceInfo.plugin, saving: state, expectedState: [:])
        let commands = await manager.launcherCommands()
        #expect(commands.map(\.id) == ["indexed/list","indexed/list.a"])
        #expect(commands.last?.command.entryName == "list")
        let entry = try #require(commands.last)
        #expect(try await manager.uiSource(entry).state == state)
        await #expect(throws: Error.self) {
            try await manager.validateSession(sourceInfo.plugin, saving: [:], expectedState: [:])
        }
        for invalid: [String: JSONValue] in [["$disabled.list":"true"], ["$keyword.list":false], ["$background.list":1]] {
            await #expect(throws: Error.self) { try await manager.configure("indexed", values: invalid) }
        }
        try await manager.configure("indexed", values: ["$disabled.list":true])
        #expect(await manager.launcherCommands().isEmpty)
        await #expect(throws: Error.self) { try await manager.uiSource(entry) }
        try await manager.configure("indexed", values: [:])
        try await manager.validateSession(sourceInfo.plugin, saving: [:], expectedState: state)
        #expect(await manager.launcherCommands().count == 1)
        await #expect(throws: Error.self) { try await manager.uiSource(entry) }
    }

    @Test func settingsItemsUseTheLauncherCollectionAndRejectStaleChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let manager = PluginManager(store: store)
        let folder = root.appending(path: "studio")
        try FileManager.default.createDirectory(at: folder.appending(path: "dist"), withIntermediateDirectories: true)
        try Data("function main() {}".utf8).write(to: folder.appending(path: "dist/plugin.js"))
        let manifest = repository.appending(path: "examples/plugins/studio/asky-plugin.json")
        try FileManager.default.copyItem(at: manifest, to: folder.appending(path: "asky-plugin.json"))
        try await manager.install(localDirectory: folder.path)
        await manager.setEnabled("studio", true)
        let plugin = try #require(await manager.installed().first)
        let command = try #require(await manager.launcherCommands().first { $0.command.name == "projects" })
        let source = try await manager.uiSource(command)
        #expect(source.state["projects"]?.arrayValue?.count == 6)
        let item = try await manager.settingsItem(for: plugin, id: "shoot1")
        var values: [String: JSONValue] = ["title":"  ", "subtitle":"Pier", "style":"外景拍摄"]
        await #expect(throws: Error.self) {
            try await manager.updateSettingsItem(for: plugin, original: nil, values: values)
        }
        values["title"] = "Blue"
        values["id"] = "shoot1"
        try await manager.updateSettingsItem(for: plugin, original: nil, values: values)
        let created = try #require(await manager.launcherCommands().first { $0.command.title == "Blue" })
        let id = try #require(created.command.indexedID)
        #expect(id != "shoot1")
        #expect(created.command.subtitle == "Pier")
        await #expect(throws: Error.self) {
            try await manager.validateSession(source.plugin, saving: [:], expectedState: source.state)
        }
        let current = try await manager.uiSource(command)
        var state = try #require(current.state.objectValue)
        state["letter"] = "Draft"
        try await manager.validateSession(current.plugin, saving: .object(state), expectedState: current.state)
        values["title"] = "Updated"
        try await manager.updateSettingsItem(for: plugin, original: item, values: values)
        let updated = try await manager.settingsItem(for: plugin, id: "shoot1")
        #expect(updated["title"] == "Updated")
        #expect(updated["date"] == item["date"])
        #expect(try await manager.uiSource(command).state["letter"] == "Draft")
        await #expect(throws: Error.self) {
            try await manager.updateSettingsItem(for: plugin, original: item, values: nil)
        }
        let restarted = PluginManager(store: store)
        let rows = try #require(try await restarted.uiSource(command).state["projects"]?.arrayValue)
        let overrides = ["$keyword.projects.shoot1": JSONValue.string("shoot"), "$disabled.projects.shoot1":true]
        try await restarted.configure("studio", values: plugin.configuration.merging(overrides) { _, new in new })
        #expect(await restarted.launcherCommands().contains { $0.command.indexedID == "shoot1" && $0.command.keyword == "shoot" })
        let key = "$disabled.record.projects.shoot1"
        var changed = plugin.configuration.merging(overrides) { _, new in new }
        changed[key] = true
        try await restarted.configure("studio", values: changed)
        #expect(await restarted.launcherCommands().allSatisfy { $0.command.indexedID != "shoot1" })
        changed[key] = false
        try await restarted.configure("studio", values: changed)
        #expect(await restarted.launcherCommands().contains { $0.command.indexedID == "shoot1" })
        for row in rows { try await restarted.updateSettingsItem(for: plugin, original: row, values: nil) }
        #expect(await restarted.installed().first?.configuration == plugin.configuration)
        #expect(try await restarted.uiSource(command).state["projects"] == [])
        #expect(await restarted.launcherCommands().allSatisfy { $0.command.indexedID == nil })
        await #expect(throws: Error.self) { try await restarted.uiSource(created) }
    }

    @Test func nestedFormsAndShortcutLimits() throws {
        let form = try PluginPage.decode(Data(#"""
        {"type":"form","fields":[{"id":"layout","label":"","type":"columns","children":[
          {"id":"name","type":"text","label":"Name","autoFocus":true,"onChange":"name"},
          {"id":"details","type":"group","label":"Details","children":[
            {"id":"preview","type":"preview","label":"Preview","text":"Hello"},
            {"id":"tag","label":"Category","type":"select","options":["A","B"]}
          ]}
        ]}],"actions":[{"type":"callback","title":"Run","value":"0","shortcut":"cmd+shift+enter"}]}
        """#.utf8))
        #expect(form.inputs.map(\.id) == ["name", "tag"])
        #expect(form.inputs.last?.defaultValue == "A")
        #expect(PluginPage.validShortcut("ctrl+x"))
        #expect(PluginPage.validShortcut("cmd+enter"))
        for key in ["c","shift+c","cmd+cmd+n","cmd+","cmd+shell","cmd++z"] {
            #expect(!PluginPage.validShortcut(key))
        }
        for invalid in [
            #"{"type":"form","fields":[{"id":"g","type":"group","label":"","children":[{"id":"g","label":"x","type":"text"}]}]}"#,
            #"{"type":"form","fields":[{"id":"x","type":"columns","label":"","children":[]}]}"#,
            #"{"type":"grid","columns":0}"#,
            #"{"type":"list","actions":[{"type":"clipboard.history","title":"Read","offset":21,"value":"0"}]}"#,
            #"{"type":"form","fields":[{"id":"x","type":"select","label":"","options":["x","x"]}]}"#,
            #"{"type":"list","actions":[{"type":"paste","title":"Paste","cursor":3,"value":"🌏"}]}"#
        ] { #expect(throws: Error.self) { try PluginPage.decode(Data(invalid.utf8)) } }
    }

    @Test func retiredSnippetBindingIsRejectedAndAttributesSurvive() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(#"""
        {"id":"asky-snippets","name":"Snippets","version":"2","tools":[],"binding":"snippets",
         "apiVersion":4,"entry":"rules.json","minimumHostAPI":4}
        """#.utf8))
        let rules = #"""
        {"formats":{"date":"yyyy","time":"HH","datetime":"yyyy HH"},"resultLimit":4,"interface":{
          "version":4,"commands":["snippets","snippet-create","snippet-manage"],"actions":["edit","create"],
          "settings":["enabled","commands","collection"],"preview":true,"placeholders":[],
          "form":[{"id":"content","label":"Body","type":"editor"},{"id":"name","label":"Name","type":"text"},
            {"id":"keyword","label":"Keyword","type":"text"},{"id":"enabled","label":"Enabled","type":"toggle"},
            {"id":"extra.team","label":"Team","type":"text"}],"searchFields":["extra.team"]}}
        """#
        let file = directory.appending(path: "rules.json")
        try Data(rules.utf8).write(to: file)
        #expect(throws: Error.self) { try manifest.validate(at: directory) }
        manifest.capabilities = ["selection.read"]
        #expect(throws: Error.self) { try manifest.validate(at: directory) }
        manifest.capabilities = nil
        manifest.entry = "dist/plugin.js"
        #expect(throws: Error.self) { try manifest.validate(at: directory) }
        manifest.entry = "rules.json"
        try Data(rules.replacingOccurrences(of: "extra.team", with: "name").utf8).write(to: file)
        #expect(throws: Error.self) { try manifest.validate(at: directory) }
        var item = Snippet(name: "Signature", content: "Regards")
        item.attributes = ["extra.team":"Design"]
        let decoded = try JSONDecoder().decode(Snippet.self, from: JSONEncoder().encode(item))
        #expect(SnippetSearch.search("Design", in: [decoded], searchFields: ["extra.team"]).first?.snippet == item)
        #expect(SnippetSearch.search("Design", in: [decoded]).isEmpty)
    }
}
