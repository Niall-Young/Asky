import AppKit
import SwiftUI
import LocalStore
import Contracts

/// Check the actual chat margin, including when macOS normally reserves space for a scrollbar.
@main @MainActor
enum TranscriptScrollRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            try await check(appearance)
        }
    }

    private static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let id = try store.create(title: "Transcript")
        for index in 1...16 {
            _ = try store.append(conversationID: id, role: "user", text: "Question \(index)")
            _ = try store.append(conversationID: id, role: "assistant", text: "Reply \(index)")
        }
        await model.open(id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AgentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(900))
        func transcript(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.contentSize.height > 200 { return scroll }
            return view.subviews.lazy.compactMap { transcript(in: $0) }.first
        }
        guard let scroll = transcript(in: host), let document = scroll.documentView else {
            fatalError("Missing transcript")
        }
        let travel = document.bounds.height - scroll.contentSize.height
        precondition(travel > 680 && abs(scroll.contentSize.width - host.bounds.width) < 1)

        func capture(_ state: String) throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw CocoaError(.coderValueNotFound)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(filePath: "build/transcript-\(appearance.rawValue)-\(state).png"))
            return bitmap
        }
        func contrast(_ image: NSBitmapImageRep, y: CGFloat) -> CGFloat {
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            func brightness(_ inset: CGFloat) -> CGFloat {
                image.colorAt(x: image.pixelsWide - Int(inset * scale), y: Int(y * scale))!
                    .usingColorSpace(.sRGB)!.brightnessComponent
            }
            return abs(brightness(4) - brightness(8))
        }
        func move(to y: CGFloat) async throws {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await Task.sleep(for: .milliseconds(160))
        }
        try await move(to: 0)
        let top = try capture("top")
        precondition((0.03...0.20).contains(contrast(top, y: 115)) && contrast(top, y: 500) < 0.02)
        try await move(to: travel)
        let bottom = try capture("bottom")
        precondition(contrast(bottom, y: 115) < 0.02 && (0.03...0.20).contains(contrast(bottom, y: 590)))
        try await Task.sleep(for: .milliseconds(650))
        let idle = try capture("idle")
        precondition(contrast(idle, y: 590) < 0.02)
        // Exercise the actual SwiftUI transcript while each provider chunk is paused.
        let chat = try store.create(title: "Stream")
        try store.append(conversationID: chat, role: "user", text: "周末想去走走，有什么建议？")
        await model.open(chat)
        model.beginResponse(taskID: "stream")
        try await Task.sleep(for: .milliseconds(400))
        func textViews(_ view: NSView) -> [ChatSelectableTextView] {
            if let text = view as? ChatSelectableTextView { return [text] }
            return view.subviews.flatMap(textViews)
        }
        let bubbles = ["可以去西湖边走走。", "早上从断桥出发，沿白堤慢慢走。", "傍晚去看日落。"]
        let marker = AgentMessageSplit.marker
        let chunks = [bubbles[0] + "<asky-spl", "it/>" + bubbles[1], marker + bubbles[2]]
        for (index, chunk) in chunks.enumerated() {
            model.handle(.textDelta(taskID: "stream", chunk), conversationID: chat)
            for _ in 0..<75 {
                try await Task.sleep(for: .milliseconds(16))
                host.layoutSubtreeIfNeeded()
                let texts = textViews(host).map(\.string)
                precondition(!texts.contains { $0.contains("asky-spl") })
                if texts.filter(bubbles.contains) == Array(bubbles.prefix(index + 1)) { break }
            }
            _ = try capture("stream-\(index + 1)")
            let texts = textViews(host).map(\.string)
            precondition(!texts.contains { $0.contains("asky-spl") })
            precondition(texts.filter(bubbles.contains) == Array(bubbles.prefix(index + 1)), "Unexpected live bubbles: \(texts)")
        }
        model.handle(.message(taskID: "stream", bubbles.joined(separator: marker)), conversationID: chat)
        model.handle(.taskState(taskID: "stream", .completed), conversationID: chat)
        model.finishTask(conversationID: chat)
        try await Task.sleep(for: .milliseconds(200))
        _ = try capture("stream-done")
        let replies = textViews(host).filter { bubbles.contains($0.string) }
        precondition(replies.map(\.string) == bubbles && replies.allSatisfy { $0.contextActions?.copyFullTurn != nil })
        model.beginResponse(taskID: "link")
        let intro = "路线可以参考"
        model.handle(.textDelta(taskID: "link", intro + "[地图](https://example.com/route_(a)"), conversationID: chat)
        try await Task.sleep(for: .milliseconds(550))
        _ = try capture("link-pending")
        precondition(textViews(host).contains { $0.string == intro })
        model.handle(.textDelta(taskID: "link", ")，沿湖向西走。"), conversationID: chat)
        for _ in 0..<140 {
            try await Task.sleep(for: .milliseconds(16))
            host.layoutSubtreeIfNeeded()
            for view in textViews(host) where view.string.hasPrefix(intro) {
                precondition(view.string == intro || view.string.hasPrefix(intro + "地图"))
                precondition(!view.string.contains("example.com"))
            }
            if textViews(host).contains(where: { $0.string == intro + "地图，沿湖向西走。" }) { break }
        }
        _ = try capture("link-complete")
        guard let body = textViews(host).first(where: { $0.string == intro + "地图，沿湖向西走。" }) else {
            preconditionFailure("Missing link label")
        }
        let destination = body.textStorage?.attribute(.link, at: intro.utf16.count, effectiveRange: nil) as? URL
        precondition(destination?.absoluteString == "https://example.com/route_(a)")
        model.handle(.taskState(taskID: "link", .cancelled), conversationID: chat)
        model.finishTask(conversationID: chat)

        // Bare www. URLs followed directly by Chinese punctuation must stay valid and never swallow trailing prose.
        model.beginResponse(taskID: "bare-url")
        let bareIntro = "百度的官网是 "
        let bareHost = "www.baidu.com"
        let bareTail = "，直接浏览器打开或搜「百度」都行。"
        model.handle(.textDelta(taskID: "bare-url", bareIntro + "www.bai"), conversationID: chat)
        try await Task.sleep(for: .milliseconds(550))
        host.layoutSubtreeIfNeeded()
        precondition(textViews(host).contains { $0.string.trimmingCharacters(in: .whitespaces) == bareIntro.trimmingCharacters(in: .whitespaces) })
        precondition(!textViews(host).contains { $0.string.contains("www.bai") })
        model.handle(.textDelta(taskID: "bare-url", "du.com" + bareTail), conversationID: chat)
        for _ in 0..<160 {
            try await Task.sleep(for: .milliseconds(16))
            host.layoutSubtreeIfNeeded()
            if textViews(host).contains(where: { $0.string == bareIntro + bareHost + bareTail }) { break }
        }
        guard let bareBody = textViews(host).first(where: { $0.string == bareIntro + bareHost + bareTail }) else {
            preconditionFailure("Missing bare URL body")
        }
        var linkRange = NSRange(location: 0, length: 0)
        let bareDestination = bareBody.textStorage?.attribute(.link, at: bareIntro.utf16.count, effectiveRange: &linkRange) as? URL
        precondition(bareDestination?.absoluteString == "https://www.baidu.com", "Unexpected bare URL destination: \(String(describing: bareDestination))")
        precondition(linkRange == NSRange(location: bareIntro.utf16.count, length: bareHost.utf16.count),
                     "Bare URL swallowed trailing text: range=\(linkRange)")
        precondition(bareBody.textStorage?.attribute(.link, at: bareIntro.utf16.count + bareHost.utf16.count, effectiveRange: nil) == nil)
        model.handle(.taskState(taskID: "bare-url", .cancelled), conversationID: chat)
        model.finishTask(conversationID: chat)
        // Prepend offscreen history while reading and selecting an existing reply.
        let history = try store.create(title: "Reading position")
        for i in 0..<72 {
            try store.append(conversationID: history, role: i.isMultiple(of: 2) ? "user" : "assistant",
                             text: "Reading \(i)\n\nSecond **paragraph**")
        }
        await model.open(history)
        try await Task.sleep(for: .milliseconds(400))
        try await move(to: 500)
        host.layoutSubtreeIfNeeded()
        func historyMarker(_ view: NSView) -> TranscriptMarkerNSView? {
            if let view = view as? TranscriptMarkerNSView, view.viewport != nil { return view }
            return view.subviews.lazy.compactMap { historyMarker($0) }.first
        }
        guard let viewport = historyMarker(host)?.viewport, let clip = viewport.scroll?.contentView,
              let selected = textViews(host).first(where: {
                  let y = clip.convert($0.bounds, from: $0).minY - clip.bounds.minY
                  return $0.string.hasPrefix("Reading ") && y > 120 && y < 450
              }) else { preconditionFailure("Missing visible history text") }
        let before = clip.convert(selected.bounds, from: selected).minY - clip.bounds.minY
        let original = selected.string
        selected.setSelectedRange(NSRange(location: 0, length: 7))
        let previousCount = model.items.count
        await model.loadOlder(limit: AgentModel.scrollPage) { update in viewport.preserveReadingPosition(update) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        let after = clip.convert(selected.bounds, from: selected).minY - clip.bounds.minY
        precondition(model.items.count == previousCount + AgentModel.scrollPage)
        precondition(selected.window === window && selected.string == original && selected.localSelectedContent == "Reading")
        precondition(abs(before - after) <= 0.5, "Prepend moved selection from \(before) to \(after)")
        precondition(!window.isVisible && !NSApp.isActive)
        precondition(Keychain.systemOperationCount == 0)
        print("Transcript scroll passed (\(appearance.rawValue)) drift=\(abs(before - after))pt isActive=false Keychain=0")
    }
}
