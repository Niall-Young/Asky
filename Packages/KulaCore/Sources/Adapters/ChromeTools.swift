import Foundation
import AppKit
import Contracts
import ToolService
import Search

public typealias ChromeBridge = LauncherChromeBridge

/// Launcher provider: cached results are shown first; the cache is refreshed in the background with a bounded lifetime.
public final class ChromeTabsProvider: SearchProvider, @unchecked Sendable {
    public let source = SearchSource.chromeTab
    let bridge: ChromeBridge
    let cache = CacheBox()
    let maxAge: TimeInterval

    final class CacheBox: @unchecked Sendable {
        let lock = NSLock()
        var tabs: [ChromeBridge.Tab] = []
        var at = Date.distantPast
        var generation = 0
        var refresh: Task<Void, Never>?
    }

    public init(bridge: ChromeBridge = .init(), maxAge: TimeInterval = 5) {
        self.bridge = bridge
        self.maxAge = maxAge
    }

    /// Pure in-memory tab search when a snapshot is already warm; returns `nil` if not yet fetched.
    public func searchCached(_ query: String, limit: Int) -> [SearchResult]? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard limit > 0 else { return [] }
        guard bridge.isRunning else { return [] }
        let (tabs, loaded, stale) = cache.lock.withLock {
            (cache.tabs, cache.at != .distantPast, Date().timeIntervalSince(cache.at) > maxAge)
        }
        guard loaded else { return nil }
        if stale { refreshInBackground() }
        return rankTabs(tabs, query: q, limit: limit)
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !Task.isCancelled, limit > 0, bridge.isRunning else { return [] }
        let (snapshot, stale, generation) = cache.lock.withLock {
            (cache.tabs, Date().timeIntervalSince(cache.at) > maxAge, cache.generation)
        }
        var tabs = snapshot
        if stale {
            if snapshot.isEmpty {
                tabs = (try? await bridge.tabs()) ?? []
                guard !Task.isCancelled, cache.lock.withLock({
                    guard generation == cache.generation else { return false }
                    cache.tabs = tabs
                    cache.at = Date()
                    return true
                }) else { return [] }
            } else {
                refreshInBackground()
            }
        }
        return rankTabs(tabs, query: q, limit: limit)
    }

    private func rankTabs(_ tabs: [ChromeBridge.Tab], query q: String, limit: Int) -> [SearchResult] {
        if q.isEmpty {
            return tabs.prefix(limit).map { tab in
                SearchResult(source: .chromeTab, target: tab.ref, title: tab.title.isEmpty ? tab.url : tab.title,
                             subtitle: tab.url, actions: [.switchTo, .copy(tab.url)], score: 1)
            }
        }
        let pinyinQuery = PinyinMatcher.normalizeQuery(q)
        return tabs.compactMap { t -> SearchResult? in
            let title = t.title.lowercased(), url = t.url.lowercased()
            let directScore: Double = title.hasPrefix(q) ? 0.9 : title.contains(q) ? 0.7 : url.contains(q) ? 0.5 : 0
            let pinyinScore: Double
            if let pinyinQuery, let candidate = PinyinCandidate(t.title),
               let s = PinyinMatcher.score(queryBytes: pinyinQuery, in: candidate) {
                pinyinScore = s
            } else {
                pinyinScore = 0
            }
            let score = max(directScore, pinyinScore)
            guard score > 0 else { return nil }
            return SearchResult(source: .chromeTab, target: t.ref, title: t.title.isEmpty ? t.url : t.title,
                                subtitle: t.url, actions: [.switchTo, .copy(t.url)], score: score)
        }.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }

    /// URLs from the last tab snapshot; never queries Chrome.
    public var cachedURLs: [URL] { cache.lock.withLock { cache.tabs.compactMap { URL(string: $0.url) } } }

    public func invalidate() {
        cache.lock.withLock {
            cache.generation += 1
            cache.refresh?.cancel()
            cache.refresh = nil
            cache.tabs = []
            cache.at = .distantPast
        }
    }

    func refreshInBackground() {
        cache.lock.withLock {
            guard cache.refresh == nil, !Task.isCancelled else { return }
            let generation = cache.generation
            cache.refresh = Task { [bridge, cache] in
                guard !Task.isCancelled else { return }
                let tabs = try? await bridge.tabs()
                cache.lock.withLock {
                    guard generation == cache.generation else { return }
                    if let tabs { cache.tabs = tabs; cache.at = Date() }
                    cache.refresh = nil
                }
            }
        }
    }
}

public struct ChromeListTabsTool: ToolAdapter {
    let bridge: ChromeBridge
    public init(_ bridge: ChromeBridge = .init()) { self.bridge = bridge }

    public var definition: ToolDefinition {
        ToolDefinition(name: "chrome_list_tabs", summary: CoreLocalization.text("列出 Chrome 普通窗口中的标签页（标题、URL）"),
                       inputSchema: Args.schema(["query": Args.stringProp, "limit": Args.intProp], required: []),
                       source: .chrome, effect: .read, confirmation: .never, externallyExposable: true)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let q = try Args.string(a["query"], "query", required: false)?.lowercased()
        let limit = Args.int(a["limit"], default: 50, max: 200)
        let tabs = try await bridge.tabs()
            .filter { q == nil || $0.title.lowercased().contains(q!) || $0.url.lowercased().contains(q!) }
            .prefix(limit)
        return AdapterOutput(output: .array(tabs.map { ["windowID": .string($0.windowID), "tabID": .string($0.tabID),
                                                         "title": .string($0.title), "url": .string($0.url)] }),
                             targets: tabs.map(\.ref))
    }
}

public struct ChromeActivateTabTool: ToolAdapter {
    let bridge: ChromeBridge
    public init(_ bridge: ChromeBridge = .init()) { self.bridge = bridge }

    public var definition: ToolDefinition {
        ToolDefinition(name: "chrome_activate_tab", summary: CoreLocalization.text("切换到指定的 Chrome 标签页"),
                       inputSchema: Args.schema(["windowID": Args.stringProp, "tabID": Args.stringProp, "url": Args.stringProp],
                                                required: ["windowID", "tabID"]),
                       source: .chrome, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm,
                       externallyExposable: true)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let w = try Args.requiredString(a, "windowID"), t = try Args.requiredString(a, "tabID")
        guard let tab = try await bridge.tabs().first(where: { $0.windowID == w && $0.tabID == t }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("该标签页已关闭或不可访问"))
        }
        return ConfirmationPreview(target: "Chrome 标签页", changes: ["切换到「\(tab.title)」", tab.url])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let tab = try await bridge.activate(windowID: try Args.requiredString(a, "windowID"),
                                            tabID: try Args.requiredString(a, "tabID"),
                                            expectedURL: try Args.string(a["url"], "url", required: false))
        return AdapterOutput(output: ["title": .string(tab.title), "url": .string(tab.url)], targets: [tab.ref])
    }
}

public struct ChromeSearchBookmarksTool: ToolAdapter {
    private let loadBookmarks: @Sendable () throws -> [ChromeBookmark]
    private let urlOpener: @MainActor @Sendable (URL) -> Bool

    public init(loadBookmarks: @escaping @Sendable () throws -> [ChromeBookmark] = { try ChromeBookmarkService.read() },
                urlOpener: @escaping @MainActor @Sendable (URL) -> Bool = { ToolService.openLauncherURL($0) }) {
        self.loadBookmarks = loadBookmarks
        self.urlOpener = urlOpener
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "chrome_search_bookmarks",
            summary: CoreLocalization.text("搜索或列出 Chrome 书签（支持标题、拼音与网址匹配）"),
            inputSchema: Args.schema(["query": Args.stringProp, "limit": Args.intProp], required: []),
            source: .chrome,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let limit = Args.int(a["limit"], default: 30, max: 100)
        let bookmarks: [ChromeBookmark]
        do {
            bookmarks = try loadBookmarks()
        } catch ChromeBookmarkService.ReadFailure.permissionDenied {
            throw ToolError(.permissionDenied, CoreLocalization.text("未授权读取 Chrome 书签目录，请在设置中授权书签文件夹"))
        } catch {
            throw ToolError(.unavailable, CoreLocalization.text("无法读取 Chrome 书签目录"))
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [ChromeBookmark]
        if q.isEmpty {
            matched = Array(bookmarks.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }.prefix(limit))
        } else if let webQuery = FuzzyMatch.WebQuery(q) {
            let scored: [(ChromeBookmark, Double)] = bookmarks.compactMap { item in
                let preparedTitle = FuzzyMatch.PreparedCandidate(item.title)
                let normalizedURL = FuzzyMatch.normalize(item.url.absoluteString)
                if let s = FuzzyMatch.webScore(webQuery, title: preparedTitle, normalizedURL: normalizedURL) {
                    return (item, s)
                }
                if PinyinMatcher.matches(q, in: item.title) {
                    return (item, 0.45)
                }
                return nil
            }
            matched = scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
        } else {
            let lowered = q.lowercased()
            matched = Array(bookmarks.filter {
                $0.title.lowercased().contains(lowered)
                    || $0.url.absoluteString.lowercased().contains(lowered)
                    || PinyinMatcher.matches(q, in: $0.title)
            }.prefix(limit))
        }
        let items: [JSONValue] = matched.map { item in
            var dict: [String: JSONValue] = [
                "title": .string(item.title),
                "url": .string(item.url.absoluteString),
            ]
            if let addedAt = item.addedAt {
                dict["addedAt"] = .string(Args.iso(addedAt))
            }
            return .object(dict)
        }
        let targets = matched.map { TargetRef(kind: "url", identifier: $0.url.absoluteString) }
        return AdapterOutput(output: .array(items), targets: targets)
    }
}

public struct ChromeOpenURLTool: ToolAdapter {
    private let urlOpener: @MainActor @Sendable (URL) -> Bool

    public init(urlOpener: @escaping @MainActor @Sendable (URL) -> Bool = { ToolService.openLauncherURL($0) }) {
        self.urlOpener = urlOpener
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "chrome_open_url",
            summary: CoreLocalization.text("在默认浏览器中打开书签或网页链接"),
            inputSchema: Args.schema(["url": Args.stringProp, "title": Args.stringProp], required: ["url"]),
            source: .chrome,
            effect: .write,
            writeKind: .create,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func validatedURL(_ a: JSONValue) throws -> (url: URL, title: String?) {
        let raw = try Args.requiredString(a, "url")
        let title = try Args.string(a["title"], "title", required: false)
        let normalized = raw.lowercased().hasPrefix("www.") ? "https://" + raw : raw
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("仅支持打开 http 或 https 网页链接"))
        }
        return (url, title)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let (url, title) = try validatedURL(a)
        return ConfirmationPreview(
            target: title ?? url.host ?? url.absoluteString,
            changes: [url.absoluteString]
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let (url, title) = try validatedURL(a)
        let opened = try await MainActor.run {
            try Task.checkCancellation()
            return urlOpener(url)
        }
        guard opened else {
            throw ToolError(.adapterFailure, CoreLocalization.text("无法在浏览器中打开该链接"))
        }
        let resolvedTitle = title ?? url.host ?? url.absoluteString
        return AdapterOutput(
            output: ["title": .string(resolvedTitle), "url": .string(url.absoluteString)],
            targets: [TargetRef(kind: "url", identifier: url.absoluteString)]
        )
    }
}
