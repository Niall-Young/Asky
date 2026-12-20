import AppKit
import Contracts
import Foundation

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

public struct BrowserSearchSettings: Codable, Equatable, Sendable {
    public static let key = "launcher.browserSearch"
    public var enabled: Set<SearchBrowser> = [.chrome]
    public var folders: [SearchBrowser: Data] = [:]
    public var safariTabsEnabled = false
    public var diaTabsEnabled = false

    public var historyFolders: [SearchBrowser: Data] = [:]
    public var historyEnabled: Set<SearchBrowser> = []
    public var historySources: Set<SearchBrowser> { enabled.intersection(historyEnabled) }

    public var tabSources: Set<SearchBrowser> {
        var sources = enabled
        if !safariTabsEnabled { sources.remove(.safari) }
        if !diaTabsEnabled { sources.remove(.dia) }
        return sources
    }

    public init() {}

    private enum CodingKeys: CodingKey { case enabled, folders, safariTabsEnabled, diaTabsEnabled, historyEnabled, historyFolders }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Set<SearchBrowser>.self, forKey: .enabled)
        folders = try values.decode([SearchBrowser: Data].self, forKey: .folders)
        historyFolders = try values.decodeIfPresent([SearchBrowser: Data].self, forKey: .historyFolders) ?? [:]
        historyEnabled = try values.decodeIfPresent(Set<SearchBrowser>.self, forKey: .historyEnabled) ?? []
        // Previous browser selections did not include consent for potentially private tabs.
        diaTabsEnabled = try values.decodeIfPresent(Bool.self, forKey: .diaTabsEnabled) ?? false
        safariTabsEnabled = try values.decodeIfPresent(Bool.self, forKey: .safariTabsEnabled) ?? false
    }

    public func historyGrant(for browser: SearchBrowser, chromeAccess: Data?) -> Data? {
        historyFolders[browser] ?? (browser == .chrome ? chromeAccess : folders[browser])
    }

    public func history(chromeAccess: Data?, now: Date = .now) throws -> [BrowserHistoryEntry] {
        var entries = [BrowserHistoryEntry]()
        var readable = false
        for browser in SearchBrowser.allCases where historySources.contains(browser) {
            try Task.checkCancellation()
            let grant = historyGrant(for: browser, chromeAccess: chromeAccess)
            guard browser == .safari || grant != nil,
                  let items = try? BrowserHistoryService.read(root: browser.bookmarkRoot, accessBookmark: grant,
                                                              browser: browser, now: now) else { continue }
            readable = true
            entries = BrowserHistoryService.latest(entries + items)
        }
        try Task.checkCancellation()
        guard readable else { throw BrowserHistoryService.ReadFailure.unreadable }
        return entries
    }

    public func bookmarks(chromeAccess: Data?) throws -> [ChromeBookmark] {
        var results = [ChromeBookmark]()
        var readable = false
        for browser in SearchBrowser.allCases where enabled.contains(browser) {
            try Task.checkCancellation()
            let grant = browser == .chrome ? chromeAccess : folders[browser]
            guard browser == .chrome || grant != nil else { continue }
            guard let items = try? ChromeBookmarkService.read(root: browser.bookmarkRoot,
                                                             accessBookmark: grant, browser: browser) else { continue }
            readable = true
            results += items
        }
        guard readable else { throw ChromeBookmarkService.ReadFailure.unreadable }
        return results
    }
}
