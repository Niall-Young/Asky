import AppKit
import Contracts
import SwiftUI

@main @MainActor
enum QuickActionsRegression {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacy.quickActions.actions.compactMap(\.preset) == QuickAction.Preset.allCases)
        precondition(legacy.quickActions.actions.allSatisfy { $0.shortcut == nil })
        precondition(legacy.quickActions.actions.filter(\.replacesSelection).map(\.preset) == [.grammar])
        var summary = legacy.quickActions.actions.last!
        summary.replace = true
        precondition(!summary.replacesSelection)
        precondition(!QuickAction(name: "x", prompt: "  ").isValid)

        let app = try AppModel(root: root)
        let item = QuickAction(name: "邮件润色", prompt: "Preserve names.\nUse a friendly tone.", alias: "testmail",
                               shortcut: .init(code: 9, modifiers: 4352, label: "⌃⌘ V"), profileID: "override")
        app.preferences.quickActions.profileID = "shared"
        app.preferences.quickActions.actions.append(item)
        let reopened = try AppModel(root: root)
        let settings = reopened.preferences.quickActions
        precondition(settings.active(item.id) == item)
        precondition(settings.modelID(for: item) == "override")
        precondition(settings.modelID(for: summary) == "shared")
        precondition(reopened.commandCoordinator.quickActionAliasProblem("TESTMAIL", excluding: item.id) == nil)
        precondition(reopened.commandCoordinator.quickActionAliasProblem("TESTMAIL", excluding: summary.id) != nil)
        precondition(reopened.commandCoordinator.quicklinkKeywordProblem("testmail", excludingQuicklinkID: UUID()) != nil)
        precondition(reopened.shortcutCoordinator.conflictMessage(for: .global(.agent), code: 9, modifiers: 4352) != nil)
        precondition(SettingsSidebarGroup.intelligence.tabs.contains(.quickActions))
        reopened.settingsRouter.navigate(legacyTabID: "quickActions")
        precondition(reopened.settingsRouter.selectedTab == .quickActions)
        precondition(SettingsSearchIndex.search(item.name, app: reopened).contains { $0.destination == .tab(.quickActions) })
        let data = try ConfigurationBackupService.exportData(from: reopened, sections: [.agent])
        let backup = try ConfigurationBackupCodec.decodeAndValidate(data)
        precondition(backup.preferences.quickActions == settings)
        let launcher = LauncherModel(app: reopened, searchProviders: [], chromeBookmarkAccessAllowed: false)
        launcher.query = "TESTMAIL"
        precondition(launcher.results.first?.target.identifier == item.id)
        launcher.query = "youjianrunse"
        precondition(launcher.results.contains { $0.target.identifier == item.id })
        reopened.preferences.quickActions.actions.removeLast()
        launcher.query = item.name
        precondition(!launcher.results.contains { $0.target.identifier == item.id })
        reopened.preferences.quickActions.enabled = false
        launcher.query = "快速操作"
        precondition(!launcher.results.contains { $0.target.kind == "quick-action" })
        try checkBubbles()
        print("Quick Actions regression passed")
    }

    private static func checkBubbles() throws {
        let runner = QuickActionRunner()
        let action = QuickAction(preset: .grammar)
        let visible = NSRect(x: -1280, y: 60, width: 1280, height: 740)
        let selection = NSRect(x: -1200, y: 100, width: 500, height: 20)
        let top = NSRect(x: -60, y: 750, width: 30, height: 20)
        let samples = [
            ("loading", "", "", true),
            ("empty", "", "未读取到选中文本", false),
            ("settings", "", "请检查 Apple 翻译的语言包或切换到 AI 模型", false),
            ("streaming", "这段文字", "", true),
            ("short", "这段文字已修正。", "", false),
            ("copyOnly", "总结内容", "", false),
            ("long", String(repeating: "这是一段长文字，用来检查气泡高度。\n", count: 30), "", false)
        ]
        for (name, result, message, running) in samples {
            let bubble = QuickActionBubble(runner: runner, action: action, result: result, message: message,
                                           running: running, retry: !running && !result.isEmpty || name == "settings",
                                           settings: name == "settings", replace: name == "short" || name == "long")
            let size = SurfacePanel.fittingSize(of: bubble, maxWidth: 400)
            precondition(size.width <= 400 && size.height >= 40 && size.height < 270)
            if name == "loading" { precondition((60...61).contains(size.width) && size.height == 40) }
            if name == "empty" { precondition(size.width < 250 && size.height == 40) }
            if name == "short" { precondition(size.height < 100) }
            if name == "long" { precondition(size.height > 160) }
            let above = QuickActionBubble.frame(size: size, anchor: selection, visible: visible)
            let below = QuickActionBubble.frame(size: size, anchor: top, visible: visible)
            precondition(visible.contains(above) && above.minY > selection.maxY)
            precondition(visible.contains(below) && below.maxY < top.minY)
            let panel = SurfacePanel()
            panel.setSurface(bubble, size: size, cornerRadius: QuickActionBubble.radius)
            precondition(!panel.canBecomeKey && !panel.styleMask.contains(.titled) && !panel.isVisible)
            if #available(macOS 26, *), WindowSurface.usesNativeGlass {
                precondition(panel.contentView is NSGlassEffectView)
            }
            if let directory = ProcessInfo.processInfo.environment["ASKY_BUBBLE_SNAPSHOTS"],
               let view = panel.contentView {
                for style in [NSAppearance.Name.aqua, .darkAqua] {
                    panel.appearance = NSAppearance(named: style)
                    view.layoutSubtreeIfNeeded()
                    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let file = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(style.rawValue).png")
                    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
                }
            }
            panel.remove()
        }
    }
}
