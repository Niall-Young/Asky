import DirectActions

/// The displayed query and the consumed command token have separate lifetimes.
public struct LauncherInputState: Equatable {
    /// Default scope keyword: `bm ` searches Chrome bookmarks only.
    public static let bookmarkKeyword = "bm"
    public static let browserHistoryKeyword = "hy"
    /// Default token that enters terminal mode; users may customise it.
    public static let defaultTerminalKeyword = ">"

    public private(set) var text = ""
    public private(set) var command: KeywordCommand?
    public private(set) var pendingKeyword: String?
    public private(set) var tabs = false
    public var tabToken = "st"
    public private(set) var bookmarks = false
    public private(set) var browserHistory = false
    public private(set) var terminal = false
    public private(set) var links = false
    public private(set) var ai = false
    public var bookmarkToken = Self.bookmarkKeyword
    public var browserHistoryToken = Self.browserHistoryKeyword
    public var linkToken = "link"
    public var aiToken = "ai"
    public var terminalKeyword = Self.defaultTerminalKeyword

    public init() {}

    public var hasScope: Bool { command != nil || tabs || bookmarks || browserHistory || terminal || links || ai }

    public var rawQuery: String {
        if terminal { return terminalKeyword + " " + text }
        if tabs { return tabToken + " " + text }
        if bookmarks { return bookmarkToken + " " + text }
        if browserHistory { return browserHistoryToken + " " + text }
        if links { return linkToken + " " + text }
        if ai { return aiToken + " " + text }
        return command.map { $0.keyword + " " + text } ?? text
    }

    public mutating func edit(_ value: String, keywords: KeywordRegistry, bookmarksEnabled: Bool = true,
                              browserHistoryEnabled: Bool = true) {
        pendingKeyword = nil
        if !hasScope, let query = Self.matchTerminal(value, keyword: terminalKeyword) {
            terminal = true
            text = query
        } else if !hasScope, let query = Self.matchTerminal(value, keyword: tabToken) {
            tabs = true
            text = query
        } else if bookmarksEnabled, !hasScope, let query = Self.matchTerminal(value, keyword: bookmarkToken) {
            bookmarks = true
            text = query
        } else if browserHistoryEnabled, !hasScope, let query = Self.matchTerminal(value, keyword: browserHistoryToken) {
            browserHistory = true
            text = query
        } else if !hasScope, let query = Self.matchTerminal(value, keyword: linkToken) {
            links = true
            text = query
        } else if !hasScope, let query = Self.matchTerminal(value, keyword: aiToken) {
            ai = true
            text = query
        } else if !hasScope, let (matched, query) = keywords.matchInput(value) {
            command = matched
            text = query
        } else {
            text = value
        }
    }

    public mutating func replaceRawQuery(_ value: String, keywords: KeywordRegistry, bookmarksEnabled: Bool = true,
                              browserHistoryEnabled: Bool = true) {
        leaveCommand()
        edit(value, keywords: keywords, bookmarksEnabled: bookmarksEnabled, browserHistoryEnabled: browserHistoryEnabled)
    }

    /// Enters bookmark search with `query` already typed.
    public mutating func enterBookmarks(_ query: String) {
        leaveCommand()
        bookmarks = true
        text = query
    }

    public mutating func enterBrowserHistory(_ query: String) {
        leaveCommand()
        browserHistory = true
        text = query
    }

    public mutating func enterTabs(_ query: String) {
        leaveCommand()
        tabs = true
        text = query
    }

    /// Keep the input editable until the user picks a command sharing this keyword.
    public mutating func showChoices(for keyword: String, input: String) {
        leaveCommand()
        pendingKeyword = keyword
        text = input
    }

    public mutating func enterWebsite(_ website: KeywordCommand, query: String) {
        leaveCommand()
        command = website
        text = query
    }

    public mutating func enterAI(_ query: String) {
        leaveCommand()
        ai = true
        text = query
    }

    public mutating func enterLinks(_ query: String) {
        leaveCommand()
        links = true
        text = query
    }

    public mutating func leaveCommand() {
        pendingKeyword = nil
        tabs = false
        command = nil
        bookmarks = false
        browserHistory = false
        terminal = false
        links = false
        ai = false
    }

    /// Native text editing calls this even when the field has no characters to delete.
    public mutating func backspaceOnEmptyText() -> Bool {
        guard text.isEmpty, hasScope else { return false }
        leaveCommand()
        return true
    }

    /// Like keyword commands, the terminal token is committed only by a following space.
    static func matchTerminal(_ input: String, keyword: String = defaultTerminalKeyword) -> String? {
        guard !keyword.isEmpty else { return nil }
        let trimmed = input.drop(while: { $0.isWhitespace })
        guard let space = trimmed.firstIndex(where: { $0.isWhitespace }),
              trimmed[..<space].caseInsensitiveCompare(keyword) == .orderedSame else { return nil }
        return String(trimmed[space...].drop(while: { $0.isWhitespace }))
    }

    /// A terminal keyword is a single non-empty token.
    public static func isValidTerminalKeyword(_ keyword: String) -> Bool {
        !keyword.isEmpty && !keyword.contains(where: \.isWhitespace)
    }

}
