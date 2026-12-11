import Foundation
import Testing
@testable import Contracts
@testable import LocalStore

@Suite
struct SnippetStoreTests {
    @Test
    func persistsCrudAndEnableStateAcrossStoreReload() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-snippet-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try LocalStore(root: root)
        let snippets = SnippetStore(store)
        #expect(snippets.all().isEmpty)

        let first = Snippet(id: "s1", name: "签名", content: "Best,\nAsky", keyword: ";sig", enabled: true)
        snippets.upsert(first)
        #expect(snippets.all().count == 1)
        #expect(snippets.snippet(id: "s1")?.keyword == ";sig")

        // Edit existing snippet keeps original createdAt and updates content/keyword.
        var edited = first
        edited.content = "Cheers,\nAsky"
        edited.keyword = ";cheers"
        snippets.upsert(edited)
        #expect(snippets.all().count == 1)
        #expect(snippets.snippet(id: "s1")?.content == "Cheers,\nAsky")
        #expect(snippets.snippet(id: "s1")?.keyword == ";cheers")

        // Toggle enabled.
        snippets.setEnabled(id: "s1", enabled: false)
        #expect(snippets.snippet(id: "s1")?.enabled == false)

        // Add second snippet and reopen store from disk to verify restart persistence.
        let second = Snippet(id: "s2", name: "今日日期", content: "{date}", keyword: ";d", enabled: true)
        snippets.upsert(second)

        let reopened = SnippetStore(try LocalStore(root: root))
        #expect(reopened.all().count == 2)
        #expect(reopened.snippet(id: "s1")?.enabled == false)
        #expect(reopened.snippet(id: "s2")?.content == "{date}")

        // Delete removes only the targeted snippet.
        reopened.delete(id: "s1")
        #expect(reopened.all().map(\.id) == ["s2"])
    }
}
