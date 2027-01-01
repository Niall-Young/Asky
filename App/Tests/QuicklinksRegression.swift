import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import Router
import Search
import ToolService

@main @MainActor
enum QuicklinksRegression {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "QuicklinksRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                print("Quicklinks native regression passed, isActive=false Keychain=0")
                exit(0)
            } catch {
                fputs("Quicklinks regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    private static func verifyCommands(app: AppModel, model: LauncherModel) throws {
        let commands = ["quickLinks", "quicklink-create"]
        try require(AppModel.quicklinkCommandIDs == commands, "Quicklinks command order")
        for id in commands {
            let destination = SettingsDestination.commands(tab: .quicklinks, editCommandID: id)
            let matches = SettingsSearchIndex.search(app.commandKeyword(id), app: app).filter { $0.id == "cmd-search-" + id }
            try require(!app.isStandaloneSearchCommand(id) && app.searchCommandDestination(id) == destination
                        && matches.count == 1 && matches.first?.destination == destination,
                        "Settings must route to the Quicklinks row for " + id)
        }
        try require(app.isStandaloneSearchCommand("link"), "Open Link belongs to general commands")
        model.setFilter(.all, query: "link")
        try require(model.results.first?.title == L10n.text("打开链接"), "Open Link label")
        model.submit(.executeSelection)
        model.inputText = "example.com"
        try require(model.isLinkScope && model.results.first?.source == .link, "Open Link must parse a plain URL")
        model.submit(.executeSelection)
        model.setFilter(.all, query: "ql")
        try require(model.results.first?.title == L10n.text("搜索快速链接"), "Search Quicklinks label")
        model.submit(.executeSelection)
        try require(model.filter == .quickLinks && model.results.count == app.preferences.quicklinks.count,
                    "Search Quicklinks lists saved entries")

        try require(!AppModel.searchCommands.contains { $0.2 == "@quicklinks" }
                    && !PanelCommand.keywordCommands.contains { app.commandKeyword($0.id) == "@quicklinks" },
                    "Quicklinks AI is a Launcher mention, not a configurable command")
        var handoffs: [AgentDraftHandoff] = []
        let originalAsk = model.onAskAI
        model.onAskAI = { _ in preconditionFailure("Unexpected unscoped AI request") }
        model.onAskAIHandoff = { handoffs.append($0) }
        defer {
            model.onAskAIHandoff = nil
            model.onAskAI = originalAsk
        }
        model.setFilter(.all, query: "@quicklinks")
        try require(model.results.first?.target.identifier == "source:quicklinks", "Quicklinks AI mention")
        model.submit(.executeSelection)
        model.setFilter(.all, query: "@quicklinks Linear")
        let previousQuestion = model.results.first
        model.submit(.executeSelection)
        try require(handoffs.map(\.prompt) == ["", "Linear"]
                    && handoffs.allSatisfy { $0.capabilityTags.map(\.source) == [.quicklinks] },
                    "The mention and inline question must use Quicklinks context")
        app.settings.enabledSources.remove(.quicklinks)
        if let previousQuestion { model.execute(previousQuestion, action: previousQuestion.primaryAction) }
        model.setFilter(.all, query: "@quicklinks")
        try require(!model.results.contains { $0.target.identifier == "source:quicklinks" }, "Disabled AI source")
        model.setFilter(.quickLinks, query: "")
        try require(model.currentAICapabilityTag(includingSelection: true) == nil
                    && handoffs.count == 2 && !model.results.isEmpty, "Disabled source must block AI only")
        app.settings.enabledSources.insert(.quicklinks)
        model.setFilter(.all, query: "")
    }

    private static func verifyApplicationPicker() throws {
        let chrome = "/Applications/Google Chrome.app"
        let notes = "/System/Applications/Notes.app"
        let saved = "/Volumes/Tools/Reader.app"
        let form = QuicklinkForm(Quicklink(name: "Docs", template: "example.org", applicationPath: saved))
        let menu = QuicklinkApplicationMenu()
        menu.update(apps: [("备忘录", notes), ("Google Chrome", chrome)], defaultPath: chrome, selected: saved)
        menu.open(selected: form.applicationPath)
        try require(menu.highlighted == saved && menu.results.contains { $0.id == saved && $0.title == "Reader" },
                    "keep saved apps outside the current index")
        try require(menu.results.first?.isDefault == true && menu.results.first?.iconPath == chrome,
                    "show the system handler first")

        func key(_ code: Int) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                        isARepeat: false, keyCode: UInt16(code))!
            return menu.handleKey(event) { form.applicationPath = $0 }
        }
        menu.query = "CHRO google"
        try require(menu.results.map(\.id) == ["", chrome], "following the default and pinning Chrome are distinct")
        try require(key(kVK_DownArrow) && key(kVK_Return) && form.draft.applicationPath == chrome, "pin the handler")
        menu.query = "beiwanglu"
        try require(menu.results.map(\.id) == [notes] && key(kVK_Return) && form.draft.applicationPath == notes,
                    "search localized app names by Pinyin")
        menu.query = "no-such-application"
        try require(menu.results.isEmpty && key(kVK_Return) && form.draft.applicationPath == notes, "ignore empty results")
        menu.open(selected: form.applicationPath)
        try require(menu.query.isEmpty && menu.highlighted == notes, "reopen with the current selection")
        menu.query = "Chrome"
        try require(key(kVK_Return) && form.draft.applicationPath == nil, "restore the system default")
        menu.update(apps: [], defaultPath: nil, selected: "")
        menu.open(selected: "")
        try require(menu.results.count == 1 && menu.results.first?.isDefault == true, "unknown handler fallback")
    }

    private static func run() async throws {
        try verifyApplicationPicker()
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-quicklinks-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Backward-compatible SettingsPreferences decoding without `quicklinks`.
        let legacyJSON = #"{"brandColor":"blue","useNumberGroupingSeparator":true,"aliases":[{"id":"00000000-0000-0000-0000-000000000001","alias":"sf","kind":"app","target":"/Applications/Safari.app"}]}"#
        let decodedLegacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data(legacyJSON.utf8))
        try require(decodedLegacy.brandColor == "blue", "legacy brandColor must survive decode")
        try require(decodedLegacy.useNumberGroupingSeparator, "legacy grouping flag must survive decode")
        try require(decodedLegacy.aliases.count == 1, "legacy aliases must survive decode")
        try require(decodedLegacy.quicklinks.isEmpty, "legacy JSON must default quicklinks to empty")

        // 2. Add, persist, edit, and delete Quicklinks across AppModel restarts.
        let app = try AppModel(root: root)
        let webLink = Quicklink(name: "Linear 搜索", template: "https://linear.app/team/search?q={query}", keyword: "lin", iconSymbol: "book", tag: "工作")
        let clipLink = Quicklink(name: "划词翻译", template: "https://translate.google.com/?text={clipboard}&d={date}", keyword: "fy", tag: "工具")
        let localLink = Quicklink(name: "项目目录", template: "~/Projects/{query}", keyword: "proj", tag: "工作")
        let deeplink = Quicklink(
            name: "Obsidian 笔记",
            template: "obsidian://open?vault=Notes&file={query}",
            keyword: "obs",
            applicationPath: "/Applications/Obsidian.app"
        )
        app.preferences.quicklinks = [webLink, clipLink, localLink, deeplink]

        precondition(app.keychain.isIsolated)
        try require(app.quicklinks.search("huacifanyi").first?.quicklink == clipLink, "cached initial Pinyin")
        app.preferences.quicklinks[1].name = "项目"
        try require(app.quicklinks.search("huacifanyi").isEmpty, "rename invalidates old candidate")
        try require(app.quicklinks.search("xiangmu").contains { $0.quicklink.id == clipLink.id }, "new candidate")
        app.preferences.setRecord(.quicklink(clipLink.id), enabled: false)
        try require(!app.quicklinks.quicklinks.contains { $0.id == clipLink.id }, "disabled link invalidates registry")
        app.preferences.setRecord(.quicklink(clipLink.id), enabled: true)
        app.preferences.quicklinks[1] = clipLink
        try require(app.quicklinks.search("huacifanyi").first?.quicklink == clipLink, "restored candidate")

        let reopened = try AppModel(root: root)
        try require(reopened.preferences.quicklinks == [webLink, clipLink, localLink, deeplink],
                    "quicklinks must persist intact across restart")

        // 3. Shared triggers are valid across domains. Only the keyword format is checked.
        let coord = reopened.commandCoordinator
        for keyword in ["go", "ql", ">", "LIN", "lin"] {
            try require(coord.quicklinkKeywordProblem(keyword, excludingQuicklinkID: UUID()) == nil, "allow shared trigger \(keyword)")
        }
        try require(coord.quicklinkKeywordProblem("bad key", excludingQuicklinkID: UUID()) != nil, "must reject whitespace in keyword")
        try require(coord.launcherKeywordProblem("lin", excludingCommandID: "go") == nil, "built-in may share a quicklink trigger")
        try require(coord.aliasProblem("lin", excludingAliasID: UUID()) == nil, "aliases may share a quicklink trigger")
        try require(coord.terminalKeywordProblem("lin") == nil, "terminal may share a quicklink trigger")

        // 3b. Existing links remain usable even if older versions saved them as disabled.
        let legacyLinkJSON = #"{"name":"旧链接","template":"https://example.com/?q={query}","keyword":"old","enabled":false}"#
        let legacyLink = try JSONDecoder().decode(Quicklink.self, from: Data(legacyLinkJSON.utf8))
        reopened.preferences.quicklinks.append(legacyLink)
        try require(reopened.quicklinks.matchInput("old hello")?.0.id == legacyLink.id, "legacy keyword must enter scope")
        try require(reopened.quicklinks.search("旧链接").first?.quicklink.id == legacyLink.id, "legacy link must be searchable")
        try require(PanelCommand.quicklink(legacyLink.id).isAvailable(in: reopened), "legacy link must support shortcuts")
        reopened.preferences.quicklinks.removeLast()
        try require(!PanelCommand.quicklink(legacyLink.id).isAvailable(in: reopened), "deleted link must lose its shortcut")

        // 4. Launcher routing, expansion, Pinyin search, ql filter, path traversal guard, and Cmd+K actions.
        var openedURLs: [URL] = []
        var openedWithApp: [(URL, URL)] = []
        var settingsOpened = 0
        reopened.onOpenSettings = { settingsOpened += 1 }

        let model = LauncherModel(
            app: reopened,
            searchProviders: [],
            chromeBookmarkAccessAllowed: false,
            urlOpener: { url in openedURLs.append(url); return true },
            quicklinkTargetOpener: { target, appURL in openedWithApp.append((target, appURL)) },
            clipboardTextProvider: { "Swift + 中文" }
        )

        let createID = "quicklink-create"
        try verifyCommands(app: reopened, model: model)
        try require(openedURLs.map(\.absoluteString) == ["https://example.com"], "link must use the URL opener")
        openedURLs.removeAll()
        let defaultMatches = PanelCommand.keywordCommands.filter { reopened.commandKeyword($0.id) == "qlc" }
        try require(reopened.commandKeyword(createID) == "qlc"
                    && coord.launcherKeywordProblem("qlc", excludingCommandID: createID) == nil
                    && defaultMatches.map(\.id) == [createID],
                    "expected default creation keyword")
        try require(coord.isSharedQuicklinkKeyword("QLC", excluding: UUID())
                    && coord.isSharedQuicklinkKeyword("LIN", excluding: UUID())
                    && !coord.isSharedQuicklinkKeyword("lin", excluding: webLink.id), "shared keyword detection")
        guard let panel = PanelCommand.standalone.first(where: { $0.id == createID }) else {
            throw CocoaError(.coderValueNotFound)
        }
        let key = LauncherActionShortcut(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        panel.writeHotKey(key, into: &reopened.preferences)
        try require(panel.hotKey(in: reopened.preferences) == key && panel.isAvailable(in: reopened), "hotkey binding")
        try require(ShortcutCoordinator.conflictingTitle(in: reopened.preferences, for: .panel(.quickLinks),
                                                        code: key.code, modifiers: key.modifiers) == panel.localizedTitle,
                    "must reject a duplicate global shortcut")
        panel.writeHotKey(nil, into: &reopened.preferences)
        for query in ["创建快速链接", "新建快速链接", "Create Quicklink", "new quicklink", "chuangjiankuaisulianjie", "xinjiankuaisulianjie", "cjkslj", "xjkslj", "QLC", "qlc"] {
            model.setFilter(.all, query: query)
            try require(model.results.first?.target.identifier == createID, "creation command missing for " + query)
        }
        try require(model.results.filter { model.keyword(for: $0) == "qlc" }.count == 1, "unique default trigger")
        model.submit(.executeSelection)
        guard case .quicklink(let draft) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        try require(draft.isNew && !draft.direct && settingsOpened == 0, "Return opens a nested creation form")
        draft.name = "Saved"
        for invalid in ["", "javascript:alert(1)", "bad link", "~/../secret", "./relative"] {
            draft.template = invalid
            draft.submit(model)
            try require(draft.templateError != nil && model.activeForm != nil, "invalid template accepted")
        }
        draft.template = "https://example.org/{query}"
        draft.name = " "
        draft.submit(model)
        try require(draft.nameError != nil && reopened.preferences.quicklinks.count == 4, "missing name")
        draft.name = "Example"
        draft.tag = "  资料  "
        draft.iconSymbol = "bookmark"
        draft.keyword = "examplelink"
        draft.submit(model)
        try require(model.activeForm == nil && model.toast != nil, "saving should close with feedback")
        model.setFilter(.quickLinks, query: "examplelink")
        try require(model.results.first.flatMap { model.quicklink(for: $0) } == draft.draft, "saved artwork and keyword")
        let saved = QuicklinkForm(draft.draft, direct: false)
        try require(saved.tag == "资料" && saved.iconSymbol == "bookmark", "trim and restore group and icon")
        model.activeForm = .quicklink(saved)
        saved.tag = "   "
        saved.iconSymbol = nil
        saved.submit(model)
        try require(model.quicklink(id: draft.id)?.tag == nil && !model.availableTags.contains("资料"), "clear group")
        reopened.preferences.quicklinks.removeAll { $0.id == draft.id }
        try require(coord.launcherKeywordProblem("bad keyword", excludingCommandID: createID) != nil, "invalid trigger")
        _ = try coord.saveLauncherKeyword("customql", for: createID).get()
        model.setFilter(.all, query: "customql")
        try require(model.results.first?.target.identifier == createID, "custom creation trigger")
        model.setFilter(.all, query: "qlc")
        try require(!model.results.contains { $0.target.identifier == createID }, "old trigger must stop matching")
        let modifiers = UInt32(controlKey | optionKey | shiftKey)
        try require(reopened.shortcutCoordinator.applyPanelHotKey(panel, code: 12, modifiers: modifiers, label: "⌃⌥⇧ Q") == .accepted,
                    "creation shortcut")
        try require(reopened.shortcutCoordinator.conflictMessage(for: .panel(.quickLinks), code: 12, modifiers: modifiers) != nil,
                    "creation shortcut must participate in conflicts")
        reopened.preferences.disabledSearchCommands.insert(createID)
        model.setFilter(.all, query: "customql")
        try require(!model.results.contains { $0.target.identifier == createID } && !panel.isAvailable(in: reopened),
                    "disabling must hide command and disable hotkey")
        let dispatch = CommandLinkDispatcher(app: reopened, model: model, launcher: LauncherController(model: model),
                                               performWindowCommand: { _ in preconditionFailure() })
        try require(await dispatch.resolve(.init(.command, createID)) == nil, "disabled command link must not resolve")
        reopened.preferences.disabledSearchCommands.remove(createID)
        panel.writeHotKey(nil, into: &reopened.preferences)
        try require(await dispatch.resolve(.init(.command, createID, query: "unexpected")) == nil, "no implicit input")
        _ = try coord.resetLauncherKeyword(for: createID).get()
        model.setFilter(.all, query: "")

        // 4a. Keyword + space enters scope, previews live encoded URL, and opens on Return.
        model.inputText = "lin C++ 中文"
        try require(model.quicklinkScope?.id == webLink.id, "keyword + space must enter quicklink scope")
        try require(model.quicklinkScope?.iconSymbol == "book", "scope should retain custom artwork")
        try require(model.results.count == 1, "quicklink scope must display live preview row")
        try require(model.results[0].subtitle.contains("C%2B%2B%20"), "live preview must percent-encode + as %2B")
        let scopedLink = try requireURL(model.commandLink(for: model.results[0])?.url, "missing query link")
        try require(AskyURLRoute.parse(scopedLink) == .success(.command(.init(.quicklink, webLink.id.uuidString,
                                                                             query: model.quicklinkText))),
                    "copy must include only typed input")
        model.submit(.executeSelection)
        try require(openedURLs.last?.absoluteString.contains("q=C%2B%2B%20") == true, "Return must open encoded web URL")

        // 4b. Non-query clipboard quicklink discovered by Pinyin and executed directly.
        model.leaveCommand()
        model.query = "huacifanyi"
        try require(model.results.first?.target.identifier == clipLink.id.uuidString, "Pinyin search must discover quicklink")
        model.submit(.executeSelection)
        let clipURL = try requireURL(openedURLs.last, "clipboard quicklink must open URL")
        try require(clipURL.absoluteString.contains("Swift%20%2B%20"), "clipboard placeholder must encode + as %2B")
        try require(clipURL.absoluteString.contains("&d=20"), "date placeholder must be expanded")

        // 4c. Local path quicklink expands ~ and blocks path traversal.
        model.query = "proj Asky"
        try require(model.quicklinkScope?.id == localLink.id, "local path keyword must enter scope")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        try require(model.results.first?.subtitle == "\(home)/Projects/Asky", "local path must expand ~")
        model.submit(.executeSelection)
        try require(openedURLs.last?.isFileURL == true && openedURLs.last?.path == "\(home)/Projects/Asky",
                    "local path must open file URL")

        model.inputText = "../../etc/passwd"
        try require(model.results.isEmpty && model.status != nil, "path traversal must be blocked with error status")

        // 4d. Deeplink quicklink with custom applicationPath opens via quicklinkTargetOpener.
        model.leaveCommand()
        model.query = "obs"
        try require(model.results.first?.target.identifier == deeplink.id.uuidString, "exact keyword must match deeplink")
        model.submit(.executeSelection) // enters scope because deeplink contains {query}
        try require(model.quicklinkScope?.id == deeplink.id, "selecting {query} quicklink must enter scope")
        model.inputText = "Weekly+Plan"
        try require(model.results.first?.subtitle.contains("Weekly%2BPlan") == true, "deeplink preview must encode +")
        model.submit(.executeSelection)
        try await Task.sleep(for: .milliseconds(50))
        try require(openedWithApp.count == 1 && openedWithApp[0].1.path == "/Applications/Obsidian.app"
                    && openedWithApp[0].0.scheme == "obsidian",
                    "deeplink with applicationPath must open with specified app")

        // 4e. ql category filter lists all quicklinks when empty and filters by name/Pinyin.
        model.leaveCommand()
        model.query = "ql "
        try require(model.filter == .quickLinks, "ql + space must enter quickLinks filter")
        try require(model.results.contains { model.quicklink(for: $0)?.iconSymbol == "book" }, "ql must retain custom artwork")
        try require(model.results.count == 4, "empty ql filter must list all custom quicklinks")
        try require(model.usesSplitResultLayout && model.selectedSplitResult == model.results.first, "split browser")
        model.move(1)
        try require(model.selectedSplitResult == model.results[1], "preview follows selection")
        try require(model.showsTagFilter && Set(model.availableTags) == ["工作", "工具"], "unique Quicklink tags")
        model.toggleTagMenu()
        model.tagMenu.query = "gongzuo"
        try require(model.tagMenu.matches == [.tag("工作")], "search tags by Pinyin")
        model.tagMenu.activate(model.tagMenu.highlighted, toggle: model.toggleTag, clear: model.clearTags)
        model.tagMenu.close()
        try require(model.results.count == 2 && model.tagFilterTitle == "工作", "filter by tag")
        model.inputText = "翻译"
        try require(model.results.isEmpty && model.emptySearchTitle != nil, "search intersects selected tag")
        model.toggleTag("工具")
        try require(model.results.map(\.target.identifier) == [clipLink.id.uuidString], "union of selected groups")
        model.inputText = ""
        try require(model.results.count == 3, "untagged links excluded")
        model.setFilter(.snippets, query: "")
        try require(model.selectedTags.isEmpty && !model.availableTags.contains("工作"), "separate tag scopes")
        model.setFilter(.quickLinks, query: "工具")
        try require(model.results.map(\.target.identifier) == [clipLink.id.uuidString], "search by tag")
        model.toggleTag("工作")
        model.clearTags()
        model.inputText = "xiangmu"
        try require(model.results.first?.target.identifier == localLink.id.uuidString, "ql filter must support Pinyin")

        // 4f. Cmd+K secondary actions include Open, Copy expanded target, and Edit quicklink.
        let titles = model.secondaryActions.map(\.title)
        try require(titles.contains("复制深层链接"), "Cmd+K must offer the stable quicklink URL")
        try require(titles.contains("打开"), "Cmd+K menu must include Open")
        try require(titles.contains("复制展开后的路径"), "Cmd+K menu must include Copy Expanded Path for local path")
        try require(titles.contains("编辑快速链接"), "Cmd+K menu must include Edit Quicklink")

        if let editAction = model.secondaryActions.first(where: { $0.title == "编辑快速链接" }) {
            model.performLauncherAction(editAction)
        }
        guard case .quicklink(let editor) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        try require(settingsOpened == 0 && editor.id == localLink.id && editor.template == localLink.template,
                    "Edit Quicklink must stay in the Launcher")
        editor.name = "unsaved"
        model.closeForm()
        try require(model.filter == .quickLinks && model.quicklink(id: localLink.id)?.name == localLink.name,
                    "Cancel should return to the list without editing")
        guard let create = model.secondaryActions.first(where: { $0.title == "添加快速链接" }) else {
            throw CocoaError(.coderValueNotFound)
        }
        model.toggleTag("工作")
        model.performLauncherAction(create)
        guard case .quicklink(let new) = model.activeForm else { throw CocoaError(.coderValueNotFound) }
        try require(new.isNew && !new.canSave(reopened) && new.tag == "工作", "new draft inherits the selected tag")
        new.name = "Xiangmu Docs"
        new.template = "https://example.org/docs"
        new.iconSymbol = "book"
        new.submit(model)
        try require(model.activeForm == nil && model.filter == .quickLinks && model.toast?.kind == .success,
                    "saving from the list should return with a toast")
        try require(model.results.contains { $0.target.identifier == new.id.uuidString }, "new item must appear immediately")

        try require(model.selectedSplitResult?.target.identifier == new.id.uuidString, "select newly created link")
        let stale = QuicklinkForm(new.draft, direct: false)
        model.activeForm = .quicklink(stale)
        reopened.preferences.quicklinks.removeAll { $0.id == new.id }
        stale.submit(model)
        try require(model.activeForm != nil && model.toast?.kind == .error && model.quicklink(id: new.id) == nil,
                    "editing a deleted quicklink must report an error without recreating it")
        model.closeForm()

        // Resolve commands without presenting windows, running actions or writing to the system clipboard.
        for (id, _, _) in AppModel.searchCommands {
            let command = await dispatch.resolve(.init(.command, id))
            let available = reopened.isSearchCommandEnabled(id) && (id != "bookmark" || reopened.hasBrowserBookmarks)
                && (id != "browserHistory" || reopened.hasBrowserHistory)
            try require((command != nil) == available, "Built-in command availability: " + id)
        }
        for preset in KeywordCommand.builtIn {
            let enabled = !reopened.preferences.disabledBuiltInCommands.contains(preset.keyword)
            let resolved = await dispatch.resolve(.init(.command, preset.keyword))
            try require((resolved != nil) == enabled, "preset enablement mismatch " + preset.keyword)
        }
        reopened.preferences.disabledBuiltInCommands.removeAll()
        for preset in KeywordCommand.builtIn {
            try require(await dispatch.resolve(.init(.command, preset.keyword)) != nil, "missing enabled preset " + preset.keyword)
        }
        for id in ["quit", "terminal", "unknown"] {
            try require(await dispatch.resolve(.init(.command, id)) == nil, "invalid command " + id)
        }
        // Command links require an enabled window provider, which is off in a fresh profile.
        let managementEnabled = reopened.preferences.windowManagementEnabled
        reopened.preferences.windowManagementEnabled = true
        for item in WindowTilingCatalog.all {
            let row = SearchResult(source: .keyword, target: TargetRef(kind: "window-command", identifier: item.id.rawValue),
                                   title: item.titleKey, actions: [.open], score: 100)
            let link = try requireURL(model.commandLink(for: row)?.url, "missing window link")
            try require(AskyURLRoute.parse(link) == .success(.command(.init(.windowCommand, item.id.rawValue))),
                        "window command must round-trip")
        }
        reopened.preferences.windowManagementEnabled = managementEnabled
        for action in SystemActionCatalog.all {
            let row = SearchResult(source: .keyword, target: TargetRef(kind: "system-action", identifier: action.id.rawValue),
                                   title: action.titleKey, actions: [.open], score: 100)
            let link = try requireURL(model.commandLink(for: row)?.url, "missing system link")
            try require(AskyURLRoute.parse(link) == .success(.command(.init(.systemAction, action.id.rawValue))),
                        "system command must round-trip")
        }
        reopened.preferences.commandKeywords["go"] = "web"
        model.setFilter(.all, query: "web swift")
        let presetRow = model.results.first.flatMap { model.commandLink(for: $0) }
        try require(presetRow == .init(.command, "go", query: "swift"), "preset ID must survive keyword change")
        reopened.preferences.disabledBuiltInCommands.insert("go")
        reopened.preferences.disabledSearchCommands.insert("files")
        try require(await dispatch.resolve(.init(.command, "go")) == nil, "disabled preset must not run")
        try require(await dispatch.resolve(.init(.command, "files")) == nil, "disabled command must not run")
        let suite = "Asky.link-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let grants = CommandLinkGrants(defaults: defaults)
        let request = AskyCommandLink(.quicklink, webLink.id.uuidString, query: "C++ 中文")
        let cancelled = try await dispatch.authorizedCommand(request, grants: grants) { _, url, _ in
            precondition(url == scopedLink)
            return .alertFirstButtonReturn
        }
        try require(cancelled == nil && grants.labels.isEmpty, "Cancel must not authorize anything")
        let once = try await dispatch.authorizedCommand(request, grants: grants) { _, _, _ in .alertSecondButtonReturn }
        try require(once != nil && grants.labels.isEmpty, "Run Once must not persist")
        let allowed = try await dispatch.authorizedCommand(request, grants: grants) { _, _, _ in .alertThirdButtonReturn }
        guard let allowed else { throw NSError(domain: "QuicklinksRegression", code: 3) }
        let grant = allowed.key(for: scopedLink)
        try require(CommandLinkGrants(defaults: defaults).labels[grant] == webLink.name, "grant should persist")
        let repeated = try await dispatch.authorizedCommand(request, grants: grants) { _, _, _ in
            preconditionFailure("same link should reuse consent")
        }
        try require(repeated != nil, "same link should remain authorized")
        let other = AskyCommandLink(.quicklink, webLink.id.uuidString, query: "other")
        let denied = try await dispatch.authorizedCommand(other, grants: grants) { _, _, _ in .alertFirstButtonReturn }
        try require(denied == nil, "grant must bind exact input")
        reopened.preferences.quicklinks[0].template = "https://example.org/{query}"
        let changed = try await dispatch.authorizedCommand(request, grants: grants) { _, _, _ in .alertFirstButtonReturn }
        try require(changed == nil, "edited templates must require fresh approval")
        grants.revoke(grant)
        try require(CommandLinkGrants(defaults: defaults).labels.isEmpty, "revoking should persist")
        do {
            _ = try await dispatch.authorizedCommand(request, grants: grants) { _, _, _ in
                reopened.preferences.quicklinks[0].template = "https://example.com/{query}"
                return .alertThirdButtonReturn
            }
            throw NSError(domain: "QuicklinksRegression", code: 4)
        } catch CommandLinkDispatcher.Failure.unavailable {
            try require(grants.labels.isEmpty, "a target changed during approval must not receive consent")
        }
        reopened.preferences.quicklinks[0].template = scopedLink.absoluteString
        try require(await dispatch.resolve(.init(.quicklink, webLink.id.uuidString)) == nil, "prevent link recursion")
        reopened.preferences.quicklinks[0] = webLink
        try require(await dispatch.resolve(request) != nil, "saved quicklink must resolve")
        reopened.preferences.quicklinks.removeFirst()
        try require(await dispatch.resolve(.init(.quicklink, webLink.id.uuidString)) == nil, "deleted quicklink must not resolve")

        await app.shutdown()
        await reopened.shutdown()
    }

    private static func requireURL(_ url: URL?, _ message: String) throws -> URL {
        guard let url else {
            throw NSError(domain: "QuicklinksRegression", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return url
    }
}
