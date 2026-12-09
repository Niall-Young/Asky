import Foundation
import Contracts

/// Renders FxTwitter X Articles (Draft.js raw content) and posts into rich Markdown
/// (adapted from what1f/webreadify's XArticleRenderer & RichText, MIT License).
enum WebXArticleRenderer {
    // MARK: - X Article (Draft.js)

    static func renderArticle(_ article: JSONValue, title: String? = nil, includeCover: Bool = true) -> String? {
        guard case .object = article else { return nil }
        let resolvedTitle = (title ?? article["title"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let body = renderBlocks(article: article)
        let effectiveBody: String
        if !body.isEmpty {
            effectiveBody = body
        } else if let preview = article["preview_text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !preview.isEmpty {
            effectiveBody = preview
        } else {
            effectiveBody = ""
        }

        var parts: [String] = []
        if !resolvedTitle.isEmpty {
            parts.append("# \(resolvedTitle)")
        }
        if includeCover, let cover = coverImageURL(of: article), !effectiveBody.contains(cover) {
            parts.append("![cover](\(escapeURL(cover)))")
        }
        if !effectiveBody.isEmpty {
            parts.append(effectiveBody)
        }
        let combined = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return combined.isEmpty ? nil : combined
    }

    static func coverImageURL(of article: JSONValue) -> String? {
        let candidates = [
            article["cover_media"]?["media_info"]?["original_img_url"]?.stringValue,
            article["cover_media"]?["original_img_url"]?.stringValue,
        ]
        for cand in candidates {
            let trimmed = cand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private enum Item {
        case paragraph(String)
        case heading(level: Int, String)
        case quote(String)
        case listItem(ordered: Bool, depth: Int, String)
        case code(String)
        case raw(String)
    }

    private static func renderBlocks(article: JSONValue) -> String {
        guard let blocks = article["content"]?["blocks"]?.arrayValue, !blocks.isEmpty else {
            return ""
        }
        let entities = EntityMap(article["content"]?["entityMap"])
        let media = mediaIndex(of: article)
        var items: [Item] = []
        var codeLines: [String]?

        func flushCode() {
            if let lines = codeLines {
                items.append(.code(fencedCode(lines.joined(separator: "\n"))))
            }
            codeLines = nil
        }

        for block in blocks {
            let type = block["type"]?.stringValue ?? "unstyled"
            if type == "code-block" {
                codeLines = (codeLines ?? []) + [block["text"]?.stringValue ?? ""]
                continue
            }
            flushCode()

            let ranges = block["entityRanges"]?.arrayValue ?? []
            let blockEntities = ranges.compactMap { entities[$0["key"]] }

            if let md = blockEntities.first(where: { ($0["type"]?.stringValue ?? "").uppercased() == "MARKDOWN" })?["data"]?["markdown"]?.stringValue {
                let trimmed = md.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { items.append(.raw(trimmed)) }
                continue
            }

            let isAtomicType = type == "atomic" || blockEntities.contains {
                let t = ($0["type"]?.stringValue ?? "").uppercased()
                return t == "MEDIA" || t == "TWEET" || t == "DIVIDER" || t == "LATEX" || t == "TEX"
            }
            if isAtomicType {
                let rendered = blockEntities.compactMap { renderAtomic($0, media: media) }
                if !rendered.isEmpty {
                    items.append(contentsOf: rendered.map(Item.raw))
                    continue
                }
                if type == "atomic" {
                    let text = (block["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { items.append(.paragraph(text)) }
                    continue
                }
            }

            let inline = buildRichText(block: block, entities: entities)
            let markdown = inline.render().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !markdown.isEmpty else { continue }

            let depth = intValue(block["depth"]) ?? 0
            switch type {
            case "header-one": items.append(.heading(level: 1, markdown))
            case "header-two": items.append(.heading(level: 2, markdown))
            case "header-three": items.append(.heading(level: 3, markdown))
            case "header-four": items.append(.heading(level: 4, markdown))
            case "header-five": items.append(.heading(level: 5, markdown))
            case "header-six": items.append(.heading(level: 6, markdown))
            case "blockquote": items.append(.quote(markdown))
            case "ordered-list-item": items.append(.listItem(ordered: true, depth: depth, markdown))
            case "unordered-list-item": items.append(.listItem(ordered: false, depth: depth, markdown))
            default: items.append(.paragraph(markdown))
            }
        }
        flushCode()
        return assemble(items)
    }

    private static func assemble(_ items: [Item]) -> String {
        struct Level { var ordered: Bool; var number: Int; var width: Int }
        var output = ""
        var levels: [Level] = []
        var previous: Item?

        for item in items {
            let separator: String
            switch (previous, item) {
            case (nil, _): separator = ""
            case (.listItem?, .listItem): separator = "\n"
            case (.quote?, .quote): separator = "\n>\n"
            default: separator = "\n\n"
            }

            let rendered: String
            switch item {
            case .paragraph(let text):
                rendered = text
            case .heading(let level, let text):
                let clean = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                rendered = String(repeating: "#", count: level) + " " + clean
            case .quote(let text):
                rendered = text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
            case .listItem(let ordered, let depth, let text):
                if case .listItem = previous {} else { levels = [] }
                let safeDepth = max(0, min(depth, 8))
                if levels.count > safeDepth + 1 { levels.removeLast(levels.count - safeDepth - 1) }
                while levels.count < safeDepth {
                    levels.append(Level(ordered: ordered, number: 1, width: ordered ? 3 : 2))
                }
                if levels.count == safeDepth + 1, levels[safeDepth].ordered == ordered {
                    levels[safeDepth].number += 1
                } else {
                    if levels.count == safeDepth + 1 { levels.removeLast() }
                    levels.append(Level(ordered: ordered, number: 1, width: 0))
                }
                let marker = ordered ? "\(levels[safeDepth].number). " : "- "
                levels[safeDepth].width = marker.count
                let indent = String(repeating: " ", count: levels[..<safeDepth].reduce(0) { $0 + $1.width })
                rendered = indent + marker + text.replacingOccurrences(of: "\n", with: "\n" + indent + String(repeating: " ", count: marker.count))
            case .code(let text), .raw(let text):
                rendered = text
            }
            if case .listItem = item {} else { levels = [] }
            output += separator + rendered
            previous = item
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Inline RichText

    private static func buildRichText(block: JSONValue, entities: EntityMap) -> RichText {
        var rich = RichText(text: block["text"]?.stringValue ?? "")
        for range in block["inlineStyleRanges"]?.arrayValue ?? [] {
            guard let offset = intValue(range["offset"]),
                  let length = intValue(range["length"]),
                  length > 0,
                  let rawStyle = range["style"]?.stringValue else { continue }
            rich.styles.append(.init(offset: offset, length: length, style: canonicalStyle(rawStyle)))
        }
        for range in block["entityRanges"]?.arrayValue ?? [] {
            guard let entity = entities[range["key"]],
                  (entity["type"]?.stringValue ?? "").uppercased() == "LINK",
                  let offset = intValue(range["offset"]),
                  let length = intValue(range["length"]),
                  length > 0 else { continue }
            let href = entity["data"]?["url"]?.stringValue ?? entity["data"]?["href"]?.stringValue ?? ""
            let resolved = absoluteLink(href)
            if !resolved.isEmpty {
                rich.links.append(.init(from: offset, to: offset + length, href: resolved))
            }
        }
        if let data = block["data"] {
            for url in data["urls"]?.arrayValue ?? [] {
                let href = url["url"]?.stringValue ?? url["expanded_url"]?.stringValue ?? url["text"]?.stringValue ?? ""
                addSpan(url, href: absoluteLink(href), to: &rich)
            }
            for mention in data["mentions"]?.arrayValue ?? [] {
                let raw = mention["text"]?.stringValue ?? ""
                let handle = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
                if !handle.isEmpty { addSpan(mention, href: "https://x.com/\(handle)", to: &rich) }
            }
            for hashtag in data["hashtags"]?.arrayValue ?? [] {
                let raw = hashtag["text"]?.stringValue ?? ""
                let tag = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
                if !tag.isEmpty {
                    let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
                    addSpan(hashtag, href: "https://x.com/hashtag/\(encoded)", to: &rich)
                }
            }
            for cashtag in data["cashtags"]?.arrayValue ?? [] {
                let raw = cashtag["text"]?.stringValue ?? ""
                let sym = raw.hasPrefix("$") ? String(raw.dropFirst()) : raw
                if !sym.isEmpty { addSpan(cashtag, href: "https://x.com/search?q=%24\(sym)", to: &rich) }
            }
        }
        return rich
    }

    private static func addSpan(_ span: JSONValue, href: String, to rich: inout RichText) {
        guard let from = intValue(span["fromIndex"]),
              let to = intValue(span["toIndex"]),
              to > from,
              !href.isEmpty else { return }
        rich.links.append(.init(from: from, to: to, href: href))
    }

    private static func canonicalStyle(_ raw: String) -> String {
        switch raw.uppercased() {
        case "BOLD": return "Bold"
        case "ITALIC": return "Italic"
        case "STRIKETHROUGH": return "Strikethrough"
        case "CODE": return "Code"
        default: return raw
        }
    }

    private static func absoluteLink(_ href: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("//") {
            return trimmed
        }
        if trimmed.hasPrefix("/") { return "https://x.com" + trimmed }
        if trimmed.contains("://") { return trimmed }
        return "https://" + trimmed
    }

    // MARK: - Atomic Entities & Media

    private static func renderAtomic(_ entity: JSONValue, media: [String: JSONValue]) -> String? {
        let type = (entity["type"]?.stringValue ?? "").uppercased()
        guard let data = entity["data"] else {
            return type == "DIVIDER" ? "---" : nil
        }
        switch type {
        case "MEDIA":
            let caption = (data["caption"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let items = data["mediaItems"]?.arrayValue ?? []
            let rendered = items.compactMap { item -> String? in
                let id = stringOrInt(item["mediaId"]) ?? stringOrInt(item["media_id"]) ?? ""
                guard let info = media[id] else { return nil }
                return renderArticleMedia(info, alt: caption)
            }
            guard !rendered.isEmpty else { return nil }
            var out = rendered.joined(separator: "\n\n")
            if !caption.isEmpty { out += "\n\n*\(caption)*" }
            return out
        case "TWEET":
            guard let id = stringOrInt(data["tweetId"]), !id.isEmpty else { return nil }
            let url = "https://x.com/i/status/\(id)"
            return "> [\(url)](\(url))"
        case "DIVIDER":
            return "---"
        case "LATEX", "TEX":
            let raw = (data["markdown"]?.stringValue ?? data["latex"]?.stringValue ?? data["tex"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            return raw.hasPrefix("$") ? raw : "$$\n\(raw)\n$$"
        default:
            return nil
        }
    }

    private static func mediaIndex(of article: JSONValue) -> [String: JSONValue] {
        var index: [String: JSONValue] = [:]
        for entity in article["media_entities"]?.arrayValue ?? [] {
            let id = stringOrInt(entity["media_id"]) ?? stringOrInt(entity["id"]) ?? ""
            guard !id.isEmpty else { continue }
            if let info = entity["media_info"], info != .null {
                index[id] = info
            } else {
                index[id] = entity
            }
        }
        return index
    }

    private static func renderArticleMedia(_ info: JSONValue, alt: String) -> String? {
        let type = info["__typename"]?.stringValue ?? ""
        let resolvedAlt = (info["ext_alt_text"]?.stringValue ?? alt).trimmingCharacters(in: .whitespacesAndNewlines)
        let altText = resolvedAlt.isEmpty ? "image" : escapeAlt(resolvedAlt)

        let hasVideo = (info["variants"]?.arrayValue?.isEmpty == false)
            || (info["video_info"]?["variants"]?.arrayValue?.isEmpty == false)
        if type == "ApiImage" || (info["original_img_url"]?.stringValue != nil && !hasVideo) {
            let url = info["original_img_url"]?.stringValue ?? info["media_url_https"]?.stringValue ?? ""
            return url.isEmpty ? nil : "![\(altText)](\(escapeURL(url)))"
        }

        let variants = (info["variants"]?.arrayValue ?? []) + (info["video_info"]?["variants"]?.arrayValue ?? [])
        let mp4 = bestMP4(variants)
        let poster = info["preview_image"]?["original_img_url"]?.stringValue
            ?? info["media_url_https"]?.stringValue
            ?? info["original_img_url"]?.stringValue
            ?? ""
        switch (!poster.isEmpty, mp4) {
        case (true, let video?): return "[![\(altText)](\(escapeURL(poster)))](\(escapeURL(video)))"
        case (true, nil): return "![\(altText)](\(escapeURL(poster)))"
        case (false, let video?): return "[\(resolvedAlt.isEmpty ? "Video" : altText)](\(escapeURL(video)))"
        case (false, nil): return nil
        }
    }

    static func renderPostMedia(_ media: JSONValue?) -> [String] {
        guard let media else { return [] }
        var out: [String] = []
        var seen: Set<String> = []
        if let photos = media["photos"]?.arrayValue {
            for photo in photos {
                guard let url = photo["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !url.isEmpty, seen.insert(url).inserted else { continue }
                let alt = (photo["altText"]?.stringValue ?? photo["alt_text"]?.stringValue ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                out.append("![\(alt.isEmpty ? "photo" : escapeAlt(alt))](\(escapeURL(url)))")
            }
        }
        if let all = media["all"]?.arrayValue {
            for item in all {
                let type = item["type"]?.stringValue ?? ""
                let alt = (item["altText"]?.stringValue ?? item["alt_text"]?.stringValue ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if type == "photo" {
                    guard let url = item["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !url.isEmpty, seen.insert(url).inserted else { continue }
                    out.append("![\(alt.isEmpty ? "photo" : escapeAlt(alt))](\(escapeURL(url)))")
                } else if type == "video" || type == "gif" {
                    let poster = item["thumbnail_url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let formats = (item["formats"]?.arrayValue ?? []) + (item["variants"]?.arrayValue ?? [])
                    let video = bestMP4(formats) ?? item["url"]?.stringValue
                    if !poster.isEmpty, seen.insert(poster).inserted {
                        let label = alt.isEmpty ? "video" : escapeAlt(alt)
                        if let video, !video.isEmpty {
                            out.append("[![\(label)](\(escapeURL(poster)))](\(escapeURL(video)))")
                        } else {
                            out.append("![\(label)](\(escapeURL(poster)))")
                        }
                    }
                }
            }
        }
        return out
    }

    private static func bestMP4(_ variants: [JSONValue]) -> String? {
        variants
            .filter { variant in
                let type = (variant["content_type"]?.stringValue ?? variant["container"]?.stringValue ?? "").lowercased()
                let url = variant["url"]?.stringValue ?? ""
                return !url.isEmpty && !url.contains(".m3u8") && (type.isEmpty || type.contains("mp4"))
            }
            .max { (intValue($0["bit_rate"]) ?? intValue($0["bitrate"]) ?? 0) < (intValue($1["bit_rate"]) ?? intValue($1["bitrate"]) ?? 0) }?["url"]?.stringValue
    }

    // MARK: - EntityMap & RichText Core

    private struct EntityMap {
        private var entries: [String: JSONValue] = [:]

        init(_ json: JSONValue?) {
            guard let json else { return }
            if let array = json.arrayValue {
                for (index, item) in array.enumerated() {
                    let key = stringOrInt(item["key"]) ?? String(index)
                    if let val = item["value"], val != .null {
                        entries[key] = val
                    } else {
                        entries[key] = item
                    }
                }
            } else if let object = json.objectValue {
                for (key, value) in object {
                    if let inner = value["value"], inner != .null, value["type"] == nil {
                        entries[key] = inner
                    } else {
                        entries[key] = value
                    }
                }
            }
        }

        subscript(key: JSONValue?) -> JSONValue? {
            guard let k = stringOrInt(key) else { return nil }
            return entries[k]
        }
    }

    private struct RichText {
        struct Style { var offset: Int; var length: Int; var style: String }
        struct Link { var from: Int; var to: Int; var href: String }
        private struct Segment { var text: String; var styles: Set<String>; var link: Int? }

        var text: String
        var styles: [Style] = []
        var links: [Link] = []

        private static let styleOrder = ["Bold", "Italic", "Strikethrough", "Code"]
        private static let markers = ["Bold": "**", "Italic": "*", "Strikethrough": "~~", "Code": "`"]

        private func normalizedRanges() -> ([Style], [Link]) {
            let scalarCount = text.unicodeScalars.count
            let utf16Count = text.utf16.count
            guard utf16Count > scalarCount else { return (styles, links) }
            let ends = styles.map { $0.offset + $0.length } + links.map(\.to)
            guard ends.contains(where: { $0 > scalarCount && $0 <= utf16Count }) else { return (styles, links) }
            var map: [Int] = []
            map.reserveCapacity(utf16Count + 1)
            for (index, scalar) in text.unicodeScalars.enumerated() {
                map.append(index)
                if scalar.value > 0xFFFF { map.append(index + 1) }
            }
            map.append(scalarCount)
            func convert(_ offset: Int) -> Int { map[max(0, min(offset, utf16Count))] }
            return (
                styles.map { Style(offset: convert($0.offset), length: convert($0.offset + $0.length) - convert($0.offset), style: $0.style) },
                links.map { Link(from: convert($0.from), to: convert($0.to), href: $0.href) }
            )
        }

        private func segments() -> [Segment] {
            let scalars = Array(text.unicodeScalars)
            let count = scalars.count
            let (normStyles, normLinks) = normalizedRanges()

            func slice(_ start: Int, _ end: Int) -> String {
                var view = String.UnicodeScalarView()
                view.append(contentsOf: scalars[start..<end])
                return String(view)
            }

            enum Kind: Int { case styleEnd = 0, linkEnd = 1, linkStart = 2, styleStart = 3 }
            struct Event { var position: Int; var kind: Kind; var style: String = ""; var link: Int = -1 }

            var events: [Event] = []
            for range in normStyles where Self.markers[range.style] != nil && range.length > 0 {
                let start = max(0, min(range.offset, count))
                let end = max(start, min(range.offset + range.length, count))
                guard end > start else { continue }
                events.append(Event(position: start, kind: .styleStart, style: range.style))
                events.append(Event(position: end, kind: .styleEnd, style: range.style))
            }
            var lastEnd = -1
            for (index, link) in normLinks.enumerated().sorted(by: { $0.element.from < $1.element.from }) {
                let start = max(0, min(link.from, count))
                let end = max(start, min(link.to, count))
                guard end > start, start >= lastEnd else { continue }
                lastEnd = end
                events.append(Event(position: start, kind: .linkStart, link: index))
                events.append(Event(position: end, kind: .linkEnd, link: index))
            }
            events.sort { $0.position != $1.position ? $0.position < $1.position : $0.kind.rawValue < $1.kind.rawValue }

            var result: [Segment] = []
            var active: [String: Int] = [:]
            var link: Int?
            var start = 0
            for event in events {
                if event.position > start {
                    result.append(Segment(text: slice(start, event.position),
                                          styles: Set(active.filter { $0.value > 0 }.keys), link: link))
                    start = event.position
                }
                switch event.kind {
                case .styleStart: active[event.style, default: 0] += 1
                case .styleEnd: active[event.style, default: 0] -= 1
                case .linkStart: link = event.link
                case .linkEnd: if link == event.link { link = nil }
                }
            }
            if start < count {
                result.append(Segment(text: slice(start, count),
                                      styles: Set(active.filter { $0.value > 0 }.keys), link: link))
            }
            return result
        }

        func render() -> String {
            var result = ""
            var open: [String] = []
            var inLink: Int?

            func close(_ marker: String) {
                var trailing = ""
                while let last = result.last, last == " " || last == "\t" || last == "\n" || last == "\u{A0}" {
                    trailing.insert(result.removeLast(), at: trailing.startIndex)
                }
                result += marker + trailing
            }
            func closeStyle() {
                guard let style = open.popLast() else { return }
                close(Self.markers[style] ?? "")
            }
            func closeLink() {
                while !open.isEmpty { closeStyle() }
                if let index = inLink {
                    close("](\(WebXArticleRenderer.escapeURL(links[index].href)))")
                    inLink = nil
                }
            }

            for segment in segments() {
                if segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result += segment.text
                    continue
                }
                if segment.link != inLink { closeLink() }
                if let firstInactive = open.firstIndex(where: { !segment.styles.contains($0) }) {
                    while open.count > firstInactive { closeStyle() }
                }
                let bodyStart = segment.text.firstIndex(where: { !$0.isWhitespace }) ?? segment.text.endIndex
                let leading = String(segment.text[..<bodyStart])
                let body = String(segment.text[bodyStart...])
                result += leading
                if let link = segment.link, inLink == nil {
                    result += "["
                    inLink = link
                }
                for style in Self.styleOrder where segment.styles.contains(style) && !open.contains(style) {
                    result += Self.markers[style] ?? ""
                    open.append(style)
                }
                result += body
            }
            closeLink()
            return result
        }
    }

    // MARK: - Formatting Helpers

    private static func fencedCode(_ code: String, language: String = "") -> String {
        var longest = 0
        var run = 0
        for ch in code {
            if ch == "`" { run += 1; longest = max(longest, run) } else { run = 0 }
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\(language)\n\(code)\n\(fence)"
    }

    private static func escapeURL(_ url: String) -> String {
        url.replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    private static func escapeAlt(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func intValue(_ value: JSONValue?) -> Int? {
        guard let n = value?.numberValue, n.isFinite else { return nil }
        return Int(n)
    }

    private static func stringOrInt(_ value: JSONValue?) -> String? {
        if let s = value?.stringValue { return s }
        if let n = value?.numberValue, n.isFinite { return String(Int(n)) }
        return nil
    }
}
