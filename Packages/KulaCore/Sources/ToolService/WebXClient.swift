import Contracts
import Foundation

/// Shared wire formats and endpoint selection for bounded previews and full-page reads.
/// Each caller retains its own transport, byte limits and fallback order.
enum WebXClient {
    struct Target: Sendable {
        let handle: String?
        let id: String
        let isArticlePath: Bool

        var handleSegment: String { handle ?? "i" }
    }

    private static let hosts: Set<String> = [
        "x.com", "www.x.com", "mobile.x.com", "m.x.com",
        "twitter.com", "www.twitter.com", "mobile.twitter.com", "m.twitter.com",
        "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com", "twittpr.com",
        "api.fxtwitter.com", "api.vxtwitter.com", "api.fixupx.com", "api.fixvx.com", "api.twittpr.com",
        "nitter.net", "xcancel.com"
    ]
    private static let statusPath = try! NSRegularExpression(
        pattern: #"^/(?:i/web/|i/|([a-z0-9_]+)/)(status(?:es)?|article)/([0-9]+)(?:/|$)"#,
        options: [.caseInsensitive]
    )

    static func target(for url: URL) -> Target? {
        if url.host?.lowercased() == "publish.twitter.com" {
            guard PublicFetchPolicy.standardShapeAllows(url),
                  let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "url" })?.value,
                  let embedded = URL(string: inner) else { return nil }
            return directTarget(embedded)
        }
        return directTarget(url)
    }

    private static func directTarget(_ url: URL) -> Target? {
        guard let host = url.host?.lowercased(), hosts.contains(host),
              PublicFetchPolicy.standardShapeAllows(url) else { return nil }
        let path = url.path
        let ns = path as NSString
        guard let match = statusPath.firstMatch(in: path, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let handle = match.range(at: 1)
        return Target(handle: handle.location == NSNotFound ? nil : ns.substring(with: handle),
                      id: ns.substring(with: match.range(at: 3)),
                      isArticlePath: ns.substring(with: match.range(at: 2)).lowercased() == "article")
    }

    static func syndicationURL(id: String) -> URL? {
        URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(id)&lang=en&token=0")
    }

    private static func fxStatusURL(handle: String, id: String) -> URL? {
        var url = URLComponents(string: "https://api.fxtwitter.com")
        url?.path = "/\(handle)/status/\(id)"
        return url?.url
    }

    static func fxStatusURLs(handle: String, id: String) -> [URL] {
        [handle, "2"].compactMap { fxStatusURL(handle: $0, id: id) }
    }

    struct Post: Sendable {
        let raw: JSONValue
        let author: JSONValue?
        let article: JSONValue?
        let text: String
        let createdAt: String?
        let handle: String?
        let id: String?
        let avatar: String?
        let isVerified: Bool
        let badge: String?
        private let source: Source

        enum Source { case syndication, fx }

        init?(_ raw: JSONValue?, source: Source) {
            guard let raw, case .object = raw, raw["__typename"]?.stringValue != "TweetTombstone" else { return nil }
            self.raw = raw
            self.source = source
            let isSyndication = source == .syndication
            let author = raw[isSyndication ? "user" : "author"]
            self.author = author?.objectValue == nil ? nil : author
            let name = author?["screen_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            handle = name?.isEmpty == false ? name : nil
            id = raw[isSyndication ? "id_str" : "id"]?.stringValue
            article = raw["article"]?.objectValue == nil ? nil : raw["article"]
            let note = raw["note_tweet"]?["note_tweet_results"]?["result"]?["text"]?.stringValue
            text = note ?? raw["text"]?.stringValue ?? ""
            let date = raw["created_at"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            createdAt = date?.isEmpty == false ? date : nil
            avatar = isSyndication
                ? author?["profile_image_url_https"]?.stringValue?.replacingOccurrences(of: "_normal.", with: "_200x200.")
                : author?["avatar_url"]?.stringValue
            isVerified = author?["verified"]?.boolValue == true || author?["is_blue_verified"]?.boolValue == true
                || author?["verification"]?["verified"]?.boolValue == true
            badge = author?["highlighted_label"]?["badge"]?["url"]?.stringValue
        }

        var quote: Post? { Post(raw[source == .syndication ? "quoted_tweet" : "quote"], source: source) }
        var articleTitle: String? { article?["title"]?.stringValue }
        var articlePreview: String? { article?["preview_text"]?.stringValue }
        var articleCover: String? { article?["cover_media"]?["media_info"]?["original_img_url"]?.stringValue }
        var favoriteCount: Int? { raw["favorite_count"]?.numberValue.flatMap(Int.init(exactly:)) }
    }

    static func syndication(_ data: Data, expectedID: String? = nil) -> Post? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let post = Post(value, source: .syndication) else { return nil }
        // Head previews can use partial metadata. Thread traversal always needs a matching ID.
        if let expectedID, post.id != expectedID { return nil }
        if let id = post.id, id.isEmpty || !id.utf8.allSatisfy({ (48...57).contains($0) }) { return nil }
        return post
    }

    struct Conversation: Sendable {
        let status: Post
        let thread: [Post]
    }

    static func fxTwitter(_ data: Data) -> Conversation? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              root["code"] == nil || root["code"]?.numberValue == 200,
              let post = Post(root["tweet"], source: .fx) ?? Post(root["status"], source: .fx) else { return nil }
        return Conversation(status: post, thread: (root["thread"]?.arrayValue ?? []).compactMap { Post($0, source: .fx) })
    }

    static func parseDate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: trimmed) { return iso.string(from: date) }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        if let date = fractional.date(from: trimmed) { return iso.string(from: date) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE MMM dd HH:mm:ss Z yyyy", "EEE, dd MMM yyyy HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return iso.string(from: date) }
        }
        return nil
    }

    static func fetchSyndication(postID: String, download: WebLocalPageFetcher.Downloader) async throws -> Post? {
        guard let url = syndicationURL(id: postID), let data = try await fetchJSON(url, download: download) else { return nil }
        return syndication(data, expectedID: postID)
    }

    private static func fetchJSON(_ url: URL, download: WebLocalPageFetcher.Downloader) async throws -> Data? {
        try Task.checkCancellation()
        do {
            let response = try await download(url, ["Accept": "application/json"])
            return response.status == 200 ? response.body : nil
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            return nil
        }
    }

    static func supplement(handle: String, id: String, download: WebLocalPageFetcher.Downloader) async throws -> String? {
        for endpoint in fxStatusURLs(handle: handle, id: id) {
            guard let data = try await fetchJSON(endpoint, download: download),
                  let post = fxTwitter(data)?.status else { continue }
            if let article = post.article, let rendered = WebXArticleRenderer.renderArticle(article) { return rendered }
            let text = post.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }

    static func page(for target: Target, download: WebLocalPageFetcher.Downloader) async throws -> LocalWebPage? {
        if let page = try await WebXThreadReader.fetch(startID: target.id, download: download) { return page }
        // Prefer the v2 author thread before falling back to a single v1 post.
        let candidates = [
            URL(string: "https://api.fxtwitter.com/2/thread/\(target.id)"),
            fxStatusURL(handle: target.handleSegment, id: target.id)
        ]
        for endpoint in candidates.compactMap({ $0 }) {
            guard let data = try await fetchJSON(endpoint, download: download),
                  let conversation = fxTwitter(data) else { continue }
            if let page = render(conversation, target: target) { return page }
        }
        return nil
    }

    private static func render(_ conversation: Conversation, target: Target) -> LocalWebPage? {
        let status = conversation.status
        let thread = conversation.thread
        let authorObj = status.author
        let authorName = authorObj?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let screenName = status.handle ?? ""
        let authorID = authorObj?["id"]?.stringValue ?? ""
        let canonicalHandle = screenName.isEmpty ? target.handleSegment : screenName
        let author: String
        if !authorName.isEmpty && !screenName.isEmpty {
            author = "\(authorName) (@\(screenName))"
        } else if !screenName.isEmpty {
            author = "@\(screenName)"
        } else {
            author = authorName
        }

        // Keep only the author's own thread posts when v2 thread array is present.
        let ownThread: [Post]
        if thread.count > 1 {
            let filtered = thread.filter { item in
                if !authorID.isEmpty, let itemID = item.author?["id"]?.stringValue {
                    return itemID == authorID
                }
                if !screenName.isEmpty, let itemHandle = item.handle {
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
        if let article = status.article,
           let renderedArticle = WebXArticleRenderer.renderArticle(article) {
            let articleTitle = status.articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = articleTitle.isEmpty ? (author.isEmpty ? "X Article \(target.id)" : "Article by \(author)") : articleTitle
            out += "\(renderedArticle)\n\n"
        } else {
            if ownThread.count > 1 {
                title = author.isEmpty ? "X Thread (\(ownThread.count) posts)" : "Thread by \(author) (\(ownThread.count) posts)"
            } else {
                title = author.isEmpty ? "X Post \(target.id)" : "Post by \(author)"
            }
            for (idx, post) in ownThread.enumerated() {
                if ownThread.count > 1 {
                    let postID = post.id ?? "\(idx + 1)"
                    out += "### \(idx + 1). \(postID)\n\n"
                }
                let text = post.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    out += "\(text)\n\n"
                }
                if let quote = post.quote {
                    let qText = quote.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !qText.isEmpty {
                        let qAuthor = quote.handle ?? ""
                        out += "> **Quoted @\(qAuthor)**: \(qText.replacingOccurrences(of: "\n", with: "\n> "))\n"
                        if let qURL = quote.raw["url"]?.stringValue, !qURL.isEmpty {
                            out += "> Source: \(qURL)\n\n"
                        } else {
                            out += "\n"
                        }
                    }
                }
                let mediaLines = WebXArticleRenderer.renderPostMedia(post.raw["media"])
                if !mediaLines.isEmpty {
                    out += mediaLines.joined(separator: "\n") + "\n\n"
                }
            }
        }

        let likes = Self.jsonInt(status.raw["likes"]) ?? 0
        let retweets = Self.jsonInt(status.raw["retweets"]) ?? 0
        let replies = Self.jsonInt(status.raw["replies"]) ?? 0
        let views = Self.jsonInt(status.raw["views"])
        if likes > 0 || retweets > 0 || replies > 0 || (views ?? 0) > 0 || status.raw["likes"] != nil {
            var metrics = "Metrics: \(likes) likes, \(retweets) retweets, \(replies) replies"
            if let views, views > 0 {
                metrics += ", \(views) views"
            }
            out += metrics
        }

        let content = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        let finalURL = status.raw["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedURL = (finalURL?.isEmpty == false ? finalURL! : "https://x.com/\(canonicalHandle)/status/\(target.id)")
        return LocalWebPage(
            title: title,
            author: author.isEmpty ? nil : author,
            publishedAt: parseDate(status.createdAt),
            finalURL: resolvedURL,
            content: content,
            source: "fxtwitter"
        )
    }

    private static func jsonInt(_ value: JSONValue?) -> Int? {
        value?.numberValue.flatMap(Int.init(exactly:))
    }
}
