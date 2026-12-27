import AppKit
import Contracts
import CoreGraphics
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
        precondition(SettingsTab.allCases.count == 35 && SettingsSidebarGroup.launcher.tabs.contains(.scriptCommands))
        precondition(SettingsSearchIndex.search("Raycast", app: app).contains { $0.destination == .tab(.scriptCommands) })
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

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                print("Running GUICrashSmokeRegression...")
                checkScreenshotOverlayDrawing()
                checkChatMarkdownStress()
                try checkPluginFieldsRecursion()
                try checkSettingsAllTabsAndSurfaces()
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
