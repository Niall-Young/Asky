import Foundation
import libxml2

/// Readable Markdown and metadata extracted from raw HTML without executing scripts.
public struct ExtractedWebDocument: Sendable, Equatable {
    public var title: String
    public var author: String
    public var publishedAt: String
    public var markdown: String
    public var parser: String

    public init(title: String = "", author: String = "", publishedAt: String = "", markdown: String = "", parser: String = "local-html") {
        self.title = title
        self.author = author
        self.publishedAt = publishedAt
        self.markdown = markdown
        self.parser = parser
    }
}

/// Defuddle-style HTML main-content extractor and Markdown renderer backed by macOS system libxml2.
public enum WebHTMLMarkdownExtractor {
    private static let skipTags: Set<String> = [
        "script", "style", "noscript", "svg", "iframe", "canvas", "template",
        "form", "nav", "footer", "aside", "button", "input", "select", "textarea", "dialog"
    ]

    private static let clutterTokens: Set<String> = [
        "nav", "navbar", "sidebar", "side-bar", "footer", "header", "breadcrumb",
        "comment", "comments", "cookie", "banner", "popup", "modal", "advert", "ads",
        "promo", "sponsor", "share", "social", "related", "recommend", "newsletter",
        "subscribe", "toc", "table-of-contents", "menu", "toolbar"
    ]

    private static let keepTokens: Set<String> = [
        "article", "content", "main", "post", "entry", "markdown", "prose", "story",
        "body", "doc", "docs", "readme", "rich_media_content", "js_content"
    ]

    private static let blockWrapperTags: Set<String> = [
        "div", "section", "article", "main", "header", "figure", "figcaption"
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

    public static func extract(html rawHTML: String, baseURL: String) -> ExtractedWebDocument {
        let utf8 = Array(rawHTML.utf8)
        guard !utf8.isEmpty else {
            return ExtractedWebDocument(parser: "local-html")
        }
        let parseOptions = Int32(
            HTML_PARSE_RECOVER.rawValue
            | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue
            | HTML_PARSE_NONET.rawValue
        )
        let docPtr: htmlDocPtr? = utf8.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress?.assumingMemoryBound(to: CChar.self) else { return nil }
            return htmlReadMemory(baseAddress, Int32(buffer.count), baseURL, "UTF-8", parseOptions)
        }
        guard let docPtr else {
            return ExtractedWebDocument(parser: "local-html")
        }
        defer { xmlFreeDoc(docPtr) }
        guard let root = xmlDocGetRootElement(docPtr) else {
            return ExtractedWebDocument(parser: "local-html")
        }

        let base = URL(string: baseURL)
        var doc = ExtractedWebDocument(parser: "local-html")
        extractMeta(from: root, into: &doc)

        let contentNode = findMainContent(root: root) ?? findTag(root: root, tag: "body") ?? root
        var output = ""
        renderNode(contentNode, into: &output, base: base, state: RenderState())
        let markdown = cleanMarkdown(output)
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

    // MARK: - DOM Helpers

    private static func tagName(_ node: xmlNodePtr) -> String {
        guard let name = node.pointee.name else { return "" }
        return String(cString: name).lowercased()
    }

    private static func isElement(_ node: xmlNodePtr) -> Bool {
        node.pointee.type == XML_ELEMENT_NODE
    }

    private static func isText(_ node: xmlNodePtr) -> Bool {
        node.pointee.type == XML_TEXT_NODE || node.pointee.type == XML_CDATA_SECTION_NODE
    }

    private static func textContent(_ node: xmlNodePtr) -> String {
        guard let content = node.pointee.content else { return "" }
        return String(cString: content)
    }

    private static func attribute(_ node: xmlNodePtr, _ name: String) -> String {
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

    private static func hasAttribute(_ node: xmlNodePtr, _ name: String) -> Bool {
        name.withCString { xmlHasProp(node, UnsafePointer<xmlChar>(OpaquePointer($0))) != nil }
    }

    private static func forEachChild(of node: xmlNodePtr, _ body: (xmlNodePtr) -> Void) {
        var child = node.pointee.children
        while let current = child {
            body(current)
            child = current.pointee.next
        }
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

    // MARK: - Metadata & Main Content Selection

    private static func extractMeta(from node: xmlNodePtr, into doc: inout ExtractedWebDocument) {
        if isElement(node) {
            switch tagName(node) {
            case "title":
                if doc.title.isEmpty {
                    doc.title = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case "meta":
                let name = attribute(node, "name").lowercased()
                let prop = attribute(node, "property").lowercased()
                let content = attribute(node, "content").trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    if prop == "og:title", doc.title.isEmpty {
                        doc.title = content
                    } else if (name == "author" || prop == "article:author" || prop == "og:article:author"), doc.author.isEmpty {
                        doc.author = content
                    } else if (prop == "article:published_time" || name == "pubdate" || name == "date" || name == "publishdate"),
                              doc.publishedAt.isEmpty {
                        doc.publishedAt = content
                    }
                }
            case "time":
                if doc.publishedAt.isEmpty {
                    let dt = attribute(node, "datetime").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !dt.isEmpty { doc.publishedAt = dt }
                }
            default:
                break
            }
        }
        forEachChild(of: node) { extractMeta(from: $0, into: &doc) }
    }

    private static func findTag(root: xmlNodePtr, tag: String) -> xmlNodePtr? {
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

    private static func findMainContent(root: xmlNodePtr) -> xmlNodePtr? {
        let selectors: [(xmlNodePtr) -> Bool] = [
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
                if skipTags.contains(tag) { return }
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
                if skipTags.contains(tag) || isHidden(cur) { return }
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
    }

    private static func renderNode(_ node: xmlNodePtr, into out: inout String, base: URL?, state: RenderState) {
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
            forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state) }
            return
        }

        let tag = tagName(node)
        if skipTags.contains(tag) || isHidden(node) {
            return
        }
        let idClass = attribute(node, "id") + " " + attribute(node, "class")
        if (tag == "div" || tag == "section" || tag == "ul"),
           hasKeyword(idClass, in: clutterTokens),
           !hasKeyword(idClass, in: keepTokens),
           textLength(node) < 400 {
            return
        }

        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(tag.dropFirst()) ?? 1
            let txt = renderInline(node, base: base).trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureBlankLine(&out)
                out.append(String(repeating: "#", count: level))
                out.append(" ")
                out.append(txt)
                out.append("\n\n")
            }
        case "p":
            let txt = renderInline(node, base: base).trimmingCharacters(in: .whitespacesAndNewlines)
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
            forEachChild(of: node) { renderNode($0, into: &sub, base: base, state: childState) }
            let trimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
                    out.append("> ")
                    out.append(String(line))
                    out.append("\n")
                }
                out.append("\n")
            }
        case "pre":
            ensureBlankLine(&out)
            let lang = detectCodeLang(node)
            var code = collectPreText(node)
            while code.hasSuffix("\n") { code.removeLast() }
            if !code.isEmpty {
                out.append("```")
                out.append(lang)
                out.append("\n")
                out.append(code)
                out.append("\n```\n\n")
            }
        case "code":
            if state.inPre {
                out.append(collectPreText(node))
                return
            }
            let code = collectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
            if !code.isEmpty {
                out.append("`")
                out.append(code.replacingOccurrences(of: "`", with: "'"))
                out.append("`")
            }
        case "strong", "b":
            let txt = renderInline(node, base: base).trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                out.append("**")
                out.append(txt)
                out.append("**")
            }
        case "em", "i":
            let txt = renderInline(node, base: base).trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                out.append("*")
                out.append(txt)
                out.append("*")
            }
        case "a":
            let href = resolveHref(base: base, raw: attribute(node, "href"))
            let txt = renderInline(node, base: base).trimmingCharacters(in: .whitespacesAndNewlines)
            if txt.isEmpty { return }
            if href.isEmpty || href.lowercased().hasPrefix("javascript:") || href.hasPrefix("#") {
                out.append(txt)
                return
            }
            out.append("[")
            out.append(txt)
            out.append("](")
            out.append(href)
            out.append(")")
        case "img":
            var src = attribute(node, "src").trimmingCharacters(in: .whitespacesAndNewlines)
            if src.isEmpty || src.lowercased().hasPrefix("data:") {
                let dataSrc = attribute(node, "data-src").trimmingCharacters(in: .whitespacesAndNewlines)
                if !dataSrc.isEmpty { src = dataSrc }
            }
            src = resolveHref(base: base, raw: src)
            if src.isEmpty || src.lowercased().hasPrefix("data:") { return }
            var alt = attribute(node, "alt").trimmingCharacters(in: .whitespacesAndNewlines)
            if alt.isEmpty { alt = "image" }
            out.append("![")
            out.append(alt)
            out.append("](")
            out.append(src)
            out.append(")")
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
                    renderNode(child, into: &out, base: base, state: childState)
                }
            }
            if state.listDepth == 0 {
                out.append("\n")
            }
        case "li":
            let indent = String(repeating: "  ", count: max(state.listDepth - 1, 0))
            let bullet = state.ordered ? "\(max(state.itemIndex, 1)). " : "- "
            var sub = ""
            forEachChild(of: node) { renderNode($0, into: &sub, base: base, state: state) }
            let txt = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                ensureNewline(&out)
                out.append(indent)
                out.append(bullet)
                out.append(txt.replacingOccurrences(of: "\n\n", with: "\n" + indent + "  "))
                out.append("\n")
            }
        case "table":
            ensureBlankLine(&out)
            renderTable(node, into: &out, base: base)
            out.append("\n")
        default:
            let isBlock = blockWrapperTags.contains(tag)
            if isBlock { ensureNewline(&out) }
            forEachChild(of: node) { renderNode($0, into: &out, base: base, state: state) }
            if isBlock { ensureNewline(&out) }
        }
    }

    private static func renderInline(_ node: xmlNodePtr, base: URL?) -> String {
        var out = ""
        forEachChild(of: node) { renderNode($0, into: &out, base: base, state: RenderState()) }
        return out
    }

    private static func renderTable(_ table: xmlNodePtr, into out: inout String, base: URL?) {
        var rows: [[String]] = []
        func walk(_ n: xmlNodePtr) {
            if isElement(n), tagName(n) == "tr" {
                var row: [String] = []
                forEachChild(of: n) { cell in
                    if isElement(cell), tagName(cell) == "th" || tagName(cell) == "td" {
                        let text = renderInline(cell, base: base)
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

    private static func detectCodeLang(_ pre: xmlNodePtr) -> String {
        func check(_ node: xmlNodePtr) -> String {
            for cls in attribute(node, "class").split(whereSeparator: \.isWhitespace) {
                let low = cls.lowercased()
                if low.hasPrefix("language-") { return String(low.dropFirst("language-".count)) }
                if low.hasPrefix("lang-") { return String(low.dropFirst("lang-".count)) }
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
        return found
    }

    private static func collectPreText(_ node: xmlNodePtr) -> String {
        var out = ""
        func walk(_ cur: xmlNodePtr) {
            if isText(cur) {
                out.append(textContent(cur))
            } else if isElement(cur), tagName(cur) == "br" {
                out.append("\n")
            }
            forEachChild(of: cur, walk)
        }
        walk(node)
        return out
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
