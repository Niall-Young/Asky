import AppKit
import Darwin
import ScreenshotCore
import SwiftUI

/// Compiled only into the stress executable. Count repeated evaluations separately
/// from first mounts as an offscreen lazy section enters the viewport.
@MainActor
enum UIBodyCounts {
    static var forms = 0
    static var titles = 0
    static var previews = 0
    static var sidebar = 0
    static var rows: [String: Int] = [:]

    static func record(_ id: String) { rows[id, default: 0] += 1 }
}

/// Separate synchronous SwiftUI work from display/commit waits. The latency
/// budget still covers the whole submission, including any scheduling delay.
private struct InteractionSample {
    let wall, mutation, layout, display, flush, cpu: Double
}

private extension StressProbe {
    func interactionRow(_ name: String, _ samples: [InteractionSample],
                        _ counts: [String: Double] = [:]) async throws -> StressRow {
        var details = counts
        let phases: [(String, KeyPath<InteractionSample, Double>)] = [
            ("mutation", \.mutation), ("layout", \.layout), ("display", \.display),
            ("flush", \.flush), ("mainCPU", \.cpu)
        ]
        for (key, path) in phases {
            let metrics = StressMetrics(samples.map { $0[keyPath: path] })
            details[key + "P50Ms"] = metrics.p50Ms
            details[key + "P95Ms"] = metrics.p95Ms
        }
        return try await finish(name, samples.map(\.wall), details)
    }
}

extension StressRun {
    /// Measure synchronous main-thread work through layout, display and CA submission.
    /// Forcing a bitmap capture here would bypass the editor's layer-backed fast path.
    private func submit(_ window: NSWindow, _ change: () -> Void = {}) -> InteractionSample {
        precondition(Thread.isMainThread && !window.isVisible && !NSApp.isActive)
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = Tick.now
        change()
        let mutation = elapsed(start)
        window.contentView!.layoutSubtreeIfNeeded()
        let laidOut = elapsed(start)
        window.displayIfNeeded()
        let displayed = elapsed(start)
        CATransaction.flush()
        let wall = elapsed(start)
        return InteractionSample(wall: wall, mutation: mutation, layout: laidOut - mutation,
                                 display: displayed - laidOut, flush: wall - displayed,
                                 cpu: Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e6)
    }

    func interaction(_ app: AppModel) async throws {
        try await editorInteraction()
        app.preferences.systemActionsEnabled = true
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        _ = submit(window)
        try await Task.sleep(for: .milliseconds(100))
        for visit in ["first", "second"] {
            for tab in [SettingsTab.chrome, .windows, .permissions, .systemActions] {
                let probe = StressProbe(ping: true)
                let startForms = UIBodyCounts.forms
                let sample = submit(window) { app.settingsRouter.selectTab(tab) }
                let forms = UIBodyCounts.forms - startForms
                guard app.settingsRouter.selectedTab == tab, forms > 0 else {
                    throw StressFailure("No synchronous layout for \(tab.rawValue)")
                }
                rows.append(try await probe.interactionRow("\(tab.rawValue).\(visit)", [sample]))
                // Let deferred command rows and permission reads settle between tabs.
                try await Task.sleep(for: .milliseconds(180))
                _ = submit(window)
            }
        }
        let changes = StressProbe(ping: true)
        let sidebar = UIBodyCounts.sidebar
        let toggles = (0..<10).map { _ in
            submit(window) { app.preferences.systemActionsNowPlayingEnabled.toggle() }
        }
        rows.append(try await changes.interactionRow("toggle", toggles,
            ["sidebarBodies": Double(UIBodyCounts.sidebar - sidebar)]))
        try await Task.sleep(for: .milliseconds(150))
        try await scrollActions(window)
        guard !NSApp.isActive, !NSApp.windows.contains(where: \.isVisible) else {
            throw StressFailure("Unexpected visible window")
        }
    }

    private func scrollActions(_ window: NSWindow) async throws {
        func detailScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width > SettingsMetrics.sidebarWidth,
               let doc = scroll.documentView, doc.bounds.height > scroll.bounds.height + 120 { return scroll }
            for child in view.subviews {
                if let found = detailScroll(child) { return found }
            }
            return nil
        }
        guard let scroll = detailScroll(window.contentView!), !UIBodyCounts.rows.isEmpty else {
            throw StressFailure("No mounted system action rows")
        }
        let probe = StressProbe(ping: true)
        let forms = UIBodyCounts.forms
        let titles = UIBodyCounts.titles
        let mounted = UIBodyCounts.rows
        var values: [InteractionSample] = []
        for index in 1...60 {
            values.append(submit(window) {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: index * 2))
                scroll.reflectScrolledClipView(scroll.contentView)
            })
            try await Task.sleep(for: .milliseconds(8))
        }
        let rebuilt = mounted.reduce(0) { $0 + (UIBodyCounts.rows[$1.key] ?? 0) - $1.value }
        guard scroll.contentView.bounds.minY >= 119, UIBodyCounts.titles > titles else {
            throw StressFailure("Scroll did not drive the compact header")
        }
        rows.append(try await probe.interactionRow("scroll", values, [
            "formBodies": Double(UIBodyCounts.forms - forms), "rowRebuilds": Double(rebuilt),
            "mountedRows": Double(mounted.count), "titleBodies": Double(UIBodyCounts.titles - titles)
        ]))
    }

    private func editorInteraction() async throws {
        let source = try Self.fixture()
        let editor = ScreenshotEditorWindow(image: source, artwork: nil, initialPanel: .none,
            scaleFactor: 2, onAction: { _, _, _ in }, onClose: { _, _ in })
        defer { editor.close() }
        _ = submit(editor)
        try await Task.sleep(for: .milliseconds(400))
        let probe = StressProbe(ping: true)
        let before = UIBodyCounts.previews
        let first = submit(editor) { editor.stressToggleBeautify() }
        let beauty = editor.stressBeauty
        guard beauty.settings.isActive, UIBodyCounts.previews > before else {
            throw StressFailure("Beautify preview missing")
        }
        rows.append(try await probe.interactionRow("beautify.open", [first]))
        try await Task.sleep(for: .milliseconds(450))
        let drag = StressProbe(ping: true)
        let start = UIBodyCounts.previews
        var values: [InteractionSample] = []
        for index in 1...60 {
            values.append(submit(editor) {
                beauty.settings.padding = Double(index + 64)
            })
            try await Task.sleep(for: .milliseconds(8))
        }
        guard UIBodyCounts.previews - start >= 60 else { throw StressFailure("Skipped preview frames") }
        rows.append(try await drag.interactionRow("beautify.padding", values))
        beauty.settings.padding = 64
        let settings = beauty.settings
        let folder = root.deletingLastPathComponent()
        let layout = ScreenshotBeautifyLayout(image: source, settings: settings)
        let renderer = ImageRenderer(content: BeautifyPreview(layout: layout, scale: 0.5,
            settings: settings, source: source) {
                Image(decorative: source, scale: 2).resizable()
            })
        renderer.scale = 2
        guard let preview = renderer.cgImage, preview.width == Int(layout.canvas.width),
              preview.height == Int(layout.canvas.height) else { throw StressFailure("2x preview") }
        // Also exercise an alpha-bearing source with a transparent cutout. An opaque
        // path substituted here would paint a shadow into the hole.
        let cutout = try Self.fixture(transparent: true)
        let alphaRenderer = ImageRenderer(content: BeautifyPreview(layout: layout, scale: 0.5,
            settings: settings, source: cutout) {
                Image(decorative: cutout, scale: 2).resizable()
            })
        alphaRenderer.scale = 2
        guard let alphaPreview = alphaRenderer.cgImage else { throw StressFailure("Alpha preview") }
        try await Task.detached {
            guard layout.renderScale == 1,
                  let output = ScreenshotBeautifyRenderer.render(baseImage: source, annotations: nil,
                      settings: settings, backdropImage: nil),
                  output.width == Int(layout.canvas.width), output.height == Int(layout.canvas.height) else {
                throw StressFailure("Export dimensions")
            }
            for (name, image) in [("off", source), ("on", output), ("preview", preview),
                                  ("transparent", alphaPreview)] {
                try ScreenshotImageEncoder.encode(image, format: .png)
                    .write(to: folder.appending(path: "beautify-\(name)@2x.png"))
            }
        }.value
    }

    private static func fixture(transparent: Bool = false) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: 2880, height: 1800)
        guard let ctx = CGContext(data: nil, width: 2880, height: 1800, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (transparent ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { throw StressFailure("Fixture") }
        ScreenshotBeautifyRenderer.drawArtisticWallpaper(.oceanWave, in: ctx, rect: bounds)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        for x in stride(from: 128, to: 2752, by: 4) {
            ctx.fill(CGRect(x: x, y: 128, width: 1, height: x % 16 == 0 ? 36 : 16))
        }
        if transparent { ctx.clear(CGRect(x: 1280, y: 740, width: 320, height: 320)) }
        guard let image = ctx.makeImage() else { throw StressFailure("Fixture image") }
        return image
    }
}
