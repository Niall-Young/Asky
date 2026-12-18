import Adapters
import AppKit
import Router
import Search
import SwiftUI
import Contracts
import LocalStore
@testable import ToolService

@main @MainActor
private enum PluginSettingsRegression {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "PluginSettings", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    /// Settings uses SwiftUI controls. Exercise their accessible actions and values
    /// instead of assuming an NSSwitch or NSButton exists in the AppKit view tree.
    struct Control {
        let element: NSObject
        func attribute(_ selector: Selector) -> AnyObject? {
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        var id: String { attribute(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String ?? "" }
        var title: String {
            attribute(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String
                ?? attribute(#selector(NSAccessibilityProtocol.accessibilityTitle)) as? String ?? ""
        }
        var state: NSControl.StateValue {
            guard let value = attribute(#selector(NSAccessibilityProtocol.accessibilityValue)) as? NSNumber else { return .mixed }
            return value.boolValue ? .on : .off
        }
        func performClick() { _ = element.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress)) }
    }

    static func controls(_ window: NSWindow) -> [Control] {
        var seen = Set<ObjectIdentifier>()
        var result = [Control]()
        func walk(_ node: AnyObject) {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            if let element = node as? NSObject {
                let control = Control(element: element)
                let role = control.attribute(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String
                if role == NSAccessibility.Role.button.rawValue || control.id.hasPrefix("plugin-enabled-") {
                    result.append(control)
                }
                if let children = control.attribute(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [AnyObject] {
                    for child in children { walk(child) }
                }
            }
            if let view = node as? NSView { view.subviews.forEach { walk($0) } }
        }
        walk(window.contentView!)
        return result
    }

    static func switches(_ window: NSWindow) -> [Control] {
        controls(window).filter { $0.id.hasPrefix("plugin-enabled-") }
    }
    static func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "PluginSettings", code: 2, userInfo: [NSLocalizedDescriptionKey: "Timed out at line \(line)"])
    }
    static func fixture(_ id: String, name: String, functional: Bool, agentVisible: Bool,
                        repository: String? = nil) throws -> InstalledPlugin {
        let tool: JSONValue = ["name": "run", "description": .string("\(name) actions"), "effect": "read", "confirmation": "never", "agentVisible": .bool(agentVisible), "inputSchema": ["type": "object", "properties": [:]]]
        var manifest: [String: JSONValue] = ["id": .string(id), "name": .string(name), "version": "1.0.0", "apiVersion": 1, "entry": "index.mjs", "tools": .array([tool])]
        if id == "text_tools" {
            manifest["configuration"] = [["key": "endpoint", "label": "Endpoint", "type": "text"]]
        }
        if functional { manifest["commands"] = [["name": "format", "title": "Format Text", "keyword": "fmt", "tool": "run", "mode": "action"]] }
        let record: JSONValue = ["manifest": .object(manifest), "repository": .string(repository ?? "https://github.com/example/" + id), "commit": "fixture", "enabled": .bool(id != "hybrid"), "configuration": [:]]
        return try JSONDecoder().decode(InstalledPlugin.self, from: record.canonicalData())
    }
    static func main() {
        let offscreen = CommandLine.arguments.contains("--offscreen")
        NSApplication.shared.setActivationPolicy(offscreen ? .prohibited : .accessory)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .mouseMoved]) { _ in nil }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        Task { @MainActor in
            do {
                if offscreen && CommandLine.arguments.contains("--command-plugins") {
                    try await checkCommandPlugins(live: CommandLine.arguments.contains("--live"))
                    print("Command plugin lifecycle, shortcut, settings, AI and MCP checks passed")
                    exit(0)
                }
                if offscreen {
                    try await checkCatalogOffscreen()
                    print("Offscreen plugin catalog, search routing and AI capability checks passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--system-plugins-live") {
                    try await checkSystemPlugins()
                    print("Official system plugin GitHub install, activation, restart and uninstall passed")
                    exit(0)
                }
                try await check()
                print("Plugin catalog, enablement, search, empty state and native snapshots passed")
                exit(0)
            } catch {
                fputs("Plugin settings regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        NSApp.run()
    }
    /// Explicit network test, using a disposable store. Never executes a system action or an AI request.
    static func checkSystemPlugins() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-system-plugins-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let launcher = LauncherModel(app: app, searchProviders: [])
        app.upsertSnippet(Snippet(name: "Signature", content: "{date}", keyword: ";sig"))
        func captureCatalog(_ suffix: String) async throws {
            guard CommandLine.arguments.contains("--snapshots") else { return }
            app.settingsRouter.selectTab(.extensions)
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(500))
            func snapshot(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(600))
                window.contentView?.layoutSubtreeIfNeeded()
                let capture = Process()
                capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-l", String(window.windowNumber), "build/system-plugins-\(suffix)-\(name).png"]
                try capture.run()
                capture.waitUntilExit()
                try require(capture.terminationStatus == 0, "failed to capture plugin catalog")
            }
            try await snapshot("hub")
            app.settingsRouter.navigate(to: .extensionModule(.plugins))
            try await snapshot("function")
        }
        try await captureCatalog("new")
        func verify(active: Bool) throws {
            try require(app.isSearchCommandEnabled("snippets") == active, "sn command mismatch")
            try require(!launcher.matchSystemActions(for: "锁屏").isEmpty == active, "system action mismatch")
            try require(!launcher.matchWindowCommandsAndRooms(for: "left", pinyinQuery: nil).isEmpty == active, "window action mismatch")
            let matches = SnippetsLauncherDomain().rootSearchResults(for: ";sig", pinyinQuery: nil, in: launcher)
            try require(!matches.isEmpty == active, "snippet lookup mismatch")
        }
        try verify(active: true)
        for plugin in SystemPlugin.allCases {
            try require(!SettingsExtensionRegistry.builtIn.contains { $0.id == plugin.module }, "duplicate built-in entry")
            try await app.tools.plugins.install(repository: plugin.repository)
            try await until { app.systemPlugins.installed(plugin) }
            try require(!app.systemPlugins.active(plugin), "install must remain disabled")
            print("Installed \(plugin.repository)")
        }
        try verify(active: true)
        for plugin in SystemPlugin.allCases {
            app.pluginBinding(plugin).wrappedValue = true
            try await until { app.systemPlugins.active(plugin) }
        }
        try verify(active: true)
        try require(WindowTilingCatalog.menu.count == 7, "missing window menu")
        try require(launcher.matchSystemActions(for: "sys").count == SystemActionCatalog.all.count, "incomplete system actions")
        try await captureCatalog("active")
        let reopened = try AppModel(root: root)
        try require(SystemPlugin.allCases.allSatisfy { reopened.systemPlugins.active($0) }, "activation lost after restart")
        for plugin in SystemPlugin.allCases {
            await app.tools.plugins.setEnabled(plugin.id, false)
            try await until { !app.systemPlugins.active(plugin) }
        }
        try verify(active: true)
        for plugin in SystemPlugin.allCases {
            try await app.tools.plugins.uninstall(plugin.id)
            try await until { !app.systemPlugins.installed(plugin) }
        }
        try verify(active: true)
        try require(app.snippets.first?.keyword == ";sig", "uninstall deleted user data")
    }

    static func installedColorPicker(at root: URL) throws -> InstalledPlugin {
        let picker = SystemPlugin.colorPicker
        var installed = try fixture(picker.id, name: "Color Picker", functional: false, agentVisible: false,
                                    repository: picker.repository)
        installed.manifest.apiVersion = 3
        installed.manifest.tools = []
        installed.manifest.entry = "rules.json"
        let directory = root.appending(path: "plugins").appending(path: picker.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rules: JSONValue = ["commands": ["colorPicker": ["keyword": "cp", "aliases": []]]]
        try rules.canonicalData().write(to: directory.appending(path: installed.manifest.entry))
        return installed
    }

    private struct BrowserProvider: SearchProvider {
        let source: SearchSource
        func search(_ query: String, limit: Int) async -> [SearchResult] {
            try? await Task.sleep(for: .milliseconds(50))
            return [SearchResult(source: source, target: TargetRef(kind: "fixture", identifier: "1:2"),
                                 title: "Fixture", actions: [.copy("fixture")])]
        }
    }

    static func checkCommandPlugins(live: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let plugins: [SystemPlugin] = [.colorPicker, .chrome]
        let chromePage = SettingsTab.chrome.rawValue
        app.preferences.settingsPageHotKeys[chromePage] = .init(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        func chromePageAvailable() -> Bool {
            app.shortcutCoordinator.activePreferences.settingsPageHotKeys[chromePage] != nil
        }
        try require(!chromePageAvailable(), "Uninstalled plugin page claimed its shortcut")
        app.preferences.commandKeywords["colorPicker"] = "pick"
        app.preferences.searchCommandHotKeys = ["tabs": .init(code: 1, modifiers: 4608, label: "⌃⇧ S")]
        app.settings.enabledSources.insert(.chrome)
        let launcher = LauncherModel(app: app, searchProviders: [
            BrowserProvider(source: .chromeTab), BrowserProvider(source: .bookmark)
        ], chromeBookmarkAccessAllowed: true)
        app.onChromeConfigurationChange = { [weak launcher] in launcher?.chromeConfigurationChanged() }
        let links = CommandLinkDispatcher(app: app, model: launcher, launcher: LauncherController(model: launcher),
                                          performWindowCommand: { _ in })
        let instance = MCPInstance(name: "Fixture", enabled: true, readOnly: false, sources: [.chrome])
        try MCPInstanceStore(app.store).save(instance, credentialHash: "fixture")
        await app.tools.register(ChromeListTabsTool())
        await app.tools.register(ChromeActivateTabTool())
        await app.tools.register(ChromeSearchBookmarksTool(loadBookmarks: { [] }))
        await app.tools.register(ChromeOpenURLTool(urlOpener: { _ in false }))
        func verifyChrome(_ active: Bool) async throws {
            let tags = AgentCapabilityCatalog.availableOptions(enabledSources: app.preferences.activeSources(in: app.settings.enabledSources, plugins: app.systemPlugins),
                webSearchEnabled: false, advisorReadsMessages: false)
            try require(tags.filter { $0.source == .chrome }.count == (active ? 2 : 0), "Chrome tags")
            try require(AICapabilitiesLauncherDomain.entries(in: launcher).contains { $0.source == .chrome } == active,
                        "Launcher AI commands")
            for origin in [CallerOrigin.agent(sessionID: "fixture"), .mcp(instanceID: instance.id)] {
                let tools = await app.tools.definitions(for: origin).filter { $0.source == .chrome }
                try require(tools.count == (active ? 4 : 0), "Chrome tool exposure: \(origin)")
            }
            try require(launcher.canSearchTabs == active && launcher.canSearchBookmarks == active, "Browser scope")
            try require((await links.resolve(.init(.command, "tabs")) != nil) == active, "Tab command link")
            try require(await links.resolve(.init(.command, "link")) != nil, "Ordinary URL command")
        }
        try await verifyChrome(false)
        try require(await links.resolve(.init(.command, "colorPicker")) == nil, "Uninstalled color link")
        var installActions: [String: @MainActor () -> Void] = [:]
        PluginExtensionSettingsView.onInstallButton = { installActions[$0] = $1 }
        defer { PluginExtensionSettingsView.onInstallButton = nil }
        app.settingsRouter.selectTab(.extensions)
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = window.contentView!
        window.setContentSize(NSSize(width: 1160, height: 820))
        for plugin in plugins {
            if live {
                try await until {
                    content.layoutSubtreeIfNeeded()
                    return installActions[plugin.repository] != nil
                }
                try require(!window.isVisible && !window.isKeyWindow, "Install must stay offscreen")
                installActions[plugin.repository]?()
                for _ in 0..<600 where !app.systemPlugins.installed(plugin) {
                    try await Task.sleep(for: .milliseconds(100))
                }
                let record = await app.tools.plugins.installed().first { $0.id == plugin.id }
                try require(record?.releaseTag?.isEmpty == false && record?.repository == plugin.repository,
                            "Expected GitHub Release installation for \(plugin.id)")
                print("Installed \(plugin.id) from \(plugin.repository) \(record?.releaseTag ?? "")")
            } else {
                try await installCommandPlugin(plugin, in: app, enable: false)
            }
            try require(app.systemPlugins.installed(plugin) && !app.systemPlugins.active(plugin), "Install defaults")
        }
        try await verifyChrome(false)
        try require(chromePageAvailable(), "Installed plugin settings page must be reachable")
        for plugin in plugins {
            app.pluginBinding(plugin).wrappedValue = true
            try await until { app.systemPlugins.active(plugin) }
            for id in plugin.commandIDs {
                try require(!app.isStandaloneSearchCommand(id), "Duplicate settings command \(id)")
                app.settingsRouter.navigate(to: app.searchCommandDestination(id))
                try require(app.settingsRouter.selectedTab.plugin == plugin, "Wrong destination for \(id)")
            }
            if plugin == .chrome {
                try require(app.browserSearch.enabled == [.chrome], "Default sources")
                app.browserSearch.enabled = Set(SearchBrowser.allCases)
                for browser in SearchBrowser.allCases {
                    try require(NSImage(named: "Browser-" + browser.rawValue) != nil, "Missing app icon for \(browser.name)")
                }
                let title = L10n.text("浏览器搜索")
                try require(SettingsTab.chrome.title == title && plugin.module.title == title, "Localized browser settings title")
                for query in ["egolite", "Browser Search", title] {
                    try require(SettingsSearchIndex.search(query, app: app).contains { $0.title == title }, "Browser lookup: \(query)")
                }
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                app.preferences.appearance = appearance == .aqua ? "light" : "dark"
                window.appearance = NSAppearance(named: appearance)
                // Both plugins have two commands. Wait for the correct page and for the
                // previous page's recorders to leave the hierarchy during the transition.
                try await until {
                    content.layoutSubtreeIfNeeded()
                    let views = descendants(content)
                    let keywords = views.compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue)
                    return views.filter { $0 is HotKeyRecorderField }.count == plugin.commandIDs.count
                        && plugin.commandIDs.allSatisfy { keywords.contains(app.commandKeyword($0)) }
                }
                try require(!window.isVisible && !window.isKeyWindow, "Settings must stay offscreen")
                let views = descendants(content)
                let fields = views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
                let recorders = views.compactMap { $0 as? HotKeyRecorderField }
                try require(recorders.count == plugin.commandIDs.count, "Unexpected shortcut row")
                for id in plugin.commandIDs {
                    let keyword = app.commandKeyword(id)
                    try require(fields.contains { $0.stringValue == keyword }, "Missing keyword \(keyword)")
                }
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/\(plugin.id)-\(appearance.rawValue).png"))
            }
        }
        try await verifyChrome(true)
        try require(await links.resolve(.init(.command, "colorPicker")) != nil, "Color picker link")
        try require(app.commandKeyword("colorPicker") == "pick", "Existing trigger was reset")
        let reopened = try AppModel(root: root)
        try require(reopened.browserSearch.enabled == Set(SearchBrowser.allCases), "Persistence")
        app.browserSearch.enabled = []
        try require(!launcher.canSearchBookmarks && !launcher.canSearchTabs, "No browser selected")
        app.browserSearch.enabled = [.dia]
        try require(launcher.canSearchBookmarks && launcher.canSearchTabs, "One browser selected")
        try require(plugins.allSatisfy(reopened.systemPlugins.active), "Activation lost on restart")
        // Exercise the visible launcher's refresh policy without ordering any panel onscreen.
        launcher.prepareForPresentation()
        launcher.query = "fixture"
        try await until { launcher.results.contains { $0.source == .chromeTab && $0.target.kind == "fixture" } }
        try require(!launcher.results.contains { $0.source == .bookmark && $0.target.kind == "fixture" }, "Root bookmarks")
        launcher.query = "st fixture"
        try require(launcher.isTabScope, "Tab scope missing")
        app.settings.enabledSources.remove(.chrome)
        try await verifyChrome(false)
        try require(!launcher.hasScope, "Source switch left a scope open")
        app.settings.enabledSources.insert(.chrome)
        app.preferences.disabledSearchCommands.insert("tabs")
        try require(!launcher.canSearchTabs && launcher.canSearchBookmarks, "Command switches are coupled")
        app.preferences.disabledSearchCommands.remove("tabs")
        launcher.query = "bm fixture"
        try require(launcher.isBookmarkScope, "Bookmark scope missing")
        for plugin in plugins {
            await app.tools.plugins.setEnabled(plugin.id, false)
            try await until { !app.systemPlugins.active(plugin) }
            try require(plugin.commandIDs.allSatisfy { !app.isSearchCommandEnabled($0) }, "Inactive command")
            try await app.tools.plugins.uninstall(plugin.id)
            try await until { !app.systemPlugins.installed(plugin) }
        }
        try require(!chromePageAvailable(), "Shortcut remained active after uninstall")
        try await verifyChrome(false)
        try await Task.sleep(for: .milliseconds(150))
        try require(!launcher.hasScope && !launcher.results.contains { [.chromeTab, .bookmark].contains($0.source) },
                    "Stale browser result after disable")
        for plugin in plugins { try await installCommandPlugin(plugin, in: app) }
        try require(app.commandKeyword("colorPicker") == "pick" && app.preferences.searchCommandHotKeys?["tabs"]?.code == 1,
                    "Uninstall erased saved settings")
    }

    static func checkFormSwitch() throws {
        let field = PluginPage.Field("enabled", "toggle", "Enabled")
        var value = field.defaultValue
        typealias Field = PluginPage.Field
        let columns = Field("layout", "columns", "", children: [
            Field("body", "group", "", children: []), Field("properties", "group", "", children: [field])
        ])
        let form = PluginFields(nodes: [columns], focused: .constant(nil), binding: { _ in
            Binding(get: { value }, set: { value = $0 })
        }, submit: {})
        let host = NSHostingView(rootView: form.frame(width: 750, height: 180))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let control = descendants(host).compactMap { $0 as? NSSwitch }.first
        try require(control?.state == .off, "A two-column toggle must start as a native switch in its default state")
        guard let control else { return }
        try require(control.controlSize == .small, "Two-column forms must use the small Settings switch")
        for state in [NSControl.StateValue.on, .off] {
            control.state = state
            try require(control.sendAction(control.action, to: control.target), "Switch action missing")
            try require(value == String(state == .on), "Plugin form toggles must write string booleans")
        }
    }

    static func checkCatalogIcons() throws {
        let padded = NSImage(size: NSSize(width: 80, height: 80), flipped: false) { _ in
            NSColor.systemBlue.setFill()
            NSRect(x: 10, y: 6, width: 40, height: 20).fill()
            return true
        }
        let custom = PluginIconPlate.visibleArtwork(padded)
        try require(custom != nil, "A padded plugin logo must retain its artwork")
        for scheme in [ColorScheme.light, .dark] {
            for scale in [1, 2] {
                func check(_ plate: PluginIconPlate, height: Int = 28) throws {
                    let renderer = ImageRenderer(content: plate.environment(\.colorScheme, scheme)
                        .environment(\.displayScale, CGFloat(scale)))
                    renderer.scale = CGFloat(scale)
                    let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                    let side = 28 * scale
                    try require(bitmap.pixelsWide == side && bitmap.pixelsHigh == side, "Expected a 28 pt icon slot")
                    var visible = CGRect.null
                    for y in 0..<side {
                        for x in 0..<side where bitmap.colorAt(x: x, y: y)!.alphaComponent >= 0.5 {
                            visible = visible.union(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                    }
                    let expectedHeight = height * scale
                    let expected = CGRect(x: 0, y: (side - expectedHeight) / 2, width: side, height: expectedHeight)
                    try require(visible == expected, "Plugin logo bounds \(visible), expected \(expected)")
                }
                for plugin in SystemPlugin.allCases {
                    try check(PluginIconPlate(plugin: plugin, customIcon: nil))
                }
                try check(PluginIconPlate(plugin: nil, customIcon: nil))
                try check(PluginIconPlate(plugin: nil, customIcon: custom), height: 14)
            }
        }
    }

    static func checkBuiltInAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let launcher = LauncherModel(app: app, searchProviders: [])
        let sources: Set<DataSourceID> = [.snippets, .windowManagement, .systemActions]
        let instance = MCPInstance(name: "Built-ins", enabled: true, readOnly: true, sources: Array(sources))
        try MCPInstanceStore(app.store).save(instance, credentialHash: "fixture")
        await app.native.register(into: app.tools, memory: nil)
        func verify(_ expected: Set<DataSourceID>) async throws {
            for origin in [CallerOrigin.agent(sessionID: "fixture"), .mcp(instanceID: instance.id)] {
                let tools = await app.tools.definitions(for: origin)
                try require(Set(tools.map(\.source)).intersection(sources) == expected, "Built-in tool access: \(origin)")
            }
            let tags = AICapabilitiesLauncherDomain.entries(in: launcher)
            try require(Set(tags.map(\.source)).intersection(sources) == expected, "Launcher AI commands")
            for tab in [SettingsTab.snippets, .windows, .systemActions] {
                try require(SettingsPageCommands.availableTabs(in: app).contains(tab), "Missing settings page: \(tab)")
            }
        }
        try await verify(sources)
        app.preferences.snippetsEnabled = false
        app.preferences.windowManagementEnabled = false
        app.preferences.systemActionsEnabled = false
        try await verify([])
        try require(app.isSearchCommandEnabled("windows"), "Window search is independent of tiling")
        app.preferences.windowManagementEnabled = true
        try await verify([.windowManagement])
        app.settings.enabledSources.remove(.windowManagement)
        try await verify([])
        try require(app.isSearchCommandEnabled("windowManagement"), "AI source must not disable local tiling")
    }

    static func checkCatalogOffscreen() async throws {
        try await checkBuiltInAccess()
        try checkCatalogIcons()
        try checkFormSwitch()
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-catalog-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let legacy = try fixture("agent_sample", name: "Agent Sample", functional: false, agentVisible: true)
        var hybrid = try fixture("hybrid", name: "Hybrid", functional: true, agentVisible: true, repository: root.path)
        hybrid.enabled = true
        hybrid.manifest.configuration = [.init(key: "endpoint", label: "Endpoint", type: "text")]
        var picker = try installedColorPicker(at: root)
        picker.enabled = false
        store.setCodableSetting("plugins.installed", [legacy, hybrid, picker])
        let app = try AppModel(root: root)
        let plugins = await app.tools.plugins.installed()
        try require(Set(plugins) == [hybrid, picker], "Only launcher and system plugins belong in the catalog")
        try require(SettingsPageCommands.availableTabs(in: app).contains(.snippets),
                    "Built-in snippets must remain configurable from the sidebar")
        await app.tools.plugins.setReleaseLookup { repository in
            PluginRelease(tag: "v1.2.0", version: "1.2.0", name: "Release", pageURL: URL(string: repository)!,
                          archiveURL: nil, checksumURL: nil)
        }
        let hits = SettingsSearchIndex.search("fmt", app: app, plugins: plugins)
        let destination = SettingsDestination.tab(.extensions, highlightID: "plugin-hybrid")
        try require(hits.filter { $0.destination == destination }.count == 1, "Command must lead to one plugin card")
        app.settingsRouter.navigate(to: destination)
        try require(app.settingsRouter.highlightTargetID == "plugin-hybrid", "Missing highlight")
        let launcher = LauncherModel(app: app, searchProviders: [])
        try require(!AICapabilitiesLauncherDomain.entries(in: launcher).contains { $0.source == .plugins },
                    "Launcher must not offer plugin mentions")
        launcher.pluginScope = await app.tools.plugins.launcherCommands().first
        try require(launcher.pluginScope != nil && launcher.currentAICapabilityTag(includingSelection: true) == nil,
                    "A plugin command must not attach an AI tag")
        var updateTitles: [String: String] = [:]
        PluginExtensionSettingsView.onUpdateButton = { updateTitles[$0] = $1 }
        defer { PluginExtensionSettingsView.onUpdateButton = nil }
        let options = AgentCapabilityCatalog.availableOptions(enabledSources: app.preferences.activeSources(in: [.chrome, .plugins], plugins: app.systemPlugins),
            webSearchEnabled: false, advisorReadsMessages: false)
        try require(options.isEmpty, "Uninstalled Chrome must not offer composer capabilities")
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = window.contentView!
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            for (size, columns) in [(SettingsWindow.minimumSize, 2), (SettingsWindow.initialSize, 2),
                                    (NSSize(width: 1160, height: 720), 3), (NSSize(width: 1400, height: 720), 4)] {
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(450))
                content.layoutSubtreeIfNeeded()
                let views = descendants(content)
                try require(!window.isVisible && !window.isKeyWindow, "Window must remain offscreen")
                let toggles = views.compactMap { $0 as? NSSwitch }
                try require(toggles.count == 2 && toggles.allSatisfy { $0.controlSize == .small }
                            && toggles.filter { $0.state == .on }.count == 1,
                            "Installed cards need small native switches reflecting plugin enablement")
                try require(views.compactMap { $0 as? NSTextField }.contains {
                    ($0.placeholderString ?? $0.placeholderAttributedString?.string) == L10n.text("搜索插件或命令")
                }, "Missing catalog search")
                try require(!views.contains { $0.accessibilityIdentifier() == "plugin-tabs" }, "Unexpected plugin tabs")
                // The first official card and the non-catalog plugin follow the responsive grid.
                let anchors = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
                try require(anchors.count == 2, "Expected two installed plugin cards")
                guard let split = window.contentViewController?.children.first as? NSSplitViewController,
                      let detail = split.splitViewItems.last?.viewController.view else {
                    throw NSError(domain: "PluginSettings", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing detail pane"])
                }
                let frames = anchors.map { $0.convert($0.bounds, to: detail) }
                let leadingInset = SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding
                let hitSize = NSSize(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
                try require(frames.allSatisfy { $0.size == hitSize },
                            "More must retain its full hit area: \(frames)")
                try require(frames.contains { abs($0.midX - 1 - leadingInset) < 1 },
                            "The first card's visible dots must align with the text inset: \(frames)")
                let sameColumn = abs(frames[0].midX - frames[1].midX) < 2
                let sameRow = abs(frames[0].midY - frames[1].midY) < 2
                let lastIndex = SystemPlugin.allCases.count
                try require(sameColumn == (lastIndex % columns == 0) && sameRow == (lastIndex < columns),
                            "Unexpected grid at \(size.width): \(frames)")
                let update = String(format: L10n.text("更新到 v%@", table: .plugins), "1.2.0")
                let manual = L10n.text("更新")
                try require(updateTitles == [picker.id: update, hybrid.id: manual],
                            "Each installed card needs an update button, even without a release: \(updateTitles)")
                try require(anchors.allSatisfy { !$0.itemTitles.contains(update) && !$0.itemTitles.contains(manual) },
                            "The More menu must not duplicate the card's update button")
                try require(anchors.filter { $0.itemTitles.contains(L10n.text("配置")) }.count == 1,
                            "Only the configurable third-party plugin needs a configuration menu item")
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let suffix = size == SettingsWindow.initialSize ? "" : "-\(Int(size.width))"
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/plugin-catalog-\(appearance)\(suffix).png"))
            }
        }
    }

    static func check() async throws {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()),
                                     "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-plugin-settings-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        try require(!AppModel.searchCommands.contains { $0.0 == "quickActions" || $0.2 == "qa" }, "retired command is still registered")
        let ai = try fixture("agent_sample", name: "Agent Sample", functional: false, agentVisible: true)
        let function = try fixture("text_tools", name: "Text Tools", functional: true, agentVisible: false)
        let hybrid = try fixture("hybrid", name: "Hybrid", functional: true, agentVisible: true)
        try require(!PluginSettingsSearch.matches(ai, query: "agent_sample"), "Commandless plugins must stay hidden")
        try require(PluginSettingsSearch.matches(function, query: "FMT") && PluginSettingsSearch.matches(function, query: "Format Text"), "commands and keywords must be searchable")
        store.setCodableSetting("plugins.installed", [ai, function, hybrid])
        let app = try AppModel(root: root)
        app.settingsTab = SettingsPage.plugins.rawValue
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await until { switches(window).count == 2 }
        guard let search = descendants(window.contentView!).compactMap({ $0 as? NSTextField }).first(where: { $0.placeholderString == NSLocalizedString("搜索插件或命令", comment: "") }) else {
            throw NSError(domain: "PluginSettings", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing shared search"])
        }
        try require(!descendants(window.contentView!).contains { $0.accessibilityIdentifier() == "plugin-tabs" },
                    "The plugin catalog must not show category tabs")
        func capture(_ suffix: String, in target: NSWindow? = nil) throws {
            let view = (target ?? window).contentView!
            view.layoutSubtreeIfNeeded()
            let language = Bundle.main.preferredLocalizations.first ?? "unknown"
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-l", String((target ?? window).windowNumber), "build/plugin-catalog-\(language)-\(suffix).png"]
            try capture.run()
            capture.waitUntilExit()
            try require(capture.terminationStatus == 0, "failed to capture native plugin controls")
        }
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            try await until { switches(window).count == 2 }
            try require(switches(window).filter { $0.state == .on }.count == 1 && switches(window).filter { $0.state == .off }.count == 1, "catalog must show enabled text tools and disabled hybrid only")
            try await Task.sleep(for: .milliseconds(250))
            try capture("function-" + appearance)
        }
        let toggle = switches(window).first { $0.state == .off }!
        toggle.performClick()
        for _ in 0..<100 {
            if await app.tools.plugins.installed().first(where: { $0.id == "hybrid" })?.enabled == true { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try require(await app.tools.plugins.installed().first(where: { $0.id == "hybrid" })?.enabled == true, "switch must persist enablement")
        try await until { switches(window).count == 2 && switches(window).allSatisfy { $0.state == .on } }
        window.makeFirstResponder(search)
        guard let editor = search.currentEditor() else { fatalError("missing search editor") }
        editor.selectAll(nil)
        editor.insertText("Hybrid")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).count == 1 }
        try require(switches(window).first?.state == .on, "Search must show the enabled hybrid once")
        try capture("global-search")
        editor.selectAll(nil)
        editor.insertText("no-plugin-matches-84729")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).isEmpty }
        try capture("empty")
        editor.selectAll(nil)
        editor.insertText("fmt")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).count == 2 }
        editor.selectAll(nil)
        editor.insertText("")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).count == 2 }
        let buttons = controls(window)
        try require(buttons.filter { $0.title == NSLocalizedString("安装", comment: "") }.count == SystemPlugin.allCases.count,
                    "Catalog must offer one install button per uninstalled official plugin")
        guard let add = buttons.first(where: { $0.title == L10n.text("添加功能插件", table: .plugins) }) else {
            throw NSError(domain: "PluginSettings", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing add plugin button"])
        }
        add.performClick()
        // SwiftUI renders a styled prompt as an attributed placeholder, not `placeholderString`.
        let repositoryField = { descendants(window.contentView!).compactMap { $0 as? NSTextField }.first {
            ($0.placeholderString ?? $0.placeholderAttributedString?.string)
                == "https://github.com/owner/repo"
        } }
        try await until { repositoryField() != nil }
        guard let overlay = window.contentView?.subviews.compactMap({ $0 as? SettingsDialogOverlay }).first else {
            throw NSError(domain: "PluginSettings", code: 4, userInfo: [NSLocalizedDescriptionKey: "Dialog must be mounted above the entire settings window"])
        }
        window.contentView?.layoutSubtreeIfNeeded()
        if let field = repositoryField() {
            let card = overlay.card.convert(overlay.card.bounds, to: window.contentView)
            let repoFieldFrame = field.convert(field.bounds, to: window.contentView)
            try require(repoFieldFrame.width <= 265 && repoFieldFrame.minX > card.minX + 140,
                        "repository input must sit on the right side of the horizontal form row")
        }
        func checkDialogCenter() throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let bounds = window.contentView!.bounds
            let card = overlay.card.convert(overlay.card.bounds, to: window.contentView)
            try require(abs(card.midX - bounds.midX) < 1 && abs(card.midY - bounds.midY) < 1,
                        "dialog must center in the full window, including the sidebar")
            try require(abs(card.width - 480) < 1, "plugin dialog must match the standard 480pt form width")
            let sidebarPoint = NSPoint(x: 100, y: bounds.midY)
            try require(window.contentView?.hitTest(sidebarPoint) === overlay,
                        "dialog must intercept sidebar clicks")
        }
        func checkDialogChrome(in targetOverlay: SettingsDialogOverlay, in targetWindow: NSWindow,
                               primaryTitle: String, cancelTitle: String) throws {
            targetWindow.contentView?.layoutSubtreeIfNeeded()
            let card = targetOverlay.card.convert(targetOverlay.card.bounds, to: targetWindow.contentView)
            let dialogButtons = descendants(targetOverlay).compactMap { $0 as? NSButton }
            guard let closeButton = dialogButtons.first(where: { $0.accessibilityIdentifier() == "settings-dialog-close" }) else {
                throw NSError(domain: "PluginSettings", code: 5, userInfo: [NSLocalizedDescriptionKey: "Missing circular close button in SettingsDialog"])
            }
            let closeFrame = closeButton.convert(closeButton.bounds, to: targetWindow.contentView)
            try require(abs(closeFrame.width - 28) < 2 && abs(closeFrame.height - 28) < 2,
                        "close button must keep its 28pt circular size")
            guard let primary = dialogButtons.first(where: { $0.title == primaryTitle }),
                  let cancel = dialogButtons.first(where: { $0.title == cancelTitle }) else {
                throw NSError(domain: "PluginSettings", code: 5, userInfo: [NSLocalizedDescriptionKey: "Missing primary/cancel dialog buttons"])
            }
            let primaryFrame = primary.convert(primary.bounds, to: targetWindow.contentView)
            let cancelFrame = cancel.convert(cancel.bounds, to: targetWindow.contentView)
            try require(abs(primaryFrame.midY - cancelFrame.midY) < 1,
                        "dialog action buttons must align horizontally")
            try require(cancelFrame.maxX < primaryFrame.minX,
                        "cancel button must sit to the left of primary action")
            try require(abs((primaryFrame.minX - cancelFrame.maxX) - AppDialogLayout.cardButtonRowSpacing) < 2,
                        "horizontal dialog buttons must keep 10pt spacing")
            try require(abs(primaryFrame.maxX - (card.maxX - 20)) < 2,
                        "primary dialog button must align to the trailing edge")
            try require(cancelFrame.minX > card.midX,
                        "dialog action buttons must sit compactly in the bottom-right corner rather than spanning full width")
            try require(abs(primaryFrame.height - AppDialogLayout.cardButtonHeight) < 2 &&
                        abs(cancelFrame.height - AppDialogLayout.cardButtonHeight) < 2,
                        "dialog action buttons must use the compact 32pt height")
        }
        try checkDialogCenter()
        try checkDialogChrome(in: overlay, in: window,
                              primaryTitle: NSLocalizedString("安装", comment: ""),
                              cancelTitle: NSLocalizedString("取消", comment: ""))
        try await until { repositoryField()?.currentEditor() != nil }
        repositoryField()?.currentEditor()?.insertText("https://github.com/example/plugin")
        try await until { descendants(overlay).compactMap { $0 as? NSButton }.contains {
            $0.title == NSLocalizedString("安装", comment: "") && $0.isEnabled
        } }
        for _ in 0..<overlay.keyControls.count + 1 {
            let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: "\t",
                                      charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
            window.sendEvent(tab)
            let focused = (window.firstResponder as? NSTextView)?.delegate as? NSView
                ?? window.firstResponder as? NSView
            try require(focused?.isDescendant(of: overlay) == true, "Tab must stay inside the dialog")
        }
        window.makeFirstResponder(repositoryField())
        repositoryField()?.currentEditor()?.selectAll(nil)
        repositoryField()?.currentEditor()?.insertText("")
        window.setContentSize(NSSize(width: 1080, height: 760))
        try await Task.sleep(for: .milliseconds(100))
        try checkDialogCenter()
        window.setContentSize(SettingsWindow.minimumSize)
        try await Task.sleep(for: .milliseconds(100))
        try checkDialogCenter()
        window.setContentSize(SettingsWindow.initialSize)
        // Capture the actual composited window in both appearances.
        let language = Bundle.main.preferredLocalizations.first ?? "unknown"
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            try await Task.sleep(for: .milliseconds(400))
            let shot = Process()
            shot.executableURL = URL(filePath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-l", String(window.windowNumber), "build/plugin-catalog-\(language)-add-dialog-\(appearance).png"]
            try shot.run()
            shot.waitUntilExit()
            try require(shot.terminationStatus == 0, "native add-dialog capture must succeed")
        }
        if let cancel = descendants(window.contentView!).compactMap({ $0 as? NSButton }).first(where: { $0.title == NSLocalizedString("取消", comment: "") }) {
            cancel.performClick(nil)
        }
        try await until { repositoryField() == nil }
        try require(window.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == false,
                    "cancel must remove the full-window blocker")
        try require(search.currentEditor() != nil, "cancel must restore the previous search focus")
        controls(window).first { $0.id == "plugin-add" }?.performClick()
        try await until { repositoryField()?.currentEditor() != nil }
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                     charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        window.sendEvent(escape)
        try await until { repositoryField() == nil }
        let configurationWindow = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsWindow.initialSize),
                                           styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        configurationWindow.isReleasedWhenClosed = false
        configurationWindow.contentView = NSHostingView(rootView: ConfigurationPreview(plugin: function, manager: app.tools.plugins))
        configurationWindow.makeKeyAndOrderFront(nil)
        try await until { configurationWindow.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == true }
        let configurationOverlay = configurationWindow.contentView!.subviews.compactMap { $0 as? SettingsDialogOverlay }.first!
        configurationWindow.contentView?.layoutSubtreeIfNeeded()
        let configurationFrame = configurationOverlay.card.convert(configurationOverlay.card.bounds, to: configurationWindow.contentView)
        try require(abs(configurationFrame.midX - configurationWindow.contentView!.bounds.midX) < 1 &&
                    abs(configurationFrame.midY - configurationWindow.contentView!.bounds.midY) < 1,
                    "plugin configuration must share full-window centering")
        try checkDialogChrome(in: configurationOverlay, in: configurationWindow,
                              primaryTitle: NSLocalizedString("保存", comment: ""),
                              cancelTitle: NSLocalizedString("取消", comment: ""))
        try capture("configuration-dialog", in: configurationWindow)
        descendants(configurationOverlay).compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == "settings-dialog-close"
        }?.performClick(nil)
        try await until { configurationWindow.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == false }
        configurationWindow.close()
        window.makeKeyAndOrderFront(nil)
        // The catalog edits aliases inline. Launcher actions still present the focused editor.
        app.editApplicationAlias(path: "/System/Applications/Notes.app")
        try await until { window.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == true }
        let aliasOverlay = window.contentView!.subviews.compactMap { $0 as? SettingsDialogOverlay }.first!
        window.contentView?.layoutSubtreeIfNeeded()
        let aliasFrame = aliasOverlay.card.convert(aliasOverlay.card.bounds, to: window.contentView)
        try require(abs(aliasFrame.midX - window.contentView!.bounds.midX) < 1 &&
                    abs(aliasFrame.midY - window.contentView!.bounds.midY) < 1,
                    "alias editor must share full-window centering")
        try checkDialogChrome(in: aliasOverlay, in: window,
                              primaryTitle: NSLocalizedString("保存", comment: ""),
                              cancelTitle: NSLocalizedString("取消", comment: ""))
        try capture("alias-dialog")
        descendants(aliasOverlay).compactMap { $0 as? NSButton }.first {
            $0.title == NSLocalizedString("取消", comment: "")
        }?.performClick(nil)
        try await until { window.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == false }
        window.close()
        let picker = SystemPlugin.colorPicker
        let installed = try installedColorPicker(at: root)
        store.setCodableSetting("plugins.installed", [ai, installed])
        let merged = try AppModel(root: root)
        merged.settingsTab = SettingsPage.plugins.rawValue
        let mergedWindow = SettingsWindow.make(app: merged)
        mergedWindow.isReleasedWhenClosed = false
        mergedWindow.makeKeyAndOrderFront(nil)
        try await until { switches(mergedWindow).map(\.id) == ["plugin-enabled-" + picker.id] }
        let configure = NSLocalizedString("配置", comment: "")
        for appearance in ["light", "dark"] {
            merged.preferences.appearance = appearance
            try await Task.sleep(for: .milliseconds(350))
            try capture("function-mixed-" + appearance, in: mergedWindow)
        }
        let actions = controls(mergedWindow)
        try require(actions.filter { $0.title == NSLocalizedString("安装", comment: "") }.count == 1,
                    "only the remaining system plugin should offer installation")
        try require(!actions.contains { $0.title == configure }, "Plugin cards must not duplicate sidebar settings")
        merged.settingsRouter.selectTab(.snippets)
        try await until { merged.settingsRouter.selectedTab == .snippets && merged.settingsRouter.extensionPath.isEmpty }
        mergedWindow.close()
        store.setCodableSetting("plugins.installed", [ai])
        let onlyAI = try AppModel(root: root)
        onlyAI.settingsTab = SettingsPage.plugins.rawValue
        let emptyWindow = SettingsWindow.make(app: onlyAI)
        emptyWindow.isReleasedWhenClosed = false
        emptyWindow.makeKeyAndOrderFront(nil)
        defer { emptyWindow.close() }
        try await until { controls(emptyWindow).contains { $0.id == "plugin-add" } }
        try require(switches(emptyWindow).isEmpty, "Commandless records must not have a switch")
        try require(controls(emptyWindow).filter {
            $0.title == NSLocalizedString("安装", comment: "")
        }.count == SystemPlugin.allCases.count, "catalog must offer all official system plugins")
        try capture("function-catalog", in: emptyWindow)
        try require(controls(emptyWindow).filter { $0.title == L10n.text("添加功能插件", table: .plugins) }.count == 1,
                    "empty catalog must retain the single add function plugin button")

        // Verify Liquid Glass menus on Plugins and Shortcuts.
        store.setCodableSetting("plugins.installed", [function])
        let menuApp = try AppModel(root: root)
        menuApp.settingsTab = SettingsPage.plugins.rawValue
        let menuWindow = SettingsWindow.make(app: menuApp)
        menuWindow.isReleasedWhenClosed = false
        menuWindow.makeKeyAndOrderFront(nil)
        defer { menuWindow.close() }
        try await until { switches(menuWindow).count == 1 }
        guard let pluginMoreAnchor = descendants(menuWindow.contentView!).compactMap({ $0 as? SettingsMoreMenuAnchorView }).first else {
            throw NSError(domain: "PluginSettings", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing plugin SettingsMoreMenu anchor"])
        }
        for appearance in ["light", "dark"] {
            menuApp.preferences.appearance = appearance
            try await Task.sleep(for: .milliseconds(350))
            pluginMoreAnchor.openMenu()
            try await Task.sleep(for: .milliseconds(350))
            guard let overlay = SettingsMoreMenuPresenter.shared.activeOverlay else {
                throw NSError(domain: "PluginSettings", code: 5, userInfo: [NSLocalizedDescriptionKey: "Opening plugin SettingsMoreMenu must mount overlay"])
            }
            try require(overlay.superview === menuWindow.contentView, "Plugin more menu overlay must mount on window.contentView")
            try require(overlay.model.isExpanded, "Plugin more menu overlay must expand")
            try require(pluginMoreAnchor.isMenuOpen, "Plugin more menu anchor must report open state")
            let shot = Process()
            shot.executableURL = URL(filePath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-l", String(menuWindow.windowNumber), "build/settings-more-menu-plugin-\(appearance).png"]
            try shot.run()
            shot.waitUntilExit()
            try require(shot.terminationStatus == 0, "native plugin more menu capture must succeed")
            pluginMoreAnchor.closeMenu()
            try await Task.sleep(for: .milliseconds(320))
            try require(SettingsMoreMenuPresenter.shared.activeOverlay == nil, "Closing plugin more menu must remove overlay")
        }

        menuApp.settingsTab = SettingsTab.shortcuts.rawValue
        let resetTitles = [L10n.text("恢复默认指令"), L10n.text("恢复默认快捷键")]
        try await until {
            descendants(menuWindow.contentView!)
                .compactMap { $0 as? SettingsMoreMenuAnchorView }
                .contains { $0.itemTitles == resetTitles }
        }
        guard let shortcutMoreAnchor = descendants(menuWindow.contentView!)
            .compactMap({ $0 as? SettingsMoreMenuAnchorView })
            .first(where: { $0.itemTitles == resetTitles }) else {
            throw NSError(domain: "PluginSettings", code: 6, userInfo: [NSLocalizedDescriptionKey: "Missing shortcut SettingsMoreMenu anchor"])
        }
        for appearance in ["light", "dark"] {
            menuApp.preferences.appearance = appearance
            try await Task.sleep(for: .milliseconds(350))
            shortcutMoreAnchor.openMenu()
            try await Task.sleep(for: .milliseconds(350))
            guard let overlay = SettingsMoreMenuPresenter.shared.activeOverlay else {
                throw NSError(domain: "PluginSettings", code: 7, userInfo: [NSLocalizedDescriptionKey: "Opening shortcut SettingsMoreMenu must mount overlay"])
            }
            try require(overlay.superview === menuWindow.contentView, "Shortcut more menu overlay must mount on window.contentView")
            try require(overlay.model.isExpanded, "Shortcut more menu overlay must expand")
            try require(shortcutMoreAnchor.isMenuOpen, "Shortcut more menu anchor must report open state")
            let shot = Process()
            shot.executableURL = URL(filePath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-l", String(menuWindow.windowNumber), "build/settings-more-menu-shortcut-\(appearance).png"]
            try shot.run()
            shot.waitUntilExit()
            try require(shot.terminationStatus == 0, "native shortcut more menu capture must succeed")
            shortcutMoreAnchor.closeMenu()
            try await Task.sleep(for: .milliseconds(320))
            try require(SettingsMoreMenuPresenter.shared.activeOverlay == nil, "Closing shortcut more menu must remove overlay")
        }

    }
}

private struct ConfigurationPreview: View {
    let plugin: InstalledPlugin
    let manager: PluginManager
    @State private var presented = true
    var body: some View {
        Color.clear.settingsDialog(isPresented: presented) {
            PluginConfigurationEditor(plugin: plugin, manager: manager, saved: {}, close: { presented = false })
        }
    }
}
