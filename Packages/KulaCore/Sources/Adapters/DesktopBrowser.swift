import AppKit
import Contracts
import DirectActions
import Foundation
import ToolService

struct BrowserHit: Sendable, Equatable {
    let source: SearchBrowser
    let action: String
    let title: String
    let url: URL
    var visited: Date?
    var tab: BrowserTabTarget?

    var publicURL: String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        parts.fragment = nil
        parts.query = nil
        return parts.string ?? ""
    }

    var publicTitle: String {
        if title.contains("?") || title.contains("#") { return publicURL }
        return String(title.prefix(160))
    }
}

struct BrowserRuntime: Sendable {
    var load: @Sendable (SearchBrowser, String, BrowserSearchSettings, Data?) async throws -> [BrowserHit] = { source, action, settings, grant in
        if action == "tabs" {
            guard !source.mayIncludePrivateTabs, source.isRunning else { return [] }
            guard await source.automationPermission() == .authorized else { throw permissionStop(.automation) }
            let tabs = try await LauncherChromeBridge(browsers: [source]).tabs(authorizedOnly: true)
            return tabs.compactMap {
                guard let url = URL(string: $0.url), let tab = BrowserTabTarget($0.ref.identifier) else { return nil }
                return BrowserHit(source: source, action: action, title: $0.title, url: url, tab: tab)
            }
        }
        return try await desktopIO {
            var selected = settings
            selected.enabled = [source]
            if action == "history" {
                guard selected.historyAccess(for: source, chromeAccess: grant) == .authorized else {
                    throw DesktopStop(.sourceDisabled(.chrome))
                }
                return try selected.history(chromeAccess: grant).map {
                    BrowserHit(source: source, action: action, title: $0.title, url: $0.url, visited: $0.lastVisitedAt)
                }
            }
            guard selected.bookmarkAccess(for: source, chromeAccess: grant) == .authorized else {
                throw DesktopStop(.sourceDisabled(.chrome))
            }
            return try selected.bookmarks(chromeAccess: grant).map {
                BrowserHit(source: source, action: action, title: $0.title, url: $0.url)
            }
        }
    }

    var activate: @Sendable (BrowserTabTarget, URL) async throws -> Void = { tab, url in
        try await LauncherChromeBridge(browsers: [tab.browser]).activate(tab, expectedURL: url.absoluteString)
    }
    var open: @MainActor @Sendable (SearchBrowser, URL) async throws -> Bool = { source, url in
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleID) else { return false }
        let launched = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
        return launched.bundleIdentifier == source.bundleID
    }
}

func safeWebURL(_ url: URL) -> Bool {
    ["https", "http"].contains(url.scheme?.lowercased()) && url.host?.isEmpty == false &&
        url.user == nil && url.password == nil
}

extension OperationTool {
    func browserSources(_ action: String) -> Set<SearchBrowser> {
        let settings = host.settings()
        switch action {
        case "tabs", "activate": return host.enabled("tabs") ? settings.tabSources.filter { !$0.mayIncludePrivateTabs } : []
        case "history": return host.enabled("browserHistory") ? settings.historySources : []
        case "bookmarks": return host.enabled("bookmark") ? settings.bookmarkSources : []
        case "keyword": return KeywordCommand.builtIn.contains { host.enabled($0.keyword) } ? settings.enabled : []
        default: return settings.enabled
        }
    }

    private func sources(_ action: String, _ a: JSONValue) throws -> [SearchBrowser] {
        let enabled = browserSources(action)
        if let raw = a["browser"]?.stringValue {
            guard let source = SearchBrowser(rawValue: raw) else { throw invalidTarget("browser") }
            guard enabled.contains(source) else { throw DesktopStop(.sourceDisabled(.chrome)) }
            return [source]
        }
        guard !enabled.isEmpty else { throw DesktopStop(.sourceDisabled(.chrome)) }
        return SearchBrowser.allCases.filter { enabled.contains($0) }
    }

    func browserRead(_ action: String, _ a: JSONValue) async throws -> AdapterOutput {
        guard ["tabs", "history", "bookmarks"].contains(action) else { throw invalidTarget("action") }
        let since = try a["since"].map { _ in try Args.requiredDate(a, "since") }
        let query = a.text("query")
        var hits = [BrowserHit]()
        var available = false
        var denial: DesktopStop?
        for source in try sources(action, a) {
            do {
                let values = try await host.browser.load(source, action, host.settings(), host.grant())
                guard browserSources(action).contains(source) else { throw DesktopStop(.sourceDisabled(.chrome)) }
                available = true
                hits += values.filter { hit in
                    hit.source == source && safeWebURL(hit.url) && (since == nil || (hit.visited ?? .distantPast) >= since!) &&
                        (query.isEmpty || hit.publicTitle.localizedStandardContains(query) || hit.publicURL.localizedStandardContains(query))
                }
            } catch let stopped as DesktopStop { denial = stopped }
        }
        if !available, let denial { throw denial }
        if action == "history" { hits.sort { ($0.visited ?? .distantPast) > ($1.visited ?? .distantPast) } }
        let results: [JSONValue] = try hits.prefix(a.pageLimit).map { hit in
            let ref = try refs.issue(.operation(.browser(hit)))
            var item: [String: JSONValue] = ["source": .string(hit.source.rawValue), "title": .string(hit.publicTitle),
                                             "url": .string(hit.publicURL), "resultRef": .string(ref)]
            if hit.tab != nil { item["tabRef"] = .string(ref) }
            if let visited = hit.visited { item["visitedAt"] = .string(Args.iso(visited)) }
            return .object(item)
        }
        return desktopResult(action, "completed", ["results": .array(results)])
    }

    private func browserTarget(_ action: String, _ a: JSONValue) async throws -> BrowserHit {
        if let ref = (a["resultRef"] ?? a["tabRef"])?.stringValue {
            guard a["url"] == nil, a["browser"] == nil, a["resultRef"] == nil || a["tabRef"] == nil,
                  case .browser(let hit) = try refs.operation(ref), action != "activate" || hit.tab != nil,
                  browserSources(hit.action).contains(hit.source),
                  try await host.browser.load(hit.source, hit.action, host.settings(), host.grant()).contains(hit)
            else { throw staleTarget() }
            return hit
        }
        guard let browser = try sources(action, a).first else { throw staleTarget() }
        let url: URL?
        if action == "keyword" {
            let id = try Args.requiredString(a, "engineID")
            guard host.enabled(id), let engine = KeywordCommand.builtIn.first(where: { $0.keyword == id }) else {
                throw DesktopStop(.commandDisabled(id, settingsTab: "builtIn"))
            }
            url = engine.url(for: try Args.requiredString(a, "query"))
        } else {
            guard action == "open" else { throw invalidTarget("tabRef") }
            url = URL(string: try Args.requiredString(a, "url"))
        }
        guard let url, safeWebURL(url) else { throw invalidTarget("url") }
        return BrowserHit(source: browser, action: action, title: "", url: url)
    }

    func browserPlan(_ action: String, _ a: JSONValue) async throws -> DesktopWrite {
        let hit = try await browserTarget(action, a)
        return DesktopWrite(definition, .init(target: hit.source.name, changes: [hit.publicURL, a.text("query")])) {
            guard try await browserTarget(action, a) == hit else { throw staleTarget() }
            let opened: Bool
            if action == "activate", let tab = hit.tab {
                try await host.browser.activate(tab, hit.url)
                opened = true
            } else {
                opened = try await host.browser.open(hit.source, hit.url)
            }
            return desktopResult(action, opened ? "opened" : "failed", ["opened": .bool(opened), "source": .string(hit.source.rawValue)])
        }
    }
}
