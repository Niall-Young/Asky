import Foundation
import LocalStore
import Testing
@testable import ToolService

@Suite struct WebSearchBrowserTests {
    @Test func discoverBrowsers() {
        let urls = ["Zen", "Arc", "Arc copy", "Safari", "Router", "Agent", "Test", "Missing"].map {
            URL(filePath: "/Applications/\($0).app")
        }
        let ids = ["zen", "arc", "arc", "com.apple.Safari", "router", "agent", "com.google.chrome.for.testing"]
        let browsers = WebSearchBrowser.discover(at: urls) { url in
            let index = urls.firstIndex(of: url)!
            guard ids.indices.contains(index) else { return nil }
            var info: [String: Any] = ["CFBundleURLTypes": [["CFBundleURLSchemes": ["http", "https"]]]]
            if index != 4 { info["CFBundleDocumentTypes"] = [["LSItemContentTypes": ["public.html"]]] }
            if index == 5 { info["LSUIElement"] = true }
            return WebSearchBrowser.candidate(url: url, bundleID: ids[index],
                name: url.deletingPathExtension().lastPathComponent, info: info)
        }
        #expect(browsers.map(\.name) == ["Arc", "Safari", "Zen"])
        #expect(WebSearchBrowser.resolve("arc", in: browsers) == urls[1])
        #expect(WebSearchBrowser.resolve("", in: browsers) == nil)
        #expect(WebSearchBrowser.resolve("zen", in: Array(browsers.dropLast())) == nil)
    }

    @Test func persistsBundleIDLocally() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        #expect(WebSearchBrowser.selection(in: store).isEmpty)
        WebSearchBrowser.save("com.apple.Safari", in: store)
        let reopened = try LocalStore(root: root)
        #expect(WebSearchBrowser.selection(in: reopened) == "com.apple.Safari")
        WebSearchBrowser.save("", in: reopened)
        #expect(WebSearchBrowser.selection(in: store).isEmpty)
    }
}
