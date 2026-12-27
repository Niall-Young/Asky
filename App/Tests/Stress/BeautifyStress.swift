import AppKit
import ScreenshotCore
import SwiftUI

extension VisualToolsStress {
    static func inspector(_ editor: ScreenshotEditorWindow, exhaustive: Bool) async throws {
        let beauty = editor.stressBeauty
        // A tall, unordered host mounts the entire lazy library, including the last row.
        let inspector = panel(ScreenshotBeautifyInspector(beauty: beauty, canvas: editor.stressCanvas),
                              width: 312, height: 3000)
        defer { _ = teardown(inspector) }
        inspector.contentView?.layoutSubtreeIfNeeded()
        if exhaustive {
            try await click(L10n.text("渐变"), in: inspector)
            for preset in ScreenshotGradientPreset.allCases {
                try await swatch(preset.title, .gradient(preset), in: inspector, beauty: beauty)
            }
            try await click(L10n.text("纯色与网格"), in: inspector)
            for hex in [0xffffff, 0xf2f3f5, 0xd7dbe4, 0x22242c, 0xf8d9cc, 0xffedbb, 0xc9eadd, 0xc9e4ff, 0xdcd4ff, 0xf7d1e3] {
                let rgb = ScreenshotRGBColor(hex: hex)
                try await swatch(rgb.hexString, .solid(rgb), in: inspector, beauty: beauty)
            }
            for dark in [false, true] {
                try await swatch(dark ? L10n.text("深色网格") : L10n.text("浅色网格"), .grid(dark: dark),
                                 in: inspector, beauty: beauty)
            }
            for ratio in ScreenshotCanvasAspectRatio.allCases {
                try await click(ratio == .auto ? L10n.text("自动") : ratio.rawValue, in: inspector)
                guard beauty.settings.aspectRatio == ratio else { throw StressFailure("Aspect ratio \(ratio)") }
            }
            for position in ScreenshotBeautifyPosition.allCases {
                try await click(position.title, in: inspector)
                guard beauty.settings.position == position else { throw StressFailure("Position \(position)") }
            }
            try await click(L10n.text("自动"), in: inspector)
            try await click(ScreenshotBeautifyPosition.center.title, in: inspector)
        }
        try await click(L10n.text("壁纸"), in: inspector)
        if exhaustive {
            for (id, label) in zip(ScreenshotBackdropStore.bundled,
                [L10n.text("浅色"), L10n.text("深色"), L10n.text("鸢尾"), L10n.text("余晖"), L10n.text("潮汐"), L10n.text("珍珠")]) {
                try await swatch(label, .bundledWallpaper(id: id), in: inspector, beauty: beauty)
            }
            for preset in ScreenshotArtisticWallpaper.allCases {
                try await swatch(preset.title, .artisticWallpaper(preset), in: inspector, beauty: beauty)
            }
            log("gradients=\(ScreenshotGradientPreset.allCases.count), solid=10 grid=2 bundled=6 art=\(ScreenshotArtisticWallpaper.allCases.count), ratios=7 positions=9")
        } else {
            try await swatch(ScreenshotArtisticWallpaper.oceanWave.title, .artisticWallpaper(.oceanWave), in: inspector, beauty: beauty)
        }
        let sliders: [(String, KeyPath<ScreenshotBeautifySettings, Double>, Double)] = [
            (L10n.text("内边距"), \.padding, 160), (L10n.text("内圆角"), \.cornerRadius, 48),
            (L10n.text("阴影强度"), \.shadowIntensity, 1), (L10n.text("阴影模糊"), \.shadowBlur, 80),
            (L10n.text("背景柔焦"), \.wallpaperBlur, 30)
        ]
        for (title, key, maximum) in sliders {
            let node = try await control(title, in: inspector, button: false)
            // SwiftUI ignores pointer drags in unordered panels. Drive the mounted
            // slider through its native adjustable action, including both stops.
            for target in [0, maximum, 0] {
                var moves = 0
                while beauty.settings[keyPath: key] != target {
                    let before = beauty.settings[keyPath: key]
                    let ok = target > before ? (node as AnyObject).accessibilityPerformIncrement?()
                                             : (node as AnyObject).accessibilityPerformDecrement?()
                    let after = beauty.settings[keyPath: key]
                    guard ok == true, moves < 161, abs(target - after) < abs(target - before) else {
                        throw StressFailure("Slider \(title) stalled at \(before), target \(target)")
                    }
                    moves += 1
                    if moves.isMultiple(of: 5) || after == target {
                        editor.contentView?.layoutSubtreeIfNeeded()
                        editor.displayIfNeeded()
                    }
                }
            }
        }
        let layout = ScreenshotBeautifyLayout(image: beauty.image, settings: beauty.settings)
        guard layout.canvas.contains(layout.frame), layout.frame.width >= 1, layout.frame.height >= 1,
              layout.canvas.width <= 16000 else { throw StressFailure("Invalid preview extent") }
        log("5 slider round trips on \(beauty.image.width)x\(beauty.image.height)")
    }

    private static func swatch(_ label: String, _ expected: ScreenshotBackdropStyle, in window: NSWindow,
                               beauty: ScreenshotBeautifySession) async throws {
        try await click(label, in: window)
        guard beauty.settings.backdrop == expected else { throw StressFailure("Swatch \(label)") }
    }

    private final class UnorderedPin: ScreenshotPinPanel {
        override var canBecomeKey: Bool { false }
        override func orderFrontRegardless() {}
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    }

    static func pin(_ image: CGImage) async throws {
        let rect = CGRect(x: 20, y: 20, width: 640, height: 400)
        let panel = UnorderedPin(contentRect: rect)
        let source = ScreenshotArtwork(image: image, viewport: rect, document: .init())
        var edited = false
        var closed = 0
        let callbacks = ScreenshotPinCallbacks(onEdit: { _, _, original, _, _, finish in
            edited = original?.image === image
            finish(.dismiss)
        }, onCopy: { _ in }, onSave: { _, _ in }, onAskAI: { _, _ in })
        let pin = ScreenshotPinWindowController(id: UUID(), image: image, artwork: source, label: nil,
            initialScreenRect: rect, callbacks: callbacks, makePanel: { _ in panel },
            onClose: { _ in closed += 1 }, onCloseAll: {})
        pin.show()
        let original = panel.frame
        guard let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -12, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: scroll) else { throw StressFailure("Pin scroll") }
        panel.contentView?.scrollWheel(with: event)
        guard panel.frame.width < original.width else { throw StressFailure("Pin zoom") }
        pin.edit(.none)
        pin.dismiss()
        guard edited, closed == 1 else { throw StressFailure("Pin edit and close") }
        var created = 0
        let manager = ScreenshotPinManager(makePanel: { created += 1; return UnorderedPin(contentRect: $0) },
                                           makeCallbacks: { _ in callbacks })
        manager.pin(image: image, artwork: source)
        manager.closeAll()
        try await Task.sleep(for: .milliseconds(50))
        guard created == 0 else { throw StressFailure("Pin resurrected after closeAll") }
    }
}
