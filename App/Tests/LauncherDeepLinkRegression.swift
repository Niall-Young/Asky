import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import Router
import ScreenshotCore
import Search
import SQLite3
import SwiftUI
import ToolService

/// Local events only. No NSWorkspace launches, global input, user stores or pasteboard.
@main @MainActor
private enum LauncherDeepLinkRegression {
    static func main() async {
        do {
            try await run()
            precondition(Keychain.systemOperationCount == 0)
        }
        catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    static func run() async throws {
        try check(NSApplication.shared.setActivationPolicy(.prohibited), "activation policy")
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf:
            URL(filePath: "examples/plugins/studio/asky-plugin.json")))
        let plugin = InstalledPlugin(manifest: manifest, repository: root.path, commit: "fixture",
                                     enabled: true, configuration: [:])
        store.setCodableSetting("plugins.installed", [plugin])
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        try await featureGate(app)
        for feature in BuiltInSearchFeature.allCases { app.preferences[keyPath: feature.enabledKey] = true }
        app.preferences.contactsEnabled = true
        app.preferences.disabledSearchCommands = []
        app.preferences.disabledBuiltInCommands = []
        app.preferences.windowManagementEnabled = true
        app.preferences.systemActionsEnabled = true
        app.preferences.systemSettingsEnabled = true
        app.preferences.notepadEnabled = true
        app.preferences.snippetsEnabled = true
        app.preferences.pluginsEnabled = true
        app.preferences.quickActions.enabled = true
        app.preferences.disabledWindowCommands = []
        app.preferences.disabledSystemActions = []
        app.preferences.disabledSystemSettings = []
        app.settings.enabledSources.formUnion([.chrome, .shortcuts, .calendar, .quicklinks])
        app.settings.fileScopes = [root.path]
        app.settings.excludedDirectories = []
        app.browserSearch.enabled = [.safari, .chrome]
        app.browserSearch.tabsEnabled = [.chrome]
        app.browserSearch.bookmarkEnabled = [.chrome]
        var db: OpaquePointer?
        try check(sqlite3_open(root.appending(path: "History.db").path, &db) == SQLITE_OK, "history")
        let created = sqlite3_exec(db, """
            CREATE TABLE history_items(id INTEGER PRIMARY KEY, url TEXT);
            CREATE TABLE history_visits(history_item, title, visit_time);
            """, nil, nil, nil)
        sqlite3_close(db)
        try check(created == SQLITE_OK, "history schema")
        app.browserSearch.historyFolders[.safari] = try root.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        app.browserSearch.historyEnabled = [.safari]
        await app.refreshBrowserHistoryAccess()
        try check(app.hasBrowserHistory, "history permission \(app.browserHistoryStates)")
        try await catalog(app)
        if CommandLine.arguments.contains("--stress") { try await stress(app, root) }
        try check(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible), "ordered window")
    }

    static func check(_ ok: Bool, _ message: String, line: Int = #line) throws {
        if !ok { throw NSError(domain: "\(message) line \(line)", code: line) }
    }

    static func event(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
    }

    static func button(_ id: String, in root: NSView) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            // SwiftUI may propagate the enclosing menu identifier to every row.
            let identifier = read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String
            if identifier == id || identifier == "launcher-actions-menu",
               read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String == L10n.text("复制深层链接"),
               node.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) { return node }
            let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
            for child in children { if let result = find(child) { return result } }
            if let view = node as? NSView {
                for child in view.subviews { if let result = find(child) { return result } }
            }
            return nil
        }
        return find(root)
    }

    static func featureGate(_ app: AppModel) async throws {
        await app.native.register(into: app.tools, memory: nil)
        let model = LauncherModel(app: app, searchProviders: [])
        let controller = LauncherController(model: model)
        let window = NotepadWindowController(app: app)
        var presented = 0
        window.offscreenPresentation = { panel in
            guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive, panel.contentView != nil else { return false }
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.level = .normal
            panel.setFrameOrigin(NSPoint(x: -100_000, y: -100_000))
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.orderBack(nil)
            presented += 1
            return panel.isVisible && !panel.isKeyWindow && !NSApp.isActive
        }
        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: controller,
            openNotepad: { command in await window.openFromRoute(create: command == .create) },
            performWindowCommand: { _ in preconditionFailure() })
        app.onOpenRouteFromTool = { raw in
            let route = try? AskyURLRoute.parse(raw).get()
            guard let route else { return .notFound }
            if let block = dispatcher.denial(route) { return block }
            if case .note(let id) = route { return await window.openFromRoute(id: id) }
            guard let link = route.commandLink else { return .notFound }
            return await dispatcher.open(link)
        }
        defer { app.onOpenRouteFromTool = nil }
        let origin = CallerOrigin.agent(sessionID: "offscreen")
        func call(_ name: String, _ args: JSONValue) async -> ExecutionResult {
            await app.tools.submit(.init(tool: name, arguments: args, origin: origin, intent: .explicitRequest))
        }
        // Verify real registration and disabled gates without instantiating a picker or capture panel.
        app.preferences.screenshotEnabled = false
        app.preferences.colorPickerEnabled = false
        for action in ["area", "pickColor"] {
            let receipt = await call(DesktopToolNames.capture, ["action": .string(action)])
            try check(receipt.output?["status"] == "featureDisabled" && receipt.output?["canEnableInChat"] == true,
                      "capture module gate")
        }
        try check(app.confirmations.queue.isEmpty, "disabled captures must not prompt")
        let note = try app.notepadModel.store.createNote(content: "private-marker")
        let url = "asky://note/" + note.id
        app.preferences.notepadEnabled = false
        app.preferences.contactsEnabled = false
        let disabled: [JSONValue] = [["target": "notepad"], ["url": "asky://command/notepad"], ["url": .string(url)]]
        for args in disabled {
            let response = await call("asky_open", args)
            try check(response.output?["status"] == "featureDisabled" && response.output?["opened"] == false, "disabled open")
        }
        for tool in ["notepad_list", "notepad_read", "notepad_create", "notepad_append", "notepad_update", "notepad_delete", "contacts_search"] {
            let response = await call(tool, ["id": .string(note.id), "content": "mutated"])
            try check(response.error?.code == .sourceDisabled, tool)
        }
        try check(await call("asky_search", ["query": "private-marker"]).output?["results"] == .array([]), "filtered default")
        try check(await call("asky_search", ["query": "private-marker", "scopes": ["notepad"]]).error?.code == .sourceDisabled, "explicit scope")
        let approval: JSONValue = ["feature": "notepad", "thenOpenTarget": "notepad"]
        for decision in [ConfirmationDecision.rejected, .approved] {
            let task = Task { await call(AskyFeature.enableTool, approval) }
            defer { task.cancel() }
            for _ in 0..<200 where app.confirmations.queue.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            guard let pending = app.confirmations.queue.first else { throw CocoaError(.coderValueNotFound) }
            try check(!app.preferences.notepadEnabled && presented == 0, "no mutation before consent")
            try check(!ConfirmationCenter.allowsSessionApproval(for: pending.request), "one-shot approval")
            try check(pending.request.changes == ["asky://command/notepad"], "approval target")
            app.confirmations.resolve(pending.id, decision: decision)
            let result = await task.value
            let saved = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)
            try check(saved?.notepadEnabled == (decision == .approved), "persistence")
            if decision == .approved {
                try check(result.output?["opened"] == true && presented == 1 && window.isVisible, "offscreen notepad")
            } else {
                try check(result.error?.code == .userRejected && presented == 0, "rejection")
            }
        }
        try check(await call("asky_open", ["url": .string(url)]).output?["opened"] == true, "open exact note")
        try check(window.model.selectedNoteID == note.id && presented == 2, "selected note")
        window.preparePanelForTesting().orderOut(nil)
        window.offscreenPresentation = nil
        try check(await call("asky_open", ["target": "notepad"]).output?["opened"] == false, "blocked presentation")
        app.settings.enabledSources.insert(.clipboard)
        app.preferences.disabledSearchCommands = ["notepad", "windows", "clipboard"]
        for args: JSONValue in [["target": "notepad"], ["url": .string(url)], ["target": "windows"], ["target": "clipboard"]] {
            try check(await call("asky_open", args).output?["status"] == "commandDisabled", "individual command")
        }
        app.preferences.systemActionsEnabled = true
        app.preferences.disabledSystemActions = Set(SystemActionCatalog.all.map { $0.id.rawValue })
        for item in SystemActionCatalog.all {
            let link = AskyCommandLink(.systemAction, item.id.rawValue)
            try check(dispatcher.denial(.command(link)) == .commandDisabled(link.id, settingsTab: "systemActions"), link.id)
        }
        app.preferences.disabledSystemActions = []
        app.preferences.systemSettingsEnabled = true
        app.preferences.disabledSystemSettings = Set(SystemSettingCatalog.all.map { $0.id.rawValue })
        for item in SystemSettingCatalog.all {
            let link = AskyCommandLink(.systemSetting, item.id.rawValue)
            try check(dispatcher.denial(.command(link)) == .commandDisabled(link.id, settingsTab: "systemSettings"), link.id)
        }
        app.preferences.disabledSystemSettings = []
        app.preferences.windowManagementEnabled = true
        app.preferences.disabledWindowCommands = Set(WindowTilingCatalog.all.map { $0.id.rawValue })
        for item in WindowTilingCatalog.all {
            let link = AskyCommandLink(.windowCommand, item.id.rawValue)
            try check(dispatcher.denial(.command(link)) == .commandDisabled(link.id, settingsTab: "windows"), link.id)
        }
        for feature in AskyFeature.allCases { app.preferences[keyPath: feature.enabledKey] = true }
        app.preferences.disabledSearchCommands = Set(AppModel.searchCommands.map { $0.0 })
        for (id, _, _) in AppModel.searchCommands {
            guard case .commandDisabled(let command, _) = dispatcher.denial(.command(.init(.command, id))) else {
                throw NSError(domain: "Disabled command " + id, code: 1)
            }
            try check(command == id, id)
        }
        for command in KeywordCommand.builtIn {
            app.preferences.disabledBuiltInCommands.insert(command.keyword)
            let link = AskyCommandLink(.command, command.keyword)
            try check(dispatcher.denial(.command(link)) == .commandDisabled(command.keyword, settingsTab: "builtIn"), link.id)
        }
        for id in ["quit-asky", "terminal-entry"] {
            let command = await dispatcher.resolve(.init(.command, id))
            try check(command != nil, id)
            try check(await dispatcher.resolve(.init(.command, id, query: "ignored")) == nil, id)
        }
        try await verifyBatchADesktopFoundation(app, call: call)
        // Exercise the actual host registration without reading desktop data or probing AX.
        app.preferences.disabledSearchCommands = []
        app.preferences.windowManagementEnabled = true
        let names = Set(await app.tools.definitions(for: origin).map(\.name))
        for name in [DesktopToolNames.files, DesktopToolNames.apps, DesktopToolNames.windows] {
            try check(names.contains(name), name)
            let discovery = await call("asky_search", ["query": .string(name), "scopes": ["capabilities"]])
            try check(discovery.output?["results"]?.arrayValue?.first?["tool"] == .string(name), name)
        }
        try check(!names.contains("window_tile"), "window tool projection")
        app.preferences.disabledSearchCommands.insert("files")
        let gated = await call("asky_search", ["query": "asky_files", "scopes": ["capabilities"]])
        try check(gated.output?["results"]?.arrayValue?.isEmpty == true, "file command disabled")
        app.settings.enabledSources.formUnion([.contacts, .chrome, .launcher, .askySettings])
        app.preferences.contactsEnabled = true
        app.preferences.browserSearchEnabled = true
        for tool in DesktopToolNames.operations.union(["calculator_evaluate"]) {
            let discovery = await call("asky_search", ["query": .string(tool), "scopes": ["capabilities"]])
            try check(discovery.output?["results"]?.arrayValue?.contains { $0["tool"] == .string(tool) } == true, tool)
        }
        app.preferences.contactsEnabled = false
        app.preferences.browserSearchEnabled = false
        for tool in ["asky_browser", "asky_contacts"] {
            let discovery = await call("asky_search", ["query": .string(tool), "scopes": ["capabilities"]])
            try check(discovery.output?["results"]?.arrayValue?.isEmpty == true, tool)
            let denial = await call(tool, ["action": "search"])
            try check(denial.output?["status"] == "featureDisabled", tool)
        }
        try check(!NSApp.isActive && app.confirmations.queue.isEmpty, "desktop operations stayed offscreen")
        try check(presented == 2 && !window.isVisible && Keychain.systemOperationCount == 0, "isolation")
        print("PASS Batch D discovery, module filters, isActive == false, Keychain.systemOperationCount == 0")
        print("PASS feature gates, inline approval, persistence, offscreen presentation and zero system Keychain operations")
    }

    private static func verifyBatchADesktopFoundation(
        _ app: AppModel,
        call: @escaping (String, JSONValue) async -> ExecutionResult
    ) async throws {
        // 1. All 54 System Settings panes via asky_system(action: "listSettings")
        app.preferences.systemSettingsEnabled = true
        app.preferences.disabledSystemSettings = []
        let settingsList = await call(DesktopToolNames.system, ["action": "listSettings"])
        try check(settingsList.status == .completed, "listSettings status")
        try check(settingsList.output?["total"] == .number(54), "listSettings total")
        try check(settingsList.output?["items"]?.arrayValue?.count == 54, "listSettings count")

        // 2. Real AppPreferencesBridge: describe, set with freshApproval, readback, conflict, invalid value, reset
        app.settings.enabledSources.insert(.askySettings)
        let described = await call(DesktopToolNames.preferences, ["action": "describe"])
        try check(described.status == .completed, "preferences describe")
        let describedItems = described.output?["items"]?.arrayValue ?? []
        try check(describedItems.count == 7, "7 whitelisted preferences")
        let initialRev = try checkNonNil(describedItems.first?["revision"]?.stringValue, "initial revision")

        let setTask = Task {
            await call(DesktopToolNames.preferences, [
                "action": "set",
                "key": "brandColor",
                "value": "blue",
                "expectedRevision": .string(initialRev),
            ])
        }
        defer { setTask.cancel() }
        for _ in 0..<200 where app.confirmations.queue.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        guard let prefPending = app.confirmations.queue.first else { throw CocoaError(.coderValueNotFound) }
        try check(prefPending.request.requiresFreshApproval, "preference write requiresFreshApproval")
        try check(!ConfirmationCenter.allowsSessionApproval(for: prefPending.request), "preference write no session approval")
        app.confirmations.resolve(prefPending.id, decision: .approved)
        let setRes = await setTask.value
        try check(setRes.status == .completed, "brandColor set completed")
        try check(setRes.output?["persisted"] == true && setRes.output?["applied"] == true, "brandColor readback")
        try check(app.preferences.brandColor == "blue" && BrandTheme.shared.color == .blue, "brandColor live")

        // Stale revision must conflict with zero side effects (no mutation after approval).
        let conflictTask = Task {
            await call(DesktopToolNames.preferences, [
                "action": "set",
                "key": "liquidGlass",
                "value": false,
                "expectedRevision": .string(initialRev),
            ])
        }
        defer { conflictTask.cancel() }
        for _ in 0..<200 where app.confirmations.queue.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        if let conflictPending = app.confirmations.queue.first {
            app.confirmations.resolve(conflictPending.id, decision: .approved)
        }
        let conflictRes = await conflictTask.value
        try check(conflictRes.error?.code == .conflict, "stale expectedRevision rejected")
        try check(app.preferences.liquidGlass == true, "liquidGlass unchanged on conflict")

        // Invalid value and non-whitelisted key rejected before confirmation.
        let badTZ = await call(DesktopToolNames.preferences, ["action": "set", "key": "defaultTimeZoneIdentifier", "value": "Mars/Olympus"])
        try check(badTZ.error?.code == .invalidArguments || badTZ.status == .failed, "invalid timezone rejected")

        // Reset brandColor back to default ("purple").
        let currentRev = try checkNonNil(setRes.output?["revision"]?.stringValue, "updated revision")
        let resetTask = Task {
            await call(DesktopToolNames.preferences, [
                "action": "reset",
                "key": "brandColor",
                "expectedRevision": .string(currentRev),
            ])
        }
        defer { resetTask.cancel() }
        for _ in 0..<200 where app.confirmations.queue.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        guard let resetPending = app.confirmations.queue.first else { throw CocoaError(.coderValueNotFound) }
        app.confirmations.resolve(resetPending.id, decision: .approved)
        let resetRes = await resetTask.value
        try check(resetRes.status == .completed && app.preferences.brandColor == BrandColor.purple.rawValue, "brandColor reset")

        // 3. ConfirmationCenter sibling session approval must NEVER auto-approve a queued requiresFreshApproval item.
        let normalReq = ConfirmationRequest(
            requestID: "normal-sys",
            tool: DesktopToolNames.system,
            target: "深色模式",
            changes: ["切换外观"],
            argumentsDigest: "a",
            origin: .agent(sessionID: "sibling-test"),
            requiresFreshApproval: false
        )
        let highImpactReq = ConfirmationRequest(
            requestID: "high-sys",
            tool: DesktopToolNames.system,
            target: "清倒废纸篓",
            changes: ["清空废纸篓"],
            argumentsDigest: "b",
            origin: .agent(sessionID: "sibling-test"),
            requiresFreshApproval: true
        )
        let t1 = Task { await app.confirmations.present(normalReq) }
        let t2 = Task { await app.confirmations.present(highImpactReq) }
        defer { t1.cancel(); t2.cancel() }
        for _ in 0..<200 where app.confirmations.queue.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try check(app.confirmations.queue.count == 2, "two queued requests")
        app.confirmations.resolve(normalReq.id, decision: .approvedForSession)
        try check(await t1.value == .approvedForSession, "normal approvedForSession")
        try check(app.confirmations.queue.contains { $0.id == highImpactReq.id }, "highImpact still pending after sibling session approval")
        app.confirmations.resolve(highImpactReq.id, decision: .rejected)
        try check(await t2.value == .rejected, "highImpact independently rejected")
    }

    private static func checkNonNil<T>(_ value: T?, _ message: String, line: Int = #line) throws -> T {
        guard let value else { throw NSError(domain: "\(message) line \(line)", code: line) }
        return value
    }

    static func catalog(_ app: AppModel) async throws {
        var opened = [URL]()
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: true,
                                  applicationOpener: { opened.append($0) }, transientCopier: { _ in false },
                                  urlOpener: { opened.append($0); return true },
                                  resolveWebBrowser: { $0 == "missing" ? nil : URL(filePath: "/missing.app") },
                                  quicklinkTargetOpener: { _, _ in throw CocoaError(.fileNoSuchFile) },
                                  clipboardTextProvider: { "" })
        let controller = LauncherController(model: model)
        await model.pluginCatalogTask?.value
        model.contactsPermission = { .authorized }
        let grants = CommandLinkGrants(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        var delivered: String?
        model.onOpenNewChat = { delivered = "newChat" }
        model.onOpenNotepad = { delivered = $0.rawValue }
        model.onExecuteScreenshot = { command, _, _ in delivered = command.rawValue }
        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: controller,
            contactLookup: { id in
                var result = SearchResult(source: .contact, target: .init(kind: "contact", identifier: id),
                                          title: "Alex", actions: [.open], score: 1)
                result.contact = .init(phones: [], emails: [], thumbnailImageData: nil)
                return result
            }, shortcutNames: { ["Morning", "A/B + 中文"] }, performWindowCommand: { delivered = $0.rawValue; return .completed })
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: 350, height: 560))
        panel.onActionKey = { model.handleActionKey($0) }
        panel.onEscape = { model.leaveCommand() }
        model.onHide = {}
        model.isPresented = true
        defer { panel.close() }
        var copied = [URL]()
        model.onCopyCommandLink = { copied.append($0) }
        var count = 0
        var cancelled = 0
        var executed = 0
        var seen = Set<AskyCommandLink.Kind>()
        func row(_ kind: String, _ id: String, _ source: SearchSource = .keyword,
                 _ action: ResultAction = .open) -> SearchResult {
            SearchResult(source: source, target: TargetRef(kind: kind, identifier: id),
                         title: id, actions: [action], score: 100)
        }
        @discardableResult
        func verify(_ result: SearchResult) async throws -> AskyURLRoute {
            let label = "\(result.target)"
            model.results = [result]
            model.selection = 0
            copied = []
            panel.sendEvent(event(kVK_ANSI_C, [.shift, .command]))
            try check(copied.count == 1, "shortcut \(label)")
            panel.sendEvent(event(kVK_ANSI_K, .command))
            try check(model.isActionsMenuPresented, "menu \(label)")
            let actions = model.filteredSecondaryActions
            let indices = actions.indices.filter { if case .copyCommandLink = actions[$0].kind { true } else { false } }
            try check(indices.count == 1, "copy count \(label)")
            let host = NSHostingView(rootView: LauncherActionsMenu(model: model, menuActions: actions))
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 350, height: 640))
            panel.contentView = container
            host.frame = container.bounds
            container.addSubview(host)
            container.layoutSubtreeIfNeeded()
            host.layoutSubtreeIfNeeded()
            let id = "launcher-action-\(indices[0])"
            for i in 0..<60 {
                if button(id, in: container) != nil { break }
                if i == 1, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: image)
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            guard let control = button(id, in: container) else {
                throw NSError(domain: "Missing \(id) \(label) \(host.bounds) menu=\(model.isActionsMenuPresented)", code: 1)
            }
            _ = control.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            for _ in 0..<12 where copied.count == 1 { try await Task.sleep(for: .milliseconds(10)) }
            panel.contentView = nil
            try check(copied.count == 2 && copied[0] == copied[1] && !model.isActionsMenuPresented, "press \(label)")
            panel.sendEvent(event(kVK_ANSI_K, .command))
            for _ in 0..<indices[0] { panel.sendEvent(event(kVK_DownArrow)) }
            let current = model.filteredSecondaryActions
            guard model.isActionsMenuPresented, current.indices.contains(model.actionSelection),
                  case .copyCommandLink(let target) = current[model.actionSelection].kind, target == copied.first
            else { throw NSError(domain: "Unsafe Return \(label)", code: 1) }
            panel.sendEvent(event(kVK_Return))
            try check(copied.count == 3 && copied.last == copied.first, "menu keyboard \(label)")
            let route = try AskyURLRoute.parse(copied[0].absoluteString).get()
            if case .command(let link) = route {
                try check(await dispatcher.resolve(link) != nil, "unresolved \(label) \(link)")
                if CommandLinkDispatcher.requiresConsent(link) {
                    let denied = try await dispatcher.authorizedCommand(link, grants: grants) { _, url, _ in
                        if url == copied.first { cancelled += 1 }
                        return .alertFirstButtonReturn
                    }
                    try check(denied == nil, "denial \(label)")
                }
                // Only execute injected callbacks. Never activate a panel or run a system command.
                if link.kind == .windowCommand || (link.kind == .command && (
                    ["newChat", "notepad", "notepad-create"].contains(link.id) || ScreenshotCommand(rawValue: link.id) != nil
                )) {
                    delivered = nil
                    let approved = try await dispatcher.authorizedCommand(link, grants: grants) { _, _, _ in .alertSecondButtonReturn }
                    await approved?.run()
                    try check(delivered == link.id, "delivery \(label)")
                    executed += 1
                }
                seen.insert(link.kind)
            }
            try check(!NSApp.isActive && !panel.isVisible, "focus")
            count += 1
            return route
        }
        var contact = row("contact", "alex", .contact)
        contact.contact = .init(phones: [], emails: [], thumbnailImageData: nil)
        try await verify(contact)
        let sample = app.store.root.appending(path: "domain-a.txt")
        try Data().write(to: sample)
        model.files.localIndex.configure(scopes: [app.store.root], excluded: [], allowProtectedFolders: true, respectGitignore: false)
        for _ in 0..<200 where !model.files.localIndex.hasReadySnapshot { try await Task.sleep(for: .milliseconds(30)) }
        guard let fixture = await model.files.search("domain-a.txt", limit: 5).first else {
            throw NSError(domain: "File fixture missing, ready=\(model.files.localIndex.hasReadySnapshot) root=\(app.store.root)", code: 1)
        }
        try await verify(fixture)
        model.setFilter(.files, query: sample.path)
        try check(try await verify(fixture) == .command(.init(.command, "files", query: fixture.target.identifier)),
                  "absolute path must preserve the exact location")
        model.leaveCommand()
        let pages = SettingsPagesLauncherDomain().rootSearchResults(for: "settings", pinyinQuery: nil, in: model)
        try check(pages.count == SettingsPageCommands.allTabs.count, "settings count")
        for item in pages + [row("settings-page", SettingsTab.builtIn.rawValue)] {
            guard case .settings(let tab) = try await verify(item) else { throw CocoaError(.coderInvalidValue) }
            try check(tab?.settingsTab.rawValue == item.target.identifier, "wrong page")
        }
        for (id, _, _) in AppModel.searchCommands {
            let route = try await verify(row("search-command", id))
            try check(route == .command(.init(.command, id)), id)
        }
        let history = AskyCommandLink(.command, "script-history")
        try check(history.url?.absoluteString == "asky://command/script-history", "script history URL")
        try check(await dispatcher.resolve(history) != nil, "script history route")
        app.preferences.disabledSearchCommands.insert("script-history")
        try check(await dispatcher.resolve(history) == nil, "disabled script history")
        app.preferences.disabledSearchCommands.remove("script-history")
        for (term, id) in [("Search Snippets", "snippets"), ("new note", "notepad-create"),
                           ("管理片段", "snippet-manage"), ("搜索笔记", "notepad-search")] {
            try check(model.matchSearchCommands(for: term, pinyinQuery: nil).contains { $0.target.identifier == id },
                      "missing alias \(term)")
        }
        for item in SystemActionCatalog.all {
            let id = item.id.rawValue
            try check(try await verify(row("system-action", id)) == .command(.init(.systemAction, id)), id)
        }
        for item in SystemSettingCatalog.all {
            let id = item.id.rawValue
            try check(try await verify(row("system-setting", id)) == .command(.init(.systemSetting, id)), id)
        }
        for item in WindowTilingCatalog.all {
            let id = item.id.rawValue
            try check(try await verify(row("window-command", id)) == .command(.init(.windowCommand, id)), id)
        }
        let room = WindowRoom(name: "Work")
        app.preferences.windowRooms = [room]
        try await verify(row("window-room", room.id.uuidString))
        try await verify(row("window-room-capture", "capture"))
        try await verify(QuitAskyCommand.result)
        try await verify(row("terminal-command", ">"))
        try await verify(row("app", "/System/Applications/Calculator.app", .app))
        try await verify(row("launcher-alias", "/System/Applications/Calculator.app"))
        try await verify(row("launcher-alias", "Morning", .keyword, .runShortcut(name: "Morning")))
        for name in ["Morning", "A/B + 中文"] {
            try await verify(row("shortcut", name, .shortcut, .runShortcut(name: name)))
        }
        let morning = AskyCommandLink(.shortcut, "Morning")
        let enabled = await dispatcher.resolve(morning)
        app.settings.enabledSources.remove(.shortcuts)
        let locate = await dispatcher.resolve(morning)
        try check(locate != nil && enabled?.revision != locate?.revision, "shortcut grant escalation")
        app.settings.enabledSources.insert(.shortcuts)
        for item in QuickActionsLauncherDomain().rootSearchResults(for: "quick actions", pinyinQuery: nil, in: model) {
            try await verify(item)
        }
        let extensions = AICapabilitiesLauncherDomain().rootSearchResults(for: "@", pinyinQuery: nil, in: model)
        try check(!extensions.isEmpty, "no AI extensions")
        for item in extensions {
            try await verify(item)
        }
        let plugins = await app.tools.plugins.launcherCommands()
        for item in plugins { try await verify(model.pluginEntry(item, kind: "plugin-command")) }
        if let item = plugins.first(where: { $0.command.mode == .view }) {
            model.pluginScope = item
            model.pluginText = "项目 A+B"
            model.pluginUI = PluginUISession(item, model: model)
            try check(try await verify(row("plugin-page", "page")) == .command(.init(.plugin, item.id, query: "项目 A+B")), "plugin scope")
            panel.sendEvent(event(kVK_Escape))
            try check(model.pluginScope == nil && model.pluginUI == nil, "leave plugin")
        }
        let snippet = Snippet(name: "Sample", content: "private")
        app.upsertSnippet(snippet)
        try await verify(row("snippet", snippet.id))
        let note = try app.notepadModel.store.createNote(content: "Launcher probe", now: Date())
        await app.notepadModel.prepareForShow()
        model.setFilter(.notepadSearch, query: "Launcher probe")
        guard let noteRow = model.results.first else { throw NSError(domain: "missing note", code: 1) }
        try check(try await verify(noteRow) == .note(id: note.id), "note")
        panel.sendEvent(event(kVK_Escape))
        let create = AskyCommandLink(.command, "script-create")
        app.onOpenLauncherForm = { model.activeForm = $0 }
        guard let resolved = await dispatcher.resolve(create) else { throw CocoaError(.coderInvalidValue) }
        await resolved.run()
        guard case .script(let form) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        try check(form.direct && form.original == nil, "direct script creation")
        model.closeForm()
        app.preferences.disabledSearchCommands.insert(create.id)
        try check(await dispatcher.resolve(create) == nil, "disabled script creation")
        await resolved.run()
        try check(model.activeForm == nil, "stale create route")
        app.preferences.disabledSearchCommands.remove(create.id)
        try check(await dispatcher.resolve(.init(.command, "script-create", query: "echo ignored")) == nil, "create query")
        app.onOpenLauncherForm = nil
        let argument = "C++ 中文 & % # / 🦊"
        for placeholder in [nil, "query"] {
            let archived = ScriptCommand(title: "Sample", script: "true", argumentPlaceholder: placeholder, isEnabled: false)
            try app.scriptStore.upsert(archived)
            app.reloadScriptCommands()
            guard let script = app.scriptCommands.first(where: { $0.id == archived.id }), script.isEnabled else {
                throw CocoaError(.coderValueNotFound)
            }
            try await verify(ScriptLauncherDomain.row(script))
            if script.requiresArgument {
                model.enterScript(script, text: argument)
                guard let result = model.results.first else { throw NSError(domain: "missing script", code: 1) }
                try check(try await verify(result) == .command(.init(.script, script.id.uuidString, query: argument)), "script")
                panel.sendEvent(event(kVK_Escape))
                try check(model.scriptScope == nil, "leave script")
            }
        }
        let archivedSnippet = Snippet(name: "Archived", content: "Welcome", keyword: ";archived", enabled: false)
        app.upsertSnippet(archivedSnippet)
        try check(await dispatcher.resolve(.init(.snippet, archivedSnippet.id)) != nil, "legacy snippet deep link")
        for template in ["https://example.org", "https://example.org?q={query}", "asky://settings/general"] {
            let data = try JSONSerialization.data(withJSONObject: ["name": "Test", "template": template, "isEnabled": false])
            let item = try JSONDecoder().decode(Quicklink.self, from: data)
            app.preferences.quicklinks = [item]
            try await verify(row("quicklink", item.id.uuidString))
            if item.supportsQuery {
                model.enterQuicklink(item, text: argument)
                guard let result = model.results.first else { throw NSError(domain: "missing quicklink", code: 1) }
                try check(try await verify(result) == .command(.init(.quicklink, item.id.uuidString, query: argument)), "quicklink")
                panel.sendEvent(event(kVK_Escape))
                try check(model.quicklinkScope == nil, "leave quicklink")
            }
        }
        model.setFilter(.quickLinks, query: "")
        let ask = row("scoped-ask-ai", "ask", .askAI, .askAI(prompt: argument))
        try check(try await verify(ask) == .command(.init(.aiExtension, "source:quicklinks", query: argument)), "scoped AI")
        model.leaveCommand()
        model.query = "set volume 57%"
        try check(try await verify(row("system-action", "set-volume")) == .command(.init(.systemAction, "set-volume", query: "57")), "volume")
        for command in KeywordCommand.builtIn {
            model.enterScopedCommand(command.keyword, query: argument)
            guard let result = model.results.first else { throw NSError(domain: command.name, code: 1) }
            try check(try await verify(result) == .command(.init(.command, command.keyword, query: argument)), command.name)
            for browser in ["missing", "removed"] {
                app.webSearchBrowserID = browser
                opened = []
                try check(model.selectedActionResult?.target.kind == "url", "unexpected browser action")
                panel.sendEvent(event(kVK_Return))
                for _ in 0..<50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
                try check(opened.count == 1 && opened.first == command.url(for: argument), browser)
            }
            model.leaveCommand()
        }
        try await verify(row("ai", "ask", .askAI, .askAI(prompt: argument)))
        try await verify(row("url", "https://example.org", .link))
        try await verify(row("bookmark.chrome", "https://example.org/bookmark", .bookmark))
        for (kind, source) in [("file-search", SearchSource.file), ("bookmark-search", .bookmark),
                               ("tab-search", .chromeTab), ("browser-history-search", .browserHistory)] {
            try await verify(row(kind, argument, source))
        }
        let stale = row("search-command", "ai")
        model.results = [stale]
        panel.sendEvent(event(kVK_ANSI_K, .command))
        guard let copy = model.filteredSecondaryActions.first(where: {
            if case .copyCommandLink = $0.kind { return true }
            return false
        }) else { throw NSError(domain: "no stale action", code: 1) }
        model.results = [row("search-command", "clipboard")]
        copied = []
        model.performLauncherAction(copy)
        try check(copied.isEmpty, "stale action copied")
        let appLink = AskyCommandLink(.application, AskyCommandLink.catalogID("/System/Applications/Calculator.app"))
        opened = []
        let denied = try await dispatcher.authorizedCommand(appLink, grants: grants) { _, _, _ in .alertFirstButtonReturn }
        try check(denied == nil && opened.isEmpty, "cancelled app")
        let allowed = try await dispatcher.authorizedCommand(appLink, grants: grants) { _, _, _ in .alertSecondButtonReturn }
        await allowed?.run()
        for _ in 0..<50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try check(opened.first?.path == "/System/Applications/Calculator.app" && grants.labels.isEmpty, "once-only app")
        do {
            _ = try await dispatcher.authorizedCommand(appLink, grants: grants) { _, _, _ in
                app.preferences.hideApplication(path: "/System/Applications/Calculator.app")
                return .alertSecondButtonReturn
            }
            throw NSError(domain: "Hidden app retained consent", code: 1)
        } catch CommandLinkDispatcher.Failure.unavailable {}
        for target in ["terminal", "clipboard", "calc", "unit", "tz", "fx", "application-window", "chromeTab"] {
            try check(model.commandLinkURL(for: row(target, "private")) == nil, target)
        }
        try check(await dispatcher.resolve(.init(.application, "/tmp/untrusted.app")) == nil, "path injection")
        try check(await dispatcher.resolve(.init(.command, "terminal-entry", query: "echo blocked")) == nil, "terminal injection")
        try check(seen == Set(AskyCommandLink.Kind.allCases), "missing hosts \(seen)")
        print("PASS \(cancelled) consent cancellations, \(executed) delivered callbacks, \(seen.count) hosts, \(plugins.count) plugin commands")
        print("PASS \(count) menu presses + keyboard copies + menu Return, \(pages.count) settings, \(AppModel.searchCommands.count) commands, \(SystemActionCatalog.all.count) system actions, \(SystemSettingCatalog.all.count) panes, \(WindowTilingCatalog.all.count) tiling, \(KeywordCommand.builtIn.count * 2) browser fallbacks")
    }
}

private struct DelayedProvider: SearchProvider {
    let source = SearchSource.file
    func search(_ query: String, limit: Int) async -> [SearchResult] {
        // Deliberately complete even after cancellation.
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + (query == "latest" ? 0.005 : 0.15)) {
                continuation.resume(returning: ())
            }
        }
        return [SearchResult(source: source, target: .init(kind: "file", identifier: "/fixture/" + query),
                             title: query, actions: [.open], score: 100)]
    }
}

extension LauncherDeepLinkRegression {
    static func stress(_ app: AppModel, _ root: URL) async throws {
        for cancel in [true, false] {
            let (started, signal) = AsyncStream.makeStream(of: Void.self)
            let (release, finish) = AsyncStream.makeStream(of: Void.self)
            let shortcuts = ShortcutsProvider {
                signal.yield()
                for await _ in release { break }
                return []
            }
            let old = Task { await shortcuts.search("", limit: 10) }
            for await _ in started { break }
            shortcuts.replaceNames(["new"])
            if cancel { old.cancel() }
            finish.finish()
            _ = await old.value
            try check(shortcuts.searchCached("", limit: 10)?.first?.title == "new", "late shortcut list")
        }
        var handedOff = 0
        let model = LauncherModel(app: app, searchProviders: [DelayedProvider()], chromeBookmarkAccessAllowed: false,
                                  terminalOpener: { _, _, _ in
                                      handedOff += 1
                                      try await Task.sleep(for: .seconds(2))
                                  },
                                  transientCopier: { _ in false }, resultCopier: { _ in true }, clipboardTextProvider: { "" })
        await model.pluginCatalogTask?.value
        model.isPresented = true
        let panel = LauncherPanel()
        panel.onActionKey = { model.handleActionKey($0) }
        panel.onEscape = { model.leaveCommand() }
        defer { panel.close() }
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        presentation.maxShellHeight = 480
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: 480))
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: presentation))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.delegate is LauncherSearchField.Coordinator { return field }
            for child in view.subviews { if let field = find(child) { return field } }
            return nil
        }
        guard let field = find(host), panel.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView
        else { throw NSError(domain: "Missing field editor", code: 1) }
        func type(_ text: String) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        type("obsolete")
        try await Task.sleep(for: .milliseconds(105))
        let values = ["混输 Mix🦊", "[", "*", "\\", "(", "%_", "file 测试", "go ABC", "ai 🐟", String(repeating: "a", count: 2000)]
        var durations = [Double](), edits = [Double](), layouts = [Double]()
        for index in 0..<100 {
            let start = ProcessInfo.processInfo.systemUptime
            if model.hasScope { panel.sendEvent(event(kVK_Escape)) }
            type(values[index % values.count])
            editor.deleteBackward(nil)
            let edited = ProcessInfo.processInfo.systemUptime
            host.layoutSubtreeIfNeeded()
            let end = ProcessInfo.processInfo.systemUptime
            edits.append((edited - start) * 1000)
            layouts.append((end - edited) * 1000)
            durations.append((end - start) * 1000)
            if index % 10 == 0 { await Task.yield() }
        }
        if model.hasScope { panel.sendEvent(event(kVK_Escape)) }
        type("latest")
        try await Task.sleep(for: .milliseconds(450))
        try check(model.inputText == "latest" && model.results.filter { $0.source == .file }.map(\.title) == ["latest"],
                  "late delivery \(model.inputText) \(model.results.map(\.title))")
        durations.sort()
        print("Edit p50=\(edits.sorted()[49]) p95=\(edits.sorted()[94]) long-input mean=\(stride(from: 9, to: 100, by: 10).map { edits[$0] }.reduce(0, +) / 10) ms")
        print("Layout p50=\(layouts.sorted()[49]) p95=\(layouts.sorted()[94]) ms")
        try check(durations[99] < 1000 && model.inputRevision >= 100, "input stalled")
        print("Input 100 insert/delete pairs revisions=\(model.inputRevision) p50=\(durations[49]) p95=\(durations[94]) max=\(durations[99]) ms")
        model.setFilter(.files, query: "")
        let sample = SearchResult(source: .file, target: .init(kind: "file", identifier: "/fixture/item"),
                                  title: "item", actions: [.open], score: 1)
        model.results = (0..<3).map { i in
            var row = sample
            row.target.identifier += String(i)
            return row
        }
        panel.sendEvent(event(kVK_UpArrow))
        try check(model.selection == 0, "up must stop at first result")
        panel.sendEvent(event(kVK_DownArrow))
        try check(model.selection == 1, "down to next result")
        model.move(Int.max)
        try check(model.selection == 2, "large delta")
        model.move(Int.min)
        try check(model.selection == 0, "large negative delta")
        for _ in 0..<100 { panel.sendEvent(event(kVK_DownArrow)) }
        try check(model.selection == 2, "down boundary")
        for _ in 0..<100 { panel.sendEvent(event(kVK_UpArrow)) }
        try check(model.selection == 0, "up boundary")
        panel.sendEvent(event(kVK_ANSI_K, .command))
        try check(model.isActionsMenuPresented, "More")
        panel.sendEvent(event(kVK_ANSI_K, .command))
        try check(!model.isActionsMenuPresented, "close More")
        panel.sendEvent(event(kVK_ANSI_K, .command))
        let firstRevision = model.actionNavigation.revision
        for _ in 0..<5 { panel.sendEvent(event(kVK_UpArrow)) }
        try check(model.actionSelection == 0 && model.actionNavigation.revision == firstRevision, "menu top")
        let last = model.filteredSecondaryActions.count - 1
        for _ in 0..<last { panel.sendEvent(event(kVK_DownArrow)) }
        let lastRevision = model.actionNavigation.revision
        for _ in 0..<5 { panel.sendEvent(event(kVK_DownArrow)) }
        try check(model.actionSelection == last && model.actionNavigation.revision == lastRevision, "menu bottom")
        panel.sendEvent(event(kVK_Escape))
        try check(!model.isActionsMenuPresented && model.filter == .files, "escape level 1")
        panel.sendEvent(event(kVK_Escape))
        try check(!model.hasScope, "escape level 2")
        panel.contentView = nil
        for i in 0..<100 {
            model.query = "> pwd"
            try check(model.isTerminalScope, "terminal entry")
            model.runTerminal("pwd")
            let task = model.terminalTask
            if i.isMultiple(of: 2) {
                for _ in 0..<100 where handedOff == i / 2 { await Task.yield() }
            }
            model.reset()
            await task?.value
            try check(task?.isCancelled == true && model.terminalTask == nil && model.status == nil, "terminal handoff")
        }
        try check(handedOff == 50, "terminal cancellation before and after handoff")
        let coordinator = app.shortcutCoordinator
        var probes = 0
        app.onHotKeyChange = { _, _ in probes += 1; return true }
        defer { app.onHotKeyChange = nil }
        for index in 0..<100 {
            let code = UInt32(index.isMultiple(of: 2) ? kVK_F16 : kVK_F17)
            let mask = UInt32(cmdKey | optionKey | controlKey | shiftKey)
            try check(coordinator.applyGlobal(.launcher, code: code, modifiers: mask, label: "Test") == .accepted, "register")
            try check(coordinator.applyGlobal(.agent, code: code, modifiers: mask, label: "Test") != .accepted, "conflict")
            coordinator.clearGlobal(.launcher)
        }
        try check(probes == 100, "registration probes")
        let huge = String(repeating: "9", count: 2000)
        for value in ["1/0", "1e308*1e308", "sqrt(-1)", huge + "+1"] {
            try check(Calculator.evaluate(value) == nil, "invalid expression")
        }
        try check(UnitConverter.convert(huge + " km to m") == nil && CurrencyQuery.parse(huge + " USD to CNY") == nil, "overflow")
        try check(TimeZoneConverter.parse("UTC 8 to Tokyo") != nil && TimeZoneConverter.parse("UTC+999:99") == nil, "time zone")
        try check(UnitConverter.convert("1 km to m")?.value == 1000 && CurrencyQuery.parse("1 USD to CNY") != nil, "units")
        print("PASS navigation 200 keys, terminal cancel 100, hotkey coordinator 100 bind/conflict/clear cycles, numeric boundaries")
        func descriptors() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count }
        let provider = SpotlightProvider(timeout: .milliseconds(100), settings: { ([root], []) })
        let apps = model.apps
        _ = await apps.search("Calculator", limit: 5)
        _ = await provider.search("domain-a", limit: 2)
        let before = try descriptors()
        for batch in 0..<10 {
            let tasks = (0..<10).map { i in
                Task { await provider.search("file-\(batch)-\(i)", limit: 5) }
            }
            let enumerations = (0..<10).map { _ in
                Task { try await ToolService.searchLauncherFolder(root, query: "", excluded: []) }
            }
            let applications = (0..<10).map { i in
                Task { await apps.search(i.isMultiple(of: 2) ? "Calc" : "计算", limit: 5) }
            }
            try await Task.sleep(for: .milliseconds(5))
            for task in tasks { task.cancel() }
            for task in enumerations { task.cancel() }
            for task in applications { task.cancel() }
            for task in applications { _ = await task.value }
            for task in tasks { _ = await task.value }
            for task in enumerations {
                do { _ = try await task.value } catch is CancellationError {}
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        let after = try descriptors()
        print("Spotlight 100 + folder 100 + apps 100 cancellation requests fd \(before) -> \(after)")
        try check(after <= before + 2, "descriptor growth")
    }
}
