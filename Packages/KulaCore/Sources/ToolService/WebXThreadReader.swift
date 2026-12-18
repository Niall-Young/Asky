import Contracts
import Foundation

/// Pure-Swift async reader for public X (Twitter) posts, author self-reply threads,
/// quoted chains, Note Tweets, X Articles, and visible public replies over plain HTTPS
/// (adapted from nyanshiba/muse-tan's `x_thread`, MIT License).
/// Runs through `WebLocalPageFetcher.Downloader` (PublicFetchTransport) without a browser,
/// login, cookies, or API keys.
enum WebXThreadReader {
    private static let maxHops = 12
    private static let pageAttempts = 2
    private static let maxUpWalk = 100
    private static let maxProbePerBatch = 25

    struct Link: Sendable {
        let tco: String
        let url: String
    }

    struct Photo: Sendable {
        let url: String
        let width: Int?
        let height: Int?
    }

    struct QuoteStub: Sendable {
        let id: String
        var author: String
        var favoriteCount: Int?
        var text: String
        var links: [Link]
        var media: [Photo]
        var cardLinks: [String] = []
        var quoteOf: String = ""
    }

    struct Tweet: Sendable {
        let id: String
        let author: String
        let createdAt: String?
        let favoriteCount: Int?
        let text: String
        let isNote: Bool
        let isArticle: Bool
        let articleTitle: String?
        let articlePreview: String?
        var fullText: String?
        let parent: String?
        let quotes: [QuoteStub]
        var links: [Link]
        let media: [Photo]
        var cardLinks: [String] = []
    }

    private struct ThreadState {
        let startID: String
        var posts: [Tweet] = []
        var ancestors: [Tweet] = []
        var replies: [Tweet] = []
        var quoted: [QuoteStub] = []
        var excluded: Int = 0
        var startPageOK: Bool = true
        var uncompletedLongform: Int = 0
    }

    // MARK: - Regexes

    private static let restIDRegex = try! NSRegularExpression(pattern: #"\\?"rest_id\\?":\\?"(\d{19})\\?""#)
    private static let conversationRegex = try! NSRegularExpression(pattern: #"conversationthread-(\d{19})"#)
    private static let fallbackIDRegex = try! NSRegularExpression(pattern: #"\b2\d{18}\b"#)
    private static let textRegex = try! NSRegularExpression(pattern: #""text":"((?:[^"\\]|\\.)*)""#)
    private static let expandedRegex = try! NSRegularExpression(
        pattern: #""expanded_url":"((?:[^"\\]|\\.)*)"[^{}]{0,240}?"url":"((?:[^"\\]|\\.)*)""#
    )
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)
    private static let trailingTcoRegex = try! NSRegularExpression(
        pattern: #"\s*https?://t\.co/\w+\s*$"#,
        options: [.caseInsensitive]
    )
    private static let trailingEllipsisRegex = try! NSRegularExpression(pattern: #"…\s*$"#)
    private static let escapedBlocksRegex = try! NSRegularExpression(pattern: #"\\"blocks\\":\["#)
    private static let articleCodeRegex = try! NSRegularExpression(pattern: #"class="x-article-code group"#)
    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)

    // MARK: - Entry Point

    static func fetch(startID: String, download: WebLocalPageFetcher.Downloader) async throws -> LocalWebPage? {
        guard let thread = try await buildThread(startID: startID, download: download) else { return nil }
        guard let root = thread.posts.first else { return nil }
        let title: String
        if let articleTitle = root.articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !articleTitle.isEmpty {
            title = articleTitle
        } else if thread.posts.count > 1 {
            title = "Thread by @\(root.author) (\(thread.posts.count) posts)"
        } else {
            title = "Post by @\(root.author)"
        }
        let markdown = renderMarkdown(thread)
        guard !markdown.isEmpty else { return nil }
        return LocalWebPage(
            title: title,
            author: "@\(root.author)",
            publishedAt: WebXClient.parseDate(root.createdAt),
            finalURL: "https://x.com/\(root.author)/status/\(root.id)",
            content: markdown,
            source: "x-thread"
        )
    }

    // MARK: - Network Helpers

    private static func fetchPageHTML(postID: String, author: String, download: WebLocalPageFetcher.Downloader) async throws -> String {
        try Task.checkCancellation()
        guard let url = URL(string: "https://x.com/\(author)/status/\(postID)") else { return "" }
        let dl: LocalHTTPDownload
        do {
            dl = try await download(url, [
                "Accept": "text/html,application/xhtml+xml,*/*;q=0.8",
                "Accept-Language": "en"
            ])
        } catch {
            try rethrowIfCancelled(error)
            return ""
        }
        guard dl.status == 200, dl.isHTML || dl.mimeType.isEmpty,
              !WebInterstitial.isInterstitialURL(URL(string: dl.finalURL), original: url) else { return "" }
        return dl.text
    }

    // MARK: - Thread Assembly

    private static func buildThread(
        startID: String,
        download: WebLocalPageFetcher.Downloader
    ) async throws -> ThreadState? {
        var thread = ThreadState(startID: startID)
        var known: Set<String> = []
        var pages: [String: String] = [:]

        func loadPage(postID: String, author: String) async throws -> String {
            let key = "\(author)/\(postID)"
            if let cached = pages[key] { return cached }
            let html = try await fetchPageHTML(postID: postID, author: author, download: download)
            if !html.isEmpty { pages[key] = html }
            return html
        }

        // 1. Up-walk to root via in_reply_to_status_id_str.
        var cur: String? = startID
        while let id = cur, !known.contains(id), thread.posts.count < maxUpWalk {
            known.insert(id)
            guard let payload = try await WebXClient.fetchSyndication(postID: id, download: download) else {
                thread.excluded += 1
                if id == startID && thread.posts.isEmpty {
                    return nil
                }
                break
            }
            let tweet = toTweet(payload)
            thread.posts.append(tweet)
            cur = tweet.parent
        }
        guard !thread.posts.isEmpty else { return nil }
        thread.posts.sort { idLessThan($0.id, $1.id) }

        // Separate other authors on the start path from the thread author's body.
        let rootAuthor = thread.posts[0].author
        thread.ancestors = thread.posts.filter { $0.author != rootAuthor }
        if !thread.ancestors.isEmpty {
            thread.posts = thread.posts.filter { $0.author == rootAuthor }
        }
        guard !thread.posts.isEmpty else { return nil }

        // Load start page once.
        let startPost = thread.posts.first(where: { $0.id == startID })
            ?? thread.ancestors.first(where: { $0.id == startID })
        let startHTML: String
        if let startPost {
            startHTML = try await loadPage(postID: startID, author: startPost.author)
        } else {
            startHTML = ""
        }
        thread.startPageOK = !startHTML.isEmpty

        // 2. Down-walk along author's self-reply chain.
        for _ in 0..<maxHops {
            try Task.checkCancellation()
            guard let newest = thread.posts.max(by: { idLessThan($0.id, $1.id) })?.id,
                  let author = thread.posts.first?.author else { break }
            var cands: [String] = []
            for attempt in 0..<pageAttempts {
                let html = try await loadPage(postID: newest, author: author)
                cands = candidatesIn(html: html, known: known, minID: newest)
                if !cands.isEmpty || !html.isEmpty { break }
                if attempt + 1 < pageAttempts {
                    try await Task.sleep(for: .milliseconds(800))
                }
            }
            if cands.isEmpty { break }
            let added = try await probe(&thread, ids: Array(cands.prefix(maxProbePerBatch)), known: &known, download: download)
            if added == 0 { break }
        }

        // 3. Visible public replies from start page.
        if !startHTML.isEmpty {
            let extra = candidatesIn(html: startHTML, known: known, minID: "0")
            if !extra.isEmpty {
                _ = try await probe(&thread, ids: Array(extra.prefix(maxProbePerBatch)), known: &known, download: download)
            }
        }

        // 4. Complete Note Tweets & X Articles (fall back to fxtwitter when x.com HTML lacks full text).
        for i in thread.posts.indices {
            try Task.checkCancellation()
            let post = thread.posts[i]
            if post.isArticle {
                let pageHTML = try await loadPage(postID: post.id, author: post.author)
                if let full = articleFullText(html: pageHTML, title: post.articleTitle, preview: post.articlePreview) {
                    thread.posts[i].fullText = full
                } else if let supplemented = try await WebXClient.supplement(handle: post.author, id: post.id, download: download), !supplemented.isEmpty {
                    thread.posts[i].fullText = supplemented
                } else {
                    thread.uncompletedLongform += 1
                }
                continue
            }
            if !post.isNote { continue }
            let pageHTML = try await loadPage(postID: post.id, author: post.author)
            if let full = noteFullText(html: pageHTML, truncated: post.text), full.count > post.text.count {
                thread.posts[i].fullText = full
                var seen = Set(thread.posts[i].links.map(\.tco))
                for link in linksFromHTML(pageHTML) where seen.insert(link.tco).inserted {
                    thread.posts[i].links.append(link)
                }
            } else if let supplemented = try await WebXClient.supplement(handle: post.author, id: post.id, download: download),
                      supplemented.count > post.text.count {
                thread.posts[i].fullText = supplemented
            } else {
                thread.uncompletedLongform += 1
            }
        }

        thread.posts.sort { idLessThan($0.id, $1.id) }
        thread.replies.sort { idLessThan($0.id, $1.id) }

        // 5. Follow quoted posts recursively (bounded).
        let postIDs = Set(thread.posts.map(\.id))
        var info: [String: QuoteStub] = [:]
        var order: [String] = []
        for post in thread.posts {
            for var q in post.quotes {
                q.quoteOf = post.id
                if info[q.id] == nil { order.append(q.id) }
                info[q.id] = q
            }
        }
        var done: Set<String> = []
        var idx = 0
        while idx < order.count && done.count < 10 {
            try Task.checkCancellation()
            let qid = order[idx]
            idx += 1
            if done.contains(qid) { continue }
            done.insert(qid)
            if let payload = try await WebXClient.fetchSyndication(postID: qid, download: download) {
                if var entry = info[qid] {
                    if let name = payload.handle { entry.author = name }
                    if !payload.text.isEmpty { entry.text = payload.text }
                    entry.links = linksOf(payload.raw)
                    let card = unifiedCardOf(payload.raw)
                    entry.media = photosOf(payload.raw, cardPhotos: card.photos)
                    entry.cardLinks = card.links
                    if let fav = payload.favoriteCount { entry.favoriteCount = fav }
                    info[qid] = entry
                }
                if var nested = quoteStub(payload.quote), info[nested.id] == nil {
                    let nid = nested.id
                    nested.quoteOf = qid
                    info[nid] = nested
                    order.append(nid)
                }
            }
        }
        for qid in order {
            if postIDs.contains(qid) || thread.quoted.contains(where: { $0.id == qid }) { continue }
            if let entry = info[qid] {
                thread.quoted.append(entry)
            }
        }

        return thread
    }

    private static func adopt(_ thread: inout ThreadState, post: Tweet, known: inout Set<String>) -> Bool {
        if let rootAuthor = thread.posts.first?.author, post.author == rootAuthor {
            if let parent = post.parent, thread.posts.contains(where: { $0.id == parent }) {
                thread.posts.append(post)
                known.insert(post.id)
                return true
            }
        } else if let parent = post.parent, known.contains(parent) {
            thread.replies.append(post)
            known.insert(post.id)
            return false
        }
        thread.excluded += 1
        known.insert(post.id)
        return false
    }

    private static func probe(_ thread: inout ThreadState, ids: [String], known: inout Set<String>,
                              download: WebLocalPageFetcher.Downloader) async throws -> Int {
        var added = 0
        for postID in ids {
            try Task.checkCancellation()
            guard let payload = try await WebXClient.fetchSyndication(postID: postID, download: download) else {
                thread.excluded += 1
                known.insert(postID)
                continue
            }
            if adopt(&thread, post: toTweet(payload), known: &known) {
                added += 1
            }
        }
        return added
    }

    // MARK: - Payload Shaping

    private static func idLessThan(_ a: String, _ b: String) -> Bool {
        if a.count != b.count { return a.count < b.count }
        return a < b
    }

    private static func linksOf(_ payload: JSONValue) -> [Link] {
        let urls = payload["entities"]?["urls"]?.arrayValue ?? []
        let media = payload["entities"]?["media"]?.arrayValue ?? []
        return (urls + media).compactMap { entry in
            let expanded = entry["expanded_url"]?.stringValue ?? entry["media_url_https"]?.stringValue
            guard let tco = entry["url"]?.stringValue, !tco.isEmpty,
                  let expanded, !expanded.isEmpty else { return nil }
            return Link(tco: tco, url: expanded)
        }
    }

    private static func photosOf(_ payload: JSONValue, cardPhotos: [Photo]) -> [Photo] {
        var out: [Photo] = []
        var seen: Set<String> = []
        for entry in payload["mediaDetails"]?.arrayValue ?? [] {
            guard entry["type"]?.stringValue == "photo",
                  let url = entry["media_url_https"]?.stringValue, !url.isEmpty,
                  seen.insert(url).inserted else { continue }
            let info = entry["original_info"]
            out.append(Photo(url: url, width: info?["width"]?.numberValue.flatMap(Int.init(exactly:)),
                             height: info?["height"]?.numberValue.flatMap(Int.init(exactly:))))
        }
        for photo in cardPhotos where seen.insert(photo.url).inserted { out.append(photo) }
        return out
    }

    private static func unifiedCardOf(_ payload: JSONValue) -> (photos: [Photo], links: [String]) {
        guard let rawJSON = payload["card"]?["binding_values"]?["unified_card"]?["string_value"]?.stringValue,
              let data = rawJSON.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], [])
        }

        var photos: [Photo] = []
        var seenPhotos: Set<String> = []
        if let mediaEntities = parsed["media_entities"] as? [String: Any] {
            for key in mediaEntities.keys.sorted() {
                guard let entry = mediaEntities[key] as? [String: Any],
                      entry["type"] as? String == "photo",
                      let url = entry["media_url_https"] as? String, !url.isEmpty,
                      seenPhotos.insert(url).inserted else { continue }
                let info = entry["original_info"] as? [String: Any] ?? [:]
                photos.append(Photo(url: url, width: info["width"] as? Int, height: info["height"] as? Int))
            }
        }

        var links: [String] = []
        var seenLinks: Set<String> = []
        if let destinations = parsed["destination_objects"] as? [String: Any] {
            for key in destinations.keys.sorted() {
                guard let entry = destinations[key] as? [String: Any],
                      let entryData = entry["data"] as? [String: Any],
                      let urlData = entryData["url_data"] as? [String: Any],
                      let rawURL = urlData["url"] as? String else { continue }
                let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://")),
                      seenLinks.insert(trimmed).inserted else { continue }
                links.append(trimmed)
            }
        }

        return (photos, links)
    }

    private static func expandLinks(_ text: String, links: [Link]) -> String {
        var out = text
        for link in links.sorted(by: { $0.tco.count > $1.tco.count }) {
            if out.contains(link.tco) {
                out = out.replacingOccurrences(of: link.tco, with: link.url)
            }
        }
        return out
    }

    private static func quoteStub(_ post: WebXClient.Post?) -> QuoteStub? {
        guard let post, let id = post.id, !id.isEmpty else { return nil }
        let card = unifiedCardOf(post.raw)
        return QuoteStub(id: id, author: post.handle ?? "?", favoriteCount: post.favoriteCount, text: post.text,
                         links: linksOf(post.raw), media: photosOf(post.raw, cardPhotos: card.photos), cardLinks: card.links)
    }

    private static func toTweet(_ post: WebXClient.Post) -> Tweet {
        let card = unifiedCardOf(post.raw)
        return Tweet(
            id: post.id ?? "",
            author: post.handle ?? "?",
            createdAt: post.createdAt,
            favoriteCount: post.favoriteCount,
            text: post.text,
            isNote: post.raw["note_tweet"] != nil,
            isArticle: post.article?.objectValue?.isEmpty == false,
            articleTitle: post.articleTitle,
            articlePreview: post.articlePreview,
            fullText: nil,
            parent: post.raw["in_reply_to_status_id_str"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            quotes: quoteStub(post.quote).map { [$0] } ?? [],
            links: linksOf(post.raw),
            media: photosOf(post.raw, cardPhotos: card.photos),
            cardLinks: card.links
        )
    }

    // MARK: - Candidate Extraction & Long-Form Recovery

    private static func candidatesIn(html: String, known: Set<String>, minID: String) -> [String] {
        var seen: Set<String> = []
        var primary: [String] = []
        for regex in [restIDRegex, conversationRegex] {
            for m in allMatches(regex, in: html) {
                if let id = group(m, 1, in: html), seen.insert(id).inserted {
                    primary.append(id)
                }
            }
        }
        if !primary.isEmpty {
            return primary
                .filter { idLessThan(minID, $0) && !known.contains($0) }
                .sorted(by: idLessThan)
        }
        var fallback: [String] = []
        for m in allMatches(fallbackIDRegex, in: html) {
            if let id = group(m, 0, in: html), seen.insert(id).inserted {
                fallback.append(id)
            }
        }
        return fallback
            .filter { idLessThan(minID, $0) && !known.contains($0) }
            .sorted(by: idLessThan)
    }

    private static func norm(_ s: String) -> String {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return whitespaceRegex.stringByReplacingMatches(in: s, range: range, withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeJSONStringLiteral(_ raw: String) -> String? {
        guard let data = "\"\(raw)\"".data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String else {
            return nil
        }
        return value
    }

    private static func noteKey(_ text: String) -> String {
        var s = norm(text)
        s = trailingTcoRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        s = trailingEllipsisRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(s.prefix(120))
    }

    private static func noteFullText(html: String, truncated: String) -> String? {
        let unescaped = html.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        var texts: [String] = []
        for m in allMatches(textRegex, in: unescaped) {
            if let raw = group(m, 1, in: unescaped),
               let decoded = decodeJSONStringLiteral(raw),
               decoded.count > truncated.count + 20 {
                texts.append(decoded)
            }
        }
        guard !texts.isEmpty else { return nil }
        let key = noteKey(truncated)
        guard !key.isEmpty else { return nil }
        return texts.filter { norm($0).hasPrefix(key) }.max(by: { $0.count < $1.count })
    }

    private static func linksFromHTML(_ html: String) -> [Link] {
        let unescaped = html.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        var out: [Link] = []
        var seen: Set<String> = []
        for m in allMatches(expandedRegex, in: unescaped) {
            guard let rawURL = group(m, 1, in: unescaped),
                  let rawTco = group(m, 2, in: unescaped),
                  let url = decodeJSONStringLiteral(rawURL),
                  let tco = decodeJSONStringLiteral(rawTco),
                  tco.hasPrefix("https://t.co/"),
                  seen.insert(tco).inserted else { continue }
            out.append(Link(tco: tco, url: url))
        }
        return out
    }

    private static func extractJSONArray(in text: String, start: String.Index) -> [[String: Any]]? {
        var depth = 0
        var inStr = false
        var esc = false
        var i = start
        while i < text.endIndex {
            let c = text[i]
            if inStr {
                if esc { esc = false }
                else if c == "\\" { esc = true }
                else if c == "\"" { inStr = false }
            } else {
                if c == "\"" { inStr = true }
                else if c == "[" { depth += 1 }
                else if c == "]" {
                    depth -= 1
                    if depth == 0 {
                        let slice = String(text[start...i])
                        guard let data = slice.data(using: .utf8),
                              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                            return nil
                        }
                        return array
                    }
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func tolerantUnescape(_ s: String) -> String {
        let chars = Array(s)
        var out = ""
        out.reserveCapacity(chars.count)
        let simple: [Character: Character] = [
            "\"": "\"", "\\": "\\", "/": "/", "b": "\u{0008}", "f": "\u{000C}", "n": "\n", "r": "\r", "t": "\t"
        ]
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" && i + 1 < chars.count {
                let n = chars[i + 1]
                if let mapped = simple[n] {
                    out.append(mapped)
                    i += 2
                    continue
                }
                if n == "u" && i + 5 < chars.count {
                    let hex = String(chars[(i + 2)...(i + 5)])
                    if let scalarVal = UInt32(hex, radix: 16), let scalar = UnicodeScalar(scalarVal) {
                        out.append(Character(scalar))
                        i += 6
                        continue
                    }
                }
                out.append("\\\\")
                out.append(n)
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func articleBlocksEscaped(_ pageHTML: String) -> [[String: Any]]? {
        guard let m = firstMatch(escapedBlocksRegex, in: pageHTML),
              let matchRange = Range(m.range, in: pageHTML) else { return nil }
        let start = pageHTML.index(before: matchRange.upperBound)
        var depth = 0
        var inStr = false
        var i = start
        while i < pageHTML.endIndex {
            let c = pageHTML[i]
            if c == "\\" {
                let next = pageHTML.index(after: i)
                if next < pageHTML.endIndex {
                    if pageHTML[next] == "\"" { inStr.toggle() }
                    i = pageHTML.index(after: next)
                } else {
                    break
                }
                continue
            }
            if !inStr {
                if c == "[" { depth += 1 }
                else if c == "]" {
                    depth -= 1
                    if depth == 0 {
                        let raw = String(pageHTML[start...i])
                        let unescaped = tolerantUnescape(raw)
                        guard let data = unescaped.data(using: .utf8),
                              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                            return nil
                        }
                        return array
                    }
                }
            }
            i = pageHTML.index(after: i)
        }
        return nil
    }

    private static func articleCodeBlocks(_ pageHTML: String) -> [String] {
        let unescaped = pageHTML.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        var codes: [String] = []
        for m in allMatches(articleCodeRegex, in: unescaped) {
            guard let range = Range(m.range, in: unescaped),
                  let preStart = unescaped.range(of: "<pre", range: range.lowerBound..<unescaped.endIndex),
                  let preEnd = unescaped.range(of: "</pre>", range: preStart.lowerBound..<unescaped.endIndex) else {
                continue
            }
            let raw = String(unescaped[preStart.lowerBound..<preEnd.lowerBound])
            let stripped = htmlTagRegex.stringByReplacingMatches(
                in: raw,
                range: NSRange(raw.startIndex..<raw.endIndex, in: raw),
                withTemplate: ""
            )
            let decoded = ChatLinkService.decode(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
            if !decoded.isEmpty && !codes.contains(decoded) {
                codes.append(decoded)
            }
        }
        return codes
    }

    private static func articleFullText(html: String, title: String?, preview: String?) -> String? {
        let unescaped = html.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        guard let csRange = unescaped.range(of: "\"content_state\""),
              let blocksRange = unescaped.range(of: "\"blocks\":", range: csRange.lowerBound..<unescaped.endIndex),
              let arrayStart = unescaped[blocksRange.upperBound...].firstIndex(of: "[") else {
            return nil
        }
        guard let blocks = extractJSONArray(in: unescaped, start: arrayStart) ?? articleBlocksEscaped(html) else {
            return nil
        }

        enum Part { case text(String), atomic }
        var parts: [Part] = []
        for block in blocks {
            let btype = (block["type"] as? String) ?? "unstyled"
            let text = (block["text"] as? String) ?? ""
            if btype == "atomic" {
                parts.append(.atomic)
                continue
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            parts.append(.text(btype.hasPrefix("header") ? "## \(text)" : text))
        }
        let textParts = parts.compactMap { part -> String? in
            if case .text(let s) = part { return s }
            return nil
        }
        guard !textParts.isEmpty else { return nil }
        if let preview, !preview.isEmpty {
            let plain = textParts.map { $0.hasPrefix("## ") ? String($0.dropFirst(3)) : $0 }.joined(separator: "\n\n")
            if !norm(plain).hasPrefix(String(norm(preview).prefix(40))) {
                return nil
            }
        }
        let codes = articleCodeBlocks(html)
        let atomicIndices = parts.indices.filter {
            if case .atomic = parts[$0] { return true }
            return false
        }
        if codes.count == 1, let lastAtomic = atomicIndices.last {
            parts[lastAtomic] = .text("```\n\(codes[0])\n```")
        } else if !codes.isEmpty {
            for code in codes {
                parts.append(.text("```\n\(code)\n```"))
            }
        }
        var body = parts.compactMap { part -> String? in
            if case .text(let s) = part { return s }
            return nil
        }.joined(separator: "\n\n")
        if let title, !title.isEmpty, !norm(body).contains(norm(title)) {
            body = "# \(title)\n\n\(body)"
        }
        return body
    }

    // MARK: - Markdown Rendering

    private static func postText(_ tweet: Tweet) -> String {
        expandLinks(tweet.fullText ?? tweet.text, links: tweet.links)
    }

    private static func favSuffix(_ count: Int?) -> String {
        count.map { " · \($0) likes" } ?? ""
    }

    private static func photoMarkdown(_ photo: Photo) -> String {
        let label = (photo.width != nil && photo.height != nil) ? "photo \(photo.width!)x\(photo.height!)" : "photo"
        return "![\(label)](\(photo.url))"
    }

    private static func renderMarkdown(_ thread: ThreadState) -> String {
        guard let root = thread.posts.first else { return "" }
        var lines: [String] = [
            "[x-thread] @\(root.author) / \(thread.posts.count) \(thread.posts.count == 1 ? "post" : "posts") / root=\(root.id) / start=\(thread.startID)"
        ]
        for (idx, p) in thread.posts.enumerated() {
            let renderedText = postText(p)
            lines += ["", "\(idx + 1). \(p.id) · \(p.createdAt ?? "?")\(favSuffix(p.favoriteCount))", renderedText]
            for link in p.cardLinks where !renderedText.contains(link) {
                lines.append("Card link: \(link)")
            }
            for m in p.media { lines.append(photoMarkdown(m)) }
        }
        if !thread.quoted.isEmpty {
            lines += ["", "## Quoted by the Thread (\(thread.quoted.count))"]
            for q in thread.quoted {
                let renderedText = expandLinks(q.text, links: q.links).replacingOccurrences(of: "\n", with: " ")
                lines.append("- \(q.id) · @\(q.author) · quoted by \(q.quoteOf)\(favSuffix(q.favoriteCount))")
                lines.append("  \(renderedText)")
                for link in q.cardLinks where !renderedText.contains(link) {
                    lines.append("  Card link: \(link)")
                }
                for m in q.media { lines.append("  \(photoMarkdown(m))") }
            }
        }
        if !thread.ancestors.isEmpty {
            lines += ["", "## Earlier Context (Other Authors, \(thread.ancestors.count))"]
            for p in thread.ancestors {
                lines.append("- \(p.id) · @\(p.author) · \(p.createdAt ?? "?")\(favSuffix(p.favoriteCount)) → \(p.parent ?? "-")")
                lines.append("  \(postText(p).replacingOccurrences(of: "\n", with: " "))")
                for m in p.media { lines.append("  \(photoMarkdown(m))") }
            }
        }
        if !thread.replies.isEmpty {
            lines += ["", "## Visible Public Replies (\(thread.replies.count))"]
            for p in thread.replies {
                lines.append("- \(p.id) · @\(p.author) · \(p.createdAt ?? "?") → \(p.parent ?? "-")")
                lines.append("  \(postText(p).replacingOccurrences(of: "\n", with: " "))")
            }
        }
        var notes: [String] = []
        if !thread.startPageOK {
            notes.append("the start post's public page could not be fetched, so thread continuation, replies, and long-form completion may be missing.")
        }
        if thread.uncompletedLongform > 0 {
            notes.append("\(thread.uncompletedLongform) long-form post(s) could not be completed from their pages, so their text may be truncated.")
        }
        if !thread.replies.isEmpty {
            notes.append("the reply list shows only what the public page exposes without a login, so its count is a floor, not a total.")
        }
        if !notes.isEmpty {
            lines += ["", "[x-thread] notes:"]
            lines += notes.map { "- \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func allMatches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: text) else { return nil }
        return String(text[range])
    }

    private static func rethrowIfCancelled(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        }
    }
}
