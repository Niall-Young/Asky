import AppKit
import LocalStore
import SwiftUI

private extension NSView {
    static var disclosureRects: [(CGRect, NSCursor)] = []
    @objc dynamic func recordDisclosureRect(_ rect: NSRect, cursor: NSCursor) {
        if self is ChatSelectableTextView {
            NSView.disclosureRects.append((convert(rect, to: nil), cursor))
        }
        recordDisclosureRect(rect, cursor: cursor)
    }
}

private extension NSCursor {
    @MainActor static var disclosureWrites: [NSCursor] = []
    @objc dynamic static func initialDisclosureCursor() -> NSCursor { .crosshair }
    @MainActor @objc dynamic func recordDisclosureCursor() { Self.disclosureWrites.append(self) }
}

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

    private static func texts(_ view: NSView) -> [ChatSelectableTextView] {
        if let text = view as? ChatSelectableTextView { return [text] }
        return view.subviews.flatMap { texts($0) }
    }

    // Intercept native writes in this process only. Never set the desktop cursor or post input.
    private static func checkCursor(in host: NSView, pill: CGRect, expanded: Bool) {
        let window = host.window!
        let setter = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.set))!
        let recorder = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.recordDisclosureCursor))!
        let getter = class_getClassMethod(NSCursor.self, #selector(getter: NSCursor.current))!
        let initial = class_getClassMethod(NSCursor.self, #selector(NSCursor.initialDisclosureCursor))!
        let add = class_getInstanceMethod(NSView.self, #selector(NSView.addCursorRect(_:cursor:)))!
        let capture = class_getInstanceMethod(NSView.self, #selector(NSView.recordDisclosureRect(_:cursor:)))!
        method_exchangeImplementations(add, capture)
        method_exchangeImplementations(setter, recorder)
        method_exchangeImplementations(getter, initial)
        defer {
            method_exchangeImplementations(add, capture)
            NSView.disclosureRects.removeAll()
            method_exchangeImplementations(getter, initial)
            method_exchangeImplementations(setter, recorder)
            NSCursor.disclosureWrites.removeAll()
        }
        let paragraphs = texts(host)
        func check(_ x: CGFloat, _ y: CGFloat, covered: Bool) {
            let point = host.convert(CGPoint(x: x, y: y), to: nil)
            guard let text = paragraphs.first(where: { $0.convert($0.bounds, to: nil).contains(point) })
            else { fatalError("Test point must overlap selectable text") }
            let hit = host.hitTest(point)
            let cursor = ActionArrowCursor.CursorView.cursor(at: point, in: window)
            let expected: NSCursor = covered ? .arrow : .iBeam
            let registered = NSView.disclosureRects.filter { $0.0.contains(point) }
            precondition(!registered.isEmpty && registered.allSatisfy { $0.1 == expected },
                         "Unexpected cursor rect at \(point), covered=\(covered)")
            precondition(cursor == (covered ? .arrow : nil))
            precondition(covered ? hit === host : hit === text, "Unexpected hit at \(point): \(String(describing: hit))")
            let event = NSEvent.enterExitEvent(with: .cursorUpdate, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                trackingNumber: 0, userData: nil)!
            NSCursor.disclosureWrites.removeAll()
            text.cursorUpdate(with: event)
            precondition(!NSCursor.disclosureWrites.isEmpty && NSCursor.disclosureWrites.allSatisfy { $0 == expected },
                         "Unexpected native text cursor over disclosure")
            let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0)!
            text.mouseMoved(with: move)
            ActionArrowCursor.CursorView.refreshCursor(at: point, in: window)
            precondition(NSCursor.disclosureWrites.allSatisfy { $0 == expected })
        }
        for _ in 0..<3 {
            NSView.disclosureRects.removeAll()
            window.resetCursorRects()
            for text in paragraphs { text.resetCursorRects() }
            for x in [pill.minX + 2, pill.midX, pill.maxX - 2] {
                check(x, pill.midY, covered: !expanded)
            }
            check(pill.midX, pill.minY + 2, covered: !expanded)
            check(pill.midX, pill.maxY - 2, covered: !expanded)
            check(pill.midX, pill.minY - 10, covered: false)
            check(pill.minX - 2, pill.midY, covered: false)
            check(pill.maxX + 2, pill.midY, covered: false)
        }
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

        func expand(_ id: String) async throws {
            guard let control = element("user-message-disclosure-" + id) else { fatalError("Missing disclosure " + id) }
            precondition(control.accessibilityLabel?() == L10n.text("展开全部"))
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
            var buttonRect: CGRect?
            if item.id == brief.id {
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let background = bitmap.colorAt(x: 4, y: 4)!.usingColorSpace(.sRGB)!
                precondition((background.brightnessComponent < 0.5) == (scheme == .dark))
                if let directory = ProcessInfo.processInfo.environment["ASKY_DERIVED_DATA"] {
                    let file = URL(filePath: directory).appending(path: "collapse-\(scheme).png")
                    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
                }
                guard let screen = element("user-message-disclosure-" + item.id)?.accessibilityFrame?()
                else { fatalError("Missing expansion capsule") }
                let pill = host.convert(window.convertFromScreen(screen), from: nil)
                buttonRect = pill
                checkCursor(in: host, pill: pill, expanded: false)
                precondition(abs(pill.midX - collapsed.midX) <= 1 && abs(pill.maxY - collapsed.maxY) <= 1)
                precondition((26...28).contains(pill.height) && pill.width > 2 * pill.height)
                let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
                func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                    bitmap.colorAt(x: Int((pill.minX + x) * scale), y: Int((pill.minY + y) * scale))!
                        .brightnessComponent
                }
                let surface = brightness(6, pill.height / 2)
                // Read the cached RGB channels directly, before display-profile conversion.
                let expected: CGFloat = scheme == .light ? 1 : 0x56 / 255
                precondition(abs(surface - expected) < 0.025, "Unexpected capsule fill in \(scheme)")
                // A small-radius rectangle would fill these corners. A capsule leaves them clear.
                for x in [CGFloat(3), pill.width - 3] {
                    precondition(brightness(x, 3) < surface - 0.04)
                    precondition(brightness(x, pill.height - 3) < surface - 0.04)
                    precondition(abs(brightness(x, pill.height / 2) - surface) < 0.02)
                }
            }
            try await expand(item.id)
            precondition(element("user-message-disclosure-" + item.id) == nil)
            if let buttonRect { checkCursor(in: host, pill: buttonRect, expanded: true) }
            let expanded = frame(item.id)
            precondition(expanded.height > collapsed.height && abs(expanded.minY - collapsed.minY) <= 1)
            let bottom = texts(host).map { $0.convert($0.bounds, to: host).maxY }.max()!
            precondition(abs(expanded.maxY - bottom) <= 1, "Expanded bubble must end at the last text view")
            if item.id == brief.id {
                for chunk in ["收到", "收到，我会整理邮件"] {
                    host.rootView = turn([item, samples[1]], stream: chunk)
                    try await settle()
                    precondition(frame(item.id) == expanded && frame(samples[1].id).height == collapsed.height)
                    precondition(viewport.userMessageExpansion.expandedIDs == [item.id])
                    precondition(element("user-message-disclosure-" + item.id) == nil)
                    precondition(element("user-message-disclosure-" + samples[1].id) != nil)
                }
            }
            print("\(scheme) \(item.id) \(collapsed.height) -> \(expanded.height)")
        }
        let assistant = ChatItem(id: "assistant", kind: .assistant, text: brief.text)
        host.rootView = turn([assistant])
        try await settle()
        precondition(element("user-message-disclosure-" + assistant.id) == nil)
        precondition(frame(assistant.id).height > UserMessageDisclosure.threshold)
    }
}
