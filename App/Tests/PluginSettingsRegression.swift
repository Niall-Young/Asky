import AppKit
import SwiftUI
import Contracts
import LocalStore
import ToolService

@main @MainActor
private enum PluginSettingsRegression {
    private static let functionIndex = 0
    private static let aiIndex = 1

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
        if id == "agent_sample" {
            manifest["configuration"] = [["key": "endpoint", "label": "Endpoint", "type": "string"]]
        }
        if functional { manifest["commands"] = [["name": "format", "title": "Format Text", "keyword": "fmt", "tool": "run", "mode": "action"]] }
        let record: JSONValue = ["manifest": .object(manifest), "repository": .string(repository ?? "https://github.com/example/" + id), "commit": "fixture", "enabled": .bool(id != "hybrid"), "configuration": [:]]
        return try JSONDecoder().decode(InstalledPlugin.self, from: record.canonicalData())
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .mouseMoved]) { _ in nil }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        Task { @MainActor in
            do {
                if CommandLine.arguments.contains("--system-plugins-live") {
                    try await checkSystemPlugins()
                    print("Official system plugin GitHub install, activation, restart and uninstall passed")
                    exit(0)
                }
                try await check()
                print("Plugin settings tabs, mixed capabilities, shared enablement, global search, empty state and native snapshots passed")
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
        app.preferences.windowManagementEnabled = true
        app.preferences.systemActionsEnabled = true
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
            app.settingsRouter.pluginCategory = .ai
            try await snapshot("ai")
            guard let tabs = descendants(window.contentView!).compactMap({ $0 as? SettingsSolidSegmentedControlView })
                .first(where: { $0.accessibilityIdentifier() == "plugin-tabs" }) else {
                throw NSError(domain: "PluginSettings", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing plugin tabs"])
            }
            tabs.selectSegment(functionIndex)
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
        try verify(active: false)
        for plugin in SystemPlugin.allCases {
            try require(!SettingsExtensionRegistry.builtIn.contains { $0.id == plugin.module }, "duplicate built-in entry")
            try await app.tools.plugins.install(repository: plugin.repository)
            try await until { app.systemPlugins.installed(plugin) }
            try require(!app.systemPlugins.active(plugin), "install must remain disabled")
            print("Installed \(plugin.repository)")
        }
        try verify(active: false)
        for plugin in SystemPlugin.allCases {
            app.pluginBinding(plugin).wrappedValue = true
            try await until { app.systemPlugins.active(plugin) }
        }
        try verify(active: true)
        try require(app.systemPlugins.windows?.menu.count == 7, "missing window menu")
        try require(launcher.matchSystemActions(for: "sys").count == 26, "incomplete system actions")
        try require(app.systemPlugins.snippets?.formats["date"] == "yyyy-MM-dd", "missing date format")
        try await captureCatalog("active")
        let reopened = try AppModel(root: root)
        try require(SystemPlugin.allCases.allSatisfy { reopened.systemPlugins.active($0) }, "activation lost after restart")
        for plugin in SystemPlugin.allCases {
            await app.tools.plugins.setEnabled(plugin.id, false)
            try await until { !app.systemPlugins.active(plugin) }
        }
        try verify(active: false)
        for plugin in SystemPlugin.allCases {
            try await app.tools.plugins.uninstall(plugin.id)
            try await until { !app.systemPlugins.installed(plugin) }
        }
        try verify(active: false)
        try require(app.snippets.first?.keyword == ";sig", "uninstall deleted user data")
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
        try require(PluginSettingsCategory.ai.includes(ai.manifest) && !PluginSettingsCategory.function.includes(ai.manifest), "legacy Agent plugin must remain in AI category")
        try require(!PluginSettingsCategory.ai.includes(function.manifest) && PluginSettingsCategory.function.includes(function.manifest), "hidden tools with commands must be functional only")
        try require(PluginSettingsCategory.allCases.allSatisfy { $0.includes(hybrid.manifest) }, "mixed plugin must belong to both categories")
        try require(PluginSettingsCategory.matches(function, query: "FMT") && PluginSettingsCategory.matches(function, query: "Format Text"), "commands and keywords must be searchable")
        store.setCodableSetting("plugins.installed", [ai, function, hybrid])
        let app = try AppModel(root: root)
        app.settingsTab = SettingsPage.plugins.rawValue
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await until { switches(window).count == 2 }
        guard let search = descendants(window.contentView!).compactMap({ $0 as? NSTextField }).first(where: { $0.placeholderString == NSLocalizedString("搜索插件或命令", comment: "") }) else {
            throw NSError(domain: "PluginSettings", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing shared search or tabs"])
        }
        guard let tabs = descendants(window.contentView!).compactMap({ $0 as? SettingsSolidSegmentedControlView })
            .first(where: { $0.accessibilityIdentifier() == "plugin-tabs" }) else {
            throw NSError(domain: "PluginSettings", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing plugin tabs"])
        }
        try require(tabs.segmentCount == 2, "plugin page must expose exactly two category tabs")
        try require(tabs.selectedIndex == aiIndex, "AI plugins must remain selected by default on the right")
        func select(_ index: Int) {
            tabs.selectSegment(index)
        }
        func capture(_ suffix: String, in target: NSWindow? = nil) throws {
            let view = (target ?? window).contentView!
            view.layoutSubtreeIfNeeded()
            let language = Bundle.main.preferredLocalizations.first ?? "unknown"
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-l", String((target ?? window).windowNumber), "build/plugin-tabs-\(language)-\(suffix).png"]
            try capture.run()
            capture.waitUntilExit()
            try require(capture.terminationStatus == 0, "failed to capture native plugin controls")
        }
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            select(aiIndex)
            try await until { switches(window).count == 2 }
            try require(switches(window).filter { $0.state == .on }.count == 1 && switches(window).filter { $0.state == .off }.count == 1, "AI tab must show enabled Agent plugin and disabled hybrid only")
            try await Task.sleep(for: .milliseconds(250))
            try capture("ai-" + appearance)
            select(functionIndex)
            try await until { switches(window).count == 2 }
            try require(switches(window).filter { $0.state == .on }.count == 1 && switches(window).filter { $0.state == .off }.count == 1, "functional tab must show enabled text tools and disabled hybrid only")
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
        select(aiIndex)
        try await until { switches(window).count == 2 && switches(window).allSatisfy { $0.state == .on } }
        window.makeFirstResponder(search)
        guard let editor = search.currentEditor() else { fatalError("missing search editor") }
        editor.selectAll(nil)
        editor.insertText("Hybrid")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).count == 2 }
        try require(switches(window).allSatisfy { $0.state == .on }, "hybrid must share the enabled state across search groups")
        try capture("global-search")
        editor.selectAll(nil)
        editor.insertText("no-plugin-matches-84729")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).isEmpty }
        try capture("empty")
        editor.selectAll(nil)
        editor.insertText("fmt")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).count == 3 }
        editor.selectAll(nil)
        editor.insertText("")
        try await Task.sleep(for: .milliseconds(150))
        try await until { switches(window).count == 2 }
        try require(tabs.selectedIndex == aiIndex && switches(window).count == 2,
                    "clearing search must restore the selected tab")
        let buttons = controls(window)
        try require(buttons.filter { $0.title == NSLocalizedString("安装", comment: "") }.count == 2,
                    "AI catalog must offer one install button per uninstalled official plugin")
        guard let add = buttons.first(where: { $0.title == PluginSettingsCategory.ai.addTitle }) else {
            throw NSError(domain: "PluginSettings", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing add AI plugin button"])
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
            shot.arguments = ["-x", "-l", String(window.windowNumber), "build/plugin-tabs-\(language)-add-dialog-\(appearance).png"]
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
        configurationWindow.contentView = NSHostingView(rootView: ConfigurationPreview(plugin: ai, manager: app.tools.plugins))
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
        app.settingsTab = SettingsPage.aliases.rawValue
        try await until { controls(window).contains {
            $0.title == NSLocalizedString("添加别名", comment: "")
        } }
        controls(window).first { $0.title == NSLocalizedString("添加别名", comment: "") }?.performClick()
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
        let official = try fixture("third_party_ai", name: "Third Party", functional: false, agentVisible: true,
                                   repository: "https://github.com/example/asky-plugin-demo")
        let snippets = SystemPlugin.snippets
        var installed = try fixture(snippets.id, name: "Snippets", functional: false, agentVisible: false,
                                    repository: snippets.repository)
        installed.manifest.apiVersion = 3
        installed.manifest.tools = []
        installed.manifest.entry = "rules.json"
        let directory = root.appending(path: "plugins").appending(path: snippets.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rules: JSONValue = ["resultLimit": 10, "formats": ["date": "yyyy-MM-dd", "time": "HH:mm", "datetime": "yyyy-MM-dd HH:mm"]]
        try rules.canonicalData().write(to: directory.appending(path: installed.manifest.entry))
        store.setCodableSetting("plugins.installed", [ai, official, installed])
        let merged = try AppModel(root: root)
        merged.settingsTab = SettingsPage.plugins.rawValue
        let mergedWindow = SettingsWindow.make(app: merged)
        mergedWindow.isReleasedWhenClosed = false
        mergedWindow.makeKeyAndOrderFront(nil)
        try await until { switches(mergedWindow).count == 2 }
        let mergedButtons = controls(mergedWindow)
        try require(mergedButtons.filter { $0.title == NSLocalizedString("安装", comment: "") }.isEmpty,
                    "the AI tab has no official catalog entries; AI capabilities come from skills and CLIs")
        try capture("official-installed", in: mergedWindow)
        merged.settingsRouter.pluginCategory = .function
        try await until { switches(mergedWindow).map(\.id) == ["plugin-enabled-function-" + snippets.id] }
        let configure = NSLocalizedString("配置", comment: "")
        for appearance in ["light", "dark"] {
            merged.preferences.appearance = appearance
            try await Task.sleep(for: .milliseconds(350))
            try capture("function-mixed-" + appearance, in: mergedWindow)
        }
        let actions = controls(mergedWindow)
        try require(actions.filter { $0.title == NSLocalizedString("安装", comment: "") }.count == 2,
                    "only the two remaining system plugins should offer installation")
        guard let settings = actions.first(where: { $0.title == configure }) else {
            throw NSError(domain: "PluginSettings", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing configuration action"])
        }
        settings.performClick()
        try await until { merged.settingsRouter.selectedTab == .snippets && merged.settingsRouter.extensionPath.isEmpty }
        mergedWindow.close()
        store.setCodableSetting("plugins.installed", [ai])
        let onlyAI = try AppModel(root: root)
        onlyAI.settingsTab = SettingsPage.plugins.rawValue
        let emptyWindow = SettingsWindow.make(app: onlyAI)
        emptyWindow.isReleasedWhenClosed = false
        emptyWindow.makeKeyAndOrderFront(nil)
        defer { emptyWindow.close() }
        try await until { switches(emptyWindow).count == 1 }
        guard let emptyTabs = descendants(emptyWindow.contentView!).compactMap({ $0 as? SettingsSolidSegmentedControlView })
            .first(where: { $0.accessibilityIdentifier() == "plugin-tabs" }) else {
            throw NSError(domain: "PluginSettings", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing plugin tabs"])
        }
        emptyTabs.selectSegment(functionIndex)
        try await until { switches(emptyWindow).isEmpty }
        try require(controls(emptyWindow).filter {
            $0.title == NSLocalizedString("安装", comment: "")
        }.count == 3, "function tab must offer three official system plugins")
        try capture("function-catalog", in: emptyWindow)
        try require(controls(emptyWindow).filter { $0.title == PluginSettingsCategory.function.addTitle }.count == 1,
                    "empty functional tab must retain the single add function plugin button")

        // Verify Liquid Glass SettingsMoreMenu on both Plugins and Aliases pages.
        let menuApp = try AppModel(root: root)
        menuApp.preferences.aliases = [
            LauncherAlias(alias: "ig", kind: "app", target: "/System/Applications/Notes.app")
        ]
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

        menuApp.settingsTab = SettingsPage.aliases.rawValue
        let editTitle = NSLocalizedString("编辑", comment: "")
        try await until {
            descendants(menuWindow.contentView!)
                .compactMap { $0 as? SettingsMoreMenuAnchorView }
                .contains { $0.itemTitles.contains(editTitle) }
        }
        guard let aliasMoreAnchor = descendants(menuWindow.contentView!)
            .compactMap({ $0 as? SettingsMoreMenuAnchorView })
            .first(where: { $0.itemTitles.contains(editTitle) }) else {
            throw NSError(domain: "PluginSettings", code: 6, userInfo: [NSLocalizedDescriptionKey: "Missing alias SettingsMoreMenu anchor"])
        }
        for appearance in ["light", "dark"] {
            menuApp.preferences.appearance = appearance
            try await Task.sleep(for: .milliseconds(350))
            aliasMoreAnchor.openMenu()
            try await Task.sleep(for: .milliseconds(350))
            guard let overlay = SettingsMoreMenuPresenter.shared.activeOverlay else {
                throw NSError(domain: "PluginSettings", code: 7, userInfo: [NSLocalizedDescriptionKey: "Opening alias SettingsMoreMenu must mount overlay"])
            }
            try require(overlay.superview === menuWindow.contentView, "Alias more menu overlay must mount on window.contentView")
            try require(overlay.model.isExpanded, "Alias more menu overlay must expand")
            try require(aliasMoreAnchor.isMenuOpen, "Alias more menu anchor must report open state")
            let shot = Process()
            shot.executableURL = URL(filePath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-l", String(menuWindow.windowNumber), "build/settings-more-menu-alias-\(appearance).png"]
            try shot.run()
            shot.waitUntilExit()
            try require(shot.terminationStatus == 0, "native alias more menu capture must succeed")
            aliasMoreAnchor.closeMenu()
            try await Task.sleep(for: .milliseconds(320))
            try require(SettingsMoreMenuPresenter.shared.activeOverlay == nil, "Closing alias more menu must remove overlay")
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
