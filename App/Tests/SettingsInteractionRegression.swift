import AppKit
import CloudSync
import Contracts
import DirectActions
import LocalStore
import Router
import SwiftUI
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
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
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
        let script = ScriptCommand(title: "QA Script", script: "exit 0")
        try app.scriptStore.upsert(script)
        app.reloadScriptCommands()
        app.upsertSnippet(Snippet(id: "sample", name: "QA Snippet", content: "abc"))
        app.preferences.aliases = [LauncherAlias(alias: "qaapp", kind: "app", target: "/tmp/QA App.app"),
                                   LauncherAlias(alias: "qasc", kind: "shortcut", target: "QA Shortcut")]
        app.preferences.quicklinks = [Quicklink(name: "QA Quicklink", template: "https://example.com")]
        try await coldWindowSearch(app)
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = window.contentView!
        root.layoutSubtreeIfNeeded()
        try await pause(250)
        let only = ProcessInfo.processInfo.environment["ASKY_INTERACTION_GROUP"]
        if let only, !["pages", "subpages", "search", "onboarding"].contains(only) {
            throw Failure("Unknown interaction group " + only)
        }
        if only == nil || only == "pages" { try await pages(app, root) }
        if only == nil || only == "subpages" { try await subpages(app, root) }
        if only == nil || only == "search" { try await search(app, root) }
        router.selectTab(.general)
        if only == nil || only == "onboarding" { try await onboarding(app) }
        guard Keychain.systemOperationCount == 0 else { throw Failure("Regression accessed live credentials") }
        print("PASS system credential operations = 0")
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

    static func element(_ id: String, _ root: NSView) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id { return node }
            let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
            for child in children { if let result = find(child) { return result } }
            if let view = node as? NSView {
                for child in view.subviews { if let result = find(child) { return result } }
            }
            return nil
        }
        return find(root)
    }

    static func click(_ id: String, _ root: NSView) async throws {
        print("PRESS \(id)")
        var target: NSObject?
        try await wait(id) {
            root.layoutSubtreeIfNeeded()
            target = element(id, root)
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
            input = views(NSTextField.self, root).first { $0.isEditable && $0.placeholderString == placeholder && !$0.isHiddenOrHasHiddenAncestor }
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

    static func pages(_ app: AppModel, _ root: NSView) async throws {
        guard Set(SettingsTab.allCases).count == 35, SettingsMetrics.singleLineRowHeight == 56 else { throw Failure("Page or row contract") }
        var states: [SettingsTab: SettingsPageScrollState] = [:]
        SettingsPageScrollState.didMount = { tab, state in states[tab ?? app.settingsRouter.selectedTab] = state }
        defer { SettingsPageScrollState.didMount = nil }
        try await tab(.about, app, root)
        for page in SettingsTab.allCases {
            states[page] = nil
            try await tab(page, app, root)
            try await pause(100)
            root.layoutSubtreeIfNeeded()
            try await wait("mounted " + page.id) { states[page] != nil }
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
                    let hasTitle = page != .general && page != .shortcuts
                    if travel > 180 && (fade < SettingsPageLayout.topFadeHeight || (hasTitle && title < 0.99)) {
                        throw Failure("Scroll handoff \(page.id) travel=\(travel) fade=\(fade) title=\(title)")
                    }
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
            print("TAB \(page.id) \(page.title) scroll=\(Int(travel)) fade=\(Int(fade)) title=\(title)")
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
            ("cmd-search-script-create", .tab(.scriptCommands, highlightID: "command-script-create")),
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
                    (expected.selectedTab != .shortcuts || anchor == nil || router.shortcutScope == expected.shortcutScope) &&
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
            if item.id == "system-actions-menubar-items" ||
                (item.id.hasPrefix("plugin-field/") && !item.id.contains("/cmd-")) {
                try await closeDialog(root)
            }
            print("SEARCH \(item.id) \(title) -> \(router.selectedTab.id) \(router.activePageTitle) \(anchor ?? "-")")
        }
        guard failures.isEmpty else { throw Failure(failures.joined(separator: ", ")) }
        print("PASS \(items.count) search results, \(mounted.count) mounted highlights")
    }

    static func subpages(_ app: AppModel, _ root: NSView) async throws {
        let router = app.settingsRouter
        let routes: [(SettingsTab, String, SettingsExtensionRoute)] = [
            (.search, "settings-searchIncludedFolders", .searchIncludedFolders),
            (.search, "settings-searchExcludedDirectories", .searchExcludedDirectories),
            (.clipboard, "settings-clipboardExcludedApps", .clipboardExcludedApps),
            (.windows, "window-management-rooms-entry", .windowRooms),
            (.windows, "window-management-commands-entry", .windowTilingCommands),
            (.chrome, "built-in-web-search-entry", .builtInWebSearch)
        ]
        for (page, id, route) in routes {
            try await tab(page, app, root)
            try await click(id, root)
            try await wait(id) { router.extensionPath == [route] }
            if route == .builtInWebSearch {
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
            }
            try await click("settings-subpage-back", root)
            try await wait("pop " + id) { router.extensionPath.isEmpty }
            print("SUBPAGE \(id)")
        }
        try await tab(.systemActions, app, root)
        try await click("system-actions-menubar-customize-button", root)
        try await closeDialog(root)
        try await tab(.permissions, app, root)
        try await click("permissions-refresh", root)
        try await tab(.agent, app, root)
        app.settings.agentCustomInstructions = "Original"
        for soul in [true, false] {
            let id = soul ? "soulMarkdownEditor" : "memoryIndexEditor"
            try await click(soul ? "agent-card-soul" : "agent-card-memory", root)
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
        try await click("settings-notes-folders", root)
        try await click("settings-subpage-back", root)
        try await tab(.mcp, app, root)
        try await click("add-external-mcp", root)
        try await click("settings-subpage-back", root)
        try await click("edit-external-mcp-offline", root)
        try await wait("edit external MCP") { router.dataAndMCPPath == [.editExternalMCP(id: "offline")] }
        try await click("settings-subpage-back", root)
        try await click("settings-asky-mcp", root)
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
        guard preview.backup.availableSections == BackupSection.all else { throw Failure("Export selection") }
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
            guard let confirm = views(NSButton.self, overlay).first(where: { $0.keyEquivalent == "\r" && $0.isEnabled })
                else { throw Failure("Import confirm button") }
            confirm.performClick(nil)
            try await wait("backup restored") {
                views(SettingsDialogOverlay.self, root).isEmpty && app.preferences.appearance == originalAppearance &&
                    app.webSearchBrowserID == (partial ? "test.changed" : originalBrowser)
            }
        }
        print("BACKUP export, preview, partial and full import")
    }

    static func saveModel(_ name: String, _ app: AppModel, _ root: NSView) async throws {
        var confirm: NSButton?
        try await wait("save model " + name) {
            guard let overlay = views(SettingsDialogOverlay.self, root).first else { return false }
            confirm = views(NSButton.self, overlay).first { $0.keyEquivalent == "\r" && $0.isEnabled }
            return confirm != nil
        }
        confirm?.performClick(nil)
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
        controller.onPermissionRequest = { requests.append($0) }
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
