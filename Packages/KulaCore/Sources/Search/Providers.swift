import Foundation
import Contracts
import os
import LocalStore
import ToolService

/// Immutable, bounded search index. Refresh on settings writes or when a
/// retention window may have advanced. Detail rows only use the ID lookup.
public struct CalculatorHistorySnapshot: Sendable {
    private let revision: UInt64
    private let retention: CalculatorHistoryRetention
    private let loadedAt: Date
    private let records: [CalculatorHistoryRecord]
    private let byID: [String: CalculatorHistoryRecord]

    public static func load(from store: LocalStore, retention: CalculatorHistoryRetention) async -> Self {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let revision = store.settingsRevision
                let now = Date()
                let records = ToolService.calculatorHistory(in: store, retention: retention, now: now)
                let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                continuation.resume(returning: Self(revision: revision, retention: retention, loadedAt: now,
                                                    records: records, byID: byID))
            }
        }
    }

    public func isCurrent(in store: LocalStore, retention: CalculatorHistoryRetention, now: Date = .now) -> Bool {
        revision == store.settingsRevision && self.retention == retention &&
            (retention == .unlimited || now.timeIntervalSince(loadedAt) < 60)
    }

    public func record(id: String) -> CalculatorHistoryRecord? { byID[id] }

    public func search(_ query: String) -> [CalculatorHistoryRecord] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return records }
        return records.filter {
            $0.expression.localizedStandardContains(text) || $0.result.localizedStandardContains(text)
                || $0.equation?.localizedStandardContains(text) == true
        }
    }
}

/// Installed applications from standard folders (plus one level of vendor subfolders such as
/// "/Applications/Adobe …"), ranked by fuzzy match + recent launches. The index is rebuilt when
/// any scanned folder changes; rebuilds reuse unchanged bundles, so an install costs one parse.
/// With a `cacheURL`, the index survives relaunches: a new process only re-checks each bundle's
/// Info.plist date instead of parsing every bundle again.
public final class AppsProvider: SearchProvider {
    public let source = SearchSource.app
    private let roots: [URL]
    private let extraApps: [URL]
    private let preferredLanguages: [String]
    private let cacheURL: URL?
    private let usageStore: LauncherUsageStore?
    private struct IndexedApp: Codable, Equatable {
        let name: String
        let path: String
        let resolvedPath: String
        let searchNames: Set<String>
        let stamp: Date?
    }
    private struct Index: Codable, Equatable {
        var apps: [IndexedApp]
        var stamps: [String: Date]
        var rootPaths: [String: [String]]
    }
    private struct PreparedIndex: Sendable {
        var index: Index
        var retryAfter: ContinuousClock.Instant?
        var additions: Set<String> = []
        let byPath: [String: IndexedApp]
        var prepared: [[FuzzyMatch.PreparedCandidate]]
        init(_ index: Index) {
            self.index = index
            self.byPath = Dictionary(index.apps.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            self.prepared = index.apps.map { $0.searchNames.map(FuzzyMatch.PreparedCandidate.init) }
        }
    }
    /// Cached names depend on the parser, the scanned locations and the user's languages.
    private struct CacheFile: Codable {
        var version: Int
        var sources: [String]
        var languages: [String]
        var index: Index
    }
    private static let cacheVersion = 3
    private let additions = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private let invalidated = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let index = OSAllocatedUnfairLock<PreparedIndex?>(initialState: nil)
    /// Serializes rebuilds so a background prewarm and a first search never parse twice.
    private let buildLock = NSLock()
    private let usage = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])
    private let hiddenPaths = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private let watcherLock = NSLock()
    private nonisolated(unsafe) var appWatcher: LocalDirectoryWatcher?
    private nonisolated(unsafe) var refreshTimer: DispatchSourceTimer?
    private let watcherQueue = DispatchQueue(label: "com.asky.apps-provider.watcher", qos: .utility)
    private let onChangedBox = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public var onIndexChanged: (@Sendable () -> Void)? {
        get { onChangedBox.withLock { $0 } }
        set { onChangedBox.withLock { $0 = newValue } }
    }

    public init(roots: [URL] = AppsProvider.defaultRoots,
                extraApps: [URL] = AppsProvider.defaultExtraApps,
                preferredLanguages: [String] = Locale.preferredLanguages,
                cacheURL: URL? = nil,
                usageStore: LauncherUsageStore? = nil) {
        self.roots = roots
        self.extraApps = extraApps
        self.preferredLanguages = preferredLanguages
        self.cacheURL = cacheURL
        self.usageStore = usageStore
    }

    deinit { refreshTimer?.cancel() }

    public static var defaultRoots: [URL] {
        ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
         "/System/Library/CoreServices/Applications", NSHomeDirectory() + "/Applications",
         NSHomeDirectory() + "/Library/Application Support/JetBrains/Toolbox/apps"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Single launchable apps living in folders that are otherwise full of system internals.
    public static var defaultExtraApps: [URL] {
        [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)]
    }

    public func invalidate() { invalidated.withLock { $0 = true } }

    public func setAddedApplications(_ paths: Set<String>) {
        additions.withLock { $0 = paths }
    }

    /// Builds the index off the main thread so the first launcher query does not wait for it,
    /// and keeps an `FSEvents` watcher active so newly installed or deleted apps appear immediately.
    public func prewarm() {
        ensureWatching()
        Task.detached(priority: .userInitiated) { [self] in _ = loadPreparedIndex() }
    }

    private func ensureWatching() {
        watcherLock.lock()
        defer { watcherLock.unlock() }
        guard refreshTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: watcherQueue)
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.refreshIndex() }
        timer.resume()
        refreshTimer = timer
        let watchPaths = roots.map(\.path).filter { FileManager.default.fileExists(atPath: $0) }
        guard !watchPaths.isEmpty else { return }
        appWatcher = LocalDirectoryWatcher(paths: watchPaths, latency: 0.2, queue: watcherQueue) { [weak self] _ in
            self?.refreshIndex()
        }
    }

    private func refreshIndex() {
        let previousApps = index.withLock { $0?.index.apps }
        let updated = loadPreparedIndex()
        if updated.index.apps != previousApps { onIndexChanged?() }
    }

    /// Paths of indexed applications, building the index if needed. Blocks; call off the main thread.
    public func applicationPaths() -> [String] { loadPreparedIndex().index.apps.map(\.path) }

    /// Full localized catalog for Settings, including hidden apps. May rebuild the index.
    public func applicationCatalog() -> [(name: String, path: String)] {
        loadPreparedIndex().index.apps.map { ($0.name, $0.path) }
    }

    private static func normalizedLaunchPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public func recordLaunch(path: String, title: String? = nil, query: String? = nil, at date: Date = Date()) {
        let normalized = Self.normalizedLaunchPath(path)
        usage.withLock {
            $0[path] = date
            if normalized != path { $0[normalized] = date }
        }
        if let usageStore {
            let resolvedTitle = title ?? index.withLock { prepared in
                prepared?.index.apps.first(where: { $0.path == path || $0.resolvedPath == normalized })?.name
            } ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            usageStore.recordUse(kind: .app, targetID: path, title: resolvedTitle, query: query, at: date)
        }
    }

    /// Resolves a single indexed application from memory without touching disk.
    public func cachedAppResult(forPath path: String) -> SearchResult? {
        guard let apps = index.withLock({ $0?.index.apps }) else { return nil }
        let hidden = hiddenPaths.withLock { $0 }
        let normalized = LauncherUsageStore.normalizeTargetID(path, kind: .app)
        guard let app = apps.first(where: {
            $0.path == path || LauncherUsageStore.normalizeTargetID($0.path, kind: .app) == normalized
        }), !Self.isHidden(app, in: hidden) else { return nil }
        return SearchResult(
            source: .app,
            target: TargetRef(kind: "app", identifier: app.path),
            title: app.name,
            subtitle: CoreLocalization.text("应用"),
            actions: [.open, .revealInFinder],
            score: 1.0
        )
    }

    /// Recheck a published result against the current exclusions without
    /// resolving symlinks again. Unknown paths may belong to external aliases.
    public func cachedVisibility(forPath path: String) -> Bool? {
        guard let app = index.withLock({ $0?.byPath[path] }) else { return nil }
        return !Self.isHidden(app, in: hiddenPaths.withLock { $0 })
    }

    public func setHiddenPaths(_ paths: Set<String>) {
        var expanded: Set<String> = []
        expanded.reserveCapacity(paths.count * 2)
        for path in paths {
            expanded.insert(path)
            expanded.insert(Self.normalizedLaunchPath(path))
        }
        let snapshot = expanded
        hiddenPaths.withLock { $0 = snapshot }
    }

    private static func isHidden(_ app: IndexedApp, in hidden: Set<String>) -> Bool {
        guard !hidden.isEmpty else { return false }
        return hidden.contains(app.path) || hidden.contains(app.resolvedPath)
    }

    /// Returns default applications immediately when the index is already warm in memory.
    public func cachedDefaultResults(limit: Int) -> [SearchResult]? {
        guard limit > 0, let apps = index.withLock({ $0?.index.apps }) else { return nil }
        return rankDefaultResults(from: apps, limit: limit)
    }

    /// Default applications for expanded empty-input mode: recently launched first, then common installed apps.
    public func defaultResults(limit: Int) async -> [SearchResult] {
        guard limit > 0 else { return [] }
        let apps = loadPreparedIndex().index.apps
        if Task.isCancelled { return [] }
        return rankDefaultResults(from: apps, limit: limit)
    }

    private func rankDefaultResults(from apps: [IndexedApp], limit: Int) -> [SearchResult] {
        let recent = usage.withLock { $0 }
        let hidden = hiddenPaths.withLock { $0 }
        let homeApps = NSHomeDirectory() + "/Applications/"
        let now = Date()
        let persistentSignals = usageStore?.appSignals(for: apps.map(\.path), query: nil, at: now) ?? [:]
        func recentLaunchDate(for app: IndexedApp) -> Date? {
            let path = app.path
            if let persistent = persistentSignals[path]?.lastUsedAt {
                if let mem = recent[path] { return max(persistent, mem) }
                return persistent
            }
            guard !recent.isEmpty else { return nil }
            return recent[path] ?? recent[app.resolvedPath]
        }
        let hasAnyUsage = !recent.isEmpty || !persistentSignals.isEmpty
        let launchDates: [Date?] = hasAnyUsage ? apps.map { recentLaunchDate(for: $0) } : []
        let frecencies: [Double] = persistentSignals.isEmpty ? [] : apps.map { persistentSignals[$0.path]?.frecency ?? 0 }
        let visibleIndices = hidden.isEmpty
            ? Array(apps.indices)
            : apps.indices.filter { !Self.isHidden(apps[$0], in: hidden) }
        let sortedIndices = visibleIndices.sorted { li, ri in
            let lhs = apps[li], rhs = apps[ri]
            if !frecencies.isEmpty {
                let lf = frecencies[li], rf = frecencies[ri]
                if abs(lf - rf) > 0.05 { return lf > rf }
            }
            if !launchDates.isEmpty {
                let lDate = launchDates[li], rDate = launchDates[ri]
                if let lDate, let rDate, lDate != rDate { return lDate > rDate }
                if lDate != nil, rDate == nil { return true }
                if lDate == nil, rDate != nil { return false }
            }
            let lUser = lhs.path.hasPrefix("/Applications/") || lhs.path.hasPrefix(homeApps)
            let rUser = rhs.path.hasPrefix("/Applications/") || rhs.path.hasPrefix(homeApps)
            if lUser != rUser { return lUser }
            let cmp = lhs.name.localizedStandardCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.path < rhs.path
        }
        return sortedIndices.prefix(limit).enumerated().map { offset, idx in
            let app = apps[idx]
            return SearchResult(
                source: .app,
                target: TargetRef(kind: "app", identifier: app.path),
                title: app.name,
                subtitle: CoreLocalization.text("应用"),
                actions: [.open, .revealInFinder],
                score: max(0.1, 1.0 - Double(offset) * 0.01)
            )
        }
    }

    /// Watcher events and explicit background searches revalidate the index.
    /// Never stat application folders while handling a key on the main thread.
    public func searchCached(_ query: String, limit: Int) -> [SearchResult]? {
        guard limit > 0, let preparedIndex = index.withLock({ $0 }) else { return nil }
        return rankSearchResults(query, limit: limit, in: preparedIndex)
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        guard limit > 0 else { return [] }
        if query.isEmpty { return await defaultResults(limit: limit) }
        let preparedIndex = loadPreparedIndex()
        return rankSearchResults(query, limit: limit, in: preparedIndex)
    }

    private func rankSearchResults(_ query: String, limit: Int, in preparedIndex: PreparedIndex) -> [SearchResult] {
        let normalizedQuery = FuzzyMatch.normalize(query)
        guard !normalizedQuery.isEmpty else { return [] }
        let pinyinQuery = PinyinMatcher.normalizeQuery(query)
        let apps = preparedIndex.index.apps
        let preparedNames = preparedIndex.prepared
        let recent = usage.withLock { $0 }
        let hidden = hiddenPaths.withLock { $0 }
        let now = Date()
        let persistentSignals = usageStore?.appSignals(for: apps.map(\.path), query: query, at: now) ?? [:]
        var scored: [(SearchResult, Double)] = []
        for idx in apps.indices {
            if Task.isCancelled { return [] }
            let app = apps[idx]
            if Self.isHidden(app, in: hidden) { continue }
            var bestScore: Double?
            for candidate in preparedNames[idx] {
                if let s = FuzzyMatch.score(normalizedQuery: normalizedQuery, pinyinQuery: pinyinQuery, in: candidate),
                   bestScore == nil || s > bestScore! {
                    bestScore = s
                }
            }
            guard var s = bestScore else { continue }
            if let signal = persistentSignals[app.path], (signal.frecency > 0 || signal.queryAffinity > 0) {
                let combined = signal.frecency + signal.queryAffinity * 2.0
                s += min(0.095, log2(1.0 + combined) / 4.5 * 0.095)
            } else if let last = recent[app.path] {
                s += max(0, 0.095 - now.timeIntervalSince(last) / (86400 * 70))
            }
            let r = SearchResult(source: .app, target: TargetRef(kind: "app", identifier: app.path), title: app.name,
                                 subtitle: CoreLocalization.text("应用"), actions: [.open, .revealInFinder], score: s)
            scored.append((r, s))
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    // Safari's public .app symlink can carry Finder's hidden flag. Keep such
    // launchable applications while excluding dot-prefixed internal entries.
    private static func scan(_ root: URL) throws -> (paths: [String], stamps: [String: Date], incomplete: Bool) {
        var incomplete = false
        let depth = root.path.hasSuffix("/JetBrains/Toolbox/apps") ? 4 : 1
        var paths: [String] = []
        var stamps: [String: Date] = [:]
        var visited = Set<String>()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isAliasFileKey, .isSymbolicLinkKey]
        func walk(_ folder: URL, remaining: Int) throws {
            guard visited.insert(normalizedLaunchPath(folder.path)).inserted else { return }
            stamps[folder.path] = modificationDate(folder.path)
            let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            for entry in entries where !entry.lastPathComponent.hasPrefix(".") {
                guard let values = try? entry.resourceValues(forKeys: keys) else { continue }
                let target: URL
                if values.isSymbolicLink == true {
                    target = entry.resolvingSymlinksInPath()
                } else if values.isAliasFile == true {
                    guard let resolved = try? URL(resolvingAliasFileAt: entry, options: [.withoutUI, .withoutMounting]) else { continue }
                    target = resolved.resolvingSymlinksInPath()
                } else {
                    guard values.isDirectory == true else { continue }
                    target = entry
                }
                guard (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                if target.pathExtension.lowercased() == "app" {
                    paths.append(target.path)
                } else if remaining > 0 && entry.pathExtension.lowercased() != "app" {
                    // A protected vendor folder must not suppress all its accessible siblings.
                    do { try walk(target, remaining: remaining - 1) }
                    catch { incomplete = true }
                }
            }
        }
        try walk(root, remaining: depth)
        return (paths, stamps, incomplete)
    }

    private func isCurrent(_ cached: PreparedIndex) -> Bool {
        !invalidated.withLock { $0 } && cached.additions == additions.withLock { $0 }
            && (cached.retryAfter.map { $0 > .now } ?? true) && stampsUnchanged(cached.index.stamps)
    }

    /// Fast path: verify only the cached root/subfolder mtimes without scanning directory entries.
    /// Any added/removed subfolder mutates its parent root's mtime, triggering a full rebuild.
    private func stampsUnchanged(_ cached: [String: Date]) -> Bool {
        for root in roots where cached[root.path] == nil && Self.modificationDate(root.path) != nil { return false }
        for (path, stamp) in cached {
            if Self.modificationDate(path) != stamp { return false }
        }
        return true
    }

    private func loadPreparedIndex() -> PreparedIndex {
        if let cached = index.withLock({ $0 }), isCurrent(cached) {
            return cached
        }
        buildLock.lock()
        defer { buildLock.unlock() }
        if let memory = index.withLock({ $0 }), isCurrent(memory) {
            return memory
        }
        invalidated.withLock { $0 = false }
        let memory = index.withLock { $0 }
        let manual = additions.withLock { $0 }
        // A disk index never short-circuits on folder stamps: apps updated in place while
        // Asky was not running leave their folder date unchanged, so every bundle is re-checked.
        let stored = memory == nil ? readCache() : nil
        let previous = memory?.index ?? stored
        let reusable = Dictionary((previous?.apps ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var stamps: [String: Date] = [:]
        var rootPaths: [String: [String]] = [:]
        var retained = Set<String>()
        var retry = false
        for root in roots {
            do {
                let scan = try Self.scan(root)
                var paths = scan.paths
                if scan.incomplete {
                    // Keep only missing records from the last successful enumeration.
                    let found = Set(paths)
                    let missing = (previous?.rootPaths[root.path] ?? []).filter { !found.contains($0) }
                    paths.append(contentsOf: missing)
                    retained.formUnion(missing)
                    retry = true
                }
                rootPaths[root.path] = paths
                stamps.merge(scan.stamps) { _, new in new }
            } catch {
                // A deleted installation root is different from an existing but unreadable one.
                if (error as? CocoaError)?.code == .fileReadNoSuchFile,
                   !FileManager.default.fileExists(atPath: root.path) { continue }
                let saved = previous?.rootPaths[root.path] ?? []
                retained.formUnion(saved)
                rootPaths[root.path] = saved
                stamps[root.path] = Self.modificationDate(root.path)
                retry = true
            }
        }
        var candidates = roots.flatMap { rootPaths[$0.path] ?? [] }.map { URL(filePath: $0) }
        candidates += (extraApps + manual.sorted().map { URL(filePath: $0) }).filter {
            $0.pathExtension.lowercased() == "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        var out: [IndexedApp] = []
        var seen = Set<String>()
        for url in candidates where seen.insert(url.path).inserted {
            if retained.contains(url.path), let cached = reusable[url.path] {
                out.append(cached)
                continue
            }
            // Updates replace Info.plist, so its date identifies the installed version.
            let stamp = Self.modificationDate(url.appendingPathComponent("Contents/Info.plist").path)
                ?? Self.modificationDate(url.path)
            if let cached = reusable[url.path], cached.stamp == stamp,
               cached.resolvedPath == Self.normalizedLaunchPath(url.path) {
                out.append(cached)
            } else {
                out.append(indexedApp(at: url, stamp: stamp))
            }
        }
        let built = Index(apps: out, stamps: stamps, rootPaths: rootPaths)
        var prepared = PreparedIndex(built)
        prepared.additions = manual
        if retry { prepared.retryAfter = .now + .seconds(10) }
        index.withLock { [prepared] in $0 = prepared }
        if built != previous { writeCache(built) }
        return prepared
    }

    private var cacheSources: [String] { (roots + extraApps).map(\.path) }

    private func readCache() -> Index? {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data),
              file.version == Self.cacheVersion, file.sources == cacheSources, file.languages == preferredLanguages
        else { return nil }
        return file.index
    }

    private func writeCache(_ index: Index) {
        guard let cacheURL else { return }
        let file = CacheFile(version: Self.cacheVersion, sources: cacheSources, languages: preferredLanguages, index: index)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    private func indexedApp(at url: URL, stamp: Date?) -> IndexedApp {
        let fileName = url.deletingPathExtension().lastPathComponent
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        // Read Info.plist directly: Bundle(url:) caches per path for the process lifetime,
        // so an app updated in place would keep its old name.
        let info = (try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        var localizedNames: [String] = []
        let bundleNames = keys.compactMap { info?[$0] as? String }
            .filter { !$0.isEmpty }
        var names = Set([fileName] + bundleNames)
        // Index the app's own translations, even when macOS uses a different language.
        // InfoPlist.strings may be XML/binary plists or OpenStep strings in UTF-16.
        let resources = url.appendingPathComponent("Contents/Resources", isDirectory: true)
        // Match the user's language explicitly: Bundle's implicit selection can be
        // limited by the host app's own development language. Platform variants
        // must never let iPhone/Apple TV names leak into macOS search results.
        var translations: [String: [String: Any]] = [:]
        if let data = try? Data(contentsOf: resources.appendingPathComponent("InfoPlist.loctable")),
           let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for (language, value) in table where !language.contains("~") {
                if let dictionary = value as? [String: Any], keys.contains(where: { dictionary[$0] is String }) {
                    translations[language] = dictionary
                }
            }
            for (language, value) in table where language.hasSuffix("~mac") {
                guard let dictionary = value as? [String: Any] else { continue }
                let base = String(language.dropLast(4))
                translations[base, default: [:]].merge(dictionary) { _, macValue in macValue }
            }
        }
        let localizations = (try? FileManager.default.contentsOfDirectory(
            at: resources, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for localization in localizations where localization.pathExtension == "lproj" {
            guard let data = try? Data(contentsOf: localization.appendingPathComponent("InfoPlist.strings")),
                  let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            let language = localization.deletingPathExtension().lastPathComponent
            translations[language, default: [:]].merge(dictionary) { _, stringsValue in stringsValue }
        }
        // Index only the user's language families plus English: fuzzy matching against
        // every translation (e.g. Turkish "Etkinlik Monitörü") yields unrelated hits.
        let searchable = Set(preferredLanguages.map(Self.languageFamily) + ["en", "english", "base"])
        for (language, dictionary) in translations where searchable.contains(Self.languageFamily(language)) {
            for key in keys {
                if let name = dictionary[key] as? String, !name.isEmpty { names.insert(name) }
            }
        }
        let languages = translations.keys.filter { language in
            keys.contains { (translations[language]?[$0] as? String).map { !$0.isEmpty } ?? false }
        }.sorted()
        if let language = Bundle.preferredLocalizations(from: languages, forPreferences: preferredLanguages).first,
           let dictionary = translations[language] {
            let preferredNames = keys.compactMap { dictionary[$0] as? String }.filter { !$0.isEmpty }
            if !preferredNames.isEmpty {
                localizedNames = preferredNames
                names.formUnion(preferredNames)
            }
        }
        return IndexedApp(name: localizedNames.first ?? bundleNames.first ?? fileName,
                          path: url.path, resolvedPath: Self.normalizedLaunchPath(url.path), searchNames: names, stamp: stamp)
    }

    private static func languageFamily(_ identifier: String) -> String {
        String(identifier.lowercased().prefix { $0 != "_" && $0 != "-" })
    }

}

/// Local file-name search powered by a memory-mapped (`mmap`) filename snapshot + live `FSEvents` delta
/// overlay for sub-millisecond synchronous lookup, with Spotlight supplementing unindexed folders when
/// Full Disk Access has not been granted yet.
public final class SpotlightProvider: SearchProvider {
    public let source = SearchSource.file
    private let settings: @Sendable () -> (scopes: [URL], excluded: [String])
    private let indexProtection: @Sendable () -> FileIndexProtection
    private let respectGitignore: @Sendable () -> Bool
    private let hasFullDiskAccess: @Sendable () -> Bool
    public let timeout: Duration
    private let type: LauncherFileType
    private let usageStore: LauncherUsageStore?
    public let localIndex: LocalFileIndex

    public init(
        timeout: Duration = .milliseconds(450),
        type: LauncherFileType = .all,
        cacheDirectory: URL? = nil,
        localIndex: LocalFileIndex? = nil,
        usageStore: LauncherUsageStore? = nil,
        hasFullDiskAccess: @escaping @Sendable () -> Bool = { MessagesHistoryReader().isReadable },
        indexProtection: @escaping @Sendable () -> FileIndexProtection = { .init() },
        respectGitignore: @escaping @Sendable () -> Bool = { true },
        settings: @escaping @Sendable () -> (scopes: [URL], excluded: [String]) = {
            ([FileManager.default.homeDirectoryForCurrentUser], [])
        }
    ) {
        self.settings = settings
        self.indexProtection = indexProtection
        self.respectGitignore = respectGitignore
        self.timeout = timeout
        self.type = type
        self.usageStore = usageStore
        self.hasFullDiskAccess = hasFullDiskAccess
        self.localIndex = localIndex ?? LocalFileIndex(cacheDirectory: cacheDirectory, usageStore: usageStore)
    }

    public func filtered(by type: LauncherFileType) -> SpotlightProvider {
        SpotlightProvider(
            timeout: timeout,
            type: type,
            localIndex: localIndex,
            usageStore: usageStore,
            hasFullDiskAccess: hasFullDiskAccess,
            indexProtection: indexProtection,
            respectGitignore: respectGitignore,
            settings: settings
        )
    }

    public var onIndexChanged: (@Sendable () -> Void)? {
        get { localIndex.onChanged }
        set { localIndex.onChanged = newValue }
    }

    /// True once the `mmap` index covers all configured scopes (including Desktop/Documents/Downloads).
    public var isAuthoritativeCache: Bool {
        localIndex.hasReadySnapshot && localIndex.includesProtectedFolders
    }

    /// Refreshes index scopes/exclusions and upgrades coverage if Full Disk Access was newly granted.
    public func refreshIndex() {
        scheduleRefresh(rebuild: false)
    }

    public func rebuildIndex() {
        scheduleRefresh(rebuild: true)
    }

    public func cancelRebuild() {
        // A cancel can arrive while configureIndex is still checking folder access.
        refreshQueue.async { [self] in localIndex.cancelRebuild() }
    }

    private let refreshQueue = DispatchQueue(label: "app.asky.spotlight.refresh", qos: .utility)

    private func scheduleRefresh(rebuild: Bool) {
        refreshQueue.async { [self] in
            configureIndex()
            if rebuild { localIndex.rebuild() }
        }
    }

    private func configureIndex() {
        let (scopes, excluded) = settings()
        localIndex.configure(
            scopes: scopes,
            excluded: excluded,
            allowProtectedFolders: hasFullDiskAccess(),
            respectGitignore: respectGitignore(), protection: indexProtection()
        )
    }

    /// Sub-millisecond synchronous lookup from the memory-mapped local snapshot + live `FSEvents` overlay.
    public func searchCached(
        _ query: String,
        limit: Int,
        type overrideType: LauncherFileType? = nil,
        requireRootThreshold: Bool = false
    ) -> [SearchResult]? {
        localIndex.searchCached(
            query,
            limit: limit,
            type: overrideType ?? type,
            requireRootThreshold: requireRootThreshold
        )
    }

    /// Fast, TTL-cached recent files for the expanded launcher empty state (zero Spotlight I/O).
    public func cachedRecentFiles(limit: Int, type overrideType: LauncherFileType = .file) -> [SearchResult]? {
        localIndex.cachedRecentlyModified(limit: limit, type: overrideType)
    }

    /// Loads or builds the local `mmap` index and warms Spotlight in the background.
    public func prewarm() {
        refreshIndex()
        Task.detached(priority: .utility) { [self] in
            let current = settings()
            _ = await ToolService.searchLauncherFiles(
                query: "asky-prewarm",
                scopes: current.scopes,
                excluded: current.excluded,
                respectGitignore: respectGitignore(),
                limit: 1,
                timeout: timeout,
                type: type
            )
        }
    }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        await search(query, limit: limit) { _ in }
    }

    public func search(_ query: String, limit: Int,
                       onPreview: @escaping @Sendable ([SearchResult]) async -> Void) async -> [SearchResult] {
        if query.isEmpty {
            let (scopes, excluded) = settings()
            return await localIndex.recentFiles(
                scopes: scopes, excluded: excluded, allowProtectedFolders: hasFullDiskAccess(),
                respectGitignore: respectGitignore(),
                limit: limit, timeout: timeout, type: type
            )
        }
        guard limit > 0, !Task.isCancelled else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cached = localIndex.searchCached(trimmed, limit: limit, type: type, requireRootThreshold: false)
        if LocalFileIndex.isDirectPath(trimmed) {
            if let cached { return cached }
            guard let hit = await LocalFileIndex.resolveDirectPathQuery(trimmed, type: type),
                  !Task.isCancelled else { return [] }
            return [hit]
        }
        if let cached, (isAuthoritativeCache || cached.count >= limit) {
            return cached
        }
        if let cached, !cached.isEmpty {
            await onPreview(cached)
        }
        let (scopes, excluded) = settings()
        let spotlightHits = await ToolService.searchLauncherFiles(
            query: query,
            scopes: scopes,
            excluded: excluded,
            respectGitignore: respectGitignore(),
            limit: limit,
            timeout: timeout,
            type: type,
            onPreview: { [usageStore] preview in
                if let cached, !cached.isEmpty {
                    await onPreview(Self.mergeResults(primary: cached, secondary: preview, query: trimmed, usageStore: usageStore, limit: limit))
                } else {
                    await onPreview(preview)
                }
            }
        )
        guard let cached, !cached.isEmpty else {
            return Self.rerankSpotlightOnly(spotlightHits, query: trimmed, usageStore: usageStore, limit: limit)
        }
        return Self.mergeResults(primary: cached, secondary: spotlightHits, query: trimmed, usageStore: usageStore, limit: limit)
    }

    static func mergeResults(
        primary: [SearchResult],
        secondary: [SearchResult],
        query: String,
        usageStore: LauncherUsageStore?,
        limit: Int
    ) -> [SearchResult] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var combined: [SearchResult] = []
        combined.reserveCapacity(primary.count + secondary.count)
        for item in primary + secondary where seen.insert(item.target.identifier).inserted {
            combined.append(item)
        }
        return rerankMerged(combined, query: query, usageStore: usageStore, limit: limit)
    }

    private static func rerankSpotlightOnly(
        _ results: [SearchResult],
        query: String,
        usageStore: LauncherUsageStore?,
        limit: Int
    ) -> [SearchResult] {
        guard results.count > 1 || usageStore != nil else { return Array(results.prefix(limit)) }
        return rerankMerged(results, query: query, usageStore: usageStore, limit: limit)
    }

    private static func rerankMerged(
        _ items: [SearchResult],
        query: String,
        usageStore: LauncherUsageStore?,
        limit: Int
    ) -> [SearchResult] {
        guard !items.isEmpty, limit > 0 else { return [] }
        let home = NSHomeDirectory()
        let homePrefix = home == "/" ? "/" : home + "/"
        var candidates: [FileRankingCandidate] = []
        candidates.reserveCapacity(items.count)
        var byPath: [String: SearchResult] = [:]
        byPath.reserveCapacity(items.count)

        for (order, item) in items.enumerated() {
            let path = item.target.identifier
            byPath[path] = item
            var st = stat()
            let hasStat = lstat(path, &st) == 0
            let isDir = hasStat && (st.st_mode & S_IFMT) == S_IFDIR
            let mtime: TimeInterval = hasStat ? TimeInterval(st.st_mtimespec.tv_sec) : 0
            let tier: UInt8
            if path.hasPrefix(homePrefix) {
                let rel = path.dropFirst(homePrefix.count)
                let depth = rel.split(separator: "/").count
                tier = depth <= 3 ? 2 : 1
            } else {
                tier = 0
            }
            // Strip any previous within-bucket tie-breaker so local and Spotlight items compete fairly.
            let baseScore = canonicalMatchBucket(item.score)
            candidates.append(FileRankingCandidate(
                path: path,
                fileName: item.title,
                baseScore: baseScore,
                tier: tier,
                isDirectory: isDir,
                mtime: mtime,
                stableOrder: order
            ))
        }

        let ranked = FileResultRanker.rank(
            candidates: candidates,
            query: query,
            usageStore: usageStore,
            limit: limit
        )
        return ranked.compactMap { entry in
            guard var item = byPath[entry.candidate.path] else { return nil }
            item.score = entry.finalScore
            return item
        }
    }

    private static func canonicalMatchBucket(_ score: Double) -> Double {
        if score >= 0.995 { return 1.0 }
        if score >= 0.895 { return 0.9 }
        if score >= 0.845 { return 0.85 }
        if score >= 0.795 { return 0.8 }
        if score >= 0.595 { return 0.6 }
        return floor(score * 20) / 20
    }
}

/// Clipboard history search; read-only, bounded.
public struct ClipboardProvider: SearchProvider {
    public let source = SearchSource.clipboard
    let store: ClipboardStore
    public init(store: ClipboardStore) { self.store = store }

    public func search(_ query: String, limit: Int) async -> [SearchResult] {
        guard limit > 0 else { return [] }
        return ClipboardAccess.search(in: store, query: query, limit: limit).map { item in
            let title: String
            switch item.kind {
            case .text: title = String((item.text ?? "").prefix(120)).replacingOccurrences(of: "\n", with: " ")
            case .image: title = item.imageTitle
            case .file: title = item.text ?? URL(fileURLWithPath: item.filePath ?? "").lastPathComponent
            }
            let label = CoreLocalization.text("剪贴板")
            let subtitle = item.sourceApp.map { $0.isEmpty ? label : CoreLocalization.format("%@：%@", label, $0) } ?? label
            return SearchResult(source: .clipboard, target: TargetRef(kind: "clipboard", identifier: item.id), title: title,
                                subtitle: subtitle,
                                actions: item.kind == .text ? (item.text.map { [.copy($0)] } ?? [.open]) : [.open], score: 0.35)
        }
    }
}
