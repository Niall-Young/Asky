import Foundation
import Testing
import Contracts
import ToolService
import Adapters

struct BrowserSearchTests {
    @Test func bookmarkFoldersAreIndependentAndResultsKeepBrowserIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = BrowserSearchSettings()
        #expect(settings.enabled == [.chrome])
        settings.enabled = [.safari, .dia, .ego]
        #expect(throws: ChromeBookmarkService.ReadFailure.self) { try settings.bookmarks(chromeAccess: nil) }
        for browser in settings.enabled {
            let folder = root.appending(path: browser.rawValue)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if browser == .safari {
                let leaf: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeLeaf",
                    "URIDictionary": ["title": "Sample"], "URLString": "https://example.org"]
                let invalid = ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "javascript:alert(1)"]
                let list: [String: Any] = ["Title": "com.apple.ReadingList", "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://excluded.example"]
                ]]
                let contents: [String: Any] = ["Children": [["Children": [leaf, leaf, invalid]], list]]
                try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0)
                    .write(to: folder.appending(path: "Bookmarks.plist"))
            } else {
                let profile = folder.appending(path: browser == .dia ? "Default" : "Profile 1")
                try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
                let source = #"{"roots":{"bookmark_bar":{"children":[{"type":"url","name":"Sample","url":"https://example.org"}]}}}"#
                try Data(source.utf8).write(to: profile.appending(path: "Bookmarks"))
            }
            settings.folders[browser] = try folder.bookmarkData(options: [.withSecurityScope],
                includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        let snapshot = settings
        let provider = ChromeBookmarksProvider(load: { try snapshot.bookmarks(chromeAccess: nil) })
        let results = await provider.search("", limit: 20)
        #expect(results.count == 3)
        #expect(Set(results.map(\.id)).count == 3)
        #expect(Set(results.compactMap(SearchBrowser.source(for:))) == settings.enabled)
        #expect(results.allSatisfy { $0.title == "Sample" && $0.subtitle == "https://example.org" })
        #expect(await provider.search("sample", limit: 10).count == 3)
        settings.enabled.remove(.dia)
        settings.folders[.ego] = Data("stale".utf8)
        #expect(try settings.bookmarks(chromeAccess: nil).map(\.browser) == [.safari])
        #expect(try JSONDecoder().decode(BrowserSearchSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func tabsAreRoutedToTheirOriginAndRequireEnabledBrowser() async throws {
        #expect(BrowserTabTarget("1:2")?.browser == .chrome)
        for browser in SearchBrowser.allCases {
            let t = try #require(BrowserTabTarget("\(browser.rawValue):1:2"))
            #expect(t.browser == browser && t.windowID == "1" && t.tabID == "2")
            await #expect(throws: CancellationError.self) {
                try await LauncherChromeBridge(browsers: []).activate(t, expectedURL: "https://example.org")
            }
        }
        for bad in ["other:1:2", "safari:1:2:3", "dia::2", "ego:1:wrong", "1"] {
            #expect(BrowserTabTarget(bad) == nil)
        }
    }
}
