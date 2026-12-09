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
        let decoded = ChatLinkService.decodeHTML(data, textEncodingName: nil)
        let preview = ChatLinkService.metadata(in: decoded)
        XCTAssertEqual(preview.title, "中文财经标题 - 新浪财经")
        XCTAssertEqual(preview.siteName, "新浪财经")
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
        let target = try XCTUnwrap(ChatLinkService.xStatusTarget(for: tweetURL))
        XCTAssertEqual(target.handle, "poteto")
        XCTAssertEqual(target.id, "2130046873268334977")
        XCTAssertFalse(target.isArticlePath)

        let articleURL = URL(string: "https://x.com/poteto/article/2130046873268334977")!
        XCTAssertEqual(ChatLinkService.xStatusTarget(for: articleURL)?.isArticlePath, true)
        XCTAssertNil(ChatLinkService.xStatusTarget(for: URL(string: "https://x.com/search?q=swift")!))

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
        XCTAssertEqual(preview.post?.platform, .weibo)
        XCTAssertEqual(preview.post?.authorName, "渺渺kan世界")
        XCTAssertEqual(preview.post?.isVerified, true)
        XCTAssertEqual(preview.post?.authorAvatar?.absoluteString, "https://wx1.sinaimg.cn/orj480/6b02ea67ly8h30x5euur4j20u00u0gor.jpg")
        XCTAssertEqual(preview.post?.text, "爱媛果冻橙持续发货中")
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
}

private final class LinkFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let counts = OSAllocatedUnfairLock(initialState: [URL: Int]())
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jhV8AAAAASUVORK5CYII=")!

    static func reset() { counts.withLock { $0.removeAll() } }
    static func count(for url: URL) -> Int { counts.withLock { $0[url, default: 0] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.counts.withLock { $0[url, default: 0] += 1 }
        let host = url.host?.lowercased() ?? ""
        let path = url.path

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

        if host == "weibo.com" {
            if path == "/favicon.ico" {
                respond(url: url, status: 200, mime: "image/png", body: Self.png)
                return
            }
            let visitorHTML = Data("<html><head><title>Sina Visitor System</title></head><body></body></html>".utf8)
            respond(url: url, status: 200, mime: "text/html; charset=utf-8", body: visitorHTML)
            return
        }

        if host == "m.weibo.cn" && path == "/statuses/show" {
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

        respond(url: url, status: 404, mime: "text/plain", body: Data())
    }

    override func stopLoading() {}

    private func respond(url: URL, status: Int, mime: String, body: Data) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
