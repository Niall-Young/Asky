import Foundation
import libxml2

/// Zero-dependency MathML-to-LaTeX and web math container extractor backed by libxml2
/// (adapted from what1f/webreadify & Defuddle, MIT License).
enum WebMathMLToLaTeX {
    struct ExtractedMath: Sendable, Equatable {
        let latex: String
        let isBlock: Bool
    }

    // MARK: - Math Container Recognition

    /// Extracts LaTeX from `<math>`, KaTeX, MathJax, MediaWiki math, `[data-latex]`/`[data-math]`,
    /// `script[type^="math/tex"]`, or `img.latex` nodes. Returns `nil` for non-math nodes.
    static func extract(from node: xmlNodePtr) -> ExtractedMath? {
        let tag = WebHTMLMarkdownExtractor.tagName(node)

        if tag == "script" {
            let type = WebHTMLMarkdownExtractor.attribute(node, "type").lowercased()
            guard type.hasPrefix("math/tex") || type.hasPrefix("math/katex") else { return nil }
            let tex = WebHTMLMarkdownExtractor.collectRawText(node).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tex.isEmpty else { return nil }
            return ExtractedMath(latex: tex, isBlock: type.contains("display"))
        }

        if tag == "math" {
            guard let tex = latexFromMathNode(node), !tex.isEmpty else { return nil }
            return ExtractedMath(latex: tex, isBlock: isBlockDisplay(node))
        }

        let cls = WebHTMLMarkdownExtractor.attribute(node, "class")
        let classes = Set(cls.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))

        if tag == "img", classes.contains("latex") || classes.contains("mwe-math-fallback-image-inline") || classes.contains("mwe-math-fallback-image-display") {
            let isBlock = classes.contains("mwe-math-fallback-image-display") || isBlockDisplay(node)
            if let alt = nonEmptyAttr(node, "alt") {
                return ExtractedMath(latex: alt, isBlock: isBlock)
            }
            if let src = nonEmptyAttr(node, "src"), let fromSrc = extractLatexFromImageSrc(src) {
                return ExtractedMath(latex: fromSrc, isBlock: isBlock)
            }
            return nil
        }

        if let direct = nonEmptyAttr(node, "data-latex") ?? nonEmptyAttr(node, "data-math") ?? nonEmptyAttr(node, "data-tex") {
            return ExtractedMath(latex: direct, isBlock: isBlockDisplay(node))
        }

        let isMathContainer = tag == "mjx-container"
            || tag == "mjx-math"
            || classes.contains("katex-display")
            || classes.contains("katex")
            || classes.contains("mathjax")
            || classes.contains("mathjax_display")
            || classes.contains("mwe-math-element")
            || classes.contains("ltx_equation")
            || classes.contains("ltx_equationgroup")

        guard isMathContainer else { return nil }

        // Avoid double-emitting nested `.katex` inside `.katex-display` or `<math>` inside container.
        let isBlock = classes.contains("katex-display")
            || classes.contains("mathjax_display")
            || classes.contains("ltx_equation")
            || classes.contains("ltx_equationgroup")
            || isBlockDisplay(node)

        if let annotation = findTeXAnnotation(in: node) {
            return ExtractedMath(latex: annotation, isBlock: isBlock)
        }
        if let mathNode = WebHTMLMarkdownExtractor.findTag(root: node, tag: "math"),
           let tex = latexFromMathNode(mathNode), !tex.isEmpty {
            return ExtractedMath(latex: tex, isBlock: isBlock || isBlockDisplay(mathNode))
        }
        if let scriptTex = findMathScript(in: node) {
            return ExtractedMath(latex: scriptTex.latex, isBlock: isBlock || scriptTex.isBlock)
        }
        if let dataMathML = nonEmptyAttr(node, "data-mathml"),
           let tex = convertMathMLString(dataMathML), !tex.isEmpty {
            return ExtractedMath(latex: tex, isBlock: isBlock)
        }
        return nil
    }

    static func convertMathMLString(_ mathML: String) -> String? {
        let utf8 = Array(mathML.utf8)
        guard !utf8.isEmpty else { return nil }
        let options = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue)
        let docPtr: htmlDocPtr? = utf8.withUnsafeBytes { buf in
            guard let ptr = buf.baseAddress?.assumingMemoryBound(to: CChar.self) else { return nil }
            return htmlReadMemory(ptr, Int32(buf.count), nil, "UTF-8", options)
        }
        guard let docPtr else { return nil }
        defer { xmlFreeDoc(docPtr) }
        guard let root = xmlDocGetRootElement(docPtr),
              let math = WebHTMLMarkdownExtractor.findTag(root: root, tag: "math") else { return nil }
        return latexFromMathNode(math)
    }

    static func latexFromMathNode(_ math: xmlNodePtr) -> String? {
        if let direct = nonEmptyAttr(math, "data-latex") ?? nonEmptyAttr(math, "data-math") ?? nonEmptyAttr(math, "alttext") {
            return normalizeTeX(direct)
        }
        if let annotation = findTeXAnnotation(in: math) {
            return normalizeTeX(annotation)
        }
        let converted = renderChildren(of: math)
        let cleaned = collapseMultiSpace(converted).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - MathML Tree Rendering

    private static func elementChildren(of node: xmlNodePtr) -> [xmlNodePtr] {
        var out: [xmlNodePtr] = []
        var child = node.pointee.children
        while let cur = child {
            if cur.pointee.type == XML_ELEMENT_NODE {
                out.append(cur)
            }
            child = cur.pointee.next
        }
        return out
    }

    private static func renderChildren(of node: xmlNodePtr) -> String {
        renderNodes(elementChildren(of: node))
    }

    private static func renderNodes(_ nodes: [xmlNodePtr]) -> String {
        var out = ""
        for node in nodes {
            let piece = render(node)
            if piece.isEmpty { continue }
            if endsWithLaTeXCommand(out), let first = piece.first, first.isLetter {
                out.append(" ")
            }
            out.append(piece)
        }
        return out
    }

    private static func group(_ el: xmlNodePtr?) -> String {
        guard let el else { return "{}" }
        return "{\(render(el))}"
    }

    private static func script(_ el: xmlNodePtr?) -> String {
        guard let el else { return "{}" }
        let inner = render(el)
        if inner.count == 1 { return inner }
        return "{\(inner)}"
    }

    private static func base(_ el: xmlNodePtr?) -> String {
        guard let el else { return "{}" }
        let text = render(el)
        if WebHTMLMarkdownExtractor.tagName(el) == "mrow" && elementChildren(of: el).count > 1 {
            return "{\(text)}"
        }
        return text
    }

    private static func render(_ el: xmlNodePtr) -> String {
        let tag = WebHTMLMarkdownExtractor.tagName(el)
        let kids = elementChildren(of: el)

        switch tag {
        case "semantics":
            if let ann = findTeXAnnotation(in: el) { return ann }
            return kids.first.map(render) ?? ""
        case "annotation", "annotation-xml":
            return ""
        case "mi":
            let text = rawTrimmedText(el)
            if text.count > 1 && text.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") }) {
                return knownFunctions.contains(text) ? "\\\(text)" : "\\mathrm{\(text)}"
            }
            return mapSymbol(text)
        case "mn":
            return rawTrimmedText(el)
        case "mo":
            return mapSymbol(rawTrimmedText(el))
        case "mtext":
            let text = WebHTMLMarkdownExtractor.collectRawText(el).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.isEmpty ? "\\ " : "\\text{\(text)}"
        case "mspace":
            return "\\ "
        case "mfrac":
            if WebHTMLMarkdownExtractor.attribute(el, "linethickness") == "0" {
                return "\\binom\(group(kids.first))\(group(kids.dropFirst().first))"
            }
            return "\\frac\(group(kids.first))\(group(kids.dropFirst().first))"
        case "msqrt":
            return "\\sqrt{\(renderNodes(kids))}"
        case "mroot":
            let index = kids.dropFirst().first.map(render) ?? ""
            return "\\sqrt[\(index)]\(group(kids.first))"
        case "msup":
            return base(kids.first) + "^" + script(kids.dropFirst().first)
        case "msub":
            return base(kids.first) + "_" + script(kids.dropFirst().first)
        case "msubsup":
            return base(kids.first) + "_" + script(kids.dropFirst().first) + "^" + script(kids.dropFirst(2).first)
        case "munder":
            let under = kids.dropFirst().first
            if let b = kids.first, isLargeOperator(b) {
                return render(b) + "_" + script(under)
            }
            return "\\underset\(group(under))\(group(kids.first))"
        case "mover":
            let over = kids.dropFirst().first
            if let accent = over.map(rawTrimmedText), let command = accents[accent] {
                return "\\\(command)\(group(kids.first))"
            }
            if let b = kids.first, isLargeOperator(b) {
                return render(b) + "^" + script(over)
            }
            return "\\overset\(group(over))\(group(kids.first))"
        case "munderover":
            let firstStr = kids.first.map(render) ?? ""
            return firstStr + "_" + script(kids.dropFirst().first) + "^" + script(kids.dropFirst(2).first)
        case "mfenced":
            let open = nonEmptyAttr(el, "open") ?? "("
            let close = nonEmptyAttr(el, "close") ?? ")"
            let sep = nonEmptyAttr(el, "separators") ?? ","
            return "\\left\(fence(open))" + kids.map(render).joined(separator: sep) + "\\right\(fence(close))"
        case "mtable":
            let rows = kids.filter {
                let t = WebHTMLMarkdownExtractor.tagName($0)
                return t == "mtr" || t == "mlabeledtr"
            }.map { row in
                elementChildren(of: row)
                    .filter { WebHTMLMarkdownExtractor.tagName($0) == "mtd" }
                    .map(render)
                    .joined(separator: " & ")
            }
            return "\\begin{matrix}" + rows.joined(separator: " \\\\ ") + "\\end{matrix}"
        case "menclose":
            return "\\boxed{\(renderNodes(kids))}"
        case "mphantom":
            return "\\phantom{\(renderNodes(kids))}"
        default:
            return renderNodes(kids)
        }
    }

    // MARK: - Helpers

    private static func findTeXAnnotation(in node: xmlNodePtr) -> String? {
        var found: String?
        func walk(_ cur: xmlNodePtr) {
            if found != nil { return }
            if cur.pointee.type == XML_ELEMENT_NODE, WebHTMLMarkdownExtractor.tagName(cur) == "annotation" {
                let enc = WebHTMLMarkdownExtractor.attribute(cur, "encoding").lowercased()
                if enc == "application/x-tex" || enc == "text/x-tex" || enc == "application/x-latex" {
                    let text = WebHTMLMarkdownExtractor.collectRawText(cur).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        found = normalizeTeX(text)
                        return
                    }
                }
            }
            var child = cur.pointee.children
            while let c = child {
                walk(c)
                child = c.pointee.next
            }
        }
        walk(node)
        return found
    }

    private static func findMathScript(in node: xmlNodePtr) -> ExtractedMath? {
        var found: ExtractedMath?
        func walk(_ cur: xmlNodePtr) {
            if found != nil { return }
            if cur.pointee.type == XML_ELEMENT_NODE, WebHTMLMarkdownExtractor.tagName(cur) == "script" {
                let type = WebHTMLMarkdownExtractor.attribute(cur, "type").lowercased()
                if type.hasPrefix("math/tex") || type.hasPrefix("math/katex") {
                    let text = WebHTMLMarkdownExtractor.collectRawText(cur).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        found = ExtractedMath(latex: normalizeTeX(text), isBlock: type.contains("display"))
                        return
                    }
                }
            }
            var child = cur.pointee.children
            while let c = child {
                walk(c)
                child = c.pointee.next
            }
        }
        walk(node)
        return found
    }

    private static func isBlockDisplay(_ node: xmlNodePtr) -> Bool {
        let display = WebHTMLMarkdownExtractor.attribute(node, "display").lowercased()
        if display == "block" || display == "true" { return true }
        let dataDisplay = WebHTMLMarkdownExtractor.attribute(node, "data-display").lowercased()
        if dataDisplay == "block" { return true }
        let cls = WebHTMLMarkdownExtractor.attribute(node, "class").lowercased()
        if cls.contains("display") || cls.contains("ltx_equation") { return true }
        return false
    }

    private static func extractLatexFromImageSrc(_ src: String) -> String? {
        guard let components = URLComponents(string: src),
              let items = components.queryItems else { return nil }
        for key in ["latex", "chl", "tex", "eq", "math"] {
            if let val = items.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame })?.value {
                let cleaned = val.replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    private static func nonEmptyAttr(_ node: xmlNodePtr, _ name: String) -> String? {
        let v = WebHTMLMarkdownExtractor.attribute(node, name).trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func rawTrimmedText(_ node: xmlNodePtr) -> String {
        WebHTMLMarkdownExtractor.collectRawText(node).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeTeX(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip redundant outer % comments or invisible math separators.
        s = s.replacingOccurrences(of: "\u{2061}", with: "")
            .replacingOccurrences(of: "\u{2062}", with: "")
            .replacingOccurrences(of: "\u{2063}", with: "")
            .replacingOccurrences(of: "\u{2064}", with: "")
        return s
    }

    private static func endsWithLaTeXCommand(_ s: String) -> Bool {
        guard let last = s.last, last.isLetter else { return false }
        var idx = s.endIndex
        while idx > s.startIndex {
            idx = s.index(before: idx)
            let ch = s[idx]
            if ch.isLetter { continue }
            return ch == "\\"
        }
        return false
    }

    private static func collapseMultiSpace(_ s: String) -> String {
        var out = ""
        var prevSpace = false
        for ch in s {
            if ch == " " {
                if !prevSpace { out.append(ch) }
                prevSpace = true
            } else {
                prevSpace = false
                out.append(ch)
            }
        }
        return out
    }

    private static func isLargeOperator(_ el: xmlNodePtr) -> Bool {
        WebHTMLMarkdownExtractor.tagName(el) == "mo"
            && ["∑", "∏", "∫", "⋃", "⋂", "lim", "max", "min"].contains(rawTrimmedText(el))
    }

    private static func fence(_ text: String) -> String {
        switch text {
        case "{": return "\\{"
        case "}": return "\\}"
        case "": return "."
        case "⟨": return "\\langle"
        case "⟩": return "\\rangle"
        case "|": return "|"
        case "‖": return "\\|"
        default: return text
        }
    }

    private static let knownFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "log", "ln", "exp", "lim", "max", "min", "sup", "inf", "det",
        "arg", "deg", "dim", "gcd", "hom", "ker", "Pr", "sinh", "cosh", "tanh", "arcsin", "arccos", "arctan",
    ]

    private static let accents: [String: String] = [
        "^": "hat", "ˆ": "hat", "~": "tilde", "˜": "tilde", "¯": "bar", "‾": "overline", "→": "vec", "˙": "dot",
        "¨": "ddot", "ˇ": "check",
    ]

    private static let symbols: [String: String] = [
        "α": "\\alpha", "β": "\\beta", "γ": "\\gamma", "δ": "\\delta", "ε": "\\epsilon", "ϵ": "\\epsilon",
        "ζ": "\\zeta", "η": "\\eta", "θ": "\\theta", "ι": "\\iota", "κ": "\\kappa", "λ": "\\lambda", "μ": "\\mu",
        "ν": "\\nu", "ξ": "\\xi", "π": "\\pi", "ρ": "\\rho", "σ": "\\sigma", "τ": "\\tau", "υ": "\\upsilon",
        "φ": "\\phi", "ϕ": "\\phi", "χ": "\\chi", "ψ": "\\psi", "ω": "\\omega", "Γ": "\\Gamma", "Δ": "\\Delta",
        "Θ": "\\Theta", "Λ": "\\Lambda", "Ξ": "\\Xi", "Π": "\\Pi", "Σ": "\\Sigma", "Φ": "\\Phi", "Ψ": "\\Psi",
        "Ω": "\\Omega", "∞": "\\infty", "∑": "\\sum", "∏": "\\prod", "∫": "\\int", "∮": "\\oint", "∂": "\\partial",
        "∇": "\\nabla", "±": "\\pm", "∓": "\\mp", "×": "\\times", "÷": "\\div", "·": "\\cdot", "⋅": "\\cdot",
        "∘": "\\circ", "≤": "\\leq", "≥": "\\geq", "≠": "\\neq", "≈": "\\approx", "≡": "\\equiv", "∼": "\\sim",
        "≅": "\\cong", "∝": "\\propto", "∈": "\\in", "∉": "\\notin", "⊂": "\\subset", "⊆": "\\subseteq",
        "⊃": "\\supset", "⊇": "\\supseteq", "∪": "\\cup", "∩": "\\cap", "∅": "\\emptyset", "∀": "\\forall",
        "∃": "\\exists", "¬": "\\neg", "∧": "\\wedge", "∨": "\\vee", "→": "\\to", "←": "\\leftarrow",
        "↔": "\\leftrightarrow", "⇒": "\\Rightarrow", "⇐": "\\Leftarrow", "⇔": "\\Leftrightarrow", "↦": "\\mapsto",
        "…": "\\ldots", "⋯": "\\cdots", "⋮": "\\vdots", "⋱": "\\ddots", "′": "'", "″": "''", "ℝ": "\\mathbb{R}",
        "ℕ": "\\mathbb{N}", "ℤ": "\\mathbb{Z}", "ℚ": "\\mathbb{Q}", "ℂ": "\\mathbb{C}", "ℓ": "\\ell", "ℏ": "\\hbar",
        "⟨": "\\langle", "⟩": "\\rangle", "∥": "\\parallel", "⊥": "\\perp", "√": "\\surd", "⊗": "\\otimes",
        "⊕": "\\oplus", "{": "\\{", "}": "\\}", "%": "\\%", "#": "\\#", "&": "\\&", "_": "\\_",
        "−": "-", "\u{2061}": "", "\u{2062}": "", "\u{2063}": "", "\u{2064}": "",
    ]

    private static func mapSymbol(_ text: String) -> String {
        if let mapped = symbols[text] { return mapped }
        if text.unicodeScalars.count > 1 {
            return text.map { symbols[String($0)] ?? String($0) }.joined()
        }
        return text
    }
}
