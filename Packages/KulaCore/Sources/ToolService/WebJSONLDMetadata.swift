import Foundation

/// The preview reads a bounded head. The full-page extractor supplies scripts from its existing DOM.
struct WebJSONLDMetadata {
    var title: String?
    var description: String?
    var siteName: String?
    var publishedAt: String?
    var image: String?
    var authorName: String?
    var authorAvatar: String?
    var articleBody = ""

    private static let jsonLDRegex = try! NSRegularExpression(pattern: #"(?is)<script\b[^>]*type\s*=\s*(?:"application/ld\+json"|'application/ld\+json'|application/ld\+json)[^>]*>([\s\S]*?)</script>"#)

    static func extract(in html: String) -> Self {
        var result = Self()
        let ns = html as NSString
        for match in jsonLDRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(3) {
            result.readScript(ns.substring(with: match.range(at: 1)))
        }
        return result
    }

    mutating func readScript(_ text: String) {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("<![CDATA[") {
            raw.removeFirst("<![CDATA[".count)
            if let end = raw.range(of: "]]>", options: .backwards) {
                raw = String(raw[..<end.lowerBound])
            }
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { return }
        collect(object)
    }

    private mutating func collect(_ node: Any, depth: Int = 0) {
        guard depth < 8 else { return }
        if let array = node as? [Any] {
            for item in array { collect(item, depth: depth + 1) }
            return
        }
        guard let dict = node as? [String: Any] else { return }
        title = title ?? Self.clean(dict["headline"]) ?? Self.clean(dict["name"])
        description = description ?? Self.clean(dict["description"])
        publishedAt = publishedAt ?? Self.clean(dict["datePublished"]) ?? Self.clean(dict["dateCreated"])
        siteName = siteName ?? Self.clean((dict["publisher"] as? [String: Any])?["name"])
        image = image ?? Self.imageURL(dict["image"])
        if authorName == nil, let author = dict["author"] {
            var names: [String] = []
            collectAuthor(author, names: &names)
            if !names.isEmpty { authorName = names.joined(separator: ", ") }
        }
        if let body = Self.clean(dict["articleBody"]) ?? Self.clean(dict["text"]), body.count > articleBody.count {
            articleBody = body
        }
        for key in ["@graph", "mainEntity"] {
            if let child = dict[key] { collect(child, depth: depth + 1) }
        }
    }

    private mutating func collectAuthor(_ value: Any, names: inout [String], depth: Int = 0) {
        guard depth < 8, names.count < 10 else { return }
        if let array = value as? [Any] {
            for item in array { collectAuthor(item, names: &names, depth: depth + 1) }
            return
        }
        let author = value as? [String: Any]
        if let name = Self.clean(author?["name"]) ?? Self.clean(value), !names.contains(name) {
            names.append(name)
        }
        authorAvatar = authorAvatar ?? Self.imageURL(author?["image"])
    }

    private static func clean(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let decoded = ChatLinkService.decode(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    private static func imageURL(_ value: Any?, depth: Int = 0) -> String? {
        guard depth < 8 else { return nil }
        if let s = clean(value) { return s }
        if let dict = value as? [String: Any] {
            return clean(dict["url"]) ?? clean(dict["contentUrl"]) ?? clean(dict["@id"])
        }
        if let array = value as? [Any] {
            for item in array {
                if let url = imageURL(item, depth: depth + 1) { return url }
            }
        }
        return nil
    }
}
