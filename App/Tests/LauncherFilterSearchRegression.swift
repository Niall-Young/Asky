import AppKit
import Contracts
import DirectActions
import LocalStore
import Search
import ToolService

private struct CategoryProvider: SearchProvider {
    let source: SearchSource
    let count: Int
    func search(_ query: String, limit: Int) async -> [SearchResult] {
        try? await Task.sleep(for: .milliseconds(source == .file ? 150 : 20))
        // Deliberately finishes cancelled requests too; the coordinator must discard them.
        return (0..<min(count, limit)).map {
            SearchResult(source: source, target: TargetRef(kind: "fixture", identifier: "\(source)-\($0)"),
                         title: "\(query) \(source) \($0)", actions: [], score: 1 - Double($0) / 1_000)
        }
    }
}

@main @MainActor
private enum LauncherFilterSearchRegression {
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(CommandLine.arguments.contains("--offscreen") ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    application.appearance = NSAppearance(named: appearance)
                    try await check(appearance)
                }
                print("Category search regression passed")
                exit(0)
            } catch {
                fputs("Category search failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "CategorySearch", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func settle(_ model: LauncherModel) async throws {
        for _ in 0..<60 {
            if !model.isSearching { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "CategorySearch", code: 2, userInfo: [NSLocalizedDescriptionKey: "Search did not settle"])
    }

    private static func editableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.compactMap { editableField(in: $0) }.first
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.compactMap { scrollView(in: $0) }.first
    }

    private static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-category-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.quicklinks = (0..<250).map {
            Quicklink(name: "Report \($0)", template: "https://example.org/\($0)")
        }
        let model = LauncherModel(app: app, searchProviders: [
            CategoryProvider(source: .app, count: 85), CategoryProvider(source: .file, count: 250),
            CategoryProvider(source: .shortcut, count: 65)
        ], chromeBookmarkAccessAllowed: false)
        let existing = Set(NSApp.windows)
        let controller = LauncherController(model: model)
        controller.suppressAutoDismiss = true
        if CommandLine.arguments.contains("--offscreen") {
            guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && !existing.contains($0) }) as? LauncherPanel
            else { throw NSError(domain: "CategorySearch", code: 3) }
            precondition(app.keychain.isIsolated && NSApp.activationPolicy() == .prohibited)
            panel.level = .normal
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.setFrameOrigin(NSPoint(x: -100_000, y: -100_000))
            panel.orderBack(nil)
            defer { controller.hide(); panel.close() }
            model.prepareForPresentation()
            try await checkBuiltInFilters(app: app, model: model, controller: controller, panel: panel)
            precondition(!NSApp.isActive && !panel.isVisible && Keychain.systemOperationCount == 0)
            print("PASS offscreen category navigation, Keychain 0", appearance.rawValue)
            return
        }
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "CategorySearch", code: 3)
        }
        panel.onBlur = {}
        // This suite scripts keyboard navigation; the user's pointer must not select rows.
        panel.ignoresMouseEvents = true
        panel.resignKey()
        NSApp.deactivate()
        model.inputText = "report"
        try await settle(model)
        try require(model.results.filter { $0.source == .file }.count == 8, "All must keep 8 file hits")
        for (filter, source, expected) in [(LauncherFilter.files, SearchSource.file, 200),
                                           (.applications, .app, 85), (.shortcuts, .shortcut, 65),
                                           (.quickLinks, .keyword, 200)] {
            model.setFilter(filter)
            try require(model.inputText == "report", "category switch must preserve query")
            try await settle(model)
            try require(model.results.count == expected && model.results.allSatisfy { $0.source == source },
                        "\(filter): expected \(expected), got \(model.results.count)")
            if filter == .files {
                model.move(199)
                try await Task.sleep(for: .milliseconds(400))
                try require(model.selection == 199 && model.results[199].target.identifier == "file-199",
                            "keyboard must reach hit 200")
                guard let scroll = panel.contentView.flatMap({ scrollView(in: $0) }) else {
                    throw NSError(domain: "CategorySearch", code: 4)
                }
                try require(scroll.contentView.bounds.origin.y > 0, "last hit must scroll into view")
                guard let document = scroll.documentView else { throw NSError(domain: "CategorySearch", code: 4) }
                try require(abs(document.bounds.maxY - scroll.contentView.bounds.maxY) <= 2,
                            "lazy list must reveal the actual final row, including footer clearance")
                let capture = Process()
                capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-l", String(panel.windowNumber), "build/category-search-\(appearance.rawValue).png"]
                try capture.run()
                capture.waitUntilExit()
                try require(capture.terminationStatus == 0, "screenshot must succeed")
                model.move(-199)
                try await Task.sleep(for: .milliseconds(250))
                try require(model.selection == 0 && scroll.contentView.bounds.origin.y <= 1,
                            "keyboard must return to the first unrealized row: selection=\(model.selection), offset=\(scroll.contentView.bounds.origin.y), height=\(document.bounds.height)")
            }
        }
        // Sample the real main run loop while result rows and rapid query updates run.
        model.setFilter(.files)
        var gaps: [Double] = []
        let probe = Task { @MainActor in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
                let now = ContinuousClock.now
                let duration = last.duration(to: now).components
                gaps.append(Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
                last = now
            }
        }
        for i in 0..<20 {
            model.inputText = "report\(i)"
            try await Task.sleep(for: .milliseconds(8))
        }
        try await settle(model)
        try await Task.sleep(for: .milliseconds(150))
        probe.cancel()
        try require(model.results.count == 200 && model.results.allSatisfy { $0.title.hasPrefix("report19 ") },
                    "rapid edits must publish only the newest query: query=\(model.query), searching=\(model.isSearching), count=\(model.results.count), first=\(model.results.first?.title ?? "nil")")
        let sorted = gaps.sorted()
        if !sorted.isEmpty {
            print("\(appearance.rawValue): main-loop probe p95=\(sorted[min(sorted.count - 1, sorted.count * 95 / 100)]) ms, max=\(sorted.last!) ms")
        }
        model.inputText = "report"
        try await settle(model)
        model.setFilter(.files)
        try await Task.sleep(for: .milliseconds(110))
        model.setFilter(.applications)
        try await settle(model)
        try await Task.sleep(for: .milliseconds(200))
        try require(model.results.count == 85 && model.results.allSatisfy { $0.source == .app },
                    "late file batch must not overwrite applications")
        model.setFilter(.all)
        try await settle(model)
        try require(model.results.filter { $0.source == .file }.count == 8 && model.inputText == "report",
                    "returning to All must restore compact results and preserve query")
        for (id, name, trigger) in LauncherFilter.commands
            where id != "windows" && !trigger.isEmpty && app.isCommandAvailable(id) {
            let category = LauncherFilter(commandID: id)!
            model.setFilter(.all, query: "")
            model.inputText = trigger.uppercased()
            try require(model.results.first?.target == TargetRef(kind: "search-command", identifier: id),
                        "exact trigger must put the category command first: \(trigger)")
            model.submit(.executeSelection)
            try require(model.filter == category && model.hasScope && model.inputText.isEmpty,
                        "Return must enter an empty category scope")
            try require(model.backspaceOnEmptyInput() && model.filter == .all && !model.hasScope,
                        "empty Backspace must leave category mode")
            model.inputText = trigger + " report"
            try await settle(model)
            try require(model.filter == category && model.inputText == "report", "Space must consume trigger")
            model.inputText = "go literal"
            try require(model.filter == category && model.commandInput == nil && model.inputText == "go literal",
                        "nested commands must remain literal")
            panel.onEscape()
            if category == .scriptHistory {
                try require(controller.isVisible && model.filter == category && model.inputText.isEmpty,
                            "Escape must clear the run history filter without reinterpreting it")
                panel.onEscape()
                try require(controller.isVisible && !model.hasScope && model.inputText.isEmpty,
                            "Escape must leave unfiltered history for empty Search")
            } else {
                try require(controller.isVisible && model.filter == .all && model.inputText == "literal",
                            "Escape must return to the root, where normal commands are parsed")
                model.leaveCommand()
            }
            model.query = name
            try require(model.results.first?.target == TargetRef(kind: "search-command", identifier: id),
                        "category name must discover its command")
            model.query = ""
            app.preferences.commandKeywords[id] = "custom" + trigger
            try require(app.commandKeywordProblem("custom" + trigger, id: "ai") == nil,
                        "custom category tokens can be shared")
            model.query = "custom" + trigger + " report"
            try require(model.filter == category && model.inputText == "report", "custom trigger must enter category")
            model.setFilter(.all, query: "")
            model.inputText = trigger + " report"
            try require(model.filter == .all, "customized category must stop consuming its default token")
            app.preferences.commandKeywords.removeValue(forKey: id)
        }
        model.setFilter(.all, query: "")
        model.inputText = "file "
        try await Task.sleep(for: .milliseconds(150))
        guard let field = editableField(in: panel.contentView!),
              let editor = field.currentEditor() as? NSTextView else {
            throw NSError(domain: "CategorySearch", code: 5)
        }
        // Exercise the native text-change delegate, including immediate removal of the token.
        model.leaveCommand()
        try await Task.sleep(for: .milliseconds(100))
        field.stringValue = "file report"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        try require(model.filter == .files && model.inputText == "report" && editor.string == "report",
                    "native edit must consume the prefix and synchronize the field editor")
        model.inputText = ""
        try await Task.sleep(for: .milliseconds(100))
        // Dispatch a real key event: calling the delegate directly can see an unrelated
        // NSApp.currentEvent (for example a mouse event from the screenshot capture).
        let backspace = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, characters: "\u{7F}",
                                        charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)!
        panel.sendEvent(backspace)
        try await Task.sleep(for: .milliseconds(100))
        try require(model.filter == .all && editor.string.isEmpty,
                    "native empty Backspace must leave category mode")
        try await checkBuiltInFilters(app: app, model: model, controller: controller, panel: panel)
        print("\(appearance.rawValue): category limits, scrolling, stale queries, command discovery, custom tokens, Space/Return/Escape/Backspace and native editor passed")
    }

    private static func checkBuiltInFilters(
        app: AppModel,
        model: LauncherModel,
        controller: LauncherController,
        panel: LauncherPanel
    ) async throws {
        app.preferences.windowManagementEnabled = true
        app.preferences.systemActionsEnabled = true
        app.preferences.systemActionAliases["dark-mode"] = "dm"
        // Dedicated Window Management panel works even when scattered root items are hidden.
        app.preferences.windowManagementShowInLauncher = false
        model.setFilter(.all, query: "")
        model.inputText = "wm "
        try require(model.filter == .windowManagement && model.showsBackButton && model.inputText.isEmpty,
                    "wm + Space must enter Window Management panel")
        try require(model.results.contains { $0.target.kind == "window-command" }
                    && model.results.contains { $0.target.kind == "window-room-capture" },
                    "empty Window Management panel must list tiling commands and scene capture")
        model.inputText = "left"
        try require(!model.results.isEmpty && model.results.allSatisfy { $0.target.identifier.contains("left") },
                    "typing in Window Management panel must filter tiling commands")
        panel.onEscape()
        try require(controller.isVisible && model.filter == .all,
                    "Escape from command-entered Window Management panel must return to root search")

        // Dedicated System Actions panel lists enabled actions when empty and filters on query.
        model.setFilter(.all, query: "")
        model.inputText = "sa "
        try require(model.filter == .systemActions && model.showsBackButton && model.inputText.isEmpty,
                    "sa + Space must enter System Actions panel")
        try require(model.results.count == SystemActionCatalog.all.count && model.results.allSatisfy { $0.target.kind == "system-action" },
                    "empty System Actions panel must list all enabled system actions")
        model.inputText = "dm"
        try require(model.results.count == 1 && model.results.first?.target.identifier == "dark-mode",
                    "typing in System Actions panel must filter system actions")
        panel.onEscape()
        try require(controller.isVisible && model.filter == .all,
                    "Escape from command-entered System Actions panel must return to root search")

        app.preferences.notepadEnabled = true
        app.preferences.snippetsEnabled = true
        app.preferences.colorPickerEnabled = true
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        for launcherFilter in [LauncherFilter.scriptHistory, .scriptSearch, .snippets, .quickLinks, .notepadSearch,
                               .calculatorHistory, .colorHistory, .windowManagement, .systemActions] {
            controller.showLauncherFilter(launcherFilter, query: "needle")
            try require(controller.isVisible && model.filter == launcherFilter && model.isDirectFilterSession,
                        "showLauncherFilter must mark direct session for \(launcherFilter)")
            panel.sendEvent(escape)
            try require(controller.isVisible && model.filter == launcherFilter && model.inputText.isEmpty,
                        "Escape must first clear the direct query for \(launcherFilter)")
            panel.sendEvent(escape)
            try require(controller.isVisible && !model.hasScope && !model.isDirectFilterSession && model.inputText.isEmpty,
                        "Escape from direct hotkey session must return to root search for \(launcherFilter)")
            controller.showLauncherFilter(launcherFilter, query: "needle")
            model.navigateBack()
            try require(controller.isVisible && !model.hasScope && model.inputText.isEmpty,
                        "Back must leave direct \(launcherFilter) for empty Search")
        }
        controller.showLauncherFilter(.scriptHistory)
        controller.showClipboard()
        panel.sendEvent(escape)
        try require(controller.isVisible && !panel.showingClipboard && !model.hasScope,
                    "Direct Clipboard must return to Search even when opened over another subpage")
        panel.onEscape()
        try require(!controller.isVisible, "Escape at root must still hide the launcher")
        if CommandLine.arguments.contains("--offscreen") { return }
        controller.show()
        panel.onBlur = {}
        panel.ignoresMouseEvents = true
    }
}
