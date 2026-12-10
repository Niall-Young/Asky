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

        // Immediately-following CJK text without a space must not corrupt the URL.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "https://x.com/servasyy_ai/status/2129886436451356963这篇文章讲了什么",
            skippingCitations: false)?.absoluteString == "https://x.com/servasyy_ai/status/2129886436451356963")

        // Only the first link becomes a card.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "https://a.example.com/1 和 https://b.example.com/2",
            skippingCitations: false)?.host == "a.example.com")

        // Trailing sentence punctuation never becomes part of the address.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "去看看 https://example.com/a。",
            skippingCitations: false)?.absoluteString == "https://example.com/a")

        // Balanced parentheses in URLs stay intact while unmatched enclosing parens are stripped.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "看 (https://en.wikipedia.org/wiki/Swift_(programming_language))",
            skippingCitations: false)?.absoluteString == "https://en.wikipedia.org/wiki/Swift_(programming_language)")

        // Code, inline code, Markdown images and image files never qualify.
        for text in ["```\nhttps://example.com/a\n```",
                     "看这个 `https://example.com/a`",
                     "![图](https://example.com/a.png)",
                     "https://example.com/a.png"] {
            precondition(ChatLinkCardCandidate.firstLink(in: text, skippingCitations: false) == nil, text)
        }

        // Replies never card paragraph-end source citations, standalone prefixed source lines,
        // or citations placed at the end of an earlier paragraph.
        for text in ["万字实战长文。[来源](https://36kr.com/p/1)[来源](https://huxiu.com/p/2)",
                     "图片说明\n![图](https://example.com/a.png)\n[来源](https://example.com/person)",
                     "正文只摘了要点。\n\n来源：[笔记原文](https://www.xiaohongshu.com/discovery/item/abc)",
                     "正文只摘了要点。\n\n**来源**：[笔记原文](https://www.xiaohongshu.com/discovery/item/abc)",
                     "Summary paragraph.\n\nSource: [Original post](https://example.com/post)",
                     "第一段总结。[虎嗅](https://huxiu.com/p/1)\n\n第二段继续补充说明。"] {
            precondition(ChatLinkCardCandidate.firstLink(in: text, skippingCitations: true) == nil, text)
        }

        // A deliberate direct link still cards in a reply, even next to citations or non-citation prefixes.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "官网在这里 https://anthropic.com/news [来源](https://36kr.com/p/1)",
            skippingCitations: true)?.absoluteString == "https://anthropic.com/news")
        precondition(ChatLinkCardCandidate.firstLink(
            in: "下载入口：[Anthropic](https://anthropic.com/download)",
            skippingCitations: true)?.absoluteString == "https://anthropic.com/download")
        precondition(ChatLinkCardCandidate.firstLink(
            in: "参考文档：[Swift](https://swift.org/documentation)",
            skippingCitations: true)?.absoluteString == "https://swift.org/documentation")

        // The same citation is still a normal card candidate in the user's own message.
        precondition(ChatLinkCardCandidate.firstLink(
            in: "[来源](https://36kr.com/p/1)", skippingCitations: false)?.host == "36kr.com")

        // Card geometry stays shared with the transcript layout.
        precondition(ChatLinkCard.width == 320 && ChatLinkCard.cornerRadius == 16 && ChatLinkCard.coverHeight == 168)
        precondition(ChatLinkCard.titleFontSize == 14 && ChatLinkCard.metaFontSize == 12)
        // Connected bubble corners shrink to linkedBubbleCornerRadius (4pt) on the message side.
        let userConnected = ChatLinkCard.cardCornerRadii(grouping: ChatBubbleGrouping(connectsAbove: true), side: .trailing)
        precondition(userConnected.topTrailing == AgentLayout.linkedBubbleCornerRadius && userConnected.topLeading == ChatLinkCard.cornerRadius)
        let assistantConnected = ChatLinkCard.cardCornerRadii(grouping: ChatBubbleGrouping(connectsAbove: true), side: .leading)
        precondition(assistantConnected.topLeading == AgentLayout.linkedBubbleCornerRadius && assistantConnected.topTrailing == ChatLinkCard.cornerRadius)
        let coverConnected = ChatLinkCard.coverCornerRadii(for: userConnected)
        precondition(coverConnected.topTrailing == AgentLayout.linkedBubbleCornerRadius && coverConnected.topLeading == ChatLinkCard.cornerRadius - ChatLinkCard.coverInset)
        // Fallback URL formatting strips scheme and trailing slash.
        precondition(ChatLinkCard.displayAddress(for: URL(string: "https://www.figma.com/design/abc/")!) == "www.figma.com/design/abc")
        // Wide banners (e.g. X article 2048x819) adapt height so text isn't cropped on the sides;
        // tall/square images clamp to coverHeight.
        precondition(ChatLinkCard.fittedCoverHeight(for: NSSize(width: 2048, height: 819), width: 308) == 123)
        precondition(ChatLinkCard.fittedCoverHeight(for: NSSize(width: 1200, height: 1200), width: 308) == ChatLinkCard.coverHeight)
        precondition(ChatLinkCard.fittedCoverHeight(for: NSSize(width: 2000, height: 400), width: 308) == ChatLinkCard.minCoverHeight)

        // Stage mode routing: social posts with prefersOverCoverImage override og:image covers;
        // articles/photo notes keep their cover image; coverless pages with descriptions use snippet stage.
        let xPost = ChatLinkService.PostPreview(
            platform: .x, authorName: "lauren", authorHandle: "@poteto",
            isVerified: true, text: "here's the last thing i'll say about software factory",
            prefersOverCoverImage: true
        )
        let xPreview = ChatLinkService.Preview(title: "X 上的 lauren (@poteto)",
                                               image: URL(string: "https://pbs.twimg.com/card_img/1/yt.jpg"),
                                               post: xPost)
        precondition(ChatLinkCard.stageMode(for: xPreview, hasCover: true) == .post(xPost))

        let xhsPost = ChatLinkService.PostPreview(
            platform: .xiaohongshu, authorName: "林间漫游",
            text: "整理了三天两夜不绕路的京都赏枫路线，适合第一次去的朋友收藏。",
            prefersOverCoverImage: false
        )
        let xhsPreview = ChatLinkService.Preview(title: "京都秋日漫步指南",
                                                 image: URL(string: "https://sns-webpic-qc.xhscdn.com/cover.jpg"),
                                                 post: xhsPost)
        precondition(ChatLinkCard.stageMode(for: xhsPreview, hasCover: true) == .cover)
        precondition(ChatLinkCard.stageMode(for: xhsPreview, hasCover: false) == .post(xhsPost))

        let snippetPreview = ChatLinkService.Preview(
            title: "Swift Concurrency Guide",
            description: "Structured concurrency makes asynchronous Swift code easier to reason about and safer to maintain.",
            siteName: "Swift.org"
        )
        precondition(ChatLinkCard.stageMode(for: snippetPreview, hasCover: false) == .snippet(snippetPreview.description!))
        precondition(ChatLinkCard.stageMode(for: snippetPreview, hasCover: true) == .cover)
        precondition(ChatLinkCard.stageMode(for: ChatLinkService.Preview(title: "仅标题"), hasCover: false) == .compact)

        // Weibo posts recovered with URL-prefixed text or repost content must route to .post even when cover images exist;
        // blocked-title-filtered Weibo fallback (title == nil, post == nil) routes cleanly to .compact.
        let weiboPost = ChatLinkService.PostPreview(
            platform: .weibo, authorName: "开源观察", isVerified: true,
            text: "https://github.com/org/repo 终于开源了，体验很丝滑",
            prefersOverCoverImage: true
        )
        let weiboPreview = ChatLinkService.Preview(
            title: "微博上的 开源观察", siteName: "微博",
            image: URL(string: "https://wx1.sinaimg.cn/large/demo.jpg"),
            post: weiboPost
        )
        precondition(ChatLinkCard.stageMode(for: weiboPreview, hasCover: true) == .post(weiboPost))
        precondition(ChatLinkCard.stageMode(for: ChatLinkService.Preview(title: nil, post: nil), hasCover: false) == .compact)
        precondition(ChatLinkCard.stageBottomPadding(fades: true) == 0)
        precondition(ChatLinkCard.stageBottomPadding(fades: false) == 12)

        renderSmokeTest()
        socialPostAndSnippetRenderTest()
        lazyVStackLifecycleTest()
        unparseableFallbackRenderTest()
        layoutStabilizerAndItemExtractionTest()
        print("ChatLinkCardRegression passed")
    }

    /// A seeded preview must actually produce a laid-out card, not an empty placeholder.
    private static func renderSmokeTest() {
        let url = URL(string: "https://example.com/post")!
        ChatLinkService.shared.seed(url: url, title: "示例标题", siteName: "Example")
        let host = NSHostingView(rootView: ChatLinkCard(url: url, tone: .user(.purple), allowsCopy: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(host.fittingSize.width == ChatLinkCard.width,
                     "Card width \(host.fittingSize.width) != \(ChatLinkCard.width)")
        precondition(host.fittingSize.height > 0, "Card rendered with zero height")
        window.close()
    }

    /// Seeded social post and coverless snippet cards must lay out cleanly at fixed 320pt width.
    private static func socialPostAndSnippetRenderTest() {
        let xURL = URL(string: "https://x.com/poteto/status/2130046873268334977")!
        ChatLinkService.shared.seed(
            url: xURL,
            title: "X 上的 lauren (@poteto)",
            siteName: "X",
            post: ChatLinkService.PostPreview(
                platform: .x,
                authorName: "lauren",
                authorHandle: "@poteto",
                isVerified: true,
                text: "here's the last thing i'll say about \"software factory\" - a term that has been so semantically diffused to become a meaningless weasel word. i really hope that this term dies off soon.",
                prefersOverCoverImage: true
            )
        )
        let postHost = NSHostingView(rootView: ChatLinkCard(
            url: xURL,
            tone: .user(.blue),
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        let postWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        postWindow.contentView = postHost
        postWindow.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(postHost.fittingSize.width == ChatLinkCard.width && postHost.fittingSize.height > 140,
                     "Social post card rendered with unexpected size \(postHost.fittingSize)")
        postWindow.close()

        // Weibo post card keeps existing placeholder fallback when avatar is missing or unreachable,
        // without crashing or losing author name, verification badge, or body text.
        let weiboURL = URL(string: "https://weibo-fallback.invalid/1795353191/RuoaPxxgq")!
        ChatLinkService.shared.seed(
            url: weiboURL,
            title: "微博上的 渺渺kan世界",
            siteName: "微博",
            post: ChatLinkService.PostPreview(
                platform: .weibo,
                authorName: "渺渺kan世界",
                authorAvatar: URL(string: "https://avatar-unreachable.invalid/missing.jpg"),
                isVerified: true,
                text: "爱媛果冻橙持续发货中……第一批下单的朋友已经陆续收到啦",
                prefersOverCoverImage: true
            )
        )
        let weiboHost = NSHostingView(rootView: ChatLinkCard(
            url: weiboURL,
            tone: .user(.purple),
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: false
        ))
        let weiboWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        weiboWindow.contentView = weiboHost
        weiboWindow.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(weiboHost.fittingSize.width == ChatLinkCard.width && weiboHost.fittingSize.height > 120,
                     "Weibo post card fallback rendered with unexpected size \(weiboHost.fittingSize)")
        weiboWindow.close()

        let snippetURL = URL(string: "https://docs.example.test/concurrency")!
        ChatLinkService.shared.seed(
            url: snippetURL,
            title: "Structured Concurrency Overview",
            siteName: "Example Docs",
            description: "Structured concurrency guarantees child tasks never outlive the scope that created them and propagate cancellation automatically."
        )
        let snippetHost = NSHostingView(rootView: ChatLinkCard(
            url: snippetURL,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        let snippetWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        snippetWindow.appearance = NSAppearance(named: .darkAqua)
        snippetWindow.contentView = snippetHost
        snippetWindow.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(snippetHost.fittingSize.width == ChatLinkCard.width && snippetHost.fittingSize.height > 120,
                     "Snippet card rendered with unexpected size \(snippetHost.fittingSize)")
        snippetWindow.close()
    }

    /// Mounting ChatLinkCard inside ScrollView + LazyVStack while unseeded must still run its
    /// `.task(id: url)` lifecycle and expand once preview metadata is available.
    private static func lazyVStackLifecycleTest() {
        let unseeded = URL(string: "https://unseeded.invalid/post")!
        let hiddenHost = NSHostingView(rootView: ChatLinkCard(url: unseeded, topSpacing: 6))
        precondition(hiddenHost.fittingSize.height == 0,
                     "Hidden card should not reserve topSpacing, got \(hiddenHost.fittingSize.height)")

        // Mount an initially-unseeded card (preview == nil) inside a LazyVStack (just like
        // AgentView's transcript): with an empty Group, SwiftUI drops `.task` completely;
        // with a concrete zero-size anchor, `.task` fires reliably.
        final class Counter: @unchecked Sendable { var ticks = 0 }
        let counter = Counter()
        struct TranscriptProbe: View {
            let url: URL
            let onTask: () -> Void
            var body: some View {
                ScrollView {
                    LazyVStack(alignment: .trailing, spacing: 0) {
                        Text("消息正文")
                        ChatLinkCard(url: url, tone: .user(.blue), topSpacing: 6)
                            .task { onTask() }
                    }
                    .frame(width: 400)
                }
            }
        }
        let host = NSHostingView(rootView: TranscriptProbe(url: unseeded, onTask: { counter.ticks += 1 }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(counter.ticks > 0, "Unseeded ChatLinkCard inside LazyVStack never ran its task lifecycle")
        window.close()
    }

    /// When a link cannot be parsed (e.g. blocked or unreachable), ChatLinkCard falls back to a
    /// compact favicon/domain card instead of disappearing completely.
    private static func unparseableFallbackRenderTest() {
        let unreachable = URL(string: "https://unparseable.invalid/article/123")!
        final class VisibilityBox: @unchecked Sendable { var visible = false }
        let box = VisibilityBox()
        let host = NSHostingView(rootView: ChatLinkCard(
            url: unreachable,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true,
            onVisibilityChange: { box.visible = $0 }
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(box.visible, "Unparseable link should reveal its compact fallback card after lookup completes")
        precondition(host.fittingSize.width == ChatLinkCard.width && host.fittingSize.height > 0,
                     "Fallback card rendered with invalid size \(host.fittingSize)")
        window.close()

        // Remounting the same unreachable link after collapse must render immediately on Frame 1
        // without dropping back to zero height or re-triggering a layout jump.
        precondition(ChatLinkCard.hasCachedContent(for: unreachable),
                     "Completed fallback card should report cached content on remount")
        precondition(ChatLinkCard.isLayoutSettled(for: unreachable),
                     "Completed fallback card should report layout settled")
        let remountedHost = NSHostingView(rootView: ChatLinkCard(
            url: unreachable,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        precondition(remountedHost.fittingSize.width == ChatLinkCard.width && remountedHost.fittingSize.height > 0,
                     "Remounted fallback card must keep non-zero height on Frame 1, got \(remountedHost.fittingSize)")
    }

    /// Verifies ChatItem link extraction parity and that layout stabilizer hooks run for above/visible cards
    /// while skipping below-viewport cards.
    private static func layoutStabilizerAndItemExtractionTest() {
        let userItem = ChatItem(id: "u1", kind: .user, text: "看 https://example.com/u1 这篇")
        precondition(ChatLinkCardCandidate.firstLink(for: userItem)?.absoluteString == "https://example.com/u1")
        let assistantCitation = ChatItem(id: "a1", kind: .assistant, text: "总结如下。[来源](https://example.com/cite)")
        precondition(ChatLinkCardCandidate.firstLink(for: assistantCitation) == nil)
        let streamingAssistant = ChatItem(id: "streaming", kind: .assistant, text: "https://example.com/live")
        precondition(ChatLinkCardCandidate.firstLink(for: streamingAssistant) == nil)
        let assistantDirect = ChatItem(id: "a2", kind: .assistant, text: "官网在这里 https://example.com/direct")
        precondition(ChatLinkCardCandidate.firstLink(for: assistantDirect)?.absoluteString == "https://example.com/direct")

        final class Counter: @unchecked Sendable { var aboveCalls = 0; var belowCalls = 0 }
        let counter = Counter()

        let aboveURL = URL(string: "https://stabilizer-above.invalid/item")!
        let aboveStabilizer = TranscriptLayoutStabilizer(
            placement: { _ in .above },
            isScrolling: { false },
            stabilize: { update in
                counter.aboveCalls += 1
                update()
            }
        )
        let aboveHost = NSHostingView(rootView: ChatLinkCard(url: aboveURL, messageID: "msg-above")
            .environment(\.transcriptLayoutStabilizer, aboveStabilizer))
        let aboveWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        aboveWindow.contentView = aboveHost
        aboveWindow.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        aboveWindow.close()
        precondition(counter.aboveCalls > 0, "Above-viewport card expansion must invoke layout stabilizer")

        let belowURL = URL(string: "https://stabilizer-below.invalid/item")!
        let belowStabilizer = TranscriptLayoutStabilizer(
            placement: { _ in .below },
            isScrolling: { false },
            stabilize: { update in
                counter.belowCalls += 1
                update()
            }
        )
        let belowHost = NSHostingView(rootView: ChatLinkCard(url: belowURL, messageID: "msg-below")
            .environment(\.transcriptLayoutStabilizer, belowStabilizer))
        let belowWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        belowWindow.contentView = belowHost
        belowWindow.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        belowWindow.close()
        precondition(counter.belowCalls == 0, "Below-viewport card expansion must not unnecessarily re-anchor")
    }
}
