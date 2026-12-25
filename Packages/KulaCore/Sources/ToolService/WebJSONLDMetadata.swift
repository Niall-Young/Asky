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

    static func extract(in html: String) -> Self {
        guard html.range(of: "ld+json", options: .caseInsensitive) != nil else { return Self() }
        var result = Self()
        let bytes = Array(html.utf8)
        let n = bytes.count
        let scriptBytes = Array("script".utf8)
        @inline(__always) func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b }
        @inline(__always) func isWord(_ b: UInt8) -> Bool {
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F
        }
        func matches(_ lit: [UInt8], at idx: Int) -> Bool {
            guard idx + lit.count <= n else { return false }
            for o in 0..<lit.count where lower(bytes[idx + o]) != lit[o] { return false }
            return true
        }
        var parsedCount = 0
        var i = 0
        while i + 7 < n && parsedCount < 3 {
            if bytes[i] == 0x3C && matches(scriptBytes, at: i + 1) && !isWord(bytes[i + 7]) {
                var openEnd = i + 7
                while openEnd < n && bytes[openEnd] != 0x3E { openEnd += 1 }
                guard openEnd < n else { break }
                let openTag = String(decoding: bytes[i...openEnd], as: UTF8.self)
                var j = openEnd + 1
                var closeEnd: Int?
                while j + 8 < n {
                    if bytes[j] == 0x3C && bytes[j + 1] == 0x2F && matches(scriptBytes, at: j + 2) {
                        var k = j + 8
                        while k < n && (bytes[k] == 0x20 || bytes[k] == 0x09 || bytes[k] == 0x0A || bytes[k] == 0x0D) { k += 1 }
                        if k < n && bytes[k] == 0x3E {
                            closeEnd = k + 1
                            break
                        }
                    }
                    j += 1
                }
                guard let closeEnd else { break }
                if openTag.range(of: "application/ld+json", options: .caseInsensitive) != nil {
                    result.readScript(String(decoding: bytes[(openEnd + 1)..<j], as: UTF8.self))
                    parsedCount += 1
                }
                i = closeEnd
                continue
            }
            i += 1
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
