import Foundation
import os

/// Launcher target classes with distinct decay horizons:
/// apps/commands evolve slowly (14-day half-life), while working files turn over quickly (36-hour half-life).
public enum LauncherUsageItemKind: String, Sendable, Codable, CaseIterable {
    case app
    case file
    case searchCommand
    case quicklink
    case shortcut
    case pluginCommand
    case systemAction
    case systemSetting
    case settingsPage

    public var halfLifeSeconds: TimeInterval {
        switch self {
        case .file: 36 * 3600
        default: 14 * 86_400
        }
    }

    public var queryHalfLifeSeconds: TimeInterval {
        switch self {
        case .file: 48 * 3600
        default: 14 * 86_400
        }
    }
}

public struct LauncherUsageRecord: Sendable, Equatable {
    public let itemKey: String
    public let kind: LauncherUsageItemKind
    public let targetID: String
    public var title: String
    public var decayedScore: Double
    public var lastUsedAt: Date
    public var pinned: Bool
    public var pinnedAt: Date?

    public init(
        itemKey: String,
        kind: LauncherUsageItemKind,
        targetID: String,
        title: String,
        decayedScore: Double,
        lastUsedAt: Date,
        pinned: Bool = false,
        pinnedAt: Date? = nil
    ) {
        self.itemKey = itemKey
        self.kind = kind
        self.targetID = targetID
        self.title = title
        self.decayedScore = decayedScore
        self.lastUsedAt = lastUsedAt
        self.pinned = pinned
        self.pinnedAt = pinnedAt
    }

    public func effectiveScore(at now: Date = Date()) -> Double {
        guard decayedScore > 0, lastUsedAt.timeIntervalSince1970 > 0 else { return 0 }
        let elapsed = max(0, now.timeIntervalSince(lastUsedAt))
        return decayedScore * pow(0.5, elapsed / kind.halfLifeSeconds)
    }
}

/// Compact per-file usage signal read under a single lock for top-K file re-ranking.
public struct FileUsageSignal: Sendable, Equatable {
    public let frecencyScore: Double
    public let queryAffinityScore: Double
    public let lastUsedAt: Date?

    public init(frecencyScore: Double, queryAffinityScore: Double, lastUsedAt: Date?) {
        self.frecencyScore = frecencyScore
        self.queryAffinityScore = queryAffinityScore
        self.lastUsedAt = lastUsedAt
    }
}

/// Persistent frecency, query-to-target affinity, and pinned-item store.
///
/// Performance contract:
/// - Every read API is a pure O(1) in-memory lookup protected by `OSAllocatedUnfairLock` (zero SQLite I/O on search/open).
/// - Every write updates memory immediately and persists asynchronously on a `.utility` background task.
public final class LauncherUsageStore: Sendable {
    private struct AffinityRecord: Sendable {
        var decayedScore: Double
        var lastUsedAt: Date

        func effectiveScore(halfLife: TimeInterval, at now: Date) -> Double {
            guard decayedScore > 0, lastUsedAt.timeIntervalSince1970 > 0 else { return 0 }
            let elapsed = max(0, now.timeIntervalSince(lastUsedAt))
            return decayedScore * pow(0.5, elapsed / halfLife)
        }
    }

    private typealias Write = @Sendable (Database) -> Void
    private typealias Mutation = @Sendable (inout CacheState) -> Write

    private struct CacheState: Sendable {
        var pending: [Mutation] = []
        var items: [String: LauncherUsageRecord] = [:]
        var queryAffinity: [String: [String: AffinityRecord]] = [:]
        var affinityCount = 0
        var loaded = false
        var loading = false
    }

    static let maxItemUsageRows = 4_000
    static let maxQueryAffinityRows = 2_000
    private static let itemTrimHysteresis = 256
    private static let affinityTrimHysteresis = 256
    private static let minimumSuggestedScore = 0.05

    var cachedItemCount: Int { cache.withLock { $0.items.count } }
    var cachedAffinityCount: Int { cache.withLock { $0.affinityCount } }

    private static func recomputeAffinityCount(_ queryAffinity: [String: [String: AffinityRecord]]) -> Int {
        queryAffinity.values.reduce(0) { $0 + $1.count }
    }

    private static func trimInMemoryIfNeeded(_ state: inout CacheState, at now: Date) {
        if state.items.count > maxItemUsageRows + itemTrimHysteresis {
            var pinnedCount = 0
            var unpinned: [(key: String, score: Double, lastUsedAt: Date)] = []
            unpinned.reserveCapacity(state.items.count)
            for (key, record) in state.items {
                if record.pinned {
                    pinnedCount += 1
                } else {
                    unpinned.append((key, record.effectiveScore(at: now), record.lastUsedAt))
                }
            }
            let allowedUnpinned = max(0, maxItemUsageRows - pinnedCount)
            if unpinned.count > allowedUnpinned {
                unpinned.sort { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt > rhs.lastUsedAt }
                    return lhs.key < rhs.key
                }
                var evictedKeys = Set<String>()
                evictedKeys.reserveCapacity(unpinned.count - allowedUnpinned)
                for entry in unpinned[allowedUnpinned...] {
                    state.items.removeValue(forKey: entry.key)
                    evictedKeys.insert(entry.key)
                }
                if !evictedKeys.isEmpty && !state.queryAffinity.isEmpty {
                    var removedAffinities = 0
                    for query in Array(state.queryAffinity.keys) {
                        guard var bucket = state.queryAffinity[query] else { continue }
                        let before = bucket.count
                        for key in evictedKeys { bucket.removeValue(forKey: key) }
                        removedAffinities += before - bucket.count
                        if bucket.isEmpty {
                            state.queryAffinity.removeValue(forKey: query)
                        } else if bucket.count != before {
                            state.queryAffinity[query] = bucket
                        }
                    }
                    state.affinityCount = max(0, state.affinityCount - removedAffinities)
                }
            }
        }

        if state.affinityCount > maxQueryAffinityRows + affinityTrimHysteresis {
            var allAffinities: [(query: String, key: String, record: AffinityRecord)] = []
            allAffinities.reserveCapacity(state.affinityCount)
            for (query, bucket) in state.queryAffinity {
                for (key, record) in bucket {
                    allAffinities.append((query, key, record))
                }
            }
            if allAffinities.count > maxQueryAffinityRows {
                allAffinities.sort { lhs, rhs in
                    if lhs.record.lastUsedAt != rhs.record.lastUsedAt {
                        return lhs.record.lastUsedAt > rhs.record.lastUsedAt
                    }
                    if lhs.record.decayedScore != rhs.record.decayedScore {
                        return lhs.record.decayedScore > rhs.record.decayedScore
                    }
                    return lhs.key < rhs.key
                }
                var trimmed: [String: [String: AffinityRecord]] = [:]
                for entry in allAffinities.prefix(maxQueryAffinityRows) {
                    trimmed[entry.query, default: [:]][entry.key] = entry.record
                }
                state.queryAffinity = trimmed
                state.affinityCount = maxQueryAffinityRows
            } else {
                state.affinityCount = allAffinities.count
            }
        }
    }

    private let db: Database?
    private let cache = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())
    private let writeQueue = DispatchQueue(label: "com.asky.launcher-usage.write", qos: .utility)
    private let onChangedBox = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public var onChanged: (@Sendable () -> Void)? {
        get { onChangedBox.withLock { $0 } }
        set { onChangedBox.withLock { $0 = newValue } }
    }

    private let beforePublish: (@Sendable () -> Void)?

    public convenience init(database: Database?) {
        self.init(database: database, beforePublish: nil)
    }

    init(database: Database?, beforePublish: (@Sendable () -> Void)?) {
        self.db = database
        self.beforePublish = beforePublish
    }

    public static func normalizeTargetID(_ targetID: String, kind: LauncherUsageItemKind) -> String {
        switch kind {
        case .app, .file:
            var path = targetID.trimmingCharacters(in: .whitespacesAndNewlines)
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            if path.hasPrefix("/private/var/") {
                path = String(path.dropFirst("/private".count))
            } else if path.hasPrefix("/private/tmp/") || path == "/private/tmp" {
                path = String(path.dropFirst("/private".count))
            }
            return path
        default:
            return targetID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func itemKey(kind: LauncherUsageItemKind, targetID: String) -> String {
        "\(kind.rawValue):\(normalizeTargetID(targetID, kind: kind))"
    }

    public static func normalizeQuery(_ query: String?) -> String? {
        guard let query else { return nil }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let collapsed = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty, collapsed.count <= 64 else { return nil }
        return collapsed
    }

    /// Loads persisted records off the main thread without blocking launch or first search.
    public func prewarm() {
        guard db != nil else { return }
        let shouldStart = cache.withLock { state -> Bool in
            guard !state.loaded && !state.loading else { return false }
            state.loading = true
            return true
        }
        guard shouldStart else { return }
        writeQueue.async { [self] in
            if loadFromDatabase(), let changed = onChanged {
                DispatchQueue.global(qos: .userInitiated).async(execute: changed)
            }
        }
    }

    /// Joins an in-flight prewarm and retries a failed read. Never wait while holding the cache lock.
    public func loadSynchronously() {
        if writeQueue.sync(execute: { loadFromDatabase() }) { onChanged?() }
    }

    private func loadFromDatabase() -> Bool {
        guard let db, !cache.withLock({ $0.loaded }) else { return false }
        let reader = db.isolatedReader() ?? db
        let itemRows: [Row], affinityRows: [Row]
        do {
            (itemRows, affinityRows) = try reader.readSnapshot {
                let itemRows = try reader.query("""
                    SELECT item_key, item_kind, target_id, title, decayed_score, last_used_at, pinned, pinned_at
                    FROM launcher_item_usage
                    ORDER BY pinned DESC, decayed_score DESC, last_used_at DESC, item_key
                    LIMIT MAX(?, (SELECT COUNT(*) FROM launcher_item_usage WHERE pinned = 1))
                    """, [Self.maxItemUsageRows])
                let affinityRows = try reader.query("""
                    SELECT query_norm, item_key, decayed_score, last_used_at
                    FROM launcher_query_affinity
                    ORDER BY last_used_at DESC
                    LIMIT ?
                    """, [Self.maxQueryAffinityRows])
                return (itemRows, affinityRows)
            }
        } catch {
            cache.withLock { $0.loading = false }
            Self.logger.error("Usage prewarm failed: \(error, privacy: .private)")
            return false
        }

        var loadedItems: [String: LauncherUsageRecord] = [:]
        loadedItems.reserveCapacity(itemRows.count)
        for row in itemRows {
            guard let itemKey = row.string("item_key"),
                  let kindRaw = row.string("item_kind"),
                  let kind = LauncherUsageItemKind(rawValue: kindRaw),
                  let targetID = row.string("target_id") else { continue }
            let record = LauncherUsageRecord(
                itemKey: itemKey,
                kind: kind,
                targetID: targetID,
                title: row.string("title") ?? "",
                decayedScore: row.double("decayed_score") ?? 0,
                lastUsedAt: row.date("last_used_at") ?? Date(timeIntervalSince1970: 0),
                pinned: row.bool("pinned"),
                pinnedAt: row.date("pinned_at")
            )
            loadedItems[itemKey] = record
        }

        var loadedAffinity: [String: [String: AffinityRecord]] = [:]
        for row in affinityRows {
            guard let queryNorm = row.string("query_norm"),
                  let itemKey = row.string("item_key"),
                  let score = row.double("decayed_score"),
                  let date = row.date("last_used_at") else { continue }
            loadedAffinity[queryNorm, default: [:]][itemKey] = AffinityRecord(decayedScore: score, lastUsedAt: date)
        }

        beforePublish?()
        let snapshot = CacheState(items: loadedItems, queryAffinity: loadedAffinity,
                                  affinityCount: Self.recomputeAffinityCount(loadedAffinity), loaded: true)
        let writes = cache.withLock { state -> [Write] in
            let pending = state.pending
            state = snapshot
            Self.trimInMemoryIfNeeded(&state, at: Date())
            return pending.map { $0(&state) }
        }
        // Already on writeQueue. Any mutation observing loaded=true must enqueue behind this replay.
        for write in writes { write(db) }
        return true
    }

    // MARK: - O(1) In-Memory Reads

    public func record(kind: LauncherUsageItemKind, targetID: String) -> LauncherUsageRecord? {
        let key = Self.itemKey(kind: kind, targetID: targetID)
        return cache.withLock { $0.items[key] }
    }

    public func effectiveScore(kind: LauncherUsageItemKind, targetID: String, at now: Date = Date()) -> Double {
        let key = Self.itemKey(kind: kind, targetID: targetID)
        return cache.withLock { $0.items[key]?.effectiveScore(at: now) ?? 0 }
    }

    public func lastUsedDate(kind: LauncherUsageItemKind, targetID: String) -> Date? {
        let key = Self.itemKey(kind: kind, targetID: targetID)
        return cache.withLock { state in
            guard let record = state.items[key], record.decayedScore > 0, record.lastUsedAt.timeIntervalSince1970 > 0 else {
                return nil
            }
            return record.lastUsedAt
        }
    }

    public func queryAffinityScore(
        query: String?,
        kind: LauncherUsageItemKind,
        targetID: String,
        at now: Date = Date()
    ) -> Double {
        guard let normalized = Self.normalizeQuery(query) else { return 0 }
        let key = Self.itemKey(kind: kind, targetID: targetID)
        return cache.withLock { state in
            guard let entry = state.queryAffinity[normalized]?[key] else { return 0 }
            return entry.effectiveScore(halfLife: kind.queryHalfLifeSeconds, at: now)
        }
    }

    public func isPinned(kind: LauncherUsageItemKind, targetID: String) -> Bool {
        let key = Self.itemKey(kind: kind, targetID: targetID)
        return cache.withLock { $0.items[key]?.pinned ?? false }
    }

    public func hasRankingHistory(kind: LauncherUsageItemKind, targetID: String) -> Bool {
        let key = Self.itemKey(kind: kind, targetID: targetID)
        return cache.withLock { state in
            if let item = state.items[key], item.decayedScore > 0 {
                return true
            }
            return state.queryAffinity.values.contains { $0[key] != nil }
        }
    }

    public func pinnedItems() -> [LauncherUsageRecord] {
        cache.withLock { state in
            state.items.values
                .filter(\.pinned)
                .sorted { lhs, rhs in
                    let lDate = lhs.pinnedAt ?? Date(timeIntervalSince1970: 0)
                    let rDate = rhs.pinnedAt ?? Date(timeIntervalSince1970: 0)
                    if lDate != rDate { return lDate < rDate }
                    return lhs.itemKey < rhs.itemKey
                }
        }
    }

    public func suggestedItems(
        limit: Int,
        kinds: Set<LauncherUsageItemKind>? = nil,
        excludingPinned: Bool = true,
        at now: Date = Date()
    ) -> [LauncherUsageRecord] {
        guard limit > 0 else { return [] }
        return cache.withLock { state in
            var scored: [(LauncherUsageRecord, Double)] = []
            scored.reserveCapacity(min(state.items.count, 32))
            for record in state.items.values {
                if excludingPinned && record.pinned { continue }
                if let kinds, !kinds.contains(record.kind) { continue }
                let score = record.effectiveScore(at: now)
                guard score >= Self.minimumSuggestedScore else { continue }
                scored.append((record, score))
            }
            scored.sort { lhs, rhs in
                if abs(lhs.1 - rhs.1) > 1e-6 { return lhs.1 > rhs.1 }
                if lhs.0.lastUsedAt != rhs.0.lastUsedAt { return lhs.0.lastUsedAt > rhs.0.lastUsedAt }
                return lhs.0.itemKey < rhs.0.itemKey
            }
            return scored.prefix(limit).map(\.0)
        }
    }

    /// Reads per-file usage signals for a small top-K candidate batch under a single lock acquisition.
    public func fileSignals(
        for paths: [String],
        query: String?,
        at now: Date = Date()
    ) -> [String: FileUsageSignal] {
        guard !paths.isEmpty else { return [:] }
        let normalizedQuery = Self.normalizeQuery(query)
        return cache.withLock { state in
            var signals: [String: FileUsageSignal] = [:]
            signals.reserveCapacity(min(paths.count, state.items.count))
            let queryBucket = normalizedQuery.flatMap { state.queryAffinity[$0] }
            for path in paths {
                let key = Self.itemKey(kind: .file, targetID: path)
                let record = state.items[key]
                let frecency = record?.effectiveScore(at: now) ?? 0
                let affinity = queryBucket?[key]?.effectiveScore(
                    halfLife: LauncherUsageItemKind.file.queryHalfLifeSeconds,
                    at: now
                ) ?? 0
                let lastUsed: Date? = if let record, record.decayedScore > 0, record.lastUsedAt.timeIntervalSince1970 > 0 {
                    record.lastUsedAt
                } else {
                    nil
                }
                if frecency > 0 || affinity > 0 || lastUsed != nil {
                    signals[path] = FileUsageSignal(
                        frecencyScore: frecency,
                        queryAffinityScore: affinity,
                        lastUsedAt: lastUsed
                    )
                }
            }
            return signals
        }
    }

    /// Batch snapshot of app usage scores & query affinities under one lock for `AppsProvider`.
    public func appSignals(
        for paths: [String],
        query: String?,
        at now: Date = Date()
    ) -> [String: (frecency: Double, queryAffinity: Double, lastUsedAt: Date?)] {
        guard !paths.isEmpty else { return [:] }
        let normalizedQuery = Self.normalizeQuery(query)
        return cache.withLock { state in
            var result: [String: (Double, Double, Date?)] = [:]
            let queryBucket = normalizedQuery.flatMap { state.queryAffinity[$0] }
            for path in paths {
                let key = Self.itemKey(kind: .app, targetID: path)
                let record = state.items[key]
                let frecency = record?.effectiveScore(at: now) ?? 0
                let affinity = queryBucket?[key]?.effectiveScore(
                    halfLife: LauncherUsageItemKind.app.queryHalfLifeSeconds,
                    at: now
                ) ?? 0
                let lastUsed: Date? = if let record, record.decayedScore > 0, record.lastUsedAt.timeIntervalSince1970 > 0 {
                    record.lastUsedAt
                } else {
                    nil
                }
                if frecency > 0 || affinity > 0 || lastUsed != nil {
                    result[path] = (frecency, affinity, lastUsed)
                }
            }
            return result
        }
    }

    // MARK: - Mutations (Instant Memory Update + Async SQLite Persistence)

    public func recordUse(
        kind: LauncherUsageItemKind,
        targetID: String,
        title: String,
        query: String? = nil,
        at date: Date = Date(),
        persistSynchronously: Bool = false
    ) {
        let normalizedTarget = Self.normalizeTargetID(targetID, kind: kind)
        guard !normalizedTarget.isEmpty else { return }
        let key = "\(kind.rawValue):\(normalizedTarget)"
        let normalizedQuery = Self.normalizeQuery(query)

        mutate(synchronously: persistSynchronously) { state -> (LauncherUsageRecord, (String, AffinityRecord)?) in
            var item = state.items[key] ?? LauncherUsageRecord(
                itemKey: key,
                kind: kind,
                targetID: normalizedTarget,
                title: title,
                decayedScore: 0,
                lastUsedAt: Date(timeIntervalSince1970: 0),
                pinned: false,
                pinnedAt: nil
            )
            let decayed = item.effectiveScore(at: date)
            item.decayedScore = decayed + 1.0
            item.lastUsedAt = max(item.lastUsedAt, date)
            if !title.isEmpty { item.title = title }
            state.items[key] = item

            var affinityUpdate: (String, AffinityRecord)?
            if let normalizedQuery {
                let existed = state.queryAffinity[normalizedQuery]?[key] != nil
                var existing = state.queryAffinity[normalizedQuery]?[key]
                    ?? AffinityRecord(decayedScore: 0, lastUsedAt: Date(timeIntervalSince1970: 0))
                let decayedAffinity = existing.effectiveScore(halfLife: kind.queryHalfLifeSeconds, at: date)
                existing.decayedScore = decayedAffinity + 1.0
                existing.lastUsedAt = max(existing.lastUsedAt, date)
                state.queryAffinity[normalizedQuery, default: [:]][key] = existing
                if !existed { state.affinityCount += 1 }
                affinityUpdate = (normalizedQuery, existing)
            }
            Self.trimInMemoryIfNeeded(&state, at: date)
            return (item, affinityUpdate)
        } persist: { db, change in
            let (updatedItem, updatedAffinity) = change
            Self.write(db, """
                INSERT INTO launcher_item_usage(item_key, item_kind, target_id, title, decayed_score, last_used_at, pinned, pinned_at)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(item_key) DO UPDATE SET
                    title = excluded.title,
                    decayed_score = excluded.decayed_score,
                    last_used_at = excluded.last_used_at
                """, [
                    updatedItem.itemKey,
                    updatedItem.kind.rawValue,
                    updatedItem.targetID,
                    updatedItem.title,
                    updatedItem.decayedScore,
                    updatedItem.lastUsedAt,
                    updatedItem.pinned,
                    updatedItem.pinnedAt
                ])
            Self.trimUsage(db)
            if let (queryNorm, affinity) = updatedAffinity {
                Self.write(db, """
                    INSERT INTO launcher_query_affinity(query_norm, item_key, decayed_score, last_used_at)
                    VALUES(?, ?, ?, ?)
                    ON CONFLICT(query_norm, item_key) DO UPDATE SET
                        decayed_score = excluded.decayed_score,
                        last_used_at = excluded.last_used_at
                    """, [queryNorm, updatedItem.itemKey, affinity.decayedScore, affinity.lastUsedAt])
                // Periodically cap affinity table size without scanning on every write.
                if Int(updatedItem.lastUsedAt.timeIntervalSince1970) % 23 == 0 {
                    Self.write(db, """
                        DELETE FROM launcher_query_affinity
                        WHERE rowid NOT IN (
                            SELECT rowid FROM launcher_query_affinity
                            ORDER BY last_used_at DESC
                            LIMIT ?
                        )
                        """, [Self.maxQueryAffinityRows])
                }
            }
        }
    }

    public func setPinned(
        _ pinned: Bool,
        kind: LauncherUsageItemKind,
        targetID: String,
        title: String,
        at date: Date = Date(),
        persistSynchronously: Bool = false
    ) {
        let normalizedTarget = Self.normalizeTargetID(targetID, kind: kind)
        guard !normalizedTarget.isEmpty else { return }
        let key = "\(kind.rawValue):\(normalizedTarget)"

        mutate(synchronously: persistSynchronously) { state -> LauncherUsageRecord? in
            var item = state.items[key] ?? LauncherUsageRecord(
                itemKey: key,
                kind: kind,
                targetID: normalizedTarget,
                title: title,
                decayedScore: 0,
                lastUsedAt: Date(timeIntervalSince1970: 0),
                pinned: false,
                pinnedAt: nil
            )
            item.pinned = pinned
            item.pinnedAt = pinned ? (item.pinnedAt ?? date) : nil
            if !title.isEmpty { item.title = title }
            if !item.pinned && item.decayedScore <= 0 {
                state.items.removeValue(forKey: key)
                return nil
            }
            state.items[key] = item
            Self.trimInMemoryIfNeeded(&state, at: date)
            return item
        } persist: { db, updated in
            if let updated {
                Self.write(db, """
                    INSERT INTO launcher_item_usage(item_key, item_kind, target_id, title, decayed_score, last_used_at, pinned, pinned_at)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(item_key) DO UPDATE SET
                        title = excluded.title,
                        pinned = excluded.pinned,
                        pinned_at = excluded.pinned_at
                    """, [
                        updated.itemKey,
                        updated.kind.rawValue,
                        updated.targetID,
                        updated.title,
                        updated.decayedScore,
                        updated.lastUsedAt,
                        updated.pinned,
                        updated.pinnedAt
                    ])
                Self.trimUsage(db)
            } else {
                Self.write(db, "DELETE FROM launcher_item_usage WHERE item_key = ?", [key])
            }
        }
    }

    /// Clears frecency score and all query-to-target bindings for the target while keeping any pin intact.
    public func resetRanking(
        kind: LauncherUsageItemKind,
        targetID: String,
        persistSynchronously: Bool = false
    ) {
        let normalizedTarget = Self.normalizeTargetID(targetID, kind: kind)
        guard !normalizedTarget.isEmpty else { return }
        let key = "\(kind.rawValue):\(normalizedTarget)"

        mutate(synchronously: persistSynchronously) { state -> LauncherUsageRecord? in
            var removedAffinities = 0
            for query in Array(state.queryAffinity.keys) {
                if state.queryAffinity[query]?.removeValue(forKey: key) != nil {
                    removedAffinities += 1
                }
                if state.queryAffinity[query]?.isEmpty == true {
                    state.queryAffinity.removeValue(forKey: query)
                }
            }
            state.affinityCount = max(0, state.affinityCount - removedAffinities)
            guard var item = state.items[key] else { return nil }
            if item.pinned {
                item.decayedScore = 0
                item.lastUsedAt = Date(timeIntervalSince1970: 0)
                state.items[key] = item
                return item
            } else {
                state.items.removeValue(forKey: key)
                return nil
            }
        } persist: { db, remainingPinned in
            Self.write(db, "DELETE FROM launcher_query_affinity WHERE item_key = ?", [key])
            if let remainingPinned {
                Self.write(db, """
                    UPDATE launcher_item_usage
                    SET decayed_score = 0, last_used_at = 0
                    WHERE item_key = ?
                    """, [remainingPinned.itemKey])
            } else {
                Self.write(db, "DELETE FROM launcher_item_usage WHERE item_key = ?", [key])
            }
        }
    }

    private static let logger = Logger(subsystem: "app.kulahere.KulaHere", category: "LauncherUsageStore")

    private static func trimUsage(_ db: Database) {
        guard let count = try? db.scalarInt("SELECT COUNT(*) FROM launcher_item_usage"),
              count > maxItemUsageRows else { return }
        write(db, """
            DELETE FROM launcher_item_usage WHERE rowid IN (
                SELECT rowid FROM launcher_item_usage WHERE pinned = 0
                ORDER BY decayed_score, last_used_at, item_key DESC LIMIT ?
            )
            """, [count - maxItemUsageRows])
    }

    private static func write(_ db: Database, _ sql: String, _ args: [SQLBindable?]) {
        do {
            _ = try db.run(sql, args)
        } catch {
            logger.error("Usage write failed (\(String(sql.prefix(while: { !$0.isWhitespace })), privacy: .public)): \(error, privacy: .private)")
        }
    }

    private func mutate<Value: Sendable>(
        synchronously: Bool,
        update: @escaping @Sendable (inout CacheState) -> Value,
        persist: @escaping @Sendable (Database, Value) -> Void
    ) {
        let change: Mutation = { state in
            let value = update(&state)
            return { db in persist(db, value) }
        }
        if synchronously, db != nil, !cache.withLock({ $0.loaded }) { loadSynchronously() }
        let needsLoad = cache.withLock { state in
            // Keep immediate UI feedback, but never persist a provisional absolute score.
            let write = change(&state)
            guard let db else { return false }
            guard state.loaded else {
                state.pending.append(change)
                return true
            }
            writeQueue.async { write(db) }
            return false
        }
        if needsLoad { prewarm() }
        if synchronously { writeQueue.sync {} }
    }
}
