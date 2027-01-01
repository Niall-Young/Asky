import AppKit
import UniformTypeIdentifiers
import SwiftUI
import Adapters
@testable import AgentHost
import DirectActions
import LocalStore
import Router
import ToolService
import Theme
import Contracts
import Search

private struct TabCommandProvider: SearchProvider {
    let source: SearchSource
    var count = 1
    func search(_ query: String, limit: Int) async -> [SearchResult] {
        (0..<min(count, limit)).map { index in
            SearchResult(source: source, target: TargetRef(kind: "fixture", identifier: "\(query)-\(index)"),
                         title: "\(query) \(index)", actions: [], score: 1)
        }
    }
}

@main @MainActor
enum SettingsRegression {
    static func main() {
        if CommandLine.arguments.contains("--external-mcp-tools") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            do {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: root) }
                try assertExternalMCPTools(AppModel(root: root))
                precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
                print("External MCP tool regressions passed")
                return
            } catch {
                fatalError("External MCP fixture failed: \(error)")
            }
        }
        let application = NSApplication.shared
        let preview = CommandLine.arguments.contains("--preview")
        let keywordFocus = CommandLine.arguments.contains("--keyword-focus")
        let dialogSurfaces = CommandLine.arguments.contains("--dialog-surfaces")
        let mcpDialogs = CommandLine.arguments.contains("--mcp-dialogs")
        let permissionRows = CommandLine.arguments.contains("--permission-rows")
        let buttonStates = CommandLine.arguments.contains("--button-states")
        let cardInsets = CommandLine.arguments.contains("--card-insets")
        let commandRows = CommandLine.arguments.contains("--command-rows")
        let lazyCommands = CommandLine.arguments.contains("--lazy-command-sections")
        let editorIME = CommandLine.arguments.contains("--editor-ime")
        let appsAndWindows = CommandLine.arguments.contains("--apps-and-wm")
        let menuBarPopover = CommandLine.arguments.contains("--system-actions-popover")
        let offscreen = menuBarPopover || CommandLine.arguments.contains("--app-dialogs") || CommandLine.arguments.contains("--model-delete-dialog")
            || appsAndWindows || editorIME || CommandLine.arguments.contains("--usage") || lazyCommands || commandRows || CommandLine.arguments.contains("--command-reset")
            || CommandLine.arguments.contains("--module-title-collapse")
            || keywordFocus || dialogSurfaces || mcpDialogs || buttonStates || cardInsets || permissionRows
            || CommandLine.arguments.contains("--window-mode") || CommandLine.arguments.contains("--model-check-only")
            || CommandLine.arguments.contains("--architecture") || CommandLine.arguments.contains("--toast")
            || CommandLine.arguments.contains("--reopen-anchors")
        application.setActivationPolicy(offscreen ? .prohibited : (preview ? .regular : .accessory))
        if CommandLine.arguments.contains("--toast") {
            precondition(!NSApp.isActive && Keychain().isIsolated)
            _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                       object: NSApp, queue: .main) { _ in
                preconditionFailure("Offscreen feedback test activated the application")
            }
        }
        Task { @MainActor in
            do {
                if menuBarPopover {
                    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let model = try AppModel(root: root)
                    precondition(model.keychain.isIsolated && !NSApp.isActive)
                    try await assertMenuBarPopover(model)
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("PASS system actions popover, isActive=false, Keychain.systemOperationCount=0")
                    exit(0)
                }
                if appsAndWindows {
                    try assertApplicationAndWindowShortcuts()
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("PASS app and window shortcuts, system Keychain operations=0")
                    exit(0)
                }
                if editorIME {
                    try await assertEditorIME()
                    assertCompletionLayout()
                    exit(0)
                }
                if CommandLine.arguments.contains("--usage") {
                    try await assertUsage()
                    exit(0)
                }
                if CommandLine.arguments.contains("--reopen-anchors") {
                    assertReopenBackgroundAnchorsOffscreen()
                    exit(0)
                }
                if lazyCommands {
                    try await assertLazyCommandSections()
                    exit(0)
                }
                if commandRows {
                    precondition(Keychain().isIsolated)
                    try await assertCommandRows()
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    exit(0)
                }
                if permissionRows {
                    precondition(!NSApp.isActive && Keychain().isIsolated)
                    try await assertPermissionFollower()
                    try await assertPermissionRefreshRace()
                    try await assertPermissionSnapshot()
                    assertPermissionArtwork()
                    for permission in PermissionSettingsModel.permissions {
                        try await assertPermissionRow(permission)
                    }
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("Feature permission rows, follow and refresh passed isActive=false Keychain.systemOperationCount=0")
                    exit(0)
                }
                if cardInsets {
                    try await assertCardInsets()
                    exit(0)
                }
                if mcpDialogs {
                    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let model = try AppModel(root: root)
                    let window = SettingsEditingWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
                    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                        window.appearance = NSAppearance(named: appearance)
                        try await assertMCPDialogs(model, in: window)
                        precondition(!window.isVisible && !NSApp.isActive)
                    }
                    precondition(Keychain.systemOperationCount == 0 && model.keychain.isIsolated)
                    print("Offscreen MCP dialogs, application identity and credential reissue passed in light and dark")
                    exit(0)
                }
                if dialogSurfaces {
                    precondition(Keychain().isIsolated)
                    try await assertDialogSurfaces()
                    precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
                    exit(0)
                }
                if keywordFocus {
                    try await assertKeywordFocus()
                    try await assertCommandSearchFocus()
                    exit(0)
                }
                if CommandLine.arguments.contains("--backup-info-tooltip") {
                    try await assertBackupInfoTooltip()
                    print("Backup exclusion info tooltip passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--authorization-only") {
                    let parent = NSWindow(contentRect: NSRect(x: 120, y: 180, width: 720, height: 480),
                                          styleMask: [.titled], backing: .buffered, defer: false)
                    parent.orderFront(nil)
                    try await assertStandaloneAuthorizationFlow(parent: parent)
                    try await assertNativeCardDrag(parent: parent)
                    print("Authorization placement, lifecycle and card drag restoration passed")
                    exit(0)
                }
                try await assertModelCheckFailures()
                try await assertModelDiscovery()
                if buttonStates {
                    try await assertSettingsButtonStates()
                    precondition(!NSApp.isActive && Keychain().isIsolated && Keychain.systemOperationCount == 0)
                    print("Settings button state regression passed, system credential operations = 0")
                    exit(0)
                }
                try assertModelProfileCatalog()
                if CommandLine.arguments.contains("--model-check-only") {
                    try await assertModelProfileRows()
                    try await assertModelPicker()
                    precondition(Keychain().isIsolated && Keychain.systemOperationCount == 0)
                    print("Model capability, profile catalog and offscreen row checks passed, system Keychain operations=0")
                    exit(0)
                }
                if CommandLine.arguments.contains("--toast") {
                    precondition(!NSApp.isActive && Keychain().isIsolated)
                    try ToastActionRegression.checkLocalizedRecovery()
                    try await assertSettingsToasts()
                    try await assertDesktopToastAction()
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("Settings toast regression passed, isActive=false, system credential operations = 0")
                    exit(0)
                }
                let root = FileManager.default.temporaryDirectory.appending(path: "Asky-settings-\(UUID())")
                let legacyStore = try LocalStore(root: root)
                if CommandLine.arguments.contains("--plugin-icons") {
                    var samples: [InstalledPlugin] = []
                    for (id, name, icon) in [("custom", "Custom artwork", "icon.png"), ("fallback", "Missing artwork", "missing.png")] {
                        let json = """
                        {"id":"\(id)","name":"\(name)","version":"1","apiVersion":1,"entry":"index.mjs","icon":"\(icon)",
                         "tools":[{"name":"run","description":"Run","effect":"read","confirmation":"never","inputSchema":{"type":"object"}}],
                         "commands":[{"name":"run","title":"Run","tool":"run","mode":"action"}]}
                        """
                        let record = """
                        {"manifest":\(json),"repository":"https://github.com/example/\(id)","commit":"fixture","enabled":false,"configuration":{}}
                        """
                        samples.append(try JSONDecoder().decode(InstalledPlugin.self, from: Data(record.utf8)))
                        let directory = root.appending(path: "plugins/\(id)")
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        if id == "custom" {
                            guard let png = NSImage(named: "Bookmark")?.tiffRepresentation else { fatalError("missing custom icon fixture") }
                            try png.write(to: directory.appending(path: icon))
                        }
                    }
                    legacyStore.setCodableSetting("plugins.installed", samples)
                }
                // Retired custom-website data must never override the built-in registry.
                legacyStore.setCodableSetting("keywords", ["commands": [
                    ["keyword": "go", "name": "Custom", "urlTemplate": "https://example.com"],
                ]])
                let model = try AppModel(root: root)
                if CommandLine.arguments.contains("--command-reset") {
                    try await assertCommandReset(model, root: root)
                    exit(0)
                }
                if CommandLine.arguments.contains("--window-mode") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    precondition(SettingsPreferences().launcherWindowMode == .compact)
                    let legacyEmpty = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
                    precondition(legacyEmpty.launcherWindowMode == .compact)
                    precondition(legacyEmpty.launcherInputSourceID == nil)
                    for term in ["输入法", "输入源", "ABC", "IME"] {
                        precondition(SettingsSearchIndex.search(term, app: model).contains {
                            $0.destination == .tab(.general, highlightID: "general-launcher-input-source")
                        })
                    }
                    let legacyAppearance = try JSONDecoder().decode(SettingsPreferences.self,
                        from: Data(#"{"appearance":"dark","liquidGlass":false,"showDockIcon":true}"#.utf8))
                    precondition(legacyAppearance.launcherWindowMode == .compact)
                    precondition(legacyAppearance.appearance == "dark" && !legacyAppearance.liquidGlass && legacyAppearance.showDockIcon)

                    model.preferences.launcherWindowMode = .expanded
                    let reloaded = try AppModel(root: root)
                    precondition(reloaded.preferences.launcherWindowMode == .expanded)

                    let window = SettingsWindow.make(app: model)
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        model.settingsTab = SettingsPage.general.rawValue
                        window.contentView?.layoutSubtreeIfNeeded()
                        model.preferences.launcherWindowMode = appearance == "light" ? .compact : .expanded
                        window.contentView?.layoutSubtreeIfNeeded()
                    }
                    @MainActor func inputChoice(in view: NSView) -> SettingsChoiceAnchorView? {
                        if let choice = view as? SettingsChoiceAnchorView,
                           choice.itemTitles.first == NSLocalizedString("不切换", comment: "") { return choice }
                        return view.subviews.lazy.compactMap { inputChoice(in: $0) }.first
                    }
                    let sources = KeyboardInputSources.choices()
                    try await Task.sleep(for: .milliseconds(100))
                    window.contentView?.layoutSubtreeIfNeeded()
                    guard let choice = inputChoice(in: window.contentView!) else { fatalError("missing launcher input choice") }
                    precondition(choice.selectedIndex == 0 && Array(choice.itemTitles.dropFirst()) == sources.map { $0.1 })
                    if let first = sources.first {
                        choice.selectItem(at: 1)
                        let saved = try AppModel(root: root)
                        precondition(saved.preferences.launcherInputSourceID == first.0)
                    }
                    model.preferences.launcherInputSourceID = "test.unavailable"
                    try await Task.sleep(for: .milliseconds(100))
                    window.contentView?.layoutSubtreeIfNeeded()
                    guard let missing = inputChoice(in: window.contentView!) else { fatalError("missing launcher input choice") }
                    precondition(missing.itemTitles[missing.selectedIndex] == NSLocalizedString("不可用", comment: ""))
                    missing.selectItem(at: 0)
                    precondition(model.preferences.launcherInputSourceID == nil)
                    print("Window mode, launcher input source, legacy decode, and General UI layout passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--app-dialogs") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    try await assertClearHistoryDialog(model)
                    try await assertModelProfileDeleteDialog(model)
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("PASS isActive=false, system credential operations=0")
                    exit(0)
                }
                if CommandLine.arguments.contains("--model-delete-dialog") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    try await assertModelProfileDeleteDialog(model)
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("PASS isActive=false, system credential operations=0")
                    exit(0)
                }
                if CommandLine.arguments.contains("--outside-click") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    try await assertOutsideClickDismissal(model)
                    exit(0)
                }
                if CommandLine.arguments.contains("--architecture") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    precondition(model.keychain.isIsolated)
                    try await assertSettingsArchitecture(model)
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                    print("PASS Settings architecture, isActive=false, Keychain.systemOperationCount=0")
                    exit(0)
                }
                if CommandLine.arguments.contains("--module-title-collapse") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    precondition(model.keychain.isIsolated)
                    try await assertModuleTitleCollapse(model)
                    precondition(Keychain.systemOperationCount == 0)
                    print("Settings module title collapse regression passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--subpage-stack") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    try await assertSubpageStackTransitions(model)
                    exit(0)
                }
                if CommandLine.arguments.contains("--choice-menu") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    let window = SettingsWindow.make(app: model)
                    let presentation = WindowPresentation()
                    presentation.show(window)
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    try await Task.sleep(for: .milliseconds(350))

                    @MainActor func findPopUp(in view: NSView) -> NSPopUpButton? {
                        if let button = view as? NSPopUpButton { return button }
                        return view.subviews.lazy.compactMap { findPopUp(in: $0) }.first
                    }
                    @MainActor func findChoice(titles: [String], in view: NSView) -> SettingsChoiceAnchorView? {
                        if let anchor = view as? SettingsChoiceAnchorView, anchor.itemTitles == titles { return anchor }
                        return view.subviews.lazy.compactMap { findChoice(titles: titles, in: $0) }.first
                    }
                    @MainActor func firstChoice(in view: NSView) -> SettingsChoiceAnchorView? {
                        if let anchor = view as? SettingsChoiceAnchorView { return anchor }
                        return view.subviews.lazy.compactMap { firstChoice(in: $0) }.first
                    }
                    @MainActor func captureWindow(_ name: String) throws {
                        window.contentView?.layoutSubtreeIfNeeded()
                        let rect = window.frame
                        let screenHeight = NSScreen.screens.first?.frame.maxY ?? 900
                        let capture = Process()
                        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                        capture.arguments = [
                            "-x", "-R",
                            "\(Int(rect.minX)),\(Int(screenHeight - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))",
                            "build/\(name).png"
                        ]
                        try capture.run()
                        capture.waitUntilExit()
                        if capture.terminationStatus != 0 {
                            let view = window.contentView!
                            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("capture") }
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/\(name).png"))
                        }
                    }

                    let styleLabels = ["亲和", "严谨"].map { NSLocalizedString($0, comment: "") }
                    let themeLabels = ["跟随系统", "浅色", "深色"].map { NSLocalizedString($0, comment: "") }

                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        model.settingsTab = SettingsPage.data.rawValue
                        try await Task.sleep(for: .milliseconds(450))
                        precondition(findPopUp(in: window.contentView!) == nil, "SettingsChoice must not render NSPopUpButton")

                        let styleChoice = findChoice(titles: styleLabels, in: window.contentView!)!
                        precondition(styleChoice.selectedIndex == 0)
                        try captureWindow("settings-choice-data-closed-\(appearance)")

                        styleChoice.openMenu()
                        try await Task.sleep(for: .milliseconds(440))
                        guard let overlay = SettingsChoicePresenter.shared.activeOverlay else {
                            fatalError("Opening SettingsChoice must mount SettingsChoiceOverlay")
                        }
                        precondition(overlay.superview === window.contentView, "Overlay must mount directly on window.contentView")
                        precondition(overlay.model.isExpanded, "Overlay must transition to expanded state")
                        let menu = overlay.model.placement.menuRect
                        let anchor = overlay.model.triggerRect
                        precondition(!menu.intersects(anchor) && (menu.minY == anchor.maxY + 6 || menu.maxY == anchor.minY - 6))
                        precondition(styleChoice.isMenuOpen, "In-place trigger must report open state")
                        try captureWindow("settings-choice-data-open-\(appearance)")

                        overlay.model.onSelect(1)
                        try await Task.sleep(for: .milliseconds(450))
                        precondition(model.settings.agentPromptStyle == .rigorous)
                        precondition(SettingsChoicePresenter.shared.activeOverlay == nil, "Selecting an option must tear down overlay after closing animation")
                        precondition(!styleChoice.isMenuOpen, "In-place trigger must restore after closing animation")

                        // Reset back to friendly via open + dismiss verification
                        styleChoice.openMenu()
                        try await Task.sleep(for: .milliseconds(440))
                        precondition(SettingsChoicePresenter.shared.activeOverlay != nil)
                        styleChoice.closeMenu()
                        try await Task.sleep(for: .milliseconds(450))
                        precondition(SettingsChoicePresenter.shared.activeOverlay == nil, "Closing menu must remove overlay")
                        model.settings.agentPromptStyle = .friendly

                        // General page (Appearance + Language)
                        model.settingsTab = SettingsPage.general.rawValue
                        try await Task.sleep(for: .milliseconds(400))
                        precondition(findPopUp(in: window.contentView!) == nil)
                        let themeChoice = findChoice(titles: themeLabels, in: window.contentView!)!
                        themeChoice.openMenu()
                        try await Task.sleep(for: .milliseconds(440))
                        precondition(SettingsChoicePresenter.shared.activeOverlay?.model.isExpanded == true)
                        try captureWindow("settings-choice-general-open-\(appearance)")
                        themeChoice.closeMenu()
                        try await Task.sleep(for: .milliseconds(450))

                        // Terminal page (icons in trigger & menu)
                        model.settingsTab = SettingsPage.terminal.rawValue
                        try await Task.sleep(for: .milliseconds(400))
                        precondition(findPopUp(in: window.contentView!) == nil)
                        if let terminalChoice = firstChoice(in: window.contentView!) {
                            terminalChoice.openMenu()
                            try await Task.sleep(for: .milliseconds(440))
                            precondition(SettingsChoicePresenter.shared.activeOverlay?.model.isExpanded == true)
                            try captureWindow("settings-choice-terminal-open-\(appearance)")
                            terminalChoice.closeMenu()
                            try await Task.sleep(for: .milliseconds(450))
                        }

                        // Calculator page (searchable timezone + currency menus)
                        model.settingsTab = SettingsTab.calculator.rawValue
                        try await Task.sleep(for: .milliseconds(450))
                        @MainActor func allChoices(in view: NSView) -> [SettingsChoiceAnchorView] {
                            var result: [SettingsChoiceAnchorView] = []
                            if let anchor = view as? SettingsChoiceAnchorView { result.append(anchor) }
                            for sub in view.subviews { result.append(contentsOf: allChoices(in: sub)) }
                            return result
                        }
                        let searchChoices = allChoices(in: window.contentView!)
                        guard let tzChoice = searchChoices.first(where: { $0.itemTitles.count == TimeZonePresentation.presets.count }),
                              let currencyChoice = searchChoices.first(where: { $0.itemTitles.count == CurrencyPresentation.allCodes.count }) else {
                            fatalError("Expected timezone and currency SettingsChoice controls on Calculator page")
                        }

                        // Timezone searchable menu
                        tzChoice.openMenu()
                        try await Task.sleep(for: .milliseconds(360))
                        guard let tzOverlay = SettingsChoicePresenter.shared.activeOverlay else {
                            fatalError("Opening timezone SettingsChoice must mount overlay")
                        }
                        precondition(tzOverlay.model.searchable, "Timezone choice menu must be searchable")
                        precondition(tzOverlay.model.filteredOptions.count == TimeZonePresentation.presets.count)
                        try captureWindow("settings-choice-timezone-open-\(appearance)")

                        @MainActor func findScrollView(in view: NSView) -> NSScrollView? {
                            if let scroll = view as? NSScrollView { return scroll }
                            for sub in view.subviews {
                                if let found = findScrollView(in: sub) { return found }
                            }
                            return nil
                        }

                        // Scroll timezone list to bottom, then search "芝加哥"
                        guard let tzScrollView = findScrollView(in: tzOverlay),
                              let tzDocView = tzScrollView.documentView else {
                            fatalError("Timezone searchable menu must contain an NSScrollView")
                        }
                        let maxScrollY = max(0, tzDocView.bounds.height - tzScrollView.contentView.bounds.height)
                        precondition(maxScrollY > 100, "Timezone list must be scrollable to test scroll-then-search")
                        tzScrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
                        tzScrollView.reflectScrolledClipView(tzScrollView.contentView)
                        try await Task.sleep(for: .milliseconds(120))

                        let revisionBeforeSearch = tzOverlay.model.filteredListRevision
                        tzOverlay.model.searchQuery = "芝加哥"
                        try await Task.sleep(for: .milliseconds(180))
                        precondition(tzOverlay.model.filteredOptions.count == 1, "Timezone search for 芝加哥 must narrow to Chicago")
                        precondition(tzOverlay.model.filteredListRevision > revisionBeforeSearch,
                                     "Changing search query must advance filteredListRevision to reset ScrollView state")
                        try captureWindow("settings-choice-timezone-scroll-search-\(appearance)")
                        guard let postSearchScroll = findScrollView(in: tzOverlay),
                              let postSearchDoc = postSearchScroll.documentView else {
                            fatalError("Filtered timezone list must contain an NSScrollView")
                        }
                        precondition(postSearchScroll !== tzScrollView,
                                     "Filtering must mount a fresh NSScrollView so stale scroll/LazyVStack state cannot hide rows")
                        precondition(postSearchScroll.contentView.bounds.origin.y <= 1,
                                     "Searching after scrolling must reset scroll origin to top (got \(postSearchScroll.contentView.bounds.origin.y))")
                        precondition(postSearchDoc.bounds.height >= SettingsChoiceLayout.rowHeight,
                                     "Filtered timezone document must contain at least one row height")

                        tzOverlay.model.searchQuery = "tokyo"
                        try await Task.sleep(for: .milliseconds(120))
                        precondition(tzOverlay.model.filteredOptions.count == 1, "Timezone search by English identifier must narrow to Tokyo")
                        tzChoice.closeMenu()
                        try await Task.sleep(for: .milliseconds(320))

                        // Currency searchable menu (160+ items: scroll to bottom, then filter)
                        currencyChoice.openMenu()
                        try await Task.sleep(for: .milliseconds(360))
                        guard let currencyOverlay = SettingsChoicePresenter.shared.activeOverlay else {
                            fatalError("Opening currency SettingsChoice must mount overlay")
                        }
                        precondition(currencyOverlay.model.searchable, "Currency choice menu must be searchable")
                        precondition(currencyOverlay.model.filteredOptions.count == CurrencyPresentation.allCodes.count)
                        try captureWindow("settings-choice-currency-open-\(appearance)")

                        guard let currencyScroll = findScrollView(in: currencyOverlay),
                              let currencyDoc = currencyScroll.documentView else {
                            fatalError("Currency searchable menu must contain an NSScrollView")
                        }
                        let currencyMaxY = max(0, currencyDoc.bounds.height - currencyScroll.contentView.bounds.height)
                        precondition(currencyMaxY > 500, "Currency list must be deeply scrollable")
                        currencyScroll.contentView.scroll(to: NSPoint(x: 0, y: currencyMaxY))
                        currencyScroll.reflectScrolledClipView(currencyScroll.contentView)
                        try await Task.sleep(for: .milliseconds(120))

                        // Broad query (> 40 matches, still uses LazyVStack) after scrolling to bottom
                        currencyOverlay.model.searchQuery = "a"
                        try await Task.sleep(for: .milliseconds(150))
                        try captureWindow("settings-choice-currency-broad-search-\(appearance)")
                        guard let broadScroll = findScrollView(in: currencyOverlay) else {
                            fatalError("Broad currency search must contain an NSScrollView")
                        }
                        precondition(broadScroll !== currencyScroll,
                                     "Broad currency search must mount a fresh NSScrollView")
                        precondition(broadScroll.contentView.bounds.origin.y <= 1,
                                     "Broad search after scrolling currency list must reset to top")

                        currencyOverlay.model.searchQuery = "USD"
                        try await Task.sleep(for: .milliseconds(150))
                        precondition(currencyOverlay.model.filteredOptions.count >= 1)
                        precondition(currencyOverlay.model.filteredOptions.contains(where: { $0.title.contains("USD") }))
                        try captureWindow("settings-choice-currency-search-\(appearance)")
                        guard let usdScroll = findScrollView(in: currencyOverlay) else {
                            fatalError("Narrow currency search must contain an NSScrollView")
                        }
                        precondition(usdScroll.contentView.bounds.origin.y <= 1,
                                     "Narrow currency search after scrolling must reset to top")

                        currencyOverlay.model.searchQuery = "zzzz-nonexistent-currency"
                        try await Task.sleep(for: .milliseconds(100))
                        precondition(currencyOverlay.model.filteredOptions.isEmpty, "Non-matching query must yield empty results")

                        currencyOverlay.model.searchQuery = "JPY"
                        try await Task.sleep(for: .milliseconds(100))
                        currencyOverlay.model.moveHighlight(delta: 0)
                        if let targetID = currencyOverlay.model.activeSelectionID {
                            currencyOverlay.model.onSelect(targetID)
                        }
                        try await Task.sleep(for: .milliseconds(380))
                        precondition(model.preferences.defaultCurrencyCode == "JPY", "Selecting filtered currency must persist JPY")
                        precondition(SettingsChoicePresenter.shared.activeOverlay == nil)
                        model.preferences.defaultCurrencyCode = CurrencyPresentation.defaultCode
                    }

                    print("Settings choice menu: anchored glass overlay, zero NSPopUpButton, selection, close and light/dark renders passed")
                    window.close()
                    exit(0)
                }
                if CommandLine.arguments.contains("--agent-prompt") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    precondition(SettingsPage.data.title == NSLocalizedString("智能体", comment: ""))
                    precondition(SettingsPage.model.iconAsset == "Settings-model")
                    precondition(SettingsPage.data.iconAsset == "Settings-data")
                    precondition(SettingsPage.sources.iconAsset == "Settings-sources")
                    precondition(SettingsPage.mcp.iconAsset == "Settings-mcp")
                    for page in [SettingsPage.model, .data, .sources, .mcp] {
                        precondition(NSImage(named: page.iconAsset) != nil, "Missing settings icon asset: \(page.iconAsset)")
                    }
                    precondition(model.settings.agentPromptStyle == .friendly)
                    precondition(model.settings.agentCustomInstructions == nil)
                    precondition(!model.settings.hasCustomAgentInstructions)
                    precondition(model.settings.agentPromptConfiguration == .default)

                    // Legacy v0.3.9 settings with old agentSystemPrompt preserve the text for manual copy without auto-enabling it.
                    let legacyPromptText = "旧版虚构自定义提示词：请用简洁要点回复。"
                    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model.settings)) as! [String: Any]
                    legacy["agentSystemPrompt"] = legacyPromptText
                    legacy["agentPromptStyleID"] = "unknown-future-style"
                    legacy["clipboardEnabled"] = false
                    let legacyData = try JSONSerialization.data(withJSONObject: legacy)
                    let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: legacyData)
                    precondition(decodedLegacy.agentPromptStyle == .friendly)
                    precondition(decodedLegacy.agentCustomInstructions == nil)
                    precondition(!decodedLegacy.hasCustomAgentInstructions)
                    precondition(decodedLegacy.agentPromptConfiguration == .default)
                    precondition(decodedLegacy.preservedLegacySystemPrompt == legacyPromptText)
                    precondition(!decodedLegacy.clipboardEnabled)

                    // Simulate upgrade: save v0.3.9 JSON, reload, modify an unrelated setting, and confirm legacy text survives.
                    let upgradeRoot = FileManager.default.temporaryDirectory.appending(path: "asky-legacy-upgrade-\(UUID().uuidString)")
                    defer { try? FileManager.default.removeItem(at: upgradeRoot) }
                    do {
                        let legacyStore = try LocalStore(root: upgradeRoot)
                        legacyStore.setSetting(AppSettings.key, String(decoding: legacyData, as: UTF8.self))
                    }
                    let upgraded = try AppModel(root: upgradeRoot)
                    precondition(upgraded.settings.preservedLegacySystemPrompt == legacyPromptText)
                    precondition(upgraded.settings.agentCustomInstructions == nil)
                    precondition(upgraded.settings.agentPromptConfiguration == .default)
                    upgraded.settings.clipboardEnabled = true
                    upgraded.settings.agentPromptStyle = .rigorous
                    let afterUnrelatedEdit = try AppModel(root: upgradeRoot)
                    precondition(afterUnrelatedEdit.settings.clipboardEnabled)
                    precondition(afterUnrelatedEdit.settings.agentPromptStyle == .rigorous)
                    precondition(afterUnrelatedEdit.settings.agentCustomInstructions == nil)
                    precondition(afterUnrelatedEdit.settings.agentPromptConfiguration == AgentPromptConfiguration(style: .rigorous, customInstructions: nil))
                    precondition(afterUnrelatedEdit.settings.preservedLegacySystemPrompt == legacyPromptText)

                    model.settingsTab = SettingsPage.data.rawValue
                    let window = SettingsWindow.make(app: model)
                    let presentation = WindowPresentation()
                    presentation.show(window)
                    try await Task.sleep(for: .milliseconds(350))

                    @MainActor func allButtons(in view: NSView) -> [NSButton] {
                        var result: [NSButton] = []
                        if let button = view as? NSButton { result.append(button) }
                        for child in view.subviews { result += allButtons(in: child) }
                        return result
                    }
                    @MainActor func button(titled title: String, in view: NSView) -> NSButton? {
                        allButtons(in: view).first { $0.title == title }
                    }
                    let styleLabels = ["亲和", "严谨"].map { NSLocalizedString($0, comment: "") }
                    @MainActor func styleChoice(in view: NSView) -> SettingsChoiceAnchorView? {
                        if let choice = view as? SettingsChoiceAnchorView, choice.itemTitles == styleLabels {
                            return choice
                        }
                        return view.subviews.lazy.compactMap { styleChoice(in: $0) }.first
                    }
                    @MainActor func customEditor(in view: NSView) -> NSTextView? {
                        if let textView = view as? NSTextView,
                           textView.accessibilityIdentifier() == "agentCustomInstructionsEditor" {
                            return textView
                        }
                        return view.subviews.lazy.compactMap { customEditor(in: $0) }.first
                    }
                    @MainActor func capture(_ name: String) throws {
                        window.contentView?.layoutSubtreeIfNeeded()
                        let view = window.contentView!
                        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("capture") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/\(name).png"))
                    }

                    // No raw system prompt edit/collapse button; custom prompt editor starts empty.
                    precondition(button(titled: NSLocalizedString("编辑", comment: ""), in: window.contentView!) == nil,
                                 "Legacy raw system prompt edit button must not appear")
                    let choice = styleChoice(in: window.contentView!)!
                    precondition(choice.selectedIndex == 0)
                    let editor = customEditor(in: window.contentView!)!
                    precondition(editor.string.isEmpty, "Custom prompt editor must start empty and never leak built-in prompt")
                    if let host = editor.enclosingScrollView {
                        precondition(!host.hasVerticalScroller, "Custom prompt editor must not show its own scroller")
                    }
                    let saveButton = button(titled: NSLocalizedString("保存", comment: ""), in: window.contentView!)!
                    precondition(!saveButton.isEnabled, "Save must start disabled when unchanged")
                    precondition(button(titled: NSLocalizedString("清空", comment: ""), in: window.contentView!) == nil,
                                 "Clear must be hidden when empty")

                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(300))
                        try capture("settings-agent-personalization-\(appearance)")
                    }
                    model.preferences.appearance = "light"
                    try await Task.sleep(for: .milliseconds(250))

                    // Switch style to 严谨 and verify persistence.
                    choice.selectItem(at: 1)
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(model.settings.agentPromptStyle == .rigorous)
                    let reloadedStyle = try AppModel(root: root)
                    precondition(reloadedStyle.settings.agentPromptStyle == .rigorous)

                    // Whitespace-only input keeps Save disabled.
                    editor.string = "   \n  "
                    editor.didChangeText()
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(!button(titled: NSLocalizedString("保存", comment: ""), in: window.contentView!)!.isEnabled)

                    // Save custom instructions and verify persistence alongside rigorous style.
                    let customPrompt = "叫我 Alex；技术问题优先给 Swift 示例；回答尽量简短。"
                    editor.string = customPrompt
                    editor.didChangeText()
                    try await Task.sleep(for: .milliseconds(150))
                    let activeSave = button(titled: NSLocalizedString("保存", comment: ""), in: window.contentView!)!
                    precondition(activeSave.isEnabled)
                    _ = activeSave.sendAction(activeSave.action, to: activeSave.target)
                    try await Task.sleep(for: .milliseconds(200))
                    precondition(model.settings.agentCustomInstructions == customPrompt)
                    precondition(model.settings.hasCustomAgentInstructions)
                    let reloaded = try AppModel(root: root)
                    precondition(reloaded.settings.agentPromptStyle == .rigorous)
                    precondition(reloaded.settings.agentCustomInstructions == customPrompt)
                    precondition(reloaded.settings.agentPromptConfiguration == AgentPromptConfiguration(style: .rigorous, customInstructions: customPrompt))

                    try capture("settings-agent-personalization-filled-light")

                    // Clear removes custom instructions and persists.
                    let clearButton = button(titled: NSLocalizedString("清空", comment: ""), in: window.contentView!)!
                    _ = clearButton.sendAction(clearButton.action, to: clearButton.target)
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(model.settings.agentCustomInstructions == nil)
                    precondition(!model.settings.hasCustomAgentInstructions)
                    precondition(editor.string.isEmpty)
                    let reloadedCleared = try AppModel(root: root)
                    precondition(reloadedCleared.settings.agentCustomInstructions == nil)

                    // Legacy prompt UI: copy button copies preserved text to pasteboard, and remove clears it.
                    model.settings.agentSystemPrompt = legacyPromptText
                    try await Task.sleep(for: .milliseconds(250))
                    try capture("settings-agent-personalization-legacy-light")
                    let copyLegacyButton = button(titled: NSLocalizedString("复制旧文本", comment: ""), in: window.contentView!)!
                    _ = copyLegacyButton.sendAction(copyLegacyButton.action, to: copyLegacyButton.target)
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(NSPasteboard.general.string(forType: .string) == legacyPromptText,
                                 "Copy legacy text button must copy exact v0.3.9 prompt")
                    let removeLegacyButton = button(titled: NSLocalizedString("移除旧文本", comment: ""), in: window.contentView!)!
                    _ = removeLegacyButton.sendAction(removeLegacyButton.action, to: removeLegacyButton.target)
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(model.settings.preservedLegacySystemPrompt == nil)
                    let reloadedRemoved = try AppModel(root: root)
                    precondition(reloadedRemoved.settings.preservedLegacySystemPrompt == nil)

                    print("Agent personalization settings: friendly/rigorous style, empty custom prompt, legacy upgrade preservation/copy/remove, persistence and clear passed")
                    window.close()
                    exit(0)
                }
                if CommandLine.arguments.contains("--conversation-retention") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    precondition(model.settings.conversationRetention == .thirtyDays)
                    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model.settings)) as! [String: Any]
                    legacy.removeValue(forKey: "conversationRetentionDays")
                    legacy["clipboardEnabled"] = false
                    let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
                    precondition(decoded.conversationRetention == .thirtyDays && !decoded.clipboardEnabled)
                    var invalid = decoded
                    invalid.conversationRetentionDays = 999
                    precondition(invalid.conversationRetention == .thirtyDays)
                    try model.memory.ensureExists()
                    let memoryBefore = try Data(contentsOf: model.memory.indexURL)
                    let chat = AgentModel(app: model)
                    model.settingsTab = SettingsPage.data.rawValue
                    let window = SettingsWindow.make(app: model)
                    let presentation = WindowPresentation()
                    presentation.show(window)
                    let labels = ["7 天", "30 天", "90 天", "永久"].map { NSLocalizedString($0, comment: "") }
                    @MainActor func choiceControl(in view: NSView) -> SettingsChoiceAnchorView? {
                        if let control = view as? SettingsChoiceAnchorView, control.itemTitles == labels { return control }
                        return view.subviews.lazy.compactMap { choiceControl(in: $0) }.first
                    }
                    try await Task.sleep(for: .milliseconds(350))
                    let choice = choiceControl(in: window.contentView!)!
                    precondition(choice.selectedIndex == 1)
                    choice.selectItem(at: 2)
                    try await Task.sleep(for: .milliseconds(100))
                    precondition(model.settings.conversationRetention == .ninetyDays)
                    let old = Date().addingTimeInterval(-40 * 86400)
                    let cid = try ConversationStore(model.store).create(title: "Retained conversation", now: old)
                    try ConversationStore(model.store).append(conversationID: cid, role: "user", text: "历史正文", now: old)
                    await chat.open(cid)
                    precondition(!chat.items.isEmpty)
                    await model.maintainConversationHistory()
                    precondition(ConversationStore(model.store).list(limit: 10).contains { $0.id == cid })
                    choice.selectItem(at: 0)
                    try await Task.sleep(for: .milliseconds(150))
                    await model.maintainConversationHistory()
                    precondition(model.settings.conversationRetention == .sevenDays)
                    precondition(ConversationStore(model.store).list(limit: 10).isEmpty)
                    precondition(chat.conversationID == nil && chat.items.isEmpty)
                    let manualID = try ConversationStore(model.store).create(title: "Manual deletion")
                    await chat.open(manualID)
                    chat.delete(manualID)
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(chat.conversationID == nil && ConversationStore(model.store).list(limit: 10).isEmpty)
                    let memoryAfter = try Data(contentsOf: model.memory.indexURL)
                    precondition(memoryAfter == memoryBefore)
                    let reopened = try AppModel(root: root)
                    precondition(reopened.settings.conversationRetention == .sevenDays)
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(300))
                        choice.scrollToVisible(choice.bounds)
                        window.contentView?.layoutSubtreeIfNeeded()
                        let view = window.contentView!
                        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("capture") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/settings-conversation-history-\(appearance).png"))
                    }
                    choice.selectItem(at: 3)
                    try await Task.sleep(for: .milliseconds(100))
                    precondition(model.settings.conversationRetention == .forever)
                    print("Conversation retention settings: native choices, legacy defaults, persistence, immediate cleanup and unchanged memory passed")
                    window.close()
                    exit(0)
                }
                if CommandLine.arguments.contains("--settings-chrome") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    model.settingsTab = "keywords"
                    let window = SettingsWindow.make(app: model)
                    window.isReleasedWhenClosed = false
                    let presentation = WindowPresentation()
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        presentation.show(window)
                        try await Task.sleep(for: .milliseconds(400))
                        try await assertSettingsChrome(window, appearance: appearance)
                    }
                    print("Settings chrome: native 28pt buttons, input alignment and key-window transitions passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--command-layout") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    model.settingsTab = "keywords"
                    let window = SettingsWindow.make(app: model)
                    window.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(400))
                    try await assertCommandTabsAndGlobalSearch(window, model: model)
                    exit(0)
                }
                if CommandLine.arguments.contains("--settings-focus") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    model.settingsTab = "keywords"
                    let window = SettingsWindow.make(app: model)
                    window.makeKeyAndOrderFront(nil)
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(400))
                        window.contentView?.layoutSubtreeIfNeeded()
                        assertSettingsClickOutsideEndsEditing(window)
                        guard let view = window.contentView,
                              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                            fatalError("missing settings focus view")
                        }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(
                            to: URL(filePath: "build/settings-focus-\(appearance).png"))
                    }
                    exit(0)
                }
                if CommandLine.arguments.contains("--clipboard-retention") {
                    defer { try? FileManager.default.removeItem(at: root) }
                    precondition(model.settings.clipboardRetention == .threeDays)
                    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model.settings)) as! [String: Any]
                    legacy.removeValue(forKey: "clipboardRetentionHours")
                    legacy["clipboardEnabled"] = false
                    let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
                    precondition(decoded.clipboardRetention == .threeDays && !decoded.clipboardEnabled)
                    var invalid = decoded
                    invalid.clipboardRetentionHours = 99
                    precondition(invalid.clipboardRetention == .threeDays)
                    model.settingsTab = SettingsPage.clipboard.rawValue
                    let window = SettingsWindow.make(app: model)
                    let presentation = WindowPresentation()
                    presentation.show(window)
                    @MainActor func retentionChoice(in view: NSView) -> SettingsChoiceAnchorView? {
                        if let control = view as? SettingsChoiceAnchorView, control.itemTitles.count == 5 { return control }
                        return view.subviews.lazy.compactMap { retentionChoice(in: $0) }.first
                    }
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(300))
                        let choice = retentionChoice(in: window.contentView!)!
                        precondition(choice.itemTitles == ["8 小时", "1 天", "3 天", "7 天", "30 天"].map { NSLocalizedString($0, comment: "") })
                        for (index, retention) in ClipboardRetention.allCases.enumerated() {
                            choice.selectItem(at: index)
                            try await Task.sleep(for: .milliseconds(50))
                            precondition(model.settings.clipboardRetention == retention)
                            let reloaded = try AppModel(root: root)
                            precondition(reloaded.settings.clipboardRetention == retention)
                            precondition(model.clipboardStore.retentionInterval == retention.interval)
                        }
                        choice.selectItem(at: 2)
                        try await Task.sleep(for: .milliseconds(100))
                        let view = window.contentView!
                        view.layoutSubtreeIfNeeded()
                        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(
                            to: URL(filePath: "build/clipboard-retention-\(appearance).png"))
                    }
                    model.settings.clipboardRetention = .thirtyDays
                    let recent = ClipboardItem(kind: .text, text: "retention recent", byteSize: 1, contentHash: "recent",
                                               createdAt: Date().addingTimeInterval(-3600))
                    let old = ClipboardItem(kind: .text, text: "retention old", byteSize: 1, pinned: true, contentHash: "old",
                                            createdAt: Date().addingTimeInterval(-86400))
                    try model.clipboardStore.insert(recent)
                    try model.clipboardStore.insert(old)
                    model.settings.clipboardRetention = .eightHours
                    precondition(model.clipboardStore.recent(limit: 10).map(\.id) == [recent.id])
                    let monitor = ClipboardMonitor(app: model)
                    monitor.start()
                    try model.clipboardStore.insert(ClipboardItem(kind: .text, text: "periodic expired", byteSize: 1,
                        contentHash: "expired", createdAt: Date().addingTimeInterval(-9 * 3600)))
                    try await Task.sleep(for: .milliseconds(1500))
                    monitor.stop()
                    precondition(model.clipboardStore.recent(limit: 10).map(\.id) == [recent.id])
                    print("PASS: five retention choices, 3-day default, legacy/invalid settings, persistence, shortening cleanup and idle monitor cleanup; light/dark UI captured")
                    exit(0)
                }
                if CommandLine.arguments.contains("--general-defaults") {
                    precondition(model.preferences.showMenuBarIcon && !model.preferences.showDockIcon)
                    precondition(model.preferences.appearance == "system" && model.preferences.language == .system)
                    precondition(model.preferences.liquidGlass && !model.preferences.hasInitializedLoginItem)
                    enum RegistrationFailure: Error { case denied }
                    do {
                        try model.initializeLaunchAtLogin { throw RegistrationFailure.denied }
                        preconditionFailure("Registration failure must propagate")
                    } catch RegistrationFailure.denied {}
                    precondition(!model.preferences.hasInitializedLoginItem)
                    var registrations = 0
                    try model.initializeLaunchAtLogin { registrations += 1 }
                    try model.initializeLaunchAtLogin { registrations += 1 }
                    let relaunched = try AppModel(root: root)
                    try relaunched.initializeLaunchAtLogin { registrations += 1 }
                    precondition(registrations == 1 && relaunched.preferences.hasInitializedLoginItem)
                    let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data(
                        #"{"showMenuBarIcon":false,"showDockIcon":true,"appearance":"dark","language":"en"}"#.utf8))
                    precondition(legacy.hasInitializedLoginItem && !legacy.showMenuBarIcon && legacy.showDockIcon)
                    precondition(legacy.appearance == "dark" && legacy.language == .english)
                    model.preferences = legacy
                    try model.initializeLaunchAtLogin { registrations += 1 }
                    precondition(registrations == 1)
                    print("General defaults: fresh install, one-time registration, retry, relaunch and legacy preferences passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--dock-only") {
                    let legacy = try JSONDecoder().decode(SettingsPreferences.self,
                        from: Data(#"{"appearance":"dark","showMenuBarIcon":false}"#.utf8))
                    precondition(!legacy.showDockIcon && legacy.appearance == "dark" && !legacy.showMenuBarIcon)
                    precondition(!model.preferences.showDockIcon)
                    let dock = DockVisibilityController()
                    model.onDockIconVisibilityChange = { dock.showDockIcon = $0 }
                    dock.showDockIcon = model.preferences.showDockIcon
                    precondition(application.activationPolicy() == .accessory)
                    let window = SettingsWindow.make(app: model)
                    window.isReleasedWhenClosed = false
                    let presentation = WindowPresentation()
                    @MainActor func openAndCheckFocus() async throws {
                        precondition(!window.isVisible, "Exercise opening a hidden settings window")
                        let observer = NotificationCenter.default.addObserver(
                            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
                        ) { _ in
                            MainActor.assumeIsolated {
                                precondition(window.alphaValue == 0, "Settings must acquire focus before being revealed")
                            }
                        }
                        defer { NotificationCenter.default.removeObserver(observer) }
                        presentation.show(window)
                        precondition(window.alphaValue == 0 || (application.isActive && window.isKeyWindow))
                        for _ in 0..<50 where !window.isKeyWindow || window.alphaValue == 0 {
                            try await Task.sleep(for: .milliseconds(20))
                        }
                        precondition(application.isActive && window.isKeyWindow && window.alphaValue == 1)
                    }
                    application.deactivate()
                    for _ in 0..<50 where application.isActive {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    precondition(!application.isActive, "Exercise the first open from the background")
                    try await openAndCheckFocus()
                    precondition(application.activationPolicy() == .accessory)
                    precondition(window.isVisible && window.isKeyWindow)
                    if let view = window.contentView,
                       let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])?.write(
                            to: URL(fileURLWithPath: "build/dock-settings.png"))
                    }
                    model.preferences.showDockIcon = true
                    let enabled = try AppModel(root: root).preferences.showDockIcon
                    precondition(enabled)
                    window.close()
                    precondition(application.activationPolicy() == .regular)
                    try await openAndCheckFocus()
                    precondition(application.activationPolicy() == .regular)
                    precondition(window.isVisible && window.isKeyWindow)
                    model.preferences.showDockIcon = false
                    precondition(application.activationPolicy() == .accessory)
                    presentation.show(window)
                    try await Task.sleep(for: .milliseconds(600))
                    precondition(window.isVisible && window.isKeyWindow)
                    precondition(application.activationPolicy() == .accessory)
                    window.close()
                    precondition(application.activationPolicy() == .accessory)
                    let disabled = try AppModel(root: root).preferences.showDockIcon
                    precondition(!disabled)
                    // Simulate launch with the saved enabled preference and no windows.
                    model.preferences.showDockIcon = true
                    let relaunched = DockVisibilityController()
                    relaunched.showDockIcon = try AppModel(root: root).preferences.showDockIcon
                    precondition(application.activationPolicy() == .regular)
                    print("Dock visibility: legacy defaults, persistence, live changes with settings open, settings focus, window close and relaunch passed")
                    exit(0)
                }
                guard model.keywords.commands.map(\.keyword) == ["go", "chat", "dy", "tb", "jd", "bl", "gh", "x"],
                      model.keywords.match("go hello")?.0.urlTemplate.contains("google.com") == true,
                      model.keywords.match("chat hello")?.0.url(for: "hello")?.host == "chatgpt.com",
                      SettingsPage.allCases.contains(.keywords),
                      SettingsPage.resolve("keywords") == .keywords else {
                    fatalError("legacy settings changed fixed presets or command settings are missing")
                }
                let legacyCommands = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
                let defaults: Set<String> = ["ds", "yt", "bd", "hb", "zh", "xhs", "wb"]
                precondition(SettingsPreferences().disabledBuiltInCommands == defaults)
                precondition(legacyCommands.disabledBuiltInCommands == defaults)
                precondition(SettingsPreferences().disabledSearchCommands.isEmpty)
                precondition(legacyCommands.disabledSearchCommands.isEmpty)
                precondition(SettingsPreferences().launcherWindowMode == .compact)
                precondition(legacyCommands.launcherWindowMode == .compact)
                let legacyAppearance = try JSONDecoder().decode(SettingsPreferences.self,
                    from: Data(#"{"appearance":"dark","liquidGlass":false,"showDockIcon":true}"#.utf8))
                precondition(legacyAppearance.launcherWindowMode == .compact)
                precondition(legacyAppearance.appearance == "dark" && !legacyAppearance.liquidGlass && legacyAppearance.showDockIcon)
                model.preferences.launcherWindowMode = .expanded
                let reloadedWindowMode = try AppModel(root: root)
                precondition(reloadedWindowMode.preferences.launcherWindowMode == .expanded)
                model.preferences.launcherWindowMode = .compact
                let disabledTabCommand = try JSONDecoder().decode(SettingsPreferences.self,
                    from: Data(#"{"disabledSearchCommands":["tabs"]}"#.utf8))
                precondition(disabledTabCommand.disabledSearchCommands == ["tabs"])
                // Issue #219: retired display search commands hand their bindings to the canonical window commands.
                var retiredDisplay = SettingsPreferences()
                let displayHotKey = LauncherActionShortcut(code: 33, modifiers: 6656, label: "⌃⌥⇧ [")
                retiredDisplay.commandKeywords = ["windowPreviousDisplay": "pd", "windowNextDisplay": "next"]
                retiredDisplay.searchCommandHotKeys = ["windowPreviousDisplay": displayHotKey]
                retiredDisplay.disabledSearchCommands = ["windowNextDisplay"]
                let migratedDisplay = try JSONDecoder().decode(SettingsPreferences.self,
                                                               from: JSONEncoder().encode(retiredDisplay))
                precondition(migratedDisplay.windowCommandAliases == ["previous-display": "pd"])
                precondition(migratedDisplay.windowHotKey(for: .previousDisplay)?.hasSameKeys(as: displayHotKey) == true)
                precondition(migratedDisplay.windowHotKey(for: .nextDisplay) == nil)
                precondition(migratedDisplay.commandKeywords.isEmpty && migratedDisplay.searchCommandHotKeys?.isEmpty != false)
                precondition(migratedDisplay.disabledSearchCommands.isEmpty)
                let explicitlyEnabled = try JSONDecoder().decode(SettingsPreferences.self,
                    from: Data(#"{"disabledBuiltInCommands":[]}"#.utf8))
                precondition(explicitlyEnabled.disabledBuiltInCommands.isEmpty)
                let customized = try JSONDecoder().decode(SettingsPreferences.self,
                    from: Data(#"{"disabledBuiltInCommands":["go"]}"#.utf8))
                precondition(customized.disabledBuiltInCommands == ["go"])
                for keyword in defaults {
                    precondition(model.keywords.matchInput(keyword + " query") == nil)
                }
                let launcher = LauncherModel(app: model, searchProviders: [])
                for command in KeywordCommand.builtIn {
                    model.preferences.disabledBuiltInCommands.insert(command.keyword)
                    precondition(model.keywords.matchInput(command.keyword + " ") == nil)
                    launcher.query = command.keyword + " hello"
                    precondition(launcher.commandInput == nil && launcher.inputText == command.keyword + " hello")
                    precondition(!launcher.results.contains { $0.source == .keyword && $0.title == command.name })
                    launcher.query = command.keyword
                    precondition(!launcher.results.contains { $0.target.kind == "keyword-match" })
                    let restored = try AppModel(root: root)
                    precondition(restored.preferences.disabledBuiltInCommands.contains(command.keyword))
                    precondition(restored.keywords.matchInput(command.keyword + " hello") == nil)
                    model.preferences.disabledBuiltInCommands.remove(command.keyword)
                    launcher.query = command.keyword + " hello"
                    precondition(launcher.commandInput?.command.keyword == command.keyword)
                    launcher.query = ""
                }
                model.preferences.disabledBuiltInCommands = Set(KeywordCommand.builtIn.map(\.keyword))
                let allDisabled = try AppModel(root: root)
                precondition(allDisabled.keywords.commands.isEmpty)
                model.preferences.disabledBuiltInCommands = []
                let allEnabled = try AppModel(root: root)
                precondition(allEnabled.keywords.commands == KeywordCommand.builtIn)
                print("Built-in command defaults, disable/enable routing, suggestions and persistence passed")
                precondition(model.commandKeyword("tabs") == "st")
                precondition(model.commandKeywordProblem("ST", id: "ai") == nil)
                let tabLauncher = LauncherModel(app: model, searchProviders: [
                    TabCommandProvider(source: .chromeTab), TabCommandProvider(source: .app, count: 8),
                    TabCommandProvider(source: .shortcut, count: 3)
                ])
                tabLauncher.query = "st"
                try await Task.sleep(for: .milliseconds(300))
                precondition(tabLauncher.results.first?.target.kind == "search-command")
                precondition(tabLauncher.results.filter { $0.source == .app }.count == 8)
                precondition(tabLauncher.results.filter { $0.source == .shortcut }.count == 3)
                model.preferences.disabledSearchCommands.insert("tabs")
                tabLauncher.query = "st"
                try await Task.sleep(for: .milliseconds(300))
                precondition(!tabLauncher.results.contains {
                    $0.target.kind == "search-command" && $0.target.identifier == "tabs"
                })
                tabLauncher.query = "st fixture"
                precondition(!tabLauncher.isTabScope && tabLauncher.inputText == "st fixture")
                let disabledTabs = try AppModel(root: root)
                precondition(disabledTabs.preferences.disabledSearchCommands.contains("tabs"))
                model.preferences.disabledSearchCommands.remove("tabs")
                tabLauncher.query = "st"
                print("Search command defaults, disabled routing and persistence passed")
                if CommandLine.arguments.contains("--search-commands") {
                    let controller = LauncherController(model: tabLauncher)
                    controller.show()
                    guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else { fatalError("missing tab entry panel") }
                    panel.onBlur = {}
                    tabLauncher.query = "st"
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(400))
                        precondition(tabLauncher.results.first?.target.kind == "search-command")
                        guard let view = panel.contentView,
                              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing tab entry view") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/tab-entry-\(appearance).png"))
                    }
                    controller.hide()
                    tabLauncher.query = "st"
                }
                guard let tabEntry = tabLauncher.results.first(where: { $0.target.kind == "search-command" }) else { fatalError("missing tab entry") }
                tabLauncher.execute(tabEntry, action: .open)
                precondition(tabLauncher.isTabScope && tabLauncher.inputText.isEmpty)
                tabLauncher.inputText = "fixture"
                try await Task.sleep(for: .milliseconds(300))
                precondition(tabLauncher.results.count == 1 && tabLauncher.results[0].source == .chromeTab)
                tabLauncher.leaveCommand()
                model.preferences.commandKeywords["tabs"] = "tabs"
                let savedTabCommands = try AppModel(root: root)
                precondition(savedTabCommands.commandKeyword("tabs") == "tabs")
                tabLauncher.query = "TABS"
                try await Task.sleep(for: .milliseconds(300))
                precondition(tabLauncher.results.first?.target.kind == "search-command")
                tabLauncher.query = "TABS fixture"
                precondition(tabLauncher.isTabScope && tabLauncher.inputText == "fixture")
                tabLauncher.inputText = ""
                precondition(tabLauncher.backspaceOnEmptyInput() && !tabLauncher.hasScope)
                model.preferences.commandKeywords.removeValue(forKey: "tabs")
                precondition(NSImage(named: "Tabs") != nil)
                if CommandLine.arguments.contains("--search-commands") {
                    let controller = LauncherController(model: tabLauncher)
                    controller.show()
                    guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else { fatalError("missing launcher panel") }
                    panel.onBlur = {}
                    tabLauncher.query = "st fixture"
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(400))
                        guard let view = panel.contentView,
                              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing tab view") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/tab-search-\(appearance).png"))
                    }
                    controller.hide()
                }
                print("Tab search entry, isolated provider, custom token, persistence and exit passed")
                model.preferences.notepadEnabled = true
                model.preferences.windowManagementEnabled = true
                model.preferences.systemActionsEnabled = true
                model.preferences.systemSettingsEnabled = true
                let searchLauncher = LauncherModel(app: model, searchProviders: [
                    TabCommandProvider(source: .chromeTab), TabCommandProvider(source: .bookmark),
                    TabCommandProvider(source: .app, count: 8), TabCommandProvider(source: .shortcut, count: 3)
                ])
                var unexpectedPrompts: [String] = []
                searchLauncher.onAskAI = { unexpectedPrompts.append($0) }
                let searchController = LauncherController(model: searchLauncher)
                if CommandLine.arguments.contains("--search-commands") { searchController.show() }
                let oneShotCommands = ["newChat", "notepad", "notepad-create", "colorPicker", "snippet-create", "snippet-manage"]
                for command in model.availableSearchCommands {
                    for customized in [false, true] {
                        let token = customized ? "custom" + command.0 : command.2
                        // The plugin search command ships without a default trigger keyword.
                        if !customized && token.isEmpty { continue }
                        if customized { model.preferences.commandKeywords[command.0] = token }
                        searchLauncher.query = token.uppercased()
                        try await Task.sleep(for: .milliseconds(300))
                        precondition(searchLauncher.results.first?.target == TargetRef(kind: "search-command", identifier: command.0),
                                     "missing \(command.0) entry for \(customized ? "custom" : "default") token; got \(String(describing: searchLauncher.results.prefix(3).map { "\($0.target.kind):\($0.target.identifier)" }))")
                        precondition(!searchLauncher.results.contains { ["tab-search", "bookmark-search"].contains($0.target.kind) })
                        if !customized, CommandLine.arguments.contains("--search-commands") {
                            guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else { fatalError("missing search commands panel") }
                            panel.onBlur = {}
                            for appearance in ["light", "dark"] {
                                model.preferences.appearance = appearance
                                try await Task.sleep(for: .milliseconds(200))
                                guard let view = panel.contentView,
                                      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing command view") }
                                view.cacheDisplay(in: view.bounds, to: bitmap)
                                try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/search-entry-\(command.0)-\(appearance).png"))
                            }
                        }
                        // Only scoped commands accept more input after selection.
                        if command.0 == "quicklink-create" {
                            searchLauncher.submit(.executeSelection)
                            guard case .quicklink(let draft) = searchLauncher.activeForm else {
                                fatalError("Create Quicklink must open the Launcher editor")
                            }
                            precondition(draft.isNew && !draft.direct)
                            searchLauncher.closeForm()
                        } else if !oneShotCommands.contains(command.0) {
                            searchLauncher.submit(.executeSelection)
                            precondition(searchLauncher.hasScope && searchLauncher.inputText.isEmpty)
                            precondition(searchLauncher.isTabScope == (command.0 == "tabs"))
                            precondition(searchLauncher.isBookmarkScope == (command.0 == "bookmark"))
                            precondition(searchLauncher.isLinkScope == (command.0 == "link"))
                            precondition(searchLauncher.isAIScope == (command.0 == "ai"))
                            precondition(unexpectedPrompts.isEmpty)
                            if command.0 == "windows" {
                                precondition(!searchLauncher.backspaceOnEmptyInput() && searchLauncher.hasScope)
                                searchLauncher.leaveCommand()
                            } else {
                                precondition(searchLauncher.backspaceOnEmptyInput() && !searchLauncher.hasScope)
                            }
                            searchLauncher.query = token + " "
                            precondition(searchLauncher.hasScope && searchLauncher.inputText.isEmpty)
                            searchLauncher.leaveCommand()
                        }
                        model.preferences.commandKeywords.removeValue(forKey: command.0)
                    }
                }
                searchController.hide()
                print("All search commands: exact match, priority, custom triggers, Return/Space entry and no premature AI submission passed")
                precondition(legacyCommands.commandKeywords.isEmpty)
                precondition(model.commandKeywordProblem("GO", id: "ai") == nil)
                precondition(model.commandKeywordProblem("X", id: "ai") == nil)
                model.preferences.commandKeywords["x"] = "twitter"
                let savedX = try AppModel(root: root)
                precondition(savedX.keywords.matchInput("x ") == nil)
                launcher.query = "twitter SwiftUI"
                precondition(launcher.commandInput?.command.keyword == "twitter")
                precondition(launcher.keyword(for: launcher.results[0]) == "x")
                precondition(savedX.keywords.match("twitter SwiftUI")?.0.url(for: "SwiftUI")?.host == "x.com")
                launcher.leaveCommand()
                model.preferences.commandKeywords.removeValue(forKey: "x")
                precondition(model.commandKeywordProblem(">", id: "link") == nil)
                precondition(model.commandKeywordProblem("a b", id: "ai") != nil)
                model.preferences.commandKeywords = ["ai": "ask", "link": "url", "bookmark": "saved", "go": "web"]
                let savedCommands = try AppModel(root: root)
                precondition(savedCommands.commandKeyword("ai") == "ask")
                precondition(savedCommands.keywords.match("web hello")?.0.name == "Google 搜索")
                precondition(savedCommands.keywords.match("go hello") == nil)
                var aiPrompts: [String] = []
                launcher.onAskAI = { aiPrompts.append($0) }
                launcher.query = "ask 1 + 2"
                precondition(launcher.isAIScope && launcher.inputText == "1 + 2")
                precondition(launcher.results.count == 1 && launcher.results[0].primaryAction == .askAI(prompt: "1 + 2"))
                precondition(aiPrompts.isEmpty)
                launcher.submit(.executeSelection)
                launcher.submit(.submitToAI)
                precondition(aiPrompts == ["1 + 2", "1 + 2"])
                launcher.leaveCommand()
                precondition(!launcher.hasScope)
                launcher.query = "url example.com"
                precondition(launcher.isLinkScope && launcher.results.count == 1)
                precondition(launcher.results[0].primaryAction == .openURL(URL(string: "https://example.com")!))
                launcher.query = "url "
                precondition(launcher.hasScope && launcher.results.isEmpty)
                precondition(launcher.backspaceOnEmptyInput() && !launcher.hasScope)
                launcher.query = "web hello"
                precondition(launcher.commandInput?.command.keyword == "web")
                precondition(launcher.keyword(for: launcher.results[0]) == "go")
                model.preferences.commandKeywords = [:]
                launcher.query = "ai hello"
                precondition(launcher.isAIScope && launcher.results.count == 1)
                launcher.query = ""
                print("Custom search commands: migration, collision validation, persistence, AI/link routing, exit and brand identity passed")
                try await assertCommandReset(model, root: root)
                if CommandLine.arguments.contains("--website-commands") { exit(0) }
                if CommandLine.arguments.contains("--search-commands") {
                    model.settingsTab = "keywords"
                    let window = SettingsWindow.make(app: model)
                    window.makeKeyAndOrderFront(nil)
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(400))
                        window.contentView?.layoutSubtreeIfNeeded()
                        if appearance == "light" { assertSettingsClickOutsideEndsEditing(window) }
                        guard let view = window.contentView,
                              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing commands view") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/search-commands-\(appearance).png"))
                    }
                    try await assertCommandTabsAndGlobalSearch(window, model: model)
                    window.setContentSize(SettingsWindow.minimumSize)
                    try await Task.sleep(for: .milliseconds(400))
                    window.contentView?.layoutSubtreeIfNeeded()
                    if let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/search-commands-minimum.png"))
                    }
                    exit(0)
                }
                model.settings.notesFolders = [NotesFolder(account: "Fixture", folder: "Parent / Child")]
                model.settings.notesFolders = [NotesFolder(account: "Fixture", folder: "Parent / Child", folderID: "fixture-id")]
                guard try AppModel(root: root).settings.notesFolders.first?.folderID == "fixture-id" else {
                    fatalError("Notes folder identifier migration was not persisted")
                }
                model.settings.notesFolders = []
                guard try AppModel(root: root).settings.notesFolders.isEmpty else {
                    fatalError("Notes folder deselection was not persisted")
                }
                var input = LauncherInputState()
                input.edit("> pwd", keywords: model.keywords)
                guard input.terminal, input.text == "pwd" else {
                    fatalError("terminal preset failed without user configuration")
                }
                let legacy = Data(#"{"appearance":"dark","hotKeyCode":49,"hotKeyModifiers":6144,"hotKeyLabel":"⌃⌥ Space","clipboardHotKeyLabel":"custom clipboard"}"#.utf8)
                let migrated = try JSONDecoder().decode(SettingsPreferences.self, from: legacy)
                guard migrated.appearance == "dark", migrated.hotKeyLabel == "⌃⌥ Space",
                      migrated.clipboardHotKeyLabel == "custom clipboard",
                      migrated.agentHotKeyCode == SettingsPreferences.defaultAgentHotKey.code,
                      migrated.agentHotKeyModifiers == SettingsPreferences.defaultAgentHotKey.modifiers,
                      migrated.agentHotKeyLabel == SettingsPreferences.defaultAgentHotKey.label else {
                    fatalError("AI hotkey migration lost existing preferences or default binding")
                }
                model.preferences.agentHotKeyCode = 17
                model.preferences.agentHotKeyModifiers = 6144
                model.preferences.agentHotKeyLabel = "⌃⌥ T"
                let reloaded = try AppModel(root: root)
                guard reloaded.preferences.agentHotKeyCode == 17,
                      reloaded.preferences.agentHotKeyModifiers == 6144,
                      reloaded.preferences.agentHotKeyLabel == "⌃⌥ T" else {
                    fatalError("custom AI hotkey did not survive preference reload")
                }
                let defaultAgent = SettingsPreferences.defaultAgentHotKey
                model.preferences.agentHotKeyCode = defaultAgent.code
                model.preferences.agentHotKeyModifiers = defaultAgent.modifiers
                model.preferences.agentHotKeyLabel = defaultAgent.label
                if CommandLine.arguments.contains("--dark") { model.preferences.appearance = "dark" }
                var hotKey: HotKey?
                model.onHotKeyChange = { code, modifiers in
                    do {
                        let candidate = try HotKey(keyCode: code, modifiers: modifiers) {}
                        hotKey?.unregister()
                        hotKey = candidate
                        model.hotKeyStatus = "已注册"
                        return true
                    } catch { model.hotKeyStatus = "组合键已被占用"; return false }
                }
                try await assertPermissionRefreshRace()
                if (CommandLine.arguments.contains("--plugins") || CommandLine.arguments.contains("--plugins-only")) { model.settingsTab = SettingsPage.plugins.rawValue }
                let window = SettingsWindow.make(app: model)
                guard let split = window.contentViewController?.children.first as? NSSplitViewController,
                      split.splitViewItems.count == 2,
                      split.splitViewItems[0].minimumThickness == SettingsMetrics.sidebarWidth,
                      window.styleMask.contains(.resizable),
                      window.contentMinSize == SettingsWindow.minimumSize else {
                    fatalError("missing native settings sidebar or resize constraints")
                }
                for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                    guard let button = window.standardWindowButton(buttonType), !button.isHidden, button.isEnabled else {
                        fatalError("Missing or disabled Settings window button: \(buttonType)")
                    }
                }
                window.center()
                window.makeKeyAndOrderFront(nil)
                if CommandLine.arguments.contains("--permissions-only") {
                    model.settingsTab = SettingsPage.permissions.rawValue
                    await model.refreshChromeBookmarkAccess()
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(500))
                        window.contentView?.layoutSubtreeIfNeeded()
                        assertDetailFillsPane(split, window: window)
                        guard model.chromeBookmarkAccessState != nil,
                              let view = window.contentView,
                              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                            fatalError("Chrome bookmark access must be checked on the permissions page")
                        }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(
                            to: URL(filePath: "build/settings-permissions-access-\(appearance).png"))
                    }
                    try? FileManager.default.removeItem(at: root)
                    print("Chrome bookmark permission page snapshots passed")
                    exit(0)
                }
                if preview {
                    if CommandLine.arguments.contains("--commands") { model.settingsTab = "keywords" }
                    application.activate(); return
                }
                if CommandLine.arguments.contains("--plugins-only") {
                    for appearance in ["light", "dark"] {
                        model.preferences.appearance = appearance
                        try await Task.sleep(for: .milliseconds(350))
                        window.contentView?.layoutSubtreeIfNeeded()
                        assertDetailFillsPane(split, window: window)
                        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing plugin view") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let language = Bundle.main.preferredLocalizations.first ?? "unknown"
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/plugins-\(language)-\(appearance).png"))
                    }
                    try? FileManager.default.removeItem(at: root)
                    print("Plugin native snapshots passed: \(Bundle.main.preferredLocalizations)")
                    exit(0)
                }
                _ = try model.gateway.register(name: "Settings layout fixture")
                for appearance in ["light", "dark"] {
                    model.preferences.appearance = appearance
                    let pages: [SettingsPage] = CommandLine.arguments.contains("--hotkeys-only")
                        ? [.hotkey] : CommandLine.arguments.contains("--sources-only")
                        ? [.sources] : CommandLine.arguments.contains("--navigation-settings")
                        ? [.general, .search, .clipboard] : SettingsPage.allCases
                    for page in pages {
                        let tab = page.rawValue
                        model.settingsTab = tab
                        if page == .hotkey { model.settingsRouter.triggerHighlight("hotkey-local-copyFile") }
                        try await Task.sleep(for: .milliseconds(250))
                        window.contentView?.layoutSubtreeIfNeeded()
                        assertDetailFillsPane(split, window: window)
                        let visibleTitle: String = switch page {
                        case .aliases: SettingsTab.apps.title
                        case .keywords: SettingsTab.shortcuts.title
                        case .author: SettingsPage.about.title
                        default: page.title
                        }
                        guard window.title == "\(visibleTitle) — \(NSLocalizedString("Asky 设置", comment: ""))" else {
                            fatalError("settings title did not follow selection: \(tab)")
                        }
                        if page == .search {
                            @MainActor func choiceControl(in view: NSView) -> SettingsChoiceAnchorView? {
                                if let control = view as? SettingsChoiceAnchorView { return control }
                                return view.subviews.lazy.compactMap { choiceControl(in: $0) }.first
                            }
                            guard let choice = choiceControl(in: split.splitViewItems[1].viewController.view) else {
                                fatalError("missing folder navigation choice")
                            }
                            choice.selectItem(at: 1)
                            try await Task.sleep(for: .milliseconds(50))
                            precondition(model.preferences.folderBackspaceBehavior == .exitNavigation)
                            let reloadedNavigation = try AppModel(root: root)
                            precondition(reloadedNavigation.preferences.folderBackspaceBehavior == .exitNavigation)
                            choice.selectItem(at: 0)
                            try await Task.sleep(for: .milliseconds(50))
                            precondition(model.preferences.folderBackspaceBehavior == .parent)
                        }
                        if page == .mcp {
                            let router = model.settingsRouter
                            precondition(router.dataAndMCPPath.isEmpty)
                            router.dataAndMCPPath.append(.askyMCP)
                            try await Task.sleep(for: .milliseconds(300))
                            precondition(router.activePageTitle == L10n.text("Asky MCP"))
                            try await assertMCPCapabilityLayout(in: split.splitViewItems[1].viewController.view, chrome: model.chromeEnabled)
                            router.dataAndMCPPath.removeAll()
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        guard let view = window.contentView,
                              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing settings view") }
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("missing settings snapshot") }
                        try png.write(to: URL(filePath: "build/settings-\(appearance)-\(tab).png"))
                        if page == .sources || page == .hotkey {
                            guard let scroll = findScrollView(in: split.splitViewItems[1].viewController.view),
                                  let document = scroll.documentView else {
                                fatalError("missing settings scroll view")
                            }
                            let bottom = max(0, document.bounds.height - scroll.contentView.bounds.height)
                            guard bottom > 0 else { fatalError("settings reference no longer scrolls: \(tab)") }
                            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? bottom : 0))
                            scroll.reflectScrolledClipView(scroll.contentView)
                            try await Task.sleep(for: .milliseconds(250))
                            assertDetailFillsPane(split, window: window)
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            let scrolled = bitmap.representation(using: .png, properties: [:])!
                            try scrolled.write(to: URL(filePath: "build/settings-\(appearance)-\(tab)-scrolled.png"))
                        }
                    }
                }
                if CommandLine.arguments.contains("--hotkeys-only") {
                    try? FileManager.default.removeItem(at: root)
                    print("Shortcut reference native snapshots and scrolling passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--sources-only") {
                    try? FileManager.default.removeItem(at: root)
                    print("Data source native snapshots passed")
                    exit(0)
                }
                if CommandLine.arguments.contains("--navigation-settings") {
                    try? FileManager.default.removeItem(at: root)
                    print("General, search and clipboard native snapshots and navigation choice persistence passed")
                    exit(0)
                }
                model.openSettings(permissions: true)
                try await Task.sleep(for: .milliseconds(250))
                guard model.settingsTab == "permissions", window.title.hasPrefix(SettingsPage.permissions.title) else {
                    fatalError("permission recovery did not select its sidebar page")
                }
                window.setContentSize(SettingsWindow.minimumSize)
                window.contentView?.layoutSubtreeIfNeeded()
                assertDetailFillsPane(split, window: window)
                guard split.splitViewItems[0].isCollapsed == false,
                      split.splitViewItems[1].viewController.view.bounds.width >= 540 else {
                    fatalError("settings detail clipped at minimum window size")
                }
                try await assertStandaloneAuthorizationFlow(parent: window)
                try await assertNativeCardDrag(parent: window)
                try? FileManager.default.removeItem(at: root)
                print("Settings native snapshots, authorization lifecycle and card drag restoration passed")
                exit(0)
            } catch { fputs("Settings regression failed: \(error)\n", stderr); exit(1) }
        }
        application.run()
    }

    private static func assertModelCheckFailures() async throws {
        let base = URL(string: "https://api.minimax.cn/v1")!
        let secret = "fixture-secret-never-display"
        for (code, body, expected) in [
            (402, "{\"type\":\"insufficient_balance_error\",\"message\":\"insufficient balance (1008)\"}", "1008"),
            (401, "{\"error\":{\"message\":\"invalid key fixture-secret-never-display\"}}", "[redacted]"),
            (403, "{\"error\":{\"message\":\"permission denied\"}}", "permission denied"),
            (400, "{\"error\":{\"message\":\"unknown model\"}}", "unknown model"),
            (503, "<html>fixture-secret-never-display</html>", "HTTP 503"),
        ] {
            let report = await ModelCapabilityCheck.run(baseURL: base, model: "MiniMax-M3", apiKey: secret) { req in
                guard req.url?.absoluteString == "https://api.minimax.cn/v1/chat/completions",
                      req.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)" else {
                    fatalError("capability probe changed endpoint or authentication")
                }
                return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
            guard report.capabilities.text == .unknown, report.capabilities.tools == .unknown,
                  report.capabilities.image == .unknown, report.failures.count == 3,
                  report.failures.allSatisfy({ $0.contains("HTTP \(code)") && $0.contains(expected) && !$0.contains(secret) }) else {
                fatalError("HTTP \(code) was hidden, leaked a credential, or marked a capability unsupported")
            }
        }
        let timedOut = await ModelCapabilityCheck.run(baseURL: base, model: "MiniMax-M3", apiKey: secret) { _ in
            throw URLError(.timedOut)
        }
        guard timedOut.capabilities.text == .unknown, timedOut.failures.count == 3 else {
            fatalError("network error was mistaken for unsupported model capabilities")
        }
        let mixed = await ModelCapabilityCheck.run(baseURL: base, model: "MiniMax-M3", apiKey: secret) { req in
            let json = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            let code = json["tools"] == nil ? 200 : 400
            return (Data("{\"error\":{\"message\":\"tools rejected\"}}".utf8),
                    HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        guard mixed.capabilities.text == .available, mixed.capabilities.image == .available,
              mixed.capabilities.tools == .unknown, mixed.failures.count == 1 else {
            fatalError("one rejected probe changed the other capability results")
        }
    }

    private static func assertModelDiscovery() async throws {
        let key = "test-key"
        for address in ["https://example.com/v1/", "https://example.com/v1/chat/completions"] {
            let names = try await ModelDiscovery.fetch(address: address, apiKey: key) { request in
                precondition(request.url?.absoluteString == "https://example.com/v1/models")
                precondition(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
                let json = #"{"data":[{"id":"z"},{"id":" a "},{"id":"a"},{},{"id":1},{"id":""},{"id":"test-key"}]}"#
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            precondition(names == ["a", "z"])
        }
        for address in ["http://example.com", "https://user@example.com", "https://example.com/v1?token=unsafe"] {
            do {
                _ = try await ModelDiscovery.fetch(address: address, apiKey: key) { _ in fatalError("unsafe request") }
                fatalError("invalid address accepted")
            } catch ModelDiscovery.Failure.invalidAddress {}
        }
        do {
            _ = try await ModelDiscovery.fetch(address: "https://example.com", apiKey: " ") { _ in fatalError("key required") }
            fatalError("empty credential accepted")
        } catch ModelDiscovery.Failure.missingKey {}
        let failures: [(Int, String, ModelDiscovery.Failure)] = [
            (401, key, .http(401)), (302, key, .http(302)), (200, "{}", .invalidResponse), (200, #"{"data":[]}"#, .empty)
        ]
        for (code, body, expected) in failures {
            do {
                _ = try await ModelDiscovery.fetch(address: "http://localhost:8080", apiKey: key) { request in
                    precondition(request.url?.absoluteString == "http://localhost:8080/models")
                    return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
                }
                fatalError("invalid response accepted")
            } catch let failure as ModelDiscovery.Failure {
                precondition(failure == expected && !failure.localizedDescription.contains(key))
            }
        }
    }

    private static func assertModelProfileCatalog() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-model-profiles-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let seedStore = try LocalStore(root: root)
        let legacyConfig = ModelConfiguration(
            baseURL: URL(string: "https://api.minimax.cn/v1")!,
            modelName: "MiniMax-M4",
            credentialRef: "regression-" + UUID().uuidString,
            reasoningEffort: .high
        )
        seedStore.setCodableSetting(ModelSettings.configKey, legacyConfig)

        let model = try AppModel(root: root)
        model.preferences.provider = "minimax"

        // 1. Legacy single model.config migrates cleanly into a 1-item catalog.
        let migrated = model.modelProfileCatalog
        guard migrated.profiles.count == 1,
              let first = migrated.profiles.first,
              migrated.activeID == first.id,
              first.provider == "minimax",
              first.configuration == legacyConfig else {
            fatalError("legacy model.config must migrate into active ModelProfile")
        }

        // 2. Adding a second profile keeps the existing active profile selected.
        let secondID = UUID().uuidString
        let second = ModelProfile(
            id: secondID,
            provider: "deepseek",
            configuration: ModelConfiguration(
                baseURL: URL(string: "https://api.deepseek.com")!,
                modelName: "deepseek-flash",
                credentialRef: ModelSettings.keyAccount(forProfileID: secondID)
            )
        )
        model.upsertModelProfile(second, activateIfNone: true)
        guard model.modelProfileCatalog.profiles.count == 2,
              model.modelProfileCatalog.activeID == first.id,
              model.modelConfiguration?.modelName == "MiniMax-M4" else {
            fatalError("adding a second profile must preserve active selection")
        }

        // Switching an inactive API row also activates it, retaining its endpoint and credential.
        var catalog = model.modelProfileCatalog
        catalog.profiles[1].configuration.capabilities = .init(text: .available, checkedAt: Date())
        guard catalog.modelNames(for: second, localModels: []) == ModelProviderPreset.find("deepseek")?.models,
              catalog.switchModel(in: second, to: "unlisted", localModels: []) == nil,
              let switched = catalog.switchModel(in: second, to: "deepseek-v4-pro", localModels: []),
              switched.id == secondID, switched.configuration.baseURL == second.configuration.baseURL,
              switched.configuration.credentialRef == second.configuration.credentialRef,
              switched.configuration.capabilities == .init(),
              switched.configuration.reasoningEffort == switched.configuration.resolvedEffort(nil),
              !switched.matchesModel(of: second),
              catalog.switchModel(in: second, to: "deepseek-flash", localModels: []) == nil else {
            fatalError("inline switching must preserve identity, reject stale choices and reset capabilities")
        }
        model.modelProfileCatalog = catalog
        let reloaded = try AppModel(root: root)
        guard reloaded.modelProfileCatalog.activeID == secondID,
              reloaded.modelConfiguration == switched.configuration,
              reloaded.modelProfileCatalog.profiles.count == 2 else {
            fatalError("inline model selection must persist across launches")
        }
        var discovered = second
        discovered.selectedModels = ["deepseek-flash", "future-model"]
        var fetched = ModelProfileCatalog(profiles: [discovered], activeID: discovered.id)
        precondition(fetched.modelNames(for: discovered, localModels: []) == discovered.selectedModels)
        precondition(fetched.switchModel(in: discovered, to: "deepseek-v4-pro", localModels: []) == nil)
        let chosen = fetched.switchModel(in: discovered, to: "future-model", localModels: [])
        precondition(chosen?.id == second.id && chosen?.resolvedProviderID == "deepseek")
        precondition(chosen?.configuration.credentialRef == second.configuration.credentialRef)
        let restored = try JSONDecoder().decode(ModelProfileCatalog.self, from: JSONEncoder().encode(fetched))
        precondition(restored == fetched && restored.profiles.count == 1)
        precondition(restored.modelChoices(localCatalogs: [:]).map(\.configuration.modelName) == discovered.selectedModels)
        var custom = second
        custom.configuration.baseURL = URL(string: "https://proxy.example/v1")!
        var customCatalog = ModelProfileCatalog(profiles: [custom])
        guard customCatalog.modelNames(for: custom, localModels: []).isEmpty,
              customCatalog.switchModel(in: custom, to: "  ", localModels: []) == nil,
              let renamed = customCatalog.switchModel(in: custom, to: "  team/model  ", localModels: []),
              renamed.configuration.modelName == "team/model",
              renamed.configuration.baseURL == custom.configuration.baseURL,
              renamed.configuration.credentialRef == custom.configuration.credentialRef else {
            fatalError("custom endpoints must allow inline model names without inheriting preset choices")
        }
        // A local provider exposes its catalog through one row, even when another provider is active.
        let models = [LocalAIModel("first", efforts: ["high"]), LocalAIModel("second", efforts: ["medium"], images: true)]
        let codex = ModelProfile.local(.codex, model: models[0])
        var local = ModelProfileCatalog(profiles: [first, codex], activeID: first.id)
        let localCatalogs = [LocalAIProvider.codex: try LocalAICatalog(models)]
        let options = local.modelChoices(localCatalogs: localCatalogs)
        precondition(options.filter { $0.id == codex.id }.map(\.configuration.modelName) == ["first", "second"])
        var snapshot = local
        precondition(snapshot.select(options.last!.choiceID, localCatalogs: [:]) == nil)
        precondition(snapshot.select(options.last!.choiceID, localCatalogs: localCatalogs)?.currentEffort == .medium)
        guard local.modelNames(for: codex, localModels: models) == ["first", "second"],
              let selected = local.switchModel(in: codex, to: "second", localModels: models),
              local.profiles.map(\.id) == [first.id, codex.id],
              local.activeProfile == selected, selected.configuration.modelName == "second",
              selected.configuration.reasoningEffort == .medium,
              selected.configuration.capabilities.image == .available,
              local.switchModel(in: selected, to: "first", localModels: []) == nil else {
            fatalError("choosing a local model must activate its provider in place and use the current catalog")
        }
        model.upsertModelProfile(second)
        model.selectModelProfile(id: first.id)

        // 3. Single-selecting the second profile switches modelConfiguration and provider.
        model.selectModelProfile(id: secondID)
        guard model.modelProfileCatalog.activeID == secondID,
              model.modelConfiguration?.modelName == "deepseek-flash",
              model.preferences.provider == "deepseek" else {
            fatalError("selecting a profile must update active configuration")
        }

        // 4. Direct modelConfiguration mutation (e.g. reasoning effort change) syncs into active profile.
        var updatedConfig = model.modelConfiguration!
        updatedConfig.reasoningEffort = .medium
        model.modelConfiguration = updatedConfig
        guard model.modelProfileCatalog.activeProfile?.configuration.reasoningEffort == .medium else {
            fatalError("updating modelConfiguration must sync back to active profile")
        }

        // 5. Editing the active profile updates it in place.
        var editedSecond = second
        editedSecond.configuration.modelName = "deepseek-v4-pro"
        model.upsertModelProfile(editedSecond, activateIfNone: false)
        guard model.modelProfileCatalog.profiles.count == 2,
              model.modelConfiguration?.modelName == "deepseek-v4-pro" else {
            fatalError("editing active profile must update catalog and active modelConfiguration")
        }

        // 6. Deleting the active profile falls back to the remaining profile.
        let deleteActive = model.deleteModelProfile(id: secondID)
        guard deleteActive.wasActive,
              model.modelProfileCatalog.profiles.count == 1,
              model.modelProfileCatalog.activeID == first.id,
              model.modelConfiguration?.modelName == "MiniMax-M4" else {
            fatalError("deleting active profile must fall back to remaining profile")
        }

        // 7. Deleting the last remaining profile clears activeID and modelConfiguration.
        let deleteLast = model.deleteModelProfile(id: first.id)
        guard deleteLast.wasActive,
              model.modelProfileCatalog.profiles.isEmpty,
              model.modelProfileCatalog.activeID == nil,
              model.modelConfiguration == nil else {
            fatalError("deleting last profile must clear active selection and modelConfiguration")
        }
    }

    private static func assertNativeCardDrag(parent: NSWindow) async throws {
        var started = 0
        var accepted: [Bool] = []
        let card = PermissionCardHostingView(rootView: PermissionAppCard(colorScheme: .light, reduceTransparency: false,
            instruction: L10n.text("拖入权限列表并开启。")),
            onStarted: { started += 1 }, onEnded: { accepted.append($0) })
        card.frame = NSRect(x: 12, y: 12, width: 320, height: 80)
        guard card.acceptsFirstMouse(for: nil), !card.mouseDownCanMoveWindow else {
            fatalError("dragging the inactive panel's card must not require a second click or move the window")
        }
        parent.contentView?.addSubview(card)
        defer { card.removeFromSuperview() }
        try await Task.sleep(for: .milliseconds(150))
        guard let snapshot = card.cardSnapshot(), snapshot.size == NSSize(width: 320, height: 80),
              let tiff = snapshot.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            fatalError("drag preview is missing the full card")
        }
        try png.write(to: URL(filePath: "build/permission-drag-card.png"))
        card.beginCardDrag()
        guard card.alphaValue == 0, started == 1 else { fatalError("source card remained visible when dragging began") }
        card.finishCardDrag(operation: [])
        guard card.alphaValue == 1, accepted == [false] else { fatalError("cancelled drag did not restore the source card") }
        card.beginCardDrag()
        card.finishCardDrag(operation: .copy)
        guard card.alphaValue == 0, accepted == [false, true] else { fatalError("accepted drag incorrectly restored the source card") }
    }

    private static func assertPermissionArtwork() {
        let requests: [SystemPermission: LauncherArtworkRequest] = [
            .calendar: .application(bundleID: "com.apple.iCal"),
            .reminders: .application(bundleID: "com.apple.reminders"),
            .contacts: .application(bundleID: "com.apple.AddressBook"),
            .microphone: .privacyGraphic(.microphone),
            .speechRecognition: .privacyGraphic(.waveform),
            .screenRecording: .systemSetting(.privacyScreenRecording),
            .accessibility: .systemSetting(.privacyAccessibility),
            .automation: .systemSetting(.privacyAutomation),
            .fullDiskAccess: .systemSetting(.privacyFullDiskAccess),
        ]
        precondition(Set(requests.keys) == Set(PermissionSettingsModel.permissions))
        for (permission, request) in requests {
            let artwork = LauncherSystemArtwork.permission(permission)
            precondition(artwork.request == request)
            if let name = artwork.fallback.assetName {
                precondition(NSImage(named: name) != nil)
            } else {
                precondition(MingCute.hasSymbol(artwork.fallback.symbol))
            }
        }
        for title in ["已授权", "按需授权", "未授权"] {
            let badge = SettingsStatusBadge(title: L10n.text(title))
            precondition(NSHostingView(rootView: badge).fittingSize.height == 20)
            precondition(SettingsMetrics.badgeInset == 8.5)
        }
    }

    private static func assertPermissionRow(_ permission: SystemPermission) async throws {
        var state = PermissionState.notDetermined
        let model = PermissionSettingsModel(readState: { requested in
            precondition(requested == permission)
            return state
        }, requestAccess: { requested in
            precondition(requested == permission)
            return .authorized
        })
        let toast = SettingsToastModel()
        for scheme in [ColorScheme.light, .dark] {
            func actionInk(_ name: String) throws -> Int {
                let row = PermissionSettingsRow(permission: permission, model: model, toast: toast)
                    .font(.system(size: SettingsMetrics.rowTitleSize))
                    .foregroundStyle(ThemeColor.kText)
                    .settingsCardSurface()
                    .frame(width: SettingsMetrics.detailMinimumWidth - 2 * SettingsMetrics.contentHorizontalPadding)
                    .environment(\.settingsControlSurface, .page)
                    .environment(\.displayScale, 2)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: row)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/\(permission.rawValue)-permission-\(scheme)-\(name).png"))

                // The trailing edge shows either a green status badge or a neutral grant button.
                let midY = bitmap.pixelsHigh / 2
                func color(_ x: Int, _ y: Int) -> NSColor {
                    bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                }
                let background = color(bitmap.pixelsWide - 12, midY).brightnessComponent
                let trailing = bitmap.pixelsWide - Int(SettingsMetrics.rowHorizontalPadding * renderer.scale)
                var hasPositiveBadge = false
                var ink = 0
                for x in stride(from: trailing - 100, to: trailing, by: 2) {
                    for y in stride(from: midY - 14, through: midY + 14, by: 2) {
                        let pixel = color(x, y)
                        if pixel.greenComponent - pixel.redComponent > 0.2 { hasPositiveBadge = true }
                        if pixel.saturationComponent < 0.15 && abs(pixel.brightnessComponent - background) > 0.3 {
                            ink += 1
                        }
                    }
                }
                let current = model.states[permission]
                precondition(hasPositiveBadge == (current == .authorized || current == .perTarget),
                             "Positive permission badges must align with the trailing edge")
                return ink
            }

            if permission == .automation {
                state = .perTarget
                await model.refresh([permission])
                let perTarget = try actionInk("per-target")
                precondition(perTarget == 0, "Per-target automation rows hide the grant button")
                continue
            }

            if permission.supportsAppDrag {
                state = .denied
                await model.refresh([permission])
                let denied = try actionInk("denied")
                state = .authorized
                await model.refresh([permission])
                let authorized = try actionInk("authorized")
                precondition(denied > 0 && authorized == 0, "Hide the grant action once authorized")
                continue
            }

            state = .notDetermined
            await model.refresh([permission])
            let initial = try actionInk("initial")
            if permission == .calendar {
                state = .writeOnly
                await model.refresh([permission])
                let writeOnly = try actionInk("write-only")
                precondition(writeOnly == initial, "Calendar must allow upgrading write-only access")
            }
            let error = await model.request(permission)
            precondition(error == nil && model.states[permission] == .authorized && model.requesting == nil)
            let authorized = try actionInk("authorized")
            state = .denied
            await model.refresh([permission])
            precondition(model.states[permission] == .denied)
            let denied = try actionInk("denied")
            precondition(initial > 0 && denied == initial && authorized == 0,
                         "Unauthorized states show one unified grant button; authorized rows hide it")
        }
    }

    private static func assertPermissionFollower() async throws {
        let first = CGRect(x: 200, y: 200, width: 700, height: 550)
        let other = first.offsetBy(dx: -1800, dy: 120)
        var cadence = PermissionWindowFollower.Cadence()
        var elapsed = Duration.zero
        var calls = 0
        while elapsed < .seconds(10) {
            calls += 1
            elapsed += cadence.delay(after: first)
        }
        precondition(calls < 30, "Stationary Settings should need far fewer than 100 reads")
        for offset in 0..<20 {
            precondition(cadence.delay(after: other.offsetBy(dx: CGFloat(offset), dy: 0)) == .milliseconds(100))
        }
        let visible = CGRect(x: -1728, y: 0, width: 1728, height: 1117)
        let docked = PermissionAuthorizationWindow.dockedFrame(settings: other, visible: visible, height: 80)
        precondition(visible.contains(docked) && docked.maxY == other.maxY)

        let follower = PermissionWindowFollower()
        var old: CheckedContinuation<CGRect?, Never>?
        var late: CheckedContinuation<CGRect?, Never>?
        var frames: [CGRect?] = []
        var reads = 0
        follower.start(read: { await withCheckedContinuation { old = $0 } }, apply: { frames.append($0) })
        let deadline = ContinuousClock.now + .seconds(3)
        while old == nil {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        follower.start(read: {
            reads += 1
            if reads == 1 { return other }
            return await withCheckedContinuation { late = $0 }
        }, apply: { frames.append($0) })
        while frames.isEmpty {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        old?.resume(returning: first)
        while late == nil {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        follower.stop()
        late?.resume(returning: first)
        try await Task.sleep(for: .milliseconds(180))
        precondition(frames == [other] && reads == 2)
        print("PASS Settings follow stationary reads/10s=\(calls), moving 100ms, screen switch, stale reads, close")
    }

    private static func assertPermissionSnapshot() async throws {
        var reads: [SystemPermission] = []
        var calendar: PermissionState = .denied
        let model = PermissionSettingsModel(readState: { permission in
            reads.append(permission)
            return permission == .calendar ? calendar : .authorized
        })
        model.prewarmIfNeeded()
        model.prewarmIfNeeded()
        for _ in 0..<100 where model.states.hasPendingStates {
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(!model.states.hasPendingStates && reads == PermissionSettingsModel.permissions)
        precondition(model.states[.calendar] == .denied)
        withObservationTracking {
            _ = model.states[.accessibility]
        } onChange: { preconditionFailure("Calendar refresh invalidated the accessibility row") }
        reads.removeAll()
        calendar = .authorized
        await model.poll()
        precondition(reads == PermissionSettingsModel.pollingPermissions && model.states[.calendar] == .authorized)
        withObservationTracking {
            _ = model.states[.calendar]
        } onChange: { preconditionFailure("An unchanged status invalidated the calendar row") }
        await model.refresh()
        precondition(reads.last == .fullDiskAccess)
    }

    private static func assertPermissionRefreshRace() async throws {
        var pendingRead: CheckedContinuation<PermissionState, Never>?
        let model = PermissionSettingsModel(readState: { permission in
            guard permission == .calendar else { return .denied }
            return await withCheckedContinuation { pendingRead = $0 }
        }, requestAccess: { _ in .authorized })
        let refresh = Task { await model.refresh() }
        while pendingRead == nil { await Task.yield() }
        await model.request(.calendar)
        guard model.states[.calendar] == .authorized, model.requesting == nil else {
            fatalError("successful request did not immediately update permission status")
        }
        pendingRead?.resume(returning: .notDetermined)
        await refresh.value
        guard model.states[.calendar] == .authorized else {
            fatalError("stale background read overwrote the completed request")
        }
    }

    /// Simulate permission changes without granting real TCC access or opening System Settings.
    private static func assertStandaloneAuthorizationFlow(parent: NSWindow) async throws {
        try await assertAuthorizationAttachment()
        for regrant in [false, true] {
            var reads = 0
            var opened = 0
            var dismissed = 0
            var resets = 0
            let controller = PermissionAuthorizationWindow(readState: { _ in
                reads += 1
                if regrant {
                    return reads == 3 ? .denied : .authorized
                }
                return reads < 3 ? .denied : .authorized
            }, openSettings: { _ in
                opened += 1
                return PermissionAuthorizationSettingsHandle(windowFrame: { parent.frame }, dismiss: { dismissed += 1 })
            }, resetAuthorization: { _ in resets += 1 })
            controller.show(.accessibility, colorScheme: .light)
            try await Task.sleep(for: .milliseconds(150))
            guard let panel = controller.window, panel.isVisible,
                  panel.sheetParent == nil, parent.attachedSheet == nil,
                  panel.styleMask.contains(.nonactivatingPanel),
                  panel.level == .floating, !panel.hidesOnDeactivate,
                  opened == 1, dismissed == 0,
                  resets == (regrant ? 0 : 1) else {
                fatalError("authorization is modal or dismissed before a fresh grant")
            }
            try assertAuthorizationSurface(panel, appearance: regrant ? "light-regrant" : "light")
            for _ in 0..<30 where controller.window != nil {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard controller.window == nil, dismissed == 1 else {
                fatalError("authorization completion failed to close the panel and its settings session")
            }
        }
        var pendingReset: CheckedContinuation<Void, Never>?
        var openedWhilePreparing = false
        let preparing = PermissionAuthorizationWindow(readState: { _ in .denied },
            openSettings: { _ in
                openedWhilePreparing = true
                return PermissionAuthorizationSettingsHandle(windowFrame: { parent.frame }, dismiss: {})
            }, resetAuthorization: { _ in
                await withCheckedContinuation { pendingReset = $0 }
            })
        preparing.show(.screenRecording, colorScheme: .light)
        while pendingReset == nil { await Task.yield() }
        guard !openedWhilePreparing else { fatalError("settings opened before stale entry reset completed") }
        // Closing while the reset is pending must not reopen settings when it returns.
        preparing.cancel()
        pendingReset?.resume()
        try await Task.sleep(for: .milliseconds(150))
        guard preparing.window == nil, !openedWhilePreparing else {
            fatalError("cancelled reset reopened the authorization flow")
        }
        var dismissed = false
        let cancelled = PermissionAuthorizationWindow(readState: { _ in .denied },
            openSettings: { _ in
                PermissionAuthorizationSettingsHandle(windowFrame: { parent.frame }, dismiss: { dismissed = true })
            }, resetAuthorization: { _ in })
        cancelled.show(.screenRecording, colorScheme: .dark)
        try await Task.sleep(for: .milliseconds(150))
        guard let darkPanel = cancelled.window else { fatalError("missing dark authorization panel") }
        try assertAuthorizationSurface(darkPanel, appearance: "dark")
        cancelled.window?.close()
        try await Task.sleep(for: .milliseconds(600))
        guard cancelled.window == nil, !dismissed else {
            fatalError("cancelling authorization should stop observation without dismissing System Settings")
        }
    }

    private static func assertAuthorizationAttachment() async throws {
        guard let screen = NSScreen.main else { fatalError("missing display") }
        var settingsFrame: CGRect?
        let controller = PermissionAuthorizationWindow(readState: { _ in .denied }, openSettings: { _ in
            PermissionAuthorizationSettingsHandle(windowFrame: { settingsFrame }, dismiss: {})
        }, resetAuthorization: { _ in })
        controller.show(.fullDiskAccess, colorScheme: .light)
        defer { controller.cancel() }

        // Even a cold launch that misses the old two-second deadline must attach.
        try await Task.sleep(for: .milliseconds(2200))
        guard let panel = controller.window, panel.isVisible, panel.isMovableByWindowBackground else {
            fatalError("waiting for Settings must leave a usable panel")
        }
        guard panel.frame.width == 300, panel.frame.height > PermissionCardLayout.cardHeight else {
            fatalError("waiting for Settings should use the standalone layout")
        }
        for display in [screen] + NSScreen.screens.filter({ $0 != screen }) {
            let visible = display.visibleFrame
            let frame = CGRect(x: visible.midX - 370, y: visible.midY - 300, width: 740, height: 600)
            settingsFrame = frame
            try await Task.sleep(for: .milliseconds(500))
            guard !panel.isMovableByWindowBackground,
                  panel.frame.minX == frame.minX, panel.frame.width == 300,
                  panel.frame.maxY == frame.maxY, panel.frame.height > PermissionCardLayout.cardHeight else {
                fatalError("authorization did not dock beside the permission list: \(panel.frame), \(frame)")
            }
            try assertDockedCard(panel)
            let moved = CGRect(x: frame.minX + 30, y: visible.maxY - 660, width: 700, height: 660)
            settingsFrame = moved
            try await Task.sleep(for: .milliseconds(300))
            guard visible.contains(panel.frame), panel.frame.minX == moved.minX,
                  panel.frame.width == 300, panel.frame.maxY == moved.maxY else {
                fatalError("authorization did not follow a moved and resized pane")
            }
            try assertDockedCard(panel)
        }
        settingsFrame = nil
        try await Task.sleep(for: .milliseconds(650))
        guard panel.isMovableByWindowBackground, panel.frame.width == 300 else {
            fatalError("the panel did not return to its standalone layout")
        }
    }

    private static func assertDockedCard(_ panel: NSPanel) throws {
        func findCard(_ view: NSView) -> PermissionCardHostingView? {
            if let card = view as? PermissionCardHostingView { return card }
            return view.subviews.lazy.compactMap(findCard).first
        }
        guard let content = panel.contentView, let card = findCard(content),
              card.bounds.size == CGSize(width: panel.frame.width - 32, height: 60),
              card.cardSnapshot()?.size == card.bounds.size,
              card.acceptsFirstMouse(for: nil), !card.mouseDownCanMoveWindow else {
            fatalError("the docked drag target or its preview is missing")
        }
        for x in [CGFloat(14), card.bounds.midX, card.bounds.maxX - 14] {
            let point = card.convert(NSPoint(x: x, y: card.bounds.midY), to: content.superview)
            guard content.hitTest(point) === card else { fatalError("the whole card must receive drags") }
        }
        let frame = panel.frame
        card.beginCardDrag()
        guard card.alphaValue == 0 else { fatalError("the source card must hide during a drag") }
        card.finishCardDrag(operation: [])
        guard panel.frame == frame, card.alphaValue == 1 else { fatalError("cancel must restore the docked card") }
    }

    private static func assertAuthorizationSurface(_ panel: NSPanel, appearance: String) throws {
        guard let surface = panel.contentView,
              panel.frame.width == 300, panel.frame.height > PermissionCardLayout.cardHeight, panel.hasShadow,
              surface.layer?.cornerRadius == 16, surface.layer?.masksToBounds == true else {
            fatalError("authorization window must fit its clipped glass with no transparent padding")
        }
        if #available(macOS 26, *), WindowSurface.usesNativeGlass {
            guard surface is NSGlassEffectView else { fatalError("authorization must use the native glass surface") }
        }
        let expectedAppearance: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        guard panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expectedAppearance else {
            fatalError("authorization glass appearance must match its content")
        }
        let capture = Process()
        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(panel.windowNumber), "build/authorization-\(appearance).png"]
        try capture.run()
        capture.waitUntilExit()
        guard capture.terminationStatus == 0 else { fatalError("authorization window capture failed") }
    }

    private static func assertDetailFillsPane(_ split: NSSplitViewController, window: NSWindow) {
        guard let hosting = split.splitViewItems[1].viewController.children.first else {
            fatalError("missing settings detail host")
        }
        let viewport = hosting.view.convert(hosting.view.bounds, to: nil)
        // The 52pt header is part of the full-height SwiftUI pane. The standard
        // AppKit title bar is transparent above both panes.
        let content = window.contentView!
        let bounds = content.convert(content.bounds, to: nil)
        guard abs(viewport.maxY - bounds.maxY) < 1,
              abs(viewport.minY - bounds.minY) < 1,
              abs(viewport.maxX - bounds.maxX) < 1,
              abs(viewport.minX - bounds.minX - SettingsMetrics.sidebarWidth - split.splitView.dividerThickness) < 1,
              viewport.height > 400 else {
            fatalError("Settings detail frame \(viewport) does not fill the pane in \(bounds)")
        }
    }

    private static func assertCommandReset(_ model: AppModel, root: URL) async throws {
        let preferences = model.preferences
        let settings = model.settings
        let tab = model.settingsTab
        defer { model.preferences = preferences; model.settings = settings; model.settingsTab = tab }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        for scenario in ["website", "category", "alias", "terminal", "search-command", "available"] {
            model.preferences = preferences
            model.settings = settings
            model.preferences.disabledBuiltInCommands = []
            let id = "clipboard"
            let custom = "c2"
            model.preferences.commandKeywords = [id: custom]
            model.preferences.aliases = []
            switch scenario {
            case "website": model.preferences.commandKeywords["yt"] = "cb"
            case "category": model.preferences.commandKeywords["calculator"] = "cb"
            case "alias": model.preferences.aliases = [LauncherAlias(alias: "CB", kind: "shortcut", target: "Daily")]
            case "terminal": model.settings.terminalKeyword = "cb"
            case "search-command": model.preferences.commandKeywords["ai"] = "cb"
            default: break
            }
            let before = model.preferences.commandKeywords
            model.settingsRouter.selectTab(.shortcuts)
            let size = NSSize(width: SettingsMetrics.detailMinimumWidth, height: 680)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: ShortcutsSettingsView(app: model, query: SettingsTab.clipboard.title)
                .frame(width: size.width, height: size.height))
            window.contentView = host
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            let views = descendants(window.contentView!)
            guard let field = views.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable && $0.stringValue == custom }) else {
                fatalError("Missing command editor for reset scenario: \(scenario)")
            }
            precondition(!views.contains { $0 is SettingsMoreMenuAnchorView }, "Shortcut rows must not expose reset menus")
            // Exercise preference restoration directly, independently of row presentation.
            _ = try model.commandCoordinator.resetLauncherKeyword(for: id).get()
            try await Task.sleep(for: .milliseconds(150))
            let restored = try AppModel(root: root)
            let expected = before.filter { $0.key != id }
            precondition(model.preferences.commandKeywords == expected && restored.preferences.commandKeywords == expected)
            precondition(field.stringValue == "cb" && restored.commandKeyword(id) == "cb")
            let launcher = LauncherModel(app: restored, searchProviders: [])
            launcher.query = "cb"
            precondition(launcher.results.contains { $0.target == TargetRef(kind: "search-command", identifier: id) })
            launcher.inputText = "cb report"
            if scenario == "available" {
                precondition(launcher.isClipboardScope)
            } else {
                precondition(!launcher.hasScope && launcher.results.count == 2, "Expected both choices for \(scenario)")
                let row = launcher.results.first { $0.target.identifier == id }!
                launcher.execute(row, action: .open)
                precondition(launcher.isClipboardScope && launcher.inputText == "report")
            }
        }
        precondition(NSLocalizedString("撤销", comment: "") != NSLocalizedString("撤销 MCP 授权", comment: "") ||
                     Bundle.main.preferredLocalizations.first != "en", "Revoke must not reuse the edit-menu Undo translation")
        print("Command resets preserved shared keywords, selection and storage")
    }

    private static func assertCommandTabsAndGlobalSearch(_ window: NSWindow, model: AppModel) async throws {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func fields() -> [NSTextField] {
            descendants(window.contentView!).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        }
        func keywords() -> Set<String> { Set(fields().map(\.stringValue)) }
        func capture(_ name: String) throws {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-l", String(window.windowNumber), "build/command-tabs-\(name).png"]
            try capture.run()
            capture.waitUntilExit()
            precondition(capture.terminationStatus == 0, "failed to capture native command controls")
        }
        precondition(model.settingsRouter.selectedTab == .shortcuts)
        precondition(keywords().isSuperset(of: ["link", "ai", "menu", "cb"]) && keywords().isDisjoint(with: ["prev", "next"]))
        precondition(AppModel.searchCommands.first { $0.0 == "quickLinks" }?.1 == "搜索快速链接")
        try capture("search")
        model.settingsRouter.selectTab(.quicklinks)
        try await Task.sleep(for: .milliseconds(300))
        precondition(keywords().isSuperset(of: ["ql", "qlc"]) && keywords().isDisjoint(with: ["link", "@quicklinks"]))
        model.settingsRouter.selectTab(.apps)
        try await Task.sleep(for: .milliseconds(300))
        precondition(keywords().isSuperset(of: ["app", "menu"]) && !keywords().contains("ql"))
        model.settingsRouter.selectTab(.shortcutAliases)
        try await Task.sleep(for: .milliseconds(300))
        precondition(keywords().contains("sc") && !keywords().contains("app"))
        var expandSearch: (() -> Void)?
        SettingsPageSearch.onSearchButton = { id, _, expand in
            if id == "command-search" { expandSearch = expand }
        }
        defer { SettingsPageSearch.onSearchButton = nil }
        model.settingsRouter.selectTab(.builtIn)
        try await Task.sleep(for: .milliseconds(400))
        precondition(model.settingsRouter.selectedTab == .chrome && model.settingsRouter.extensionPath == [.builtInWebSearch])
        precondition(keywords().contains("go") && !keywords().contains("ql"))
        try capture("built-in")
        expandSearch?()
        try await Task.sleep(for: .milliseconds(220))
        guard let search = fields().first(where: { $0.placeholderString == NSLocalizedString("搜索指令或名称", comment: "") }) else {
            fatalError("missing global command search")
        }
        precondition(fields().filter { $0.placeholderString == search.placeholderString }.count == 1)
        guard let editor = search.currentEditor() else {
            preconditionFailure("Opening command search must focus it without a second click")
        }
        editor.selectAll(nil)
        editor.insertText("搜索")
        try await Task.sleep(for: .milliseconds(400))
        precondition(!keywords().contains("ql") && keywords().contains("go"), "Only web commands belong on this page")
        try capture("global-search")
        editor.selectAll(nil)
        editor.insertText("no-command-matches-179259")
        try await Task.sleep(for: .milliseconds(400))
        precondition(fields().count == 2, "unmatched search must leave only the sidebar and command search fields")
        model.editCommand("quickLinks")
        try await Task.sleep(for: .milliseconds(400))
        precondition(model.settingsRouter.selectedTab == .quicklinks)
        precondition(keywords().contains("ql") && !keywords().contains("go"))
        precondition(fields().first(where: { $0.stringValue == "ql" })?.currentEditor() != nil)
        model.editCommand("files")
        try await Task.sleep(for: .milliseconds(400))
        precondition(model.settingsRouter.selectedTab == .search)
        precondition(keywords().contains("file"))
        precondition(fields().first(where: { $0.stringValue == "file" })?.currentEditor() != nil)
        model.editCommand("calculatorHistory")
        try await Task.sleep(for: .milliseconds(400))
        precondition(model.settingsRouter.selectedTab == .calculator)
        precondition(keywords().contains("calc"))
        precondition(fields().first(where: { $0.stringValue == "calc" })?.currentEditor() != nil)
        model.editCommand("go")
        try await Task.sleep(for: .milliseconds(400))
        precondition(keywords().contains("go") && !keywords().contains("ql"))
        precondition(fields().first(where: { $0.stringValue == "go" })?.currentEditor() != nil)
        print("Command tabs, ql label, global cross-tab search, empty results and edit focus passed")
    }

    private static func assertSettingsChrome(_ window: NSWindow, appearance: String) async throws {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func check() {
            window.contentView?.layoutSubtreeIfNeeded()
            let views = descendants(window.contentView!)
            let buttons = views.compactMap { $0 as? NSButton }.filter {
                $0.title == NSLocalizedString("恢复默认", comment: "") && !$0.isHiddenOrHasHiddenAncestor
            }
            precondition(!buttons.isEmpty)
            precondition(!views.contains { ($0 as? SettingsChoiceAnchorView)?.itemTitles == CommandsAndAliasesTab.allCases.map(\.title) },
                         "Launcher pages must not duplicate navigation in a dropdown")
            for button in buttons {
                precondition(button.controlSize == .large, "focus transitions must not reset button size")
                precondition(abs(button.bounds.height - 28) < 0.5, "native button must have the same 28pt surface height as inputs")
                let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                let fields = views.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
                precondition(fields.contains { field in
                    let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
                    return abs(point.y - center.y) < 1
                }, "input and reset button must stay vertically aligned")
            }
        }
        func capture(_ state: String) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", String(window.windowNumber), "build/settings-chrome-\(appearance)-\(state).png"]
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
        }
        // Other desktop apps can activate while this standalone harness runs.
        window.makeKey()
        precondition(window.isKeyWindow)
        check()
        try capture("active")
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(250))
        precondition(!window.isKeyWindow, "must exercise loss of key-window status")
        check()
        try capture("inactive")
        other.close()
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(250))
        // Other desktop apps can activate while this standalone harness runs.
        window.makeKey()
        precondition(window.isKeyWindow)
        check()
        try capture("restored")
    }

    private static func assertSettingsScrolling(_ app: AppModel) async throws {
        app.settingsRouter.selectedTab = .general
        let window = SettingsWindow.make(app: app)
        window.setContentSize(SettingsMetrics.windowMinimumSize)
        let host = window.contentView!
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        for appearance in ["light", "dark"] {
            app.preferences.appearance = appearance
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            let panes = descendants(host).compactMap { $0 as? NSScrollView }.filter { $0.bounds.height > 300 }
            precondition(panes.count == 2)
            for pane in panes {
                precondition(abs(pane.contentSize.width - pane.bounds.width) < 1, "Settings scroller took layout space")
                let travel = pane.documentView!.bounds.height - pane.contentSize.height
                precondition(travel > 0)
                pane.contentView.scroll(to: NSPoint(x: 0, y: appearance == "light" ? travel : 0))
                pane.reflectScrolledClipView(pane.contentView)
            }
            func capture(_ state: String) throws -> NSBitmapImageRep {
                host.layoutSubtreeIfNeeded()
                precondition(!window.isVisible && !NSApp.isActive)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/settings-scroll-\(appearance)-\(state).png"))
                return bitmap
            }
            try await Task.sleep(for: .milliseconds(150))
            let moving = try capture("moving")
            try await Task.sleep(for: .milliseconds(650))
            let idle = try capture("idle")
            let scale = CGFloat(moving.pixelsWide) / host.bounds.width
            for pane in panes {
                let edge = pane.convert(pane.bounds, to: host).maxX
                let y = Int((appearance == "light" ? host.bounds.height - 24 : 120) * scale)
                func change(_ inset: CGFloat) -> CGFloat {
                    let x = Int((edge - inset) * scale)
                    func brightness(_ image: NSBitmapImageRep) -> CGFloat {
                        image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!.brightnessComponent
                    }
                    return abs(brightness(moving) - brightness(idle))
                }
                precondition(change(4) > 0.03 && change(8) < 0.02, "Expected a fading indicator at \(edge) in \(appearance)")
            }
        }
    }

    private static func assertLazyCommandSections() async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.systemSettingsEnabled = true
        let groups = SystemSettingCatalog.grouped()
        let first = groups.first!.panes.first!.id.rawValue
        let last = groups.last!.panes.last!.id.rawValue
        app.preferences.systemSettingAliases = [first: "start", last: "end"]
        app.preferences.quicklinks = (0..<40).map {
            Quicklink(name: "Link \($0)", template: "https://example.com/\($0)", keyword: "link\($0)")
        }
        app.preferences.settingsPageAliases = [SettingsTab.general.rawValue: "general"]
        app.settingsRouter.selectedTab = .systemSettings
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: SettingsMetrics.detailMinimumWidth, height: 580),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SettingsView(app: app))
        panel.contentView = host
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func visible(_ keyword: String) -> Bool {
            descendants(host).compactMap { $0 as? NSTextField }.contains { field in
                let frame = field.convert(field.bounds, to: host)
                return field.isEditable && field.stringValue == keyword && host.bounds.contains(frame)
                    && frame.minY > SettingsMetrics.headerHeight
            }
        }

        func recorders() -> Set<ObjectIdentifier> {
            Set(descendants(host).compactMap { ($0 as? HotKeyRecorderField).map(ObjectIdentifier.init) })
        }
        func waitForRow(_ keyword: String) async throws {
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(30))
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
                if visible(keyword), app.settingsRouter.pendingCommandEditID == nil { return }
            }
            preconditionFailure("Failed to reveal command \(keyword)")
        }

        for (tab, keyword) in [(SettingsTab.systemSettings, "start"), (.settingsPages, "general"),
                               (.commands, "sw"), (.builtIn, "go"), (.quicklinks, "link0")] {
            // SwiftUI can retain the outgoing highlighted card until the next display pass.
            let outgoing = recorders()
            app.settingsRouter.selectTab(tab)
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            if tab == .systemSettings {
                // The first pane must be visible without a disclosure or highlight.
                precondition(app.settingsRouter.highlightTargetID == nil)
            } else if tab == .commands {
                app.settingsRouter.triggerHighlight("hotkey-global-windowSearch")
            }
            try await waitForRow(keyword)
            if tab == .commands { precondition(app.settingsRouter.selectedTab == .shortcuts) }
            // A departing subpage retains its editors during the slide-out transition.
            let count = recorders().subtracting(outgoing).count
            precondition(count > 0)
            switch tab {
            case .systemSettings:
                let keyword = app.commandKeyword(PanelCommand.systemSettings.id)
                let fields = descendants(host).compactMap { $0 as? NSTextField }
                precondition(fields.filter { $0.isEditable && $0.stringValue == keyword }.count == 1,
                             "Expected one System Settings panel command")
                precondition(count < SystemSettingCatalog.all.count + 1, "Expected lazy pane mounting, got \(count)")
                for (id, alias) in [(last, "end"), (first, "start"), (last, "end")] {
                    app.settingsRouter.triggerHighlight("sys-setting-" + id)
                    try await waitForRow(alias)
                }
            case .builtIn:
                let command = KeywordCommand.builtIn.last!
                app.settingsRouter.navigate(to: .commands(tab: .builtIn, editCommandID: command.keyword))
                try await waitForRow(command.keyword)
            case .quicklinks:
                precondition(count < app.preferences.quicklinks.count + AppModel.quicklinkCommandIDs.count)
                let link = app.preferences.quicklinks.last!
                app.settingsRouter.triggerHighlight("quicklink-" + link.id.uuidString)
                try await waitForRow("link39")
            default: break
            }
        }
        // A deep link may arrive while the previous tab is still waiting to mount its editors.
        app.settingsRouter.selectTab(.commands)
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        app.settingsRouter.navigate(to: .commands(tab: .builtIn, editCommandID: "x"))
        try await waitForRow("x")
        precondition(!panel.isVisible && !NSApp.isActive)
    }

    private static func assertRowActions() async throws {
        let clear = SettingsMoreMenuItem.action("Clear", icon: "xmark", disabled: true) {}
        let edit = SettingsMoreMenuItem.action("Edit", icon: "edit-3") {}
        let delete = SettingsMoreMenuItem.action("Delete", icon: "trash") {}
        let host = NSHostingView(rootView: SettingsRowActions(items: []))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 40),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let cases: [([SettingsMoreMenuItem], Int)] = [
            ([], 0), ([clear, .divider, clear], 0), ([clear, .divider, edit], 1),
            ([edit, clear, .divider, delete], 2), ([edit], 1), ([clear], 0)
        ]
        for (items, count) in cases {
            host.rootView = SettingsRowActions(items: items)
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            let menus = descendants(host).compactMap { $0 as? SettingsMoreMenuAnchorView }
            precondition(menus.count == (count > 1 ? 1 : 0))
            precondition(host.fittingSize.width == (count == 0 ? 0 : SettingsMetrics.rowActionSize),
                         "Unexpected action width for \(count) enabled items: \(host.fittingSize)")
        }

        // Only the action can paint in this row. Both types must stay visible through editing.
        func render(_ items: [SettingsMoreMenuItem], editing: Bool) async throws -> Data {
            let row = SettingsCommandRow(title: "Test", actions: items, editing: editing) {
                Color.clear
            } controls: {
                Color.clear.frame(width: 8)
            }
            let view = NSHostingView(rootView: row.frame(width: 80, height: 40).background(Color.white).environment(\.colorScheme, .light))
            window.contentView = view
            try await Task.sleep(for: .milliseconds(50))
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            // Compare the pixels, excluding variable PNG container metadata.
            return Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        let empty = try await render([], editing: false)
        for items in [[edit, clear], [edit, delete]] {
            let idle = try await render(items, editing: false)
            let editing = try await render(items, editing: true)
            precondition(idle != empty && editing == idle, "Command row actions must stay visible through editing")
        }
    }

    private static func assertCommandRows() async throws {
        precondition(HotKeyRecorderField.keyCaps(for: "⇧ [") == ["⇧", "["])
        precondition(HotKeyRecorderField.keyCaps(for: "⌃⌥⇧⌘ Space") == ["⌃", "⌥", "⇧", "⌘", "Space"])
        precondition(HotKeyRecorderField.keyCaps(for: "⌥ ⌥") == ["⌥", "×2"])
        precondition(HotKeyRecorderField.keyCaps(for: "F1") == ["F1"])
        precondition(HotKeyRecorderField.keyCaps(for: "").isEmpty)
        try await assertRowActions()
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(SettingsTab.allCases.count == 33 && Set(SettingsTab.allCases).count == 33)
        precondition(!SettingsTab.allCases.contains(.commands))
        precondition(ShortcutsSettingsView.panels.allSatisfy { !["windowPreviousDisplay", "windowNextDisplay"].contains($0.id) })
        for (id, alias, tab) in [("link", "link", SettingsTab.chrome), ("ai", "ai", .agent)] {
            precondition(ShortcutsSettingsView.panels.filter { $0.id == id }.count == 1)
            precondition(app.commandKeyword(id) == alias)
            precondition(CommandsAndAliasesExtensionDescriptor.destination(id) == .tab(tab, highlightID: "command-" + id))
        }
        assertMenuBarInlineList(app)
        try await assertTrailingShortcuts(app)
        app.preferences.disabledSearchCommands.insert("shortcuts")
        app.preferences.searchCommandHotKeys = ["files": .init(code: 3, modifiers: 4608, label: "⌃⇧ F")]
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        for scheme in [ColorScheme.light, .dark] {
            for width in [SettingsMetrics.detailMinimumWidth, SettingsMetrics.windowInitialSize.width - SettingsMetrics.sidebarWidth] {
                let size = NSSize(width: width, height: 420)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: DSSectionCard(inset: DSSpacing.md) {
                    ForEach(PanelCommand.searches) { panel in
                        LauncherSearchCommandRow(app: app, commandID: panel.id)
                    }
                }
                .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
                .environment(\.isShortcutsSettingsPage, true)
                .frame(width: width, height: size.height)
                .background(SolidWindowPalette.settingsWindowBackground(scheme))
                .environment(\.colorScheme, scheme))
                window.contentView = host
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                precondition(!window.isVisible && !NSApp.isActive)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/command-rows-\(scheme)-\(Int(width)).png"))
                let views = descendants(host)
                let fields = views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
                let recorders = views.compactMap { $0 as? HotKeyRecorderField }
                precondition(Set(fields.map(\.stringValue)) == ["app", "file", "ql", "sc", "contact", "newcontact", "contacts"])
                precondition(recorders.count == PanelCommand.searches.count && recorders.allSatisfy { $0.bounds.height == DSSizing.shortcutHeight })
                precondition(recorders.contains { $0.label == "⌃⇧ F" && $0.bounds.width == DSSizing.shortcutColumn })
                let frames = recorders.map { $0.convert($0.bounds, to: host) }.sorted { $0.midY < $1.midY }
                for (first, second) in zip(frames, frames.dropFirst()) {
                    precondition(abs(second.midY - first.midY - DSSizing.commandRow) <= 1 && abs(second.minX - first.minX) <= 1,
                                 "Command rows must use the standard height and align: \(frames)")
                }
                for field in fields {
                    let rect = field.convert(field.bounds, to: host)
                    // The native editor extends 2pt beyond the text on each side.
                    let textStart = rect.minX + 2
                    precondition(frames.contains {
                        abs($0.midY - rect.midY) <= 1 && rect.maxX < $0.minX && abs($0.minX + DSSpacing.xs - textStart - (DSSizing.aliasColumn + DSSpacing.xs)) <= 1
                    }, "Keyword and shortcut text must align to the shared alias and recorder slots: \(rect), \(frames)")
                }
                let bound = recorders.first { !$0.label.isEmpty }!
                let original = bound.convert(bound.bounds, to: host)
                bound.onHover?(true)
                bound.onVisualStateChange?(true, false)
                try await Task.sleep(for: .milliseconds(60))
                host.layoutSubtreeIfNeeded()
                let focused = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: focused)
                let scale = CGFloat(bitmap.pixelsWide) / width
                let x = Int((original.maxX - 14) * scale)
                let y = Int((host.isFlipped ? original.midY : host.bounds.height - original.midY) * scale)
                precondition(abs(bitmap.colorAt(x: x, y: y)!.redComponent - focused.colorAt(x: x, y: y)!.redComponent) > 0.05)
                precondition(bound.convert(bound.bounds, to: host) == original)
                bound.onVisualStateChange?(false, false)
                bound.onHover?(false)
            }
        }
        try assertQuicklinkActions(app)
        try await assertCommandPages(app)
        try await assertSnippetRows()
        app.settings.enabledSources.insert(.chrome)
        app.browserSearch.tabsEnabled = [.chrome]
        let launcher = LauncherModel(app: app, searchProviders: [])
        _ = try app.commandCoordinator.saveLauncherKeyword("", for: "tabs").get()
        launcher.query = "st example"
        precondition(!launcher.isTabScope)
        launcher.enterBrowserSearch("tabs", query: "example")
        precondition(launcher.isTabScope && launcher.inputText == "example")
        for slot in [GlobalHotKeySlot.windowSearch, .clipboard, .agent] {
            let id = slot.commandID!
            let previous = slot.shortcut(in: app.preferences)
            let saved = try app.commandCoordinator.saveLauncherKeyword(" ", for: id).get()
            precondition(saved.isEmpty && app.commandKeyword(id).isEmpty && slot.shortcut(in: app.preferences) == previous)
            app.shortcutCoordinator.clearGlobal(slot)
            let reopened = try AppModel(root: root)
            precondition(reopened.commandKeyword(id).isEmpty && reopened.isSearchCommandEnabled(id))
            precondition(slot.shortcut(in: reopened.preferences) == .unassignedGlobal)
            precondition(slot.shortcut(in: reopened.preferences).menuKeyEquivalent.isEmpty)
            let restored = try reopened.commandCoordinator.resetLauncherKeyword(for: id).get()
            precondition(restored.changed && !restored.value.isEmpty)
            precondition(slot.shortcut(in: reopened.preferences) == .unassignedGlobal)
        }
        print("Offscreen command keyword and shortcut alignment passed in both appearances")
    }

    private static func assertSnippetRows() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-snippets-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.preferences.snippetsEnabled)
        app.settingsRouter.selectedTab = .snippets
        let snippet = Snippet(name: "工作邮箱", content: "hello@example.com", keyword: ";mail")
        app.upsertSnippet(snippet)
        let disabled = Snippet(name: "备用邮箱", content: "other@example.com", keyword: ";other", enabled: false)
        app.upsertSnippet(disabled)
        precondition(SnippetSearch.search(";other", in: app.snippets).first?.snippet.id == disabled.id)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        for scheme in [ColorScheme.light, .dark] {
            for width in [SettingsMetrics.detailMinimumWidth, SettingsMetrics.windowInitialSize.width - SettingsMetrics.sidebarWidth] {
                let size = NSSize(width: width, height: 1220)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: SettingsView(app: app)
                    .frame(width: width, height: size.height)
                    .background(SolidWindowPalette.settingsWindowBackground(scheme))
                    .environment(\.colorScheme, scheme))
                window.contentView = host
                try await Task.sleep(for: .milliseconds(180))
                host.layoutSubtreeIfNeeded()
                precondition(!window.isVisible && !NSApp.isActive)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/snippet-rows-\(scheme)-\(Int(width)).png"))
                let views = descendants(host)
                let fields = views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
                let recorders = views.compactMap { $0 as? HotKeyRecorderField }
                let menus = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
                var firstColumn: CGFloat?
                var snippetCenters: [CGFloat] = []
                for keyword in ["sn", "snc", "snm", ";mail", ";other"] {
                    guard let field = fields.first(where: { $0.stringValue == keyword }) else {
                        fatalError("Missing keyword \(keyword)")
                    }
                    let rect = field.convert(field.bounds, to: host)
                    func aligned(_ view: NSView) -> Bool {
                        abs(view.convert(view.bounds, to: host).midY - rect.midY) <= 1
                    }
                    guard let recorder = recorders.first(where: aligned) else {
                        fatalError("Missing shortcut for \(keyword)")
                    }
                    let menu = menus.first(where: aligned)
                    let frame = recorder.convert(recorder.bounds, to: host)
                    precondition(rect.maxX < frame.minX)
                    if let menu {
                        precondition(menu.convert(menu.bounds, to: host).minX > frame.maxX)
                    }
                    precondition(frame.width > 0 && frame.height == DSSizing.shortcutHeight)
                    precondition(recorder.placeholder == L10n.text("录制快捷键"))
                    // Idle fields blend into the card, including the former input borders.
                    let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
                    let y = Int((host.isFlipped ? frame.midY : host.bounds.height - frame.midY) * scale)
                    let card = bitmap.colorAt(x: Int((frame.minX - 4) * scale), y: y)!
                    for rightEdge in [rect.midX + DSSizing.aliasColumn / 2, frame.maxX] {
                        for inset in [0.5, 3] {
                            let pixel = bitmap.colorAt(x: Int((rightEdge - inset) * scale), y: y)!
                            precondition(abs(pixel.redComponent - card.redComponent) < 0.01,
                                         "Idle command inputs must be transparent for \(keyword) in \(scheme)")
                        }
                    }
                    precondition(abs((firstColumn ?? rect.minX) - rect.minX) <= 1)
                    firstColumn = rect.minX
                    if keyword.hasPrefix(";") {
                        snippetCenters.append(frame.midY)
                        precondition(menu?.itemTitles == [L10n.text("编辑"), L10n.text("停用", table: .launcher), L10n.text("删除")])
                        precondition(!recorder.allowsDoubleTapModifier && !recorder.allowsPlainKey)
                    } else {
                        precondition(menu == nil, "Feature pages must not offer command resets")
                    }
                }
                let cellHeight = DSTypography.Token.cellTitle.lineHeight + DSTypography.Token.cellSubtitle.lineHeight
                    + DSSpacing.cellTextGap + 2 * DSSpacing.md
                precondition(abs(snippetCenters[1] - snippetCenters[0]) == cellHeight,
                             "Snippet preview spacing must match a standard two-line cell")
            }
        }
    }

    private static func assertTrailingShortcuts(_ app: AppModel) async throws {
        let original = app.preferences
        defer { app.preferences = original }
        GlobalHotKeySlot.launcher.write(.init(code: 49, modifiers: 256, label: "⌘ Space"), into: &app.preferences)
        app.preferences.windowManagementEnabled = true
        app.preferences.windowRooms = [
            WindowRoom(name: "Short", hotKey: .init(code: 122, modifiers: 0, label: "F1")),
            WindowRoom(name: "Empty", isEnabled: false),
            WindowRoom(name: "Long", hotKey: .init(code: 49, modifiers: 7680, label: "⌃⌥⇧⌘ Space"))
        ]
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let size = NSSize(width: SettingsMetrics.detailMinimumWidth, height: 640)
        let trailingEdge = size.width - SettingsMetrics.contentHorizontalPadding - SettingsMetrics.rowHorizontalPadding
        for scheme in [ColorScheme.light, .dark] {
            let pages = [
                ("general", AnyView(GeneralSettingsView(app: app).toggleStyle(.settingsSwitch)), 1),
                ("terminal", AnyView(TerminalExtensionSettingsView(app: app)), 1),
                ("rooms", AnyView(WindowRoomsSection(app: app).padding(.horizontal, SettingsMetrics.contentHorizontalPadding)), 3)
            ]
            for (name, page, count) in pages {
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height)
                    .background(SolidWindowPalette.settingsWindowBackground(scheme))
                    .environment(\.colorScheme, scheme))
                window.contentView = host
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                precondition(!window.isVisible && !NSApp.isActive)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/trailing-shortcut-\(name)-\(scheme).png"))
                let views = descendants(host)
                if name == "rooms" {
                    let keywords = views.compactMap { $0 as? NSTextField }.filter {
                        $0.isEditable && $0.bounds.width <= SettingsMetrics.aliasInputWidth
                    }
                    let starts = keywords.map { $0.convert($0.bounds, to: host).minX }
                    precondition(starts.count == count && starts.allSatisfy { abs($0 - starts[0]) <= 1 },
                                 "Room shortcuts must not displace keyword fields: \(starts)")
                }
                let recorders = views.compactMap { $0 as? HotKeyRecorderField }
                precondition(recorders.count == count)
                for recorder in recorders {
                    let frame = recorder.convert(recorder.bounds, to: host)
                    if name == "rooms" {
                        let menus = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
                        let menu = menus.first {
                            let bounds = $0.convert($0.bounds, to: host)
                            return abs(bounds.midY - frame.midY) <= 1 && bounds.minX > frame.maxX
                        }
                        let room = app.preferences.windowRooms.first { ($0.hotKey?.label ?? "") == recorder.label }!
                        let action = room.isEnabled ? L10n.text("停用", table: .launcher) : L10n.text("启用")
                        precondition(menu?.itemTitles == [L10n.text("恢复"), L10n.text("编辑"), L10n.text("复制"), action, L10n.text("删除")])
                    } else if name == "general" {
                        precondition(abs(frame.width - DSShortcutValue.cardWidth(app.preferences.hotKeyLabel)) <= 1, "Standalone recorder must hug the card: \(frame)")
                        precondition(frame.maxX + 6 + DSSizing.shortcutHeight == trailingEdge)
                    } else {
                        precondition(frame.width == DSSizing.shortcutColumn && frame.maxX == trailingEdge - DSSizing.iconButtonSize - DSSpacing.sm,
                                     "Unexpected terminal shortcut slot: \(frame)")
                    }
                    recorder.onVisualStateChange?(true, false)
                    try await Task.sleep(for: .milliseconds(40))
                    host.layoutSubtreeIfNeeded()
                    precondition(recorder.convert(recorder.bounds, to: host) == frame)
                    recorder.onVisualStateChange?(false, false)
                }
            }
        }
    }

    private static func assertQuicklinkActions(_ app: AppModel) throws {
        let item = Quicklink(name: "Docs", template: "https://example.org/{query}?text={clipboard}",
                             keyword: "docs", applicationPath: "/Applications/Safari.app", iconSymbol: "book", tag: "Work")
        let page = CommandsAndAliasesSettingsView(app: app, selectedTab: .quicklinks)
        let shortcut = CommandShortcut(app: app, panel: .quicklink(item.id))
        let actions = page.quicklinkActions(item, shortcut: shortcut)
        var editor: QuicklinkForm?
        app.onOpenLauncherForm = { if case .quicklink(let draft) = $0 { editor = draft } }
        defer { app.onOpenLauncherForm = nil }
        actions.edit()
        guard let editor else { throw CocoaError(.coderValueNotFound) }
        precondition(editor.direct && !editor.isNew && editor.id == item.id && editor.template == item.template)
        app.preferences.quicklinks = [item]
        actions.delete()
        precondition(app.preferences.quicklinks.isEmpty)
    }

    private static func assertCommandPages(_ app: AppModel) async throws {
        app.preferences.voiceInputHotKey = SettingsPreferences.defaultVoiceInputHotKey
        app.calendarEnabled = true
        app.preferences.notepadEnabled = true
        app.preferences.windowManagementEnabled = true
        app.preferences.systemActionsEnabled = true
        app.preferences.systemSettingsEnabled = true
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        app.preferences.quicklinks = [
            Quicklink(name: "Gemini", template: "https://gemini.google.com/app", keyword: "gm"),
            Quicklink(name: "Search", template: "asky://search?q=" + String(repeating: "long", count: 80), keyword: "ex")
        ]
        let pages: [(SettingsTab, [String])] = [
            (.general, []), (.clipboard, ["cb"]), (.windows, ["wm", "sw"]), (.systemActions, ["sa"]),
            (.calendar, ["cal", "caln", "cals"]),
            (.colorPicker, ["co", "coh"]), (.chrome, ["bm", "st", LauncherInputState.browserHistoryKeyword, "link"]), (.snippets, ["sn", "snc", "snm"]),
            (.notepad, ["note", "nc", "ns"]), (.quicklinks, ["ql", "qlc", "gm", "ex"]),
            (.contacts, ["contact", "newcontact", "contacts"]),
            (.calculator, ["math", "unit", "fx", "calc"]),
            (.shortcuts, ["sw", "cb", "newchat", "menu", "link", "ai", "math", "unit", "fx", "calc", "co", "coh", "bm", "st", LauncherInputState.browserHistoryKeyword]
                + BuiltInSearchFeature.screenshot.commandIDs.map { app.commandKeyword($0) }
                + ([PanelCommand.systemSettings] + PanelCommand.featurePanels + PanelCommand.calendarCommands).map { app.commandKeyword($0.id) })
        ]
        for scheme in [ColorScheme.light, .dark] {
            for (tab, keywords) in pages {
                let height: CGFloat = switch tab {
                case .chrome: 950
                case .windows: 1460 // Include both command groups and the inline rooms card.
                case .shortcuts, .systemActions: 1000
                default: 680
                }
                let size = NSSize(width: SettingsMetrics.detailMinimumWidth, height: height)
                app.settingsRouter.selectedTab = tab
                let name = tab.rawValue
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let probe = DSActionProbe()
                let host = NSHostingView(rootView: SettingsView(app: app)
                    .environment(\.dsActionProbe, probe)
                    .frame(width: size.width, height: size.height)
                    .background(SolidWindowPalette.settingsWindowBackground(scheme))
                    .environment(\.colorScheme, scheme))
                window.contentView = host
                try await Task.sleep(for: .milliseconds(180))
                host.layoutSubtreeIfNeeded()
                precondition(!window.isVisible && !NSApp.isActive)
                if tab == .shortcuts {
                    guard let expand = probe.actions[L10n.text("指令与快捷键")] else { fatalError("Missing shortcut disclosure") }
                    precondition(probe.actions["shortcut-filter"] != nil && probe.actions["shortcut-scope"] == nil)
                    expand()
                    try await Task.sleep(for: .milliseconds(400))
                    host.layoutSubtreeIfNeeded()
                    let modules = Set(ShortcutsSettingsView.commandIDs.map { ShortcutsSettingsView.module($0) })
                    for tab in modules {
                        guard let reveal = probe.actions[tab.title] else { fatalError("Missing module " + tab.title) }
                        reveal()
                    }
                    // Layout all expanded branches before comparing AppKit row positions.
                    // On a busy runner, the first layout starts their disclosure animations.
                    for _ in 0..<30 {
                        try await Task.sleep(for: .milliseconds(80))
                        host.layoutSubtreeIfNeeded()
                        let frames = descendants(host).compactMap { $0 as? HotKeyRecorderField }
                            .map { $0.convert($0.bounds, to: host).midY }.sorted()
                        let expected = ShortcutsSettingsView.commandIDs.filter { app.isCommandAvailable($0) }.count + 2
                        if frames.count == expected && zip(frames, frames.dropFirst()).allSatisfy({ $1 - $0 >= DSSizing.commandRow - 1 }) {
                            break
                        }
                    }
                }
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/command-page-\(name)-\(scheme).png"))
                let views = descendants(host)
                let fields = views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
                let recorders = views.compactMap { $0 as? HotKeyRecorderField }
                let actionAliases = fields.filter {
                    (tab == .systemActions || tab == .windows) && $0.stringValue.isEmpty && $0.bounds.width <= SettingsMetrics.aliasInputWidth
                }
                let standalone = tab == .shortcuts ? 2 : (tab == .general ? 1 : 0)
                let expected = switch tab {
                case .shortcuts: ShortcutsSettingsView.commandIDs.filter { app.isCommandAvailable($0) }.count + standalone
                case .windows: keywords.count + actionAliases.count
                default: keywords.count + standalone + actionAliases.count
                }
                precondition(recorders.count == expected,
                             "Expected \(expected) recorders on \(name), found \(recorders.count)")
                let contentTop = SettingsPageLayout.headerHeight + SettingsMetrics.contentTopSpacing
                if tab == .general {
                    let launcher = recorders[0].convert(recorders[0].bounds, to: host)
                    let top = host.isFlipped ? launcher.minY : host.bounds.height - launcher.maxY
                    let firstCenter = contentTop + DSSpacing.md + DSTypography.Token.sectionHeader.lineHeight + DSSpacing.sm
                    let expectedCenter = firstCenter + 3.5 * DSSizing.cellSingleHeight
                    precondition(abs(top + launcher.height / 2 - expectedCenter) <= 1)
                }
                if tab == .shortcuts {
                    let voice = recorders.filter { $0.label == app.preferences.voiceInputHotKey.label }
                    precondition(voice.count == 1 && voice[0].onClear != nil && voice[0].allowsDoubleTapModifier)
                    guard let scroll = voice.first?.enclosingScrollView else { preconditionFailure("No shortcut scroll view") }
                    precondition(recorders.allSatisfy { $0.enclosingScrollView === scroll })
                    let sorted = recorders.map { $0.convert($0.bounds, to: host) }.sorted {
                        host.isFlipped ? $0.minY < $1.minY : $0.minY > $1.minY
                    }
                    let bannerSpace: CGFloat = app.shortcutBannerDismissed ? 0 : 66 + SettingsMetrics.sectionSpacing
                    let firstCenter = contentTop + bannerSpace + DSSizing.commandRow / 2
                    let center = host.isFlipped ? sorted[0].midY : host.bounds.height - sorted[0].midY
                    precondition(abs(center - firstCenter) <= 1)
                    let edge = size.width - DSSpacing.lg - DSSpacing.cardRowHorizontalPadding
                    for field in sorted.prefix(2) {
                        precondition(field.maxX == edge - DSSizing.shortcutHeight - 6)
                    }
                    precondition(sorted.dropFirst(2).allSatisfy { $0.minX == sorted[2].minX },
                                 "Shortcut columns differ: \(Set(sorted.dropFirst(2).map(\.minX)))")
                }
                for keyword in keywords {
                    let matches = fields.filter {
                        $0.stringValue == keyword && $0.placeholderString != L10n.text("搜索指令或名称")
                    }
                    precondition(matches.count == 1, "Expected one \(keyword) field on \(name)")
                    let rect = matches[0].convert(matches[0].bounds, to: host)
                    if tab == .contacts, let font = matches[0].font {
                        let textWidth = (keyword as NSString).size(withAttributes: [.font: font]).width
                        precondition(rect.width >= textWidth, "Clipped Contacts keyword: \(keyword)")
                    }
                    func aligned(_ view: NSView) -> Bool {
                        abs(view.convert(view.bounds, to: host).midY - rect.midY) <= 1
                    }
                    guard let recorder = recorders.first(where: aligned) else {
                        fatalError("Missing inline recorder for \(keyword) on \(name)")
                    }
                    let menu = views.compactMap { $0 as? SettingsMoreMenuAnchorView }.first(where: aligned)
                    precondition(recorder.bounds.width > 0 && recorder.allowsDoubleTapModifier && !recorder.allowsPlainKey)
                    precondition(rect.maxX < recorder.convert(recorder.bounds, to: host).minX)
                    if tab == .quicklinks && ["gm", "ex"].contains(keyword) {
                        guard let menu else { fatalError("Missing Quicklink menu for \(keyword)") }
                        precondition(menu.itemTitles == [L10n.text("编辑"), L10n.text("停用", table: .launcher), L10n.text("删除")])
                        menu.openMenu()
                        guard let overlay = SettingsMoreMenuPresenter.shared.activeOverlay?.model else {
                            preconditionFailure("Quicklink menu did not open")
                        }
                        precondition(overlay.motion == .quick && overlay.entries.filter(\.isSelectable).count == menu.itemTitles.count)
                        SettingsMoreMenuPresenter.shared.dismiss(animated: false)
                        precondition(menu.convert(menu.bounds, to: host).minX > recorder.convert(recorder.bounds, to: host).maxX)
                        if keyword == "gm", let next = fields.first(where: { $0.stringValue == "ex" }) {
                            let spacing = abs(next.convert(next.bounds, to: host).midY - rect.midY)
                            precondition(abs(spacing - DSSizing.commandRow) <= 1, "Quicklinks must use the standard row height")
                        }
                    } else {
                        precondition(menu == nil, "Unexpected menu for \(keyword) on \(name)")
                    }
                    precondition(recorder.onClear != nil)
                    if keyword == "sw" { precondition(recorder.label == app.preferences.windowSearchHotKey.label) }
                    if keyword == "cb" {
                        app.onClipboardHotKeyChange = { _, _ in true }
                        precondition(recorder.label == app.preferences.clipboardHotKey.label)
                        if tab == .clipboard {
                            precondition(recorder.apply(18, 6656, "⌃⌥⇧ 1") == .accepted)
                            precondition(app.preferences.clipboardHotKey.code == 18)
                            recorder.onClear?()
                            precondition(app.preferences.clipboardHotKey == .unassignedGlobal)
                        } else if tab == .shortcuts {
                            precondition(recorder.label.isEmpty)
                            precondition(menu == nil)
                            precondition(app.shortcutCoordinator.resetGlobal(.clipboard) == .accepted)
                            precondition(app.preferences.clipboardHotKey == GlobalHotKeySlot.clipboard.defaultShortcut)
                        }
                    }
                    if ["co", "st", "bm", "link", "ai", "go", "ql", "qlc"].contains(keyword) {
                        let id = AppModel.searchCommands.first { $0.2 == keyword }?.0 ?? keyword
                        var invoked: String?
                        app.onPanelHotKeyChange = { panel, _, _ in invoked = panel.id; return panel.id == id }
                        let result = recorder.apply(20, 6656, "⌃⌥⇧ 3")
                        precondition(result == .accepted, "Rejected \(id) for \(keyword) in \(tab), invoked \(invoked ?? "none"), rect \(rect), result \(result)")
                        precondition(app.preferences.searchCommandHotKeys?[id]?.code == 20, "tab=\(tab), keyword=\(keyword), id=\(id), saved=\(String(describing: app.preferences.searchCommandHotKeys))")
                        recorder.onClear?()
                        precondition(app.preferences.searchCommandHotKeys?[id] == nil && app.commandKeyword(id) == keyword)
                    }
                    if keyword == "menu" {
                        app.onMenuSearchHotKeyChange = { _, _ in true }
                        precondition(recorder.apply(19, 6656, "⌃⌥⇧ 2") == .accepted)
                        precondition(app.preferences.menuSearchHotKey?.code == 19)
                        recorder.onClear?()
                        precondition(app.preferences.menuSearchHotKey == nil)
                    }
                }
            }
        }
    }

    private static func assertCardInsets() async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-card-insets-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.settingsRouter.selectedTab = .apps
        app.launcherApps = AppsProvider(roots: [], extraApps: [
            URL(filePath: "/System/Applications/Notes.app"), URL(filePath: "/System/Applications/Calendar.app"),
            URL(filePath: "/System/Applications/Calculator.app"), URL(filePath: "/System/Applications/Music.app")
        ])
        app.preferences.hideApplication(path: "/System/Applications/Notes.app")
        let figma = "/Applications/Figma.app"
        let path = FileManager.default.fileExists(atPath: figma) ? figma : "/System/Applications/Calculator.app"
        app.preferences.aliases = [LauncherAlias(alias: "fig", kind: "app", target: path)]
        app.preferences.setApplicationHotKey(.init(code: 3, modifiers: 4608, label: "⌃⇧ F"), forPath: path)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        // A bound shortcut must not add a menu, even on an action with its own settings.
        struct ActionRows: View {
            let app: AppModel
            var body: some View {
                VStack {
                    ForEach([SystemActionID.darkMode, .volumeUp], id: \.self) { id in
                        SystemActionSettingsRow(app: app, action: SystemActionCatalog.action(for: id),
                                                featureEnabled: true)
                    }
                }
            }
        }
        app.preferences.systemActionHotKeys = [
            SystemActionID.darkMode.rawValue: .init(code: 2, modifiers: 4608, label: "⌃⇧ D"),
            SystemActionID.volumeUp.rawValue: .init(code: 9, modifiers: 4608, label: "⌃⇧ V")
        ]
        let rows = NSHostingView(rootView: ActionRows(app: app).frame(width: 580, height: 120))
        let panel = NSWindow(contentRect: NSRect(origin: .zero, size: rows.fittingSize), styleMask: .borderless,
                             backing: .buffered, defer: false)
        panel.contentView = rows
        try await Task.sleep(for: .milliseconds(120))
        rows.layoutSubtreeIfNeeded()
        precondition(!panel.isVisible && !NSApp.isActive)
        let actionMenus = descendants(rows).compactMap { $0 as? SettingsMoreMenuAnchorView }
        precondition(actionMenus.isEmpty)
        let actionRecorders = descendants(rows).compactMap { $0 as? HotKeyRecorderField }
        precondition(actionRecorders.count == 2 && actionRecorders.allSatisfy { !$0.label.isEmpty && $0.onClear != nil })

        let inset = SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding
        // A non-overlay scrollbar must not move the right edge of rows on longer pages.
        for count in [1, 12] {
            let size = NSSize(width: SettingsMetrics.detailMinimumWidth, height: 300)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: SettingsForm {
                Section {
                    ForEach(0..<count, id: \.self) { index in
                        Color.clear.frame(height: SettingsMetrics.controlHeight)
                            .background(ChatFormControlMarker(id: "row-\(index)"))
                    }
                } header: {
                    Text(SettingsTab.general.title)
                        .background(ChatFormControlMarker(id: "section-title"))
                }
            }.frame(width: size.width, height: size.height))
            window.contentView = host
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            guard let row = descendants(host).first(where: { $0.identifier?.rawValue == "row-0" }) else {
                fatalError("Missing first settings row")
            }
            let frame = row.convert(row.bounds, to: host)
            guard let title = descendants(host).first(where: { $0.identifier?.rawValue == "section-title" }) else {
                fatalError("Missing settings section title")
            }
            precondition(title.convert(title.bounds, to: host).minX == frame.minX, "Section title must align with row content")
            precondition(!window.isVisible && frame.minX == inset && frame.maxX == size.width - inset,
                         "Unexpected content bounds for \(count) rows: \(frame)")
        }

        for scheme in [ColorScheme.light, .dark] {
            for width in [SettingsMetrics.detailMinimumWidth, SettingsMetrics.windowInitialSize.width - SettingsMetrics.sidebarWidth] {
                let size = NSSize(width: width, height: 720)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: CommandsAndAliasesSettingsView(app: app, selectedTab: .app)
                    .frame(width: width, height: size.height)
                    .background(SolidWindowPalette.settingsWindowBackground(scheme))
                    .environment(\.colorScheme, scheme))
                window.contentView = host
                try await Task.sleep(for: .milliseconds(120))
                host.layoutSubtreeIfNeeded()
                precondition(!window.isVisible)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/settings-insets-\(scheme)-\(Int(width)).png"))
                let menus = descendants(host).compactMap { $0 as? SettingsMoreMenuAnchorView }
                precondition(menus.isEmpty, "App bindings are edited directly in the fields")
                let recorders = descendants(host).compactMap { $0 as? HotKeyRecorderField }
                precondition(recorders.count >= 4, "Unconfigured applications must appear automatically")
                let frames = recorders.map { $0.convert($0.bounds, to: host) }
                precondition(frames.allSatisfy { abs($0.minX - frames[0].minX) <= 0.5 })
                precondition(recorders.contains { $0.label == "⌃⇧ F" && $0.onClear != nil })
            }
        }
        app.settingsRouter.selectedTab = .shortcutAliases
        app.preferences.aliases.append(LauncherAlias(alias: "QR", kind: "shortcut", target: "Make QR Code"))
        app.preferences.hiddenShortcutNames = ["Play Music"]
        let names = ["Make QR Code", "Play Music", "Save to Notes", "Make QR Code"]
        for scheme in [ColorScheme.light, .dark] {
            let size = NSSize(width: 708, height: 620)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: CommandsAndAliasesSettingsView(app: app, selectedTab: .shortcut, loadShortcutNames: { names })
                .frame(width: size.width, height: size.height)
                .background(SolidWindowPalette.settingsWindowBackground(scheme))
                .environment(\.colorScheme, scheme))
            window.contentView = host
            try await Task.sleep(for: .milliseconds(220))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/settings-shortcuts-\(scheme).png"))
            let recorders = descendants(host).compactMap { $0 as? HotKeyRecorderField }
            precondition(recorders.count == 4, "Expected one search command and three distinct shortcuts")
            let frames = recorders.map { $0.convert($0.bounds, to: host) }
            precondition(frames.allSatisfy { abs($0.minX - frames[0].minX) <= 0.5 })
        }
        try await assertSettingsScrolling(app)
        print("Offscreen Settings card insets, inline bindings and scrolling passed")
    }

    private static func assertCommandSearchFocus() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(root: root)
        model.settingsRouter.selectTab(.shortcuts)
        var openSearch: (() -> Void)?
        SettingsPageSearch.onSearchButton = { id, _, expand in
            if id == "shortcut-search" { openSearch = expand }
        }
        defer { SettingsPageSearch.onSearchButton = nil }
        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = window.contentView!
        func fields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }
        func checkOpen() async throws {
            for _ in 0..<60 {
                content.layoutSubtreeIfNeeded()
                if openSearch != nil { break }
                try await Task.sleep(for: .milliseconds(16))
            }
            guard let expand = openSearch else { preconditionFailure("Missing command search button") }
            expand()
            try await Task.sleep(for: .milliseconds(350))
            content.layoutSubtreeIfNeeded()
            let search = fields(in: content).first {
                ($0.placeholderString ?? $0.placeholderAttributedString?.string) == L10n.text("搜索指令或名称")
            }
            guard let editor = search?.currentEditor(), window.firstResponder === editor else {
                preconditionFailure("Opening command search must focus the search field")
            }
        }
        try await checkOpen()
        guard let keyword = fields(in: content).first(where: { $0.stringValue == "sw" }) else {
            preconditionFailure("Missing first command keyword")
        }
        // Reopen as soon as the button returns, while the outgoing field can still be mounted.
        openSearch = nil
        precondition(window.makeFirstResponder(keyword))
        try await checkOpen()
        precondition(keyword.currentEditor() == nil && keyword.stringValue == "sw")
        precondition(!window.isVisible && !window.isKeyWindow && !NSApp.isActive)
        print("Offscreen command search focus passed")
    }

    private static func assertKeywordFocus() async throws {
        struct Fixture: View {
            @FocusState var focus: String?
            let onTip: (String?) -> Void
            var body: some View {
                VStack(spacing: 12) {
                    ForEach([";qq", ";gmail", ";163mail", "askyquick"], id: \.self) { keyword in
                        SettingsAliasField(placeholder: "", accessibilityLabel: keyword, identifier: nil,
                                             initialValue: keyword, width: SettingsMetrics.aliasInputWidth,
                                             focus: $focus, focusValue: keyword, onCommit: { .success($0) })
                    }
                }
                .frame(width: 360, height: 300)
                .background(SolidWindowPalette.settingsWindowBackground(.light))
                .overlayPreferenceValue(SettingsTooltipKey.self) { tip in
                    Color.clear.onChange(of: tip?.bubble.text, initial: true) { _, text in onTip(text) }
                }
                .settingsTooltipOverlay()
            }
        }
        var tip: String?
        let host = NSHostingView(rootView: Fixture { tip = $0 })
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let fields = descendants(host).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        precondition(Set(fields.map(\.stringValue)) == [";qq", ";gmail", ";163mail", "askyquick"])
        for field in fields {
            let value = field.stringValue
            let font = field.font
            let frame = field.convert(field.bounds, to: host)
            precondition(field.lineBreakMode == .byTruncatingTail && tip == nil)
            precondition(window.makeFirstResponder(field))
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            precondition(field.convert(field.bounds, to: host) == frame)
            precondition(tip == (value == "askyquick" ? value : nil))
            guard let editor = field.currentEditor() as? NSTextView else { fatalError("missing keyword editor") }
            precondition(editor.textContainerOrigin.x == 0, "keyword shifted on focus: \(value)")
            if value == "askyquick" {
                for replacement in ["askyquicklong", "askg", value] {
                    editor.insertText(replacement, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    try await Task.sleep(for: .milliseconds(50))
                    precondition(tip == (replacement == "askg" ? nil : replacement))
                    precondition(field.currentEditor() === editor && editor.string == replacement)
                }
            }
            editor.setSelectedRange(NSRange(location: value.utf16.count, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            precondition(editor.font == font && editor.string == value)
            if value != "askyquick" { precondition(editor.textContainerOrigin.x == 0) }
            precondition(window.makeFirstResponder(nil) && field.stringValue == value)
            try await Task.sleep(for: .milliseconds(50))
            precondition(tip == nil && field.convert(field.bounds, to: host) == frame)
        }
        precondition(!window.isVisible && !NSApp.isActive)
        print("Offscreen keyword focus, truncation, live overflow hint and editing passed")
    }

    private static func assertSettingsClickOutsideEndsEditing(_ window: NSWindow) {
        func fields(in view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap { fields(in: $0) }
        }
        guard let content = window.contentView else { fatalError("missing settings content") }
        let inputs = fields(in: content).filter { !$0.isHiddenOrHasHiddenAncestor }
        precondition(inputs.count >= 2, "expected actual command inputs")
        let first = inputs[0], second = inputs[1]
        func click(_ point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
        }
        func center(_ field: NSTextField) -> NSPoint {
            field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        }
        window.makeFirstResponder(first)
        precondition(first.currentEditor() != nil, "input must start editing")
        click(center(first))
        precondition(first.currentEditor() != nil, "clicking inside must preserve editing")
        click(center(second))
        precondition(second.currentEditor() != nil, "clicking another input must transfer editing")
        let original = second.stringValue
        // The sidebar gutter is outside every input and contains no action.
        click(content.convert(NSPoint(x: 3, y: content.bounds.midY), to: nil))
        precondition(!(window.firstResponder is NSTextView), "outside click must end editing")
        precondition(second.stringValue == original, "ending editing must preserve the value")
        print("Settings inputs: inside click, input switching, outside blur and value preservation passed")
    }

    private static func assertMCPCapabilityLayout(in view: NSView, chrome: Bool) async throws {
        // The root page and the Asky MCP subpage remain mounted during navigation.
        func labels(in view: NSView) -> [NSView] {
            if view.identifier?.rawValue.hasPrefix("asky-mcp-source-") == true { return [view] }
            return view.subviews.flatMap(labels)
        }
        view.layoutSubtreeIfNeeded()
        func scrollers(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrollers)
        }
        if let scroll = scrollers(in: view).last, let document = scroll.documentView {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(200))
            view.layoutSubtreeIfNeeded()
        }
        let expected = ["calendar", "reminders", "notes", "contacts", "shortcuts", "messages"] + (chrome ? ["chrome"] : [])
        let controls = labels(in: view)
        let identifiers = Set(controls.compactMap { $0.identifier?.rawValue })
        guard Set(expected.map { "asky-mcp-source-" + $0 }).isSubset(of: identifiers),
              controls.allSatisfy({ $0.bounds.height <= 32 && $0.bounds.width > 40 }) else {
            fatalError("MCP capability labels disappeared or expanded vertically")
        }
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { findScrollView(in: $0) }.first
    }

    private static func assertControlSurfaces(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        func red(_ color: Color) -> CGFloat { NSColor(color).usingColorSpace(.sRGB)!.redComponent }
        func alpha(_ color: Color) -> CGFloat { NSColor(color).alphaComponent }
        for surface in [SettingsControlSurface.card, .page, .dialog] {
            let card = surface == .card
            let base = surface.background(scheme)
            let ink = red(ThemeColor.kText.color(for: scheme, opaque: true))
            for role in [SettingsControlSurface.Role.input, .iconButton] {
                let input = role == .input
                func paint(_ state: SettingsControlSurface.State, scale: CGFloat = 2,
                           contrast: ColorSchemeContrast = .standard, opaque: Bool = false) -> SettingsControlSurface.Paint {
                    surface.paint(role, state: state, scheme: scheme, scale: scale,
                                  contrast: contrast, reduceTransparency: opaque)
                }
                let idle = paint(.idle)
                let hover = paint(.hovered)
                let focus = paint(.focused)
                let disabled = paint(.disabled)
                precondition(idle.width == 0.75 && hover.width == 0.75 && focus.width == 1 && paint(.idle, scale: 1).width == 1)
                precondition(alpha(disabled.fill) < alpha(idle.fill) && alpha(idle.fill) < alpha(hover.fill))
                precondition(alpha(disabled.border) < alpha(idle.border) && alpha(idle.border) < alpha(hover.border))
                precondition(alpha(focus.fill) == alpha(idle.fill) && abs(alpha(focus.border) - (dark ? 0.50 : 0.44)) < 0.001)
                let fallback = paint(.idle, opaque: true)
                precondition(alpha(fallback.fill) == 1 && alpha(fallback.border) == 1)
                precondition(paint(.focused, contrast: .increased).width == 1.5)
                precondition(alpha(paint(.hovered, contrast: .increased).fill) == 1)

                let control = Group {
                    if input {
                        Color.clear.frame(width: 100, height: 32).settingsInputChrome(scheme: scheme, focused: false)
                    } else {
                        SettingsButton("", systemImage: "arrow.clockwise") {}
                    }
                }
                let renderer = ImageRenderer(content: control.background(base)
                    .environment(\.settingsControlSurface, surface)
                    .environment(\.displayScale, 2)
                    .environment(\.colorScheme, scheme))
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                func pixel(_ x: Int) -> CGFloat { bitmap.colorAt(x: x, y: 32)!.redComponent }
                let amount: CGFloat = input ? (card ? (dark ? 0.03 : 0.015) : (dark ? 0.035 : 0.02))
                                            : (card ? (dark ? 0.04 : 0.02) : (dark ? 0.05 : 0.03))
                let expected = red(base) + (ink - red(base)) * amount
                precondition(abs(pixel(10) - expected) < 0.008 && abs(pixel(10) - red(fallback.fill)) < 0.008,
                             "\(surface) \(role) \(scheme) center \(pixel(10)) expected \(expected)")
                precondition(abs(pixel(0) - pixel(10)) > 0.05, "Missing inner stroke")
            }
            let phases: [SettingsActionPhase] = [.idle, .hovered, .pressed]
            let amounts: [CGFloat] = dark ? [0.10, 0.145, 0.185] : [0.075, 0.115, 0.155]
            var previous = red(base)
            for (phase, amount) in zip(phases, amounts) {
                let renderer = ImageRenderer(content: SettingsButton("连接") {}
                    .environment(\.simulatedSettingsAction, phase)
                    .environment(\.settingsControlSurface, surface)
                    .environment(\.colorScheme, scheme)
                    .background(base))
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                precondition(bitmap.pixelsWide == 104 && bitmap.pixelsHigh == 48)
                func pixel(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)!.redComponent }
                let expected = red(base) + ((dark ? 1 : 0) - red(base)) * amount
                let center = pixel(12, 24)
                let opaque = phase.fill(scheme, surface: surface, opaque: true)
                precondition(abs(center - expected) < 0.008 && abs(center - red(opaque)) < 0.008)
                precondition(dark ? center > previous : center < previous)
                previous = center
                // At 2× the continuous 6 pt corner crosses (3, 3). Sample both sides of the curve.
                precondition(DSRadius.sm == 6 && abs(pixel(1, 1) - red(base)) < 0.008)
                precondition(abs(pixel(8, 8) - center) < 0.008)
                for i in 0..<5 {
                    for edge in [pixel(i, 24), pixel(103 - i, 24), pixel(52, i), pixel(52, 47 - i)] {
                        precondition(abs(edge - center) < 0.008, "Rim on \(surface) \(scheme) \(phase): \(edge) vs \(center)")
                    }
                }
            }
            for state in [SettingsControlSurface.State.idle, .hovered, .disabled, .focused, .error] {
                let inline = surface.paint(.inline, state: state, scheme: scheme, scale: 2,
                                           contrast: .standard, reduceTransparency: false)
                if state == .error || state == .focused {
                    precondition(inline.width == 1 && alpha(inline.fill) > 0)
                    if state == .error { precondition(inline.border == ThemeColor.kTextNegative.color(for: scheme)) }
                } else {
                    precondition(inline.width == 0 && alpha(inline.fill) == 0)
                }
            }
        }
    }

    private static func assertSettingsButtonStates() async throws {
        // SwiftUI button labels are not native NSButtons. Render the real controls without a window.
        for scheme in [ColorScheme.light, .dark] {
            func render(_ view: some View) -> NSBitmapImageRep {
                let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: renderer.cgImage!)
            }
            assertControlSurfaces(scheme)
            for title in ["连接", "刷新"] {
                for busy in [false, true] {
                    let button = render(DSButton(title: title, style: .secondary) {}.disabled(busy))
                    precondition(button.pixelsWide == 96 && button.pixelsHigh == 48)
                }
            }
            func check(_ title: String, icon: String? = nil, loadingTitle: String? = nil) {
                func button(_ busy: Bool) -> some View {
                    SettingsButton(title, systemImage: icon, isLoading: busy,
                                   loadingTitle: loadingTitle) {}
                        .settingsCardSurface()
                        .environment(\.settingsControlSurface, .page)
                }
                let renderer = ImageRenderer(content: button(false).environment(\.colorScheme, scheme))
                renderer.scale = 2
                let idle = NSBitmapImageRep(cgImage: renderer.cgImage!)
                renderer.content = button(true).environment(\.colorScheme, scheme)
                let busy = NSBitmapImageRep(cgImage: renderer.cgImage!)
                renderer.content = button(false).environment(\.colorScheme, scheme)
                let restored = NSBitmapImageRep(cgImage: renderer.cgImage!)
                let height = title.isEmpty ? 64 : 48
                precondition(idle.pixelsHigh == height && busy.pixelsHigh == height)
                precondition(idle.pixelsWide == busy.pixelsWide)
                precondition(restored.representation(using: .png, properties: [:])! ==
                             idle.representation(using: .png, properties: [:])!,
                             "Button must restore its original label immediately after loading: \(title)")
                if title.isEmpty {
                    precondition(busy.pixelsWide == 64)
                    return
                }
                let natural = render(SettingsButton(title, systemImage: icon) {})
                precondition(idle.pixelsWide == natural.pixelsWide, "Loading must not reserve extra width")
                let text = render(Text(title).font(.system(size: 14)))
                let extra = icon == nil ? 24 : 10 + 14 + 6 + 12
                precondition(idle.pixelsWide == text.pixelsWide + extra * 2, "Unexpected button width for \(title)")
                precondition(busy.representation(using: .png, properties: [:])! ==
                             idle.representation(using: .png, properties: [:])!,
                             "A pending operation must preserve the original label during the delay")
            }
            check("重新检查", loadingTitle: "检查中…")
            check("连接", loadingTitle: "检查中…")
            check("检查更新")
            check("刷新", icon: "arrow.clockwise")
            check("", icon: "arrow.clockwise")
            for busy in [false, true] {
                let icon = render(SettingsIconButton(systemImage: "arrow.clockwise", isLoading: busy) {})
                precondition(icon.pixelsWide == 48 && icon.pixelsHigh == 48)
            }
            // Compare two frames of the same view. Reduced motion must stay still.
            for refresh in [false, true] {
                let indicator = SettingsActivityIndicator(refresh: refresh)
                func frame(_ time: TimeInterval, reduced: Bool) -> Data {
                    render(indicator.frame(elapsed: time, reduceMotion: reduced))
                        .representation(using: .png, properties: [:])!
                }
                precondition(frame(0, reduced: false) != frame(0.2, reduced: false))
                precondition(frame(0, reduced: true) == frame(0.2, reduced: true))
            }
            let examples = VStack(spacing: 12) {
                ForEach([false, true], id: \.self) { busy in
                    HStack(spacing: 12) {
                        SettingsButton("重新检查", isLoading: busy, loadingTitle: "检查中…") {}
                        SettingsButton("检查更新", isLoading: busy) {}
                        SettingsButton("刷新", systemImage: "arrow.clockwise", isLoading: busy) {}
                        SettingsButton("", systemImage: "arrow.clockwise", isLoading: busy) {}
                        SettingsIconButton(systemImage: "arrow.clockwise", isLoading: busy) {}
                    }
                }
            }
            .padding(24)
            .settingsCardSurface()
            .environment(\.settingsControlSurface, .page)
            let name = scheme == .dark ? "dark" : "light"
            try render(examples).representation(using: .png, properties: [:])!
                .write(to: URL(filePath: "build/settings-button-states-\(name).png"))
        }
        precondition(DSButton.infoInk(hovered: false) == DSColor.Icon.tertiary)
        precondition(DSButton.infoInk(hovered: true) == DSColor.Icon.secondary)
    }

    private static func assertSolidButtons(in window: NSWindow, scheme: ColorScheme) async throws {
        let original = BrandTheme.shared.color
        defer { BrandTheme.shared.color = original }
        let form = """
        ```asky-form
        {"id":"days","type":"multi","label":"日期","options":["周一","周二"]}
        ```
        """
        for brand in [BrandColor.purple, .yellow] {
            BrandTheme.shared.color = brand
            let content = VStack(spacing: 18) {
                HStack(spacing: 12) {
                    Toggle("", isOn: .constant(true)).toggleStyle(.settingsSwitch(showsLabel: false))
                    Toggle("", isOn: .constant(true)).toggleStyle(SettingsCheckboxStyle())
                        .background(ChatFormControlMarker(id: "settings-checkbox"))
                    SettingsCheckbox(title: "MCP", isOn: .constant(true))
                    SettingsButton("取消") {}
                    SettingsButton("保存", isProminent: true) {}
                        .background(ChatFormControlMarker(id: "settings-save"))
                }
                .environment(\.settingsControlSurface, .page)
                ChatReplyView(text: form, values: .constant(["days": ["周一"]]), active: true)
            }
            .padding(20)
            .frame(width: 340)
            .background(SolidWindowPalette.windowBackground(scheme))
            .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: content)
            window.setContentSize(host.fittingSize)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/solid-buttons-\(scheme)-\(brand.rawValue).png"))
            func marker(_ id: String, in view: NSView) -> NSView? {
                if view.identifier?.rawValue == id { return view }
                for child in view.subviews {
                    if let match = marker(id, in: child) { return match }
                }
                return nil
            }
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let check = marker("settings-checkbox", in: host)!
            let checkRect = host.convert(check.bounds, from: check)
            let checkY = host.isFlipped ? checkRect.midY : host.bounds.height - checkRect.midY
            let checked = bitmap.colorAt(x: Int((checkRect.maxX - 14) * scale), y: Int(checkY * scale))!
            let surface = NSColor(SolidWindowPalette.windowBackground(scheme)).usingColorSpace(bitmap.colorSpace)!
            precondition(abs(checked.redComponent - surface.redComponent) < 0.03 &&
                         abs(checked.blueComponent - surface.blueComponent) < 0.03,
                         "Checked boxes must retain their neutral background for every brand")
            let expected = NSColor(SolidWindowPalette.actionFill(scheme)).usingColorSpace(bitmap.colorSpace)!
            for (id, height) in [("settings-save", CGFloat(24)), ("chat-form-submit", ChatCardTokens.buttonHeight)] {
                guard let view = marker(id, in: host) else { fatalError("Missing \(id)") }
                let rect = host.convert(view.bounds, from: view)
                precondition(rect.height == height)
                // Sample the flat fill, clear of the end cap and title.
                let y = host.isFlipped ? rect.minY + 3 : host.bounds.height - rect.maxY + 3
                let pixel = bitmap.colorAt(x: Int((rect.minX + (id == "settings-save" ? 12 : 5)) * scale), y: Int(y * scale))!
                precondition(abs(pixel.redComponent - expected.redComponent) < 0.03 &&
                             abs(pixel.greenComponent - expected.greenComponent) < 0.03 &&
                             abs(pixel.blueComponent - expected.blueComponent) < 0.03,
                             "Unexpected \(scheme) \(id) fill for \(brand): \(pixel)")
            }
        }
    }

    private static func assertEditorIME() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 140),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let unspecified = NSRange(location: NSNotFound, length: 0)
        for rich in [false, true] {
            var value = ""
            var writes: [String] = []
            var runs: [SnippetTextStyleRun]?
            var attached: NSTextView?
            let host = NSHostingController(rootView: SettingsMultilineTextEditor(
                text: Binding(get: { value }, set: { value = $0; writes.append($0) }),
                isFocused: .constant(false), accessibilityLabel: "IME", richText: rich,
                styleRuns: Binding(get: { runs }, set: { runs = $0 }),
                minHeight: 28, onAttach: { attached = $0 }
            ))
            window.contentViewController = host
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            guard let editor = attached else { preconditionFailure("Editor not mounted") }
            window.makeFirstResponder(editor)
            for spelling in ["n", "ni", "nihao"] {
                editor.setMarkedText(spelling, selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                                     replacementRange: unspecified)
                precondition(editor.hasMarkedText() && writes.isEmpty && runs == nil)
            }
            let marked = editor.markedRange()
            let selection = editor.selectedRange()
            let size = editor.textContainer?.containerSize
            for width: CGFloat in [120, 300, 100] {
                _ = host.sizeThatFits(in: CGSize(width: width, height: 600))
            }
            precondition(editor.markedRange() == marked && editor.selectedRange() == selection)
            precondition(editor.textContainer?.containerSize == size && editor.string == "nihao")
            editor.insertText("你好", replacementRange: marked)
            precondition(writes == ["你好"] && runs == nil)
            editor.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0), replacementRange: unspecified)
            precondition(writes == ["你好"])
            editor.unmarkText()
            precondition(writes == ["你好", "你好abc"] && !editor.hasMarkedText())
            precondition(!window.isVisible && !NSApp.isActive)
        }
        print("Offscreen Settings plain and rich IME, commit, unmark and sizing passed")
    }

    private static func assertCompletionLayout() {
        let field = CompletionTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 30))
        field.font = .systemFont(ofSize: 18)
        field.stringValue = "ask"
        field.completion = "Asky"
        field.updateCompletion()
        guard let suffix = field.subviews.compactMap({ $0 as? NSTextField }).first else {
            preconditionFailure("Missing display suffix")
        }
        let initial = suffix.frame
        precondition(!suffix.isHidden && suffix.stringValue == "Asky" && initial.width > 0)
        for _ in 0..<40 { field.needsLayout = true; field.layoutSubtreeIfNeeded() }
        precondition(suffix.frame == initial && !suffix.isHidden)
        field.setFrameSize(NSSize(width: 20, height: 30))
        field.updateCompletion()
        precondition(suffix.isHidden)
        field.setFrameSize(NSSize(width: 320, height: 30))
        field.stringValue = "asky"
        field.completion = "Search"
        field.font = .systemFont(ofSize: 20)
        field.updateCompletion()
        precondition(!suffix.isHidden && suffix.stringValue == "Search" && suffix.font == field.font)
        precondition(suffix.frame.minX > initial.minX)
        field.completion = nil
        field.updateCompletion()
        precondition(suffix.isHidden)
        let window = NSWindow(contentRect: field.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else { preconditionFailure("Missing field editor") }
        field.completion = "Search"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        field.updateCompletion()
        precondition(suffix.isHidden)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        field.updateCompletion()
        precondition(!suffix.isHidden)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        field.updateCompletion()
        precondition(suffix.isHidden && editor.hasMarkedText())
        precondition(!window.isVisible && !NSApp.isActive)
        print("Offscreen launcher completion layout, resizing and visibility passed")
    }

    /// Exercise the real history actions without ordering a sheet on screen.
    @MainActor
    private final class OffscreenAlerts: AppDialogPresenting {
        var alert: NSAlert?
        var response: NSApplication.ModalResponse = .alertSecondButtonReturn

        func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
            self.alert = alert
            return response
        }

        func dismiss(_ alert: NSAlert) {}
    }

    private static func checkNeutralAlert(_ confirm: NSButton, _ cancel: NSButton) {
        precondition(!confirm.hasDestructiveAction && !cancel.hasDestructiveAction)
        precondition(cancel.keyEquivalent == "\u{1b}")
        precondition(confirm.tag == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        precondition(cancel.tag == NSApplication.ModalResponse.alertSecondButtonReturn.rawValue)
    }

    private static func assertMCPClientPicker(_ model: AppModel) async throws -> (MCPClientDraft, MCPInstance) {
        let panel = MCPConnectClientDialog.makeApplicationPanel()
        precondition(!panel.isVisible && panel.directoryURL?.path == "/Applications")
        precondition(panel.canChooseFiles && !panel.canChooseDirectories && !panel.allowsMultipleSelection)
        precondition(!panel.treatsFilePackagesAsDirectories)
        precondition(panel.allowedContentTypes == [.applicationBundle, .application, .unixExecutable])

        var draft = MCPClientDraft(name: "  cli-agent  ")
        let cli = draft.instance(allowWrite: false, sources: [])
        precondition(cli.name == "cli-agent" && cli.appPath == nil && cli.bundleIdentifier == nil && cli.readOnly)
        draft.name = " "
        draft.select(URL(filePath: "/usr/bin/true"))
        precondition(draft.name == "true" && draft.application?.bundleIdentifier == nil)
        draft.select(URL(filePath: "/Applications/Windsurf.app"))
        precondition(draft.name == "Windsurf")
        draft.name = "asky-windsurf"
        let appURL = URL(filePath: ProcessInfo.processInfo.environment["ASKY_MCP_SNAPSHOT_APP"] ?? "/System/Applications/TextEdit.app")
        draft.select(appURL)
        guard let selected = draft.application, let id = selected.bundleIdentifier else { fatalError("Missing app metadata") }
        precondition(draft.name == "asky-windsurf" && !selected.displayName.lowercased().hasSuffix(".app"))
        precondition(id == Bundle(url: appURL)?.bundleIdentifier)
        let missing = "/missing-\(UUID()).app"
        let moved = await MCPClientArtwork(path: missing, bundleIdentifier: id).load()
        let unavailable = await MCPClientArtwork(path: missing, bundleIdentifier: nil).load()
        precondition(moved?.icon != nil && unavailable?.icon == nil)

        // Register against the isolated store without starting an MCP server or writing client files.
        let settings = DataAndMCPSettingsView(app: model)
        let (first, oldCredential) = try settings.registerClient(draft.instance(allowWrite: false, sources: []), replacing: [])
        let (_, credential) = try settings.registerClient(first, replacing: [first])
        precondition(model.gateway.authenticate(oldCredential) == nil)
        guard let saved = model.gateway.authenticate(credential) else { fatalError("Missing reissued client") }
        precondition(saved.name == "asky-windsurf" && saved.appPath == appURL.path && saved.bundleIdentifier == id)
        precondition(saved.readOnly && saved.enabled)
        return (draft, saved)
    }

    private static func assertMCPDialogs(_ model: AppModel, in window: NSWindow) async throws {
        DSDialogActionView.isProbing = true
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let probe = DSActionProbe()
        func mount(_ content: some View) async throws -> NSView {
            let host = NSHostingView(rootView: content.environment(\.settingsControlSurface, .page)
                .environment(\.dsActionProbe, probe))
            // Remove the previous fixture before resizing so its fixed height cannot constrain the next one.
            window.contentView = nil
            window.setContentSize(host.fittingSize)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            return host
        }
        let scheme: ColorScheme = window.appearance?.name == .darkAqua ? .dark : .light
        func render(_ view: NSView) -> NSBitmapImageRep {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        func snapshot(_ view: NSView, _ name: String) throws {
            guard CommandLine.arguments.contains("--snapshots") else { return }
            try render(view).representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/external-mcp-\(name)-\(scheme).png"))
        }
        func checkTabs(_ content: some View, sequence: [Int], customSnapshot: String? = nil) async throws {
            let host = try await mount(content)
            let size = host.fittingSize
            for index in sequence {
                let names = customSnapshot == nil ? ["JSON", L10n.text("字段"), "TOML"]
                    : [L10n.text("常用应用"), L10n.text("自定义应用")]
                guard let select = probe.actions[names[index]] else { fatalError("Missing MCP dialog tabs") }
                let before = render(host).representation(using: .png, properties: [:])
                select()
                try await Task.sleep(for: .milliseconds(100))
                host.layoutSubtreeIfNeeded()
                precondition(render(host).representation(using: .png, properties: [:]) != before && host.fittingSize == size, "MCP dialog resized on tab change")
                if index == 1, let customSnapshot { try snapshot(host, customSnapshot) }
            }
        }

        let desktop = ExternalMCPServerConfig(name: "Figma Desktop", kind: .remote, url: "http://127.0.0.1:3845/mcp")
        let local = ExternalMCPServerConfig(name: "Local", kind: .local, command: "npx", args: Array(repeating: "arg", count: 20))
        for server in [desktop, local] {
            var closed = false
            let host = try await mount(Color.clear.frame(width: 800, height: 580).settingsDialog(isPresented: true) {
                ExternalMCPEditor(app: model, server: .init(config: server)) { closed = true }
            }.environment(\.colorScheme, scheme))
            let overlays = host.subviews.compactMap { $0 as? SettingsDialogOverlay }
            precondition(overlays.count == 1 && !window.isKeyWindow)
            let card = overlays[0].card
            precondition(card.bounds.width == SettingsMetrics.dialogWidthStandard && card.bounds.height < 580)
            let fields = descendants(card).compactMap { $0 as? NSTextField }
            precondition(fields.contains { $0.stringValue == server.name })
            if server.kind == .remote {
                precondition(fields.contains { $0.stringValue == desktop.url })
                try snapshot(card, "configuration")
            } else {
                precondition(descendants(card).compactMap { $0 as? NSScrollView }.contains {
                    ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height
                })
            }
            precondition(SettingsControlRegression.enabled("settings-dialog-submit", in: card))
            SettingsControlRegression.press("settings-dialog-close", in: card)
            precondition(closed)
        }

        if CommandLine.arguments.contains("--snapshots") {
            for oauth in [false, true] {
                let state = MCPServerState(server: desktop, status: oauth ? .needsAuthorization("") : .connected(tools: [], connectedAt: Date()),
                                           challenged: oauth, hasCredential: false, authorizing: false)
                let page = try await mount(ExternalMCPDetail(app: model, id: desktop.id, state: state, back: {})
                    .toggleStyle(.settingsSwitch)
                    .frame(width: SettingsMetrics.detailMinimumWidth, height: 360)
                    .background(SolidWindowPalette.settingsWindowBackground(scheme))
                    .environment(\.colorScheme, scheme))
                try snapshot(page, oauth ? "oauth" : "detail")
            }
        }

        let mixed = #"{"mcpServers":{"local":{"command":"npx"},"remote":{"url":"https://example.com/mcp"}}}"#
        for editing in [false, true] {
            var saved: [ParsedExternalMCPServer] = []
            var closed = false
            let host = try await mount(Color.clear.frame(width: 800, height: 580).settingsDialog(isPresented: true) {
                ExternalMCPJSONDialog(text: editing ? mixed : "", kind: .local, editing: editing,
                                      save: { saved = $0 }, close: { closed = true })
            })
            guard let overlay = host.subviews.compactMap({ $0 as? SettingsDialogOverlay }).first,
                  let editor = overlay.initialFocusControl as? NSTextView,
                  window.firstResponder === editor else { fatalError("MCP JSON editor must receive focus") }
            precondition(SettingsControlRegression.enabled("settings-dialog-submit", in: overlay) == editing)
            func tryJSON(_ json: String) async throws {
                editor.string = json
                editor.didChangeText()
                try await Task.sleep(for: .milliseconds(80))
                SettingsControlRegression.press("settings-dialog-submit", in: overlay)
                try await Task.sleep(for: .milliseconds(80))
                precondition(editor.string == json && !closed && !window.isVisible)
            }
            try await tryJSON(editing ? mixed : "{")
            precondition(saved.isEmpty)
            if editing {
                SettingsControlRegression.press("settings-dialog-close", in: overlay)
                precondition(closed && saved.isEmpty)
            } else {
                try await tryJSON(mixed)
                precondition(saved.map(\.config.kind) == [.local, .remote])
            }
        }

        let (draft, saved) = try await assertMCPClientPicker(model)
        defer { try? MCPInstanceStore(model.store).delete(saved.id) }
        for (initial, snapshotName) in [(MCPClientDraft(), "dialog-empty"), (draft, "dialog-selected-renamed")] {
            try await checkTabs(MCPConnectClientDialog(
                app: model, connectedNames: [], onConnectPreset: { _ in fatalError() },
                onConnectCustom: { _, _ in fatalError() }, close: {}, draft: initial
            ).environment(\.colorScheme, scheme), sequence: [1, 0], customSnapshot: snapshotName)
        }
        if CommandLine.arguments.contains("--snapshots") {
            let list = try await mount(SettingsForm {
                Section(NSLocalizedString("已连接的应用", comment: "")) {
                    SettingsListAddRow(NSLocalizedString("连接应用", comment: "")) {}
                    MCPConnectedAppRow(instance: saved, onInspect: {}, onToggleReadOnly: {}, onReconnect: nil,
                                       onReissue: {}, onDisconnect: {})
                }
            }
            .frame(width: SettingsMetrics.detailMinimumWidth, height: 192)
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.colorScheme, scheme))
            try snapshot(list, "connected-list-app-icon")
        }
        // Only presets can rewrite a client config. The extra action occupies one row and one hairline.
        func detail(_ instance: MCPInstance, height: CGFloat) async throws -> NSView {
            try await mount(MCPConnectedAppDetailDialog(
                app: model, instance: instance, capabilities: [.notepad, .snippets, .quicklinks], credential: nil,
                allowWrite: .constant(false), onRewrite: {}, onReissue: {}, onDisconnect: {}, close: {},
                availableHeight: height
            ).environment(\.colorScheme, scheme).environment(\.displayScale, 2))
        }
        let cursor = MCPInstance(name: "Cursor", enabled: true)
        for (instance, count, name) in [(cursor, 3, "preset"), (saved, 2, "custom")] {
            let view = try await detail(instance, height: SettingsMetrics.windowInitialSize.height)
            try snapshot(view, "detail-\(name)")
            precondition(abs(view.bounds.height - view.fittingSize.height) <= 1,
                         "MCP \(name) first layout \(view.bounds.size), expected \(view.fittingSize)")
            // Subtitles wrap by language and alias. Measure from the inset hairlines, not the dialog height.
            let bitmap = render(view)
            let inset = Int((20 + SettingsMetrics.rowHorizontalPadding) * 2)
            let dividers = (0..<bitmap.pixelsHigh).filter { y in
                let line = bitmap.colorAt(x: inset + 2, y: y)!
                return line != bitmap.colorAt(x: 32, y: y)
                    && line == bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)
                    && line == bitmap.colorAt(x: bitmap.pixelsWide - inset - 2, y: y)
                    && abs(line.redComponent - bitmap.colorAt(x: inset - 6, y: y)!.redComponent) > 0.02
            }
            precondition(dividers.count == count + 2, "Unexpected MCP action or example dividers: \(dividers)")
            for y in dividers.prefix(count) {
                let background = bitmap.colorAt(x: inset - 6, y: y)!
                let end = y + Int(DSSizing.cellSingleHeight * 2)
                precondition(bitmap.colorAt(x: inset - 6, y: end - 1) == background)
                precondition(dividers.contains(end) || bitmap.colorAt(x: inset - 6, y: end + 1) != background)
            }
        }
        let small = try await detail(cursor, height: SettingsMetrics.windowMinimumSize.height)
        precondition(small.bounds.height < SettingsMetrics.windowMinimumSize.height)
        precondition(descendants(small).contains {
            guard let scroll = $0 as? NSScrollView, let document = scroll.documentView else { return false }
            return document.bounds.height > scroll.contentSize.height
        }, "MCP actions and examples must scroll in a short window")

        for name in ["123", "OpenCode", "Codex"] {
            let instance = MCPInstance(name: name, enabled: true)
            let row = try await mount(MCPConnectedAppRow(
                instance: instance, onInspect: {}, onToggleReadOnly: {}, onReconnect: nil,
                onReissue: {}, onDisconnect: {}
            ).frame(width: 440))
            let menus = descendants(row).compactMap { $0 as? SettingsMoreMenuAnchorView }
            precondition(menus.count == 1 && menus[0].itemTitles.first == NSLocalizedString("查看详情", comment: ""))
            try await checkTabs(MCPConnectedAppDetailDialog(
                app: model, instance: instance, capabilities: [], credential: "example-credential",
                allowWrite: .constant(false), onRewrite: {}, onReissue: {}, onDisconnect: {}, close: {}
            ), sequence: [1, 2, 0])
        }
    }

    /// Render the actual editor and confirmation without ordering a window on screen.
    private static func assertDialogSurfaces() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-dialogs-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(root: root)
        let window = SettingsEditingWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let editor = ModelProfileEditorDialog(app: model, initialProfileID: nil, onSaved: { _ in }, close: {})
        let alerts = OffscreenAlerts()
        let previous = AppDialog.presenter
        AppDialog.presenter = alerts
        defer { AppDialog.presenter = previous }
        let conversations = ConversationStore(model.store)
        _ = try conversations.create(title: "待清空对话")

        for scheme in [ColorScheme.light, .dark] {
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            try await assertMCPDialogs(model, in: window)
            try await assertSolidButtons(in: window, scheme: scheme)
            let fill = NSColor(SolidWindowPalette.settingsDialogBackground(scheme)).usingColorSpace(.sRGB)!
            precondition(fill.alphaComponent == 1)
            if scheme == .dark {
                let levels = [SolidWindowPalette.settingsWindowBackground(scheme),
                              SolidWindowPalette.cardBackground(scheme),
                              SolidWindowPalette.settingsDialogBackground(scheme)]
                    .map { NSColor($0).usingColorSpace(.sRGB)!.redComponent }
                precondition(zip(levels, levels.dropFirst()).allSatisfy { $0 < $1 })
            }
            let host = NSHostingView(rootView: editor.environment(\.colorScheme, scheme)
                .environment(\.settingsControlSurface, .dialog))
            window.setContentSize(host.fittingSize)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            let cancel = SettingsControlRegression.frame("settings-dialog-close", in: host)
            let submit = SettingsControlRegression.frame("settings-dialog-submit", in: host)
            precondition(cancel.height == 32 && submit.height == 32 && cancel.midY == submit.midY)
            precondition(submit.minX - cancel.maxX == DSSpacing.sm && host.bounds.maxX - submit.maxX == DSSpacing.md)
            precondition(submit.width >= cancel.width + DSKeycaps.width(for: "⌘ ↩"))
            precondition(SettingsControlRegression.enabled("settings-dialog-close", in: host))
            // New profiles start with the first preset's default model.
            precondition(SettingsControlRegression.enabled("settings-dialog-submit", in: host))
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/settings-editor-\(scheme).png"))
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let mid = host.isFlipped ? cancel.midY : host.bounds.height - cancel.midY
            func red(_ x: CGFloat) -> CGFloat {
                bitmap.colorAt(x: Int(x * scale), y: Int(mid * scale))!.redComponent
            }
            let dialogRed = fill.usingColorSpace(bitmap.colorSpace)!.redComponent
            precondition(abs(red(cancel.minX + 4) - dialogRed) < 0.01, "Cancel must have no fill")
            precondition(abs(red(submit.minX + 4) - dialogRed) > 0.02, "Missing submission fill")
            let dividerY = Int((mid - 16 - DSSpacing.md - 0.5) * scale)
            for ratio in [0.05, 0.5, 0.95] {
                let pixel = bitmap.colorAt(x: Int(CGFloat(bitmap.pixelsWide) * ratio), y: dividerY)!
                precondition(abs(pixel.redComponent - dialogRed) > 0.025, "Missing full-width divider")
            }
            // The 20pt padding contains only the dialog background.
            let x = Int(10 * CGFloat(bitmap.pixelsWide) / host.bounds.width)
            // colorAt reports calibrated RGB even for Display P3. Compare in the bitmap's own space.
            let expected = fill.usingColorSpace(bitmap.colorSpace)!
            let pixel = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)!
            precondition(pixel.alphaComponent == 1 &&
                         abs(pixel.redComponent - expected.redComponent) < 0.01 &&
                         abs(pixel.greenComponent - expected.greenComponent) < 0.01 &&
                         abs(pixel.blueComponent - expected.blueComponent) < 0.01,
                         "Unexpected \(scheme) editor background: \(pixel)")

            alerts.response = scheme == .light ? .alertSecondButtonReturn : .alertFirstButtonReturn
            let outcome = await model.clearConversationHistory()
            precondition(outcome == (scheme == .light ? .cancelled : .cleared))
            precondition(conversations.list(limit: 10).isEmpty == (scheme == .dark))
            guard let alert = alerts.alert else { fatalError("Missing history confirmation") }
            precondition(!alert.window.isVisible && alert.buttons.count == 2)
            checkNeutralAlert(alert.buttons[0], alert.buttons[1])
            let specs = AppDialogPresenter.makeButtonSpecs(from: alert.buttons) { _ in }
            precondition(specs[0].keyEquivalent.isEmpty && specs[0].isDestructive && specs[1].role == .cancel)
            let view = NSHostingView(rootView: DSConfirmDialog(title: alert.messageText,
                message: alert.informativeText, buttons: specs, surface: .settings).environment(\.colorScheme, scheme))
            window.contentView = nil
            window.setContentSize(view.fittingSize)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/settings-confirmation-\(scheme).png"))
        }
        print("Offscreen settings and chat buttons, editor and DS history confirmations passed in light and dark")
    }

    private static func waitForConfirmation(in window: NSWindow) async throws
        -> (confirm: FormButtonAnchor.Anchor, cancel: FormButtonAnchor.Anchor) {
        for _ in 0..<50 {
            if let overlay = AppDialogPresenter.shared.activeOverlay(in: window),
               let confirm = overlay.button(at: 0), let cancel = overlay.button(at: 1) {
                precondition(window.attachedSheet == nil && !window.isVisible && !NSApp.isActive)
                precondition(confirm.action != nil && cancel.action != nil)
                return (confirm, cancel)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        fatalError("Missing Settings confirmation overlay")
    }

    private static func assertClearHistoryDialog(_ model: AppModel) async throws {
        let conversations = ConversationStore(model.store)
        let cid = try conversations.create(title: "待清空对话")
        try conversations.append(conversationID: cid, role: "user", text: "测试消息")
        precondition(!conversations.list(limit: 10).isEmpty)

        model.settingsTab = SettingsPage.data.rawValue
        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        AppDialogPresenter.installIfNeeded()
        AppDialogPresenter.shared.offscreenOwner = window
        defer { AppDialogPresenter.shared.offscreenOwner = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))

        func capture(_ name: String) throws {
            guard let view = window.contentView, !window.isVisible, !NSApp.isActive,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("Offscreen") }
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/settings-clear-history-\(name).png"))
        }

        // Open dialog, verify geometry & appearance in both light and dark modes, then cancel.
        let cancelTask = Task { await model.clearConversationHistory() }
        let sheet = try await waitForConfirmation(in: window)
        for (name, appearance) in [("light", "light"), ("dark", "dark")] {
            model.preferences.appearance = appearance
            window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            try await Task.sleep(for: .milliseconds(450))
            let confirmFrame = sheet.confirm.convert(sheet.confirm.bounds, to: nil)
            let cancelFrame = sheet.cancel.convert(sheet.cancel.bounds, to: nil)
            precondition(cancelFrame.maxX < confirmFrame.minX,
                         "Cancel must sit to the left of Clear for short button labels")
            try capture(name)
        }
        sheet.cancel.performClick(nil)
        let cancelOutcome = await cancelTask.value
        precondition(cancelOutcome == .cancelled, "Cancel must report .cancelled outcome")
        precondition(!conversations.list(limit: 10).isEmpty, "Cancel must preserve conversation history")

        // Re-open and confirm clears conversation history.
        let confirmTask = Task { await model.clearConversationHistory() }
        let secondSheet = try await waitForConfirmation(in: window)
        try await Task.sleep(for: .milliseconds(250))
        secondSheet.confirm.performClick(nil)
        let confirmOutcome = await confirmTask.value
        precondition(confirmOutcome == .cleared, "Confirming must report .cleared outcome")
        precondition(conversations.list(limit: 10).isEmpty, "Confirming must clear conversation history")
        window.close()
        print("Settings clear-history overlay regression passed in light and dark")
    }

    private static func invokeModelAction(_ title: String, from anchor: SettingsMoreMenuAnchorView) {
        anchor.openMenu()
        guard let menu = SettingsMoreMenuPresenter.shared.activeOverlay?.model,
              let entry = menu.entries.first(where: { $0.title == title && $0.isSelectable }),
              case .action = entry.kind else {
            fatalError("Missing model profile action: \(title)")
        }
        menu.onInvoke(entry.id)
    }

    private static func assertModelPicker() async throws {
        var selected = ["saved"]
        var calls = 0
        let picker = ModelPicker(title: L10n.text("模型名"),
                                 names: Binding(get: { selected }, set: { selected = $0 }), preset: nil) {
            calls += 1
            return ["recent-a", "recent-b", "other"]
        }
        let host = NSHostingView(rootView: picker.frame(width: 540, height: 560))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
        }
        func close(_ trigger: SettingsChoiceAnchorView) async throws {
            trigger.closeMenu()
            // The session stays mounted through the last frame of its closing animation.
            for _ in 0..<120 {
                host.layoutSubtreeIfNeeded()
                if !trigger.isMenuOpen && !descendants(host).contains(where: { $0 is NSHostingView<ModelPickerOverlay> }) {
                    precondition(!window.isVisible && !NSApp.isActive)
                    return
                }
                try await Task.sleep(for: .milliseconds(12))
            }
            preconditionFailure("Model menu failed to unmount")
        }
        try await settle()
        guard let anchor = descendants(host).compactMap({ $0 as? SettingsChoiceAnchorView }).first else {
            fatalError("Missing model select")
        }
        precondition(calls == 0 && anchor.bounds.width == 260)
        anchor.openMenu()
        try await settle()
        guard let overlay = descendants(host).compactMap({ $0 as? NSHostingView<ModelPickerOverlay> }).first else {
            fatalError("Missing model menu")
        }
        let menu = overlay.rootView.menu
        precondition(calls == 1 && menu.results == ["saved", "recent-a", "recent-b", "other"])
        guard let search = descendants(overlay).compactMap({ $0 as? NSTextField }).first else {
            fatalError("Missing model search field")
        }
        let searchPoint = search.convert(CGPoint(x: search.bounds.midX, y: search.bounds.midY), to: nil)
        precondition(ActionArrowCursor.CursorView.cursor(at: searchPoint, in: window) == .iBeam)
        let rect = overlay.rootView.geometry.menuRect
        let expectedHeight = SettingsChoiceMenuPlacement.contentHeight(
            optionCount: menu.results.count, searchable: true, menuRows: AgentMenuLayout.rows
        )
        let triggerRect = overlay.rootView.triggerRect
        precondition(rect.minY == triggerRect.maxY + 6 && rect.width == anchor.bounds.width && rect.minX == triggerRect.minX)
        precondition(abs(rect.height - expectedHeight) < 1 / window.backingScaleFactor)
        let rowY = rect.minY + SettingsChoiceLayout.searchHeaderTotalHeight + 4 + SettingsChoiceLayout.rowHeight / 2
        let rowPoint = overlay.convert(CGPoint(x: rect.midX, y: rowY), to: nil)
        let blankPoint = overlay.convert(CGPoint(x: rect.midX, y: rect.maxY - 12), to: nil)
        precondition(ActionArrowCursor.CursorView.cursor(at: rowPoint, in: window) == .arrow)
        precondition(ActionArrowCursor.CursorView.cursor(at: blankPoint, in: window) == .arrow)
        menu.query = "RECENT"
        precondition(menu.highlighted == "recent-a")
        menu.move(1)
        precondition(menu.highlighted == "recent-b")
        menu.choose("recent-b")
        menu.choose("recent-a")
        precondition(selected == ["saved", "recent-b", "recent-a"] && menu.expanded && calls == 1)
        menu.query = " team/manual "
        menu.choose("team/manual")
        precondition(menu.query.isEmpty && selected.last == "team/manual")
        menu.choose("saved")
        try await close(anchor)
        precondition(ActionArrowCursor.CursorView.cursor(at: blankPoint, in: window) == nil)
        precondition(!anchor.isMenuOpen && selected == ["recent-b", "recent-a", "team/manual"])
        anchor.openMenu()
        try await settle()
        precondition(calls == 2)
        try await close(anchor)
        for failure in [ModelDiscovery.Failure.missingKey, .http(404)] {
            let preset = ModelPickerMenu(selected: [], preset: ModelProviderPreset.find("openai"), apply: { _ in })
            await preset.refresh { throw failure }
            precondition(!preset.loading && !preset.results.isEmpty)
            preset.query = "not-a-preset"
            precondition(preset.results.isEmpty)
        }

        let flash = "MiniMax-M3.1-Flash"
        selected = [flash]
        let dialog = SettingsDialogOverlay(content: AnyView(VStack(spacing: 16) {
            SecureField("API Key", text: .constant("")).frame(width: 260)
            ModelPicker(title: L10n.text("模型"), names: Binding(get: { selected }, set: { selected = $0 }),
                        preset: ModelProviderPreset.find("minimax")) { throw ModelDiscovery.Failure.http(401) }
        }))
        dialog.frame = host.bounds
        host.addSubview(dialog)
        try await settle()
        guard let field = descendants(dialog).compactMap({ $0 as? NSTextField }).first,
              let trigger = descendants(dialog).compactMap({ $0 as? SettingsChoiceAnchorView }).first else {
            fatalError("Missing provider dialog controls")
        }
        let keyPoint = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        precondition(dialog.cursor(at: keyPoint) == .iBeam)
        trigger.openMenu()
        try await settle()
        guard let popup = descendants(host).compactMap({ $0 as? NSHostingView<ModelPickerOverlay> }).first,
              let input = descendants(popup).compactMap({ $0 as? NSTextField }).first else {
            fatalError("Missing provider model menu")
        }
        let fallback = popup.rootView.menu
        precondition(!fallback.loading && fallback.results == [flash, "MiniMax-M4"])
        precondition(!popup.containsSettingsMenuWindowPoint(keyPoint, menuRect: popup.rootView.geometry.menuRect))
        let inputPoint = input.convert(CGPoint(x: input.bounds.midX, y: input.bounds.midY), to: nil)
        precondition(dialog.cursor(at: inputPoint) == .iBeam)
        precondition(dialog.cursor(at: keyPoint) == .arrow)
        precondition(dialog.cursor(at: CGPoint(x: 12, y: 12)) == .arrow)
        fallback.choose("MiniMax-M4")
        precondition(selected == [flash, "MiniMax-M4"])
        try await close(trigger)
        precondition(dialog.cursor(at: keyPoint) == .iBeam)
    }

    private static func assertModelProfileRows() async throws {
        let api = ModelProfile(provider: "deepseek", configuration: ModelConfiguration(
            baseURL: URL(string: "https://api.deepseek.com")!, modelName: "deepseek-flash", credentialRef: "test"))
        let local = ModelProfile.local(.codex, model: LocalAIModel("local-model"))
        let edit = L10n.text("编辑"), check = L10n.text("检查模型能力"), delete = L10n.text("删除")
        let name = "glm-5.3-flash"
        let success = ModelSettingsView.capabilityToast(for: name, capabilities: .init(
            text: .available, image: .available, tools: .available))
        precondition(success.kind == .success && success.message.contains(name))
        precondition(!success.message.contains("✓") && !success.message.contains("\n"))
        let partial = ModelSettingsView.capabilityToast(for: name, capabilities: .init(
            text: .available, image: .unavailable, tools: .available))
        precondition(partial.kind == .warning && partial.message.contains(L10n.text("图像输入")))
        precondition(!partial.message.contains(L10n.text("工具调用")))
        let unknown = ModelSettingsView.capabilityToast(for: name, capabilities: .init())
        precondition(unknown.kind == .warning && unknown.message.contains(L10n.text("未检查")))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        var custom = api
        custom.provider = "custom"
        custom.configuration.baseURL = URL(string: "https://proxy.example/v1")!
        precondition(api.providerTitle == "DeepSeek" && local.providerTitle == LocalAIProvider.codex.title)
        precondition(custom.providerTitle == "proxy.example")
        for profile in [api, custom, local] {
            var actions: [String] = []
            let row = ModelProfileRow(
                profile: profile, checking: false, onCheck: { actions.append(check) },
                onEdit: { actions.append(edit) }, onDelete: { actions.append(delete) }
            )
            let host = NSHostingView(rootView: row.settingsCardRow().frame(width: 519, height: 200))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let views = descendants(host)
            let anchors = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
            let expected = profile == local ? [check, delete] : [edit, check, delete]
            precondition(anchors.count == 1 && anchors[0].itemTitles == expected)
            precondition(!views.contains { $0 is SettingsChoiceAnchorView })
            for title in expected {
                invokeModelAction(title, from: anchors[0])
                try await Task.sleep(for: .milliseconds(250))
            }
            precondition(actions == expected && !window.isVisible && !NSApp.isActive)
        }
    }

    private static func assertModelProfileDeleteDialog(_ model: AppModel) async throws {
        AppDialogPresenter.installIfNeeded()
        let first = ModelProfile(
            provider: "deepseek",
            configuration: ModelConfiguration(
                baseURL: URL(string: "https://api.deepseek.com")!,
                modelName: "deepseek-flash",
                credentialRef: "test-delete-dialog-1"
            )
        )
        let second = ModelProfile(
            provider: "glm",
            configuration: ModelConfiguration(
                baseURL: URL(string: "https://open.bigmodel.cn/api/paas/v4")!,
                modelName: "glm-5.3-flash",
                credentialRef: "test-delete-dialog-2"
            )
        )
        model.modelProfileCatalog = ModelProfileCatalog(profiles: [first, second], activeID: first.id)
        model.settingsTab = SettingsPage.model.rawValue

        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        AppDialogPresenter.shared.offscreenOwner = window
        defer { AppDialogPresenter.shared.offscreenOwner = nil; window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))

        func requestDelete() {
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            guard let content = window.contentView else { fatalError("Missing settings window contentView") }
            content.layoutSubtreeIfNeeded()
            let views = descendants(content)
            let anchors = views.compactMap { $0 as? SettingsMoreMenuAnchorView }
                .filter { $0.itemTitles.contains(L10n.text("删除")) }
                .sorted { $0.convert($0.bounds, to: content).midY < $1.convert($1.bounds, to: content).midY }
            guard anchors.count == 2, let anchor = content.isFlipped ? anchors.last : anchors.first else {
                fatalError("Missing target provider actions")
            }
            invokeModelAction(L10n.text("删除"), from: anchor)
        }

        // 1. Clicking Cancel keeps both profiles.
        requestDelete()
        let cancelSheet = try await waitForConfirmation(in: window)
        cancelSheet.cancel.performClick(nil)
        try await Task.sleep(for: .milliseconds(250))
        precondition(model.modelProfileCatalog.profiles.count == 2,
                     "Cancelling delete confirmation must keep both model profiles")

        // 2. Clicking Delete removes the targeted profile via appDialog's derived Binding.
        requestDelete()
        let confirmSheet = try await waitForConfirmation(in: window)
        confirmSheet.confirm.performClick(nil)
        for _ in 0..<50 where model.modelProfileCatalog.profiles.count != 1 {
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(model.modelProfileCatalog.profiles.map(\.id) == [first.id],
                     "Confirming delete dialog must remove the targeted model profile (remaining: \(model.modelProfileCatalog.profiles.map(\.configuration.modelName)))")
        print("Settings model profile delete confirmation dialog regression passed")
    }

    private static func assertOutsideClickDismissal(_ model: AppModel) async throws {
        AppDialogPresenter.installIfNeeded()
        let dock = DockVisibilityController()
        dock.showDockIcon = false
        precondition(NSApp.activationPolicy() == .accessory)
        let controller = SettingsWindowController(app: model)
        controller.onOpenChange = { dock.settingsOpen = $0 }
        let presentation = WindowPresentation()
        dock.onDowngradeToAccessory = { presentation.notePolicyDowngradeToAccessory() }
        let window = controller.show(presentation: presentation)
        window.setFrameOrigin(NSPoint(x: 420, y: 180))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await Task.sleep(for: .milliseconds(250))
        precondition(controller.isVisible && controller.isOpen, "Settings window should be visible after show")
        precondition(NSApp.activationPolicy() == .regular, "Open Settings must show the Dock icon")

        let outsidePoint = NSPoint(x: max(20, window.frame.minX - 120), y: window.frame.midY)
        let background = NSWindow(contentRect: NSRect(x: outsidePoint.x - 60, y: outsidePoint.y - 60, width: 120, height: 120),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        background.isReleasedWhenClosed = false
        background.orderBack(nil)
        defer { background.close(); controller.close() }
        let local = background.convertPoint(fromScreen: outsidePoint)
        guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: local, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: background.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1)
        else { fatalError("Unable to create synthetic mouse event") }
        NSApp.postEvent(event, atStart: false)
        try await Task.sleep(for: .milliseconds(100))
        precondition(controller.isVisible, "Clicking outside Settings must keep it open so the Dock icon can bring it back")

        window.miniaturize(nil)
        for _ in 0..<50 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(20)) }
        precondition(controller.isOpen && NSApp.activationPolicy() == .regular, "Minimized Settings keeps the Dock icon")
        _ = controller.show(presentation: presentation)
        for _ in 0..<50 where window.isMiniaturized { try await Task.sleep(for: .milliseconds(20)) }
        precondition(controller.isVisible, "Reopening must restore minimized Settings")

        // Triggering Launcher, Clipboard, or AI Chat while Settings is open must keep Settings open
        // and present the requested surface cleanly.
        try await Task.sleep(for: .milliseconds(250))
        let launcher = LauncherController(model: LauncherModel(app: model, searchProviders: []))
        defer { launcher.hide() }
        launcher.show()
        try await Task.sleep(for: .milliseconds(200))
        precondition(controller.isVisible && launcher.isVisible,
                     "Opening Launcher while Settings is open must keep Settings open and show Launcher (settingsVisible=\(controller.isVisible), launcherVisible=\(launcher.isVisible), key=\(String(describing: NSApp.keyWindow)))")
        launcher.hide()

        let clipboard = ClipboardController(app: model)
        defer { clipboard.hide() }
        clipboard.show()
        try await Task.sleep(for: .milliseconds(200))
        precondition(controller.isVisible && clipboard.isVisible,
                     "Opening Clipboard while Settings is open must keep Settings open and show Clipboard (settingsVisible=\(controller.isVisible), clipboardVisible=\(clipboard.isVisible), key=\(String(describing: NSApp.keyWindow)))")
        clipboard.hide()

        let agent = AgentWindow(contentRect: NSRect(x: 460, y: 220, width: 420, height: 320),
                                styleMask: [.borderless, .miniaturizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        agent.isReleasedWhenClosed = false
        defer { agent.close() }
        presentation.show(agent)
        try await Task.sleep(for: .milliseconds(250))
        precondition(controller.isVisible && agent.isVisible && agent.alphaValue == 1 && agent.isKeyWindow,
                     "Opening AI window while Settings is open must keep Settings open and make AI window key (settingsVisible=\(controller.isVisible), agentVisible=\(agent.isVisible), key=\(agent.isKeyWindow))")

        // When Settings is tucked behind an external app's window, activating for AI must anchor
        // Settings below that external window rather than pulling it up behind AI; when Settings
        // is already above all external windows, it must not be pushed down.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let externalPID: pid_t = ownPID + 1
        let externalRect = CGRect(x: 0, y: 0, width: 800, height: 600)
        let behindExternalAnchors = WindowPresentation.backgroundWindowAnchors(
            for: [window, agent],
            excluding: agent,
            in: [
                .init(windowNumber: 9001, ownerPID: externalPID, layer: 0, alpha: 1, bounds: externalRect),
                .init(windowNumber: 9002, ownerPID: externalPID, layer: 0, alpha: 0, bounds: externalRect),
                .init(windowNumber: agent.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
                .init(windowNumber: window.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
            ],
            currentPID: ownPID
        )
        precondition(behindExternalAnchors.count == 1
                     && behindExternalAnchors[0].window === window
                     && behindExternalAnchors[0].anchorWindowNumber == 9001,
                     "Settings behind an external window must anchor below that external window")

        let frontmostAnchors = WindowPresentation.backgroundWindowAnchors(
            for: [window, agent],
            excluding: agent,
            in: [
                .init(windowNumber: window.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
                .init(windowNumber: 9001, ownerPID: externalPID, layer: 0, alpha: 1, bounds: externalRect),
            ],
            currentPID: ownPID
        )
        precondition(frontmostAnchors.isEmpty,
                     "Settings already above external windows must not be pushed behind them")

        let otherDisplayRect = CGRect(x: -2560, y: -362, width: 2560, height: 1318)
        let otherDisplayAnchors = WindowPresentation.backgroundWindowAnchors(
            for: [window, agent],
            excluding: agent,
            in: [
                .init(windowNumber: 9010, ownerPID: externalPID, layer: 0, alpha: 1, bounds: otherDisplayRect),
                .init(windowNumber: window.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
            ],
            currentPID: ownPID
        )
        precondition(otherDisplayAnchors.isEmpty,
                     "An external window on another display must not demote Settings")

        let mixedDisplayAnchors = WindowPresentation.backgroundWindowAnchors(
            for: [window, agent],
            excluding: agent,
            in: [
                .init(windowNumber: 9011, ownerPID: externalPID, layer: 0, alpha: 1, bounds: externalRect),
                .init(windowNumber: 9012, ownerPID: externalPID, layer: 0, alpha: 1, bounds: otherDisplayRect),
                .init(windowNumber: window.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
            ],
            currentPID: ownPID
        )
        precondition(mixedDisplayAnchors.count == 1
                     && mixedDisplayAnchors[0].window === window
                     && mixedDisplayAnchors[0].anchorWindowNumber == 9011,
                     "Settings covered on its own display must anchor below the covering window, not a window on another display")

        precondition(
            WindowPresentation.shouldSuppressBackgroundPromotionOnDismiss(
                wasPresentedFromExternalApp: true,
                otherVisibleNormalWindowCount: 1,
                anchoredBackgroundWindowCount: 1
            ),
            "Closing a window opened from an external app must suppress promoting a background Settings window"
        )
        precondition(
            WindowPresentation.shouldSuppressBackgroundPromotionOnDismiss(
                wasPresentedFromExternalApp: true,
                otherVisibleNormalWindowCount: 1,
                anchoredBackgroundWindowCount: 0
            ),
            "Closing a window opened from an external app must suppress promoting a Settings window on another display"
        )
        precondition(
            WindowPresentation.shouldSuppressBackgroundPromotionOnDismiss(
                wasPresentedFromExternalApp: false,
                otherVisibleNormalWindowCount: 1,
                anchoredBackgroundWindowCount: 1
            ),
            "Closing a window when all remaining normal windows are tucked behind external windows must suppress promoting them"
        )
        precondition(
            !WindowPresentation.shouldSuppressBackgroundPromotionOnDismiss(
                wasPresentedFromExternalApp: false,
                otherVisibleNormalWindowCount: 1,
                anchoredBackgroundWindowCount: 0
            ),
            "Closing AI window opened from foreground Settings must still allow Settings to regain key focus"
        )
        precondition(
            !WindowPresentation.shouldSuppressBackgroundPromotionOnDismiss(
                wasPresentedFromExternalApp: true,
                otherVisibleNormalWindowCount: 0,
                anchoredBackgroundWindowCount: 0
            ),
            "Suppression is unnecessary when no other visible normal windows exist"
        )

        let helperPID: pid_t = ownPID + 2
        let frontmostExternal = WindowPresentation.frontmostExternalOwnerPID(
            in: [
                .init(windowNumber: 9100, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
                .init(windowNumber: 9101, ownerPID: helperPID, layer: 0, alpha: 1, bounds: externalRect),
                .init(windowNumber: 9102, ownerPID: externalPID, layer: 25, alpha: 1, bounds: externalRect),
                .init(windowNumber: 9103, ownerPID: externalPID, layer: 0, alpha: 0, bounds: externalRect),
                .init(windowNumber: 9104, ownerPID: externalPID, layer: 0, alpha: 1, bounds: externalRect),
            ],
            currentPID: ownPID,
            isEligibleApp: { $0 == externalPID }
        )
        precondition(frontmostExternal == externalPID,
                     "Dismissal handoff must pick the frontmost visible layer-0 regular external app")

        assertReopenBackgroundAnchors(agent: agent, presentation: presentation, externalRect: externalRect, otherDisplayRect: otherDisplayRect)
        agent.close()

        // Closing Settings and then opening AI window must still survive the `.regular -> .accessory` policy downgrade.
        controller.close()
        precondition(!controller.isOpen && NSApp.activationPolicy() == .accessory, "Closing Settings must hide the Dock icon")
        presentation.show(agent)
        try await Task.sleep(for: .milliseconds(800))
        precondition(agent.isVisible && agent.alphaValue == 1 && agent.isKeyWindow,
                     "AI window must stay visible and key after Settings closes and hides the Dock icon")
        agent.close()

        dock.showDockIcon = true
        _ = controller.show(presentation: presentation)
        controller.close()
        precondition(NSApp.activationPolicy() == .regular, "The Dock preference keeps the icon after Settings closes")
        dock.showDockIcon = false
        print("Settings Dock presence regression passed")
    }

    private static func assertReopenBackgroundAnchorsOffscreen() {
        let presentation = WindowPresentation()
        let agent = AgentWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 320, height: 240),
            styleMask: [.borderless, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        agent.isReleasedWhenClosed = false
        agent.alphaValue = 0
        agent.orderBack(nil)
        defer { agent.close() }
        assertReopenBackgroundAnchors(
            agent: agent,
            presentation: presentation,
            externalRect: CGRect(x: 0, y: 0, width: 800, height: 600),
            otherDisplayRect: CGRect(x: -2560, y: -362, width: 2560, height: 1318)
        )
        print("WindowPresentation reopen background anchors regression passed")
    }

    private static func assertReopenBackgroundAnchors(
        agent: NSWindow,
        presentation: WindowPresentation,
        externalRect: CGRect,
        otherDisplayRect: CGRect
    ) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let externalPID: pid_t = ownPID + 1
        let otherExternalPID: pid_t = ownPID + 3

        let dockRaisedListing: [WindowPresentation.WindowListEntry] = [
            .init(windowNumber: agent.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
            .init(windowNumber: 9201, ownerPID: externalPID, layer: 0, alpha: 1, bounds: externalRect),
            .init(windowNumber: 9202, ownerPID: otherExternalPID, layer: 0, alpha: 1, bounds: externalRect),
        ]
        let reopenWithCachedAnchor = WindowPresentation.reopenBackgroundWindowAnchors(
            for: [agent],
            excluding: nil,
            in: dockRaisedListing,
            inactiveAnchors: [(agent, 9202)],
            previousExternalPID: externalPID,
            currentPID: ownPID
        )
        precondition(reopenWithCachedAnchor.count == 1
                     && reopenWithCachedAnchor[0].window === agent
                     && reopenWithCachedAnchor[0].anchorWindowNumber == 9202,
                     "Reopen must honor a still-intersecting cached inactive anchor (including non-frontmost external windows)")

        let reopenFromPreviousApp = WindowPresentation.reopenBackgroundWindowAnchors(
            for: [agent],
            excluding: nil,
            in: dockRaisedListing,
            inactiveAnchors: [],
            previousExternalPID: externalPID,
            currentPID: ownPID
        )
        precondition(reopenFromPreviousApp.count == 1
                     && reopenFromPreviousApp[0].window === agent
                     && reopenFromPreviousApp[0].anchorWindowNumber == 9201,
                     "Reopen must fall back to the covering window of the previously active external app")

        let movedAwayListing: [WindowPresentation.WindowListEntry] = [
            .init(windowNumber: agent.windowNumber, ownerPID: ownPID, layer: 0, alpha: 1, bounds: externalRect),
            .init(windowNumber: 9201, ownerPID: externalPID, layer: 0, alpha: 1, bounds: otherDisplayRect),
            .init(windowNumber: 9202, ownerPID: otherExternalPID, layer: 0, alpha: 1, bounds: otherDisplayRect),
        ]
        let reopenMovedAway = WindowPresentation.reopenBackgroundWindowAnchors(
            for: [agent],
            excluding: nil,
            in: movedAwayListing,
            inactiveAnchors: [(agent, 9202)],
            previousExternalPID: externalPID,
            currentPID: ownPID
        )
        precondition(reopenMovedAway.isEmpty,
                     "Reopen must not demote AI window when the cached external window moved away or sits on another display")

        let previousLevel = agent.level
        agent.level = .floating
        let reopenPinned = WindowPresentation.reopenBackgroundWindowAnchors(
            for: [agent],
            excluding: nil,
            in: dockRaisedListing,
            inactiveAnchors: [(agent, 9201)],
            previousExternalPID: externalPID,
            currentPID: ownPID
        )
        agent.level = previousLevel
        precondition(reopenPinned.isEmpty,
                     "Pinned floating AI windows must never be demoted on Dock reopen")

        var reopenOpened = false
        presentation.reopenNonActivatingSurface {
            reopenOpened = true
        }
        precondition(reopenOpened,
                     "Dock reopen without a fresh external activation must open the floating launcher synchronously")
    }

    private static func assertSubpageStackTransitions(_ model: AppModel) async throws {
        try model.memory.ensureExists()
        try model.memory.add("Asky 设置多级导航验证")
        model.preferences.appearance = "dark"
        model.settingsTab = SettingsPage.data.rawValue
        let window = SettingsWindow.make(app: model)
        let presentation = WindowPresentation()
        presentation.show(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await Task.sleep(for: .milliseconds(350))
        defer { window.close() }

        func clickWindowPoint(x: CGFloat, yFromTop: CGFloat) {
            let contentHeight = window.contentView?.bounds.height ?? window.contentLayoutRect.height
            let local = NSPoint(x: x, y: contentHeight - yFromTop)
            let now = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: local, modifierFlags: [],
                                                timestamp: now, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: local, modifierFlags: [],
                                              timestamp: now + 0.02, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else {
                fatalError("Unable to create synthetic mouse event")
            }
            NSApp.sendEvent(down)
            NSApp.sendEvent(up)
        }

        func capture(_ name: String) throws {
            let path = "build/settings-subpage-\(name).png"
            guard let view = window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                fatalError("capture failed for \(path)")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }

        let suffix = " — \(NSLocalizedString("Asky 设置", comment: ""))"
        precondition(window.title == "\(SettingsPage.data.title)\(suffix)",
                     "Level 1 title mismatch: \(window.title)")

        // Level 1 -> Level 2 (记忆 card is the second card of AgentIdentityCardsRow)
        let detailOriginX: CGFloat = SettingsMetrics.sidebarWidth
        let detailWidth = window.contentLayoutRect.width - detailOriginX
        clickWindowPoint(x: detailOriginX + detailWidth * 0.75, yFromTop: 150)
        try await Task.sleep(for: .milliseconds(350))
        precondition(window.title == "\(NSLocalizedString("记忆", comment: ""))\(suffix)",
                     "Level 2 title mismatch: \(window.title)")
        try capture("l2-settled")

        // Level 2 -> Level 1 (back button)
        clickWindowPoint(x: detailOriginX + 29, yFromTop: 26)
        try await Task.sleep(for: .milliseconds(350))
        precondition(window.title == "\(SettingsPage.data.title)\(suffix)",
                     "Pop to Level 1 title mismatch: \(window.title)")

        print("Settings multi-level subpage stack transitions regression passed")
    }

    private static func assertBindingAvailability(_ model: AppModel) async throws {
        let saved = model.preferences
        defer { model.preferences = saved }
        let coordinator = model.shortcutCoordinator
        let key = LauncherActionShortcut(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        let page = SettingsTab.shortcuts.rawValue
        let pane = SystemSettingID.trackpad.rawValue
        let path = "/Applications/Hidden.app"
        var p = SettingsPreferences()
        p.systemSettingsEnabled = true
        p.windowManagementEnabled = true
        p.pluginHotKeys["missing/main"] = key
        p.snippetHotKeys["missing"] = key
        p.quickActions.actions[0].shortcut = key
        p.quickActions.enabled = false
        p.hiddenApplicationPaths.insert(path)
        p.applicationHotKeys[path] = key
        p.systemSettingHotKeys[pane] = key
        p.disabledSystemSettings.insert(pane)
        p.settingsPageHotKeys[page] = key
        p.disabledSettingsPageCommands.insert(page)
        p.settingsPageHotKeys[SettingsTab.chrome.rawValue] = key
        p.disabledSettingsPageCommands.insert(SettingsTab.chrome.rawValue)
        model.preferences = p
        func bindings() -> [ShortcutBindingID: LauncherActionShortcut] {
            HotKeyManager.bindings(in: coordinator.activePreferences)
        }
        precondition(!bindings().values.contains(key))
        precondition(coordinator.conflictMessage(for: .menuSearch, code: key.code, modifiers: key.modifiers) == nil)
        precondition(coordinator.applyLocal(.previewZoomIn, code: key.code, modifiers: key.modifiers, label: key.label) == .accepted)
        p.localShortcuts = model.preferences.localShortcuts
        precondition(model.preferences == p, "Editing a local binding must preserve inactive shortcuts")
        precondition(coordinator.resetLocal(.previewZoomIn) == .accepted)
        model.preferences.disabledSettingsPageCommands.remove(page)
        precondition(bindings()[.settingsPage(page)] == key)
        let conflict = String(format: L10n.text("与「%@」冲突"), SettingsTab.shortcuts.title)
        precondition(coordinator.applyPluginHotKey("missing/new", code: key.code, modifiers: key.modifiers,
                                                   label: key.label) == .rejected(conflict))
        precondition(model.preferences.pluginHotKeys["missing/new"] == nil)
        model.preferences.disabledSettingsPageCommands.insert(page)
        model.preferences.disabledSystemSettings.remove(pane)
        precondition(bindings()[.systemSetting(.trackpad)] == key)
        model.preferences.systemSettingsEnabled = false
        precondition(!bindings().values.contains(key))
        let spec = WindowShortcutPreset.rectangle.bindings[.leftHalf]!
        model.preferences.pluginHotKeys["missing/main"] = .init(code: spec.code, modifiers: spec.modifiers, label: spec.label)
        let plan = coordinator.windowPresetPlan(.rectangle)
        precondition(plan.assignments[.leftHalf] != nil)
        model.preferences.menuSearchHotKey = .init(code: spec.code, modifiers: spec.modifiers, label: spec.label)
        precondition(!coordinator.applyWindowPreset(.rectangle, confirming: plan))
        precondition(coordinator.windowPresetPlan(.rectangle).skipped.contains(.leftHalf))

        let writes = model.capabilitySettingsWrites
        var order: [Int] = []
        writes.enqueue {
            try? await Task.sleep(for: .milliseconds(20))
            order.append(1)
        }
        writes.enqueue { order.append(2) }
        await writes.pending?.value
        precondition(order == [1, 2] && writes.pending == nil)
    }

    private static func assertSharedKeywords(_ model: AppModel) throws {
        let saved = model.preferences
        defer { model.preferences = saved }
        model.preferences.disabledBuiltInCommands = []
        let commands = model.commandCoordinator
        for id in ["go", "yt", "files", "applications", "link", "ai"] {
            _ = try commands.saveLauncherKeyword("Same", for: id).get()
        }
        let link = Quicklink(name: "Example", template: "https://example.org/{query}", keyword: "same")
        model.preferences.quicklinks = [link]
        model.preferences.aliases = ["A", "B"].map { LauncherAlias(alias: "same", kind: "shortcut", target: $0) }
        let launcher = LauncherModel(app: model, searchProviders: [])
        launcher.inputText = "SAME"
        let matches = launcher.results.prefix(9)
        precondition(matches.filter { $0.target.kind == "launcher-alias" }.count == 2)
        precondition(matches.filter { $0.target.kind == "keyword-match" }.count == 2)
        precondition(matches.filter { $0.target.kind == "search-command" }.count == 4)
        precondition(matches.contains { $0.target.identifier == link.id.uuidString })
        for id in ["yt", "go", "files", "applications", "ai", "link", link.id.uuidString] {
            launcher.setFilter(.all, query: "")
            launcher.inputText = "same demo"
            precondition(!launcher.hasScope && launcher.results.count == 9)
            guard let row = launcher.results.first(where: {
                $0.target.identifier == id || launcher.builtInCommandIDs[$0.id] == id
            }) else { preconditionFailure("Missing choice for \(id)") }
            launcher.execute(row, action: .open)
            precondition(launcher.inputText == "demo")
            switch id {
            case "yt", "go":
                precondition(launcher.commandInput?.command.urlTemplate == KeywordCommand.builtIn.first { $0.keyword == id }?.urlTemplate)
            case "files", "applications": precondition(launcher.filter.rawValue == id)
            case "ai": precondition(launcher.isAIScope)
            case "link": precondition(launcher.isLinkScope)
            default: precondition(launcher.quicklinkScope?.id == link.id)
            }
        }
    }

    private static func assertKeywordOwners(_ model: AppModel) {
        let saved = model.preferences
        defer { model.preferences = saved }
        let commands = model.commandCoordinator
        let owners: [KeywordOwner] = [
            .windowCommand(WindowTilingCommandID.leftHalf.rawValue), .systemAction(SystemActionID.darkMode.rawValue),
            .systemSetting(SystemSettingID.trackpad.rawValue), .settingsPage(SettingsTab.model.rawValue)
        ]
        let others: [KeywordOwner] = [.launcher("ai"), .terminal, .room(UUID()), .quickAction("test"), .alias(UUID()),
                                      .quicklink(UUID()), .plugin("demo/main"), .snippet(nil)]
        for owner in owners {
            precondition(commands.saveAlias("UniqueTest", for: owner) == .success("UniqueTest"))
            for target in owners + others {
                precondition(commands.validateKeyword("uniquetest", for: target) == nil)
            }
            precondition(commands.saveAlias("a b", for: owner) == .failure(.invalid(L10n.text("别名不能包含空格"))))
            precondition(commands.saveAlias("", for: owner) == .success(""))
        }
        precondition(commands.aliasProblem("two words", excludingAliasID: UUID()) == L10n.text("别名不能包含空格"))
        let panel = PanelCommand.systemSettings
        precondition(SettingsSearchIndex.search(panel.localizedTitle, app: model).contains {
            $0.id == panel.highlightID && $0.destination == .extensionModule(.systemSettings, highlightID: panel.highlightID)
        })
        precondition(SettingsSearchIndex.search("clipboard", app: model).filter {
            $0.destination == model.searchCommandDestination("clipboard")
        }.count == 1)
        let labels = Set(DataAndMCPSettingsView.sourceLabels.map { $0.0 })
        precondition(labels.isSuperset(of: DataAndMCPSettingsView.exposableSources))
    }

    private static func assertModuleTitleCollapse(_ model: AppModel) async throws {
        let bar = SettingsPageLayout.headerHeight
        let band = SettingsPageLayout.topFadeHeight
        for offset: CGFloat in [-10, 0, 80] {
            let fade = ScrollEdgeFade(offset: offset, viewport: 480, total: 640, header: bar, fadesBottom: false)
            precondition(fade.top == (offset > 0 ? bar + bar * 0.125 : 0))
            precondition(fade.blurSpec.isTopActive == (offset > 0))
        }
        precondition(SettingsPageLayout.titleProgress(top: bar + band) == 0)
        precondition(SettingsPageLayout.titleProgress(top: bar + band / 2) == 0.5)
        precondition(SettingsPageLayout.titleProgress(top: bar) == 1)

        var mounted: SettingsPageScrollState?
        SettingsPageScrollState.didMount = { _, state in mounted = state }
        defer { SettingsPageScrollState.didMount = nil }
        model.settingsRouter.selectedTab = .calculator
        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        window.setContentSize(SettingsWindow.minimumSize)
        defer { window.close() }
        let content = window.contentView!

        func detailView() -> NSView {
            guard let split = window.contentViewController?.children.first as? NSSplitViewController,
                  let detail = split.splitViewItems.dropFirst().first?.viewController.view else {
                preconditionFailure("Missing detail pane")
            }
            return detail
        }
        func setScrollOffset(_ offset: CGFloat) {
            let detail = detailView()
            guard let scroll = findScrollView(in: detail), let document = scroll.documentView else {
                preconditionFailure("Missing detail scroll view")
            }
            let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
            precondition(offset <= maximum, "Insufficient scroll travel: \(maximum)")
            let y = document.isFlipped ? offset : maximum - offset
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            content.layoutSubtreeIfNeeded()
        }
        func capture() -> NSBitmapImageRep {
            content.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                fatalError("capture failed")
            }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            return bitmap
        }
        // Measure text contrast against the canvas so two nonzero but faint titles cannot pass.
        func contrast(_ bitmap: NSBitmapImageRep, in region: CGRect) -> CGFloat {
            let scale = CGFloat(bitmap.pixelsWide) / content.bounds.width
            let detailX = detailView().convert(detailView().bounds, to: content).minX
            func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                bitmap.colorAt(x: Int((detailX + x) * scale), y: Int(y * scale))!
                    .usingColorSpace(.sRGB)!.brightnessComponent
            }
            let background = brightness(320, 26)
            var peak: CGFloat = 0
            for y in stride(from: region.minY, to: region.maxY, by: 1) {
                for x in stride(from: region.minX, to: region.maxX, by: 1) {
                    peak = max(peak, abs(brightness(x, y) - background))
                }
            }
            return peak
        }

        let compact = CGRect(x: 24, y: 10, width: 160, height: 32)
        for appearance in ["light", "dark"] {
            model.preferences.appearance = appearance
            window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            try await Task.sleep(for: .milliseconds(400))
            var previous: CGFloat = 0
            var reference = CGRect.zero
            for offset in [0, 45, 64, 80, 110, 160] {
                setScrollOffset(CGFloat(offset))
                try await Task.sleep(for: .milliseconds(150))
                let image = capture()
                let title = contrast(image, in: compact)
                // Sample the right half of the centered title so long pinned titles stay outside the probe.
                let hero = contrast(image, in: CGRect(x: detailView().bounds.midX, y: max(0, 136 - CGFloat(offset)),
                                                      width: 74, height: 25))
                print("Handoff \(appearance) \(offset) pt, compact \(title), hero \(hero)")
                try image.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/settings-compact-title-\(appearance)-\(offset).png"))
                precondition(title + 0.02 >= previous, "Pinned title lost contrast during upward scroll")
                previous = title
                if offset == 0 { precondition(title < 0.02 && hero > 0.6) }
                if offset == 64 { precondition((0.25...0.65).contains(title) && (0.2...0.65).contains(hero)) }
                if offset >= 80 { precondition(title > 0.65 && hero < 0.08) }
                if offset == 160 {
                    guard let mounted, mounted.titleProgress == 1 else { preconditionFailure("Incomplete handoff") }
                    reference = mounted.compactTitleFrame
                }
            }
            setScrollOffset(0)
            try await Task.sleep(for: .milliseconds(150))
            precondition(contrast(capture(), in: compact) < 0.02 && mounted?.titleProgress == 0,
                         "Pinned title remained after scrolling back")
            let detailX = detailView().convert(detailView().bounds, to: content).minX
            precondition(abs(reference.minX - detailX - SettingsMetrics.contentHorizontalPadding) <= 0.5 &&
                         abs(reference.midY - bar / 2) <= 0.5, "Unexpected scrolled title frame \(reference)")
            for page in [SettingsTab.general, .shortcuts] {
                mounted = nil
                model.settingsRouter.selectTab(page)
                try await Task.sleep(for: .milliseconds(300))
                let image = capture()
                guard let state = mounted else { preconditionFailure("Missing compact title") }
                let frame = state.compactTitleFrame
                print("TITLE \(appearance) \(page.id) alpha=\(state.titleProgress) frame=\(frame) reference=\(reference)")
                precondition(state.fadeHeight == 0 && state.titleProgress == 1 && contrast(image, in: compact) > 0.65)
                precondition(abs(frame.minX - reference.minX) <= 0.5 && abs(frame.midY - reference.midY) <= 0.5)
            }
            model.settingsRouter.selectTab(.calculator)
        }
    }

    private static func assertUsageCounts() {
        let countFont = UsageNumbers.countFont
        let directory = Bundle.main.resourceURL!.appending(path: "ThirdParty/DINish")
        let source = CTFontCopyAttribute(countFont, kCTFontURLAttribute) as? URL
        precondition(countFont.fontName == "DINish-Bold" && countFont.pointSize == 42)
        precondition(source?.standardizedFileURL == directory.appending(path: "DINish-Bold.ttf").standardizedFileURL)
        let license = CTFontCopyName(countFont, kCTFontLicenseNameKey) as String?
        precondition(license?.contains("SIL Open Font License, Version 1.1") == true)
        let licenseFile = try? String(contentsOf: directory.appending(path: "OFL.txt"), encoding: .utf8)
        precondition(licenseFile?.contains("SIL OPEN FONT LICENSE Version 1.1") == true)
        // The two-byte fsType field starts at offset 8 of the OpenType OS/2 table.
        let os2 = CTFontCopyTable(countFont, CTFontTableTag(kCTFontTableOS2), []) as Data?
        precondition(os2?.dropFirst(8).prefix(2).elementsEqual([0, 0]) == true)

        let compact: [(Int, String)] = [
            (10_000, "10K"), (12_345, "12.3K"), (12_500, "12.5K"), (123_456, "123K"),
            (999_499, "999K"), (999_500, "1M"), (999_999, "1M"), (1_234_567, "1.23M"),
            (99_999_999, "100M"), (123_456_789, "123M"), (999_999_999, "1B"),
            (1_200_000_000, "1.2B"), (999_999_999_999, "1T"), (Int.max, "9220000T"),
        ]
        for language in ["zh-Hans", "zh-Hant", "ja", "ko", "en", "es", "pt", "fr"] {
            let locale = Locale(identifier: language)
            let small = [0, 770, 9_850, 9_999].map { ($0, $0.formatted(.number.locale(locale))) }
            for (value, expected) in small + compact {
                let count = UsageCount(value, locale: locale)
                precondition(count.display == expected, "Unexpected \(language) count for \(value): \(count.display)")
                precondition(count.exact == value.formatted(.number.locale(locale)))
                let cardWidth = SettingsMetrics.detailMinimumWidth - 2 * SettingsMetrics.contentHorizontalPadding
                for font in [Font(countFont), Font.system(size: 42, weight: .bold)] {
                    let text = Text(verbatim: count.display).font(font).monospacedDigit()
                    let width = NSHostingView(rootView: text).fittingSize.width
                    precondition(width * 0.6 <= (cardWidth - 2) / 3 - 12, "Count would truncate: \(count.display)")
                }
            }
        }
    }

    private static func assertUsage() async throws {
        assertUsageCounts()
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-usage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(root: root)
        precondition(SettingsSidebarGroup.system.tabs == [.extensions, .usage, .backup, .about])
        precondition(SettingsSearchIndex.search("usage", app: model).contains { $0.destination == .tab(.usage) })
        precondition(SettingsPageCommands.allTabs.contains(.usage))
        assertModuleHeader(.usage)
        model.settingsRouter.navigate(legacyTabID: "usage")
        precondition(model.settingsRouter.selectedTab == .usage && model.settingsRouter.activeLegacyTabID == "usage")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12))!
        func date(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: now)! }
        var records = [UsageDay(date: date(-160), launcher: 1),
                       UsageDay(date: date(-7), launcher: 4),
                       UsageDay(date: date(-6), questions: 3),
                       UsageDay(date: now, launcher: 10, questions: 2)]
        let leap = calendar.date(from: DateComponents(year: 2024, month: 2, day: 29, hour: 12))!
        let extreme = UsageSnapshot(records: [
            UsageDay(date: leap, launcher: .max, questions: .min),
            UsageDay(date: calendar.startOfDay(for: leap), launcher: 1, questions: .max),
            UsageDay(date: leap.addingTimeInterval(-86400), launcher: 1, questions: 2),
            UsageDay(date: leap.addingTimeInterval(-172800), launcher: -1),
            UsageDay(date: leap.addingTimeInterval(86400), launcher: 10)
        ], period: .year, page: 0, now: leap, calendar: calendar)
        precondition(UsageCount(.min).display == UsageCount(0).display)
        precondition(extreme.activeDays == 2 && extreme.launches == .max && extreme.questions == .max)
        precondition(extreme.days[136].total == .max && extreme.level(extreme.days[136]) == 4)
        precondition(extreme.days[137].total == 0 && extreme.days[134].launcher == 0)
        precondition(ChatShareCardRenderer.renderPNG(usage: extreme, appearance: ShareCardAppearance.allCases[0]) != nil)
        let week = UsageSnapshot(records: records, period: .week, page: 0, now: now, calendar: calendar)
        precondition(week.launches == 10 && week.questions == 5 && week.activeDays == 2)
        precondition(week.days.count == 140 && calendar.component(.weekday, from: week.days[0].date) == 2)
        precondition(week.days.filter { $0.date > week.today }.count == 3)
        precondition(week.canGoBack)
        let day = week.days[136]
        precondition(day.total == 12 && week.level(day) == 2)
        precondition(day.usageMetrics.map(\.label) == [L10n.text("总数"), "Launcher", "AI"])
        precondition(day.usageMetrics.map(\.value) == [12, 10, 2].map { $0.formatted() })
        let idle = week.days[135]
        precondition(week.level(idle) == 0)
        let zero = 0.formatted()
        precondition(idle.usageMetrics.map(\.value) == [zero, zero, zero])
        precondition(week.level(UsageDay(date: now, launcher: 4, questions: 1)) == 2)
        let past = UsageSnapshot(records: records, period: .all, page: 1, now: now, calendar: calendar)
        precondition(!past.canGoBack && past.launches == 15 && past.questions == 5 && past.activeDays == 4)
        precondition(calendar.date(byAdding: .day, value: 1, to: past.days.last!.date) == week.days.first!.date)
        let empty = UsageSnapshot(records: [], period: .today, page: 0)
        precondition(empty.activeDays == 0 && empty.launches == 0 && !empty.canGoBack)
        records.removeAll()
        precondition(week.questions == 5)
        let month = UsageSnapshot(records: [UsageDay(date: date(-30), launcher: 2),
                                            UsageDay(date: date(-29), launcher: 1)],
                                  period: .month, page: 0, now: now, calendar: calendar)
        precondition(month.launches == 1 && month.activeDays == 1)
        let usage = UsageStore(model.store.db)
        let today = Date()
        try model.store.db.transaction {
            let conversations = ConversationStore(model.store)
            let conversation = try conversations.create(title: "Usage")
            for day in 0..<140 {
                let when = Calendar.current.date(byAdding: .day, value: -day, to: today)!
                for _ in 0..<((day * 17) % 41) { try usage.recordLauncherOpen(at: when) }
                if day % 2 == 0 {
                    try conversations.append(conversationID: conversation, role: "user", text: "Test", now: when)
                }
            }
        }
        let report = UsageSnapshot(records: try usage.days(), period: .all, page: 0, now: today)
        precondition(report.questions == 70 && report.launches == 2804 && report.activeDays == 138)
        for appearance in ShareCardAppearance.allCases {
            guard let data = ChatShareCardRenderer.renderPNG(usage: report, appearance: appearance),
                  let image = NSBitmapImageRep(data: data) else { fatalError("Missing usage PNG") }
            precondition(image.pixelsWide == 1200 && image.pixelsHigh > 800)
            try data.write(to: URL(filePath: "build/usage-share-\(appearance.rawValue).png"))
            guard let reply = ChatShareCardRenderer.renderPNG(text: "Hello", appearance: appearance),
                  NSBitmapImageRep(data: reply)?.pixelsWide == 1200 else { fatalError("Missing chat PNG") }
        }

        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for appearance in ShareCardAppearance.allCases {
            window.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            for size in [SettingsWindow.initialSize, SettingsWindow.minimumSize] {
                window.setContentSize(size)
                guard let view = window.contentView else { fatalError("Missing usage view") }
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                precondition(!window.isVisible && !window.isKeyWindow)
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("capture") }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(filePath: "build/usage-page-\(appearance.rawValue)-\(Int(size.height)).png"))
            }
        }
        print("Usage routing, periods, calendar, sharing, and offscreen settings passed")
    }

    private static func assertModuleHeader(_ tab: SettingsTab) {
        let icon = NSImage(named: tab.headerIconAsset)
        precondition(icon?.size == NSSize(width: 48, height: 48) && icon?.isTemplate == false,
                     "Missing full-size module icon for \(tab)")
        for scheme in [ColorScheme.light, .dark] {
            for scale in [1, 2] {
                let header = SettingsModuleHeader(tab: tab, title: tab.title, subtitle: tab.moduleDescription)
                    .frame(width: 320)
                    .environment(\.colorScheme, scheme)
                    .environment(\.displayScale, CGFloat(scale))
                let renderer = ImageRenderer(content: header)
                renderer.scale = CGFloat(scale)
                guard let image = renderer.cgImage else { fatalError("Missing header for \(tab)") }
                let bitmap = NSBitmapImageRep(cgImage: image)
                func opaque(_ x: Int, _ y: Int) -> Bool {
                    bitmap.colorAt(x: x * scale, y: y * scale)!.alphaComponent > 0.5
                }
                // The 48 pt source artwork renders as a centered 56 pt tile.
                // Some exports have a partially transparent edge pixel at 2x. Check each full point.
                let span = (0..<320).filter { x in
                    (0..<scale).contains { dx in
                        bitmap.colorAt(x: x * scale + dx, y: 28 * scale)!.alphaComponent > 0.5
                    }
                }
                precondition(span == Array(132...187), "Unexpected header icon width for \(tab) \(scheme) @\(scale)x \(span)")
                precondition(!opaque(132, 0) && !opaque(187, 55), "White canvas visible around \(tab)")
            }
        }
    }

    private static func assertMenuBarInlineList(_ model: AppModel) {
        let list = NSHostingView(rootView: DSSectionCard { SystemActionsMenuBarList(app: model) }.frame(width: 520))
        let selected = model.preferences.resolvedSystemActionsMenuBarIDs
        precondition(list.fittingSize.height == CGFloat(selected.count + 1) * DSSizing.commandRow,
                     "Only the add row and selected actions should be visible: \(list.fittingSize)")
        precondition(list.window == nil && !NSApp.isActive)
    }

    private static func assertMenuBarPopover(_ model: AppModel) async throws {
        assertMenuBarInlineList(model)
        let headphones = SystemActionCatalog.action(for: .bluetoothHeadphones)
        let generic = L10n.text("蓝牙耳机", table: .systemActions)
        let name = "AirPods Pro"
        let longName = String(repeating: "AirPods Pro ", count: 10) + "Max"
        let cases: [(String, SystemActionState, String)] = [
            ("unavailable", .init(available: false), generic),
            ("disconnected", .init(enabled: false, detail: name), generic),
            ("connected", .init(enabled: true, detail: name), name),
            ("long", .init(enabled: true, detail: longName), longName)
        ]
        for (scenario, state, expected) in cases {
            precondition(SystemActionsMenuBarModel.title(for: headphones, state: state) == expected)
            try await assertMenuBarPopoverGeometry(model, scenario: scenario, headphones: state, expected: expected)
        }
        for state in [SystemActionState(enabled: true, known: false, detail: name),
                      SystemActionState(enabled: true, available: false, detail: name),
                      SystemActionState(enabled: true, detail: "  "), SystemActionState(enabled: true)] {
            precondition(SystemActionsMenuBarModel.title(for: headphones, state: state) == generic)
        }
        try await assertMenuBarSwitchAnimationLifecycle(model)
    }

    private static func assertMenuBarPopoverGeometry(_ model: AppModel, scenario: String,
                                                     headphones: SystemActionState, expected: String) async throws {
        typealias Panel = SystemActionsMenuBarController
        let savedGlass = SurfaceCompatibility.state.liquidGlassEnabled
        let savedMeasurement = DSSettingsMeasurement.record
        defer {
            SurfaceCompatibility.state.liquidGlassEnabled = savedGlass
            DSSettingsMeasurement.record = savedMeasurement
        }
        let ids = model.preferences.resolvedSystemActionsMenuBarIDs
        precondition(ids.contains(.bluetoothHeadphones) && ids.count == Panel.maxVisibleRows)
        precondition(Panel.hoverRadius + Panel.edgeInset == DSRadius.popover)
        for scheme in [ColorScheme.light, .dark] {
            for glass in [false, true] {
                SurfaceCompatibility.state.liquidGlassEnabled = !glass
                let controller = Panel(app: model, statusItemProvider: { nil }, onOpenLauncherSystemActions: {})
                controller.stateModel.states[.bluetoothHeadphones] = headphones
                controller.stateModel.states[.trueTone] = SystemActionState(available: false)
                var frames: [String: CGRect] = [:]
                var switches: [CGRect] = []
                DSSettingsMeasurement.record = { role, rect in
                    if role == "switch" { switches.append(rect) }
                    else { frames[role] = rect }
                }
                let panel = controller.preparePanelForTesting()
                panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                defer { panel.close() }
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                WindowSurface.reconcile(panel)
                guard let surface = panel.contentView else { preconditionFailure("Missing popover surface") }
                surface.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                surface.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
                for layer in [surface.layer, surface.superview?.layer] {
                    precondition(layer?.cornerRadius == DSRadius.popover && layer?.cornerCurve == .continuous
                                 && layer?.masksToBounds == true)
                }
                if #available(macOS 26, *), WindowSurface.usesNativeGlass {
                    precondition(surface is NSGlassEffectView)
                } else {
                    precondition(surface is LegacySurfaceContainerView)
                    precondition(surface.subviews.contains { ($0 as? NSVisualEffectView)?.blendingMode == .behindWindow })
                }
                let width = surface.bounds.width
                guard let left = frames["popover-settings"], let right = frames["popover-search"],
                      let divider = frames["popover-divider"] else { preconditionFailure("Missing popover footer") }
                precondition(left.size == right.size && left.height == DSSizing.floatingToolbarHeight)
                precondition(left.minX == Panel.edgeInset && width - right.maxX == Panel.edgeInset)
                precondition(surface.bounds.height - left.maxY == Panel.edgeInset && left.midY == right.midY)
                precondition(abs(divider.midX - width / 2) <= 0.5 && abs(divider.midY - left.midY) <= 0.5)
                for (index, id) in ids.enumerated() {
                    let title = id == .bluetoothHeadphones ? expected
                        : L10n.text(SystemActionCatalog.action(for: id).titleKey, table: .systemActions)
                    guard let row = frames["popover-row-" + id.rawValue],
                          let label = frames["popover-title-" + id.rawValue + "-" + title],
                          let icon = frames["popover-icon-" + id.rawValue] else { preconditionFailure("Missing row for \(id)") }
                    precondition(row.minX == Panel.edgeInset && width - row.maxX == Panel.edgeInset)
                    precondition(row.minY == Panel.edgeInset + CGFloat(index) * Panel.rowHeight && row.height == Panel.rowHeight)
                    precondition(row.height == 44 && abs(label.midY - row.midY) <= 0.5)
                    precondition(abs(label.height - DSTypography.Token.cellTitle.lineHeight) <= 0.5)
                    precondition(label.maxX < width - 16 - DSSizing.switchWidth)
                    precondition(icon.minX == 16 && icon.midY == row.midY)
                    precondition(switches.contains { $0.size == CGSize(width: 36, height: 16)
                        && $0.midY == row.midY && width - $0.maxX == 16 })
                }
                if CommandLine.arguments.contains("--snapshots") {
                    let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
                    surface.cacheDisplay(in: surface.bounds, to: bitmap)
                    let path = "build/system-actions-\(scenario)-\(scheme)-glass-\(glass).png"
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
                }
                print("PASS system actions popover \(scenario) \(scheme) glass=\(glass) rows=\(ids.count) height=\(Panel.rowHeight)")
            }
        }
    }

    private static func assertMenuBarSwitchAnimationLifecycle(_ model: AppModel) async throws {
        let stateModel = SystemActionsMenuBarModel()
        let clearDownloads = SystemActionCatalog.action(for: .clearDownloads)
        let ejectDisks = SystemActionCatalog.action(for: .ejectDisks)
        let darkMode = SystemActionCatalog.action(for: .darkMode)

        let saved = model.preferences.systemActionsMenuBarItems
        defer { model.preferences.systemActionsMenuBarItems = saved }
        let actions = [clearDownloads, ejectDisks, darkMode]
        model.preferences.systemActionsMenuBarItems = actions.map { $0.id.rawValue }
        let probe = DSActionProbe()
        let view = SystemActionsMenuBarView(app: model, stateModel: stateModel,
            onTriggerAction: { stateModel.beginExecution($0.id, optimisticTarget: true) },
            onOpenSettings: {}, onOpenAllActions: {})
        let host = NSHostingView(rootView: view.environment(\.dsActionProbe, probe))
        let size = NSSize(width: SystemActionsMenuBarController.panelWidth,
                          height: SystemActionsMenuBarController.desiredHeight(forItemCount: actions.count))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let keys = actions.map { "switch:" + L10n.text($0.titleKey, table: .systemActions) }
        host.layoutSubtreeIfNeeded()
        let initial = probe.frames
        precondition(keys.allSatisfy { initial[$0] != nil && probe.mounts[$0] == 1 })
        func checkSwitches() {
            host.layoutSubtreeIfNeeded()
            precondition(keys.allSatisfy { probe.mounts[$0] == 1 && probe.frames[$0] == initial[$0] },
                         "A switch moved or remounted during execution")
            precondition(!window.isVisible && !NSApp.isActive)
        }

        // 1. One-shot action keeps switch identity intact across OFF -> ON -> OFF.
        let startedAt = ContinuousClock.now
        probe.actions[keys[0]]?()
        precondition(stateModel.isSwitchOn(for: clearDownloads),
                     "One-shot menu bar action must optimistically flip ON immediately for switch animation")
        precondition(!stateModel.spinnerIDs.contains(.clearDownloads),
                     "Fast actions must not immediately show a spinner and tear down the switch")

        stateModel.markCompleted(
            .clearDownloads,
            startedAt: startedAt,
            holdAfterFinish: .milliseconds(80),
            minimumTotal: .milliseconds(120)
        )
        stateModel.finishBusy(.clearDownloads)
        precondition(stateModel.isSwitchOn(for: clearDownloads),
                     "Completed one-shot action must stay ON briefly before animating back OFF")

        try await Task.sleep(for: .milliseconds(180))
        precondition(!stateModel.isSwitchOn(for: clearDownloads),
                     "Completed one-shot action must return to OFF after the hold interval")

        checkSwitches()

        // 2. Immediate failure holds ON briefly so SwiftUI drives an animated ON -> OFF rollback.
        let ejectStart = ContinuousClock.now
        probe.actions[keys[1]]?()
        stateModel.settlePendingTarget(.ejectDisks, startedAt: ejectStart, matchesTarget: false)
        stateModel.finishBusy(.ejectDisks)
        precondition(stateModel.isSwitchOn(for: ejectDisks),
                     "Immediate failure must hold ON briefly so SwiftUI renders before rolling back")
        try await Task.sleep(for: .milliseconds(280))
        precondition(!stateModel.isSwitchOn(for: ejectDisks),
                     "Failed action must smoothly roll back to OFF")

        checkSwitches()

        // 3. Stateful toggle transitions smoothly without recreating the switch.
        let darkStart = ContinuousClock.now
        probe.actions[keys[2]]?()
        precondition(stateModel.isSwitchOn(for: darkMode))
        try await Task.sleep(for: SystemActionsMenuBarModel.spinnerDelay + .milliseconds(100))
        precondition(stateModel.spinnerIDs == [.darkMode])
        checkSwitches()
        stateModel.states[.darkMode] = SystemActionState(enabled: true, available: true, known: true)
        stateModel.settlePendingTarget(.darkMode, startedAt: darkStart, matchesTarget: true)
        stateModel.finishBusy(.darkMode)
        precondition(stateModel.isSwitchOn(for: darkMode))
        try await Task.sleep(for: .milliseconds(80))
        checkSwitches()
    }

    private static func assertMCPServiceIcons() {
        let figma = "/Applications/Figma.app"
        let paths = ["figma": figma, "visual studio code": "/Applications/Visual Studio Code.app"]
        let desktop = ExternalMCPServerConfig(name: "Figma Desktop", kind: .remote)
        precondition(desktop.applicationPath(in: paths) == figma)
        precondition(desktop.applicationPath(in: ["figma": figma, "figma desktop": "exact"]) == "exact")
        let local = ExternalMCPServerConfig(name: "mcp-server-Visual_Studio_Code", kind: .local)
        precondition(local.applicationPath(in: paths) == paths["visual studio code"])
        let bundled = ExternalMCPServerConfig(name: "Design", kind: .local, command: figma + "/Contents/MacOS/server")
        precondition(bundled.applicationPath(in: paths) == figma)
        precondition(bundled.applicationPath(in: [:]) == nil)
        precondition(ExternalMCPServerConfig(name: "Figma Files", kind: .remote).applicationPath(in: paths) == nil)
        precondition(NSImage(named: SettingsTab.mcp.iconAsset) != nil && NSImage(named: "AskyLogo") != nil)
    }

    private static func assertExternalMCPTools(_ model: AppModel) throws {
        func tool(_ name: String, read: Bool? = nil, destructive: Bool? = nil,
                  description: String = "") throws -> ExternalMCPTool {
            var fields: [String: JSONValue] = [
                "serverID": "fixture", "serverName": "Design", "remoteName": .string(name),
                "exposedToolName": .string("mcp_design__" + name), "description": .string(description),
                "inputSchema": [:]
            ]
            fields["readOnlyHint"] = read.map(JSONValue.bool)
            fields["destructiveHint"] = destructive.map(JSONValue.bool)
            return try JSONDecoder().decode(ExternalMCPTool.self, from: JSONValue.object(fields).canonicalData())
        }

        let required = ExternalMCPServerStatus.needsAuthorization("fixture")
        let label = ExternalMCPStatusLabel(status: required).presentation
        precondition(label.title == L10n.text("需授权") && label.tone == .warning)
        let authorizingLabel = ExternalMCPStatusLabel(status: required, authorizing: true).presentation
        precondition(authorizingLabel.title == L10n.text("授权中") && authorizingLabel.tone == .warning)
        precondition(mcpServerSummary(enabled: true, status: required, authorizing: false) == L10n.text("需授权"))
        precondition(mcpServerSummary(enabled: true, status: required, authorizing: true) == L10n.text("授权中"))
        precondition(mcpServerSummary(enabled: true, status: .failed("err"), authorizing: false) == L10n.text("连接失败"))
        precondition(mcpServerSummary(enabled: true, status: .connecting, authorizing: false) == L10n.text("连接中"))
        precondition(mcpServerSummary(enabled: true, status: .connected(tools: [], connectedAt: Date()), authorizing: false) == nil)
        precondition(mcpServerSummary(enabled: false, status: required, authorizing: false) == nil)
        var server = ExternalMCPServerConfig(name: "Remote", kind: .remote)
        func state(_ status: ExternalMCPServerStatus, challenged: Bool = false, credential: Bool = false,
                   authorizing: Bool = false) -> MCPServerState {
            MCPServerState(server: server, status: status, challenged: challenged,
                           hasCredential: credential, authorizing: authorizing)
        }
        let connected = ExternalMCPServerStatus.connected(tools: [], connectedAt: Date())
        precondition(!state(connected).supportsOAuth && state(connected).showsTools)
        precondition(!state(.failed("err")).supportsOAuth)
        precondition(state(required).supportsOAuth && !state(required).showsTools)
        precondition(state(required, credential: true).authorizationSummary == L10n.text("需授权"))
        precondition(state(.disconnected, challenged: true).supportsOAuth)
        precondition(state(connected, credential: true).authorizationSummary == L10n.text("已授权"))
        precondition(state(connected, authorizing: true).showsTools)
        precondition(state(required, authorizing: true).authorizationSummary == L10n.text("授权中"))
        server.oauth = .init(clientID: "test")
        precondition(state(.disabled).supportsOAuth)
        server.headerKeys = ["aUtHoRiZaTiOn"]
        precondition(!state(required, challenged: true).supportsOAuth)
        server = .init(name: "Local", kind: .local)
        precondition(!state(.disconnected).supportsOAuth && state(.disconnected).showsTools)
        precondition(required.authorizationDetail == "fixture")
        precondition(ExternalMCPServerStatus.disconnected.authorizationDetail == nil)
        let json = #"{"name":"mock","url":"https://example.com/mcp","oauth":{"clientId":"client","scopes":["read","write"],"clientSecret":"private-value"}}"#
        let entry = try ExternalMCPConfigJSON.parse(json)[0]
        var draft = MCPDraft(entry)
        let serialized = try ExternalMCPConfigJSON.serialize([draft.server()])
        let restored = try ExternalMCPConfigJSON.parse(serialized)[0]
        precondition(restored.config.oauth == entry.config.oauth && !serialized.contains("private-value"))
        draft.clientID = ""
        draft.scopes = ""
        let reset = try draft.server()
        precondition(reset.config.oauth == .init())
        draft.kind = .local
        let local = try draft.server()
        precondition(local.config.oauth == nil)

        let hints: [Bool?] = [nil, false, true]
        for readHint in hints {
            for destructive in hints {
                let sample = try tool("sample", read: readHint, destructive: destructive)
                let expected: MCPToolPermission = destructive == true ? .destructive : (readHint == true ? .readOnly : .write)
                precondition(sample.permission == expected)
            }
        }

        let prompt = String(repeating: "Read the design document.\n", count: 70)
        let many = try (0..<500).map { try tool("tool_\($0)", read: $0.isMultiple(of: 2), description: prompt) }

        func headerSize(_ count: Int) -> CGSize {
            let state = MCPServerState(status: .connected(tools: Array(many.prefix(count)), connectedAt: Date()))
            let header = ExternalMCPToolsHeader(app: model, state: state, id: "fixture")
            return NSHostingView(rootView: header.fixedSize()).fittingSize
        }
        precondition(headerSize(1) == headerSize(500), "The tools header must stay the same for long lists")

        func listHeight(_ count: Int) -> CGFloat {
            let list = MCPToolList(tools: Array(many.prefix(count)), disabled: []) { _, _ in }
            let host = NSHostingView(rootView: list.frame(width: 480))
            return host.fittingSize.height
        }
        let eight = listHeight(8), nine = listHeight(9), ten = listHeight(10)
        precondition(abs((nine - eight) - (ten - nine)) <= 1,
                     "Each additional tool must add exactly one row to the card")
        precondition(listHeight(20) - ten >= 10 * SettingsMetrics.rowMinHeight,
                     "Additional tools must extend the settings page without a separate scrolling area")
    }

    private static func assertSettingsZoom(_ window: NSWindow) {
        let available = NSRect(x: 0, y: 109, width: 1470, height: 814)
        let initialFrame = NSRect(x: 335, y: 169, width: 800, height: 720)
        let expanded = NSRect(x: 335, y: 109, width: 800, height: 814)
        precondition(initialFrame.maxY == 889 && expanded.maxY == 923)

        // Always run the laptop geometry. On a matching screen also exercise the actual green button.
        let original = window.frame
        let useWindow = window.screen?.visibleFrame == available
        defer { if useWindow { window.setFrame(original, display: false) } }
        var zoom = SettingsWindow.ZoomState()
        func click(from frame: NSRect, expecting expected: NSRect) {
            let result = zoom.toggle(frame: frame, in: available, standardHeight: 720)
            precondition(result == expected, "Zoom \(frame) -> \(result), expected \(expected)")
            if useWindow {
                if window.frame != frame { window.setFrame(frame, display: false) }
                precondition(window.frame == frame)
                window.standardWindowButton(.zoomButton)?.performClick(nil)
                precondition(window.frame == expected && !window.isVisible && !window.isKeyWindow)
            }
            print("ZOOM native=\(useWindow) height=\(result.height) top=\(result.maxY) delta=\(result.maxY - expected.maxY)")
        }
        for _ in 0..<3 {
            click(from: initialFrame, expecting: expanded)
            click(from: expanded, expecting: initialFrame)
        }
        let moved = initialFrame.offsetBy(dx: 0, dy: -39)
        precondition(moved.maxY == 850)
        click(from: moved, expecting: expanded)
        click(from: expanded, expecting: moved)
        let resized = NSRect(x: 335, y: 190, width: 800, height: 640)
        click(from: resized, expecting: expanded)
        click(from: expanded.offsetBy(dx: 80, dy: 0), expecting: resized.offsetBy(dx: 80, dy: 0))
        click(from: initialFrame.offsetBy(dx: -400, dy: -80), expecting: expanded.offsetBy(dx: -335, dy: 0))
        click(from: expanded.offsetBy(dx: -335, dy: 0), expecting: NSRect(x: 0, y: 109, width: 800, height: 720))
    }

    private static func assertSettingsArchitecture(_ model: AppModel) async throws {
        assertMCPServiceIcons()
        try assertExternalMCPTools(model)
        // 1. Sidebar ownership and declarative extension registry parity
        let allGroupedTabs = SettingsSidebarGroup.allCases.flatMap(\.tabs)
        precondition(allGroupedTabs.count == 33 && !allGroupedTabs.contains(.commands))
        precondition(allGroupedTabs.count == Set(allGroupedTabs).count,
                     "Each page must have exactly one sidebar entry")
        precondition(Set(allGroupedTabs) == Set(SettingsTab.allCases),
                     "Every SettingsTab must appear in a sidebar group")
        precondition(Set(allGroupedTabs.map(\.moduleDescription)).count == allGroupedTabs.count,
                     "Each settings module needs its own description")
        for tab in allGroupedTabs {
            precondition(!tab.moduleDescription.isEmpty && tab.moduleDescription != tab.title)
            assertModuleHeader(tab)
        }
        let launcher = LauncherModel(app: model, searchProviders: [])
        let pages = SettingsPagesLauncherDomain()
        let generic = pages.rootSearchResults(for: "settings", pinyinQuery: nil, in: launcher)
        precondition(!generic.contains { $0.target.identifier == SettingsTab.settingsPages.rawValue })
        for query in [SettingsPageCommands.groupTitle, "Asky Settings", "Asky 设置"] {
            let results = pages.rootSearchResults(for: query, pinyinQuery: nil, in: launcher)
            precondition(results.first?.target.identifier == SettingsTab.settingsPages.rawValue)
            precondition(results.dropFirst().map(\.target) == generic.map(\.target))
        }
        do {
            let saved = model.preferences
            defer { model.preferences = saved }
            model.preferences.settingsPageAliases["settingsPages"] = "mysettings"
            model.preferences.settingsPageAliases["commands"] = "oldcmd"
            func hits(_ query: String) -> [String] {
                pages.rootSearchResults(for: query, pinyinQuery: nil, in: launcher).map { $0.target.identifier }
            }
            precondition(hits("MySettings") == ["settingsPages"] && hits("mysett").isEmpty)
            precondition(hits("OLDCMD") == ["commands"] && hits("oldcm").isEmpty)
            precondition(hits("settings").count == 32 && !hits("settings").contains("commands"))
            model.preferences.disabledSettingsPageCommands.insert("commands")
            precondition(hits("oldcmd").isEmpty)
            model.settingsRouter.navigate(legacyTabID: SettingsPage.keywords.rawValue)
            precondition(model.settingsRouter.selectedTab == .shortcuts)
        }
        let registeredExtensionIDs = SettingsExtensionRegistry.all.map(\.id)
        precondition(registeredExtensionIDs.count == SettingsExtensionID.allCases.count
                     && Set(registeredExtensionIDs) == Set(SettingsExtensionID.allCases),
                     "SettingsExtensionRegistry must register every SettingsExtensionID exactly once")
        precondition(SettingsExtensionRegistry.routeTitle(for: .windowTilingCommands) == L10n.text("分屏指令与快捷键", table: .windowManagement),
                     "Registry must resolve subpage route titles from domain descriptors")
        precondition(L10n.text("深色模式", table: .systemActions) == "深色模式" || !L10n.text("深色模式", table: .systemActions).isEmpty,
                     "SystemActions.strings table must resolve")
        // System Actions menu bar icon, defaults, customization draft, popover geometry, and search index.
        do {
            let savedEnabled = model.preferences.systemActionsEnabled
            let savedShowIcon = model.preferences.showSystemActionsMenuBarIcon
            let savedItems = model.preferences.systemActionsMenuBarItems
            defer {
                model.preferences.systemActionsEnabled = savedEnabled
                model.preferences.showSystemActionsMenuBarIcon = savedShowIcon
                model.preferences.systemActionsMenuBarItems = savedItems
                model.onSystemActionsMenuBarIconVisibilityChange = nil
            }
            var visibilityEvents: [Bool] = []
            model.onSystemActionsMenuBarIconVisibilityChange = { visibilityEvents.append($0) }
            model.preferences.systemActionsEnabled = true
            model.preferences.showSystemActionsMenuBarIcon = false
            visibilityEvents.removeAll()

            precondition(!model.isSystemActionsMenuBarIconVisible,
                         "System Actions menu bar icon must default to hidden")
            model.preferences.showSystemActionsMenuBarIcon = true
            precondition(model.isSystemActionsMenuBarIconVisible && visibilityEvents == [true],
                         "Enabling showSystemActionsMenuBarIcon must emit visibility=true")
            model.preferences.systemActionsEnabled = false
            precondition(!model.isSystemActionsMenuBarIconVisible && visibilityEvents == [true, false],
                         "Disabling systemActionsEnabled must hide the menu bar icon")
            model.preferences.systemActionsEnabled = true
            precondition(model.isSystemActionsMenuBarIconVisible && visibilityEvents == [true, false, true],
                         "Re-enabling systemActionsEnabled must restore the menu bar icon")

            model.preferences.systemActionsMenuBarItems = nil
            precondition(model.preferences.resolvedSystemActionsMenuBarIDs == SettingsPreferences.defaultSystemActionsMenuBarIDs,
                         "Unset systemActionsMenuBarItems must resolve to default 8 controls")
            model.preferences.systemActionsMenuBarItems = [
                SystemActionID.darkMode.rawValue,
                SystemActionID.darkMode.rawValue,
                SystemActionID.setVolume.rawValue,
                "invalid-id",
                SystemActionID.keepAwake.rawValue
            ]
            precondition(model.preferences.resolvedSystemActionsMenuBarIDs == [.darkMode, .keepAwake],
                         "resolvedSystemActionsMenuBarIDs must deduplicate and filter invalid/inline-arg actions")
            model.preferences.systemActionsMenuBarItems = []
            precondition(model.preferences.resolvedSystemActionsMenuBarIDs.isEmpty,
                         "Explicit empty systemActionsMenuBarItems must stay empty")

            var draft = SystemActionsMenuBarDraft(preferences: model.preferences)
            draft.resetToDefault()
            precondition(draft.isDefault && draft.selectedIDs == SettingsPreferences.defaultSystemActionsMenuBarIDs)
            draft.move(.hideDesktopIcons, to: .keepAwake)
            precondition(draft.selectedIDs.prefix(3) == [.darkMode, .keepAwake, .hideDesktopIcons],
                         "drag move forward must place dragged item at destination index")
            draft.move(.hideDesktopIcons, to: .darkMode)
            precondition(draft.selectedIDs.prefix(3) == [.hideDesktopIcons, .darkMode, .keepAwake],
                         "drag move backward must place dragged item at destination index")
            draft.setSelected(.lockScreen, true)
            precondition(draft.contains(.lockScreen) && !draft.isDefault)
            draft.apply(to: &model.preferences)
            precondition(model.preferences.resolvedSystemActionsMenuBarIDs.contains(.lockScreen))
            draft.resetToDefault()
            draft.apply(to: &model.preferences)
            precondition(model.preferences.systemActionsMenuBarItems == nil,
                         "Applying default selection must store nil")

            let encodedSA = try JSONEncoder().encode(model.preferences)
            let decodedSA = try JSONDecoder().decode(SettingsPreferences.self, from: encodedSA)
            precondition(decodedSA.showSystemActionsMenuBarIcon == model.preferences.showSystemActionsMenuBarIcon
                         && decodedSA.systemActionsMenuBarItems == model.preferences.systemActionsMenuBarItems,
                         "System Actions menu bar preferences must survive Codable round-trip")

            precondition(SystemActionsMenuBarController.desiredHeight(forItemCount: 0)
                         == SystemActionsMenuBarController.emptyStateHeight + SystemActionsMenuBarController.dividerHeight + SystemActionsMenuBarController.footerHeight)
            precondition(SystemActionsMenuBarController.desiredHeight(forItemCount: 12)
                         == SystemActionsMenuBarController.desiredHeight(forItemCount: SystemActionsMenuBarController.maxVisibleRows),
                         "Popover height must cap at maxVisibleRows and scroll for larger lists")
            let clamped = SystemActionsMenuBarController.panelFrame(
                forAnchor: NSRect(x: 1420, y: 876, width: 24, height: 24),
                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 876),
                desiredHeight: 400
            )
            precondition(clamped.maxX <= 1440 - SystemActionsMenuBarController.screenMargin + 0.5
                         && clamped.minX >= SystemActionsMenuBarController.screenMargin - 0.5
                         && clamped.width == SystemActionsMenuBarController.panelWidth,
                         "Popover panelFrame must stay inside visible screen bounds")

            precondition(SettingsSearchIndex.search("菜单栏", app: model).contains {
                if case .extensionModule(.systemActions, let highlightID) = $0.destination {
                    return highlightID == "system-actions-menubar-icon"
                }
                return false
            }, "SettingsSearchIndex must find System Actions menu bar icon toggle")
            precondition(SettingsSearchIndex.search("开关项", app: model).contains {
                if case .extensionModule(.systemActions, let highlightID) = $0.destination {
                    return highlightID == "system-actions-menubar-items"
                }
                return false
            }, "SettingsSearchIndex must find System Actions menu bar customization row")

            precondition(NSImage(named: "SystemActionsStatusIcon") != nil,
                         "SystemActionsStatusIcon asset must load from Asset Catalog")

            try await assertMenuBarPopover(model)
        }
        precondition(L10n.text("新建片段", table: .snippets) == "新建片段" || !L10n.text("新建片段", table: .snippets).isEmpty,
                     "Snippets.strings table must resolve")
        precondition(L10n.text("添加快速链接", table: .commands) == "添加快速链接" || !L10n.text("添加快速链接", table: .commands).isEmpty,
                     "Commands.strings table must resolve")

        // 2. Router deep links & legacy compatibility
        let router = model.settingsRouter
        precondition(SettingsSidebarGroup.features.tabs.contains(.contacts))
        precondition(AskyURLSettingsTab(urlSegment: "contacts") == .contacts)
        precondition(SettingsPageCommands.allTabs.contains(.contacts))
        model.settingsTab = "contacts"
        precondition(router.selectedTab == .contacts && router.activeLegacyTabID == "contacts")
        precondition(SettingsSearchIndex.search("contacts", app: model).contains { $0.destination == .tab(.contacts) })
        let contactPanels = PanelCommand.contactsCommands
        precondition(contactPanels.map(\.id) == ContactsCommand.allCases.map(\.rawValue))
        precondition(model.preferences.contactsEnabled)
        let shortcut = LauncherActionShortcut(code: 8, modifiers: 256, label: "⌘ C")
        let originalKeys = model.preferences.searchCommandHotKeys
        for panel in contactPanels {
            precondition(PanelCommand.launcherCommands.filter { $0.id == panel.id } == [panel])
            precondition(panel.isAvailable(in: model) && !model.isStandaloneSearchCommand(panel.id))
            precondition(SettingsSearchIndex.search(panel.id, app: model).contains {
                $0.destination == .tab(.contacts, highlightID: "command-" + panel.id)
            })
            panel.writeHotKey(shortcut, into: &model.preferences)
        }
        model.preferences.contactsEnabled = false
        let savedPreferences = try JSONEncoder().encode(model.preferences)
        let restoredPreferences = try JSONDecoder().decode(SettingsPreferences.self, from: savedPreferences)
        precondition(!restoredPreferences.contactsEnabled)
        for panel in contactPanels {
            precondition(!panel.isAvailable(in: model))
            precondition(panel.hotKey(in: model.shortcutCoordinator.activePreferences) == nil)
            precondition(panel.hotKey(in: model.preferences) == shortcut)
        }
        model.preferences.searchCommandHotKeys = originalKeys
        model.preferences.contactsEnabled = true
        model.settingsTab = "windows"
        precondition(router.selectedTab == .windows && router.extensionPath.isEmpty)
        model.settingsTab = "mcp"
        precondition(router.selectedTab == .mcp && router.dataAndMCPSection == .mcp,
                     "Legacy 'mcp' links must open the MCP page")
        model.settingsTab = "aliases"
        precondition(router.selectedTab == .apps && router.extensionPath.isEmpty && router.commandsTab == .app,
                     "Legacy 'aliases' links must open Apps")
        model.editCommand("go")
        precondition(router.selectedTab == .chrome && router.extensionPath == [.builtInWebSearch] && router.highlightTargetID == "command-go",
                     "editCommand('go') must reveal Google in Browser Search")
        model.openSettings(.data, agentRoute: .soul)
        precondition(router.selectedTab == .agent && router.pendingAgentRoute == .soul,
                     "openSettings(.data, agentRoute: .soul) must route to Agent + Soul")
        router.selectTab(.extensions)
        precondition(router.selectedTab == .extensions && router.extensionPath.isEmpty,
                     "Selecting Extensions must show the plugin catalog")

        precondition(SettingsSidebarGroup.allCases.count == 5)
        let navigation = SettingsRouter()
        for feature in BuiltInSearchFeature.allCases {
            navigation.navigate(to: .extensionModule(feature.module))
            precondition(navigation.selectedTab == feature.module.sidebarTab && navigation.extensionPath.isEmpty)
        }
        assertInlineWindowRoomRoutes(model)
        navigation.navigate(to: .extensionPath([.module(.windows), .windowTilingCommands]))
        precondition(navigation.selectedTab == .windows && navigation.extensionPath == [.windowTilingCommands])
        navigation.selectTab(.backup)
        precondition(navigation.selectedTab == .backup && navigation.extensionPath.isEmpty)
        navigation.selectTab(.windows)
        precondition(navigation.selectedTab == .windows && navigation.extensionPath.isEmpty)
        navigation.navigate(to: .extensionPath([.module(.windows), .windowTilingCommands]))
        precondition(navigation.selectedTab == .windows && navigation.extensionPath == [.windowTilingCommands])
        precondition(SettingsSearchIndex.search("backup", app: model).contains {
            $0.destination == .tab(.backup, highlightID: "general-backup")
        })

        // 3. Global Settings Search (Chinese, English, Pinyin)
        let windowResults = SettingsSearchIndex.search("分屏", app: model)
        precondition(windowResults.contains(where: { $0.id == "ext-windows" }) && windowResults.contains(where: { $0.id == "windows-commands" }),
                     "Built-in window management must expose its commands")
        precondition(SettingsSearchIndex.search("默认目标货币", app: model).contains {
            $0.destination == .tab(.calculator, highlightID: "search-currency")
        } || SettingsSearchIndex.search("currency", app: model).contains {
            $0.destination == .tab(.calculator, highlightID: "search-currency")
        })
        let pinyinResults = SettingsSearchIndex.search("chuangkou", app: model)
        precondition(pinyinResults.contains(where: { $0.id == "ext-windows" || $0.id == "windows-options" }),
                     "Pinyin search 'chuangkou' must match Window Management")
        let englishResults = SettingsSearchIndex.search("mcp", app: model)
        precondition(englishResults.contains(where: { $0.id == "mcp-instances" }),
                     "English search 'mcp' must surface External MCP")
        precondition(englishResults.contains { $0.destination == .dataAndMCP(.mcp, route: .askyMCP) })
        router.navigate(to: .dataAndMCP(.mcp, route: .addExternalMCP))
        precondition(router.activePageTitle == L10n.text("添加 MCP 服务"))
        router.navigate(to: .dataAndMCP(.mcp, route: .editExternalMCP(id: "fixture")))
        precondition(router.activePageTitle == L10n.text("编辑 MCP 服务"))
        router.navigate(to: .dataAndMCP(.mcp))
        precondition(router.dataAndMCPPath.isEmpty)
        let authorResults = SettingsSearchIndex.search("Niall", app: model)
        precondition(authorResults.contains(where: { $0.id == "about-author" }),
                     "Search 'Niall' must find merged About Author section")

        // 4. Unified ShortcutCoordinator conflict checks (including window vs local bug fix)
        model.preferences = SettingsPreferences()
        model.preferences.windowManagementEnabled = true
        let localCopy = model.preferences.shortcut(.copyFile)
        let windowVsLocal = ShortcutCoordinator.conflictingTitle(
            in: model.preferences,
            for: .windowCommand(.leftHalf),
            code: localCopy.code,
            modifiers: localCopy.modifiers
        )
        precondition(windowVsLocal == NSLocalizedString(LocalShortcutAction.copyFile.title, comment: ""),
                     "Window command shortcut must detect conflict with local shortcuts (got \(String(describing: windowVsLocal)))")
        let globalVsLauncher = ShortcutCoordinator.conflictingTitle(
            in: model.preferences,
            for: .global(.agent),
            code: model.preferences.hotKeyCode,
            modifiers: model.preferences.hotKeyModifiers
        )
        precondition(globalVsLauncher == GlobalHotKeySlot.launcher.localizedTitle,
                     "Global shortcut must detect conflict with launcher shortcut")

        // 5. Unified CommandCoordinator validation
        let cmdCoord = model.commandCoordinator
        precondition(cmdCoord.launcherKeywordProblem("", excludingCommandID: "ai") != nil)
        precondition(cmdCoord.launcherKeywordProblem("a b", excludingCommandID: "ai") != nil)
        precondition(cmdCoord.launcherKeywordProblem(model.settings.terminalCommandKeyword, excludingCommandID: "ai") == nil)

        try await assertBindingAvailability(model)
        assertKeywordOwners(model)
        try assertSharedKeywords(model)

        // Exercise the restore chooser offscreen, including its empty-selection state.
        let preview = try ConfigurationBackupService.previewImport(
            from: ConfigurationBackupService.exportData(from: model),
            sourceFileName: "Asky-Settings-2026-12-12.json", currentApp: model
        )
        for selection in [BackupSection.all, Set<BackupSection>()] {
            let chooser = NSHostingView(rootView: ConfigurationImportConfirmDialog(
                preview: preview, mode: .constant(.replace), selection: .constant(selection),
                onConfirm: {}, close: {}
            ))
            let host = NSWindow(contentRect: NSRect(origin: .zero, size: chooser.fittingSize),
                                styleMask: .borderless, backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            defer { host.close() }
            host.contentView = chooser
            host.setContentSize(chooser.fittingSize)
            chooser.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            chooser.layoutSubtreeIfNeeded()
            precondition(!host.isVisible && !host.isKeyWindow)
            precondition(chooser.frame.height <= SettingsWindow.minimumSize.height,
                         "Restore confirmation exceeds the smallest settings window")
            if CommandLine.arguments.contains("--snapshots"), !selection.isEmpty {
                let bitmap = chooser.bitmapImageRepForCachingDisplay(in: chooser.bounds)!
                chooser.cacheDisplay(in: chooser.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/settings-restore.png"))
            }
        }

        // 6. Exercise the fixed-width native window at its default and minimum heights.
        precondition(SettingsPageLayout.headerHeight == 56 && SettingsMetrics.headerEdgeInset == 18)
        var searchButton: (id: String, frame: CGRect, expand: () -> Void)?
        var searchFrame: CGRect?
        SettingsPageSearch.onSearchButton = { searchButton = ($0, $1, $2) }
        SettingsPageSearch.onSearchFrame = { _, frame in searchFrame = frame }
        defer {
            SettingsPageSearch.onSearchButton = nil
            SettingsPageSearch.onSearchFrame = nil
        }
        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !window.isKeyWindow)
        defer { window.close() }
        let content = window.contentView!
        let standardSize = content.bounds.size
        precondition(standardSize.width == 800 && standardSize.height <= 720 && standardSize.height >= 580)
        precondition(window.styleMask.contains(.resizable) && window.contentMinSize == NSSize(width: 800, height: 580))
        precondition(window.contentMaxSize.width == 800 && window.contentMaxSize.height >= standardSize.height)
        assertSettingsZoom(window)
        guard let split = window.contentViewController?.children.first as? NSSplitViewController else {
            preconditionFailure("Missing Settings split view")
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let searches: [SettingsTab: (String, String)] = [
            .shortcuts: ("shortcut-search", L10n.text("搜索指令或名称")),
            .apps: ("command-search", L10n.text("搜索指令或名称")),
            .quicklinks: ("command-search", L10n.text("搜索指令或名称")),
            .shortcutAliases: ("command-search", L10n.text("搜索指令或名称")),
            .settingsPages: ("settings-page-search", L10n.text("搜索设置页面或别名")),
            .extensions: ("plugin-search", L10n.text("搜索插件或命令")),
            .snippets: ("snippets-search", L10n.text("搜索片段名称、别名或内容", table: .snippets)),
            .systemSettings: ("system-setting-search", L10n.text("搜索系统设置项或别名", table: .systemSettings)),
            .systemActions: ("system-action-search", L10n.text("搜索系统动作或别名", table: .systemActions))
        ]
        // The field is mounted before the glass finishes moving. Check the
        // actual layout rather than relying on a fixed animation duration.
        func waitForSearch(_ description: String, until ready: () -> Bool) async throws {
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(40))
                content.layoutSubtreeIfNeeded()
                if ready() { return }
            }
            preconditionFailure("Timed out waiting for \(description)")
        }
        func field(_ text: String) -> NSTextField? {
            descendants(content).compactMap { $0 as? NSTextField }.first {
                ($0.placeholderString ?? $0.placeholderAttributedString?.string) == text
            }
        }
        func checkSearch(_ id: String, prompt: String) async throws {
            // Shortcuts ends in its filter. All other searchable pages end in documentation.
            let trailingAction = SettingsMetrics.controlHeight + DSSpacing.sm
            let right = content.bounds.width - SettingsMetrics.headerEdgeInset - trailingAction
            try await waitForSearch("search button \(id)") {
                guard let button = searchButton, button.id == id else { return false }
                return abs(right - button.frame.maxX) <= 1 && field(prompt) == nil
            }
            guard let button = searchButton, button.id == id else { preconditionFailure("Missing search button \(id)") }
            precondition(button.frame.size == NSSize(width: 32, height: 32)
                         && abs(button.frame.midY - SettingsPageLayout.headerHeight / 2) <= 1,
                         "Unexpected search frame \(button.frame)")
            func openSearch() async throws {
                button.expand()
                try await waitForSearch("expanded search \(id)") {
                    guard let local = field(prompt), local.currentEditor() != nil else { return false }
                    return local.convert(local.bounds, to: content).maxX <= right
                }
            }
            func waitForCollapse() async throws {
                // The field can disappear before the button finishes moving. Wait for its
                // final frame so a late geometry update cannot be attributed to the next tab.
                try await waitForSearch("collapsed search \(id)") {
                    guard let trigger = searchButton, trigger.id == id else { return false }
                    return field(prompt) == nil && abs(right - trigger.frame.maxX) < 0.01
                }
            }
            try await openSearch()
            if id == "shortcut-search" || id == "command-search" {
                let collapsed = CGRect(x: right - 32, y: 12, width: 32, height: 32)
                let expanded = CGRect(x: right - SettingsMetrics.searchFieldWidth, y: 12,
                                      width: SettingsMetrics.searchFieldWidth, height: 32)
                precondition(button.frame == collapsed, "Unexpected \(id) trigger \(button.frame)")
                try await waitForSearch("exact \(id) frame \(expanded)") { searchFrame == expanded }
                print("SEARCH \(id) button=\(button.frame) field=\(expanded)")
            }
            guard let local = field(prompt), let sidebar = field(L10n.text("搜索设置…")) else {
                preconditionFailure("Missing page or global search for \(id)")
            }
            let rect = local.convert(local.bounds, to: content)
            let width = (prompt as NSString).size(withAttributes: [.font: local.font ?? NSFont.systemFont(ofSize: 14)]).width
            let sidebarRect = sidebar.convert(sidebar.bounds, to: content)
            let sidebarY = content.isFlipped ? sidebarRect.midY : content.bounds.height - sidebarRect.midY
            let localY = content.isFlipped ? rect.midY : content.bounds.height - rect.midY
            precondition(rect.width >= width && rect.minX > SettingsMetrics.sidebarWidth && rect.maxX <= right,
                         "Clipped search prompt \(prompt) at \(rect), required \(width)")
            let sidebarCenter = SettingsMetrics.headerHeight + SettingsMetrics.controlHeight / 2
            precondition(abs(sidebarY - sidebarCenter) <= 1 && abs(localY - SettingsPageLayout.headerHeight / 2) <= 1,
                         "Search moved out of its header")
            if id == "settings-page-search" || id == "shortcut-search" {
                guard let editor = local.currentEditor() else { preconditionFailure("Search did not gain focus") }
                editor.insertText("no-page-matches-84729")
                try await Task.sleep(for: .milliseconds(100))
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
                precondition(window.makeFirstResponder(sidebar))
                try await Task.sleep(for: .milliseconds(200))
                precondition(field(prompt) === local && !local.stringValue.isEmpty && router.searchQuery.isEmpty)
                precondition(window.makeFirstResponder(local))
                guard let input = local.currentEditor() as? NSTextView else { preconditionFailure("Missing search editor") }
                input.selectAll(nil)
                input.deleteBackward(nil)
                try await Task.sleep(for: .milliseconds(100))
                precondition(field(prompt) === local && local.stringValue.isEmpty)
                let outside = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 300, y: 300),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                window.endEditingIfOutsideClick(outside)
                try await waitForCollapse()
                try await openSearch()
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
                try await waitForCollapse()
                try await openSearch()
                guard let reopened = field(prompt)?.currentEditor() else { preconditionFailure("Search did not reopen") }
                reopened.insertText("askg")
                try await Task.sleep(for: .milliseconds(80))
                let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53)!
                window.sendEvent(escape)
            } else {
                precondition(window.makeFirstResponder(nil))
            }
            try await waitForCollapse()
            precondition(!window.isVisible && !window.isKeyWindow)
        }
        let snapshots = CommandLine.arguments.contains("--snapshots")
        for appearance in ["light", "dark"] {
            // Unmount the previous extension before a theme change can report its search geometry again.
            router.selectTab(.general)
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            model.preferences.appearance = appearance
            for size in [standardSize, SettingsWindow.minimumSize] {
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                precondition(content.bounds.size == size)
                assertDetailFillsPane(split, window: window)
                for tab in SettingsTab.allCases {
                    searchButton = nil
                    searchFrame = nil
                    router.selectTab(tab)
                    try await Task.sleep(for: .milliseconds(snapshots ? 320 : 100))
                    content.layoutSubtreeIfNeeded()
                    precondition(!window.isVisible && !window.isKeyWindow)
                    precondition(window.title.hasPrefix(tab.title),
                                 "Window title '\(window.title)' must match active tab '\(tab.title)'")
                    if tab == .general {
                        guard let close = window.standardWindowButton(.closeButton) else {
                            preconditionFailure("Missing Settings close button")
                        }
                        let red = close.convert(close.bounds, to: nil)
                        precondition(abs(red.minX - 20) <= 0.5 && abs(size.height - red.midY - 28) <= 0.5,
                                     "Unexpected close button frame \(red) in \(size)")
                        assertSettingsSurfaces(window)
                    }
                    if let (id, prompt) = searches[tab] {
                        try await checkSearch(id, prompt: prompt)
                    } else {
                        precondition(searchButton == nil, "Unexpected page search \(searchButton?.id ?? "") on \(tab)")
                    }
                    if snapshots {
                        let name = "build/settings-layout-\(appearance)-\(Int(size.width))x\(Int(size.height))-\(tab.rawValue).png"
                        let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                        content.cacheDisplay(in: content.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: name))
                    }
                }
            }
            router.navigate(to: .extensionPath([.module(.windows), .windowTilingCommands]))
            try await Task.sleep(for: .milliseconds(300))
            let commandPrompt = L10n.text("搜索分屏指令或名称", table: .windowManagement)
            try await checkSearch("window-command-search", prompt: commandPrompt)
            router.selectTab(.windows)
            try await waitForSearch("leaving window commands") { field(commandPrompt) == nil }
            for ext in SettingsExtensionID.allCases {
                router.navigate(to: .extensionModule(ext))
                try await Task.sleep(for: .milliseconds(100))
                content.layoutSubtreeIfNeeded()
                let tab: SettingsTab = ext.sidebarTab
                precondition(router.selectedTab == tab && router.extensionPath.isEmpty)
                precondition(window.title.hasPrefix(tab.title), "Incorrect module title: \(window.title)")
            }
            router.navigate(to: .extensionPath([.module(.search), .searchIncludedFolders]))
            try await Task.sleep(for: .milliseconds(300))
            precondition(router.selectedTab == .search && router.extensionPath == [.searchIncludedFolders])
            precondition(window.title.hasPrefix(L10n.text("包含的文件夹")))
            router.selectTab(.search)
            precondition(router.extensionPath.isEmpty)
            router.navigate(to: .tab(.shortcuts, highlightID: "hotkey-local-copyFile"))
            precondition(router.highlightTargetID == "hotkey-local-copyFile")
            router.navigate(to: .tab(.shortcuts, highlightID: "hotkey-global-launcher"))
            precondition(router.highlightTargetID == "hotkey-global-launcher")
        }
        print("Settings architecture, direct links, search, shortcuts and native window layouts passed")

    }

    private static func assertSettingsSurfaces(_ window: NSWindow) {
        guard let root = window.contentView,
              let split = window.contentViewController?.children.first as? NSSplitViewController,
              let detail = split.splitViewItems.last?.viewController.view else {
            preconditionFailure("Missing Settings panes")
        }
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        precondition(!window.isOpaque && window.backgroundColor.alphaComponent == 0)
        precondition(!root.isOpaque && (root.layer?.backgroundColor?.alpha ?? 0) == 0)
        precondition(root.layer?.cornerRadius == 0, "A second content clip would double the antialiased edge")
        guard let frameLayer = root.superview?.layer else { preconditionFailure("Missing Settings window frame") }
        precondition(frameLayer.masksToBounds && frameLayer.cornerRadius == LauncherLayout.shellCornerRadius
                     && frameLayer.cornerCurve == .circular && window.hasShadow)
        precondition(detail.isOpaque && detail.layer?.isOpaque == true && detail.layer?.backgroundColor?.alpha == 1,
                     "Animating Settings controls need an opaque detail backing")
        precondition(split.splitView.dividerColor.alphaComponent == 1,
                     "Settings split divider must be opaque so the clear window never leaks desktop pixels or shadow")
        if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let scale = max(1, bitmap.pixelsWide / max(1, Int(root.bounds.width)))
            let dividerX = Int(SettingsMetrics.sidebarWidth) * scale
            let midY = bitmap.pixelsHigh / 2
            let dividerPixel = bitmap.colorAt(x: dividerX, y: midY)
            precondition(dividerPixel?.alphaComponent == 1,
                         "Rendered Settings divider pixel must stay opaque (got \(String(describing: dividerPixel)))")
        }
        let workspace = NSWorkspace.shared
        guard !workspace.accessibilityDisplayShouldReduceTransparency,
              !workspace.accessibilityDisplayShouldIncreaseContrast else { return }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let effects = descendants(root).compactMap { $0 as? NSVisualEffectView }
        guard let sidebar = effects.first(where: { $0.material == SolidWindowPalette.frostedBackdropMaterial && $0.blendingMode == .behindWindow }) else {
            preconditionFailure("Missing Settings sidebar backdrop")
        }
        let frame = sidebar.convert(sidebar.bounds, to: root)
        precondition(frame == NSRect(x: 0, y: 0, width: SettingsMetrics.sidebarWidth, height: root.bounds.height))
        precondition(!frame.intersects(detail.convert(detail.bounds, to: root)))
    }

    private static func assertDesktopToastAction() async throws {
        let hud = WindowRoomHUD.shared
        let panel = hud.toastWindow
        let original = SurfaceCompatibility.state.liquidGlassEnabled
        let appearance = panel.appearance
        defer {
            panel.appearance = appearance
            hud.dismiss()
            SurfaceCompatibility.state.liquidGlassEnabled = original
        }
        let title = L10n.text("查看详情")
        precondition(title == "查看详情" && TextStyle.resultPrimary.size == 14)
        let message = L10n.format("脚本退出码 %d", 2) + ": 连接超时"
        // A hidden panel skips the display link. Sample the same fitted content at intermediate widths.
        let loading = ClipboardStatusToast(message: L10n.text("安装插件"), kind: .loading, inPanel: true)
        let start = loading.fittedToPanel(maxWidth: 460).1
        for actionTitle in [nil, title] {
            let result = ClipboardStatusToast(message: message, kind: .error, inPanel: true,
                                              actionTitle: actionTitle, action: {})
            let (fitted, target) = result.fittedToPanel(maxWidth: 460)
            precondition(fitted.fittedShape == .compact && start.height == target.height)
            let host = NSHostingController(rootView: fitted)
            for width in stride(from: start.width, through: target.width, by: 1) {
                let size = host.sizeThatFits(in: CGSize(width: width, height: start.height))
                precondition(size.height == start.height && size.height == 40, "HUD reflow at width \(width): \(size)")
            }
            print("HUD width sweep", start, target)
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        for scheme in [ColorScheme.light, .dark] {
            panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            for glass in [false, true] {
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                try await ToastActionRegression.checkFill(scheme)
                let name = "\(scheme)-\(glass ? "glass" : "legacy")"
                ToastActionRegression.checkInWindowFeedback(scheme: scheme, context: name)
                for (kind, text) in [(StatusToastKind.loading, L10n.text("安装插件")),
                                     (.success, L10n.text("插件已安装")), (.error, message),
                                     (.warning, message), (.neutral, message)] {
                    hud.show(text, kind: kind)
                    try await Task.sleep(for: .milliseconds(100))
                    precondition(panel.ignoresMouseEvents && hud.current?.actionTitle == nil)
                    ToastActionRegression.checkSingleLine(panel.contentView!.bounds.size, context: "\(name)-\(kind)")
                    let sample = kind == .error ? "error-no-action" : String(describing: kind)
                    try ToastActionRegression.capture(panel.contentView!, "\(name)-\(sample)")
                    hud.dismiss()
                }
                hud.show(message, kind: .error, actionTitle: title) { preconditionFailure() }
                try await Task.sleep(for: .milliseconds(100))
                let surface = panel.contentView!
                let area = ToastActionRegression.check(surface, title: title, context: name, desktop: true)
                precondition(panel.frame.height == 40 && area.height == 28)
                try ToastActionRegression.capture(surface, "\(name)-error")
                hud.updateActionPointer(at: CGPoint(x: area.midX, y: area.midY))
                try await Task.sleep(for: .milliseconds(200))
                precondition(!panel.ignoresMouseEvents)
                try ToastActionRegression.capture(surface, "\(name)-hover")
                hud.dismiss()
            }
        }
        for glass in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = glass
            var calls = 0
            hud.show(message, kind: .error, actionTitle: title)
            precondition(panel.ignoresMouseEvents && hud.current?.actionTitle == nil)
            hud.show(message, kind: .error) { calls += 1 }
            precondition(panel.ignoresMouseEvents && hud.current?.actionTitle == nil)
            hud.show(message + "\n" + message, kind: .error, actionTitle: title) {
                precondition(hud.current == nil && panel.ignoresMouseEvents)
                calls += 1
            }
            try await Task.sleep(for: .milliseconds(80))
            precondition(!NSApp.isActive && !panel.isVisible && !panel.isKeyWindow && !panel.canBecomeKey)
            precondition(panel.styleMask.contains(.nonactivatingPanel) && panel.ignoresMouseEvents)
            let surface = panel.contentView!
            surface.layoutSubtreeIfNeeded()
            let views = descendants(surface)
            guard let host = views.compactMap({ $0 as? ToastActionHostingView<ClipboardStatusToast> }).first,
                  let action = host.rootView.action else { fatalError("Missing desktop toast host") }
            precondition(host.acceptsFirstMouse(for: nil) && host.rootView.actionTitle == title)
            if !WindowSurface.usesNativeGlass {
                precondition(surface is LegacySurfaceContainerView)
                precondition(views.contains { ($0 as? NSVisualEffectView)?.blendingMode == .behindWindow })
            }
            let area = ToastActionRegression.check(surface, title: title, context: "multiline glass=\(glass)", desktop: true, multiline: true)
            precondition(area.height == 24 && surface.layer?.cornerCurve == .continuous)
            hud.updateActionPointer(at: CGPoint(x: area.midX, y: area.midY))
            if glass {
                action()
                action()
                precondition(calls == 1 && hud.current == nil && panel.contentView == nil)
            } else {
                hud.showLoading(message, token: UUID())
                action()
                precondition(calls == 0 && hud.current?.kind == .loading && panel.ignoresMouseEvents)
            }
            hud.dismiss()
        }
        hud.show(message, kind: .error, actionTitle: title) { preconditionFailure() }
        try await Task.sleep(for: .milliseconds(3850))
        let button = ToastActionRegression.check(panel.contentView!, title: title, context: "expiry", desktop: true)
        hud.updateActionPointer(at: CGPoint(x: button.midX, y: button.midY))
        precondition(hud.current?.actionTitle == title && !panel.ignoresMouseEvents)
        try await Task.sleep(for: .milliseconds(550))
        precondition(hud.current == nil && panel.ignoresMouseEvents)
    }

    private static func assertSettingsToasts() async throws {
        // 1. Unit assertions for SettingsToastModel lifecycle
        let toast = SettingsToastModel()
        precondition(toast.current == nil)

        let firstID = toast.showSuccess("插件已安装", duration: .milliseconds(120))
        precondition(toast.current?.id == firstID && toast.current?.kind == .success && toast.current?.message == "插件已安装")
        try await Task.sleep(for: .milliseconds(220))
        precondition(toast.current == nil, "Success toast must auto-dismiss after its duration")

        let loadingID = toast.showLoading("更新插件")
        precondition(toast.current?.id == loadingID && toast.current?.kind == .loading)
        toast.dismissNonLoading()
        precondition(toast.current?.id == loadingID, "dismissNonLoading must keep active loading toast")
        try await Task.sleep(for: .milliseconds(150))
        precondition(toast.current?.id == loadingID, "Loading toast must not auto-dismiss")

        let errorID = toast.showError("无法打开链接", duration: .milliseconds(120))
        precondition(toast.current?.id == errorID && toast.current?.kind == .error)
        toast.dismiss(id: loadingID)
        precondition(toast.current?.id == errorID, "Dismissing an older toast id must not dismiss the newer toast")
        toast.dismissNonLoading()
        precondition(toast.current == nil, "dismissNonLoading must clear error toast")

        // 2. Render verification on SettingsWindow (dark & light)
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-toast-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.settingsTab = SettingsPage.plugins.rawValue
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        precondition(!window.isVisible && !window.isKeyWindow)
        assertSettingsSurfaces(window)
        if let rootContent = window.contentView {
            precondition(rootContent.subviews.count == 1,
                         "Idle Settings window must not stack extra full-window backdrop or toast overlays (subviews: \(rootContent.subviews.count))")
        }

        @MainActor func capture(_ name: String) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let view = window.contentView!
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                fatalError("capture failed for \(name)")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/\(name).png"))
        }

        @MainActor func assertToastCenteredInWindow(context: String) {
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let content = window.contentView!
            content.layoutSubtreeIfNeeded()
            guard let probe = descendants(content).first(where: { $0.accessibilityIdentifier() == "settings-status-toast-surface" }) else {
                preconditionFailure("Toast surface probe missing for \(context)")
            }
            let toastRect = probe.convert(probe.bounds, to: content)
            ToastActionRegression.checkSingleLine(probe.bounds.size, context: "Settings \(context)")
            precondition(!toastRect.isEmpty, "Toast rect must be non-empty for \(context)")
            let expectedMidX = content.bounds.midX
            let centerDrift = abs(toastRect.midX - expectedMidX)
            precondition(centerDrift <= 1.5,
                         "Settings toast must be horizontally centered in the full Settings window for \(context) (toastMidX=\(toastRect.midX), windowMidX=\(expectedMidX), drift=\(centerDrift))")
            precondition(abs(toastRect.minY - 24) <= 2.0,
                         "Settings toast must sit 24 pt above window bottom for \(context) (minY=\(toastRect.minY))")
            let toastOverlayView = content.subviews.last!
            precondition(toastOverlayView.bounds.height > 0 && toastOverlayView.bounds.height < content.bounds.height * 0.5,
                         "Settings toast overlay must stay compact instead of covering the full window for \(context) (height=\(toastOverlayView.bounds.height))")
            let hitAtCenter = content.hitTest(NSPoint(x: toastRect.midX, y: toastRect.midY))
            precondition(hitAtCenter !== toastOverlayView && !(hitAtCenter?.isDescendant(of: toastOverlayView) ?? false),
                         "Settings toast overlay must not intercept pointer hit-testing for \(context)")
        }

        let glass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = glass }
        SurfaceCompatibility.state.liquidGlassEnabled = true
        app.preferences.appearance = "dark"
        window.appearance = NSAppearance(named: .darkAqua)
        app.settingsToast.showSuccess(NSLocalizedString("插件已安装", comment: ""), duration: .seconds(10))
        try await Task.sleep(for: .milliseconds(350))
        assertToastCenteredInWindow(context: "success-dark")
        try capture("settings-toast-success-dark")

        app.settingsToast.showLoading(NSLocalizedString("安装插件", comment: ""))
        try await Task.sleep(for: .milliseconds(350))
        assertToastCenteredInWindow(context: "loading-dark")
        try capture("settings-toast-loading-dark")

        SurfaceCompatibility.state.liquidGlassEnabled = false
        app.preferences.appearance = "light"
        window.appearance = NSAppearance(named: .aqua)
        app.settingsToast.showError(NSLocalizedString("无法打开链接，请检查默认浏览器或邮件应用。", comment: ""), duration: .seconds(10))
        try await Task.sleep(for: .milliseconds(350))
        assertToastCenteredInWindow(context: "error-light")
        try capture("settings-toast-error-light")

        window.setContentSize(NSSize(width: 1100, height: 740))
        try await Task.sleep(for: .milliseconds(150))
        assertToastCenteredInWindow(context: "error-light-resized")

        for style in ["light", "dark"] {
            app.preferences.appearance = style
            window.appearance = NSAppearance(named: style == "dark" ? .darkAqua : .aqua)
            for glass in [false, true] {
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                // A hidden window may retain the previous toast's transition transform.
                // Mount each sample on a fresh overlay to measure the settled capsule.
                app.settingsToast.dismiss()
                try await Task.sleep(for: .milliseconds(420))
                let name = "\(style)-\(glass ? "glass" : "legacy")-settings"
                let title = L10n.text("打开登录项设置")
                app.settingsToast.show(L10n.text("请在系统设置中允许 Asky 登录时启动。"),
                                       kind: .warning, actionTitle: title, action: {})
                try await Task.sleep(for: .milliseconds(450))
                ToastActionRegression.check(window.contentView!, title: title, context: name, desktop: false)
                try ToastActionRegression.capture(window.contentView!.subviews.last!, name)
            }
        }

        app.settingsToast.dismiss()
        try await Task.sleep(for: .milliseconds(500))
        precondition(app.settingsToast.current == nil)
        precondition(window.contentView?.subviews.count == 1,
                     "Dismissed toast overlay must detach from Settings window (subviews: \(window.contentView?.subviews.count ?? -1))")
    }

    /// The “不包含” rows explain themselves through hover and click; a dead icon there is a repeat regression.
    private static func assertBackupInfoTooltip() async throws {
        precondition(CGPreflightPostEventAccess(),
                     "Backup info tooltip regression needs Accessibility access to move the pointer")
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-backup-tooltip-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(root: root)
        model.preferences.appearance = "light"
        NSApp.setActivationPolicy(.regular)
        let window = SettingsWindow.make(app: model)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: 100, y: 100))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        model.settingsRouter.selectTab(.backup)
        try await Task.sleep(for: .milliseconds(1000))

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let content = window.contentView!
        guard let scroll = descendants(content).compactMap({ $0 as? NSScrollView })
            .first(where: { $0.frame.width > 400 }), let document = scroll.documentView else {
            preconditionFailure("Missing backup settings scroll view")
        }
        let targetY = max(0, document.frame.height - scroll.contentView.bounds.height)
        for step in 1...24 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY * CGFloat(step) / 24))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(8))
        }
        try await Task.sleep(for: .milliseconds(400))
        content.layoutSubtreeIfNeeded()

        // Locate the MCP row's info button through the in-process accessibility tree.
        func axChildren(_ element: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
                  let children = value as? [AXUIElement] else { return [] }
            return children
        }
        func axString(_ element: AXUIElement, _ attribute: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
            return value as? String
        }
        func axRect(_ element: AXUIElement) -> CGRect? {
            var positionValue: CFTypeRef?
            var sizeValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
                  AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
                  let positionAX = positionValue, let sizeAX = sizeValue else { return nil }
            var position = CGPoint.zero
            var size = CGSize.zero
            AXValueGetValue(positionAX as! AXValue, .cgPoint, &position)
            AXValueGetValue(sizeAX as! AXValue, .cgSize, &size)
            return CGRect(origin: position, size: size)
        }
        var iconQuartzRect: CGRect?
        func findIcon(_ element: AXUIElement, depth: Int) {
            guard iconQuartzRect == nil, depth < 40 else { return }
            if axString(element, kAXIdentifierAttribute as String) == "backup-exclusion-info-Settings-mcp" {
                iconQuartzRect = axRect(element)
                return
            }
            for child in axChildren(element) { findIcon(child, depth: depth + 1) }
        }
        findIcon(AXUIElementCreateApplication(getpid()), depth: 0)
        guard let rect = iconQuartzRect, rect.width > 4, rect.height > 4 else {
            preconditionFailure("Missing backup exclusion info button in the accessibility tree")
        }
        let screenHeight = NSScreen.screens[0].frame.maxY
        let center = NSPoint(x: rect.midX, y: screenHeight - rect.midY)
        let away = NSPoint(x: center.x - 260, y: center.y)
        let originalPointer = NSEvent.mouseLocation

        @MainActor func movePointer(_ point: NSPoint) {
            let quartz = CGPoint(x: point.x, y: screenHeight - point.y)
            CGWarpMouseCursorPosition(quartz)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: quartz, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        defer { movePointer(originalPointer) }
        @MainActor func click(_ point: NSPoint) {
            let quartz = CGPoint(x: point.x, y: screenHeight - point.y)
            movePointer(point)
            usleep(50_000)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                    mouseCursorPosition: quartz, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(40_000)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                    mouseCursorPosition: quartz, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        @MainActor func snapshot() -> NSBitmapImageRep {
            content.layoutSubtreeIfNeeded()
            let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: bitmap)
            return bitmap
        }
        @MainActor func changedPixels(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in rect: NSRect) -> Int {
            let scale = CGFloat(a.pixelsWide) / content.bounds.width
            let crop = CGRect(x: rect.minX * scale, y: (content.bounds.height - rect.maxY) * scale,
                              width: rect.width * scale, height: rect.height * scale).integral
            guard let pa = a.bitmapData, let pb = b.bitmapData else { return -1 }
            let bytesPerPixel = a.bitsPerPixel / 8
            var changed = 0
            for y in Int(crop.minY)..<Int(crop.maxY) {
                for x in Int(crop.minX)..<Int(crop.maxX) {
                    let ia = y * a.bytesPerRow + x * bytesPerPixel
                    let ib = y * b.bytesPerRow + x * bytesPerPixel
                    if abs(Int(pa[ia]) - Int(pb[ib])) + abs(Int(pa[ia + 1]) - Int(pb[ib + 1]))
                        + abs(Int(pa[ia + 2]) - Int(pb[ib + 2])) > 24 { changed += 1 }
                }
            }
            return changed
        }
        @MainActor func settle(_ milliseconds: Int) async {
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }

        let iconWindowCenter = window.convertPoint(fromScreen: center)
        let iconWindow = NSRect(x: iconWindowCenter.x - 14, y: iconWindowCenter.y - 14, width: 28, height: 28)
        let iconContent = content.convert(iconWindow, from: nil)
        let bubbleContent = content.isFlipped
            ? NSRect(x: iconContent.minX - 260, y: iconContent.minY - 50, width: 560, height: 46)
            : NSRect(x: iconContent.minX - 260, y: iconContent.maxY + 4, width: 560, height: 46)

        movePointer(away)
        await settle(500)
        let baseline = snapshot()
        await settle(100)
        precondition(changedPixels(baseline, snapshot(), in: bubbleContent) == 0,
                     "Baseline must be stable before hovering")

        movePointer(center)
        await settle(400)
        let hovered = snapshot()
        precondition(changedPixels(baseline, hovered, in: bubbleContent) > 80,
                     "Hovering a backup exclusion info icon must show its detail bubble")

        movePointer(away)
        await settle(400)
        precondition(changedPixels(baseline, snapshot(), in: bubbleContent) < 20,
                     "Leaving the info icon must hide the hover bubble")

        click(center)
        await settle(250)
        movePointer(away)
        await settle(400)
        precondition(changedPixels(baseline, snapshot(), in: bubbleContent) > 80,
                     "Clicking the info icon must pin its detail bubble after the pointer leaves")

        click(center)
        await settle(200)
        movePointer(away)
        await settle(500)
        precondition(changedPixels(baseline, snapshot(), in: bubbleContent) < 20,
                     "Clicking the info icon again must dismiss the pinned bubble")
    }
}

private struct SettingsCheckbox: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .font(.system(size: SettingsMetrics.rowTitleSize))
                .foregroundStyle(ThemeColor.kText)
        }
        .toggleStyle(SettingsCheckboxStyle(showsLabel: true))
        .background(ChatFormControlMarker(id: "settings-checkbox-" + title))
    }
}

extension SettingsRegression {
    private static func assertInlineWindowRoomRoutes(_ model: AppModel) {
        let room = WindowRoom(name: "Writing")
        model.preferences.upsertWindowRoom(room)
        defer { model.preferences.removeWindowRoom(id: room.id) }
        let navigation = SettingsRouter()
        let items = WindowManagementExtensionDescriptor().searchItems(app: model, hubBreadcrumb: "")
        let rowID = "window-room-\(room.id.uuidString)"
        for (id, target) in [("windows-rooms", "windows-rooms"), ("win-room-\(room.id.uuidString)", rowID)] {
            guard let item = items.first(where: { $0.id == id }) else { preconditionFailure(id) }
            precondition(item.destination == .extensionModule(.windows, highlightID: target))
            navigation.navigate(to: item.destination)
            precondition(navigation.selectedTab == .windows && navigation.extensionPath.isEmpty)
            precondition(navigation.highlightTargetID == target)
        }
        for highlight in [nil, rowID] {
            navigation.navigate(to: .extensionPath([.module(.windows), .windowTilingCommands]))
            navigation.navigate(to: .extensionPath([.module(.windows), .windowRooms], highlightID: highlight))
            precondition(navigation.selectedTab == .windows && navigation.extensionPath.isEmpty)
            precondition(navigation.highlightTargetID == (highlight ?? "windows-rooms"))
        }
        navigation.selectTab(.general)
        navigation.navigate(legacyTabID: "windowRooms")
        precondition(navigation.selectedTab == .windows && navigation.extensionPath.isEmpty)
    }

    private static func assertApplicationAndWindowShortcuts() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated && NSApp.activationPolicy() == .prohibited)
        assertInlineWindowRoomRoutes(app)
        let path = "/Volumes/External/Editor.app"
        let terminal = "/System/Applications/Utilities/Terminal.app"
        let installed = [LauncherCatalogItem(kind: .app, target: terminal, title: "终端")]
        let key = LauncherActionShortcut(code: 18, modifiers: 256, label: "⌘ 1")
        precondition(app.preferences.applicationHotKeyMode == .toggleVisibility)
        app.preferences.applicationHotKeyMode = .alwaysShow
        app.preferences.setApplicationHotKey(key, forPath: path)
        app.preferences.aliases.append(LauncherAlias(alias: "qaedit", kind: "app", target: terminal))
        app.preferences.addedApplicationPaths.insert("/tmp/Outside.app")
        let saved = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(saved.applicationHotKeyMode == .alwaysShow && saved.addedApplicationPaths.contains("/tmp/Outside.app"))
        func rows(_ query: String) -> [String] {
            ShortcutsSettingsView.applicationRows(installed, preferences: saved, query: query, resolvedPaths: [:]).map(\.target)
        }
        precondition(rows("").isEmpty && rows("⌘1") == [path] && rows("Terminal") == [terminal])
        precondition(rows("qaedit") == [terminal])
        precondition(rows("Outside") == ["/tmp/Outside.app"])
        for term in ["应用快捷键", "App Hotkey", "启动应用", "切换应用", "⌘1", "앱 단축키", "アプリを起動"] {
            precondition(SettingsSearchIndex.search(term, app: app).contains { $0.destination == .tab(.apps) })
        }
        let item = SettingsSearchIndex.search("Editor", app: app).first { $0.destination == .applicationHotKey(path) }!
        app.settingsRouter.navigate(to: item.destination)
        precondition(app.settingsRouter.selectedTab == .apps && app.settingsRouter.pendingAppHotKeyTarget == path)
        precondition(AppHotKeyDraft(target: "", shortcut: nil).originalTarget == nil)
        precondition(app.preferences.windowDragSnapEnabled)
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacy.windowDragSnapEnabled && !legacy.windowManagementEnabled && legacy.windowShortcutPreset == nil)
        app.preferences.windowDragSnapEnabled = false
        let roundTrip = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(!roundTrip.windowDragSnapEnabled)
        for term in ["拖拽分屏", "贴边吸附", "drag snap", "拖拽窗口贴边自动分屏"] {
            precondition(SettingsSearchIndex.search(term, app: app).contains { $0.id == "window-drag-snap" })
        }
        app.preferences.windowManagementEnabled = true
        app.preferences.windowCycleMode = .off
        let coordinator = app.shortcutCoordinator
        let plan = coordinator.windowPresetPlan(.spectacle)
        precondition(plan.skipped.isEmpty && coordinator.applyWindowPreset(.spectacle, confirming: plan))
        precondition(app.preferences.windowCycleMode == .largerFirst && app.preferences.windowShortcutPreset == .spectacle)
        let applied = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(applied.windowShortcutPreset == .spectacle)
        for id in WindowShortcutPreset.spectacle.bindings.keys {
            var edited = applied
            edited.windowCommandHotKeys[id.rawValue]?.label = "Localized"
            precondition(edited.windowShortcutPreset == .spectacle)
            edited.windowCommandHotKeys[id.rawValue]?.code += 1
            precondition(edited.windowShortcutPreset == nil)
            var cleared = applied
            cleared.windowCommandHotKeys.removeValue(forKey: id.rawValue)
            precondition(cleared.windowShortcutPreset == nil)
        }
        app.preferences.windowCycleMode = .sizes
        app.onWindowCommandHotKeyChange = { id, _, _ in id != .leftHalf }
        let partial = coordinator.windowPresetPlan(.rectangle)
        precondition(partial.unavailable == [.leftHalf] && coordinator.applyWindowPreset(.rectangle, confirming: partial))
        precondition(app.preferences.windowCycleMode == .sizes && app.preferences.windowShortcutPreset == nil)
        precondition(app.preferences.applicationHotKey(forPath: path) == key)
    }
}
