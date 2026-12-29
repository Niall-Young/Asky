import AppKit
import SwiftUI
import Carbon.HIToolbox
import Contracts
import LocalStore
import ToolService

@main @MainActor
private enum SnippetLauncherRegression {
    static let commandsOnly = CommandLine.arguments.contains("--commands-only")

    static func main() {
        NSApplication.shared.setActivationPolicy(commandsOnly ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                try await check()
                print("Snippet launcher regression passed")
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        NSApp.run()
    }

    private final class Confirmation: AppDialogPresenting {
        var response = NSApplication.ModalResponse.alertSecondButtonReturn
        var count = 0
        func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
            precondition(alert.buttons.count == 2 && !alert.buttons[0].hasDestructiveAction)
            count += 1
            return response
        }
        func dismiss(_ alert: NSAlert) {}
    }

    // No visible windows, real shortcut registration, selection capture or pasteboard writes.
    private static func checkCommands(_ app: AppModel, _ model: LauncherModel) async throws {
        let ids = ["snippets", "snippet-create", "snippet-manage"]
        precondition(PanelCommand.snippetCommands.map(\.id) == ids)
        func commands(_ query: String) -> [SearchResult] {
            model.matchSearchCommands(for: query, pinyinQuery: nil).filter { ids.contains($0.target.identifier) }
        }
        for query in ["片段", "snippet", "Snippet"] {
            precondition(commands(query).map { $0.target.identifier } == ids)
        }
        precondition(commands("新建片段").first?.target.identifier == "snippet-create")
        let defaults = model.defaultBuiltInSearchCommands().filter { ids.contains($0.target.identifier) }
        precondition(defaults.map { $0.target.identifier } == ids)
        for (id, keyword) in zip(ids, ["sn", "snc", "snm"]) {
            let row = commands(keyword).first!
            precondition(row.target.identifier == id && model.keyword(for: row) == keyword)
            precondition(model.commandLink(for: row)?.id == id)
            app.editCommand(id)
            precondition(app.settingsRouter.selectedTab == .snippets && app.settingsRouter.highlightTargetID == "command-\(id)")
        }

        model.execute(defaults[0], action: .open)
        precondition(model.filter == .snippets)
        model.setFilter(.all, query: "snippet")
        try await Task.sleep(for: .milliseconds(300))
        let snippetRootIDs = model.results
            .filter { ids.contains($0.target.identifier) || ($0.target.kind == AICapabilitiesLauncherDomain.targetKind && $0.target.identifier == "source:snippets") }
            .map(\.target.identifier)
        precondition(snippetRootIDs == ["snippets", "source:snippets", "snippet-create", "snippet-manage"])
        let snippetSections = Set((0..<4).map { LauncherResultSections.section(for: model.results[$0], at: $0, in: model.results) })
        precondition(snippetSections.count == 1)
        let askSnippetsRow = model.results.first { $0.target.identifier == "source:snippets" }
        precondition(askSnippetsRow?.subtitle == "@snippets")
        var receivedHandoff: AgentDraftHandoff?
        model.onAskAIHandoff = { receivedHandoff = $0 }
        if let askSnippetsRow {
            model.execute(askSnippetsRow, action: askSnippetsRow.primaryAction)
        }
        precondition(receivedHandoff?.prompt == "" && receivedHandoff?.capabilityTags.first?.source == .snippets)

        // Verify other modules (bookmarks, quicklinks, clipboard) also pair `Search <Module>` first
        // and `Ask <Module> @<handle>` immediately below in the exact same section.
        // New databases have no bookmark sources. Exercise this command with a synthetic grant.
        app.browserSearch.bookmarkEnabled = [.chrome]
        let bookmarkModel = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: true)
        bookmarkModel.setFilter(.all, query: "bookmark")
        precondition(bookmarkModel.results.count >= 2)
        precondition(bookmarkModel.results[0].target == TargetRef(kind: "search-command", identifier: "bookmark"))
        precondition(bookmarkModel.results[1].target == TargetRef(kind: AICapabilitiesLauncherDomain.targetKind, identifier: "source:chrome"))
        precondition(LauncherResultSections.section(for: bookmarkModel.results[0], at: 0, in: bookmarkModel.results)
            == LauncherResultSections.section(for: bookmarkModel.results[1], at: 1, in: bookmarkModel.results))

        bookmarkModel.setFilter(.all, query: "quicklink")
        precondition(bookmarkModel.results.count >= 2)
        precondition(bookmarkModel.results[0].target == TargetRef(kind: "search-command", identifier: "quickLinks"))
        precondition(bookmarkModel.results[1].target == TargetRef(kind: AICapabilitiesLauncherDomain.targetKind, identifier: "source:quicklinks"))
        precondition(LauncherResultSections.section(for: bookmarkModel.results[0], at: 0, in: bookmarkModel.results)
            == LauncherResultSections.section(for: bookmarkModel.results[1], at: 1, in: bookmarkModel.results))

        app.settings.enabledSources.insert(.clipboard)
        bookmarkModel.setFilter(.all, query: "clipboard")
        precondition(bookmarkModel.results.count >= 2)
        precondition(bookmarkModel.results[0].target == TargetRef(kind: "search-command", identifier: "clipboard"))
        precondition(bookmarkModel.results[1].target == TargetRef(kind: AICapabilitiesLauncherDomain.targetKind, identifier: "source:clipboard"))
        precondition(LauncherResultSections.section(for: bookmarkModel.results[0], at: 0, in: bookmarkModel.results)
            == LauncherResultSections.section(for: bookmarkModel.results[1], at: 1, in: bookmarkModel.results))
        app.settings.enabledSources.remove(.clipboard)

        bookmarkModel.setFilter(.all, query: "@")
        let atSections = Set(bookmarkModel.results.enumerated()
            .filter { $0.element.target.kind == AICapabilitiesLauncherDomain.targetKind }
            .map { LauncherResultSections.section(for: $0.element, at: $0.offset, in: bookmarkModel.results) })
        precondition(atSections.count == 1)

        model.setFilter(.all, query: "@settings 默认快捷键是什么")
        let inlineSettingsRow = model.results.first {
            $0.target.kind == AICapabilitiesLauncherDomain.targetKind && $0.target.identifier == "source:askySettings"
        }
        precondition(inlineSettingsRow?.subtitle == "@settings")
        receivedHandoff = nil
        if let inlineSettingsRow {
            model.execute(inlineSettingsRow, action: inlineSettingsRow.primaryAction)
        }
        precondition(receivedHandoff?.prompt == "默认快捷键是什么" && receivedHandoff?.capabilityTags.first?.source == .askySettings)
        model.onAskAIHandoff = nil
        model.setFilter(.all, query: "新建片段")
        try await Task.sleep(for: .milliseconds(300))
        precondition(model.results.filter { $0.target.identifier == "snippet-create" }.count == 1)
        model.submit(.executeSelection)
        precondition(model.snippetForm?.draft.content == "")
        model.closeForm()
        var opened = false
        app.onOpenSettings = { opened = true }
        app.settingsRouter.selectTab(.general)
        model.execute(defaults[2], action: .open)
        precondition(opened && app.settingsRouter.selectedTab == .snippets)

        let dispatcher = CommandLinkDispatcher(app: app, model: model, launcher: LauncherController(model: model),
                                               performWindowCommand: { _ in preconditionFailure() })
        for id in ids {
            let command = await dispatcher.resolve(.init(.command, id))
            precondition(command != nil)
            app.preferences.disabledSearchCommands.insert(id)
            precondition(!commands("snippet").contains { $0.target.identifier == id })
            let disabled = await dispatcher.resolve(.init(.command, id))
            precondition(disabled == nil)
            app.preferences.disabledSearchCommands.remove(id)
        }
        let coordinator = app.commandCoordinator
        _ = try coordinator.saveLauncherKeyword("scnew", for: "snippet-create").get()
        precondition(commands("scnew").first?.target.identifier == "snippet-create" && commands("snc").isEmpty)
        precondition(coordinator.launcherKeywordProblem("scnew", excludingCommandID: "snippet-manage") == nil)
        _ = try coordinator.resetLauncherKeyword(for: "snippet-create").get()
        app.onPanelHotKeyChange = { _, _, _ in true }
        let modifiers = UInt32(controlKey | optionKey | shiftKey)
        for (index, panel) in PanelCommand.snippetCommands.enumerated() {
            precondition(app.shortcutCoordinator.applyPanelHotKey(panel, code: UInt32(index), modifiers: modifiers, label: "Key \(index)") == .accepted)
        }
        var legacy = SettingsPreferences()
        legacy.commandKeywords["files"] = "snc"
        let migrated = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(legacy))
        precondition(migrated.commandKeywords["files"] == "snc" && migrated.commandKeywords["snippet-create"] == nil)
        let saved = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        precondition(PanelCommand.snippetCommands.map { $0.hotKey(in: saved)?.code } == [0, 1, 2])
        precondition(app.shortcutCoordinator.conflictMessage(for: .panel(.snippetManage), code: 1, modifiers: modifiers) != nil)
        app.preferences.snippetsEnabled = false
        precondition(commands("snippet").isEmpty && ids.allSatisfy { !app.isCommandAvailable($0) })
        precondition(app.shortcutCoordinator.conflictMessage(for: .panel(.snippetManage), code: 1, modifiers: modifiers) == nil)
        model.execute(defaults[1], action: .open)
        precondition(model.snippetForm == nil)
        app.preferences.snippetsEnabled = true
        precondition(commands("snippet").map { $0.target.identifier } == ids)
        precondition(app.preferences.snippetCreateHotKey?.code == 1)

        // Tag filter: the category field drives a multi-select filter over the snippet list.
        model.setFilter(.snippets, query: "")
        precondition(model.showsTagFilter && model.snippetTags.isEmpty && model.snippetRows.isEmpty)
        model.toggleTagMenu()
        precondition(model.tagMenu.isPresented && !model.tagMenu.hasTags)
        precondition(model.tagMenu.matches == [.all])
        model.tagMenu.close()
        precondition(!model.tagMenu.isPresented)
        var work = Snippet(name: "标签工作", content: "work")
        work.attributes = [SnippetCommand.categoryField: "工作"]
        var life = Snippet(name: "标签生活", content: "life")
        life.attributes = [SnippetCommand.categoryField: "生活"]
        var blank = Snippet(name: "标签空白分类", content: "blank")
        blank.attributes = [SnippetCommand.categoryField: "  "]
        let untagged = Snippet(name: "标签未分类", content: "untagged")
        for snippet in [work, life, blank, untagged] { app.upsertSnippet(snippet) }
        model.setFilter(.snippets, query: "")
        precondition(model.showsTagFilter && Set(model.snippetTags) == ["工作", "生活"])
        precondition(model.snippetRows.count == 4)
        precondition(model.tagFilterTitle == L10n.text("全部标签", table: .snippets))
        model.toggleTag("工作")
        precondition(model.snippetRows.map(\.id) == [work.id])
        model.toggleTag("生活")
        precondition(Set(model.snippetRows.map(\.id)) == [work.id, life.id])
        precondition(model.tagFilterTitle
            == L10n.format("已选 %d 个标签", table: .snippets, comment: "Snippet tag filter button", 2))
        model.toggleTag("工作")
        precondition(model.snippetRows.map(\.id) == [life.id])
        model.clearTags()
        precondition(model.snippetRows.count == 4)
        model.toggleTagMenu()
        precondition(model.tagMenu.isPresented && model.tagMenu.matches.count == 3)
        model.tagMenu.query = "生活"
        precondition(model.tagMenu.matches.map(\.tag) == ["生活"])
        model.tagMenu.query = ""
        app.deleteSnippet(id: work.id)
        model.update()
        precondition(model.snippetTags == ["生活"] && model.snippetRows.count == 3)
        model.toggleTag("生活")
        precondition(model.snippetRows.map(\.id) == [life.id])
        model.setFilter(.all, query: "")
        precondition(!model.tagMenu.isPresented && model.selectedTags.isEmpty)

        // The category field is a combo box: existing tags are offered, typed text creates a new one.
        model.editSnippet(nil)
        guard let form = model.snippetForm else { preconditionFailure("Missing snippet form") }
        let combo = SnippetFormView(model: model, form: form).nodes.flatMap(\.inputs)
            .first { $0.id == SnippetCommand.categoryField }
        precondition(combo?.type == "combo" && combo?.options == ["生活"])
        precondition(form.binding(combo!).wrappedValue == "")
        form.binding(combo!).wrappedValue = "新标签"
        precondition(form.draft.attributes?[SnippetCommand.categoryField] == "新标签")
        model.closeForm()
    }

    private static func checkRichTextComposition() async throws {
        let automatic = NSRange(location: NSNotFound, length: 0)
        for underline in [false, true] {
            var text = ""
            var runs: [SnippetTextStyleRun]?
            var writes = 0
            var attached: NSTextView?
            let field = SettingsMultilineTextEditor(
                text: Binding(get: { text }, set: { text = $0; writes += 1 }),
                isFocused: .constant(false), accessibilityLabel: "Snippet",
                scrollsContent: true, richText: true,
                styleRuns: Binding(get: { runs }, set: { runs = $0; writes += 1 }),
                onAttach: { attached = $0 }
            )
            let host = NSHostingView(rootView: field.frame(width: 300, height: 100))
            host.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
            host.layoutSubtreeIfNeeded()
            defer { withExtendedLifetime(host) {} }
            for _ in 0..<50 where attached == nil { try await Task.sleep(for: .milliseconds(10)) }
            guard let editor = attached else { throw CocoaError(.coderValueNotFound) }
            if underline { RichTextFormatting.perform(.underline, in: editor, scheme: .light) }
            func mark(_ spelling: String) {
                let marked = NSAttributedString(string: spelling, attributes: [.underlineStyle: NSUnderlineStyle.double.rawValue])
                editor.setMarkedText(marked, selectedRange: NSRange(location: marked.length, length: 0),
                                     replacementRange: automatic)
                precondition(editor.hasMarkedText())
                editor.didChangeText()
            }
            let before = writes
            mark("ni")
            mark("nihao")
            precondition(writes == before && text.isEmpty && runs == nil)
            editor.insertText("你好", replacementRange: editor.markedRange())
            precondition(!editor.hasMarkedText() && text == "你好")
            precondition((runs?.first?.style.underline ?? false) == underline)
            precondition((RichTextFormatting.runs(in: editor.textStorage!).first?.style.underline ?? false) == underline)
            let committed = writes
            mark("ma")
            precondition(writes == committed && text == "你好")
            editor.unmarkText()
            precondition(text == "你好ma" && !editor.hasMarkedText())
            precondition(underline ? runs?.first?.length == 4 : runs == nil)
        }
    }

    static func check() async throws {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { _ in nil }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-snippets-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        if commandsOnly {
            try await checkRichTextComposition()
            precondition(app.preferences.snippetsEnabled && model.snippetOperations.count == 4)
            try await checkCommands(app, model)
            return
        }
        let now = Date()
        for (index, kind) in [ClipboardKind.text, .image, .text].enumerated() {
            _ = try app.clipboardStore.insert(ClipboardItem(kind: kind, text: "fixture-\(index)", byteSize: 9,
                contentHash: "clip-\(index)", createdAt: now.addingTimeInterval(-Double(index))))
        }
        precondition(app.clipboardStore.textClip(at: 1) == "fixture-2")
        let source = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
        let editor = NSTextView(frame: source.contentView!.bounds)
        source.contentView = editor
        editor.string = "选中此段"
        for _ in 0..<20 {
            source.makeKeyAndOrderFront(nil)
            source.makeFirstResponder(editor)
            if source.isKeyWindow { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        editor.setSelectedRange(NSRange(location: 2, length: 2))
        let target = ClipboardPasteTarget.capture()
        precondition(target.selectedText() == "此段", "key \(source.isKeyWindow), editor \(source.firstResponder === editor), range \(editor.selectedRange())")
        let controller = LauncherController(model: model)
        controller.suppressAutoDismiss = true
        controller.show()
        defer { controller.hide() }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
            throw NSError(domain: "SnippetLauncher", code: 1)
        }
        func press(_ key: Int, flags: NSEvent.ModifierFlags = .command) {
            panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(key))!)
        }
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(400))
            guard CommandLine.arguments.contains("--capture") else { return }
            let task = Process()
            task.executableURL = URL(filePath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-l", String(panel.windowNumber), "build/snippets-\(name).png"]
            try task.run()
            task.waitUntilExit()
            precondition(task.terminationStatus == 0)
        }
        model.inputText = "sn "
        precondition(model.filter == .snippets && model.results.isEmpty)
        press(kVK_ANSI_N)
        guard let form = model.snippetForm else { preconditionFailure("No editor in an empty library") }
        try await capture("create")
        let editorHeight = panel.frame.height
        precondition(panel.firstResponder === form.editor)
        press(kVK_Tab, flags: [])
        precondition(form.focusIndex == 1)
        press(kVK_Tab, flags: [])
        precondition(form.focusIndex == 2)
        press(kVK_Tab, flags: [])
        precondition(form.focusIndex == 3)
        press(kVK_Tab, flags: [])
        precondition(form.focusIndex == 0)
        func allTextFields(_ view: NSView) -> [NSTextField] {
            var result: [NSTextField] = []
            if let field = view as? NSTextField { result.append(field) }
            for child in view.subviews { result.append(contentsOf: allTextFields(child)) }
            return result
        }
        let inputs = allTextFields(panel.contentView!).filter { $0.isEditable && $0.isEnabled }
        precondition(inputs.count == 3, "Expected three snippet detail fields, got \(inputs.count)")
        let nameField = inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString ?? "").contains("邮件签名") }!
        let keywordField = inputs.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString ?? "").contains(";sig") }!
        let categoryField = inputs.first { $0 !== nameField && $0 !== keywordField }!
        func click(_ point: NSPoint) {
            let now = ProcessInfo.processInfo.systemUptime
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: now,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0)!
                panel.sendEvent(event)
            }
        }
        func click(_ field: NSTextField) {
            click(field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil))
        }
        click(nameField)
        try await Task.sleep(for: .milliseconds(150))
        precondition(form.focusIndex == 1 && nameField.currentEditor() != nil, "Clicking the name field from the editor must focus it, got \(form.focusIndex)")
        click(keywordField)
        try await Task.sleep(for: .milliseconds(150))
        precondition(form.focusIndex == 2 && keywordField.currentEditor() != nil, "Clicking the keyword field must focus it, got \(form.focusIndex)")
        click(categoryField)
        try await Task.sleep(for: .milliseconds(150))
        precondition(form.focusIndex == 3 && categoryField.currentEditor() != nil, "Clicking the category field must focus it, got \(form.focusIndex)")
        click(nameField)
        try await Task.sleep(for: .milliseconds(150))
        precondition(form.focusIndex == 1 && nameField.currentEditor() != nil, "Clicking an earlier field must focus it, got \(form.focusIndex)")
        guard let editor = form.editor else { preconditionFailure("Missing editor") }
        click(editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil))
        try await Task.sleep(for: .milliseconds(150))
        precondition(form.focusIndex == 0 && panel.firstResponder === editor, "Clicking the editor must focus it, got \(form.focusIndex)")
        form.draft.name = "邮件签名"
        form.draft.keyword = ";sig"
        try await Task.sleep(for: .milliseconds(300))
        form.insert("谢谢，\n林然")
        guard let richEditor = form.editor else { preconditionFailure("Missing rich editor") }
        precondition(richEditor.isRichText)
        richEditor.setSelectedRange(NSRange(location: 0, length: 2))
        press(kVK_ANSI_B)
        precondition(form.draft.textStyles?.contains {
            $0.style.bold && $0.location == 0 && $0.length == 2
        } == true, "⌘B must bold the selected snippet text")
        press(kVK_ANSI_B)
        precondition((form.draft.textStyles ?? []).isEmpty, "⌘B must toggle bold off")
        press(kVK_ANSI_B)
        press(kVK_Return)
        precondition(model.snippetForm == nil && model.selectedSnippet?.content == "谢谢，\n林然")
        for name in ["项目进度", "今日日期", "常用地址", "设计交付"] {
            app.upsertSnippet(Snippet(name: name, content: "记录 {date}"))
        }
        let meeting = Snippet(name: "会议通知", content: "你好，{argument name=\"姓名\"}：\n\n明天将召开{argument name=\"会议\" options=\"设计评审, 需求评审\"}。\n\n{snippet:邮件签名}", keyword: ";meet")
        app.upsertSnippet(meeting)
        model.refreshSnippets(select: meeting.id)
        precondition(model.selectedSnippet?.id == meeting.id)
        precondition(!SnippetOperation.allCases.contains { $0.shortcut.code == UInt32(kVK_ANSI_Period) })
        try await Task.sleep(for: .milliseconds(1600))
        let mail = Snippet(name: "工作邮箱", content: "hello@example.com", keyword: ";mail")
        app.upsertSnippet(mail)
        model.inputText = ";mail"
        precondition(model.selectedSnippet?.id == mail.id)
        press(kVK_ANSI_E)
        try await capture("short")
        precondition(abs(panel.frame.height - editorHeight) < 2)
        guard let editing = model.snippetForm else { preconditionFailure("Missing editor") }
        func findChoice(_ view: NSView) -> SettingsChoiceAnchorView? {
            if let anchor = view as? SettingsChoiceAnchorView { return anchor }
            for child in view.subviews {
                if let anchor = findChoice(child) { return anchor }
            }
            return nil
        }
        let picker = SettingsChoicePresenter.shared
        guard let trigger = findChoice(panel.contentView!), let body = editing.editor else {
            preconditionFailure("Missing placeholder picker")
        }
        guard let editorScroll = body.enclosingScrollView else { preconditionFailure("Missing editor scroll view") }
        let triggerFrame = trigger.convert(trigger.bounds, to: nil)
        let scrollFrame = editorScroll.convert(editorScroll.bounds, to: nil)
        precondition(abs(triggerFrame.maxY - scrollFrame.minY) <= 1.5,
                     "Placeholder button must sit in the editor toolbar below the text area")
        precondition(abs(triggerFrame.maxX - (scrollFrame.maxX - 8)) <= 1.5,
                     "Placeholder button must be trailing-aligned inside the editor toolbar")
        precondition(triggerFrame.width >= 24 && triggerFrame.height >= 24,
                     "Placeholder button must keep a toolbar-sized hit target")
        precondition(LauncherTokenMenu.helpText(for: L10n.text("插入占位符", table: .snippets))
                     == L10n.text("插入占位符", table: .snippets) + "  " + LauncherTokenMenu.shortcut.label)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(150))
        body.setSelectedRange(NSRange(location: 0, length: 5))
        trigger.openMenu()
        precondition(picker.activeOverlay != nil, "Failed to mount menu")
        try await capture("placeholders")
        guard let menu = picker.activeOverlay?.model else { preconditionFailure("Menu dismissed. Key window \(panel.isKeyWindow)") }
        precondition(menu.searchable && menu.isExpanded && menu.selectedIndex == -1)
        precondition(menu.placement.expandsUpward, "Placeholder menu must open upward from the editor toolbar")
        precondition((panel.firstResponder as? NSTextView)?.isFieldEditor == true)
        // Check synchronously, before the menu's deferred cursor refresh can hide a flicker.
        let rect = menu.placement.menuRect
        let list = NSRect(x: rect.minX, y: panel.contentView!.bounds.height - rect.maxY,
                          width: rect.width, height: rect.height - SettingsChoiceLayout.searchHeaderTotalHeight)
        let overlap = body.convert(body.visibleRect, to: nil).intersection(list)
        precondition(!overlap.isEmpty, "Placeholder options must cover the snippet editor")
        func updateCursor(at point: NSPoint) {
            body.cursorUpdate(with: NSEvent.enterExitEvent(with: .cursorUpdate, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!)
        }
        for step in 0..<12 {
            let point = NSPoint(x: overlap.midX, y: overlap.minY + overlap.height * (CGFloat(step) + 0.5) / 12)
            NSCursor.arrow.set()
            updateCursor(at: point)
            precondition(NSCursor.current == .arrow, "Editor must not override the placeholder menu cursor")
            body.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: step, clickCount: 0, pressure: 0)!)
            precondition(NSCursor.current == .arrow, "Moving across placeholder options must retain the arrow")
        }
        precondition(!menu.options.contains { $0.title == mail.name })
        menu.searchQuery = ";sig"
        precondition(menu.filteredOptions.map(\.title) == ["邮件签名"])
        menu.searchQuery = "no-such-placeholder"
        precondition(menu.filteredOptions.isEmpty && menu.activeSelectionID == nil)
        menu.searchQuery = L10n.text("剪贴板", table: .snippets)
        precondition(menu.filteredOptions.count == 3)
        menu.searchQuery = "clipboard"
        try await capture("placeholder-search")
        precondition(menu.filteredOptions.count == 3)
        menu.moveHighlight(delta: 1)
        precondition(menu.highlightedIndex == menu.filteredOptions[1].id)
        menu.onSelect(menu.highlightedIndex)
        try await Task.sleep(for: .milliseconds(400))
        precondition(picker.activeOverlay == nil && panel.firstResponder === body)
        NSCursor.arrow.set()
        updateCursor(at: NSPoint(x: overlap.midX, y: overlap.midY))
        precondition(NSCursor.current == .iBeam, "Closing the menu must restore the text cursor")
        precondition(editing.draft.content == "{clipboard offset=1}@example.com")
        trigger.openMenu()
        try await Task.sleep(for: .milliseconds(400))
        precondition(picker.activeOverlay?.model.searchQuery == "")
        trigger.closeMenu()
        try await Task.sleep(for: .milliseconds(400))
        precondition(model.snippetForm === editing && panel.firstResponder === body)
        press(kVK_ANSI_P)
        try await Task.sleep(for: .milliseconds(400))
        precondition(picker.activeOverlay != nil, "Placeholder shortcut must open the menu")
        trigger.closeMenu()
        try await Task.sleep(for: .milliseconds(400))
        precondition(picker.activeOverlay == nil && panel.firstResponder === body)
        editing.insert(String(repeating: "\n{date}  项目更新", count: 30))
        try await capture("long")
        precondition(abs(panel.frame.height - editorHeight) < 2)
        press(kVK_Escape, flags: [])
        precondition(model.selectedSnippet?.content == mail.content)
        model.inputText = ""
        model.refreshSnippets(select: meeting.id)
        try await capture("browser")
        if var tagged = app.snippets.first(where: { $0.name == "项目进度" }) {
            tagged.attributes = [SnippetCommand.categoryField: "工作"]
            app.upsertSnippet(tagged)
            model.refreshSnippets(select: tagged.id)
            try await capture("tag-detail")
        }
        model.refreshSnippets(select: meeting.id)
        press(kVK_ANSI_P)
        precondition(model.tagMenu.isPresented && model.tagMenu.matches == [.all, .tag("工作")])
        try await capture("tag-menu")
        press(kVK_Escape, flags: [])
        precondition(!model.tagMenu.isPresented)
        press(kVK_ANSI_K)
        precondition(model.isActionsMenuPresented
            && model.secondaryActions.count == 6
            && model.secondaryActions.contains { $0.title == "询问 AI" }
            && model.secondaryActions.contains { $0.title == "复制深层链接" })
        try await capture("actions")
        press(kVK_ANSI_E)
        precondition(model.snippetForm?.draft.id == meeting.id && !model.isActionsMenuPresented)
        try await capture("editor")
        // The category combo box opens its suggestions on focus, without a click on the chevron.
        func findMarker(_ view: NSView, _ id: String) -> NSView? {
            if view.identifier?.rawValue == id { return view }
            for child in view.subviews {
                if let hit = findMarker(child, id) { return hit }
            }
            return nil
        }
        let comboField = allTextFields(panel.contentView!).filter { $0.isEditable && $0.isEnabled }
            .first { ($0.placeholderAttributedString?.string ?? $0.placeholderString ?? "").contains("标签") }
        precondition(comboField != nil, "Missing category combo box")
        click(comboField!)
        try await Task.sleep(for: .milliseconds(400))
        precondition(findMarker(panel.contentView!, "plugin-combo-option-工作") != nil,
                     "Focusing the category field must open the existing tag suggestions")
        try await capture("tag-suggest")
        // Typed text that matches no existing tag offers to create it.
        model.snippetForm?.draft.attributes = [SnippetCommand.categoryField: "新标签"]
        try await Task.sleep(for: .milliseconds(400))
        precondition(findMarker(panel.contentView!, "plugin-combo-create") != nil,
                     "Typing an unmatched tag must offer to create it")
        try await capture("tag-create")
        model.snippetForm?.draft.name = "草稿"
        press(kVK_Escape, flags: [])
        precondition(model.selectedSnippet?.name == meeting.name)
        press(kVK_Return, flags: [])
        precondition(model.snippetForm?.arguments.count == 2)
        try await capture("arguments")
        press(kVK_Tab, flags: [])
        press(kVK_DownArrow, flags: [])
        precondition(model.snippetForm?.values["会议"] == "需求评审")
        press(kVK_Escape, flags: [])
        for _ in 0..<20 {
            if !panel.isKeyWindow { panel.makeKey() }
            if (panel.firstResponder as? NSTextView)?.isFieldEditor == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition((panel.firstResponder as? NSTextView)?.isFieldEditor == true)
        let dialogs = Confirmation()
        let previous = AppDialog.presenter
        AppDialog.presenter = dialogs
        defer { AppDialog.presenter = previous }
        press(kVK_ANSI_X, flags: .control)
        try await Task.sleep(for: .milliseconds(100))
        precondition(dialogs.count == 1 && model.selectedSnippet?.id == meeting.id)
        dialogs.response = .alertFirstButtonReturn
        press(kVK_ANSI_X, flags: .control)
        try await Task.sleep(for: .milliseconds(100))
        precondition(dialogs.count == 2 && !app.snippets.contains { $0.id == meeting.id })
        model.inputText = "记录"
        precondition(model.results.count == 4)
        model.setFilter(.all, query: "新建片段")
        try await Task.sleep(for: .milliseconds(300))
        guard let index = model.results.firstIndex(where: { $0.target.kind == "search-command" && $0.target.identifier == "snippet-create" }) else {
            preconditionFailure("Missing Create Snippet command")
        }
        model.capturePasteTarget(target)
        model.selection = index
        model.submit(.executeSelection)
        precondition(model.snippetForm?.draft.content == "此段")
        model.closeForm()
        let dynamic = Snippet(name: "选区", content: "{selection}:{argument:姓名}")
        model.runSnippet(dynamic, copy: true)
        precondition(model.snippetForm?.arguments.first?.name == "姓名")
        model.closeForm()
        let saved = LauncherActionShortcut(code: 7, modifiers: 768, label: "⇧⌘ X")
        app.preferences.snippetHotKeys["test"] = saved
        precondition(ShortcutCoordinator.conflictingTitle(in: app.preferences, for: .snippet("other"),
                                                          code: saved.code, modifiers: saved.modifiers) != nil)
    }
}
