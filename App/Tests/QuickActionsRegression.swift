import AppKit
import AgentHost
import CloudSync
import Contracts
import LocalStore
import SwiftUI

@main @MainActor
enum QuickActionsRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        if CommandLine.arguments.contains("--offscreen") {
            precondition(!NSApp.isActive && Keychain().isIsolated)
            _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                       object: NSApp, queue: .main) { _ in
                preconditionFailure("Offscreen feedback test activated the application")
            }
        }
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
        precondition(app.keychain.isIsolated)
        let item = QuickAction(name: "邮件润色", prompt: "Preserve names.\nUse a friendly tone.", alias: "testmail",
                               shortcut: .init(code: 9, modifiers: 4352, label: "⌃⌘ V"), profileID: "override", modelName: "specific")
        app.preferences.quickActions.profileID = "shared"
        var archived = item
        archived.enabled = false
        app.preferences.quickActions.actions[0].enabled = false
        app.preferences.quickActions.actions.append(archived)
        let reopened = try AppModel(root: root)
        let settings = reopened.preferences.quickActions
        precondition(settings.active("grammar")?.enabled == true)
        precondition(settings.active(item.id) == item)
        precondition(settings.modelChoice(for: item) == ModelChoiceID(profileID: "override", modelName: "specific"))
        precondition(settings.modelChoice(for: summary) == ModelChoiceID(profileID: "shared", modelName: nil))
        precondition(reopened.commandCoordinator.quickActionAliasProblem("TESTMAIL", excluding: item.id) == nil)
        precondition(reopened.commandCoordinator.quickActionAliasProblem("TESTMAIL", excluding: summary.id) == nil)
        precondition(reopened.commandCoordinator.quicklinkKeywordProblem("testmail", excludingQuicklinkID: UUID()) == nil)
        precondition(reopened.shortcutCoordinator.conflictMessage(for: .global(.agent), code: 9, modifiers: 4352) != nil)
        precondition(SettingsSidebarGroup.intelligence.tabs.contains(.quickActions))
        reopened.settingsRouter.navigate(legacyTabID: "quickActions")
        precondition(reopened.settingsRouter.selectedTab == .quickActions)
        precondition(SettingsSearchIndex.search(item.name, app: reopened).contains { $0.destination == .tab(.quickActions) })
        let data = try ConfigurationBackupService.exportData(from: reopened, sections: [.agent])
        let backup = try ConfigurationBackupCodec.decodeAndValidate(data)
        precondition(backup.preferences.quickActions == settings)
        let launcher = LauncherModel(app: reopened, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                     clipboardTextProvider: { "" })
        launcher.query = "TESTMAIL"
        precondition(launcher.results.first?.target.identifier == item.id)
        launcher.query = "youjianrunse"
        precondition(launcher.results.contains { $0.target.identifier == item.id })
        reopened.preferences.quickActions.delete(item.id)
        launcher.query = item.name
        precondition(!launcher.results.contains { $0.target.identifier == item.id })
        try await checkRecovery(reopened)
        try await checkDeletion(reopened, launcher, root: root)
        reopened.preferences.quickActions.enabled = false
        launcher.query = "快速操作"
        precondition(!launcher.results.contains { $0.target.kind == "quick-action" })
        try checkKeyboard()
        checkDiff()
        try checkBubbles()
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("Quick Actions regression passed, isActive=false, system Keychain operations=0")
    }

    private final class Selection: QuickActionSelection {
        var text = "Original"
        let canReplace = true
        var keepFocused: NSRunningApplication? { nil }
        func replace(with result: String) async -> Bool { text = result; return true }
    }

    private static func checkOutput(_ app: AppModel, replace: Bool) async throws {
        let action = app.preferences.quickActions.active("rewrite")!
        let selection = Selection()
        let client = NativeModelClient(transport: { _, _ in NativeCompletion(text: "Rewritten") })
        let runner = app.quickActionRunner
        defer { runner.dismiss() }
        runner.runOffscreen(action, selection: selection, app: app, client: client) {
            precondition(!$0.isVisible && !$0.isKeyWindow)
        }
        for _ in 0..<200 where runner.running { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!runner.running && runner.message.isEmpty)
        precondition(selection.text == (replace ? "Rewritten" : "Original"))
        precondition(replace ? !runner.isActive : runner.result == "Rewritten")
    }

    private static func checkRecovery(_ app: AppModel) async throws {
        let runner = app.quickActionRunner
        let initial = SurfaceCompatibility.state.liquidGlassEnabled
        defer {
            runner.dismiss()
            SurfaceCompatibility.state.liquidGlassEnabled = initial
        }
        for glass in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = glass
            var mounted: QuickActionPanel?
            let client = NativeModelClient(transport: { _, _ in NativeCompletion(text: "") })
            runner.runOffscreen(QuickAction(preset: .rewrite), selection: Selection(), app: app, client: client) {
                mounted = $0
            }
            guard let panel = mounted else { preconditionFailure("No quick action panel") }
            for _ in 0..<2 {
                precondition(runner.running && runner.message.isEmpty)
                for _ in 0..<200 {
                    panel.contentView?.layoutSubtreeIfNeeded()
                    if !runner.running && panel.frame.height > 40 { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let metrics = "quick recovery glass=\(glass) size=\(panel.frame.size)"
                precondition(!runner.message.isEmpty && runner.keyboard.actions == [.quickRetry, .settings], metrics)
                precondition(panel.frame.height > 40 && panel.frame.width == 380, metrics)
                precondition(panel.contentView?.layer?.cornerRadius == 16 && panel.contentView?.layer?.cornerCurve == .continuous, metrics)
                precondition(!NSApp.isActive && !panel.isVisible && !panel.isKeyWindow && Keychain.systemOperationCount == 0)
                print("PASS", metrics)
                runner.perform(.quickRetry)
            }
            runner.dismiss()
        }
    }

    private static func checkDeletion(_ app: AppModel, _ model: LauncherModel, root: URL) async throws {
        let key = LauncherActionShortcut(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        app.preferences.quickActions.update("grammar") { $0.shortcut = key }
        try await checkOutput(app, replace: false)
        let rewrite = QuickActionForm(app.preferences.quickActions.active("rewrite"))
        model.activeForm = .quickAction(rewrite)
        rewrite.draft.replace = true
        rewrite.submit(model)
        try await checkOutput(app, replace: true)
        let stale = QuickActionForm(app.preferences.quickActions.active("grammar"))
        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: LauncherController(model: model),
                                               performWindowCommand: { _ in preconditionFailure() })
        func binding() -> LauncherActionShortcut? {
            HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.quickAction("grammar")]
        }
        model.query = "quick actions"
        guard let result = model.results.first(where: { $0.target.identifier == "grammar" }),
              let link = model.commandLink(for: result), await dispatcher.resolve(link) != nil else {
            fatalError("Missing preset or command link")
        }
        precondition(binding() == key)
        app.onQuickActionsChange = { [weak model] in model?.update() }
        app.preferences.quickActions.delete("grammar")
        precondition(!model.results.contains { $0.target == result.target })
        precondition(binding() == nil && model.commandLink(for: result) == nil)
        let removed = await dispatcher.resolve(link)
        precondition(removed == nil)
        model.activeForm = .quickAction(stale)
        stale.submit(model)
        let restarted = try AppModel(root: root)
        precondition(restarted.preferences.quickActions.active("grammar") == nil)
        precondition(restarted.preferences.quickActions.active("rewrite")?.replacesSelection == true)
        let data = try ConfigurationBackupService.exportData(from: restarted, sections: [.agent])
        let backup = try ConfigurationBackupCodec.decodeAndValidate(data)
        let other = try AppModel(root: root.appending(path: "other"))
        for mode in [ConfigurationImportMode.merge, .replace] {
            other.preferences.quickActions = QuickActionSettings()
            _ = try ConfigurationBackupService.applyImport(backup, mode: mode, into: other)
            precondition(other.preferences.quickActions == restarted.preferences.quickActions)
        }
        let exported = await AppSettingsSyncBridge(app: restarted).exportWhitelistedSettings()!
        let payload = try JSONDecoder().decode(SyncedGeneralSettingsPayload.self, from: JSONEncoder().encode(exported))
        other.preferences.quickActions = QuickActionSettings()
        other.preferences.quickActions.update("rewrite") { $0.prompt = "Local instructions" }
        let bridge = AppSettingsSyncBridge(app: other)
        try await bridge.applyWhitelistedSettings(payload)
        precondition(other.preferences.quickActions.active("grammar") == nil)
        precondition(other.preferences.quickActions.active("rewrite")?.replacesSelection == true)
        precondition(other.preferences.quickActions.active("rewrite")?.prompt == "Local instructions")
        for item in restarted.preferences.quickActions.actions { restarted.preferences.quickActions.delete(item.id) }
        let empty = try AppModel(root: root)
        precondition(empty.preferences.quickActions.actions.isEmpty)
        print("PASS preset deletion, stale editor, search, shortcut, deep link, restart, backup and iCloud bridge")
    }

    private static func checkKeyboard() throws {
        func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                             isARepeat: repeated, keyCode: code)!
        }
        var preferences = SettingsPreferences()
        func preview() -> QuickActionKeyboard {
            QuickActionKeyboard(preferences: preferences, compare: true, retry: true,
                                settings: false, copy: true, insertion: .ready)
        }
        let keys = preview()
        precondition(keys.intent(for: event(36), focused: nil) == .invoke(.quickInsert))
        precondition(keys.intent(for: event(76), focused: nil) == .invoke(.quickInsert))
        precondition(keys.intent(for: event(36, repeated: true), focused: nil) == .consume)
        precondition(keys.intent(for: event(8, .command), focused: nil) == .invoke(.quickCopy))
        precondition(keys.intent(for: event(2, .command), focused: nil) == .invoke(.quickCompare))
        precondition(keys.intent(for: event(15, .command), focused: nil) == .invoke(.quickRetry))
        precondition(keys.intent(for: event(53), focused: .quickRetry) == .invoke(.quickEscape))
        precondition(keys.intent(for: event(48), focused: .quickRetry) == .focus(.quickCopy))
        precondition(keys.intent(for: event(48), focused: .quickInsert) == .focus(.quickCompare))
        precondition(keys.intent(for: event(48, .shift), focused: .quickCompare) == .focus(.quickInsert))
        precondition(keys.intent(for: event(123), focused: .quickInsert) == .focus(.quickCopy))
        precondition(keys.intent(for: event(124), focused: .quickCopy) == .focus(.quickInsert))
        precondition(keys.intent(for: event(36), focused: .quickCopy) == .invoke(.quickCopy))
        precondition(keys.intent(for: event(49), focused: .quickCompare) == .invoke(.quickCompare))
        precondition(keys.intent(for: event(121), focused: nil) == .scroll(121))
        precondition(keys.intent(for: event(8, [.command, .option]), focused: nil) == nil)
        let loading = QuickActionKeyboard(preferences: preferences, compare: false, retry: false,
                                          settings: false, copy: false, insertion: .unavailable)
        precondition(loading.intent(for: event(36), focused: nil) == .consume)
        precondition(loading.intent(for: event(53), focused: nil) == .invoke(.quickEscape))
        precondition(loading.actions.isEmpty)
        precondition(loading.intent(for: event(48), focused: nil) == .consume)
        precondition(loading.intent(for: event(53, repeated: true), focused: nil) == .consume)
        let streaming = QuickActionKeyboard(preferences: preferences, compare: false, retry: false,
                                            settings: false, copy: false, insertion: .streaming)
        precondition(streaming.actions.isEmpty)
        precondition(streaming.intent(for: event(36), focused: nil) == .insertWhenReady)
        precondition(streaming.intent(for: event(76), focused: nil) == .insertWhenReady)
        precondition(streaming.intent(for: event(36, repeated: true), focused: nil) == .consume)
        precondition(streaming.intent(for: event(53), focused: nil) == .invoke(.quickEscape))
        let failed = QuickActionKeyboard(preferences: preferences, compare: false, retry: true,
                                         settings: false, copy: true, insertion: .failed)
        precondition(failed.intent(for: event(36), focused: nil) == .consume)
        precondition(failed.intent(for: event(8, .command), focused: nil) == .invoke(.quickCopy))
        let permission = QuickActionKeyboard(preferences: preferences, compare: false, retry: false,
                                             settings: true, copy: false, insertion: .unavailable)
        precondition(permission.intent(for: event(48), focused: nil) == .focus(.settings))
        precondition(permission.intent(for: event(53), focused: .settings) == .invoke(.quickEscape))
        let summary = QuickActionKeyboard(preferences: preferences, compare: false, retry: true,
                                          settings: false, copy: true, insertion: .unavailable)
        precondition(summary.intent(for: event(36), focused: nil) == .invoke(.quickCopy))
        let error = QuickActionKeyboard(preferences: preferences, compare: false, retry: true,
                                        settings: true, copy: false, insertion: .unavailable)
        precondition(error.intent(for: event(43, .command), focused: nil) == .invoke(.settings))
        precondition(error.intent(for: event(124), focused: .settings) == .focus(.quickRetry))
        precondition(!preferences.setShortcut(.quickCompare, preferences.shortcut(.quickCopy)))
        precondition(!preferences.setShortcut(.quickCopy, preferences.shortcut(.enterFolder)))
        precondition(preferences.setShortcut(.quickCopy, .init(code: 38, modifiers: 256, label: "⌘ J")))
        let restored = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(preferences))
        precondition(restored.shortcut(.quickCopy) == preferences.shortcut(.quickCopy))
        precondition(preview().intent(for: event(38, .command), focused: nil) == .invoke(.quickCopy))
        precondition(preview().intent(for: event(8, .command), focused: nil) == nil)
        precondition(preferences.setShortcut(.quickInsert, .init(code: 36, modifiers: 256, label: "⌘ ↵")))
        precondition(preview().intent(for: event(36), focused: nil) == .consume)
        precondition(preview().intent(for: event(36, .command), focused: nil) == .invoke(.quickInsert))
        let panel = QuickActionPanel()
        var invoked: [QuickActionKeyboard.Intent] = []
        panel.handle = { event in
            guard let intent = keys.intent(for: event, focused: nil) else { return false }
            invoked.append(intent)
            return true
        }
        panel.sendEvent(event(36))
        precondition(panel.performKeyEquivalent(with: event(8, .command)))
        precondition(invoked == [.invoke(.quickInsert), .invoke(.quickCopy)])
        invoked.removeAll()
        let release = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 36)!
        precondition(!panel.routeEditorKey(release))
        precondition(panel.routeEditorKey(event(36)))
        precondition(panel.routeEditorKey(event(36, repeated: true)))
        precondition(invoked.isEmpty)
        precondition(panel.routeEditorKey(release))
        precondition(invoked == [.invoke(.quickInsert)])
        var blurred = false
        panel.onBlur = { blurred = true }
        for code: UInt16 in [36, 76] {
            for flags: NSEvent.ModifierFlags in [.shift, .command, .option, .control, [.command, .shift]] {
                blurred = false
                precondition(!panel.routeEditorKey(event(code, flags)) && blurred)
                precondition(!panel.routeEditorKey(release))
                precondition(invoked == [.invoke(.quickInsert)])
            }
        }
        blurred = false
        precondition(!panel.routeEditorKey(event(0)) && blurred)

        let remapped = preview()
        panel.handle = { event in
            guard let intent = remapped.intent(for: event, focused: nil) else { return false }
            invoked.append(intent)
            return true
        }
        invoked.removeAll()
        blurred = false
        precondition(panel.routeEditorKey(event(36, .command)))
        precondition(!blurred && invoked == [.invoke(.quickInsert)])
        precondition(!panel.routeEditorKey(release) && invoked.count == 1)
        precondition(!panel.routeEditorKey(event(36, .shift)) && blurred)
        precondition(!panel.isVisible && !panel.isKeyWindow)
    }

    private static func checkDiff() {
        for (before, after) in [("今天 今天下雨", "今天下雨。"), ("a🍎b\n文字", "a🍏b\n新文字"),
                                ("first", "last"), ("ab", "abc"), ("abc", "ab")] {
            let runs = QuickActionDiff(before: before, after: after)!.runs
            precondition(runs.filter { $0.kind != .insertion }.map(\.text).joined() == before)
            precondition(runs.filter { $0.kind != .deletion }.map(\.text).joined() == after)
        }
        precondition(QuickActionDiff(before: "一样", after: "一样") == nil)
        precondition(QuickActionDiff(before: String(repeating: "a", count: 3000), after: "b")?.inlineByDefault == false)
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
            ("settings", "", L10n.text("请检查 Apple 翻译的语言包或切换到 AI 模型", table: .quickActions), false),
            ("streaming", "这段文字", "", true),
            ("short", "GPT 模型真不错", "", false),
            ("wrapped", String(repeating: "这段文字会自动换行。", count: 4), "", false),
            ("diff", "模型下方的信息并不重要，保留模型名称就够了。\n这部分交互需要做较大的调整。", "", false),
            ("copyOnly", "总结内容", "", false),
            ("long", String(repeating: "这是一段长文字，用来检查气泡高度。\n", count: 30), "", false)
        ]
        for (name, result, message, running) in samples {
            let changes = name == "diff" ? QuickActionDiff(
                before: "模型下面的信息没什么用，保留模型名称就可以了。\n这部分交互要大改一下。", after: result) : nil
            let keys = QuickActionKeyboard(preferences: SettingsPreferences(), compare: changes != nil,
                                            retry: !running && !result.isEmpty || name == "settings",
                                            settings: name == "settings", copy: !running && !result.isEmpty,
                                            insertion: ["short", "wrapped", "long", "diff"].contains(name) ? .ready : .unavailable)
            let bubble = QuickActionBubble(runner: runner, action: name == "diff" ? QuickAction(preset: .rewrite) : action,
                                           result: result, message: message, running: running, keyboard: keys,
                                           changes: changes, comparing: changes != nil,
                                           focused: name == "long" ? .quickCopy : nil)
            let size = QuickActionBubble.fittingSize(of: bubble)
            let ideal = NSHostingController(rootView: bubble).sizeThatFits(in: visible.size)
            precondition(size.width >= ideal.width && size.height >= 40 && size.height < 320)
            if !result.isEmpty { precondition(size.width == 380 && ideal.width == size.width) }
            if name == "loading" { precondition((60...61).contains(size.width) && size.height == 40) }
            if name == "empty" {
                let text = DSLabel(message).dsTextStyle(.feedback).fixedSize()
                let textSize = SurfacePanel.fittingSize(of: text, maxWidth: visible.width)
                precondition(abs(size.width - textSize.width - 58) <= 1 && size.height == 40)
            }
            if name == "settings" {
                let fromLoading = NSHostingController(rootView: bubble).sizeThatFits(in: CGSize(width: 60, height: 40))
                precondition(size.width <= 380 && size.height >= 74 && fromLoading.height == ideal.height,
                             "Quick settings fitted=\(size) ideal=\(ideal) fromLoading=\(fromLoading)")
            }
            if name == "short" { precondition(size.height < 140) }
            if name == "wrapped" { precondition((140...180).contains(size.height)) }
            if name == "long" { precondition(size.height > 200) }
            let above = QuickActionBubble.frame(size: size, anchor: selection, visible: visible)
            let below = QuickActionBubble.frame(size: size, anchor: top, visible: visible)
            precondition(visible.contains(above) && above.minY > selection.maxY)
            precondition(visible.contains(below) && below.maxY < top.minY)
            if name == "loading", let main = NSScreen.main {
                let zeroWidthAnchor = NSRect(x: main.frame.midX, y: main.frame.midY, width: 0, height: 18)
                precondition(QuickActionBubble.screen(for: zeroWidthAnchor) === main)
                let offscreen = NSRect(x: 999_999, y: 999_999, width: 10, height: 10)
                precondition(QuickActionBubble.screen(for: offscreen) == nil)
            }
            let panel = QuickActionPanel()
            let corners = QuickActionBubble.corners(size: size, result: result)
            panel.setSurface(bubble, size: size, cornerRadius: corners.radius, circular: corners.circular)
            if name == "settings" {
                precondition(panel.contentView?.layer?.cornerCurve == .continuous && corners.radius == 16)
            }
            precondition(panel.canBecomeKey && panel.styleMask.contains(.nonactivatingPanel))
            precondition(!panel.styleMask.contains(.titled) && !panel.isVisible)
            if #available(macOS 26, *), WindowSurface.usesNativeGlass {
                precondition(panel.contentView is NSGlassEffectView)
            }
            if name == "short" && !CommandLine.arguments.contains("--offscreen") {
                let compensated = QuickActionBubble(runner: runner, action: action, result: result, message: message,
                                                    running: running, keyboard: keys, matchesActiveAppearance: true)
                precondition(QuickActionBubble.fittingSize(of: compensated) == size)
                var synced: [Bool] = []
                panel.onActiveAppearanceChange = { synced.append($0) }
                panel.show(keepingFocusOn: nil)
                precondition(panel.isKeyWindow != panel.matchesActiveAppearance)
                if !panel.isKeyWindow {
                    precondition(synced.last == true)
                    SurfaceCompatibility.state.liquidGlassEnabled = false
                    precondition(panel.matchesActiveAppearance)
                    SurfaceCompatibility.state.liquidGlassEnabled = true
                    precondition(panel.matchesActiveAppearance)
                }
                panel.becomeKey()
                precondition(!panel.matchesActiveAppearance && synced.last == false)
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
            if name == "long" {
                func findScroll(_ view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView { return scroll }
                    for child in view.subviews {
                        if let scroll = findScroll(child) { return scroll }
                    }
                    return nil
                }
                panel.contentView?.layoutSubtreeIfNeeded()
                let clip = findScroll(panel.contentView!)!.contentView
                let start = clip.bounds.minY
                panel.scroll(121)
                precondition(clip.bounds.minY != start)
                panel.scroll(115)
                precondition(clip.bounds.minY == start)
            }
            panel.remove()
        }
    }
}
