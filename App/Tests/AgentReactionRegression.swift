import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme

extension AgentReplyRegression {
    static func reactionRegression(app: AppModel, capture: Bool) async throws {
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "表情回应回归")
        let model = AgentModel(app: app)
        let cases: [(String, String, String?, String?)] = [
            ("你好", "你好，有什么可以帮你？", nil, "你好，有什么可以帮你？"),
            ("你真棒", "<asky-reaction>😊</asky-reaction>", "😊", nil),
            ("谢谢！顺便告诉我 2 + 2 是多少", "<asky-reaction>❤️</asky-reaction>\n2 + 2 = 4。", "❤️", "2 + 2 = 4。")
        ]
        for (index, sample) in cases.enumerated() {
            let user = try store.append(conversationID: cid, role: "user", text: sample.0)
            model.open(cid)
            let task = "reaction-\(index)"
            model.beginResponse(taskID: task)
            model.handle(.textDelta(taskID: task, sample.1), conversationID: cid)
            precondition(model.items.last?.agentReaction == nil, "No partial reaction while streaming")
            model.handle(.message(taskID: task, sample.1), conversationID: cid)
            model.handle(.taskState(taskID: task, .completed), conversationID: cid)
            model.finishTask(conversationID: cid)
            precondition(!model.isRunning && model.activeLanes.isEmpty)
            precondition(model.items.first { $0.id == user.id }?.agentReaction == sample.2)
            let replies = model.items.filter { $0.responseID == task && $0.kind == .assistant }
            precondition(replies.map(\.text) == (sample.3.map { [$0] } ?? []), "Only textual replies create an assistant bubble")
            model.open(cid)
            precondition(model.items.first { $0.id == user.id }?.agentReaction == sample.2, "History preserves reactions")
            precondition(model.items.allSatisfy { !$0.text.contains("<asky-reaction>") })
            if capture {
                let controller = AgentWindowController(model: model, presentation: WindowPresentation())
                controller.show()
                guard let window = NSApp.windows.first(where: { String(describing: type(of: $0)) == "AgentWindow" && $0.isVisible }) else { fatalError("Missing reaction preview window") }
                for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    window.appearance = NSAppearance(named: appearance)
                    try await Task.sleep(for: .milliseconds(700))
                    window.contentView?.layoutSubtreeIfNeeded()
                    let process = Process()
                    process.executableURL = URL(filePath: "/usr/sbin/screencapture")
                    process.arguments = ["-x", "-o", "-l", String(window.windowNumber), "build/reactions-\(index)-\(name).png"]
                    try process.run(); process.waitUntilExit()
                    precondition(process.terminationStatus == 0)
                }
                window.orderOut(nil)
            }
        }
        for state in [AgentTaskState.cancelled, .failed, .pendingVerification] {
            let user = try store.append(conversationID: cid, role: "user", text: "取消这次回应")
            model.open(cid)
            model.beginResponse(taskID: "interrupted")
            model.handle(.message(taskID: "interrupted", "<asky-reaction>👍</asky-reaction>"), conversationID: cid)
            model.handle(.taskState(taskID: "interrupted", state), conversationID: cid)
            model.finishTask(conversationID: cid)
            precondition(store.message(user.id, conversationID: cid)?.presentation?.agentReaction == nil)
        }
        let longID = try store.create(title: "表情目标被分页移出")
        let longUser = try store.append(conversationID: longID, role: "user", text: "谢谢")
        model.open(longID)
        model.beginResponse(taskID: "long-reaction")
        for index in 0..<125 {
            let request = ActionRequest(requestID: "reaction-tool-\(index)", tool: "notes_search",
                arguments: [:], origin: .agent(sessionID: longID), intent: .explicitRequest)
            model.handle(.toolCall(taskID: "long-reaction", request), conversationID: longID)
            model.handle(.toolResult(taskID: "long-reaction", ExecutionResult(requestID: request.requestID, status: .completed)), conversationID: longID)
        }
        precondition(!model.items.contains { $0.id == longUser.id })
        model.handle(.message(taskID: "long-reaction", "<asky-reaction>👍🏽</asky-reaction>"), conversationID: longID)
        model.handle(.taskState(taskID: "long-reaction", .completed), conversationID: longID)
        model.finishTask(conversationID: longID)
        precondition(store.message(longUser.id, conversationID: longID)?.presentation?.agentReaction == "👍🏽")
        let other = try store.create(title: "不能贴到历史消息")
        model.open(other)
        model.beginResponse(taskID: "missing-target")
        model.handle(.message(taskID: "missing-target", "<asky-reaction>😊</asky-reaction>"), conversationID: other)
        model.handle(.taskState(taskID: "missing-target", .completed), conversationID: other)
        model.finishTask(conversationID: other)
        precondition(model.items.last?.text == "😊", "Missing target falls back to a visible reply")

        // User reacting to an AI bubble persists without starting a new agent turn.
        let reactionCID = try store.create(title: "用户给 AI 贴表情")
        let reactionUser = try store.append(conversationID: reactionCID, role: "user", text: "帮我总结一下")
        let reactionReply = try store.append(conversationID: reactionCID, role: "assistant", text: "已经为你总结好了。")
        model.open(reactionCID)
        let countBefore = model.items.count
        model.toggleUserReaction("👍", for: reactionReply.id)
        precondition(!model.isRunning, "User reacting to an AI bubble must not invoke the agent")
        precondition(model.items.count == countBefore, "User reacting must not append any reply")
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "👍")
        model.open(reactionCID)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "👍", "History preserves user reactions on AI bubbles")
        model.setUserReaction("not-an-emoji", for: reactionReply.id)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "👍", "Invalid non-emoji reaction is ignored")
        model.toggleUserReaction("❤️", for: reactionReply.id)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "❤️", "Selecting a different emoji swaps the reaction")
        model.open(reactionCID)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "❤️", "Swapped user reaction persists across reload")
        model.toggleUserReaction("❤️", for: reactionReply.id)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == nil, "Selecting the active reaction clears it")
        model.open(reactionCID)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == nil, "Cleared user reaction stays cleared")

        // Full emoji catalog integrity: every quick and expanded emoji must be valid and unique.
        precondition(ChatUserReactionCatalog.categories.count == 8, "Full emoji picker must expose 8 categories")
        var seenEmojis = Set<String>()
        for category in ChatUserReactionCatalog.categories {
            precondition(!category.emojis.isEmpty, "Category \(category.id) must not be empty")
            precondition(AgentReactionReply.isEmoji(category.icon), "Category icon \(category.icon) must be a valid emoji")
            for emoji in category.emojis {
                precondition(AgentReactionReply.isEmoji(emoji), "Catalog emoji \(emoji) in \(category.id) must pass AgentReactionReply.isEmoji")
                precondition(seenEmojis.insert(emoji).inserted, "Catalog emoji \(emoji) must not be duplicated")
            }
        }
        for quick in ChatUserReactionCatalog.quickEmojis {
            precondition(seenEmojis.contains(quick), "Quick emoji \(quick) must also exist in full catalog")
        }

        // User reacting with a non-quick emoji from the full catalog persists and toggles cleanly.
        model.toggleUserReaction("🚀", for: reactionReply.id)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "🚀", "Expanded catalog emoji must attach cleanly")
        model.open(reactionCID)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == "🚀", "Expanded catalog emoji must survive reload")
        model.toggleUserReaction("🚀", for: reactionReply.id)
        precondition(model.items.first { $0.id == reactionReply.id }?.userReaction == nil, "Expanded catalog emoji must clear on second selection")

        // Deleting a single user message removes only that message and keeps the AI reply.
        let deleted = await model.deleteUserMessage(reactionUser.id)
        precondition(deleted, "Deleting an idle user message must succeed")
        precondition(!model.items.contains { $0.id == reactionUser.id })
        precondition(model.items.contains { $0.id == reactionReply.id }, "Deleting user message preserves AI reply")
        model.open(reactionCID)
        precondition(store.message(reactionUser.id, conversationID: reactionCID) == nil)
        precondition(model.items.contains { $0.id == reactionReply.id })

        print("Reaction regression passed: all three modes, completed-only presentation, history, cancellation, target isolation, user reactions on AI bubbles, and single user message deletion")
    }
}


extension AgentReplyRegression {
    /// Run inside NSApplication.run: sendEvent alone does not exercise SwiftUI hover tracking.
    static func userBubbleHoverRegression() async throws {
        let originalPointer = NSEvent.mouseLocation
        func movePointer(_ point: NSPoint) {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        defer { movePointer(originalPointer) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let samples = ["Anthropic 呢?", "谢谢 🤖", String(repeating: "长消息达到最大宽度后正常换行。", count: 8)]
        let reply = "短 AI 回复也应保持宽度。"
        for (sampleIndex, sample) in samples.enumerated() {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-hover-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                let app = try AppModel(root: root)
                let store = ConversationStore(app.store)
                let cid = try store.create(title: "User bubble hover")
                try store.append(conversationID: cid, role: "user", text: sample)
                let model = AgentModel(app: app)
                model.open(cid)
                model.brandColor = .yellow
                model.beginResponse(taskID: "hover-reaction")
                model.handle(.message(taskID: "hover-reaction", "<asky-reaction>🤖</asky-reaction>\n" + reply), conversationID: cid)
                model.handle(.taskState(taskID: "hover-reaction", .completed), conversationID: cid)
                model.finishTask(conversationID: cid)
                let controller = AgentWindowController(model: model, presentation: WindowPresentation())
                controller.show()
                let window = NSApp.windows.first { $0.title == "Asky AI" && $0.isVisible }!
                defer { window.orderOut(nil) }
                // Other native regression windows may be running in the workspace.
                // Keep pointer events on this fixture rather than a normal-level window.
                window.level = .floating
                window.appearance = NSAppearance(named: appearance)
                NSApp.activate(ignoringOtherApps: true)
                movePointer(window.convertPoint(toScreen: NSPoint(x: 10, y: 10)))
                try await Task.sleep(for: .milliseconds(700))
                let surface = window.contentView!
                let texts = descendants(surface).compactMap { $0 as? NSTextView }
                let text = texts.first { $0.string == sample }!
                let answer = texts.first { $0.string == reply }!
                let initial = text.convert(text.bounds, to: surface)
                let answerFrame = answer.convert(answer.bounds, to: surface)
                let textFrame = text.convert(text.bounds, to: nil)
                // Left side action bar sits 8 pt left of the bubble,
                // containing More (28 pt) + 2 pt gap + Copy (28 pt), centered vertically.
                let copyPoint = NSPoint(x: textFrame.minX - AgentLayout.messageHorizontalInset - 8 - 14, y: textFrame.midY)
                let copyRect = surface.convert(NSRect(x: copyPoint.x - 14, y: copyPoint.y - 14, width: 28, height: 28), from: nil)
                func snapshot() -> NSBitmapImageRep {
                    let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
                    surface.cacheDisplay(in: surface.bounds, to: bitmap)
                    return bitmap
                }
                func pixels(_ bitmap: NSBitmapImageRep, in rect: NSRect) -> Data {
                    let scale = CGFloat(bitmap.pixelsWide) / surface.bounds.width
                    let crop = CGRect(x: rect.minX * scale,
                        y: (surface.bounds.height - rect.maxY) * scale,
                        width: rect.width * scale, height: rect.height * scale)
                    return NSBitmapImageRep(cgImage: bitmap.cgImage!.cropping(to: crop)!)
                        .representation(using: .png, properties: [:])!
                }
                let initialBitmap = snapshot()
                let hiddenCopy = pixels(initialBitmap, in: copyRect)
                let bubbleRect = initial.insetBy(dx: -AgentLayout.messageHorizontalInset, dy: -AgentLayout.userMessageVerticalInset)
                let beforeBubble = pixels(initialBitmap, in: bubbleRect)
                print("Hover \(sampleIndex) \(name) initial: \(initial)")
                for index in 0..<12 {
                    let phase = index % 3
                    let point = phase == 0 ? text.convert(NSPoint(x: 20, y: 10), to: nil)
                        : phase == 1 ? copyPoint : NSPoint(x: 10, y: 10)
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    movePointer(window.convertPoint(toScreen: point))
                    try await Task.sleep(for: .milliseconds(240))
                    surface.layoutSubtreeIfNeeded()
                    let frame = text.convert(text.bounds, to: surface)
                    let bitmap = snapshot()
                    if index < 3 {
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/user-bubble-hover-\(sampleIndex)-\(name)-\(phase).png"))
                    }
                    print("Hover \(sampleIndex) \(name) \(index): \(frame), target=\(point), pointer=\(window.mouseLocationOutsideOfEventStream), key=\(window.isKeyWindow)")
                    precondition(abs(frame.width - initial.width) < 0.5 && abs(frame.height - initial.height) < 0.5
                        && abs(frame.minX - initial.minX) < 0.5 && abs(frame.minY - initial.minY) < 0.5,
                        "Hovering must not resize or move the user bubble")
                    precondition(answer.convert(answer.bounds, to: surface) == answerFrame,
                        "User hover must not move or resize the AI reply")
                    precondition(pixels(bitmap, in: bubbleRect) == beforeBubble,
                        "The rendered bubble must remain pixel-identical")
                    precondition((pixels(bitmap, in: copyRect) == hiddenCopy) == (phase == 2),
                        "Copy must appear on hover, stay visible over its button, then hide on exit")
                }
                if sampleIndex < 2 { precondition(initial.width < 130, "Short user text must hug content") }
                else { precondition(initial.height > 40, "Long user text must wrap") }
            }
        }
        print("User bubble hover passed: 72 native pointer transitions, copy visibility, stable user/AI frames and bubble pixels, reactions, short/emoji/long text, light/dark")
    }

    static func bubbleMenuPreviewRegression() async throws {
        let originalPointer = NSEvent.mouseLocation
        func move(_ point: NSPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y))
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        func click(_ point: NSPoint, in window: NSWindow) async throws {
            let screen = window.convertPoint(toScreen: point)
            move(screen)
            try await Task.sleep(for: .milliseconds(160))
            let quartz = CGPoint(x: screen.x, y: NSScreen.screens[0].frame.maxY - screen.y)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: quartz,
                        mouseButton: .left)?.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(80))
            }
            try await Task.sleep(for: .milliseconds(260))
        }
        defer { move(originalPointer) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-bubble-menu-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "气泡操作菜单")
        let userText = "帮我把今天的会议要点整理成三句话吧"
        let replyText = "好的，今天会议主要确定了三件事：本周完成设计联调、下周二提测、发布前保留一次全量回归。"
        let userMessage = try store.append(conversationID: cid, role: "user", text: userText)
        let model = AgentModel(app: app)
        model.open(cid)
        model.brandColor = .purple
        model.beginResponse(taskID: "menu-turn")
        model.handle(.message(taskID: "menu-turn", "<asky-reaction>😊</asky-reaction>\n" + replyText), conversationID: cid)
        model.handle(.taskState(taskID: "menu-turn", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        let replyID = model.items.first { $0.kind == .assistant }!.id
        model.setUserReaction("😂", for: replyID)

        // Add earlier/later turns so we also verify expanding the full picker upward from a lower bubble.
        let lowerUserText = "顺便帮我确认一下发布清单"
        let lowerReplyText = "没问题，发布前我们会核对变更日志、签名与公证状态、自动更新清单以及核心路径的回归测试结果。"
        try store.append(conversationID: cid, role: "user", text: "好的，还有其他需要提前准备的事项吗？")
        try store.append(conversationID: cid, role: "assistant", text: "建议提前冻结接口字段，并同步一份给测试同学核对边界用例。")
        try store.append(conversationID: cid, role: "user", text: lowerUserText)
        let lowerReply = try store.append(conversationID: cid, role: "assistant", text: lowerReplyText)
        model.open(cid)
        model.setUserReaction("😂", for: lowerReply.id)

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        if let screen = NSScreen.screens.first {
            let origin = NSPoint(
                x: max(screen.visibleFrame.minX + 24, screen.visibleFrame.maxX - window.frame.width - 24),
                y: max(screen.visibleFrame.minY + 24, screen.visibleFrame.midY - window.frame.height / 2)
            )
            window.setFrameOrigin(origin)
        }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let backing = NSWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backing.backgroundColor = NSColor(white: 0.25, alpha: 1)
        backing.level = .floating
        backing.order(.below, relativeTo: window.windowNumber)
        defer { backing.orderOut(nil) }

        func capture(_ name: String) throws {
            let path = "build/bubble-menu-\(name).png"
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let rect = window.frame
            capture.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(NSScreen.screens[0].frame.maxY - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))", path]
            try capture.run()
            capture.waitUntilExit()
            precondition(capture.terminationStatus == 0)
        }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            backing.backgroundColor = name == "light" ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.16, alpha: 1)
            window.makeKeyAndOrderFront(nil)
            backing.order(.below, relativeTo: window.windowNumber)
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .milliseconds(600))
            let surface = window.contentView!
            let texts = descendants(surface).compactMap { $0 as? NSTextView }
            let userView = texts.first { $0.string == userText }!
            let replyView = texts.first { $0.string == replyText }!
            let lowerReplyView = texts.first { $0.string == lowerReplyText }!
            let userFrame = userView.convert(userView.bounds, to: nil)
            let replyFrame = replyView.convert(replyView.bounds, to: nil)
            let lowerReplyFrame = lowerReplyView.convert(lowerReplyView.bounds, to: nil)

            // 1. Hover top AI bubble -> click Emoji button -> capture quick bar, then expand downward.
            window.makeKeyAndOrderFront(nil)
            move(window.convertPoint(toScreen: NSPoint(x: replyFrame.midX, y: replyFrame.midY)))
            try await Task.sleep(for: .milliseconds(250))
            let aiBarLeft = replyFrame.maxX + AgentLayout.messageHorizontalInset + 8
            let aiEmojiPoint = NSPoint(x: aiBarLeft + 14, y: replyFrame.midY)
            let aiMorePoint = NSPoint(x: aiBarLeft + 72, y: replyFrame.midY)
            try await click(aiEmojiPoint, in: window)
            try capture("emoji-\(name)")

            // Click '+' at the right end of the quick bar (clamped near right edge: 560 - 12 - 20 = 528).
            let topExpandPoint = NSPoint(x: min(560 - 12 - 20, aiEmojiPoint.x + 102), y: replyFrame.midY + 14 + 6 + 20)
            try await click(topExpandPoint, in: window)
            try await Task.sleep(for: .milliseconds(250))
            try capture("emoji-expanded-below-\(name)")

            // Dismiss, then hover lower AI bubble -> click Emoji -> click '+' to expand upward (above quick bar).
            try await click(NSPoint(x: 20, y: 200), in: window)
            model.setUserReaction("😂", for: lowerReply.id)
            try await Task.sleep(for: .milliseconds(120))
            window.makeKeyAndOrderFront(nil)
            move(window.convertPoint(toScreen: NSPoint(x: lowerReplyFrame.midX, y: lowerReplyFrame.midY)))
            try await Task.sleep(for: .milliseconds(250))
            let lowerBarLeft = lowerReplyFrame.maxX + AgentLayout.messageHorizontalInset + 8
            let lowerEmojiPoint = NSPoint(x: lowerBarLeft + 14, y: lowerReplyFrame.midY)
            try await click(lowerEmojiPoint, in: window)
            let lowerExpandPoint = NSPoint(x: min(560 - 12 - 20, lowerEmojiPoint.x + 102), y: lowerReplyFrame.midY + 14 + 6 + 20)
            try await click(lowerExpandPoint, in: window)
            try await Task.sleep(for: .milliseconds(280))
            try capture("emoji-expanded-above-\(name)")

            // Scroll wheel inside the expanded full panel must not dismiss it; clicking a category tab jumps sections;
            // clicking an emoji cell inside the expanded grid selects that reaction.
            let panelRight = 560.0 - 12.0
            let panelLeft = panelRight - 306.0
            let quickBarTopAppKit = lowerReplyFrame.midY + 14 + 6 + 40
            let panelBottomAppKit = quickBarTopAppKit + 8
            let panelTopAppKit = panelBottomAppKit + 310
            let scrollCenter = NSPoint(x: (panelLeft + panelRight) / 2, y: (panelBottomAppKit + panelTopAppKit) / 2)
            move(window.convertPoint(toScreen: scrollCenter))
            try await Task.sleep(for: .milliseconds(100))
            // Exercise rapid continuous wheel scrolling across multiple categories and verify the
            // expanded picker stays responsive, remains open, and syncs scroll position cleanly.
            let emojiScrollView = descendants(surface).compactMap { $0 as? NSScrollView }
                .first { abs($0.bounds.width - 306) < 2 }
            precondition(emojiScrollView != nil, "Expanded emoji picker must host a native NSScrollView")
            let naturalScroll = (UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool) ?? true
            let wheelDelta: Int32 = naturalScroll ? 48 : -48
            let scrollStart = ContinuousClock.now
            for _ in 0..<24 {
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: wheelDelta, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(8))
            }
            let scrollElapsed = scrollStart.duration(to: .now)
            try await Task.sleep(for: .milliseconds(180))
            let scrolledY = emojiScrollView?.contentView.bounds.minY ?? -1
            print("Expanded emoji grid scroll check (\(name)): minY=\(Int(scrolledY)), docHeight=\(Int(emojiScrollView?.documentView?.frame.height ?? 0)), burst=\(scrollElapsed)")
            precondition(scrolledY > 400,
                         "Rapid wheel scrolling must advance the expanded emoji grid (minY=\(scrolledY))")
            try capture("emoji-expanded-scrolled-\(name)")
            // Click the 7th category tab (🚀 Travel & Places) at the top bar of the expanded panel.
            let travelTabPoint = NSPoint(x: panelLeft + 10 + 6 * 36 + 17, y: panelTopAppKit - 22)
            try await click(travelTabPoint, in: window)
            try await Task.sleep(for: .milliseconds(260))
            try capture("emoji-expanded-category-\(name)")
            // Click the first visible emoji cell in the Travel & Places section (🚗) and verify reaction updates.
            let firstCellPoint = NSPoint(x: panelLeft + 10 + 17, y: panelTopAppKit - 45 - 42)
            try await click(firstCellPoint, in: window)
            try await Task.sleep(for: .milliseconds(220))
            let updatedReaction = model.items.first { $0.id == lowerReply.id }?.userReaction
            precondition(updatedReaction != nil && updatedReaction != "😂",
                         "Clicking an emoji inside the expanded picker must update the message reaction (got \(String(describing: updatedReaction)))")
            model.setUserReaction("😂", for: lowerReply.id)

            // Dismiss then open AI More menu
            try await click(NSPoint(x: 20, y: 200), in: window)
            window.makeKeyAndOrderFront(nil)
            move(window.convertPoint(toScreen: NSPoint(x: replyFrame.midX, y: replyFrame.midY)))
            try await Task.sleep(for: .milliseconds(250))
            try await click(aiMorePoint, in: window)
            try capture("assistant-more-\(name)")

            // Dismiss then open User More menu (first button in 58pt bar left of user bubble)
            try await click(NSPoint(x: 20, y: 200), in: window)
            window.makeKeyAndOrderFront(nil)
            move(window.convertPoint(toScreen: NSPoint(x: userFrame.midX, y: userFrame.midY)))
            try await Task.sleep(for: .milliseconds(250))
            let userMorePoint = NSPoint(x: userFrame.minX - AgentLayout.messageHorizontalInset - 8 - 44, y: userFrame.midY)
            try await click(userMorePoint, in: window)
            try capture("user-more-\(name)")

            // Dismiss
            try await click(NSPoint(x: 20, y: 200), in: window)
            _ = userMessage
        }
        print("Bubble menu visual preview captured in light and dark")
    }

    static func reactionSwapPreviewRegression() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-reaction-swap-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "表情切换动效预览")
        let userText = "谢谢 🤖"
        let replyText = "短 AI 回复也应保持宽度。"
        try store.append(conversationID: cid, role: "user", text: userText)
        let model = AgentModel(app: app)
        model.open(cid)
        model.brandColor = .yellow
        model.beginResponse(taskID: "swap-turn")
        model.handle(.message(taskID: "swap-turn", "<asky-reaction>🤖</asky-reaction>\n" + replyText), conversationID: cid)
        model.handle(.taskState(taskID: "swap-turn", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        let replyID = model.items.first { $0.kind == .assistant }!.id
        model.setUserReaction("👍", for: replyID)

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        if let screen = NSScreen.screens.first {
            let origin = NSPoint(
                x: max(screen.visibleFrame.minX + 24, screen.visibleFrame.maxX - window.frame.width - 24),
                y: max(screen.visibleFrame.minY + 24, screen.visibleFrame.midY - window.frame.height / 2)
            )
            window.setFrameOrigin(origin)
        }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let backing = NSWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backing.level = .floating
        backing.order(.below, relativeTo: window.windowNumber)
        defer { backing.orderOut(nil) }

        func capture(_ name: String) throws {
            let path = "build/reaction-swap-\(name).png"
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let rect = window.frame
            capture.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(NSScreen.screens[0].frame.maxY - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))", path]
            try capture.run()
            capture.waitUntilExit()
            precondition(capture.terminationStatus == 0)
        }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            backing.backgroundColor = name == "light" ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.16, alpha: 1)
            model.setUserReaction("👍", for: replyID)
            try await Task.sleep(for: .milliseconds(550))
            try capture("before-\(name)")

            // Trigger dedicated emoji swap animation and capture early, peak, and settled states.
            model.toggleUserReaction("❤️", for: replyID)
            try await Task.sleep(for: .milliseconds(75))
            try capture("early-\(name)")
            try await Task.sleep(for: .milliseconds(75))
            try capture("peak-\(name)")
            try await Task.sleep(for: .milliseconds(400))
            try capture("after-\(name)")
            precondition(model.items.first { $0.id == replyID }?.userReaction == "❤️")
        }
        print("Reaction swap preview passed in light and dark")
    }

    static func deleteDialogPreviewRegression() async throws {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-delete-dialog-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "删除确认弹窗")
        try store.append(conversationID: cid, role: "user", text: "帮我整理一下最近的产品节奏和优先级")
        let longReply = """
        时间要对齐：8 月是组织重组加外部唱衰，10 月才出新版本节奏。至于“清理没啥用的人”这个说法，我倾向于先看核心链路与产出，而不是简单做减法。

        前面聊的几个方向里，最值得优先推进的是第一项：把高频交互的视觉层次与动效统一起来，这正是提升整体完成度的关键。
        """
        let reply = try store.append(conversationID: cid, role: "assistant", text: longReply)
        let targetUser = try store.append(conversationID: cid, role: "user", text: "帮我给我妈发一个短信，说我给她买的牛排明天到")

        let model = AgentModel(app: app)
        model.open(cid)
        model.brandColor = .purple

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        if let screen = NSScreen.screens.first {
            let origin = NSPoint(
                x: max(screen.visibleFrame.minX + 24, screen.visibleFrame.maxX - window.frame.width - 24),
                y: max(screen.visibleFrame.minY + 24, screen.visibleFrame.midY - window.frame.height / 2)
            )
            window.setFrameOrigin(origin)
        }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let backing = NSWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backing.level = .floating
        backing.order(.below, relativeTo: window.windowNumber)
        defer { backing.orderOut(nil) }

        func capture(_ name: String) throws {
            let path = "build/delete-dialog-\(name).png"
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let rect = window.frame
            capture.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(NSScreen.screens[0].frame.maxY - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))", path]
            try capture.run()
            capture.waitUntilExit()
            precondition(capture.terminationStatus == 0)
        }

        // Wait for initial window presentation and activation before opening the dialog.
        try await Task.sleep(for: .milliseconds(450))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await Task.sleep(for: .milliseconds(250))

        let originalPointer = NSEvent.mouseLocation
        func movePointer(_ point: NSPoint) {
            let screenHeight = NSScreen.screens[0].frame.maxY
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: screenHeight - point.y))
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: point.x, y: screenHeight - point.y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        defer { movePointer(originalPointer) }

        let targetItem = model.items.first { $0.id == targetUser.id }!
        model.confirmAndDeleteUserMessage(targetItem)
        precondition(model.pendingDeleteMessage?.id == targetUser.id)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            backing.backgroundColor = name == "light" ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.14, alpha: 1)
            backing.order(.below, relativeTo: window.windowNumber)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .milliseconds(550))
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(!(window.firstResponder is NSTextView),
                         "Composer text view must not keep focus while delete dialog is open in \(name) mode")

            let surface = window.contentView!
            let buttons = descendants(surface).compactMap { $0 as? NSButton }
            let cancelButton = buttons.first { $0.accessibilityIdentifier() == "chat-delete-confirm-cancel" }
            let deleteButton = buttons.first { $0.accessibilityIdentifier() == "chat-delete-confirm-delete" }
            let closeButton = buttons.first { $0.accessibilityIdentifier() == "chat-delete-confirm-close" }
            precondition(cancelButton != nil && deleteButton != nil,
                         "Delete confirmation dialog buttons must be present in \(name) mode")
            precondition(closeButton == nil,
                         "Delete confirmation dialog must not render a top-right close button in \(name) mode")
            let cancelFrame = cancelButton!.convert(cancelButton!.bounds, to: surface)
            let deleteFrame = deleteButton!.convert(deleteButton!.bounds, to: surface)
            let pairMidX = (cancelFrame.minX + deleteFrame.maxX) / 2
            precondition(abs(pairMidX - surface.bounds.midX) < 3,
                         "Delete confirmation dialog must stay horizontally centered (pairMidX=\(pairMidX), midX=\(surface.bounds.midX))")
            precondition(abs(cancelFrame.width - deleteFrame.width) < 1.5,
                         "Cancel and Delete buttons must share equal width (\(cancelFrame.width) vs \(deleteFrame.width))")
            try capture(name)
        }

        // Hovering over the dialog card header area (sitting above selectable AI text), action buttons,
        // and the covered composer must keep the arrow cursor instead of leaking an I-beam cursor.
        let openSurface = window.contentView!
        let openButtons = descendants(openSurface).compactMap { $0 as? NSButton }
        let cancelBtn = openButtons.first { $0.accessibilityIdentifier() == "chat-delete-confirm-cancel" }!
        let deleteBtn = openButtons.first { $0.accessibilityIdentifier() == "chat-delete-confirm-delete" }!
        let composerView = descendants(openSurface).compactMap { $0 as? NSTextView }.first { $0.isEditable }!
        let replyTextView = descendants(openSurface).compactMap { $0 as? ChatSelectableTextView }
            .first { $0.string.contains("时间要对齐") }!
        let deletePointInWindow = deleteBtn.convert(NSPoint(x: deleteBtn.bounds.midX, y: deleteBtn.bounds.midY), to: nil)
        let cardHeaderPointInWindow = NSPoint(x: deletePointInWindow.x, y: deletePointInWindow.y + 84)
        let cursorTargets: [(String, NSPoint)] = [
            ("dialog header", cardHeaderPointInWindow),
            ("cancel button", cancelBtn.convert(NSPoint(x: cancelBtn.bounds.midX, y: cancelBtn.bounds.midY), to: nil)),
            ("delete button", deletePointInWindow),
            ("covered composer", composerView.convert(NSPoint(x: 24, y: composerView.bounds.midY), to: nil)),
        ]
        for (label, pointInWindow) in cursorTargets {
            movePointer(window.convertPoint(toScreen: pointInWindow))
            try await Task.sleep(for: .milliseconds(160))
            precondition(NSCursor.current == .arrow,
                         "Hovering \(label) while delete dialog is open must show arrow cursor, not I-beam")
        }

        // Escape cancels ONLY the dialog, keeping the Agent window visible and preserving the message.
        let escEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
        NSApp.sendEvent(escEvent)
        try await Task.sleep(for: .milliseconds(220))
        precondition(model.pendingDeleteMessage == nil, "Escape must dismiss the delete dialog")
        precondition(window.isVisible, "Escape on delete dialog must not close the Agent window")
        precondition(model.items.contains { $0.id == targetUser.id }, "Cancelling must preserve the user message")

        // After dismissing the dialog, hovering selectable reply text restores the I-beam cursor.
        let replyHoverPoint = replyTextView.convert(NSPoint(x: 24, y: 12), to: nil)
        movePointer(window.convertPoint(toScreen: replyHoverPoint))
        try await Task.sleep(for: .milliseconds(180))
        precondition(NSCursor.current == .iBeam,
                     "After dismissing delete dialog, hovering selectable reply text must restore I-beam cursor")

        // Clicking outside cancels without deleting.
        model.confirmAndDeleteUserMessage(targetItem)
        try await Task.sleep(for: .milliseconds(260))
        precondition(model.pendingDeleteMessage?.id == targetUser.id)
        let outsideClick = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 24, y: 24), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
        NSApp.sendEvent(outsideClick)
        try await Task.sleep(for: .milliseconds(220))
        precondition(model.pendingDeleteMessage == nil, "Clicking outside must dismiss the delete dialog")
        precondition(model.items.contains { $0.id == targetUser.id }, "Outside click must preserve the user message")

        // Re-open and confirm via the Delete button removes only the targeted user message.
        model.confirmAndDeleteUserMessage(targetItem)
        try await Task.sleep(for: .milliseconds(300))
        let surface = window.contentView!
        let deleteButton = descendants(surface).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "chat-delete-confirm-delete" }!
        deleteButton.performClick(nil)
        for _ in 0..<40 where model.items.contains(where: { $0.id == targetUser.id }) {
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(model.pendingDeleteMessage == nil, "Confirming must dismiss the delete dialog")
        precondition(!model.items.contains { $0.id == targetUser.id }, "Confirming must delete the targeted user message")
        precondition(model.items.contains { $0.id == reply.id }, "Confirming must preserve sibling AI replies")
        precondition(store.message(targetUser.id, conversationID: cid) == nil, "Deleted message must be removed from store")
        print("Delete confirmation dialog regression passed in light and dark")
    }

    static func copyToastRegression() async throws {
        let originalPointer = NSEvent.mouseLocation
        func move(_ point: NSPoint) {
            let quartz = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
            CGWarpMouseCursorPosition(quartz)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: quartz, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        func click(_ point: NSPoint, in window: NSWindow) async throws {
            let screen = window.convertPoint(toScreen: point)
            move(screen)
            try await Task.sleep(for: .milliseconds(160))
            let quartz = CGPoint(x: screen.x, y: NSScreen.screens[0].frame.maxY - screen.y)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: quartz, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(80))
            }
            try await Task.sleep(for: .milliseconds(260))
        }
        defer { move(originalPointer) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func findAccessibilityElement(id: String, in root: AnyObject) -> NSAccessibilityProtocol? {
            var visited = Set<ObjectIdentifier>()
            func walk(_ node: AnyObject) -> NSAccessibilityProtocol? {
                guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
                if let element = node as? NSAccessibilityProtocol {
                    if element.accessibilityIdentifier() == id { return element }
                    if let children = element.accessibilityChildren() as? [AnyObject] {
                        for child in children {
                            if let match = walk(child) { return match }
                        }
                    }
                }
                if let view = node as? NSView {
                    for subview in view.subviews {
                        if let match = walk(subview) { return match }
                    }
                }
                return nil
            }
            return walk(root)
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-copy-toast-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "复制提示回归")
        let replyText = "AI 短剧刚好把这两条同时解开了。成本压到原来的一小部分，于是同样的广告收入能对应更多部剧，单部亏损不再是硬约束；产能不再受人限制，一个人加一套流程就能批量出片，供给曲线直接抬起来。"
        try store.append(conversationID: cid, role: "user", text: "聊聊 AI 短剧的供给变化")
        let replyMessage = try store.append(conversationID: cid, role: "assistant", text: replyText)
        try store.append(conversationID: cid, role: "assistant", text: "飞轮真正转起来，靠的是这几个环节接上了。")

        let model = AgentModel(app: app)
        model.open(cid)
        model.brandColor = .purple

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        if let screen = NSScreen.screens.first {
            let origin = NSPoint(
                x: max(screen.visibleFrame.minX + 24, screen.visibleFrame.maxX - window.frame.width - 24),
                y: max(screen.visibleFrame.minY + 24, screen.visibleFrame.midY - window.frame.height / 2)
            )
            window.setFrameOrigin(origin)
        }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let backing = NSWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backing.level = .floating
        backing.order(.below, relativeTo: window.windowNumber)
        defer { backing.orderOut(nil) }

        func capture(_ name: String) throws {
            let path = "build/agent-copy-toast-\(name).png"
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            let rect = window.frame
            capture.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(NSScreen.screens[0].frame.maxY - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))", path]
            try capture.run()
            capture.waitUntilExit()
            precondition(capture.terminationStatus == 0)
        }

        let expectedToast = StatusToast(message: NSLocalizedString("已复制", comment: ""), kind: .success)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            model.clearToast()
            NSPasteboard.general.clearContents()
            window.appearance = NSAppearance(named: appearance)
            backing.backgroundColor = name == "light" ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.14, alpha: 1)
            backing.order(.below, relativeTo: window.windowNumber)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .milliseconds(500))

            let surface = window.contentView!
            let texts = descendants(surface).compactMap { $0 as? NSTextView }
            let replyView = texts.first { $0.string.contains("AI 短剧刚好把这两条同时解开了") }!
            let replyFrame = replyView.convert(replyView.bounds, to: nil)

            // Hover assistant bubble -> open More menu -> click "复制".
            move(window.convertPoint(toScreen: NSPoint(x: replyFrame.midX, y: replyFrame.midY)))
            try await Task.sleep(for: .milliseconds(240))
            let moreTrigger = findAccessibilityElement(id: "assistant-more-trigger-" + replyMessage.id, in: surface)
            precondition(moreTrigger != nil, "Assistant more trigger must be accessible in \(name) mode")
            let moreScreenFrame = moreTrigger!.accessibilityFrame()
            let aiMorePoint = window.convertPoint(fromScreen: NSPoint(x: moreScreenFrame.midX, y: moreScreenFrame.midY))
            try await click(aiMorePoint, in: window)

            // Locate the opened More menu surface (width 196) and click its first action row ("复制").
            let menuBacking = descendants(surface).first { abs($0.bounds.width - 196) < 2 && $0.bounds.height > 80 }
            precondition(menuBacking != nil, "Assistant more menu must open in \(name) mode")
            let menuRect = menuBacking!.convert(menuBacking!.bounds, to: nil)
            let copyWindowPoint = NSPoint(x: menuRect.midX, y: menuRect.maxY - 56)
            try await click(copyWindowPoint, in: window)
            try await Task.sleep(for: .milliseconds(250))

            precondition(NSPasteboard.general.string(forType: .string) == replyText,
                         "Clicking copy in bubble more menu must copy assistant message text in \(name) mode")
            precondition(model.toast == expectedToast,
                         "Successful copy must show '\(expectedToast)' toast in \(name) mode (got \(String(describing: model.toast)))")

            let toastView = descendants(surface).first { $0.accessibilityIdentifier() == "agent-status-toast-surface" }
            precondition(toastView != nil, "Toast surface view must be present in \(name) mode")
            let toastRect = toastView!.convert(toastView!.bounds, to: nil)
            precondition(!toastRect.isEmpty, "Toast frame must be non-empty in \(name) mode")
            let topOffset = window.contentLayoutRect.height - toastRect.maxY
            let centerDrift = abs(toastRect.midX - window.contentLayoutRect.width / 2)
            precondition(NSRect(origin: .zero, size: window.contentLayoutRect.size).contains(toastRect),
                         "Toast must remain inside the Agent window (\(toastRect) vs \(window.contentLayoutRect.size))")
            precondition(abs(topOffset - 48) <= 2,
                         "Toast top must sit 48 pt below window top in \(name) mode (got \(topOffset))")
            precondition(centerDrift <= 2,
                         "Toast must stay horizontally centered in \(name) mode (drift=\(centerDrift))")
            try capture(name)
            print("Copy toast geometry (\(name)): topOffset=\(topOffset)pt, centerDrift=\(centerDrift)pt, size=\(toastRect.size)")
        }

        // Verify 3-second lifetime and timer reset on repeated copy.
        model.clearToast()
        model.showToast(expectedToast.message, kind: expectedToast.kind)
        try await Task.sleep(for: .milliseconds(1500))
        precondition(model.toast == expectedToast, "Toast must remain visible 1.5s after showing")
        model.showToast(expectedToast.message, kind: expectedToast.kind)
        try await Task.sleep(for: .milliseconds(2000))
        precondition(model.toast == expectedToast, "Repeated copy must restart the 3s toast lifetime")
        try await Task.sleep(for: .milliseconds(1300))
        precondition(model.toast == nil, "Toast must disappear automatically 3s after the latest copy")
        print("Copy toast regression passed in light and dark (48pt top offset, 3s lifetime, reset on repeat)")
    }

    static func selectionCopyToastRegression() async throws {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func clickPanel(_ panel: NSWindow, xFraction: CGFloat) async throws {
            let point = NSPoint(x: panel.frame.width * xFraction, y: panel.frame.height / 2)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                NSApp.sendEvent(event)
                try await Task.sleep(for: .milliseconds(60))
            }
            try await Task.sleep(for: .milliseconds(200))
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-selection-copy-toast-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "划词复制提示回归")
        let userText = "请帮我总结一下划词复制的交互反馈"
        let replyText = "划词复制成功后，顶部应展示与整条消息复制一致的已复制提示，并在三秒后自动消失。"
        try store.append(conversationID: cid, role: "user", text: userText)
        try store.append(conversationID: cid, role: "assistant", text: replyText)

        let model = AgentModel(app: app)
        model.open(cid)
        model.brandColor = .purple

        let controller = AgentWindowController(model: model, presentation: WindowPresentation())
        controller.show()
        let window = NSApp.windows.first { $0.title == "Asky AI" && $0.isVisible }!
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await Task.sleep(for: .milliseconds(400))

        let expectedToast = StatusToast(message: NSLocalizedString("已复制", comment: ""), kind: .success)
        let surface = window.contentView!
        let selectableViews = descendants(surface).compactMap { $0 as? ChatSelectableTextView }
        let replySelectable = selectableViews.first { $0.string.contains("划词复制成功后") }!
        let userSelectable = selectableViews.first { $0.string.contains("请帮我总结一下") }!

        // 1. Assistant bubble selection copy -> pasteboard updated, menu closed, selection cleared, toast shown.
        func triggerSelectionCopy(on textView: ChatSelectableTextView, length: Int) async throws -> String {
            let range = NSRange(location: 0, length: min(length, (textView.string as NSString).length))
            let expected = (textView.string as NSString).substring(with: range)
            window.makeFirstResponder(textView)
            textView.setSelectedRange(range)
            textView.showSelectionMenu()
            try await Task.sleep(for: .milliseconds(160))
            guard let panel = window.childWindows?.first(where: { $0 is SurfacePanel && $0.isVisible }) else {
                fatalError("ChatSelectionMenu must appear for selected text")
            }
            try await clickPanel(panel, xFraction: 0.25)
            precondition(!panel.isVisible, "ChatSelectionMenu must close after successful copy")
            return expected
        }

        model.clearToast()
        NSPasteboard.general.clearContents()
        let copiedReply = try await triggerSelectionCopy(on: replySelectable, length: 12)
        precondition(NSPasteboard.general.string(forType: .string) == copiedReply,
                     "Assistant selection copy must write selected text to pasteboard")
        precondition(replySelectable.selectedRange().length == 0,
                     "Assistant selection must clear after successful copy")
        precondition(model.toast == expectedToast,
                     "Assistant selection copy must show '\(expectedToast)' toast (got \(String(describing: model.toast)))")
        precondition(descendants(surface).contains { $0.accessibilityIdentifier() == "agent-status-toast-surface" },
                     "Toast surface view must be rendered after selection copy")

        // 2. Repeated selection copy resets the 3s auto-dismiss timer (also covers user bubble entry).
        try await Task.sleep(for: .milliseconds(1500))
        precondition(model.toast == expectedToast, "Toast must remain visible 1.5s after selection copy")
        NSPasteboard.general.clearContents()
        let copiedUser = try await triggerSelectionCopy(on: userSelectable, length: 8)
        precondition(NSPasteboard.general.string(forType: .string) == copiedUser,
                     "User bubble selection copy must write selected text to pasteboard")
        precondition(userSelectable.selectedRange().length == 0,
                     "User bubble selection must clear after successful copy")
        precondition(model.toast == expectedToast, "Repeated selection copy must keep '\(expectedToast)' toast visible")
        try await Task.sleep(for: .milliseconds(2000))
        precondition(model.toast == expectedToast, "Repeated selection copy must reset the 3s toast timer")
        try await Task.sleep(for: .milliseconds(1300))
        precondition(model.toast == nil, "Selection copy toast must disappear automatically 3s after latest copy")

        // 3. Failed clipboard write in ChatSelectionMenu must not show the toast.
        do {
            let previousCopy = ChatSelectionMenu.copyToClipboard
            defer { ChatSelectionMenu.copyToClipboard = previousCopy }
            ChatSelectionMenu.copyToClipboard = { _ in false }
            model.clearToast()
            window.makeFirstResponder(replySelectable)
            replySelectable.setSelectedRange(NSRange(location: 0, length: 6))
            replySelectable.showSelectionMenu()
            try await Task.sleep(for: .milliseconds(160))
            let panel = window.childWindows!.first { $0 is SurfacePanel && $0.isVisible }!
            try await clickPanel(panel, xFraction: 0.25)
            precondition(model.toast == nil, "Failed selection copy must not show '\(expectedToast)' toast")
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            replySelectable.keyDown(with: escape)
        }

        // 4. Selection quote action ("添加到对话") remains intact.
        do {
            let quotesBefore = model.quotes.count
            window.makeFirstResponder(replySelectable)
            replySelectable.setSelectedRange(NSRange(location: 0, length: 8))
            replySelectable.showSelectionMenu()
            try await Task.sleep(for: .milliseconds(160))
            let panel = window.childWindows!.first { $0 is SurfacePanel && $0.isVisible }!
            try await clickPanel(panel, xFraction: 0.72)
            precondition(model.quotes.count == quotesBefore + 1, "Selection quote action must still append a quote")
        }

        // 5. nonInteractive and ChatSourceTextViewPool reuse clear copyFeedbackAction.
        do {
            var staleFired = false
            let hostWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 320, height: 120),
                styleMask: [.titled], backing: .buffered, defer: false)
            hostWindow.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: ChatInlineText(markdown: "回收测试文本", literal: true, nonInteractive: false)
                .environment(\.chatCopyFeedbackAction, { staleFired = true }))
            hostWindow.contentView = host
            host.layoutSubtreeIfNeeded()
            let interactiveText = descendants(host).compactMap { $0 as? ChatSelectableTextView }.first!
            precondition(interactiveText.copyFeedbackAction != nil, "Interactive ChatInlineText must bind copyFeedbackAction")

            host.rootView = ChatInlineText(markdown: "回收测试文本", literal: true, nonInteractive: true)
                .environment(\.chatCopyFeedbackAction, { staleFired = true })
            host.layoutSubtreeIfNeeded()
            let nonInteractiveText = descendants(host).compactMap { $0 as? ChatSelectableTextView }.first!
            precondition(nonInteractiveText.copyFeedbackAction == nil, "nonInteractive ChatInlineText must clear copyFeedbackAction")

            hostWindow.contentView = nil
            let recycledHost = NSHostingView(rootView: ChatInlineText(markdown: "复用测试文本", literal: true, nonInteractive: false))
            hostWindow.contentView = recycledHost
            recycledHost.layoutSubtreeIfNeeded()
            let recycledText = descendants(recycledHost).compactMap { $0 as? ChatSelectableTextView }.first!
            precondition(recycledText.copyFeedbackAction == nil, "Recycled ChatSelectableTextView must not retain stale copyFeedbackAction")
            recycledText.copyFeedbackAction?()
            precondition(!staleFired, "Stale copyFeedbackAction closure must never fire after recycle")
            hostWindow.contentView = nil
        }

        print("Selection copy toast regression passed: assistant/user selection copy, 3s reset & auto-dismiss, copy failure no-toast, quote intact, nonInteractive & pool cleanup")
    }
}

extension AgentReplyRegression {
    static func protocolTagsRegression(app: AppModel) async throws {
        let store = ConversationStore(app.store)
        let model = AgentModel(app: app)
        let prompt = "打完针胳膊酸了一两天，现在已经好了。"
        let answer = "胳膊酸个一两天挺常见的，好得快就说明反应不重。二月初第二针前，要是后面几天还有硬块或者低烧，随时说一声，一般没大碍。有啥要弄的随时找我～"
        let source = "<asky-reaction>👍</asky-reaction>" + answer
        let cid = try store.create(title: prompt)
        let first = try store.append(conversationID: cid, role: "user", text: prompt)
        let second = try store.append(conversationID: cid, role: "user", text: "谢谢")
        model.open(cid)
        model.beginResponse(taskID: "a", reactionTarget: (first.id, cid))
        model.beginResponse(taskID: "b", reactionTarget: (second.id, cid))
        var prefix = ""
        for ch in source {
            prefix.append(ch)
            model.handle(.textDelta(taskID: "a", String(ch)), conversationID: cid)
            let preview = ReplyBubbleStream.previewParts(prefix).joined()
            precondition(answer.hasPrefix(preview))
        }
        model.handle(.message(taskID: "b", "好<asky-reaction>😊</asky-reaction><asky-split/>再见"), conversationID: cid)
        for id in ["b", "a"] {
            model.handle(.taskState(taskID: id, .completed), conversationID: cid)
            model.finishTask(conversationID: cid, taskID: id)
        }
        model.open(cid)
        precondition(model.items.first { $0.id == first.id }?.agentReaction == "👍")
        precondition(model.items.first { $0.id == second.id }?.agentReaction == "😊")
        precondition(model.items.filter { $0.responseID == "b" }.map(\.text) == ["好", "再见"])
        precondition(model.items.first { $0.responseID == "a" }?.text == answer)

        let old = try store.create(title: prompt)
        _ = try store.append(conversationID: old, role: "user", text: prompt)
        let raw = try store.append(conversationID: old, role: "assistant", text: source)
        model.open(old)
        let user = model.items[0], assistant = model.items[1]
        precondition(user.agentReaction == "👍" && assistant.text == answer)
        precondition(store.message(raw.id, conversationID: old)?.text == source)
        precondition(ChatReplyContent.resolve(source).parts == [.init(id: 0, content: .markdown(answer))])
        precondition(ChatItem(id: "copy", kind: .assistant, text: source).copyableText == answer)
        precondition(ComposerTextPreview.replySummary(source).plainText == answer)
        let alerts = AgentReplyNotifications(shouldNotify: { true }, openReply: { _ in }, isChatKeyWindow: { false })
        let alert = alerts.blockedRequestIfNeeded(id: "test", body: source, permission: .authorized)
        precondition(alert?.content.body == answer)
        let output = URL(filePath: ProcessInfo.processInfo.environment["ASKY_PROTOCOL_CAPTURE"] ?? "build")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let popover = ChatBubblePopoverController()
        for scheme in [ColorScheme.light, .dark] {
            let content = VStack(spacing: 18) {
                ChatBubble(item: user, model: model, bubblePopover: popover)
                ChatBubble(item: assistant, model: model, bubblePopover: popover)
            }
            .frame(width: 540)
            .padding(24)
            .background(SolidWindowPalette.windowBackground(scheme))
            .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2),
                pixelsHigh: Int(host.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let name = scheme == .dark ? "dark@2x.png" : "light@2x.png"
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appending(path: name))
            window.contentView = nil
        }
        print("Protocol tags passed – parallel lanes, history, preview, copy, notifications, light and dark @2x")
    }
}
