import Foundation
import Testing
@testable import ToolService

struct DiaHostTests {
    @Test func registerOnlyInDiaAndExistingSharedRegistry() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let dia = root.appending(path: "Dia/User Data")
        let chrome = root.appending(path: "Google/Chrome")
        let shared = chrome.appending(path: "NativeMessagingHosts")
        let file = "app.asky.browser_search.json"
        let local = dia.appending(path: "NativeMessagingHosts").appending(path: file)
        let executable = root.appending(path: "Asky.app/Contents/MacOS/asky-dia")
        try BrowserExtension.registerDiaHost(executable: executable, diaRoot: dia, chromeRoot: chrome)
        #expect(fm.fileExists(atPath: local.path))
        #expect(!fm.fileExists(atPath: chrome.path))

        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let other = shared.appending(path: "other.json")
        try Data("{}".utf8).write(to: other)
        let moved = root.appending(path: "New Folder/Asky.app/Contents/MacOS/asky-dia")
        for path in [executable, moved] {
            try BrowserExtension.registerDiaHost(executable: path, diaRoot: dia, chromeRoot: chrome)
            let data = try Data(contentsOf: local)
            #expect(try Data(contentsOf: shared.appending(path: file)) == data)
            let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(manifest["path"] as? String == path.path)
            #expect(manifest["name"] as? String == "app.asky.browser_search")
            #expect(manifest["type"] as? String == "stdio")
            #expect(manifest["allowed_origins"] as? [String] == ["chrome-extension://cneechjkheckmikpgbdafmopopkcfeim/"])
            #expect(try Data(contentsOf: other) == Data("{}".utf8))
        }
    }
}
