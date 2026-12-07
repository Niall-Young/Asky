import Foundation
import AppKit
import SwiftUI
import ToolService

@main
@MainActor
struct ChatLinkCardRegression {
    static func main() {
        // User messages card the first link, even when prose follows it.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "https://x.com/servasyy_ai/status/2129886436451356963?s=46 这篇文章放到优秀好文知识库",
            skippingCitations: false)?.host == "x.com")

        // Only the first link becomes a card.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "https://a.example.com/1 和 https://b.example.com/2",
            skippingCitations: false)?.host == "a.example.com")

        // Trailing sentence punctuation never becomes part of the address.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "去看看 https://example.com/a。",
            skippingCitations: false)?.absoluteString == "https://example.com/a")

        // Code, inline code, Markdown images and image files never qualify.
        for text in ["```\nhttps://example.com/a\n```",
                     "看这个 `https://example.com/a`",
                     "![图](https://example.com/a.png)",
                     "https://example.com/a.png"] {
            precondition(ChatLinkCardCandidate.firstLink(in: text, skippingCitations: false) == nil, text)
        }

        // Replies never card paragraph-end source citations.
        for text in ["万字实战长文。[来源](https://36kr.com/p/1)[来源](https://huxiu.com/p/2)",
                     "图片说明\n![图](https://example.com/a.png)\n[来源](https://example.com/person)"] {
            precondition(ChatLinkCardCandidate.firstLink(in: text, skippingCitations: true) == nil, text)
        }

        // A deliberate direct link still cards in a reply, even next to citations.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "官网在这里 https://anthropic.com/news [来源](https://36kr.com/p/1)",
            skippingCitations: true)?.absoluteString == "https://anthropic.com/news")
        precondition(ChatLinkCardCandidate.firstLink(
            in: "下载入口：[Anthropic](https://anthropic.com/download)",
            skippingCitations: true)?.absoluteString == "https://anthropic.com/download")

        // The same citation is still a normal card candidate in the user's own message.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "[来源](https://36kr.com/p/1)", skippingCitations: false)?.host == "36kr.com")

        // Card geometry stays shared with the transcript layout.
        precondition(ChatLinkCard.width == 320 && ChatLinkCard.cornerRadius == 16 && ChatLinkCard.coverHeight == 168)
        precondition(ChatLinkCard.titleFontSize == 14 && ChatLinkCard.metaFontSize == 12)

        renderSmokeTest()
        print("ChatLinkCardRegression passed")
    }

    /// A seeded preview must actually produce a laid-out card, not an empty placeholder.
    private static func renderSmokeTest() {
        let url = URL(string: "https://example.com/post")!
        ChatLinkService.shared.seed(url: url, title: "示例标题", siteName: "Example")
        let host = NSHostingView(rootView: ChatLinkCard(url: url, allowsCopy: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        precondition(host.fittingSize.width == ChatLinkCard.width,
                     "Card width \(host.fittingSize.width) != \(ChatLinkCard.width)")
        precondition(host.fittingSize.height > 0, "Card rendered with zero height")
        window.close()
    }
}
