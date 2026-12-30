import AppKit
import LocalStore
import ScreenshotCore

/// Opt in with run-launcher-window-regression.py --window-shadow.
/// Exercise real WindowServer shadows without ordering anything over a user's windows.
@main @MainActor
private enum ScreenshotWindowShadowRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try require(NSApp.activationPolicy() == .prohibited && Keychain().isIsolated, "isolation required")
                try require(CGPreflightScreenCaptureAccess(), "screen recording not preauthorized")
                NSApp.appearance = NSAppearance(named: .aqua)
                try await measure()
                try require(!NSApp.isActive && NSApp.keyWindow == nil && Keychain.systemOperationCount == 0, "isolation")
                print("PASS real window shadows, system Keychain operations=0")
                exit(0)
            } catch {
                print("FAIL \(error)")
                exit(1)
            }
        }
        NSApp.run()
    }

    static func require(_ condition: Bool, _ message: String, line: Int = #line) throws {
        guard condition else {
            throw NSError(domain: "ShadowRegression", code: line, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func measure() async throws {
        guard let screen = NSScreen.screens.first(where: { $0.backingScaleFactor == 2 }),
              let display = ScreenshotCaptureEngine.displayID(for: screen) else {
            throw ScreenshotCaptureError.noDisplaysAvailable
        }
        let area = CGRect(x: floor(screen.frame.midX - 480), y: floor(screen.frame.midY - 170),
                          width: 960, height: 340)
        let primaryY = NSScreen.screens[0].frame.maxY
        let occluders = ScreenshotCaptureEngine.currentWindowCandidates(primaryMaxY: primaryY,
            excludingPIDs: [], excludingWindowIDs: [], includeFloatingOverlays: true).filter { $0.frame.intersects(area) }
        let covers = occluders.filter {
            $0.layer == 0 && $0.alpha == 1 && $0.frame.contains(area.insetBy(dx: -60, dy: -60))
        }
        try require(covers.count >= 2, "need two covering windows, never expose the fixture")
        let board = NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        board.backgroundColor = NSColor(srgbRed: 250/255, green: 250/255, blue: 250/255, alpha: 1)
        board.hasShadow = false
        let size = CGSize(width: 300, height: 172)
        let left = CGRect(origin: CGPoint(x: area.minX + 90, y: area.minY + 84), size: size)
        let agent = AgentWindow(contentRect: left, styleMask: [.borderless, .miniaturizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        agent.backgroundColor = .clear
        agent.isOpaque = false
        agent.hasShadow = true
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let surface = WindowSurface.frostedContentView(host, cornerRadius: AgentLayout.radius, circular: true)
        agent.contentView = surface
        WindowSurface.updateCorners(of: surface, radius: AgentLayout.radius, circular: true)
        host.layer?.borderWidth = 1
        host.layer?.borderColor = NSColor.black.withAlphaComponent(0.14).cgColor
        let standard = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                                backing: .buffered, defer: false)
        standard.setFrame(left.offsetBy(dx: 480, dy: 0), display: false)
        standard.hasShadow = true
        standard.title = "Asky"
        for window in [agent, standard] {
            let label = NSTextField(labelWithString: window === agent ? "Asky AI" : "Asky")
            label.font = .systemFont(ofSize: 17, weight: .medium)
            label.sizeToFit()
            label.setFrameOrigin(CGPoint(x: (size.width - label.frame.width) / 2, y: 76))
            window.contentView?.addSubview(label)
        }
        // An occluded stripe distinguishes the real behind-window material from
        // a flat wash. Keep it inside the body, clear of every shadow sample.
        let stripe = NSView(frame: CGRect(x: 150, y: 115, width: 75, height: 100))
        stripe.wantsLayer = true
        stripe.layer?.backgroundColor = NSColor.black.cgColor
        board.contentView?.addSubview(stripe)
        let panel = ScreenshotOverlayPanel(contentRect: area)
        panel.collectionBehavior = [.ignoresCycle]
        let windows: [NSWindow] = [panel, agent, standard, board]
        defer { for window in windows { window.orderOut(nil); window.close() } }
        for window in windows {
            window.isReleasedWhenClosed = false
            window.level = .normal
            window.animationBehavior = .none
            window.ignoresMouseEvents = true
            window.order(.below, relativeTo: 0)
            window.displayIfNeeded()
        }
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(85))
        let ids = Set(windows.map { CGWindowID($0.windowNumber) })
        // Exclude covering windows only. Removing the desktop itself changes
        // the group origin and can flatten the behind-window material.
        let excluded = Set(occluders.map(\.windowID)).union([CGWindowID(panel.windowNumber)])
        let frames = try await ScreenshotCaptureEngine.captureAllDisplays(includeCursor: false, excludingWindowIDs: excluded)
        guard let displayFrame = frames.first(where: { $0.displayID == display }) else {
            throw ScreenshotCaptureError.noDisplaysAvailable
        }
        try require(displayFrame.scaleFactor == 2 && displayFrame.image.width == Int(screen.frame.width * 2)
            && displayFrame.image.height == Int(screen.frame.height * 2), "non-native display scale")
        guard let scene = ScreenshotImageEncoder.crop(displayFrame.image, selectionInScreen: area,
                                                       screenFrame: displayFrame.screenFrame) else {
            throw ScreenshotCaptureError.captureFailed
        }
        try require(!displayFrame.windows.contains { $0.frame.intersects(area) && !ids.contains($0.windowID) },
                    "intervening window")
        let frame = CapturedDisplayFrame(displayID: display, screenFrame: area, scaleFactor: 2,
            image: scene, windows: displayFrame.windows.filter { ids.contains($0.windowID) && $0.windowID != panel.windowNumber })
        try require(frame.windows.count == 3, "missing window metadata")
        try require(panel.backingScaleFactor == 2 && !NSApp.isActive && NSApp.keyWindow == nil, "panel scale or focus")
        let canvas = ScreenshotOverlayCanvasView(frame: CGRect(origin: .zero, size: area.size),
            displayFrame: frame, mode: .standard, colorFormat: .hex)
        canvas.isHidden = true
        panel.installDesktop(frame, canvas: canvas)
        func capture() async throws -> CGImage {
            panel.displayIfNeeded()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(36))
            return try await ScreenshotCaptureEngine.captureWindow(windowID: CGWindowID(panel.windowNumber),
                                                                    includeShadow: false, includeCursor: false)
        }
        let c = try await capture()
        canvas.isHidden = false
        canvas.updatePointerFromGlobal(CGPoint(x: area.midX, y: area.midY))
        try require(canvas.hoveredWindow?.windowID == CGWindowID(board.windowNumber), "wrong background hover")
        canvas.setPreviewStateForTesting(pointer: nil, selection: nil, hoveredWindow: canvas.hoveredWindow)
        let behind = try await capture()
        if let frost = surface as? FrostedSurfaceContainerView, !frost.effectView.isHidden {
            let wash = [scene, c, behind].map { image in
                [250, 300, 360].map { x in Int(ScreenshotImageEncoder.samplePixel(in: image, x: x, y: 300)!.red) }
            }
            print("display, panel and background hover across frosted edge", wash)
            try require(wash[0][0] - wash[0][1] > 3 && wash[0][1] - wash[0][2] > 3, "flat backdrop")
            for row in wash.dropFirst() {
                try require(zip(row, wash[0]).allSatisfy { abs($0 - $1) <= 1 }, "backdrop changed in preview")
            }
        }
        for target in [agent, standard] {
            let name = target === agent ? "agent" : "standard"
            let rect = target.frame.offsetBy(dx: -area.minX, dy: -area.minY)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            canvas.clearSelection()
            canvas.updatePointerFromGlobal(CGPoint(x: target.frame.midX, y: target.frame.midY))
            try require(canvas.hoveredWindow?.windowID == CGWindowID(target.windowNumber), "wrong hover")
            canvas.setPreviewStateForTesting(pointer: nil, selection: nil, hoveredWindow: canvas.hoveredWindow)
            let hover = try await capture()
            var selected: ScreenshotWindowCandidate?
            canvas.onSelectionChanged = { _, _, window, _ in selected = window }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
            try require(selected?.windowID == CGWindowID(target.windowNumber), "wrong snap")
            let snap = try await capture()
            let id = CGWindowID(target.windowNumber)
            let clean = try await ScreenshotCaptureEngine.captureWindow(windowID: id, includeShadow: false, includeCursor: false)
            let shadow = try await ScreenshotCaptureEngine.captureWindow(windowID: id, includeShadow: true, includeCursor: false)
            let region = CGRect(x: rect.minX * 2, y: (area.height - rect.maxY) * 2, width: rect.width * 2, height: rect.height * 2)
            guard let crop = scene.cropping(to: region) else { throw ScreenshotCaptureError.captureFailed }
            let reference = try checkExport(crop: crop, clean: clean, framed: shadow)
            print(name, "native shadow alpha", reference)
            for (stage, image) in [("display", scene), ("panel", c), ("behind", behind), ("hover", hover), ("snap", snap)] {
                let dimmed = stage == "hover" || stage == "snap"
                try checkProfile(image, region: region, reference: reference, dimmed: dimmed, label: name + " " + stage)
            }
        }
    }

    static let distances = [1, 2, 4, 8, 16, 32, 56, 96] // 0.5, 1, 2, 4, 8, 16, 28, 48 pt

    static func checkExport(crop: CGImage, clean: CGImage, framed: CGImage) throws -> [Int] {
        let plain = ScreenshotImageEncoder.compositingDisplayWindowBackdrop(
            displayCrop: crop, windowMask: clean, shadowedWindow: nil)
        let output = ScreenshotImageEncoder.compositingDisplayWindowBackdrop(
            displayCrop: crop, windowMask: clean, shadowedWindow: framed)
        try require(clean.width == crop.width && clean.height == crop.height &&
            plain.width == clean.width && plain.height == clean.height &&
            output.width == framed.width && output.height == framed.height &&
            output.width > clean.width && output.height > clean.height, "shadow padding")
        func bitmap(_ image: CGImage) -> CGContext {
            let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context
        }
        let unframed = bitmap(plain), shadowed = bitmap(output)
        func alpha(_ ctx: CGContext, _ x: Int, _ y: Int) -> Int {
            guard x >= 0 && x < ctx.width else { return 0 }
            return Int(ctx.data!.assumingMemoryBound(to: UInt8.self)[y * ctx.bytesPerRow + x * 4 + 3])
        }
        try require(alpha(unframed, 0, 0) < 5 && alpha(unframed, 0, plain.height / 2) > 128, "clean silhouette")
        let row = output.height / 2
        guard let edge = (0..<output.width).first(where: { alpha(shadowed, $0, row) > 128 }), edge > 16 else {
            throw ScreenshotCaptureError.captureFailed
        }
        let values = distances.map { alpha(shadowed, edge - $0, row) }
        try require(values[0] > 20 && values[2] > 8 && values[4] > 3 && values[5] > 0, "missing native shadow")
        return values
    }

    static func checkProfile(_ image: CGImage, region: CGRect, reference: [Int], dimmed: Bool, label: String) throws {
        func light(_ x: Int, _ y: Int) -> Int {
            let p = ScreenshotImageEncoder.samplePixel(in: image, x: x, y: y)!
            return (Int(p.red) + Int(p.green) + Int(p.blue)) / 3
        }
        let x = Int(region.minX), y = Int(region.midY) - 50 // clear of corner grips and side handle
        let far = light(x - 150, y)
        let values = distances.map { far - light(x - $0, y) }
        print(label, "L(far)", far, "delta", values)
        try require(abs(far - (dimmed ? 160 : 250)) <= 2, label + " background")
        // At 2x the white stroke covers pixels 1–2 and the dark keyline covers pixel 3.
        if dimmed {
            try require(light(x - 1, y) >= 250 && light(x - 2, y) >= 250 && light(x - 3, y) < 80,
                        label + " missing selection edge")
        }
        for (observed, alpha) in zip(values, reference).dropFirst(dimmed ? 2 : 0) {
            try require(abs(observed - (alpha * far + 127) / 255) <= 3, label + " shadow mismatch")
        }
        try require(values[2] > values[3] && values[3] > values[4] && values[4] > values[5] && values[5] > 0,
                    label + " missing falloff")
        if dimmed {
            for dx in [x + 1, Int(region.maxX) - 2] {
                for dy in [Int(region.minY) + 1, Int(region.maxY) - 2] {
                    try require(light(dx, dy) <= far + 2, label + " bright corner")
                }
            }
        }
    }
}
