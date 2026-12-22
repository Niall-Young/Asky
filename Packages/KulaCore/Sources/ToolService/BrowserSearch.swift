import AppKit
import Contracts
import Foundation
import os

/// Only browsers explicitly selected for local launcher search. Chrome's AI tools
/// retain their separate, Chrome-only permissions and target identifiers.
public enum SearchBrowser: String, CaseIterable, Codable, Sendable {
    case chrome, safari, dia, ego

    public var name: String {
        switch self {
        case .chrome: "Google Chrome"
        case .safari: "Safari"
        case .dia: "Dia"
        case .ego: "ego(lite)"
        }
    }

    public var bundleID: String {
        switch self {
        case .chrome: "com.google.Chrome"
        case .safari: "com.apple.Safari"
        case .dia: "company.thebrowser.dia"
        case .ego: "com.citrolabs.ego.lite"
        }
    }

    public var bookmarkRoot: URL {
        let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library")
        switch self {
        case .chrome: return ChromeBookmarkService.defaultRoot
        case .safari: return library.appending(path: "Safari")
        case .dia: return library.appending(path: "Application Support/Dia/User Data")
        case .ego: return library.appending(path: "Application Support/Citro Labs/ego lite")
        }
    }

    // Neither scripting dictionary identifies private windows.
    public var mayIncludePrivateTabs: Bool { self == .safari || self == .dia }

    public var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public static func source(for result: SearchResult) -> Self? {
        if result.source == .chromeTab, result.target.kind == "chromeTab" {
            return BrowserTabTarget(result.target.identifier)?.browser
        }
        if result.source == .browserHistory, result.target.kind.hasPrefix("history.") {
            return Self(rawValue: String(result.target.kind.dropFirst("history.".count)))
        }
        if result.source == .bookmark, result.target.kind.hasPrefix("bookmark.") {
            return Self(rawValue: String(result.target.kind.dropFirst("bookmark.".count)))
        }
        return nil
    }
}

public extension SearchResult {
    var mayBePrivateTab: Bool { source == .chromeTab && SearchBrowser.source(for: self)?.mayIncludePrivateTabs == true }
}

public struct BrowserTabTarget: Sendable, Equatable {
    public let browser: SearchBrowser
    public let windowID: String
    public let tabID: String

    public init?(_ identifier: String) {
        let parts = identifier.components(separatedBy: ":")
        if parts.count == 2 { browser = .chrome }
        else if parts.count == 3, let source = SearchBrowser(rawValue: parts[0]) { browser = source }
        else { return nil }
        // Dia exposes opaque text IDs, unlike the integer IDs used by the other browsers.
        if browser == .dia {
            guard let window = parts[1].removingPercentEncoding, !window.isEmpty,
                  let tab = parts[2].removingPercentEncoding, !tab.isEmpty else { return nil }
            windowID = window
            tabID = tab
            return
        }
        guard let w = Int(parts[parts.count - 2]), let t = Int(parts[parts.count - 1]) else { return nil }
        windowID = String(w)
        tabID = String(t)
    }
}

/// Provider-scoped. Revalidate grants and read each source before reusing a
/// merge. Age filtering may produce fresh history buffers, so compare their
/// contents outside the lock. Bookmark snapshots share storage until mutated.
public final class BrowserSearchSnapshots: Sendable {
    private let history = OSAllocatedUnfairLock(initialState: (inputs: [[BrowserHistoryEntry]](), rows: [BrowserHistoryEntry]()))
    private let bookmarks = OSAllocatedUnfairLock(initialState: (inputs: [[ChromeBookmark]](), rows: [ChromeBookmark]()))

    public init() {}

    func mergeHistory(_ inputs: [[BrowserHistoryEntry]]) throws -> [BrowserHistoryEntry] {
        let cached = history.withLock { $0 }
        if cached.inputs == inputs { return cached.rows }
        try Task.checkCancellation()
        let rows = inputs.count == 1 ? inputs[0] : BrowserHistoryService.latest(inputs.flatMap { $0 })
        try Task.checkCancellation()
        history.withLock { $0 = (inputs, rows) }
        return rows
    }

    func mergeBookmarks(_ inputs: [[ChromeBookmark]]) throws -> [ChromeBookmark] {
        guard inputs.count != 1 else { return inputs[0] }
        let cached = bookmarks.withLock { $0 }
        if cached.inputs.count == inputs.count, zip(cached.inputs, inputs).allSatisfy({ old, new in
            old.withUnsafeBufferPointer { lhs in new.withUnsafeBufferPointer { rhs in
                lhs.count == rhs.count && lhs.baseAddress == rhs.baseAddress
            } }
        }) { return cached.rows }
        try Task.checkCancellation()
        let rows = inputs.flatMap { $0 }
        try Task.checkCancellation()
        bookmarks.withLock { $0 = (inputs, rows) }
        return rows
    }
}

public struct BrowserSearchSettings: Codable, Equatable, Sendable {
    public static let key = "launcher.browserSearch"
    public var enabled: Set<SearchBrowser> = [.chrome]
    public var folders: [SearchBrowser: Data] = [:]
    public var bookmarkEnabled: Set<SearchBrowser> = []
    public var tabsEnabled: Set<SearchBrowser> = []
    public var historyFolders: [SearchBrowser: Data] = [:]
    public var historyEnabled: Set<SearchBrowser> = []

    public var bookmarkSources: Set<SearchBrowser> { enabled.intersection(bookmarkEnabled) }
    public var tabSources: Set<SearchBrowser> { enabled.intersection(tabsEnabled) }
    public var historySources: Set<SearchBrowser> { enabled.intersection(historyEnabled) }

    public init() {}

    private enum CodingKeys: CodingKey { case enabled, folders, bookmarkEnabled, tabsEnabled, historyEnabled, historyFolders }
    private enum LegacyKeys: CodingKey { case safariTabsEnabled, diaTabsEnabled }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Set<SearchBrowser>.self, forKey: .enabled)
        folders = try values.decode([SearchBrowser: Data].self, forKey: .folders)
        historyFolders = try values.decodeIfPresent([SearchBrowser: Data].self, forKey: .historyFolders) ?? [:]
        historyEnabled = try values.decodeIfPresent(Set<SearchBrowser>.self, forKey: .historyEnabled) ?? []
        // Older installs searched Chrome and explicitly granted bookmark folders.
        bookmarkEnabled = try values.decodeIfPresent(Set<SearchBrowser>.self, forKey: .bookmarkEnabled)
            ?? Set(folders.keys).union(enabled.intersection([.chrome]))
        if let tabs = try values.decodeIfPresent(Set<SearchBrowser>.self, forKey: .tabsEnabled) {
            tabsEnabled = tabs
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            tabsEnabled = enabled.intersection([.chrome, .ego])
            if try legacy.decodeIfPresent(Bool.self, forKey: .safariTabsEnabled) == true { tabsEnabled.insert(.safari) }
            if try legacy.decodeIfPresent(Bool.self, forKey: .diaTabsEnabled) == true { tabsEnabled.insert(.dia) }
        }
    }

    public func bookmarkAccess(for browser: SearchBrowser, chromeAccess: Data?) -> ChromeBookmarkService.AccessState {
        let grant = browser == .chrome ? chromeAccess : folders[browser]
        guard browser == .chrome || grant != nil else { return .denied }
        return ChromeBookmarkService.accessState(root: browser.bookmarkRoot, accessBookmark: grant, browser: browser)
    }

    public func historyAccess(for browser: SearchBrowser, chromeAccess: Data?) -> BrowserHistoryService.AccessState {
        let grant = historyGrant(for: browser, chromeAccess: chromeAccess)
        guard browser == .safari || grant != nil else { return .denied }
        return BrowserHistoryService.accessState(root: browser.bookmarkRoot, accessBookmark: grant, browser: browser)
    }

    public func historyGrant(for browser: SearchBrowser, chromeAccess: Data?) -> Data? {
        historyFolders[browser] ?? (browser == .chrome ? chromeAccess : folders[browser])
    }

    public func history(chromeAccess: Data?, now: Date = .now, snapshots: BrowserSearchSnapshots? = nil) throws -> [BrowserHistoryEntry] {
        var inputs = [[BrowserHistoryEntry]]()
        for browser in SearchBrowser.allCases where historySources.contains(browser) {
            try Task.checkCancellation()
            let grant = historyGrant(for: browser, chromeAccess: chromeAccess)
            guard browser == .safari || grant != nil,
                  let items = try? BrowserHistoryService.read(root: browser.bookmarkRoot, accessBookmark: grant,
                                                              browser: browser, now: now) else { continue }
            inputs.append(items)
        }
        try Task.checkCancellation()
        guard !inputs.isEmpty else { throw BrowserHistoryService.ReadFailure.unreadable }
        return try (snapshots ?? BrowserSearchSnapshots()).mergeHistory(inputs)
    }

    public func bookmarks(chromeAccess: Data?, snapshots: BrowserSearchSnapshots? = nil) throws -> [ChromeBookmark] {
        var inputs = [[ChromeBookmark]]()
        for browser in SearchBrowser.allCases where bookmarkSources.contains(browser) {
            try Task.checkCancellation()
            let grant = browser == .chrome ? chromeAccess : folders[browser]
            guard browser == .chrome || grant != nil else { continue }
            guard let items = try? ChromeBookmarkService.read(root: browser.bookmarkRoot,
                                                             accessBookmark: grant, browser: browser) else { continue }
            inputs.append(items)
        }
        try Task.checkCancellation()
        guard !inputs.isEmpty else { throw ChromeBookmarkService.ReadFailure.unreadable }
        return try (snapshots ?? BrowserSearchSnapshots()).mergeBookmarks(inputs)
    }
}
