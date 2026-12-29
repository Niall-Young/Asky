import AppKit
import SwiftUI
import Theme

/// Both hosts must route the entire button rectangle, including its padding.
@MainActor
enum ToastActionRegression {
    /// Use a literal reference independent of the layout tokens. Every host must match exactly.
    static func checkSingleLine(_ size: CGSize, context: String) {
        print("\(context) single line=\(size)")
        precondition(size.height == 40, "\(context) expected 40 pt, got \(size)")
    }

    static func checkInWindowFeedback(scheme: ColorScheme, context: String) {
        let copy = ClipboardStatusToast(message: L10n.text("复制成功"), kind: .success)
        let host = NSHostingView(rootView: copy.environment(\.colorScheme, scheme))
        checkSingleLine(host.fittingSize, context: "\(context) copy")
        for text in [L10n.format("缩放: %d%%", 125), L10n.format("不透明度: %d%%", 80)] {
            let badge = PinStatusLabel(text: text).environment(\.colorScheme, scheme)
            let size = SurfacePanel.fittingSize(of: badge, maxWidth: 460)
            checkSingleLine(size, context: "\(context) \(text)")
            precondition(ScreenshotPinHUDLayout.shouldUseExternalStatus(pinSize: CGSize(width: 170, height: 84), badgeSize: size))
            precondition(!ScreenshotPinHUDLayout.shouldUseExternalStatus(pinSize: CGSize(width: 360, height: 240), badgeSize: size))
        }
    }

    /// Capture the actual offscreen host, including its material, at two pixels per point.
    static func bitmap(_ root: NSView) -> NSBitmapImageRep {
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        func redraw(_ layer: CALayer) {
            if layer.contentsScale != 2 {
                layer.contentsScale = 2
                layer.setNeedsDisplay()
                layer.displayIfNeeded()
            }
            layer.sublayers?.forEach(redraw)
        }
        if let layer = root.layer { redraw(layer) }
        CATransaction.flush()
        let size = root.bounds.size
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = size
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            root.cacheDisplay(in: root.bounds, to: image)
        }
        return image
    }

    static func capture(_ root: NSView, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["ASKY_TOAST_IMAGES"] else { return }
        let image = bitmap(root)
        try image.representation(using: .png, properties: [:])!.write(
            to: URL(filePath: path).appending(path: "\(name)@2x.png"))
    }

    /// Sample just the button, without the window glass underneath its translucent fill.
    static func checkFill(_ scheme: ColorScheme) async throws {
        let pointer = ToastActionPointer()
        func button(_ kind: StatusToastKind) -> some View {
            ToastActionButton(title: L10n.text("查看详情"), kind: kind, inPanel: true, action: {}, pointer: pointer)
                .frame(width: 76, height: 28).environment(\.colorScheme, scheme)
        }
        let host = NSHostingView(rootView: button(.neutral))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 76, height: 28),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        defer { window.close() }
        for kind in [StatusToastKind.neutral, .loading, .error, .warning, .success] {
            host.rootView = button(kind)
            for hover in [false, true] {
                pointer.inside = hover
                try await Task.sleep(for: .milliseconds(180))
                let image = bitmap(host)
                let sample = image.colorAt(x: 12, y: 28)!.usingColorSpace(.sRGB)!
                let white: CGFloat = scheme == .light ? (hover ? 0.88 : 0.66) : (hover ? 0.115 : 0.065)
                let wash: CGFloat = scheme == .light ? (hover ? 0.095 : 0.055) : (hover ? 0.16 : 0.10)
                let tint = kind == .neutral || kind == .loading ? 0 : wash
                let accent = kind.accent.nsColor(for: scheme)
                let metrics = "Capsule fill \(scheme) \(kind) hover=\(hover) sample=\(sample)"
                // Check premultiplied channels so even nearly transparent glass tolerates 8-bit rounding.
                let base = white * (1 - tint)
                let backing: CGFloat = scheme == .dark && !WindowSurface.usesNativeGlass ? 0.30 * (1 - white) * (1 - tint) : 0
                let background = ThemeColor.kBackground.nsColor(for: scheme, opaque: true)
                precondition(abs(sample.alphaComponent - (backing + base + tint)) < 0.01, metrics)
                for channel in [\NSColor.redComponent, \.greenComponent, \.blueComponent] {
                    let expected = backing * background[keyPath: channel] + base + tint * accent[keyPath: channel]
                    precondition(abs(sample[keyPath: channel] * sample.alphaComponent - expected) < 0.015, metrics)
                }
                precondition(image.colorAt(x: 1, y: 1)!.alphaComponent < 0.01, metrics)
                print(metrics)
            }
        }
        let pressed = ToastActionGlass(kind: .neutral, hovered: true, pressed: true, inPanel: false)
            .frame(width: 76, height: 28).environment(\.colorScheme, scheme)
        let pressedHost = NSHostingView(rootView: pressed)
        window.contentView = pressedHost
        let alpha = bitmap(pressedHost).colorAt(x: 12, y: 28)!.alphaComponent
        precondition(abs(alpha - (scheme == .light ? 0.52 : 0.045)) < 0.01, "Pressed glass \(scheme) \(alpha)")
    }

    @discardableResult
    static func check(_ root: NSView, title: String, context: String, desktop: Bool, multiline: Bool = false) -> CGRect {
        root.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(root)
        func frame(_ id: String) -> CGRect {
            guard let probe = views.first(where: { $0.accessibilityIdentifier() == id })
            else { fatalError("Missing \(id) in \(context)") }
            return probe.convert(probe.bounds, to: nil)
        }
        let outer = desktop ? root.convert(root.bounds, to: nil) : frame("settings-status-toast-surface")
        let button = frame("settings-toast-action-frame")
        let label = frame("settings-toast-action-text")
        let body = frame("settings-toast-message-text")
        let right = outer.maxX - button.maxX
        let top = outer.maxY - button.maxY
        let bottom = button.minY - outer.minY
        let dx = (outer.maxX - outer.height / 2) - (button.maxX - button.height / 2)
        let dy = outer.midY - button.midY
        let metrics = "\(context) outer=\(outer) button=\(button) top/bottom/right=\(top)/\(bottom)/\(right) centers=(\(dx), \(dy))"
        print(metrics)
        precondition(abs(right - bottom) <= 0.5 && abs(bottom - top) <= 0.5 && abs(dx) <= 0.5 && abs(dy) <= 0.5, metrics)
        precondition([top, bottom, right].allSatisfy { abs($0 - 6) <= 0.5 } && button.width >= button.height, metrics)
        if multiline {
            precondition(outer.height > 40 && button.height > 28, metrics)
        } else {
            checkSingleLine(outer.size, context: context)
            precondition(button.height == 28, metrics)
        }
        let reference = NSHostingView(rootView: Text(title).font(.system(size: 13, weight: .medium)).fixedSize()).fittingSize
        precondition(abs(label.width - reference.width) <= 1 && abs(label.height - reference.height) <= 1
                     && abs(label.midX - button.midX) <= 0.5 && abs(label.midY - button.midY) <= 0.5
                     && abs(button.width - label.width - 24) <= 1, "\(metrics) label=\(label) expected=\(reference)")
        precondition(abs(body.midY - button.midY) <= 0.5 && button.minX - body.maxX >= 9.5, "\(metrics) body=\(body)")
        let host: NSView
        if desktop {
            host = views.first { $0 is ToastActionHostingView<ClipboardStatusToast> }!
        } else {
            host = views.first { $0 is ToastActionHostingView<SettingsToastOverlay> }!
        }
        func checkHit(_ x: CGFloat, _ y: CGFloat, _ expected: Bool) {
            let point = CGPoint(x: x, y: y)
            let hit = host.hitTest(host.superview!.convert(point, from: nil))
            precondition((hit != nil) == expected, "\(metrics) hit=\(point)")
            let hand = ActionArrowCursor.CursorView.cursor(at: point, in: root.window!) == .pointingHand
            precondition(hand == expected, "\(metrics) cursor=\(point)")
            if desktop {
                let hud = WindowRoomHUD.shared
                hud.updateActionPointer(at: point)
                precondition(hud.toastWindow.ignoresMouseEvents != expected)
            }
        }
        for x in [button.minX + 1, button.midX, button.maxX - 1] {
            for y in [button.minY + 1, button.midY, button.maxY - 1] { checkHit(x, y, true) }
        }
        checkHit(button.minX - 2, button.midY, false)
        checkHit(button.maxX + 2, button.midY, false)
        checkHit(button.midX, button.minY - 2, false)
        checkHit(button.midX, button.maxY + 2, false)
        checkHit(body.midX, body.midY, false)
        return button
    }
}
