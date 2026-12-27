import AppKit
import ScreenshotCore
import SwiftUI
import ToolService

/// ASKY_VISUAL_STRESS=1 scripts/run-stress.sh --suite ui
/// Only address objects in this prohibited-activation process. Never post events to the session.
@MainActor
enum VisualToolsStress {
    static func run(_ app: AppModel) async throws {
        guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive,
              ProcessInfo.processInfo.environment["ASKY_STRESS_HOME"] != nil else {
            throw StressFailure("Missing private stress environment")
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        try await screenshots()
        try await desktop(app)
        try await windowAndColorChecks()
        guard !NSApp.isActive, !NSApp.windows.contains(where: \.isVisible) else { throw StressFailure("Visible UI") }
    }

    static func wait(_ name: String, until ready: () -> Bool) async throws {
        for _ in 0..<200 {
            guard !NSApp.isActive, !NSApp.windows.contains(where: \.isVisible) else { throw StressFailure("Visible UI at \(name)") }
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw StressFailure("Timed out waiting for \(name)")
    }

    static func control(_ name: String, in window: NSWindow, button: Bool = true) async throws -> NSObject {
        var match: NSObject?
        try await wait(name) {
            guard let root = window.contentView else { return false }
            root.layoutSubtreeIfNeeded()
            var seen = Set<ObjectIdentifier>()
            @MainActor func visit(_ node: NSObject) -> NSObject? {
                guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
                func read(_ selector: Selector) -> AnyObject? {
                    guard node.responds(to: selector) else { return nil }
                    return node.perform(selector)?.takeUnretainedValue()
                }
                let label = read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String
                let title = read(#selector(NSAccessibilityProtocol.accessibilityTitle)) as? String
                let id = read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String
                if id == name || label == name || title == name || label?.hasPrefix(name + ", ") == true {
                    if !button || node.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) {
                        return node
                    }
                }
                for child in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? [] {
                    if let result = visit(child) { return result }
                }
                if let view = node as? NSView {
                    for child in view.subviews { if let result = visit(child) { return result } }
                }
                return nil
            }
            match = visit(root)
            return match != nil
        }
        guard let match else { throw StressFailure(name) }
        return match
    }

    static func click(_ name: String, in window: NSWindow) async throws {
        let node = try await control(name, in: window)
        guard (node as AnyObject).accessibilityPerformPress?() == true else { throw StressFailure("Cannot press \(name)") }
        try await Task.sleep(for: .milliseconds(15))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data(("Visual tools: " + message + "\n").utf8))
    }

    private static func image(_ width: Int, _ height: Int) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw StressFailure("Cannot create source") }
        context.setFillColor(CGColor(gray: 0.4, alpha: 0.7))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw StressFailure("No image") }
        return image
    }

    private final class Lifetime {
        weak var window: NSWindow?
        weak var canvas: NSView?
        weak var layer: CALayer?
        weak var beauty: ScreenshotBeautifySession?
        weak var source: CGImage?
        var released: Bool { window == nil && canvas == nil && layer == nil && beauty == nil && source == nil }
    }

    private static func screenshots() async throws {
        let start = footprint()
        var peak = start
        for cycle in 0..<15 {
            let lifetime = Lifetime()
            try await editorCycle(cycle, lifetime)
            try await wait("editor, layer, session and source release \(cycle)") {
                lifetime.released && PreviewGradients.entryCount == 0
            }
            let settled = footprint()
            peak = max(peak, settled)
            log("closed \(cycle + 1) footprintMB=\(settled), entries=\(PreviewGradients.entryCount)")
        }
        log("15 releases, startMB=\(start), maxAfterCloseMB=\(peak), finalMB=\(footprint())")
    }

    private static func editorCycle(_ cycle: Int, _ lifetime: Lifetime) async throws {
        let sizes = [(1600, 1000), (1, 1), (16384, 24), (3840, 2160)]
        let size = sizes[cycle % sizes.count]
        let source = try image(size.0, size.1)
        var pinOutput: CGImage?
        let window = ScreenshotEditorWindow(image: source, artwork: nil, initialPanel: .none,
            onAction: { action, output, _ in if case .pin = action { pinOutput = output } }, onClose: { _, _ in })
        defer { window.close() }
        let canvas = window.stressCanvas
        lifetime.window = window
        lifetime.canvas = canvas
        lifetime.beauty = window.stressBeauty
        lifetime.source = source
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        lifetime.layer = canvas.layer
        if cycle == 0 {
            try await annotations(window)
            for i in 0..<20 {
                try await click(L10n.text("美化"), in: window)
                guard window.stressBeauty.isActive == i.isMultiple(of: 2) else { throw StressFailure("Toggle \(i)") }
            }
        }
        try await click(L10n.text("美化"), in: window)
        if cycle < sizes.count {
            try await inspector(window, exhaustive: cycle == 0)
        } else {
            window.stressBeauty.settings.backdrop = .artisticWallpaper(.oceanWave)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        guard PreviewGradients.entryCount > 0 else { throw StressFailure("Cache never populated") }
        if cycle == 0 {
            try await click(L10n.text("贴图置顶"), in: window)
            try await wait("Pin export") { pinOutput != nil }
            guard let pinOutput else { throw StressFailure("Missing pin output") }
            try await pin(pinOutput)
        }
    }

    private static func annotations(_ window: ScreenshotEditorWindow) async throws {
        let canvas = window.stressCanvas
        let session = canvas.session
        func drag(_ index: Int) throws {
            let x = canvas.bounds.width * (0.04 + CGFloat(index % 10) * 0.095)
            let y = canvas.bounds.height * (0.05 + CGFloat(index / 10) * 0.135)
            for (kind, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 12.0), (.leftMouseUp, 24.0)] {
                let point = canvas.convert(CGPoint(x: x + offset, y: y + offset), to: nil)
                guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                else { throw StressFailure("Missing mouse event") }
                switch kind {
                case .leftMouseDown: canvas.mouseDown(with: event)
                case .leftMouseDragged: canvas.mouseDragged(with: event)
                default: canvas.mouseUp(with: event)
                }
            }
        }
        for (index, tool) in ScreenshotAnnotationTool.allCases.enumerated() {
            try await click(tool.title, in: window)
            guard session.tool == tool else { throw StressFailure("Tool \(tool)") }
            try drag(index)
            if tool == .text {
                guard let field = canvas.subviews.compactMap({ $0 as? NSTextView }).first else { throw StressFailure("Text editor") }
                field.insertText("取消", replacementRange: field.selectedRange())
                field.cancelOperation(nil)
                guard !canvas.isEditingText, session.document.annotations.count == index else { throw StressFailure("Text cancel") }
                try drag(index)
                guard let input = canvas.subviews.compactMap({ $0 as? NSTextView }).first else { throw StressFailure("Text retry") }
                input.insertText("B", replacementRange: input.selectedRange())
                input.insertNewline(nil)
            }
            guard session.document.annotations.last?.tool == tool else { throw StressFailure("Draw \(tool)") }
        }
        if session.tool != .stepNumber { try await click(ScreenshotAnnotationTool.stepNumber.title, in: window) }
        for index in session.document.annotations.count..<50 { try drag(index) }
        let saved = session.document.annotations
        guard saved.count == 50 else { throw StressFailure("Expected 50 annotations, got \(saved.count)") }
        for count in (0..<50).reversed() {
            try await click(L10n.text("撤销"), in: window)
            guard session.document.annotations.count == count else { throw StressFailure("Undo \(count)") }
        }
        for _ in 0..<50 { try await click(L10n.text("重做"), in: window) }
        guard session.document.annotations == saved else { throw StressFailure("Redo mismatch") }
        try await click(ScreenshotAnnotationTool.stepNumber.title, in: window)
        guard session.tool == nil else { throw StressFailure("Selection mode") }
        try await click(L10n.text("提取文字"), in: window)
        guard OCRHelperClient.bundledExecutableURL != nil, window.stressBeauty.panelMode == .ocr else { throw StressFailure("OCR did not start") }
        try await click(L10n.text("提取文字"), in: window)
        if case .loading = window.stressOCR.state { throw StressFailure("OCR did not cancel") }
        log("annotation tools=\(ScreenshotAnnotationTool.allCases.count), undo=50 redo=50, OCR closed")
    }
}
