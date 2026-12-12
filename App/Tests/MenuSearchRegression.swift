import AppKit
import Carbon.HIToolbox
import Contracts
import os
import Search
import ToolService

@main @MainActor
private enum MenuSearchRegression {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await check()
                print("PASS: menu search entry, custom trigger, disable, hotkey conflicts, permission guidance, pinyin/path filter, execution, cancellation")
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value {
            throw NSError(domain: "MenuSearchRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func waitUntil(_ condition: () -> Bool, timeoutMs: Int = 2000) async throws {
        let steps = max(1, timeoutMs / 25)
        for _ in 0..<steps {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw NSError(domain: "MenuSearchRegression", code: 2, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for condition"])
    }

    private static func check() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Asky-menu-search-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)

        // 1. Trigger discovery, Return entry, Backspace exit, Space entry, and Chinese/Pinyin discovery.
        model.menuAccessibilityChecker = { false }
        model.inputText = "menu"
        guard let command = model.results.first(where: { $0.target.kind == "search-command" && $0.target.identifier == "menuItems" }) else {
            throw NSError(domain: "MenuSearchRegression", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing menuItems command"])
        }
        try require(model.results.first == command, "Exact `menu` trigger must rank menuItems first")
        model.execute(command, action: command.primaryAction)
        try require(model.filter == .menuItems && model.isMenuSearch && model.hasScope && model.inputText.isEmpty,
                    "Return on menu command must enter .menuItems scope")
        try require(model.backspaceOnEmptyInput() && model.filter == .all && !model.hasScope,
                    "Backspace on empty menu scope must return to root")

        model.inputText = "menu export"
        try require(model.filter == .menuItems && model.inputText == "export", "Space after `menu` must enter scope and preserve query")
        model.reset()

        model.inputText = "搜索应用菜单"
        try require(model.results.first?.target == TargetRef(kind: "search-command", identifier: "menuItems"),
                    "Chinese command name must discover menuItems")
        model.reset()

        // 2. Custom trigger word, conflict check, reset, and disable toggle.
        let saveResult = app.commandCoordinator.saveLauncherKeyword("mbar", for: "menuItems")
        try require(saveResult == .success("mbar"), "Custom trigger save must succeed")
        try require(app.commandCoordinator.launcherKeywordProblem("mbar", excludingCommandID: "ai") != nil,
                    "Custom trigger must participate in conflict checks")
        model.inputText = "mbar pdf"
        try require(model.filter == .menuItems && model.inputText == "pdf", "Custom trigger must enter menu search")
        model.reset()
        model.inputText = "menu pdf"
        try require(model.filter == .all, "Default trigger must stop entering menu search once customized")
        model.reset()
        _ = app.commandCoordinator.resetLauncherKeyword(for: "menuItems")
        try require(app.commandKeyword("menuItems") == "menu", "Reset must restore default `menu` keyword")

        app.preferences.disabledSearchCommands.insert("menuItems")
        model.inputText = "menu pdf"
        try require(model.filter == .all, "Disabled menu search command must not consume trigger")
        app.preferences.disabledSearchCommands.remove("menuItems")
        model.reset()

        // 3. Optional global hotkey defaults to nil and enforces conflict checks.
        try require(app.preferences.menuSearchHotKey == nil, "menuSearchHotKey must default to nil")
        app.onMenuSearchHotKeyChange = { _, _ in true }
        app.onMenuSearchHotKeyClear = {}
        let conflictWithLauncher = app.shortcutCoordinator.applyMenuSearchHotKey(
            code: app.preferences.hotKeyCode,
            modifiers: app.preferences.hotKeyModifiers,
            label: app.preferences.hotKeyLabel
        )
        if case .accepted = conflictWithLauncher {
            try require(false, "menuSearchHotKey must reject conflict with launcher global hotkey")
        }
        let applyOK = app.shortcutCoordinator.applyMenuSearchHotKey(
            code: UInt32(kVK_ANSI_M),
            modifiers: UInt32(controlKey | shiftKey),
            label: "⌃⇧ M"
        )
        try require(applyOK == .accepted && app.preferences.menuSearchHotKey?.label == "⌃⇧ M",
                    "Non-conflicting menuSearchHotKey must be saved")
        var localPrefs = app.preferences
        try require(!localPrefs.setShortcut(.launcherMore, app.preferences.menuSearchHotKey!),
                    "Local shortcut must reject conflict with menuSearchHotKey")
        app.shortcutCoordinator.clearMenuSearchHotKey()
        try require(app.preferences.menuSearchHotKey == nil, "clearMenuSearchHotKey must clear binding")

        // 4. Missing Accessibility permission displays actionable row opening Settings > Permissions.
        var openedSettings = false
        var hidLauncher = false
        app.onOpenSettings = { openedSettings = true }
        model.onHide = { hidLauncher = true }
        model.menuAccessibilityChecker = { false }
        model.setFilter(.menuItems, query: "")
        try require(model.results.count == 1 && model.results[0].target.kind == "application-menu-permission",
                    "Missing Accessibility permission must present permission prompt row")
        try require(model.primaryLauncherAction?.title == "前往系统权限",
                    "Permission row primary action must offer opening System Permissions")
        model.submit(.executeSelection)
        try require(hidLauncher && openedSettings && app.settingsRouter.selectedTab == .permissions,
                    "Return on permission row must hide launcher and open Settings > Permissions")
        model.reset()

        // 5. Async snapshot loading, Pinyin/path filtering, shortcut badges, and execution.
        let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier ?? 1
        let fixtureEntries = [
            ApplicationMenuSnapshot.Entry(
                id: "export-pdf",
                title: "导出为 PDF…",
                path: ["文件", "导出"],
                shortcut: "⇧⌘E",
                applicationName: "Preview",
                applicationPath: "/System/Applications/Preview.app",
                processIdentifier: finderPID
            ),
            ApplicationMenuSnapshot.Entry(
                id: "hide-sidebar",
                title: "隐藏侧边栏",
                path: ["显示"],
                shortcut: "⌥⌘S",
                applicationName: "Preview",
                applicationPath: "/System/Applications/Preview.app",
                processIdentifier: finderPID
            ),
        ]
        let fixtureSnapshot = ApplicationMenuSnapshot(
            applicationName: "Preview",
            applicationPath: "/System/Applications/Preview.app",
            processIdentifier: finderPID,
            entries: fixtureEntries
        )

        var executedID: String?
        hidLauncher = false
        model.onHide = { hidLauncher = true }
        model.menuAccessibilityChecker = { true }
        model.recordBehindLauncherTarget(ownWindow: nil, externalPID: finderPID)
        model.menuSnapshotLoader = { _ in
            try await Task.sleep(for: .milliseconds(30))
            return fixtureSnapshot
        }
        model.menuItemExecutor = { id, _ in
            executedID = id
        }

        model.setFilter(.menuItems, query: "")
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        try require(model.isMenuSearchBrowsing, "Empty query must be in menu browsing mode")
        let export = model.results[0], view = model.results[1]
        try require(LauncherResultListView.menuHeader(for: export, after: nil) == "文件 › 导出",
                    "Browsing must show the full submenu path in its header")
        let sameMenu = ApplicationMenuSnapshot.results(from: [
            .init(id: "png", title: "PNG", path: ["文件", "导出"]),
            .init(id: "open", title: "打开", path: ["文件"]),
        ], query: "")
        try require(LauncherResultListView.menuHeader(for: sameMenu[0], after: export) == nil,
                    "Adjacent commands from the same submenu must share a header")
        try require(LauncherResultListView.menuHeader(for: sameMenu[1], after: sameMenu[0]) == "文件",
                    "Returning from a submenu must restore the parent header")
        try require(LauncherResultListView.menuHeader(for: view, after: export) == "显示",
                    "Switching menus must start a new header")

        let cut = MenuItemResultRow.symbol(title: "剪切", path: "编辑", shortcut: "⌘X")
        try require(cut == "scissors" && MingCute.hasSymbol(cut), "Cut must use the bundled scissors glyph")
        let positions = ["左侧", "右侧", "顶部", "底部", "左上", "右上", "左下", "右下"].map {
            MenuItemResultRow.symbol(title: $0, path: "窗口 › 移动与调整大小", shortcut: nil)
        }
        try require(Set(positions).count == 8 && positions.allSatisfy { MingCute.hasSymbol($0) },
                    "Each window position must have a distinct bundled glyph even without a shortcut")
        try require(MenuItemResultRow.symbol(title: "左上", path: "编辑", shortcut: nil) == "command",
                    "A direction outside the tiling submenu must not imply window placement")

        model.inputText = "dc"
        try require(!model.isMenuSearchBrowsing, "Non-empty query must switch to menu search mode")
        try require(model.results.first?.target.identifier == "export-pdf",
                    "Pinyin initials `dc` must rank 导出为 PDF… first")
        try require(model.results.first?.subtitle == "文件 › 导出",
                    "Result subtitle must preserve breadcrumb path")
        try require(model.menuItemShortcutLabel(for: model.results[0]) == "⇧⌘E",
                    "Shortcut badge must expose formatted shortcut")
        try require(model.primaryLauncherAction?.title == "执行菜单项",
                    "Menu item primary action must be 执行菜单项")

        model.inputText = "yccbl"
        try require(model.results.map(\.target.identifier) == ["hide-sidebar"],
                    "In-memory Pinyin filtering must match 隐藏侧边栏")
        try require(model.results[0].subtitle == "显示",
                    "Search mode must show top-level menu name for direct items")

        model.submit(.executeSelection)
        try await waitUntil { executedID == "hide-sidebar" }
        try require(hidLauncher, "Executing menu item must hide launcher before invoking AX press")

        // 6. Cancellation when leaving/resetting during an in-flight capture.
        let cancellationFlag = OSAllocatedUnfairLock(initialState: false)
        model.reset()
        model.recordBehindLauncherTarget(ownWindow: nil, externalPID: finderPID)
        model.menuSnapshotLoader = { _ in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch is CancellationError {
                cancellationFlag.withLock { $0 = true }
                throw CancellationError()
            }
            return fixtureSnapshot
        }
        model.setFilter(.menuItems, query: "")
        try await Task.sleep(for: .milliseconds(40))
        model.reset()
        try await waitUntil { cancellationFlag.withLock { $0 } }
        try require(model.results.isEmpty && model.filter == .all, "Cancelled capture must not repopulate results")

        // 7. Standalone controller entry & toggle.
        model.menuAccessibilityChecker = { false }
        let controller = LauncherController(model: model)
        controller.showMenuSearch()
        try require(controller.isVisible && model.isMenuSearch && model.menuSearchOpenedDirectly,
                    "showMenuSearch must open menu search directly")
        controller.toggleMenuSearch()
        try require(!controller.isVisible && model.filter == .all && !model.menuSearchOpenedDirectly,
                    "toggleMenuSearch must hide active menu search")
    }
}
