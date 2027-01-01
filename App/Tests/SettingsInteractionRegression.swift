import Adapters
import AppKit
import CloudSync
import Contracts
import DirectActions
import LocalStore
import Router
import SwiftUI
import Theme
import ToolService

/// In-process accessibility presses on the actual split view. No desktop event injection.
@main @MainActor
enum SettingsInteractionRegression {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func print(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    static func main() async {
        do {
            try await run()
            print("PASS settings interactions")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    static func run() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard home.lastPathComponent.hasPrefix("asky-settings-ui-"),
              ICloudDriveSyncBackend.defaultCloudDocsURL.path.hasPrefix(home.path + "/"),
              NSApplication.shared.setActivationPolicy(.prohibited) else { throw Failure("Isolation required") }
        guard Keychain().isIsolated else { throw Failure("Requires isolated credentials") }
        DSDialogActionView.isProbing = true
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let group = ProcessInfo.processInfo.environment["ASKY_INTERACTION_GROUP"]
        if group == "onboarding-layout" {
            // The other Settings fixtures search by Chinese titles. Keep this matrix language-independent.
            try await onboardingMatrix(home, layoutOnly: true)
            print("PASS onboarding layout " + (Bundle.main.preferredLocalizations.first ?? "unknown"))
            return
        }
        if group == "documentation" {
            try await SettingsDocumentationRegression.run()
            return
        }
        CommandsAndAliasesSettingsView.shortcutNamesForTesting = ["QA Shortcut"]
        if group == nil || group == "raycast" {
            try await raycastImport(home)
            guard Keychain.systemOperationCount == 0 else { throw Failure("Live credentials") }
            print("PASS Raycast system credential operations = 0")
            if group == "raycast" { return }
        }
        let store = try LocalStore(root: home.appending(path: "store"))
        if ProcessInfo.processInfo.environment["ASKY_INTERACTION_GROUP"] == "permissions" {
            try await permissions(store)
            guard Keychain.systemOperationCount == 0 else { throw Failure("Live credentials") }
            print("PASS system credential operations = 0")
            return
        }
        let manifest: JSONValue = [
            "id": "qa-fixture", "name": "QA Plugin", "version": "1", "apiVersion": 4, "entry": "rules.json", "tools": [],
            "commands": [["name": "run", "title": "QA Command", "keyword": "qr", "tool": "ui", "mode": "view"]],
            "configuration": [
                ["key": "advanced", "label": "QA Advanced", "type": "boolean"],
                ["key": "path", "label": "QA Conditional", "type": "text", "visibleWhen": "advanced"]
            ]
        ]
        let plugin = InstalledPlugin(manifest: try JSONDecoder().decode(PluginManifest.self, from: manifest.canonicalData()),
                                     repository: home.path, commit: "fixture", enabled: false, configuration: [:])
        store.setCodableSetting("plugins.installed", [plugin])
        let external = ExternalMCPServerConfig(id: "offline", name: "Offline", enabled: false, kind: .remote,
                                              url: "https://example.invalid/mcp")
        store.setCodableSetting("external.mcp.servers", [external])
        let app = try AppModel(root: store.root)
        guard app.keychain.isIsolated, !app.cloudSync.preferences.isEnabled else { throw Failure("iCloud must stay disabled") }
        if group == "model-dialog" {
            try await modelDialog(app)
            guard !NSApp.isActive, Keychain.systemOperationCount == 0 else { throw Failure("Isolation") }
            print("PASS DSButton model save, isActive=false, system credential operations=0")
            return
        }
        let router = app.settingsRouter
        let disabled = SettingsSearchIndex.search("菜单栏开关项", app: app)
        guard disabled.contains(where: { $0.id == "system-actions-menubar-items" &&
            $0.destination == .extensionModule(.systemActions, highlightID: "system-actions-enabled") })
            else { throw Failure("Disabled system actions target") }
        app.preferences.systemActionsEnabled = true
        app.preferences.showSystemActionsMenuBarIcon = false
        let hidden = SettingsSearchIndex.search("菜单栏开关项", app: app)
        guard hidden.contains(where: { $0.id == "system-actions-menubar-items" && $0.destination == .extensionModule(.systemActions, highlightID: "system-actions-menubar-icon") })
            else { throw Failure("Hidden menu target") }
        app.preferences.showSystemActionsMenuBarIcon = true
        app.preferences.windowManagementEnabled = true
        app.preferences.windowRooms = (1...3).map { WindowRoom(name: "QA Room \($0)") }
        app.settings.mcpEnabled = false
        let client = MCPInstance(name: "Test client", appPath: "/tmp/Example.app", bundleIdentifier: "test.client")
        try MCPInstanceStore(app.store).save(client, credentialHash: "unpaired-fixture")
        app.upsertSnippet(Snippet(id: "sample", name: "QA Snippet", content: "abc"))
        app.preferences.aliases = [LauncherAlias(alias: "qaapp", kind: "app", target: "/tmp/QA App.app"),
                                   LauncherAlias(alias: "qasc", kind: "shortcut", target: "QA Shortcut")]
        app.preferences.quicklinks = [Quicklink(name: "QA Quicklink", template: "https://example.com")]
        let only = ProcessInfo.processInfo.environment["ASKY_INTERACTION_GROUP"]
        if only == nil || only == "select" {
            try await anchoredSelect()
            try await windowRoomSelect(app)
            try await menuMorph()
            try await selectFocus(app)
            guard Keychain.systemOperationCount == 0 else { throw Failure("Live credentials") }
            print("PASS Select focus, system credential operations = 0")
            if only == "select" { return }
        }
        if only == nil || only == "precision" { try await precision(app) }
        if only == nil || only == "feedback" { try await feedback(app) }
        if only == "feedback" || only == "precision" {
            guard !NSApp.isActive, Keychain.systemOperationCount == 0 else { throw Failure("Regression isolation failed") }
            print("PASS isActive=false Keychain.systemOperationCount=0")
            return
        }
        if only == "apps-and-wm" {
            try await applicationAndWindowPages(app)
            guard Keychain.systemOperationCount == 0 else { throw Failure("Live credentials") }
            print("PASS apps and window management, system credential operations = 0")
            return
        }
        if only == "shortcuts" || only == "pages" {
            app.preferences.liquidGlass = !CommandLine.arguments.contains("--glass-off")
            guard SurfaceCompatibility.state.liquidGlassEnabled == app.preferences.liquidGlass else {
                throw Failure("Window backdrop preference out of sync")
            }
            print("Settings window glass=\(app.preferences.liquidGlass) legacy=\(SurfaceCompatibility.usesLegacyWindowMaterial)")
        }
        try await coldWindowSearch(app)
        var searchFrame = CGRect.zero
        SettingsSidebar.onSearchFrame = { searchFrame = $0 }
        defer { SettingsSidebar.onSearchFrame = nil }
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = window.contentView!
        root.layoutSubtreeIfNeeded()
        try await pause(250)
        if let only, !["pages", "subpages", "search", "onboarding", "shortcuts"].contains(only) {
            throw Failure("Unknown interaction group " + only)
        }
        if only == nil || only == "pages" {
            try await windowControls(window, search: searchFrame)
            try await pages(app, root)
        }
        if only == nil || only == "shortcuts" { try await shortcutSearch(app, root) }
        if only == nil || only == "subpages" { try await subpages(app, root) }
        if only == nil || only == "search" { try await search(app, root) }
        router.selectTab(.general)
        if only == nil || only == "onboarding" {
            try await onboarding(app)
            try await onboardingMatrix(home)
        }
        let controller = SettingsWindowController(app: app)
        controller.prewarmIfNeeded()
        guard let close = controller.window?.standardWindowButton(.closeButton) else { throw Failure("Close button") }
        close.performClick(nil)
        try await wait("native close") { controller.window == nil }
        guard !NSApp.isActive && Keychain.systemOperationCount == 0 else { throw Failure("Regression isolation failed") }
        print("PASS isActive=false Keychain.systemOperationCount=0")
    }

    static func permissions(_ store: LocalStore) async throws {
        let enabled: [SystemPermission] = [.accessibility, .screenRecording, .contacts, .microphone, .automation]
        let disabled: [SystemPermission] = [.calendar, .reminders, .speechRecognition, .fullDiskAccess]
        var states = Dictionary(uniqueKeysWithValues: enabled.map { ($0, PermissionState.authorized) })
        states[.automation] = .perTarget
        var requests: [SystemPermission] = []
        var reads: [SystemPermission] = []
        let model = PermissionSettingsModel(readState: { permission in
            reads.append(permission)
            return states[permission] ?? .notDetermined
        }, requestAccess: { permission in
            requests.append(permission)
            states[permission] = .authorized
            return .authorized
        })
        let app = try AppModel(root: store.root, permissionSettings: model)
        guard app.keychain.isIsolated, !app.cloudSync.preferences.isEnabled else { throw Failure("Isolation") }
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: 840))
        let root = window.contentView!
        root.layoutSubtreeIfNeeded()
        try await pause(250)
        try await type(SettingsTab.permissions.title, placeholder: L10n.text("搜索设置…"), in: root)
        try await click("settings-search-result-permissions-root", root)
        try await wait("permissions route") {
            app.settingsRouter.selectedTab == .permissions && !model.states.hasPendingStates
        }
        func checkRows() async throws {
            try await pause(100)
            root.layoutSubtreeIfNeeded()
            for permission in PermissionSettingsModel.permissions {
                let status = element("permission-status-" + permission.id, root) != nil
                let grant = element("permission-grant-" + permission.id, root) != nil
                let ready = states[permission] == .authorized || states[permission] == .perTarget
                guard status == ready, grant != ready else { throw Failure("Permission controls " + permission.id) }
            }
        }
        guard PermissionGroup.groups(in: model.states).map(\.permissions) == [enabled, disabled],
              PermissionGroup.groups(in: model.states, firstRows: true).flatMap(\.permissions).count == 3
        else { throw Failure("Mixed permission order") }
        try await checkRows()
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            window.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
            try await pause(350)
            root.layoutSubtreeIfNeeded()
            if let path = ProcessInfo.processInfo.environment["ASKY_PERMISSION_IMAGES"] {
                let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width * 2),
                    pixelsHigh: Int(root.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                image.size = root.bounds.size
                root.cacheDisplay(in: root.bounds, to: image)
                let url = URL(filePath: path).appending(path: "settings-permissions-\(appearance)@2x.png")
                try image.representation(using: .png, properties: [:])!.write(to: url)
            }
        }
        try await click("permission-grant-calendar", root)
        try await wait("calendar grant") { requests == [.calendar] && model.states[.calendar] == .authorized }
        try await checkRows()
        states[.screenRecording] = .denied
        reads.removeAll()
        try await click("permissions-refresh", root)
        try await wait("manual refresh") { app.settingsToast.current?.message == L10n.text("已刷新权限状态") }
        guard reads == PermissionSettingsModel.permissions,
              PermissionGroup.groups(in: model.states).first?.permissions.first == .screenRecording
        else { throw Failure("Core permission priority") }
        try await checkRows()
        states = Dictionary(uniqueKeysWithValues: PermissionSettingsModel.permissions.map { ($0, .authorized) })
        await model.refresh()
        try await checkRows()
        guard PermissionGroup.groups(in: model.states).map(\.permissions) == [PermissionSettingsModel.permissions]
        else { throw Failure("Expected one authorized group") }
        states.removeAll()
        await model.refresh()
        try await checkRows()
        guard PermissionGroup.groups(in: model.states).map(\.enabled) == [false]
        else { throw Failure("Expected one disabled group") }
        print("PASS permission grouping, grant, refresh, search and single-group states")
    }

    static func loginFeedback() async throws {
        let toast = SettingsToastModel()
        for status in [LaunchAtLoginStatus.notRegistered, .notFound, .unknown, .requiresApproval, .enabled] {
            for throwsError in [false, true] {
                let login = LaunchAtLoginModel(query: { status }, write: { _ in
                    if throwsError { throw Failure("offline") }
                    return status
                })
                let before = toast.presentationCount
                login.setFromSettings(false, toast: toast)
                try await wait("login disable") { login.pending == nil }
                guard toast.presentationCount == before, login.status == status else { throw Failure("Disable \(status)") }
                login.setFromSettings(true, toast: toast)
                try await wait("login enable") { login.pending == nil }
                let failed = status != .enabled
                guard toast.presentationCount == before + (failed ? 1 : 0), login.isEnabled == !failed,
                      !failed || toast.current?.actionTitle == L10n.text("打开登录项设置")
                else { throw Failure("Enable \(status)") }
                toast.dismiss()
            }
        }
        print("PASS login readback and throwing writes, 10 silent disables, one toast per failed enable")
    }

    static func syncFeedback() async throws {
        // The isolated HOME has no CloudDocs directory. Exercise the actual coordinator offline.
        let store = try LocalStore(root: FileManager.default.temporaryDirectory.appending(path: "sync-store"))
        store.setCodableSetting(CloudSyncPreferences.storageKey, CloudSyncPreferences(isEnabled: true))
        let app = try AppModel(root: store.root)
        let sync = app.cloudSync
        let toast = app.settingsToast
        let actions = sync.viewActions
        guard app.keychain.isIsolated, sync.status.backendKind == .iCloudDrive else { throw Failure("Cloud isolation") }
        await sync.refreshAvailability()
        guard !sync.viewState.canEnable, sync.preferences.isEnabled, toast.presentationCount == 0
        else { throw Failure("Passive iCloud failure") }
        func persisted() -> CloudSyncPreferences? {
            store.codableSetting(CloudSyncPreferences.storageKey, as: CloudSyncPreferences.self)
        }
        for (set, key) in [(actions.setSyncNotepad, \CloudSyncPreferences.syncNotepad),
                           (actions.setSyncSnippets, \.syncSnippets), (actions.setSyncMemory, \.syncMemory),
                           (actions.setSyncSettings, \.syncSettings)] {
            let before = toast.presentationCount
            set(false)
            try await wait("sync item disabled") { persisted()?[keyPath: key] == false }
            try await pause()
            guard toast.presentationCount == before else { throw Failure("Sync disable \(key)") }
            set(true)
            try await wait("sync item rollback") {
                !sync.preferences[keyPath: key] && persisted()?[keyPath: key] == false && toast.current != nil
            }
            guard toast.presentationCount == before + 1 else { throw Failure("Sync enable \(key)") }
            toast.dismiss()
        }
        for action in [actions.syncNow, actions.recheckAvailability] {
            let before = toast.presentationCount
            action()
            try await wait("sync action") { toast.current?.kind == .warning }
            guard toast.presentationCount == before + 1 else { throw Failure("Duplicate sync action toast") }
            toast.dismiss()
        }
        let before = toast.presentationCount
        actions.setEnabled(false)
        try await wait("sync disabled") { persisted()?.isEnabled == false && sync.status.phase == .disabled }
        actions.setEnabled(true)
        actions.setEnabled(false)
        try await pause()
        guard toast.presentationCount == before, !sync.preferences.isEnabled else { throw Failure("Sync disable") }
        actions.setEnabled(true)
        try await wait("sync unavailable") { toast.current?.kind == .warning }
        guard toast.presentationCount == before + 1, !sync.preferences.isEnabled, persisted()?.isEnabled == false
        else { throw Failure("Sync preflight rollback") }
        toast.dismiss()
        print("PASS iCloud silent refresh, five silent disables, superseded enable, five rollbacks and two manual failures")
    }

    static func externalMCPFeedback(_ app: AppModel) async throws {
        // A removed server makes both writes throw without opening a connection.
        let toast = app.settingsToast
        for tool in [nil, "fixture"] {
            let before = toast.presentationCount
            await MCPServerState.setEnabled(false, app: app, id: "removed", tool: tool)
            guard toast.presentationCount == before else { throw Failure("MCP disable") }
            await MCPServerState.setEnabled(true, app: app, id: "removed", tool: tool)
            guard toast.presentationCount == before + 1, toast.current?.kind == .error else { throw Failure("MCP enable") }
            toast.dismiss()
        }
        print("PASS external MCP server and tool write failures, silent disable and single enable error")
    }

    static func shortcutRefresh(_ app: AppModel) async throws {
        var loads = 0
        let before = app.settingsToast.presentationCount
        let host = NSHostingView(rootView: CommandsAndAliasesSettingsView(app: app, selectedTab: .shortcut) {
            loads += 1
            throw Failure("offline")
        }.frame(width: 708, height: 620))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 708, height: 620),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await wait("shortcut load") { loads > 0 }
        let initial = loads
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await wait("shortcut reactivation") { loads > initial }
        guard app.settingsToast.presentationCount == before else { throw Failure("Automatic shortcut feedback") }
        print("PASS silent shortcut load and reactivation failures")
    }

    /// Use the real Settings window with a synthetic login item. Never register or open System Settings.
    static func feedback(_ app: AppModel) async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let toast = app.settingsToast
        try await loginFeedback()
        try await syncFeedback()
        try await externalMCPFeedback(app)
        try await shortcutRefresh(app)
        let previous = app.settingsLoginItem
        let appearance = app.preferences.appearance
        defer {
            app.settingsLoginItem = previous
            app.preferences.appearance = appearance
            app.hotKeyStatus = ""
            toast.dismiss()
        }
        app.settingsRouter.selectTab(.general)
        app.preferences.showDockIcon = false
        for style in ["light", "dark"] {
            let initialCount = toast.presentationCount
            var opened = 0
            app.preferences.appearance = style
            app.settingsLoginItem = LaunchAtLoginModel(query: { .notRegistered }, write: { _ in .enabled },
                                                       openSettings: { opened += 1 })
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: style == "dark" ? .darkAqua : .aqua)
            let root = window.contentView!
            let size = root.bounds.size
            func snapshot(_ name: String) throws -> [Int] {
                root.layoutSubtreeIfNeeded()
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                    pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                bitmap.size = size
                // A 1× display otherwise upscales cached glyphs. Redraw only vector drawing
                // layers for export, leaving pre-rendered symbols and artwork intact.
                if window.backingScaleFactor < 2, let layer = root.layer {
                    func redrawText(_ layer: CALayer) {
                        if String(describing: Swift.type(of: layer)) == "CGDrawingLayer", layer.contentsScale < 2 {
                            layer.contentsScale = 2
                            layer.setNeedsDisplay()
                            layer.displayIfNeeded()
                        }
                        layer.sublayers?.forEach { redrawText($0) }
                    }
                    redrawText(layer)
                }
                root.cacheDisplay(in: root.bounds, to: bitmap)
                if let path = ProcessInfo.processInfo.environment["ASKY_FEEDBACK_IMAGES"] {
                    try bitmap.representation(using: .png, properties: [:])!.write(
                        to: URL(filePath: path).appending(path: "\(name)-\(style)@2x.png"))
                }
                let inset = Int(2 * (SettingsMetrics.sidebarWidth + 1 + SettingsMetrics.contentHorizontalPadding
                                     + SettingsMetrics.rowHorizontalPadding - 1))
                func red(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)!.redComponent }
                // General now has title ink at this x coordinate above the form.
                let formTop = Int(2 * SettingsPageLayout.headerHeight)
                let card = (formTop..<bitmap.pixelsHigh).filter { abs(red(inset, $0) - red(bitmap.pixelsWide - 10, $0)) > 0.015 }
                // DSSectionCard overlays dividers inside the 46 pt rows.
                let pitch = Int(2 * DSSizing.cellSingleHeight)
                let height = 6 * pitch
                guard let top = card.first, card.count > height else { throw Failure("Missing startup card \(name)") }
                let rows = (0..<6).map { top + $0 * pitch }
                guard card[height - 1] == top + height - 1, card[height] > top + height,
                      rows.dropFirst().allSatisfy({ abs(red(inset + 6, $0 - 1) - red(inset, $0 - 1)) > 0.02 })
                else { throw Failure("Unexpected startup card \(name) \(rows) \(card[height])") }
                print("GEOMETRY \(style) \(name) @2x rows=\(rows) height=\(pitch) next=\(card[height])")
                let dock = rows[2] + pitch / 2
                let login = rows[0] + pitch / 2
                let right = bitmap.pixelsWide - 2 * Int(SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding)
                let drift = (10...76).map { abs(red(right - $0, dock) - red(right - $0, login)) }.max()!
                guard drift < 0.05 else { throw Failure("Login switch not visually off \(name) \(drift)") }
                return rows + [card[height]]
            }
            root.layoutSubtreeIfNeeded()
            try await wait("initial login query") { app.settingsLoginItem.status == .notRegistered }
            try await pause(350)
            let baseline = try snapshot("baseline")
            let login = LaunchAtLoginModel(query: { .unknown }, write: { _ in throw Failure("offline") },
                                           openSettings: { opened += 1 })
            app.settingsLoginItem = login
            login.refresh()
            app.hotKeyStatus = L10n.text("组合键已被占用，请换一个")
            try await wait("passive query") { login.status == .unknown }
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            try await pause(150)
            guard toast.presentationCount == initialCount, toast.current == nil, try snapshot("clean") == baseline else { throw Failure("Passive login feedback") }
            try await click("settings-launch-at-login", root)
            try await wait("failed write") { login.pending == nil && toast.current?.kind == .error }
            try await pause(350)
            guard !login.isEnabled, toast.presentationCount == initialCount + 1, let item = toast.current,
                  item.actionTitle == L10n.text("打开登录项设置"), try snapshot("error") == baseline,
                  let action = views(NSView.self, root).first(where: { $0.accessibilityIdentifier() == "settings-toast-action-frame" }),
                  let overlay = root.subviews.last else { throw Failure("Failed login rollback or geometry") }
            ToastActionRegression.check(root, title: item.actionTitle!, context: "Settings \(style)", desktop: false)
            let rect = action.convert(action.bounds, to: root)
            let hit = root.hitTest(NSPoint(x: rect.midX, y: rect.midY))
            guard hit === overlay || hit?.isDescendant(of: overlay) == true,
                  overlay.hitTest(NSPoint(x: 2, y: rect.midY)) == nil else { throw Failure("Toast hit testing") }
            let stale = toast.current!.id
            try await click("settings-toast-action", root)
            toast.performAction(id: stale)
            guard opened == 1, toast.current == nil else { throw Failure("Action did not dismiss exactly once") }
            let approval = LaunchAtLoginModel(query: { .requiresApproval }, write: { _ in .requiresApproval },
                                              openSettings: { opened += 1 })
            app.settingsLoginItem = approval
            approval.refresh()
            try await wait("approval query") { approval.status == .requiresApproval }
            try await pause()
            guard toast.current == nil else { throw Failure("Passive approval toast") }
            try await click("settings-launch-at-login", root)
            try await wait("requires approval") { toast.current?.kind == .warning && !approval.isEnabled }
            try await pause(350)
            guard try snapshot("approval") == baseline else { throw Failure("Approval shifted startup card") }
            let replaced = toast.current!.id
            toast.showError("fixture", duration: .milliseconds(100))
            toast.performAction(id: replaced)
            guard opened == 1, toast.current?.message == "fixture" else { throw Failure("Stale action") }
            try await wait("auto dismissal") { toast.current == nil }
            guard let recorder = views(HotKeyRecorderField.self, root).first(where: isDisplayed),
                  !window.isVisible else { throw Failure("Missing offscreen recorder") }
            let original = recorder.label
            recorder.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            recorder.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "j",
                charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38)!)
            try await pause(350)
            guard recorder.label == original, let rejection = recorder.rejectedMessage,
                  recorder.anchoredPopover?.state.errorMessage == rejection, toast.current == nil,
                  try snapshot("rejected-shortcut") == baseline else { throw Failure("Shortcut rejection") }
            window.makeFirstResponder(nil)
            toast.dismiss()
            app.hotKeyStatus = ""
            print("PASS \(style) 46 pt rows, delta 0.0 pt, passive, rollback, approval, hit testing and expiry")
        }
    }

    /// Jump before the first preparation task can run, including a row below the viewport.
    static func coldWindowSearch(_ app: AppModel) async throws {
        let router = app.settingsRouter
        let items = SettingsSearchIndex.buildItems(app: app)
        guard let options = items.first(where: { $0.id == "windows-options" }),
              let command = items.last(where: { $0.id.hasPrefix("win-cmd-") }) else {
            throw Failure("Missing window search fixtures")
        }
        for item in [options, command] {
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer {
                router.didMountHighlight = nil
                window.close()
                router.selectTab(.general)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            var mounted: [UInt64: String] = [:]
            router.didMountHighlight = { id, nonce in mounted[nonce] = id }
            router.navigate(to: item.destination)
            window.contentView?.layoutSubtreeIfNeeded()
            guard router.selectedTab == .windows, let anchor = router.highlightTargetID else {
                throw Failure("Incorrect window search route " + item.id)
            }
            try await wait("cold " + anchor) { mounted[router.highlightNonce] == anchor }
            print("COLD " + anchor)
        }
    }

    static func pause(_ ms: Int = 60) async throws {
        try await Task.sleep(for: .milliseconds(ms))
        guard !NSApp.isActive, !NSApp.windows.contains(where: \.isVisible) else { throw Failure("Visible test window") }
    }

    static func wait(_ label: String, until predicate: () -> Bool) async throws {
        for _ in 0..<80 {
            if predicate() { return }
            try await pause(25)
        }
        throw Failure("Timeout: " + label)
    }

    static func views<T: NSView>(_ type: T.Type, _ root: NSView) -> [T] {
        var result: [T] = []
        if let view = root as? T { result.append(view) }
        for child in root.subviews { result += views(type, child) }
        return result
    }

    static func element(_ id: String, _ root: NSView, at screenPoint: NSPoint? = nil, byTitle: Bool = false) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            let matches = byTitle
                ? (read(#selector(NSAccessibilityProtocol.accessibilityTitle)) as? String == id ||
                   read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String == id ||
                   (read(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String == NSAccessibility.Role.staticText.rawValue &&
                    read(#selector(NSAccessibilityProtocol.accessibilityValue)) as? String == id))
                : read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id
            if matches {
                guard let screenPoint else { return node }
                if let rect = (node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue,
                   rect.contains(screenPoint) { return node }
            }
            let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
            for child in children { if let result = find(child) { return result } }
            if let view = node as? NSView {
                for child in view.subviews { if let result = find(child) { return result } }
            }
            return nil
        }
        return find(root)
    }

    static func click(_ id: String, _ root: NSView, byTitle: Bool = false) async throws {
        print("PRESS \(id)")
        if id == "settings-dialog-close" || id == "settings-dialog-submit" {
            try await wait(id) { SettingsControlRegression.find(id, in: root)?.action != nil }
            SettingsControlRegression.press(id, in: root)
            try await pause(45)
            return
        }
        var target: NSObject?
        try await wait(id) {
            root.layoutSubtreeIfNeeded()
            target = element(id, root, byTitle: byTitle)
            return target != nil
        }
        let selector = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        guard let target, target.responds(to: selector) else { throw Failure("Not pressable: \(id)") }
        if let button = target as? NSButton { button.performClick(nil) }
        else { _ = target.perform(selector) }
        try await pause(45)
    }

    static func type(_ text: String, placeholder: String, in root: NSView) async throws {
        var input: NSTextField?
        try await wait(placeholder) {
            input = views(NSTextField.self, root).first {
                $0.isEditable && ($0.placeholderAttributedString?.string ?? $0.placeholderString) == placeholder
                    && !$0.isHiddenOrHasHiddenAncestor
            }
            return input != nil
        }
        guard let input, input.window?.makeFirstResponder(input) == true,
              let editor = input.currentEditor() as? NSTextView else { throw Failure("Field editor: \(placeholder)") }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await pause(35)
    }

    static func tab(_ tab: SettingsTab, _ app: AppModel, _ root: NSView) async throws {
        try await click("settings-sidebar-" + tab.id, root)
        try await wait("selected " + tab.id) { app.settingsRouter.selectedTab == tab }
        guard SettingsTab.allCases.filter({ app.settingsRouter.isSidebarTabSelected($0) }) == [tab] else {
            throw Failure("Sidebar selection diverged from " + tab.id)
        }
    }

    // SwiftUI can keep a prepared page in the hierarchy at zero ancestor opacity.
    static func isDisplayed(_ view: NSView) -> Bool {
        var ancestor: NSView? = view
        while let current = ancestor {
            if current.isHidden || current.alphaValue == 0 { return false }
            ancestor = current.superview
        }
        return !view.visibleRect.isEmpty
    }

    static func windowControls(_ window: NSWindow, search: CGRect) async throws {
        window.center()
        guard let frameView = window.contentView?.superview, let screen = window.screen ?? NSScreen.main,
              window.collectionBehavior.isSuperset(of: [.fullScreenAuxiliary, .fullScreenDisallowsTiling]),
              window.collectionBehavior.isDisjoint(with: [.fullScreenPrimary, .fullScreenNone]),
              window.styleMask.isSuperset(of: [.closable, .miniaturizable, .resizable]),
              window.minSize.width == 800, window.maxSize.width == 800
        else { throw Failure("Settings window constraints") }
        func checkButtons() throws {
            frameView.layoutSubtreeIfNeeded()
            // Offscreen windows do not receive the normal AppKit chrome update after layout.
            window.update()
            guard window.hasShadow, !window.isOpaque, window.isMovable,
                  let frame = frameView.layer, frame.masksToBounds,
                  frame.cornerRadius == LauncherLayout.shellCornerRadius, frame.cornerCurve == .circular,
                  frame.borderWidth * window.backingScaleFactor == 1, frame.borderColor != nil
            else { throw Failure("Settings frame must match the Launcher shell after resizing") }
            var frames: [CGRect] = []
            for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(type), !button.isHiddenOrHasHiddenAncestor,
                      button.isEnabled, button.action != nil else { throw Failure("Window control \(type)") }
                let rect = button.convert(button.bounds, to: nil)
                let point = CGPoint(x: rect.midX, y: rect.midY)
                guard frameView.hitTest(point) === button,
                      abs(window.frame.height - rect.midY - 28) <= 0.5,
                      rect.minX > (frames.last?.maxX ?? 0) else { throw Failure("Window button \(type) \(rect)") }
                frames.append(rect)
            }
            let gap = search.minY - (window.frame.height - frames[0].minY)
            let top = window.frame.height - frames[0].maxY
            guard abs(frames[0].minX - 20) <= 0.5, abs(top - 21) <= 0.5, abs(gap - top) <= 0.5,
                  abs(search.minX - 12) <= 0.5, abs(SettingsMetrics.sidebarWidth - search.maxX - 12) <= 0.5,
                  abs(search.minY - 56) <= 0.5, abs(search.maxY - SettingsSidebar.searchBottom) <= 0.5,
                  abs(SettingsSidebar.headerInset - search.maxY - 16) <= 0.5,
                  frameView.hitTest(CGPoint(x: 150, y: window.frame.height - 28)) is WindowSnapDragArea.DragView
            else { throw Failure("Sidebar alignment or drag region \(frames) \(search)") }
            print("LIGHTS \(window.frame) \(frames) search=\(search) gap=\(gap)")
        }
        try checkButtons()
        let available = screen.visibleFrame
        let initial = window.frame
        let maximum = available.height
        guard window.maxSize.height >= maximum, initial.height == (maximum > 720 ? 720 : max(580, maximum - 24))
        else { throw Failure("Settings height limits") }
        let expanded = NSRect(x: initial.minX, y: available.minY, width: 800, height: maximum)
        func clickZoom(expecting expected: NSRect) async throws {
            window.standardWindowButton(.zoomButton)?.performClick(nil)
            try await pause(200)
            let frame = window.frame
            guard frame == expected, !window.styleMask.contains(.fullScreen)
            else { throw Failure("Zoom \(frame) expected \(expected)") }
            print("ZOOM height=\(frame.height) top=\(frame.maxY) delta=\(frame.maxY - expected.maxY)")
            try checkButtons()
        }
        try await clickZoom(expecting: expanded)
        try await clickZoom(expecting: initial)
        // Reopening at maximum height has no saved frame. Match the original AppKit center.
        window.setFrame(expanded, display: false)
        try await clickZoom(expecting: initial)
    }

    @discardableResult
    static func checkHeader(_ id: String, _ root: NSView, beforeDocumentation: Bool = false) async throws -> CGRect {
        try await wait(id) { element(id, root) != nil }
        guard let control = element(id, root), let window = root.window else { throw Failure("Missing " + id) }
        let target: AnyObject = control
        guard target.isAccessibilityEnabled?() == true, let frame = target.accessibilityFrame?()
        else { throw Failure("Disabled " + id) }
        let rect = window.convertFromScreen(frame)
        print("HEADER \(id) \(rect)")
        if id.hasSuffix("-refresh") || id.hasSuffix("-search-open") || id == "shortcut-filter" || id == "settings-documentation" {
            guard rect.size == CGSize(width: 32, height: 32) else { throw Failure("Header icon button \(id) \(rect)") }
        }
        let right = beforeDocumentation
            ? try await checkHeader("settings-documentation", root).minX - 8
            : window.frame.width - 18
        guard abs(rect.maxX - right) <= 0.5,
              abs(window.frame.height - rect.midY - 28) <= 0.5 else { throw Failure("Header alignment " + id) }
        return rect
    }

    static func pages(_ app: AppModel, _ root: NSView) async throws {
        guard Set(SettingsTab.allCases).count == 33, !SettingsTab.allCases.contains(.commands), DSSizing.commandRow == 46 else { throw Failure("Page or row contract") }
        var states: [SettingsTab: SettingsPageScrollState] = [:]
        SettingsPageScrollState.didMount = { tab, state in states[tab ?? app.settingsRouter.selectedTab] = state }
        defer { SettingsPageScrollState.didMount = nil }
        let initialCount = app.settingsToast.presentationCount
        try await tab(.about, app, root)
        let actions: [SettingsTab: String] = [
            .shortcuts: "shortcut-filter",
            .apps: "command-search-open",
            .quicklinks: "command-search-open", .shortcutAliases: "command-search-open",
            .extensions: "plugin-search-open", .snippets: "snippets-search-open",
            .settingsPages: "settings-page-search-open", .systemSettings: "system-setting-search-open",
            .systemActions: "system-action-search-open", .permissions: "permissions-refresh",
            .usage: "settings-usage-share"
        ]
        for page in SettingsTab.allCases {
            states[page] = nil
            try await tab(page, app, root)
            try await pause(100)
            root.layoutSubtreeIfNeeded()
            try await wait("mounted " + page.id) { states[page] != nil }
            guard element("settings-window-close", root) == nil else { throw Failure("Duplicate close on " + page.id) }
            let showsDocs = !SettingsDocumentationRegression.excluded.contains(page)
            if !showsDocs, element("settings-documentation", root) != nil {
                throw Failure("Unexpected documentation on " + page.id)
            }
            if let id = actions[page] {
                try await checkHeader(id, root, beforeDocumentation: showsDocs)
            } else if showsDocs {
                try await checkHeader("settings-documentation", root)
            } else {
                let topRight = CGPoint(x: root.bounds.width - 34, y: root.bounds.height - 28)
                guard root.superview?.hitTest(topRight) is WindowSnapDragArea.DragView
                else { throw Failure("Unexpected trailing control on " + page.id) }
            }
            guard let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { throw Failure(page.id) }
            root.cacheDisplay(in: root.bounds, to: image)
            let scroll = views(NSScrollView.self, root)
                .filter { $0.bounds.width > 400 && isDisplayed($0) }
                .max { $0.bounds.height < $1.bounds.height }
            if page == .permissions || page == .windows {
                guard scroll != nil else { throw Failure("Missing visible scroll view for " + page.id) }
            }
            var travel: CGFloat = 0
            guard let state = states[page] else { throw Failure(page.id) }
            let pinned = page == .general || page == .shortcuts
            guard state.titleProgress == (pinned ? 1 : 0), state.fadeHeight == 0,
                  !state.compactTitleFrame.isEmpty, !pinned || element("settings-compact-module-title", root) != nil
            else { throw Failure("Initial title \(page.id) alpha=\(state.titleProgress)") }
            print("INITIAL \(page.id) \(page.title) alpha=\(state.titleProgress) frame=\(state.compactTitleFrame)")
            var fade = state.fadeHeight
            var title = state.titleProgress
            if let scroll, let document = scroll.documentView {
                travel = max(0, document.bounds.height - scroll.contentView.bounds.height)
                if travel > 0 {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: travel))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await pause()
                    root.layoutSubtreeIfNeeded()
                    fade = state.fadeHeight
                    title = state.titleProgress
                    if travel > 180 && (fade < SettingsPageLayout.topFadeHeight || title != 1) {
                        throw Failure("Scroll handoff \(page.id) travel=\(travel) fade=\(fade) title=\(title)")
                    }
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
            guard app.settingsToast.presentationCount == initialCount else { throw Failure("Passive toast on \(page.id)") }
            print("TAB \(page.id) \(page.title) scroll=\(Int(travel)) fade=\(Int(fade)) title=\(title)")
        }
        try await tab(.usage, app, root)
        try await click("settings-usage-share", root)
        guard let preview = ChatShareWindowController.shared.window, preview.contentView != nil,
              !preview.isVisible else { throw Failure("Missing offscreen usage preview") }
        preview.close()
    }

    static func shortcutSearch(_ app: AppModel, _ root: NSView) async throws {
        let originalPreferences = app.preferences
        defer { app.preferences = originalPreferences }
        precondition(app.shortcutCoordinator.resetGlobal(.windowSearch) == .accepted)
        precondition(app.shortcutCoordinator.resetGlobal(.voiceInput) == .accepted)
        guard let window = root.window, let frameView = root.superview else { throw Failure("Offscreen window") }
        let prompt = L10n.text("搜索指令或名称")
        var frames: [String: CGRect] = [:]
        var mounted: SettingsPageScrollState?
        SettingsPageSearch.onSearchFrame = { frames[$0] = $1 }
        SettingsPageScrollState.didMount = { _, state in mounted = state }
        defer {
            SettingsPageSearch.onSearchFrame = nil
            SettingsPageScrollState.didMount = nil
        }
        func snapshot(_ name: String, compositeGlass: Bool = false) throws {
            guard let directory = ProcessInfo.processInfo.environment["ASKY_SETTINGS_IMAGES"] else { return }
            frameView.layoutSubtreeIfNeeded()
            let image: NSBitmapImageRep
            if compositeGlass {
                image = try OffscreenWindowRenderer.capture(window)
            } else {
                guard !window.isVisible, !NSApp.isActive,
                      let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds),
                      bitmap.pixelsWide == Int(frameView.bounds.width * 2) else { throw Failure("Expected offscreen 2x") }
                frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
                image = bitmap
            }
            try image.representation(using: .png, properties: [:])?.write(
                to: URL(filePath: directory).appending(path: name + "@2x.png"))
        }
        // Include rows below the viewport, excluding the two prewarmed pages.
        func shortcutScroll() -> NSScrollView? {
            views(NSScrollView.self, root).first { isDisplayed($0) && $0.bounds.width > 400 }
        }
        func rows<T: NSView>(_ type: T.Type) -> [T] {
            guard let scroll = shortcutScroll() else { return [] }
            return views(type, scroll)
        }
        func recorders() -> [HotKeyRecorderField] { rows(HotKeyRecorderField.self) }
        func filter(_ query: String) async throws {
            try await type(query, placeholder: prompt, in: root)
            root.layoutSubtreeIfNeeded()
            try await pause(80)
        }
        func aliases() -> [String] {
            rows(NSTextField.self).filter {
                $0.isEditable && ($0.placeholderAttributedString?.string ?? $0.placeholderString) == L10n.text("别名")
            }.map(\.stringValue)
        }
        func empty() -> Bool { element("settings-command-search-empty", root) != nil && recorders().isEmpty }

        let router = app.settingsRouter
        let originalAppearance = app.preferences.appearance
        let originalWindowAppearance = window.appearance
        defer {
            app.preferences.appearance = originalAppearance
            window.appearance = originalWindowAppearance
            router.selectTab(.general)
        }
        for theme in ["light", "dark"] {
            frames.removeAll()
            app.preferences.appearance = theme
            window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
            router.selectTab(.general)
            try await pause(300)
            try snapshot("general-" + theme)
            try await tab(.apps, app, root)
            try await wait("Commands search trigger") { frames["command-search"]?.width == SettingsMetrics.controlHeight }
            let commandTrigger = frames["command-search"]
            try snapshot("commands-collapsed-" + theme)
            try await click("command-search-open", root)
            try await pause(400)
            try snapshot("commands-" + theme)
            try await filter("剪贴")
            try await pause(160)
            try snapshot("commands-filtered-" + theme)
            mounted = nil
            try await tab(.shortcuts, app, root)
            try await pause(300)
            try snapshot("shortcuts-" + theme)
            let filterFrame = try await checkHeader("shortcut-filter", root)
            guard element("shortcut-scope", root) == nil,
                  let scroll = shortcutScroll(), let state = mounted,
                  let expanded = frames["command-search"], expanded.width == SettingsMetrics.searchFieldWidth,
                  let trigger = commandTrigger else {
                throw Failure("Missing search geometry \(frames)")
            }
            guard frames["shortcut-search"] == trigger && trigger.maxX == filterFrame.minX - 8 &&
                  expanded.maxX == trigger.maxX else { throw Failure("Shortcut search and filter order \(frames) \(filterFrame)") }
            let title = state.compactTitleFrame
            guard title.midY == 28, title.midY == trigger.midY, title.midY == expanded.midY else { throw Failure("Shortcut title or scope alignment") }
            func checkPinned(_ expected: CGRect) async throws {
                for y: CGFloat in [160, 0] {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await pause(150)
                    root.layoutSubtreeIfNeeded()
                    let pinnedFilter = try await checkHeader("shortcut-filter", root)
                    guard pinnedFilter == filterFrame, scroll.contentView.bounds.minY == y, state.titleProgress == 1,
                          state.compactTitleFrame == title, frames["shortcut-search"] == expected
                    else { throw Failure("Shortcut header moved at \(y) pt: \(frames)") }
                }
            }
            try await click(ShortcutCategory.commands.title, root, byTitle: true)
            try await pause(400)
            try await checkPinned(trigger)
            try await click("shortcut-search-open", root)
            try await wait("Shortcut field left of filter") { frames["shortcut-search"] == expanded }
            try await checkPinned(expanded)
            print("FIELDS \(theme) trigger=\(trigger) expanded=\(expanded) filter=\(filterFrame) title=\(title) scroll=160")
            let original = recorders().count
            guard original == 2 else { throw Failure("Global shortcut rows") }
            try await filter("剪贴")
            guard aliases().contains("cb"),
                  recorders().first?.label == app.preferences.clipboardHotKey.label,
                  rows(SettingsMoreMenuAnchorView.self).isEmpty else { throw Failure("Filtered command controls \(aliases()) \(recorders().map(\.label))") }
            try await pause(160)
            try snapshot("filtered-" + theme)
            guard let clipboard = recorders().first, clipboard.apply(18, 6656, "⌃⌥⇧ 1") == .accepted,
                  app.shortcutCoordinator.resetGlobal(.clipboard) == .accepted
            else { throw Failure("Filtered recorder or reset") }
            try await pause(100)
            guard app.preferences.clipboardHotKey == GlobalHotKeySlot.clipboard.defaultShortcut else {
                throw Failure("Filtered reset")
            }
            app.settingsToast.dismiss()
            try await type("clipqa", placeholder: L10n.text("别名"), in: root)
            _ = window.makeFirstResponder(nil)
            try await wait("Edited alias") { app.commandKeyword("clipboard") == "clipqa" }
            try await filter("CLIPQA")
            guard aliases() == ["clipqa"] else { throw Failure("Custom alias") }
            _ = app.commandCoordinator.resetLauncherKeyword(for: "clipboard")
            try await wait("Alias reset") { empty() }
            for (term, alias) in [("jiantie", "cb"), (" SW ", "sw"), ("CB", "cb"), ("newchat", "newchat"), ("aichat", "newchat"),
                                  ("menu", "menu"), ("math", "math"), ("unit", "unit"), ("fx", "fx"), ("calc", "calc")] {
                try await filter(term)
                guard aliases().contains(alias) else { throw Failure("Alias \(term) -> \(aliases())") }
            }
            try await filter("Space")
            // The English titles of the four desktop Space commands also match this query.
            let spaceCommands: [WindowTilingCommandID] = [.previousSpace, .nextSpace, .moveToPreviousSpace, .moveToNextSpace]
            let spaceLabels = [app.preferences.launcherHotKey.label, app.preferences.voiceInputHotKey.label]
                + spaceCommands.map { app.preferences.windowHotKey(for: $0)?.label ?? "" }
            guard recorders().map(\.label).sorted() == spaceLabels.sorted() else { throw Failure("Space filter") }
            try await filter("⌃⇧ W")
            guard aliases() == ["sw"] else { throw Failure("Window binding") }
            try await click("shortcut-search-clear", root)
            try await wait("Clear global") { recorders().count == original }
            try await filter("unmatched-84729")
            guard empty() else { throw Failure("Empty global results") }
            try await click("shortcut-search-clear", root)
            let morph = MenuMorphRegression()
            morph.observe()
            defer { morph.stop() }
            func openFilter(beside search: CGRect) async throws {
                guard frames["shortcut-search"] == search else { throw Failure("Search moved before filter opened") }
                try await click("shortcut-filter", root)
                try await pause(450)
                guard let overlay = SettingsListMenu.activeOverlay(in: window),
                      let row = element("settings-list-option-global", overlay) as AnyObject?,
                      let screen = row.accessibilityFrame?() else {
                    throw Failure("Missing expanded filter row")
                }
                let first = window.convertFromScreen(screen)
                let inset = SettingsChoiceLayout.menuPadding
                guard abs(first.maxX + inset - filterFrame.maxX) <= 0.5,
                      abs(first.maxY + inset - filterFrame.maxY) <= 0.5 else {
                    throw Failure("Filter detached from trigger \(filterFrame), first row \(first)")
                }
                guard frames["shortcut-search"] == search, first.minX - inset <= search.minX + 0.5,
                      first.minX - inset > title.maxX,
                      (element("shortcut-filter", root) as AnyObject?)?.isAccessibilityEnabled?() != true else {
                    throw Failure("Filter must cover the stationary search control \(frames) \(first)")
                }
                print("Filter first row \(first), covered search \(search)")
            }
            func closeFilter(outside: Bool) async throws {
                try await morph.close("Shortcut filter \(theme)", in: root, mounted: {
                    SettingsListMenu.activeOverlay(in: window) != nil
                }) {
                    if outside { MenuMorphRegression.outside(window) }
                    else { MenuMorphRegression.escape(window) }
                }
                guard try await checkHeader("shortcut-filter", root) == filterFrame else {
                    throw Failure("Filter did not return to its original frame")
                }
            }
            try await openFilter(beside: expanded)
            try snapshot("filter-open-" + theme, compositeGlass: true)
            MenuMorphRegression.key(125, in: window) // Down to commands
            MenuMorphRegression.key(36, in: window)
            try await wait("Commands only") { recorders().isEmpty }
            MenuMorphRegression.key(126, in: window) // Up to global
            MenuMorphRegression.key(49, in: window)
            try await wait("Global and commands") { recorders().count == original }
            try await closeFilter(outside: false)
            // Accessibility presses bypass the mouse-down that normally ends editing outside the field.
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            try await wait("Collapsed search beside the active filter") { frames["shortcut-search"] == trigger }
            try await openFilter(beside: trigger)
            try snapshot("filter-multiple-" + theme, compositeGlass: true)
            try await click("settings-list-option-reset", root)
            try await click("settings-list-option-local", root)
            try await wait("Local only after clear") { recorders().isEmpty }
            try await closeFilter(outside: true)
            try snapshot("filter-closed-" + theme, compositeGlass: true)
            try await click(ShortcutCategory.local.title, root, byTitle: true)
            try await pause(400)
            let local = recorders().count
            guard local == LocalShortcutAction.allCases.filter(\.isConfigurable).count else { throw Failure("Local rows") }
            guard try await checkHeader("shortcut-filter", root) == filterFrame else { throw Failure("Filter moved on collapse") }
            try await click("shortcut-search-open", root)
            try await wait("Reopened search beside the active filter") { frames["shortcut-search"] == expanded }
            for term in ["关闭对话", "Cmd+W", "⌘ W"] {
                try await filter(term)
                guard recorders().map(\.label) == ["⌘ W"] else { throw Failure("Local filter \(term)") }
            }
            try await filter("W")
            guard recorders().contains(where: { $0.label == "⌘ W" }) else { throw Failure("Key W") }
            try await filter("Cmd")
            let labels = recorders().map(\.label).sorted()
            try await filter("⌘")
            guard !labels.isEmpty, labels == recorders().map(\.label).sorted() else { throw Failure("Cmd vs ⌘") }
            try await click("shortcut-search-clear", root)
            try await pause(100)
            guard recorders().count == local else { throw Failure("Clear local") }
            try await filter("unmatched-84729")
            router.navigate(to: .tab(.shortcuts, highlightID: "hotkey-global-launcher"))
            // Revealing a global binding clears filters but preserves the expanded local group.
            try await wait("Global highlight under filter") {
                let visible = recorders()
                return visible.count == original + local &&
                    visible.contains { $0.label == app.preferences.launcherHotKey.label } &&
                    visible.contains { $0.label == app.preferences.voiceInputHotKey.label } &&
                    element("shortcut-search-clear", root) == nil
            }
            print("PASS shortcut search \(theme) global=\(original) local=\(local)")
        }
    }

    static func closeDialog(_ root: NSView) async throws {
        try await wait("dialog") { !views(SettingsDialogOverlay.self, root).isEmpty }
        try await click("settings-dialog-close", root)
        try await wait("dialog dismissed") { views(SettingsDialogOverlay.self, root).isEmpty }
    }

    static func search(_ app: AppModel, _ root: NSView) async throws {
        let router = app.settingsRouter
        var items = SettingsSearchIndex.buildItems(app: app)
        let plugins = await app.tools.plugins.installed()
        let pluginItems = SettingsSearchIndex.search("QA", app: app, plugins: plugins).filter { $0.id.hasPrefix("plugin-") }
        guard pluginItems.count == 4 else { throw Failure("Expected plugin and three plugin rows") }
        items += pluginItems
        guard Set(items.map(\.id)).count == items.count else { throw Failure("Duplicate search IDs") }
        for tab in SettingsTab.allCases {
            guard items.contains(where: { $0.title == tab.title }) else { throw Failure("Missing tab \(tab.id)") }
        }
        let web = items.filter { $0.id.hasPrefix("cmd-builtin-") }
        guard !web.isEmpty, web.allSatisfy({ item in
            let router = SettingsRouter()
            router.navigate(to: item.destination)
            return router.selectedTab == .chrome && router.extensionPath == [.builtInWebSearch] &&
                router.highlightTargetID == "command-" + item.id.dropFirst("cmd-builtin-".count)
        }) else { throw Failure("Built-in web search routes") }
        for (id, destination) in [
            ("about-author", SettingsDestination.tab(.about, highlightID: "about-author")),
            ("skill-directories", .tab(.aiCapabilities, highlightID: "skill-directories")),
            ("agent-instructions", .tab(.agent, highlightID: "agent-instructions"))
        ] where !items.contains(where: { $0.id == id && $0.destination == destination }) {
            throw Failure("Invalid route " + id)
        }
        var mounted: [UInt64: String] = [:]
        router.didMountHighlight = { id, nonce in mounted[nonce] = id }
        defer { router.didMountHighlight = nil }
        var failures: [String] = []
        for item in items {
            let expected = SettingsRouter()
            expected.navigate(to: item.destination)
            let anchor = expected.highlightTargetID
            let title = item.title
            guard SettingsSearchIndex.search(title, app: app, plugins: plugins).contains(where: { $0.id == item.id }) else {
                failures.append(item.id + " not indexed")
                continue
            }
            try await type(title, placeholder: L10n.text("搜索设置…"), in: root)
            try await wait("query " + title) { router.searchQuery == title }
            try await click("settings-search-result-" + item.id, root)
            try await wait("route " + item.id) {
                router.searchQuery.isEmpty && router.selectedTab == expected.selectedTab &&
                    router.selectedPlugin?.id == expected.selectedPlugin?.id &&
                    router.extensionPath == expected.extensionPath && router.dataAndMCPPath == expected.dataAndMCPPath
            }
            let selected = SettingsTab.allCases.filter { router.isSidebarTabSelected($0) }
            guard selected == (expected.selectedPlugin == nil ? [expected.selectedTab] : []) else {
                throw Failure("Sidebar selection after " + item.id)
            }
            if let anchor {
                let nonce = router.highlightNonce
                do { try await wait("mounted " + anchor) { mounted[nonce] == anchor } }
                catch { failures.append(item.id + " -> " + anchor); print("MISS \(item.id) \(anchor)") }
            }
            if case .agent(let route) = item.destination {
                let id = route == .soul ? "soulMarkdownEditor" : "memoryIndexEditor"
                try await wait(id) { views(NSTextView.self, root).contains { $0.accessibilityIdentifier() == id } }
            }
            if item.id == "system-actions-menubar-items" {
                guard anchor == item.id, mounted[router.highlightNonce] == item.id,
                      views(SettingsDialogOverlay.self, root).isEmpty else {
                    throw Failure("Expected the inline menu bar list to be highlighted")
                }
            } else if item.id.hasPrefix("plugin-field/") && !item.id.contains("/cmd-") {
                try await closeDialog(root)
            }
            if expected.selectedPlugin != nil {
                try await checkHeader("plugin-command-search-open", root, beforeDocumentation: true)
            }
            print("SEARCH \(item.id) \(title) -> \(router.selectedTab.id) \(router.activePageTitle) \(anchor ?? "-")")
        }
        guard failures.isEmpty else { throw Failure(failures.joined(separator: ", ")) }
        print("PASS \(items.count) search results, \(mounted.count) mounted highlights")
    }

    static func checkSubpageHeader(_ root: NSView) async throws {
        try await pause(320)
        try await checkHeader("settings-documentation", root)
        guard let window = root.window else { throw Failure("Detached detail pane") }
        func frame(_ id: String) throws -> CGRect {
            guard let item = element(id, root) as AnyObject?, let rect = item.accessibilityFrame?()
            else { throw Failure("Missing " + id) }
            return window.convertFromScreen(rect)
        }
        let back = try frame("settings-subpage-back")
        let title = try frame("settings-subpage-title")
        let midY = window.frame.height - back.midY
        print("BACK \(back) title=\(title) midY=\(midY) delta=\(title.midY - back.midY)")
        guard back.size == CGSize(width: 32, height: 32), back.minX == 257, midY == 28,
              title.minX - back.maxX == 10, title.midY == back.midY
        else { throw Failure("Subpage header alignment") }
    }

    static func subpages(_ app: AppModel, _ root: NSView) async throws {
        let router = app.settingsRouter
        let inlineLists: [(SettingsTab, String)] = [
            (.search, L10n.text("包含的文件夹")), (.search, L10n.text("忽略规则")),
            (.windows, L10n.text("新建窗口场景")),
            (.clipboard, L10n.text("添加排除应用"))
        ]
        for (page, title) in inlineLists {
            try await tab(page, app, root)
            try await wait(title) { router.extensionPath.isEmpty && element(title, root, byTitle: true) != nil }
        }
        try await tab(.chrome, app, root)
        try await click("built-in-web-search-entry", root)
        try await wait("built-in-web-search-entry") { router.extensionPath == [.builtInWebSearch] }
        try await checkSubpageHeader(root)
        try await checkHeader("command-search-open", root, beforeDocumentation: true)
        try await click("command-search-open", root)
        try await type("GitHub", placeholder: L10n.text("搜索指令或名称"), in: root)
        try await wait("GitHub filter") {
            let visible = views(NSTextField.self, root).filter { !$0.visibleRect.isEmpty }.map(\.stringValue)
            return visible.contains(app.commandKeyword("gh")) && !visible.contains(app.commandKeyword("go"))
        }
        try await click("command-search-clear", root)
        try await wait("restored web commands") {
            views(NSTextField.self, root).contains { $0.stringValue == app.commandKeyword("go") && !$0.visibleRect.isEmpty }
        }
        try await click("settings-subpage-back", root)
        try await wait("pop built-in-web-search-entry") { router.extensionPath.isEmpty }
        print("SUBPAGE built-in-web-search-entry")
        try await tab(.systemActions, app, root)
        try await wait("inline menu bar selection") {
            element("reorder-add-" + L10n.text("菜单栏开关项", table: .systemActions), root) != nil && router.extensionPath.isEmpty
        }
        try await tab(.permissions, app, root)
        let permissionsRefresh = try await checkHeader("permissions-refresh", root)
        try await click("permissions-refresh", root)
        try await tab(.agent, app, root)
        app.settings.agentCustomInstructions = "Original"
        for soul in [true, false] {
            let id = soul ? "soulMarkdownEditor" : "memoryIndexEditor"
            try await click(soul ? "agent-card-soul" : "agent-card-memory", root)
            try await checkSubpageHeader(root)
            var editor: NSTextView?
            try await wait(id) {
                editor = views(NSTextView.self, root).first { $0.accessibilityIdentifier() == id }
                return editor != nil
            }
            let replacement = soul ? "Changed instructions" : "Memory fixture"
            editor?.string = soul ? app.memory.readSoul().replacingOccurrences(of: "Original", with: replacement) : replacement
            editor?.didChangeText()
            try await wait("autosave " + id) {
                if soul { return app.memory.readSoul().contains(replacement) && app.settings.agentCustomInstructions == replacement }
                return app.memory.read().contains(replacement)
            }
            try await click("settings-subpage-back", root)
            try await pause(300)
            print("EDITOR \(id) autosaved")
        }
        try await tab(.dataAndMCP, app, root)
        let savedFolders = app.settings.notesFolders
        let sources = app.settings.enabledSources
        app.settings.enabledSources.remove(.notes)
        app.settings.notesFolders = [
            NotesFolder(account: "iCloud", folder: "Notes"),
            NotesFolder(account: "iCloud", folder: "Recently Deleted"),
            NotesFolder(account: "On My Mac", folder: "Notes")
        ]
        try await click("settings-notes-folders", root)
        try await checkSubpageHeader(root)
        let notesRefresh = try await checkHeader("notes-folders-refresh", root, beforeDocumentation: true)
        guard notesRefresh == permissionsRefresh.offsetBy(dx: -40, dy: 0), element("notes-folders-search-open", root) == nil
        else { throw Failure("Notes refresh must precede documentation without a search field") }
        try await wait("All Notes folders visible") {
            app.settings.notesFolders.allSatisfy {
                element($0.account + " › " + $0.folder, root, byTitle: true) != nil
            } && app.settings.notesFolders.count == 3
        }
        try await click("settings-subpage-back", root)
        app.settings.notesFolders = savedFolders
        app.settings.enabledSources = sources
        try await tab(.mcp, app, root)
        try await click("add-external-mcp", root)
        try await closeDialog(root)
        try await click("edit-external-mcp-offline", root)
        try await wait("edit external MCP") { router.dataAndMCPPath == [.editExternalMCP(id: "offline")] }
        try await checkSubpageHeader(root)
        try await checkHeader("external-mcp-delete", root, beforeDocumentation: true)
        try await click("settings-subpage-back", root)
        try await click("settings-asky-mcp", root)
        try await checkSubpageHeader(root)
        try await click("mcp-connect", root)
        try await closeDialog(root)
        try await click("settings-more-menu-trigger", root)
        try await click("settings-more-menu-item-0", root)
        try await closeDialog(root)
        try await click("settings-subpage-back", root)
        print("MCP connect and details")
        try await tab(.model, app, root)
        ModelProfileEditorDialog.offlineFixture = ("fixture", "synthetic")
        defer { ModelProfileEditorDialog.offlineFixture = nil }
        try await click("model-profile-add", root)
        try await saveModel("fixture", app, root)
        let id = app.modelProfileCatalog.activeID
        ModelProfileEditorDialog.offlineFixture = ("edited", "synthetic")
        try await click("settings-more-menu-trigger", root)
        try await click("settings-more-menu-item-0", root)
        try await saveModel("edited", app, root)
        guard id != nil, id == app.modelProfileCatalog.activeID, app.modelProfileCatalog.profiles.count == 1
            else { throw Failure("Model edit did not preserve identity") }
        print("MODEL add and edit")
        try await tab(.backup, app, root)
        let url = app.store.root.appending(path: "backup.json")
        SettingsFileSelectionFixture.url = url
        defer { SettingsFileSelectionFixture.url = nil }
        try await click("general-export-configuration", root)
        let preview = try ConfigurationBackupService.previewImport(fromFileAt: url, currentApp: app)
        // The export picker no longer offers retired Script Commands (#180 / PR #199).
        guard preview.backup.availableSections == BackupSection.exportableAll,
              !preview.summaryItems.contains(where: { $0.id == .scriptCommands }) else { throw Failure("Export selection") }
        let originalAppearance = app.preferences.appearance
        let originalBrowser = app.webSearchBrowserID
        for partial in [true, false] {
            app.preferences.appearance = originalAppearance == "light" ? "dark" : "light"
            app.webSearchBrowserID = "test.changed"
            try await click("general-import-configuration", root)
            try await wait("backup overlay") { !views(SettingsDialogOverlay.self, root).isEmpty }
            guard let overlay = views(SettingsDialogOverlay.self, root).first else { throw Failure("No import preview") }
            if partial {
                try await click("backup-select-all", overlay)
                try await click("backup-section-general", overlay)
            }
            try await click("settings-dialog-submit", overlay)
            try await wait("backup restored") {
                views(SettingsDialogOverlay.self, root).isEmpty && app.preferences.appearance == originalAppearance &&
                    app.webSearchBrowserID == (partial ? "test.changed" : originalBrowser)
            }
        }
        print("BACKUP export, preview, partial and full import")
    }

    static func modelDialog(_ app: AppModel) async throws {
        let window = SettingsEditingWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 720),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close(); ModelProfileEditorDialog.offlineFixture = nil }
        var initialID: String?
        for name in ["fixture", "edited"] {
            ModelProfileEditorDialog.offlineFixture = (name, "synthetic")
            let host = NSHostingView(rootView: Color.clear.frame(width: 800, height: 720))
            window.contentView = host
            let overlay = SettingsDialogOverlay(content: AnyView(ModelProfileEditorDialog(
                app: app, initialProfileID: initialID,
                onSaved: { _ in host.subviews.compactMap { $0 as? SettingsDialogOverlay }.first?.removeFromSuperview() },
                close: { preconditionFailure("Unexpected cancel") }).environment(app.settingsToast)))
            overlay.frame = host.bounds
            host.addSubview(overlay)
            host.layoutSubtreeIfNeeded()
            try await saveModel(name, app, host)
            guard let active = app.modelProfileCatalog.activeID, initialID == nil || initialID == active,
                  app.modelProfileCatalog.profiles.count == 1 else { throw Failure("Model identity") }
            initialID = active
        }
    }

    static func saveModel(_ name: String, _ app: AppModel, _ root: NSView) async throws {
        try await wait("save model " + name) {
            guard let overlay = views(SettingsDialogOverlay.self, root).first else { return false }
            return SettingsControlRegression.find("settings-dialog-submit", in: overlay)?.action != nil
        }
        try await click("settings-dialog-submit", root)
        try await wait("saved " + name) { views(SettingsDialogOverlay.self, root).isEmpty }
        guard let profile = app.modelProfileCatalog.profiles.first(where: { $0.configuration.modelName == name }),
              try app.keychain.read(account: profile.configuration.credentialRef) == "synthetic"
            else { throw Failure("Isolated model save " + name) }
    }

    static func onboarding(_ app: AppModel) async throws {
        ModelProfileEditorDialog.offlineFixture = ("onboarding", "synthetic")
        defer { ModelProfileEditorDialog.offlineFixture = nil }
        let launcher = LauncherController(model: LauncherModel(app: app, searchProviders: []))
        let controller = OnboardingWindowController(app: app, launcher: launcher)
        var requests: [SystemPermission] = []
        var finished = 0
        controller.onPermissionRequest = { requests.append($0); return .authorized }
        controller.onFinish = { window in finished += 1; window.close() }
        let windows = NSHashTable<NSWindow>.weakObjects()
        for index in 0..<10 {
            let window = controller.makeWindow()
            windows.add(window)
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            guard controller.flow.step == .welcome else { throw Failure("Onboarding stale step") }
            try await click("onboarding-next", root)
            try await click("onboarding-back", root)
            guard controller.flow.step == .welcome else { throw Failure("Onboarding back") }
            for step in OnboardingFlow.Step.allCases.dropFirst() {
                try await click("onboarding-next", root)
                guard controller.flow.step == step else { throw Failure("Onboarding \(step)") }
                if index == 0 && step == .permissions {
                    try await click("onboarding-accessibility", root)
                    try await click("onboarding-full-disk", root)
                }
                if index == 0 && step == .ai {
                    try await click("onboarding-add-provider", root)
                    try await saveModel("onboarding", app, root)
                }
            }
            try await click(index.isMultiple(of: 2) ? "onboarding-next" : "onboarding-close", root)
            guard !controller.isOpen else { throw Failure("Onboarding failed to close") }
        }
        try await wait("release onboarding windows") { windows.allObjects.isEmpty }
        guard finished == 5 && requests == [.accessibility, .fullDiskAccess] else { throw Failure("Onboarding actions") }
        print("ONBOARDING 10 cycles, 0 retained windows")
    }
}

extension SettingsInteractionRegression {
    static func applicationAndWindowPages(_ app: AppModel) async throws {
        let router = app.settingsRouter
        router.selectTab(.shortcuts)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1092, height: 692),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        let plan = app.shortcutCoordinator.windowPresetPlan(.rectangle)
        guard app.shortcutCoordinator.applyWindowPreset(.rectangle, confirming: plan) else { throw Failure("Preset") }
        let pages = HStack(spacing: 12) {
            VStack(spacing: 12) {
                ShortcutsSettingsView(app: app).frame(height: 188)
                CommandsAndAliasesSettingsView(app: app, selectedTab: .app)
            }
            .frame(width: 540)
            WindowTilingCommandsSubpage(app: app, onBack: {}).frame(width: 540)
        }
        .frame(width: 1092, height: 692)
        .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: pages)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await pause(400)
        try await click("shortcut-search-open", host)
        try await type("应用启动与切换快捷键", placeholder: L10n.text("搜索指令或名称"), in: host)
        try await click("window-command-search-open", host)
        try await type("六分屏", placeholder: L10n.text("搜索分屏指令或名称", table: .windowManagement), in: host)
        window.makeFirstResponder(nil)
        try await pause(450)
        host.layoutSubtreeIfNeeded()
        for id in ["application-hotkeys-entry", "add-application-button", "window-command-visible-top-left-sixth",
                   "window-command-visible-bottom-right-sixth"] {
            guard element(id, host) != nil else { throw Failure("Missing control " + id) }
        }
        if let path = ProcessInfo.processInfo.environment["ASKY_APPS_WM_IMAGE"] {
            guard !NSApp.isActive, !window.isVisible, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds),
                  image.pixelsWide == 2184, image.pixelsHigh == 1384 else { throw Failure("Expected 2x hidden host") }
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }
        try await click("application-hotkeys-entry", host)
        guard router.selectedTab == .apps else { throw Failure("Shortcut route") }
        let existing = "/Applications/Existing.app"
        let key = LauncherActionShortcut(code: 18, modifiers: 256, label: "⌘ 1")
        app.preferences.setApplicationHotKey(key, forPath: existing)
        let outside = app.store.root.appending(path: "Toolbox/Example.app")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        SettingsFileSelectionFixture.url = outside
        defer { SettingsFileSelectionFixture.url = nil }
        try await click("add-application-button", host)
        try await closeDialog(host)
        guard app.preferences.addedApplicationPaths.isEmpty else { throw Failure("Picker cancellation persisted") }
        try await click("add-application-button", host)
        try await wait("manual application editor") { !views(SettingsDialogOverlay.self, host).isEmpty }
        guard let overlay = views(SettingsDialogOverlay.self, host).first else { throw Failure("Missing alias editor") }
        try await type("outsideapp", placeholder: L10n.text("不能包含空格，不区分大小写。", table: .commands), in: overlay)
        try await click("settings-dialog-submit", overlay)
        let path = SettingsPreferences.normalizedApplicationPath(outside.path)
        try await wait("added application") { app.preferences.addedApplicationPaths.contains(path) }
        guard app.preferences.applicationHotKey(forPath: existing) == key,
              app.preferences.aliases.contains(where: { $0.target == path && $0.alias == "outsideapp" }) else {
            throw Failure("Lost shortcut or missing alias")
        }
    }
}
