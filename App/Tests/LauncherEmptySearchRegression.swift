import Adapters
import AppKit
import Contacts
import Contracts
import DirectActions
import LocalStore
import Search
import SwiftUI
import ToolService

private struct CategoryFixture: SearchProvider {
    let source: SearchSource
    let rows: [SearchResult]

    func search(_ query: String, limit: Int) async -> [SearchResult] {
        try? await Task.sleep(for: .milliseconds(20))
        return Array(rows.filter { query.isEmpty || $0.title.contains(query) }.prefix(limit))
    }
}

/// Renders the actual launcher without ordering a window or using the system clipboard.
@main @MainActor
private enum LauncherEmptySearchRegression {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                for name in [NSAppearance.Name.aqua, .darkAqua] {
                    app.appearance = NSAppearance(named: name)
                    try await check(name)
                }
                precondition(Keychain.systemOperationCount == 0)
                print("PASS: launcher empty search, recovery and offscreen rendering in both appearances")
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func require(_ condition: Bool, line: Int = #line) throws {
        if !condition {
            throw NSError(domain: "LauncherEmptySearchRegression", code: line,
                          userInfo: [NSLocalizedDescriptionKey: "Empty search assertion failed at line \(line)"])
        }
    }

    static func checkContacts(app: AppModel, panel: LauncherPanel, presentation: LauncherPresentationState,
                              appearance: NSAppearance.Name) async throws {
        let photo = NSImage(named: "AskyLauncherMark")?.tiffRepresentation
        try require(photo != nil)
        let names = ["Alex Chen", "Alex Diaz", "Alex Li", "Alex Park", "陈晓", "林悦", "叶青", "周舟"]
        var people = names.enumerated().compactMap { index, name in
            var person = ContactsBridge.Person(
                id: "fixture-\(index)", name: name, nickname: "Lex",
                phones: [" 555-0100 ", "", "+1 (555) 0123", "555-0100", "+1 (555) 0123 "],
                emails: ["one@example.org", "  ", " two+tag@example.org ", "one@example.org", "two+tag@example.org"],
                organization: "Studio", thumbnailImageData: index == 0 ? photo : nil
            )
            person.isMyCard = index == 0
            return ContactsSearchProvider.result(person, browsing: true)
        }
        people[4].contact = .init(
            phoneFields: [.init("555-0101", label: CNLabelPhoneNumberMobile), .init("555-0102", label: CNLabelPhoneNumberMobile)],
            emailFields: [], thumbnailImageData: nil, browseSection: "C"
        )
        people[5].contact = .init(phoneFields: [], emailFields: [], thumbnailImageData: nil, browseSection: "L",
                                  additionalFields: [.init("@lin_home", label: "Telegram"), .init("@lin_studio", label: "Telegram"),
                                                     .init("https://example.org", label: "主页")])
        people[6].contact = .init(phoneFields: [], emailFields: [], thumbnailImageData: nil, browseSection: "Y")
        let application = SearchResult(source: .app, target: TargetRef(kind: "app", identifier: "/Alex.app"),
                                       title: "Alex", actions: [.open], score: 1)
        var copied: [String] = []
        var opened: [URL] = []
        let model = LauncherModel(app: app, searchProviders: [
            CategoryFixture(source: .contact, rows: people), CategoryFixture(source: .app, rows: [application])
        ], chromeBookmarkAccessAllowed: false, transientCopier: { copied.append($0); return true },
           resultCopier: { _ in preconditionFailure("Contact copy must be transient") },
           urlOpener: { opened.append($0); return true })
        var permission = PermissionState.notDetermined
        var requests = 0
        model.supportsFaceTimeAudio = true
        model.contactsPermission = { permission }
        model.requestContactsPermission = {
            requests += 1
            try? await Task.sleep(for: .milliseconds(30))
            permission = requests == 1 ? .denied : .authorized
            return permission
        }
        func settle() async throws {
            for _ in 0..<150 where model.isSearching { try await Task.sleep(for: .milliseconds(20)) }
            try require(!model.isSearching)
        }
        try require(PanelCommand.launcherCommands.filter { $0.id == "contacts" } == [.contacts])
        try require(PanelCommand.contacts.filter == .contacts && app.commandKeyword("contacts") == "contact")
        for query in ["con", "contact", "contacts", "newcon", "newcontact", "cre con", "con cre", "con new",
                      "新建联系人", "添加联系人", "创建联系人", "Create Contact", "New Contact", "Add Contact"] {
            model.query = query
            try require(model.results.contains { $0.target.identifier == "contacts-create" })
        }
        model.query = "con"
        try require(model.results.contains { $0.target.kind == "search-command" && $0.target.identifier == "contacts" })
        try require(model.results.contains { $0.target.identifier == "contacts-create" })
        try require(model.results.contains { $0.target.identifier == "contacts-manage" })
        try require(model.results.contains { $0.target.identifier == "source:contacts" })
        model.query = "co"
        try require(!model.results.contains { $0.target.identifier == "contacts-create" })
        for query in ["quicklink", "quicklinks"] {
            model.query = query
            try require(model.results.contains { $0.target.identifier == "quickLinks" })
            try require(model.results.contains { $0.target.identifier == "quicklink-create" })
        }
        app.preferences.notepadEnabled = true
        for query in ["note", "notes"] {
            model.query = query
            try require(model.results.contains { $0.target.identifier == "notepad" })
            try require(model.results.contains { $0.target.identifier == "notepad-create" })
            try require(model.results.contains { $0.target.identifier == "notepad-search" })
        }
        for query in ["event", "events"] {
            model.query = query
            try require(model.results.contains { $0.target.identifier == "calendar" })
            try require(model.results.contains { $0.target.identifier == "calendar-create" })
            try require(model.results.contains { $0.target.identifier == "calendar-search" })
        }
        try require(!BuiltInCommandMatcher.matches(query: "con", in: ["icon", "second"]))
        try require(!BuiltInCommandMatcher.matches(query: "@contacts", in: ["contacts", "create contact"]))
        for query in ["con", "contact", "contacts", "管理联系人", "联系人设置", "Manage Contacts"] {
            model.query = query
            try require(model.results.contains { $0.target.identifier == "contacts-manage" })
        }
        for query in ["con", "contact", "contacts", "联系人", "通讯录"] {
            model.query = query
            try require(model.results.contains { $0.target.kind == "search-command" && $0.target.identifier == "contacts" })
        }
        model.query = "@contacts"
        try require(model.results.first?.target.identifier == "source:contacts")
        for state in [PermissionState.notDetermined, .denied, .restricted] {
            permission = state
            model.query = "Alex"
            try await settle()
            try require(model.results.first == application && !model.results.contains { $0.source == .contact })
            try require(requests == 0)
        }

        model.query = "contact "
        try require(model.filter == .contacts && !model.usesSplitResultLayout)
        try require(model.results.map(\.target.kind) == [ContactsLauncherDomain.permissionKind])
        try require(model.primaryLauncherAction?.title == "前往系统权限" && model.secondaryActions.first?.actionIcon == .command(.contactsCreate))
        permission = .notDetermined
        model.update()
        model.inputText = "Alex"
        try await settle()
        try require(requests == 1 && model.results.map(\.target.kind) == [ContactsLauncherDomain.permissionKind])
        permission = .notDetermined
        model.update()
        model.inputText = "Alex Chen"
        try await settle()
        try require(requests == 2 && model.results == [people[0]])
        try require(model.usesSplitResultLayout && model.selectedSplitResult == people[0])
        model.inputText = "nobody"
        try await settle()
        try require(model.results.isEmpty && model.emptySearchTitle == L10n.text("无匹配结果"))
        try require(!model.usesSplitResultLayout && model.selectedSplitResult == nil)
        model.inputText = ""
        try await settle()
        try require(model.results == people && model.selectedActionResult?.subtitle == "Studio")
        let myCard = L10n.text("我的名片", table: .launcher)
        try require(model.selectedSplitResult?.contact?.isMyCard == true)
        try require(people[0].launcherRowAccessibilityLabel.contains(myCard))
        try require(people[1].launcherRowAccessibilityLabel == people[1].title)
        try require(model.selectedSplitResult?.contact?.phones == ["555-0100", "+1 (555) 0123"])
        try require(model.selectedSplitResult?.contact?.emails == ["one@example.org", "two+tag@example.org"])
        model.move(1)
        try require(model.selectedSplitResult == people[1] && model.selectedActionResult == people[1])
        model.move(-1)
        try require(model.selectedSplitResult == people[0])
        model.onAskAI = { _ in preconditionFailure("Contacts must stay local") }
        model.submit(.submitToAI)
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = view
        func snapshotContact(_ name: String) async throws {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(170))
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(filePath: "build/\(name)-\(appearance.rawValue).png"))
            try require(!panel.isVisible && !NSApp.isActive)
        }
        try await snapshotContact("contacts")
        model.move(4)
        try require(model.selectedSplitResult == people[4] && model.selectedActionResult == people[4])
        try await snapshotContact("contacts-mobile")
        try require(model.toggleActionsMenu())
        model.actionSearchQuery = "555-0102"
        try require(model.filteredSecondaryActions.count == 5)
        model.performHighlightedAction()
        try require(copied == ["555-0102"])
        model.move(1)
        try await snapshotContact("contacts-telegram")
        try require(model.toggleActionsMenu())
        model.actionSearchQuery = "Telegram"
        try require(model.filteredSecondaryActions.count == 2)
        model.move(1)
        model.performHighlightedAction()
        try require(copied == ["555-0102", "@lin_studio"])
        copied.removeAll()

        model.move(1)
        try require(model.toggleActionsMenu())
        try await snapshotContact("contacts-name-actions")
        let bare = model.secondaryActions
        try require(bare.count == 5 && bare.last?.isNegative == true)
        guard let link = bare.first(where: { if case .copyCommandLink = $0.kind { true } else { false } }),
              let edit = bare.first(where: { if case .editContact = $0.kind { true } else { false } }),
              let delete = bare.last else { throw CocoaError(.coderValueNotFound) }
        model.performLauncherAction(link)
        try require(copied == ["asky://contact/fixture-6"])
        copied.removeAll()
        var savedID: String?
        model.loadContactEdit = { _, id in
            var draft = ContactsBridge.NewContact()
            draft.familyName = "叶"
            draft.givenName = "青"
            draft.phones = [.init(.custom("Studio"), "555-0104")]
            return .init(id: id, original: draft)
        }
        model.saveContactEdit = { _, edit, draft in
            guard draft.givenName == "清" else { throw CocoaError(.coderInvalidValue) }
            savedID = edit.id
        }
        model.performLauncherAction(edit)
        for _ in 0..<40 where model.activeForm == nil { try await Task.sleep(for: .milliseconds(10)) }
        guard case .contact(let editor) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        try require(editor.edit?.id == "fixture-6" && editor.input.givenName == "青")
        try await snapshotContact("contacts-edit")
        editor.input.givenName = "清"
        editor.submit(model)
        for _ in 0..<40 where model.activeForm != nil { try await Task.sleep(for: .milliseconds(10)) }
        try await settle()
        try require(savedID == "fixture-6" && model.activeForm == nil)
        model.showLinkedContact(people[6])
        try require(model.results == [people[6]] && model.selectedSplitResult == people[6])
        var removed: [String] = []
        model.removeContact = { _, id, _ in removed.append(id) }
        model.confirmContactDeletion = { _ in false }
        model.performLauncherAction(delete)
        while model.isConfirmingAction { try await Task.sleep(for: .milliseconds(10)) }
        try require(removed.isEmpty)
        model.confirmContactDeletion = { _ in permission = .denied; return true }
        model.performLauncherAction(delete)
        while model.isConfirmingAction { try await Task.sleep(for: .milliseconds(10)) }
        try require(removed.isEmpty && model.commandLink(for: people[6]) == nil)
        permission = .authorized
        model.confirmContactDeletion = { $0 == "叶青" }
        model.performLauncherAction(delete)
        while model.isConfirmingAction { try await Task.sleep(for: .milliseconds(10)) }
        try require(removed == ["fixture-6"])
        try await settle()
        model.inputText = "Alex"
        try await settle()
        try require(model.usesSplitResultLayout && model.selectedSplitResult == people[0])
        try require(model.primaryLauncherAction?.actionIcon == .application(bundleID: "com.apple.AddressBook"))
        model.submit(.executeSelection)
        try require(opened.map(\.absoluteString) == ["addressbook://fixture-0"])
        try require(model.toggleActionsMenu())
        model.actionSearchQuery = "two+tag"
        try require(model.filteredSecondaryActions.count == 5)
        model.closeActionsMenu()
        let actions = model.secondaryActions
        try require(actions.last?.isNegative == true)
        for action in actions {
            let icon = LauncherActionsMenu.icon(for: action)
            switch action.kind {
            case .createContact:
                try require(action.actionIcon == .command(.contactsCreate) && action.shortcut == "⌘ N")
                model.performLauncherAction(action)
                guard case .contact(let form) = model.activeForm else { throw CocoaError(.coderInvalidValue) }
                try require(!form.direct)
                try await snapshotContact("contact-form")
                model.closeForm()
                try require(model.filter == .contacts)
                continue
            case .result(.copy(let value)):
                try require(icon == .glyph("copy") && (action.localizedTitle.contains(value) || value == people[0].title))
            case .result(.openURL(let url)):
                try require(icon == .defaultAppForURL(url))
            case .editContact, .deleteContact, .copyCommandLink:
                continue
            default:
                try require(false)
            }
            model.performLauncherAction(action)
            if case .result(.copy) = action.kind {
                try require(model.toast?.message == L10n.text("已复制"))
            }
        }
        try require(copied == ["Alex Chen", "555-0100", "+1 (555) 0123", "one@example.org", "two+tag@example.org", "Studio", "Lex"])
        try require(opened.count == 17 && Set(opened).count == opened.count)
        try require(opened.contains { $0.absoluteString == "sms:two+tag@example.org" })
        model.setFilter(.all, query: "Alex")
        try await settle()
        try require(model.results.first == application && model.results.filter { $0.source == .contact }.count == 4)
        try require(!model.usesSplitResultLayout && model.selectedSplitResult == nil)
        model.query = "@contacts"
        try await settle()
        try require(model.results.first?.target.identifier == "source:contacts")
        model.setFilter(.contacts, query: "Alex")
        model.reset()
        try await Task.sleep(for: .milliseconds(120))
        try require(model.results.isEmpty && model.batches.isEmpty && model.contactsPermissionTask == nil)
        let empty = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        empty.contactsPermission = { .authorized }
        empty.setFilter(.contacts, query: "")
        try require(empty.emptySearchTitle == L10n.text("暂无联系人", table: .launcher))
        try require(empty.secondaryActions.first?.actionIcon == .command(.contactsCreate))
        app.preferences.contactsEnabled = false
        defer { app.preferences.contactsEnabled = true }
        model.setFilter(.all, query: "Alex")
        try await settle()
        try require(!model.results.contains { $0.source == .contact })
        for keyword in ["contact", "newcontact", "contacts"] {
            model.query = keyword
            try require(!model.results.contains { ContactsCommand(rawValue: $0.target.identifier) != nil && $0.target.kind == "search-command" })
        }
        model.setFilter(.contacts, query: "")
        try require(model.filter == .all && requests == 2)
    }

    static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-empty-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        // Scope availability is independent of the injected providers below.
        app.browserSearch.tabsEnabled = [.chrome]
        app.browserSearch.bookmarkEnabled = [.chrome]
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        try require(model.emptySearchTitle == nil && model.emptySearchSymbol == .search)
        model.setFilter(.plugins, query: "")
        try require(model.emptySearchSymbol == .plugin)
        model.reset()
        model.query = "calc "
        // A cold history snapshot is loaded asynchronously, as is a later invalidation.
        await model.calculatorHistoryTask?.value
        try require(model.emptySearchTitle == L10n.text("暂无计算与换算记录", table: .launcher))
        ToolService.saveCalculatorHistory(expression: "2 + 3", result: "5", in: app.store)
        model.inputText = "阿飞"
        await model.calculatorHistoryTask?.value
        try require(model.results.map(\.target.kind) == ["scoped-ask-ai"])
        try require(model.emptySearchTitle == nil && model.status == nil)

        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.hasExpanded = true
        let panel = LauncherPanel()
        try require(panel.frame.height == LauncherLayout.inputHeight)
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        var searchField: NSTextField?
        let view = NSHostingView(rootView: LauncherView(model: model, presentation: presentation,
                                                       onSearchFieldCreated: { searchField = $0 })
            .background(Color(nsColor: .windowBackgroundColor),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)))
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        guard let field = searchField else { throw CocoaError(.coderValueNotFound) }
        // A scoped query starts in the same column as result titles.
        let iconX = LauncherLayout.listHorizontalPadding + LauncherLayout.rowHorizontalPadding
        try require(iconX == 18 && LauncherLayout.listHorizontalPadding == 8)
        let titleX = iconX + LauncherLayout.rowIconSize + LauncherLayout.rowIconSpacing
        func textOrigin(_ field: NSTextField) -> CGFloat {
            // AppKit extends the field frame beyond its alignment rectangle.
            field.convert(field.bounds, to: nil).minX + field.alignmentRectInsets.left
        }
        try require(abs(textOrigin(field) - titleX) <= 1)
        try require(field.font?.pointSize == 18)
        let placeholderFont = field.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try require(placeholderFont == field.font)
        try require(abs(panel.frame.height - field.convert(field.bounds, to: nil).midY - LauncherLayout.inputHeight / 2) <= 1)
        try require(field.bounds.height >= field.intrinsicContentSize.height)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(filePath: "build/empty-search-\(appearance.rawValue).png"))
        try require(!panel.isVisible && !NSApp.isActive && presentation.statusHeight == 0)

        model.inputText = ""
        try require(model.results.count == 1 && model.emptySearchTitle == nil)
        for filter in [LauncherFilter.applications, .shortcuts, .quickLinks, .conversion, .currency, .files] {
            model.setFilter(filter, query: "")
            try require(model.results.isEmpty && model.emptySearchTitle != nil)
        }
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!
        }
        func searchFields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap { searchFields(in: $0) }
        }
        func snapshot(_ content: NSView, _ name: String, expanded: Bool) async throws {
            content.layoutSubtreeIfNeeded()
            let duration = expanded ? SettingsChoiceLayout.openAnimationDuration : SettingsChoiceLayout.closeAnimationDuration
            try await Task.sleep(for: .seconds(duration + 0.1))
            content.layoutSubtreeIfNeeded()
            try require(!panel.isVisible && !NSApp.isActive)
            if expanded {
                guard let filter = searchFields(in: content).first(where: { $0.placeholderString == L10n.text("搜索…") }) else {
                    throw CocoaError(.coderValueNotFound)
                }
                try require(filter.font?.pointSize == 14 && !filter.isBordered && !filter.drawsBackground)
                let rect = filter.convert(filter.bounds, to: nil)
                // The Select expands in place, so its query field stays inside the launcher header.
                try require(panel.frame.height - rect.midY < LauncherLayout.inputHeight)
            }
            guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            content.cacheDisplay(in: content.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(
                to: URL(filePath: "build/\(name)-\(appearance.rawValue).png"))
        }
        model.inputText = "absent"
        try await snapshot(view, "file-idle", expanded: false)
        try require(model.handleActionKey(key(35, .command)) && model.typeMenu.isPresented)
        try require(model.handleActionKey(key(125)) && model.typeMenu.highlighted == .file)
        try await snapshot(view, "file-types", expanded: true)
        model.typeMenu.query = "PDF"
        try await snapshot(view, "file-types-query", expanded: true)
        try require(model.typeMenu.matches == [.pdf] && model.inputText == "absent")
        try require(model.handleActionKey(key(36)) && model.fileType == .pdf && !model.typeMenu.isPresented)
        try require(model.inputText == "absent")
        try await snapshot(view, "file-filtered", expanded: false)
        model.leaveCommand()
        try require(model.filter == .files && model.fileType == .all && model.inputText == "absent")
        try require(model.emptySearchTitle == L10n.text("无匹配结果"))
        model.folderStack.append((root, model.inputText))
        model.inputText = "absent-file"
        try require(model.isSearching && model.emptySearchTitle == nil)
        for _ in 0..<100 where model.isSearching {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(model.emptySearchTitle == L10n.text("文件夹中没有匹配项目"))
        model.status = "Access denied"
        try require(model.emptySearchTitle == nil)
        model.reset()
        try require(!model.handleActionKey(key(35, .command)) && !model.typeMenu.isPresented)
        model.query = "unmatched-\(UUID())"
        try require(model.results.first?.source == .askAI && model.emptySearchTitle == nil)

        view.layoutSubtreeIfNeeded()
        guard let rootField = searchField else { throw CocoaError(.coderValueNotFound) }
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        try require(!model.showsBackButton && !model.showsScopeIcon)

        model.inputText = ""
        view.layoutSubtreeIfNeeded()
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        for (prefix, placeholder) in [("go ", "Google 搜索"), ("> ", "终端命令"), ("ai ", "询问 AI")] {
            model.inputText = prefix
            view.layoutSubtreeIfNeeded()
            try require(!model.showsBackButton && model.showsScopeIcon)
            try require(rootField.placeholderAttributedString?.string == L10n.text(placeholder))
            try require(abs(textOrigin(rootField) - titleX) <= 1)
            try require(model.backspaceOnEmptyInput())
        }
        for (prefix, placeholder) in [("file ", "搜索文件"), ("app ", "搜索应用"), ("ql ", "搜索快速链接"), ("sc ", "搜索快捷指令"), ("calc ", "计算与换算历史"), ("st ", "搜索开启的标签页")] {
            model.inputText = prefix
            view.layoutSubtreeIfNeeded()
            try require(model.showsBackButton && !model.showsScopeIcon)
            try require(rootField.placeholderAttributedString?.string == L10n.text(placeholder))
            try require(abs(textOrigin(rootField) - titleX) <= 1)
            model.navigateBack()
            try require(!model.showsBackButton && !model.showsScopeIcon)
        }
        model.folderStack.append((root, ""))
        view.layoutSubtreeIfNeeded()
        try require(model.showsBackButton && !model.showsScopeIcon)
        try require(rootField.placeholderAttributedString?.string == L10n.format("在 %@ 中搜索", table: .launcher, root.lastPathComponent))
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        model.navigateBack()
        try require(model.folderScope == nil && !model.showsBackButton)

        // Exercise the built-in snippets browser header.
        model.filter = .snippets
        presentation.hasExpanded = true
        view.layoutSubtreeIfNeeded()
        try require(model.showsBackButton && !model.showsScopeIcon)
        try require(abs(textOrigin(rootField) - titleX) <= 1)
        try require(model.backspaceOnEmptyInput() && !model.showsBackButton)

        // Real indexed files and local browser fixtures. No Chrome access or system shortcut execution.
        let folder = root.appending(path: "Files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["Notes.md", "Report.txt", "Roadmap.md"] {
            try Data("Asky\n\nSearch, clipboard, and AI in one native macOS launcher.".utf8).write(to: folder.appending(path: name))
        }
        let files = SpotlightProvider(timeout: .milliseconds(80), cacheDirectory: root.appending(path: "Index"),
                                      hasFullDiskAccess: { true }, settings: { ([folder], []) })
        files.refreshIndex()
        for _ in 0..<100 where !files.localIndex.hasReadySnapshot { try await Task.sleep(for: .milliseconds(20)) }
        try require(files.localIndex.hasReadySnapshot)
        let bookmarks = ChromeBookmarksProvider(load: {
            ChromeBookmarkService.decode(Data(#"{"roots":{"bookmark_bar":{"children":[{"type":"url","name":"SwiftUI","url":"https://developer.apple.com/documentation/swiftui"},{"type":"url","name":"GitHub Docs","url":"https://github.com/github/docs","date_added":"13300000000000000"}]}}}"#.utf8))
        })
        let tabs = (0..<45).map { index in
            SearchResult(source: .chromeTab, target: TargetRef(kind: "chromeTab", identifier: "1:\(index)"),
                         title: "Project \(index)", subtitle: "https://example.org/project/\(index)", actions: [.switchTo])
        }
        let shortcut = SearchResult(source: .shortcut, target: TargetRef(kind: "shortcut", identifier: "Focus"),
                                    title: "Focus", actions: [.runShortcut(name: "Focus")])
        let browser = LauncherModel(app: app, searchProviders: [
            files, bookmarks, CategoryFixture(source: .chromeTab, rows: tabs),
            CategoryFixture(source: .shortcut, rows: [shortcut]),
            AppsProvider(roots: [], extraApps: [URL(filePath: "/System/Library/CoreServices/Finder.app")])
        ], chromeBookmarkAccessAllowed: true)
        let secondary = NSHostingView(rootView: LauncherView(model: browser, presentation: presentation)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = secondary
        func settle() async throws {
            for _ in 0..<150 where browser.isSearching { try await Task.sleep(for: .milliseconds(20)) }
            try require(!browser.isSearching)
        }
        for (prefix, count) in [("file", 3), ("app", 1), ("sc", 1), ("bm", 2), ("st", 45)] {
            browser.reset()
            browser.inputText = prefix + " "
            try await settle()
            try require(browser.results.count == count && browser.emptySearchTitle == nil && browser.selection == 0)
            try require(browser.usesSplitResultLayout == (prefix == "file"))
            if prefix == "bm" { try require(browser.results.first?.title == "GitHub Docs") }
            if prefix == "file" {
                try require(browser.selectedSplitResult?.primaryAction == .open)
                browser.move(1)
                try require(browser.selectedSplitResult == browser.results[1])
            }
            try await snapshot(secondary, "browse-" + prefix, expanded: false)
            browser.inputText = "not-a-match-xyz"
            try await settle()
            if prefix == "sc" || prefix == "bm" || prefix == "st" {
                try require(browser.results.map(\.target.kind) == ["scoped-ask-ai"] && browser.emptySearchTitle == nil)
            } else {
                try require(browser.results.isEmpty && browser.emptySearchTitle == L10n.text("无匹配结果"))
            }
            browser.inputText = ""
            try await settle()
            try require(browser.results.count == count && browser.selection == 0)
        }
        browser.inputText = ""
        browser.navigateBack()
        try await Task.sleep(for: .milliseconds(100))
        try require(!browser.hasScope && !browser.results.contains { $0.source == .chromeTab })
        app.preferences.quicklinks = [
            Quicklink(name: "Docs", template: "https://example.org/docs", keyword: "docs", iconSymbol: "book", tag: "工作"),
            Quicklink(name: "Linear", template: "https://linear.app/search?q={query}", tag: "工作"),
            Quicklink(name: "Projects", template: "~/Projects", iconSymbol: "folder", tag: "项目")
        ]
        browser.inputText = "ql "
        try require(browser.usesSplitResultLayout && browser.selectedSplitResult?.title == "Docs")
        try await snapshot(secondary, "browse-ql", expanded: false)
        try require(browser.handleActionKey(key(35, .command)) && browser.tagMenu.isPresented)
        try await snapshot(secondary, "browse-ql-tags", expanded: true)
        browser.tagMenu.query = "项目"
        try require(browser.handleActionKey(key(36)) && browser.selectedTags == ["项目"])
        try require(browser.handleActionKey(key(53)) && !browser.tagMenu.isPresented)
        try require(browser.results.count == 1 && browser.selectedSplitResult?.title == "Projects")
        try await snapshot(secondary, "browse-ql-filtered", expanded: false)
        browser.inputText = "docs"
        try require(browser.results.isEmpty && browser.primaryLauncherAction != nil && browser.emptySearchSymbol == .quicklinks)
        try await snapshot(secondary, "browse-ql-empty", expanded: false)
        browser.reset()

        try await checkContacts(app: app, panel: panel, presentation: presentation, appearance: appearance)

        let clipboard = ClipboardController(app: app)
        let history = NSHostingView(rootView: ClipboardHistoryView(controller: clipboard))
        panel.contentView = history
        history.layoutSubtreeIfNeeded()
        guard let clipboardField = searchFields(in: history).first else { throw CocoaError(.coderValueNotFound) }
        try require(abs(textOrigin(clipboardField) - titleX) <= 1)
        for scope in ClipboardAccess.SearchScope.allCases.dropFirst() {
            clipboard.enterScope(scope)
            history.layoutSubtreeIfNeeded()
            try require(abs(textOrigin(clipboardField) - titleX) <= 1)
            try require(clipboard.backspaceOnEmpty())
            history.layoutSubtreeIfNeeded()
            try require(abs(textOrigin(clipboardField) - titleX) <= 1)
        }
        try require(!panel.isVisible && !NSApp.isActive)
        for word in ["txt", "img", "file", "vid", "src"] {
            clipboard.query = word + " sample"
            try require(clipboard.scope == .all && clipboard.query == word + " sample")
        }
        try await snapshot(history, "clipboard-idle", expanded: false)
        clipboard.isActionsMenuPresented = true
        try require(clipboard.handleActionKey(key(35, .command)) && !clipboard.isActionsMenuPresented)
        try require(clipboard.typeMenu.matches == [.all, .text, .image, .file, .link, .email, .video])
        let firstRevision = clipboard.typeMenu.scrollRevision
        try require(clipboard.handleActionKey(key(126)) && clipboard.typeMenu.highlighted == .all)
        try require(clipboard.typeMenu.scrollRevision == firstRevision)
        for option in clipboard.typeMenu.matches.dropFirst() {
            try require(clipboard.handleActionKey(key(125)) && clipboard.typeMenu.highlighted == option)
        }
        let lastRevision = clipboard.typeMenu.scrollRevision
        try require(clipboard.handleActionKey(key(125)) && clipboard.typeMenu.highlighted == .video)
        try require(clipboard.typeMenu.scrollRevision == lastRevision)
        try await snapshot(history, "clipboard-types", expanded: true)
        try require(clipboard.typeMenu.isPresented)
        clipboard.typeMenu.query = "zzzzzz"
        try require(clipboard.handleActionKey(key(36)) && clipboard.typeMenu.isPresented)
        try require(clipboard.handleActionKey(key(53)) && !clipboard.typeMenu.isPresented)
        try require(clipboard.scope == .all && clipboard.query == "src sample")
        try require(clipboard.handleActionKey(key(35, .command)))
        clipboard.typeMenu.query = LauncherTypeLabel.image.title
        try require(clipboard.handleActionKey(key(36)) && clipboard.scope == .image)
        try require(clipboard.query == "src sample" && !clipboard.typeMenu.isPresented)
        try await snapshot(history, "clipboard-filtered", expanded: false)
        clipboard.escape()
        try require(clipboard.query == "src sample" && clipboard.scope == .all)
        try require(app.preferences.localShortcutConflict(for: .copyPath, editing: .typeFilter) != nil)
        try require(app.preferences.localShortcutConflict(for: app.preferences.shortcut(.delete), editing: .typeFilter) != nil)
        for query in ["empty-one", "empty-two"] {
            clipboard.query = query
            try require(clipboard.isLoading && !clipboard.hasLoadedOnce)
            for _ in 0..<100 where clipboard.isLoading {
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(clipboard.hasLoadedOnce && clipboard.items.isEmpty && !clipboard.isVisible)
        }
    }
}
