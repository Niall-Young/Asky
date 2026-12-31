import Adapters
import AppKit
import Contracts
import DirectActions
import LocalStore
import Router
import ScreenshotCore
import Search
import ToolService

/// Normalize once per query rather than once per command and alias.
struct BuiltInCommandMatcher {
    private let trimmed: String
    private let lower: String
    private let isASCII: Bool
    private let length: Int
    private let words: [Substring]
    private let compact: String

    init(_ query: String) {
        trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lower = trimmed.lowercased()
        isASCII = trimmed.utf8.count == trimmed.utf16.count
        length = trimmed.count
        words = isASCII ? Self.splitWords(lower) : []
        compact = isASCII ? Self.compactASCII(lower) : ""
    }

    static func matches(query: String, in aliases: [String], minASCIILength: Int = 3) -> Bool {
        Self(query).matches(in: aliases, minASCIILength: minASCIILength)
    }

    func matches(in aliases: [String], minASCIILength: Int = 3) -> Bool {
        guard length >= 2 else { return false }
        return aliases.contains { alias in
            if alias.caseInsensitiveCompare(trimmed) == .orderedSame { return true }
            if !isASCII { return alias.localizedStandardContains(trimmed) }
            guard compact.utf8.count >= minASCIILength else { return false }
            let aliasLower = alias.lowercased()
            if aliasLower.hasPrefix(lower) { return true }
            guard let first = lower.first, first.isLetter || first.isNumber else { return false }
            // Multiple query words may share an alias word, so only bound a single token.
            if words.count == 1, compact.utf8.count > aliasLower.utf8.count { return false }
            let aliasWords = Self.splitWords(aliasLower)
            if words.count > 1 {
                return words.allSatisfy { qWord in
                    aliasWords.contains { $0.hasPrefix(qWord) }
                }
            }
            if let qWord = words.first, aliasWords.contains(where: { $0.hasPrefix(qWord) }) {
                return true
            }
            return Self.compactASCII(aliasLower).hasPrefix(compact)
        }
    }

    func matchesKeywordPrefix(_ keyword: String, minASCIILength: Int = 3) -> Bool {
        guard !keyword.isEmpty, isASCII, length >= minASCIILength else { return false }
        return keyword.lowercased().hasPrefix(lower)
    }

    private static func splitWords(_ text: String) -> [Substring] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    }

    private static func compactASCII(_ text: String) -> String {
        String(text.filter { $0.isLetter || $0.isNumber })
    }
}

extension LauncherModel {
    var terminalTrigger: String {
        app.isSearchCommandEnabled("terminal") ? app.settings.terminalCommandKeyword : ""
    }

    var router: IntentRouter {
        IntentRouter(
            keywords: app.keywords,
            terminalKeyword: terminalTrigger,
            defaultCurrencyCode: app.preferences.defaultCurrencyCode,
            defaultTimeZoneIdentifier: app.preferences.defaultTimeZoneIdentifier,
            useNumberGroupingSeparator: app.preferences.useNumberGroupingSeparator
        )
    }

    var commandInput: (command: KeywordCommand, text: String)? {
        inputState.command.map { (command: $0, text: inputState.text) }
    }

    var terminalApplication: LauncherTerminalApplication {
        app.settings.terminalApplicationID.flatMap(LauncherTerminalApplication.init(rawValue:)) ?? .system
    }

    var terminalIcon: NSImage? { ToolService.launcherTerminalIcon(terminalApplication) }

    var isTerminalScope: Bool { inputState.terminal }
    static let preparedSearchCommands: [(id: String, rawTitle: String, localizedTitle: String, rawPinyin: PinyinCandidate?, localizedPinyin: PinyinCandidate?)] = AppModel.searchCommands.map { command in
        let localized = L10n.text(command.1)
        return (command.0, command.1, localized, PinyinCandidate(command.1), localized == command.1 ? nil : PinyinCandidate(localized))
    }

    private static let quicklinkAliasPinyin = AppModel.quicklinkCreateAliases.compactMap { PinyinCandidate($0) }

    static let legacyHistoryTitles = ["计算历史", L10n.text("计算历史")]

    static let defaultExpandedAppLimit = 8

    func move(_ delta: Int) {
        if isActionsMenuPresented {
            let count = filteredSecondaryActions.count
            if let next = MenuSelectionNavigation.clampedIndex(current: actionSelection, count: count, delta: delta),
               next != actionSelection {
                actionSelection = next
                actionNavigation.revealFromKeyboard(next)
            }
            return
        }
        guard !results.isEmpty else { return }
        if let sections = groupedResultSections {
            let order = sections.groups.flatMap(\.indices)
            guard let position = order.firstIndex(of: selection),
                  let next = MenuSelectionNavigation.clampedIndex(current: position, count: order.count, delta: delta),
                  next != position else { return }
            selection = order[next]
        } else if let next = MenuSelectionNavigation.clampedIndex(current: selection, count: results.count, delta: delta),
                  next != selection {
            selection = next
        }
    }

    func toggleTypeMenu() {
        guard showsFileTypeFilter else { return }
        if typeMenu.isPresented { typeMenu.close(); return }
        closeActionsMenu()
        typeMenu.open(LauncherFileType.allCases, selected: fileType)
    }

    func selectFileType(_ type: LauncherFileType) {
        guard showsFileTypeFilter, type != fileType else { return }
        fileType = type
        batches = []
        if filter == .files { configureProviders() }
        update()
    }

    func setFilter(_ value: LauncherFilter, query: String? = nil) {
        guard value != .files || app.preferences.fileSearchEnabled else { return }
        typeMenu.close()
        tagMenu.close()
        fileType = .all
        let text = query ?? (isBrowserHistoryScope ? "" : inputText)
        isClipboardScope = false
        clipboardScopeText = ""
        scriptScope = nil
        scriptArgument = ""
        quicklinkScope = nil
        quicklinkText = ""
        pluginScope = nil
        pluginText = ""
        folderStack = []
        folderText = ""
        lastSearchedFolder = nil
        if isWindowSearch && value != .windows { stopObservingWindowTerminations() }
        windowSnapshot = nil
        if value != .menuItems {
            cancelMenuSearchTask()
            menuSnapshot = nil
            menuSearchOpenedDirectly = false
        }
        if value != filter { filterOpenedDirectly = false }
        if value != .scriptHistory {
            scriptHistoryTarget = nil
            scriptHistoryReturn = nil
            scriptHistoryRecords = []
            scriptHistoryRows = []
        }
        if value != .snippets { snippetRows = [] }
        if value != .notepadSearch { notepadSearchRows = [] }
        if value != filter { selectedTags.removeAll() }
        filter = value
        filterText = text
        if value == .all { inputState.replaceRawQuery(text, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks) }
        if value != .all { inputState.leaveCommand() }
        rebuildProviders()
        batches = []
        update()
    }

    func enterLauncherFilter(_ category: LauncherFilter, directly: Bool = false, query: String = "") {
        let ownWindow = behindLauncherOwnWindow
        let externalPID = behindLauncherExternalPID
        let pasteTarget = snippetPasteTarget
        reset(preservingPresentation: true)
        behindLauncherOwnWindow = ownWindow
        behindLauncherExternalPID = externalPID
        snippetPasteTarget = pasteTarget
        setFilter(category, query: query)
        filterOpenedDirectly = directly
    }

    func enterClipboardScope(query: String) {
        isClipboardScope = true
        clipboardScopeText = query
        inputState.replaceRawQuery("", keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
        update()
        onEnterClipboard(query)
    }

    /// Category prefixes are parsed only at the root, never inside another mode or folder.
    func enterCategoryCommand(_ value: String) -> Bool {
        guard !isClipboardScope, quicklinkScope == nil, pluginScope == nil, filter == .all, folderScope == nil, !inputState.hasScope,
              let separator = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<separator])
        guard !token.isEmpty else { return false }
        let remainder = String(value[value.index(after: separator)...])
        if let command = CalendarCommand.allCases.first(where: {
            app.isSearchCommandEnabled($0.rawValue) && app.commandKeyword($0.rawValue).caseInsensitiveCompare(token) == .orderedSame
        }) {
            openCalendar(command, text: remainder)
            return true
        }
        if app.isSearchCommandEnabled("clipboard"),
           app.commandKeyword("clipboard").caseInsensitiveCompare(token) == .orderedSame {
            enterClipboardScope(query: remainder)
            return true
        }
        guard let command = LauncherFilter.commands.first(where: {
            app.isSearchCommandEnabled($0.0) && app.commandKeyword($0.0).caseInsensitiveCompare(token) == .orderedSame
        }), let category = LauncherFilter(commandID: command.0) else { return false }
        setFilter(category, query: remainder)
        return true
    }

    /// Clear search text in place. Arguments, folders and plugin pages own their navigation.
    private var clearsQueryOnEscape: Bool {
        if !hasScope || isTabScope || isBookmarkScope || isBrowserHistoryScope { return true }
        guard filter != .all, scriptScope == nil, folderScope == nil else { return false }
        return filter == .scriptHistory || isDirectFilterSession || isWindowSearch
    }

    func handleEscape() {
        if !inputText.isEmpty && clearsQueryOnEscape {
            inputText = ""
        } else if hasScope {
            leaveCommand()
        } else {
            onHide()
        }
    }

    func leaveCommand() {
        if let pluginUI, (pluginUI.page?.depth ?? 0) > 0 {
            pluginUI.send("back")
            return
        }
        guard hasScope else { return }
        if filter == .scriptHistory {
            if let previous = scriptHistoryReturn {
                setFilter(.scriptSearch, query: previous.query)
                selection = min(previous.selection, max(0, results.count - 1))
                filterOpenedDirectly = previous.direct
            } else {
                setFilter(.all, query: "")
            }
            return
        }
        if isBrowserHistoryScope {
            inputState.replaceRawQuery("", keywords: app.keywords)
            update()
            return
        }
        if isClipboardScope {
            isClipboardScope = false
            clipboardScopeText = ""
            onLeaveClipboard()
            update()
            return
        }
        if let script = scriptScope {
            scriptScope = nil
            scriptArgument = ""
            inputState.replaceRawQuery("", keywords: app.keywords)
            update()
            if filter == .scriptSearch, let index = results.firstIndex(where: { $0.target.identifier == script.id.uuidString }) {
                selection = index
            }
            return
        }
        if quicklinkScope != nil {
            let text = quicklinkText
            quicklinkScope = nil
            quicklinkText = ""
            inputState.replaceRawQuery(text, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            update()
            return
        }
        if pluginScope != nil {
            let text = pluginText
            pluginScope = nil
            pluginText = ""
            inputState.replaceRawQuery(text, keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
            update()
            return
        }
        if showsFileTypeFilter && fileType != .all {
            selectFileType(.all)
            return
        }
        if let previous = folderStack.popLast() {
            folderText = folderStack.isEmpty ? "" : previous.previousText
            update()
            return
        }
        if filter != .all {
            setFilter(.all)
            return
        }
        inputState.leaveCommand()
        update()
    }

    func navigateBack() {
        guard showsBackButton else { return }
        typeMenu.close()
        closeActionsMenu()
        if filter == .scriptHistory || isClipboardScope || pluginScope != nil || isBrowserHistoryScope {
            leaveCommand()
        } else if let previous = folderStack.popLast() {
            if folderStack.isEmpty && filter == .all { fileType = .all }
            folderText = folderStack.isEmpty ? "" : previous.previousText
            update()
        } else if filter != .all {
            setFilter(.all, query: clearsQueryOnEscape ? "" : nil)
        } else {
            inputState.replaceRawQuery("", keywords: app.keywords)
            update()
        }
        if let mainField = typeMenu.mainField, let window = mainField.window {
            window.makeFirstResponder(mainField)
            if let editor = mainField.currentEditor() as? NSTextView {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }

    func backspaceOnEmptyInput() -> Bool {
        if isClipboardScope {
            guard clipboardScopeText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        if scriptScope != nil {
            guard scriptArgument.isEmpty else { return false }
            leaveCommand()
            return true
        }
        if quicklinkScope != nil {
            guard quicklinkText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        if pluginScope != nil {
            guard pluginText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        if showsFileTypeFilter && fileType != .all && inputText.isEmpty {
            selectFileType(.all)
            return true
        }
        if folderScope != nil {
            guard folderText.isEmpty else { return false }
            if app.preferences.folderBackspaceBehavior == .exitNavigation {
                folderStack = []
                folderText = ""
                filterText = ""
                inputState.replaceRawQuery("", keywords: app.keywords, bookmarksEnabled: canSearchBookmarks)
                update()
            } else {
                leaveCommand()
            }
            return true
        }
        if filter != .all {
            guard inputText.isEmpty else { return false }
            leaveCommand()
            return true
        }
        guard inputState.backspaceOnEmptyText() else { return false }
        update()
        return true
    }

    @discardableResult
    func enterSelectedFolder() -> Bool {
        guard !isActionsMenuPresented, results.indices.contains(selection) else { return false }
        let result = results[selection]
        guard result.source == .file, result.target.kind != Self.fileSearchKind,
              let folder = ToolService.launcherFolder(at: result.target.identifier) else { return false }
        folderStack.append((folder, inputText))
        folderText = ""
        update()
        return true
    }

    var canEnterSelectedFolder: Bool {
        guard results.indices.contains(selection),
              results[selection].source == .file,
              results[selection].target.kind != Self.fileSearchKind else { return false }
        return ToolService.launcherFolder(at: results[selection].target.identifier) != nil
    }

    func isExactTrigger(_ result: SearchResult, query: String) -> Bool {
        guard result.source == .keyword else { return false }
        let id = result.target.identifier
        let trigger: String?
        switch result.target.kind {
        case "keyword-match", "quicklink-keyword-match", "launcher-alias", "terminal-command": return true
        case "snippet": return result.score >= 1000
        case SettingsPageCommands.resultKind: trigger = app.preferences.settingsPageAliases[id]
        case "script": trigger = app.preferences.scriptAlias(for: id)
        case "search-command": trigger = app.commandKeyword(id)
        case "plugin-command": trigger = pluginCommands.first { $0.id == id }?.command.keyword
        case SystemSettingsLauncherDomain.resultKind: trigger = app.preferences.systemSettingAliases[id]
        case "system-action", "window-command", "window-room", "quick-action": trigger = keyword(for: result)
        default: return false
        }
        return trigger?.caseInsensitiveCompare(query) == .orderedSame
    }

    func keyword(for result: SearchResult) -> String? {
        guard result.source == .keyword else { return nil }
        if result.target.kind == "script" { return app.preferences.scriptAlias(for: result.target.identifier) }
        if result.target.kind == "application-menu-item"
            || result.target.kind == "application-menu-permission"
            || result.target.kind == AICapabilitiesLauncherDomain.targetKind {
            return nil
        }
        if result.target.kind == "search-command",
           AppModel.quicklinkCommandIDs.contains(result.target.identifier)
            || AppModel.scriptCommandIDs.contains(result.target.identifier)
            || SnippetCommand(rawValue: result.target.identifier) != nil
            || ContactsCommand(rawValue: result.target.identifier) != nil || CalendarCommand(rawValue: result.target.identifier) != nil {
            let keyword = app.commandKeyword(result.target.identifier)
            return keyword.isEmpty ? nil : keyword
        }
        if result.target.kind == "snippet" {
            let keyword = app.snippets.first(where: { $0.id == result.target.identifier })?.normalizedKeyword ?? ""
            return keyword.isEmpty ? nil : keyword
        }
        if Self.isQuicklinkKind(result.target.kind) {
            return quicklink(for: result)?.normalizedKeyword
        }
        if result.target.kind == "window-room", let id = UUID(uuidString: result.target.identifier) {
            return app.preferences.enabledWindowRoom(id: id)?.keyword
        }
        if result.target.kind == "window-command",
           let command = WindowTilingCommandID(rawValue: result.target.identifier) {
            let alias = app.preferences.windowCommandAlias(command)
            return alias.isEmpty ? nil : alias
        }
        if result.target.kind == "quick-action" {
            let alias = app.preferences.quickActions.active(result.target.identifier)?.alias ?? ""
            return alias.isEmpty ? nil : alias
        }
        if result.target.kind == "system-action",
           let actionID = SystemActionID(rawValue: result.target.identifier) {
            let alias = app.preferences.systemActionAlias(actionID)
            return alias.isEmpty ? nil : alias
        }
        if result.target.kind == "keyword-match" {
            return KeywordCommand.builtIn.first { $0.url(for: "")?.absoluteString == result.target.identifier }?.keyword
        }
        if let command = commandInput?.command {
            return KeywordCommand.builtIn.first { $0.urlTemplate == command.urlTemplate }?.keyword
        }
        return KeywordCommand.builtIn.first {
            $0.url(for: query.trimmingCharacters(in: .whitespacesAndNewlines))?.absoluteString == result.target.identifier
        }?.keyword
    }

    /// Active user-facing trigger keyword or alias rendered as a filled tag on Launcher result rows.
    /// Distinct from `keyword(for:)`, which preserves canonical built-in IDs for brand artwork lookup.
    func commandTag(for result: SearchResult) -> String? {
        let kind = result.target.kind
        let id = result.target.identifier
        if kind == "script" { return scriptScope == nil ? app.preferences.scriptAlias(for: id) : nil }
        if kind == "quicklink-expanded"
            || kind == "application-menu-item"
            || kind == "application-menu-permission"
            || kind == AICapabilitiesLauncherDomain.targetKind {
            return nil
        }
        if kind == "launcher-alias" {
            return result.title.isEmpty ? nil : result.title
        }
        switch result.source {
        case .app, .shortcut:
            if kind == "application-window" { return nil }
            let alias = configuredAlias(for: result) ?? ""
            return alias.isEmpty ? nil : alias
        default:
            break
        }
        if kind == "search-command" {
            let trigger = app.commandKeyword(id)
            return trigger.isEmpty ? nil : trigger
        }
        if kind == Self.fileSearchKind {
            let trigger = app.commandKeyword("files")
            return trigger.isEmpty ? nil : trigger
        }
        if kind == "tab-search" {
            let trigger = app.commandKeyword("tabs")
            return trigger.isEmpty ? nil : trigger
        }
        if kind == Self.bookmarkSearchKind {
            let trigger = app.commandKeyword("bookmark")
            return trigger.isEmpty ? nil : trigger
        }
        if kind == Self.browserHistorySearchKind {
            let trigger = app.commandKeyword("browserHistory")
            return trigger.isEmpty ? nil : trigger
        }
        if kind == "terminal-command" {
            let trigger = app.settings.terminalCommandKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            return trigger.isEmpty ? nil : trigger
        }
        if kind == "snippet" {
            let trigger = app.snippets.first(where: { $0.id == id })?.normalizedKeyword ?? ""
            return trigger.isEmpty ? nil : trigger
        }
        if Self.isQuicklinkKind(kind) {
            let trigger = quicklink(for: result)?.normalizedKeyword ?? ""
            return trigger.isEmpty ? nil : trigger
        }
        if kind == "window-room", let uuid = UUID(uuidString: id) {
            let trigger = app.preferences.enabledWindowRoom(id: uuid)?.keyword ?? ""
            return trigger.isEmpty ? nil : trigger
        }
        if kind == "window-command", let command = WindowTilingCommandID(rawValue: id) {
            let alias = app.preferences.windowCommandAlias(command)
            return alias.isEmpty ? nil : alias
        }
        if kind == "quick-action" {
            let alias = app.preferences.quickActions.active(id)?.alias ?? ""
            return alias.isEmpty ? nil : alias
        }
        if kind == "system-action", let actionID = SystemActionID(rawValue: id) {
            let alias = app.preferences.systemActionAlias(actionID)
            return alias.isEmpty ? nil : alias
        }
        if kind == SystemSettingsLauncherDomain.resultKind {
            let alias = app.preferences.systemSettingAliases[id] ?? ""
            return alias.isEmpty ? nil : alias
        }
        if kind == SettingsPageCommands.resultKind {
            let alias = app.preferences.settingsPageAliases[id] ?? ""
            return alias.isEmpty ? nil : alias
        }
        if kind == "plugin-command" {
            let trigger = pluginCommands.first { $0.id == id }?.command.keyword ?? ""
            return trigger.isEmpty ? nil : trigger
        }
        if result.source == .keyword {
            if kind == "keyword-match",
               let active = app.keywords.commands.first(where: { $0.url(for: "")?.absoluteString == id })?.keyword,
               !active.isEmpty {
                return active
            }
            if let command = commandInput?.command, !command.keyword.isEmpty {
                return command.keyword
            }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let active = app.keywords.commands.first(where: { $0.url(for: trimmed)?.absoluteString == id })?.keyword,
               !active.isEmpty {
                return active
            }
            return keyword(for: result)
        }
        return nil
    }

    func matchSearchCommands(for trimmed: String, pinyinQuery: [UInt8]?) -> [SearchResult] {
        let windowMgmtInLauncher = app.preferences.windowManagementEnabled && app.preferences.windowManagementShowInLauncher
        var exactMatches: [SearchResult] = []
        var exactTitleMatches: [SearchResult] = []
        var nameMatches: [SearchResult] = []
        let matcher = BuiltInCommandMatcher(trimmed)
        for command in Self.preparedSearchCommands where app.isSearchCommandEnabled(command.id) {
            let keyword = app.commandKeyword(command.id)
            let exact = !trimmed.isEmpty && keyword.caseInsensitiveCompare(trimmed) == .orderedSame
            // Keep explicit display keywords usable when window management also lists display actions.
            if windowMgmtInLauncher, !exact,
               (command.id == "windowPreviousDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.previousDisplay))
                || (command.id == "windowNextDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.nextDisplay)) {
                continue
            }
            let snippetCommand = SnippetCommand(rawValue: command.id)
            let notepadCommand = NotepadCommand(rawValue: command.id)
            let calendarCommand = CalendarCommand(rawValue: command.id)
            let isCategory = command.id == AppModel.quicklinkCreate.0 || command.id == AppModel.scriptCreate.0
                || calendarCommand != nil || snippetCommand != nil || notepadCommand != nil
                || ContactsCommand(rawValue: command.id) != nil || LauncherFilter(commandID: command.id) != nil
                || ["newChat", "clipboard", "bookmark", "browserHistory", "tabs", "link", "colorPicker",
                    "screenshotArea", "screenshotFullScreen", "screenshotScroll", "screenshotOCR", "screenshotPin", "screenshotAskAI",
                    "windowPreviousDisplay", "windowNextDisplay"].contains(command.id)
            var exactTitle = false
            var categoryName = false
            if isCategory && !trimmed.isEmpty {
                if command.rawTitle.caseInsensitiveCompare(trimmed) == .orderedSame
                    || command.localizedTitle.caseInsensitiveCompare(trimmed) == .orderedSame
                    || (command.id == "calculatorHistory" && Self.legacyHistoryTitles.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                    exactTitle = true
                    categoryName = true
                } else if command.rawTitle.localizedStandardContains(trimmed)
                    || command.localizedTitle.localizedStandardContains(trimmed)
                    || matcher.matchesKeywordPrefix(keyword)
                    || snippetCommand.map({ matcher.matches(in: $0.aliases) }) == true
                    || notepadCommand.map({ matcher.matches(in: $0.aliases) }) == true
                    || calendarCommand.map({ matcher.matches(in: $0.aliases) }) == true
                    || matchesBuiltInCommandAlias(id: command.id, matcher: matcher) {
                    categoryName = true
                } else if let pinyinQuery {
                    if let rawPinyin = command.rawPinyin,
                       PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: rawPinyin) {
                        categoryName = true
                    } else if command.id == AppModel.quicklinkCreate.0, Self.quicklinkAliasPinyin.contains(where: {
                        PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: $0)
                    }) {
                        categoryName = true
                    } else if let localizedPinyin = command.localizedPinyin,
                              PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: localizedPinyin) {
                        categoryName = true
                    }
                }
            }
            guard exact || categoryName,
                  command.id != "browserHistory" || canSearchBrowserHistory,
                  command.id != "bookmark" || canSearchBookmarks,
                  command.id != "tabs" || tabCoordinator != nil else { continue }
            let result = SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: command.id),
                                      title: command.localizedTitle, actions: [.open], score: 100)
            if exact { exactMatches.append(result) }
            else if exactTitle { exactTitleMatches.append(result) }
            else { nameMatches.append(result) }
        }
        return exactMatches + exactTitleMatches + nameMatches
    }

    private func matchesBuiltInCommandAlias(id: String, matcher: BuiltInCommandMatcher) -> Bool {
        let aliases: [String] = switch id {
        case "newChat":
            ["new chat", "ai chat", "ask ai"]
        case "browserHistory":
            ["history", "browser history", "browsing history", "浏览历史", "历史记录"]
        case "bookmark":
            ["bookmark", "bookmarks", "search bookmarks", "chrome bookmarks", "书签"]
        case "tabs":
            ["tab", "tabs", "chrome tabs", "search tabs", "open tabs", "标签页"]
        case "colorPicker":
            ["color picker", "colour picker", "eyedropper", "取色"]
        case "screenshotArea":
            ["screenshot", "capture", "snip", "截屏", "区域截图", "窗口截图"]
        case "screenshotFullScreen":
            ["full screenshot", "fullscreen", "screen capture", "全屏", "截全屏"]
        case "screenshotScroll":
            ["scroll screenshot", "long screenshot", "scrolling capture", "长截图", "截长图", "滚动截图"]
        case "screenshotOCR":
            ["ocr", "text recognition", "extract text", "文字识别", "识别文字", "取字"]
        case "screenshotPin":
            ["pin", "pin image", "float", "贴图", "置顶图片"]
        case "screenshotAskAI":
            ["ask ai", "window ai", "capture window", "window to ai", "link window", "截取当前窗口到 AI", "截取窗口到 AI", "窗口截图", "当前窗口", "截屏问 AI", "链接窗口"]
        case "colorHistory":
            ["color history", "颜色历史"]
        case "link", "quickLinks", AppModel.quicklinkCreate.0, AppModel.scriptCreate.0:
            AppModel.commandAliases(for: id)
        case "clipboard":
            ["clipboard", "clipboard history", "search clipboard"]
        case "script-history":
            ["script run history", "脚本历史"]
        case "script-search":
            ["search script commands", "scripts", "搜索脚本"]
        case "shortcuts":
            ["shortcut", "shortcuts", "apple shortcuts", "search shortcuts"]
        case "windows":
            ["window", "windows", "search windows"]
        case "windowManagement":
            ["window", "windows", "window management", "window tiling", "window rooms", "rooms"]
        case "systemActions":
            ["system", "system action", "system actions"]
        case "systemSettings":
            ["system settings", "system preferences", "macos settings", "系统设置", "系统偏好设置"]
        case "plugins":
            ["plugin", "plugins", "search plugins"]
        case "calculator":
            ["calculator", "calculation"]
        case "conversion":
            ["conversion", "conversions", "unit conversion", "units"]
        case "currency":
            ["currency", "exchange rate", "forex"]
        case "calculatorHistory":
            ["calculator", "calculation history", "conversion history"]
        case "files":
            ["files", "search files"]
        case "applications":
            ["applications", "apps", "search apps"]
        case "contacts-create":
            ["新建联系人", "添加联系人", "创建联系人", "create contact", "new contact", "add contact", "contacts"]
        case "contacts-manage":
            ["管理联系人", "联系人设置", "manage contacts", "contacts settings"]
        case "contacts":
            ["contact", "contacts", "search contacts", "联系人", "通讯录", "通訊錄", "聯絡人"]
        case "menuItems":
            ["menus", "menu items", "app menu", "search menu"]
        default:
            []
        }
        return matcher.matches(in: aliases)
    }

    func sampleColor(afterHiding: Bool) async -> OpenRouteOutcome {
        if afterHiding { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return .cancelled }
        guard app.preferences.colorPickerEnabled else { return .featureDisabled(.colorPicker) }
        guard app.isSearchCommandEnabled("colorPicker") else { return .commandDisabled("colorPicker", settingsTab: "colorPicker") }
        guard !ToolService.isSamplingScreenColor else { return .busy }
        let format = app.preferences.screenColorFormat
        return await withCheckedContinuation { continuation in
            ToolService.pickScreenColor(format: format, shouldCopy: { [app] in
                app.isSearchCommandEnabled("colorPicker")
            }, onCopy: { [app] color in
                app.colorHistory.recordCopiedColor(color, formatted: color.formatted(format))
            }) { copied in
                guard let copied else { continuation.resume(returning: .cancelled); return }
                continuation.resume(returning: copied ? .completed : .failed(L10n.text("无法复制所选颜色，请重试。")))
            }
        }
    }

    func pickScreenColor(afterHiding: Bool) {
        guard app.isSearchCommandEnabled("colorPicker") else { return }
        Task {
            if case .failed(let message) = await sampleColor(afterHiding: afterHiding) {
                WindowRoomHUD.shared.show(message, kind: .error)
            }
        }
    }

    func executeSearchCommand(_ r: SearchResult) {
        recordSearchCommandUsage(commandID: r.target.identifier, title: r.title)
        guard AppModel.searchCommands.contains(where: { $0.0 == r.target.identifier }),
              app.isSearchCommandEnabled(r.target.identifier) else { return }
        if r.target.identifier == "newChat" {
            onOpenNewChat?()
            return
        }
        if let notepadCommand = NotepadCommand(rawValue: r.target.identifier), notepadCommand != .search {
            onHide()
            onOpenNotepad?(notepadCommand)
            return
        }
        if r.target.identifier == AppModel.scriptCreate.0 {
            performScriptOperation(.create)
            return
        }
        if r.target.identifier == AppModel.quicklinkCreate.0 {
            activeForm = .quicklink(QuicklinkForm(direct: false))
            return
        }
        if let calendar = CalendarCommand(rawValue: r.target.identifier) {
            openCalendar(calendar, text: pendingCommandArgument)
            return
        }
        if r.target.identifier == ContactsCommand.create.rawValue {
            createContact()
            return
        }
        if r.target.identifier == ContactsCommand.manage.rawValue {
            manageContacts()
            return
        }
        if r.target.identifier == SnippetCommand.create.rawValue {
            editSnippet(nil, text: snippetPasteTarget.selectedText())
            return
        }
        if r.target.identifier == SnippetCommand.manage.rawValue {
            manageSnippets()
            return
        }
        if r.target.identifier == "clipboard" {
            enterClipboardScope(query: pendingCommandArgument)
            return
        }
        if r.target.identifier == "colorPicker" {
            onHide()
            pickScreenColor(afterHiding: true)
            return
        }
        if let screenshotCommand = ScreenshotCommand(rawValue: r.target.identifier) {
            let externalPID = behindLauncherExternalPID
            onHide()
            onExecuteScreenshot?(screenshotCommand, true, externalPID)
            return
        }
        if r.target.identifier == "windowPreviousDisplay" || r.target.identifier == "windowNextDisplay" {
            guard ToolService.launcherHasMultipleDisplays else {
                status = L10n.text("当前仅有一块屏幕，无法切换")
                return
            }
            let direction = r.target.identifier == "windowPreviousDisplay" ? -1 : 1
            let ownWindow = behindLauncherOwnWindow
            let externalPID = behindLauncherExternalPID
            onHide()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                do {
                    if let ownWindow, ownWindow.isVisible {
                        try await ToolService.moveOwnWindowDisplay(direction, window: ownWindow)
                    } else if let pid = externalPID ?? ToolService.frontmostExternalApplicationPID() {
                        try await ToolService.moveApplicationWindowDisplay(direction, for: pid)
                    }
                } catch WindowSearchError.accessibility {
                    await AccessibilityAlertPresenter.present(for: app)
                } catch {
                    // Ignore when no movable window is available behind the launcher.
                }
            }
            return
        }
        if let category = LauncherFilter(commandID: r.target.identifier) {
            setFilter(category, query: pendingCommandArgument)
            return
        }
        if ["tabs", "bookmark", "browserHistory"].contains(r.target.identifier) {
            enterBrowserSearch(r.target.identifier, query: pendingCommandArgument)
            return
        }
        enterScopedCommand(r.target.identifier, query: pendingCommandArgument)
    }

    /// Use the selected identity, since multiple commands can share their typed prefix.
    func enterScopedCommand(_ id: String, query: String) {
        switch id {
        case "ai": inputState.enterAI(query)
        case "link": inputState.enterLinks(query)
        default:
            guard let preset = KeywordCommand.builtIn.first(where: { $0.keyword == id }),
                  let command = app.keywords.commands.first(where: { $0.urlTemplate == preset.urlTemplate }) else { return }
            inputState.enterWebsite(command, query: query)
        }
        update()
    }

    // Explicit launches must still enter the requested scope after its keyword is cleared.
    func enterBrowserSearch(_ id: String, query: String) {
        switch id {
        case "tabs" where canSearchTabs: inputState.enterTabs(query)
        case "browserHistory" where canSearchBrowserHistory: inputState.enterBrowserHistory(query)
        case "bookmark" where canSearchBookmarks: inputState.enterBookmarks(query)
        default: return
        }
        update()
    }

    func defaultBuiltInSearchCommands() -> [SearchResult] {
        let windowMgmtInLauncher = app.preferences.windowManagementEnabled && app.preferences.windowManagementShowInLauncher
        return AppModel.searchCommands.compactMap { command in
            guard app.isSearchCommandEnabled(command.0),
                  command.0 != "browserHistory" || canSearchBrowserHistory,
                  command.0 != "bookmark" || canSearchBookmarks,
                  command.0 != "tabs" || tabCoordinator != nil else { return nil }
            if windowMgmtInLauncher,
               (command.0 == "windowPreviousDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.previousDisplay))
                || (command.0 == "windowNextDisplay" && app.preferences.isWindowCommandVisibleInLauncher(.nextDisplay)) {
                return nil
            }
            return SearchResult(
                source: .keyword,
                target: TargetRef(kind: "search-command", identifier: command.0),
                title: L10n.text(command.1),
                actions: [.open],
                score: 50
            )
        }
    }

    func populateDefaultExpandedResults() {
        isShowingDefaultExpandedResults = true
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        if searchProviders == nil {
            if let cachedApps = apps.cachedDefaultResults(limit: Self.defaultExpandedAppLimit) {
                let feed = buildDefaultExpandedFeed(loadedApps: cachedApps)
                defaultExpandedSectionOverrides = feed.sectionOverrides
                direct = feed.results
                publish()
            } else {
                let initialFeed = buildDefaultExpandedFeed(loadedApps: nil)
                defaultExpandedSectionOverrides = initialFeed.sectionOverrides
                direct = initialFeed.results
                publish()
                let appsProvider = apps
                let revision = inputRevision
                defaultAppsTask = Task { [weak self] in
                    let loadedApps = await appsProvider.defaultResults(limit: Self.defaultExpandedAppLimit)
                    guard !Task.isCancelled, let self,
                          revision == self.inputRevision,
                          self.isShowingDefaultExpandedResults,
                          self.launcherWindowMode == .expanded,
                          self.filter == .all, !self.hasScope,
                          self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    let feed = self.buildDefaultExpandedFeed(loadedApps: loadedApps)
                    self.defaultExpandedSectionOverrides = feed.sectionOverrides
                    self.direct = feed.results
                    self.publish()
                }
            }
        } else {
            defaultExpandedSectionOverrides = [:]
            direct = defaultBuiltInSearchCommands()
            publish()
        }
    }

    func searchFolder(_ folder: URL) {
        let text = folderText
        let type = fileType
        let excluded = app.settings.excludedDirectories
        let respectGitignore = app.settings.respectsGitignore
        let revision = inputRevision
        lastSearchedFolder = folder
        batches = []
        isSearching = true
        remainingSearchProviders = 1
        // Same rule as scoped browser search: rows from the previous query must not stay
        // actionable while the replacement folder query is still debouncing.
        direct = []
        publish()
        searchTask = Task { [weak self] in
            do {
                if !text.isEmpty { try await Task.sleep(for: .milliseconds(60)) }
                let rows = try await ToolService.searchLauncherFolder(
                    folder,
                    query: text,
                    excluded: excluded,
                    respectGitignore: respectGitignore,
                    type: type
                )
                guard let self, !Task.isCancelled, revision == self.inputRevision,
                      self.folderScope == folder, self.folderText == text else { return }
                self.direct = rows
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.publish()
            } catch {
                guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.status = L10n.text("无法读取文件夹，请检查访问权限或文件夹是否已移动。")
                self.publish()
            }
        }
    }

    func searchScopedBrowser(_ text: String) {
        let searchingTabs = inputState.tabs
        let searchingHistory = isBrowserHistoryScope
        let scopedCoordinator = searchingHistory ? historyCoordinator : (searchingTabs ? tabCoordinator : bookmarkCoordinator)
        let revision = inputRevision
        direct = []
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searchingTabs, searchProviders == nil, scopedCoordinator != nil,
           let warmTabs = chrome.searchCached(hasText ? text : "", limit: LauncherFilter.categoryLimit) {
            batches = [SearchBatch(queryID: QueryID(0), provider: .chromeTab, results: warmTabs)]
            remainingSearchProviders = 0
            isSearching = false
            publish()
            return
        }
        isSearching = scopedCoordinator != nil
        remainingSearchProviders = isSearching ? 1 : 0
        // Bookmarks and cache-missed tabs resolve asynchronously. Publish the empty state
        // right away so the previous query's rows cannot be read as the new query's answer,
        // and cannot be opened with Return while the debounce or the provider is still running.
        batches = []
        publish()
        guard isSearching, let coordinator = scopedCoordinator else { return }
        searchTask = Task { [weak self] in
            do { if hasText { try await Task.sleep(for: .milliseconds(60)) } }
            catch { return }
            guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
            coordinator.query(text, allowEmpty: true) { [weak self] batch in
                // A batch that arrives after the query moved on belongs to a superseded
                // search and must never replace the newer query's rows.
                guard let self, revision == self.inputRevision,
                      searchingHistory ? self.isBrowserHistoryScope : (searchingTabs ? self.inputState.tabs : self.inputState.bookmarks),
                      self.inputState.text == text else { return }
                self.batches = [batch]
                self.remainingSearchProviders = 0
                self.isSearching = false
                self.publish()
            }
        }
    }

    func retainedBatches(for query: String) -> [SearchBatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedQuery = FuzzyMatch.normalize(text)
        guard !normalizedQuery.isEmpty else { return [] }
        let pinyinQuery = PinyinMatcher.normalizeQuery(text)
        let webQuery = FuzzyMatch.WebQuery(text)
        // Reuse concrete targets that still match the new input. Query-dependent
        // actions (links, keyword URLs, AI prompts) are always rebuilt separately.
        return batches.compactMap { previous in
            guard searchSources.contains(previous.provider),
                  [.app, .file, .bookmark, .chromeTab, .shortcut].contains(previous.provider) else { return nil }
            var batch = previous
            batch.results = batch.results.filter { result in
                if [.bookmark, .chromeTab].contains(result.source) {
                    guard let webQuery else { return false }
                    return FuzzyMatch.webMatches(webQuery, title: result.title, url: result.subtitle)
                }
                return FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: result.title) != nil
            }
            return batch
        }
    }

    func openApplication(_ result: SearchResult) {
        _ = startApplicationLaunch(result)
    }

    func launchApplication(_ result: SearchResult) async -> OpenRouteOutcome {
        guard let launch = startApplicationLaunch(result) else { return .busy }
        return await launch.value
    }

    private func startApplicationLaunch(_ result: SearchResult) -> Task<OpenRouteOutcome, Never>? {
        guard !pendingApplicationLaunch else { return nil }
        pendingApplicationLaunch = true
        let launchQuery = currentUsageQuery
        let revision = inputRevision
        searchTask?.cancel()
        coordinator.cancel()
        onWillHide()
        let url = URL(filePath: result.target.identifier)
        let apps = self.apps
        let store = app.store
        // Let the field-editor / SwiftUI action finish before tearing down its
        // view tree. The launch must survive reset(), and never write into a
        // later search session if Launch Services reports a delayed failure.
        return Task { [onHide, applicationOpener] in
            defer { if self.inputRevision == revision { self.pendingApplicationLaunch = false } }
            onHide()
            Task.detached(priority: .userInitiated) {
                apps.recordLaunch(path: url.path, title: result.title, query: launchQuery)
                try? ActivityStore(store).append(kind: "launcher", sourceID: "launcher", text: result.title)
            }
            await Task.yield()
            do {
                try await applicationOpener(url)
                return .opened
            } catch {
                let alert = AppDialog.make()
                alert.messageText = L10n.format("无法打开应用“%@”", result.title)
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: L10n.text("好"))
                NSApp.activate()
                _ = await AppDialog.present(alert)
                return .failed(error.localizedDescription)
            }
        }
    }

    func confirmQuit() {
        guard !isConfirmingQuit else { return }
        isConfirmingQuit = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isConfirmingQuit = false }
            let alert = QuitAskyCommand.makeAlert()
            NSApp.activate()
            let response = await AppDialog.present(alert)
            alert.window.orderOut(nil)
            if response == .alertFirstButtonReturn { self.onQuit() }
        }
    }

    func switchChromeTab(_ r: SearchResult) {
        guard let target = BrowserTabTarget(r.target.identifier) else { return }
        let expected = r.subtitle
        chromeSwitchTask?.cancel()
        let revision = inputRevision
        chromeSwitchTask = Task {
            guard app.isSearchCommandEnabled("tabs"), isCurrentAction(revision) else { return }
            do {
                try await LauncherChromeBridge(browsers: app.browserSearch.tabSources).activate(target, expectedURL: expected)
                guard isCurrentAction(revision) else { return }
                onHide()
            } catch {
                guard isCurrentAction(revision) else { return }
                status = L10n.text("标签已变化或已关闭，请重新搜索。")
                chrome.invalidate()
            }
        }
    }

    func runShortcut(_ name: String) {
        Task { _ = await performShortcut(name) }
    }

    func performShortcut(_ name: String) async -> OpenRouteOutcome {
        guard !app.preferences.hiddenShortcutNames.contains(name) else { return .notFound }
        recordShortcutUsage(name)
        onHide()
        for await state in ToolService.runLauncherShortcut(name: name) {
            switch state {
            case .started: break
            case .completed(let output):
                let message = output.isEmpty
                    ? L10n.format("快捷指令 %@ 已完成", name)
                    : L10n.format("快捷指令 %@：%@", name, output)
                WindowRoomHUD.shared.show(message, kind: .success)
                return .completed
            case .failed(let message):
                WindowRoomHUD.shared.show(L10n.format("快捷指令 %@ 失败：%@", name, message), kind: .error)
                return .failed(message)
            }
        }
        return .cancelled
    }

    // MARK: Terminal (explicit `>` only)

    func runTerminal(_ command: String) {
        guard app.isSearchCommandEnabled("terminal") else { return }
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        terminalTask?.cancel()
        let cwd = URL(filePath: app.settings.terminalWorkingDirectory)
        let application = terminalApplication
        let revision = inputRevision
        terminalTask = Task {
            defer { if !Task.isCancelled { terminalTask = nil } }
            guard isCurrentAction(revision), app.isSearchCommandEnabled("terminal") else { return }
            do {
                try await terminalOpener(command, cwd, application)
                guard isCurrentAction(revision) else { return }
                onHide()
            } catch {
                guard isCurrentAction(revision) else { return }
                status = error.localizedDescription
            }
        }
    }

    func stopTerminal() { app.terminal.stop() }
}
