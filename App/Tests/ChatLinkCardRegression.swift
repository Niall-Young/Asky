import Foundation
import AppKit
import LocalStore
import SwiftUI
import ToolService

@main
@MainActor
struct ChatLinkCardRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let previous = ChatLinkCard.PreviewUpdates()
        var applied: [String] = []
        DispatchQueue.main.async {
            if previous.isActive { applied.append("stale") }
        }
        previous.invalidate()
        let current = ChatLinkCard.PreviewUpdates()
        DispatchQueue.main.async {
            if current.isActive { applied.append("current") }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(applied == ["current"], "Delayed partial updates must not overwrite a replacement card")

        // Repeated misses must occupy one cache entry and one eviction slot per key.
        let citation = "[来源](https://example.com/cache)"
        let code = "```\nhttps://example.com/cache\n```"
        let before = ChatLinkCardCandidate.firstLinkCacheCounts
        precondition(ChatLinkCardCandidate.firstLink(in: citation, skippingCitations: false) != nil)
        for _ in 0..<512 {
            precondition(ChatLinkCardCandidate.firstLink(in: citation, skippingCitations: true) == nil)
            precondition(ChatLinkCardCandidate.firstLink(in: code, skippingCitations: true) == nil)
        }
        let after = ChatLinkCardCandidate.firstLinkCacheCounts
        precondition(after.entries == before.entries + 3 && after.ordered == before.ordered + 3)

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

        let full = "https://example.com/item?id=1&v=(a)"
        for suffix in ["", "))", ".,;:!?", "。；！？", ").，"] {
            precondition(ChatLinkCardCandidate.firstLink(in: full + suffix, skippingCitations: false)?.absoluteString == full)
        }
        let url = "https://example.com/item?id=1"
        precondition(ChatLinkCardCandidate.firstLink(in: "~~~\n\(url)\n~~~", skippingCitations: false) == nil)
        precondition(ChatLinkCardCandidate.firstLink(in: "[来源](\(url))", skippingCitations: true) == nil)
        precondition(ChatLinkCardCandidate.firstLink(in: "[来源](\(url))", skippingCitations: false)?.absoluteString == url)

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
        precondition(ChatLinkCard.width == 320 && ChatLinkCard.cornerRadius == 24 && ChatLinkCard.coverInset == 16 && ChatLinkCard.coverHeight == 168)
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
        coverBitmapPurgeAndEvictionStabilityTest()
        layoutStabilizerAndItemExtractionTest()
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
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
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(host.fittingSize.width == ChatLinkCard.width,
                     "Card width \(host.fittingSize.width) != \(ChatLinkCard.width)")
        precondition(host.fittingSize.height > 0, "Card rendered with zero height")
        precondition(!window.isVisible && !NSApp.isActive)
        window.contentView = nil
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
        postWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(postHost.fittingSize.width == ChatLinkCard.width && postHost.fittingSize.height > 140,
                     "Social post card rendered with unexpected size \(postHost.fittingSize)")
        precondition(!postWindow.isVisible && !NSApp.isActive)
        postWindow.contentView = nil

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
        weiboWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(weiboHost.fittingSize.width == ChatLinkCard.width && weiboHost.fittingSize.height > 120,
                     "Weibo post card fallback rendered with unexpected size \(weiboHost.fittingSize)")
        precondition(!weiboWindow.isVisible && !NSApp.isActive)
        weiboWindow.contentView = nil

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
        snippetWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(snippetHost.fittingSize.width == ChatLinkCard.width && snippetHost.fittingSize.height > 120,
                     "Snippet card rendered with unexpected size \(snippetHost.fittingSize)")
        precondition(!snippetWindow.isVisible && !NSApp.isActive)
        snippetWindow.contentView = nil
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
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(counter.ticks > 0, "Unseeded ChatLinkCard inside LazyVStack never ran its task lifecycle")
        precondition(!window.isVisible && !NSApp.isActive)
        window.contentView = nil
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
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(box.visible, "Unparseable link should reveal its compact fallback card after lookup completes")
        precondition(host.fittingSize.width == ChatLinkCard.width && host.fittingSize.height > 0,
                     "Fallback card rendered with invalid size \(host.fittingSize)")
        precondition(!window.isVisible && !NSApp.isActive)
        window.contentView = nil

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

    private static func makeSolidPNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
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
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    /// Regression for Issue #62:
    /// 1. Purging decoded bitmaps (`ChatLinkCard.purgeImageCache()`) or LRU-evicting >64 bitmaps frees `NSImage` bitmaps
    ///    while remounted cover cards keep their exact `.cover` height on Frame 1 (delta <= 0.5pt) with zero shrink-to-snippet/compact.
    /// 2. Unparseable/failed fallback cards retain non-zero Frame 1 height across `purgeImageCache()` (matching `releaseIfIdle()`).
    private static func coverBitmapPurgeAndEvictionStabilityTest() {
        let articleURL = URL(string: "https://cover-stability.example.test/articles/wide-banner")!
        let coverURL = URL(string: "https://cdn.example.test/covers/wide-banner-2048x819.png")!
        let coverlessControlURL = URL(string: "https://cover-stability.example.test/articles/snippet-only")!
        // Keep the snippet visibly shorter than the wide cover at the 288 pt stage width.
        let longDescription = "Keep the cover size after evicting decoded bitmaps to avoid scroll jumps."

        // Seed real PNG bytes into ChatImageService so re-decoding after bitmap purge runs the actual async pipeline.
        let bannerData = makeSolidPNG(width: 2048, height: 819)
        final class SeedFlag: @unchecked Sendable { var done = false }
        let seedFlag = SeedFlag()
        Task {
            _ = try? await ChatImageService.shared.seedImageData(bannerData, for: coverURL)
            seedFlag.done = true
        }
        let deadline = Date().addingTimeInterval(2.0)
        while !seedFlag.done && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(seedFlag.done, "Failed to seed cover PNG into ChatImageService")

        ChatLinkService.shared.seed(
            url: articleURL,
            title: "保持低内存占用的链接卡片稳定布局",
            siteName: "Example Engineering",
            description: longDescription,
            image: coverURL,
            markCompleted: true
        )
        ChatLinkService.shared.seed(
            url: coverlessControlURL,
            title: "保持低内存占用的链接卡片稳定布局",
            siteName: "Example Engineering",
            description: longDescription,
            markCompleted: true
        )

        let snippetControlHost = NSHostingView(rootView: ChatLinkCard(
            url: coverlessControlURL,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        let snippetHeight = snippetControlHost.fittingSize.height
        precondition(snippetHeight > 100, "Expected non-trivial snippet control height, got \(snippetHeight)")

        // Mount initial cover card and let async bitmap decode settle.
        let initialHost = NSHostingView(rootView: ChatLinkCard(
            url: articleURL,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        let initialWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        initialWindow.contentView = initialHost
        initialWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        let settledCoverHeight = initialHost.fittingSize.height
        precondition(ChatLinkCard.hasCachedBitmap(for: coverURL),
                     "Initial cover card mount must populate decoded NSImage bitmap cache")
        precondition(abs(settledCoverHeight - snippetHeight) > 12,
                     "Cover card height (\(settledCoverHeight)) must be distinct from fallback snippet height (\(snippetHeight))")
        precondition(!initialWindow.isVisible && !NSApp.isActive)
        initialWindow.contentView = nil

        // 1) Purge decoded bitmaps (simulating releaseIfIdle() / handleMemoryPressure()).
        let unreachable = URL(string: "https://unparseable.invalid/article/123")!
        let fallbackBeforePurge = NSHostingView(rootView: ChatLinkCard(
            url: unreachable,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        )).fittingSize.height
        precondition(fallbackBeforePurge > 0, "Expected settled fallback height before purge")

        ChatLinkCard.purgeImageCache()
        precondition(ChatLinkCard.cachedBitmapCount == 0 && !ChatLinkCard.hasCachedBitmap(for: coverURL),
                     "purgeImageCache() must release all decoded NSImage bitmaps")
        precondition(ChatLinkCard.isLayoutSettled(for: articleURL) && ChatLinkCard.hasCachedContent(for: articleURL),
                     "Cover card layout must remain settled via lightweight geometry after bitmap purge")
        precondition(ChatLinkCard.isLayoutSettled(for: unreachable) && ChatLinkCard.hasCachedContent(for: unreachable),
                     "Unparseable fallback card settlement state must survive bitmap-only purge")

        // Unparseable fallback card must render at its settled compact height on Frame 1 (never 0pt).
        let fallbackAfterPurgeHost = NSHostingView(rootView: ChatLinkCard(
            url: unreachable,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        precondition(abs(fallbackAfterPurgeHost.fittingSize.height - fallbackBeforePurge) <= 0.5,
                     "Fallback card height regressed after bitmap purge: \(fallbackBeforePurge) -> \(fallbackAfterPurgeHost.fittingSize.height)")

        // Remount cover card immediately after bitmap purge: Frame 1 height (before RunLoop runs `.task`)
        // AND every intermediate frame through bitmap re-decoding must match settledCoverHeight within <= 0.5pt.
        let remountHost = NSHostingView(rootView: ChatLinkCard(
            url: articleURL,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        let frame1AfterPurge = remountHost.fittingSize.height
        precondition(abs(frame1AfterPurge - settledCoverHeight) <= 0.5,
                     "Frame 1 height after bitmap purge (\(frame1AfterPurge)) shrank away from final cover height (\(settledCoverHeight))")
        let remountWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        remountWindow.contentView = remountHost
        remountWindow.contentView?.layoutSubtreeIfNeeded()
        for _ in 0..<20 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
            let currentH = remountHost.fittingSize.height
            precondition(abs(currentH - settledCoverHeight) <= 0.5,
                         "Cover card height jittered during async bitmap reload: \(currentH) vs \(settledCoverHeight)")
        }
        precondition(ChatLinkCard.hasCachedBitmap(for: coverURL),
                     "Remounted cover card should re-decode its NSImage bitmap asynchronously")
        precondition(abs(remountHost.fittingSize.height - frame1AfterPurge) <= 0.5,
                     "Frame 1 height (\(frame1AfterPurge)) != re-decoded height (\(remountHost.fittingSize.height))")
        precondition(!remountWindow.isVisible && !NSApp.isActive)
        remountWindow.contentView = nil

        // 2) Overflow the bounded 64-bitmap LRU cache to force eviction of `coverURL`'s NSImage,
        //    verifying bounded bitmap count and Frame 1 height preservation upon remount.
        let fillerImage = NSImage(size: NSSize(width: 640, height: 360))
        for idx in 0..<(ChatLinkCard.bitmapCacheLimit + 16) {
            let fillerURL = URL(string: "https://cdn.example.test/covers/filler-\(idx).png")!
            ChatLinkCard.storeCoverBitmap(fillerImage, for: fillerURL)
        }
        precondition(ChatLinkCard.cachedBitmapCount <= ChatLinkCard.bitmapCacheLimit,
                     "Decoded bitmap cache exceeded bounded capacity \(ChatLinkCard.bitmapCacheLimit): got \(ChatLinkCard.cachedBitmapCount)")
        precondition(!ChatLinkCard.hasCachedBitmap(for: coverURL),
                     "Expected \(coverURL) bitmap to be LRU-evicted after \(ChatLinkCard.bitmapCacheLimit + 16) insertions")
        precondition(ChatLinkCard.cachedCoverSize(for: coverURL) != nil,
                     "Lightweight cover geometry must remain available after bitmap LRU eviction")

        let evictedRemountHost = NSHostingView(rootView: ChatLinkCard(
            url: articleURL,
            tone: .assistant,
            grouping: ChatBubbleGrouping(connectsAbove: true),
            allowsCopy: true
        ))
        let evictedFrame1Height = evictedRemountHost.fittingSize.height
        precondition(abs(evictedFrame1Height - settledCoverHeight) <= 0.5,
                     "Frame 1 height after LRU bitmap eviction (\(evictedFrame1Height)) != final cover height (\(settledCoverHeight))")
        ChatLinkCard.purgeImageCache()
    }

    /// Verifies ChatItem link extraction parity and that layout stabilizer hooks run for above/visible cards
    /// while skipping below-viewport cards.
    private static func layoutStabilizerAndItemExtractionTest() {
        let userItem = ChatItem(id: "u1", kind: .user, text: "看 https://example.com/u1 这篇")
        precondition(ChatLinkCardCandidate.firstLink(for: userItem)?.absoluteString == "https://example.com/u1")
        let assistantCitation = ChatItem(id: "a1", kind: .assistant, text: "总结如下。[来源](https://example.com/cite)")
        precondition(ChatLinkCardCandidate.firstLink(for: assistantCitation) == nil)
        let streamingAssistant = ChatItem(id: "live", kind: .assistant, text: "https://example.com/live", isStreaming: true)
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
        aboveWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(!aboveWindow.isVisible && !NSApp.isActive)
        aboveWindow.contentView = nil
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
        belowWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(!belowWindow.isVisible && !NSApp.isActive)
        belowWindow.contentView = nil
        precondition(counter.belowCalls == 0, "Below-viewport card expansion must not unnecessarily re-anchor")
    }
}
