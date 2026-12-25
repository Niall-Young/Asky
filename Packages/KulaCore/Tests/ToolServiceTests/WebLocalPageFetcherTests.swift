import Foundation
import Testing
import Darwin
import zlib
@testable import ToolService

@Suite struct WebLocalPageFetcherTests {
    @Test func htmlExtractorPrefersWeChatContentAndDataSrcImages() {
        let html = """
        <!doctype html>
        <html>
        <head><title></title></head>
        <body>
          <nav class="navbar"><a href="/home">Home</a><a href="/about">About</a></nav>
          <div id="js_content" class="rich_media_content">
            <h2>核心要点</h2>
            <p>这是一篇测试微信公众号文章的正文内容，包含足够的汉字说明用来通过正文长度检查，并且展示懒加载图片和代码块的转换效果。</p>
            <p><img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-src="https://mmbiz.qpic.cn/test/photo.jpg" alt="实拍配图"></p>
            <pre><code class="language-swift">let answer = 42</code></pre>
            <table><tr><th>名称</th><th>数值</th></tr><tr><td>延迟</td><td>12ms</td></tr></table>
          </div>
          <aside class="sidebar"><p>广告推荐</p></aside>
        </body>
        </html>
        """
        let doc = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://mp.weixin.qq.com/s/demo")
        #expect(doc.markdown.contains("## 核心要点"))
        #expect(doc.markdown.contains("![实拍配图](https://mmbiz.qpic.cn/test/photo.jpg)"))
        #expect(doc.markdown.contains("```swift\nlet answer = 42\n```"))
        #expect(doc.markdown.contains("| 名称 | 数值 |"))
        #expect(!doc.markdown.contains("广告推荐"))
        #expect(!doc.markdown.contains("Home"))
    }

    @Test func detectsEnglishAndWeChatAntiBotWalls() {
        #expect(WebHTMLMarkdownExtractor.looksBlockedOrThin(title: "Short", content: "too short"))
        let cloudflare = String(repeating: "Checking your browser before accessing this site. ", count: 4)
        #expect(WebHTMLMarkdownExtractor.looksBlockedOrThin(title: "Just a moment...", content: cloudflare))
        let wechatWall = "当前环境异常，完成验证后即可继续访问。请点击去验证按钮完成安全验证流程以便继续阅读这篇文章内容。" + String(repeating: "验证提示。", count: 25)
        #expect(WebHTMLMarkdownExtractor.looksBlockedOrThin(title: "微信公众平台", content: wechatWall))
        let realArticle = String(repeating: "这是一段完整的正常技术文章正文，介绍系统架构与性能优化方法。", count: 8)
        #expect(!WebHTMLMarkdownExtractor.looksBlockedOrThin(title: "技术复盘", content: realArticle))
    }

    @Test func wechatParserExtractsJSMetadataAndFallsBackOnVerificationWall() async throws {
        let articleBody = String(repeating: "微信公众号正文段落，测试本地直连提取与元数据补全。", count: 8)
        let goodHTML = """
        <html><head><script>
        var msg_title = '深度解析 &amp; 实战';
        var nickname = "极客笔记";
        var ct = "1700000000";
        </script></head><body><div id="js_content"><p>\(articleBody)</p><img data-src="https://mmbiz.qpic.cn/cover.png" alt="封面"></div></body></html>
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            LocalHTTPDownload(finalURL: url.absoluteString, status: 200, body: Data(goodHTML.utf8))
        }
        let outcome = try await fetcher.fetch(url: "https://mp.weixin.qq.com/s/abc123")
        guard case .ok(let page) = outcome else {
            Issue.record("Expected WeChat extraction to succeed")
            return
        }
        #expect(page.source == "wechat")
        #expect(page.title == "深度解析 & 实战")
        #expect(page.author == "极客笔记")
        #expect(page.publishedAt == "2023-11-14T22:13:20Z")
        #expect(page.content.contains("![封面](https://mmbiz.qpic.cn/cover.png)"))

        let blockedHTML = "<html><head><title>验证</title></head><body><p>当前环境异常，完成验证后即可继续访问</p></body></html>"
        let blockedFetcher = WebLocalPageFetcher { url, _ in
            LocalHTTPDownload(finalURL: url.absoluteString, status: 200, body: Data(blockedHTML.utf8))
        }
        let blockedOutcome = try await blockedFetcher.fetch(url: "https://mp.weixin.qq.com/s/blocked")
        guard case .fallbackNeeded = blockedOutcome else {
            Issue.record("Expected WeChat verification wall to trigger fallback")
            return
        }
    }

    @Test func xStatusParserHandlesTweetsQuotesPhotosAndLongArticles() async throws {
        let tweetJSON = """
        {
          "tweet": {
            "url": "https://x.com/alice/status/1234567890",
            "text": "Shipping native Swift web fetch today!",
            "created_at": "Wed Oct 10 20:19:24 +0000 2018",
            "author": { "name": "Alice", "screen_name": "alice" },
            "likes": 120, "retweets": 18, "replies": 7, "views": 9500,
            "quote": {
              "url": "https://x.com/bob/status/999",
              "text": "Original thread",
              "author": { "name": "Bob", "screen_name": "bob" }
            },
            "media": {
              "photos": [{ "url": "https://pbs.twimg.com/media/demo.jpg", "altText": "Demo UI" }]
            }
          }
        }
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            if url.host == "cdn.syndication.twimg.com" || url.path.hasPrefix("/2/") {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, contentType: "application/json", body: Data())
            }
            #expect(url.absoluteString == "https://api.fxtwitter.com/alice/status/1234567890")
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                     contentType: "application/json", body: Data(tweetJSON.utf8))
        }
        let outcome = try await fetcher.fetch(url: "https://x.com/alice/status/1234567890")
        guard case .ok(let page) = outcome else { Issue.record("Expected X status ok"); return }
        #expect(page.source == "fxtwitter")
        #expect(page.author == "Alice (@alice)")
        #expect(page.publishedAt == "2018-10-10T20:19:24Z")
        #expect(page.content.contains("Shipping native Swift web fetch today!"))
        #expect(page.content.contains("> **Quoted @bob**: Original thread"))
        #expect(page.content.contains("![Demo UI](https://pbs.twimg.com/media/demo.jpg)"))
        #expect(page.content.contains("9500 views"))

        let articleJSON = """
        {
          "tweet": {
            "author": { "name": "Alice", "screen_name": "alice" },
            "article": {
              "title": "Deep Dive Article",
              "content": {
                "blocks": [
                  { "type": "header-two", "text": "Overview" },
                  { "type": "unstyled", "text": "Detailed paragraph." },
                  { "type": "unordered-list-item", "text": "Point one" }
                ]
              }
            }
          }
        }
        """
        let articleFetcher = WebLocalPageFetcher { url, _ in
            if url.host == "cdn.syndication.twimg.com" || url.path.hasPrefix("/2/") {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, contentType: "application/json", body: Data())
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                     contentType: "application/json", body: Data(articleJSON.utf8))
        }
        if case .ok(let articlePage) = try await articleFetcher.fetch(url: "https://twitter.com/alice/status/42") {
            #expect(articlePage.title == "Deep Dive Article")
            #expect(articlePage.content.contains("## Overview"))
            #expect(articlePage.content.contains("- Point one"))
        } else {
            Issue.record("Expected X article ok")
        }
    }

    @Test func xThreadReaderAssemblesFullThreadRepliesQuotesAndLongform() async throws {
        let id1 = "1900000000000000001"
        let id2 = "1900000000000000002"
        let id3 = "1900000000000000003"
        let replyID = "1900000000000000004"
        let quoteID = "1800000000000000099"

        let synd1 = """
        {"id_str":"\(id1)","user":{"screen_name":"alice"},"created_at":"2026-03-01T10:00:00Z","favorite_count":50,"text":"1/ Root post with link https://t.co/abc","entities":{"urls":[{"url":"https://t.co/abc","expanded_url":"https://swift.org"}]},"mediaDetails":[{"type":"photo","media_url_https":"https://pbs.twimg.com/media/root.jpg","original_info":{"width":1200,"height":800}}]}
        """
        let synd2 = """
        {"id_str":"\(id2)","user":{"screen_name":"alice"},"created_at":"2026-03-01T10:01:00Z","favorite_count":30,"text":"2/ Middle truncated note…","note_tweet":{},"in_reply_to_status_id_str":"\(id1)","quoted_tweet":{"id_str":"\(quoteID)","user":{"screen_name":"carol"},"text":"Short quote"}}
        """
        let synd3 = """
        {"id_str":"\(id3)","user":{"screen_name":"alice"},"created_at":"2026-03-01T10:02:00Z","favorite_count":20,"text":"3/ Final self-reply in thread.","in_reply_to_status_id_str":"\(id2)"}
        """
        let syndReply = """
        {"id_str":"\(replyID)","user":{"screen_name":"bob"},"created_at":"2026-03-01T10:05:00Z","text":"Great breakdown!","in_reply_to_status_id_str":"\(id2)"}
        """
        let syndQuote = """
        {"id_str":"\(quoteID)","user":{"screen_name":"carol"},"favorite_count":15,"text":"Full quoted context from Carol."}
        """
        let fxNote = """
        {"tweet":{"text":"2/ Middle full note text recovered via FxTwitter supplement with complete details."}}
        """
        let startHTML = #"<html><body><script>{"rest_id":"\#(id3)"} conversationthread-\#(replyID)</script></body></html>"#
        let leafHTML = "<html><body><p>End of thread</p></body></html>"

        let fetcher = WebLocalPageFetcher { url, _ in
            if url.host == "cdn.syndication.twimg.com" {
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value ?? ""
                let body: String
                switch id {
                case id1: body = synd1
                case id2: body = synd2
                case id3: body = synd3
                case replyID: body = syndReply
                case quoteID: body = syndQuote
                default: return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
                }
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "application/json", body: Data(body.utf8))
            }
            if url.host == "api.fxtwitter.com" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "application/json", body: Data(fxNote.utf8))
            }
            if url.path.hasSuffix("/\(id2)") {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "text/html", body: Data(startHTML.utf8))
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "text/html", body: Data(leafHTML.utf8))
        }

        // Start from vxtwitter mirror pointing at the middle post: should walk up to id1 and down to id3.
        guard case .ok(let page) = try await fetcher.fetch(url: "https://vxtwitter.com/alice/status/\(id2)") else {
            Issue.record("Expected X thread ok"); return
        }
        #expect(page.source == "x-thread")
        #expect(page.title == "Thread by @alice (3 posts)")
        #expect(page.author == "@alice")
        #expect(page.finalURL == "https://x.com/alice/status/\(id1)")
        #expect(page.content.contains("1/ Root post with link https://swift.org"))
        #expect(page.content.contains("![photo 1200x800](https://pbs.twimg.com/media/root.jpg)"))
        #expect(page.content.contains("recovered via FxTwitter supplement"))
        #expect(page.content.contains("3/ Final self-reply in thread."))
        #expect(page.content.contains("## Quoted by the Thread (1)"))
        #expect(page.content.contains("Full quoted context from Carol."))
        #expect(page.content.contains("## Visible Public Replies (1)"))
        #expect(page.content.contains("Great breakdown!"))

        // Also verify publish.twitter.com oEmbed URL parsing.
        let oembed = URL(string: "https://publish.twitter.com/?url=https%3A%2F%2Fx.com%2Falice%2Fstatus%2F\(id1)")!
        let parsed = WebXClient.target(for: oembed)
        #expect(parsed?.handle == "alice")
        #expect(parsed?.id == id1)
    }

    @Test func githubParserHandlesIssueETagBlobLineRangeAndRelease() async throws {
        let issueJSON = """
        {
          "title": "Fix proxy gate",
          "state": "open",
          "body": "Respect fake-IP proxies.",
          "created_at": "2026-01-05T10:00:00Z",
          "html_url": "https://github.com/acme/demo/issues/7",
          "user": { "login": "dev" },
          "labels": [{ "name": "bug" }],
          "comments": 1
        }
        """
        let commentsJSON = #"[{"user":{"login":"reviewer"},"created_at":"2026-01-05T11:00:00Z","body":"Looks great!"}]"#
        let blobBase64 = Data("line1\nline2\nline3\nline4\n".utf8).base64EncodedString()
        let blobJSON = #"{"encoding":"base64","content":"\#(blobBase64)"}"#
        let releaseJSON = #"{"name":"v1.2.0","tag_name":"v1.2.0","body":"Added parsers.","published_at":"2026-02-01T00:00:00Z","html_url":"https://github.com/acme/demo/releases/tag/v1.2.0"}"#

        let fetcher = WebLocalPageFetcher { url, headers in
            switch url.path {
            case "/repos/acme/demo/issues/7":
                if headers["If-None-Match"] == "\"etag-issue-7\"" {
                    return LocalHTTPDownload(finalURL: url.absoluteString, status: 304, contentType: "application/json", etag: "\"etag-issue-7\"", body: Data())
                }
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "application/json", etag: "\"etag-issue-7\"", body: Data(issueJSON.utf8))
            case "/repos/acme/demo/issues/7/comments":
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "application/json", body: Data(commentsJSON.utf8))
            case "/repos/acme/demo/contents/Sources/App.swift":
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "application/json", body: Data(blobJSON.utf8))
            case "/repos/acme/demo/releases/tags/v1.2.0":
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200, contentType: "application/json", body: Data(releaseJSON.utf8))
            default:
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
            }
        }

        guard case .ok(let issue) = try await fetcher.fetch(url: "https://github.com/acme/demo/issues/7") else {
            Issue.record("Expected GitHub issue ok"); return
        }
        #expect(issue.source == "github-api")
        #expect(issue.content.contains("Respect fake-IP proxies."))
        #expect(issue.content.contains("Looks great!"))

        // Second fetch should hit 304 Not Modified via cached ETag.
        guard case .ok(let cachedIssue) = try await fetcher.fetch(url: "https://github.com/acme/demo/issues/7") else {
            Issue.record("Expected 304 cached GitHub issue ok"); return
        }
        #expect(cachedIssue.content == issue.content)

        guard case .ok(let blob) = try await fetcher.fetch(url: "https://github.com/acme/demo/blob/main/Sources/App.swift#L2-L3") else {
            Issue.record("Expected GitHub blob ok"); return
        }
        #expect(blob.content == "2: line2\n3: line3")

        guard case .ok(let rel) = try await fetcher.fetch(url: "https://github.com/acme/demo/releases/tag/v1.2.0") else {
            Issue.record("Expected GitHub release ok"); return
        }
        #expect(rel.content.contains("# v1.2.0 (v1.2.0)"))
        #expect(rel.content.contains("Added parsers."))
    }

    @Test func arxivParserPrefersHTMLAndFallsBackToAtomAPI() async throws {
        let atomXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed><entry>
          <title>Attention Is All You Need</title>
          <published>2017-06-12T17:57:34Z</published>
          <summary>The dominant sequence transduction models are based on complex recurrent networks.</summary>
          <author><name>Ashish Vaswani</name></author>
          <author><name>Noam Shazeer</name></author>
        </entry></feed>
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            if url.path.hasPrefix("/html/") {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                     contentType: "application/atom+xml", body: Data(atomXML.utf8))
        }
        guard case .ok(let page) = try await fetcher.fetch(url: "https://arxiv.org/pdf/1706.03762.pdf") else {
            Issue.record("Expected arXiv fallback ok"); return
        }
        #expect(page.source == "arxiv-api")
        #expect(page.title == "Attention Is All You Need")
        #expect(page.author == "Ashish Vaswani, Noam Shazeer")
        #expect(page.content.contains("## Abstract"))
    }

    @Test func decodesGB18030WithAndWithoutCharsetHeader() {
        let sample = "中文老站 GBK 编码测试页面内容"
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        let gbData = sample.data(using: String.Encoding(rawValue: nsEncoding))!
        #expect(WebLocalPageFetcher.decodeText(gbData, headerCharset: "gbk") == sample)
        #expect(WebLocalPageFetcher.decodeText(gbData, headerCharset: nil) == sample)

        let utf16LE = Data([0xFF, 0xFE]) + "UTF16测试".data(using: .utf16LittleEndian)!
        let utf16BE = Data([0xFE, 0xFF]) + "UTF16测试".data(using: .utf16BigEndian)!
        #expect(WebLocalPageFetcher.decodeText(utf16LE) == "UTF16测试")
        #expect(WebLocalPageFetcher.decodeText(utf16BE) == "UTF16测试")
    }

    @Test func htmlExtractorPreservesMathMLKaTeXAndMathJaxAsLaTeX() {
        let html = """
        <!doctype html>
        <html>
        <head><title>Math Test</title></head>
        <body>
          <article>
            <p>Inline fraction: <math><mfrac><mi>α</mi><mi>β</mi></mfrac></math> and power <math><msqrt><msup><mi>x</mi><mn>2</mn></msup></msqrt></math>.</p>
            <p>KaTeX formula: <span class="katex"><span class="katex-mathml"><math><semantics><annotation encoding="application/x-tex">E = mc^2</annotation></semantics></math></span><span class="katex-html">VISUAL_NOISE_DUPLICATE</span></span></p>
            <div class="katex-display"><span class="katex"><span class="katex-mathml"><math><semantics><annotation encoding="application/x-tex">\\sum_{i=1}^n i = \\frac{n(n+1)}{2}</annotation></semantics></math></span><span class="katex-html">BLOCK_NOISE</span></span></div>
            <script type="math/tex; mode=display">\\nabla \\cdot E = \\frac{\\rho}{\\varepsilon_0}</script>
            <p>Trailing explanatory text to ensure this article passes length checks comfortably for extraction.</p>
          </article>
        </body>
        </html>
        """
        let doc = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com/math")
        #expect(doc.markdown.contains("$\\frac{\\alpha}{\\beta}$"))
        #expect(doc.markdown.contains("$\\sqrt{x^2}$"))
        #expect(doc.markdown.contains("$E = mc^2$"))
        #expect(!doc.markdown.contains("VISUAL_NOISE_DUPLICATE"))
        #expect(!doc.markdown.contains("BLOCK_NOISE"))
        #expect(doc.markdown.contains("$$\n\\sum_{i=1}^n i = \\frac{n(n+1)}{2}\n$$"))
        #expect(doc.markdown.contains("$$\n\\nabla \\cdot E = \\frac{\\rho}{\\varepsilon_0}\n$$"))
    }

    @Test func htmlExtractorRecoversSchemaOrgMetadataAndArticleBody() {
        let longBody = String(repeating: "Full article body embedded in Schema.org JSON-LD for hydrated pages. ", count: 6)
        let html = """
        <!doctype html>
        <html>
        <head>
          <script type="application/ld+json">
          {
            "@graph": [
              {
                "@type": "Article",
                "headline": "Hydrated News Story",
                "author": [{ "name": "Jane Doe" }, { "name": "John Smith" }],
                "datePublished": "2026-06-01T08:00:00Z",
                "image": { "url": "https://example.com/hero.jpg" },
                "articleBody": "\(longBody)"
              }
            ]
          }
          </script>
        </head>
        <body><div id="app">Loading...</div></body>
        </html>
        """
        let doc = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com/news/1")
        #expect(doc.title == "Hydrated News Story")
        #expect(doc.author == "Jane Doe, John Smith")
        #expect(doc.publishedAt == "2026-06-01T08:00:00Z")
        #expect(doc.coverImage == "https://example.com/hero.jpg")
        #expect(doc.markdown.contains("Full article body embedded in Schema.org JSON-LD"))
        #expect(!WebHTMLMarkdownExtractor.looksBlockedOrThin(title: doc.title, content: doc.markdown))
    }

    @Test func htmlExtractorCleansCodeGuttersCalloutsHeadingsAndLazyMedia() {
        let html = """
        <!doctype html>
        <html>
        <body>
          <article>
            <h2>Architecture <a class="permalink" href="#architecture">#</a></h2>
            <p>Old <del>deprecated</del> approach replaced by modern pipeline with enough narrative words to select the article.</p>
            <aside class="callout callout-warning"><div class="callout-title">Watch Out</div><p>Do not bypass SSRF checks.</p></aside>
            <div class="markdown-alert markdown-alert-tip"><p class="markdown-alert-title">Tip</p><p>Use dynamic backtick fences.</p></div>
            <div data-lang="markdown">
              <pre><button class="copy-button">Copy</button><span class="line"><span class="lineno">1</span>    ```swift</span><span class="line"><span class="lineno">2</span>    let x = 1</span><span class="line"><span class="lineno">3</span>    ```</span></pre>
            </div>
            <figure>
              <picture>
                <source srcset="https://cdn.example.com/small.webp 400w, https://cdn.example.com/large.webp 1200w">
                <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" alt="System Diagram">
              </picture>
              <figcaption>End-to-end architecture</figcaption>
            </figure>
            <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" alt="Placeholder">
            <noscript><img src="https://cdn.example.com/noscript-photo.png" alt="Recovered Photo"></noscript>
          </article>
        </body>
        </html>
        """
        let doc = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com/post")
        #expect(doc.markdown.contains("## Architecture\n"))
        #expect(!doc.markdown.contains("## Architecture #"))
        #expect(doc.markdown.contains("~~deprecated~~"))
        #expect(doc.markdown.contains("> [!WARNING] Watch Out"))
        #expect(doc.markdown.contains("> Do not bypass SSRF checks."))
        #expect(doc.markdown.contains("> [!TIP]"))
        #expect(doc.markdown.contains("> Use dynamic backtick fences."))
        #expect(doc.markdown.contains("````markdown\n```swift\nlet x = 1\n```\n````"))
        #expect(!doc.markdown.contains("Copy"))
        #expect(doc.markdown.contains("![System Diagram](https://cdn.example.com/large.webp)"))
        #expect(doc.markdown.contains("*End-to-end architecture*"))
        #expect(doc.markdown.contains("![Recovered Photo](https://cdn.example.com/noscript-photo.png)"))
    }

    @Test func arxivParserSupportsAr5ivFallbackHuggingFaceAndLaTeXMLMath() async throws {
        #expect(WebLocalPageFetcher.parseArxivID("/abs/math.GT/0309136v2") == "math.GT/0309136v2")
        #expect(WebLocalPageFetcher.parseArxivID(url: URL(string: "https://huggingface.co/papers/2611.05306")!) == "2611.05306")
        #expect(WebLocalPageFetcher.parseArxivID(url: URL(string: "https://huggingface.co/models")!) == nil)

        let latexmlHTML = """
        <!doctype html>
        <html>
        <head>
          <title>Scaling Laws Paper</title>
          <meta name="citation_author" content="Doe, Jane">
          <meta name="citation_author" content="Smith, John">
        </head>
        <body>
          <article class="ltx_document">
            <h1>Scaling Laws Paper</h1>
            <p>We establish a scaling law <math alttext="L(N) = (N_c / N)^{\\alpha_N}"><mi>L</mi></math> across orders of magnitude in compute and parameter count for language models.</p>
          </article>
        </body>
        </html>
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            if url.host == "arxiv.org" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
            }
            if url.host == "ar5iv.labs.arxiv.org" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                         contentType: "text/html; charset=utf-8", body: Data(latexmlHTML.utf8))
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
        }
        guard case .ok(let page) = try await fetcher.fetch(url: "https://huggingface.co/papers/2611.05306") else {
            Issue.record("Expected HuggingFace paper -> ar5iv HTML ok"); return
        }
        #expect(page.source == "ar5iv-html")
        #expect(page.title == "Scaling Laws Paper")
        #expect(page.author == "Jane Doe, John Smith")
        #expect(page.content.contains("$L(N) = (N_c / N)^{\\alpha_N}$"))
    }

    @Test func xArticleRendererAndV2ThreadSupport() async throws {
        // URL parsing for mirrors, /i/web/status/, and /article/.
        let mirror = WebXClient.target(for: URL(string: "https://fixupx.com/alice/status/111")!)
        #expect(mirror?.handle == "alice" && mirror?.id == "111")
        let iWeb = WebXClient.target(for: URL(string: "https://x.com/i/web/status/222")!)
        #expect(iWeb?.handleSegment == "i" && iWeb?.id == "222")
        let artURL = WebXClient.target(for: URL(string: "https://x.com/alice/article/333")!)
        #expect(artURL?.handle == "alice" && artURL?.id == "333")

        // 1. FxTwitter v2 /2/thread/ preserves author self-thread and filters other authors.
        let v2ThreadJSON = """
        {
          "status": {
            "id": "501",
            "url": "https://x.com/alice/status/501",
            "text": "1/ First thread post",
            "author": { "id": "u1", "name": "Alice", "screen_name": "alice" },
            "likes": 42, "retweets": 5, "replies": 2
          },
          "thread": [
            { "id": "501", "text": "1/ First thread post", "author": { "id": "u1", "screen_name": "alice" } },
            { "id": "502", "text": "2/ Second self-reply", "author": { "id": "u1", "screen_name": "alice" } },
            { "id": "503", "text": "Random reply from someone else", "author": { "id": "u2", "screen_name": "bob" } }
          ]
        }
        """
        let threadFetcher = WebLocalPageFetcher { url, _ in
            if url.host == "cdn.syndication.twimg.com" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
            }
            if url.path == "/2/thread/501" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                         contentType: "application/json", body: Data(v2ThreadJSON.utf8))
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
        }
        guard case .ok(let threadPage) = try await threadFetcher.fetch(url: "https://fixupx.com/alice/status/501") else {
            Issue.record("Expected v2 FxTwitter thread ok"); return
        }
        #expect(threadPage.title == "Thread by Alice (@alice) (2 posts)")
        #expect(threadPage.content.contains("1/ First thread post"))
        #expect(threadPage.content.contains("2/ Second self-reply"))
        #expect(!threadPage.content.contains("Random reply from someone else"))

        // 2. Full Draft.js X Article rendering (cover, inline styles/links, nested lists, code, atomic media/latex/markdown/divider/tweet).
        let richArticleJSON = """
        {
          "status": {
            "id": "777",
            "url": "https://x.com/alice/status/777",
            "author": { "id": "u1", "name": "Alice", "screen_name": "alice" },
            "article": {
              "title": "Swift Agent Retrieval",
              "cover_media": { "media_info": { "original_img_url": "https://pbs.twimg.com/media/cover.jpg" } },
              "media_entities": [
                { "media_id": "m1", "media_info": { "__typename": "ApiImage", "original_img_url": "https://pbs.twimg.com/media/fig1.png", "ext_alt_text": "Pipeline" } }
              ],
              "content": {
                "blocks": [
                  { "type": "header-two", "text": "Introduction" },
                  {
                    "type": "unstyled",
                    "text": "Read docs with bold and code.",
                    "inlineStyleRanges": [
                      { "offset": 15, "length": 4, "style": "BOLD" },
                      { "offset": 24, "length": 4, "style": "CODE" }
                    ],
                    "entityRanges": [{ "offset": 5, "length": 4, "key": 0 }]
                  },
                  { "type": "ordered-list-item", "depth": 0, "text": "First step" },
                  { "type": "unordered-list-item", "depth": 1, "text": "Nested bullet" },
                  { "type": "code-block", "text": "let a = 1" },
                  { "type": "code-block", "text": "let b = 2" },
                  { "type": "atomic", "text": "", "entityRanges": [{ "offset": 0, "length": 1, "key": 1 }] },
                  { "type": "atomic", "text": "", "entityRanges": [{ "offset": 0, "length": 1, "key": 2 }] },
                  { "type": "atomic", "text": "", "entityRanges": [{ "offset": 0, "length": 1, "key": 3 }] },
                  { "type": "atomic", "text": "", "entityRanges": [{ "offset": 0, "length": 1, "key": 4 }] },
                  { "type": "atomic", "text": "", "entityRanges": [{ "offset": 0, "length": 1, "key": 5 }] }
                ],
                "entityMap": [
                  { "key": "0", "value": { "type": "LINK", "data": { "url": "https://swift.org" } } },
                  { "key": "1", "value": { "type": "MEDIA", "data": { "caption": "Figure 1", "mediaItems": [{ "mediaId": "m1" }] } } },
                  { "key": "2", "value": { "type": "DIVIDER", "data": {} } },
                  { "key": "3", "value": { "type": "LATEX", "data": { "latex": "a^2 + b^2 = c^2" } } },
                  { "key": "4", "value": { "type": "TWEET", "data": { "tweetId": "999000" } } },
                  { "key": "5", "value": { "type": "MARKDOWN", "data": { "markdown": "```swift\\nprint(42)\\n```" } } }
                ]
              }
            }
          }
        }
        """
        let articleFetcher = WebLocalPageFetcher { url, _ in
            if url.host == "cdn.syndication.twimg.com" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                     contentType: "application/json", body: Data(richArticleJSON.utf8))
        }
        guard case .ok(let richPage) = try await articleFetcher.fetch(url: "https://x.com/alice/article/777") else {
            Issue.record("Expected rich X Article ok"); return
        }
        #expect(richPage.title == "Swift Agent Retrieval")
        #expect(richPage.content.contains("![cover](https://pbs.twimg.com/media/cover.jpg)"))
        #expect(richPage.content.contains("Read [docs](https://swift.org) with **bold** and `code`."))
        #expect(richPage.content.contains("1. First step\n   - Nested bullet"))
        #expect(richPage.content.contains("```\nlet a = 1\nlet b = 2\n```"))
        #expect(richPage.content.contains("![Pipeline](https://pbs.twimg.com/media/fig1.png)"))
        #expect(richPage.content.contains("*Figure 1*"))
        #expect(richPage.content.contains("---"))
        #expect(richPage.content.contains("$$\na^2 + b^2 = c^2\n$$"))
        #expect(richPage.content.contains("> [https://x.com/i/status/999000](https://x.com/i/status/999000)"))
        #expect(richPage.content.contains("```swift\nprint(42)\n```"))
    }

    @Test func wechatParserExtractsDOMMetaBoldSpansAudioAndCoverImage() async throws {
        let body = String(repeating: "微信公众号排版测试内容，用来验证粗体样式、音频标签与封面图提取。", count: 5)
        let html = """
        <!doctype html>
        <html>
        <head>
          <meta property="og:image" content="https://mmbiz.qpic.cn/og-cover.jpg">
        </head>
        <body>
          <h1 id="activity-name">微信排版增强测试</h1>
          <a id="js_name">架构实验室</a>
          <div id="js_content">
            <p><span style="font-weight: 700;">重点结论</span>：\(body)</p>
            <mp-common-mpaudio name="作者朗读版"></mp-common-mpaudio>
          </div>
        </body>
        </html>
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            LocalHTTPDownload(finalURL: url.absoluteString, status: 200, body: Data(html.utf8))
        }
        guard case .ok(let page) = try await fetcher.fetch(url: "https://mp.weixin.qq.com/s/rich") else {
            Issue.record("Expected WeChat rich extraction ok"); return
        }
        #expect(page.title == "微信排版增强测试")
        #expect(page.author == "架构实验室")
        #expect(page.content.contains("![cover](https://mmbiz.qpic.cn/og-cover.jpg)"))
        #expect(page.content.contains("**重点结论**"))
        #expect(page.content.contains("Audio: 作者朗读版"))
    }

    @Test func bm25ObjectiveExtractorPicksRelevantPassagesForEnglishAndCJK() {
        let p1 = "Introduction to gardening and growing tomatoes in summer greenhouses. " + String(repeating: "plants ", count: 80)
        let p2 = "Swift concurrency TaskGroup coordinates structured child tasks with automatic cancellation. " + String(repeating: "detail ", count: 60)
        let p3 = "Unrelated travel notes about mountain trails and coffee shops. " + String(repeating: "coffee ", count: 80)
        let p4 = "微信公众号通过 js_content 容器承载文章正文，并使用 data-src 实现图片懒加载。" + String(repeating: "说明文字", count: 80)
        let full = [p1, p2, p3, p4].joined(separator: "\n\n")

        let en = WebObjectiveExtractor.extract(from: full, objective: "TaskGroup cancellation", maxChars: 750)
        #expect(en.applied)
        #expect(en.content.contains("TaskGroup"))
        #expect(!en.content.contains("tomatoes"))

        let zh = WebObjectiveExtractor.extract(from: full, objective: "微信公众号 懒加载", maxChars: 750)
        #expect(zh.applied)
        #expect(zh.content.contains("js_content"))
        #expect(!zh.content.contains("tomatoes"))
    }

    @Test func transportDecompressesGzipWhenAcceptsCompressionEnabled() async throws {
        let plain = String(repeating: "Hello compressed web page content! 中文测试。\n", count: 40)
        let gzipped = try Self.gzipCompress(Data(plain.utf8))
        let server = try LocalGzipHTTPServer(gzippedBody: gzipped)
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(server.port)/compressed")!
        let attempt = PublicFetchAttempt(
            url: url,
            headers: ["User-Agent": "AskyTest/1.0"],
            address: ResolvedAddress(literal: "127.0.0.1")!,
            maxBodyBytes: 64 * 1024,
            timeout: .seconds(5),
            acceptsCompression: true
        )
        let result = try await SystemFetchTransfer().perform(
            attempt,
            onResponse: { _ in },
            streamsBody: { _ in true },
            onBody: { _ in }
        )
        #expect(result.response.statusCode == 200)
        #expect(result.response.value(forHTTPHeaderField: "Content-Encoding") == nil)
        #expect(String(decoding: result.body, as: UTF8.self) == plain)
    }

    private static func gzipCompress(_ input: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED,
                                       MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY,
                                       ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { throw URLError(.cannotDecodeContentData) }
        defer { deflateEnd(&stream) }

        var output = Data(count: input.count + 64)
        let outCount = output.count
        let status: Int32 = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outCount)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { throw URLError(.cannotDecodeContentData) }
        output.count = Int(stream.total_out)
        return output
    }

    @Test func xiaohongshuParserExtractsInitialStateAndSanitizesUndefined() async throws {
        #expect(WebLocalPageFetcher.isXiaohongshuHost("xiaohongshu.com"))
        #expect(WebLocalPageFetcher.isXiaohongshuHost("www.xiaohongshu.com"))
        #expect(WebLocalPageFetcher.isXiaohongshuHost("xhslink.com"))
        #expect(WebLocalPageFetcher.isXiaohongshuHost("xhslink.cn"))
        #expect(WebLocalPageFetcher.isXiaohongshuHost("o.xhslink.cn"))
        #expect(!WebLocalPageFetcher.isXiaohongshuHost("xhslink.evil.com"))

        let finalURL = "https://www.xiaohongshu.com/discovery/item/682a1e3f000000000b00a5e8?xsec_token=ABC123"
        let html = """
        <!doctype html>
        <html><head><title>小红书</title></head><body>
        <script>
        window.__INITIAL_STATE__ = {
          "note": {
            "noteDetailMap": {
              "682a1e3f000000000b00a5e8": {
                "note": {
                  "type": "normal",
                  "title": "Swift 本地抓页实测笔记",
                  "desc": "JS 里经常出现 undefined 关键字，解析时不能误改字符串里的 undefined。",
                  "time": 1700000000000,
                  "extra": undefined,
                  "user": { "nickname": "阿凯", "avatar": undefined },
                  "imageList": [
                    { "urlDefault": "//sns-webpic-qc.xhscdn.com/photo1.jpg?imageView2/2/w/1080/format/jpg" },
                    { "url": "https://sns-webpic-qc.xhscdn.com/photo2.png" }
                  ]
                }
              }
            }
          }
        }</script>
        </body></html>
        """

        let fetcher = WebLocalPageFetcher { url, headers in
            #expect(url.absoluteString == "https://xhslink.cn/o/demoShort")
            #expect(headers["Referer"] == "https://www.xiaohongshu.com/")
            return LocalHTTPDownload(finalURL: finalURL, status: 200, body: Data(html.utf8))
        }
        let outcome = try await fetcher.fetch(url: "https://xhslink.cn/o/demoShort")
        guard case .ok(let page) = outcome else {
            Issue.record("Expected Xiaohongshu extraction to succeed")
            return
        }
        #expect(page.source == "xiaohongshu")
        #expect(page.finalURL == finalURL)
        #expect(page.title == "Swift 本地抓页实测笔记")
        #expect(page.author == "阿凯")
        #expect(page.publishedAt == "2023-11-14T22:13:20Z")
        #expect(page.content.contains("字符串里的 undefined"))
        #expect(page.content.contains("![图片 1](https://sns-webpic-qc.xhscdn.com/photo1.jpg)"))
        #expect(page.content.contains("![图片 2](https://sns-webpic-qc.xhscdn.com/photo2.png)"))

        // Empty noteDetailMap (e.g. missing xsec_token / login wall) must trigger fallback.
        let emptyHTML = #"<html><body><script>window.__INITIAL_STATE__={"note":{"noteDetailMap":{}}}</script></body></html>"#
        let emptyFetcher = WebLocalPageFetcher { url, _ in
            LocalHTTPDownload(finalURL: url.absoluteString, status: 200, body: Data(emptyHTML.utf8))
        }
        let emptyOutcome = try await emptyFetcher.fetch(url: "https://www.xiaohongshu.com/explore/682a1e3f000000000b00a5e8")
        guard case .fallbackNeeded = emptyOutcome else {
            Issue.record("Expected empty Xiaohongshu state to trigger fallback")
            return
        }
    }

    @Test func xiaoyuzhouParserExtractsNextDataEpisodeAndShownotes() async throws {
        let html = """
        <!doctype html>
        <html><head><title>小宇宙</title></head><body>
        <script id="__NEXT_DATA__" type="application/json">
        {
          "props": {
            "pageProps": {
              "episode": {
                "title": "第 42 期：本地优先 Agent 架构拆解",
                "pubDate": "2026-04-12T08:00:00.000Z",
                "duration": 3725,
                "podcast": { "title": "系统漫谈" },
                "image": { "picUrl": "https://image.xyzcdn.net/cover.jpg" },
                "enclosure": { "url": "https://media.xyzcdn.net/ep42.m4a" },
                "shownotes": "<p>本期聊一聊原生 Swift 与本地工具链。</p><p>00:15 架构取舍</p>",
                "description": "plain fallback description"
              }
            }
          }
        }
        </script>
        </body></html>
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            LocalHTTPDownload(finalURL: url.absoluteString, status: 200, body: Data(html.utf8))
        }
        let outcome = try await fetcher.fetch(url: "https://www.xiaoyuzhoufm.com/episode/67f000000000000000000042")
        guard case .ok(let page) = outcome else {
            Issue.record("Expected Xiaoyuzhou extraction to succeed")
            return
        }
        #expect(page.source == "xiaoyuzhou")
        #expect(page.title == "第 42 期：本地优先 Agent 架构拆解")
        #expect(page.author == "系统漫谈")
        #expect(page.publishedAt == "2026-04-12T08:00:00.000Z")
        #expect(page.content.contains("**播客**: 系统漫谈"))
        #expect(page.content.contains("**时长**: 1:02:05"))
        #expect(page.content.contains("https://media.xyzcdn.net/ep42.m4a"))
        #expect(page.content.contains("![cover](https://image.xyzcdn.net/cover.jpg)"))
        #expect(page.content.contains("本期聊一聊原生 Swift 与本地工具链"))
        #expect(page.content.contains("00:15 架构取舍"))
    }

    @Test func xThreadReaderExtractsUnifiedCardPhotosAndLinks() async throws {
        let unifiedCardJSON = """
        {
          "destination_objects": {
            "browser_1": { "data": { "url_data": { "url": "https://example.com/launch?ref=card" } } }
          },
          "media_entities": {
            "m1": {
              "type": "photo",
              "media_url_https": "https://pbs.twimg.com/media/card_banner.jpg",
              "original_info": { "width": 1200, "height": 630 }
            }
          }
        }
        """
        let escapedUnified = unifiedCardJSON
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
        let syndicationJSON = """
        {
          "__typename": "Tweet",
          "id_str": "2000000000000000100",
          "created_at": "Wed Oct 10 20:19:24 +0000 2026",
          "text": "Check out the release card",
          "user": { "screen_name": "askydev" },
          "card": {
            "binding_values": {
              "unified_card": { "string_value": "\(escapedUnified)" }
            }
          }
        }
        """
        let fetcher = WebLocalPageFetcher { url, _ in
            if url.host == "cdn.syndication.twimg.com" {
                return LocalHTTPDownload(finalURL: url.absoluteString, status: 200,
                                         contentType: "application/json", body: Data(syndicationJSON.utf8))
            }
            return LocalHTTPDownload(finalURL: url.absoluteString, status: 404, body: Data())
        }
        let outcome = try await fetcher.fetch(url: "https://x.com/askydev/status/2000000000000000100")
        guard case .ok(let page) = outcome else {
            Issue.record("Expected X syndication extraction to succeed")
            return
        }
        #expect(page.content.contains("Card link: https://example.com/launch?ref=card"))
        #expect(page.content.contains("![photo 1200x630](https://pbs.twimg.com/media/card_banner.jpg)"))
    }

    @Test func srcsetOverflowAndMalformedDescriptorsDoNotCrashAndPickValidCandidate() {
        let html = """
        <!doctype html>
        <html>
        <body>
          <article>
            <h1>Srcset Hardening</h1>
            <p>A complete article paragraph with enough body text to ensure normal markdown extraction succeeds without any issues.</p>
            <p><img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" srcset="a.jpg 1e20x, b.jpg infx, c.jpg nanx, d.jpg -2x, e.jpg 99999999999999999999999w, f.jpg 2x" alt="Safe"></p>
            <p><img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" srcset="only-huge.jpg 99999999999999999999999w" alt="Fallback"></p>
          </article>
        </body>
        </html>
        """
        let doc = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com/posts/1")
        #expect(doc.markdown.contains("![Safe](https://example.com/posts/f.jpg)"))
        #expect(doc.markdown.contains("![Fallback](https://example.com/posts/only-huge.jpg)"))
    }

    @Test func xiaoyuzhouDurationOverflowAndInvalidValuesDoNotCrash() {
        func makeHTML(durationJSON: String) -> String {
            """
            <!doctype html>
            <html><body>
            <script id="__NEXT_DATA__" type="application/json">
            {
              "props": {
                "pageProps": {
                  "episode": {
                    "title": "Hardening Episode",
                    "duration": \(durationJSON),
                    "podcast": { "title": "Tech Pod" },
                    "shownotes": "<p>Detailed podcast shownotes content preserved safely.</p>"
                  }
                }
              }
            }
            </script>
            </body></html>
            """
        }

        for badDuration in ["1e30", "-5", "0", "\"NaN\""] {
            let page = WebLocalPageFetcher.parseXiaoyuzhouHTML(
                makeHTML(durationJSON: badDuration),
                finalURL: "https://www.xiaoyuzhoufm.com/episode/demo"
            )
            #expect(page != nil)
            #expect(page?.title == "Hardening Episode")
            #expect(page?.content.contains("Detailed podcast shownotes content preserved safely.") == true)
            #expect(page?.content.contains("**时长**:") == false)
        }

        let validPage = WebLocalPageFetcher.parseXiaoyuzhouHTML(
            makeHTML(durationJSON: "3661.9"),
            finalURL: "https://www.xiaoyuzhoufm.com/episode/demo"
        )
        #expect(validPage?.content.contains("**时长**: 1:01:01") == true)
    }

    @Test func deeplyNestedDivsExtractContentWithinLinearTimeBudget() {
        let depth = 1_500
        let open = String(repeating: "<div>", count: depth)
        let close = String(repeating: "</div>", count: depth)
        let bodyText = "Deeply nested article body paragraph that must be extracted cleanly without stack overflow or quadratic slowdown."
        let html = "<!doctype html><html><head><title>Deep DOM</title></head><body>\(open)<article><p>\(bodyText)</p></article>\(close)</body></html>"

        let start = ContinuousClock.now
        let doc = WebHTMLMarkdownExtractor.extract(html: html, baseURL: "https://example.com/deep")
        let elapsed = start.duration(to: .now)

        #expect(elapsed < .milliseconds(200))
        #expect(doc.markdown.contains("Deeply nested article body paragraph"))
    }
}

private final class LocalGzipHTTPServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let body: Data

    init(gzippedBody: Data) throws {
        self.body = gzippedBody
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw URLError(.cannotConnectToHost) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); throw URLError(.cannotConnectToHost) }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        listenFD = fd
        port = UInt16(bigEndian: actual.sin_port)
        DispatchQueue.global().async { [weak self] in self?.serveOnce() }
    }

    private func serveOnce() {
        let client = accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        defer { close(client) }
        var reqBuf = [UInt8](repeating: 0, count: 4096)
        _ = read(client, &reqBuf, reqBuf.count)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        response.withUnsafeBytes { ptr in
            var sent = 0
            while sent < response.count {
                let n = send(client, ptr.baseAddress!.advanced(by: sent), response.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    func stop() {
        close(listenFD)
    }
}
