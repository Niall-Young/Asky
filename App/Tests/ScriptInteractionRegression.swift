import AppKit
import LocalStore
import Router
import SwiftUI
import ToolService

/// Keep AppKit's real confirmation buttons, but never attach a sheet to the desktop.
@MainActor
private final class DeleteConfirmation: NSObject, AppDialogPresenting {
    var presses = 0
    private var response = NSApplication.ModalResponse.abort

    func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
        precondition(owner is SettingsEditingWindow && owner?.isVisible == false)
        precondition(alert.messageText == L10n.text("删除快捷脚本") && alert.informativeText == "Edited")
        precondition(alert.buttons.map(\.title) == [L10n.text("删除"), L10n.text("取消")])
        let button = alert.buttons[presses == 0 ? 1 : 0]
        button.target = self
        button.action = #selector(answer(_:))
        response = .abort
        button.performClick(nil)
        precondition(response != .abort)
        return response
    }

    @objc private func answer(_ sender: NSButton) {
        presses += 1
        response = sender.title == L10n.text("取消") ? .alertSecondButtonReturn : .alertFirstButtonReturn
    }
    func dismiss(_ alert: NSAlert) {}
}

extension ScriptCommandsRegression {
    static func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found = [T]()
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += descendants(type, in: child) }
        return found
    }

    static func element(_ id: String, in root: NSView) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id,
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

    private static func waitFor<T>(_ name: String, _ lookup: () -> T?) async throws -> T {
        for _ in 0..<100 {
            precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            if let result = lookup() { return result }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: "ScriptCommands", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(name)"])
    }

    private static func click(_ id: String, in root: NSView) async throws {
        let control = try await waitFor(id) { element(id, in: root) }
        _ = control.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
        try await Task.sleep(for: .milliseconds(90))
    }

    private static func type(_ value: String, into field: NSTextField) throws -> NSTextView {
        guard field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        return editor
    }

    static func interactionChecks(_ app: AppModel) async throws {
        precondition(ScriptForm.interpreterName("/opt/tools/lua -v") == "lua")
        precondition(ScriptForm.interpreterName("/usr/bin/env -S python3 -u") == "Python 3")
        // Materialize SwiftUI accessibility nodes only in this prohibited-activation test process.
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        app.settingsRouter.selectTab(.scriptCommands)
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        let root = window.contentView!
        let confirmation = DeleteConfirmation()
        let previous = AppDialog.presenter
        AppDialog.presenter = confirmation
        var output: [ScriptPresentation] = []
        app.onScriptOutput = { output.append($0) }
        defer { app.onScriptOutput = nil; AppDialog.presenter = previous; window.close() }
        root.layoutSubtreeIfNeeded()
        _ = try await snapshot(window)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
        let panel = LauncherPanel()
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        model.isPresented = true
        var hides = 0
        app.onOpenLauncherForm = { model.activeForm = $0 }
        defer { app.onOpenLauncherForm = nil; panel.close() }
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let card = NSHostingView(rootView: LauncherView(model: model, presentation: presentation))
        panel.contentView = card
        panel.editingForm = true
        panel.onActionKey = { model.activeForm?.handle($0, model: model) == true }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!)
        }

        let commands = descendants(NSTextField.self, in: root).filter { $0.isEditable && ["scr", "scrc", "scrh"].contains($0.stringValue) }
        guard let search = commands.first(where: { $0.stringValue == "scr" }),
              let create = commands.first(where: { $0.stringValue == "scrc" }) else { fatalError("Missing script command rows") }
        let spacing = abs(create.convert(create.bounds, to: root).midY - search.convert(search.bounds, to: root).midY)
        precondition(abs(spacing - 56) <= 1, "Unexpected row spacing \(spacing)")
        guard let history = commands.first(where: { $0.stringValue == "scrh" }) else { fatalError("Missing history") }
        let historySpacing = abs(history.convert(history.bounds, to: root).midY - create.convert(create.bounds, to: root).midY)
        precondition(abs(historySpacing - 56) <= 1 && SettingsMetrics.singleLineRowHeight == 56)
        for query in ["scrh", "Script Run History", L10n.text("脚本运行历史")] {
            let hits = SettingsSearchIndex.search(query, app: app)
            precondition(!hits.contains { $0.id == "script-history" })
            precondition(hits.contains { $0.id == "cmd-search-script-history" &&
                $0.destination == .tab(.scriptCommands, highlightID: "command-script-history") })
        }
        guard let historyCommand = PanelCommand.standalone.first(where: { $0.id == "script-history" }) else {
            fatalError("Missing script history shortcut")
        }
        let historyKey = LauncherActionShortcut(code: 4, modifiers: 6656, label: "⌃⌥⇧ H")
        historyCommand.writeHotKey(historyKey, into: &app.preferences)
        precondition(HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.panel(historyCommand)] == historyKey)
        app.preferences.disabledSearchCommands.insert("script-history")
        precondition(HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.panel(historyCommand)] == nil)
        app.preferences.disabledSearchCommands.remove("script-history")
        historyCommand.writeHotKey(nil, into: &app.preferences)
        precondition(element("script-history", in: root) == nil)
        let createY = create.convert(create.bounds, to: root).midY
        guard let recorder = descendants(HotKeyRecorderField.self, in: root).first(where: {
            abs($0.convert($0.bounds, to: root).midY - createY) < 2
        }) else { fatalError("Create shortcut recorder") }
        precondition(app.hotKeyManager == nil && !window.isVisible)
        let clickEvent = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        recorder.mouseDown(with: clickEvent)
        recorder.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "C", charactersIgnoringModifiers: "C",
            isARepeat: false, keyCode: 8)!)
        guard let panelCommand = PanelCommand.standalone.first(where: { $0.id == "script-create" }),
              let binding = HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.panel(panelCommand)],
              binding.code == 8, !recorder.recording else { fatalError("Create hotkey binding") }
        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: LauncherController(model: model),
                                               performWindowCommand: { _ in preconditionFailure() })
        model.onHide = { hides += 1 }
        let command = await dispatcher.resolve(.init(.command, panelCommand.id))
        command?.run()
        guard case .script(let direct) = model.activeForm, direct.direct else { fatalError("Hotkey create") }
        key(53)
        precondition(hides == 1 && model.activeForm == nil)
        hides = 0
        app.shortcutCoordinator.clearPanelHotKey(panelCommand)
        let keyword = try type("makecmd", into: create)
        keyword.insertNewline(nil)
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(100))
        precondition(app.commandKeyword("script-create") == "makecmd")
        model.query = "makecmd"
        precondition(model.results.first?.target.identifier == "script-create")
        try await click("search-command-enabled-script-create", in: root)
        model.update()
        precondition(!app.isSearchCommandEnabled("script-create") && !model.results.contains { $0.target.identifier == "script-create" })
        try await click("search-command-enabled-script-create", in: root)
        precondition(app.isSearchCommandEnabled("script-create"))
        _ = try app.commandCoordinator.resetLauncherKeyword(for: "script-create").get()
        try await click("script-create", in: root)
        guard case .script(let form) = model.activeForm, form.direct, form.original == nil else { fatalError("Direct new form") }
        precondition(descendants(SettingsDialogOverlay.self, in: root).isEmpty)
        _ = try await snapshot(panel)
        let choices = descendants(SettingsChoiceAnchorView.self, in: card)
        precondition(choices.contains { $0.itemTitles == ["Shell (zsh)", "Shell (bash)", "Python 3", "AppleScript", "Node.js", "Shell (sh)"] })
        func fill(_ field: String, _ value: String, in view: NSView) async throws {
            let input = try await waitFor(field) {
                let inputs = descendants(NSTextField.self, in: view).filter { $0.isEditable }
                switch field {
                case let id where id.hasPrefix("script-alias-"): return inputs.first { $0.stringValue == "initialcmd" }
                case "script-name": return inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == L10n.text("名称") }
                case "script-hint": return inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == L10n.text("例如：输入要解析的网址") }
                case "script-argument": return inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == L10n.text("可选，仅在试跑时传入") }
                default: return inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == L10n.text("别名") }
                }
            }
            let editor = try type(value, into: input)
            if field.hasPrefix("script-alias") { editor.insertNewline(nil) }
            input.window?.makeFirstResponder(nil)
            try await Task.sleep(for: .milliseconds(90))
        }
        try await fill("script-name", "Original", in: card)
        try await fill("script-hint", "Enter value", in: card)
        let source = try await waitFor("script source") { form.editor }
        precondition(source.font?.isFixedPitch == true)
        panel.makeFirstResponder(source)
        try await Task.sleep(for: .milliseconds(90))
        key(48, .option)
        precondition(form.draft.script == "\t")
        key(48)
        try await Task.sleep(for: .milliseconds(90))
        precondition(form.focus == .name && (panel.firstResponder as? NSTextView)?.isFieldEditor == true)
        key(48, .shift)
        try await Task.sleep(for: .milliseconds(90))
        precondition(form.focus == .source && panel.firstResponder === source)
        let code = #"""
            if [ -z "$1" ]; then echo missing >&2; exit 7; fi
            sleep 0.3
            printf 'value=%s' "$1"
            """#
        source.insertText(code, replacementRange: NSRange(location: 0, length: source.string.utf16.count))
        try await Task.sleep(for: .milliseconds(100))
        try await fill("script-argument", "test 123", in: card)
        let inputs = descendants(NSTextField.self, in: card).filter(\.isEditable)
        let argument = inputs.first { $0.stringValue == "test 123" }!
        let directory = inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "~" }!
        let dir = directory.convert(directory.bounds, to: card)
        let arg = argument.convert(argument.bounds, to: card)
        precondition(arg.minX == dir.minX && arg.minX > card.bounds.midX && arg.minY > dir.maxY)
        let home = FileManager.default.homeDirectoryForCurrentUser
        var blurs = 0
        panel.onBlur = { blurs += 1 }
        precondition(home.path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"])
        let project = home.appending(path: "Project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let picks: [(URL?, String)] = [(project, "~/Project"), (nil, "~/Project"), (home, "~"),
                                       (URL(fileURLWithPath: "/Volumes/External"), "/Volumes/External")]
        for (selected, expected) in picks {
            form.draft.workingDirectory = "~/Project"
            var completed = false
            form.pickDirectory = { window, initial in
                precondition(window === panel && panel.selectingPath && initial.path == project.path)
                panel.resignKey()
                precondition(blurs == 0 && model.activeForm != nil && form.draft.title == "Original")
                completed = true
                return selected
            }
            try await click("script-choose-directory", in: card)
            _ = try await waitFor("Directory focus") {
                completed && !panel.selectingPath && directory.currentEditor() === panel.firstResponder ? true : nil
            }
            precondition(form.draft.workingDirectory == expected && form.focus == .directory && hides == 0)
        }
        panel.resignKey()
        precondition(blurs == 1)
        form.draft.workingDirectory = nil
        let editorScroll = form.editor!.enclosingScrollView!
        let fixedEditor = editorScroll.convert(editorScroll.bounds, to: nil)
        try await click("script-test", in: card)
        try await click("script-test", in: card)
        let trial = try await waitFor("test run output") { form.output }
        let page = directory.enclosingScrollView!
        _ = try await waitFor("Trial output at bottom") {
            abs(page.documentVisibleRect.maxY - page.documentView!.bounds.maxY) <= 1 ? true : nil
        }
        precondition(page.bounds.width == LauncherLayout.toolbarWidth && editorScroll.convert(editorScroll.bounds, to: nil) == fixedEditor)
        let draftHistory = try await app.store.scriptRunHistory.records()
        precondition(draftHistory.isEmpty)
        precondition(trial == "value=test 123" && !form.failed && app.scriptCommands.isEmpty && output.isEmpty)
        try await fill("script-argument", "", in: card)
        try await click("script-test", in: card)
        let failure = try await waitFor("failed trial") { form.failed ? form.output : nil }
        precondition(failure.contains(L10n.format("脚本退出码 %d", 7)) && failure.contains("missing"))
        let mode = choices.first { $0.itemTitles.contains(L10n.text("输出面板")) }!
        precondition(mode.itemTitles == ScriptCommand.OutputMode.allCases.map(\.displayName))
        mode.selectItem(at: 1)
        try await fill("alias", "initialcmd", in: card)
        key(36, .command)
        precondition(hides == 1 && model.activeForm == nil)
        let item = try await waitFor("saved command") { app.scriptCommands.first }
        precondition(item.script == code && item.argumentPlaceholder == "Enter value" && item.outputMode == .previewPanel)
        let id = item.id.uuidString
        precondition(app.preferences.scriptAliases[id] == "initialcmd")
        precondition(element("script-enabled-" + id, in: root) == nil)
        try await fill("script-alias-" + id, "xqs44", in: root)
        precondition(app.preferences.scriptAliases[id] == "xqs44")
        func menu(_ title: String) async throws {
            let anchor = try await waitFor("row actions") {
                descendants(SettingsMoreMenuAnchorView.self, in: root).first { $0.itemTitles.contains(title) }
            }
            anchor.openMenu()
            let overlay = try await waitFor("More") { SettingsMoreMenuPresenter.shared.activeOverlay }
            guard let entry = overlay.model.entries.first(where: {
                if case .action(let name, _, _, _) = $0.kind { return name == title }
                return false
            }) else { fatalError("Missing \(title)") }
            overlay.model.onInvoke(entry.id)
            try await Task.sleep(for: .milliseconds(300))
        }
        try await menu(L10n.text("编辑"))
        guard case .script(let editing) = model.activeForm, editing.direct, editing.original == app.scriptCommands.first,
              editing.alias == "xqs44", editing.argument.isEmpty else { fatalError("Direct edit") }
        _ = try await snapshot(panel)
        try await fill("script-name", "Edited", in: card)
        key(36, .command)
        precondition(hides == 2 && model.activeForm == nil)
        try await click("script-create", in: root)
        key(53)
        precondition(hides == 3 && model.activeForm == nil)
        precondition(app.scriptCommands.count == 1 && app.scriptCommands.first?.title == "Edited")
        for mode in [ScriptCommand.OutputMode.silent, .clipboard] {
            output.removeAll()
            var done = false
            app.runScript(ScriptCommand(title: "Output", script: "printf sample", outputMode: mode)) { done = true }
            _ = try await waitFor("Output mode") { done ? true : nil }
            precondition(output == (mode == .silent ? [] : [.clipboard("sample")]))
        }
        let silent = ScriptCommand(title: "Silent", script: "echo first; echo finished")
        try app.scriptStore.upsert(silent)
        app.reloadScriptCommands()
        _ = try app.commandCoordinator.saveAlias("xqt44", for: .script(silent.id.uuidString)).get()
        for (alias, command, expected) in [
            ("xqt44", silent, ScriptPresentation.toast("finished", success: true)),
            ("xqs44", app.scriptCommands.first { $0.id == item.id }!, .preview(title: "Edited", text: "value=a & b"))
        ] {
            output.removeAll()
            try await enterAlias(alias, command, app)
            let result = try await waitFor("Launcher output") { output.first }
            precondition(result == expected && output.count == 1)
        }
        let browser = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                    clipboardTextProvider: { "" })
        browser.isPresented = true
        browser.setFilter(.scriptSearch, query: "xqt44")
        precondition(browser.selectedScript == silent)
        output.removeAll()
        browser.performLauncherAction(browser.primaryLauncherAction!)
        let toast = try await waitFor("Browser run") { output.first }
        precondition(toast == .toast("finished", success: true))
        browser.inputText = "xqs44"
        browser.submit(.executeSelection)
        precondition(browser.scriptScope?.id == item.id && browser.inputText.isEmpty)
        browser.inputText = "from browser"
        output.removeAll()
        browser.submit(.executeSelection)
        let preview = try await waitFor("Browser preview") { output.first }
        precondition(preview == .preview(title: "Edited", text: "value=from browser"))
        try app.scriptStore.delete(id: silent.id)
        app.preferences.scriptAliases[silent.id.uuidString] = nil
        app.reloadScriptCommands()
        try await Task.sleep(for: .milliseconds(120))
        try await menu(L10n.text("删除"))
        precondition(confirmation.presses == 1 && app.scriptCommands.count == 1)
        try await menu(L10n.text("删除"))
        let remaining = try app.scriptStore.all()
        precondition(confirmation.presses == 2 && remaining.isEmpty && app.preferences.scriptAliases[id] == nil)
        print("PASS create, test once, save, alias, edit, Launcher Return + HUD/preview, cancel/confirm delete")
    }

    static func browserChecks(_ app: AppModel, item: ScriptCommand, scheme: ColorScheme) async throws -> [NSBitmapImageRep] {
        var copied: [String] = []
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  resultCopier: { copied.append($0); return true }, clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        model.isPresented = true
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: LauncherLayout.toolbarWidth, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: state)
            .background(SolidWindowPalette.settingsDialogBackground(scheme)).environment(\.colorScheme, scheme))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let field = try await waitFor("Browser input") {
            descendants(NSTextField.self, in: host).first { $0.delegate is LauncherSearchField.Coordinator }
        }
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            precondition(model.activeForm?.handle(event, model: model) ?? model.handleActionKey(event))
        }
        _ = try type(L10n.text("搜索快捷脚本"), into: field)
        let entry = try await waitFor("Search Script Commands") {
            model.results.first { $0.target.kind == "search-command" && $0.target.identifier == "script-search" }
        }
        guard case .command(let link) = checkCopy(model, row: entry),
              link.url?.absoluteString == "asky://command/script-search" else { fatalError("Script browser link") }
        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: LauncherController(model: model),
                                               performWindowCommand: { _ in preconditionFailure() })
        guard let resolved = await dispatcher.resolve(link), resolved.title == entry.title else { fatalError("Browser route") }
        precondition(model.primaryLauncherAction?.actionIcon == .command(.scriptSearch))
        precondition(LauncherResultSections.section(for: entry, at: model.selection, in: model.results) == L10n.text("快捷脚本"))
        let entryImage = try await snapshot(window)
        key(36)
        precondition(model.filter == .scriptSearch && model.results.count == 4 && model.selection == 0)
        let first = model.selectedScript
        key(125)
        precondition(model.selection == 1 && first != model.selectedScript)
        key(126)
        precondition(model.selectedScript == first)
        guard let row = model.results.first(where: { $0.target.identifier == item.id.uuidString }) else { fatalError("Browser row") }
        precondition(checkCopy(model, row: row) == .command(.init(.script, item.id.uuidString)))
        let metadata = ScriptCommandBrowser(model: model).metadata(item)
        precondition(metadata.compactMap(\.value) == ["Python 3", L10n.text("输出面板"), "输入网址", "urlp", "⌃⌥⇧ P"])
        precondition(model.selectedScript == item && model.secondaryActions.filter {
            if case .script = $0.kind { return true }
            return false
        }.count == 4)
        let splitImage = try await snapshot(window)
        key(36, .command)
        precondition(copied == [item.script])
        _ = try type("lines", into: field)
        guard let lines = model.selectedScript, lines.title == "统计文本行数" else { fatalError("Legacy script missing") }
        let count = try await ScriptCommandRunner.run(lines, argument: "one\ntwo")
        precondition(count.text.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
        _ = try type("urlp", into: field)
        precondition(model.results.count == 1 && model.selectedScript == item)
        _ = try await snapshot(window)
        try await click("plugin-list-" + item.id.uuidString, in: host)
        precondition(model.scriptScope == item && model.scriptArgument.isEmpty)
        model.leaveCommand()
        precondition(model.filter == .scriptSearch && model.inputText == "urlp" && model.selectedScript == item)
        key(14, .command)
        guard case .script(let editing) = model.activeForm, !editing.direct, editing.original == item else {
            fatalError("Browser Cmd-E must edit in place")
        }
        key(53)
        precondition(model.activeForm == nil && model.filter == .scriptSearch && model.selectedScript == item)
        key(45, .command)
        guard case .script(let creating) = model.activeForm, !creating.direct, creating.original == nil else {
            fatalError("Browser Cmd-N")
        }
        key(53)
        precondition(model.toggleActionsMenu())
        guard let editIndex = model.filteredSecondaryActions.firstIndex(where: {
            if case .script(.edit) = $0.kind { return true }
            return false
        }) else { fatalError("Browser More edit") }
        model.actionSelection = editIndex
        model.performHighlightedAction()
        guard case .script(let editor) = model.activeForm, !editor.direct else { fatalError("Browser editor") }
        editor.draft.title += "!"
        editor.draft.script += "\n# updated"
        key(36, .command)
        precondition(model.filter == .scriptSearch && model.inputText == "urlp" && model.activeForm == nil)
        precondition(model.selectedScript?.script == editor.draft.script && model.results.first?.title == editor.draft.title)
        try app.scriptStore.upsert(item)
        app.reloadScriptCommands()
        model.setFilter(.all, query: "")
        model.query = app.commandKeyword("script-search") + " 解析"
        precondition(model.filter == .scriptSearch && model.selectedScript == item)
        app.preferences.disabledSearchCommands.insert("script-search")
        let disabled = await dispatcher.resolve(link)
        precondition(disabled == nil)
        model.update()
        precondition(model.filter == .all)
        app.preferences.disabledSearchCommands.remove("script-search")
        print("PASS script browser, Return, arrows, filtered list click, back, copy, edit, enabled state and ⇧⌘C links")
        return [entryImage, splitImage]
    }

    private static func enterAlias(_ alias: String, _ item: ScriptCommand, _ app: AppModel) async throws {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        model.isPresented = true
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: state))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let field = try await waitFor("Launcher input") {
            descendants(NSTextField.self, in: host).first { $0.delegate is LauncherSearchField.Coordinator }
        }
        _ = try type(alias + (item.requiresArgument ? " a & b" : ""), into: field)
        let row = try await waitFor(alias) { model.results.first { $0.target.identifier == item.id.uuidString } }
        guard case let .command(link) = checkCopy(model, row: row) else { fatalError("Script route") }
        precondition(link.kind == .script && link.id == item.id.uuidString && link.query == (item.requiresArgument ? "a & b" : nil))
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(model.handleActionKey(event))
    }
}
