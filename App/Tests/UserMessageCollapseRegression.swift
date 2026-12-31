import AppKit
import LocalStore
import SwiftUI

/// Exercise the same response group, native Markdown and disclosure button as a live turn.
@main @MainActor
enum UserMessageCollapseRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
        precondition(Keychain(root: FileManager.default.temporaryDirectory).isIsolated)
        let activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { _ in preconditionFailure("Offscreen process became active") }
        defer { NotificationCenter.default.removeObserver(activation) }
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        for scheme in [ColorScheme.light, .dark] { try await check(scheme) }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("User message collapse passed, isActive=false, Keychain.systemOperationCount=0")
    }

    private static func check(_ scheme: ColorScheme) async throws {
        let model = DSAIConversation(.messages)
        let viewport = TranscriptViewport()
        let popover = ChatBubblePopoverController()
        let size = CGSize(width: 560, height: 840)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        func turn(_ items: [ChatItem], stream: String = "") -> some View {
            let reply = ChatItem(id: "reply", kind: .assistant, text: stream, isStreaming: true)
            let group = ChatResponseGroup(id: "turn", items: items, isRunning: !stream.isEmpty,
                                          streamingReply: stream.isEmpty ? [] : [reply])
            return ResponseGroupView(group: group, layout: ChatTranscriptBubbleLayout.resolve([group])[0],
                                     model: model, bubblePopover: popover, brandColor: model.brandColor,
                                     canDelete: false, formStates: [])
                .equatable()
                .environment(\.transcriptViewport, viewport)
                .padding(.horizontal, AgentLayout.contentHorizontalPadding)
                .padding(.top, 20)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(DSColor.Background.grouped)
                .environment(\.colorScheme, scheme)
        }

        let short = ChatItem(id: "short", kind: .user, text: "周五下午两点可以吗？")
        let host = NSHostingView(rootView: turn([short]))
        window.contentView = host
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
        }
        func frame(_ id: String) -> CGRect {
            let key = NSUserInterfaceItemIdentifier("transcript-reply-" + id)
            guard let marker = viewport.marker(for: key, in: host) else { fatalError("Missing marker " + id) }
            return marker.convert(marker.bounds, to: host)
        }
        func element(_ id: String) -> AnyObject? {
            var seen = Set<ObjectIdentifier>()
            func find(_ node: NSObject) -> NSObject? {
                guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
                func read(_ selector: Selector) -> AnyObject? {
                    guard node.responds(to: selector) else { return nil }
                    return node.perform(selector)?.takeUnretainedValue()
                }
                if read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id { return node }
                let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
                for child in children { if let result = find(child) { return result } }
                if let view = node as? NSView {
                    for child in view.subviews { if let result = find(child) { return result } }
                }
                return nil
            }
            return find(host)
        }

        func press(_ id: String, _ title: String) async throws {
            guard let control = element("user-message-disclosure-" + id) else { fatalError("Missing disclosure " + id) }
            precondition(control.accessibilityLabel?() == L10n.text(title))
            precondition(control.accessibilityPerformPress?() == true)
            try await settle()
        }

        try await settle()
        precondition(element("user-message-disclosure-" + short.id) == nil)
        let reference = NSHostingView(rootView: ChatMarkdownView(text: short.text)
            .environment(\.chatMarkdownInBubble, true).fixedSize())
        precondition(abs(frame(short.id).height - reference.fittingSize.height) <= 1)
        precondition(abs(frame(short.id).maxX + AgentLayout.messageHorizontalInset - (size.width - 20)) <= 1)

        let brief = model.items.first { $0.id == "brief" }!
        let samples = [
            brief,
            ChatItem(id: "english", kind: .user, text: String(repeating: "Review the design together. ", count: 38) + "End"),
            ChatItem(id: "unbroken", kind: .user, text: String(repeating: "W", count: 700)),
            ChatItem(id: "lines", kind: .user, text: (1...14).map { "段落\($0)" }.joined(separator: "\n\n"))
        ]
        for item in samples {
            host.rootView = turn([item])
            try await settle()
            let collapsed = frame(item.id)
            precondition(abs(collapsed.height - UserMessageDisclosure.threshold) <= 1)
            // Both side actions take this payload. Avoid touching the user's general pasteboard.
            precondition(item.copyableText == item.text)
            model.addQuote(item.copyableText, sourceMessageID: item.id, kind: .reply)
            precondition(model.quotes.first?.text == item.text)
            if item.id == brief.id {
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let background = bitmap.colorAt(x: 4, y: 4)!.usingColorSpace(.sRGB)!
                precondition((background.brightnessComponent < 0.5) == (scheme == .dark))
                if let directory = ProcessInfo.processInfo.environment["ASKY_DERIVED_DATA"] {
                    let file = URL(filePath: directory).appending(path: "collapse-\(scheme).png")
                    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
                }
            }
            try await press(item.id, "展开全部")
            let expanded = frame(item.id)
            precondition(expanded.height > collapsed.height && abs(expanded.minY - collapsed.minY) <= 1, "expanded=\(expanded), IDs=\(viewport.userMessageExpansion.expandedIDs)")
            if item.id == brief.id {
                for chunk in ["收到", "收到，我会整理邮件"] {
                    host.rootView = turn([item, samples[1]], stream: chunk)
                    try await settle()
                    precondition(frame(item.id) == expanded && frame(samples[1].id).height == collapsed.height)
                    precondition(viewport.userMessageExpansion.expandedIDs == [item.id])
                }
            }
            try await press(item.id, "收起")
            precondition(frame(item.id) == collapsed)
            print("\(scheme) \(item.id) \(collapsed.height) -> \(expanded.height) -> \(frame(item.id).height)")
        }
        let assistant = ChatItem(id: "assistant", kind: .assistant, text: brief.text)
        host.rootView = turn([assistant])
        try await settle()
        precondition(element("user-message-disclosure-" + assistant.id) == nil)
        precondition(frame(assistant.id).height > UserMessageDisclosure.threshold)
    }
}
