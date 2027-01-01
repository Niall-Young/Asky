import Foundation
import Testing
@testable import DirectActions

@Suite struct QuicklinksTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_765_459_845) // 2025-12-11T13:30:45Z
    private static let utc = TimeZone(secondsFromGMT: 0)!

    private func context(
        query: String = "",
        clipboard: String = "",
        home: String = "/Users/tester"
    ) -> QuicklinkContext {
        QuicklinkContext(
            query: query,
            clipboard: clipboard,
            date: Self.fixedDate,
            timeZone: Self.utc,
            homeDirectory: home
        )
    }

    @Test func iconRoundTripAndLegacyDecoding() throws {
        let legacy = Data(#"{"name":"Docs","template":"~/Documents","enabled":false}"#.utf8)
        var link = try JSONDecoder().decode(Quicklink.self, from: legacy)
        #expect(link.iconSymbol == nil && link.tag == nil)
        link.iconSymbol = "book"
        link.tag = "项目"
        let data = try JSONEncoder().encode(link)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["enabled"] == nil)
        #expect(try JSONDecoder().decode(Quicklink.self, from: data) == link)
    }

    @Test func singleTagIsTrimmedAndSearchable() throws {
        let docs = Quicklink(name: "Docs", template: "~/Documents", tag: "  工作  ")
        let home = Quicklink(name: "Home", template: "~/", tag: "   ")
        #expect(docs.tag == "工作")
        #expect(home.tag == nil)
        let registry = QuicklinkRegistry(quicklinks: [docs, home])
        for term in ["工作", "gongzuo"] {
            #expect(registry.search(term).map(\.quicklink) == [docs])
        }
    }

    @Test func webSearchEncodesPlusChineseAndReservedCharacters() throws {
        let link = Quicklink(
            name: "Linear 搜索",
            template: "https://linear.app/team/search?q={query}",
            keyword: "lin"
        )
        #expect(link.supportsQuery)
        #expect(!link.usesClipboard)
        #expect(link.targetKind == .web)

        let query = "C++ 中文 & a=b #1/2?x"
        let resolved = try link.resolve(with: context(query: query)).get()
        #expect(resolved.kind == .web)
        #expect(resolved.url.absoluteString.contains("%2B%2B"))
        #expect(!resolved.url.absoluteString.contains("C++"))
        #expect(resolved.url.absoluteString.contains("%26"))
        #expect(resolved.url.absoluteString.contains("%3D"))
        #expect(resolved.url.absoluteString.contains("%23"))
        #expect(resolved.url.absoluteString.contains("%2F"))
        #expect(resolved.url.absoluteString.contains("%3F"))

        let components = try #require(URLComponents(url: resolved.url, resolvingAgainstBaseURL: false))
        #expect(components.host == "linear.app")
        #expect(components.queryItems?.first(where: { $0.name == "q" })?.value == query)
    }

    @Test func onlyReferencedURLArgumentsAreValidated() throws {
        let search = Quicklink(name: "GitHub 搜索", template: "https://github.com/search?q={query}")
        let multiline = "first\nsecond"
        let result = try search.resolve(with: context(query: "Asky", clipboard: multiline)).get()
        #expect(result.url.absoluteString == "https://github.com/search?q=Asky")
        #expect(search.resolve(with: context(query: multiline)) == .failure(.invalidURL))

        let paste = Quicklink(name: "Paste", template: "example://paste?text={clipboard}")
        let link = try paste.resolve(with: context(query: multiline, clipboard: "Asky")).get()
        #expect(link.url.absoluteString == "example://paste?text=Asky")
        #expect(paste.resolve(with: context(clipboard: multiline)) == .failure(.invalidURL))
    }

    @Test func expandsClipboardAndDateTimePlaceholdersInSinglePass() throws {
        let link = Quicklink(
            name: "翻译剪贴板",
            template: "https://translate.google.com/?text={clipboard}&d={date}&t={time}&dt={datetime}"
        )
        #expect(!link.supportsQuery)
        #expect(link.usesClipboard)

        // Clipboard contains literal `{date}` and `+` to verify single-pass expansion (no double substitution).
        let clipboard = "a+b {date}"
        let resolved = try link.resolve(with: context(clipboard: clipboard)).get()
        #expect(resolved.kind == .web)
        let components = try #require(URLComponents(url: resolved.url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first(where: { $0.name == "text" })?.value == "a+b {date}")
        #expect(components.queryItems?.first(where: { $0.name == "d" })?.value == "2025-12-11")
        #expect(components.queryItems?.first(where: { $0.name == "t" })?.value == "13:30:45")
        #expect(components.queryItems?.first(where: { $0.name == "dt" })?.value == "2025-12-11T13:30:45")
        #expect(resolved.url.absoluteString.contains("a%2Bb"))
    }

    @Test func normalizesBareWebDomains() throws {
        let link = Quicklink(name: "Docs", template: "docs.swift.org/search?q={query}")
        let resolved = try link.resolve(with: context(query: "actor")).get()
        #expect(resolved.kind == .web)
        #expect(resolved.url.absoluteString == "https://docs.swift.org/search?q=actor")
    }

    @Test func resolvesAppDeeplinksWithPercentEncoding() throws {
        let link = Quicklink(
            name: "Obsidian Daily",
            template: "obsidian://open?vault=Notes&file={date}-{query}",
            keyword: "obs"
        )
        #expect(link.targetKind == .deeplink)
        let resolved = try link.resolve(with: context(query: "会议 纪要+1")).get()
        #expect(resolved.kind == .deeplink)
        #expect(resolved.url.scheme == "obsidian")
        #expect(resolved.url.absoluteString.contains("%2B1"))
        let components = try #require(URLComponents(url: resolved.url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first(where: { $0.name == "vault" })?.value == "Notes")
        #expect(components.queryItems?.first(where: { $0.name == "file" })?.value == "2025-12-11-会议 纪要+1")
    }

    @Test func expandsLocalPathsWithTildeSpacesAndFileURL() throws {
        let homeProjects = Quicklink(name: "项目目录", template: "~/Projects/{query}", keyword: "proj")
        #expect(homeProjects.targetKind == .localPath)
        let resolved = try homeProjects.resolve(with: context(query: "Asky/App")).get()
        #expect(resolved.kind == .localPath)
        #expect(resolved.url.isFileURL)
        #expect(resolved.displayTarget == "/Users/tester/Projects/Asky/App")

        let spacesPath = Quicklink(name: "设计稿", template: "~/My Projects/{date} {query}")
        let resolvedSpaces = try spacesPath.resolve(with: context(query: "需求文档")).get()
        #expect(resolvedSpaces.displayTarget == "/Users/tester/My Projects/2025-12-11 需求文档")

        let fileScheme = Quicklink(name: "Downloads", template: "file:///Users/tester/Downloads")
        let resolvedFile = try fileScheme.resolve(with: context()).get()
        #expect(resolvedFile.kind == .localPath)
        #expect(resolvedFile.displayTarget == "/Users/tester/Downloads")
    }

    @Test(arguments: [
        "~/Projects/../../etc/passwd",
        "/Users/tester/../root",
    ])
    func blocksPathTraversalInTemplate(_ template: String) {
        #expect(Quicklink.validateTemplate(template) == .failure(.pathTraversal))
    }

    @Test(arguments: [
        "../Secret",
        "Asky/../../etc/passwd",
        "..",
        "a\\..\\b",
    ])
    func blocksPathTraversalInDynamicPlaceholders(_ badArgument: String) {
        let link = Quicklink(name: "项目目录", template: "~/Projects/{query}")
        #expect(link.resolve(with: context(query: badArgument)) == .failure(.pathTraversal))

        let clipLink = Quicklink(name: "剪贴板路径", template: "~/Projects/{clipboard}")
        #expect(clipLink.resolve(with: context(clipboard: badArgument)) == .failure(.pathTraversal))
    }

    @Test(arguments: [
        ("javascript:alert(1)", "javascript"),
        ("JAVASCRIPT:alert({query})", "javascript"),
        ("data:text/html,<script>alert(1)</script>", "data"),
        ("vbscript:msgbox(1)", "vbscript"),
        ("blob:https://example.com/uuid", "blob"),
        ("about:blank", "about"),
        ("osascript:do shell script \"id\"", "osascript"),
        ("applescript://com.apple.scripteditor", "applescript"),
    ])
    func blocksDangerousSchemes(_ template: String, _ expectedScheme: String) {
        #expect(Quicklink.validateTemplate(template) == .failure(.unsafeScheme(expectedScheme)))
    }

    @Test func rejectsMalformedTemplates() {
        #expect(Quicklink.validateTemplate("   ") == .failure(.emptyTemplate))
        #expect(Quicklink.validateTemplate("https://example.com/a b") == .failure(.whitespaceInURL))
        #expect(Quicklink.validateTemplate("https://user:pass@example.com") == .failure(.invalidURL))
        #expect(Quicklink.validateTemplate("obsidian://") == .failure(.invalidURL))
        #expect(Quicklink.validateTemplate("not a url") == .failure(.whitespaceInURL))
        #expect(Quicklink.validateTemplate("./relative/path") == .failure(.invalidLocalPath))
        #expect(Quicklink.validateTemplate("~otheruser/file") == .failure(.invalidLocalPath))
        #expect(Quicklink.validateTemplate("file://evil.com/share") == .failure(.invalidLocalPath))
    }

    @Test func codableRoundTripAndLegacyPartialJSONDecoding() throws {
        let original = Quicklink(
            name: "Linear",
            template: "https://linear.app/team/search?q={query}",
            keyword: "lin",
            applicationPath: "/Applications/Google Chrome.app",
            iconSymbol: "book"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Quicklink.self, from: data)
        #expect(decoded == original)

        let minimalJSON = #"{"name":"Notes","template":"~/Documents"}"#
        let minimal = try JSONDecoder().decode(Quicklink.self, from: Data(minimalJSON.utf8))
        #expect(minimal.name == "Notes")
        #expect(minimal.template == "~/Documents")
        #expect(minimal.normalizedKeyword == nil)
        #expect(minimal.normalizedApplicationPath == nil)
        #expect(minimal.iconSymbol == nil)
    }

    @Test func registryMatchesKeywordScopePinyinAndEmptyCategoryListing() throws {
        let linear = Quicklink(name: "Linear 搜索", template: "https://linear.app/search?q={query}", keyword: "lin")
        let translate = Quicklink(name: "划词翻译", template: "https://translate.google.com/?text={clipboard}", keyword: "fy")
        let notes = Quicklink(name: "项目笔记", template: "~/Notes/{query}")
        let registry = QuicklinkRegistry(quicklinks: [linear, translate, notes])

        // Keyword + space enters scope only for `{query}` quicklinks.
        let (matched, arg) = try #require(registry.matchInput("LIN fix bug 42"))
        #expect(matched.id == linear.id && arg == "fix bug 42")
        #expect(registry.matchInput("lin\u{3000}")?.0.id == linear.id)
        #expect(registry.matchInput("lin") == nil)
        #expect(registry.matchInput("fy hello") == nil)

        // Exact keyword lookup works for all quicklinks.
        #expect(registry.exactKeywordMatch("FY")?.id == translate.id)
        #expect(registry.exactKeywordMatch("lin")?.id == linear.id)

        // Pinyin full & initial search.
        let pinyinFull = registry.search("huacifanyi")
        #expect(pinyinFull.first?.quicklink.id == translate.id)

        let pinyinInitials = registry.search("xmbj")
        #expect(pinyinInitials.first?.quicklink.id == notes.id)

        // Exact keyword ranks first.
        let exactHit = registry.search("fy")
        #expect(exactHit.first?.quicklink.id == translate.id)
        #expect(exactHit.first?.isExactKeyword == true)

        // Empty listing for `ql ` category mode.
        #expect(registry.search("", includeAllWhenEmpty: false).isEmpty)
        #expect(registry.search("", includeAllWhenEmpty: true).count == 3)
    }

    @Test func sharedClockSkipsStaticURLsAndRespectsDayAndZoneChanges() throws {
        var context = QuicklinkContext(query: "{date}", date: Date(timeIntervalSince1970: 86_399), timeZone: Self.utc)
        let links = (0..<40).map { Quicklink(name: "项目 \($0)", template: "https://example.org/\($0)") }
        let registry = QuicklinkRegistry(quicklinks: links)
        for hit in registry.search("xiangmu") { _ = try hit.quicklink.resolve(with: context).get() }
        #expect(registry.search("xiangmu").count == 40)
        _ = try Quicklink.resolve(template: "https://example.org/{query}", context: context).get()
        _ = try Quicklink.resolve(template: "~/Docs", context: context).get()
        #expect(context.clockFormatCount == 0)

        let link = Quicklink(name: "Today", template: "https://example.org/{date}/{time}/{datetime}")
        for _ in 0..<10 {
            #expect(try link.resolve(with: context).get().url.path == "/1970-01-01/23:59:59/1970-01-01T23:59:59")
        }
        #expect(context.clockFormatCount == 1)
        let prior = context
        context.date.addTimeInterval(1)
        #expect(try link.resolve(with: context).get().url.path == "/1970-01-02/00:00:00/1970-01-02T00:00:00")
        context.timeZone = try #require(TimeZone(secondsFromGMT: -3600))
        #expect(try link.resolve(with: context).get().url.path == "/1970-01-01/23:00:00/1970-01-01T23:00:00")
        #expect(try link.resolve(with: prior).get().url.path == "/1970-01-01/23:59:59/1970-01-01T23:59:59")
    }

    @Test func cachedNamesAndTagsPreserveMixedLanguageRanking() {
        let links = [Quicklink(name: "Xiangmu", template: "https://one.org"),
                     Quicklink(name: "项目 Docs", template: "https://two.org"),
                     Quicklink(name: "Docs", template: "https://three.org", tag: "项目")]
        let registry = QuicklinkRegistry(quicklinks: links)
        for query in ["xiangmu", "xm", "项目", "docs", "xm", "xiangmu"] {
            let actual = registry.search(query)
            #expect(actual == QuicklinkRegistry(quicklinks: links).search(query))
            if query == "xiangmu" { #expect(actual.map(\.quicklink.id) == links.map(\.id)) }
        }
    }
}
