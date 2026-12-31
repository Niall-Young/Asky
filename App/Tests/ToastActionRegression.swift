import AppKit
import SwiftUI
import LocalStore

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
        let long = String(repeating: "Vérifiez les langues installées dans Traduire d’Apple. ", count: 3)
        for title in [nil, "Réessayer"] {
            let overlay = ClipboardStatusToast(message: long, kind: .error, actionTitle: title, action: {})
            let size = SurfacePanel.fittingSize(of: overlay.environment(\.colorScheme, scheme), maxWidth: 260)
            let panel = ClipboardStatusToast(message: long, kind: .error, inPanel: true, actionTitle: title, action: {})
            let (fitted, target) = panel.fittedToPanel(maxWidth: 260)
            precondition(fitted.fittedShape == .expanded && target.height >= 108 && size.height == target.height)
        }
        precondition(!SurfaceCompatibility.usesNativeGlassControl(followsLiquidGlassSetting: true,
            reduceTransparency: true, contrast: .standard))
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
        func button() -> some View {
            ToastActionButton(item: .init(title: L10n.text("查看详情")) {}, pointer: pointer)
                .frame(width: 76, height: 28).environment(\.colorScheme, scheme)
        }
        let host = NSHostingView(rootView: button())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 76, height: 28),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var restingAlpha: CGFloat = 0
        for hover in [false, true] {
            pointer.inside = hover
            try await Task.sleep(for: .milliseconds(180))
            let image = bitmap(host)
            let sample = image.colorAt(x: 12, y: 28)!.usingColorSpace(.sRGB)!
            let metrics = "Toast fill \(scheme) hover=\(hover) sample=\(sample)"
            for (x, y) in [(40, 3), (12, 28), (40, 52)] {
                let pixel = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                precondition((0.025...0.18).contains(pixel.alphaComponent), metrics)
                precondition(abs(pixel.redComponent - pixel.greenComponent) < 0.02, metrics)
            }
            if hover {
                precondition(sample.alphaComponent > restingAlpha + 0.01, metrics)
            } else {
                restingAlpha = sample.alphaComponent
            }
            precondition(image.colorAt(x: 40, y: 0)!.alphaComponent > sample.alphaComponent, metrics)
            precondition(image.colorAt(x: 1, y: 1)!.alphaComponent < 0.01, metrics)
        }
    }

    static func checkLocalizedRecovery() throws {
        let key = "请检查 Apple 翻译的语言包或切换到 AI 模型"
        let panel = SurfacePanel()
        defer { panel.remove() }
        for language in ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "pt", "de"] {
            let message: String
            let titles: [String]
            if language == "de" {
                message = "Prüfe die installierten Sprachpakete für Apple Übersetzen oder wechsle zu einem KI-Modell"
                titles = ["Erneut versuchen", "Einstellungen öffnen"]
            } else {
                let bundle = Bundle(path: Bundle.main.path(forResource: language, ofType: "lproj")!)!
                message = bundle.localizedString(forKey: key, value: nil, table: "QuickActions")
                titles = ["重试", "打开设置"].map { bundle.localizedString(forKey: $0, value: nil, table: nil) }
                if language != "zh-Hans" { precondition(message != key) }
            }
            let actions = titles.map { DSFeedback.Action(title: $0) {} }
            for scheme in [ColorScheme.light, .dark] {
                panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                for width: CGFloat in [210, 380] {
                    let view = DSFeedback(message: message, actions: actions, surface: .panel)
                        .environment(\.locale, Locale(identifier: language)).environment(\.colorScheme, scheme)
                    let size = SurfacePanel.fittingSize(of: view, maxWidth: width)
                    precondition(size.width <= width && size.height > 40)
                    panel.setSurface(view, size: size, cornerRadius: DSRadius.xxl)
                    let root = panel.contentView!
                    root.layoutSubtreeIfNeeded()
                    func frames(_ id: String, in view: NSView) -> [CGRect] {
                        if view.accessibilityIdentifier() == id { return [view.convert(view.bounds, to: nil)] }
                        return view.subviews.flatMap { frames(id, in: $0) }
                    }
                    let buttons = frames("settings-toast-action-frame", in: root)
                    let text = frames("settings-toast-message-text", in: root).first!
                    let reference = NSHostingController(rootView: DSLabel(message).dsTextStyle(.feedback)
                        .fixedSize(horizontal: false, vertical: true))
                        .sizeThatFits(in: CGSize(width: width - 46, height: 1000))
                    let context = "\(language) \(scheme) \(size) body=\(text) buttons=\(buttons)"
                    precondition(abs(reference.height - text.height) < 1 && text.maxX <= width - 9, context)
                    precondition(buttons.count == 2 && !buttons[0].intersects(buttons[1]), context)
                    for (button, title) in zip(buttons, titles) {
                        let ideal = NSHostingView(rootView: DSButton(title: title) {}).fittingSize
                        precondition(abs(button.width - ideal.width) <= 1 && button.height == 24, context)
                        precondition(button.minX >= 9 && button.maxX <= width - 9 && button.minY >= 9, context)
                        precondition(text.minY - button.maxY >= 7, context)
                    }
                    precondition(!NSApp.isActive && !panel.isVisible && Keychain.systemOperationCount == 0)
                    try capture(root, "\(language)-\(scheme)-\(Int(width))")
                }
            }
            print("PASS localized feedback", language)
        }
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
        let body = frame("settings-toast-message-text")
        let right = outer.maxX - button.maxX
        let top = outer.maxY - button.maxY
        let bottom = button.minY - outer.minY
        let dx = (outer.maxX - outer.height / 2) - (button.maxX - button.height / 2)
        let dy = outer.midY - button.midY
        let metrics = "\(context) outer=\(outer) button=\(button) top/bottom/right=\(top)/\(bottom)/\(right) centers=(\(dx), \(dy))"
        print(metrics)
        if multiline {
            precondition(outer.height > 40 && button.height == 24 && body.height >= 44, metrics)
            precondition(abs(right - 10) <= 0.5 && abs(bottom - 10) <= 0.5, metrics)
            precondition(body.minY - button.maxY >= 7.5, metrics)
            let ideal = NSHostingView(rootView: DSButton(title: title) {}).fittingSize
            precondition(abs(button.width - ideal.width) <= 1, metrics)
        } else {
            let label = frame("settings-toast-action-text")
            precondition(abs(dx) <= 0.5 && abs(dy) <= 0.5, metrics)
            precondition([top, bottom, right].allSatisfy { abs($0 - 6) <= 0.5 }, metrics)
            checkSingleLine(outer.size, context: context)
            precondition(button.height == 28, metrics)
            let reference = NSHostingView(rootView: DSLabel(title).dsTextStyle(.feedbackAction).fixedSize()).fittingSize
            precondition(abs(label.width - reference.width) <= 1 && abs(label.height - reference.height) <= 1
                         && abs(label.midX - button.midX) <= 0.5 && abs(label.midY - button.midY) <= 0.5
                         && abs(button.width - label.width - 24) <= 1, "\(metrics) label=\(label) expected=\(reference)")
            precondition(abs(body.midY - button.midY) <= 0.5 && button.minX - body.maxX >= 9.5, "\(metrics) body=\(body)")
        }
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
