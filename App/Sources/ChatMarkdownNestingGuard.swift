import Foundation
import SwiftUI

// A standard VStack probes each Markdown view at several heights to distribute
// available space. A reply always wants its intrinsic height at the given width.
struct MarkdownColumn: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposal = ProposedViewSize(width: proposal.width, height: nil)
        var size = CGSize.zero
        for child in subviews {
            let measured = child.sizeThatFits(proposal)
            size.width = max(size.width, measured.width)
            size.height += measured.height
        }
        size.height += CGFloat(max(0, subviews.count - 1)) * MarkdownTextStyle.paragraphGap
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let proposal = ProposedViewSize(width: proposal.width, height: nil)
        var y = bounds.minY
        for child in subviews {
            child.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: proposal)
            y += child.sizeThatFits(proposal).height + MarkdownTextStyle.paragraphGap
        }
    }
}

extension ChatMarkdownView {
    /// Caps deeply nested `>` blockquotes and list indentation outside fenced code blocks so
    /// adversarial or deeply quoted Markdown cannot trigger unbounded SwiftUI view recursion.
    static func capBlockNestingDepth(_ markdown: String, maxDepth: Int = maxNestingDepth) -> String {
        guard maxDepth > 0,
              markdown.contains(">") || markdown.contains("  ") || markdown.contains("\t") else {
            return markdown
        }
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        var result: [String] = []
        result.reserveCapacity(lines.count)
        var fence = ChatMarkdownFenceTracker(includesBlockquotes: true)
        var changed = false
        let maxListIndentSpaces = maxDepth * 2

        for line in lines {
            let value = String(line)
            if fence.consumes(value) {
                result.append(value)
                continue
            }
            var rest = value[...]
            var quoteDepth = 0
            while true {
                let beforeSpaces = rest
                var spaces = 0
                while spaces < 3, rest.first == " " {
                    rest = rest.dropFirst()
                    spaces += 1
                }
                if rest.first == ">" {
                    quoteDepth += 1
                    rest = rest.dropFirst()
                    if rest.first == " " { rest = rest.dropFirst() }
                } else {
                    rest = beforeSpaces
                    break
                }
            }
            if quoteDepth > maxDepth {
                changed = true
                result.append(String(repeating: "> ", count: maxDepth) + rest)
                continue
            }
            var indentColumns = 0
            var idx = value.startIndex
            while idx < value.endIndex {
                let ch = value[idx]
                if ch == " " { indentColumns += 1 }
                else if ch == "\t" { indentColumns += 4 }
                else { break }
                idx = value.index(after: idx)
            }
            if indentColumns > maxListIndentSpaces, idx < value.endIndex {
                let remainder = value[idx...]
                let isListLine: Bool = {
                    if let first = remainder.first, first == "-" || first == "*" || first == "+" {
                        return remainder.dropFirst().first?.isWhitespace == true
                    }
                    let digits = remainder.prefix { $0.isASCII && $0.isNumber }
                    if !digits.isEmpty {
                        let after = remainder[digits.endIndex...]
                        if let m = after.first, m == "." || m == ")" {
                            return after.dropFirst().first?.isWhitespace == true
                        }
                    }
                    return false
                }()
                if isListLine {
                    changed = true
                    result.append(String(repeating: " ", count: maxListIndentSpaces) + remainder)
                    continue
                }
            }
            result.append(value)
        }
        return changed ? result.joined(separator: "\n") : markdown
    }
}
