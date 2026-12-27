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
    private static func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found = [T]()
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += descendants(type, in: child) }
        return found
    }

    private static func element(_ id: String, in root: NSView) -> NSObject? {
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
        precondition(ScriptEditorDialog.interpreterName("/opt/tools/lua -v") == "lua")
        precondition(ScriptEditorDialog.interpreterName("/usr/bin/env -S python3 -u") == "Python 3")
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
        try await click("script-create", in: root)
        func dialog() async throws -> SettingsDialogOverlay {
            try await waitFor("script dialog") { descendants(SettingsDialogOverlay.self, in: root).first }
        }
        let card = try await dialog()
        let choices = descendants(SettingsChoiceAnchorView.self, in: card)
        precondition(choices.contains { $0.itemTitles == ["Shell (zsh)", "Shell (bash)", "Python 3", "AppleScript", "Node.js", "Shell (sh)"] })
        func fill(_ field: String, _ value: String, in view: NSView) async throws {
            let input = try await waitFor(field) {
                let inputs = descendants(NSTextField.self, in: view).filter { $0.isEditable }
                switch field {
                case "script-name": return inputs.first
                case "script-hint": return inputs.first { $0.placeholderString == L10n.text("例如：输入要解析的网址") }
                case "script-argument": return inputs.first { $0.placeholderString == L10n.text("可选，仅在试跑时传入") }
                default: return inputs.first { $0.placeholderString == L10n.text("关键词") }
                }
            }
            let editor = try type(value, into: input)
            if field.hasPrefix("script-keyword") { editor.insertNewline(nil) }
            window.makeFirstResponder(nil)
            try await Task.sleep(for: .milliseconds(90))
        }
        try await fill("script-name", "Original", in: card)
        try await fill("script-hint", "Enter value", in: card)
        try await fill("script-argument", "test 123", in: card)
        let source = try await waitFor("script source") {
            descendants(NSTextView.self, in: card).first { $0.accessibilityIdentifier() == "script-source" }
        }
        let code = #"""
            if [ -z "$1" ]; then echo missing >&2; exit 7; fi
            sleep 0.3
            printf 'value=%s' "$1"
            """#
        source.insertText(code, replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        try await click("script-test", in: card)
        try await click("script-test", in: card)
        let trial = try await waitFor("test run output") { output.first }
        precondition(trial == .toast("value=test 123", success: true) && app.scriptCommands.isEmpty)
        try await Task.sleep(for: .milliseconds(320))
        precondition(output.count == 1)
        try await fill("script-argument", "", in: card)
        try await click("script-test", in: card)
        let failure = try await waitFor("failed trial") { output.count == 2 ? output.last : nil }
        precondition(failure == .toast(L10n.format("脚本退出码 %d", 7) + ": missing", success: false))
        let mode = choices.first { $0.itemTitles.contains(L10n.text("输出面板")) }!
        mode.selectItem(at: 1)
        window.setContentSize(SettingsWindow.minimumSize)
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        _ = try await snapshot(window)
        precondition(card.bounds.insetBy(dx: 0, dy: 6).contains(card.card.frame))
        func save(_ overlay: SettingsDialogOverlay) async throws {
            let save = try await waitFor("enabled Save") {
                descendants(NSButton.self, in: overlay).first { $0.title == L10n.text("保存") && $0.isEnabled }
            }
            save.performClick(nil)
            try await Task.sleep(for: .milliseconds(200))
        }
        try await save(card)
        let item = try await waitFor("saved command") { app.scriptCommands.first }
        precondition(item.script == code && item.argumentPlaceholder == "Enter value" && item.outputMode == .previewPanel)
        let id = item.id.uuidString
        for enabled in [false, true] {
            try await click("script-enabled-" + id, in: root)
            let saved = try app.scriptStore.command(id: item.id)
            precondition(saved?.isEnabled == enabled)
        }
        try await fill("script-keyword-" + id, "xqs44", in: root)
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
        let editing = try await dialog()
        try await fill("script-name", "Edited", in: editing)
        try await save(editing)
        precondition(app.scriptCommands.count == 1 && app.scriptCommands.first?.title == "Edited")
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
        print("PASS create, test once, save, enable, alias, edit, Launcher Return + HUD/preview, cancel/confirm delete")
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
            precondition(model.handleActionKey(event))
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
        precondition(model.filter == .scriptSearch && model.results.count == 3 && model.selection == 0)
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
        }.count == 2)
        let splitImage = try await snapshot(window)
        key(36, .command)
        precondition(copied == [item.script])
        _ = try type("lines", into: field)
        precondition(model.results.isEmpty && model.selectedScript == nil)
        _ = try type("urlp", into: field)
        precondition(model.results.count == 1 && model.selectedScript == item)
        _ = try await snapshot(window)
        try await click("plugin-list-" + item.id.uuidString, in: host)
        precondition(model.scriptScope == item && model.scriptArgument.isEmpty)
        model.leaveCommand()
        precondition(model.filter == .scriptSearch && model.inputText == "urlp" && model.selectedScript == item)
        key(14, .command)
        precondition(app.settingsRouter.selectedTab == .scriptCommands && app.settingsRouter.editScriptID == item.id)
        app.settingsRouter.editScriptID = nil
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
