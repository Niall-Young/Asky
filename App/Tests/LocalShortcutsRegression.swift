import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import SwiftUI
import LocalStore
import ToolService

@main @MainActor
enum LocalShortcutsRegression {
    static func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], window: NSWindow? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: window?.windowNumber ?? 0, context: nil, characters: "j",
                         charactersIgnoringModifiers: "j", isARepeat: false, keyCode: code)!
    }

    static func flagsEvent(_ code: UInt16, _ flags: NSEvent.ModifierFlags, timestamp: TimeInterval, window: NSWindow? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: timestamp,
                         windowNumber: window?.windowNumber ?? 0, context: nil, characters: "",
                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    static func checkPreviewShortcuts() {
        let state = PreviewChromeState()
        precondition(state.action(for: event(3, [.control, .command])) == .previewExpand)
        precondition(state.action(for: event(1, .command)) == nil)
        precondition(state.action(for: event(31, .command)) == nil)
        precondition(state.action(for: event(40, .command)) == nil)
        state.zoom.isActive = true
        precondition(state.menuActions == [.previewZoomReset])
        precondition(state.action(for: event(24, .command)) == .previewZoomIn)
        state.zoom.zoomIn()
        precondition(state.zoom.percentage == "125%")
        state.zoom.zoomOut()
        precondition(state.zoom.percentage == "100%")
        state.file = .image(URL(filePath: "/tmp/test.img"))
        precondition(state.menuActions == [.previewSave, .previewOpen, .previewZoomReset])
        precondition(state.action(for: event(40, .command)) == .previewMore)
        precondition(state.action(for: event(24, [.command, .shift])) == .previewZoomIn)
        precondition(state.action(for: event(27, .command)) == .previewZoomOut)
        precondition(state.action(for: event(29, .command)) == .previewZoomReset)
        state.toggleMenu()
        var invoked: LocalShortcutAction?
        func menuKey(_ code: UInt16) -> Bool {
            state.handleMenuKey(event(code)) { invoked = $0 }
        }
        precondition(menuKey(125) && state.selection == 1)
        precondition(menuKey(36) && invoked == .previewOpen)
        precondition(menuKey(125) && state.selection == 2)
        precondition(menuKey(36) && invoked == .previewZoomReset)
        precondition(menuKey(126) && state.selection == 1)
        precondition(menuKey(53) && !state.isMenuPresented && !menuKey(53))
        state.toggleMenu()
        precondition(state.action(for: event(1, .command)) == .previewSave)
        precondition(state.action(for: event(31, .command)) == .previewOpen)
        precondition(state.action(for: event(8, [.shift, .command])) == nil)
        precondition(state.action(for: event(32, [.option, .command])) == nil)
        state.file = .plainText(URL(filePath: "/tmp/test.html"))
        state.zoom.isActive = false
        precondition(!state.isMenuPresented && state.action(for: event(24, .command)) == nil)
        state.canCopy = true
        state.supportsHTMLRender = true
        precondition(state.menuActions == [.previewSave, .previewOpen, .previewCopy, .previewSource])
        precondition(state.action(for: event(8, .command)) == nil)
        precondition(state.action(for: event(8, [.shift, .command])) == .previewCopy)
        precondition(state.action(for: event(32, [.option, .command])) == .previewSource)
        var settings = SettingsPreferences()
        let defaultLauncherPreview = settings.shortcut(.launcherPreview)
        let defaultClipboardPreview = settings.shortcut(.clipboardPreview)
        precondition(defaultLauncherPreview.code == UInt32(kVK_ANSI_Y) && defaultLauncherPreview.modifiers == UInt32(cmdKey) && defaultLauncherPreview.label == "⌘ Y")
        precondition(defaultClipboardPreview.code == UInt32(kVK_ANSI_Y) && defaultClipboardPreview.modifiers == UInt32(cmdKey) && defaultClipboardPreview.label == "⌘ Y")
        precondition(!ShortcutsSettingsView.LocalGroup.chat.actions.contains {
            settings.shortcut($0).hasSameKeys(as: defaultLauncherPreview)
        })
        precondition(!defaultLauncherPreview.requiresSystemPreviewCapture && !defaultClipboardPreview.requiresSystemPreviewCapture)
        precondition(LauncherActionShortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey), label: "⌃ Space").requiresSystemPreviewCapture)
        let dummyPanel = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        ContentPreviewWindow.quick.captureShortcut(in: dummyPanel, shortcuts: [defaultLauncherPreview]) { _ in false }
        precondition(!ContentPreviewWindow.quick.isCapturingSystemShortcut, "default Command-Y preview shortcut must not install a system event tap")
        ContentPreviewWindow.quick.releaseShortcut(in: dummyPanel)
        for action in LocalShortcutAction.previewActions {
            precondition(settings.setShortcut(action, action.defaultShortcut))
            precondition(!settings.setShortcut(action, settings.shortcut(.launcherPreview)))
            precondition(!settings.setShortcut(action, settings.shortcut(.launcherEscape)))
            precondition(!settings.setShortcut(action, settings.shortcut(.copyFile)))
        }
        precondition(!settings.setShortcut(.clipboardPreview, settings.shortcut(.previewOpen)))
        precondition(!settings.setShortcut(.previewSave, settings.shortcut(.previewOpen)))
        precondition(settings.setShortcut(.previewOpen, .init(code: 38, modifiers: 4096, label: "⌃ J")))
        state.shortcut = settings.shortcut
        precondition(state.action(for: event(31, .command)) == nil)
        precondition(state.action(for: event(38, .control)) == .previewOpen)
        precondition(state.shortcut(.previewOpen).label == "⌃ J")
    }

    static func checkPreviewLayout() {
        let state = PreviewChromeState()
        state.file = .image(URL(filePath: "/tmp/test.img"))
        state.zoom.isActive = true
        for width: CGFloat in [320, 750, 1440] {
            state.isExpanded = width > 750
            let bar = PreviewActionBar(state: state, perform: { _ in })
            for open in [false, true] {
                state.isMenuPresented = open
                let measure = ImageRenderer(content: bar)
                measure.proposedSize = ProposedViewSize(width: width, height: 56)
                precondition(measure.cgImage?.width == Int(width))
            }
            state.isMenuPresented = false
        }
    }

    /// Exercise the real plugin loader without downloading packages or using the user's plugin store.
    private static func installShortcutPlugins(in app: AppModel) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func install(_ id: String, contents: JSONValue, commands: [JSONValue]? = nil) async throws {
            let directory = root.appending(path: id)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let entry = commands == nil ? "rules.json" : "page.json"
            var manifest: [String: JSONValue] = [
                "id": .string(id), "name": "Fixture", "version": "1", "apiVersion": commands == nil ? 3 : 4,
                "entry": .string(entry), "tools": []
            ]
            if let commands { manifest["commands"] = .array(commands) }
            try JSONValue.object(manifest).canonicalData().write(to: directory.appending(path: "asky-plugin.json"))
            try contents.canonicalData().write(to: directory.appending(path: entry))
            try await app.tools.plugins.install(localDirectory: directory.path)
            await app.tools.plugins.setEnabled(id, true)
        }

        app.preferences.windowManagementEnabled = true
        app.preferences.snippetsEnabled = true
        app.preferences.systemActionsEnabled = true
        try await install("demo", contents: ["type": "list", "items": []], commands: [
            ["name": "main", "title": "Main", "tool": "ui", "mode": "view"]
        ])
        for _ in 0..<100 {
            if app.uiPlugins.flatMap(\.availableCommands).contains(where: { $0.id == "demo/main" }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        preconditionFailure("Shortcut fixture plugins did not become active")
    }

    static func checkPluginShortcutConflicts() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let coordinator = app.shortcutCoordinator
        app.onWindowCommandHotKeyChange = { _, _, _ in preconditionFailure("Conflict must precede registration") }
        let state = PreviewChromeState()
        state.zoom.isActive = true
        for action in [LocalShortcutAction.previewZoomIn, .previewZoomOut, .previewZoomReset] {
            app.preferences = SettingsPreferences()
            let key = action.defaultShortcut
            let shifted = UInt32(cmdKey | shiftKey)
            let title = NSLocalizedString(action.title, comment: "")
            let message = String(format: NSLocalizedString("与「%@」冲突", comment: ""), title)
            let shiftedEvent = event(UInt16(key.code), [.command, .shift])
            state.shortcut = app.preferences.shortcut
            precondition(state.action(for: shiftedEvent) == action)
            for modifiers in [key.modifiers, shifted] {
                for target in [ShortcutBindingID.global(.launcher), .windowCommand(.leftHalf), .windowRoom(UUID()),
                               .quickAction("new"), .snippet("new"), .pluginCommand("demo/main"), .menuSearch, .panel(.calculator), .local(.previewOpen)] {
                    precondition(coordinator.conflictMessage(for: target, code: key.code, modifiers: modifiers) == message)
                }
                precondition(coordinator.applyWindowCommand(.leftHalf, code: key.code, modifiers: modifiers, label: "key") == .rejected(message))
                precondition(app.preferences.windowCommandHotKeys.isEmpty)
                precondition(coordinator.localConflictMessage(code: key.code, modifiers: modifiers) == message)
            }
            precondition(coordinator.applyLocal(action, code: 38, modifiers: 4096, label: "⌃ J") == .accepted)
            state.shortcut = app.preferences.shortcut
            precondition(state.action(for: shiftedEvent) == nil)
            precondition(coordinator.conflictMessage(for: .windowCommand(.leftHalf), code: key.code, modifiers: shifted) == nil)
            let path = "/System/Applications/Notes.app"
            app.preferences.setApplicationHotKey(.init(code: key.code, modifiers: shifted, label: "key"), forPath: path)
            var retried = false
            app.onLocalShortcutChange = { retried = true }
            guard case .rejected = coordinator.resetLocal(action) else { preconditionFailure("Reset must check Shift") }
            precondition(!retried && app.preferences.shortcut(action).code == 38)
            app.preferences.setApplicationHotKey(nil, forPath: path)
            precondition(coordinator.resetLocal(action) == .accepted && retried)
            app.onLocalShortcutChange = nil
        }

        // End the negative-only registration fixture before probing valid preset bindings.
        app.onWindowCommandHotKeyChange = nil
        app.preferences = SettingsPreferences()
        app.preferences.windowManagementEnabled = true
        let old = LauncherActionShortcut(code: 38, modifiers: 4096, label: "⌃ J")
        app.preferences.windowCommandHotKeys[WindowTilingCommandID.center.rawValue] = old
        let spectacle = coordinator.windowPresetPlan(.spectacle)
        precondition(spectacle.skipped.isEmpty && spectacle.overwritten.contains(.center))
        precondition(coordinator.applyWindowPreset(.spectacle, confirming: spectacle))
        precondition(app.preferences.windowHotKey(for: .center)?.label == "⌃⌥ C")
        precondition(app.preferences.windowHotKey(for: .leftHalf) != nil)
        let repeatPlan = coordinator.windowPresetPlan(.spectacle)
        precondition(repeatPlan.assignments.isEmpty && repeatPlan.skipped.isEmpty)

        app.preferences = SettingsPreferences()
        app.preferences.windowManagementEnabled = true
        app.preferences.systemActionsEnabled = true
        let bindings = WindowShortcutPreset.rectangle.bindings
        func shortcut(_ command: WindowTilingCommandID) -> LauncherActionShortcut {
            let spec = bindings[command]!
            return .init(code: spec.code, modifiers: spec.modifiers, label: spec.label)
        }
        let stale = coordinator.windowPresetPlan(.rectangle)
        precondition(stale.skipped.isEmpty)
        app.preferences.quickActions.actions[0].shortcut = shortcut(.leftHalf)
        let snippet = Snippet(name: "Signature", content: "Regards", keyword: ";sig")
        app.upsertSnippet(snippet)
        app.preferences.snippetHotKeys[snippet.id] = shortcut(.rightHalf)
        app.preferences.pluginHotKeys["demo/main"] = shortcut(.bottomRightQuarter)
        app.preferences.windowRooms = [WindowRoom(name: "Test", hotKey: bindings[.topHalf])]
        app.preferences.menuSearchHotKey = shortcut(.bottomHalf)
        app.preferences.snippetsHotKey = shortcut(.topLeftQuarter)
        app.preferences.windowManagementHotKey = shortcut(.topRightQuarter)
        app.preferences.systemActionsHotKey = shortcut(.bottomLeftQuarter)
        GlobalHotKeySlot.agent.write(shortcut(.maximize), into: &app.preferences)
        precondition(app.preferences.setShortcut(.previewZoomIn, shortcut(.makeLarger)))
        precondition(!coordinator.applyWindowPreset(.rectangle, confirming: stale))
        precondition(app.preferences.windowCommandHotKeys.isEmpty)
        // Re-enabling built-ins must invalidate a preset preview made with dormant bindings.
        app.preferences.snippetsEnabled = false
        app.preferences.windowManagementEnabled = false
        app.preferences.systemActionsEnabled = false
        let inactive = coordinator.windowPresetPlan(.rectangle)
        precondition(inactive.skipped == [.leftHalf, .topHalf, .bottomHalf, .maximize, .makeLarger])
        try await installShortcutPlugins(in: app)
        precondition(!coordinator.applyWindowPreset(.rectangle, confirming: inactive))
        precondition(app.preferences.windowCommandHotKeys.isEmpty)
        let plan = coordinator.windowPresetPlan(.rectangle)
        precondition(plan.skipped == [.leftHalf, .rightHalf, .topHalf, .bottomHalf,
                                      .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
                                      .maximize, .makeLarger])
        precondition(coordinator.applyWindowPreset(.rectangle, confirming: plan))
        precondition(app.preferences.windowCommandHotKeys.count == bindings.count - plan.skipped.count)
        precondition(plan.skipped.allSatisfy { app.preferences.windowHotKey(for: $0) == nil })

        // Verify built-in panel hotkeys default to nil and enforce conflict checks when active.
        let defaults = SettingsPreferences()
        precondition(defaults.snippetsHotKey == nil && defaults.windowManagementHotKey == nil && defaults.systemActionsHotKey == nil)
        app.onPanelHotKeyChange = { _, _, _ in true }
        app.onPanelHotKeyClear = { _ in }
        let launcherKey = app.preferences.launcherHotKey
        if case .accepted = coordinator.applyPanelHotKey(.snippets, code: launcherKey.code, modifiers: launcherKey.modifiers, label: launcherKey.label) {
            preconditionFailure("Built-in panel hotkey must reject conflict with global launcher hotkey")
        }
        precondition(coordinator.applyPanelHotKey(.snippets, code: 1, modifiers: 4608, label: "⌃⇧ S") == .accepted)
        precondition(app.preferences.snippetsHotKey?.label == "⌃⇧ S")
        var checkPrefs = app.preferences
        precondition(!checkPrefs.setShortcut(.launcherMore, app.preferences.snippetsHotKey!))
        coordinator.clearPanelHotKey(.snippets)
        precondition(app.preferences.snippetsHotKey == nil)
        app.preferences.pluginHotKeys["demo/main"] = .init(code: 1, modifiers: 4608, label: "⌃⇧ S")
        precondition(coordinator.conflictMessage(for: .pluginCommand("demo/main"), code: 1, modifiers: 4608) == nil)
        precondition(coordinator.conflictMessage(for: .snippet("new"), code: 1, modifiers: 4608) != nil)
    }

    static func checkSearchBindings() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let coordinator = app.shortcutCoordinator
        let modifiers = UInt32(controlKey | optionKey | shiftKey)
        var registrations = [PanelCommand]()
        app.onPanelHotKeyChange = { panel, _, _ in registrations.append(panel); return true }
        precondition(app.preferences.searchCommandHotKeys == nil)
        let ids = AppModel.searchCommands.map { $0.0 } + KeywordCommand.builtIn.map(\.keyword)
        let bindings = PanelCommand.launcherCommands.map(\.id) + GlobalHotKeySlot.allCases.compactMap(\.commandID) + ["menuItems"]
        precondition(ids.sorted() == bindings.sorted() && Set(ids).count == ids.count)
        precondition(GlobalHotKeySlot.launcher.commandID == nil && !ids.contains("launcher"))
        precondition(GlobalHotKeySlot.agent.commandID == "newChat")
        app.preferences.disabledBuiltInCommands = []
        app.preferences.notepadEnabled = true
        app.preferences.systemActionsEnabled = true
        for (index, panel) in PanelCommand.keywordCommands.enumerated() {
            let code = UInt32(index)
            let label = "⌃⌥⇧ \(index + 1)"
            precondition(coordinator.applyPanelHotKey(panel, code: code, modifiers: modifiers, label: label) == .accepted)
            precondition(panel.hotKey(in: app.preferences)?.label == label)
            precondition(coordinator.conflictMessage(for: .panel(panel), code: code, modifiers: modifiers) == nil)
            if BuiltInSearchFeature.owner(of: panel.id) == .browserSearch && !panel.isAvailable(in: app) {
                // Browser commands without an active source must leave shortcuts available.
                precondition(coordinator.conflictMessage(for: .panel(.calculator), code: code, modifiers: modifiers) == nil)
            } else {
                guard case .rejected = coordinator.applyPanelHotKey(.calculator, code: code, modifiers: modifiers, label: label)
                else { preconditionFailure("Search shortcut must block a duplicate shortcut") }
            }
            let prefix = PanelCommand.websites.contains(panel) ? "cmd-builtin-" : "cmd-search-"
            let matches = SettingsSearchIndex.search(label, app: app).filter { $0.id == prefix + panel.id }
            let destination = CommandsAndAliasesExtensionDescriptor.destination(panel.id) ?? app.searchCommandDestination(panel.id)
            precondition(matches.count == 1 && matches[0].destination == destination, "Wrong shortcut search destination for \(panel.id)")
        }
        precondition(registrations == PanelCommand.keywordCommands && app.preferences.calculationHotKeys.isEmpty)
        let ai = PanelCommand.standalone.first { $0.id == "ai" }!
        let previous = ai.hotKey(in: app.preferences)
        _ = try app.commandCoordinator.saveLauncherKeyword("ask", for: ai.id).get()
        precondition(ai.hotKey(in: app.preferences) == previous)
        let model = LauncherModel(app: app, searchProviders: [])
        model.setFilter(.all, query: app.commandKeyword(ai.id) + " ")
        precondition(model.isAIScope && model.inputText.isEmpty)
        var opened = false
        model.onOpenNewChat = { opened = true }
        let chat = model.matchSearchCommands(for: "newchat", pinyinQuery: nil).first!
        model.executeSearchCommand(chat)
        precondition(opened)
        app.preferences.disabledSearchCommands.insert(ai.id)
        precondition(!ai.isAvailable(in: app) && ai.hotKey(in: app.preferences) == previous)
        app.preferences.disabledSearchCommands.remove(ai.id)
        precondition(ai.isAvailable(in: app))
        let link = Quicklink(name: "Docs", template: "https://example.org/{query}", keyword: "docs")
        let alias = LauncherAlias(alias: "daily", kind: "shortcut", target: "Daily")
        app.preferences.quicklinks = [link]
        app.preferences.aliases = [alias]
        let others: [PanelCommand] = [.terminal, .quicklink(link.id), .shortcutAlias(alias.id, alias.target), .systemAction(.darkMode)]
        for (index, panel) in others.enumerated() {
            let code = UInt32(PanelCommand.keywordCommands.count + index)
            precondition(coordinator.applyPanelHotKey(panel, code: code, modifiers: modifiers, label: "Test \(index)") == .accepted)
            precondition(PanelCommand.bindings(in: app.preferences).contains(panel))
            precondition(ShortcutCoordinator.conflictingTitle(in: app.preferences, for: .menuSearch,
                                                              code: code, modifiers: modifiers) != nil)
        }
        let restored = try AppModel(root: root)
        precondition(restored.preferences.searchCommandHotKeys == app.preferences.searchCommandHotKeys)
        for panel in PanelCommand.keywordCommands + others {
            precondition(panel.hotKey(in: restored.preferences) == panel.hotKey(in: app.preferences))
            coordinator.clearPanelHotKey(panel)
            precondition(panel.hotKey(in: app.preferences) == nil)
        }
        precondition(app.commandKeyword("ai") == "ask")
        precondition(app.preferences.searchCommandHotKeys == nil)
    }

    static func checkLauncherCatalog() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let launcher = LauncherModel(app: app, searchProviders: [])
        let path = "/Applications/Figma.app"
        let figma = LauncherCatalogItem(kind: .app, target: path)
        let notes = LauncherCatalogItem(kind: .app, target: "/System/Applications/Notes.app", title: "备忘录")
        let installed = [notes, figma, figma]
        func apps(_ query: String = "") -> [LauncherCatalogItem] {
            LauncherCatalogItem.rows(installed, kind: .app, preferences: app.preferences, query: query)
        }
        precondition(apps().count == 2 && apps("Notes").first?.title == "备忘录")
        precondition(apps().allSatisfy { $0.enabled && $0.alias == nil && $0.hotKey == nil })
        let key = LauncherActionShortcut(code: 34, modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧ I")
        app.preferences.setApplicationHotKey(key, forPath: path)
        _ = figma.saveAlias("fdesign", in: app)
        var synced = 0
        app.onApplicationHotKeysSync = { synced += 1 }
        figma.setEnabled(false, in: &app.preferences)
        let disabled = apps("fdesign")
        precondition(disabled.count == 1 && !disabled[0].enabled && disabled[0].hotKey == key && synced == 1)
        launcher.setFilter(.all, query: "fdesign")
        precondition(!launcher.direct.contains { $0.target.kind == "launcher-alias" })
        figma.setEnabled(true, in: &app.preferences)
        launcher.update()
        precondition(launcher.direct.contains { $0.target.identifier == path } && synced == 2)
        _ = figma.saveAlias("", in: app)
        precondition(apps("Figma").first?.hotKey == key && app.preferences.aliases.isEmpty)

        precondition(CommandsAndAliasesSettingsView.shortcutEditorURL()?.absoluteString == "shortcuts://create-shortcut")
        let name = "QR & Notes #1"
        let url = CommandsAndAliasesSettingsView.shortcutEditorURL(for: name)!
        precondition(url.host == "open-shortcut" && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == name)
        let action = LauncherCatalogItem(kind: .shortcut, target: "Make QR Code")
        let panel = PanelCommand.shortcutAlias(action.aliasID, action.target)
        app.onPanelHotKeyChange = { _, _, _ in true }
        let coordinator = app.shortcutCoordinator
        precondition(coordinator.applyPanelHotKey(panel, code: 31, modifiers: key.modifiers, label: "⌃⌥⇧ O") == .accepted)
        precondition(app.preferences.aliases.count == 1 && app.preferences.aliases[0].alias.isEmpty)
        precondition(!app.preferences.isAliasEnabled(app.preferences.aliases[0]) && panel.isAvailable(in: app))
        _ = action.saveAlias("qrcode", in: app)
        launcher.shortcuts.replaceNames([action.target, "Open Music", action.target])
        precondition(launcher.shortcuts.searchCached("", limit: 10)?.count == 2)
        action.setEnabled(false, in: &app.preferences)
        launcher.setFilter(.all, query: "qrcode")
        precondition(!panel.isAvailable(in: app) && panel.hotKey(in: app.preferences) != nil)
        precondition(!launcher.direct.contains { $0.target.kind == "launcher-alias" })
        precondition(launcher.shortcuts.searchCached("", limit: 1)?.first?.title == "Open Music")
        let restored = try AppModel(root: root)
        precondition(restored.preferences.hiddenShortcutNames == [action.target])
        action.setEnabled(true, in: &app.preferences)
        launcher.update()
        precondition(panel.isAvailable(in: app) && launcher.direct.contains { $0.target.identifier == action.target })
        precondition(launcher.shortcuts.searchCached("QR", limit: 1)?.first?.title == action.target)
        _ = action.saveAlias("", in: app)
        precondition(panel.hotKey(in: app.preferences) != nil)
        coordinator.clearPanelHotKey(panel)
        precondition(app.preferences.aliases.isEmpty)
    }

    static func checkCalculationBindings() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let coordinator = app.shortcutCoordinator
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacy.calculationHotKeys.isEmpty)
        var registered: [PanelCommand] = []
        app.onPanelHotKeyChange = { panel, _, _ in registered.append(panel); return true }
        let modifiers = UInt32(controlKey | optionKey | shiftKey)
        let keys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4]
        for (index, panel) in PanelCommand.calculations.enumerated() {
            let code = UInt32(keys[index])
            let label = "⌃⌥⇧ \(index + 1)"
            precondition(panel.hotKey(in: app.preferences) == nil)
            precondition(coordinator.applyPanelHotKey(panel, code: code, modifiers: modifiers, label: label) == .accepted)
            precondition(panel.hotKey(in: app.preferences)?.label == label)
            precondition(coordinator.conflictMessage(for: .panel(panel), code: code, modifiers: modifiers) == nil)
            for other in [ShortcutBindingID.global(.agent), .local(.launcherMore), .panel(.snippets),
                          .panel(panel == .calculator ? .currency : .calculator), .menuSearch, .windowRoom(UUID())] {
                precondition(coordinator.conflictMessage(for: other, code: code, modifiers: modifiers) != nil)
            }
            precondition(!app.isStandaloneSearchCommand(panel.id))
            let item = SettingsSearchIndex.search(label, app: app).first { $0.id == panel.highlightID }
            precondition(item?.destination == .tab(.calculator, highlightID: panel.highlightID))
            precondition(app.searchCommandDestination(panel.id) == .tab(.calculator, highlightID: "command-\(panel.id)"))
        }
        precondition(registered == PanelCommand.calculations)
        let restored = try AppModel(root: root)
        precondition(restored.preferences.calculationHotKeys == app.preferences.calculationHotKeys)
        app.onPanelHotKeyChange = { _, _, _ in false }
        let old = app.preferences.calculationHotKeys
        if case .accepted = coordinator.applyPanelHotKey(.currency, code: 33, modifiers: modifiers, label: "test") {
            preconditionFailure("Registration failure must preserve the previous binding")
        }
        precondition(app.preferences.calculationHotKeys == old)
        for panel in PanelCommand.calculations { coordinator.clearPanelHotKey(panel) }
        precondition(app.preferences.calculationHotKeys.isEmpty)
    }

    @MainActor
    private static func checkApplicationHotKeyConflicts() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-app-hotkeys-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let safariPath = "/Applications/Safari.app"
        let notesPath = "/System/Applications/Notes.app"
        let binding = LauncherActionShortcut(code: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥ S")
        app.preferences.setApplicationHotKey(binding, forPath: safariPath)

        // Same app rebinding its own key must not conflict with itself.
        precondition(app.shortcutCoordinator.conflictMessage(
            for: .applicationHotKey(safariPath),
            code: binding.code,
            modifiers: binding.modifiers
        ) == nil)
        // Another app binding the same key must report Safari as the conflict.
        let conflict = app.shortcutCoordinator.conflictMessage(
            for: .applicationHotKey(notesPath),
            code: binding.code,
            modifiers: binding.modifiers
        )
        precondition(conflict?.contains("Safari") == true, "expected Safari conflict, got \(String(describing: conflict))")
    }

    @MainActor
    private static func checkSettingsPageCommands() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-settings-pages-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let binding = LauncherActionShortcut(code: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥ K")
        precondition(app.shortcutCoordinator.applySettingsPageHotKey(.shortcuts, code: binding.code,
                                                                     modifiers: binding.modifiers, label: binding.label) == .accepted)
        precondition(app.preferences.settingsPageHotKey(.shortcuts) == binding)
        // Rebinding the same page is not a conflict; another page or an app binding the same key is.
        precondition(app.shortcutCoordinator.conflictMessage(for: .settingsPage(SettingsTab.shortcuts.rawValue),
                                                             code: binding.code, modifiers: binding.modifiers) == nil)
        let pageConflict = app.shortcutCoordinator.conflictMessage(for: .settingsPage(SettingsTab.model.rawValue),
                                                                   code: binding.code, modifiers: binding.modifiers)
        precondition(pageConflict?.contains(SettingsTab.shortcuts.title) == true, "got \(String(describing: pageConflict))")
        precondition(app.shortcutCoordinator.conflictMessage(for: .applicationHotKey("/Applications/Safari.app"),
                                                             code: binding.code, modifiers: binding.modifiers) != nil)
        app.shortcutCoordinator.clearSettingsPageHotKey(.shortcuts)
        precondition(app.preferences.settingsPageHotKeys.isEmpty)

        // Aliases are trimmed, reject whitespace and may be shared across pages.
        precondition(app.setSettingsPageAlias("  kbd ", for: .shortcuts) == nil)
        precondition(app.preferences.settingsPageAlias(.shortcuts) == "kbd")
        precondition(app.setSettingsPageAlias("kbd", for: .model) == nil)
        precondition(app.setSettingsPageAlias("a b", for: .model) != nil)
        precondition(app.setSettingsPageAlias("", for: .shortcuts) == nil)
        precondition(app.preferences.settingsPageAlias(.model) == "kbd")
        precondition(app.setSettingsPageAlias("", for: .model) == nil)
        precondition(app.preferences.settingsPageAliases.isEmpty)

        // Older saved preferences without the new fields still decode.
        let legacy = try JSONEncoder().encode(SettingsPreferences())
        var object = try JSONSerialization.jsonObject(with: legacy) as! [String: Any]
        object.removeValue(forKey: "settingsPageAliases")
        object.removeValue(forKey: "settingsPageHotKeys")
        object.removeValue(forKey: "disabledSettingsPageCommands")
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: JSONSerialization.data(withJSONObject: object))
        precondition(decoded.settingsPageHotKeys.isEmpty && decoded.disabledSettingsPageCommands.isEmpty)
    }

    private static func checkRootCommandResults() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-root-commands-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.windowManagementEnabled = true
        app.preferences.systemSettingsEnabled = true
        precondition(app.setSettingsPageAlias("askyquick", for: .shortcuts) == nil)
        app.preferences.systemSettingAliases[SystemSettingID.trackpad.rawValue] = "mytrackpad"
        app.preferences.windowCommandAliases[WindowTilingCommandID.leftHalf.rawValue] = "tileleft"
        let room = WindowRoom(name: "Research Desk", keyword: "mydesk")
        app.preferences.windowRooms = [room]

        // Check published rows during debounce and after providers finish.
        let shortcuts = ShortcutsProvider()
        shortcuts.replaceNames([])
        let launcher = LauncherModel(app: app, searchProviders: [shortcuts])
        func check(_ query: String, _ kind: String, _ id: String) async throws {
            launcher.inputText = query
            func checkFirst() {
                let first = launcher.results.first?.target
                precondition(first?.kind == kind && first?.identifier == id,
                             "Unexpected first result for \(query): \(String(describing: first))")
            }
            precondition(launcher.isSearching)
            checkFirst()
            for _ in 0..<100 where launcher.isSearching { try await Task.sleep(for: .milliseconds(20)) }
            precondition(!launcher.isSearching)
            checkFirst()
        }
        try await check("askyqui", SettingsPageCommands.resultKind, SettingsTab.shortcuts.rawValue)
        shortcuts.replaceNames(["askyquick test", "mytrackpad test", "tileleft test", "mydesk test"])
        try await check("askyquick", SettingsPageCommands.resultKind, SettingsTab.shortcuts.rawValue)
        precondition(launcher.results.contains { $0.source == .shortcut })
        launcher.submit(.executeSelection)
        precondition(app.settingsRouter.selectedTab == .shortcuts)
        try await check("MYTRACKPAD", SystemSettingsLauncherDomain.resultKind, SystemSettingID.trackpad.rawValue)
        try await check("tileleft", "window-command", WindowTilingCommandID.leftHalf.rawValue)
        try await check("right", "window-command", WindowTilingCommandID.rightHalf.rawValue)
        try await check("mydesk", "window-room", room.id.uuidString)
        try await check("capture room", "window-room-capture", "capture")

        // An exact alias must beat a fuzzy built-in command or AI extension.
        precondition(app.setSettingsPageAlias("clipb", for: .shortcuts) == nil)
        try await check("CLIPB", SettingsPageCommands.resultKind, SettingsTab.shortcuts.rawValue)
        app.setSettingsPageCommandVisible(.shortcuts, false)
        app.preferences.systemSettingsEnabled = false
        app.preferences.windowManagementShowInLauncher = false
        let settled = LauncherModel(app: app, searchProviders: [])
        for query in ["mytrackpad", "tileleft", "mydesk", "capture room"] {
            settled.inputText = query
            precondition(settled.results.first?.source == .askAI)
        }
        settled.inputText = "clipb"
        precondition(!settled.results.contains {
            $0.target.kind == SettingsPageCommands.resultKind && $0.target.identifier == SettingsTab.shortcuts.rawValue
        })
        precondition(settled.results.contains { $0.target.kind == "search-command" && $0.target.identifier == "clipboard" })
        print("Root command aliases, partial matches, settings navigation and hidden commands passed")
    }

    @MainActor
    private static func checkSystemSettingsCommands() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-system-settings-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.systemSettingsEnabled = true
        let binding = LauncherActionShortcut(code: UInt32(kVK_ANSI_T), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥ T")
        precondition(app.shortcutCoordinator.applySystemSettingHotKey(.trackpad, code: binding.code,
                                                                      modifiers: binding.modifiers, label: binding.label) == .accepted)
        precondition(app.preferences.systemSettingHotKey(.trackpad) == binding)
        precondition(app.shortcutCoordinator.conflictMessage(for: .systemSetting(.trackpad),
                                                             code: binding.code, modifiers: binding.modifiers) == nil)
        let paneConflict = app.shortcutCoordinator.conflictMessage(for: .systemSetting(.keyboard),
                                                                   code: binding.code, modifiers: binding.modifiers)
        let trackpadTitle = L10n.text(SystemSettingCatalog.pane(for: .trackpad).titleKey, table: .systemSettings)
        precondition(paneConflict?.contains(trackpadTitle) == true, "got \(String(describing: paneConflict))")
        precondition(app.shortcutCoordinator.conflictMessage(for: .settingsPage(SettingsTab.shortcuts.rawValue),
                                                             code: binding.code, modifiers: binding.modifiers) != nil)

        // Disabled bindings stay saved and stop claiming the key, even within System Settings.
        app.preferences.systemSettingsEnabled = false
        precondition(app.shortcutCoordinator.conflictMessage(for: .settingsPage(SettingsTab.shortcuts.rawValue),
                                                             code: binding.code, modifiers: binding.modifiers) == nil)
        precondition(app.shortcutCoordinator.conflictMessage(for: .systemSetting(.keyboard),
                                                             code: binding.code, modifiers: binding.modifiers) == nil)
        precondition(app.preferences.systemSettingHotKey(.trackpad) == binding)
        app.preferences.systemSettingsEnabled = true
        precondition(app.shortcutCoordinator.conflictMessage(for: .systemSetting(.keyboard),
                                                             code: binding.code, modifiers: binding.modifiers) == paneConflict)
        app.shortcutCoordinator.clearSystemSettingHotKey(.trackpad)
        precondition(app.preferences.systemSettingHotKeys.isEmpty)

        // System panes and Asky settings pages can share an alias.
        precondition(app.commandCoordinator.systemSettingAliasProblem("tp", excluding: .trackpad) == nil)
        app.preferences.systemSettingAliases[SystemSettingID.trackpad.rawValue] = "tp"
        precondition(app.commandCoordinator.systemSettingAliasProblem("tp", excluding: .keyboard) == nil)
        precondition(app.setSettingsPageAlias("tp", for: .shortcuts) == nil)
        let launcher = LauncherModel(app: app)
        let hits = launcher.matchSystemSettings(for: "tp")
        precondition(hits.first?.target.identifier == SystemSettingID.trackpad.rawValue)

        // Global Settings search indexes individual macOS System Settings panes.
        let searchItems = SettingsSearchIndex.search("Touch ID", app: app, plugins: [])
        precondition(searchItems.contains { $0.id == "sys-setting-touch-id-password" })
    }

    static func main() async throws {
        let offscreen = CommandLine.arguments.contains("--offscreen")
        if offscreen { NSApplication.shared.setActivationPolicy(.prohibited) }
        if CommandLine.arguments.contains("--shortcut-conflicts") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            try await checkRecommendedShortcuts()
            try await checkPluginShortcutConflicts()
            try checkCalculationBindings()
            try await checkSearchBindings()
            try checkLauncherCatalog()
            try checkApplicationHotKeyConflicts()
            try checkSettingsPageCommands()
            try await checkRootCommandResults()
            try checkSystemSettingsCommands()
            precondition(Keychain.systemOperationCount == 0)
            print("Plugin shortcut conflicts, zoom aliases, reset, preset preservation and revalidation passed")
            return
        }
        checkPreviewShortcuts()
        if CommandLine.arguments.contains("--preview-shortcuts") {
            checkPreviewLayout()
            precondition(Keychain.systemOperationCount == 0)
            print("Preview footer widths, menu navigation, bindings, visibility, remapping and conflicts passed")
            return
        }
        _ = NSApplication.shared
        if !offscreen { NSApp.setActivationPolicy(.accessory) }
        Task { @MainActor in
            do {
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-shortcuts-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                let app = try AppModel(root: root)
                let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
                for action in LocalShortcutAction.allCases {
                    precondition(legacy.shortcut(action) == action.defaultShortcut)
                }
                // Status bar menu items derive native NSMenuItem key equivalents from global shortcuts.
                precondition(legacy.launcherHotKey.menuKeyEquivalent == " ")
                precondition(legacy.launcherHotKey.modifierFlags == [.option])
                precondition(legacy.clipboardHotKey.menuKeyEquivalent == "c")
                precondition(legacy.clipboardHotKey.modifierFlags == [.control, .shift])
                precondition(legacy.agentHotKeyCode == UInt32(kVK_ANSI_A))
                precondition(legacy.agentHotKeyModifiers == UInt32(controlKey | shiftKey))
                precondition(legacy.agentHotKeyLabel == "⌃⇧ A")
                precondition(legacy.agentHotKey.menuKeyEquivalent == "a")
                precondition(legacy.agentHotKey.modifierFlags == [.control, .shift])
                let f5Shortcut = LauncherActionShortcut(code: 96, modifiers: 256, label: "⌘ F5")
                precondition(f5Shortcut.menuKeyEquivalent == String(UnicodeScalar(NSF5FunctionKey)!))
                precondition(f5Shortcut.modifierFlags == [.command])
                let unmappedShortcut = LauncherActionShortcut(code: 999, modifiers: 2048, label: "⌥ Key 999")
                precondition(unmappedShortcut.menuKeyEquivalent.isEmpty)
                let oldDefaults = Data(#"{"revealInFinderHotKey":{"code":36,"modifiers":256,"label":"⌘ ↵"},"localShortcuts":{"askAI":{"code":36,"modifiers":256,"label":"⌘ ↵"}}}"#.utf8)
                let migrated = try JSONDecoder().decode(SettingsPreferences.self, from: oldDefaults)
                precondition(migrated.shortcut(.reveal) == .revealInFinder)
                precondition(migrated.shortcut(.reveal).code == UInt32(kVK_ANSI_F) && migrated.shortcut(.reveal).label == "⌘ F")
                precondition(migrated.shortcut(.askAI) == LocalShortcutAction.askAI.defaultShortcut)
                let controlDefault = Data(#"{"localShortcuts":{"askAI":{"code":36,"modifiers":4096,"label":"⌃ ↵"}}}"#.utf8)
                let controlMigrated = try JSONDecoder().decode(SettingsPreferences.self, from: controlDefault)
                precondition(controlMigrated.shortcut(.askAI) == LocalShortcutAction.askAI.defaultShortcut)
                let migratedReloaded = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(migrated))
                precondition(migratedReloaded == migrated)
                var custom = SettingsPreferences()
                precondition(custom.setShortcut(.reveal, .init(code: 3, modifiers: 768, label: "⌘⇧ F")))
                precondition(custom.setShortcut(.askAI, .init(code: 38, modifiers: 4096, label: "⌃ J")))
                let customReloaded = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(custom))
                precondition(customReloaded == custom)
                precondition(migrated.shortcut(.reveal).matches(event(UInt16(kVK_ANSI_F), .command)))
                precondition(!migrated.shortcut(.reveal).matches(event(UInt16(kVK_ANSI_F), .control)))
                for code: UInt16 in [36, 76] {
                    precondition(!migrated.shortcut(.reveal).matches(event(code, .command)))
                    precondition(!migrated.shortcut(.askAI).matches(event(code, .command)))
                    precondition(!migrated.shortcut(.askAI).matches(event(code, .control)))
                    precondition(migrated.shortcut(.askAI).matches(event(code, [.shift, .command])))
                    precondition(!migrated.shortcut(.reveal).matches(event(code, .control)))
                }
                // Reject conflicts only where actions can run in the same window.
                precondition(!app.preferences.setShortcut(.execute, app.preferences.shortcut(.askAI)))
                precondition(!app.preferences.setShortcut(.clipboardCopy, app.preferences.shortcut(.settings)))
                precondition(!app.preferences.setShortcut(.reveal, app.preferences.shortcut(.clipboardCopy)))
                precondition(!app.preferences.setShortcut(.clipboardCopy, app.preferences.shortcut(.reveal)))
                precondition(app.preferences.setShortcut(.closeChat, app.preferences.shortcut(.launcherMore)))
                app.preferences = SettingsPreferences()
                // Configurable actions round-trip; two legacy fields retain their existing storage.
                for (index, action) in LocalShortcutAction.allCases.enumerated() {
                    let value = LauncherActionShortcut(code: UInt32(index), modifiers: 6912, label: "⌃⌥⇧⌘ \(index)")
                    if action.isConfigurable {
                        precondition(app.preferences.setShortcut(action, value), "failed to edit \(action)")
                    } else {
                        precondition(!app.preferences.setShortcut(action, value))
                        app.preferences.localShortcuts[action.rawValue] = value
                        precondition(app.preferences.shortcut(action) == action.defaultShortcut,
                                     "saved overrides must not remap fixed keyboard operations")
                    }
                }
                let reloaded = try AppModel(root: root)
                precondition(reloaded.preferences == app.preferences)
                app.preferences = legacy
                app.settingsTab = "hotkey"
                app.settingsRouter.navigate(to: .tab(.shortcuts, highlightID: "hotkey-local-copyFile"))
                let window = SettingsWindow.make(app: app)
                window.setContentSize(NSSize(width: 1000, height: 1100))
                if offscreen { window.contentView?.layoutSubtreeIfNeeded() }
                else { window.makeKeyAndOrderFront(nil) }
                try await Task.sleep(for: .milliseconds(350))
                @MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
                let content = window.contentView!
                let recorders = views(content).compactMap { $0 as? HotKeyRecorderField }
                precondition(recorders.filter { $0.label == "⌘ Y" }.count == 2,
                             "Only Launcher and Clipboard have editable Command-Y preview bindings")
                guard let recorder = recorders.first(where: { $0.label == "⌘ C" }) else {
                    fatalError("Copy file must have a native editable recorder")
                }
                precondition(recorders.filter { $0.label == "↵" }.count == 1,
                             "Only the Quick Actions insert binding uses editable Return")
                precondition(!recorders.contains { ["↑", "↓", "←", "→", "Tab", "⌫", "Esc", "⇧ ↵"].contains($0.label) },
                             "fixed keyboard operations must not appear as editable shortcuts")
                var recordingStates: [Bool] = []
                app.onHotKeyRecordingChange = { recordingStates.append($0) }
                app.onHotKeyChange = { _, _ in true }
                app.onWindowSearchHotKeyChange = { _, _ in true }
                app.onClipboardHotKeyChange = { _, _ in true }
                app.onAgentHotKeyChange = { _, _ in true }
                let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                               clickCount: 1, pressure: 1)!
                recorder.mouseDown(with: click)
                precondition(window.firstResponder === recorder)
                precondition(recordingStates == [true], "entering recording must pause global hotkeys")
                recorder.keyDown(with: event(38, [.command, .shift], window: window))
                try await Task.sleep(for: .milliseconds(100))
                precondition(recordingStates == [true, false], "finishing recording must restore global hotkeys")
                precondition(app.preferences.shortcut(.copyFile).code == 38)
                precondition(app.preferences.shortcut(.copyFile).modifiers == 768)
                let afterRecording = try AppModel(root: root)
                precondition(afterRecording.preferences.shortcut(.copyFile).code == 38)
                // Same native recorder accepts unmodified navigation keys and rejects occupied ones with a reason.
                recorder.mouseDown(with: click)
                recorder.keyDown(with: event(36, window: window))
                precondition(app.preferences.shortcut(.copyFile).code == 38, "occupied Return must be rejected")
                precondition(recorder.rejectedMessage?.isEmpty == false, "rejection must expose an explanatory message")
                window.makeFirstResponder(nil)
                // Local shortcut recorder must NOT accept double-tap modifiers.
                recorder.mouseDown(with: click)
                precondition(recorder.recording)
                recorder.flagsChanged(with: flagsEvent(UInt16(kVK_Command), .command, timestamp: 5.00, window: window))
                recorder.flagsChanged(with: flagsEvent(UInt16(kVK_Command), [], timestamp: 5.06, window: window))
                recorder.flagsChanged(with: flagsEvent(UInt16(kVK_Command), .command, timestamp: 5.16, window: window))
                recorder.flagsChanged(with: flagsEvent(UInt16(kVK_Command), [], timestamp: 5.22, window: window))
                precondition(recorder.recording && app.preferences.shortcut(.copyFile).code == 38,
                             "local shortcut recorder must ignore modifier double-tap")
                window.makeFirstResponder(nil)
                app.settingsRouter.navigate(to: .tab(.shortcuts, highlightID: "hotkey-global-launcher"))
                try await Task.sleep(for: .milliseconds(350))
                let globalRecorders = views(content).compactMap { $0 as? HotKeyRecorderField }
                // Global shortcut recorder rejects Shift-only combos and local conflicts with explicit messages.
                guard let launcherRecorder = globalRecorders.first(where: { $0.label == "⌥ Space" }) else {
                    fatalError("Launcher global hotkey must have a native editable recorder")
                }
                launcherRecorder.mouseDown(with: click)
                precondition(window.firstResponder === launcherRecorder)
                launcherRecorder.keyDown(with: event(UInt16(kVK_ANSI_C), .shift, window: window))
                precondition(launcherRecorder.recording, "rejected Shift+C must stay in recording mode")
                precondition(launcherRecorder.rejectedMessage == NSLocalizedString("需要包含 ⌘、⌥ 或 ⌃", comment: ""))
                launcherRecorder.keyDown(with: event(UInt16(kVK_ANSI_Y), .command, window: window))
                precondition(launcherRecorder.recording, "rejected Command+Y must stay in recording mode")
                precondition(launcherRecorder.rejectedMessage?.contains(NSLocalizedString("快速预览", comment: "")) == true)
                window.makeFirstResponder(nil)
                precondition(recordingStates.last == false, "canceling global recording must restore global hotkeys")

                // Double-tap Option recording on global launcher shortcut persists and displays as ⌥ ×2.
                let parsedDoubleOpt = HotKeyRecorderField.parse("⌥ ⌥")
                precondition(parsedDoubleOpt.flags == .option && parsedDoubleOpt.key == "×2",
                             "double-tap Option must parse to Option flag with ×2 display")
                launcherRecorder.mouseDown(with: click)
                precondition(launcherRecorder.recording)
                // Non-basic modifiers (Caps Lock / Fn) must never trigger double-tap.
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_CapsLock), .capsLock, timestamp: 1.00, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_CapsLock), [], timestamp: 1.06, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_CapsLock), .capsLock, timestamp: 1.14, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_CapsLock), [], timestamp: 1.20, window: window))
                precondition(launcherRecorder.recording, "Caps Lock double-tap must be ignored")
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Function), .function, timestamp: 1.30, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Function), [], timestamp: 1.36, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Function), .function, timestamp: 1.44, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Function), [], timestamp: 1.50, window: window))
                precondition(launcherRecorder.recording, "Fn double-tap must be ignored")
                // Clean double-tap Option commits and persists.
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), .option, timestamp: 2.00, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), [], timestamp: 2.06, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), .option, timestamp: 2.16, window: window))
                launcherRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), [], timestamp: 2.22, window: window))
                try await Task.sleep(for: .milliseconds(100))
                precondition(!launcherRecorder.recording, "accepted double-tap Option must finish recording")
                precondition(app.preferences.hotKeyCode == DoubleTapModifier.sentinelKeyCode)
                precondition(app.preferences.hotKeyModifiers == UInt32(optionKey))
                precondition(app.preferences.hotKeyLabel == "⌥ ⌥")
                precondition(app.preferences.launcherHotKey.isDoubleTapModifier)
                precondition(app.preferences.launcherHotKey.menuKeyEquivalent.isEmpty,
                             "double-tap modifier must not produce a broken menu key equivalent")
                let afterDoubleTap = try AppModel(root: root)
                precondition(afterDoubleTap.preferences.hotKeyCode == DoubleTapModifier.sentinelKeyCode &&
                             afterDoubleTap.preferences.hotKeyModifiers == UInt32(optionKey) &&
                             afterDoubleTap.preferences.hotKeyLabel == "⌥ ⌥")

                // Another global recorder rejects conflicting double-tap Option, but accepts double-tap Shift.
                app.settingsRouter.navigate(to: .tab(.shortcuts, highlightID: "hotkey-global-agent"))
                try await Task.sleep(for: .milliseconds(480))
                let expanded = views(content).compactMap { $0 as? HotKeyRecorderField }
                guard let agentRecorder = expanded.first(where: { $0.label == "⌃⇧ A" }) else {
                    fatalError("Agent global hotkey must have a native editable recorder")
                }
                agentRecorder.mouseDown(with: click)
                precondition(agentRecorder.recording)
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), .option, timestamp: 3.00, window: window))
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), [], timestamp: 3.06, window: window))
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), .option, timestamp: 3.16, window: window))
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Option), [], timestamp: 3.22, window: window))
                precondition(agentRecorder.recording, "conflicting double-tap Option must stay in recording mode")
                precondition(agentRecorder.rejectedMessage?.contains(NSLocalizedString("唤起启动器", comment: "")) == true,
                             "conflict message must name the owning global action")
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Shift), .shift, timestamp: 4.00, window: window))
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Shift), [], timestamp: 4.06, window: window))
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Shift), .shift, timestamp: 4.16, window: window))
                agentRecorder.flagsChanged(with: flagsEvent(UInt16(kVK_Shift), [], timestamp: 4.22, window: window))
                try await Task.sleep(for: .milliseconds(100))
                precondition(!agentRecorder.recording && app.preferences.agentHotKeyLabel == "⇧ ⇧",
                             "double-tap Shift must be accepted for global shortcuts")

                for appearance in ["light", "dark"] {
                    app.preferences.appearance = appearance
                    try await Task.sleep(for: .milliseconds(200))
                    content.layoutSubtreeIfNeeded()
                    let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                    content.cacheDisplay(in: content.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/shortcut-edit-\(appearance).png"))
                }
                let launcher = LauncherModel(app: app, searchProviders: [])
                var prompts: [String] = []
                launcher.onAskAI = { prompts.append($0) }
                launcher.query = "hello shortcut"
                precondition(!launcher.handleActionKey(event(36, .control)))
                precondition(launcher.handleActionKey(event(36, [.shift, .command])))
                precondition(prompts == ["hello shortcut"])
                prompts.removeAll()
                var reveals = 0
                let field = CompletionTextField(frame: .zero)
                field.revealInFinder = { reveals += 1; return true }
                precondition(field.performKeyEquivalent(with: event(UInt16(kVK_ANSI_F), .command)))
                precondition(reveals == 1 && prompts.isEmpty)
                precondition(app.preferences.setShortcut(.askAI, .init(code: 38, modifiers: 4096, label: "⌃ J")))
                precondition(launcher.handleActionKey(event(38, .control)))
                precondition(prompts == ["hello shortcut"])
                precondition(!launcher.handleActionKey(event(36, .command)), "old AI shortcut must stop firing")
                let clipboard = ClipboardController(app: app)
                precondition(ClipboardHistoryAction.pasteKeepingOpen.shortcut == .clipboardPasteKeepingOpen)
                precondition(clipboard.handleActionKey(event(36, .option)))
                precondition(app.preferences.setShortcut(.clipboardPasteKeepingOpen, .init(code: 35, modifiers: 4096, label: "⌃ P")))
                precondition(clipboard.handleActionKey(event(35, .control)))
                precondition(!clipboard.handleActionKey(event(36, .option)), "old paste-keeping-open shortcut must stop firing")
                precondition(app.preferences.setShortcut(.clipboardCopy, .init(code: 38, modifiers: 4096, label: "⌃ J")))
                precondition(clipboard.handleActionKey(event(38, .control)))
                precondition(!clipboard.handleActionKey(event(36, .command)), "old clipboard shortcut must stop firing")
                precondition(app.preferences.setShortcut(.copyFile, LocalShortcutAction.copyFile.defaultShortcut))
                precondition(app.preferences.shortcut(.copyFile) == LocalShortcutAction.copyFile.defaultShortcut)
                var draft = "message"
                var sends = 0
                var agentPreferences = SettingsPreferences()
                precondition(!agentPreferences.setShortcut(.send, .init(code: 38, modifiers: 4096, label: "⌃ J")))
                precondition(!agentPreferences.setShortcut(.newline, .init(code: 40, modifiers: 4096, label: "⌃ K")))
                let composer = ComposerTextEditor(
                    height: .constant(44), isFocused: .constant(false), resetRevision: 0,
                    onTextChanged: { draft = $0 }, pasteAttachment: { _ in false }, pasteLongText: { _ in false },
                    submit: { sends += 1 }, shortcuts: agentPreferences)
                let host = NSHostingView(rootView: composer)
                host.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
                let composerWindow = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                composerWindow.contentView = host
                if !offscreen { composerWindow.makeKeyAndOrderFront(nil) }
                try await Task.sleep(for: .milliseconds(200))
                host.layoutSubtreeIfNeeded()
                let editor = views(host).compactMap { $0 as? NSTextView }.first!
                editor.string = draft
                precondition(editor.performKeyEquivalent(with: event(36, window: composerWindow)))
                precondition(sends == 1)
                precondition(editor.performKeyEquivalent(with: event(36, .shift, window: composerWindow)))
                precondition(editor.string.contains("\n") && sends == 1)
                editor.keyDown(with: event(36, window: composerWindow))
                precondition(sends == 2, "Return must retain the fixed send action")
                precondition(Keychain.systemOperationCount == 0)
                if offscreen { precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible)) }
                print("Local actions and fixed keyboard operations: migration, conflict scopes, persistence, native recording, reset, launcher, clipboard and AI composer dispatch passed")
                exit(0)
            } catch { fatalError("\(error)") }
        }
        NSApp.run()
    }
}
