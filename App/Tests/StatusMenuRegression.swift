import AppKit
import LocalStore
import os
import ToolService

/// Uses the actual delegate and AppKit menu tracking callbacks without installing a status item.
@main @MainActor
enum StatusMenuRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated && OnboardingLaunch.pending() == nil)
        let queries = OSAllocatedUnfairLock(initialState: 0)
        let login = LaunchAtLoginModel(query: {
            precondition(!Thread.isMainThread)
            queries.withLock { $0 += 1 }
            return .notRegistered
        }, write: { enabled in
            precondition(!Thread.isMainThread)
            return enabled ? .requiresApproval : .notRegistered
        })
        let delegate = AppDelegate()
        let menu = delegate.makeStatusMenu(model: app, login: login)
        let notepad = delegate.makeNotepadStatusMenu(model: app)
        let actions = delegate.makeSystemActionsStatusMenu()
        precondition(menu.delegate === delegate && notepad.delegate === delegate && actions.delegate === delegate)
        _ = menu.size
        func check(_ menu: NSMenu, _ entries: [(String, String)], table: AppStringsTable = .localizable) {
            precondition(menu.items.count == entries.count)
            for (item, (title, action)) in zip(menu.items, entries) {
                if title.isEmpty {
                    precondition(item.isSeparatorItem)
                    continue
                }
                var strings = table
                if title == "预览欢迎引导" { strings = .onboarding }
                if menu === notepad && title == "隐藏菜单栏图标" { strings = .notepad }
                precondition(item.title == L10n.text(title, table: strings))
                if #available(macOS 27.0, *) { precondition(item.preferredImageVisibility == .hidden) }
                if action.isEmpty {
                    precondition(item.submenu != nil)
                    continue
                }
                precondition(item.action == NSSelectorFromString(action))
                if action == "terminate:" {
                    precondition(item.target == nil)
                } else {
                    precondition(item.target === delegate && delegate.responds(to: item.action!))
                }
            }
        }

        delegate.menuNeedsUpdate(menu)
        var expected = [
            ("打开启动器", "openLauncher"), ("搜索窗口", "openWindowSearch"),
            ("剪贴板历史", "openClipboard"), ("AI 对话", "openAgent"), ("", ""),
            ("记录剪贴板历史", "toggleClipboardRecording"), ("允许 AI 搜索公开网页", "toggleWebSearch"),
            ("主动提醒", "toggleProactiveReminders"), ("AI 审批模式", ""), ("外观", ""),
            ("登录时启动", "toggleLaunchAtLogin:")
        ]
        #if DEBUG
        expected.append(("Design System (设计系统画廊)", "openDesignSystemStorybook"))
        expected += [("预览提醒卡片", "previewReminderBanner"), ("预览欢迎引导", "previewOnboarding")]
        expected.append(("预览未应用推荐快捷键横幅", "toggleShortcutBannerPreview"))
        expected.append(("预览 QuickBU 运营横幅", "toggleQuickBUPreview:"))
        #else
        precondition(!delegate.responds(to: NSSelectorFromString("toggleShortcutBannerPreview")))
        precondition(!delegate.responds(to: NSSelectorFromString("toggleQuickBUPreview:")))
        precondition(!delegate.responds(to: NSSelectorFromString("openDesignSystemStorybook")))
        precondition(!delegate.responds(to: NSSelectorFromString("previewOnboarding")))
        #endif
        expected += [("", ""), ("设置…", "openSettings"), ("", ""), ("退出 Asky", "terminate:")]
        check(menu, expected)
        #if DEBUG
        let quickBUPreview = menu.indexOfItem(withTarget: delegate, andAction: NSSelectorFromString("toggleQuickBUPreview:"))
        let quickBURevision = app.store.settingsRevision
        for state in [true, false] {
            menu.performActionForItem(at: quickBUPreview)
            delegate.menuNeedsUpdate(menu)
            precondition(app.quickBUSetup.quickBUPreviewBanner == state && menu.items[quickBUPreview].state == (state ? .on : .off))
            precondition(app.store.settingsRevision == quickBURevision && !NSApp.isActive)
        }
        let gallery = StorybookWindow.shared
        var requests = 0
        gallery.onWillOpen = { requests += 1 }
        let index = menu.indexOfItem(withTarget: delegate, andAction: NSSelectorFromString("openDesignSystemStorybook"))
        precondition(index >= 0)
        menu.performActionForItem(at: index)
        precondition(requests == 1 && gallery.window == nil && !NSApp.isActive)
        let launcher = LauncherModel(app: app, searchProviders: [])
        launcher.onHide = { preconditionFailure("Gallery should own Launcher dismissal") }
        launcher.execute(StorybookWindow.launcherResult, action: .open)
        precondition(requests == 2 && gallery.window == nil && !NSApp.isActive)
        gallery.onWillOpen = nil

        delegate.configureReopenTest(model: app, launcher: LauncherController(model: launcher),
                                     settings: SettingsWindowController(app: app))
        let preview = menu.indexOfItem(withTarget: delegate, andAction: NSSelectorFromString("toggleShortcutBannerPreview"))
        let revision = app.store.settingsRevision
        var opened = 0
        app.onOpenSettings = { opened += 1 }
        menu.performActionForItem(at: preview)
        delegate.menuNeedsUpdate(menu)
        precondition(opened == 1 && menu.items[preview].state == .on && app.settingsRouter.selectedTab == .shortcuts)
        precondition(app.settingsRouter.shortcutBannerPreview == .active &&
                     app.settingsRouter.highlightTargetID == "apply-recommended-shortcuts")
        menu.performActionForItem(at: preview)
        delegate.menuNeedsUpdate(menu)
        precondition(opened == 1 && menu.items[preview].state == .off && app.settingsRouter.shortcutBannerPreview == .off)
        precondition(app.store.settingsRevision == revision && !NSApp.isActive)
        app.onOpenSettings = nil
        #endif
        let items = menu.items
        let approval = items[8].submenu!
        let appearance = items[9].submenu!
        check(approval, [("自动审批", "selectApprovalMode:"), ("完全访问", "selectApprovalMode:")])
        check(appearance, [("跟随系统", "selectAppearance:"), ("浅色", "selectAppearance:"), ("深色", "selectAppearance:")])
        precondition(approval.items.map { $0.representedObject as? String } == [ApprovalMode.autoReview.rawValue, ApprovalMode.fullAccess.rawValue])
        precondition(appearance.items.map { $0.representedObject as? String } == ["system", "light", "dark"])
        check(actions, [
            ("打开开关面板", "openSystemActionsPanelFromStatusBar"), ("在启动器中搜索系统动作", "openSystemActionsSearchFromStatusBar"),
            ("", ""), ("自定义开关项…", "openSystemActionsSettingsFromStatusBar"), ("隐藏菜单栏图标", "hideSystemActionsStatusItem")
        ], table: .systemActions)
        check(notepad, [
            ("打开记事本", "openNotepadFromStatusBar"), ("新建笔记", "createNoteFromStatusBar"),
            ("搜索笔记", "searchNotesFromStatusBar"), ("", ""), ("设置…", "openNotepadSettingsFromStatusBar"),
            ("隐藏菜单栏图标", "hideNotepadStatusItem")
        ])
        let settings = items[items.count - 3]
        precondition(settings.keyEquivalent == "," && settings.keyEquivalentModifierMask == .command)
        precondition(items.last?.keyEquivalent == "q" && items.last?.keyEquivalentModifierMask == .command)
        for (item, shortcut) in zip(items, [app.preferences.launcherHotKey, app.preferences.windowSearchHotKey,
                                          app.preferences.clipboardHotKey, app.preferences.agentHotKey]) {
            precondition(item.keyEquivalent == shortcut.menuKeyEquivalent && item.keyEquivalentModifierMask == shortcut.modifierFlags)
        }

        precondition(items[10].state == .on)
        login.refresh()
        login.refresh()
        let deadline = ContinuousClock.now + .seconds(5)
        while login.status != .notRegistered && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        precondition(login.status == .notRegistered && queries.withLock { $0 } == 1)
        app.settings.clipboardEnabled = false
        app.settings.webSearchEnabled = false
        app.settings.proactiveReminders = false
        app.settings.approvalMode = .fullAccess
        app.preferences.appearance = "dark"
        app.preferences.hotKeyCode = LauncherActionShortcut.unassignedGlobal.code
        app.preferences.hotKeyLabel = ""
        app.preferences.notepadHotKey = nil
        delegate.menuNeedsUpdate(menu)
        delegate.menuNeedsUpdate(notepad)
        precondition(items[0].keyEquivalent.isEmpty && items[0].keyEquivalentModifierMask.isEmpty)
        precondition(notepad.items[0].keyEquivalent.isEmpty)
        precondition([5, 6, 7, 10].allSatisfy { items[$0].state == .off })
        precondition(approval.items.map(\.state) == [.off, .on])
        precondition(appearance.items.map(\.state) == [.off, .off, .on])

        app.preferences.hotKeyCode = LauncherActionShortcut.copyPath.code
        app.preferences.hotKeyModifiers = LauncherActionShortcut.copyPath.modifiers
        app.preferences.hotKeyLabel = LauncherActionShortcut.copyPath.label
        app.preferences.notepadHotKey = .defaultNotepad
        app.settings.clipboardEnabled = true
        app.settings.webSearchEnabled = nil
        app.settings.proactiveReminders = true
        app.settings.approvalMode = nil
        app.preferences.appearance = "light"
        await withCheckedContinuation { completion in
            login.setEnabled(true) { status, error in
                precondition(error == nil && status == .requiresApproval)
                completion.resume()
            }
            delegate.menuNeedsUpdate(menu)
            precondition(items[10].state == .on)
        }
        delegate.menuNeedsUpdate(menu)
        delegate.menuNeedsUpdate(notepad)
        precondition(items[0].keyEquivalent == "c" && items[0].keyEquivalentModifierMask == [.command, .option])
        precondition(notepad.items[0].keyEquivalent == "n" && notepad.items[0].keyEquivalentModifierMask == .option)
        precondition([5, 6, 7].allSatisfy { items[$0].state == .on })
        precondition(items[10].state == .off)
        precondition(approval.items.map(\.state) == [.on, .off])
        precondition(appearance.items.map(\.state) == [.off, .on, .off])

        func press(_ type: NSEvent.EventType, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        precondition(AppDelegate.statusPressEvents == [.leftMouseDown, .rightMouseDown])
        precondition(!AppDelegate.opensStatusMenu(press(.leftMouseDown)))
        precondition(AppDelegate.opensStatusMenu(press(.leftMouseDown, .control)))
        precondition(AppDelegate.opensStatusMenu(press(.rightMouseDown)))

        let clock = ContinuousClock()
        func measure(_ label: String, limit: Duration, action: () -> Void) {
            let samples = (0..<200).map { _ in clock.measure(action) }.sorted()
            let row = "\(label) n=200, median \(samples[99]), p95 \(samples[189]), max \(samples[199])\n"
            FileHandle.standardOutput.write(Data(row.utf8))
            precondition(samples[189] < limit, "\(label) exceeded \(limit)")
        }
        measure("Build", limit: .milliseconds(5)) {
            _ = delegate.makeStatusMenu(model: app, login: login)
        }
        measure("menuNeedsUpdate", limit: .milliseconds(1)) {
            delegate.menuNeedsUpdate(menu)
        }
        measure("AppKit update and layout", limit: .milliseconds(5)) {
            delegate.menuNeedsUpdate(menu)
            menu.update()
            _ = menu.size
        }
        for critical in [false, true, true, false] {
            delegate.handleMemoryPressure(critical: critical)
            await Task.yield()
            delegate.menuNeedsUpdate(menu)
        }
        precondition(menu.items.elementsEqual(items, by: { $0 === $1 }))
        precondition(items[8].submenu === approval && items[9].submenu === appearance)
        precondition(queries.withLock { $0 } == 1)
        precondition(!NSApp.isActive)
        precondition(Keychain.systemOperationCount == 0)
        print("PASS status menus, shortcuts and four memory pressure notifications, system Keychain operations=0")
    }
}
