import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import LocalStore
@testable import ToolService

@Suite struct PluginIconTests {
    @Test func optionalIconsDecodeIndependently() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let page = Data(#"""
        {"type":"grid","columns":2,"items":[{"id":"1","title":"A","icon":"folder"},
        {"id":"2","title":"B","icon":"layout_4_line"},{"id":"3","title":"C"}]}
        """#.utf8)
        try page.write(to: root.appending(path: "page.json"))
        #expect(try PluginPage.decode(page).items?.map(\.icon) == [.folder, nil, nil])
        let json = Data(#"""
        {"id":"example","name":"Example","version":"1","apiVersion":4,"entry":"page.json","tools":[],
         "icon":"assets/missing.png","commands":[
          {"name":"a","title":"A","tool":"ui","mode":"view","icon":"bookmark","iconColor":"orange"},
          {"name":"b","title":"B","tool":"ui","mode":"view","icon":"custom-reset","iconColor":"red"},
          {"name":"c","title":"C","tool":"ui","mode":"view","icon":"search","iconColor":"#fff"},
          {"name":"d","title":"D","tool":"ui","mode":"view"}]}
        """#.utf8)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: json)
        try manifest.validate(at: root)
        let commands = try #require(manifest.commands)
        #expect(commands.map(\.icon) == [.bookmark, nil, .search, nil])
        #expect(commands.map(\.iconColor) == [.orange, .red, nil, nil])
        #expect(try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(manifest)) == manifest)
    }

    private func image(_ width: Int, _ height: Int, type: UTType = .png) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(output))
        return data as Data
    }

    @Test func legacyManifestAndConfinedArtwork() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "plugins/example")
        let assets = directory.appending(path: "assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let json = Data(#"{"id":"example","name":"Example","version":"1","apiVersion":1,"entry":"index.mjs","tools":[],"commands":[{"name":"legacy","title":"Legacy","tool":"test","mode":"action"}]}"#.utf8)
        var manifest = try JSONDecoder().decode(PluginManifest.self, from: json)
        #expect(manifest.icon == nil)
        #expect(manifest.commands?.first?.icon == nil)
        let store = try LocalStore(root: root)
        func manager(icon: String?) -> PluginManager {
            manifest.icon = icon
            let plugin = InstalledPlugin(manifest: manifest, repository: "https://github.com/example/plugin", commit: "1", enabled: true, configuration: [:])
            store.setCodableSetting("plugins.installed", [plugin])
            return PluginManager(store: store)
        }
        let path = "assets/icon.png"
        let file = directory.appending(path: path)
        for size in [40, 512] {
            let data = try image(size, size)
            try data.write(to: file)
            #expect(await manager(icon: path).iconData(for: "example") == data)
        }
        for invalid in try [image(39, 39), image(513, 513), image(40, 41), image(40, 40, type: .jpeg),
                            Data([1, 2, 3]), Data(repeating: 0, count: 2 * 1024 * 1024 + 1)] {
            try invalid.write(to: file)
            #expect(await manager(icon: path).iconData(for: "example") == nil)
        }
        let outside = root.appending(path: "outside.png")
        try image(40, 40).write(to: outside)
        try FileManager.default.copyItem(at: outside, to: directory.appending(path: "icon.png"))
        try FileManager.default.createSymbolicLink(at: assets.appending(path: "escape.png"), withDestinationURL: outside)
        for invalid in [nil, "icon.png", "assets/missing.png", "../../outside.png", outside.path, "assets/escape.png"] {
            #expect(await manager(icon: invalid).iconData(for: "example") == nil)
        }
        #expect(await manager(icon: path).iconData(for: "unknown") == nil)
    }
}
