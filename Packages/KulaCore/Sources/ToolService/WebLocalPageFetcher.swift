import Foundation
import Contracts

/// Structured result produced by local direct fetching or a dedicated site parser.
public struct LocalWebPage: Sendable, Equatable {
    public let title: String
    public let author: String?
    public let publishedAt: String?
    public let finalURL: String
    public let content: String
    public let source: String
    public let rawHTML: String?
    public let etag: String?

    public init(title: String, author: String? = nil, publishedAt: String? = nil,
                finalURL: String, content: String, source: String,
                rawHTML: String? = nil, etag: String? = nil) {
        self.title = title
        self.author = author
        self.publishedAt = publishedAt
        self.finalURL = finalURL
        self.content = content
        self.source = source
        self.rawHTML = rawHTML
        self.etag = etag
    }
}

/// Outcome of a local-first fetch attempt before remote provider fallback.
public enum LocalWebFetchOutcome: Sendable, Equatable {
    case ok(LocalWebPage)
    case fallbackNeeded(fallback: LocalWebPage?, reason: String)
}

/// Raw HTTP download payload used internally and injectable for offline unit tests.
public struct LocalHTTPDownload: Sendable {
    public let finalURL: String
    public let status: Int
    public let contentType: String
    public let mimeType: String
    public let charset: String?
    public let etag: String?
    public let body: Data
    public let text: String

    public init(finalURL: String, status: Int, contentType: String = "text/html; charset=utf-8",
                mimeType: String? = nil, charset: String? = nil, etag: String? = nil, body: Data) {
        self.finalURL = finalURL
        self.status = status
        self.contentType = contentType
        let parsed = Self.parseContentType(contentType)
        let resolvedMime = (mimeType ?? parsed.mimeType).lowercased()
        let resolvedCharset = charset ?? parsed.charset
        self.mimeType = resolvedMime
        self.charset = resolvedCharset
        self.etag = etag
        self.body = body
        if Self.isTextual(mimeType: resolvedMime, body: body) || body.isEmpty {
            self.text = WebLocalPageFetcher.decodeText(body, headerCharset: resolvedCharset)
        } else {
            self.text = ""
        }
    }

    public var isHTML: Bool {
        mimeType == "text/html" || mimeType == "application/xhtml+xml"
            || (mimeType.isEmpty && Self.looksLikeHTML(text))
    }

    public var isTextual: Bool {
        Self.isTextual(mimeType: mimeType, body: body) || isHTML
    }

    private static func isTextual(mimeType: String, body: Data) -> Bool {
        if mimeType == "text/html" || mimeType == "application/xhtml+xml" { return true }
        if mimeType.hasPrefix("text/") { return true }
        switch mimeType {
        case "application/json", "application/xml", "application/javascript",
             "application/x-yaml", "application/yaml", "application/toml",
             "application/rss+xml", "application/atom+xml":
            return true
        default:
            if mimeType.hasSuffix("+json") || mimeType.hasSuffix("+xml") { return true }
            if mimeType.isEmpty {
                return looksLikeHTML(String(decoding: body.prefix(512), as: UTF8.self))
            }
            return false
        }
    }

    private static func looksLikeHTML(_ text: String) -> Bool {
        let head = text.prefix(512).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<!doctype html") || head.contains("<html") || head.contains("<body")
    }

    private static func parseContentType(_ value: String) -> (mimeType: String, charset: String?) {
        let parts = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let mime = parts.first?.lowercased() ?? ""
        var charset: String?
        for param in parts.dropFirst() {
            let low = param.lowercased()
            if low.hasPrefix("charset=") {
                let raw = String(param.dropFirst("charset=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if !raw.isEmpty { charset = raw }
            }
        }
        return (mime, charset)
    }
}

/// Local-first public webpage fetcher with proxy-aware SSRF protection, dedicated site parsers
/// (WeChat, X/Twitter via FxTwitter, GitHub API, arXiv, Xiaohongshu, Xiaoyuzhou), GB18030 decoding,
/// and HTML-to-Markdown extraction.
public actor WebLocalPageFetcher {
    public typealias Downloader = @Sendable (URL, [String: String]) async throws -> LocalHTTPDownload

    public static let shared = WebLocalPageFetcher()

    private static let maxPageBytes = 5 * 1024 * 1024
    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let defaultAccept = "text/html,application/xhtml+xml,application/xml;q=0.9,text/markdown;q=0.8,text/plain;q=0.7,*/*;q=0.5"
    private static let defaultAcceptLanguage = "zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7"
    private static let maxETagEntries = 32

    private let download: Downloader
    private var githubETagCache: [String: LocalWebPage] = [:]
    private var githubETagOrder: [String] = []

    public init(policy: PublicFetchPolicy = .shared,
                transfer: any PublicFetchTransferring = SystemFetchTransfer(),
                proxyResolver: any PublicFetchProxyResolving = SystemProxyResolver()) {
        self.download = { url, extraHeaders in
            try await Self.liveDownload(url: url, extraHeaders: extraHeaders,
                                        policy: policy, transfer: transfer, proxyResolver: proxyResolver)
        }
    }

    public init(downloader: @escaping Downloader) {
        self.download = downloader
    }

    public func fetch(url rawURL: String) async throws -> LocalWebFetchOutcome {
        guard let url = WebPageImageService.publicURL(rawURL), let host = url.host?.lowercased() else {
            return .fallbackNeeded(fallback: nil, reason: "invalid public URL")
        }
        let normalizedHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host

        // 1. Dedicated site parsers.
        switch normalizedHost {
        case "x.com", "twitter.com", "mobile.twitter.com", "m.twitter.com",
             "fxtwitter.com", "api.fxtwitter.com", "vxtwitter.com", "api.vxtwitter.com",
             "fixupx.com", "fixvx.com", "twittpr.com", "nitter.net", "xcancel.com",
             "publish.twitter.com":
            if let page = try await fetchXThreadOrStatus(url: url) {
                return .ok(page)
            }
        case "github.com":
            if let page = try await fetchGitHub(url: url) {
                return .ok(page)
            }
        case "arxiv.org", "ar5iv.labs.arxiv.org", "ar5iv.org", "huggingface.co":
            if let page = try await fetchArxiv(url: url) {
                return .ok(page)
            }
        case "mp.weixin.qq.com":
            return try await fetchWeChat(url: url)
        default:
            if Self.isXiaohongshuHost(normalizedHost) {
                return try await fetchXiaohongshu(url: url)
            }
            if Self.isXiaoyuzhouHost(normalizedHost) {
                return try await fetchXiaoyuzhou(url: url)
            }
        }

        // 2. Local direct HTTP + HTML-to-Markdown extraction.
        let dl: LocalHTTPDownload
        do {
            dl = try await download(url, [:])
        } catch {
            try Self.rethrowIfCancelled(error)
            return .fallbackNeeded(fallback: nil, reason: error.localizedDescription)
        }

        if dl.status >= 400 {
            return .fallbackNeeded(fallback: nil, reason: "HTTP \(dl.status)")
        }
        if !dl.isTextual {
            return .fallbackNeeded(fallback: nil, reason: "unsupported binary content type \(dl.mimeType)")
        }
        if !dl.isHTML {
            let trimmed = dl.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return .fallbackNeeded(fallback: nil, reason: "empty textual response")
            }
            return .ok(LocalWebPage(title: url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent,
                                    finalURL: dl.finalURL, content: trimmed, source: "local-raw"))
        }

        let doc = WebHTMLMarkdownExtractor.extract(html: dl.text, baseURL: dl.finalURL)
        let page = LocalWebPage(
            title: doc.title.isEmpty ? dl.finalURL : doc.title,
            author: doc.author.isEmpty ? nil : doc.author,
            publishedAt: doc.publishedAt.isEmpty ? nil : doc.publishedAt,
            finalURL: dl.finalURL,
            content: doc.markdown,
            source: doc.parser,
            rawHTML: dl.text
        )
        if WebHTMLMarkdownExtractor.looksBlockedOrThin(title: doc.title, content: doc.markdown) {
            return .fallbackNeeded(
                fallback: doc.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : page,
                reason: "local extraction returned blocked or thin content (\(doc.markdown.count) chars)"
            )
        }
        return .ok(page)
    }

    // MARK: - Xiaohongshu (xiaohongshu.com / xhslink.*)

    static func isXiaohongshuHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == "xiaohongshu.com" || host.hasSuffix(".xiaohongshu.com") {
            return true
        }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2,
              labels[labels.count - 2] == "xhslink",
              let tld = labels.last,
              (2...10).contains(tld.count),
              tld.unicodeScalars.allSatisfy({ ($0.value >= 97 && $0.value <= 122) }) else {
            return false
        }
        return true
    }

    static func isXiaoyuzhouHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host == "xiaoyuzhoufm.com" || host.hasSuffix(".xiaoyuzhoufm.com")
    }

    private func fetchXiaohongshu(url: URL) async throws -> LocalWebFetchOutcome {
        let dl: LocalHTTPDownload
        do {
            // GET (never HEAD) preserves short-link redirects to the full URL carrying xsec_token,
            // which allows anonymous access to window.__INITIAL_STATE__ without login cookies.
            dl = try await download(url, ["Referer": "https://www.xiaohongshu.com/"])
        } catch {
            try Self.rethrowIfCancelled(error)
            return .fallbackNeeded(fallback: nil, reason: error.localizedDescription)
        }
        if dl.status >= 400 || !dl.isHTML {
            return .fallbackNeeded(fallback: nil, reason: "HTTP \(dl.status)")
        }

        if let page = Self.parseXiaohongshuHTML(dl.text, finalURL: dl.finalURL) {
            return .ok(page)
        }

        let doc = WebHTMLMarkdownExtractor.extract(html: dl.text, baseURL: dl.finalURL)
        let page = LocalWebPage(
            title: doc.title.isEmpty ? dl.finalURL : doc.title,
            author: doc.author.isEmpty ? nil : doc.author,
            publishedAt: doc.publishedAt.isEmpty ? nil : doc.publishedAt,
            finalURL: dl.finalURL,
            content: doc.markdown,
            source: doc.parser,
            rawHTML: dl.text
        )
        if WebHTMLMarkdownExtractor.looksBlockedOrThin(title: doc.title, content: doc.markdown) {
            return .fallbackNeeded(
                fallback: doc.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : page,
                reason: "xiaohongshu extraction returned empty state or blocked content"
            )
        }
        return .ok(page)
    }

    static func parseXiaohongshuHTML(_ html: String, finalURL: String) -> LocalWebPage? {
        guard let rawState = extractAssignedJSObject(in: html, marker: "window.__INITIAL_STATE__") else {
            return nil
        }
        let sanitized = sanitizeJSUndefinedToNull(rawState)
        guard let data = sanitized.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let noteSection = root["note"] as? [String: Any],
              let noteMap = noteSection["noteDetailMap"] as? [String: Any],
              !noteMap.isEmpty else {
            return nil
        }

        let noteID = extractXiaohongshuNoteID(from: finalURL)
        var noteInfo: [String: Any]?
        if let noteID {
            for (key, value) in noteMap where key == noteID || key.contains(noteID) {
                if let entry = value as? [String: Any], let note = entry["note"] as? [String: Any], !note.isEmpty {
                    noteInfo = note
                    break
                }
            }
        }
        if noteInfo == nil {
            for key in noteMap.keys.sorted() {
                if let entry = noteMap[key] as? [String: Any], let note = entry["note"] as? [String: Any], !note.isEmpty {
                    noteInfo = note
                    break
                }
            }
        }
        guard let note = noteInfo else { return nil }

        let rawTitle = (note["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (note["desc"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = ((note["user"] as? [String: Any])?["nickname"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let noteType = (note["type"] as? String ?? "").lowercased()

        let publishedAt: String? = {
            let numeric: Double?
            if let v = note["time"] as? Int64 { numeric = Double(v) }
            else if let v = note["time"] as? Int { numeric = Double(v) }
            else if let v = note["time"] as? Double { numeric = v }
            else if let s = note["time"] as? String, let v = Double(s) { numeric = v }
            else { numeric = nil }
            guard let ts = numeric, ts > 0 else { return nil }
            let seconds = ts > 1_000_000_000_000 ? ts / 1000.0 : ts
            return iso8601UTC(Date(timeIntervalSince1970: seconds))
        }()

        var images: [String] = []
        if let imageList = note["imageList"] as? [[String: Any]] {
            for item in imageList {
                var imgURL = (item["urlDefault"] as? String) ?? (item["url"] as? String) ?? ""
                imgURL = imgURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !imgURL.isEmpty else { continue }
                if imgURL.hasPrefix("//") { imgURL = "https:" + imgURL }
                if let range = imgURL.range(of: "?imageView2") {
                    imgURL = String(imgURL[..<range.lowerBound])
                }
                guard imgURL.hasPrefix("https://") || imgURL.hasPrefix("http://") else { continue }
                if !images.contains(imgURL) {
                    images.append(imgURL)
                }
            }
        }

        guard !rawTitle.isEmpty || !desc.isEmpty || !images.isEmpty else {
            return nil
        }

        let title: String
        if !rawTitle.isEmpty {
            title = rawTitle
        } else if let firstLine = desc.split(whereSeparator: \.isNewline).first {
            title = String(firstLine.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            title = finalURL
        }

        var parts: [String] = []
        if !title.isEmpty && title != finalURL {
            parts.append("# \(title)")
        }
        var metaLines: [String] = []
        if !author.isEmpty { metaLines.append("**作者**: \(author)") }
        if noteType == "video" { metaLines.append("**类型**: 视频笔记") }
        if !metaLines.isEmpty {
            parts.append(metaLines.joined(separator: " · "))
        }
        if !desc.isEmpty {
            parts.append(desc)
        }
        if !images.isEmpty {
            let imageMarkdown = images.enumerated().map { idx, imgURL in
                "![图片 \(idx + 1)](\(imgURL))"
            }.joined(separator: "\n")
            parts.append(imageMarkdown)
        }

        return LocalWebPage(
            title: title.isEmpty ? finalURL : title,
            author: author.isEmpty ? nil : author,
            publishedAt: publishedAt,
            finalURL: finalURL,
            content: parts.joined(separator: "\n\n"),
            source: "xiaohongshu",
            rawHTML: html
        )
    }

    private static func extractXiaohongshuNoteID(from rawURL: String) -> String? {
        if let regex = try? NSRegularExpression(
            pattern: #"xiaohongshu\.com/(?:explore|discovery/item)/([a-f0-9]+)"#,
            options: [.caseInsensitive]
        ),
           let match = regex.firstMatch(in: rawURL, range: NSRange(rawURL.startIndex..<rawURL.endIndex, in: rawURL)),
           let range = Range(match.range(at: 1), in: rawURL) {
            return String(rawURL[range])
        }
        if let regex = try? NSRegularExpression(pattern: #"noteId=([a-f0-9]+)"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: rawURL, range: NSRange(rawURL.startIndex..<rawURL.endIndex, in: rawURL)),
           let range = Range(match.range(at: 1), in: rawURL) {
            return String(rawURL[range])
        }
        return nil
    }

    static func extractAssignedJSObject(in html: String, marker: String) -> String? {
        guard let markerRange = html.range(of: marker) else { return nil }
        var cursor = markerRange.upperBound
        while cursor < html.endIndex, html[cursor].isWhitespace {
            cursor = html.index(after: cursor)
        }
        guard cursor < html.endIndex, html[cursor] == "=" else { return nil }
        cursor = html.index(after: cursor)
        while cursor < html.endIndex, html[cursor].isWhitespace {
            cursor = html.index(after: cursor)
        }
        guard cursor < html.endIndex, html[cursor] == "{" else { return nil }

        let start = cursor
        var depth = 0
        var quote: Character? = nil
        var escaped = false

        while cursor < html.endIndex {
            let ch = html[cursor]
            if let q = quote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == q {
                    quote = nil
                }
            } else {
                if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(html[start...cursor])
                    }
                }
            }
            cursor = html.index(after: cursor)
        }
        return nil
    }

    /// Replaces bare JS `undefined` tokens with JSON `null` while leaving string literals untouched.
    static func sanitizeJSUndefinedToNull(_ raw: String) -> String {
        let chars = Array(raw)
        var out = ""
        out.reserveCapacity(raw.count)
        var i = 0
        var inString = false
        var escaped = false

        func isIdentChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "$"
        }

        let target: [Character] = Array("undefined")
        while i < chars.count {
            let ch = chars[i]
            if inString {
                out.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if ch == "\"" {
                inString = true
                out.append(ch)
                i += 1
                continue
            }
            if ch == "u", i + target.count <= chars.count {
                let prevIsIdent = i > 0 && isIdentChar(chars[i - 1])
                let nextIsIdent = (i + target.count < chars.count) && isIdentChar(chars[i + target.count])
                if !prevIsIdent && !nextIsIdent {
                    var matched = true
                    for j in 0..<target.count where chars[i + j] != target[j] {
                        matched = false
                        break
                    }
                    if matched {
                        out.append("null")
                        i += target.count
                        continue
                    }
                }
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    // MARK: - Xiaoyuzhou Podcast (xiaoyuzhoufm.com)

    private func fetchXiaoyuzhou(url: URL) async throws -> LocalWebFetchOutcome {
        let dl: LocalHTTPDownload
        do {
            dl = try await download(url, [:])
        } catch {
            try Self.rethrowIfCancelled(error)
            return .fallbackNeeded(fallback: nil, reason: error.localizedDescription)
        }
        if dl.status >= 400 || !dl.isHTML {
            return .fallbackNeeded(fallback: nil, reason: "HTTP \(dl.status)")
        }

        if let page = Self.parseXiaoyuzhouHTML(dl.text, finalURL: dl.finalURL) {
            return .ok(page)
        }

        let doc = WebHTMLMarkdownExtractor.extract(html: dl.text, baseURL: dl.finalURL)
        let page = LocalWebPage(
            title: doc.title.isEmpty ? dl.finalURL : doc.title,
            author: doc.author.isEmpty ? nil : doc.author,
            publishedAt: doc.publishedAt.isEmpty ? nil : doc.publishedAt,
            finalURL: dl.finalURL,
            content: doc.markdown,
            source: doc.parser,
            rawHTML: dl.text
        )
        if WebHTMLMarkdownExtractor.looksBlockedOrThin(title: doc.title, content: doc.markdown) {
            return .fallbackNeeded(
                fallback: doc.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : page,
                reason: "xiaoyuzhou extraction returned missing episode data or thin content"
            )
        }
        return .ok(page)
    }

    static func parseXiaoyuzhouHTML(_ html: String, finalURL: String) -> LocalWebPage? {
        guard let regex = try? NSRegularExpression(
            pattern: #"<script[^>]*\bid=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)</script>"#,
            options: [.caseInsensitive]
        ),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let jsonText = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let episode = pageProps["episode"] as? [String: Any] else {
            return nil
        }

        let title = (episode["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let podcast = episode["podcast"] as? [String: Any]
        let podcastTitle = (podcast?["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pubDate = (episode["pubDate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let audioURL = ((episode["enclosure"] as? [String: Any])?["url"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let coverURL = (((episode["image"] as? [String: Any])?["picUrl"] as? String)
            ?? ((podcast?["image"] as? [String: Any])?["picUrl"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let durationSeconds: Int? = {
            if let v = episode["duration"] as? Int, v > 0 { return v }
            if let v = episode["duration"] as? Double, v > 0 { return Int(v) }
            return nil
        }()

        let rawShownotes = (episode["shownotes"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDescription = (episode["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shownotesMarkdown: String = {
            if !rawShownotes.isEmpty {
                if rawShownotes.contains("<") {
                    let extracted = WebHTMLMarkdownExtractor.extract(
                        html: "<html><body><article>\(rawShownotes)</article></body></html>",
                        baseURL: finalURL
                    ).markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !extracted.isEmpty { return extracted }
                }
                return rawShownotes
            }
            return rawDescription
        }()

        guard !title.isEmpty || !shownotesMarkdown.isEmpty else {
            return nil
        }

        var parts: [String] = []
        if !title.isEmpty {
            parts.append("# \(title)")
        }
        var metaLines: [String] = []
        if !podcastTitle.isEmpty { metaLines.append("**播客**: \(podcastTitle)") }
        if let seconds = durationSeconds {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            let s = seconds % 60
            let formatted = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
            metaLines.append("**时长**: \(formatted)")
        }
        if audioURL.hasPrefix("https://") || audioURL.hasPrefix("http://") {
            metaLines.append("**音频**: \(audioURL)")
        }
        if !metaLines.isEmpty {
            parts.append(metaLines.joined(separator: "\n"))
        }
        if coverURL.hasPrefix("https://") || coverURL.hasPrefix("http://") {
            parts.append("![cover](\(coverURL))")
        }
        if !shownotesMarkdown.isEmpty {
            parts.append("## Shownotes\n\n\(shownotesMarkdown)")
        }

        return LocalWebPage(
            title: title.isEmpty ? finalURL : title,
            author: podcastTitle.isEmpty ? nil : podcastTitle,
            publishedAt: pubDate.isEmpty ? nil : pubDate,
            finalURL: finalURL,
            content: parts.joined(separator: "\n\n"),
            source: "xiaoyuzhou",
            rawHTML: html
        )
    }

    // MARK: - WeChat Official Accounts (mp.weixin.qq.com)

    private func fetchWeChat(url: URL) async throws -> LocalWebFetchOutcome {
        let dl: LocalHTTPDownload
        do {
            dl = try await download(url, [:])
        } catch {
            try Self.rethrowIfCancelled(error)
            return .fallbackNeeded(fallback: nil, reason: error.localizedDescription)
        }
        if dl.status >= 400 || !dl.isHTML {
            return .fallbackNeeded(fallback: nil, reason: "HTTP \(dl.status)")
        }

        var doc = WebHTMLMarkdownExtractor.extract(html: dl.text, baseURL: dl.finalURL)
        if doc.title.isEmpty {
            doc.title = Self.unescapeBasicEntities(Self.extractJSVar(in: dl.text, name: "msg_title"))
        }
        if doc.author.isEmpty {
            doc.author = Self.unescapeBasicEntities(Self.extractJSVar(in: dl.text, name: "nickname"))
        }
        if doc.publishedAt.isEmpty {
            let ct = Self.extractJSVar(in: dl.text, name: "ct")
            if let seconds = Int64(ct), seconds > 0 {
                doc.publishedAt = Self.iso8601UTC(Date(timeIntervalSince1970: TimeInterval(seconds)))
            }
        }
        var content = doc.markdown
        if !doc.coverImage.isEmpty,
           (doc.coverImage.hasPrefix("https://") || doc.coverImage.hasPrefix("http://")),
           !content.isEmpty,
           !content.contains(doc.coverImage) {
            content = "![cover](\(doc.coverImage))\n\n" + content
        }
        let page = LocalWebPage(
            title: doc.title.isEmpty ? dl.finalURL : doc.title,
            author: doc.author.isEmpty ? nil : doc.author,
            publishedAt: doc.publishedAt.isEmpty ? nil : doc.publishedAt,
            finalURL: dl.finalURL,
            content: content,
            source: "wechat",
            rawHTML: dl.text
        )
        if WebHTMLMarkdownExtractor.looksBlockedOrThin(title: doc.title, content: doc.markdown) {
            return .fallbackNeeded(
                fallback: doc.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : page,
                reason: "wechat extraction returned blocked or thin content (\(doc.markdown.count) chars)"
            )
        }
        return .ok(page)
    }

    static func extractJSVar(in text: String, name: String) -> String {
        let needle = "var \(name)"
        guard let range = text.range(of: needle) else { return "" }
        var rest = text[range.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == "=" else { return "" }
        rest = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return "" }
        rest = rest.dropFirst()
        guard let end = rest.firstIndex(of: quote) else { return "" }
        return String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - X / Twitter (Full Thread via Syndication + x.com HTML, with FxTwitter Supplement & Fallback)

    private func fetchXThreadOrStatus(url: URL) async throws -> LocalWebPage? {
        guard let target = WebXThreadReader.parseTarget(url: url) else {
            return nil
        }
        let downloader = self.download
        if let threadPage = try await WebXThreadReader.fetch(
            url: url,
            download: downloader,
            fxSupplement: { handle, id in
                try await Self.fetchFxTwitterBodyText(handle: handle, id: id, download: downloader)
            }
        ) {
            return threadPage
        }
        return try await fetchXStatusViaFxTwitter(handle: target.handle, id: target.id)
    }

    private static func fetchFxTwitterBodyText(handle: String, id: String, download: Downloader) async throws -> String? {
        let candidates = [
            URL(string: "https://api.fxtwitter.com/\(handle)/status/\(id)"),
            URL(string: "https://api.fxtwitter.com/2/status/\(id)"),
        ].compactMap { $0 }

        for apiURL in candidates {
            let dl: LocalHTTPDownload
            do {
                dl = try await download(apiURL, ["Accept": "application/json"])
            } catch {
                try rethrowIfCancelled(error)
                continue
            }
            guard dl.status < 400,
                  let root = try? JSONDecoder().decode(JSONValue.self, from: dl.body),
                  let status = root["tweet"] ?? root["status"],
                  case .object = status else { continue }
            if let article = status["article"], case .object = article,
               let rendered = WebXArticleRenderer.renderArticle(article) {
                return rendered
            }
            let text = status["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { return text }
        }
        return nil
    }

    private func fetchXStatusViaFxTwitter(handle: String, id: String) async throws -> LocalWebPage? {
        // 1. Prefer FxTwitter v2 thread endpoint so full author self-threads are preserved when Syndication is unavailable.
        if let threadURL = URL(string: "https://api.fxtwitter.com/2/thread/\(id)") {
            do {
                let dl = try await download(threadURL, ["Accept": "application/json"])
                if dl.status < 400,
                   let root = try? JSONDecoder().decode(JSONValue.self, from: dl.body),
                   let status = root["status"], case .object = status {
                    let threadItems = (root["thread"]?.arrayValue ?? []).filter {
                        if case .object = $0 { return true }
                        return false
                    }
                    if let page = renderFxTwitterConversation(status: status, thread: threadItems, fallbackHandle: handle, fallbackID: id) {
                        return page
                    }
                }
            } catch {
                try Self.rethrowIfCancelled(error)
            }
        }

        // 2. Fall back to v1 /{handle}/status/{id} endpoint.
        guard let apiURL = URL(string: "https://api.fxtwitter.com/\(handle)/status/\(id)") else {
            return nil
        }
        let dl: LocalHTTPDownload
        do {
            dl = try await download(apiURL, ["Accept": "application/json"])
        } catch {
            try Self.rethrowIfCancelled(error)
            return nil
        }
        guard dl.status < 400,
              let root = try? JSONDecoder().decode(JSONValue.self, from: dl.body),
              let status = root["tweet"] ?? root["status"],
              case .object = status else { return nil }
        return renderFxTwitterConversation(status: status, thread: [], fallbackHandle: handle, fallbackID: id)
    }

    private func renderFxTwitterConversation(status: JSONValue, thread: [JSONValue],
                                             fallbackHandle: String, fallbackID: String) -> LocalWebPage? {
        let authorObj = status["author"]
        let authorName = authorObj?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let screenName = authorObj?["screen_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let authorID = authorObj?["id"]?.stringValue ?? ""
        let canonicalHandle = screenName.isEmpty ? fallbackHandle : screenName
        let author: String
        if !authorName.isEmpty && !screenName.isEmpty {
            author = "\(authorName) (@\(screenName))"
        } else if !screenName.isEmpty {
            author = "@\(screenName)"
        } else {
            author = authorName
        }

        // Keep only the author's own thread posts when v2 thread array is present.
        let ownThread: [JSONValue]
        if thread.count > 1 {
            let filtered = thread.filter { item in
                if !authorID.isEmpty, let itemID = item["author"]?["id"]?.stringValue {
                    return itemID == authorID
                }
                if !screenName.isEmpty, let itemHandle = item["author"]?["screen_name"]?.stringValue {
                    return itemHandle.caseInsensitiveCompare(screenName) == .orderedSame
                }
                return true
            }
            ownThread = filtered.isEmpty ? [status] : filtered
        } else {
            ownThread = [status]
        }

        var out = ""
        var title: String
        if let article = status["article"], case .object = article,
           let renderedArticle = WebXArticleRenderer.renderArticle(article) {
            let articleTitle = article["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = articleTitle.isEmpty ? (author.isEmpty ? "X Article \(fallbackID)" : "Article by \(author)") : articleTitle
            out += "\(renderedArticle)\n\n"
        } else {
            if ownThread.count > 1 {
                title = author.isEmpty ? "X Thread (\(ownThread.count) posts)" : "Thread by \(author) (\(ownThread.count) posts)"
            } else {
                title = author.isEmpty ? "X Post \(fallbackID)" : "Post by \(author)"
            }
            for (idx, post) in ownThread.enumerated() {
                if ownThread.count > 1 {
                    let postID = post["id"]?.stringValue ?? "\(idx + 1)"
                    out += "### \(idx + 1). \(postID)\n\n"
                }
                if let text = post["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    out += "\(text)\n\n"
                }
                if let quote = post["quote"], case .object = quote,
                   let qText = quote["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !qText.isEmpty {
                    let qAuthor = quote["author"]?["screen_name"]?.stringValue ?? ""
                    out += "> **Quoted @\(qAuthor)**: \(qText.replacingOccurrences(of: "\n", with: "\n> "))\n"
                    if let qURL = quote["url"]?.stringValue, !qURL.isEmpty {
                        out += "> Source: \(qURL)\n\n"
                    } else {
                        out += "\n"
                    }
                }
                let mediaLines = WebXArticleRenderer.renderPostMedia(post["media"])
                if !mediaLines.isEmpty {
                    out += mediaLines.joined(separator: "\n") + "\n\n"
                }
            }
        }

        let likes = Self.jsonInt(status["likes"]) ?? 0
        let retweets = Self.jsonInt(status["retweets"]) ?? 0
        let replies = Self.jsonInt(status["replies"]) ?? 0
        let views = Self.jsonInt(status["views"])
        if likes > 0 || retweets > 0 || replies > 0 || (views ?? 0) > 0 || status["likes"] != nil {
            var metrics = "Metrics: \(likes) likes, \(retweets) retweets, \(replies) replies"
            if let views, views > 0 {
                metrics += ", \(views) views"
            }
            out += metrics
        }

        let content = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        let finalURL = status["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedURL = (finalURL?.isEmpty == false ? finalURL! : "https://x.com/\(canonicalHandle)/status/\(fallbackID)")
        return LocalWebPage(
            title: title,
            author: author.isEmpty ? nil : author,
            publishedAt: Self.parseTwitterDate(status["created_at"]?.stringValue),
            finalURL: resolvedURL,
            content: content,
            source: "fxtwitter"
        )
    }

    private static func jsonInt(_ value: JSONValue?) -> Int? {
        guard let n = value?.numberValue, n.isFinite else { return nil }
        return Int(n)
    }

    private static func parseTwitterDate(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if let iso = ISO8601DateFormatter().date(from: trimmed) {
            return iso8601UTC(iso)
        }
        let formats = ["EEE MMM dd HH:mm:ss Z yyyy", "EEE, dd MMM yyyy HH:mm:ss Z"]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return iso8601UTC(date)
            }
        }
        return nil
    }

    // MARK: - GitHub Structured API (Issue / PR / Blob with #L10-L40 / Release)

    private func fetchGitHub(url: URL) async throws -> LocalWebPage? {
        let parts = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).split(separator: "/").map(String.init)
        guard parts.count >= 4 else { return nil }
        let owner = parts[0], repo = parts[1], kind = parts[2]
        var headers = [
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28"
        ]
        let cacheKey = "gh:\(url.scheme ?? "https")://\(url.host ?? "github.com")\(url.path)"
        let cached = githubETagCache[cacheKey]
        if let etag = cached?.etag, !etag.isEmpty {
            headers["If-None-Match"] = etag
        }

        switch kind {
        case "issues", "pull":
            let num = parts[3]
            guard Self.isASCIIUnsignedInt(num),
                  let apiURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/issues/\(num)") else {
                return nil
            }
            let dl: LocalHTTPDownload
            do {
                dl = try await download(apiURL, headers)
            } catch {
                try Self.rethrowIfCancelled(error)
                return nil
            }
            if dl.status == 304, let cached {
                return cached
            }
            guard dl.status < 400 else { return nil }

            struct IssueResponse: Decodable {
                struct User: Decodable { let login: String? }
                struct Label: Decodable { let name: String? }
                let title: String?
                let state: String?
                let body: String?
                let created_at: String?
                let html_url: String?
                let user: User?
                let labels: [Label]?
                let comments: Int?
            }
            guard let item = try? JSONDecoder().decode(IssueResponse.self, from: dl.body) else { return nil }
            let title = item.title ?? "#\(num)"
            let login = item.user?.login ?? ""
            var out = "# \(title) (#\(num))\n\n"
            out += "- **Repository**: \(owner)/\(repo)\n"
            if let state = item.state, !state.isEmpty { out += "- **State**: \(state)\n" }
            if !login.isEmpty { out += "- **Author**: @\(login)\n" }
            let labelNames = (item.labels ?? []).compactMap(\.name).filter { !$0.isEmpty }
            if !labelNames.isEmpty {
                out += "- **Labels**: \(labelNames.joined(separator: ", "))\n"
            }
            out += "\n"
            if let body = item.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
                out += "\(body)\n"
            }

            if (item.comments ?? 0) > 0,
               let commentsURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/issues/\(num)/comments?per_page=15") {
                let cHeaders = [
                    "Accept": "application/vnd.github+json",
                    "X-GitHub-Api-Version": "2022-11-28"
                ]
                if let cdl = try? await download(commentsURL, cHeaders), cdl.status == 200 {
                    struct Comment: Decodable {
                        struct User: Decodable { let login: String? }
                        let user: User?
                        let created_at: String?
                        let body: String?
                    }
                    if let comments = try? JSONDecoder().decode([Comment].self, from: cdl.body), !comments.isEmpty {
                        out += "\n## Comments\n\n"
                        for c in comments {
                            let cUser = c.user?.login ?? "unknown"
                            let cDate = c.created_at ?? ""
                            let cBody = c.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            out += "### @\(cUser) (\(cDate))\n\n\(cBody)\n\n"
                        }
                    }
                }
            }

            let page = LocalWebPage(
                title: "\(title) · \(owner)/\(repo)#\(num)",
                author: login.isEmpty ? nil : login,
                publishedAt: item.created_at,
                finalURL: item.html_url?.isEmpty == false ? item.html_url! : url.absoluteString,
                content: out.trimmingCharacters(in: .whitespacesAndNewlines),
                source: "github-api",
                etag: dl.etag
            )
            storeGitHubETag(page, for: cacheKey)
            return page

        case "blob":
            guard parts.count >= 5 else { return nil }
            let ref = parts[3]
            let filePath = parts.dropFirst(4).joined(separator: "/")
            var components = URLComponents(string: "https://api.github.com/repos/\(owner)/\(repo)/contents/\(filePath)")
            components?.queryItems = [URLQueryItem(name: "ref", value: ref)]
            guard let apiURL = components?.url else { return nil }

            let dl: LocalHTTPDownload
            do {
                dl = try await download(apiURL, headers)
            } catch {
                try Self.rethrowIfCancelled(error)
                return nil
            }
            var fullText: String
            var etag = dl.etag
            if dl.status == 304, let cached {
                fullText = cached.content
                etag = cached.etag
            } else if dl.status == 200 {
                struct FileResponse: Decodable {
                    let encoding: String?
                    let content: String?
                }
                guard let file = try? JSONDecoder().decode(FileResponse.self, from: dl.body),
                      file.encoding == "base64",
                      let rawBase64 = file.content,
                      let decoded = Data(base64Encoded: rawBase64, options: .ignoreUnknownCharacters) else {
                    return nil
                }
                fullText = String(decoding: decoded, as: UTF8.self)
                let basePage = LocalWebPage(
                    title: "\(owner)/\(repo): \(filePath) (\(ref))",
                    finalURL: url.absoluteString,
                    content: fullText,
                    source: "github-api",
                    etag: etag
                )
                storeGitHubETag(basePage, for: cacheKey)
            } else {
                return nil
            }

            if let fragment = url.fragment, !fragment.isEmpty,
               let sliced = Self.sliceLineRange(fullText, fragment: fragment) {
                fullText = sliced
            }
            return LocalWebPage(
                title: "\(owner)/\(repo): \(filePath) (\(ref))",
                finalURL: url.absoluteString,
                content: fullText,
                source: "github-api",
                etag: etag
            )

        case "releases":
            guard parts.count >= 5, parts[3] == "tag" else { return nil }
            let tag = parts.dropFirst(4).joined(separator: "/")
            let escapedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
            guard let apiURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/tags/\(escapedTag)") else {
                return nil
            }
            let dl: LocalHTTPDownload
            do {
                dl = try await download(apiURL, headers)
            } catch {
                try Self.rethrowIfCancelled(error)
                return nil
            }
            if dl.status == 304, let cached { return cached }
            guard dl.status < 400 else { return nil }

            struct ReleaseResponse: Decodable {
                let name: String?
                let tag_name: String?
                let body: String?
                let published_at: String?
                let html_url: String?
            }
            guard let rel = try? JSONDecoder().decode(ReleaseResponse.self, from: dl.body) else { return nil }
            let tagName = rel.tag_name ?? tag
            let name = (rel.name?.isEmpty == false ? rel.name! : tagName)
            let body = rel.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let page = LocalWebPage(
                title: "\(name) · \(owner)/\(repo)",
                publishedAt: rel.published_at,
                finalURL: rel.html_url?.isEmpty == false ? rel.html_url! : url.absoluteString,
                content: "# \(name) (\(tagName))\n\n\(body)".trimmingCharacters(in: .whitespacesAndNewlines),
                source: "github-api",
                etag: dl.etag
            )
            storeGitHubETag(page, for: cacheKey)
            return page

        default:
            return nil
        }
    }

    private func storeGitHubETag(_ page: LocalWebPage, for key: String) {
        guard let etag = page.etag, !etag.isEmpty else { return }
        if githubETagCache[key] == nil { githubETagOrder.append(key) }
        githubETagCache[key] = page
        while githubETagOrder.count > Self.maxETagEntries {
            let oldest = githubETagOrder.removeFirst()
            githubETagCache.removeValue(forKey: oldest)
        }
    }

    static func sliceLineRange(_ text: String, fragment: String) -> String? {
        let frag = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard frag.hasPrefix("L") else { return nil }
        let rest = String(frag.dropFirst())
        let parts = rest.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let startStr = String(parts[0])
        guard isASCIIUnsignedInt(startStr), let start = Int(startStr), start >= 1 else { return nil }
        var end = start
        if parts.count == 2 {
            var endStr = String(parts[1])
            if endStr.hasPrefix("L") { endStr.removeFirst() }
            guard isASCIIUnsignedInt(endStr), let parsedEnd = Int(endStr) else { return nil }
            if parsedEnd >= start { end = parsedEnd }
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard start <= lines.count else { return nil }
        end = min(end, lines.count)
        return (start...end).map { "\($0): \(lines[$0 - 1])" }.joined(separator: "\n")
    }

    // MARK: - arXiv / ar5iv / HuggingFace Papers (LaTeXML HTML preferred, ar5iv backup, Atom API fallback)

    static func parseArxivID(url: URL) -> String? {
        guard let rawHost = url.host?.lowercased() else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        if host == "huggingface.co" {
            let trimmed = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard trimmed.hasPrefix("papers/") else { return nil }
            let rest = String(trimmed.dropFirst("papers/".count))
            let firstSegment = rest.split(separator: "/").first.map(String.init) ?? ""
            return isValidModernArxivID(firstSegment) ? firstSegment : nil
        }
        guard host == "arxiv.org" || host == "ar5iv.labs.arxiv.org" || host == "ar5iv.org" else {
            return nil
        }
        return parseArxivID(url.path)
    }

    static func parseArxivID(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var rest: String
        if trimmed.hasPrefix("abs/") {
            rest = String(trimmed.dropFirst(4))
        } else if trimmed.hasPrefix("pdf/") {
            rest = String(trimmed.dropFirst(4))
        } else if trimmed.hasPrefix("html/") {
            rest = String(trimmed.dropFirst(5))
        } else {
            return nil
        }
        if rest.hasSuffix(".pdf") { rest = String(rest.dropLast(4)) }
        guard !rest.isEmpty, !rest.contains(" ") else { return nil }

        // New-style: YYMM.NNNNN[vN] (allow trailing path segments like /index.html)
        let firstSeg = rest.split(separator: "/").first.map(String.init) ?? rest
        if isValidModernArxivID(firstSeg) {
            return firstSeg
        }

        // Old-style: archive[.Class]/YYMMNNN[vN] (e.g. hep-th/9901001v2 or math.GT/0309136)
        let segs = rest.split(separator: "/").map(String.init)
        if segs.count >= 2 {
            let archive = segs[0]
            let numPart = segs[1]
            let archiveOK = !archive.isEmpty && archive.unicodeScalars.allSatisfy {
                ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) || $0.value == 45 || $0.value == 46
            }
            if archiveOK {
                let base: String
                if let vIdx = numPart.firstIndex(of: "v") {
                    let ver = String(numPart[numPart.index(after: vIdx)...])
                    guard isASCIIUnsignedInt(ver) else { return nil }
                    base = String(numPart[..<vIdx])
                } else {
                    base = numPart
                }
                if base.count == 7 && isASCIIUnsignedInt(base) {
                    return "\(archive)/\(numPart)"
                }
            }
        }
        return nil
    }

    private static func isValidModernArxivID(_ candidate: String) -> Bool {
        guard let dot = candidate.firstIndex(of: "."),
              candidate.distance(from: candidate.startIndex, to: dot) == 4,
              isASCIIUnsignedInt(String(candidate[..<dot])) else { return false }
        let after = String(candidate[candidate.index(after: dot)...])
        if let vIdx = after.firstIndex(of: "v") {
            let left = String(after[..<vIdx])
            let right = String(after[after.index(after: vIdx)...])
            return (4...5).contains(left.count) && isASCIIUnsignedInt(left) && isASCIIUnsignedInt(right)
        }
        return (4...5).contains(after.count) && isASCIIUnsignedInt(after)
    }

    private static func looksLikeLaTeXML(_ html: String) -> Bool {
        html.contains("ltx_document") || html.contains("ltx_page_main")
    }

    private func fetchArxiv(url: URL) async throws -> LocalWebPage? {
        guard let paperID = Self.parseArxivID(url: url) else { return nil }

        // Prefer official LaTeXML full HTML paper, with ar5iv.labs.arxiv.org as second-choice HTML mirror.
        let htmlCandidates: [(source: String, url: URL)] = [
            ("arxiv-html", URL(string: "https://arxiv.org/html/\(paperID)")),
            ("ar5iv-html", URL(string: "https://ar5iv.labs.arxiv.org/html/\(paperID)")),
        ].compactMap { pair in
            pair.1.map { (pair.0, $0) }
        }
        for candidate in htmlCandidates {
            do {
                let dl = try await download(candidate.url, [:])
                if dl.status == 200 && dl.isHTML && Self.looksLikeLaTeXML(dl.text) {
                    let doc = WebHTMLMarkdownExtractor.extract(html: dl.text, baseURL: dl.finalURL)
                    if !WebHTMLMarkdownExtractor.looksBlockedOrThin(title: doc.title, content: doc.markdown) {
                        return LocalWebPage(
                            title: doc.title.isEmpty ? "arXiv:\(paperID)" : doc.title,
                            author: doc.author.isEmpty ? nil : doc.author,
                            publishedAt: doc.publishedAt.isEmpty ? nil : doc.publishedAt,
                            finalURL: dl.finalURL,
                            content: doc.markdown,
                            source: candidate.source,
                            rawHTML: dl.text
                        )
                    }
                }
            } catch {
                try Self.rethrowIfCancelled(error)
            }
        }

        // Fallback to Atom API metadata + abstract.
        var components = URLComponents(string: "https://export.arxiv.org/api/query")
        components?.queryItems = [URLQueryItem(name: "id_list", value: paperID)]
        guard let apiURL = components?.url else { return nil }
        let dl: LocalHTTPDownload
        do {
            dl = try await download(apiURL, ["Accept": "application/atom+xml"])
        } catch {
            try Self.rethrowIfCancelled(error)
            return nil
        }
        guard dl.status < 400 else { return nil }
        let entry = Self.extractXMLTag(in: dl.text, tag: "entry")
        guard !entry.isEmpty else { return nil }
        let title = Self.extractXMLTag(in: entry, tag: "title").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let summary = Self.extractXMLTag(in: entry, tag: "summary").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let published = Self.extractXMLTag(in: entry, tag: "published")
        let authors = Self.extractXMLTags(in: entry, tag: "name")

        var out = "# \(title)\n\n"
        if !authors.isEmpty {
            out += "**Authors**: \(authors.joined(separator: ", "))\n"
        }
        out += "**arXiv**: \(paperID)\n**PDF**: https://arxiv.org/pdf/\(paperID)\n\n## Abstract\n\n\(summary)"
        return LocalWebPage(
            title: title.isEmpty ? "arXiv:\(paperID)" : title,
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            publishedAt: published.isEmpty ? nil : published,
            finalURL: "https://arxiv.org/abs/\(paperID)",
            content: out,
            source: "arxiv-api"
        )
    }

    private static func extractXMLTag(in xml: String, tag: String) -> String {
        let open = "<\(tag)"
        let close = "</\(tag)>"
        guard let start = xml.range(of: open),
              let gt = xml[start.lowerBound...].firstIndex(of: ">") else { return "" }
        let bodyStart = xml.index(after: gt)
        guard let end = xml[bodyStart...].range(of: close) else { return "" }
        return unescapeBasicEntities(String(xml[bodyStart..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func extractXMLTags(in xml: String, tag: String) -> [String] {
        let open = "<\(tag)"
        let close = "</\(tag)>"
        var out: [String] = []
        var cursor = xml.startIndex
        while let start = xml[cursor...].range(of: open),
              let gt = xml[start.lowerBound...].firstIndex(of: ">") {
            let bodyStart = xml.index(after: gt)
            guard let end = xml[bodyStart...].range(of: close) else { break }
            let val = unescapeBasicEntities(String(xml[bodyStart..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
            if !val.isEmpty { out.append(val) }
            cursor = end.upperBound
        }
        return out
    }

    // MARK: - Live HTTP Download via PublicFetchTransport

    private static func liveDownload(url: URL, extraHeaders: [String: String],
                                     policy: PublicFetchPolicy,
                                     transfer: any PublicFetchTransferring,
                                     proxyResolver: any PublicFetchProxyResolving) async throws -> LocalHTTPDownload {
        try policy.validate(url)
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(defaultAccept, forHTTPHeaderField: "Accept")
        request.setValue(defaultAcceptLanguage, forHTTPHeaderField: "Accept-Language")
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let stamp = PublicFetchStamp(
            policy: policy,
            transfer: transfer,
            proxyResolver: proxyResolver,
            maxBodyBytes: maxPageBytes,
            timeout: .seconds(12),
            maxRedirects: 8,
            acceptsCompression: true
        )
        let result = try await PublicFetchExchange.perform(request, stamp: stamp)
        let finalURL = result.response.url?.absoluteString ?? url.absoluteString
        let contentType = result.response.value(forHTTPHeaderField: "Content-Type") ?? ""
        let etag = result.response.value(forHTTPHeaderField: "ETag")
        return LocalHTTPDownload(
            finalURL: finalURL,
            status: result.response.statusCode,
            contentType: contentType,
            etag: etag,
            body: result.body
        )
    }

    // MARK: - Charset Decoding (UTF-8 / BOM / Meta / GB18030 / Latin-1)

    public static func decodeText(_ data: Data, headerCharset: String? = nil) -> String {
        guard !data.isEmpty else { return "" }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if data.starts(with: [0xFF, 0xFE]), let utf16 = String(data: data, encoding: .utf16LittleEndian) {
            return utf16.hasPrefix("\u{FEFF}") ? String(utf16.dropFirst()) : utf16
        }
        if data.starts(with: [0xFE, 0xFF]), let utf16 = String(data: data, encoding: .utf16BigEndian) {
            return utf16.hasPrefix("\u{FEFF}") ? String(utf16.dropFirst()) : utf16
        }
        var cs = (headerCharset ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cs.isEmpty {
            cs = extractMetaCharset(head: data.prefix(4096))
        }
        switch cs {
        case "", "utf-8", "utf8":
            if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
            if let gb = decodeGB18030(data) { return gb }
            return String(decoding: data, as: UTF8.self)
        case "gbk", "gb2312", "gb18030", "x-gbk", "gb_2312", "gb_2312-80":
            if let gb = decodeGB18030(data) { return gb }
            return String(decoding: data, as: UTF8.self)
        case "iso-8859-1", "latin1", "latin-1", "windows-1252", "cp1252":
            return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(cs as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let decoded = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return decoded
                }
            }
            if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
            if let gb = decodeGB18030(data) { return gb }
            return String(decoding: data, as: UTF8.self)
        }
    }

    private static func decodeGB18030(_ data: Data) -> String? {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
    }

    private static func extractMetaCharset(head: Data) -> String {
        let low = String(decoding: head, as: UTF8.self).lowercased()
        guard let range = low.range(of: "charset=") else { return "" }
        let rest = low[range.upperBound...].drop(while: { $0 == " " || $0 == "\t" || $0 == "\"" || $0 == "'" })
        var out = ""
        for ch in rest {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "_" || ch == "." {
                out.append(ch)
            } else {
                break
            }
        }
        return out
    }

    // MARK: - Helpers

    private static func isASCIIUnsignedInt(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private static func iso8601UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func unescapeBasicEntities(_ s: String) -> String {
        ChatLinkService.decode(s)
    }

    private static func rethrowIfCancelled(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        }
    }
}
