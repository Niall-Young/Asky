import AppKit
import Foundation
import ToolService

/// Capture both native panes without activating the app or ordering any window.
@main @MainActor
enum MemoryPagesRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = URL(filePath: ProcessInfo.processInfo.environment["ASKY_MEMORY_SNAPSHOTS"] ?? "build")
        let app = try AppModel(root: root)
        try app.memory.writeSoul(MarkdownMemoryFolder.defaultSoulTemplate(language: "zh-Hans"))
        _ = try app.memory.applyLiveSoulMutation(action: "append", section: "Custom Instructions", content: "称呼我为小林")
        app.refreshMemoryDocuments()
        precondition(app.settings.agentCustomInstructions == "- 称呼我为小林")
        app.settings.agentCustomInstructions = "称呼我为小林，技术问题优先给 Swift 示例"
        precondition(app.memory.readSoul().contains("优先给 Swift 示例"))
        for fact in ["Fact: 我在杭州做产品设计", "Decided: 项目文档统一使用 Markdown",
                     "Prefers: 我喜欢靠窗的座位", "Rule: 改动文件前先核对项目规范"] {
            try app.memory.add(fact)
        }
        try await capture("agent-settings-page", detail: nil, height: 1480, app: app, output: output)
        try await capture("soul-inner-page-populated", detail: .soul, height: 800, app: app, output: output)
        try await capture("memory-inner-page-populated", detail: .memory, height: 800, app: app, output: output)
        try app.memory.saveEditedMemory("", ifMatching: app.memory.read())
        try app.memory.writeSoul("")
        app.refreshMemoryDocuments()
        precondition(app.settings.agentCustomInstructions == nil)
        try await capture("soul-inner-page-empty", detail: .soul, height: 800, app: app, output: output)
        try await capture("memory-inner-page-empty", detail: .memory, height: 800, app: app, output: output)
    }

    static func capture(_ name: String, detail: AgentSettingsDeepLink?, height: CGFloat, app: AppModel, output: URL) async throws {
        let size = NSSize(width: SettingsMetrics.windowWidth, height: height)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 4),
            pixelsHigh: Int(height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = NSSize(width: size.width * 2, height: height)
        for (i, mode) in ["light", "dark"].enumerated() {
            app.preferences.appearance = mode
            app.settingsRouter.selectTab(.agent)
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: i == 0 ? .aqua : .darkAqua)
            window.setContentSize(size)
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(160))
            if let detail {
                precondition(!window.isVisible && !NSApp.isActive)
                app.settingsRouter.navigate(to: .agent(detail))
            }
            try await Task.sleep(for: .milliseconds(480))
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive && app.settingsRouter.selectedTab == .agent)
            let editors = descendants(view).compactMap { $0 as? NSTextView }
            let documents = editors.filter { ["memoryIndexEditor", "soulMarkdownEditor"].contains($0.accessibilityIdentifier()) }
            if let detail {
                let key = detail == .soul ? "soulMarkdownEditor" : "memoryIndexEditor"
                let text = detail == .soul ? app.memory.readSoul() : app.memory.read()
                precondition(documents.count == 1 && documents[0].accessibilityIdentifier() == key, key)
                let editor = documents[0]
                precondition(editor.isEditable && editor.string == text)
                guard let scroll = editor.enclosingScrollView else { fatalError("Missing document scroll view") }
                precondition(scroll.bounds.height >= height - 150 && scroll.bounds.height < height)
                print("PASS \(mode) \(key) only, height \(scroll.bounds.height) pt")
            } else {
                precondition(documents.isEmpty)
                precondition(editors.contains {
                    $0.accessibilityIdentifier() == "agentCustomInstructionsEditor" && $0.string == app.settings.agentCustomInstructions
                })
            }
            let pane = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                pixelsHigh: Int(height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            pane.size = size
            view.cacheDisplay(in: view.bounds, to: pane)
            let rowBytes = pane.pixelsWide * 4
            for row in 0..<pane.pixelsHigh {
                let target = bitmap.bitmapData!.advanced(by: row * bitmap.bytesPerRow + i * rowBytes)
                target.update(from: pane.bitmapData!.advanced(by: row * pane.bytesPerRow), count: rowBytes)
            }
            if let detail, i == 1, documents[0].string.isEmpty {
                let other = detail == .soul ? app.memory.read() : app.memory.readSoul()
                let editor = documents[0]
                editor.string = "临时校验文本"
                editor.didChangeText()
                try await Task.sleep(for: .milliseconds(700))
                precondition((detail == .soul ? app.memory.readSoul() : app.memory.read()).contains("临时校验文本"))
                precondition((detail == .soul ? app.memory.read() : app.memory.readSoul()) == other)
                editor.string = ""
                editor.didChangeText()
                try await Task.sleep(for: .milliseconds(700))
                precondition((detail == .soul ? app.memory.readSoul() : app.memory.read()).isEmpty)
            }
        }
        let file = output.appendingPathComponent(name + "-light-dark@2x.png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: file)
        print("PASS \(file.lastPathComponent) \(bitmap.pixelsWide) x \(bitmap.pixelsHigh)")
    }

    static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
}
