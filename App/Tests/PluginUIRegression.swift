import AppKit
import Contracts
import DirectActions
import LocalStore
import SwiftUI
import ToolService

@main @MainActor
struct PluginUIRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            do {
                try await check()
                precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                print("Plugin UI integration passed, isActive=false Keychain.systemOperationCount=0")
                exit(0)
            } catch { print("Plugin UI integration failed", error); exit(1) }
        }
        NSApp.run()
    }

    static func wait(_ model: LauncherModel, _ condition: () -> Bool, line: Int = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Timeout at", line, model.status ?? "", model.results.map(\.title))
        throw CocoaError(.coderReadCorrupt)
    }

    static func check() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        checkSystemActionDrafts()
        try await checkFormControls()
        try await checkEditorScrolling()
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        try await checkSessionRecovery(app, model: model, root: root)
        try await checkStudio(app, model: model)
        let manager = app.tools.plugins
        for id in ["symbols", "bookmarks"] {
            let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appending(path: "examples/plugins/\(id)/build/package")
            try await manager.install(localDirectory: url.path)
            await manager.setEnabled(id, true)
        }
        model.rebuildProviders()
        try await wait(model, { model.pluginCommands.count == 2 })
        model.query = "sym Command"
        try await wait(model, { model.pluginUI?.rows.first?.id == "command" && model.results.count == 1 })
        model.reset()
        model.query = "fav "
        try await wait(model, { model.pluginUI?.page?.type == "list" })
        guard let session = model.pluginUI else { throw CocoaError(.coderReadCorrupt) }
        model.submit(.executeSelection)
        try await wait(model, { session.page?.type == "form" })
        model.submit(.executeSelection)
        precondition(session.validation != nil)
        guard let name = session.page?.inputs.first(where: { $0.id == "name" }),
              let url = session.page?.inputs.first(where: { $0.id == "url" }) else { throw CocoaError(.coderReadCorrupt) }
        precondition(session.focusedField == "name")
        session.change(name, to: "T")
        session.change(name, to: "Te")
        session.change(name, to: "Test")
        session.change(url, to: "invalid")
        try await wait(model, { !session.busy && session.page?.fields?.first?.children?.last?.children?.first?.text == "Test\ninvalid" })
        model.submit(.executeSelection)
        try await wait(model, { session.validation != nil && session.focusedField == "url" })
        session.values["category"] = "Design"
        session.change(url, to: "https://example.com")
        model.submit(.executeSelection)
        try await wait(model, { model.results.first?.title == "Test" })
        precondition(session.rows.first?.metadata?.first?.value == "Design")
        precondition(model.toggleActionsMenu())
        model.closeActionsMenu()
        for scheme in [ColorScheme.light, .dark] {
            let view = PluginContentView(model: model, session: session, page: session.page!)
                .frame(width: 760, height: 420).background(scheme == .light ? Color.white : Color(white: 0.13)).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderReadCorrupt) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/plugin-ui-\(scheme).png"))
        }
        model.inputText = "none"
        model.inputText = "Tes"
        try await wait(model, { !session.busy && session.rows.count == 1 && session.page?.query == "Tes" })
        session.invoke(2)
        try await wait(model, { session.page?.type == "form" && session.values["name"] == "Test" })
        model.leaveCommand()
        try await wait(model, { session.page?.type == "list" && model.inputText == "Tes" })
        model.reset()
        model.rebuildProviders()
        try await wait(model, { model.pluginCommands.contains { $0.command.indexedID != nil } })
        guard let indexed = model.pluginCommands.first(where: { $0.command.indexedID != nil }) else { throw CocoaError(.coderReadCorrupt) }
        precondition(indexed.command.title == "Test")
        model.query = "Test"
        try await wait(model, { model.results.contains { $0.target.identifier == indexed.id } })
        let row = model.results.first { $0.target.identifier == indexed.id }!
        precondition(model.commandLink(for: row)?.url != nil)
        model.execute(row, action: .open)
        try await wait(model, { model.pluginUI?.rows.first?.id == indexed.command.indexedID && model.pluginUI?.rows.count == 1 })
        app.preferences.pluginHotKeys[indexed.id] = LauncherActionShortcut(code: 7, modifiers: 768, label: "⇧⌘ X")
        let prefs = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(prefs.pluginHotKeys[indexed.id]?.code == 7)
        let indexedSettings = await manager.installed()
        precondition(SettingsSearchIndex.search("Test", app: app, plugins: indexedSettings).contains { $0.title == "Test" })
        await manager.setEnabled("bookmarks", false)
        model.rebuildProviders()
        try await wait(model, { model.pluginUI == nil })
        let plugins = await manager.installed()
        precondition(SettingsSearchIndex.search("显示网址", app: app, plugins: plugins).contains { $0.id == "plugin-bookmarks" })
        let bookmarks = plugins.first { $0.id == "bookmarks" }!
        let router = app.settingsRouter
        let field = SettingsSearchIndex.search("显示网址", app: app, plugins: plugins)
            .first { $0.id == "plugin-field/bookmarks/show_url" }!
        router.navigate(to: field.destination)
        precondition(router.selectedPlugin?.id == bookmarks.id && router.highlightTargetID == field.id)
        router.selectTab(.extensions)
        precondition(router.selectedPlugin == nil)
        try await manager.updateSettings(for: bookmarks, changes: ["$keyword.main": "links"])
        try await manager.updateSettings(for: bookmarks, changes: ["show_url": false])
        let updated = await manager.installed()
        let command = SettingsSearchIndex.search("links", app: app, plugins: updated)
            .first { $0.id == "plugin-field/bookmarks/cmd-main" }!
        router.navigate(to: command.destination)
        precondition(router.selectedPlugin?.id == bookmarks.id && router.highlightTargetID == command.id)
        precondition(updated.first { $0.id == bookmarks.id }?.configuration["show_url"]?.boolValue == false)
        router.selectTab(.general)
        let counter = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "examples/plugins/counter/build/package")
        try await manager.install(localDirectory: counter.path)
        await manager.setEnabled("counter", true)
        let installed = await manager.installed()
        precondition(PluginBackground.scheduled(installed).isEmpty)
        guard let increment = await manager.launcherCommands().first(where: { $0.id == "counter/increment" })
        else { throw CocoaError(.coderReadCorrupt) }
        let message = try await PluginUISession(increment, model: model).runHeadless()
        precondition(message == "1")
        try await manager.configure("counter", values: ["$background.count":true])
        let timers = PluginBackground.scheduled(await manager.installed())
        precondition(timers.count == 1 && timers.first?.command.interval == 60)
        let title = try await PluginUISession(timers[0], model: model).runHeadless(background: true)
        precondition(title == "1")
        await manager.setEnabled("counter", false)
        let remaining = await manager.installed()
        precondition(PluginBackground.scheduled(remaining).isEmpty)
        try await checkSnippets(app: app, model: model, root: root)
        precondition(NSApp.windows.allSatisfy { !$0.isVisible })
    }

    private final class CancelDialog: AppDialogPresenting {
        var calls = 0
        func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
            precondition(owner == nil)
            calls += 1
            return .alertSecondButtonReturn
        }
        func dismiss(_ alert: NSAlert) {}
    }

    static func checkSessionRecovery(_ app: AppModel, model: LauncherModel, root: URL) async throws {
        let manager = app.tools.plugins
        let folder = root.appending(path: "session")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: JSONValue = ["apiVersion":4, "id":"session", "name":"Session", "version":"1",
            "entry":"main.js", "tools":[], "commands":[
                ["name":"view", "mode":"view", "title":"Session", "tool":"ui"],
                ["name":"loop", "mode":"no-view", "title":"Loop", "tool":"ui"]]]
        try manifest.canonicalData().write(to: folder.appending(path: "asky-plugin.json"))
        let program = """
        let state, first = true;
        function askyRender(input) {
          const event = JSON.parse(input);
          if (event.command === "loop") { while(true) {} }
          state ??= event.state;
          if (first && !state.saved) { first = false; throw Error("session-once"); }
          if (event.type === "action") state.saved = "saved";
          return JSON.stringify({type:"form", text:state.saved ?? "initial", title:event.type,
              fields:[{type:"text", id:"required", label:"Required", required:true}],
              actions:[{type:"copy", value:"unused", title:"Copy", confirm:"Confirm"}],
              query:event.query, state, toast:event.type === "action" ? "queued" : undefined});
        }
        """
        try Data(program.utf8).write(to: folder.appending(path: "main.js"))
        try await manager.install(localDirectory: folder.path)
        await manager.setEnabled("session", true)
        model.rebuildProviders()
        try await wait(model, { model.pluginCommands.count == 2 })
        guard let view = model.pluginCommands.first(where: { $0.id == "session/view" }),
              let loop = model.pluginCommands.first(where: { $0.id == "session/loop" }) else { throw CocoaError(.coderReadCorrupt) }
        model.enterPlugin(view, text: "")
        try await wait(model, { model.status?.contains("session-once") == true })
        guard let session = model.pluginUI else { throw CocoaError(.coderReadCorrupt) }
        session.send("search")
        try await wait(model, { session.page?.text == "initial" })
        let dialogs = CancelDialog()
        let previous = AppDialog.presenter
        AppDialog.presenter = dialogs
        defer { AppDialog.presenter = previous }
        session.invoke(0)
        session.invoke(0)
        try await wait(model, { dialogs.calls > 0 })
        precondition(dialogs.calls == 1 && session.validation == nil)
        session.send("action")
        model.pluginText = "latest"
        session.send("search")
        try await wait(model, { !session.busy && session.page?.query == "latest" })
        precondition(model.toast?.message == "queued")
        session.connection?.invalidate()
        try await wait(model, { session.connection == nil })
        session.send("search")
        session.send("back")
        try await wait(model, { !session.busy && session.page?.title == "back" })
        precondition(session.page?.text == "saved")
        let headless = PluginUISession(loop, model: model)
        let work = Task { try await headless.runHeadless() }
        try await wait(model, { headless.connection != nil })
        let start = ContinuousClock.now
        work.cancel()
        do { _ = try await work.value; throw CocoaError(.coderReadCorrupt) } catch is CancellationError {}
        precondition(start.duration(to: .now) < .seconds(1) && headless.connection == nil)
        model.reset()
        try await manager.uninstall("session")
        print("Queued action, idle XPC invalidation, saved state, back and headless cancellation passed")
    }

    static func checkStudio(_ app: AppModel, model: LauncherModel) async throws {
        let manager = app.tools.plugins
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "examples/plugins/studio/build/package")
        try await manager.install(localDirectory: path.path)
        await manager.setEnabled("studio", true)
        try await wait(model, { app.uiPlugins.first(where: { $0.id == "studio" })?.enabled == true })
        guard let plugin = app.uiPlugins.first(where: { $0.id == "studio" }),
              let list = plugin.manifest.settingsList else { throw CocoaError(.coderReadCorrupt) }
        let first = try await manager.settingsItem(for: plugin, id: "shoot1")
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        app.settingsRouter.navigate(to: .pluginSettings(id: plugin.id, title: plugin.manifest.name))
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(SettingsWindow.initialSize)
        let content = window.contentView!
        try await wait(model, {
            content.layoutSubtreeIfNeeded()
            return views(content).compactMap { $0 as? SettingsMoreMenuAnchorView }.contains {
                $0.itemTitles == [L10n.text("编辑"), L10n.text("停用", table: .launcher), L10n.text("删除")]
            }
        })
        precondition(!window.isVisible && !window.isKeyWindow)
        let available = plugin.availableCommands.count
        func toggleRecord(_ title: String, count: Int) async throws {
            let anchor = views(content).compactMap { $0 as? SettingsMoreMenuAnchorView }
                .first { $0.itemTitles.contains(title) }!
            anchor.openMenu()
            let menu = SettingsMoreMenuPresenter.shared.activeOverlay!.model
            menu.onInvoke(menu.entries.first { $0.title == title }!.id)
            try await wait(model, {
                content.layoutSubtreeIfNeeded()
                return app.uiPlugins.first(where: { $0.id == plugin.id })?.availableCommands.count == count
            })
            try await Task.sleep(for: .milliseconds(300))
        }
        try await toggleRecord(L10n.text("停用", table: .launcher), count: available - 1)
        try await toggleRecord(L10n.text("启用"), count: available)
        precondition(!window.isVisible && !window.isKeyWindow)
        // Exercise the Settings search handoff without ordering either window.
        let link = Quicklink(name: "Example", template: "https://example.com")
        app.preferences.quicklinks = [link]
        app.onOpenLauncherForm = { [weak model] form in model?.activeForm = form }
        app.settingsRouter.navigate(to: .commands(tab: .quicklinks, editQuicklinkID: link.id))
        try await wait(model, {
            content.layoutSubtreeIfNeeded()
            return model.activeForm != nil
        })
        guard case .quicklink(let draft) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        precondition(draft.direct && draft.id == link.id && !views(content).contains { $0 is SettingsDialogOverlay })
        precondition(!window.isVisible && !window.isKeyWindow && !NSApp.isActive)
        model.closeForm()
        app.onOpenLauncherForm = nil
        app.preferences.quicklinks = []
        app.settingsRouter.selectTab(.general)
        DSDialogActionView.isProbing = true
        defer { DSDialogActionView.isProbing = false }
        for scheme in [ColorScheme.light, .dark] {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
                                styleMask: .borderless, backing: .buffered, defer: true)
            panel.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            let host = NSView(frame: panel.contentView!.bounds)
            panel.contentView = host
            func render<V: View>(_ name: String, _ view: V) async throws -> SettingsDialogOverlay {
                host.subviews.forEach { $0.removeFromSuperview() }
                let dialog = SettingsDialogOverlay(content: AnyView(view.environment(\.colorScheme, scheme)))
                dialog.frame = host.bounds
                host.addSubview(dialog)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(180))
                host.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !panel.isKeyWindow && !NSApp.isActive)
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: "build/studio-\(name)-\(scheme).png"))
                return dialog
            }
            let editor = PluginConfigurationEditor(plugin: plugin, manager: manager, saved: {}, close: {})
            let probe = DSActionProbe()
            let overlay = try await render("config", editor.environment(\.dsActionProbe, probe))
            let controls = views(overlay)
            let actions = controls.compactMap { $0 as? DSDialogActionView }
            precondition(actions.count == 2 && Set(actions.map(\.submit)) == [false, true])
            precondition(actions.allSatisfy { $0.action != nil && !$0.title.isEmpty })
            precondition(overlay.initialFocusControl is NSTextField)
            precondition(probe.actions.keys.filter { $0.hasPrefix("switch:") }.count == 1)
            precondition(controls.compactMap { $0 as? DSDialogActionView }.first { $0.submit }?.action != nil)
            for original in [nil, first] {
                let form = PluginItemForm(plugin: plugin, list: list, original: original)
                precondition(form.canSave == (original != nil))
                let view = PluginItemEditor(model: model, form: form)
                    .frame(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
                    .background(scheme == .light ? Color.white : Color(white: 0.13))
                    .environment(\.colorScheme, scheme)
                let surface = NSHostingView(rootView: view)
                panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
                panel.contentView = surface
                surface.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                surface.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive)
                precondition(!views(surface).contains { $0 is NSSwitch || $0 is SettingsDialogOverlay })
                let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
                surface.cacheDisplay(in: surface.bounds, to: bitmap)
                let name = original == nil ? "create" : "edit"
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: "build/studio-\(name)-\(scheme).png"))
                guard let toggle = form.nodes.first(where: { $0.type == "toggle" }) else { throw CocoaError(.coderValueNotFound) }
                form.binding(toggle).wrappedValue = "false"
                precondition(form.values["details"]?.boolValue == false && !form.nodes.contains { $0.id == "notes" })
                form.binding(toggle).wrappedValue = "true"
                precondition(form.nodes.contains { $0.id == "notes" })
            }
            panel.contentView = nil
        }
        let command = await manager.launcherCommands().first { $0.command.indexedID == "shoot1" }
        guard let command else { throw CocoaError(.coderReadCorrupt) }
        model.rebuildProviders()
        try await wait(model, { model.pluginCommands.contains(command) })
        model.query = command.command.title
        try await wait(model, { model.results.contains { $0.target.identifier == command.id } })
        model.selection = model.results.firstIndex { $0.target.identifier == command.id }!
        guard let edit = model.secondaryActions.first(where: { $0.title == list.editTitle }),
              let create = model.secondaryActions.first(where: { $0.title == list.createTitle }) else {
            throw CocoaError(.coderValueNotFound)
        }
        model.performLauncherAction(create)
        guard case .pluginItem(let new) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        precondition(!new.canSave)
        new.values["title"] = .string("Studio test")
        new.values["subtitle"] = .string("Office")
        precondition(new.canSave)
        new.submit(model)
        try await wait(model, { model.activeForm == nil })
        let commands = await manager.launcherCommands()
        guard let createdID = commands.first(where: { $0.command.title == "Studio test" })?.command.indexedID else {
            throw CocoaError(.coderValueNotFound)
        }
        let created = try await manager.settingsItem(for: plugin, id: createdID)
        try await manager.updateSettingsItem(for: plugin, original: created, values: nil)
        let afterDelete = await manager.launcherCommands()
        precondition(!afterDelete.contains { $0.command.indexedID == createdID })
        model.rebuildProviders()
        try await wait(model, { model.results.contains { $0.target.identifier == command.id } })
        model.selection = model.results.firstIndex { $0.target.identifier == command.id }!
        model.performLauncherAction(edit)
        try await wait(model, { model.activeForm != nil })
        guard case .pluginItem(let existing) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        precondition(existing.original == first && existing.canSave)
        existing.values["subtitle"] = .string("Updated")
        existing.submit(model)
        try await wait(model, { model.activeForm == nil })
        let updated = try await manager.settingsItem(for: plugin, id: "shoot1")
        precondition(updated["subtitle"]?.stringValue == "Updated" && updated["legacy"] == first["legacy"])
        let refreshed = await manager.launcherCommands().first { $0.command.indexedID == "shoot1" }!
        model.enterPlugin(refreshed, text: "")
        try await wait(model, { model.pluginUI?.page?.type == "detail" })
        precondition(model.pluginUI?.page?.title == first["title"]?.stringValue)
        model.reset()
        try await manager.uninstall(plugin.id)
    }

    static func checkSystemActionDrafts() {
        let volume = SystemActionCatalog.action(for: .volumeUp)
        var preferences = SettingsPreferences()
        var draft = SystemActionConfigDraft(action: volume, preferences: preferences)
        let old = preferences.systemActionVolumeStep
        draft.volumeStep = 25
        precondition(old == preferences.systemActionVolumeStep)
        preferences.systemActionExcludedApps.insert("keep")
        draft.apply(to: &preferences, for: volume)
        precondition(preferences.systemActionVolumeStep == 25 && preferences.systemActionExcludedApps == ["keep"])
        let eject = SystemActionCatalog.action(for: .ejectDisks)
        draft = SystemActionConfigDraft(action: eject, preferences: preferences)
        draft.confirmation = !eject.needsConfirmation
        draft.ejectScope = .diskImagesOnly
        draft.apply(to: &preferences, for: eject)
        precondition(preferences.systemActionRequiresConfirmation(eject) == draft.confirmation)
        precondition(preferences.systemActionEjectScope == .diskImagesOnly)
        draft.confirmation = eject.needsConfirmation
        draft.apply(to: &preferences, for: eject)
        precondition(preferences.systemActionConfirmationOverrides[eject.id.rawValue] == nil)
    }

    static func checkEditorScrolling() async throws {
        typealias Field = PluginPage.Field
        let body = Field("content", "editor", "交付备注")
        let columns = Field("columns", "columns", "", children: [
            Field("main", "group", "", children: [body]),
            Field("details", "group", "", children: [Field("name", "text", "名称")])
        ])
        for scheme in [ColorScheme.light, .dark] {
            for twoColumns in [false, true] {
                var editor: NSTextView?
                var text = "保留原始文件名，另附一份低分辨率预览。"
                let fields = PluginFields(nodes: [twoColumns ? columns : body], focused: .constant(nil),
                    binding: { field in
                        field.id == body.id ? Binding(get: { text }, set: { text = $0 }) : .constant("")
                    }, attachEditor: { editor = $0 }, submit: {})
                let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 740, height: 180),
                                    styleMask: .borderless, backing: .buffered, defer: true)
                panel.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                // Measure the translucent editor and scroll hint composited over a window.
                let backdrop = scheme == .light ? 0.83 : 0.24
                let host = NSHostingView(rootView: fields.background(Color(white: backdrop))
                    .environment(\.colorScheme, scheme))
                panel.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
                guard let editor, let scroll = editor.enclosingScrollView else { throw CocoaError(.coderValueNotFound) }
                precondition(!panel.isVisible && !panel.isKeyWindow)
                precondition(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
                let indicators = scroll.subviews.compactMap { $0 as? AppKitScrollIndicatorView }
                precondition(indicators.count == 1 && indicators[0].axes == .vertical)
                guard let container = editor.textContainer else { throw CocoaError(.coderValueNotFound) }
                let leading = editor.textContainerOrigin.x + container.lineFragmentPadding
                let trailing = scroll.contentSize.width - editor.textContainerOrigin.x
                    - container.containerSize.width + container.lineFragmentPadding
                precondition(editor.textContainerOrigin.y == 8)
                precondition(leading == SettingsMetrics.inputHorizontalPadding && abs(trailing - leading) <= 0.5,
                             "Multiline text must match single-line field padding on both sides")
                let clip = scroll.contentView
                // Sample the middle of the trailing inset, outside the text and inside the border.
                func sampleRed(at x: CGFloat) -> CGFloat {
                    let frame = scroll.convert(scroll.bounds, to: host)
                    let sample = NSRect(x: x - 1, y: frame.midY - 1, width: 2, height: 2)
                    let pixels = host.bitmapImageRepForCachingDisplay(in: sample)!
                    host.cacheDisplay(in: sample, to: pixels)
                    return pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2)!
                        .usingColorSpace(.sRGB)!.redComponent
                }
                func indicatorColor() -> CGFloat {
                    let edge = scroll.convert(scroll.bounds, to: host).maxX
                    return sampleRed(at: edge - ScrollIndicatorStyle.edgeInset - ScrollIndicatorStyle.thickness / 2)
                }
                precondition(editor.frame.height <= clip.bounds.height + 0.5)
                let initial = indicatorColor()
                let outside = sampleRed(at: scroll.convert(scroll.bounds, to: host).minX - 4)
                precondition(abs(initial - outside) < 0.04, "Editor obscures the window background")
                editor.string = String(repeating: text + "\n", count: 40)
                editor.didChangeText()
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                precondition(editor.frame.height > clip.bounds.height && !scroll.hasVerticalScroller)
                clip.scroll(to: CGPoint(x: 0, y: (editor.frame.height - clip.bounds.height) / 2))
                scroll.reflectScrolledClipView(clip)
                precondition(clip.bounds.minY > 0 && !scroll.hasVerticalScroller)
                try await Task.sleep(for: .milliseconds(120))
                precondition(abs(indicatorColor() - initial) > 0.04, "Missing scroll position hint")
                try await Task.sleep(for: .milliseconds(620))
                precondition(abs(indicatorColor() - initial) < 0.02, "Scroll hint did not fade out")
                panel.contentView = nil
            }
        }
    }

    static func checkFormControls() async throws {
        typealias Field = PluginPage.Field
        for value in ["nan", "inf", "-Infinity", "1e999"] {
            precondition(!Field("n", "number", "Number").acceptsFormValue(value))
        }
        for (kind, valid, invalid) in [
            ("date", "2026-12-18", "2026-02-30"), ("time", "14:30", "24:30"),
            ("datetime", "2026-12-18 14:30", "2026-12-18 24:30"), ("duration", "90:15", "00:60"),
            ("date_range", "2026-12-18 – 2026-12-19", "2026-12-18 – "),
            ("time_range", "14:30 – 15:30", "15:30 – 14:30"),
            ("datetime_range", "2026-12-18 14:30 – 15:30", "2026-12-18 14:30 – ")
        ] {
            let field = Field("when", kind, "时间")
            precondition(field.acceptsFormValue(valid) && !field.acceptsFormValue(invalid), kind)
        }
        let rows = [Field("name", "text", "名称"), Field("date", "date", "日期"),
                    Field("time", "time", "时间"), Field("duration", "duration", "时长")]
        let fields = [Field("group", "group", "", children: rows), Field("enabled", "toggle", "启用")]
        precondition(PluginFields.Section.sections(fields).map(\.rows.count) == [4, 1])
        let values = ["name": "产品评审", "date": "2026-12-18", "time": "14:30", "duration": "30:00", "enabled": "true"]
        for scheme in [ColorScheme.light, .dark] {
            let panel = LauncherPanel()
            let size = NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
            panel.setContentSize(size)
            let form = LauncherFormLayout(error: nil, cancel: {}, submit: {}) {
                PluginFields(nodes: fields, focused: .constant(nil), binding: { .constant(values[$0.id]!) }, submit: {})
            }
            let host = NSHostingView(rootView: form.frame(width: size.width, height: size.height)
                .background(scheme == .light ? Color.white : Color(white: 0.13)).environment(\.colorScheme, scheme))
            panel.contentView = host
            func capture(_ name: String) async throws {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                host.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive)
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/\(name)-\(scheme).png"))
            }
            try await capture("cells")
            func find(_ id: String, in view: NSView) -> NSView? {
                if view.identifier?.rawValue == id { return view }
                for child in view.subviews {
                    if let marker = find(id, in: child) { return marker }
                }
                return nil
            }
            for id in ["date", "time", "duration"] {
                precondition(find("chat-form-picker-" + id, in: host) != nil)
            }
            for id in ["date", "time"] {
                guard let marker = find("chat-form-picker-" + id, in: host) as? ChatFormControlMarker.MarkerView,
                      let trigger = marker.trigger else { throw CocoaError(.coderValueNotFound) }
                trigger()
                try await capture("picker-" + id)
                guard let child = panel.childWindows?.first as? FormPopoverPanel,
                      let root = child.contentView, let overlay = find("form-picker-overlay", in: root)
                else { throw CocoaError(.coderValueNotFound) }
                let slot = panel.convertToScreen(marker.convert(marker.bounds, to: nil))
                precondition(child.frame == FormPopoverPanel.placement(anchor: marker, size: overlay.bounds.size))
                precondition(!child.isVisible && !child.frame.intersects(slot))
                FormPickerOverlayController.active?.dismiss(animated: false)
                precondition((panel.childWindows ?? []).isEmpty)
                host.layoutSubtreeIfNeeded()
            }
            panel.contentView = nil
        }
        print("Cell forms, calendar, time picker and range validation passed")
    }

    static func checkSnippets(app: AppModel, model: LauncherModel, root: URL) async throws {
        let record = Snippet(name: "Signature", content: "Asky")
        app.upsertSnippet(record)
        app.preferences.snippetHotKeys[record.id] = LauncherActionShortcut(code: 0, modifiers: 256, label: "⌘ A")
        model.setFilter(.snippets, query: "")
        model.editSnippet(app.snippets.first)
        guard let form = model.snippetForm else { throw CocoaError(.coderReadCorrupt) }
        let view = SnippetFormView(model: model, form: form)
        let inputs = view.nodes.flatMap(\.inputs)
        guard let field = inputs.first(where: { $0.id == "extra.category" }) else { throw CocoaError(.coderReadCorrupt) }
        form.binding(field).wrappedValue = "Eng-42"
        precondition(view.nodes.first?.children?.first?.children?.map(\.id) == ["content"])
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: view.frame(width: 760, height: 420)
                .background(scheme == .light ? Color.white : Color(white: 0.13)).environment(\.colorScheme, scheme))
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            guard let editor = form.editor, editor.isDescendant(of: host) else { throw CocoaError(.coderValueNotFound) }
            editor.setSelectedRange(NSRange(location: 1, length: 2))
            form.insert("{cursor}")
            precondition(form.draft.content == "A{cursor}y" && editor.string == form.draft.content)
            editor.setSelectedRange(NSRange(location: 1, length: 8))
            form.insert("sk")
            precondition(form.draft.content == record.content)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderReadCorrupt) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/record-\(scheme).png"))
        }
        let formatHost = NSHostingView(rootView: view.frame(width: 760, height: 420)
            .background(Color.white).environment(\.colorScheme, .light))
        formatHost.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
        formatHost.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let formattingEditor = form.editor, formattingEditor.isDescendant(of: formatHost) else {
            throw CocoaError(.coderValueNotFound)
        }
        precondition(formattingEditor.isRichText)
        formattingEditor.setSelectedRange(NSRange(location: 0, length: 2))
        RichTextFormatting.perform(.bold, in: formattingEditor, scheme: .light)
        precondition(form.draft.textStyles?.contains {
            $0.style.bold && $0.location == 0 && $0.length == 2
        } == true, "Bold formatting must persist as a UTF-16 style run")
        RichTextFormatting.perform(.underline, in: formattingEditor, scheme: .light)
        precondition(form.draft.textStyles?.contains { $0.style.bold && $0.style.underline } == true)
        RichTextFormatting.perform(.italic, in: formattingEditor, scheme: .light)
        RichTextFormatting.perform(.strikethrough, in: formattingEditor, scheme: .light)
        precondition(form.draft.textStyles?.contains {
            $0.style.bold && $0.style.italic && $0.style.underline && $0.style.strikethrough
        } == true)
        formattingEditor.setSelectedRange(NSRange(location: 0, length: 4))
        RichTextFormatting.perform(.clear, in: formattingEditor, scheme: .light)
        precondition((form.draft.textStyles ?? []).isEmpty, "Clear formatting must drop every style run")
        RichTextFormatting.perform(.bold, in: formattingEditor, scheme: .light)
        formattingEditor.setSelectedRange(NSRange(location: 0, length: 2))
        let linkEditor = NSTextView()
        linkEditor.isRichText = true
        linkEditor.string = "https://example.com"
        linkEditor.textStorage?.setAttributes([.font: RichTextFormatting.baseFont], range: NSRange(location: 0, length: 19))
        linkEditor.setSelectedRange(NSRange(location: 0, length: 19))
        RichTextFormatting.perform(.link, in: linkEditor, scheme: .light)
        precondition(RichTextFormatting.style(in: linkEditor).link == "https://example.com",
                     "Link action must apply the selected URL")
        precondition(RichTextFormatting.normalizedURL("example.com") == "https://example.com")
        form.submit(model)
        model.inputText = "Eng-42"
        try await wait(model, { model.selectedSnippet?.id == record.id })
        guard let saved = app.snippets.first, saved.attributes?["extra.category"] == "Eng-42",
              saved.textStyles?.contains(where: { $0.style.bold }) == true else { throw CocoaError(.coderReadCorrupt) }
        precondition(SnippetBrowser(model: model).metadata(saved).contains { $0.value == "Eng-42" })
        precondition(SettingsSearchIndex.search("Eng-42", app: app).contains { $0.id == "snippet-" + record.id })
        let reopened = try AppModel(root: root)
        precondition(reopened.snippets.first == saved && reopened.preferences.snippetHotKeys[record.id]?.label == "⌘ A")
        print("Built-in snippets preserved data, shortcut, category, rich styles and search")
    }
}
