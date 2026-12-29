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
        let small = NSRect(x: -1280, y: 20, width: 1280, height: 720)
        let constrained = ChatShareLayout.frame(contentHeight: 3000, visible: small)
        precondition(constrained.height == 640 && small.contains(constrained))
        let large = NSRect(x: 0, y: 0, width: 1920, height: 1200)
        precondition(ChatShareLayout.frame(contentHeight: 3000, visible: large).height == 860)
        let odd = ChatShareLayout.frame(contentHeight: 447, visible: large)
        let even = ChatShareLayout.frame(contentHeight: 84, visible: large, centeredOn: odd)
        precondition(ChatShareLayout.frame(contentHeight: 447, visible: large, centeredOn: even) == odd)
        let visible = NSScreen.main!.visibleFrame
        let limit = min(860, floor(visible.height - 80))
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
            precondition(visible.contains(frame) && frame.width == WindowMetrics.agentWidth)
            precondition(abs(frame.height - min(limit, total + ChatShareLayout.chromeHeight)) <= 1)
            if name == "short" { precondition(frame.height < 400 && travel <= 1) }
            if name == "medium" { precondition(frame.height >= min(limit, 620) && (travel <= 1 || frame.height == limit)) }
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

        let controller = ChatShareWindowController.shared
        SurfaceCompatibility.state.liquidGlassEnabled = false
        controller.show(text: samples[0].1, fullTurnText: samples[2].1, colorScheme: .light)
        let window = controller.window!
        let root = window.contentView!
        precondition((root as? LegacySurfaceContainerView)?.effectView.blendingMode == .behindWindow)
        try await settle(root)
        let original = window.frame
        precondition(original.height == limit)
        try await press("share-scope-singleBubble", root)
        precondition(window.frame.height < 400 && abs(window.frame.midY - original.midY) <= 0.5)
        try await press("share-scope-fullTurn", root)
        precondition(window.frame.height == limit && abs(window.frame.midY - original.midY) <= 0.5)
        try capture(root, folder, "full-turn-legacy")
        controller.dismiss()
        SurfaceCompatibility.state.liquidGlassEnabled = true
        controller.show(usage: UsageSnapshot(records: [], period: .week, page: 0), colorScheme: .light)
        let report = controller.window!.contentView!
        try await settle(report)
        precondition(visible.contains(controller.window!.frame))
        try capture(report, folder, "usage")
        controller.dismiss()
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("PASS share preview, system credential operations = 0")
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
