import AppKit
import Contracts
import DirectActions
import ToolService

enum LauncherQuickPreview {
    case file(PreviewFile, label: String)
    case markdown(text: String, directory: URL, title: String, copyText: String)
    case text(text: String, title: String, copyText: String, transient: Bool = false)
    case color(ScreenColor, title: String, copyText: String)
    case calculation(expression: String, answer: String, title: String)

    static func plugin(page: PluginPage, item: PluginPage.Item?) -> Self? {
        guard page.type != "form" else { return nil }
        let text = page.type == "detail" ? page.text : item?.detail
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Plugin previews have no document directory. Never resolve relative images against other temp files.
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        return .markdown(text: text, directory: directory, title: item?.title ?? page.title ?? L10n.text("预览"), copyText: text)
    }
}

extension LauncherModel {
    static let fillAnswerShortcut = LauncherActionShortcut(code: 36, modifiers: 256, label: "⌘ ↵")
    static let copyCalculationShortcut = LauncherActionShortcut(code: 36, modifiers: 768, label: "⇧⌘ ↵")
    static let minimizeWindowShortcut = LauncherActionShortcut(code: 46, modifiers: 4608, label: "⌃⇧ M")
    static let hideWindowAppShortcut = LauncherActionShortcut(code: 4, modifiers: 4608, label: "⌃⇧ H")
    static let quitWindowAppShortcut = LauncherActionShortcut(code: 12, modifiers: 4608, label: "⌃⇧ Q")

    /// Intercept before the field editor, including while a child surface is open.
    func handleActionKey(_ event: NSEvent) -> Bool {
        if isActionsMenuPresented {
            if event.type == .leftMouseDown, !actionsMenuFrame.contains(event.locationInWindow) {
                closeActionsMenu()
            }
        }
        guard event.type == .keyDown,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        func matches(_ action: LocalShortcutAction) -> Bool { actionPreferences.shortcut(action).matches(event) }
        if showsFileTypeFilter && matches(.typeFilter) {
            if !event.isARepeat { toggleTypeMenu() }
            return true
        }
        if showsTagFilter && matches(.typeFilter) {
            if !event.isARepeat { toggleTagMenu() }
            return true
        }
        if typeMenu.isPresented { return typeMenu.handleKey(event, apply: selectFileType) }
        if tagMenu.isPresented {
            return tagMenu.handleKey(event, toggle: toggleTag, clear: clearTags)
        }
        if matches(.launcherEscape) {
            guard isActionsMenuPresented else { return false }
            closeActionsMenu(); return true
        }
        if matches(.copyCommandLink), let url = selectedCommandLinkURL {
            if !event.isARepeat {
                closeActionsMenu()
                copyCommandLink(url)
            }
            return true
        }
        if matches(.launcherMore) {
            if !event.isARepeat { toggleActionsMenu() }
            return true
        }
        if let pluginUI, !isActionsMenuPresented {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if pluginUI.page?.type == "grid", flags.isEmpty,
               let delta = [123:-1, 124:1, 125:pluginUI.page?.columns ?? 4, 126:-(pluginUI.page?.columns ?? 4)][Int(event.keyCode)] {
                selection = max(0, min(pluginUI.rows.count - 1, selection + delta))
                return true
            }
            if !LocalShortcutAction.allCases.contains(where: { $0.overlaps(.execute) && matches($0) }),
               let index = pluginUI.actions.firstIndex(where: { PluginShortcut.matches(event, $0.shortcut) }) {
                if !event.isARepeat { pluginUI.invoke(index) }
                return true
            }
            if pluginUI.page?.type == "form" {
                if LauncherTokenMenu.shortcut.matches(event),
                   let field = pluginUI.page?.inputs.first(where: { $0.id == pluginUI.focusedField }),
                   field.type == "editor", !(field.tokens ?? []).isEmpty {
                    if !event.isARepeat { LauncherTokenMenu.requestOpen() }
                    return true
                }
                if pluginUI.handleFieldKey(event, flags: flags) { return true }
                if flags == .command && [36, 76].contains(event.keyCode) {
                    if !event.isARepeat { pluginUI.invoke(0) }
                    return true
                }
                return false
            }
        }
        if Self.createContactShortcut.matches(event), let action = createContactAction {
            if !event.isARepeat { performLauncherAction(action) }
            return true
        }
        if let result = selectedActionResult, result.contact != nil {
            if Self.editContactShortcut.matches(event) {
                if !event.isARepeat { editContact(result) }
                return true
            }
            if Self.deleteContactShortcut.matches(event) {
                if !event.isARepeat { deleteContact(result) }
                return true
            }
        }
        if filter == .scriptHistory, let operation = ScriptRunOperation.allCases.first(where: { $0.shortcut?.matches(event) == true }) {
            if operation == .copy, ((NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0 { return false }
            if !event.isARepeat { performScriptRunOperation(operation) }
            return true
        }
        if selectedActionResult?.target.kind == "script" || filter == .scriptSearch,
           let operation = scriptOperations.first(where: { $0.shortcut.matches(event) }),
           operation == .create || operation == .history || selectedScript != nil {
            if !event.isARepeat { performLauncherAction(operation.action) }
            return true
        }
        if let operation = snippetOperations.first(where: { $0.shortcut.matches(event) }),
           selectedActionResult?.target.kind == "snippet" || filter == .snippets {
            if !event.isARepeat { performSnippetOperation(operation) }
            return true
        }
        if filter == .notepadSearch,
           let operation = NotepadSearchOperation.allCases.first(where: { $0.shortcut.matches(event) }),
           operation == .create || selectedNotepadNote != nil {
            if !event.isARepeat { performNotepadSearchOperation(operation) }
            return true
        }
        if let result = selectedActionResult, result.target.kind == "application-window" {
            if ToolService.launcherHasMultipleDisplays,
               matches(.windowPreviousDisplay) || matches(.windowNextDisplay) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil,
                        kind: .moveWindowDisplay(matches(.windowPreviousDisplay) ? -1 : 1)))
                }
                return true
            }
            if Self.minimizeWindowShortcut.matches(event) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .minimizeWindow))
                }
                return true
            }
            if Self.hideWindowAppShortcut.matches(event) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .hideWindowApplication))
                }
                return true
            }
            if Self.quitWindowAppShortcut.matches(event) {
                if !event.isARepeat {
                    performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .quitWindowApplication))
                }
                return true
            }
        }
        if handleApplicationActionShortcut(event) { return true }
        if matches(.copyFile),
           ((NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().length ?? 0) == 0 {
            if let result = selectedActionResult, let action = historyCopyAction(for: result) {
                if !event.isARepeat { performLauncherAction(action) }
                return true
            }
            if copySelectedFile() { return true }
        }
        if matches(.copyName), copySelectedFileName() { return true }
        if matches(.fileInfo), showSelectedFileInfo() { return true }
        if matches(.reveal), revealSelectionInFinder() { return true }
        if matches(.copyPath), copySelectedPath() { return true }
        if matches(.launcherUp) { move(-1); return true }
        if matches(.launcherDown) { move(1); return true }
        // Answer shortcuts take precedence over Ask AI on calculation-style results.
        if !isActionsMenuPresented, let answer = selectedCalculationAnswer {
            if Self.fillAnswerShortcut.matches(event) {
                if !event.isARepeat { performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .fillAnswer(answer.answer))) }
                return true
            }
            if Self.copyCalculationShortcut.matches(event) {
                if !event.isARepeat { performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .copyCalculation(answer.expression))) }
                return true
            }
        }
        if matches(.execute) {
            if !event.isARepeat {
                if isActionsMenuPresented { performHighlightedAction() }
                else { submit(.executeSelection) }
            }
            return true
        }
        if matches(.askAI) { if !event.isARepeat { submit(.submitToAI) }; return true }
        if isActionsMenuPresented {
            // Forward typing, editing, and backspace to the actions menu's bottom search field.
            return false
        }
        if matches(.enterFolder), enterSelectedFolder() { return true }
        if matches(.back), inputText.isEmpty, backspaceOnEmptyInput() { return true }
        return false
    }

    /// True while a debounced or provider search for a newer query has not published yet,
    /// so the rows still on screen describe an older query.
    var hasStaleResults: Bool { publishedRevision != inputRevision }

    var selectedActionResult: SearchResult? {
        guard calendarBrowser == nil, !hasStaleResults, terminal == nil, results.indices.contains(selection) else { return nil }
        return results[selection]
    }

    private func createQuicklinkAction(primary: Bool) -> LauncherAction {
        LauncherAction(title: "添加快速链接", icon: primary ? "plus" : "add-circle-dash",
                       actionIcon: .command(.quicklinkCreate),
                       shortcut: primary ? actionPreferences.shortcut(.execute).label : nil,
                       kind: .createQuicklink, table: .commands)
    }

    /// Only offer a prefilled draft for a settled, empty browser search.
    var emptyCreationQuery: String? {
        guard results.isEmpty, !isSearching, !hasStaleResults, status == nil, activeForm == nil,
              scriptScope == nil, quicklinkScope == nil,
              [.scriptSearch, .snippets, .quickLinks].contains(filter) else { return nil }
        let query = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? nil : query
    }

    var emptyCreationAction: LauncherAction? {
        guard emptyCreationQuery != nil else { return nil }
        let action: LauncherAction
        switch filter {
        case .scriptSearch where scriptOperations.contains(.create): action = ScriptOperation.create.action
        case .snippets where app.preferences.snippetsEnabled: action = SnippetOperation.create.action
        case .quickLinks: action = createQuicklinkAction(primary: true)
        default: return nil
        }
        return LauncherAction(title: "新建", icon: "plus", actionIcon: action.actionIcon,
                              shortcut: actionPreferences.shortcut(.execute).label, kind: action.kind)
    }

    var primaryLauncherAction: LauncherAction? {
        if calendarBrowser != nil { return openCalendarAction }
        if let pluginUI { return pluginUI.launcherAction(0) }
        if let emptyCreationAction { return emptyCreationAction }
        if filter == .quickLinks && results.isEmpty { return createQuicklinkAction(primary: true) }
        if filter == .scriptHistory {
            guard selectedRunScript != nil else { return nil }
            return ScriptRunOperation.rerun.action(primary: actionPreferences.shortcut(.execute).label)
        }
        if filter == .scriptSearch && results.isEmpty && scriptOperations.contains(.create) {
            return ScriptOperation.create.action
        }
        if filter == .snippets && results.isEmpty { return SnippetOperation.create.action }
        if filter == .notepadSearch && results.isEmpty {
            return NotepadSearchOperation.create.action(
                pinned: false,
                primary: true,
                executeShortcut: actionPreferences.shortcut(.execute).label
            )
        }
        guard let result = selectedActionResult, let action = result.primaryAction else { return nil }
        if QuitAskyCommand.isResult(result) {
            return LauncherAction(title: "退出 Asky", icon: "power", actionIcon: .command(.quit),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        for handler in Self.domainHandlers {
            if let primary = handler.primaryAction(for: result, action: action, in: self) {
                return primary
            }
        }
        if result.target.kind == "search-command" {
            return LauncherAction(title: result.title, icon: "magnifyingglass",
                                  actionIcon: .command(.searchCommand(result.target.identifier)),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "keyword-match" {
            let brand = URL(string: result.target.identifier).flatMap { CommandIcon.brandAsset(for: $0) }
            return LauncherAction(title: result.title, icon: "magnifyingglass",
                                  actionIcon: brand.map { .asset($0) } ?? .command(.link),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == Self.fileSearchKind {
            return LauncherAction(title: "搜索文件", icon: "folder", actionIcon: .command(.files),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == "tab-search" {
            return LauncherAction(title: "搜索开启的标签页", icon: "globe", actionIcon: .command(.tabs),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == Self.browserHistorySearchKind {
            return LauncherAction(title: "搜索浏览器历史记录", icon: "arrow.counterclockwise", actionIcon: .command(.browserHistory),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        if result.target.kind == Self.bookmarkSearchKind {
            return LauncherAction(title: "搜索书签", icon: "bookmark", actionIcon: .command(.bookmark),
                                  shortcut: actionPreferences.shortcut(.execute).label, kind: .result(action))
        }
        return LauncherAction(
            action: action,
            source: result.source,
            targetIdentifier: result.target.identifier,
            browser: SearchBrowser.source(for: result),
            terminalBundleID: terminalApplication.rawValue,
            shortcut: actionPreferences.shortcut(.execute).label
        )
    }

    func closeAppMenu() {
        isAppMenuPresented = false
    }

    var finderLauncherAction: LauncherAction? { nil }

    var selectedPreviewFile: PreviewFile? {
        guard let result = selectedActionResult else { return nil }
        if result.source == .file, result.target.kind != Self.fileSearchKind {
            return ToolService.launcherFileSelection(at: result.target.identifier).preview
        }
        guard let link = quicklink(for: result), link.targetKind == .localPath,
              !link.supportsQuery || result.target.kind == "quicklink-expanded" else { return nil }
        // Search already resolved clipboard/query substitutions. Preview exactly that target.
        let path = result.subtitle.isEmpty ? (try? link.resolve().get().url.path) : result.subtitle
        guard let path, !path.isEmpty else { return nil }
        return ToolService.launcherFileSelection(at: path).preview
    }

    var quickPreviewPayload: LauncherQuickPreview? {
        guard activeForm == nil, terminal == nil, calendarBrowser == nil else { return nil }
        if let session = pluginUI {
            guard let page = session.page else { return nil }
            let item = session.rows.indices.contains(selection) ? session.rows[selection] : nil
            return .plugin(page: page, item: item)
        }
        guard !hasStaleResults else { return nil }
        if let note = selectedNotepadNote {
            return .markdown(text: note.content, directory: app.store.root,
                             title: NotepadMarkdown.title(of: note), copyText: note.content)
        }
        guard let result = selectedActionResult else { return nil }
        if let file = selectedPreviewFile { return .file(file, label: file.url?.lastPathComponent ?? result.title) }
        if let link = quicklink(for: result) {
            guard link.targetKind != .localPath else { return nil }
            let target = result.subtitle.isEmpty ? link.template : result.subtitle
            return .text(text: target, title: result.title.isEmpty ? link.name : result.title, copyText: target)
        }
        if result.source == .bookmark || result.source == .browserHistory || result.source == .link {
            let target = result.target.identifier
            guard isPermitted(result), let url = URL(string: target), url.scheme != nil else { return nil }
            return .text(text: target, title: result.title.isEmpty ? (url.host ?? target) : result.title,
                         copyText: target, transient: result.source == .browserHistory)
        }
        if let snippet = selectedSnippet {
            return .text(text: snippet.content, title: snippet.name, copyText: snippet.content)
        }
        if let entry = colorEntry(for: result) {
            return .color(entry.color, title: L10n.text("颜色", table: .clipboard), copyText: result.title)
        }
        if result.target.kind == "calculator-history", case .copy(let value) = result.primaryAction {
            return .calculation(expression: result.title, answer: value, title: L10n.text("计算结果"))
        }
        if let calculation = selectedCalculationAnswer {
            return .calculation(expression: calculation.expression, answer: calculation.answer, title: L10n.text("计算结果"))
        }
        return nil
    }

    var previewLauncherAction: LauncherAction? {
        guard selectedPreviewFile != nil else { return nil }
        return LauncherAction(title: "快速预览", icon: "eye",
                              shortcut: actionPreferences.shortcut(.launcherPreview).label, kind: .previewFile)
    }

    enum SecondaryActionPresentation {
        case none, direct(LauncherAction), menu
    }

    /// Determine the footer without resolving files, running apps, or menu icons.
    /// A single action is shown directly, so only those rows need its full label.
    var secondaryActionPresentation: SecondaryActionPresentation {
        if let calendarBrowser {
            return app.isSearchCommandEnabled(CalendarCommand.create.rawValue)
                || (app.isSearchCommandEnabled(calendarBrowser.command.rawValue) && calendarBrowser.selectedEvent != nil)
                ? .menu : .none
        }
        if let pluginUI {
            if selectedCommandLinkURL != nil { return .menu }
            if pluginUI.actions.count > 2 { return .menu }
            return pluginUI.launcherAction(1).map(SecondaryActionPresentation.direct) ?? .none
        }
        guard let result = selectedActionResult, result.primaryAction != nil else {
            return emptySelectionAction.map(SecondaryActionPresentation.direct) ?? .none
        }
        let kind = result.target.kind
        if ApplicationsLauncherDomain.isApplicationResult(result) || result.contact != nil ||
            Self.isQuicklinkKind(kind) || kind == "calculator-history" || kind == "snippet" ||
            kind == NotepadLauncherDomain.targetKind || builtInCommandIDs[result.id] != nil ||
            selectedCalculationAnswer != nil || kind == "color-history" ||
            (result.source == .file && result.actions.contains(.revealInFinder)) {
            return .menu
        }
        if result.source == .browserHistory && kind != Self.browserHistorySearchKind {
            return historyCopyAction(for: result).map(SecondaryActionPresentation.direct) ?? .none
        }
        if kind == "application-window" {
            if app.preferences.windowManagementEnabled || windowActionCanMoveDisplay ||
                windowSnapshot?.isOwnWindow(result.target.identifier) != true { return .menu }
            if windowSnapshot?.isMinimized(result.target.identifier) != true && windowActionFullScreen != true { return .menu }
            if hasScope && currentAICapabilityTag(includingSelection: false) != nil { return .menu }
            return .direct(LauncherAction(title: "关闭窗口", icon: "xmark", shortcut: nil, kind: .closeWindow, group: .process))
        }
        if result.actions.count > 2 || selectedCommandLinkURL != nil { return .menu }
        let actions = additionalActions(for: result, startingWith: standardResultActions(for: result))
        guard let first = actions.first else { return .none }
        return actions.count == 1 ? .direct(first) : .menu
    }

    private var emptySelectionAction: LauncherAction? {
        if filter == .scriptSearch, scriptOperations.contains(.history) { return ScriptOperation.history.action }
        if let createContactAction { return createContactAction }
        guard hasScope, !isAIScope, currentAICapabilityTag(includingSelection: false) != nil else { return nil }
        return LauncherAction(title: "询问 AI", icon: "sparkles", actionIcon: .command(.ai),
                              shortcut: actionPreferences.shortcut(.askAI).label, kind: .askAIScoped, table: .launcher)
    }

    var selectedCommandLinkURL: URL? {
        guard !hasStaleResults else { return nil }
        if pluginUI != nil { return pluginScopeLink?.url }
        return selectedActionResult.flatMap { commandLinkURL(for: $0) }
    }

    private func linkAction(_ url: URL) -> LauncherAction {
        LauncherAction(title: "复制深层链接", icon: "copy",
                       shortcut: actionPreferences.shortcut(.copyCommandLink).label,
                       kind: .copyCommandLink(url), table: .localizable, group: .configure)
    }

    var secondaryActions: [LauncherAction] {
        if let calendarBrowser { return calendarActions(calendarBrowser) }
        if let pluginUI {
            var actions = pluginUI.actions.indices.dropFirst().compactMap { pluginUI.launcherAction($0) }
            if let url = selectedCommandLinkURL { actions.append(linkAction(url)) }
            return actions
        }
        guard let result = selectedActionResult, result.primaryAction != nil else {
            return emptySelectionAction.map { [$0] } ?? []
        }
        return additionalActions(for: result, startingWith: secondaryActions(for: result))
    }

    private func additionalActions(for result: SearchResult, startingWith initial: [LauncherAction]) -> [LauncherAction] {
        var actions = initial
        if result.contact == nil, let createContactAction { actions.append(createContactAction) }
        if result.target.kind == "search-command", result.target.identifier == ContactsCommand.manage.rawValue {
            actions.insert(LauncherAction(title: "打开「通讯录」", icon: "arrow.up.right",
                                          actionIcon: .application(bundleID: "com.apple.AddressBook"),
                                          shortcut: nil, kind: .openAddressBook, table: .localizable), at: 0)
        }
        if Self.isQuicklinkKind(result.target.kind) || builtInCommandIDs[result.id] == "quickLinks" {
            actions.append(createQuicklinkAction(primary: false))
        }
        actions += pluginItemActions(for: result)
        let trailingGroupIndex: (LauncherAction) -> Bool = {
            $0.isNegative || $0.group == .process || $0.group == .destructive
        }
        if result.source != .askAI,
           hasScope, !isAIScope,
           currentAICapabilityTag(includingSelection: false) != nil {
            let scopedGrouped = LauncherAction(
                title: "询问 AI",
                icon: "sparkles",
                actionIcon: .command(.ai),
                shortcut: actionPreferences.shortcut(.askAI).label,
                kind: .askAIScoped,
                table: .launcher,
                group: .configure
            )
            actions.insert(scopedGrouped, at: actions.firstIndex(where: trailingGroupIndex) ?? actions.endIndex)
        }
        if let url = commandLinkURL(for: result) {
            let copy = linkAction(url)
            actions.insert(copy, at: actions.firstIndex(where: trailingGroupIndex) ?? actions.endIndex)
        }
        let pinAndRanking = rankingAndPinActions(for: result)
        if !pinAndRanking.isEmpty {
            let insertionIndex = actions.firstIndex(where: trailingGroupIndex) ?? actions.endIndex
            actions.insert(contentsOf: pinAndRanking, at: insertionIndex)
        }
        return actions
    }

    var filteredSecondaryActions: [LauncherAction] {
        guard isActionsMenuPresented else { return [] }
        let all = secondaryActions
        let search = ActionMenuSearch(actionSearchQuery)
        guard !search.tokens.isEmpty else { return all }
        return all.filter { search.matches([$0.localizedTitle, $0.title] + $0.searchKeywords) }
    }

    private func historyCopyAction(for result: SearchResult) -> LauncherAction? {
        guard result.source == .browserHistory, isPermitted(result),
              result.actions.contains(.copy(result.target.identifier)) else { return nil }
        return LauncherAction(title: "复制链接", icon: "copy", shortcut: actionPreferences.shortcut(.copyFile).label,
                              kind: .result(.copy(result.target.identifier)))
    }

    private func secondaryActions(for result: SearchResult) -> [LauncherAction] {
        for handler in Self.domainHandlers {
            if let actions = handler.secondaryActions(for: result, in: self) {
                return actions
            }
        }
        if let answer = selectedCalculationAnswer {
            return [LauncherAction(title: "将答案放入搜索栏", icon: "text.cursor",
                                   shortcut: Self.fillAnswerShortcut.label, kind: .fillAnswer(answer.answer)),
                    LauncherAction(title: "拷贝计算", icon: "copy",
                                   shortcut: Self.copyCalculationShortcut.label, kind: .copyCalculation(answer.expression))]
        }
        if let entry = colorEntry(for: result) {
            let formats = ScreenColorFormat.allCases.filter { $0 != app.preferences.screenColorFormat }
            return formats.map { format in
                LauncherAction(title: L10n.format("复制为 %@", format.rawValue), icon: "copy", shortcut: nil,
                               kind: .result(.copy(entry.color.formatted(format))), group: .copy)
            } + [LauncherAction(title: "删除记录", icon: "trash", shortcut: nil, kind: .deleteColor)]
        }
        if result.target.kind == "calculator-history" {
            return [LauncherAction(title: "基于此继续计算", icon: "equal.square", shortcut: nil, kind: .continueCalculation),
                    LauncherAction(title: "删除记录", icon: "trash", shortcut: nil, kind: .deleteCalculation)]
        }
        if result.source == .browserHistory {
            guard let copy = historyCopyAction(for: result) else { return [] }
            return [copy]
        }
        return standardResultActions(for: result, includeFileActions: true)
    }

    private func standardResultActions(for result: SearchResult, includeFileActions: Bool = false) -> [LauncherAction] {
        var actions = result.actions.dropFirst().filter {
            !([.file, .app].contains(result.source) && $0 == .revealInFinder)
        }.map {
            LauncherAction(
                action: $0,
                source: result.source,
                targetIdentifier: result.target.identifier,
                terminalBundleID: terminalApplication.rawValue,
                shortcut: $0 == .revealInFinder ? actionPreferences.revealInFinderHotKey.label : nil
            )
        }
        if includeFileActions, canEnterSelectedFolder {
            actions.append(LauncherAction(title: "搜索文件夹", icon: "folder.search",
                                          shortcut: actionPreferences.shortcut(.enterFolder).label, kind: .enterFolder))
        } else if includeFileActions, let preview = previewLauncherAction {
            actions.insert(preview, at: 0)
        }
        if result.actions.contains(.revealInFinder) {
            if [.file, .app].contains(result.source) {
                actions.append(LauncherAction(title: "拷贝", icon: "copy",
                                              shortcut: actionPreferences.shortcut(.copyFile).label, kind: .copyFile, group: .copy))
            }
            actions.append(LauncherAction(title: "复制路径", icon: "doc.on.clipboard",
                                          shortcut: actionPreferences.copyPathHotKey.label, kind: .copyPath, group: .copy))
        }
        if [.file, .app].contains(result.source), result.actions.contains(.revealInFinder) {
            actions.append(LauncherAction(title: "复制文件名", icon: "doc.on.clipboard",
                                          shortcut: actionPreferences.shortcut(.copyName).label, kind: .copyFileName, group: .copy))
            if result.primaryAction != .revealInFinder {
                actions.append(LauncherAction(action: .revealInFinder, source: result.source,
                                              shortcut: actionPreferences.revealInFinderHotKey.label, group: .finder))
            }
            actions.append(LauncherAction(title: "展示文件信息", icon: "info.circle",
                                          shortcut: actionPreferences.shortcut(.fileInfo).label, kind: .showFileInfo, group: .finder))
        }
        let link = result.source == .chromeTab ? result.subtitle : result.target.identifier
        if [.link, .bookmark, .chromeTab].contains(result.source), LauncherWebURL.parse(link) != nil {
            actions.append(LauncherAction(title: "复制链接", icon: "copy", shortcut: nil, kind: .result(.copy(link))))
        }
        if let id = builtInCommandIDs[result.id] {
            actions.append(LauncherAction(title: "编辑快捷指令", icon: "edit-3", shortcut: nil, kind: .editCommand(id)))
            actions.append(LauncherAction(title: "停用", icon: "forbid", shortcut: nil, kind: .disableCommand(id)))
        }
        return actions
    }

    @discardableResult
    func toggleActionsMenu() -> Bool {
        if isActionsMenuPresented { closeActionsMenu(); return true }
        closeAppMenu()
        calendarBrowser?.filter.close()
        applicationStateRevision &+= 1
        windowActionCanMoveDisplay = ToolService.launcherHasMultipleDisplays
        if let result = selectedActionResult,
           result.target.kind == "application-window", let snapshot = windowSnapshot {
            windowActionFullScreen = try? ToolService.launcherWindowFullScreenState(result.target.identifier, in: snapshot)
        } else {
            windowActionFullScreen = nil
        }
        guard case .menu = secondaryActionPresentation else { return false }
        actionSearchQuery = ""
        actionSelection = 0
        actionMenuTarget = selectedActionResult
        isActionsMenuPresented = true
        return true
    }

    func closeActionsMenu() {
        let wasPresented = isActionsMenuPresented
        isActionsMenuPresented = false
        actionMenuTarget = nil
        actionSearchQuery = ""
        actionSelection = 0
        if wasPresented, let mainField = calendarBrowser?.filter.mainField ?? typeMenu.mainField, let window = mainField.window {
            window.makeFirstResponder(mainField)
            if let editor = mainField.currentEditor() as? NSTextView, !editor.hasMarkedText() {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }

    func performHighlightedAction() {
        guard isActionsMenuPresented, selectedActionResult == actionMenuTarget else { closeActionsMenu(); return }
        let filtered = filteredSecondaryActions
        guard filtered.indices.contains(actionSelection) else { return }
        performLauncherAction(filtered[actionSelection])
    }

    func performLauncherAction(_ action: LauncherAction) {
        let result = selectedActionResult
        closeActionsMenu()
        for handler in Self.domainHandlers {
            if handler.performLauncherAction(action, for: result, in: self) {
                return
            }
        }
        switch action.kind {
        case .scriptRun(let operation):
            performScriptRunOperation(operation)
        case .script(let operation):
            performScriptOperation(operation)
        case .calendar(let operation):
            performCalendarOperation(operation)
        case .createContact:
            guard createContactAction != nil else { return }
            createContact(direct: false)
        case .editContact(let id):
            if let result, result.target.identifier == id { editContact(result) }
        case .deleteContact(let id):
            if let result, result.target.identifier == id { deleteContact(result) }
        case .openAddressBook:
            guard app.isSearchCommandEnabled(ContactsCommand.manage.rawValue) else { return }
            if ContactsCommand.openAddressBook() { onHide() }
            else { showToast(L10n.text("无法打开「通讯录」"), kind: .error) }
        case .createQuicklink:
            let form = QuicklinkForm(direct: false)
            if let query = emptyCreationQuery {
                let lower = query.lowercased()
                if lower.hasPrefix("https://") || lower.hasPrefix("http://") { form.template = query }
                else { form.name = query }
            }
            if filter == .quickLinks, selectedTags.count == 1 { form.tag = selectedTags.first ?? "" }
            activeForm = .quicklink(form)
        case .pluginItem(let id, let create):
            openPluginItem(id, create: create)
        case .pluginUI(let generation, let index):
            if pluginUI?.generation == generation { pluginUI?.invoke(index) }
        case .askAIScoped:
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let tag = currentAICapabilityTag(includingSelection: true) {
                submitScopedAskAI(prompt: text, tag: tag)
            }
        case .copyCommandLink(let url):
            guard selectedCommandLinkURL == url else { return }
            copyCommandLink(url)
        case .editCommand(let id):
            guard let result, builtInCommandIDs[result.id] == id else { return }
            onHide()
            app.editCommand(id)
        case .disableCommand(let id):
            guard let result, builtInCommandIDs[result.id] == id else { return }
            app.preferences.disabledBuiltInCommands.insert(id)
            inputState.replaceRawQuery(inputState.rawQuery, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            update()
        case .continueCalculation:
            guard let result, result.target.kind == "calculator-history",
                  let record = calculatorHistoryRecord(for: result) else { return }
            setFilter(.all, query: record.expression)
        case .deleteColor:
            guard let result, isPermitted(result), let entry = colorEntry(for: result) else { return }
            let previousSelection = selection
            do {
                try app.colorHistory.delete(entry)
                update()
                selection = min(previousSelection, max(0, results.count - 1))
            } catch { status = L10n.text("无法更新取色历史") }
        case .deleteCalculation:
            guard let result, result.target.kind == "calculator-history" else { return }
            let previousSelection = selection
            ToolService.deleteCalculatorHistory(id: result.target.identifier, in: app.store)
            update()
            if isSearching { historySelectionAfterDelete = previousSelection }
            else { selection = min(previousSelection, max(0, results.count - 1)) }
        case .enterFolder: _ = enterSelectedFolder()
        case .previewFile:
            if let file = selectedPreviewFile { onQuickPreview(.file(file, label: file.url?.lastPathComponent ?? "")) }
        case .copyFile: _ = copySelectedFile()
        case .copyPath: _ = copySelectedPath()
        case .copyFileName: _ = copySelectedFileName()
        case .showFileInfo: _ = showSelectedFileInfo()
        case .fillAnswer(let answer):
            setFilter(.all, query: answer)
        case .copyCalculation(let expression):
            guard let result else { return }
            copyLauncherResult(expression, for: result)
        case .togglePinInLauncher(let kind, let targetID, let title):
            performTogglePin(kind: kind, targetID: targetID, title: title)
        case .resetLauncherRanking(let kind, let targetID):
            performResetRanking(kind: kind, targetID: targetID)
        case .result(let value):
            if let result { execute(result, action: value) }
        case .tileWindow, .moveWindowDisplay, .minimizeWindow, .hideWindowApplication, .quitWindowApplication, .closeWindow,
             .snippet, .notepad, .openQuicklink, .copyQuicklinkTarget, .revealQuicklinkInFinder, .editQuicklink,
             .showPackageContents, .copyBundleID, .configureAppAlias, .configureAppHotKey,
             .hideApplication, .quitApplication, .forceQuitApplication, .restartApplication, .hideApplicationFromSearch:
            break
        }
    }

    /// ⌥⌘C copies the selected file/app path, like Finder's "Copy as Pathname".
    func copySelectedPath() -> Bool {
        guard currencyConversion == nil, timeZoneConversion == nil, unitConversion == nil,
              let result = selectedActionResult, isPermitted(result),
              result.actions.contains(.revealInFinder) else { return false }
        guard ToolService.copyPluginText(result.target.identifier) else { return false }
        onHide()
        showToast(L10n.text("已拷贝路径"), kind: .success)
        return true
    }

    /// Copy the selected file or app bundle as a Finder-pasteable file URL.
    @discardableResult
    func copySelectedFile() -> Bool {
        guard let result = selectedActionResult,
              ([.file, .app].contains(result.source) || ApplicationsLauncherDomain.isApplicationResult(result)),
              result.actions.contains(.revealInFinder) else { return false }
        closeActionsMenu()
        if ClipboardAccess.copyFile(at: URL(fileURLWithPath: result.target.identifier)) {
            onHide()
            showToast(L10n.text("已拷贝"), kind: .success)
        } else {
            showToast(L10n.text("无法拷贝文件"), kind: .error)
        }
        return true
    }

    @discardableResult
    func copySelectedFileName() -> Bool {
        guard let result = selectedActionResult,
              ([.file, .app].contains(result.source) || ApplicationsLauncherDomain.isApplicationResult(result)),
              result.actions.contains(.revealInFinder) else { return false }
        closeActionsMenu()
        if ClipboardAccess.copyFileName(at: URL(fileURLWithPath: result.target.identifier)) {
            onHide()
            showToast(L10n.text("已复制文件名"), kind: .success)
        } else {
            showToast(L10n.text("复制失败", table: .plugins), kind: .error)
        }
        return true
    }

    @discardableResult
    func showSelectedFileInfo() -> Bool {
        guard let result = selectedActionResult,
              ([.file, .app].contains(result.source) || ApplicationsLauncherDomain.isApplicationResult(result)),
              result.actions.contains(.revealInFinder) else { return false }
        let url = URL(fileURLWithPath: result.target.identifier)
        closeActionsMenu()
        onHide()
        Task { @MainActor in
            do {
                try await ToolService.showLauncherFileInfo(at: url)
            } catch {
                WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
            }
        }
        return true
    }

    /// ⌘F reveals the selected file/app in Finder.
    func revealSelectionInFinder() -> Bool {
        guard currencyConversion == nil, timeZoneConversion == nil, unitConversion == nil,
              let result = selectedActionResult, isPermitted(result),
              result.actions.contains(.revealInFinder) else { return false }
        execute(result, action: .revealInFinder)
        return true
    }

    func showToast(_ message: String, kind: StatusToastKind) {
        toastTask?.cancel()
        let item = StatusToast(message: message, kind: kind)
        toast = item
        let duration = kind == .error || kind == .warning
            ? WindowRoomHUD.alertDuration
            : WindowRoomHUD.defaultDuration
        WindowRoomHUD.shared.show(message, kind: kind, duration: duration)
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
