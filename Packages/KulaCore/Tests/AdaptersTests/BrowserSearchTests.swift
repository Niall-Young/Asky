import Foundation
import Testing
import Contracts
@testable import ToolService
@testable import Adapters

struct BrowserSearchTests {
    @Test func existingFolderAndTabGrantsDoNotOptInToHistory() throws {
        let legacy = Data(#"{"enabled":["chrome","safari"],"folders":["safari","AQ=="],"safariTabsEnabled":true}"#.utf8)
        var settings = try JSONDecoder().decode(BrowserSearchSettings.self, from: legacy)
        #expect(settings.historyEnabled.isEmpty && settings.historySources.isEmpty)
        #expect(settings.tabSources == [.chrome, .safari])
        settings.historyEnabled = [.chrome, .dia]
        #expect(settings.historySources == [.chrome])
        #expect(try JSONDecoder().decode(BrowserSearchSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func browserSearchSwitchesMigrateAndRemainIndependent() throws {
        let legacy = Data(#"{"enabled":["chrome","safari","dia","ego"],"folders":["safari","AQ=="],"diaTabsEnabled":true}"#.utf8)
        var settings = try JSONDecoder().decode(BrowserSearchSettings.self, from: legacy)
        #expect(settings.bookmarkSources == [.chrome, .safari])
        #expect(settings.tabSources == [.chrome, .ego, .dia])
        #expect(settings.historySources.isEmpty)
        settings.bookmarkEnabled.remove(.safari)
        settings.tabsEnabled.remove(.chrome)
        settings.historyEnabled.insert(.safari)
        #expect(settings.folders[.safari] != nil)
        #expect(settings.bookmarkSources == [.chrome])
        #expect(settings.tabSources == [.ego, .dia])
        #expect(settings.historySources == [.safari])
        settings.enabled.remove(.dia)
        #expect(settings.tabSources == [.ego])
        settings.enabled.insert(.dia)
        #expect(settings.tabSources == [.ego, .dia])
        settings.tabsEnabled = []
        settings.bookmarkEnabled = []
        #expect(try JSONDecoder().decode(BrowserSearchSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func diaTextIDsRoundTripAndSwitchOnlyToTheOriginalWebTab() throws {
        let window = "window:A"
        let id = "001:tab-abc%20"
        let url = "https://example.org/page"
        let tab = try #require(DiaTabs.tab(windowID: window, id: id, title: "Page", url: url))
        let target = try #require(BrowserTabTarget(tab.ref.identifier))
        #expect(target.browser == .dia && target.windowID == window && target.tabID == id)
        #expect(DiaTabs.matches(target, expectedURL: url, windowID: window, id: id, url: url))
        #expect(!DiaTabs.matches(target, expectedURL: url, windowID: "other", id: id, url: url))
        #expect(!DiaTabs.matches(target, expectedURL: url, windowID: window, id: "other", url: url))
        #expect(!DiaTabs.matches(target, expectedURL: url, windowID: window, id: id, url: url + "/changed"))
        for invalid in ["file:///private", "dia://settings", "javascript:void(0)", "https://", ""] {
            #expect(DiaTabs.tab(windowID: window, id: id, title: "", url: invalid) == nil)
        }
        let result = SearchResult(source: .chromeTab, target: tab.ref, title: tab.title, actions: [.switchTo])
        #expect(result.mayBePrivateTab)
        let provider = ChromeTabsProvider()
        provider.cache.tabs = [tab]
        #expect(provider.cachedURLs.isEmpty)
        #expect(BrowserTabTarget("dia:window:%ZZ") == nil)
        #expect(BrowserTabTarget("chrome:window:tab") == nil)
    }

    @Test func safariTabsKeepWindowAndOriginalIndexAndStayOutOfLinks() throws {
        let url = "https://example.org/page"
        let tabs = try SafariTabs.tabs(windowID: 9, count: 5, titles: ["A", "B", "C", "A", ""],
            urls: [url, "file:///private", "javascript:void(0)", url, "http://example.org"]) { _ in
            Issue.record("Aligned batches should not read individual tabs")
            return ("", "")
        }
        #expect(tabs.map { $0.ref.identifier } == ["safari:9:1", "safari:9:4", "safari:9:5"])
        let target = try #require(BrowserTabTarget(tabs[1].ref.identifier))
        #expect(SafariTabs.matches(target, expectedURL: url, windowID: 9, index: 4, url: url))
        #expect(!SafariTabs.matches(target, expectedURL: url, windowID: 8, index: 4, url: url))
        #expect(!SafariTabs.matches(target, expectedURL: url, windowID: 9, index: 1, url: url))
        #expect(!SafariTabs.matches(target, expectedURL: url, windowID: 9, index: 4, url: url + "/changed"))
        let provider = ChromeTabsProvider()
        var ordinary = tabs[0]
        ordinary.browser = .chrome
        ordinary.url = "https://public.example"
        provider.cache.tabs = tabs + [ordinary]
        #expect(provider.cachedURLs.map(\.absoluteString) == [ordinary.url])
        provider.invalidate()
        #expect(provider.cache.tabs.isEmpty)
    }

    @Test func incompleteSafariBatchesCannotMisalignTitlesAndURLs() throws {
        let tabs = try SafariTabs.tabs(windowID: 8, count: 2, titles: ["Second"],
                                       urls: ["", "https://second.example"]) { offset in
            offset == 0 ? ("Start", "") : ("Second", "https://second.example")
        }
        #expect(tabs.count == 1)
        #expect(tabs.first?.title == "Second")
        #expect(tabs.first?.ref.identifier == "safari:8:2")
    }

    @Test func bookmarkFoldersAreIndependentAndResultsKeepBrowserIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = BrowserSearchSettings()
        #expect(settings.enabled == [.chrome])
        settings.enabled = [.safari, .dia, .ego]
        settings.bookmarkEnabled = settings.enabled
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
        settings.bookmarkEnabled.remove(.dia)
        #expect(settings.enabled.contains(.dia) && settings.folders[.dia] != nil)
        #expect(Set(try settings.bookmarks(chromeAccess: nil).map(\.browser)) == [.safari, .ego])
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
