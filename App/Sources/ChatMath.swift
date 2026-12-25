import AppKit
import CoreText
import SwiftUI
@preconcurrency import SwiftMath
import Theme

/// Presentation-only conversion: history and message copying retain the original LaTeX.
enum ChatMath {
    struct Formula {
        let source: String
        let display: Bool
    }

    static func formula(_ url: URL?) -> Formula? {
        guard let url, url.scheme == "asky-math",
              let data = Data(base64Encoded: String(url.path.dropFirst())),
              let source = String(data: data, encoding: .utf8) else { return nil }
        return Formula(source: source, display: url.host == "display")
    }

    /// Protect code, escaped delimiters, and Markdown link/image destinations before math parsing.
    static func markdown(_ source: String) -> String {
        let chars = Array(source)
        let count = chars.count
        var result = ""
        result.reserveCapacity(source.utf8.count)
        var i = 0
        var fence: (Character, Int)?

        @inline(__always)
        func matches2(_ a: Character, _ b: Character, at index: Int) -> Bool {
            index + 1 < count && chars[index] == a && chars[index + 1] == b
        }

        @inline(__always)
        func matches4Spaces(at index: Int) -> Bool {
            index + 3 < count
                && chars[index] == " " && chars[index + 1] == " "
                && chars[index + 2] == " " && chars[index + 3] == " "
        }

        @inline(__always)
        func matchesBackticks(_ runLength: Int, at index: Int) -> Bool {
            guard index + runLength <= count else { return false }
            for offset in 0..<runLength where chars[index + offset] != "`" { return false }
            return index + runLength == count || chars[index + runLength] != "`"
        }

        // Monotonic failure frontiers: once scanning for an unclosed delimiter reaches `end`
        // (line/paragraph break or EOF), any later opener of the same kind before `end` cannot close.
        var failedBacktickLengths = Set<Int>()
        var failedDoubleDollarUntil = -1
        var failedDisplayBracketUntil = -1
        var failedInlineParenUntil = -1
        var failedSingleDollarUntil = -1

        while i < count {
            if i == 0 || chars[i - 1] == "\n" {
                if fence == nil && (matches4Spaces(at: i) || chars[i] == "\t") {
                    var end = i
                    while end < count && chars[end] != "\n" { end += 1 }
                    result.append(contentsOf: chars[i..<end]); i = end; continue
                }
                var start = i
                while start < count && start - i < 3 && chars[start] == " " { start += 1 }
                if start < count && (chars[start] == "`" || chars[start] == "~") {
                    var end = start
                    while end < count && chars[end] == chars[start] { end += 1 }
                    if end - start >= 3 {
                        if let active = fence {
                            if active.0 == chars[start] && end - start >= active.1 { fence = nil }
                        } else { fence = (chars[start], end - start) }
                        while end < count && chars[end] != "\n" { end += 1 }
                        result.append(contentsOf: chars[i..<end]); i = end; continue
                    }
                }
            }
            if fence != nil { result.append(chars[i]); i += 1; continue }
            if chars[i] == "`" {
                var end = i
                while end < count && chars[end] == "`" { end += 1 }
                let runLength = end - i
                if !failedBacktickLengths.contains(runLength) {
                    var close = end
                    while close < count {
                        if chars[close] == "`" {
                            if matchesBackticks(runLength, at: close) { break }
                            while close < count && chars[close] == "`" { close += 1 }
                        } else {
                            close += 1
                        }
                    }
                    if close < count {
                        end = close + runLength
                    } else {
                        failedBacktickLengths.insert(runLength)
                    }
                }
                result.append(contentsOf: chars[i..<end]); i = end; continue
            }
            if matches2("]", "(", at: i) {
                var end = i + 2
                var depth = 1
                while end < count && depth > 0 {
                    if chars[end] == "\\" { end = min(count, end + 2); continue }
                    if chars[end] == "(" { depth += 1 }
                    if chars[end] == ")" { depth -= 1 }
                    end += 1
                }
                result.append(contentsOf: chars[i..<end]); i = end; continue
            }

            enum MathOpener { case doubleDollar, displayBracket, inlineParen, singleDollar }
            let kind: MathOpener?
            if matches2("$", "$", at: i) { kind = .doubleDollar }
            else if matches2("\\", "[", at: i) { kind = .displayBracket }
            else if matches2("\\", "(", at: i) { kind = .inlineParen }
            else if chars[i] == "$" { kind = .singleDollar }
            else { kind = nil }

            if let kind {
                let openerLen: Int
                let closerLen: Int
                let display: Bool
                let failedUntil: Int
                switch kind {
                case .doubleDollar:
                    openerLen = 2; closerLen = 2; display = true; failedUntil = failedDoubleDollarUntil
                case .displayBracket:
                    openerLen = 2; closerLen = 2; display = true; failedUntil = failedDisplayBracketUntil
                case .inlineParen:
                    openerLen = 2; closerLen = 2; display = false; failedUntil = failedInlineParenUntil
                case .singleDollar:
                    openerLen = 1; closerLen = 1; display = false; failedUntil = failedSingleDollarUntil
                }

                if i >= failedUntil {
                    let start = i + openerLen
                    var end = start
                    var matchedCloser = false
                    while end < count {
                        switch kind {
                        case .doubleDollar:
                            if matches2("$", "$", at: end) { matchedCloser = true }
                        case .displayBracket:
                            if matches2("\\", "]", at: end) { matchedCloser = true }
                        case .inlineParen:
                            if matches2("\\", ")", at: end) { matchedCloser = true }
                        case .singleDollar:
                            if chars[end] == "$" { matchedCloser = true }
                        }
                        if matchedCloser { break }
                        if display && matches2("\n", "\n", at: end) { break }
                        if !display && chars[end] == "\n" { break }
                        if chars[end] == "\\" { end += 1 }
                        end += 1
                    }
                    if !matchedCloser {
                        switch kind {
                        case .doubleDollar: failedDoubleDollarUntil = max(failedDoubleDollarUntil, end)
                        case .displayBracket: failedDisplayBracketUntil = max(failedDisplayBracketUntil, end)
                        case .inlineParen: failedInlineParenUntil = max(failedInlineParenUntil, end)
                        case .singleDollar: failedSingleDollarUntil = max(failedSingleDollarUntil, end)
                        }
                    } else {
                        let latex = String(chars[start..<end])
                        let validEdges = display || (latex.first?.isWhitespace == false && latex.last?.isWhitespace == false)
                        // Dollar amounts such as $20 and $30 are ordinary prose.
                        let currency = kind == .singleDollar && latex.first?.isNumber == true
                            && end + 1 < count && chars[end + 1].isNumber
                        if !latex.isEmpty && validEdges && !currency {
                            let encoded = Data(latex.utf8).base64EncodedString()
                            let image = "![formula](asky-math://\(display ? "display" : "inline")/\(encoded))"
                            result += display ? "\n\n\(image)\n\n" : image
                            i = end + closerLen; continue
                        }
                    }
                }
            }
            if chars[i] == "\\", i + 1 < count {
                result.append(chars[i])
                result.append(chars[i + 1])
                i += 2
            } else { result.append(chars[i]); i += 1 }
        }
        return result
    }
}

@MainActor
enum ChatMathRenderer {
    final class Rendered {
        let image: NSImage
        let descent: CGFloat
        init(image: NSImage, descent: CGFloat) { self.image = image; self.descent = descent }
    }
    private struct Key: Hashable {
        let formula: String
        let display: Bool
        let fontSize: CGFloat
        let color: NSColor
        let appearance: NSAppearance.Name
    }

    private struct Entry {
        let rendered: Rendered
        let cost: Int
        var lastUse: UInt64
    }

    // Access is main-actor isolated. Keep the hit path constant time and bound
    // the eviction scan to a small number of images, even for tiny formulae.
    private static var cache: [Key: Entry] = [:]
    private static var clock: UInt64 = 0
    private static var bytes = 0
    private static let byteLimit = 32 * 1024 * 1024

    static func purgeCache() {
        cache.removeAll()
        bytes = 0
    }

    private static func insert(_ rendered: Rendered, key: Key, cost: Int) {
        guard cost <= byteLimit else { return }
        while cache.count >= 256 || bytes + cost > byteLimit {
            guard let oldest = cache.min(by: { $0.value.lastUse < $1.value.lastUse }) else { break }
            bytes -= oldest.value.cost
            cache.removeValue(forKey: oldest.key)
        }
        cache[key] = Entry(rendered: rendered, cost: cost, lastUse: clock)
        bytes += cost
    }

    static func sourceImage(_ source: String, color: NSColor) -> NSImage {
        let clampedSource = source.count > 512 ? String(source.prefix(512)) + "…" : source
        let drawFont: CTFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        let ctAttrs: [CFString: Any] = [
            kCTFontAttributeName: drawFont,
            kCTForegroundColorAttributeName: color.cgColor,
        ]
        guard !clampedSource.isEmpty,
              let attributed = CFAttributedStringCreate(
                  kCFAllocatorDefault,
                  clampedSource as CFString,
                  ctAttrs as CFDictionary
              ) else {
            return NSImage(size: NSSize(width: 1, height: 1))
        }
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let width = min(4096, max(1, Int(ceil(rawWidth))))
        let height = min(1024, max(1, Int(ceil(ascent + descent))))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
            return NSImage(size: NSSize(width: width, height: height))
        }
        let ctx = graphics.cgContext
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 0, y: descent)
        CTLineDraw(line, ctx)
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    static func render(_ formula: ChatMath.Formula, color: NSColor, fontSize: CGFloat? = nil) -> Rendered? {
        let resolvedFontSize = fontSize ?? (formula.display ? 18 : 14)
        let key = Key(formula: formula.source, display: formula.display, fontSize: resolvedFontSize,
                      color: color, appearance: NSAppearance.currentDrawing().name)
        clock &+= 1
        if let hit = cache[key] {
            cache[key]?.lastUse = clock
            return hit.rendered
        }
        // Bound layout work for malformed or unexpectedly large streamed output.
        guard formula.source.count < 8192 else { return nil }
        guard let mathList = buildMathList(from: formula.source) else { return nil }
        let label = MTMathUILabel()
        label.fontSize = resolvedFontSize
        label.labelMode = formula.display ? .display : .text
        label.textColor = color
        label.mathList = mathList
        label.frame = NSRect(origin: .zero, size: label.fittingSize)
        label.layout()
        guard let display = label.displayList else { return nil }
        let size = NSSize(width: ceil(display.width) + 4, height: ceil(display.ascent + display.descent) + 4)
        guard size.width > 4, size.width < 16000, size.height < 4000 else { return nil }
        // Draw immediately on the main actor; the resulting image contains no deferred math work.
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.cgContext.scaleBy(x: 2, y: 2)
        context.cgContext.translateBy(x: 2, y: 2)
        display.draw(context.cgContext)
        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        let rendered = Rendered(image: image, descent: display.descent + 2)
        insert(rendered, key: key, cost: bitmap.bytesPerRow * bitmap.pixelsHigh)
        return rendered
    }

    /// SwiftMath drops characters outside ASCII, Cyrillic, and a fixed accented Latin table.
    /// Preserve CJK and other Unicode text by round-tripping contiguous runs through ASCII placeholders
    /// so CoreText renders them via system font fallback while keeping TeX spacing and layout intact.
    private static func buildMathList(from source: String) -> MTMathList? {
        let needsSubstitution = source.contains { !$0.isASCII && MTMathAtomFactory.atom(forCharacter: $0) == nil }
        if !needsSubstitution {
            var error: NSError?
            let list = MTMathListBuilder.build(fromString: source, error: &error)
            return error == nil ? list : nil
        }

        var prefix = "ASKYPH"
        while source.contains(prefix) { prefix += "X" }

        var sanitized = ""
        sanitized.reserveCapacity(source.count + 32)
        var replacements: [String] = []
        let chars = Array(source)
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if !ch.isASCII && MTMathAtomFactory.atom(forCharacter: ch) == nil {
                var end = index + 1
                while end < chars.count, !chars[end].isASCII, MTMathAtomFactory.atom(forCharacter: chars[end]) == nil {
                    end += 1
                }
                let id = replacements.count
                replacements.append(String(chars[index..<end]))
                sanitized += "{\(prefix)\(id)Z}"
                index = end
            } else {
                sanitized.append(ch)
                index += 1
            }
        }

        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: sanitized, error: &error), error == nil else {
            return nil
        }
        restorePlaceholders(in: list, prefixChars: Array(prefix).map(String.init), replacements: replacements)
        return list
    }

    private static func restorePlaceholders(in list: MTMathList?, prefixChars: [String], replacements: [String]) {
        guard let list else { return }
        var updated: [MTMathAtom] = []
        updated.reserveCapacity(list.atoms.count)
        var i = 0
        while i < list.atoms.count {
            if let match = matchPlaceholder(in: list.atoms, startingAt: i, prefixChars: prefixChars, count: replacements.count) {
                let first = list.atoms[i]
                let last = list.atoms[match.endIndex - 1]
                first.type = .ordinary
                first.nucleus = replacements[match.id]
                first.subScript = last.subScript
                first.superScript = last.superScript
                restorePlaceholders(in: first.subScript, prefixChars: prefixChars, replacements: replacements)
                restorePlaceholders(in: first.superScript, prefixChars: prefixChars, replacements: replacements)
                updated.append(first)
                i = match.endIndex
                continue
            }
            let atom = list.atoms[i]
            restorePlaceholders(in: atom.subScript, prefixChars: prefixChars, replacements: replacements)
            restorePlaceholders(in: atom.superScript, prefixChars: prefixChars, replacements: replacements)
            if let frac = atom as? MTFraction {
                restorePlaceholders(in: frac.numerator, prefixChars: prefixChars, replacements: replacements)
                restorePlaceholders(in: frac.denominator, prefixChars: prefixChars, replacements: replacements)
            } else if let rad = atom as? MTRadical {
                restorePlaceholders(in: rad.radicand, prefixChars: prefixChars, replacements: replacements)
                restorePlaceholders(in: rad.degree, prefixChars: prefixChars, replacements: replacements)
            } else if let inner = atom as? MTInner {
                restorePlaceholders(in: inner.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let over = atom as? MTOverLine {
                restorePlaceholders(in: over.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let under = atom as? MTUnderLine {
                restorePlaceholders(in: under.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let accent = atom as? MTAccent {
                restorePlaceholders(in: accent.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let color = atom as? MTMathColor {
                restorePlaceholders(in: color.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let textColor = atom as? MTMathTextColor {
                restorePlaceholders(in: textColor.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let colorBox = atom as? MTMathColorbox {
                restorePlaceholders(in: colorBox.innerList, prefixChars: prefixChars, replacements: replacements)
            } else if let table = atom as? MTMathTable {
                for row in table.cells {
                    for cell in row {
                        restorePlaceholders(in: cell, prefixChars: prefixChars, replacements: replacements)
                    }
                }
            }
            updated.append(atom)
            i += 1
        }
        list.atoms = updated
    }

    private static func matchPlaceholder(in atoms: [MTMathAtom], startingAt start: Int, prefixChars: [String], count: Int) -> (id: Int, endIndex: Int)? {
        let prefixEnd = start + prefixChars.count
        guard prefixEnd + 2 <= atoms.count else { return nil }
        for offset in 0..<prefixChars.count {
            let atom = atoms[start + offset]
            guard atom.type == .variable, atom.nucleus == prefixChars[offset],
                  atom.subScript == nil, atom.superScript == nil else { return nil }
        }
        var cursor = prefixEnd
        var digits = ""
        while cursor < atoms.count {
            let atom = atoms[cursor]
            if atom.type == .number, atom.nucleus.count == 1, atom.nucleus.first?.isNumber == true,
               atom.subScript == nil, atom.superScript == nil {
                digits += atom.nucleus
                cursor += 1
            } else {
                break
            }
        }
        guard !digits.isEmpty, cursor < atoms.count else { return nil }
        let terminator = atoms[cursor]
        guard terminator.type == .variable, terminator.nucleus == "Z",
              let id = Int(digits), id >= 0, id < count else { return nil }
        return (id, cursor + 1)
    }
}

struct ChatMathBlock: View {
    let formula: ChatMath.Formula
    var fontSize: CGFloat? = nil
    var foreground: ThemeColor = ThemeColor("text")
    var scrollable: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color = NSColor(foreground.color(for: colorScheme))
        if scrollable {
            AskyScrollView(.horizontal) {
                mathContent(color: color)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                mathContent(color: color)
                    .fixedSize(horizontal: true, vertical: true)
                mathContent(color: color)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .mask(
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 24)
                        }
                    )
            }
        }
    }

    @ViewBuilder
    private func mathContent(color: NSColor) -> some View {
        if let rendered = ChatMathRenderer.render(formula, color: color, fontSize: fontSize) {
            Image(nsImage: rendered.image).accessibilityLabel(formula.source)
        } else {
            let text = Text(formula.source)
                .font(.system(size: fontSize ?? 14, design: .monospaced))
                .foregroundStyle(foreground.color(for: colorScheme))
            if scrollable {
                text.textSelection(.enabled)
            } else {
                text
            }
        }
    }
}
