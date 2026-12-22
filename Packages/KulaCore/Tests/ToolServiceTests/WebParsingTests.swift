import Foundation
import Testing
@testable import ToolService

@Suite struct WebParsingTests {
    @Test func deepFallbackScoresParagraphsOnceAndKeepsDocumentOrder() {
        let paragraph = String(repeating: "Visible paragraph with inline text. ", count: 8)
        let body = String(repeating: "<div>", count: 100)
            + "<section><p>\(paragraph)</p><p hidden>Hidden text</p></section>"
            + String(repeating: "</div>", count: 100)
        let links = String(repeating: "Other links ", count: 200)
        let html = "<body><div><a href='/other'>\(links)</a></div>\(body)<div><p>Short</p></div></body>"
        let page = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com")
        #expect(page.markdown == paragraph.trimmingCharacters(in: .whitespaces))
    }

    @Test func mainSelectorsRankByPriorityThenNormalizedLengthThenDocumentOrder() {
        let text = String(repeating: "a", count: 220)
        let html = """
        <body><main>\(text)\(text)</main><article>\(text)</article>
        <div id="js_content">WeChat \(text)</div>
        <div class="ltx_document">First<span> </span>\(text)</div>
        <div class="ltx_page_main">Other     \(text)<span hidden>\(text)</span></div></body>
        """
        let page = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com")
        #expect(page.markdown.contains("First"))
        #expect(!page.markdown.contains("Other"))
        #expect(!page.markdown.contains("WeChat"))
    }

    @Test func charsetPrefersBOMThenStrongHeaderThenMetaOverDefaultLatin1() {
        let html = "<meta charset = 'utf-8'><title>文章</title>"
        let utf8 = Data(html.utf8)
        #expect(WebLocalPageFetcher.decodeText(utf8, headerCharset: "iso-8859-1") == html)
        #expect(WebHTMLCharset.decode(Data([0xef, 0xbb, 0xbf]) + utf8, headerCharset: "gbk") == html)
        let utf16 = Data([0xff, 0xfe]) + Data([65, 0])
        #expect(WebHTMLCharset.decode(utf16, headerCharset: "utf-8") == "A")
        let conflicting = "<meta charset=windows-1252>中文"
        #expect(WebHTMLCharset.decode(Data(conflicting.utf8), headerCharset: "utf8") == conflicting)
        #expect(WebHTMLCharset.decode(Data([0xd6, 0xd0, 0xce, 0xc4])) == "中文")
    }

    @Test func graphAndMainEntitySupplyBothPreviewAndFullPageMetadata() {
        let body = String(repeating: "Longer text for a public article. ", count: 8)
        let html = """
        <html><head><script type="application/ld+json"><![CDATA[
        {"@graph":[{"mainEntity":{"headline":"A &amp; B","dateCreated":"2026-01-02",
          "author":[{"name":"Ada","image":{"@id":"https://example.com/ada.jpg"}},"Lin","Ada"],
          "publisher":{"name":"Publisher"},"description":"Summary",
          "image":[{},{"@id":"https://example.com/cover.jpg"}],"articleBody":"\(body)"}}]}
        ]]></script></head><body>Short</body></html>
        """
        let preview = ChatLinkService.metadata(in: html)
        let page = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com")
        #expect(preview.title == "A & B")
        #expect(preview.title == page.title)
        #expect(preview.publishedAt == "2026-01-02")
        #expect(preview.publishedAt == page.publishedAt)
        #expect(preview.siteName == "Publisher")
        #expect(preview.description == "Summary")
        #expect(preview.image?.absoluteString == "https://example.com/cover.jpg")
        #expect(page.coverImage == preview.image?.absoluteString)
        #expect(page.author == "Ada, Lin")
        #expect(WebJSONLDMetadata.extract(in: html).authorAvatar == "https://example.com/ada.jpg")
        #expect(page.markdown.contains("Longer text"))
    }

    @Test func sharedChallengeMarkersAndLoginRedirects() async throws {
        let content = String(repeating: "Unrelated content ", count: 100)
        for title in ["Log in to X", "Sina Visitor System", "当前环境异常，请稍候", "Checking your browser before accessing example.com"] {
            let preview = ChatLinkService.parseHTML("<title>\(title)</title>", base: nil, fallbackURL: nil)
            #expect(preview.isBlockedInterstitial)
            #expect(WebHTMLMarkdownExtractor.looksBlockedOrThin(title: title, content: content))
        }
        let login = "https://passport.weibo.cn/login"
        let original = "https://weibo.com/12345/abc123"
        let html = "<title>Sign in</title><article>\(content)</article>"
        let fetcher = WebLocalPageFetcher { _, _ in
            LocalHTTPDownload(finalURL: login, status: 200, body: Data(html.utf8))
        }
        let result = try await fetcher.fetch(url: original)
        guard case .fallbackNeeded(nil, _) = result else {
            Issue.record("Login redirect supplied article content")
            return
        }
        #expect(ChatLinkService.parseHTML(html, base: URL(string: login), fallbackURL: URL(string: original)).isBlockedInterstitial)
        #expect(!WebInterstitial.isInterstitialURL(URL(string: login), original: URL(string: login)))
    }

    @Test func xTargetsRequireTheCorrectHostAndEntireNumericID() throws {
        for invalid in ["https://x.com/a/status/123abc", "https://example.org/?url=https://x.com/a/status/123",
                        "https://x.com/home?redirect=https://twitter.com/a/status/123", "ftp://twitter.com/a/status/123"] {
            #expect(WebXClient.target(for: try #require(URL(string: invalid))) == nil)
        }
        let target = try #require(WebXClient.target(for: URL(string: "https://m.x.com/i/web/status/123/photo/1")!))
        #expect(target.id == "123")
        #expect(target.handle == nil)
        #expect(target.handleSegment == "i")
    }

    @Test func rejectsUnavailableAndMismatchedXPayloadsAndParsesBothDateFormats() {
        let error = Data(#"{"code":404,"status":{"text":"Missing"}}"#.utf8)
        #expect(WebXClient.fxTwitter(error) == nil)
        #expect(ChatLinkService.parseXFxTwitterJSON(error, fallbackHandle: nil, isArticlePath: false) == nil)
        let tombstone = Data(#"{"__typename":"TweetTombstone","id_str":"42","text":"Removed"}"#.utf8)
        #expect(WebXClient.syndication(tombstone, expectedID: "42") == nil)
        let tweet = Data(#"{"id_str":"43","user":{"screen_name":"bob"},"text":"Short"}"#.utf8)
        #expect(WebXClient.syndication(tweet, expectedID: "42") == nil)
        for date in ["Wed Oct 10 20:19:24 +0000 2018", "Wed, 10 Oct 2018 20:19:24 +0000",
                     "2018-10-10T22:19:24.000+02:00"] {
            #expect(WebXClient.parseDate(date) == "2018-10-10T20:19:24Z")
        }
    }

    @Test func tokenizerPreservesWordBoundariesAndCJKOrder() {
        #expect(WebObjectiveExtractor.tokenize("A Hi-Fi中文abc_d!😊GO") == ["hi-fi", "中", "文", "中文", "abc_d", "go"])
    }
}
