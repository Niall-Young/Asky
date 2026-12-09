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
            if url.host == "cdn.syndication.twimg.com" {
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
            if url.host == "cdn.syndication.twimg.com" {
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
        let parsed = WebXThreadReader.parseTarget(url: oembed)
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
