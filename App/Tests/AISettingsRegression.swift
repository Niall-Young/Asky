import AppKit
import os
import Carbon.HIToolbox
import Contracts
import DirectActions
import SwiftUI
import LocalStore
import ToolService

@main @MainActor
enum AISettingsRegression {
    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }

    static func settle(_ root: NSView, _ duration: Int = 310) async throws {
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(duration))
        root.layoutSubtreeIfNeeded()
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: { $0.isVisible }))
    }

    static func testAI(_ app: AppModel) async throws {
        let probe = DSActionProbe()
        let router = app.settingsRouter
        router.selectTab(.agent)
        let size = NSSize(width: SettingsMetrics.detailMinimumWidth, height: 1440)
        let win = SettingsEditingWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                        backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        let host = NSHostingView(rootView: AgentSettingsView(app: app)
            .frame(width: size.width, height: size.height).environment(app.settingsToast).environment(\.dsActionProbe, probe))
        win.contentView = host
        try await settle(host)
        func editor(_ alias: String) -> NSTextField {
            let fields = views(host).compactMap { $0 as? NSTextField }.filter { $0.isEditable && $0.stringValue == alias }
            precondition(fields.count == 1, "Missing alias " + alias)
            return fields[0]
        }
        let before = app.preferences.disabledSearchCommands
        let chat = app.commandKeyword("newChat")
        let chatKey = CommandShortcut.launcher(app, commandID: "newChat").label
        precondition(chat == "newchat" && app.commandKeyword("ai") == "ai")
        _ = editor(chat)
        let id = "ai"
        let alias = "asklane"
        let title = L10n.text("询问 AI")
        let target = editor(id)
        let rect = target.convert(target.bounds, to: host)
        let recorder = views(host).compactMap { $0 as? HotKeyRecorderField }.first {
            abs($0.convert($0.bounds, to: host).midY - rect.midY) <= 1
        }!
        precondition(recorder.allowsDoubleTapModifier && !recorder.allowsPlainKey)
        app.onPanelHotKeyChange = { panel, _, _ in panel.id == id }
        let key = UInt32(kVK_ANSI_3), label = "⌃⌥⇧ 3"
        let modifiers = UInt32(controlKey | optionKey | shiftKey)
        precondition(recorder.apply(key, modifiers, label) == .accepted)
        precondition(app.preferences.searchCommandHotKeys?[id]?.code == key)
        precondition(CommandShortcut.launcher(app, commandID: id).label == label)
        precondition(win.makeFirstResponder(target))
        try await settle(host, 60)
        let text = target.currentEditor() as! NSTextView
        text.selectAll(nil)
        text.insertText(alias, replacementRange: text.selectedRange())
        precondition(win.makeFirstResponder(nil))
        try await settle(host, 140)
        precondition(app.preferences.commandKeywords[id] == alias)
        probe.actions["check:" + title]!()
        try await settle(host, 120)
        precondition(!app.isSearchCommandEnabled(id) && app.preferences.disabledSearchCommands == before.union([id]))
        var mounted = false
        router.didMountHighlight = { target, _ in if target == "command-" + id { mounted = true } }
        let hit = SettingsSearchIndex.search(alias, app: app).first { $0.id == "cmd-search-" + id }!
        router.navigate(to: hit.destination)
        try await settle(host, 240)
        precondition(mounted && router.selectedTab == .agent && router.highlightTargetID == "command-" + id)
        router.didMountHighlight = nil
        try await settle(host)
        _ = editor(alias)
        precondition(app.preferences.searchCommandHotKeys?[id]?.code == key)
        probe.actions["check:" + title]!()
        precondition(app.isSearchCommandEnabled(id) && app.preferences.disabledSearchCommands == before)
        CommandShortcut.launcher(app, commandID: id).clear()
        precondition(app.preferences.searchCommandHotKeys?[id] == nil)
        _ = try app.commandCoordinator.saveLauncherKeyword(id, for: id).get()
        precondition(app.preferences.commandKeywords[id] == nil)
        precondition(app.commandKeyword("newChat") == chat)
        precondition(CommandShortcut.launcher(app, commandID: "newChat").label == chatKey)
        app.onPanelHotKeyChange = nil
        router.triggerHighlight(nil)
        try await settle(host)
        print("PASS ai alias, shortcut apply/clear, toggle, command-ai highlight, independent of newChat")
    }

    static func testDataSources(_ app: AppModel) async throws {
        let probe = DSActionProbe()
        app.settingsRouter.selectTab(.dataAndMCP)
        let host = NSHostingView(rootView: SettingsView(app: app)
            .environment(app.settingsToast).environment(\.dsActionProbe, probe)
            .frame(width: SettingsMetrics.detailMinimumWidth, height: 1600))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        try await settle(host)
        let original = app.settings.enabledSources
        let toggle = probe.actions["switch:" + L10n.text("记事本")]!
        toggle()
        precondition(app.settings.enabledSources == original.symmetricDifference([.notepad]))
        toggle()
        precondition(app.settings.enabledSources == original)
        precondition(app.settings.notesFolders.isEmpty)
        app.settingsRouter.dataAndMCPPath = [.notesFolders]
        try await settle(host)
        precondition(app.settingsRouter.dataAndMCPPath == [.notesFolders])
    }

    // Confirm that the migrated provider editor retains the native secure editor
    // used by the legacy Settings field, including when the draft is prefilled.
    static func testSecureFields() async throws {
        let host = NSHostingView(rootView: VStack {
            SettingsSecureField("API Key", text: .constant("synthetic-old"))
            ProviderCredentialCell(title: "API Key", text: .constant("synthetic-new"), placeholder: "")
        }.frame(width: SettingsMetrics.detailMinimumWidth))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        try await settle(host)
        let fields = views(host).compactMap { $0 as? NSSecureTextField }
        precondition(Set(fields.map(\.stringValue)) == ["synthetic-old", "synthetic-new"])
    }

    static func testWindowPlacement() throws {
        let screen = WindowRoomScreen(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), isPrimary: true, localizedName: "Display")
        let original = WindowRoomItem(bundleIdentifier: "example.app", applicationName: "Example", placement: .relative(.leftHalf))
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as! [String: Any]
        legacy.removeValue(forKey: "usesPreferredGap")
        var item = try JSONDecoder().decode(WindowRoomItem.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(item.usesPreferredGap)
        let spaced = WindowRoomEngine.resolvePlacement(for: item, screens: [screen], gap: 12)!
        item.usesPreferredGap = false
        let saved = try JSONDecoder().decode(WindowRoomItem.self, from: JSONEncoder().encode(item))
        let flush = WindowRoomEngine.resolvePlacement(for: saved, screens: [screen], gap: 12)!
        precondition(flush.frame.minX == 0 && spaced.frame.minX > flush.frame.minX)
        print("PASS legacy and saved window gap placements", spaced.frame, flush.frame)
    }

    static func testRoomActivation(_ app: AppModel) throws {
        let original = app.preferences.windowRooms
        defer { app.preferences.windowRooms = original }
        var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            WindowRoom(name: "Test", keyword: "test-room"))) as! [String: Any]
        payload.removeValue(forKey: "isEnabled")
        let room = try JSONDecoder().decode(WindowRoom.self, from: JSONSerialization.data(withJSONObject: payload))
        precondition(room.isEnabled)
        app.preferences.upsertWindowRoom(room)
        func toggle(_ expected: String) {
            let current = app.preferences.windowRoom(id: room.id)!
            let row = WindowRoomSettingsRow(app: app, room: current, enabled: true, shortcutWidth: DSSizing.shortcutColumn,
                onRestore: { preconditionFailure() }, onEdit: { preconditionFailure() }, onDelete: { preconditionFailure() })
            guard case let .action(title, _, _, _, disabled, handler) = row.menuItems[3] else { preconditionFailure() }
            precondition(!disabled && title == expected)
            handler()
        }
        toggle(L10n.text("停用", table: .launcher))
        let stored = app.preferences.windowRoom(id: room.id)!
        let decoded = try JSONDecoder().decode(WindowRoom.self, from: JSONEncoder().encode(stored))
        precondition(!decoded.isEnabled && decoded.keyword == room.keyword)
        precondition(app.preferences.enabledWindowRoom(id: room.id) == nil)
        precondition(!app.preferences.enabledWindowRooms.contains(where: { $0.id == room.id }))
        var prefs = app.preferences
        prefs.windowManagementEnabled = true
        var bound = decoded
        bound.hotKey = WindowShortcutSpec(code: 13, modifiers: 7680, label: "⌃⌥⇧⌘ W")
        prefs.windowRooms = [bound]
        precondition(HotKeyManager.bindings(in: prefs)[.windowRoom(room.id)] == nil)
        prefs.windowRooms[0].isEnabled = true
        precondition(HotKeyManager.bindings(in: prefs)[.windowRoom(room.id)]?.code == 13)
        toggle(L10n.text("启用"))
        precondition(app.preferences.enabledWindowRoom(id: room.id) == room)
        print("PASS room menu disable, persistence, hotkey exclusion, legacy decode and re-enable")
    }

    static func testModelHeight(_ app: AppModel) async throws {
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: ModelProfileEditorDialog(app: app, initialProfileID: nil,
                onSaved: { _ in preconditionFailure() }, close: {}).environment(\.colorScheme, scheme))
            var heights: [CGFloat] = []
            DSSettingsMeasurement.record = { role, frame in
                if role == "dialog" { heights.append(frame.height) }
                if role == "cell" { precondition(frame.height == 46) }
            }
            defer { DSSettingsMeasurement.record = nil }
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            try await settle(host)
            let original = host.fittingSize
            let chooser = views(host).compactMap { $0 as? SettingsChoiceAnchorView }
                .first { $0.itemTitles.count == ModelProviderPreset.all.count + 1 }!
            chooser.selectItem(at: ModelProviderPreset.all.count)
            try await settle(host, 120)
            precondition(host.fittingSize == original)
            let fields = views(host).compactMap { $0 as? NSTextField }.filter(\.isEditable)
            precondition(fields.count >= 2)
            for field in fields {
                guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                    preconditionFailure("Missing active native editor")
                }
                for value in ["x", "https://example.invalid/v1", String(repeating: "k", count: 96)] {
                    editor.selectAll(nil)
                    editor.insertText(value, replacementRange: editor.selectedRange())
                    try await settle(host, 50)
                    precondition(host.fittingSize == original)
                }
                window.makeFirstResponder(nil)
            }
            for index in [0, 1, ModelProviderPreset.all.count] {
                chooser.selectItem(at: index)
                try await settle(host, 100)
                precondition(host.fittingSize == original)
            }
            precondition(!heights.isEmpty && heights.allSatisfy { $0 == original.height })
            print("PASS \(scheme) model API address, key, provider changes height \(original.height), Δh=0")
        }
    }

    static func testLauncherSwitches(_ app: AppModel) async throws {
        let original = app.preferences
        defer { app.preferences = original }
        let model = LauncherModel(app: app, searchProviders: [], terminalOpener: { _, _, _ in
            preconditionFailure("Disabled terminal executed")
        })
        let raw = app.settings.terminalCommandKeyword + " echo"
        for disableModule in [true, false] {
            app.preferences.terminalEnabled = !disableModule
            if !disableModule { app.preferences.disabledSearchCommands.insert("terminal") }
            model.query = raw
            precondition(!model.isTerminalScope && !PanelCommand.terminal.isAvailable(in: app))
            if case .terminal = model.router.route(raw) { fatalError("Disabled terminal parsed") }
            model.runTerminal("echo")
            precondition(model.terminalTask == nil)
        }
        app.preferences.disabledSearchCommands.remove("terminal")
        model.query = raw
        precondition(model.isTerminalScope && PanelCommand.terminal.isAvailable(in: app))
        app.preferences.fileSearchEnabled = false
        precondition(!app.preferences.includesRootFiles && !PanelCommand.files.isAvailable(in: app))
        model.setFilter(.files)
        precondition(model.filter != .files)
        let restored = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(!restored.fileSearchEnabled && restored.showFilesInRootSearch)
        app.preferences.fileSearchEnabled = true
        precondition(app.preferences.includesRootFiles && PanelCommand.files.isAvailable(in: app))
        print("PASS launcher file provider and terminal parsing, registration, execution and preferences")
    }

    static func captureUnifiedSettings(_ app: AppModel, scheme: ColorScheme,
                                       images: inout [String: [NSBitmapImageRep]]) async throws {
        let defaults = app.preferences
        defer { app.preferences = defaults }
        let width: CGFloat = 620
        let fixture = SettingsEditingWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 860),
                                             styleMask: .borderless, backing: .buffered, defer: false)
        fixture.isReleasedWhenClosed = false
        fixture.appearance = NSApp.appearance
        defer { fixture.close() }
        let probe = DSActionProbe()
        var samples: [String: [CGRect]] = [:]
        DSSettingsMeasurement.record = { role, frame in samples[role, default: []].append(frame) }
        defer { DSSettingsMeasurement.record = nil }
        func mount(_ view: some View, height: CGFloat) async throws -> NSView {
            let host = NSHostingView(rootView: view.environment(app.settingsToast).environment(\.dsActionProbe, probe)
                .environment(\.settingsControlSurface, .page)
                .frame(width: width, height: height).background(DSColor.Background.grouped)
                .environment(\.colorScheme, scheme).environment(\.displayScale, 2))
            fixture.setContentSize(CGSize(width: width, height: height))
            host.wantsLayer = true
            let container = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            container.wantsLayer = true
            host.frame = container.bounds
            container.addSubview(host)
            fixture.contentView = container
            try await settle(host, 480)
            return host
        }
        func press(_ title: String) async throws {
            guard let action = probe.actions[title] else { fatalError("Missing \(title) in \(probe.actions.keys)") }
            action()
            try await settle(fixture.contentView!, 420)
        }
        func save(_ name: String) throws {
            images[name, default: []].append(try OffscreenWindowRenderer.capture(fixture))
            print("PASS", name, scheme)
        }
        app.settingsRouter.selectTab(.shortcuts)
        GlobalHotKeySlot.launcher.write(.init(code: 49, modifiers: 256, label: "⌘ Space"), into: &app.preferences)
        let host = try await mount(ShortcutsSettingsView(app: app), height: 1250)
        let ids = ShortcutsSettingsView.commandIDs
        precondition(Set(ids).count == ids.count && ShortcutCategory.allCases.count == 6)
        precondition(probe.actions["shortcut-scope"] == nil && probe.actions["shortcut-filter"] != nil)
        func recorders() -> [HotKeyRecorderField] { views(host).compactMap { $0 as? HotKeyRecorderField } }
        precondition(recorders().count == 2)
        let fields = recorders()
        let idle = fields.map { $0.convert($0.bounds, to: host) }
        precondition(samples["resetEnabled"]?.last?.width == 28 && samples["resetDisabled"]?.last?.width == 28)
        for inside in [true, false] {
            for field in fields { field.onHover?(inside) }
            try await settle(host, 100)
            precondition(fields.map { $0.convert($0.bounds, to: host) } == idle)
            precondition(fields.allSatisfy { $0.destination?.showsClear == false && $0.bounds.height == 28 })
        }
        print("PASS default shortcut cards hover Δx=Δy=Δwidth=0", scheme, idle)
        try await press(ShortcutCategory.commands.title)
        precondition(recorders().count == 2)
        try await press(SettingsTab.clipboard.title)
        precondition(recorders().count == 3)
        let leading = samples["nameHeader"]!.last!.minX
        precondition(samples["groupHeader"]?.last?.minX == leading)
        precondition(samples["nestedHeader"]?.last?.minX == leading)
        precondition(samples["card"]!.contains { $0.minX + 16 == leading })
        print("PASS group/name/subgroup Δx=0, inset 16", leading, scheme)
        try save("01-shortcuts-unified-2level")
        try await press(ShortcutCategory.commands.title)
        try await press(ShortcutCategory.local.title)
        precondition(recorders().filter(\.allowsPlainKey).count == LocalShortcutAction.allCases.filter(\.isConfigurable).count)
        try await press(SettingsTab.general.title)
        precondition(recorders().filter(\.allowsPlainKey).count == LocalShortcutAction.allCases.filter(\.isConfigurable).count - 2)
        try await press(SettingsTab.general.title)
        precondition(samples["nestedHeader"]?.last?.minX == leading)
        try save("01c-shortcuts-local")
        try await press("shortcut-filter")
        let anchor = views(host).compactMap { $0 as? SettingsChoiceAnchorView }.first { $0.isMenuOpen }!
        precondition(anchor.itemTitles == ShortcutCategory.allCases.map(\.title) + [L10n.text("清除筛选")])
        anchor.selectItem(at: 0)
        try await settle(host)
        precondition(recorders().count == 2)
        anchor.selectItem(at: 5)
        try await settle(host)
        precondition(recorders().count > 2 && anchor.isMenuOpen)
        try save("01b-shortcuts-filter-popover")
        anchor.selectItem(at: 6)
        try await settle(host)
        precondition(probe.actions[ShortcutCategory.commands.title] != nil)
        anchor.selectItem(at: 0)
        anchor.closeMenu()
        try await settle(host)
        precondition(recorders().count == 2)
        let filtered = try await mount(ShortcutsSettingsView(app: app, query: SettingsTab.clipboard.title), height: 760)
        func hasClipboard() -> Bool {
            views(filtered).compactMap { $0 as? HotKeyRecorderField }.contains {
                $0.label == GlobalHotKeySlot.clipboard.shortcut(in: app.preferences).label
            }
        }
        precondition(hasClipboard())
        try await press("shortcut-filter")
        let filter = views(filtered).compactMap { $0 as? SettingsChoiceAnchorView }.first { $0.isMenuOpen }!
        filter.selectItem(at: 0)
        try await settle(filtered)
        precondition(!hasClipboard())
        filter.selectItem(at: 1)
        try await settle(filtered)
        precondition(hasClipboard())
        filter.closeMenu()
        print("PASS intersection of search and multi-selection")
        app.settingsRouter.selectTab(.systemActions)
        let actions = try await mount(SystemActionsSettingsView(app: app), height: 980)
        let initial = app.preferences.resolvedSystemActionsMenuBarIDs
        let hover = initial.last!
        try await press("hover:" + hover.rawValue)
        try save("02c-system-actions-hover")
        try await press("add:" + L10n.text("菜单栏开关项", table: .systemActions))
        let picker = views(actions).compactMap { $0 as? SettingsChoiceAnchorView }.first { $0.isMenuOpen }!
        precondition(picker.itemTitles.count + initial.count == SettingsPreferences.menuBarEligibleSystemActions.count)
        let header = samples["listSearch"]!.last!, results = samples["listResults"]!.last!
        precondition(abs(header.maxY - results.minY) <= 0.5 && header.height == SettingsChoiceLayout.searchHeaderTotalHeight)
        let candidates = SettingsPreferences.menuBarEligibleSystemActions.filter { !initial.contains($0.id) }
        func key(_ code: UInt16) {
            precondition(!fixture.isVisible && !NSApp.isActive)
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                windowNumber: fixture.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!)
        }
        func verifyFocus() {
            let editors = views(fixture.contentView!).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
            precondition(editors.contains { $0.currentEditor() != nil && $0.currentEditor() === fixture.firstResponder },
                         "Menu search did not receive focus: " + String(describing: fixture.firstResponder))
        }
        verifyFocus()
        try save("02b-system-actions-menubar-card")
        key(53)
        try await settle(actions, 410)
        precondition(!picker.isMenuOpen && app.preferences.resolvedSystemActionsMenuBarIDs == initial)
        precondition(actions.window === fixture && app.settingsRouter.selectedTab == .systemActions)
        let add = "add:" + L10n.text("菜单栏开关项", table: .systemActions)
        try await press(add)
        verifyFocus()
        key(126)
        key(36)
        try await settle(actions, 410)
        precondition(app.preferences.resolvedSystemActionsMenuBarIDs == initial + [candidates.first!.id])
        try await press("minus:" + L10n.text(candidates.first!.titleKey, table: .systemActions))
        try await press(add)
        for _ in 0...candidates.count { key(125) }
        key(76)
        try await settle(actions, 410)
        let updated = app.preferences.resolvedSystemActionsMenuBarIDs
        precondition(updated == initial + [candidates.last!.id])
        print("PASS fixed search header, autofocus, Esc, bounded arrows, Return and keypad Enter", scheme, header, results)
        let added = SystemActionCatalog.action(for: updated.last!)
        try await press("minus:" + L10n.text(added.titleKey, table: .systemActions))
        precondition(app.preferences.resolvedSystemActionsMenuBarIDs == initial)
        app.settingsRouter.selectTab(.systemSettings)
        app.preferences.systemSettingsEnabled = true
        _ = try await mount(SystemSettingsExtensionView(app: app), height: 1120)
        try save("03b-system-settings-unified")
        let entries = VStack(spacing: DSSpacing.sectionGap) {
            CommandsAndAliasesSettingsView(app: app, selectedTab: .shortcut,
                loadShortcutNames: { ["Make QR Code", "Shazam shortcut", "Text Last Image"] }).frame(height: 540)
            ExcludedApplicationsBlock(app: app).padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
        }
        _ = try await mount(entries, height: 765)
        try save("04b-action-entry-alignment")
        _ = try await mount(ExternalMCPDetail(app: app, id: "offline-tools",
            state: .init(name: "MCP", enabled: true, status: .failed("Offline")), back: {}), height: 500)
        try save("05b-mcp-tools-retry")
        _ = try await mount(PluginExtensionSettingsView(app: app), height: 750)
        try save("06b-plugin-empty")
        _ = try await mount(SearchExtensionSettingsView(app: app), height: 720)
        try save("07b-file-search")
        _ = try await mount(TerminalExtensionSettingsView(app: app), height: 550)
        try save("08b-terminal")

        app.settingsRouter.selectTab(.agent)
        let agent = try await mount(AgentSettingsView(app: app), height: 660)
        let pane = views(agent).compactMap { $0 as? NSScrollView }.max { $0.bounds.height < $1.bounds.height }!
        pane.contentView.scroll(to: CGPoint(x: 0, y: 268))
        pane.reflectScrolledClipView(pane.contentView)
        try await settle(agent, 450)
        precondition(pane.contentView.bounds.minY == 268)
        try save("11b-agent-scroll")
        try await captureSettingsDetails(app, scheme: scheme, images: &images)

        app.settingsRouter.selectTab(.snippets)
        app.preferences.snippetsEnabled = true
        let first = app.snippets.first!
        let link = app.preferences.quicklinks.first!
        let preset = app.preferences.quickActions.actions.first!
        let records: [SettingsPreferences.RecordID] = [.quickAction(preset.id), .quicklink(link.id)]
        for id in records { app.recordEnabled(id).wrappedValue = false }
        precondition(!PanelCommand.quicklink(link.id).isAvailable(in: app))
        precondition(app.preferences.quickActions.active(preset.id) == nil)
        let snippets = try await mount(SnippetsExtensionSettingsView(app: app), height: 1170)
        func menus() -> [SettingsMoreMenuAnchorView] {
            views(snippets).compactMap { $0 as? SettingsMoreMenuAnchorView }
        }
        func toggle(_ menu: SettingsMoreMenuAnchorView) async throws {
            menu.openMenu()
            let model = SettingsMoreMenuPresenter.shared.activeOverlay!.model
            model.onInvoke(model.entries[1].id)
            try await settle(snippets, 420)
        }
        let disable = [L10n.text("编辑"), L10n.text("停用", table: .launcher), L10n.text("删除")]
        let enable = [L10n.text("编辑"), L10n.text("启用"), L10n.text("删除")]
        let snippetMenus = menus().filter { $0.itemTitles == disable }
        precondition(snippetMenus.count == 2)
        try await toggle(snippetMenus[0])
        let stored = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(stored.disabledRecords == app.preferences.disabledRecords && stored.disabledRecords.count == 4)
        precondition(stored.activeQuicklinks.isEmpty && stored.quickActions.active(preset.id) == nil)
        precondition(SnippetSearch.search("", in: app.snippets, searchFields: SnippetCommand.searchFields).count == 1)
        let active = menus().first { $0.itemTitles == disable }!
        active.hoverAction?(true)
        try await settle(snippets)
        let entry = samples["entryButton"]!.last { $0.maxX <= width }!
        let more = active.convert(active.bounds, to: snippets)
        precondition(entry.size == CGSize(width: 24, height: 24) && more.size == entry.size && entry.midX == more.midX, "entry=\(entry), more=\(more)")
        print("PASS creation and more column Δx=0", entry, more)
        try save("10c-snippets-hover")
        active.openMenu()
        try await settle(snippets)
        try save("10b-snippets-icons-and-menu")
        SettingsMoreMenuPresenter.shared.dismiss(animated: false)
        try await toggle(menus().first { $0.itemTitles == enable }!)
        for id in records { app.recordEnabled(id).wrappedValue = true }
        precondition(app.snippets.first(where: { $0.id == first.id })!.enabled && app.snippets.allSatisfy(\.enabled))
        precondition(PanelCommand.quicklink(link.id).isAvailable(in: app))
        precondition(app.preferences.quickActions.active(preset.id) != nil)
        print("PASS record menus disable, persist, re-enable", scheme)
    }

    static func captureSettingsDetails(_ app: AppModel, scheme: ColorScheme,
                                       images: inout [String: [NSBitmapImageRep]]) async throws {
        let width: CGFloat = 620
        let window = SettingsEditingWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 400),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSApp.appearance
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let probe = DSActionProbe()
        var frames: [String: [CGRect]] = [:]
        let original = DSSettingsMeasurement.record
        DSSettingsMeasurement.record = { role, rect in frames[role, default: []].append(rect) }
        defer { DSSettingsMeasurement.record = original }
        func mount(_ view: some View, height: CGFloat) async throws -> NSView {
            frames = [:]
            window.setContentSize(CGSize(width: width, height: height))
            let host = NSHostingView(rootView: view.environment(app.settingsToast).environment(\.dsActionProbe, probe)
                .environment(\.settingsControlSurface, .page).padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
                .frame(width: width, height: height).background(DSColor.Background.grouped)
                .environment(\.colorScheme, scheme).environment(\.displayScale, 2))
            host.wantsLayer = true
            window.contentView = host
            try await settle(host, 400)
            return host
        }
        func save(_ name: String) throws {
            precondition(!window.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
            images[name, default: []].append(try OffscreenWindowRenderer.capture(window))
            print("PASS", name, scheme)
        }
        precondition(DSButton.infoInk(hovered: false) == DSColor.Icon.tertiary)
        precondition(DSButton.infoInk(hovered: true) == DSColor.Icon.secondary)
        let info = DSSectionCard(heading: L10n.text("不包含")) {
            BackupExclusion(asset: "Settings-clipboard", title: "剪贴板历史",
                            detail: "仅备份剪贴板设置，复制过的内容留在本机", pinnedTitle: .constant(nil))
            BackupExclusion(asset: "MingCute-chat_2", title: "对话历史与记忆",
                            detail: "对话、附件、人设与记忆文件留在本机", pinnedTitle: .constant(nil))
            BackupExclusion(asset: "Settings-plugins", title: "已安装的插件",
                            detail: "换机后需重新安装插件", pinnedTitle: .constant(nil))
            BackupExclusion(asset: "Settings-mcp", title: "MCP 授权",
                            detail: "新设备需重新授权 MCP 客户端", pinnedTitle: .constant(nil))
            BackupExclusion(asset: "Settings-permissions", title: "系统权限",
                            detail: "系统权限和文件夹访问授权仅在本机有效", pinnedTitle: .constant(nil))
        }
        _ = try await mount(info, height: 252)
        try save("01-info-icons-tertiary")

        let providers = DSSectionCard(heading: L10n.text("本机 AI")) {
            ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                LocalAIProviderRow(app: app, provider: provider, result: .constant(nil))
                    .settingsRow(installed: provider != .cursor && provider != .opencode)
            }
        }
        _ = try await mount(providers, height: 312)
        let connect = frames["providerConnect"]!, refresh = frames["providerRefresh"]!
        let all = connect + refresh
        print("CLI", scheme, all, frames["providerTag"]!)
        precondition(Set(connect.map(\.minY)).count == 3 && Set(refresh.map(\.minY)).count == 2)
        precondition(all.allSatisfy { $0.maxX == connect[0].maxX && $0.height == 24 && $0.width == connect[0].width })
        precondition(frames["providerTag"]!.allSatisfy { refresh[0].minX - $0.maxX == 8 })
        try save("02-models-local-ai-refresh-button")

        let room = WindowRoom(name: "工作空间", items: [
            WindowRoomItem(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", placement: .preset(.leftHalf)),
            WindowRoomItem(bundleIdentifier: "com.apple.Notes", applicationName: "备忘录", placement: .preset(.rightHalf))
        ])
        app.preferences.windowManagementEnabled = true
        app.preferences.windowManagementShowInLauncher = true
        let rooms = VStack(spacing: DSSpacing.sectionGap) {
            DSSectionCard(heading: L10n.text("指令与快捷键")) {
                WindowCommandRows(app: app, commands: Array(WindowTilingCatalog.all.prefix(2)))
            }
            DSSectionCard(heading: L10n.text("多窗口场景")) {
                WindowRoomSettingsRow(app: app, room: WindowRoom(name: "设计评审", items: room.items), enabled: true,
                    shortcutWidth: app.preferences.windowCommandColumnWidth, onRestore: {}, onEdit: {}, onDelete: {})
                WindowRoomSettingsRow(app: app, room: room, enabled: true,
                    shortcutWidth: app.preferences.windowCommandColumnWidth, onRestore: {}, onEdit: {}, onDelete: {})
            }
        }.frame(maxHeight: .infinity, alignment: .top).padding(.top, DSSpacing.md)
        let roomHost = try await mount(rooms, height: 508)
        let fields = views(roomHost).compactMap { $0 as? HotKeyRecorderField }
        let slots = fields.map { $0.convert($0.bounds, to: roomHost) }
        let aliases = frames["windowAlias"] ?? []
        print("Window columns", scheme, aliases, slots, frames["cell"] ?? [])
        precondition(slots.count == 4 && Set(slots.map(\.minX)).count == 1 && Set(slots.map(\.width)).count == 1, "Recorder frames \(slots), aliases \(aliases)")
        precondition(aliases.count >= 4 && Set(aliases.map(\.minX)).count == 1, "Alias frames \(aliases)")
        precondition(frames["cell"]?.last?.height == 46)
        let anchors = views(roomHost).compactMap { $0 as? SettingsMoreMenuAnchorView }
        precondition(anchors.count == 2)
        let ordered = anchors.sorted { $0.convert($0.bounds, to: roomHost).minY < $1.convert($1.bounds, to: roomHost).minY }
        let menu = roomHost.isFlipped ? ordered[1] : ordered[0]
        precondition(menu.itemTitles == [L10n.text("恢复"), L10n.text("编辑"), L10n.text("复制"), L10n.text("停用", table: .launcher), L10n.text("删除")])
        menu.openMenu()
        try await settle(roomHost, 400)
        try save("03-window-rooms-single-row-and-menu")
        SettingsMoreMenuPresenter.shared.dismiss(animated: false)

        var calls = 0
        app.onRebuildFileIndex = { calls += 1 }
        app.rebuildFileIndex()
        app.rebuildFileIndex()
        precondition(calls == 1 && app.fileIndexStatus.isIndexing)
        app.fileIndexStatus = .failed(message: "索引重建失败")
        app.rebuildFileIndex()
        precondition(calls == 2 && app.fileIndexStatus.isIndexing)
        app.onRebuildFileIndex = nil
        app.fileIndexStatus = .idle
        let states = try await indexStates()
        let index = VStack(spacing: DSSpacing.sectionGap) {
            ForEach(states.indices, id: \.self) { index in
                DSSectionCard(heading: L10n.text("本地索引")) {
                    FileIndexStatusRow(status: states[index], rebuild: {})
                }
            }
        }
        _ = try await mount(index, height: CGFloat(122 * states.count + 28))
        try save("04-file-search-reindex-progress")

        app.preferences.disabledSystemActions.removeAll()
        let action = SystemActionCatalog.action(for: .ejectDisks)
        let label = L10n.text(action.titleKey, table: .systemActions)
        let collapsedProbe = DSActionProbe()
        let commands = VStack(spacing: DSSpacing.sectionGap) {
            ForEach(0..<2) { index in
                DSSectionCard(heading: L10n.text("系统动作")) {
                    SystemActionSettingsRow(app: app, action: action, featureEnabled: true)
                        .environment(\.dsActionProbe, index == 0 ? collapsedProbe : probe)
                    SystemActionSettingsRow(app: app, action: SystemActionCatalog.action(for: .darkMode), featureEnabled: true)
                }
            }
        }
        let host = try await mount(commands, height: 438)
        let before = views(host).compactMap { $0 as? HotKeyRecorderField }.map { $0.convert($0.bounds, to: host).minX }
        guard let expand = probe.actions[label] else { fatalError("Missing disclosure") }
        expand()
        try await settle(host, 450)
        let after = views(host).compactMap { $0 as? HotKeyRecorderField }.map { $0.convert($0.bounds, to: host).minX }
        precondition(before.count == 4 && before == after && Set(after).count == 1)
        for role in ["catalogAlias", "check", "artwork"] {
            let samples = frames[role] ?? []
            precondition(samples.count >= 4 && Set(samples.map(\.minX)).count == 1, "\(role) \(samples)")
        }
        precondition(!views(host).contains { $0 is SettingsDialogOverlay })
        print("Inline", scheme, before, after, SystemActionCatalog.all.filter(SystemActionSettingsRow.hasConfigurableParameters).map(\.titleKey))
        try save("05-command-inline-disclosure")
        let confirmation = "switch:" + L10n.text("执行前弹出确认提醒", table: .systemActions)
        let previous = app.preferences.systemActionRequiresConfirmation(action)
        guard let toggle = probe.actions[confirmation] else { fatalError("Missing inline switch") }
        toggle()
        try await settle(host)
        precondition(app.preferences.systemActionRequiresConfirmation(action) != previous)
        probe.actions[confirmation]?()
        try await settle(host)
        precondition(app.preferences.systemActionRequiresConfirmation(action) == previous)
        expand()
        try await settle(host, 400)
    }

    static func indexStates() async throws -> [LocalFileIndex.BuildStatus] {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for n in 0..<1536 {
                let name = String(UnicodeScalar(0x4e00 + n)!) + "文档.txt"
                try Data().write(to: folder.appending(path: name))
            }
        }.value
        let index = LocalFileIndex(cacheDirectory: nil)
        let events = OSAllocatedUnfairLock(initialState: [LocalFileIndex.BuildStatus]())
        index.onBuildStatusChanged = { [weak index] in
            guard let status = index?.buildStatus else { return }
            events.withLock { $0.append(status) }
        }
        index.configure(scopes: [folder], excluded: [], allowProtectedFolders: true)
        for _ in 0..<600 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(20)) }
        guard case .completed(1536, _) = index.buildStatus else { fatalError("Initial scan failed") }
        events.withLock { $0.removeAll() }
        index.rebuild()
        for _ in 0..<600 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(20)) }
        let history = events.withLock { $0 }
        print("Index events", history)
        guard case .completed(1536, _) = index.buildStatus,
              let scan = history.last(where: { if case .indexing(_, nil) = $0 { true } else { false } }),
              let known = history.last(where: { if case .indexing(_, .some) = $0 { true } else { false } })
        else { fatalError("Missing index transitions") }
        return [scan, known, index.buildStatus]
    }

    static func captureSettings(_ app: AppModel, output: URL) async throws {
        let room = WindowRoom(name: "工作空间", items: [
            WindowRoomItem(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", placement: .preset(.leftHalf)),
            WindowRoomItem(bundleIdentifier: "com.apple.Notes", applicationName: "备忘录", placement: .preset(.rightHalf))
        ])
        app.upsertSnippet(Snippet(name: "工作邮箱", content: "hello@example.com", keyword: ";mail"))
        app.upsertSnippet(Snippet(name: "备用邮箱", content: "other@example.com", keyword: ";other"))
        app.preferences.quicklinks = [Quicklink(name: "项目文档", template: "~/Documents/Project", keyword: "docs")]
        var images: [String: [NSBitmapImageRep]] = [:]
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            app.preferences.appearance = dark ? "dark" : "light"
            app.settingsRouter.selectTab(.dataAndMCP)
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSApp.appearance
            window.setContentSize(SettingsWindow.initialSize)
            let root = window.contentView!
            try await settle(root, 570)
            images["30-data-sources-wired", default: []].append(try OffscreenWindowRenderer.capture(window))
            app.settingsRouter.navigate(to: .dataAndMCP(.mcp, route: .addExternalMCP))
            try await settle(root, 450)
            let overlays = views(root).compactMap { $0 as? SettingsDialogOverlay }
            precondition(overlays.count == 1 && root.bounds.contains(overlays[0].card.frame))
            images["dialog-mcp-add", default: []].append(try OffscreenWindowRenderer.capture(window))
            app.settingsRouter.dataAndMCPPath = []
            try await settle(root)
            precondition(!views(root).contains { $0 is SettingsDialogOverlay })

            func capture(_ name: String, _ content: some View, height: CGFloat) async throws {
                let size = NSSize(width: name.hasPrefix("06-") ? 800 : 680, height: height)
                let host = NSHostingView(rootView: content.environment(app.settingsToast)
                    .environment(\.settingsControlSurface, .dialog)
                    .frame(width: size.width, height: height)
                    .background(DSColor.Background.grouped).environment(\.colorScheme, scheme)
                    .environment(\.displayScale, 2))
                let fixture = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                       backing: .buffered, defer: false)
                fixture.isReleasedWhenClosed = false
                defer { fixture.close() }
                host.wantsLayer = true
                fixture.contentView = host
                fixture.appearance = NSApp.appearance
                try await settle(host)
                images[name, default: []].append(try OffscreenWindowRenderer.capture(fixture))
            }
            app.preferences.systemActionsEnabled = true
            app.preferences.showSystemActionsMenuBarIcon = true
            app.settings.clipboardExcludedApps = ["com.1password.1password", "com.bitwarden.desktop", "com.apple.keychainaccess"]
            try await captureUnifiedSettings(app, scheme: scheme, images: &images)
            window.contentMaxSize = NSSize(width: 1200, height: 3400)
            for (tab, name, height) in [(SettingsTab.shortcuts, "01-shortcuts-4groups", 650),
                                        (.systemActions, "02-system-actions-reorder", 1080),
                                        (.clipboard, "05-clipboard-flat", 750),
                                        (.calendar, "08-calendar-edges", 720),
                                        (.windows, "09-windows-groups", 1280)] {
                window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: CGFloat(height)))
                app.settingsRouter.selectTab(tab)
                try await settle(root, 550)
                images[name, default: []].append(try OffscreenWindowRenderer.capture(window))
            }
            for (tab, name) in [(SettingsTab.snippets, "10-snippets-cell"),
                                (.quicklinks, "12-quicklink-cell")] {
                window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: tab == .snippets ? 1180 : 820))
                app.settingsRouter.selectTab(tab)
                try await settle(root, 550)
                images[name, default: []].append(try OffscreenWindowRenderer.capture(window))
            }
            if ProcessInfo.processInfo.environment["ASKY_CAPTURE_ALL_SETTINGS"] == "1" {
                let pages = output.appending(path: "pages")
                try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
                let tabs = SettingsSidebarGroup.allCases.flatMap(\.tabs)
                precondition(Set(tabs) == Set(SettingsTab.allCases) && tabs.count == 34)
                window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: 980))
                for tab in tabs {
                    app.settingsRouter.selectTab(tab)
                    try await settle(root, 500)
                    precondition(app.settingsRouter.selectedTab == tab && !window.isVisible)
                    let image = try OffscreenWindowRenderer.capture(window)
                    precondition(image.pixelsHigh == 1960)
                    let path = pages.appending(path: "\(tab.rawValue)-\(scheme)@2x.png")
                    try image.representation(using: .png, properties: [:])!.write(to: path)
                    print("PASS", tab.rawValue, scheme, image.pixelsWide, image.pixelsHigh)
                }
            }
            var inactive = room
            inactive.isEnabled = false
            inactive.keyword = "work"
            inactive.hotKey = WindowShortcutSpec(code: 13, modifiers: 7680, label: "⌃⌥⇧⌘ W")
            var active = inactive
            active.isEnabled = true
            let sample = VStack(spacing: DSSpacing.sectionGap) {
                DSCommandTableBlock(content: .module(L10n.text("指令与快捷键"), .constant([
                    .init(id: "on", title: "About", icon: .applications, alias: "about", shortcut: "⌥ A"),
                    .init(id: "off", title: "About", icon: .applications, alias: "about", shortcut: "⌥ A", enabled: false)
                ])))
                DSSectionCard {
                    WindowRoomSettingsRow(app: app, room: active, enabled: true, shortcutWidth: DSSizing.shortcutColumn,
                                          onRestore: {}, onEdit: {}, onDelete: {})
                    WindowRoomSettingsRow(app: app, room: inactive, enabled: true, shortcutWidth: DSSizing.shortcutColumn,
                                          onRestore: {}, onEdit: {}, onDelete: {})
                }
            }.padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
            try await capture("13-command-states", sample, height: 340)
            let cloud = iCloudSyncViewState(isEnabled: true, syncNotepad: true, syncSnippets: true,
                syncMemory: false, syncSettings: true, displayState: .idle, backendKind: .iCloudDrive,
                canEnable: true, lastSyncedAt: Date())
            try await capture("04-icloud-inline-buttons", DSSettingsPageTemplate(tab: .iCloudSync) {
                iCloudSyncSettingsView(state: cloud, actions: app.cloudSync.viewActions, router: app.settingsRouter)
            }, height: 640)
            try await capture("06-window-layout-visual-editor", WindowRoomEditorDialog(app: app, form: WindowRoomCaptureForm(app: app, initial: room),
                onSave: { _ in preconditionFailure() }, close: {}), height: 650)
            try await capture("storybook-dialog-block", DSDialogPreview(), height: 492)
            try await capture("07-model-dialog-fixed-height", ModelProfileEditorDialog(app: app, initialProfileID: nil,
                onSaved: { _ in preconditionFailure() }, close: {}), height: 492)
        }
        for (name, pair) in images {
            let w = pair[0].pixelsWide, h = pair[0].pixelsHigh
            let canvas = CGContext(data: nil, width: 2 * w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for (index, image) in pair.enumerated() {
                precondition(pair.count == 2 && image.pixelsWide == w && image.pixelsHigh == h)
                canvas.draw(image.cgImage!, in: CGRect(x: index * w, y: 0, width: w, height: h))
            }
            let result = NSBitmapImageRep(cgImage: canvas.makeImage()!)
            result.size = CGSize(width: w, height: h / 2)
            try result.representation(using: .png, properties: [:])!.write(to: output.appending(path: name + "-split@2x.png"))
        }
    }

    static func fileSearch(_ app: AppModel, output: URL) async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let scope = home.appending(path: "Files")
        try FileManager.default.createDirectory(at: scope.appending(path: "Docs"), withIntermediateDirectories: true)
        for i in 0..<128 {
            try Data().write(to: scope.appending(path: "Docs/Document-\(i).txt"))
        }
        try FileManager.default.createSymbolicLink(atPath: scope.appending(path: "Latest").path,
                                                  withDestinationPath: "Docs/Document-0.txt")
        let index = LocalFileIndex(cacheDirectory: home.appending(path: "cache"))
        index.configure(scopes: [scope], excluded: [], allowProtectedFolders: true)
        for _ in 0..<500 where index.buildStatus.isIndexing { try await Task.sleep(for: .milliseconds(20)) }
        precondition(index.statistics().total == 130)
        app.fileIndex = index
        app.fileIndexStatus = index.buildStatus
        app.settings.indexProtection.indexNetworkAndRemovableDrives = true
        app.settings.excludedDirectories = []
        app.settings.fileScopes = []
        app.settings.respectsGitignore = false
        app.settings.resetFileSearch()
        precondition(app.settings.fileScopes == AppSettings().fileScopes && app.settings.respectsGitignore
                     && app.settings.indexProtection == FileIndexProtection()
                     && app.settings.excludedDirectories == AppSettings.defaultExcludedDirectories)
        app.settings.fileScopes = [scope.path]
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            app.preferences.appearance = dark ? "dark" : "light"
            app.settingsRouter.selectTab(.search)
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSApp.appearance
            window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: 2280))
            try await settle(window.contentView!, 900)
            let image = try OffscreenWindowRenderer.capture(window)
            let name = dark ? "files-dark@2x.png" : "files-light@2x.png"
            try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: name))
            precondition(!window.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
        }
        withExtendedLifetime(index) {}
        print("PASS file search reset and statistics isActive=false Keychain.systemOperationCount=0")
    }

    static func main() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        precondition(home.lastPathComponent.hasPrefix("asky-ai-settings-") && NSApplication.shared.setActivationPolicy(.prohibited))
        precondition(Keychain().isIsolated && !NSApp.isActive)
        NSApp.finishLaunching()
        let root = home.appending(path: "store")
        let app = try AppModel(root: root, permissionSettings: PermissionSettingsModel(readState: { _ in .denied }))
        precondition(app.keychain.isIsolated && !app.cloudSync.preferences.isEnabled)
        CommandsAndAliasesSettingsView.shortcutNamesForTesting = ["Make QR Code", "Shazam shortcut", "Text Last Image"]
        if let path = ProcessInfo.processInfo.environment["ASKY_FILE_INDEX_IMAGES"] {
            try await fileSearch(app, output: URL(filePath: path))
            return
        }
        if let path = ProcessInfo.processInfo.environment["ASKY_QUICKBU_IMAGES"] {
            try await QuickBURegression.run(app, output: URL(filePath: path))
            return
        }
        if let path = ProcessInfo.processInfo.environment["ASKY_ASYNC_IMAGES"] {
            try await SettingsActivityRegression.run(app, path: path)
            return
        }
        try await testLauncherSwitches(app)
        try await testAI(app)
        try await testDataSources(app)
        try await testSecureFields()
        try testWindowPlacement()
        try testRoomActivation(app)
        try await testModelHeight(app)
        if let path = ProcessInfo.processInfo.environment["ASKY_SETTINGS_DIALOG_IMAGES"] {
            try await captureSettings(app, output: URL(filePath: path))
        }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS isActive=false Keychain.systemOperationCount=0 AI command, data sources and secure field parity")
    }
}
