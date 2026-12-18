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

    public var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public static func source(for result: SearchResult) -> Self? {
        if result.source == .chromeTab, result.target.kind == "chromeTab" {
            return BrowserTabTarget(result.target.identifier)?.browser
        }
        if result.source == .bookmark, result.target.kind.hasPrefix("bookmark.") {
            return Self(rawValue: String(result.target.kind.dropFirst("bookmark.".count)))
        }
        return nil
    }
}

public extension SearchResult {
    var isSafariTab: Bool { source == .chromeTab && SearchBrowser.source(for: self) == .safari }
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

    public var tabSources: Set<SearchBrowser> {
        safariTabsEnabled ? enabled : enabled.subtracting([.safari])
    }

    public init() {}

    private enum CodingKeys: CodingKey { case enabled, folders, safariTabsEnabled }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Set<SearchBrowser>.self, forKey: .enabled)
        folders = try values.decode([SearchBrowser: Data].self, forKey: .folders)
        // Earlier versions only opted in to the extension's non-private tabs.
        safariTabsEnabled = try values.decodeIfPresent(Bool.self, forKey: .safariTabsEnabled) ?? false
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
