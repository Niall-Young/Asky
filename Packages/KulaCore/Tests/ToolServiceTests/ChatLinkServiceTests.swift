import Contracts
import Foundation
import LocalStore
import XCTest
import os
@testable import ToolService

final class ChatLinkServiceTests: XCTestCase {
    func testSourceNameTitleAndDate() {
        let html = """
        <meta content="Cognition &amp; AI" property="og:site_name">
        <meta property='og:title' content='Devin Security'>
        <meta property="article:published_time" content="2026-10-26T09:00:00Z">
        """
        let source = ChatLinkService.metadata(in: html)
        XCTAssertEqual(source.siteName, "Cognition & AI")
        XCTAssertEqual(source.title, "Devin Security")
        XCTAssertEqual(source.publishedAt, "2026-10-26T09:00:00Z")
        let fallback = ChatLinkService.metadata(in: "<title>Fallback</title>")
        XCTAssertEqual(fallback.title, "Fallback")
        XCTAssertNil(fallback.siteName)
        XCTAssertNil(fallback.publishedAt)
    }

    func testMetadataAttributeOrderAndEntities() {
        let html = """
        <meta content="A &amp; B" property="og:title">
        <meta name='description' content='Unrelated'>
        """
        XCTAssertEqual(ChatLinkService.meta("og:title", in: html).map(ChatLinkService.decode), "A & B")
        XCTAssertEqual(ChatLinkService.meta("og:title", in: "<meta property=\"og:title\" content=\"Devin's Security\">"), "Devin's Security")
        XCTAssertNil(ChatLinkService.meta("missing", in: html))
        XCTAssertEqual(ChatLinkService.capture("<title[^>]*>([\\s\\S]*?)</title>", in: "<TITLE>Fallback</TITLE>"), "Fallback")
        XCTAssertEqual(ChatLinkService.decode("A &#x2014; B &mdash; C &#39;D&#39; &nbsp;"), "A — B — C 'D'")
    }

    func testUnquotedMetaJSONLDAndBlockedPlaceholders() {
        let html = """
        <html><head>
        <meta name=apple-mobile-web-app-title content="Title">
        <meta name=application-name content="Title">
        <title>Just a moment...</title>
        <script type="application/ld+json">
        {"headline":"Real Headline From JSON-LD","datePublished":"2026-11-18T10:00:00Z","publisher":{"name":"36氪"}}
        </script>
        </head></html>
        """
        let preview = ChatLinkService.metadata(in: html)
        XCTAssertEqual(preview.title, "Real Headline From JSON-LD")
        XCTAssertEqual(preview.siteName, "36氪")
        XCTAssertEqual(preview.publishedAt, "2026-11-18T10:00:00Z")
    }

    func testSiteNameSuffixInferenceAndHyphenSafety() {
        let krURL = URL(string: "https://m.36kr.com/p/4024942758268804")!
        XCTAssertEqual(
            ChatLinkService.inferSiteName(fromTitle: "刚刚，谷歌Gemini 4 Argon上线，API价格限时五折-36氪", url: krURL),
            "36氪"
        )
        XCTAssertEqual(
            ChatLinkService.inferSiteName(fromTitle: "Introducing Claude Opus | Anthropic", url: URL(string: "https://anthropic.com/news")!),
            "Anthropic"
        )
        // Technical hyphens without CJK or host-stem match must not be misidentified as a site name.
        XCTAssertNil(ChatLinkService.inferSiteName(fromTitle: "Benchmarking GPT-4o", url: URL(string: "https://example.com/post")!))
        XCTAssertNil(ChatLinkService.inferSiteName(fromTitle: "Release Notes 2026-11-19", url: URL(string: "https://example.com/post")!))
        // Homepage slogans containing clause/list punctuation must not be mistaken for site names.
        XCTAssertNil(ChatLinkService.inferSiteName(fromTitle: "百度开发者中心 - 汇聚、开放、助力、共赢", url: URL(string: "https://developer.baidu.com")!))
        XCTAssertNil(ChatLinkService.inferSiteName(fromTitle: "知乎 - 有问题，就会有答案", url: URL(string: "https://www.zhihu.com")!))
    }

    func testIconExtractionPrioritizesRasterAndSkipsEmptyDataURIs() {
        let base = URL(string: "https://news.example.com/article/1")!
        let html = """
        <link rel="icon" href="data:;base64,=">
        <link rel="icon" type="image/svg+xml" href="/logo.svg">
        <link rel="apple-touch-icon" sizes="180x180" href="/apple.png">
        <link rel="shortcut icon" sizes="32x32" href="/static/icon-32.png">
        """
        let icons = ChatLinkService.extractIconURLs(in: html, base: base)
        XCTAssertEqual(icons, [
            URL(string: "https://news.example.com/static/icon-32.png")!,
            URL(string: "https://news.example.com/apple.png")!
        ])
    }

    func testGB18030Decoding() {
        let raw = "<html><head><meta charset=\"gbk\"><title>中文财经标题 - 新浪财经</title></head></html>"
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringConvertIANACharSetNameToEncoding("gb18030" as CFString)))
        let data = raw.data(using: encoding)!
        let decoded = WebHTMLCharset.decode(data, headerCharset: nil)
        let preview = ChatLinkService.metadata(in: decoded)
        XCTAssertEqual(preview.title, "中文财经标题 - 新浪财经")
        XCTAssertEqual(preview.siteName, "新浪财经")
    }

    func testCancellationOnlyStopsLastPreviewWaiter() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        config.timeoutIntervalForResource = 3
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))
        let url = try XCTUnwrap(URL(string: "https://slow.example.test/article"))
        let first = Task { try await service.preview(for: url) }
        for _ in 0..<200 where LinkFixtureProtocol.count(for: url) == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(LinkFixtureProtocol.count(for: url), 1)
        let second = Task { try await service.preview(for: url) }
        try await Task.sleep(for: .milliseconds(25))
        first.cancel()
        do { _ = try await first.value; XCTFail("cancelled waiter succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(LinkFixtureProtocol.stopped.withLock { $0.contains(url) })
        second.cancel()
        do { _ = try await second.value; XCTFail("cancelled waiter succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        for _ in 0..<200 where !LinkFixtureProtocol.stopped.withLock({ $0.contains(url) }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(LinkFixtureProtocol.stopped.withLock { $0.contains(url) })
        XCTAssertEqual(LinkFixtureProtocol.count(for: url), 1)
        XCTAssertNil(service.cachedPreview(for: url))
    }

    func testHeadEarlyStopAndFaviconCaching() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url1 = URL(string: "https://fast.example.test/post-1")!
        let url2 = URL(string: "https://fast.example.test/post-2")!
        let preview1 = try await service.preview(for: url1)
        XCTAssertEqual(preview1.title, "Fast Article One")
        XCTAssertEqual(preview1.siteName, "FastSite")
        XCTAssertNotNil(preview1.favicon)
        XCTAssertEqual(service.cachedPreview(for: url1), preview1)

        // Second article on the same origin reuses cached origin favicon without re-fetching /favicon.ico.
        let preview2 = try await service.preview(for: url2)
        XCTAssertEqual(preview2.title, "Fast Article Two")
        XCTAssertEqual(preview2.favicon, preview1.favicon)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://fast.example.test/favicon.ico")!), 1)
    }

    func testFaviconOnlyLookupCachesRootIconPerOriginWithoutFetchingPage() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let first = URL(string: "https://fast.example.test/post-1")!
        let second = URL(string: "https://fast.example.test/post-2")!
        let icon = await service.favicon(for: first)
        XCTAssertNotNil(icon)
        XCTAssertEqual(service.cachedFavicon(for: first), icon)
        XCTAssertEqual(service.cachedFavicon(for: second), icon)

        let cached = await service.favicon(for: second)
        XCTAssertEqual(cached, icon)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://fast.example.test/favicon.ico")!), 1)
        XCTAssertEqual(LinkFixtureProtocol.count(for: first), 0)
        XCTAssertEqual(LinkFixtureProtocol.count(for: second), 0)

        let unsupported = await service.favicon(for: URL(string: "ftp://fast.example.test/icon")!)
        XCTAssertNil(unsupported)
    }

    func testFaviconOnlyLookupFallsBackToDeclaredIconAndRemembersMisses() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://declared.example.test/article")!
        let icon = await service.favicon(for: url)
        XCTAssertNotNil(icon)
        XCTAssertEqual(service.cachedFavicon(for: url), icon)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://declared.example.test/favicon.ico")!), 1)
        XCTAssertEqual(LinkFixtureProtocol.count(for: url), 1)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://declared.example.test/assets/site.png")!), 1)

        let other = URL(string: "https://declared.example.test/other")!
        let cached = await service.favicon(for: other)
        XCTAssertEqual(cached, icon)
        XCTAssertEqual(LinkFixtureProtocol.count(for: other), 0)

        let missing = URL(string: "https://nologo.example.test/page")!
        let missingIcon = await service.favicon(for: missing)
        XCTAssertNil(missingIcon)
        let rootURL = URL(string: "https://nologo.example.test/favicon.ico")!
        XCTAssertEqual(LinkFixtureProtocol.count(for: rootURL), 1)
        let retry = await service.favicon(for: missing)
        XCTAssertNil(retry)
        XCTAssertEqual(LinkFixtureProtocol.count(for: rootURL), 1)
    }

    func testFaviconOnlyLookupDoesNotWaitForHangingRootIcon() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://hang-root.example.test/article")!
        let started = ContinuousClock.now
        let icon = await service.favicon(for: url)
        let elapsed = started.duration(to: .now)
        XCTAssertNotNil(icon)
        // The root probe hangs until its own timeout; declared icons must not wait for it.
        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertEqual(LinkFixtureProtocol.count(for: url), 1)
    }

    func testPrefetchWarmsOriginIconsOncePerOrigin() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let first = URL(string: "https://fast.example.test/post-1")!
        let second = URL(string: "https://fast.example.test/post-2")!
        let declared = URL(string: "https://declared.example.test/article")!
        service.prefetchFavicons(for: [first, second, declared])
        for _ in 0..<400 where service.cachedFavicon(for: first) == nil || service.cachedFavicon(for: declared) == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let warmed = service.cachedFavicon(for: first)
        XCTAssertNotNil(warmed)
        XCTAssertEqual(service.cachedFavicon(for: second), warmed)
        XCTAssertNotNil(service.cachedFavicon(for: declared))
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://fast.example.test/favicon.ico")!), 1)
    }

    func testFaviconOnlyLookupUsesParentDeclaredIconWhenSubdomainHasNone() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://share.parent-fixture.test/invite?from=1")!
        let icon = await service.favicon(for: url)
        XCTAssertNotNil(icon)
        XCTAssertEqual(service.cachedFavicon(for: url), icon)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://parent-fixture.test/")!), 1)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://parent-fixture.test/apple-touch-icon.png")!), 1)
    }

    func testLocalIconProviderAnswersBeforeAnyNetworkRequest() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://local-icon.example.test/page")!
        let icon = Data([9, 8, 7])
        service.setLocalIconProvider { requested in requested == url ? icon : nil }
        defer { service.setLocalIconProvider(nil) }

        let resolved = await service.favicon(for: url)
        XCTAssertEqual(resolved, icon)
        XCTAssertEqual(service.cachedFavicon(for: url), icon)
        XCTAssertEqual(LinkFixtureProtocol.count(host: "local-icon.example.test"), 0)
    }

    func testLocalIconProviderMissFallsBackToNetwork() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://fast.example.test/post-1")!
        let asked = OSAllocatedUnfairLock(initialState: 0)
        service.setLocalIconProvider { _ in
            asked.withLock { $0 += 1 }
            return nil
        }
        defer { service.setLocalIconProvider(nil) }

        let icon = await service.favicon(for: url)
        XCTAssertNotNil(icon)
        XCTAssertEqual(asked.withLock { $0 }, 1)
        XCTAssertGreaterThanOrEqual(LinkFixtureProtocol.count(host: "fast.example.test"), 1)
    }

    func testSeededMetadataSurvivesEmptyWAFPageAndResolvesParentFavicon() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://m.kr-fixture.test/p/4024942758268804")!
        service.seed(fromTool: "web_search", output: [
            "results": [
                [
                    "url": .string(url.absoluteString),
                    "title": .string("刚刚，谷歌Gemini 4 Argon上线-36氪"),
                    "publishedAt": .string("2026-11-19")
                ]
            ]
        ])

        // Synchronous snapshot is available immediately before any network call.
        let immediate = service.cachedPreview(for: url)
        XCTAssertEqual(immediate?.title, "刚刚，谷歌Gemini 4 Argon上线-36氪")
        XCTAssertEqual(immediate?.siteName, "36氪")
        XCTAssertEqual(immediate?.publishedAt, "2026-11-19")

        // Network call hits empty HTML + HTML-masked m.kr-fixture.test/favicon.ico,
        // preserves seeded title/date, and falls back to www.kr-fixture.test/favicon.ico.
        let enriched = try await service.preview(for: url)
        XCTAssertEqual(enriched.title, "刚刚，谷歌Gemini 4 Argon上线-36氪")
        XCTAssertEqual(enriched.siteName, "36氪")
        XCTAssertEqual(enriched.publishedAt, "2026-11-19")
        XCTAssertNotNil(enriched.favicon)
        XCTAssertEqual(LinkFixtureProtocol.count(for: URL(string: "https://www.kr-fixture.test/favicon.ico")!), 1)
    }

    func testSeedChatLinkPreviewsFromStoredExecutions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LocalStore(inMemoryWithRoot: root)
        let executions = ExecutionStore(store)
        let now = Date()
        let url = URL(string: "https://m.36kr.com/p/999999")!
        try executions.upsert(ExecutionRecord(
            requestID: "req-1",
            tool: "web_search",
            argumentsDigest: "d1",
            origin: "agent:conv-1",
            taskID: "t1",
            status: .completed,
            result: ExecutionResult(requestID: "req-1", status: .completed, output: [
                "results": [[
                    "url": .string(url.absoluteString),
                    "title": .string("历史对话里的新闻标题 - 36氪"),
                    "publishedAt": .string("2026-11-18")
                ]]
            ]),
            createdAt: now,
            updatedAt: now
        ))
        let service = ChatLinkService(configuration: .ephemeral)
        ToolService.seedChatLinkPreviews(conversationIDs: ["conv-1"], in: store, into: service)
        let cached = service.cachedPreview(for: url)
        XCTAssertEqual(cached?.title, "历史对话里的新闻标题 - 36氪")
        XCTAssertEqual(cached?.siteName, "36氪")
        XCTAssertEqual(cached?.publishedAt, "2026-11-18")
    }

    func testCoverImagePrefersOpenGraphAndResolvesRelativeURLs() {
        let base = URL(string: "https://news.example.com/article/1")!
        let html = """
        <meta property="twitter:image" content="https://cdn.example.com/twitter.jpg">
        <meta property="og:image" content="/covers/og.png">
        """
        let page = ChatLinkService.parseHTML(html, base: base, fallbackURL: base)
        XCTAssertEqual(page.preview.image, URL(string: "https://news.example.com/covers/og.png"))

        // Protocol-relative covers inherit the page scheme.
        let protocolRelative = ChatLinkService.parseHTML(
            #"<meta property="og:image" content="//cdn.example.com/a.jpg">"#,
            base: base, fallbackURL: base)
        XCTAssertEqual(protocolRelative.preview.image, URL(string: "https://cdn.example.com/a.jpg"))

        // Twitter cards still apply when Open Graph is absent.
        let twitterOnly = ChatLinkService.parseHTML(html, base: base, fallbackURL: base)
        XCTAssertNotNil(twitterOnly.preview.image)
    }

    func testCoverImageRejectsIconsTrackersAndDataURLs() {
        let base = URL(string: "https://news.example.com/article/1")!
        for raw in ["data:image/png;base64,AAAA", "/logo.svg", "/favicon.ico",
                    "https://www.google-analytics.com/collect.gif", "   "] {
            let html = "<meta property=\"og:image\" content=\"\(raw)\">"
            XCTAssertNil(ChatLinkService.parseHTML(html, base: base, fallbackURL: base).preview.image, raw)
        }
    }

    func testCoverImageFromItempropAndJSONLD() {
        let base = URL(string: "https://news.example.com/article/1")!
        let itempropHTML = #"<meta itemprop="image" content="https://cdn.example.com/itemprop.jpg">"#
        XCTAssertEqual(ChatLinkService.parseHTML(itempropHTML, base: base, fallbackURL: base).preview.image,
                       URL(string: "https://cdn.example.com/itemprop.jpg"))

        let html = """
        <meta property="og:title" content="Figma">
        <meta name="description" content="Created with Figma">
        <script type="application/ld+json">
        {"headline":"JSON-LD Cover","description":"LD desc","image":{"url":"https://cdn.example.com/ld.jpg"}}
        </script>
        """
        let page = ChatLinkService.parseHTML(html, base: base, fallbackURL: base)
        XCTAssertEqual(page.preview.title, "Figma")
        XCTAssertEqual(page.preview.description, "Created with Figma")
        XCTAssertEqual(page.preview.image, URL(string: "https://cdn.example.com/ld.jpg"))

        // Description duplicating title or being a raw URL is suppressed.
        let dupHTML = #"<title>Figma</title><meta name="description" content="Figma">"#
        XCTAssertNil(ChatLinkService.parseHTML(dupHTML, base: base, fallbackURL: base).preview.description)
    }

    func testSeedKeepsRicherHTMLCoverImage() {
        let service = ChatLinkService(configuration: .ephemeral)
        let url = URL(string: "https://news.example.com/article/1")!
        service.seed(url: url, title: "Seeded Title")
        XCTAssertNil(service.cachedPreview(for: url)?.image)
        XCTAssertEqual(service.cachedPreview(for: url)?.title, "Seeded Title")
    }

    func testXStatusTargetAndSyndicationParsing() throws {
        let tweetURL = URL(string: "https://x.com/poteto/status/2130046873268334977?s=46")!
        let target = try XCTUnwrap(WebXClient.target(for: tweetURL))
        XCTAssertEqual(target.handle, "poteto")
        XCTAssertEqual(target.id, "2130046873268334977")
        XCTAssertFalse(target.isArticlePath)

        let articleURL = URL(string: "https://x.com/poteto/article/2130046873268334977")!
        XCTAssertEqual(WebXClient.target(for: articleURL)?.isArticlePath, true)
        XCTAssertNil(WebXClient.target(for: URL(string: "https://x.com/search?q=swift")!))

        let json = """
        {
          "id_str": "2130046873268334977",
          "created_at": "2026-12-07T21:08:43.000Z",
          "text": "here's the last thing i'll say about &quot;software factory&quot;\\nline two https://t.co/abc123",
          "entities": {
            "urls": [{"url": "https://t.co/abc123", "display_url": "pic.x.com/xyz"}]
          },
          "user": {
            "name": "lauren",
            "screen_name": "poteto",
            "is_blue_verified": true,
            "profile_image_url_https": "https://pbs.twimg.com/profile_images/1/avatar_normal.jpg",
            "highlighted_label": {
              "badge": {"url": "https://pbs.twimg.com/profile_images/2/badge_bigger.jpg"}
            }
          }
        }
        """
        let preview = try XCTUnwrap(ChatLinkService.parseXSyndicationJSON(Data(json.utf8), fallbackHandle: "poteto", isArticlePath: false))
        let post = try XCTUnwrap(preview.post)
        XCTAssertEqual(post.platform, .x)
        XCTAssertEqual(post.authorName, "lauren")
        XCTAssertEqual(post.authorHandle, "@poteto")
        XCTAssertEqual(post.authorAvatar?.absoluteString, "https://pbs.twimg.com/profile_images/1/avatar_200x200.jpg")
        XCTAssertEqual(post.badgeURL?.absoluteString, "https://pbs.twimg.com/profile_images/2/badge_bigger.jpg")
        XCTAssertTrue(post.isVerified)
        XCTAssertTrue(post.prefersOverCoverImage)
        XCTAssertEqual(post.text, "here's the last thing i'll say about \"software factory\"\nline two")

        // X Articles must keep preferring their OG cover banner rather than forcing the post stage.
        let articleJSON = """
        {
          "text": "fallback",
          "user": {"name": "lauren", "screen_name": "poteto"},
          "article": {
            "title": "Deep Dive Article",
            "preview_text": "Article opening summary",
            "cover_media": {"media_info": {"original_img_url": "https://pbs.twimg.com/media/banner.jpg"}}
          }
        }
        """
        let articlePreview = try XCTUnwrap(ChatLinkService.parseXSyndicationJSON(Data(articleJSON.utf8), fallbackHandle: "poteto", isArticlePath: false))
        XCTAssertEqual(articlePreview.title, "Deep Dive Article")
        XCTAssertEqual(articlePreview.image?.absoluteString, "https://pbs.twimg.com/media/banner.jpg")
        XCTAssertEqual(articlePreview.post?.prefersOverCoverImage, false)
    }

    func testXHTMLFallbackSynthesizesPostPreview() throws {
        let url = URL(string: "https://x.com/poteto/status/2130046873268334977")!
        let html = """
        <meta property="og:title" content="X 上的 lauren (@poteto)">
        <meta property="og:description" content="here&#x27;s the last thing i&#x27;ll say about software factory">
        <meta property="og:image" content="https://pbs.twimg.com/card_img/1/yt.jpg">
        """
        let parsed = ChatLinkService.parseHTML(html, base: url, fallbackURL: url)
        let post = try XCTUnwrap(parsed.preview.post)
        XCTAssertEqual(post.platform, .x)
        XCTAssertEqual(post.authorName, "lauren")
        XCTAssertEqual(post.authorHandle, "@poteto")
        XCTAssertTrue(post.prefersOverCoverImage)
        XCTAssertEqual(post.text, "here's the last thing i'll say about software factory")
    }

    func testWeiboStatusIDAndJSONParsing() throws {
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/1642909335/O1a2b3c4d")!), "O1a2b3c4d")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://m.weibo.cn/detail/5123456789012345")!), "5123456789012345")
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/ttarticle/p/show?id=230940123")!))
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/u/1642909335")!))

        let json = """
        {
          "ok": 1,
          "data": {
            "text": "第一行内容<br />第二行 <a href=\\"https://weibo.cn\\">#话题#</a>",
            "user": {
              "screen_name": "科技博主",
              "avatar_hd": "https://tvax1.sinaimg.cn/crop.jpg",
              "verified": true
            }
          }
        }
        """
        let preview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(json.utf8)))
        let post = try XCTUnwrap(preview.post)
        XCTAssertEqual(post.platform, .weibo)
        XCTAssertEqual(post.authorName, "科技博主")
        XCTAssertEqual(post.authorAvatar?.absoluteString, "https://tvax1.sinaimg.cn/crop.jpg")
        XCTAssertTrue(post.isVerified)
        XCTAssertTrue(post.prefersOverCoverImage)
        XCTAssertEqual(post.text, "第一行内容\n第二行 #话题#")
    }

    func testWeiboAvatarFallbackProtocolRelativeAndAsyncPreview() async throws {
        // Empty avatar_hd must fall back to profile_image_url, and protocol-relative URLs resolve to https.
        let fallbackJSON = """
        {
          "ok": 1,
          "data": {
            "text": "测试空 avatar_hd 回退到 profile_image_url",
            "user": {
              "screen_name": "测试账号",
              "avatar_hd": "   ",
              "profile_image_url": "//tvax1.sinaimg.cn/crop.0.0.180.180/demo.jpg",
              "verified": false
            }
          }
        }
        """
        let fallbackPreview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(fallbackJSON.utf8)))
        XCTAssertEqual(fallbackPreview.post?.authorAvatar?.absoluteString, "https://tvax1.sinaimg.cn/crop.0.0.180.180/demo.jpg")
        XCTAssertEqual(fallbackPreview.post?.authorName, "测试账号")

        // Missing or invalid avatars stay nil while keeping the rest of the post preview intact.
        let missingAvatarJSON = """
        {
          "ok": 1,
          "data": {
            "text": "无头像微博正文",
            "user": {
              "screen_name": "无头像账号",
              "avatar_hd": "",
              "profile_image_url": "data:image/png;base64,AAAA",
              "verified": true
            }
          }
        }
        """
        let missingPreview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(missingAvatarJSON.utf8)))
        XCTAssertNil(missingPreview.post?.authorAvatar)
        XCTAssertEqual(missingPreview.post?.authorName, "无头像账号")
        XCTAssertEqual(missingPreview.post?.isVerified, true)
        XCTAssertEqual(missingPreview.post?.text, "无头像微博正文")

        // End-to-end async preview for a Weibo status URL preserves the resolved avatar even when HTML is Sina Visitor System.
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))
        let statusURL = URL(string: "https://weibo.com/1795353191/RuoaPxxgq")!
        let preview = try await service.preview(for: statusURL)
        XCTAssertEqual(preview.title, "微博上的 渺渺kan世界")
        XCTAssertEqual(preview.post?.platform, .weibo)
        XCTAssertEqual(preview.post?.authorName, "渺渺kan世界")
        XCTAssertEqual(preview.post?.isVerified, true)
        XCTAssertEqual(preview.post?.authorAvatar?.absoluteString, "https://wx1.sinaimg.cn/orj480/6b02ea67ly8h30x5euur4j20u00u0gor.jpg")
        XCTAssertEqual(preview.post?.text, "爱媛果冻橙持续发货中")
    }

    func testWeiboStatusIDSupportsCommonURLShapes() {
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/1642909335/O1a2b3c4d")!), "O1a2b3c4d")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://www.weibo.com/1642909335/O1a2b3c4d?refer_flag=1001030103_")!), "O1a2b3c4d")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/detail/5123456789012345")!), "5123456789012345")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/status/5123456789012345")!), "5123456789012345")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://www.weibo.com/detail/RuoaPxxgq")!), "RuoaPxxgq")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://m.weibo.cn/status/5123456789012345")!), "5123456789012345")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://m.weibo.cn/detail/5123456789012345")!), "5123456789012345")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://m.weibo.cn/1642909335/O1a2b3c4d")!), "O1a2b3c4d")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.cn/1642909335/O1a2b3c4d")!), "O1a2b3c4d")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://m.weibo.com/detail/RuoaPxxgq")!), "RuoaPxxgq")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.cn/comment/RuoaPxxgq")!), "RuoaPxxgq")
        XCTAssertEqual(ChatLinkService.weiboStatusID(for: URL(string: "https://m.weibo.cn/statuses/show?id=RuoaPxxgq")!), "RuoaPxxgq")

        // Non-status Weibo pages remain excluded.
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/ttarticle/p/show?id=230940123")!))
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/u/1642909335")!))
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/tv/show/1034:512345")!))
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/p/100101")!))
        XCTAssertNil(ChatLinkService.weiboStatusID(for: URL(string: "https://weibo.com/n/someone")!))
    }

    func testSinaVisitorInterstitialFilteredAndNotMarkedCompletedWhenSocialFails() async throws {
        // Direct HTML parsing must suppress Sina Visitor System and passport visitor pages.
        let weiboURL = URL(string: "https://weibo.com/1795353191/BlockedPost1")!
        let visitorRedirect = URL(string: "https://passport.weibo.com/visitor/visitor?entry=miniblog&url=https%3A%2F%2Fweibo.com%2F1795353191%2FBlockedPost1")!
        let visitorHTML = "<html><head><title>Sina Visitor System</title></head><body></body></html>"
        let parsedSameHost = ChatLinkService.parseHTML(visitorHTML, base: weiboURL, fallbackURL: weiboURL)
        XCTAssertNil(parsedSameHost.preview.title)
        XCTAssertNil(parsedSameHost.preview.siteName)

        let parsedRedirect = ChatLinkService.parseHTML(visitorHTML, base: visitorRedirect, fallbackURL: weiboURL)
        XCTAssertNil(parsedRedirect.preview.title)
        XCTAssertNil(parsedRedirect.preview.siteName)
        XCTAssertTrue(parsedRedirect.iconURLs.isEmpty)

        // When Weibo HTML is Sina Visitor System and all structured endpoints fail,
        // compact fallback must NOT show "Sina Visitor System" and must remain retryable.
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))
        let failingURL = URL(string: "https://weibo.com/1795353191/UnavailablePost")!
        let preview = try await service.preview(for: failingURL)
        XCTAssertNil(preview.title)
        XCTAssertNil(preview.post)
        XCTAssertNotNil(preview.favicon)
        XCTAssertFalse(service.hasCompletedLookup(for: failingURL))
    }

    func testURLPrefixedPostTextPreservedAndPureURLDiscarded() throws {
        // Weibo post starting with a URL followed by prose must keep its text.
        let weiboJSON = """
        {
          "ok": 1,
          "data": {
            "text": "https://github.com/org/repo 终于开源了，体验很丝滑",
            "user": {"screen_name": "开源观察"}
          }
        }
        """
        let weiboPreview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(weiboJSON.utf8)))
        XCTAssertEqual(weiboPreview.post?.text, "https://github.com/org/repo 终于开源了，体验很丝滑")

        // X post starting with a URL followed by a newline and commentary must keep its text.
        let xJSON = """
        {
          "id_str": "2130046873268334999",
          "text": "https://example.com/tool\\n实测非常好用的本地助手",
          "user": {"name": "dev", "screen_name": "devhandle"}
        }
        """
        let xPreview = try XCTUnwrap(ChatLinkService.parseXSyndicationJSON(Data(xJSON.utf8), fallbackHandle: "devhandle", isArticlePath: false))
        XCTAssertEqual(xPreview.post?.text, "https://example.com/tool\n实测非常好用的本地助手")

        // Pure URL-only post text must still be discarded so it degrades to compact/cover cleanly.
        let pureURLJSON = """
        {
          "ok": 1,
          "data": {
            "text": "https://example.com/only-link",
            "user": {"screen_name": "纯链接用户"}
          }
        }
        """
        let pureURLPreview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(pureURLJSON.utf8)))
        XCTAssertNil(pureURLPreview.post)

        // HTML fallback with URL-prefixed description keeps post preview.
        let xURL = URL(string: "https://x.com/devhandle/status/2130046873268334999")!
        let html = """
        <meta property="og:title" content="dev (@devhandle) on X">
        <meta property="og:description" content="https://example.com/tool 实测非常好用">
        """
        let parsed = ChatLinkService.parseHTML(html, base: xURL, fallbackURL: xURL)
        XCTAssertEqual(parsed.preview.post?.text, "https://example.com/tool 实测非常好用")
    }

    func testWeiboRepostRetweetedStatusAndTextRawParsing() throws {
        // Repost with generic "转发微博" text falls back to retweeted_status content.
        let repostJSON = """
        {
          "ok": 1,
          "data": {
            "text": "转发微博",
            "user": {"screen_name": "转发者", "verified": false},
            "retweeted_status": {
              "text": "原帖发布了重要更新<br />欢迎大家体验",
              "user": {"screen_name": "原帖作者"}
            }
          }
        }
        """
        let repostPreview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(repostJSON.utf8)))
        let repost = try XCTUnwrap(repostPreview.post)
        XCTAssertEqual(repost.platform, .weibo)
        XCTAssertEqual(repost.authorName, "转发者")
        XCTAssertTrue(repost.text.contains("原帖作者"))
        XCTAssertTrue(repost.text.contains("原帖发布了重要更新\n欢迎大家体验"))

        // Empty text with retweeted_status also recovers original post content.
        let emptyRepostJSON = """
        {
          "ok": 1,
          "data": {
            "text": "",
            "user": {"screen_name": "静默转发"},
            "retweeted_status": {
              "text_raw": "这是原帖的纯文本正文内容",
              "user": {"screen_name": "内容创作者"}
            }
          }
        }
        """
        let emptyRepost = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(emptyRepostJSON.utf8)))
        XCTAssertEqual(emptyRepost.post?.text, "转发 @内容创作者：这是原帖的纯文本正文内容")

        // Top-level text_raw works even when text is absent.
        let textRawJSON = """
        {
          "ok": 1,
          "text_raw": "通过 text_raw 字段提供的微博正文",
          "user": {"screen_name": "网页接口用户"}
        }
        """
        let rawPreview = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(textRawJSON.utf8)))
        XCTAssertEqual(rawPreview.post?.text, "通过 text_raw 字段提供的微博正文")

        // Negative ok (-100 login required) must be rejected as nil.
        let loginRequiredJSON = #"{"ok":-100,"url":"https://weibo.com/login.php"}"#
        XCTAssertNil(ChatLinkService.parseWeiboStatusJSON(Data(loginRequiredJSON.utf8)))

        // Repost with user's own commentary appends retweeted context cleanly.
        let commentedRepostJSON = """
        {
          "ok": 1,
          "data": {
            "text": "这个思路非常清晰",
            "user": {"screen_name": "点评博主"},
            "retweeted_status": {
              "text": "原帖总结了三条架构经验",
              "user": {"screen_name": "原帖博主"}
            }
          }
        }
        """
        let commentedRepost = try XCTUnwrap(ChatLinkService.parseWeiboStatusJSON(Data(commentedRepostJSON.utf8)))
        XCTAssertEqual(commentedRepost.post?.text, "这个思路非常清晰\n转发 @原帖博主：原帖总结了三条架构经验")

        // Mobile Weibo SSR HTML with $render_data fallback recovers post preview when API is unavailable.
        let mobileDetailURL = URL(string: "https://m.weibo.cn/detail/5123456789012345")!
        let renderDataHTML = """
        <html><head><title>微博正文</title></head><body><script>
        var $render_data = [{"status":{"text":"来自页面 render_data 的微博正文","user":{"screen_name":"SSR作者","verified":true}}}][0] || {};
        </script></body></html>
        """
        let renderParsed = ChatLinkService.parseHTML(renderDataHTML, base: mobileDetailURL, fallbackURL: mobileDetailURL)
        XCTAssertNil(renderParsed.preview.title)
        XCTAssertEqual(renderParsed.preview.post?.platform, .weibo)
        XCTAssertEqual(renderParsed.preview.post?.authorName, "SSR作者")
        XCTAssertEqual(renderParsed.preview.post?.text, "来自页面 render_data 的微博正文")
    }

    func testWeiboShowFailureFallsBackToAjaxAndExtend() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        // Primary m.weibo.cn/statuses/show returns Sina Visitor HTML; ajax fallback succeeds.
        let ajaxURL = URL(string: "https://weibo.com/detail/AjaxFallbackID")!
        let ajaxPreview = try await service.preview(for: ajaxURL)
        XCTAssertEqual(ajaxPreview.title, "微博上的 备选接口作者")
        XCTAssertEqual(ajaxPreview.post?.platform, .weibo)
        XCTAssertEqual(ajaxPreview.post?.text, "通过 ajax 备选接口恢复的微博正文")

        // Primary and ajax both fail; m.weibo.cn/statuses/extend fallback recovers longTextContent.
        let extendURL = URL(string: "https://m.weibo.cn/1795353191/ExtendFallbackID")!
        let extendPreview = try await service.preview(for: extendURL)
        XCTAssertEqual(extendPreview.post?.platform, .weibo)
        XCTAssertEqual(extendPreview.post?.text, "通过 extend 接口恢复的长微博正文")

        // Celebrity accounts embed large star_page blobs (> 256 KB) in m.weibo.cn/statuses/show.
        // The JSON budget must accept them so author name and avatar are preserved instead of
        // degrading to statuses/extend ("微博用户" without avatar).
        let starPageURL = URL(string: "https://weibo.com/2639597515/StarPageLargeID")!
        let starPagePreview = try await service.preview(for: starPageURL)
        XCTAssertEqual(starPagePreview.title, "微博上的 西城男孩WestLife")
        XCTAssertEqual(starPagePreview.post?.platform, .weibo)
        XCTAssertEqual(starPagePreview.post?.authorName, "西城男孩WestLife")
        XCTAssertEqual(starPagePreview.post?.authorAvatar?.absoluteString,
                       "https://wx1.sinaimg.cn/orj480/9d550fcbly8gxemb4cyuzj20go0go42d.jpg")
        XCTAssertEqual(starPagePreview.post?.isVerified, true)
        XCTAssertEqual(starPagePreview.post?.text, "后台忙得停不下来！\nIt's all go go go backstage")
    }

    func testXSyndicationFailureFallsBackToFxTwitter() async throws {
        // Tombstone or empty syndication response must not fabricate a fake preview.
        let tombstone = #"{"__typename":"TweetTombstone"}"#
        XCTAssertNil(ChatLinkService.parseXSyndicationJSON(Data(tombstone.utf8), fallbackHandle: "poteto", isArticlePath: false))
        XCTAssertNil(ChatLinkService.parseXSyndicationJSON(Data("{}".utf8), fallbackHandle: "poteto", isArticlePath: false))

        // End-to-end: x.com returns login title, syndication returns 404, FxTwitter succeeds.
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))
        let url = URL(string: "https://x.com/fallbackuser/status/999000111222333444")!
        let preview = try await service.preview(for: url)
        XCTAssertEqual(preview.title, "X 上的 Fallback Author (@fallbackuser)")
        XCTAssertEqual(preview.post?.platform, .x)
        XCTAssertEqual(preview.post?.authorName, "Fallback Author")
        XCTAssertEqual(preview.post?.authorHandle, "@fallbackuser")
        XCTAssertEqual(preview.post?.isVerified, true)
        XCTAssertEqual(preview.post?.authorAvatar?.absoluteString, "https://pbs.twimg.com/profile_images/9/fallback_200x200.jpg")
        XCTAssertEqual(preview.post?.text, "Recovered from FxTwitter when Syndication is unavailable.")

        // FxTwitter v2 status schema and quote-only fallback also produce a PostPreview.
        let fxV2QuoteJSON = """
        {
          "status": {
            "id": "999000111222333445",
            "text": "https://t.co/onlyquote",
            "author": {"name": "Quoter", "screen_name": "quoter_dev", "verification": {"verified": false}},
            "quote": {
              "text": "Quoted thread with concrete benchmarks.",
              "author": {"screen_name": "orig_author"}
            }
          }
        }
        """
        let fxQuotePreview = try XCTUnwrap(ChatLinkService.parseXFxTwitterJSON(Data(fxV2QuoteJSON.utf8), fallbackHandle: "quoter_dev", isArticlePath: false))
        XCTAssertEqual(fxQuotePreview.post?.authorName, "Quoter")
        XCTAssertEqual(fxQuotePreview.post?.text, "引用 @orig_author：Quoted thread with concrete benchmarks.")
    }

    func testXiaohongshuPhotoNoteKeepsCoverAndGenericLogoFallsBackToPost() throws {
        let photoURL = URL(string: "https://www.xiaohongshu.com/explore/67890abcdef")!
        let photoHTML = """
        <meta property="og:title" content="京都秋日漫步指南 - 小红书">
        <meta property="og:description" content="整理了三天两夜不绕路的京都赏枫路线，适合第一次去的朋友收藏。">
        <meta property="og:image" content="https://sns-webpic-qc.xhscdn.com/2026/note-cover.jpg">
        <script type="application/ld+json">
        {"author":{"name":"林间漫游","image":"https://sns-avatar-qc.xhscdn.com/avatar.jpg"}}
        </script>
        """
        let photoParsed = ChatLinkService.parseHTML(photoHTML, base: photoURL, fallbackURL: photoURL)
        XCTAssertEqual(photoParsed.preview.image?.absoluteString, "https://sns-webpic-qc.xhscdn.com/2026/note-cover.jpg")
        XCTAssertEqual(photoParsed.preview.post?.platform, .xiaohongshu)
        XCTAssertEqual(photoParsed.preview.post?.authorName, "林间漫游")
        XCTAssertEqual(photoParsed.preview.post?.prefersOverCoverImage, false)

        let genericLogoHTML = """
        <meta property="og:title" content="纯文字随想 - 小红书">
        <meta property="og:description" content="今天记录一下最近重构本地 Agent 工具链的三条经验总结。">
        <meta property="og:image" content="https://fe-static.xhscdn.com/formula-static/xhs/logo.png">
        """
        let textParsed = ChatLinkService.parseHTML(genericLogoHTML, base: photoURL, fallbackURL: photoURL)
        XCTAssertNil(textParsed.preview.image)
        XCTAssertEqual(textParsed.preview.post?.platform, .xiaohongshu)
        XCTAssertEqual(textParsed.preview.post?.text, "今天记录一下最近重构本地 Agent 工具链的三条经验总结。")

        // xhslink.cn short links must also be recognized as Xiaohongshu for placeholder rejection and post previews.
        let cnShortURL = URL(string: "https://xhslink.cn/o/testShort123")!
        let cnParsed = ChatLinkService.parseHTML(genericLogoHTML, base: cnShortURL, fallbackURL: cnShortURL)
        XCTAssertNil(cnParsed.preview.image)
        XCTAssertEqual(cnParsed.preview.post?.platform, .xiaohongshu)
    }

    func testAsyncXPreviewMergesHTMLTitleAndSyndicationPost() async throws {
        LinkFixtureProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkFixtureProtocol.self]
        let service = ChatLinkService(configuration: config, policy: PublicFetchFixture.allowing(shapeAllows: { _ in true }))

        let url = URL(string: "https://x.com/poteto/status/2130046873268334977")!
        let preview = try await service.preview(for: url)
        XCTAssertEqual(preview.title, "X 上的 lauren (@poteto)")
        XCTAssertEqual(preview.post?.platform, .x)
        XCTAssertEqual(preview.post?.authorName, "lauren")
        XCTAssertEqual(preview.post?.authorHandle, "@poteto")
        XCTAssertEqual(preview.post?.isVerified, true)
        XCTAssertEqual(preview.post?.prefersOverCoverImage, true)
        XCTAssertEqual(preview.post?.text, "here's the last thing i'll say about software factory")
    }

    func testMalformedUnclosedScriptsAndMetaTagsParseInLinearTime() {
        let scripts = String(repeating: "<script>var x = 1;", count: 2_000)
        let metas = String(repeating: "<meta name=\"k\" content=\"v", count: 500)
        let html = "<html><head><title>Safe Linear Title</title><meta property=\"og:title\" content=\"OG Linear Title\">"
            + scripts + metas + "</head><body><p>Body</p></body></html>"
        let url = URL(string: "https://example.com/malformed")!

        let start = ContinuousClock.now
        let parsed = ChatLinkService.parseHTML(html, base: url, fallbackURL: url)
        let elapsed = start.duration(to: .now)

        XCTAssertLessThan(elapsed, .milliseconds(200))
        XCTAssertEqual(parsed.preview.title, "OG Linear Title")
    }
}

private final class LinkFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let stopped = OSAllocatedUnfairLock(initialState: Set<URL>())
    private static let counts = OSAllocatedUnfairLock(initialState: [URL: Int]())
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jhV8AAAAASUVORK5CYII=")!

    static func reset() { counts.withLock { $0.removeAll() } }
    static func count(for url: URL) -> Int { counts.withLock { $0[url, default: 0] } }
    /// Requests issued for one host, so parallel tests can prove their own origin issued none.
    static func count(host: String) -> Int {
        counts.withLock { $0.reduce(0) { $0 + ($1.key.host?.lowercased() == host ? $1.value : 0) } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.counts.withLock { $0[url, default: 0] += 1 }
        let host = url.host?.lowercased() ?? ""
        let path = url.path

        if host == "slow.example.test" { return }
        if host == "fast.example.test" {
            if path == "/favicon.ico" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
                return
            }
            let title = path == "/post-1" ? "Fast Article One" : "Fast Article Two"
            let head = Data("<html><head><meta property=\"og:site_name\" content=\"FastSite\"><title>\(title)</title></head>".utf8)
            let hugeBody = Data(repeating: 0x41, count: 200_000)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: head)
            client?.urlProtocol(self, didLoad: hugeBody)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if host == "declared.example.test" {
            if path == "/favicon.ico" {
                respond(url: url, status: 404, mime: "text/plain", body: Data())
            } else if path == "/assets/site.png" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
            } else {
                let html = Data("""
                <html><head><link rel="icon" href="/assets/site.png"></head><body></body></html>
                """.utf8)
                respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: html)
            }
            return
        }

        if host == "hang-root.example.test" {
            // The root probe never answers, so only the declared-icon fallback can resolve an icon.
            if path == "/favicon.ico" { return }
            if path == "/assets/site.png" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
                return
            }
            let html = Data("<html><head><link rel=\"icon\" href=\"/assets/site.png\"></head><body></body></html>".utf8)
            respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: html)
            return
        }

        if host == "share.parent-fixture.test" {
            if path == "/favicon.ico" || path.hasPrefix("/apple-touch-icon") {
                respond(url: url, status: 404, mime: "text/plain", body: Data())
            } else {
                let html = Data("<html><head><title>Invite</title></head><body></body></html>".utf8)
                respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: html)
            }
            return
        }

        if host == "parent-fixture.test" {
            if path == "/apple-touch-icon.png" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
            } else if path == "/" {
                let html = Data("""
                <html><head><link rel="apple-touch-icon" href="/apple-touch-icon.png"></head><body></body></html>
                """.utf8)
                respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: html)
            } else {
                respond(url: url, status: 404, mime: "text/plain", body: Data())
            }
            return
        }

        if host == "m.kr-fixture.test" {
            // Simulates a WAF/JS stub returning HTML with empty <head> for both article and /favicon.ico.
            let stub = Data("<!DOCTYPE html><html><head><link rel=\"icon\" href=\"data:;base64,=\"></head><body></body></html>".utf8)
            respond(url: url, status: 200, mime: "text/html", body: stub)
            return
        }

        if host == "www.kr-fixture.test" && path == "/favicon.ico" {
            respond(url: url, status: 200, mime: "image/png", body: Self.png)
            return
        }

        if host == "x.com" {
            if path == "/favicon.ico" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
                return
            }
            if path.contains("999000111222333444") {
                let loginHTML = Data("<html><head><title>Log in to X</title></head><body></body></html>".utf8)
                respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: loginHTML)
                return
            }
            let html = Data("""
            <html><head>
            <meta property="og:title" content="X 上的 lauren (@poteto)">
            <meta property="og:description" content="truncated og desc">
            <meta property="og:image" content="https://pbs.twimg.com/card_img/1/yt.jpg">
            </head><body></body></html>
            """.utf8)
            respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: html)
            return
        }

        if host == "cdn.syndication.twimg.com" && path == "/tweet-result" {
            if url.query?.contains("999000111222333444") == true {
                respond(url: url, status: 404, mime: "application/json", body: Data())
                return
            }
            let json = Data("""
            {
              "text": "here's the last thing i'll say about software factory",
              "user": {
                "name": "lauren",
                "screen_name": "poteto",
                "is_blue_verified": true,
                "profile_image_url_https": "https://pbs.twimg.com/profile_images/1/avatar_normal.jpg"
              }
            }
            """.utf8)
            respond(url: url, status: 200, mime: "application/json", body: json)
            return
        }

        if host == "api.fxtwitter.com" && path.contains("999000111222333444") {
            let json = Data("""
            {
              "code": 200,
              "message": "OK",
              "tweet": {
                "id": "999000111222333444",
                "text": "Recovered from FxTwitter when Syndication is unavailable.",
                "created_at": "Tue Dec 08 12:00:00 +0000 2026",
                "author": {
                  "name": "Fallback Author",
                  "screen_name": "fallbackuser",
                  "avatar_url": "https://pbs.twimg.com/profile_images/9/fallback_200x200.jpg",
                  "verification": {"verified": true}
                }
              }
            }
            """.utf8)
            respond(url: url, status: 200, mime: "application/json", body: json)
            return
        }

        if host == "weibo.com" {
            if path == "/favicon.ico" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
                return
            }
            if path == "/ajax/statuses/show" {
                if url.query?.contains("AjaxFallbackID") == true {
                    let json = Data("""
                    {
                      "ok": 1,
                      "text_raw": "通过 ajax 备选接口恢复的微博正文",
                      "user": {
                        "screen_name": "备选接口作者",
                        "verified": true
                      }
                    }
                    """.utf8)
                    respond(url: url, status: 200, mime: "application/json", body: json)
                    return
                }
                let loginRequired = Data(#"{"ok":-100,"url":"https://weibo.com/login.php"}"#.utf8)
                respond(url: url, status: 200, mime: "application/json", body: loginRequired)
                return
            }
            let visitorHTML = Data("<html><head><title>Sina Visitor System</title></head><body></body></html>".utf8)
            respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: visitorHTML)
            return
        }

        if host == "m.weibo.cn" && path == "/statuses/show" {
            if url.query?.contains("UnavailablePost") == true {
                respond(url: url, status: 200, mime: "application/json", body: Data(#"{"ok":0}"#.utf8))
                return
            }
            if url.query?.contains("AjaxFallbackID") == true || url.query?.contains("ExtendFallbackID") == true {
                let visitorHTML = Data("<html><head><title>Sina Visitor System</title></head><body></body></html>".utf8)
                respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: visitorHTML)
                return
            }
            if url.query?.contains("StarPageLargeID") == true {
                let padding = String(repeating: "x", count: 360 * 1024)
                let json = Data("""
                {
                  "ok": 1,
                  "data": {
                    "text": "后台忙得停不下来！<br />It's all go go go backstage",
                    "user": {
                      "screen_name": "西城男孩WestLife",
                      "avatar_hd": "https://wx1.sinaimg.cn/orj480/9d550fcbly8gxemb4cyuzj20go0go42d.jpg",
                      "profile_image_url": "https://tvax1.sinaimg.cn/crop.0.0.600.600.180/9d550fcbly8gxemb4cyuzj20go0go42d.jpg",
                      "verified": true
                    },
                    "star_page": {"blob": "\(padding)"}
                  }
                }
                """.utf8)
                respond(url: url, status: 200, mime: "application/json", body: json)
                return
            }
            let json = Data("""
            {
              "ok": 1,
              "data": {
                "text": "爱媛果冻橙持续发货中",
                "user": {
                  "screen_name": "渺渺kan世界",
                  "avatar_hd": "https://wx1.sinaimg.cn/orj480/6b02ea67ly8h30x5euur4j20u00u0gor.jpg",
                  "profile_image_url": "https://tvax1.sinaimg.cn/crop.0.0.1080.1080.180/6b02ea67ly8h30x5euur4j20u00u0gor.jpg",
                  "verified": true
                }
              }
            }
            """.utf8)
            respond(url: url, status: 200, mime: "application/json", body: json)
            return
        }

        if host == "m.weibo.cn" && path == "/statuses/extend" {
            if url.query?.contains("ExtendFallbackID") == true || url.query?.contains("StarPageLargeID") == true {
                let json = Data("""
                {
                  "ok": 1,
                  "data": {
                    "ok": 1,
                    "longTextContent": "通过 extend 接口恢复的长微博正文"
                  }
                }
                """.utf8)
                respond(url: url, status: 200, mime: "application/json", body: json)
                return
            }
            respond(url: url, status: 200, mime: "application/json", body: Data(#"{"ok":0}"#.utf8))
            return
        }

        if host == "m.weibo.cn" {
            if path == "/favicon.ico" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
                return
            }
            let visitorHTML = Data("<html><head><title>Sina Visitor System</title></head><body></body></html>".utf8)
            respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: visitorHTML)
            return
        }

        respond(url: url, status: 404, mime: "text/plain", body: Data())
    }

    override func stopLoading() {
        if let url = request.url, url.host == "slow.example.test" {
            _ = Self.stopped.withLock { $0.insert(url) }
        }
    }

    private func respond(url: URL, status: Int, mime: String, body: Data) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
