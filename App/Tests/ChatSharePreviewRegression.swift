import AppKit
import LocalStore
import SwiftUI
import Theme

/// Exercise the share window without ordering it, opening a save panel or changing the general pasteboard.
@main @MainActor
enum ChatSharePreviewRegression {
    static let samples = [
        ("short", "周六早上去西湖吧。\n\n沿湖走一圈，再去喝杯茶。"),
        ("medium", """
        可以分四段走，沿途都有适合停下来休息的地方。

        **1. 北山街到断桥**

        从少年宫一侧出发，沿湖向西走。早上人少，湖边能看到远处的山，适合慢慢拍照。

        到断桥后先别急着上桥，岸边的视野更开阔。

        **2. 白堤到孤山**

        沿着白堤一直往西，两侧都有树荫。经过锦带桥后，右手边就是平湖秋月，适合坐下来看看湖面。

        喜欢看展的话，可以在孤山多留半小时。

        **3. 西泠桥到曲院风荷**

        从西泠桥出来顺着湖边走，路上会经过几处小公园，走累了可以找间茶室歇脚。

        **4. 岳湖到岳庙**

        沿北面的栈道绕过荷塘，在桥上可以看到对岸的亭子。临近傍晚，光线会柔和很多。

        如果还有时间，也可以再去附近的植物园走走。

        全程大约两小时，回程在岳庙附近坐公交就很方便。
        """),
        ("long", (1...80).map { "第 \($0) 行　湖边的步道很安静，沿路能看见远处的山。" }.joined(separator: "\n\n"))
    ]

    static func main() async throws {
        precondition(NSApplication.shared.setActivationPolicy(.prohibited) && Keychain().isIsolated)
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let folder = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SHARE_PREVIEW"] ?? "build/share-preview")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let destination = FileManager.default.temporaryDirectory.appending(path: "saved.png")
        let small = NSRect(x: -1280, y: 20, width: 1280, height: 640)
        let constrained = ChatShareLayout.reply().frame(contentHeight: 3000, visible: small)
        precondition(constrained.height == 624 && small.contains(constrained))
        let large = NSRect(x: 0, y: 0, width: 1920, height: 1200)
        precondition(ChatShareLayout.reply().frame(contentHeight: 3000, visible: large).height == 680)
        precondition(ChatShareLayout.usage.frame(visible: large).height == 860)
        let main = NSRect(x: 0, y: 109, width: 1470, height: 814)
        let agent = NSRect(x: 455, y: 209, width: 560, height: 680)
        for origin in [agent.origin, NSPoint(x: main.minX, y: main.maxY - 690),
                       NSPoint(x: main.maxX - agent.width, y: main.minY)] {
            let source = NSRect(origin: origin, size: agent.size)
            let reply = ChatShareLayout.reply(maxHeight: source.height)
            precondition(reply.frame(contentHeight: 470, visible: main, centeredOn: source) == source)
            precondition(reply.frame(visible: main, centeredOn: source) == source)
            let short = reply.frame(contentHeight: 84, visible: main, centeredOn: source)
            precondition(short.height == 294 && short.midX == source.midX && short.midY == source.midY)
        }
        precondition(ChatShareLayout.reply(maxHeight: 900).frame(visible: main).height == 798)
        let oddScreen = NSRect(x: -1365, y: 31, width: 1365, height: 961)
        checkPlacement(ChatShareLayout.reply().frame(visible: oddScreen), source: oddScreen, visible: oddScreen)
        for x in [small.minX, small.maxX - 100] {
            for y in [small.minY, small.maxY - 100] {
                let corner = NSRect(x: x, y: y, width: 100, height: 100)
                checkPlacement(ChatShareLayout.reply().frame(visible: small, centeredOn: corner), source: corner, visible: small)
            }
        }
        let odd = ChatShareLayout.reply().frame(contentHeight: 447, visible: large)
        let even = ChatShareLayout.reply().frame(contentHeight: 84, visible: large, centeredOn: odd)
        precondition(ChatShareLayout.reply().frame(contentHeight: 447, visible: large, centeredOn: even) == odd)
        let visible = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!).visibleFrame
        let limit = min(680, visible.height - 16)
        print("visible=\(visible) limit=\(limit) small=\(constrained)")
        for (name, text) in samples {
            let controller = ChatShareWindowController(imageActions: .init(copy: { data in
                pasteboard.clearContents()
                return pasteboard.setData(data, forType: .png)
            }, save: { data, _ in
                try data.write(to: destination, options: .atomic)
                return destination
            }))
            controller.show(text: text, colorScheme: .light)
            defer { controller.dismiss() }
            let window = controller.window!
            let first = window.frame
            let root = window.contentView!
            try await settle(root)
            let frame = window.frame
            let scroll = views(NSScrollView.self, root).first!
            let viewport = scroll.contentView.bounds.height
            let total = scroll.documentView!.bounds.height
            let travel = total - viewport
            print("\(name) first=\(first) settled=\(window.frame) viewport=\(viewport) total=\(total)")
            precondition(!window.isVisible && !NSApp.isActive && first == frame)
            checkPlacement(frame, source: visible, visible: visible)
            precondition(abs(frame.height - min(limit, total + ChatShareLayout.chromeHeight)) <= 1)
            if name == "short" { precondition(frame.height < 400 && travel <= 1) }
            if name == "medium" { precondition(frame.height >= min(limit, 620) && (travel <= 1 || abs(frame.height - limit) <= 1)) }
            if name == "long" { precondition(frame.height == limit && travel > 1000) }
            try capture(root, folder, name)
            if travel > 1 {
                checkBlur(root, top: false, bottom: true)
                for offset in [travel / 2, travel] {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await settle(root)
                    precondition(abs(scroll.contentView.bounds.minY - offset) <= 1)
                    checkBlur(root, top: true, bottom: offset < travel)
                    try capture(root, folder, name + (offset < travel ? "-middle" : "-end"))
                }
            } else {
                checkBlur(root, top: false, bottom: false)
            }
            try await press("share-copy", root)
            try await press("share-save", root)
            let saved = try Data(contentsOf: destination)
            let copy = pasteboard.data(forType: .png)!
            try copy.write(to: folder.appending(path: name + "-copy.png"))
            try saved.write(to: folder.appending(path: name + "-poster.png"))
            precondition(saved == copy, "Copy and save must produce identical PNG bytes")
            comparePixels(saved, copy)
            let image = NSBitmapImageRep(data: saved)!
            precondition(image.pixelsWide == 1200 && CGFloat(image.pixelsHigh) >= 2 * total)
            try FileManager.default.removeItem(at: destination)
            print("\(name) copy == save, PNG \(image.pixelsWide)×\(image.pixelsHigh)")
            let offset = scroll.contentView.bounds.origin
            try await press("share-theme", root)
            precondition(window.frame == frame && scroll.contentView.bounds.origin == offset)
            try capture(root, folder, name + "-dark")
        }

        try await checkSourceWindows()
        let controller = ChatShareWindowController.shared
        SurfaceCompatibility.state.liquidGlassEnabled = false
        controller.show(text: samples[0].1, fullTurnText: samples[2].1, colorScheme: .light)
        let window = controller.window!
        let root = window.contentView!
        precondition((root as? LegacySurfaceContainerView)?.effectView.blendingMode == .behindWindow)
        try await settle(root)
        let original = window.frame
        precondition(abs(original.height - limit) <= 1)
        try await press("share-scope-singleBubble", root)
        precondition(window.frame.height < 400 && abs(window.frame.midY - original.midY) <= 0.5)
        try await press("share-scope-fullTurn", root)
        precondition(abs(window.frame.height - limit) <= 1 && abs(window.frame.midY - original.midY) <= 0.5)
        try capture(root, folder, "full-turn-legacy")
        controller.dismiss()
        SurfaceCompatibility.state.liquidGlassEnabled = true
        controller.show(usage: UsageSnapshot(records: [], period: .week, page: 0), colorScheme: .light)
        let report = controller.window!.contentView!
        try await settle(report)
        precondition(controller.window!.screen!.visibleFrame.contains(controller.window!.frame))
        try capture(report, folder, "usage")
        controller.dismiss()
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("PASS share preview, system credential operations = 0")
    }

    // Simulate a visible presenter without ever ordering it on the desktop.
    private final class SourceWindow: NSWindow {
        var presenting = false
        override var isVisible: Bool { presenting }
    }

    static func checkPlacement(_ frame: NSRect, source: NSRect, visible: NSRect) {
        let expectedWidth = WindowMetrics.agentWidth + (source.midX.rounded() == source.midX ? 0 : 1)
        precondition(frame.width == expectedWidth && visible.contains(frame))
        let x = min(max(source.midX, visible.minX + frame.width / 2), visible.maxX - frame.width / 2)
        let y = min(max(source.midY, visible.minY + frame.height / 2), visible.maxY - frame.height / 2)
        precondition(abs(frame.midX - x) <= 0.5 && abs(frame.midY - y) <= 0.5, "Misaligned \(frame) vs \(source)")
        if x == source.midX && y == source.midY {
            precondition(abs((source.minX - frame.minX) - (frame.maxX - source.maxX)) <= 0.5)
            precondition(abs((source.minY - frame.minY) - (frame.maxY - source.maxY)) <= 0.5)
        }
    }

    static func checkSourceWindows() async throws {
        let size = WindowMetrics.agentInitialSize
        let agent = AgentWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                                styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        agent.center()
        let screen = agent.screen!.visibleFrame
        let preview = ChatShareWindowController()
        // Use the resolved presenter directly so the real AgentWindow can stay offscreen.
        for height in [680, 560, 740, 701] as [CGFloat] where height <= screen.height - 16 {
            if height != 680 {
                agent.setFrame(NSRect(x: screen.minX, y: screen.maxY - height - 10,
                                      width: size.width, height: height), display: false)
            }
            preview.present(subject: .reply(samples[0].1, fullTurn: samples[2].1), colorScheme: .light, from: agent)
            let window = preview.window!
            let first = window.frame
            let root = window.contentView!
            try await settle(root)
            precondition(!agent.isVisible && !window.isVisible && first == window.frame)
            precondition(window.frame == agent.frame, "Expected exact overlap: \(window.frame) vs \(agent.frame)")
            print("agent source=\(agent.frame) first=\(first) settled=\(window.frame)")
            try await press("share-scope-singleBubble", root)
            checkPlacement(window.frame, source: agent.frame, visible: screen)
            if height == 680 { precondition(window.frame.height == 294) }
            print("agent short=\(window.frame)")
            try await press("share-scope-fullTurn", root)
            precondition(window.frame == agent.frame)
            preview.dismiss()
        }
        preview.show(text: samples[2].1, colorScheme: .light, from: agent)
        precondition(preview.window!.frame.height == min(680, preview.window!.screen!.visibleFrame.height - 16))
        preview.dismiss()

        let source = SourceWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                                  styleMask: [.borderless, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        source.center()
        let visible = source.screen!.visibleFrame
        let controller = ChatShareWindowController()
        defer { controller.dismiss(); source.presenting = false }
        source.presenting = true
        let offset = NSRect(x: visible.midX - size.width / 2 + 74, y: visible.midY - size.height / 2 - 10,
                            width: size.width, height: size.height)
        let edge = NSRect(x: visible.minX, y: visible.minY, width: WindowMetrics.launcherWidth, height: 220)
        for (position, rect) in [("default", source.frame), ("offset", offset), ("launcher", edge)] {
            source.setFrame(rect, display: false)
            for (name, text) in samples {
                controller.show(text: text, colorScheme: .light, from: source)
                let window = controller.window!
                let first = window.frame
                checkPlacement(first, source: source.frame, visible: visible)
                try await settle(window.contentView!)
                precondition(first == window.frame && !window.isVisible && !NSApp.isActive)
                checkPlacement(window.frame, source: source.frame, visible: visible)
                let total = views(NSScrollView.self, window.contentView!).first!.documentView!.bounds.height
                let expected = min(680, visible.height - 16, total + ChatShareLayout.chromeHeight)
                precondition(abs(first.height - expected) <= 1)
                print("\(position) \(name) source=\(source.frame) first=\(first) settled=\(window.frame)")
                controller.dismiss()
            }
        }

        for screen in NSScreen.screens where screen.visibleFrame != visible {
            let other = screen.visibleFrame
            source.setFrame(NSRect(x: other.midX - size.width / 2, y: other.midY - size.height / 2,
                                   width: size.width, height: size.height), display: false)
            controller.show(text: samples[2].1, colorScheme: .light, from: source)
            let window = controller.window!
            let first = window.frame
            try await settle(window.contentView!)
            precondition(first == window.frame && first.height == min(680, other.height - 16))
            checkPlacement(first, source: source.frame, visible: other)
            print("secondary screen=\(other) source=\(source.frame) long=\(first)")
            controller.dismiss()
        }

        // A clamped tall preview must not overwrite the short preview's anchor.
        source.setFrame(offset.offsetBy(dx: -40, dy: 65), display: false)
        controller.show(text: samples[0].1, fullTurnText: samples[2].1, colorScheme: .light, from: source)
        let window = controller.window!
        let root = window.contentView!
        try await settle(root)
        checkPlacement(window.frame, source: source.frame, visible: visible)
        try await press("share-scope-singleBubble", root)
        checkPlacement(window.frame, source: source.frame, visible: visible)
        try await press("share-theme", root)
        checkPlacement(window.frame, source: source.frame, visible: visible)
        window.setFrameOrigin(NSPoint(x: offset.minX, y: visible.midY - window.frame.height / 2))
        let moved = window.frame
        try await press("share-scope-fullTurn", root)
        checkPlacement(window.frame, source: moved, visible: visible)
        try await press("share-scope-singleBubble", root)
        precondition(window.frame == moved)
        controller.dismiss()

        source.presenting = false
        let fallback = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!).visibleFrame
        controller.show(text: samples[0].1, colorScheme: .light, from: source)
        checkPlacement(controller.window!.frame, source: fallback, visible: fallback)
        print("PASS source centers, clamping, manual move and hidden source")
    }

    static func comparePixels(_ a: Data, _ b: Data) {
        let first = NSBitmapImageRep(data: a)!
        let second = NSBitmapImageRep(data: b)!
        precondition(first.pixelsWide == second.pixelsWide && first.pixelsHigh == second.pixelsHigh)
        precondition(first.bitsPerPixel == 32 && second.bitsPerPixel == 32)
        for row in 0..<first.pixelsHigh {
            let lhs = first.bitmapData!.advanced(by: row * first.bytesPerRow)
            let rhs = second.bitmapData!.advanced(by: row * second.bytesPerRow)
            precondition(memcmp(lhs, rhs, first.pixelsWide * 4) == 0, "PNG pixels differ on row \(row)")
        }
    }

    static func checkBlur(_ root: NSView, top: Bool, bottom: Bool) {
        let blur = views(ScrollEdgeBlurOverlay.EdgeBlurHostView.self, root).first?.spec ?? ScrollEdgeBlurSpec()
        precondition(blur.isTopActive == top && blur.isBottomActive == bottom, "Unexpected blur \(blur)")
    }

    static func settle(_ view: NSView) async throws {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        view.layoutSubtreeIfNeeded()
    }

    static func views<T: NSView>(_ type: T.Type, _ root: NSView) -> [T] {
        var result: [T] = []
        if let view = root as? T { result.append(view) }
        for child in root.subviews { result += views(type, child) }
        return result
    }

    static func press(_ id: String, _ root: NSView) async throws {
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
        let selector = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        guard let target = find(root), target.responds(to: selector) else { preconditionFailure(id) }
        _ = target.perform(selector)
        try await settle(root)
    }

    static func capture(_ root: NSView, _ folder: URL, _ name: String) throws {
        let size = root.bounds.size
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                      pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = size
        root.cacheDisplay(in: root.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name + "@2x.png"))
    }
}
