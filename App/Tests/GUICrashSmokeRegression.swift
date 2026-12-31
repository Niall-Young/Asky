import AppKit
import Contracts
import CoreGraphics
import LocalStore
import ScreenshotCore
import SwiftUI
import Theme
import ToolService
#if ASKY_TEST_BUILT_APP
@testable import Asky
#endif

@main @MainActor
enum GUICrashSmokeRegression {
    private static func pumpRunLoop(_ duration: TimeInterval = 0.08) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }

    private static func makeSampleImage(width: Int = 320, height: Int = 240) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fatalError("Failed to create sample CGContext")
        }
        ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.42, blue: 0.78, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.35, blue: 0.25, alpha: 1))
        ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 80))
        guard let image = ctx.makeImage() else {
            fatalError("Failed to create sample CGImage")
        }
        return image
    }

    private static func makeHostWindow<V: View>(
        rootView: V,
        size: NSSize = NSSize(width: 900, height: 680)
    ) -> (NSWindow, NSHostingView<V>) {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        precondition(!window.isVisible)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        pumpRunLoop(0.06)
        return (window, host)
    }

    private static func renderViewToBitmap(_ view: NSView) {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            fatalError("Failed to create bitmapImageRep for \(type(of: view))")
        }
        view.cacheDisplay(in: bounds, to: rep)
    }

    // MARK: 1. ScreenshotOverlayCanvasView (Crash A: drawLoupe / drawDimensionBadge / CoreText)
    private static func checkScreenshotOverlayDrawing() {
        let frameRect = CGRect(x: 0, y: 0, width: 640, height: 420)
        let sampleImage = makeSampleImage(width: 640, height: 420)
        let candidate = ScreenshotWindowCandidate(
            windowID: 101,
            ownerPID: 1001,
            ownerName: "Safari — 截图测试 🚀",
            title: "Long Title Window",
            frame: CGRect(x: 60, y: 60, width: 320, height: 220)
        )
        let captured = CapturedDisplayFrame(
            displayID: CGMainDisplayID(),
            screenFrame: frameRect,
            scaleFactor: 2.0,
            image: sampleImage,
            windows: [candidate]
        )

        let modes: [ScreenshotOverlayMode] = [.standard, .ocrOnly, .pinOnly, .scrollOnly]
        let formats: [ScreenColorFormat] = ScreenColorFormat.allCases
        for mode in modes {
            for format in formats {
                let canvas = ScreenshotOverlayCanvasView(
                    frame: frameRect,
                    displayFrame: captured,
                    mode: mode,
                    colorFormat: format
                )
                // State 1: Hover with loupe + smart window badge
                for pt in [CGPoint(x: 0, y: 0), CGPoint(x: 160, y: 150), CGPoint(x: 639, y: 419)] {
                    canvas.setPreviewStateForTesting(pointer: pt, selection: nil, hoveredWindow: candidate)
                    renderViewToBitmap(canvas)
                }
                // State 2: Confirmed selection with dimension badge + resize handles
                canvas.setPreviewStateForTesting(
                    pointer: CGPoint(x: 240, y: 200),
                    selection: CGRect(x: 80, y: 80, width: 260, height: 180),
                    hoveredWindow: candidate
                )
                renderViewToBitmap(canvas)
            }
        }
        print("  [PASS] ScreenshotOverlayCanvasView draw/drawLoupe/drawDimensionBadge (all modes & color formats)")
    }

    private static func checkLoupeEdges() {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
        let points = [CGPoint.zero, CGPoint(x: 0, y: 360), CGPoint(x: 640, y: 0), CGPoint(x: 640, y: 360)]
        func bitmap() -> CGContext {
            CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        let source = bitmap()
        source.setFillColor(CGColor(gray: 1, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        source.setFillColor(CGColor(gray: 0, alpha: 1))
        for x in [0, 1279] {
            for y in [0, 719] { source.fill(CGRect(x: x, y: y, width: 1, height: 1)) }
        }
        let p3 = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.displayP3)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        p3.draw(source.makeImage()!, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let secondary = CapturedDisplayFrame(displayID: 2, screenFrame: bounds.offsetBy(dx: -640, dy: 180),
                                              scaleFactor: 2, image: p3.makeImage()!, windows: [])
        precondition(ScreenshotFrost(frame: secondary) != nil)
        let frame = CapturedDisplayFrame(displayID: 1, screenFrame: bounds, scaleFactor: 2,
                                         image: source.makeImage()!, windows: [])
        for frame in [frame, secondary] {
            let loupe = ScreenshotLoupe(format: .hsla, frame: frame)
            for point in points {
                let box = loupe.box(at: point, within: bounds)
                let badge = ScreenshotLoupe.badgeRect(size: CGSize(width: 230, height: 27), rect: box,
                                                       safe: bounds.insetBy(dx: 10, dy: 10), avoiding: box)
                precondition(bounds.contains(box) && bounds.contains(badge) && !badge.intersects(box))
                let output = bitmap()
                output.scaleBy(x: 2, y: 2)
                let black = SampledRGB(red: 0, green: 0, blue: 0)
                let center = CGPoint(x: box.midX, y: box.maxY - 55)
                loupe.draw(output, box: box, pointer: point, sample: black, cutout: .null)
                precondition(ScreenshotImageEncoder.sampleColor(in: output.makeImage()!, at: center,
                                                                 screenFrame: bounds) == black)
            }
        }
    }

    private static func checkScreenshotFrost() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 360)
        func bitmap() -> CGContext {
            let ctx = CGContext(data: nil, width: 2400, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.scaleBy(x: 2, y: 2)
            return ctx
        }
        let source = bitmap()
        for (index, gray) in [1.0, 0.49, 0.0].enumerated() {
            source.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            source.fill(CGRect(x: index * 400, y: 0, width: 400, height: 360))
        }
        let frame = CapturedDisplayFrame(displayID: 1, screenFrame: bounds.offsetBy(dx: -1200, dy: 180),
                                         scaleFactor: 2, image: source.makeImage()!, windows: [])
        let frost = ScreenshotFrost(frame: frame)!
        let white = CGRect(x: 80, y: 40, width: 150, height: 62)
        precondition(frost.brightness(in: white) > 0.99)
        let edge = frost.brightness(in: CGRect(x: 397, y: 60, width: 6, height: 20))
        precondition(edge > 0.60 && edge < 0.90)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
           !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            let output = bitmap()
            let cutout = CGRect(x: 0, y: 0, width: white.midX, height: bounds.height)
            frost.draw(output, in: white, cutout: cutout, tone: .dark)
            let image = output.makeImage()!
            func red(_ x: CGFloat) -> UInt8 {
                ScreenshotImageEncoder.sampleColor(in: image, at: CGPoint(x: x, y: white.midY),
                                                    screenFrame: bounds)!.red
            }
            precondition(red(white.minX + 10) > red(white.midX) && red(white.midX) > red(white.maxX - 10))
        }
        precondition(ScreenshotFrost.Tone.inverted(over: 0.419, previous: .dark) == .light)
        precondition(ScreenshotFrost.Tone.inverted(over: 0.561, previous: .light) == .dark)
        for luma: CGFloat in [0.42, 0.49, 0.56] {
            precondition(ScreenshotFrost.Tone.inverted(over: luma, previous: .light) == .light)
            precondition(ScreenshotFrost.Tone.inverted(over: luma, previous: .dark) == .dark)
        }

        let saved = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = saved }
        for enabled in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = enabled
            let loupe = ScreenshotLoupe(format: .hex, frame: frame)
            // Move the two surfaces in opposite directions through the same gray band.
            for (band, darkFooter) in [(0, true), (1, true), (2, false), (1, false), (0, true)] {
                let output = bitmap()
                let point = CGPoint(x: 18 + 400 * band, y: 260)
                let box = loupe.box(at: point, within: bounds)
                let selection = CGRect(x: 40 + (2 - band) * 400, y: 30, width: 300, height: 330)
                loupe.draw(output, box: box, pointer: point, sample: SampledRGB(red: 1, green: 2, blue: 3),
                           cutout: bounds)
                loupe.drawBadge(output, dimensions: "600 × 660", label: "Palette",
                                rect: selection, bounds: bounds, avoiding: box)
                let result = output.makeImage()!
                func dark(_ point: CGPoint) -> Bool {
                    ScreenshotImageEncoder.sampleColor(in: result, at: point, screenFrame: bounds)!.red < 128
                }
                precondition(dark(CGPoint(x: box.midX, y: box.minY + 30)) == darkFooter)
                precondition(dark(CGPoint(x: selection.minX + 7, y: selection.maxY - 22)) != darkFooter)
            }
        }
        print("  [PASS] Frosted loupe and dimensions, blur, scrim and independent polarity hysteresis")
    }

    private static func checkScreenshotColorCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-loupe-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated && NSApp.activationPolicy() == .prohibited)
        app.settings.clipboardEnabled = true
        app.settings.clipboardExcludedApps = []
        app.preferences.screenColorFormat = .hex
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipboardMonitor(app: app, pasteboard: board)
        monitor.start()
        defer { monitor.stop() }
        let coordinator = ScreenshotCoordinator(
            app: app, agentWindow: AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation()),
            clipboard: monitor, hideLauncher: {}
        )
        let rect = CGRect(x: 0, y: 0, width: 320, height: 240)
        let candidate = ScreenshotWindowCandidate(windowID: 1, ownerPID: 1, ownerName: "Editor",
                                                  title: "", frame: rect.insetBy(dx: 30, dy: 30))
        let frame = CapturedDisplayFrame(displayID: 1, screenFrame: rect, scaleFactor: 1,
                                         image: makeSampleImage(), windows: [candidate])
        let canvas = ScreenshotOverlayCanvasView(frame: rect, displayFrame: frame, mode: .standard, colorFormat: .hex)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, characters: "c", charactersIgnoringModifiers: "c",
                                   isARepeat: false, keyCode: 8)!
        func pressC(_ point: CGPoint) -> String {
            canvas.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
            precondition(canvas.hoveredWindow == candidate)
            let sample = canvas.hoveredColor!
            let expected = sample.hexString
            var completed = false
            let overlay = ScreenshotSelectionOverlaySession(
                frames: [frame], mode: .standard, colorFormat: .hex, includeWindowShadow: false, includeCursor: false,
                onEnterEditor: { _, _, _, _ in preconditionFailure() }
            ) { outcome in
                guard case .copyColor = outcome else { preconditionFailure() }
                coordinator.handleOverlayOutcome(outcome, scaleFactor: 1)
                completed = true
            }
            WindowRoomHUD.shared.dismiss()
            let start = ContinuousClock.now
            precondition(overlay.handleKeyForTesting(key, canvas: canvas))
            precondition(completed && board.string(forType: .string) == expected)
            precondition(WindowRoomHUD.shared.current == StatusToast(
                message: "\(L10n.text("已复制")) \(expected)", kind: .success
            ))
            precondition(!WindowRoomHUD.shared.isVisible)
            print("  C to completion including offscreen HUD: \(start.duration(to: .now))")
            return expected
        }

        let store = app.clipboardStore
        let firstPoint = CGPoint(x: 80, y: 80)
        let secondPoint = CGPoint(x: 220, y: 140)
        for point in [firstPoint, secondPoint, firstPoint] {
            monitor.poll(pasteboard: board, now: Date().addingTimeInterval(31))
            precondition(monitor.pollingInterval == 2)
            let value = pressC(point)
            // No yield, sleep, timer, explicit poll or writer barrier before this query.
            let row = store.recent(limit: 1).first!
            precondition(row.text == value && ClipboardColor(item: row)?.hex == value)
            precondition(ClipboardAccess.searchPage(in: store, query: "", limit: 1).items.first?.id == row.id)
            precondition(monitor.pollingInterval == 0.75)
            monitor.resume()
            monitor.poll(pasteboard: board)
            await ClipboardWrites.finishPending()
            let rows = store.recent(limit: 5)
            precondition(rows.first == row && rows.filter { $0.text == value }.count == 1)
        }
        let previous = store.recent(limit: 5)
        precondition(previous.count == 2)
        app.settings.clipboardExcludedApps = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        _ = pressC(secondPoint)
        monitor.poll(pasteboard: board)
        await ClipboardWrites.finishPending()
        precondition(store.recent(limit: 5) == previous)
        app.settings.clipboardExcludedApps = []
        app.settings.clipboardEnabled = false
        _ = pressC(secondPoint)
        precondition(store.recent(limit: 5) == previous)
        WindowRoomHUD.shared.dismiss()
        print("  [PASS] C key, immediate color history, HUD, deduplication and exclusions")
    }

    // MARK: 2. ChatMarkdownView 100-level deep nesting + 600-block streaming pagination (Crash B)
    private static func checkChatMarkdownStress() {
        let deepQuote = String(repeating: "> ", count: 100) + "Deeply nested blockquote content"
        let capped = ChatMarkdownView.capBlockNestingDepth(deepQuote)
        let maxPrefix = String(repeating: "> ", count: ChatMarkdownView.maxNestingDepth)
        precondition(capped.hasPrefix(maxPrefix) && !capped.hasPrefix(maxPrefix + "> "),
                     "capBlockNestingDepth failed to cap 100-level blockquote")

        let deepList = (0..<40).map { level in
            String(repeating: "  ", count: level) + "- Nested item level \(level)"
        }.joined(separator: "\n")

        let richMarkdown = """
        # Deep Markdown & Math Stress Test

        \(deepQuote)

        \(deepList)

        | Col A | Col B | Col C |
        | --- | --- | --- |
        | Alpha | `inline_code()` | https://example.com/path中文后缀 |
        | Beta | $$E = mc^2$$ | $\\alpha + \\beta = \\gamma$ |

        ```swift
        func greet() { print("hello") }
        ```
        """

        let (win1, host1) = makeHostWindow(
            rootView: ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ChatMarkdownView(text: richMarkdown, isStreaming: false)
                    ChatMarkdownView(text: deepQuote, compactQuote: true)
                    ChatMarkdownView(text: "Depth fallback check", nestingDepth: ChatMarkdownView.maxNestingDepth + 2)
                }
                .padding(16)
            }
        )
        host1.layoutSubtreeIfNeeded()
        win1.displayIfNeeded()
        pumpRunLoop(0.1)
        win1.close()

        // 600-block streaming pagination stress (verifies maxStreamingPages bounds AttributeGraph depth)
        let streamingBlocks = (0..<600).map { idx in
            "Paragraph **\(idx)** with `code_\(idx)` and [link](https://example.com/\(idx))."
        }.joined(separator: "\n\n")
        let (win2, host2) = makeHostWindow(
            rootView: ScrollView {
                ChatMarkdownView(text: streamingBlocks, isStreaming: true)
                    .padding(16)
            }
        )
        host2.layoutSubtreeIfNeeded()
        win2.displayIfNeeded()
        pumpRunLoop(0.12)
        win2.close()
        print("  [PASS] ChatMarkdownView 100-level nesting + 600-block streaming layout/transaction stress")
    }

    // MARK: 3. PluginFields 30-level deep recursive group payload
    private static func checkPluginFieldsRecursion() throws {
        var json = #"{"id":"leaf","type":"text","label":"Leaf"}"#
        for level in (0..<30).reversed() {
            json = #"{"id":"g\#(level)","type":"group","label":"Group \#(level)","children":[\#(json)]}"#
        }
        let rootField = try JSONDecoder().decode(PluginPage.Field.self, from: Data(json.utf8))
        let sections = PluginFields.Section.sections([rootField])
        precondition(sections.count <= PluginFields.Section.maxDepth + 1, "PluginFields.Section.sections did not cap depth")

        let (win, host) = makeHostWindow(
            rootView: PluginFields(
                nodes: [rootField],
                focused: .constant(nil),
                binding: { _ in .constant("") },
                submit: {}
            )
        )
        host.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        pumpRunLoop(0.08)
        win.close()
        print("  [PASS] PluginFields 30-level nested group recursion guard")
    }

    // MARK: 4. SettingsView every sidebar tab + AppKit/CoreText helpers
    private static func checkSettingsAllTabsAndSurfaces() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("asky-gui-crash-smoke-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let app = try AppModel(root: tempRoot)
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        precondition(!window.isVisible)

        let enableSync = L10n.text("启用 iCloud 同步")
        precondition(enableSync != SettingsTab.iCloudSync.title)
        for query in [enableSync, SettingsTab.iCloudSync.title, "CloudKit"] {
            precondition(SettingsSearchIndex.search(query, app: app).contains {
                $0.title == enableSync && $0.destination == .tab(.iCloudSync, highlightID: "icloud-sync")
            })
        }
        precondition(SettingsSearchIndex.search(L10n.text("配置分屏指令与快捷键"), app: app).contains {
            $0.id == "windows-commands" && $0.destination == .extensionPath([.module(.windows), .windowTilingCommands])
        })
        precondition(SettingsSearchIndex.search("SKILL.md", app: app).contains { $0.destination == .tab(.aiCapabilities) })
        let cliMatches = SettingsSearchIndex.search("cli", app: app)
        precondition(!cliMatches.contains { $0.destination == .tab(.aiCapabilities) })
        precondition(cliMatches.contains { $0.destination == .extensionModule(.terminal) })
        precondition(SettingsTab.allCases.count == 33 && !SettingsSidebarGroup.launcher.tabs.contains(.scriptCommands))
        precondition(!SettingsSearchIndex.search("Raycast", app: app).contains { $0.destination == .tab(.scriptCommands) })
        precondition(SettingsSidebarGroup.intelligence.tabs.contains(.voiceInput))
        precondition(SettingsSearchIndex.search("ASR", app: app).contains { $0.destination == .tab(.voiceInput) })
        precondition(!SettingsTab.allCases.contains(.builtIn) && !SettingsPageCommands.allTabs.contains(.builtIn))
        app.settingsRouter.navigate(legacyTabID: "builtIn")
        precondition(app.settingsRouter.selectedTab == .chrome && app.settingsRouter.extensionPath == [.builtInWebSearch])
        for tab in SettingsTab.allCases {
            app.settingsRouter.selectTab(tab)
            pumpRunLoop(0.04)
            window.contentView?.layoutSubtreeIfNeeded()
            if tab == .voiceInput {
                for source in VoiceModelSource.allCases {
                    app.preferences.voiceModel.source = source
                    for provider in VoiceProvider.allCases where source == .dedicated {
                        app.preferences.voiceModel.provider = provider
                        pumpRunLoop(0.05)
                        window.contentView?.layoutSubtreeIfNeeded()
                    }
                    pumpRunLoop(0.05)
                }
            }
            window.displayIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
        }
        window.close()

        // Oversized math sourceImage fallback (no lockFocus / bounded dimensions)
        let hugeFormula = String(repeating: "\\frac{a+b}{c+d} + ", count: 1200)
        let mathImg = ChatMathRenderer.sourceImage(hugeFormula, color: .labelColor)
        precondition(mathImg.size.width > 0 && mathImg.size.width <= 4096,
                     "ChatMathRenderer.sourceImage size out of bounds: \(mathImg.size)")

        // Safe systemIdleSeconds (no CGEventType(rawValue: ~0)!)
        let idle = AppUpdater.systemIdleSeconds
        precondition(idle.isFinite && idle >= 0, "Invalid systemIdleSeconds: \(idle)")

        // Notepad empty-storage & emoji rendering smoke
        let (noteWin, noteHost) = makeHostWindow(
            rootView: NotepadEditorView(
                text: "# 标题 🚀\n\n- 第一项\n- [x] 已完成\n\n> 引用块\n\n```swift\nlet x = 1\n```\n",
                documentNonce: 1,
                focusNonce: 0,
                allowsAutoFocus: false,
                formatRequest: nil,
                images: NotepadImages(root: tempRoot),
                onReady: { _ in },
                placeholder: "写点什么…",
                onTextChange: { _ in }
            )
        )
        noteHost.layoutSubtreeIfNeeded()
        noteWin.displayIfNeeded()
        pumpRunLoop(0.08)
        noteWin.close()

        // SettingsMultilineTextEditor empty placeholder draw smoke
        let (promptWin, promptHost) = makeHostWindow(
            rootView: SettingsMultilineTextEditor(
                text: .constant(""),
                isFocused: .constant(false),
                placeholder: "输入系统提示词测试多行占位符绘制…",
                accessibilityLabel: "Prompt"
            )
            .frame(width: 420, height: 120)
        )
        promptHost.layoutSubtreeIfNeeded()
        promptWin.displayIfNeeded()
        pumpRunLoop(0.08)
        promptWin.close()

        print("  [PASS] SettingsView all \(SettingsTab.allCases.count) tabs + ChatMath + AppUpdater + Notepad + SettingsMultilineTextEditor")
    }

    private static func checkHiddenRecorder() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var transitions: [Bool] = []
        let field = HotKeyRecorderField(label: "", allowsPlainKey: false, onRecordingChange: { transitions.append($0) }) {
            _, _, _ in preconditionFailure("Hiding must not apply a shortcut")
        }
        window.contentView = field
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: 1, pressure: 1)!
        field.mouseDown(with: click)
        precondition(field.recording && transitions == [true] && !window.isVisible)
        NotificationCenter.default.post(name: NSApplication.willHideNotification, object: NSApp)
        NotificationCenter.default.post(name: NSApplication.willHideNotification, object: NSApp)
        precondition(!field.recording && field.popover == nil && transitions == [true, false])
        precondition(!NSApp.isActive && !window.isVisible)
        print("  [PASS] Hiding while recording resumes global shortcuts exactly once")
    }

    private static func checkHiddenPresentation() throws {
        // Model a hidden UIElement without changing the test process's real activation policy.
        for policy: NSApplication.ActivationPolicy in [.accessory, .regular, .prohibited] {
            for initiallyHidden in [false, true] {
                var hidden = initiallyHidden
                var wakes = 0
                var orders = 0
                for _ in 0..<2 {
                    guard WindowPresentation.prepareForPresentation(policy: policy, isHidden: hidden, unhide: {
                        precondition(hidden && policy != .prohibited)
                        wakes += 1
                        hidden = false
                    }) else { continue }
                    precondition(!hidden, "Unhide must precede ordering")
                    orders += 1
                }
                precondition(wakes == (initiallyHidden && policy != .prohibited ? 1 : 0))
                precondition(orders == (policy == .prohibited ? 0 : 2))
            }
        }

        func assertOffscreen() {
            precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
            precondition(NSApp.keyWindow == nil && !NSApp.windows.contains(where: \.isVisible))
        }
        assertOffscreen()
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-wake-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        app.preferences.notepadEnabled = true
        app.preferences.systemActionsEnabled = true
        let presentation = WindowPresentation()
        let launcher = LauncherController(model: LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false))
        launcher.toggle()
        launcher.toggleWindowSearch()
        launcher.showSearch(query: "query")
        launcher.toggleClipboard()
        launcher.clipboard.show()
        ClipboardController(app: app, pasteTargetProvider: { .unavailable }).show()
        assertOffscreen()

        let agent = AgentWindowController(model: AgentModel(app: app), presentation: presentation)
        agent.showNewConversation()
        agent.showPrefilling(prompt: "draft")
        precondition(agent.hasLoadedWindow && !agent.isVisible)
        let settings = SettingsWindowController(app: app)
        settings.onOpenChange = { _ in preconditionFailure("Must not promote a prohibited process to regular") }
        let window = settings.show(presentation: presentation)
        precondition(!window.isVisible)
        NotepadWindowController(app: app).showNewNote()
        QuickActionPanel().show(keepingFocusOn: nil)
        SystemActionsMenuBarController(app: app, statusItemProvider: { nil }, onOpenLauncherSystemActions: {}).toggle()
        assertOffscreen()

        let frame = CapturedDisplayFrame(displayID: 1, screenFrame: CGRect(x: -320, y: 0, width: 320, height: 240),
                                         scaleFactor: 1, image: makeSampleImage(), windows: [])
        let overlay = ScreenshotSelectionOverlaySession(
            frames: [frame], mode: .standard, colorFormat: .hex, includeWindowShadow: false, includeCursor: false,
            onEnterEditor: { _, _, _, _ in preconditionFailure() }, onComplete: { _ in preconditionFailure() }
        )
        overlay.present()
        precondition(!ScreenshotSelectionOverlaySession.isOverlayVisible && overlay.windowIDs.isEmpty)
        assertOffscreen()
        print("  [PASS] Hidden presentation policy, repeated wake and prohibited controller paths")
    }

    private static func checkSuppressedSelection() {
        final class Panel: ScreenshotOverlayPanel {
            var orders = 0
            var suppressed = true
            var ordered = false
            var becameKey = false
            override var isVisible: Bool { ordered }
            override var isKeyWindow: Bool { ordered && becameKey }
            override func orderFrontRegardless() {
                orders += 1
                ordered = !suppressed
            }
            override func makeKeyAndOrderFront(_ sender: Any?) {
                orderFrontRegardless()
                becameKey = ordered
            }
            override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
                precondition(place == .out)
            }
        }
        let left = Panel(contentRect: CGRect(x: -320, y: 0, width: 320, height: 240))
        let right = Panel(contentRect: CGRect(x: 0, y: 0, width: 320, height: 240))
        func verify() -> Bool {
            ScreenshotSelectionOverlaySession.verifyPresentation(of: [left, right], target: left)
        }
        precondition(!verify() && left.orders == 1 && right.orders == 1, "Bound a failed retry")
        left.suppressed = false
        right.suppressed = false
        right.ordered = true
        defer { left.ordered = false; right.ordered = false }
        precondition(verify() && left.isVisible && !left.isKeyWindow && right.isVisible && !right.isKeyWindow)
        precondition(!left.canBecomeKey && !right.canBecomeKey)
        precondition(left.orders == 2 && right.orders == 1)
        precondition(verify() && left.orders == 2 && right.orders == 1, "Do not reorder healthy panels")
        print("  [PASS] Dual-display selection retries only missing panels without taking key focus")
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                print("Running GUICrashSmokeRegression...")
                checkHiddenRecorder()
                try checkHiddenPresentation()
                checkSuppressedSelection()
                checkScreenshotOverlayDrawing()
                checkLoupeEdges()
                checkScreenshotFrost()
                try await checkScreenshotColorCopy()
                checkChatMarkdownStress()
                try checkPluginFieldsRecursion()
                try checkSettingsAllTabsAndSurfaces()
                precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
                precondition(!NSApp.windows.contains(where: \.isVisible))
                precondition(Keychain.systemOperationCount == 0)
                print("PASS: GUICrashSmokeRegression completed with 0 crashes")
                exit(0)
            } catch {
                fputs("FAIL: GUICrashSmokeRegression error: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
}
