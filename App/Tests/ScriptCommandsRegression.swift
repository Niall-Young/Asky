import AppKit
import Contracts
import LocalStore
import Router
import SwiftUI
import Theme
import ToolService

/// Uses the Debug app's real views offscreen without activating the app or registering shortcuts.
@main @MainActor
enum ScriptCommandsRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        if CommandLine.arguments.contains("--input-centering") {
            try await inputCenteringChecks()
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen input centering, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--hotkey-recorder") {
            try await hotKeyRecorderChecks(app)
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen hotkey recorder, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--action-menus") {
            try await actionMenus(app, target: URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!))
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen action menus, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--settings-scroll-samples") {
            NSApp.finishLaunching()
            let target = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!)
            try await settingsScrollSamples(app, target: target)
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
            print("PASS settings scroll samples, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--launcher-visuals") {
            try await launcherVisuals(app)
            precondition(Keychain.systemOperationCount == 0)
            precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS launcher visuals, system SecItem calls:", Keychain.systemOperationCount)
            return
        }
        if CommandLine.arguments.contains("--select-samples") {
            try await selectSamples(app, target: URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!))
            precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            print("PASS offscreen select samples, system Keychain operations=0")
            return
        }
        if CommandLine.arguments.contains("--form-polish") {
            try await polishChecks(app)
            precondition(Keychain.systemOperationCount == 0)
            print("PASS form polish, system Keychain operations=0")
            return
        }
        try await interactionChecks(app)
        try await historyChecks(app)
        try await desktopHUDChecks(app)
        let item = ScriptCommand(title: "解析网址", script: """
            import sys
            from urllib.parse import urlsplit

            url = urlsplit(sys.argv[1])
            print("Host    ", url.hostname)
            print("Path    ", url.path)
            print("Query   ", url.query)
            """, interpreter: .python, outputMode: .previewPanel, argumentPlaceholder: "输入网址")
        for tool in ["scripts_create", "scripts_update"] {
            let request = ConfirmationRequest(requestID: tool, tool: tool, target: item.title,
                changes: [item.effectiveInterpreter], argumentsDigest: "fixture", origin: .agent(sessionID: "local"),
                title: L10n.text("快捷脚本"), details: item.script)
            let card = ApprovalCardPresentation.build(for: request, title: ConfirmationCenter.title(for: request), remaining: 0)
            precondition(!ConfirmationCenter.allowsSessionApproval(for: request))
            precondition(card.commandBlock == item.script && card.headline == item.title && !card.rows.isEmpty)
        }
        let rows = [
            (ScriptCommand(title: "查看工具版本", script: "orca --version"), "ver"),
            (ScriptCommand(title: "查看磁盘空间", script: "df -h ~", outputMode: .previewPanel), "disk"),
            (ScriptCommand(title: "统计文本行数", script: "wc -l <<< \"$1\"", argumentPlaceholder: "文本", isEnabled: false), "lines"),
            (item, "urlp")
        ]
        for (script, alias) in rows {
            try app.scriptStore.upsert(script)
            _ = try app.commandCoordinator.saveAlias(alias, for: .script(script.id.uuidString)).get()
        }
        app.reloadScriptCommands()
        let shortcut = LauncherActionShortcut(code: 35, modifiers: 6656, label: "⌃⌥⇧ P")
        PanelCommand.script(item.id).writeHotKey(shortcut, into: &app.preferences)
        var registrations = 0
        app.onPanelHotKeyChange = { _, _, _ in registrations += 1; return true }
        let conflict = app.shortcutCoordinator.applyPanelHotKey(.script(rows[0].0.id), code: shortcut.code,
                                                                 modifiers: shortcut.modifiers, label: shortcut.label)
        guard case .rejected = conflict, registrations == 0 else { fatalError("Conflict must precede registration") }
        app.onPanelHotKeyChange = nil
        let active = app.shortcutCoordinator.activePreferences
        precondition(HotKeyManager.bindings(in: active)[.panel(.script(item.id))] == shortcut)
        precondition(ShortcutCoordinator.conflictingTitle(in: active, for: .panel(.script(rows[0].0.id)),
                     code: shortcut.code, modifiers: shortcut.modifiers) != nil)
        var disabled = item
        disabled.isEnabled = false
        try app.scriptStore.upsert(disabled)
        app.reloadScriptCommands()
        precondition(HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.panel(.script(item.id))] == shortcut)
        try app.scriptStore.upsert(item)
        app.reloadScriptCommands()
        try backupChecks(app)
        app.settingsRouter.selectTab(.scriptCommands)
        precondition(SettingsSearchIndex.search("urlp", app: app).contains {
            $0.id == "script-" + item.id.uuidString && $0.iconAsset == "MingCute-brackets_angle"
        })
        app.editCommand("script-search")
        precondition(app.settingsRouter.selectedTab == .scriptCommands &&
                     app.settingsRouter.highlightTargetID == "command-script-search")
        app.settingsRouter.selectTab(.scriptCommands)
        let target = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"] ?? "build")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var pages: [NSBitmapImageRep] = [], editors: [[NSBitmapImageRep]] = [], launcher: [[NSBitmapImageRep]] = []
        var browsers: [[NSBitmapImageRep]] = []
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            precondition(app.settingsRouter.selectedTab == .scriptCommands)
            window.setContentSize(NSSize(width: SettingsWindow.initialSize.width, height: 800))
            pages.append(try await snapshot(window))
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
            let state = LauncherPresentationState()
            state.isPresented = true
            state.hasExpanded = true
            var forms: [NSBitmapImageRep] = []
            let samples: [(ScriptCommand?, Bool)] = [(nil, false), (item, false), (item, true)]
            for (original, trial) in samples {
                let form = ScriptForm(app: app, editing: original, direct: true)
                model.activeForm = .script(form)
                let view = LauncherView(model: model, presentation: state)
                    .frame(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
                    .background(SolidWindowPalette.settingsDialogBackground(scheme),
                                in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
                    .padding(16)
                if trial {
                    form.argument = "https://example.com/docs?lang=zh"
                    form.test()
                    for _ in 0..<100 where form.testing { try await Task.sleep(for: .milliseconds(50)) }
                    precondition(form.output?.contains("example.com") == true && !form.failed, form.output ?? "No trial output")
                }
                forms.append(try await render(view, scheme))
            }
            editors.append(forms)
            launcher.append(try await launcherChecks(app, item, scheme))
            let browser = try await browserChecks(app, item: item, scheme: scheme)
            checkInformationStripes(browser[1], scheme: scheme)
            browsers.append(browser)
        }
        try save(Array(zip(browsers[0], browsers[1])).map { [$0.0, $0.1] },
                 to: target.appending(path: "launcher-script-browser-light-dark@2x.png"))
        try save([pages], to: target.appending(path: "settings-script-commands-light-dark@2x.png"))
        try save([pages], to: target.appending(path: "settings-script-commands-with-scrh-light-dark@2x.png"))
        try save(Array(zip(editors[0], editors[1])).map { [$0.0, $0.1] },
                 to: target.appending(path: "launcher-script-form-light-dark@2x.png"))
        try await aliasChecks(app, target: target)
        precondition(Keychain.systemOperationCount == 0)
        try save(Array(zip(launcher[0], launcher[1])).map { [$0.0, $0.1] },
                 to: target.appending(path: "launcher-script-run-light-dark@2x.png"))
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("PASS Script Commands, alias, conflicts, backup, real launcher execution, preview copy payload and offscreen rendering, system Keychain operations=0")
    }

    static func backupChecks(_ app: AppModel) throws {
        let create = "script-create"
        guard let panel = PanelCommand.standalone.first(where: { $0.id == create }) else { fatalError("Create hotkey") }
        let shortcut = LauncherActionShortcut(code: 8, modifiers: 6656, label: "⌃⌥⇧ C")
        panel.writeHotKey(shortcut, into: &app.preferences)
        _ = try app.commandCoordinator.saveLauncherKeyword("newscriptcmd", for: create).get()
        precondition(HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.panel(panel)] == shortcut)
        precondition(SettingsSearchIndex.search("newscriptcmd", app: app).contains {
            $0.destination == .tab(.scriptCommands, highlightID: "command-script-create")
        })
        app.preferences.disabledSearchCommands.insert(create)
        precondition(HotKeyManager.bindings(in: app.shortcutCoordinator.activePreferences)[.panel(panel)] == nil)
        let commands = try ConfigurationBackupCodec.encode(ConfigurationBackupService.makeBackup(from: app), sections: [.commands])
        _ = try app.commandCoordinator.resetLauncherKeyword(for: create).get()
        app.preferences.disabledSearchCommands.remove(create)
        panel.writeHotKey(nil, into: &app.preferences)
        _ = try ConfigurationBackupService.applyImport(ConfigurationBackupCodec.decodeAndValidate(commands), mode: .replace, into: app)
        precondition(!app.isSearchCommandEnabled(create) && panel.hotKey(in: app.preferences) == shortcut)
        precondition(app.commandKeyword(create) == "newscriptcmd")
        app.preferences.disabledSearchCommands.remove(create)
        panel.writeHotKey(nil, into: &app.preferences)
        _ = try app.commandCoordinator.resetLauncherKeyword(for: create).get()
        let backup = ConfigurationBackupService.makeBackup(from: app)
        let data = try ConfigurationBackupCodec.encode(backup, sections: [.scriptCommands])
        let scripts = try ConfigurationBackupCodec.decodeAndValidate(data)
        precondition(scripts.availableSections == [.scriptCommands] && scripts.scriptCommands?.count == 4)
        let saved = app.scriptCommands
        let alias = app.preferences.scriptAliases
        var old = try JSONSerialization.jsonObject(with: ConfigurationBackupCodec.encode(backup)) as! [String: Any]
        old.removeValue(forKey: "scriptCommands")
        var prefs = old["preferences"] as! [String: Any]
        prefs.removeValue(forKey: "scriptAliases")
        prefs.removeValue(forKey: "scriptHotKeys")
        old["preferences"] = prefs
        let legacy = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: old))
        _ = try ConfigurationBackupService.applyImport(legacy, mode: .replace, into: app)
        precondition(app.scriptCommands == saved && app.preferences.scriptAliases == alias)
        let empty = try ConfigurationBackupCodec.encode(backup, sections: [.general])
        let unrelated = try JSONSerialization.jsonObject(with: empty) as! [String: Any]
        precondition(unrelated["scriptCommands"] == nil)
        let extra = ScriptCommand(title: "Temporary", script: "exit 0")
        try app.scriptStore.upsert(extra)
        app.reloadScriptCommands()
        _ = try ConfigurationBackupService.applyImport(scripts, mode: .merge, into: app)
        precondition(app.scriptCommands.count == 5)
        do {
            _ = try ConfigurationBackupService.applyImport(scripts, mode: .replace, into: app,
                                                           beforeCommit: { throw CocoaError(.fileWriteUnknown) })
            preconditionFailure("Expected rollback")
        } catch {
            let after = try app.scriptStore.all()
            precondition(after.count == 5)
        }
        _ = try ConfigurationBackupService.applyImport(scripts, mode: .replace, into: app)
        precondition(app.scriptCommands.count == 4 && app.preferences.scriptAliases == alias)
        try app.scriptStore.replaceAll(saved)
        app.reloadScriptCommands()
    }

    static func launcherChecks(_ app: AppModel, _ item: ScriptCommand, _ scheme: ColorScheme) async throws -> [NSBitmapImageRep] {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        presentation.maxShellHeight = 288
        model.isPresented = true
        model.query = "lines"
        precondition(model.results.contains { $0.target.kind == "script" && $0.title == "统计文本行数" })
        model.query = "解析网址"
        precondition(model.results.contains { $0.target.identifier == item.id.uuidString })
        model.query = "urlp"
        precondition(model.results.first?.target.identifier == item.id.uuidString)
        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: LauncherController(model: model),
                                               performWindowCommand: { _ in preconditionFailure() })
        let bare = checkCopy(model, row: model.results[0])
        precondition(bare == .command(.init(.script, item.id.uuidString)))
        let view = LauncherView(model: model, presentation: presentation)
            .frame(width: LauncherLayout.toolbarWidth, height: 288)
            .background(SolidWindowPalette.settingsDialogBackground(scheme), in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
            .padding(16)
        precondition(model.primaryLauncherAction?.actionIcon == .glyph(ScriptLauncherDomain.listGlyph))
        let search = try await render(view, scheme)
        model.execute(model.results[0], action: .open)
        precondition(model.scriptScope == item)
        model.inputText = "https://example.com/docs/intro?lang=zh"
        let input = try await render(view, scheme)
        var output: String?
        app.onScriptOutput = { presentation in
            guard case let .preview(title, text) = presentation, title == item.title else { fatalError("Wrong preview") }
            output = text
        }
        defer { app.onScriptOutput = nil }
        guard case .command(let linked) = checkCopy(model, row: model.results[0]),
              linked.query == model.inputText, linked.kind == .script else { fatalError("Argument deep link") }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let grants = CommandLinkGrants(defaults: defaults)
        var prompts = 0
        let denied = try await dispatcher.authorizedCommand(linked, grants: grants) { _, _, _ in
            prompts += 1
            return .alertFirstButtonReturn
        }
        precondition(denied == nil && prompts == 1)
        let approved = try await dispatcher.authorizedCommand(linked, grants: grants) { title, url, query in
            precondition(title.contains(item.title) && url == linked.url && query == model.inputText)
            prompts += 1
            return .alertSecondButtonReturn
        }
        precondition(approved != nil && prompts == 2 && grants.labels.isEmpty)
        if scheme == .light { model.execute(model.results[0], action: .open) }
        else { await approved?.run() }
        for _ in 0..<100 where output == nil { try await Task.sleep(for: .milliseconds(50)) }
        guard let output, output.contains("example.com"), output.contains("lang=zh") else { fatalError("launcher execution") }
        print(output)
        let state = PreviewChromeState(origin: .launcher)
        state.configure(title: item.title, text: output)
        precondition(state.canCopy && state.customCopyText == output)
        let preview = PreviewWindowChrome(title: item.title, chromeState: state, perform: { _ in }, close: {}) {
            PreviewPlainText(text: output, highlights: [], label: item.title)
        }
        .frame(width: LauncherLayout.toolbarWidth, height: 220)
        .background(SolidWindowPalette.settingsDialogBackground(scheme), in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
        .padding(16)
        let panel = try await render(preview, scheme)
        model.leaveCommand()
        model.query = "urlp hello $USER; echo INJECTED"
        precondition(model.scriptScope == item && model.scriptArgument == "hello $USER; echo INJECTED")
        model.leaveCommand()
        model.query = L10n.text("新建快捷脚本")
        guard let create = model.results.first(where: { $0.target.kind == "search-command" && $0.target.identifier == "script-create" }) else {
            fatalError("Missing create action")
        }
        model.selection = model.results.firstIndex(of: create)!
        precondition(model.primaryLauncherAction?.actionIcon == .command(.scriptCreate))
        let createRow = try await render(view, scheme)
        guard case .command(let editorLink) = checkCopy(model, row: create),
              let edit = await dispatcher.resolve(editorLink) else { fatalError("Missing editor deep link") }
        precondition(editorLink.url?.absoluteString == "asky://command/script-create")
        app.onOpenLauncherForm = { model.activeForm = $0 }
        var hidden = false
        model.onHide = { hidden = true }
        if scheme == .light { model.execute(create, action: .open) } else { await edit.run() }
        guard case .script(let form) = model.activeForm, form.direct == (scheme == .dark) else { fatalError("Create route") }
        model.closeForm()
        precondition(hidden == form.direct && model.activeForm == nil)
        app.onOpenLauncherForm = nil
        model.query = L10n.text("快捷脚本")
        guard let page = model.results.first(where: {
            $0.target.kind == SettingsPageCommands.resultKind && $0.target.identifier == SettingsTab.scriptCommands.rawValue
        }) else { fatalError("Missing settings result") }
        precondition(checkCopy(model, row: page) == .settings(tab: .scriptCommands))
        print("PASS ⇧⌘C + More, script / script?q / create / settings, external consent")
        return [createRow, search, input, panel]
    }

    static func aliasChecks(_ app: AppModel, target: URL) async throws {
        let script = ScriptCommand(title: "sa'da", script: "echo hello")
        let plain = ScriptCommand(title: "查看日期", script: "date")
        try app.scriptStore.replaceAll([script, plain])
        app.reloadScriptCommands()
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        model.isPresented = true
        model.setFilter(.scriptSearch, query: "")
        let browser = ScriptCommandBrowser(model: model)
        let id = script.id.uuidString
        let index = browser.rows.firstIndex { $0.id == id }!
        model.selection = index
        precondition(browser.rows.count == 2 && browser.rows.allSatisfy { $0.listSubtitle == nil })
        app.preferences.scriptAliases[id] = "  \n"
        precondition(browser.rows[index].listSubtitle == nil && !browser.metadata(script).contains { $0.source == "alias" })
        app.preferences.scriptAliases[id] = " sd "
        let snippet = Snippet(name: script.title, content: script.script, keyword: " sd ")
        precondition(snippet.listSubtitle == "sd" && browser.rows[index].listSubtitle == snippet.listSubtitle)
        precondition(browser.metadata(script).first { $0.source == "alias" }?.value == "sd")
        _ = try app.commandCoordinator.saveAlias(" a's'd'sa ", for: .script(id)).get()
        let editor = ScriptForm(app: app, editing: script, direct: false)
        precondition(editor.alias == "a's'd'sa")
        model.activeForm = .script(editor)
        editor.alias = " sd "
        editor.submit(model)
        precondition(model.activeForm == nil && app.preferences.scriptAliases[id] == "sd")
        precondition(browser.rows.first { $0.id == id }?.listSubtitle == "sd")
        let row = browser.metadata(script).first { $0.source == "alias" }
        precondition(row?.value == "sd" && row?.label == L10n.text("别名"))
        precondition(ScriptLauncherDomain().rootSearchResults(for: "sd", pinyinQuery: nil, in: model).first?.target.identifier == id)
        precondition(SettingsSearchIndex.search("sd", app: app).contains { $0.id == "script-" + id })
        precondition(ScriptForm(app: app, editing: app.scriptCommands.first { $0.id == script.id }, direct: true).alias == "sd")
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            app.preferences.appearance = scheme == .dark ? "dark" : "light"
            let view = LauncherView(model: model, presentation: state)
                .frame(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            let image = try await render(view, scheme)
            // Only the short title and icon precede the trailing alias in these rows.
            func hasSubtitle(_ row: Int) -> Bool {
                let y = Int(LauncherLayout.inputHeight + LauncherLayout.listTopPadding + CGFloat(row) * LauncherLayout.rowHeight)
                let background = image.colorAt(x: 400, y: 2 * (y + 20))!
                return (2 * (y + 8)..<2 * (y + 32)).contains { py in
                    (420..<516).contains { image.colorAt(x: $0, y: py) != background }
                }
            }
            precondition(hasSubtitle(index) && !hasSubtitle(1 - index))
            try save([[image]], to: target.appending(path: "scr-alias-\(scheme == .dark ? "dark" : "light")@2x.png"))
        }
    }

    static func checkCopy(_ model: LauncherModel, row: SearchResult) -> AskyURLRoute {
        model.selection = model.results.firstIndex(of: row)!
        var copied: [URL] = []
        model.onCopyCommandLink = { copied.append($0) }
        defer { model.onCopyCommandLink = nil }
        precondition(model.toggleActionsMenu() && model.isActionsMenuPresented)
        guard let action = model.filteredSecondaryActions.first(where: {
            if case .copyCommandLink = $0.kind { return true }
            return false
        }), let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
                                         timestamp: 0, windowNumber: 0, context: nil, characters: "C",
                                         charactersIgnoringModifiers: "C", isARepeat: false, keyCode: 8)
        else { fatalError("Missing copy action for \(row.target)") }
        model.performLauncherAction(action)
        precondition(model.handleActionKey(event))
        guard copied.count == 2, copied[0] == copied[1], case .success(let route) = AskyURLRoute.parse(copied[0])
        else { fatalError("Mismatched menu and keyboard links") }
        return route
    }

    static func render(_ view: some View, _ scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.displayScale, 2).environment(\.colorScheme, scheme))
        let size = NSSize(width: ceil(host.fittingSize.width), height: ceil(host.fittingSize.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return try await snapshot(window)
    }

    /// Sample the inset between the stripe edge and the labels in a 480 pt split browser.
    static func checkInformationStripes(_ image: NSBitmapImageRep, scheme: ColorScheme) {
        let scale = image.pixelsWide / Int(LauncherLayout.toolbarWidth)
        let samples = [279, 308, 337, 366].map { y in
            image.colorAt(x: 285 * scale, y: y * scale)!.usingColorSpace(.sRGB)!.brightnessComponent
        }
        let contrast = samples[1] - samples[0]
        precondition(samples[0] == samples[2] && samples[1] == samples[3] &&
                     (scheme == .dark ? contrast > 0 : contrast < 0), "Metadata stripes: \(samples)")
        print("PASS metadata stripes", scheme, samples)
    }

    static func bitmap(_ size: NSSize) -> NSBitmapImageRep {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = size
        return image
    }

    static func snapshot(_ window: NSWindow) async throws -> NSBitmapImageRep {
        try await Task.sleep(for: .milliseconds(220))
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive)
        let image = bitmap(view.bounds.size)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: image)
        }
        return image
    }

    static func save(_ rows: [[NSBitmapImageRep]], to url: URL) throws {
        let size = NSSize(width: rows[0].reduce(0) { $0 + $1.size.width }, height: rows.reduce(0) { $0 + $1[0].size.height })
        let result = bitmap(size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
        var y = size.height
        for row in rows {
            y -= row[0].size.height
            var x: CGFloat = 0
            for image in row {
                NSGraphicsContext.current!.cgContext.draw(image.cgImage!, in: CGRect(origin: CGPoint(x: x, y: y), size: image.size))
                x += image.size.width
            }
            precondition(x == size.width)
        }
        NSGraphicsContext.restoreGraphicsState()
        try result.representation(using: .png, properties: [:])!.write(to: url)
        print(url.lastPathComponent, result.pixelsWide, result.pixelsHigh)
    }
}

extension ScriptCommandsRegression {
    private enum Trigger { case root, browser, hotKey, link }

    private static func desktopHUDChecks(_ app: AppModel) async throws {
        let saved = app.scriptCommands
        let hud = WindowRoomHUD.shared
        let panel = hud.toastWindow
        let board = NSPasteboard.withUniqueName()
        let copy = app.scriptResultCopier
        let glass = SurfaceCompatibility.state.liquidGlassEnabled
        let appearance = NSApp.appearance
        defer {
            hud.dismiss()
            panel.appearance = nil
            NSApp.appearance = appearance
            SurfaceCompatibility.state.liquidGlassEnabled = glass
            app.scriptResultCopier = copy
            board.releaseGlobally()
        }
        app.scriptResultCopier = { text in
            board.clearContents()
            return board.setString(text, forType: .string)
        }
        let history = app.store.scriptRunHistory
        try await history.clear()
        let title = "每日构建检查"
        let running = StatusToast(message: L10n.format("正在运行：%@", title), kind: .loading)
        let success = StatusToast(message: "已执行", kind: .success)
        let copied = StatusToast(message: L10n.text("复制成功"), kind: .success)
        let error = StatusToast(message: L10n.format("脚本退出码 %d", 2) + ": 连接超时", kind: .error,
                                actionTitle: L10n.text("查看详情"))
        var captures: [[NSBitmapImageRep]] = []
        func checkPanel() {
            precondition(panel.ignoresMouseEvents, "Unordered HUD must pass through until the pointer enters the action")
            precondition(panel.styleMask.contains(.nonactivatingPanel))
            precondition(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isKeyWindow && !panel.isVisible)
            precondition(!NSApp.isActive && NSApp.activationPolicy() == .prohibited)
        }
        func wait(_ ready: () -> Bool, line: Int = #line) async throws {
            for _ in 0..<1000 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            fatalError("Desktop HUD timeout at \(line)")
        }
        func run(_ trigger: Trigger, _ mode: ScriptCommand.OutputMode, fast: Bool = false, fails: Bool = false,
                 capture: ColorScheme? = nil) async throws {
            hud.dismiss()
            let count = hud.loadingCount
            let body = fails ? "echo trace; echo 连接超时 >&2; exit 2" : "printf 已执行"
            let script = ScriptCommand(title: title, script: "sleep " + (fast ? "0.015" : "0.38") + "; " + body,
                                       interpreter: .sh, outputMode: mode)
            try app.scriptStore.replaceAll([script])
            app.reloadScriptCommands()
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                      clipboardTextProvider: { "" })
            let controller = LauncherController(model: model)
            let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: controller,
                                                   performWindowCommand: { _ in preconditionFailure() })
            var clock = Date()
            controller.nowProvider = { clock }
            var hidden: Double?
            var preview: ScriptPresentation?
            if mode == .previewPanel && !fails {
                app.onScriptOutput = { output in
                    precondition(hud.current == nil)
                    preview = output
                }
            }
            defer {
                app.onScriptOutput = nil
                model.onHidePreservingState = nil
                controller.discardSuspendedSession()
            }
            let fromLauncher = trigger == .root || trigger == .browser
            if fromLauncher {
                model.isPresented = true
                model.setFilter(trigger == .root ? .all : .scriptSearch, query: title)
                model.selection = model.results.firstIndex { $0.target.identifier == script.id.uuidString }!
            }
            var link: CommandLinkDispatcher.Command?
            if trigger == .link {
                link = try await dispatcher.authorizedCommand(.init(.script, script.id.uuidString),
                                                             grants: app.commandLinkGrants) { _, _, _ in .alertSecondButtonReturn }
                precondition(link != nil)
            }
            let start = ContinuousClock.now
            func ms() -> Double { start.duration(to: .now) / .milliseconds(1) }
            model.onHidePreservingState = {
                precondition(hidden == nil)
                hidden = ms()
                controller.endSearchSession(preservingState: true)
            }
            switch trigger {
            case .root, .browser:
                let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
                precondition(model.handleActionKey(enter))
                precondition((hidden ?? .infinity) < 30 && !model.isPresented)
            case .hotKey:
                for _ in 0..<3 { model.runScriptHotKey(script.id) { preconditionFailure() } }
            case .link:
                Task { await link?.run() }
                try await wait { !app.desktopScripts.isEmpty }
            }
            precondition(app.desktopScripts.count == 1 && hud.current == nil && !model.scriptActivity.running)
            var loading: Double?
            var surface: NSView?
            var loadingFrame: CGRect?
            if !fast {
                try await wait { hud.current == running }
                loading = ms()
                precondition(loading! > 180 && !app.desktopScripts.isEmpty)
                checkPanel()
                surface = panel.contentView!
                loadingFrame = panel.frame
                ToastActionRegression.checkSingleLine(panel.frame.size, context: "Script loading")
                if !WindowSurface.usesNativeGlass {
                    precondition(surface is LegacySurfaceContainerView)
                    precondition(descendants(NSVisualEffectView.self, in: surface!).contains { $0.blendingMode == .behindWindow })
                }
                if let capture, !fails {
                    try await Task.sleep(for: .milliseconds(55))
                    precondition(hud.current == running)
                    captures.append([hudSnapshot(panel, capture)])
                }
            }
            try await wait { app.desktopScripts.isEmpty }
            let finished = ms()
            checkPanel()
            let expected = fails ? error : mode == .clipboard ? copied : mode == .silentToast ? success : nil
            precondition(hud.loadingCount - count == (fast ? 0 : 1) && hud.current == expected)
            if let expected {
                ToastActionRegression.checkSingleLine(panel.frame.size, context: "Script \(expected.kind)")
                if let loadingFrame {
                    precondition(panel === hud.toastWindow && panel.contentView === surface)
                    precondition(panel.frame.height == loadingFrame.height && panel.frame.minY == loadingFrame.minY,
                                 "Script HUD jumped from \(loadingFrame) to \(panel.frame)")
                }
            }
            if mode == .clipboard && !fails { precondition(board.string(forType: .string) == success.message) }
            if mode == .previewPanel && !fails { precondition(preview == .preview(title: title, text: success.message)) }
            if let capture {
                try await Task.sleep(for: .milliseconds(80))
                captures.append([hudSnapshot(panel, capture)])
            }
            let disk = try await ScriptRunHistoryStore(root: app.store.root).records()
            let memory = try await history.records()
            precondition(memory == disk && disk.first?.scriptID == script.id && disk.filter { $0.scriptID == script.id }.count == 1)
            let record = disk[0]
            precondition(record.output == (fails ? "trace\n连接超时\n" : success.message) && record.exitCode == (fails ? 2 : 0))
            precondition(fast ? record.durationMs <= 180 : record.durationMs >= 380)
            if trigger == .browser {
                clock.addTimeInterval(299)
                controller.expireSuspendedSessionIfNeeded()
                model.prepareForPresentation(resuming: true)
                precondition(model.filter == .scriptSearch && model.inputText == title && model.selectedScript == script)
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                    windowNumber: 0, context: nil, characters: "h", charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4)!
                precondition(model.handleActionKey(key) && model.filter == .scriptHistory)
            } else {
                model.enterLauncherFilter(.scriptHistory, directly: true)
            }
            let observer = Task { await model.observeScriptHistory() }
            defer { observer.cancel() }
            try await wait { model.scriptHistoryRows.first == record }
            print("HUD", trigger, mode, "exit", record.exitCode, "hide", hidden ?? -1, "loading", loading ?? -1,
                  "process", record.durationMs, "result", finished, "loadingCount", hud.loadingCount - count)
        }

        try await run(.root, .silentToast, fast: true)
        try await run(.root, .silent, fast: true, fails: true)
        try await run(.root, .silentToast)
        try await run(.browser, .silentToast)
        try await run(.browser, .silent)
        try await run(.browser, .clipboard, fails: true)
        try await run(.browser, .silentToast, fails: true)
        try await run(.browser, .previewPanel)
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            panel.appearance = NSApp.appearance
            SurfaceCompatibility.state.liquidGlassEnabled = false
            try await run(.browser, .clipboard, capture: scheme)
            try await run(.browser, .previewPanel, fails: true, capture: scheme)
        }
        SurfaceCompatibility.state.liquidGlassEnabled = true
        try await run(.hotKey, .silentToast)
        try await run(.link, .silent, fails: true)
        // Opening history while a command runs must subscribe to the eventual result.
        // A newer unrelated HUD must survive the silent command finishing.
        let silent = ScriptCommand(title: title, script: "sleep 0.38; echo live", interpreter: .sh, outputMode: .silent)
        try app.scriptStore.upsert(silent)
        app.reloadScriptCommands()
        let live = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        live.runScriptHotKey(silent.id) { preconditionFailure() }
        try await wait { hud.current == running }
        live.enterLauncherFilter(.scriptHistory, directly: true)
        let subscription = Task { await live.observeScriptHistory() }
        defer { subscription.cancel() }
        try await wait { !live.scriptHistoryRows.isEmpty }
        precondition(live.scriptHistoryRows.first?.scriptID != silent.id)
        hud.show(copied.message)
        try await wait { live.scriptHistoryRows.first?.scriptID == silent.id && app.desktopScripts.isEmpty }
        precondition(live.scriptHistoryRows.first?.output == "live\n" && hud.current == copied)
        let owner = UUID()
        hud.showLoading(title, token: owner)
        try await Task.sleep(for: .milliseconds(2700))
        precondition(hud.current?.kind == .loading)
        hud.dismissLoading(token: UUID())
        precondition(hud.current?.kind == .loading)
        hud.show(success.message, duration: .milliseconds(80))
        hud.dismissLoading(token: owner)
        precondition(hud.current == success)
        try await wait { hud.current == nil }
        let target = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"] ?? "build")
        try save(captures, to: target.appending(path: "script-hud-states-light-dark@2x.png"))
        try await linkedHistoryChecks(app, target: target)
        try await historyEscapeChecks(app)
        try app.scriptStore.replaceAll(saved)
        app.reloadScriptCommands()
        print("PASS desktop script HUD, ownership, retention, history, Keychain", Keychain.systemOperationCount)
    }

    private static func historyEscapeChecks(_ app: AppModel) async throws {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
        let existing = Set(NSApp.windows)
        let controller = LauncherController(model: model)
        controller.suppressAutoDismiss = true
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && !existing.contains($0) }) as? LauncherPanel
        else { throw CocoaError(.coderValueNotFound) }
        // Keep real NSWindow visibility and orderOut semantics without taking focus or showing pixels.
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.level = .normal
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: state))
        panel.contentView = host
        let hud = WindowRoomHUD.shared
        app.onOpenScriptHistory = { id in
            guard let id else { preconditionFailure() }
            precondition(hud.current == nil)
            panel.setFrame(NSRect(x: -100_000, y: -100_000, width: LauncherLayout.toolbarWidth,
                                  height: LauncherLayout.expandedHeight), display: false)
            panel.orderBack(nil)
            model.isPresented = true
            controller.openScriptRunHistory(selecting: id)
        }
        defer {
            app.onOpenScriptHistory = nil
            controller.hide()
            panel.close()
        }
        func escape() {
            panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
            host.layoutSubtreeIfNeeded()
        }
        let history = app.store.scriptRunHistory
        let failure = ScriptCommand(title: "Failure", script: "exit 2", interpreter: .sh)
        enum Exit { case escape, filtered, back }
        for route in [Exit.escape, .filtered, .back] {
            precondition(app.runScript(failure))
            for _ in 0..<500 where !app.desktopScripts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            let record = try await history.records()[0]
            precondition(record.scriptID == failure.id && record.exitCode == 2)
            try await history.append(ScriptRunRecord(command: ScriptCommand(title: "Newer", script: "true"),
                argument: nil, exitCode: 0, errorMessage: nil, durationMs: 1, startedAt: Date(), output: "done"))
            try await click("settings-toast-action", in: hud.toastWindow.contentView!)
            for _ in 0..<250 where model.selectedRun != record { try await Task.sleep(for: .milliseconds(10)) }
            precondition(controller.isVisible && panel.isVisible && !panel.isKeyWindow && !NSApp.isActive)
            precondition(model.filter == .scriptHistory && model.inputText.isEmpty && model.selectedRun == record)
            guard let field = model.typeMenu.mainField, panel.makeFirstResponder(field),
                  let editor = field.currentEditor() as? NSTextView else { throw CocoaError(.coderValueNotFound) }
            if route == .filtered {
                editor.insertText("Failure", replacementRange: NSRange(location: 0, length: 0))
                precondition(model.inputText == "Failure")
                escape()
                precondition(controller.isVisible && model.filter == .scriptHistory && model.inputText.isEmpty)
            }
            if route == .back {
                guard let back = element("launcher-back", in: host) else { throw CocoaError(.coderValueNotFound) }
                _ = back.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            } else {
                escape()
            }
            host.layoutSubtreeIfNeeded()
            precondition(controller.isVisible && panel.isVisible && model.isPresented && !model.hasScope)
            precondition(model.filter == .all && model.inputText.isEmpty && model.scriptHistoryTarget == nil)
            guard let root = model.typeMenu.mainField?.currentEditor() as? NSTextView,
                  panel.firstResponder === root, root.string.isEmpty else { throw CocoaError(.coderValueNotFound) }
            if route == .filtered {
                root.insertText("ready", replacementRange: NSRange(location: 0, length: 0))
                precondition(model.inputText == "ready")
                escape()
                precondition(controller.isVisible && model.inputText.isEmpty)
                // A fresh link into an already open ⌘H page must discard its old script-list parent.
                model.enterLauncherFilter(.scriptSearch, directly: true, query: "saved")
                model.performScriptOperation(.history)
                precondition(model.scriptHistoryReturn?.query == "saved")
                for _ in 0..<250 where model.scriptHistoryRecords.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                precondition(model.scriptHistoryRecords.contains(record))
                let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: controller,
                                                       performWindowCommand: { _ in preconditionFailure() })
                guard let link = await dispatcher.resolve(.init(.command, "script-history", query: "Failure"))
                else { throw CocoaError(.coderValueNotFound) }
                await link.run()
                precondition(model.filter == .scriptHistory && model.inputText == "Failure" && model.selectedRun == record)
                escape()
                precondition(model.filter == .scriptHistory && model.inputText.isEmpty)
                escape()
                precondition(controller.isVisible && !model.hasScope && model.inputText.isEmpty)
            }
            escape()
            precondition(!controller.isVisible && !panel.isVisible && !NSApp.isActive)
            print("PASS HUD → scrh", record.id, route, "→ focused empty Launcher → Escape hides")
        }
    }

    /// Capture the real offscreen panel content at 2×, then place it on a neutral desktop backdrop.
    private static func hudSnapshot(_ panel: NSPanel, _ scheme: ColorScheme) -> NSBitmapImageRep {
        let view = panel.contentView!
        view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
        func prepareLayer(_ layer: CALayer) {
            // Redraw the label and surface at 2× without invalidating cached symbol images.
            if layer.bounds.width > 36 {
                layer.contentsScale = 2
                layer.setNeedsDisplay()
            }
            layer.sublayers?.forEach(prepareLayer)
        }
        if let layer = view.layer {
            prepareLayer(layer)
            view.displayIfNeeded()
            CATransaction.flush()
        }
        let pill = bitmap(view.bounds.size)
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: pill)
        }
        let canvas = bitmap(NSSize(width: 390, height: 116))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        let context = NSGraphicsContext.current!.cgContext
        context.setFillColor(NSColor(srgbRed: scheme == .dark ? 0.11 : 0.91, green: scheme == .dark ? 0.12 : 0.93,
                                     blue: scheme == .dark ? 0.15 : 0.96, alpha: 1).cgColor)
        context.fill(NSRect(origin: .zero, size: canvas.size))
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 14,
                          color: NSColor.black.withAlphaComponent(scheme == .dark ? 0.38 : 0.15).cgColor)
        context.draw(pill.cgImage!, in: NSRect(x: (canvas.size.width - pill.size.width) / 2,
            y: (canvas.size.height - pill.size.height) / 2, width: pill.size.width, height: pill.size.height))
        return canvas
    }
}
