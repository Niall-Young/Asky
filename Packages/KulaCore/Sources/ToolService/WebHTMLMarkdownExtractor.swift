import Foundation
import libxml2

/// Readable Markdown and metadata extracted from raw HTML without executing scripts.
public struct ExtractedWebDocument: Sendable, Equatable {
    public var title: String
    public var author: String
    public var publishedAt: String
    public var coverImage: String
    public var markdown: String
    public var parser: String

    public init(title: String = "", author: String = "", publishedAt: String = "",
                coverImage: String = "", markdown: String = "", parser: String = "local-html") {
        self.title = title
        self.author = author
        self.publishedAt = publishedAt
        self.coverImage = coverImage
        self.markdown = markdown
        self.parser = parser
    }
}

/// Defuddle-style HTML main-content extractor and Markdown renderer backed by macOS system libxml2.
public enum WebHTMLMarkdownExtractor {
    private static let skipTags: Set<String> = [
        "script", "style", "svg", "iframe", "canvas", "template",
        "form", "nav", "footer", "button", "input", "select", "textarea", "dialog"
    ]

    private static let clutterTokens: Set<String> = [
        "nav", "navbar", "sidebar", "side-bar", "footer", "header", "breadcrumb",
        "comment", "comments", "cookie", "banner", "popup", "modal", "advert", "ads",
        "promo", "sponsor", "share", "social", "related", "recommend", "newsletter",
        "subscribe", "toc", "table-of-contents", "menu", "toolbar"
    ]

    private static let keepTokens: Set<String> = [
        "article", "content", "main", "post", "entry", "markdown", "prose", "story",
        "body", "doc", "docs", "readme", "rich_media_content", "js_content",
        "ltx_document", "ltx_page_main", "callout", "admonition", "markdown-alert"
    ]

    private static let blockWrapperTags: Set<String> = [
        "div", "section", "article", "main", "header", "figure", "figcaption", "dl"
    ]

    private static let admonitionTypes: Set<String> = [
        "note", "tip", "important", "warning", "caution", "info", "danger",
        "abstract", "success", "question", "failure", "bug", "example", "quote"
    ]

    private static let knownCodeLanguages: Set<String> = [
        "bash", "c", "clojure", "cmake", "cpp", "c++", "csharp", "cs", "css", "dart",
        "diff", "dockerfile", "elixir", "erlang", "go", "golang", "graphql", "groovy",
        "haskell", "html", "ini", "java", "javascript", "js", "json", "jsx", "kotlin",
        "latex", "lean", "lua", "makefile", "markdown", "md", "matlab", "nginx", "nix",
        "objc", "ocaml", "perl", "php", "powershell", "protobuf", "python", "py", "r",
        "ruby", "rb", "rust", "rs", "scala", "scheme", "scss", "shell", "sh", "sql",
        "swift", "terraform", "tex", "toml", "ts", "tsx", "typescript", "xml", "yaml",
        "yml", "zig", "zsh"
    ]

    private static let blockedMarkers: [String] = [
        "just a moment",
        "attention required! | cloudflare",
        "checking your browser before accessing",
        "verifying you are human",
        "enable javascript and cookies to continue",
        "please enable javascript to view this page",
        "access denied",
        "captcha",
        "环境异常",
        "当前环境异常",
        "完成验证后即可继续访问",
        "去验证",
        "安全验证",
        "访问过于频繁",
        "请开启javascript",
        "请开启 javascript"
    ]

    private struct SchemaOrgInfo {
        var title = ""
        var author = ""
        var publishedAt = ""
        var image = ""
        var articleBody = ""
    }

    public static func extract(html rawHTML: String, baseURL: String) -> ExtractedWebDocument {
        let utf8 = Array(rawHTML.utf8)
        guard !utf8.isEmpty else {
            return ExtractedWebDocument(parser: "local-html")
        }
        guard let docPtr = parseHTMLDoc(utf8: utf8, baseURL: baseURL) else {
            return ExtractedWebDocument(parser: "local-html")
        }
        defer { xmlFreeDoc(docPtr) }
        guard let root = xmlDocGetRootElement(docPtr) else {
            return ExtractedWebDocument(parser: "local-html")
        }

        let base = URL(string: baseURL)
        let schema = extractSchemaOrg(from: root)
        var doc = ExtractedWebDocument(parser: "local-html")
        var citationAuthors: [String] = []
        extractMeta(from: root, into: &doc, citationAuthors: &citationAuthors)

        if doc.title.isEmpty { doc.title = schema.title }
        if doc.author.isEmpty && !citationAuthors.isEmpty {
            doc.author = citationAuthors.joined(separator: ", ")
        }
        if doc.author.isEmpty { doc.author = schema.author }
        if doc.publishedAt.isEmpty { doc.publishedAt = schema.publishedAt }
        if doc.coverImage.isEmpty { doc.coverImage = schema.image }
        if !doc.coverImage.isEmpty {
            doc.coverImage = resolveHref(base: base, raw: doc.coverImage)
        }

        // Pass 1: standard main-content extraction with clutter & hidden removal.
        let contentNode = findMainContent(root: root) ?? findTag(root: root, tag: "body") ?? root
        var markdown = renderSubtree(contentNode, base: base, strictClutter: true, skipHidden: true)

        // Pass 2 (Defuddle-style retry): if extraction came back very thin, retry on body with relaxed filters.
        if markdown.count < 150, let body = findTag(root: root, tag: "body") {
            let relaxed = renderSubtree(body, base: base, strictClutter: false, skipHidden: false)
            if relaxed.count >= 150 || relaxed.count > markdown.count * 2 {
                markdown = relaxed
            }
        }

        // Pass 3 (Schema.org articleBody fallback): recover text when page hides article in JSON-LD.
        let schemaBody = schema.articleBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !schemaBody.isEmpty {
            let schemaRendered = renderSchemaBody(schemaBody, baseURL: baseURL, base: base)
            if schemaRendered.count > max(120, markdown.count * 3 / 2) {
                markdown = schemaRendered
            }
        }

        if doc.title.isEmpty {
            doc.title = firstHeading(in: markdown)
        }
        doc.markdown = markdown
        return doc
    }

    /// Detects anti-bot challenge pages, WeChat verification walls, JS-only shells, or thin extractions.
    public static func looksBlockedOrThin(title: String, content: String) -> Bool {
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedContent.count < 120 {
            return true
        }
        let lowTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowContent = trimmedContent.lowercased()
        for marker in blockedMarkers {
            if lowTitle.contains(marker) || (lowContent.count < 1200 && lowContent.contains(marker)) {
                return true
            }
        }
        return false
    }

    // MARK: - DOM Helpers (shared internally with WebMathMLToLaTeX)

    private static func parseHTMLDoc(utf8: [UInt8], baseURL: String) -> htmlDocPtr? {
        let parseOptions = Int32(
            HTML_PARSE_RECOVER.rawValue
            | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue
            | HTML_PARSE_NONET.rawValue
        )
        return utf8.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress?.assumingMemoryBound(to: CChar.self) else { return nil }
            return htmlReadMemory(baseAddress, Int32(buffer.count), baseURL, "UTF-8", parseOptions)
        }
    }

    static func tagName(_ node: xmlNodePtr) -> String {
        guard let name = node.pointee.name else { return "" }
        return String(cString: name).lowercased()
    }

    static func isElement(_ node: xmlNodePtr) -> Bool {
        node.pointee.type == XML_ELEMENT_NODE
    }

    static func isText(_ node: xmlNodePtr) -> Bool {
        node.pointee.type == XML_TEXT_NODE || node.pointee.type == XML_CDATA_SECTION_NODE
    }

    static func textContent(_ node: xmlNodePtr) -> String {
        guard let content = node.pointee.content else { return "" }
        return String(cString: content)
    }

    static func attribute(_ node: xmlNodePtr, _ name: String) -> String {
        var prop = node.pointee.properties
        while let current = prop {
            if let propName = current.pointee.name,
               String(cString: propName).caseInsensitiveCompare(name) == .orderedSame {
                var value = ""
                func appendAttrNode(_ n: xmlNodePtr) {
                    if n.pointee.type == XML_TEXT_NODE || n.pointee.type == XML_CDATA_SECTION_NODE {
                        value.append(textContent(n))
                    } else if n.pointee.type == XML_ENTITY_REF_NODE {
                        if let first = n.pointee.children {
                            var c: xmlNodePtr? = first
                            while let cur = c {
                                appendAttrNode(cur)
                                c = cur.pointee.next
                            }
                        } else if let content = n.pointee.content {
                            value.append(String(cString: content))
                        } else if let ename = n.pointee.name {
                            value.append(ChatLinkService.decode("&\(String(cString: ename));"))
                        }
                    }
                }
                var child = current.pointee.children
                while let c = child {
                    appendAttrNode(c)
                    child = c.pointee.next
                }
                return value
            }
            prop = current.pointee.next
        }
        return ""
    }

    static func hasAttribute(_ node: xmlNodePtr, _ name: String) -> Bool {
        name.withCString { xmlHasProp(node, UnsafePointer<xmlChar>(OpaquePointer($0))) != nil }
    }

    static func forEachChild(of node: xmlNodePtr, _ body: (xmlNodePtr) -> Void) {
        var child = node.pointee.children
        while let current = child {
            body(current)
            child = current.pointee.next
        }
    }

    static func findTag(root: xmlNodePtr, tag: String) -> xmlNodePtr? {
        if isElement(root), tagName(root) == tag {
            return root
        }
        var child = root.pointee.children
        while let current = child {
            if let found = findTag(root: current, tag: tag) {
                return found
            }
            child = current.pointee.next
        }
        return nil
    }

    static func collectRawText(_ node: xmlNodePtr) -> String {
        var out = ""
        func walk(_ cur: xmlNodePtr) {
            if isText(cur) {
                out.append(textContent(cur))
            }
            forEachChild(of: cur, walk)
        }
        walk(node)
        return out
    }

    private static func classTokens(_ node: xmlNodePtr) -> Set<String> {
        Set(attribute(node, "class").lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static func hasKeyword(_ idClass: String, in set: Set<String>) -> Bool {
        guard !idClass.isEmpty else { return false }
        let low = idClass.lowercased()
        var current = ""
        func checkToken(_ token: String) -> Bool {
            if set.contains(token) { return true }
            if token.contains("-") {
                for part in token.split(separator: "-") where set.contains(String(part)) {
                    return true
                }
            }
            return false
        }
        for scalar in low.unicodeScalars {
            let v = scalar.value
            let isTokenChar = (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 45 || v == 95
            if isTokenChar {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                if checkToken(current) { return true }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty, checkToken(current) { return true }
        return false
    }

    private static func isHidden(_ node: xmlNodePtr) -> Bool {
        if hasAttribute(node, "hidden") || attribute(node, "aria-hidden").caseInsensitiveCompare("true") == .orderedSame {
            return true
        }
        let style = attribute(node, "style").lowercased().replacingOccurrences(of: " ", with: "")
        return style.contains("display:none") || style.contains("visibility:hidden")
    }

    // MARK: - JSON-LD / Schema.org

    private static func extractSchemaOrg(from root: xmlNodePtr) -> SchemaOrgInfo {
        var info = SchemaOrgInfo()
        var nodes: [Any] = []

        func walk(_ node: xmlNodePtr) {
            if isElement(node), tagName(node) == "script",
               attribute(node, "type").lowercased().contains("ld+json") {
                var raw = collectRawText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.hasPrefix("<![CDATA[") {
                    raw = String(raw.dropFirst("<![CDATA[".count))
                    if let end = raw.range(of: "]]>", options: .backwards) {
                        raw = String(raw[..<end.lowerBound])
                    }
                }
                raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = raw.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) {
                    collectSchemaObjects(parsed, into: &nodes)
                }
            }
            forEachChild(of: node, walk)
        }
        walk(root)

        for item in nodes {
            guard let dict = item as? [String: Any] else { continue }
            if info.title.isEmpty, let headline = cleanSchemaString(dict["headline"] ?? dict["name"]) {
                info.title = headline
            }
            if info.author.isEmpty, let author = extractSchemaAuthor(dict["author"]) {
                info.author = author
            }
            if info.publishedAt.isEmpty,
               let pub = cleanSchemaString(dict["datePublished"] ?? dict["dateCreated"]) {
                info.publishedAt = pub
            }
            if info.image.isEmpty, let img = extractSchemaImage(dict["image"]) {
                info.image = img
            }
            if let body = cleanSchemaString(dict["articleBody"] ?? dict["text"]),
               body.count > info.articleBody.count {
                info.articleBody = body
            }
        }
        return info
    }

    private static func collectSchemaObjects(_ value: Any, into out: inout [Any], depth: Int = 0) {
        guard depth < 8 else { return }
        if let arr = value as? [Any] {
            for item in arr { collectSchemaObjects(item, into: &out, depth: depth + 1) }
        } else if let dict = value as? [String: Any] {
            out.append(dict)
            if let graph = dict["@graph"] {
                collectSchemaObjects(graph, into: &out, depth: depth + 1)
            }
            if let main = dict["mainEntity"] {
                collectSchemaObjects(main, into: &out, depth: depth + 1)
            }
        }
    }

    private static func cleanSchemaString(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let decoded = ChatLinkService.decode(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    private static func extractSchemaAuthor(_ value: Any?) -> String? {
        if let s = cleanSchemaString(value) { return s }
        if let dict = value as? [String: Any] {
            return cleanSchemaString(dict["name"])
        }
        if let arr = value as? [Any] {
            var names: [String] = []
            for entry in arr {
                if let name = extractSchemaAuthor(entry), !names.contains(name) {
                    names.append(name)
                }
            }
            return names.isEmpty ? nil : names.prefix(10).joined(separator: ", ")
        }
        return nil
    }

    private static func extractSchemaImage(_ value: Any?) -> String? {
        if let s = cleanSchemaString(value) { return s }
        if let dict = value as? [String: Any] {
            return cleanSchemaString(dict["url"] ?? dict["contentUrl"])
        }
        if let arr = value as? [Any] {
            for entry in arr {
                if let img = extractSchemaImage(entry) { return img }
            }
        }
        return nil
    }

    private static func renderSchemaBody(_ raw: String, baseURL: String, base: URL?) -> String {
        if raw.contains("<p") || raw.contains("<div") || raw.contains("<br") || raw.contains("<h") {
            let wrapped = "<html><body>\(raw)</body></html>"
            if let docPtr = parseHTMLDoc(utf8: Array(wrapped.utf8), baseURL: baseURL) {
                defer { xmlFreeDoc(docPtr) }
                if let root = xmlDocGetRootElement(docPtr) {
                    let body = findTag(root: root, tag: "body") ?? root
                    let rendered = renderSubtree(body, base: base, strictClutter: false, skipHidden: false)
                    if !rendered.isEmpty { return rendered }
                }
            }
        }
        return cleanMarkdown(raw)
    }

    // MARK: - Metadata & Main Content Selection

    private static func extractMeta(from node: xmlNodePtr, into doc: inout ExtractedWebDocument, citationAuthors: inout [String]) {
        if isElement(node) {
            let tag = tagName(node)
            let id = attribute(node, "id").lowercased()
            switch tag {
            case "title":
                if doc.title.isEmpty {
                    doc.title = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case "meta":
                let name = attribute(node, "name").lowercased()
                let prop = attribute(node, "property").lowercased()
                let content = attribute(node, "content").trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    if prop == "og:title" || name == "twitter:title" {
                        if doc.title.isEmpty { doc.title = content }
                    } else if name == "citation_author" || prop == "dc.creator" || name == "dc.creator" {
                        let normalized = normalizeCitationAuthor(content)
                        if !normalized.isEmpty && !citationAuthors.contains(normalized) {
                            citationAuthors.append(normalized)
                        }
                    } else if (name == "author" || name == "sailthru.author" || prop == "article:author" || prop == "og:article:author"),
                              doc.author.isEmpty {
                        doc.author = content
                    } else if (prop == "article:published_time" || name == "pubdate" || name == "date"
                               || name == "publishdate" || name == "citation_publication_date" || name == "citation_date"),
                              doc.publishedAt.isEmpty {
                        doc.publishedAt = content
                    } else if (prop == "og:image" || name == "twitter:image"), doc.coverImage.isEmpty {
                        doc.coverImage = content
                    }
                }
            case "time":
                if doc.publishedAt.isEmpty {
                    let dt = attribute(node, "datetime").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !dt.isEmpty { doc.publishedAt = dt }
                }
            default:
                if id == "activity-name", doc.title.isEmpty {
                    let t = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { doc.title = t }
                } else if (id == "js_author_name" || id == "js_name"), doc.author.isEmpty {
                    let a = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !a.isEmpty { doc.author = a }
                } else if attribute(node, "itemprop").lowercased() == "author", doc.author.isEmpty {
                    let a = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !a.isEmpty && a.count < 100 { doc.author = a }
                }
            }
        }
        forEachChild(of: node) { extractMeta(from: $0, into: &doc, citationAuthors: &citationAuthors) }
    }

    private static func normalizeCitationAuthor(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comma = trimmed.firstIndex(of: ",") else { return trimmed }
        let last = trimmed[..<comma].trimmingCharacters(in: .whitespacesAndNewlines)
        let first = trimmed[trimmed.index(after: comma)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return first.isEmpty ? trimmed : "\(first) \(last)"
    }

    private static func findMainContent(root: xmlNodePtr) -> xmlNodePtr? {
        let selectors: [(xmlNodePtr) -> Bool] = [
            { isElement($0) && (classTokens($0).contains("ltx_document") || classTokens($0).contains("ltx_page_main")) },
            { isElement($0) && attribute($0, "id") == "js_content" },
            { isElement($0) && tagName($0) == "article" && textLength($0) > 200 },
            { isElement($0) && (tagName($0) == "main" || attribute($0, "role") == "main") && textLength($0) > 200 }
        ]
        for selector in selectors {
            var best: xmlNodePtr?
            var bestLen = 0
            func walk(_ n: xmlNodePtr) {
                if selector(n) {
                    let len = textLength(n)
                    if len > bestLen {
                        bestLen = len
                        best = n
                    }
                }
                forEachChild(of: n, walk)
            }
            walk(root)
            if let best { return best }
        }

        guard let body = findTag(root: root, tag: "body") else { return root }
        var best: xmlNodePtr?
        var bestScore = 0.0
        func walk(_ n: xmlNodePtr) {
            if isElement(n) {
                let tag = tagName(n)
                if skipTags.contains(tag) || (tag == "aside" && !isCalloutElement(n)) { return }
                if tag == "div" || tag == "section" || tag == "main" || tag == "article" {
                    let s = scoreCandidate(n)
                    if s > bestScore {
                        bestScore = s
                        best = n
                    }
                }
            }
            forEachChild(of: n, walk)
        }
        walk(body)
        return bestScore < 80 ? body : best
    }

    private static func scoreCandidate(_ node: xmlNodePtr) -> Double {
        let idClass = attribute(node, "id") + " " + attribute(node, "class")
        if hasKeyword(idClass, in: clutterTokens) && !hasKeyword(idClass, in: keepTokens) {
            return 0
        }
        var pChars = 0
        var linkChars = 0
        var totalChars = 0
        var pCount = 0

        func walk(_ cur: xmlNodePtr, inP: Bool, inA: Bool) {
            var nextInP = inP
            var nextInA = inA
            if isElement(cur) {
                let tag = tagName(cur)
                if skipTags.contains(tag) || (tag == "aside" && !isCalloutElement(cur)) || isHidden(cur) { return }
                if tag == "p" || tag == "pre" || tag == "li" {
                    nextInP = true
                    pCount += 1
                }
                if tag == "a" {
                    nextInA = true
                }
            } else if isText(cur) {
                let t = textContent(cur).trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
                if t > 0 {
                    totalChars += t
                    if nextInP { pChars += t }
                    if nextInA { linkChars += t }
                }
            }
            forEachChild(of: cur) { walk($0, inP: nextInP, inA: nextInA) }
        }
        walk(node, inP: false, inA: false)
        guard totalChars >= 120 else { return 0 }
        let linkRatio = Double(linkChars) / Double(totalChars)
        guard linkRatio <= 0.55 else { return 0 }
        var score = Double(pChars) + Double(totalChars) * 0.25 + Double(pCount) * 15.0
        score *= (1.0 - linkRatio * 0.8)
        if hasKeyword(idClass, in: keepTokens) {
            score *= 1.35
        }
        return score
    }

    // MARK: - Markdown Rendering

    private struct RenderState {
        var listDepth: Int = 0
        var ordered: Bool = false
        var itemIndex: Int = 0
        var inPre: Bool = false
        var inQuote: Bool = false
        var inHeading: Bool = false
        var strictClutter: Bool = true
        var skipHidden: Bool = true
    }

    private static func renderSubtree(_ node: xmlNodePtr, base: URL?, strictClutter: Bool, skipHidden: Bool) -> String {
        var output = ""
        var emittedImages: Set<String> = []
        let state = RenderState(strictClutter: strictClutter, skipHidden: skipHidden)
        renderNode(node, into: &output, base: base, state: state, emittedImages: &emittedImages)
        return cleanMarkdown(output)
    }

    private static func renderNode(_ node: xmlNodePtr, into out: inout String, base: URL?,
                                   state: RenderState, emittedImages: inout Set<String>) {
        if isText(node) {
            let raw = textContent(node)
            if state.inPre {
                out.append(raw)
                return
            }
            let txt = collapseSpaces(raw)
            if txt.isEmpty { return }
            if txt == " " {
                if let last = out.last, last != " ", last != "\n" {
                    out.append(" ")
                }
                return
            }
            out.append(txt)
            return
        }
        guard isElement(node) else {
            forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
            return
        }

        let tag = tagName(node)
        let classes = classTokens(node)

        // 1. Math containers & scripts (must run before skipTags so <script type="math/tex"> is captured).
        if !state.inPre, let math = WebMathMLToLaTeX.extract(from: node) {
            emitMath(math, into: &out)
            return
        }
        // Skip duplicate visual MathJax/KaTeX presentation layers if encountered directly.
        if classes.contains("mathjax_preview") || classes.contains("katex-html") {
            return
        }

        // 2. <noscript> lazy-image recovery (e.g. Medium/WordPress/Substack fallbacks).
        if tag == "noscript" {
            renderNoscriptImages(node, into: &out, base: base, emittedImages: &emittedImages)
            return
        }

        // 3. Callouts / admonitions (including <aside class="callout ...">).
        if let callout = detectCallout(node, classes: classes) {
            renderCallout(node, info: callout, into: &out, base: base, state: state, emittedImages: &emittedImages)
            return
        }

        // 4. Skip non-content tags & hidden nodes.
        if skipTags.contains(tag) || tag == "aside" {
            return
        }
        if state.skipHidden && isHidden(node) {
            return
        }
        let idClass = attribute(node, "id") + " " + attribute(node, "class")
        if state.strictClutter,
           (tag == "div" || tag == "section" || tag == "ul"),
           hasKeyword(idClass, in: clutterTokens),
           !hasKeyword(idClass, in: keepTokens),
           textLength(node) < 400 {
            return
        }

        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(tag.dropFirst()) ?? 1
            var hState = state
            hState.inHeading = true
            let txt = renderInline(node, base: base, state: hState, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureBlankLine(&out)
                out.append(String(repeating: "#", count: level))
                out.append(" ")
                out.append(txt)
                out.append("\n\n")
            }
        case "p":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureBlankLine(&out)
                writeLines(&out, txt, quote: state.inQuote)
                out.append("\n\n")
            }
        case "br":
            out.append("\n")
        case "hr":
            ensureBlankLine(&out)
            out.append("---\n\n")
        case "blockquote":
            ensureBlankLine(&out)
            var sub = ""
            var childState = state
            childState.inQuote = false
            forEachChild(of: node) { renderNode($0, into: &sub, base: base, state: childState, emittedImages: &emittedImages) }
            let trimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
                    out.append(line.isEmpty ? ">\n" : "> \(line)\n")
                }
                out.append("\n")
            }
        case "pre":
            ensureBlankLine(&out)
            let lang = detectCodeLang(node)
            let code = extractCodeBlockText(node)
            if !code.isEmpty {
                let fence = codeFence(for: code)
                out.append(fence)
                out.append(lang)
                out.append("\n")
                out.append(code)
                out.append("\n")
                out.append(fence)
                out.append("\n\n")
            }
        case "code":
            if state.inPre {
                out.append(collectPreText(node))
                return
            }
            let code = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
            if !code.isEmpty {
                let tick = code.contains("`") ? "``" : "`"
                let pad = (code.hasPrefix("`") || code.hasSuffix("`")) ? " " : ""
                out.append("\(tick)\(pad)\(code)\(pad)\(tick)")
            }
        case "strong", "b":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                out.append("**\(txt)**")
            }
        case "em", "i":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                out.append("*\(txt)*")
            }
        case "del", "s", "strike":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                out.append("~~\(txt)~~")
            }
        case "span":
            if isBoldStyle(attribute(node, "style")) {
                let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !txt.isEmpty {
                    out.append("**\(txt)**")
                }
            } else {
                forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
            }
        case "mp-common-mpaudio":
            let audioName = attribute(node, "name").trimmingCharacters(in: .whitespacesAndNewlines)
            if !audioName.isEmpty {
                ensureBlankLine(&out)
                out.append("Audio: \(audioName)\n\n")
            }
        case "a":
            if state.inHeading && isHeadingPermalinkAnchor(node) {
                return
            }
            let href = resolveHref(base: base, raw: attribute(node, "href"))
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if txt.isEmpty { return }
            if href.isEmpty || href.lowercased().hasPrefix("javascript:") || href.hasPrefix("#") {
                out.append(txt)
                return
            }
            out.append("[\(txt)](\(href))")
        case "picture":
            renderPicture(node, into: &out, base: base, emittedImages: &emittedImages)
        case "img":
            if let md = renderImage(node, base: base, emittedImages: &emittedImages) {
                out.append(md)
            }
        case "figcaption":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureNewline(&out)
                out.append("*\(txt)*\n\n")
            }
        case "ul", "ol":
            if state.listDepth == 0 {
                ensureBlankLine(&out)
            } else {
                ensureNewline(&out)
            }
            var childState = state
            childState.listDepth += 1
            childState.ordered = (tag == "ol")
            var idx = 0
            forEachChild(of: node) { child in
                if isElement(child), tagName(child) == "li" {
                    idx += 1
                    childState.itemIndex = idx
                    renderNode(child, into: &out, base: base, state: childState, emittedImages: &emittedImages)
                }
            }
            if state.listDepth == 0 {
                out.append("\n")
            }
        case "li":
            let indent = String(repeating: "  ", count: max(state.listDepth - 1, 0))
            let bullet = state.ordered ? "\(max(state.itemIndex, 1)). " : "- "
            var sub = ""
            forEachChild(of: node) { renderNode($0, into: &sub, base: base, state: state, emittedImages: &emittedImages) }
            let txt = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureNewline(&out)
                out.append(indent)
                out.append(bullet)
                out.append(txt.replacingOccurrences(of: "\n\n", with: "\n" + indent + "  "))
                out.append("\n")
            }
        case "dt":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureBlankLine(&out)
                out.append("**\(txt)**\n")
            }
        case "dd":
            let txt = renderInline(node, base: base, state: state, emittedImages: &emittedImages)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureNewline(&out)
                out.append(": \(txt)\n\n")
            }
        case "table":
            if classes.contains("rouge-table") || classes.contains("highlighttable") {
                // Syntax highlighter table: render only the code cell, skipping line-number gutter.
                forEachChild(of: node) { renderHighlighterTable($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
                return
            }
            ensureBlankLine(&out)
            renderTable(node, into: &out, base: base, state: state, emittedImages: &emittedImages)
            out.append("\n")
        default:
            let isBlock = blockWrapperTags.contains(tag)
            if isBlock { ensureNewline(&out) }
            forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
            if isBlock { ensureNewline(&out) }
        }
    }

    private static func emitMath(_ math: WebMathMLToLaTeX.ExtractedMath, into out: inout String) {
        let tex = math.latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tex.isEmpty else { return }
        if math.isBlock {
            ensureBlankLine(&out)
            out.append("$$\n\(tex)\n$$\n\n")
        } else {
            out.append("$\(tex)$")
        }
    }

    // MARK: - Headings & Callouts

    private static func isHeadingPermalinkAnchor(_ node: xmlNodePtr) -> Bool {
        let href = attribute(node, "href").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = attribute(node, "title").lowercased()
        let cls = attribute(node, "class").lowercased()
        let txt = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
        if txt.isEmpty { return true }
        if txt == "#" || txt == "¶" || txt == "§" || txt == "🔗" { return true }
        if title.contains("permalink") || cls.contains("permalink") || cls.contains("heading-anchor") || cls.contains("anchor-link") {
            return txt.count <= 4
        }
        if href.hasPrefix("#") && txt.count <= 2 && !txt.contains(where: \.isLetter) && !txt.contains(where: \.isNumber) {
            return true
        }
        return false
    }

    private struct CalloutInfo {
        let type: String
        let title: String
    }

    private static func isCalloutElement(_ node: xmlNodePtr) -> Bool {
        detectCallout(node, classes: classTokens(node)) != nil
    }

    private static func detectCallout(_ node: xmlNodePtr, classes: Set<String>) -> CalloutInfo? {
        let dataCallout = attribute(node, "data-callout").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !dataCallout.isEmpty {
            return CalloutInfo(type: dataCallout, title: "")
        }
        if classes.contains("markdown-alert") {
            let kind = classes.first(where: { $0.hasPrefix("markdown-alert-") && $0 != "markdown-alert-title" })
                .map { String($0.dropFirst("markdown-alert-".count)) } ?? "note"
            return CalloutInfo(type: kind, title: "")
        }
        if classes.contains("admonition") {
            let kind = classes.first(where: { admonitionTypes.contains($0) }) ?? "note"
            return CalloutInfo(type: kind, title: "")
        }
        if tagName(node) == "aside" {
            if let specific = classes.first(where: { $0.hasPrefix("callout-") }) {
                let kind = String(specific.dropFirst("callout-".count))
                return CalloutInfo(type: kind.isEmpty ? "note" : kind, title: "")
            }
            if classes.contains("callout") {
                return CalloutInfo(type: "note", title: "")
            }
        }
        return nil
    }

    private static func renderCallout(_ node: xmlNodePtr, info: CalloutInfo, into out: inout String,
                                      base: URL?, state: RenderState, emittedImages: inout Set<String>) {
        var title = info.title
        var bodyParts = ""
        var childState = state
        childState.inQuote = false

        forEachChild(of: node) { child in
            if isElement(child) {
                let cClasses = classTokens(child)
                if cClasses.contains("callout-title")
                    || cClasses.contains("markdown-alert-title")
                    || cClasses.contains("admonition-title") {
                    let t = collectText(child).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { title = t }
                    return
                }
            }
            renderNode(child, into: &bodyParts, base: base, state: childState, emittedImages: &emittedImages)
        }

        let trimmed = cleanMarkdown(bodyParts)
        guard !trimmed.isEmpty || !title.isEmpty else { return }
        ensureBlankLine(&out)
        let tagUpper = info.type.uppercased()
        if !title.isEmpty && title.caseInsensitiveCompare(info.type) != .orderedSame {
            out.append("> [!\(tagUpper)] \(title)\n")
        } else {
            out.append("> [!\(tagUpper)]\n")
        }
        if !trimmed.isEmpty {
            for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
                out.append(line.isEmpty ? ">\n" : "> \(line)\n")
            }
        }
        out.append("\n")
    }

    // MARK: - Images, Picture & Noscript

    private static func renderPicture(_ node: xmlNodePtr, into out: inout String, base: URL?,
                                      emittedImages: inout Set<String>) {
        var bestSrc = ""
        var alt = ""
        // Walk recursively because libxml2's HTML parser may nest <img> inside <source>.
        func walk(_ cur: xmlNodePtr) {
            if isElement(cur) {
                let t = tagName(cur)
                if t == "source", bestSrc.isEmpty {
                    let srcset = firstNonEmptyAttr(cur, ["srcset", "data-srcset"])
                    if let url = bestURLFromSrcset(srcset), !isPlaceholderImageSrc(url) {
                        bestSrc = url
                    }
                } else if t == "img" {
                    let imgSrc = bestImageSrc(for: cur)
                    if !imgSrc.isEmpty && !isPlaceholderImageSrc(imgSrc) {
                        bestSrc = imgSrc
                    }
                    let imgAlt = attribute(cur, "alt").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !imgAlt.isEmpty && alt.isEmpty { alt = imgAlt }
                }
            }
            forEachChild(of: cur, walk)
        }
        forEachChild(of: node, walk)
        let resolved = resolveHref(base: base, raw: bestSrc)
        guard !resolved.isEmpty, !isPlaceholderImageSrc(resolved) else { return }
        emittedImages.insert(resolved)
        out.append("![\(alt.isEmpty ? "image" : alt)](\(resolved))")
    }

    private static func renderImage(_ node: xmlNodePtr, base: URL?, emittedImages: inout Set<String>) -> String? {
        let rawSrc = bestImageSrc(for: node)
        let resolved = resolveHref(base: base, raw: rawSrc)
        guard !resolved.isEmpty, !resolved.lowercased().hasPrefix("data:") else { return nil }
        emittedImages.insert(resolved)
        let alt = attribute(node, "alt").trimmingCharacters(in: .whitespacesAndNewlines)
        return "![\(alt.isEmpty ? "image" : alt)](\(resolved))"
    }

    private static func renderNoscriptImages(_ node: xmlNodePtr, into out: inout String, base: URL?,
                                             emittedImages: inout Set<String>) {
        // libxml2 may parse <noscript> children as elements or raw text depending on parser state.
        var foundImg = false
        func walk(_ cur: xmlNodePtr) {
            if isElement(cur), tagName(cur) == "img" {
                let rawSrc = bestImageSrc(for: cur)
                let resolved = resolveHref(base: base, raw: rawSrc)
                if !resolved.isEmpty, !resolved.lowercased().hasPrefix("data:"), !emittedImages.contains(resolved) {
                    emittedImages.insert(resolved)
                    let alt = attribute(cur, "alt").trimmingCharacters(in: .whitespacesAndNewlines)
                    out.append("![\(alt.isEmpty ? "image" : alt)](\(resolved))")
                    foundImg = true
                }
            }
            forEachChild(of: cur, walk)
        }
        walk(node)
        if !foundImg {
            let raw = collectRawText(node)
            if raw.lowercased().contains("<img"),
               let fragmentDoc = parseHTMLDoc(utf8: Array("<html><body>\(raw)</body></html>".utf8), baseURL: base?.absoluteString ?? "") {
                defer { xmlFreeDoc(fragmentDoc) }
                if let root = xmlDocGetRootElement(fragmentDoc) {
                    walk(root)
                }
            }
        }
    }

    private static func bestImageSrc(for img: xmlNodePtr) -> String {
        let direct = attribute(img, "src").trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty && !isPlaceholderImageSrc(direct) {
            return direct
        }
        for attr in ["data-src", "data-original", "data-lazy-src", "data-image-loader"] {
            let val = attribute(img, attr).trimmingCharacters(in: .whitespacesAndNewlines)
            if !val.isEmpty && !isPlaceholderImageSrc(val) {
                return val
            }
        }
        for attr in ["srcset", "data-srcset", "data-lazy-srcset"] {
            let srcset = attribute(img, attr).trimmingCharacters(in: .whitespacesAndNewlines)
            if let picked = bestURLFromSrcset(srcset), !isPlaceholderImageSrc(picked) {
                return picked
            }
        }
        return direct
    }

    private static func isPlaceholderImageSrc(_ src: String) -> Bool {
        let low = src.lowercased()
        return low.hasPrefix("data:") || low.hasPrefix("javascript:") || low == "about:blank"
    }

    private static func bestURLFromSrcset(_ srcset: String) -> String? {
        guard !srcset.isEmpty else { return nil }
        var bestURL: String?
        var bestWidth = -1
        for entry in srcset.split(separator: ",") {
            let parts = entry.split(whereSeparator: \.isWhitespace)
            guard let urlPart = parts.first else { continue }
            let urlStr = String(urlPart)
            guard !urlStr.isEmpty, !isPlaceholderImageSrc(urlStr) else { continue }
            var width = 0
            if parts.count >= 2 {
                let desc = String(parts[1]).lowercased()
                if desc.hasSuffix("w"), let w = Int(desc.dropLast()) { width = w }
                else if desc.hasSuffix("x"), let x = Double(desc.dropLast()) { width = Int(x * 1000) }
            }
            if bestURL == nil || width > bestWidth {
                bestURL = urlStr
                bestWidth = width
            }
        }
        return bestURL
    }

    private static func firstNonEmptyAttr(_ node: xmlNodePtr, _ names: [String]) -> String {
        for name in names {
            let v = attribute(node, name).trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { return v }
        }
        return ""
    }

    // MARK: - Inline & Tables

    private static func renderInline(_ node: xmlNodePtr, base: URL?, state: RenderState,
                                     emittedImages: inout Set<String>) -> String {
        var out = ""
        forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
        return out
    }

    private static func renderHighlighterTable(_ node: xmlNodePtr, into out: inout String, base: URL?,
                                               state: RenderState, emittedImages: inout Set<String>) {
        if isElement(node), tagName(node) == "td" {
            let cls = classTokens(node)
            if cls.contains("gutter") || cls.contains("rouge-gutter") || cls.contains("linenos") {
                return
            }
            forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
            return
        }
        forEachChild(of: node) { renderHighlighterTable($0, into: &out, base: base, state: state, emittedImages: &emittedImages) }
    }

    private static func renderTable(_ table: xmlNodePtr, into out: inout String, base: URL?,
                                    state: RenderState, emittedImages: inout Set<String>) {
        var rows: [[String]] = []
        func walk(_ n: xmlNodePtr) {
            if isElement(n), tagName(n) == "tr" {
                var row: [String] = []
                forEachChild(of: n) { cell in
                    if isElement(cell), tagName(cell) == "th" || tagName(cell) == "td" {
                        let text = renderInline(cell, base: base, state: state, emittedImages: &emittedImages)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .replacingOccurrences(of: "\n", with: " ")
                            .replacingOccurrences(of: "|", with: "\\|")
                        row.append(text)
                    }
                }
                if !row.isEmpty { rows.append(row) }
                return
            }
            forEachChild(of: n, walk)
        }
        walk(table)
        guard !rows.isEmpty else { return }
        let cols = rows.map(\.count).max() ?? 0
        guard cols > 0 else { return }

        func writeRow(_ row: [String]) {
            out.append("|")
            for i in 0..<cols {
                out.append(" ")
                if i < row.count { out.append(row[i]) }
                out.append(" |")
            }
            out.append("\n")
        }
        writeRow(rows[0])
        out.append("|")
        for _ in 0..<cols { out.append(" --- |") }
        out.append("\n")
        for row in rows.dropFirst() {
            writeRow(row)
        }
    }

    // MARK: - Code Block Extraction (Defuddle-style)

    private static func detectCodeLang(_ pre: xmlNodePtr) -> String {
        func check(_ node: xmlNodePtr) -> String {
            for attr in ["data-lang", "data-language", "language"] {
                let raw = attribute(node, attr).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !raw.isEmpty { return raw }
            }
            let prefixes = ["language-", "lang-", "brush-", "syntax-", "highlight-", "code-snippet__", "code-"]
            for cls in attribute(node, "class").split(whereSeparator: \.isWhitespace) {
                let low = cls.lowercased()
                for prefix in prefixes where low.hasPrefix(prefix) {
                    let cand = String(low.dropFirst(prefix.count))
                    if !cand.isEmpty { return cand }
                }
                if low.hasSuffix("-code") {
                    let cand = String(low.dropLast("-code".count))
                    if knownCodeLanguages.contains(cand) { return cand }
                }
                if low.hasSuffix("-snippet") {
                    let cand = String(low.dropLast("-snippet".count))
                    if knownCodeLanguages.contains(cand) { return cand }
                }
                if knownCodeLanguages.contains(low) {
                    return low
                }
            }
            return ""
        }

        let own = check(pre)
        if !own.isEmpty { return own }
        var found = ""
        forEachChild(of: pre) { child in
            if found.isEmpty, isElement(child), tagName(child) == "code" {
                found = check(child)
            }
        }
        if !found.isEmpty { return found }
        if let parent = pre.pointee.parent, isElement(parent) {
            return check(parent)
        }
        return ""
    }

    private static func isCodeGutterOrChrome(_ node: xmlNodePtr) -> Bool {
        let tag = tagName(node)
        if tag == "button" || tag == "style" { return true }
        let cls = classTokens(node)
        let skipClasses: Set<String> = [
            "lnt", "lineno", "line-number", "line-numbers", "gutter", "rouge-gutter",
            "react-syntax-highlighter-line-number", "copy-button", "codeblock-button",
            "hover-info", "hover-container"
        ]
        if !cls.isDisjoint(with: skipClasses) { return true }
        for c in cls where c.contains("line-number") || c.contains("gutter") || c.contains("copy-btn") {
            return true
        }
        return false
    }

    private static func isCodeLineNode(_ node: xmlNodePtr) -> Bool {
        let tag = tagName(node)
        guard tag == "div" || tag == "span" else { return false }
        if hasAttribute(node, "data-line") || hasAttribute(node, "data-line-number") { return true }
        let cls = classTokens(node)
        return cls.contains("line") || cls.contains("ec-line") || cls.contains("cm-line")
    }

    private static func hasLineChildren(_ node: xmlNodePtr) -> Bool {
        var found = false
        forEachChild(of: node) { child in
            if !found, isElement(child), isCodeLineNode(child) { found = true }
        }
        return found
    }

    private static func extractCodeBlockText(_ pre: xmlNodePtr) -> String {
        let raw = collectPreText(pre)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        let dedented = dedent(raw)
        var lines = dedented.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private static func collectPreText(_ node: xmlNodePtr) -> String {
        var out = ""
        let parentHasLines = hasLineChildren(node)
        forEachChild(of: node) { cur in
            if isText(cur) {
                let text = textContent(cur)
                if parentHasLines && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return
                }
                out.append(text)
            } else if isElement(cur) {
                if isCodeGutterOrChrome(cur) { return }
                let t = tagName(cur)
                if t == "br" {
                    out.append("\n")
                    return
                }
                if isCodeLineNode(cur) {
                    var line = collectPreText(cur)
                    while line.hasSuffix("\n") { line.removeLast() }
                    out.append(line)
                    out.append("\n")
                    return
                }
                out.append(collectPreText(cur))
            }
        }
        return out
    }

    private static func dedent(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var minIndent = Int.max
        for line in lines {
            var count = 0
            var hasNonSpace = false
            for ch in line {
                if ch == " " { count += 1 }
                else if ch == "\t" { count += 4 }
                else { hasNonSpace = true; break }
            }
            if hasNonSpace { minIndent = min(minIndent, count) }
        }
        guard minIndent > 0 && minIndent != Int.max else { return text }
        return lines.map { line -> String in
            var remaining = minIndent
            var idx = line.startIndex
            while idx < line.endIndex && remaining > 0 {
                if line[idx] == " " { remaining -= 1 }
                else if line[idx] == "\t" { remaining -= 4 }
                else { break }
                idx = line.index(after: idx)
            }
            return String(line[idx...])
        }.joined(separator: "\n")
    }

    private static func codeFence(for code: String) -> String {
        var longest = 0
        var run = 0
        for ch in code {
            if ch == "`" {
                run += 1
                longest = max(longest, run)
            } else {
                run = 0
            }
        }
        return String(repeating: "`", count: max(3, longest + 1))
    }

    // MARK: - Style & Text Helpers

    private static func isBoldStyle(_ style: String) -> Bool {
        guard !style.isEmpty else { return false }
        let low = style.lowercased()
        guard let range = low.range(of: "font-weight") else { return false }
        let after = low[range.upperBound...].drop(while: { $0 == " " || $0 == "\t" || $0 == ":" })
        let token = after.prefix(while: { $0 != ";" && $0 != "!" && !$0.isWhitespace })
        if token == "bold" || token == "bolder" { return true }
        if let weight = Int(token), weight >= 700 { return true }
        return false
    }

    private static func collectText(_ node: xmlNodePtr) -> String {
        var out = ""
        func walk(_ cur: xmlNodePtr) {
            if isElement(cur), skipTags.contains(tagName(cur)) || isHidden(cur) { return }
            if isText(cur) { out.append(textContent(cur)) }
            forEachChild(of: cur, walk)
        }
        walk(node)
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func textLength(_ node: xmlNodePtr) -> Int {
        collectText(node).count
    }

    private static func resolveHref(base: URL?, raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let base else { return trimmed }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL.absoluteString ?? trimmed
    }

    private static func collapseSpaces(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return s.isEmpty ? "" : " "
        }
        let leading = s.first?.isWhitespace == true
        let trailing = s.last?.isWhitespace == true
        var mid = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if leading { mid = " " + mid }
        if trailing { mid += " " }
        return mid
    }

    private static func ensureNewline(_ out: inout String) {
        if let last = out.last, last != "\n" {
            out.append("\n")
        }
    }

    private static func ensureBlankLine(_ out: inout String) {
        if out.isEmpty || out.hasSuffix("\n\n") { return }
        if out.hasSuffix("\n") {
            out.append("\n")
        } else {
            out.append("\n\n")
        }
    }

    private static func writeLines(_ out: inout String, _ text: String, quote: Bool) {
        guard quote else {
            out.append(text)
            return
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            if index > 0 { out.append("\n") }
            out.append("> ")
            out.append(String(line))
        }
    }

    private static func cleanMarkdown(_ s: String) -> String {
        let normalized = s.replacingOccurrences(of: "\r\n", with: "\n")
        var out: [String] = []
        var blankRun = 0
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            while let last = line.last, last == " " || last == "\t" { line.removeLast() }
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 { out.append("") }
            } else {
                blankRun = 0
                out.append(line)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstHeading(in markdown: String) -> String {
        for line in markdown.split(separator: "\n") {
            if line.hasPrefix("# ") {
                return String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }
}
