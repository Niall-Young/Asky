import Adapters
import AppKit
import DirectActions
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
        DSDialogActionView.isProbing = true
        let offscreen = CommandLine.arguments.contains("--offscreen")
        NSApplication.shared.setActivationPolicy(offscreen ? .prohibited : .accessory)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .mouseMoved]) { _ in nil }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        Task { @MainActor in
            do {
                if offscreen && CommandLine.arguments.contains("--plugin-install-dialog") {
                    try require(Keychain().isIsolated && !NSApp.isActive, "Isolated plugin dialog host")
                    for scheme in [ColorScheme.light, .dark] {
                        try await checkInstallDialog(scheme)
                    }
                    try require(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible)
                                && Keychain.systemOperationCount == 0, "Offscreen plugin dialog isolation")
                    print("PASS plugin install dialog, isActive=false, Keychain.systemOperationCount=0")
                    exit(0)
                }
                if offscreen && CommandLine.arguments.contains("--web-search") {
                    try await checkWebSearch()
                    try await captureBrowserSettings()
                    exit(0)
                }
                if offscreen && CommandLine.arguments.contains("--search-features") {
                    try await checkWebSearch()
                    try await checkSearchFeatures()
                    try require(!NSApp.isActive && Keychain.systemOperationCount == 0, "Offscreen search feature isolation")
                    print("Built-in search features, shortcut, settings, AI and MCP checks passed")
                    exit(0)
                }
                if offscreen {
                    try await checkCatalogOffscreen()
                    print("Offscreen plugin catalog, search routing and AI capability checks passed")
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
    private struct BrowserProvider: SearchProvider {
        let source: SearchSource
        func search(_ query: String, limit: Int) async -> [SearchResult] {
            try? await Task.sleep(for: .milliseconds(50))
            return [SearchResult(source: source, target: TargetRef(kind: "fixture", identifier: "1:2"),
                                 title: "Fixture", actions: [.copy("fixture")])]
        }
    }

    static func checkBrowserSwitches(_ app: AppModel, root: URL) async throws {
        app.settings.enabledSources.insert(.chrome)
        app.browserSearch.enabled = [.dia]
        try require(app.browserSearch.tabSources.isEmpty && app.browserSearch.bookmarkSources.isEmpty &&
                    app.browserSearch.historySources.isEmpty, "Selecting a browser cannot grant any search permission")
        var request = BrowserSearchAuthorization(app: app, browser: .dia, scheme: .light)
        request.chooseFolder = { _, _ in nil }
        app.browserSearch.bookmarkEnabled = [.dia]
        app.browserSearch.historyEnabled = [.dia]
        await request.enable(.bookmarks)
        await request.enable(.history)
        try require(app.browserSearch.bookmarkSources.isEmpty && app.browserSearch.historySources.isEmpty,
                    "Cancelled folder picker enabled a source")
        request.running = { _ in true }
        request.confirmPrivateTabs = { _ in false }
        request.automation = { _, _ in preconditionFailure("Private tab consent must come first") }
        await request.enable(.tabs)
        request.confirmPrivateTabs = { _ in true }
        request.automation = { _, prompt in prompt ? .denied : .notDetermined }
        await request.enable(.tabs)
        try require(app.browserSearch.tabSources.isEmpty, "Denied automation enabled tabs")
        request.automation = { _, prompt in
            precondition(app.browserSearch.tabSources.isEmpty)
            return prompt ? .authorized : .notDetermined
        }
        await request.enable(.tabs)
        try require(app.browserSearch.tabSources == [.dia], "Successful automation did not enable tabs")

        let folder = root.appending(path: "Default", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sample = #"{"roots":{"bookmark_bar":{"children":[{"type":"url","name":"Example","url":"https://example.org"}]}}}"#
        try Data(sample.utf8).write(to: folder.appending(path: "Bookmarks"))
        let grant = try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                            includingResourceValuesForKeys: nil, relativeTo: nil)
        request.chooseFolder = { _, history in
            precondition(!history && app.browserSearch.bookmarkSources.isEmpty)
            return grant
        }
        await request.enable(.bookmarks)
        try require(app.hasBrowserBookmarks && app.browserSearch.historySources.isEmpty, "Bookmark grant leaked into history")
        app.browserSearch.bookmarkEnabled.remove(.dia)
        try require(!app.hasBrowserBookmarks && app.browserSearch.tabSources == [.dia], "Bookmark switch did not isolate access")
        request.chooseFolder = { _, _ in preconditionFailure("Valid bookmark grant must be reused") }
        await request.enable(.bookmarks)
        try require(app.hasBrowserBookmarks, "Saved bookmark grant was lost")
        app.browserSearch.historyFolders[.dia] = nil
        request.chooseFolder = { _, _ in
            app.browserSearch.enabled.remove(.dia)
            app.browserSearch.enabled.insert(.dia)
            return grant
        }
        await request.enable(.history)
        try require(app.browserSearch.historyEnabled.isEmpty && app.browserSearch.historyFolders.isEmpty,
                    "Stale authorization updated a reselected browser")
    }

    static func checkWebSearch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let router = app.settingsRouter
        app.preferences.browserSearchEnabled = false
        app.preferences.disabledBuiltInCommands = []
        try require(BuiltInSearchFeature.browserSearch.settingsCommandIDs == ["bookmark", "tabs", "browserHistory", "link"],
                    "Browser settings must expose link alongside browser commands")
        try require(app.isSearchCommandEnabled("link"), "Opening a URL must work with browser search off")
        app.preferences.commandKeywords["link"] = "openurl"
        app.preferences.disabledSearchCommands.insert("link")
        guard let result = SettingsSearchIndex.search("openurl", app: app).first(where: { $0.id == "cmd-search-link" })
        else { throw CocoaError(.coderValueNotFound) }
        router.navigate(to: result.destination)
        try require(router.selectedTab == .chrome && router.highlightTargetID == "command-link" &&
                    !app.isSearchCommandEnabled("link"), "Disabled link must keep its alias and search target")
        app.preferences.disabledSearchCommands.remove("link")
        app.preferences.commandKeywords["gh"] = "gitfind"
        app.preferences.settingsPageAliases = ["builtIn": "oldweb", "chrome": "newweb"]
        app.preferences.settingsPageHotKeys["builtIn"] = .init(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        try require(app.shortcutCoordinator.activePreferences.settingsPageHotKeys["builtIn"] != nil, "Legacy page hotkey")
        let targets: [(String, String?)] = [
            ("YouTube", "command-yt"), ("YouTube 搜索", "command-yt"), ("GitHub 搜索", "command-gh"),
            ("gitfind", "command-gh"), ("内置指令", nil), (L10n.text("内置网页搜索", table: .plugins), nil),
            ("默认浏览器", "browser-open"), (L10n.text("系统默认浏览器", table: .plugins), "browser-open")
        ]
        for (query, target) in targets {
            guard let item = SettingsSearchIndex.search(query, app: app).first else {
                throw CocoaError(.coderValueNotFound)
            }
            router.navigate(to: item.destination)
            let expectedPath: [SettingsExtensionRoute] = target == "browser-open" ? [] : [.builtInWebSearch]
            try require(router.selectedTab == .chrome && router.extensionPath == expectedPath &&
                        router.highlightTargetID == target, "Search target for \(query)")
        }

        try require(CommandsAndAliasesSettingsView.filteredWebCommands(app: app, query: "gitfind").map(\.keyword) == ["gh"],
                    "Web search must match custom aliases")
        try require(app.keywords.commands.count == KeywordCommand.builtIn.count, "All commands enabled")
        var opens: [(URL, URL?)] = []
        let browser = URL(filePath: "/Applications/Fixture.app")
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: true,
            urlOpener: { opens.append(($0, nil)); return true },
            resolveWebBrowser: { $0 == "missing" ? nil : browser },
            quicklinkTargetOpener: { url, application in
                if app.webSearchBrowserID == "removed-during-open" { throw CocoaError(.fileNoSuchFile) }
                opens.append((url, application))
            }, clipboardTextProvider: { "" })
        let domain = SettingsPagesLauncherDomain()
        for alias in ["oldweb", "newweb"] {
            let results = domain.rootSearchResults(for: alias, pinyinQuery: nil, in: model)
            try require(results.count == 1 && results[0].title == SettingsTab.chrome.title, "Page alias \(alias)")
            model.execute(results[0], action: .open)
            try require(router.selectedTab == .chrome && router.extensionPath == (alias == "oldweb" ? [.builtInWebSearch] : []),
                        "Page redirect")
        }
        let links = CommandLinkDispatcher(app: app, model: model, launcher: LauncherController(model: model),
                                          performWindowCommand: { _ in .pending })
        for id in ["", "fixture", "missing", "removed-during-open"] {
            app.webSearchBrowserID = id
            for command in KeywordCommand.builtIn {
                let query = "swift + 中文"
                let count = opens.count
                try require(await links.resolve(.init(.command, command.keyword)) != nil, "Website link \(command.keyword)")
                model.query = app.commandKeyword(command.keyword) + " " + query
                model.submit(.executeSelection)
                try await until { opens.count == count + 1 }
                try require(opens.last?.0 == command.url(for: query) && opens.last?.1 == (id == "fixture" ? browser : nil),
                            "Return must route \(command.keyword) using \(id)")
            }
        }
        app.webSearchBrowserID = "fixture"
        let reopened = try AppModel(root: root)
        try require(reopened.webSearchBrowserID == "fixture" && reopened.commandKeyword("gh") == "gitfind", "Persistence")
        let explicit = "/Applications/Explicit.app"
        for path in [nil, explicit] {
            let count = opens.count
            model.openQuicklink(Quicklink(name: "Web", template: "https://example.org/?q={query}", applicationPath: path),
                                query: "test")
            try await until { opens.count == count + 1 }
            try require(opens.last?.1?.path == (path ?? browser.path), "Quicklink override")
        }
        model.openQuicklink(Quicklink(name: "File", template: "~/Documents"), query: "")
        try require(opens.last?.0.isFileURL == true && opens.last?.1 == nil, "File must bypass browser")
        app.preferences.browserSearchEnabled = true
        app.settings.enabledSources.insert(.chrome)
        app.browserSearch.bookmarkEnabled = [.chrome]
        model.chromeConfigurationChanged()
        try require(model.canSearchBookmarks, "Expected authorized bookmark fixture")
        let bookmarkURL = URL(string: "https://example.org/fixture")!
        let bookmark = SearchResult(source: .bookmark, target: .init(kind: "bookmark.chrome", identifier: bookmarkURL.absoluteString),
                                    title: "Fixture", actions: [.openURL(bookmarkURL)])
        model.results = [bookmark]
        let count = opens.count
        model.execute(bookmark, action: bookmark.primaryAction)
        try await until { opens.count == count + 1 }
        try require(opens.last?.0 == bookmarkURL && opens.last?.1 == browser, "Bookmark should use selected browser")
        app.preferences.disabledBuiltInCommands.insert("gh")
        try require(await links.resolve(.init(.command, "gh")) == nil, "Disabled web link")
        try require(app.keywords.commands.count == KeywordCommand.builtIn.count - 1, "Disabled row removed from count")
        print("Web commands, legacy settings routes, browser selection, fallback and Quicklinks passed")
    }

    // Settings prewarms hidden window-management and permissions controls behind the active page.
    static func pageViews(_ root: NSView) -> [NSView] {
        guard !root.isHidden, root.alphaValue > 0 else { return [] }
        return [root] + root.subviews.flatMap(pageViews)
    }

    static func captureBrowserSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let browsers = await WebSearchBrowser.installed()
        print("Installed browsers:", browsers.map(\.name))
        let selected = browsers.first { $0.bundleID == SearchBrowser.safari.bundleID } ?? browsers.first
        let expected = [L10n.text("系统默认浏览器", table: .plugins)] + browsers.map(\.name)
        for theme in ["light", "dark"] {
            app.preferences.appearance = theme
            app.settingsRouter.selectTab(.general)
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.setContentSize(NSSize(width: SettingsMetrics.windowWidth, height: 950))
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            app.settingsRouter.selectTab(.chrome)
            func picker() -> SettingsChoiceAnchorView? {
                descendants(view).compactMap { $0 as? SettingsChoiceAnchorView }.first { $0.itemTitles == expected }
            }
            func capture(_ state: String) async throws {
                try await Task.sleep(for: .milliseconds(350))
                view.layoutSubtreeIfNeeded()
                try require(!window.isVisible && !NSApp.isActive, "Browser settings must stay offscreen")
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                    pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                bitmap.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/browser-\(state)-\(theme)@2x.png"))
            }
            for id in ["", selected?.bundleID, "missing"].compactMap({ $0 }) {
                let index = browsers.firstIndex { $0.bundleID == id }.map { $0 + 1 } ?? 0
                try await until {
                    view.layoutSubtreeIfNeeded()
                    return picker() != nil
                }
                if id == "missing" { app.webSearchBrowserID = id }
                else { picker()?.selectItem(at: index) }
                try require(app.webSearchBrowserID == id && WebSearchBrowser.selection(in: app.store) == id, "Picker persistence")
                try await until {
                    view.layoutSubtreeIfNeeded()
                    return picker()?.selectedIndex == index &&
                        pageViews(view).filter { $0 is HotKeyRecorderField }.count ==
                        BuiltInSearchFeature.browserSearch.settingsCommandIDs.count
                }
                if id != "missing" { try await capture(id.isEmpty ? "default" : "selected") }
            }
            // Offscreen SwiftUI buttons are absent from the window’s accessibility tree.
            let page = SearchFeatureSettingsView(app: app, feature: .browserSearch)
            try require(page.webSearchEntry.value == L10n.format("已启用 %d 项", app.keywords.commands.count), "Entry count")
            var expandSearch: (() -> Void)?
            SettingsPageSearch.onSearchButton = { id, _, expand in
                if id == "command-search" { expandSearch = expand }
            }
            defer { SettingsPageSearch.onSearchButton = nil }
            page.webSearchEntry.action()
            try await until {
                view.layoutSubtreeIfNeeded()
                let aliases = descendants(view).compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue)
                return app.settingsRouter.extensionPath == [.builtInWebSearch] &&
                    KeywordCommand.builtIn.allSatisfy { aliases.contains(app.commandKeyword($0.keyword)) }
            }
            try require(app.settingsRouter.activePageTitle == L10n.text("内置网页搜索", table: .plugins), "Subpage title")
            try await capture("commands")
            try require(expandSearch != nil, "Missing web command search button")
            expandSearch?()
            func searchEditor() -> NSText? {
                descendants(view).compactMap { $0 as? NSTextField }
                    .first { $0.placeholderString == L10n.text("搜索指令或名称") }?.currentEditor()
            }
            // SwiftUI retains filtered-out editors. Check which alias actually occupies the first row.
            func firstRowShows(_ command: String) -> Bool {
                view.layoutSubtreeIfNeeded()
                return descendants(view).compactMap { $0 as? NSTextField }.contains { field in
                    guard field.isEditable, !field.isHiddenOrHasHiddenAncestor, !field.visibleRect.isEmpty,
                          field.stringValue == app.commandKeyword(command) else { return false }
                    let rect = field.convert(field.bounds, to: view)
                    let y = view.isFlipped ? rect.midY : view.bounds.height - rect.midY
                    return y > SettingsPageLayout.headerHeight &&
                        y < SettingsPageLayout.headerHeight + 2 * SettingsMetrics.singleLineRowHeight
                }
            }
            try await until { searchEditor() != nil && firstRowShows("go") }
            searchEditor()?.insertText("GitHub")
            try await until { firstRowShows("gh") }
            searchEditor()?.selectAll(nil)
            searchEditor()?.deleteBackward(nil)
            try await until { firstRowShows("go") }
            app.settingsRouter.extensionPath.removeLast()
            try await until { app.settingsRouter.extensionPath.isEmpty && app.settingsRouter.selectedTab == .chrome }
        }
        print("Browser settings and 2x previews passed")
    }

    static func checkSearchFeatures() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        try await checkBrowserSwitches(app, root: root)
        app.browserSearch = BrowserSearchSettings()
        app.browserSearch.bookmarkEnabled = Set(SearchBrowser.allCases)
        app.browserSearch.tabsEnabled = [.chrome, .ego]
        let features = BuiltInSearchFeature.allCases
        try require(await app.tools.plugins.installed().isEmpty, "Fresh installations have no plugins")
        try require(features.allSatisfy { app.preferences[keyPath: $0.enabledKey] }, "Fresh install defaults")
        let chromePage = SettingsTab.chrome.rawValue
        app.preferences.settingsPageHotKeys[chromePage] = .init(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        func chromePageAvailable() -> Bool {
            app.shortcutCoordinator.activePreferences.settingsPageHotKeys[chromePage] != nil
        }
        try require(chromePageAvailable(), "Built-in page shortcut unavailable")
        app.preferences.commandKeywords["colorPicker"] = "pick"
        app.preferences.searchCommandHotKeys = ["tabs": .init(code: 1, modifiers: 4608, label: "⌃⇧ S")]
        app.settings.enabledSources.insert(.chrome)
        let launcher = LauncherModel(app: app, searchProviders: [
            BrowserProvider(source: .chromeTab), BrowserProvider(source: .bookmark)
        ], chromeBookmarkAccessAllowed: true)
        app.onChromeConfigurationChange = { [weak launcher] in launcher?.chromeConfigurationChanged() }
        let links = CommandLinkDispatcher(app: app, model: launcher, launcher: LauncherController(model: launcher),
                                          performWindowCommand: { _ in .pending })
        let instance = MCPInstance(name: "Fixture", enabled: true, readOnly: false, sources: [.chrome])
        try MCPInstanceStore(app.store).save(instance, credentialHash: "fixture")
        await app.tools.register(ChromeListTabsTool())
        await app.tools.register(ChromeActivateTabTool())
        await app.tools.register(ChromeSearchBookmarksTool(loadBookmarks: { [] }))
        await app.tools.register(ChromeOpenURLTool(urlOpener: { _ in false }))
        func verifyChrome(_ active: Bool) async throws {
            let tags = AgentCapabilityCatalog.availableOptions(enabledSources: app.preferences.activeSources(in: app.settings.enabledSources),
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
        try await verifyChrome(true)
        app.preferences.browserSearchEnabled = false
        app.preferences.colorPickerEnabled = false
        try await verifyChrome(false)
        try require(await links.resolve(.init(.command, "colorPicker")) == nil, "Disabled color link")
        app.settingsRouter.selectTab(.extensions)
        // Count controls on the selected page only. The full window also prewarms hidden pages.
        let width = SettingsMetrics.detailMinimumWidth
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: SettingsWindow.initialSize.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let probe = DSActionProbe()
        let content = NSHostingView(rootView: SettingsView(app: app).environment(\.dsActionProbe, probe))
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        content.layoutSubtreeIfNeeded()
        try require(!pageViews(content).contains { $0 is SettingsMoreMenuAnchorView },
                    "Fresh plugin page must have no plugin rows")
        let switches = probe.actions.keys.filter { $0.hasPrefix("switch:") }
        try require(switches == ["switch:" + L10n.text("启用插件", table: .plugins)],
                    "Fresh plugin page must only show the master plugin switch")
        try require(chromePageAvailable(), "Disabled feature must remain configurable")
        for feature in features {
            app.preferences[keyPath: feature.enabledKey] = true
            for id in feature.commandIDs {
                try require(!app.isStandaloneSearchCommand(id), "Duplicate settings command \(id)")
                app.settingsRouter.navigate(to: app.searchCommandDestination(id))
                try require(app.settingsRouter.selectedTab == feature.module.sidebarTab, "Wrong destination for \(id)")
            }
            let rowIDs = feature.settingsCommandIDs
            if feature == .browserSearch {
                window.setContentSize(NSSize(width: width, height: 950))
                app.settingsRouter.selectTab(.chrome)
                try require(app.browserSearch.enabled == [.chrome], "Default sources")
                app.browserSearch.enabled = Set(SearchBrowser.allCases)
                for browser in SearchBrowser.allCases {
                    try require(NSImage(named: "Browser-" + browser.rawValue) != nil, "Missing app icon for \(browser.name)")
                }
                let title = L10n.text("浏览器搜索")
                try require(SettingsTab.chrome.title == title && feature.module.title == title, "Localized browser settings title")
                try require(app.browserSearch.historySources.isEmpty, "Browser selection must not opt in to history")
                for query in ["egolite", "Browser Search", "history", "历史记录", title] {
                    try require(SettingsSearchIndex.search(query, app: app).contains { $0.title == title }, "Browser lookup: \(query)")
                }
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                app.preferences.appearance = appearance == .aqua ? "light" : "dark"
                window.appearance = NSAppearance(named: appearance)
                // Wait for the correct page and for the
                // previous page's recorders to leave the hierarchy during the transition.
                try await until {
                    content.layoutSubtreeIfNeeded()
                    let views = pageViews(content)
                    let keywords = views.compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue)
                    return views.filter { $0 is HotKeyRecorderField }.count == rowIDs.count
                        && rowIDs.allSatisfy { keywords.contains(app.commandKeyword($0)) }
                }
                try require(!window.isVisible && !window.isKeyWindow, "Settings must stay offscreen")
                let views = pageViews(content)
                let fields = views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
                let recorders = views.compactMap { $0 as? HotKeyRecorderField }
                try require(recorders.count == rowIDs.count, "Unexpected shortcut row")
                for id in rowIDs {
                    let keyword = app.commandKeyword(id)
                    try require(fields.contains { $0.stringValue == keyword }, "Missing keyword \(keyword)")
                }
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/\(feature.module.rawValue)-\(appearance.rawValue).png"))
            }
        }
        try await verifyChrome(true)
        try require(await links.resolve(.init(.command, "colorPicker")) != nil, "Color picker link")
        try require(app.commandKeyword("colorPicker") == "pick", "Existing trigger was reset")
        let reopened = try AppModel(root: root)
        try require(reopened.browserSearch.enabled == Set(SearchBrowser.allCases), "Persistence")
        for browser in [SearchBrowser.safari, .dia] {
            app.browserSearch.enabled = [browser]
            try require(launcher.canSearchBookmarks && !launcher.canSearchTabs, "\(browser) needs separate tab consent")
            let tabResult = SearchResult(source: .chromeTab, target: TargetRef(kind: "chromeTab", identifier: "\(browser.rawValue):4:2"),
                                      title: "Private", subtitle: "https://private.example", actions: [.switchTo])
            try require(!launcher.isPermitted(tabResult), "\(browser) results visible before consent")
            app.browserSearch.tabsEnabled.insert(browser)
            try require(launcher.isPermitted(tabResult), "Opted-in \(browser) search unavailable")
            launcher.results = [tabResult]
            launcher.selection = 0
            launcher.publishedRevision = launcher.inputRevision
            try require(launcher.selectedActionResult == tabResult, "\(browser) fixture selection")
            try require(launcher.currentAICapabilityTag(includingSelection: true) == nil, "\(browser) leaked into AI")
            app.browserSearch.tabsEnabled.remove(browser)
            try require(launcher.results.isEmpty && !launcher.isPermitted(tabResult), "Revoked \(browser) selection retained")
        }
        app.browserSearch.enabled = [.safari, .ego]
        let stale = SearchResult(source: .bookmark, target: TargetRef(kind: "bookmark.safari", identifier: "https://example.org"),
                                 title: "Sample", actions: [.copy("Sample")])
        launcher.results = [stale]
        app.browserSearch.bookmarkEnabled.remove(.safari)
        try require(launcher.canSearchBookmarks && !launcher.isPermitted(stale) && launcher.results.isEmpty,
                    "Disabling one browser must remove its stale results without disabling the others")
        app.browserSearch.bookmarkEnabled.remove(.ego)
        try require(!launcher.canSearchBookmarks && launcher.canSearchTabs, "Bookmark switch affected tabs")
        app.browserSearch.bookmarkEnabled.insert(.ego)
        app.browserSearch.enabled = []
        try require(!launcher.canSearchBookmarks && !launcher.canSearchTabs, "No browser selected")
        app.browserSearch.enabled = [.ego]
        try require(launcher.canSearchBookmarks && launcher.canSearchTabs, "One browser selected")
        try require(features.allSatisfy { reopened.preferences[keyPath: $0.enabledKey] }, "Activation lost on restart")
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
        for feature in features {
            app.preferences[keyPath: feature.enabledKey] = false
            try require(feature.commandIDs.allSatisfy { !app.isSearchCommandEnabled($0) }, "Inactive command")
        }
        try require(chromePageAvailable(), "Feature settings always reachable")
        try await verifyChrome(false)
        try await Task.sleep(for: .milliseconds(150))
        try require(!launcher.hasScope && !launcher.results.contains { [.chromeTab, .bookmark].contains($0.source) },
                    "Stale browser result after disable")
        for feature in features { app.preferences[keyPath: feature.enabledKey] = true }
        try require(app.commandKeyword("colorPicker") == "pick" && app.preferences.searchCommandHotKeys?["tabs"]?.code == 1,
                    "Toggling erased saved settings")
    }

    static func checkFormCheckbox() throws {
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
        try require(!descendants(host).contains { $0 is NSSwitch }, "Two-column forms must use a leading checkbox")
        let checked = PluginFields.toggleBinding(form.binding(field))
        try require(!checked.wrappedValue, "The checkbox must reflect the field default")
        for state in [true, false] {
            checked.wrappedValue.toggle()
            try require(value == String(state) && checked.wrappedValue == state, "Checkboxes must round-trip string booleans")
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
                try check(PluginIconPlate(customIcon: nil))
                try check(PluginIconPlate(customIcon: custom), height: 14)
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
                try require(SettingsPageCommands.allTabs.contains(tab), "Missing settings page: \(tab)")
            }
        }
        try await verify([.snippets])
        app.preferences.windowManagementEnabled = true
        app.preferences.systemActionsEnabled = true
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

    static func checkPluginRows(_ menus: [SettingsMoreMenuAnchorView], toggles: [NSSwitch], in content: NSView) throws {
        let trailing = content.bounds.maxX - SettingsMetrics.contentHorizontalPadding - SettingsMetrics.rowHorizontalPadding
        let switches = toggles.map { $0.convert($0.bounds, to: content) }
        try require(switches.allSatisfy { abs($0.maxX - trailing) < 2 },
                    "Every plugin switch must align with the master switch at the list edge: \(switches)")
        let frames = menus.map { $0.convert($0.bounds, to: content) }.sorted { $0.midY < $1.midY }
        for (previous, next) in zip(frames, frames.dropFirst()) {
            let spacing = next.midY - previous.midY
            try require(abs(previous.midX - next.midX) < 2 && (SettingsMetrics.rowMinHeight...70).contains(spacing),
                        "Plugins must use separate, compact full-width rows: \(frames)")
        }
    }

    static func checkLocalCatalogOffscreen(_ plugins: [InstalledPlugin], state: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        store.setCodableSetting("plugins.installed", plugins)
        let app = try AppModel(root: root)
        app.settingsRouter.selectTab(.extensions)
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = window.contentView!
        window.setContentSize(plugins.isEmpty ? SettingsWindow.minimumSize : SettingsWindow.initialSize)
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            content.layoutSubtreeIfNeeded()
            try require(!window.isVisible && !window.isKeyWindow, "Local catalog must stay offscreen")
            let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/plugin-catalog-\(state)-\(appearance).png"))
            let views = descendants(content)
            let menus = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
            let toggles = views.compactMap { $0 as? NSSwitch }
            try require(menus.count == plugins.count && toggles.count == menus.count + 1,
                        "Expected \(plugins.count) rows in \(state), got \(menus.count) menus and \(toggles.count) switches")
            try checkPluginRows(menus, toggles: toggles, in: content)
        }
    }

    static func checkInstallDialog(_ scheme: ColorScheme) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.pluginsEnabled = true
        app.settingsRouter.selectTab(.extensions)
        let probe = DSActionProbe()
        let window = SettingsEditingWindow(contentRect: NSRect(origin: .zero, size: SettingsWindow.minimumSize),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var frames: [String: CGRect] = [:]
        DSSettingsMeasurement.record = { role, frame in frames[role] = frame }
        defer { DSSettingsMeasurement.record = nil }
        let host = NSHostingView(rootView: PluginExtensionSettingsView(app: app)
            .environment(\.dsActionProbe, probe).environment(\.colorScheme, scheme).environment(\.displayScale, 2))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let add = L10n.text("添加功能插件", table: .plugins)
        let local = L10n.text("本地文件夹", table: .plugins)
        let url = "https://github.com/owner/repo"
        let submit = "settings-dialog-submit", cancel = "settings-dialog-close"
        func overlay() -> SettingsDialogOverlay? { host.subviews.compactMap { $0 as? SettingsDialogOverlay }.first }
        func field(_ prompt: String) -> NSTextField? {
            guard let dialog = overlay() else { return nil }
            return descendants(dialog).compactMap { $0 as? NSTextField }.first {
                ($0.placeholderString ?? $0.placeholderAttributedString?.string) == prompt
            }
        }
        try await until { probe.actions[add] != nil }
        probe.actions[add]?()
        try await until { field(url)?.currentEditor() != nil && probe.actions[local] != nil }
        guard let dialog = overlay(), let editor = field(url)?.currentEditor() else {
            throw CocoaError(.coderValueNotFound)
        }
        let size = dialog.card.bounds.size
        func capture(_ mode: String) throws {
            host.layoutSubtreeIfNeeded()
            let card = dialog.card.frame
            try require(!window.isVisible && !NSApp.isActive && card.size == size &&
                        card.width == SettingsMetrics.dialogWidthStandard && card.height < 240,
                        "Compact two-row plugin form must stay the same size: \(card)")
            guard let input = frames[mode == "local" ? "path" : "field"], let form = frames["dialog"] else {
                throw CocoaError(.coderValueNotFound)
            }
            try require(input.height == DSSizing.inlineInputHeight && input.width == SettingsMetrics.standardInputWidth &&
                        form.maxX - input.maxX == DSSpacing.xl + DSSpacing.cardRowHorizontalPadding,
                        "Expected a 26pt field inset 16pt from the section card: \(input)")
            let primary = SettingsControlRegression.frame(submit, in: dialog)
            let secondary = SettingsControlRegression.frame(cancel, in: dialog)
            try require(primary.height == 32 && secondary.height == 32 && primary.midY == secondary.midY &&
                        primary.minX - secondary.maxX == DSSpacing.sm && secondary.midX > card.midX &&
                        card.maxX - primary.maxX == DSSpacing.md,
                        "Right-aligned plugin actions: \(secondary), \(primary) in \(card)")
            let rect = card.insetBy(dx: -24, dy: -24).integral
            let bitmap = dialog.bitmapImageRepForCachingDisplay(in: rect)!
            dialog.cacheDisplay(in: rect, to: bitmap)
            let language = Bundle.main.preferredLocalizations.first ?? "unknown"
            let name = "plugin-install-\(language)-\(scheme)-\(mode)"
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/\(name).png"))
            print("\(name) \(card.size) input=\(input) buttons=\(secondary), \(primary)")
        }
        try require(!SettingsControlRegression.enabled(submit, in: dialog), "Empty GitHub URL must disable Install")
        try capture("github")
        editor.insertText("invalid")
        try await until { SettingsControlRegression.enabled(submit, in: dialog) }
        SettingsControlRegression.press(submit, in: dialog)
        try await until { app.settingsToast.current?.kind == .error }
        try require(overlay() === dialog, "Invalid GitHub URL must keep the form open")
        app.settingsToast.dismiss()
        probe.actions[local]?()
        let directory = L10n.text("插件目录", table: .plugins)
        try await until { field(directory) != nil && probe.actions["plugin-choose-local-directory"] != nil }
        try require(!SettingsControlRegression.enabled(submit, in: dialog), "Empty directory must disable Install")
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Projects/Plugin")
        SettingsFileSelectionFixture.pathSelection = { _, file in file ? nil : folder }
        defer { SettingsFileSelectionFixture.pathSelection = nil }
        probe.actions["plugin-choose-local-directory"]?()
        try await until { field(directory)?.stringValue == PathInputMode.display(folder) &&
                          SettingsControlRegression.enabled(submit, in: dialog) }
        try await Task.sleep(for: .milliseconds(300))
        try capture("local")
        SettingsControlRegression.press(submit, in: dialog)
        try await until { app.settingsToast.current?.kind == .error }
        probe.actions[L10n.text("GitHub", table: .plugins)]?()
        try await until { field(url)?.stringValue == "invalid" }
        SettingsControlRegression.press(cancel, in: dialog)
        try await until { overlay() == nil }
        try await until { probe.actions[add] != nil }
        probe.actions[add]?()
        try await until { overlay() != nil }
        try await until { field(url) != nil }
        try require(field(url)?.stringValue == "", "Reopen must discard the previous repository")
        try await until { field(url)?.currentEditor() != nil }
        try require(overlay() !== dialog, "Reopen with a fresh GitHub draft")
        AppDialogPresenter.installIfNeeded()
        let presenter = AppDialogPresenter.shared
        presenter.offscreenOwner = window
        defer { presenter.offscreenOwner = nil }
        field(url)?.currentEditor()?.insertText(url)
        try await until { overlay().map { SettingsControlRegression.enabled(submit, in: $0) } == true }
        SettingsControlRegression.press(submit, in: host)
        try await until { overlay() == nil && presenter.activeOverlay(in: window)?.button(at: 1)?.action != nil }
        presenter.activeOverlay(in: window)?.button(at: 1)?.performClick(nil)
        try await until { presenter.activeOverlay(in: window) == nil }
        try require(await app.tools.plugins.installed().isEmpty, "Trust confirmation must precede installation")
    }

    static func checkCatalogOffscreen() async throws {
        try await checkBuiltInAccess()
        try await checkLocalCatalogOffscreen([], state: "empty")
        try checkCatalogIcons()
        try checkFormCheckbox()
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-catalog-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let legacy = try fixture("agent_sample", name: "Agent Sample", functional: false, agentVisible: true)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf:
            URL(filePath: "examples/plugins/studio/asky-plugin.json")))
        let studio = InstalledPlugin(manifest: manifest, repository: root.path, commit: "fixture",
                                     enabled: true, configuration: [:])
        try await checkLocalCatalogOffscreen([studio], state: "single")
        let others = try ["Symbols", "Markdown", "Formatter"].map { name in
            let directory = root.appending(path: name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return try fixture(name.lowercased(), name: name, functional: true, agentVisible: false,
                               repository: directory.path)
        }
        try await checkLocalCatalogOffscreen([studio] + others, state: "list")
        var remote = try fixture("symbols", name: "Symbols", functional: true, agentVisible: false)
        remote.enabled = false
        store.setCodableSetting("plugins.installed", [legacy, studio, remote])
        let app = try AppModel(root: root)
        let plugins = await app.tools.plugins.installed()
        try require(Set(plugins.map(\.id)) == [studio.id, remote.id], "Only user-installed launcher plugins belong in the catalog")
        let local = plugins.first { $0.id == studio.id }!
        try require(PluginSettingsSearch.matches(local, query: "岛屿来信"), "Indexed projects must remain searchable")
        let localEntry = PluginExtensionSettingsView.PluginEntry(installed: local)
        let remoteEntry = PluginExtensionSettingsView.PluginEntry(installed: remote)
        try require(localEntry.sourceTag == L10n.text("本地", table: .plugins) && remoteEntry.sourceTag == nil,
                    "Only local folders should have a source tag beside the plugin name")
        try require(localEntry.versionLabel == "v1.2.0" && remoteEntry.versionLabel == "v1.0.0",
                    "Plugin subtitles must contain only the installed version")
        try require(PluginSettingsSearch.matches(local, query: "组件目录"),
                    "Command subtitles must remain searchable even when hidden in the list")
        try require(SettingsPageCommands.allTabs.contains(.snippets),
                    "Built-in snippets must remain configurable from the sidebar")
        await app.tools.plugins.setReleaseLookup { repository in
            PluginRelease(tag: "v1.2.0", version: "1.2.0", name: "Release", pageURL: URL(string: repository)!,
                          archiveURL: nil, checksumURL: nil)
        }
        let hits = SettingsSearchIndex.search(remote.manifest.name, app: app, plugins: plugins)
        let destination = SettingsDestination.tab(.extensions, highlightID: "plugin-" + remote.id)
        try require(hits.filter { $0.destination == destination }.count == 1, "Command must lead to one plugin row")
        app.settingsRouter.navigate(to: destination)
        try require(app.settingsRouter.highlightTargetID == "plugin-" + remote.id, "Missing highlight")
        let launcher = LauncherModel(app: app, searchProviders: [])
        try require(!AICapabilitiesLauncherDomain.entries(in: launcher).contains { $0.source == .plugins },
                    "Launcher must not offer plugin mentions")
        launcher.pluginScope = await app.tools.plugins.launcherCommands().first
        try require(launcher.pluginScope != nil && launcher.currentAICapabilityTag(includingSelection: true) == nil,
                    "A plugin command must not attach an AI tag")
        let pluginSearchLauncher = LauncherModel(app: app, searchProviders: [])
        pluginSearchLauncher.prepareForPresentation()
        try require(app.isCommandAvailable("plugins") && app.commandKeyword("plugins").isEmpty,
                    "Plugin search command must exist without a default trigger")
        app.preferences.commandKeywords["plugins"] = "PLS"
        pluginSearchLauncher.query = "PLS"
        try await until { pluginSearchLauncher.results.first?.target == TargetRef(kind: "search-command", identifier: "plugins") }
        pluginSearchLauncher.submit(.executeSelection)
        try require(pluginSearchLauncher.filter == .plugins && pluginSearchLauncher.hasScope,
                    "PLS must enter the plugin search page")
        try await until { pluginSearchLauncher.results.contains {
            $0.target.kind == "plugin-command" && $0.target.identifier == "studio/main"
        } }
        try require(!pluginSearchLauncher.results.contains { $0.target.identifier.hasPrefix("symbols/") },
                    "Disabled plugins must stay out of plugin search")
        pluginSearchLauncher.inputText = "邀请函"
        try await until { !pluginSearchLauncher.results.isEmpty && pluginSearchLauncher.results.allSatisfy {
            $0.target.identifier.hasPrefix("studio/")
        } }
        try require(pluginSearchLauncher.results.contains { $0.target.identifier == "studio/letter" },
                    "Plugin search must match command subtitles")
        pluginSearchLauncher.leaveCommand()
        app.preferences.pluginsEnabled = false
        try require(!app.isSearchCommandEnabled("plugins") && !app.isCommandAvailable("plugins"),
                    "Disabling plugin feature must disable its search command")
        pluginSearchLauncher.rebuildProviders()
        pluginSearchLauncher.query = "PLS"
        try await Task.sleep(for: .milliseconds(150))
        try require(!pluginSearchLauncher.results.contains {
            $0.target.kind == "search-command" && $0.target.identifier == "plugins"
        }, "Disabled plugin feature must hide the plugin search command")
        app.preferences.pluginsEnabled = true
        app.preferences.commandKeywords.removeValue(forKey: "plugins")
        pluginSearchLauncher.rebuildProviders()
        var updateTitles: [String: String] = [:]
        PluginExtensionSettingsView.onUpdateButton = { updateTitles[$0] = $1 }
        defer { PluginExtensionSettingsView.onUpdateButton = nil }
        let options = AgentCapabilityCatalog.availableOptions(enabledSources: app.preferences.activeSources(in: [.chrome, .plugins]),
            webSearchEnabled: false, advisorReadsMessages: false)
        try require(options.isEmpty, "Disabled browser search must not offer composer capabilities")
        var searches: [String: () -> Void] = [:]
        SettingsPageSearch.onSearchButton = { id, _, expand in searches[id] = expand }
        defer { SettingsPageSearch.onSearchButton = nil }
        func openSearch(_ id: String) async throws {
            try await until { searches[id] != nil }
            searches[id]?()
            try await Task.sleep(for: .milliseconds(220))
        }
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = window.contentView!
        content.layoutSubtreeIfNeeded()
        try await openSearch("plugin-search")
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            for size in [SettingsWindow.minimumSize, SettingsWindow.initialSize,
                         NSSize(width: 1160, height: 720), NSSize(width: 1400, height: 720)] {
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(450))
                content.layoutSubtreeIfNeeded()
                let views = descendants(content)
                try require(!window.isVisible && !window.isKeyWindow, "Window must remain offscreen")
                let toggles = views.compactMap { $0 as? NSSwitch }
                try require(toggles.count == 3 && toggles.allSatisfy { $0.controlSize == .small }
                            && toggles.filter { $0.state == .on }.count == 2,
                            "Installed rows need small native switches reflecting plugin enablement")
                try require(views.compactMap { $0 as? NSTextField }.contains {
                    ($0.placeholderString ?? $0.placeholderAttributedString?.string) == L10n.text("搜索插件或命令")
                }, "Missing catalog search")
                try require(!views.contains { $0.accessibilityIdentifier() == "plugin-tabs" }, "Unexpected plugin tabs")
                let anchors = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
                try require(anchors.count == 2, "Expected two installed plugin rows")
                guard let split = window.contentViewController?.children.first as? NSSplitViewController,
                      let detail = split.splitViewItems.last?.viewController.view else {
                    throw NSError(domain: "PluginSettings", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing detail pane"])
                }
                let frames = anchors.map { $0.convert($0.bounds, to: detail) }
                let hitSize = NSSize(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
                try require(frames.allSatisfy { $0.size == hitSize },
                            "More must retain its full hit area: \(frames)")
                let switches = toggles.map { $0.convert($0.bounds, to: detail) }
                try require(frames.allSatisfy { menu in
                    switches.contains { abs($0.midY - menu.midY) < 2 && (36...48).contains($0.minX - menu.maxX) }
                }, "Each menu must stay grouped with its update button and switch: \(frames), \(switches)")
                try checkPluginRows(anchors, toggles: toggles, in: detail)
                let update = String(format: L10n.text("更新到 v%@", table: .plugins), "1.2.0")
                let manual = L10n.text("更新")
                try require(updateTitles == [remote.id: update, studio.id: manual],
                            "Each installed row needs an update button, even without a release: \(updateTitles)")
                try require(anchors.allSatisfy { !$0.itemTitles.contains(update) && !$0.itemTitles.contains(manual) },
                            "The More menu must not duplicate the row's update button")
                try require(anchors.filter { $0.itemTitles.contains(L10n.text("配置")) }.count == 1,
                            "Only the configurable third-party plugin needs a configuration menu item")
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let suffix = size == SettingsWindow.initialSize ? "" : "-\(Int(size.width))"
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/plugin-catalog-\(appearance)\(suffix).png"))
            }
        }
        app.settingsRouter.navigate(to: .pluginSettings(id: studio.id, title: studio.manifest.name))
        try await openSearch("plugin-command-search")
        try require(descendants(content).compactMap { $0 as? NSTextField }.contains {
            ($0.placeholderString ?? $0.placeholderAttributedString?.string) == L10n.text("搜索指令或名称")
        }, "Missing plugin command search")
        try require(!window.isVisible && !window.isKeyWindow, "Window must remain offscreen")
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
        try await until { controls(window).contains { $0.id == "plugin-search-open" } }
        controls(window).first { $0.id == "plugin-search-open" }?.performClick()
        try await Task.sleep(for: .milliseconds(220))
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
        try require(buttons.filter { $0.title == NSLocalizedString("安装", comment: "") }.isEmpty,
                    "No bundled plugin offers")
        guard let add = buttons.first(where: {
            $0.id == "plugin-add"
                || $0.title == NSLocalizedString("添加", comment: "")
                || $0.title == L10n.text("添加功能插件", table: .plugins)
        }) else {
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
            try require(abs(card.width - SettingsMetrics.dialogWidthStandard) < 1,
                        "Plugin dialog must match the standard form width")
            let sidebarPoint = NSPoint(x: 100, y: bounds.midY)
            try require(window.contentView?.hitTest(sidebarPoint) === overlay,
                        "dialog must intercept sidebar clicks")
        }
        func checkDialogChrome(in targetOverlay: SettingsDialogOverlay, in targetWindow: NSWindow,
                               primaryTitle: String, cancelTitle: String, singleInput: Bool = false) throws {
            targetWindow.contentView?.layoutSubtreeIfNeeded()
            let card = targetOverlay.card.convert(targetOverlay.card.bounds, to: targetWindow.contentView)
            guard let primary = SettingsControlRegression.find("settings-dialog-submit", in: targetOverlay),
                  let cancel = SettingsControlRegression.find("settings-dialog-close", in: targetOverlay),
                  primary.title == primaryTitle, cancel.title == cancelTitle, cancel.action != nil else {
                throw NSError(domain: "PluginSettings", code: 5, userInfo: [NSLocalizedDescriptionKey: "Missing primary/cancel dialog buttons"])
            }
            let primaryFrame = primary.convert(primary.bounds, to: targetWindow.contentView)
            let cancelFrame = cancel.convert(cancel.bounds, to: targetWindow.contentView)
            try require(abs(primaryFrame.midY - cancelFrame.midY) < 1,
                        "dialog action buttons must align horizontally")
            try require(cancelFrame.maxX < primaryFrame.minX,
                        "cancel button must sit to the left of primary action")
            try require(abs((primaryFrame.minX - cancelFrame.maxX) - DSSpacing.sm) < 2,
                        "horizontal dialog buttons must keep 8pt spacing")
            if singleInput {
                try require(card.width == DSSizing.inputAlertWidth && primaryFrame.width == cancelFrame.width &&
                            abs(primaryFrame.maxX - (card.maxX - DSSpacing.lg)) < 2,
                            "Single-field plugin preferences use equal alert actions")
            } else {
                try require(abs(primaryFrame.maxX - (card.maxX - DSSpacing.md)) < 2 && cancelFrame.midX > card.midX,
                            "Form actions must stay compact in the bottom-right corner")
            }
            try require(abs(primaryFrame.height - DSSizing.formInputHeight) < 2 &&
                        abs(cancelFrame.height - DSSizing.formInputHeight) < 2,
                        "dialog action buttons must use the compact 32pt height")
        }
        try checkDialogCenter()
        try checkDialogChrome(in: overlay, in: window,
                              primaryTitle: NSLocalizedString("安装", comment: ""),
                              cancelTitle: NSLocalizedString("取消", comment: ""))
        try await until { repositoryField()?.currentEditor() != nil }
        repositoryField()?.currentEditor()?.insertText("https://github.com/example/plugin")
        try await until { SettingsControlRegression.find("settings-dialog-submit", in: overlay)?.action != nil }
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
        SettingsControlRegression.press("settings-dialog-close", in: overlay)
        try await until { repositoryField() == nil }
        try require(window.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == false,
                    "cancel must remove the full-window blocker")
        try require(search.currentEditor() != nil, "cancel must restore the previous search focus")
        controls(window).first {
            $0.id == "plugin-add" || $0.title == NSLocalizedString("添加", comment: "")
                || $0.title == L10n.text("添加功能插件", table: .plugins)
        }?.performClick()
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
                              cancelTitle: NSLocalizedString("取消", comment: ""), singleInput: true)
        try capture("configuration-dialog", in: configurationWindow)
        SettingsControlRegression.press("settings-dialog-close", in: configurationOverlay)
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
        SettingsControlRegression.press("settings-dialog-close", in: aliasOverlay)
        try await until { window.contentView?.subviews.contains(where: { $0 is SettingsDialogOverlay }) == false }
        window.close()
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
        }.isEmpty, "No installation offers in an empty catalog")
        try capture("function-catalog", in: emptyWindow)
        try require(controls(emptyWindow).filter {
            $0.id == "plugin-add"
                || $0.title == NSLocalizedString("添加", comment: "")
                || $0.title == L10n.text("添加功能插件", table: .plugins)
        }.count == 1, "empty catalog must retain the single add function plugin button")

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
