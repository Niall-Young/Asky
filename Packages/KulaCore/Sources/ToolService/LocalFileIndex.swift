import Contracts
import CoreServices
import Foundation
import LocalStore
import os
import UniformTypeIdentifiers

/// Memory-mapped local file index with live `FSEvents` delta overlay for sub-millisecond synchronous search.
public final class LocalFileIndex: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case idle
        case indexing
        case ready(itemCount: Int, includesProtectedFolders: Bool, builtAt: Date)
    }

    /// Independent of search readiness. An existing snapshot stays usable during a rebuild.
    public enum BuildStatus: Equatable, Sendable {
        case idle
        case indexing(indexedCount: Int, progress: Double?)
        case completed(indexedCount: Int, completedAt: Date)
        case failed(message: String)

        public var isIndexing: Bool {
            if case .indexing = self { return true }
            return false
        }
    }

    private struct OverlayEntry: Sendable {
        let name: String
        let normalizedName: String
        let pinyin: FilePinyin?
        let mask: UInt64
        let mtime: UInt32
        let tier: UInt8
        let isSymlink: Bool
        let isDirectory: Bool
        let isTraverseableDirectory: Bool
    }

    // Readers retain the last published tables while a writer scans. Split the
    // tables so one changed path only copies its bucket, even during a long build.
    private struct OverlayTable<Value: Sendable>: Sendable {
        private var buckets = Array(repeating: [String: Value](), count: 64)

        subscript(path: String) -> Value? {
            get { buckets[path.hashValue & 63][path] }
            _modify { yield &buckets[path.hashValue & 63][path] }
        }

        @discardableResult
        mutating func removeValue(forKey path: String) -> Value? {
            guard self[path] != nil else { return nil }
            return buckets[path.hashValue & 63].removeValue(forKey: path)
        }

        var isEmpty: Bool { buckets.allSatisfy(\.isEmpty) }
        var count: Int { buckets.reduce(0) { $0 + $1.count } }
        var entries: some Sequence<(key: String, value: Value)> { buckets.joined() }
    }

    private struct State: Sendable {
        var snapshot: LocalFileSnapshot?
        var pinyin: SnapshotPinyin?
        var policy: LocalFileCrawlPolicy?
        // 512 words per copy-on-write page, covering 32,768 rows.
        var deadBits: [[UInt64]] = []
        var revision: UInt64 = 0
        var deadCount: Int = 0
        var overlayEntries = OverlayTable<OverlayEntry>()
        var overlayChildren = OverlayTable<Set<String>>()
        var status: Status = .idle
        var buildStatus: BuildStatus = .idle
        var completedAt: Date?
        var manifest: IndexManifest?

        func retainedChildren(of path: String, policy: LocalFileCrawlPolicy) -> [LocalFileCrawler.DiskChild] {
            guard let snapshot, policy.volumes.offline.contains(where: {
                IndexVolumes.contains($0, path) || Self.parentPath(of: $0) == path
            }) else { return [] }
            var children = [LocalFileCrawler.DiskChild]()
            if let row = snapshot.findEntryIndex(forPath: path) {
                for child in snapshot.childrenRange(of: row) where !isDead(child) {
                    children.append(.init(name: snapshot.nameString(at: child), isDirectory: snapshot.isDirectory(at: child),
                                          isTraverseableDirectory: snapshot.isTraverseableDirectory(at: child),
                                          mtime: snapshot.mtime[child], isSymlink: snapshot.isSymlink(at: child)))
                }
            }
            for name in overlayChildren[path] ?? [] {
                if let item = overlayEntries[LocalFileCrawler.joinPath(path, name)] {
                    children.append(.init(name: name, isDirectory: item.isDirectory,
                                          isTraverseableDirectory: item.isTraverseableDirectory,
                                          mtime: item.mtime, isSymlink: item.isSymlink))
                }
            }
            return children.filter {
                let full = LocalFileCrawler.joinPath(path, $0.name)
                return policy.volumes.isOffline(full) && !policy.shouldExclude(name: $0.name, fullPath: full, isDirectory: $0.isDirectory)
            }
        }

        var generation: UInt64 = 0

        @inline(__always)
        func isDead(_ index: Int) -> Bool {
            let word = index >> 6
            let page = word >> 9
            guard deadBits.indices.contains(page) else { return true }
            return (deadBits[page][word & 511] & (1 << UInt64(index & 63))) != 0
        }

        mutating func markDeadSingle(_ index: Int, rootCount: Int) {
            let word = index >> 6
            let page = word >> 9
            guard deadBits.indices.contains(page) else { return }
            let bit: UInt64 = 1 << UInt64(index & 63)
            if (deadBits[page][word & 511] & bit) == 0 {
                deadBits[page][word & 511] |= bit
                if index >= rootCount { deadCount += 1 }
            }
        }

        mutating func killSnapshotSubtree(_ rootIndex: Int, in snapshot: LocalFileSnapshot) {
            var stack = [rootIndex]
            while let current = stack.popLast() {
                markDeadSingle(current, rootCount: snapshot.rootCount)
                if snapshot.isTraverseableDirectory(at: current) {
                    // Overlay branches can start below any snapshot-only directory.
                    if !overlayChildren.isEmpty {
                        removeOverlaySubtree(path: snapshot.fullPath(at: current))
                    }
                    let children = snapshot.childrenRange(of: current)
                    for child in children where !isDead(child) {
                        stack.append(child)
                    }
                }
            }
        }

        mutating func upsertOverlay(path: String, child: LocalFileCrawler.DiskChild, depth: Int, policy: LocalFileCrawlPolicy) {
            let normalized = Self.normalize(child.name)
            let entry = OverlayEntry(
                name: child.name,
                normalizedName: normalized,
                pinyin: FilePinyin(child.name),
                mask: LocalFileNameMask.compute(child.name),
                mtime: child.mtime,
                tier: policy.priorityTier(for: path, depth: depth),
                isSymlink: child.isSymlink, isDirectory: child.isDirectory,
                isTraverseableDirectory: child.isTraverseableDirectory
            )
            if overlayEntries[path] == nil {
                let parent = Self.parentPath(of: path)
                if overlayChildren[parent] == nil { overlayChildren[parent] = [] }
                overlayChildren[parent]?.insert(child.name)
            }
            overlayEntries[path] = entry
        }

        mutating func removeOverlaySubtree(path: String) {
            if let removed = overlayEntries.removeValue(forKey: path) {
                let parent = Self.parentPath(of: path)
                overlayChildren[parent]?.remove(removed.name)
                if overlayChildren[parent]?.isEmpty == true {
                    overlayChildren.removeValue(forKey: parent)
                }
            }
            var pending = [path]
            while let parent = pending.popLast() {
                guard let names = overlayChildren.removeValue(forKey: parent) else { continue }
                for name in names {
                    let child = LocalFileCrawler.joinPath(parent, name)
                    overlayEntries.removeValue(forKey: child)
                    if overlayChildren[child] != nil { pending.append(child) }
                }
            }
        }

        var liveItemCount: Int {
            guard let snapshot else { return 0 }
            let base = max(0, snapshot.entryCount - snapshot.rootCount - deadCount)
            return base + overlayEntries.count
        }

        var deltaCount: Int {
            deadCount + overlayEntries.count
        }

        static func parentPath(of path: String) -> String {
            guard let slash = path.lastIndex(of: "/"), path.count > 1 else { return "/" }
            return slash == path.startIndex ? "/" : String(path[..<slash])
        }

        static func normalize(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        }
    }

    private struct RecentCache: Sendable {
        let fingerprint: UInt64
        let generation: UInt64
        let revision: UInt64
        let snapshot: ObjectIdentifier
        let type: LauncherFileType
        let limit: Int
        let createdAt: ContinuousClock.Instant
        let results: [SearchResult]
    }

    private let compactionThreshold: Int
    private let delayForCompaction: @Sendable (Duration) -> Duration
    public static let rootSearchMinimumASCIILength = 3
    private static let recentCacheTTL: Duration = .seconds(10)

    private let capacity: any FileIndexCapacityProvider
    private let mounts: @Sendable ([URL]) -> Set<String>
    private let cacheDirectory: URL?
    private let usageStore: LauncherUsageStore?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private struct RecentState: Sendable {
        var values: [LauncherFileType: RecentCache] = [:]
        var refreshing = Set<LauncherFileType>()
    }
    private let recentCache = OSAllocatedUnfairLock(initialState: RecentState())
    // Serialize explicit syncs and watcher deltas without holding a lock during I/O.
    private let eventQueueKey = DispatchSpecificKey<Void>()
    private let watcherLock = NSLock()
    private var watcher: LocalDirectoryWatcher?
    private var buildTask: (id: UUID, task: Task<Void, Never>)?
    private var lastInstall: ContinuousClock.Instant?
    private let eventQueue = DispatchQueue(label: "com.asky.local-file-index.events", qos: .utility)
    private let changeHandler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    public var onChanged: (@Sendable () -> Void)? {
        get { changeHandler.withLock { $0 } }
        set { changeHandler.withLock { $0 = newValue } }
    }

    public convenience init(cacheDirectory: URL?, usageStore: LauncherUsageStore? = nil,
                            capacity: any FileIndexCapacityProvider = SystemIndexCapacity()) {
        self.init(cacheDirectory: cacheDirectory, usageStore: usageStore,
                  compactionThreshold: 25_000, capacity: capacity, delayForCompaction: Self.compactionDelay)
    }

    init(cacheDirectory: URL?, usageStore: LauncherUsageStore? = nil, compactionThreshold: Int,
         capacity: any FileIndexCapacityProvider = SystemIndexCapacity(),
         mounts: @escaping @Sendable ([URL]) -> Set<String> = IndexVolumes.current,
         delayForCompaction: @escaping @Sendable (Duration) -> Duration) {
        self.capacity = capacity
        self.mounts = mounts
        self.cacheDirectory = cacheDirectory
        self.usageStore = usageStore
        self.compactionThreshold = compactionThreshold
        self.delayForCompaction = delayForCompaction
        eventQueue.setSpecific(key: eventQueueKey, value: ())
    }

    deinit {
        buildTask?.task.cancel()
    }

    private var snapshotURL: URL? {
        cacheDirectory?.appendingPathComponent(LocalFileSnapshot.fileName)
    }

    private let progressHandler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    public var onBuildStatusChanged: (@Sendable () -> Void)? {
        get { progressHandler.withLock { $0 } }
        set { progressHandler.withLock { $0 = newValue } }
    }

    public var buildStatus: BuildStatus { state.withLock { $0.buildStatus } }

    private func report(_ status: BuildStatus, generation: UInt64) {
        let changed = state.withLock { state in
            guard !Task.isCancelled, state.generation == generation, state.buildStatus != status else { return false }
            state.buildStatus = status
            if case .failed = status, state.snapshot == nil { state.status = .idle }
            return true
        }
        if changed { onBuildStatusChanged?() }
    }

    /// Call on a utility queue. Count the same live rows that search sees, including pending deltas.
    public func statistics() -> FileIndexStats {
        let current = state.withLock { $0 }
        var stats = FileIndexStats()
        if let cacheDirectory { stats.diskBytes = FileIndexStats.usage(in: cacheDirectory) }
        guard let snapshot = current.snapshot, let policy = current.policy else { return stats }
        stats.durationMS = current.manifest?.durationMS
        func add(directory: Bool, link: Bool, path: @autoclosure () -> String) {
            if link { stats.symlinks += 1 } else if directory { stats.directories += 1 } else { stats.files += 1 }
            if (!policy.volumes.offline.isEmpty && policy.volumes.isOffline(path()))
                || (link && !FileManager.default.fileExists(atPath: path())) { stats.invalid += 1 }
        }
        for row in snapshot.rootCount..<snapshot.entryCount where !current.isDead(row) {
            add(directory: snapshot.isDirectory(at: row), link: snapshot.isSymlink(at: row), path: snapshot.fullPath(at: row))
        }
        for (path, entry) in current.overlayEntries.entries {
            add(directory: entry.isDirectory, link: entry.isSymlink, path: path)
        }
        return stats
    }

    public var currentStatus: Status {
        state.withLock { $0.status }
    }

    public var includesProtectedFolders: Bool {
        state.withLock { $0.snapshot?.includesProtectedFolders ?? false }
    }

    public var hasReadySnapshot: Bool {
        state.withLock { $0.snapshot != nil }
    }

    /// Configures or updates the index scopes/exclusions and starts `mmap` loading or background crawling.
    public func configure(scopes: [URL], excluded: [String], allowProtectedFolders: Bool,
                          respectGitignore: Bool = true, protection: FileIndexProtection = .init()) {
        let current = state.withLock { $0 }
        let previous = current.snapshot ?? snapshotURL.flatMap(LocalFileSnapshot.init(contentsOf:))
        let manifest = current.manifest ?? previous.flatMap { snap in
            cacheDirectory.flatMap { IndexManifest.read(in: $0, snapshot: snap) }
        }
        let mounted = mounts(scopes)
        let missing = (manifest?.volumes ?? []).subtracting(mounted).filter { path in
            scopes.contains { IndexVolumes.contains($0.path, path) || IndexVolumes.contains(path, $0.path) }
        }
        let newPolicy = LocalFileCrawlPolicy(
            scopes: scopes,
            excluded: excluded,
            allowProtectedFolders: allowProtectedFolders,
            respectGitignore: respectGitignore, protection: protection, mounted: mounted, offline: missing
        )
        let shouldStart: (needed: Bool, generation: UInt64, tryDiskCache: Bool) = state.withLock { s in
            if s.policy == newPolicy, (s.snapshot?.configFingerprint == newPolicy.configFingerprint || s.status == .indexing) {
                return (false, s.generation, false)
            }
            s.generation &+= 1
            let rootsChanged = s.policy?.roots != newPolicy.roots
            s.policy = newPolicy
            if newPolicy.roots.isEmpty {
                s.snapshot = nil
                s.pinyin = nil
                s.deadBits = []
                s.deadCount = 0
                s.overlayEntries = .init()
                s.overlayChildren = .init()
                s.status = .ready(itemCount: 0, includesProtectedFolders: allowProtectedFolders, builtAt: Date())
                s.buildStatus = .completed(indexedCount: 0, completedAt: Date())
                return (false, s.generation, false)
            }
            if rootsChanged {
                s.snapshot = nil
                s.pinyin = nil
                s.deadBits = []
                s.deadCount = 0
                s.overlayEntries = .init()
                s.overlayChildren = .init()
            }
            return (true, s.generation, s.snapshot == nil)
        }

        if newPolicy.roots.isEmpty {
            guard stopWatcherAndBuild(generation: shouldStart.generation) else { return }
            onBuildStatusChanged?()
            onChanged?()
            return
        }
        guard shouldStart.needed else { return }

        // Map a matching disk snapshot and validate the tables before publishing,
        // then replay FSEvents from snapshot.eventID so anything modified while Asky was closed lands immediately.
        if shouldStart.tryDiskCache,
           let cached = current.snapshot == nil ? previous : snapshotURL.flatMap(LocalFileSnapshot.init(contentsOf:)),
           cached.configFingerprint == newPolicy.configFingerprint {
            // Never warm Mandarin ICU on the caller. ASCII-only snapshots retain
            // the synchronous mmap fast path, including startup before first use.
            if cached.nameMasks.contains(where: { $0 & LocalFileNameMask.nonASCIIBit != 0 }) {
                scheduleBuild(policy: newPolicy, generation: shouldStart.generation, cached: cached)
            } else {
                // A synchronous cache hit bypasses scheduleBuild's cancellation.
                guard stopWatcherAndBuild(generation: shouldStart.generation) else { return }
                installSnapshot(cached, policy: newPolicy, generation: shouldStart.generation, cached: true)
            }
            return
        }

        scheduleBuild(policy: newPolicy, generation: shouldStart.generation)
    }

    // A filesystem event can beat the workspace unmount notification. Reconcile
    // the mount table before a parent diff can mistake an offline subtree for deletions.
    private func refreshVolumes(_ policy: LocalFileCrawlPolicy) -> Bool {
        guard mounts(policy.configuredScopes) != policy.volumes.mounted else { return false }
        guard state.withLock({ $0.policy == policy }) else { return true }
        configure(scopes: policy.configuredScopes, excluded: policy.configuredExclusions,
                  allowProtectedFolders: policy.allowProtectedFolders, respectGitignore: policy.respectGitignore,
                  protection: policy.protection)
        return true
    }

    /// Forces an immediate full crawl and atomic snapshot swap while keeping the existing snapshot searchable.
    public func rebuild() {
        if let policy = state.withLock({ $0.policy }), refreshVolumes(policy) { return }
        let info: (policy: LocalFileCrawlPolicy, generation: UInt64)? = state.withLock { s in
            guard let policy = s.policy, !policy.roots.isEmpty, !s.buildStatus.isIndexing else { return nil }
            // Keep the live watcher's generation valid until the atomic swap.
            // Cancellation and replacement invalidate the task, not the old index.
            s.buildStatus = .indexing(indexedCount: 0, progress: nil)
            return (policy, s.generation)
        }
        guard let info else { return }
        scheduleBuild(policy: info.policy, generation: info.generation)
    }

    /// Serialize cancellation with the final rename and in-memory swap. The old
    /// mmap, overlay, watcher and last successful timestamp stay intact.
    public func cancelRebuild() {
        let changed = watcherLock.withLock {
            state.withLock { current -> Bool in
                guard current.buildStatus.isIndexing, let buildTask else { return false }
                buildTask.task.cancel()
                self.buildTask = nil
                if let snapshot = current.snapshot, snapshot.configFingerprint == current.policy?.configFingerprint {
                    current.buildStatus = .completed(indexedCount: current.liveItemCount,
                                                     completedAt: current.completedAt ?? snapshot.builtAt)
                } else {
                    current.status = .idle
                    current.buildStatus = .idle
                }
                return true
            }
        }
        if changed { onBuildStatusChanged?() }
    }

    private func stopWatcherAndBuild(generation: UInt64) -> Bool {
        watcherLock.withLock {
            guard state.withLock({ $0.generation == generation }) else { return false }
            watcher = nil
            buildTask?.task.cancel()
            buildTask = nil
            lastInstall = nil
            return true
        }
    }

    static func compactionDelay(sinceInstall elapsed: Duration) -> Duration {
        max(.seconds(2), .seconds(300) - elapsed)
    }

    private func scheduleBuild(policy: LocalFileCrawlPolicy, generation: UInt64,
                               compacting snapshot: LocalFileSnapshot? = nil, cached: LocalFileSnapshot? = nil) {
        watcherLock.lock()
        let current = state.withLock { s -> Bool in
            guard s.generation == generation else { return false }
            if let snapshot, s.snapshot !== snapshot || buildTask != nil { return false }
            if s.snapshot == nil { s.status = .indexing }
            if snapshot == nil { s.buildStatus = .indexing(indexedCount: 0, progress: nil) }
            return true
        }
        guard current else {
            watcherLock.unlock()
            return
        }
        // Only automatic compaction waits. An explicit rebuild supersedes a
        // sleeping task and cannot itself be cancelled by a busy event stream.
        let delay = snapshot == nil ? .zero : delayForCompaction(lastInstall?.duration(to: .now) ?? .zero)
        buildTask?.task.cancel()
        let id = UUID()
        // Never replace the on-disk cache while the name table is still being
        // prepared. Stage beside it for an atomic same-filesystem rename.
        let targetURL = (cacheDirectory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(".asky-index-\(id).bin")
        let task = Task.detached(priority: .utility) { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard let self else { return }
            defer {
                // A cancelled task can finish after its replacement was scheduled.
                self.watcherLock.withLock {
                    if self.buildTask?.id == id { self.buildTask = nil }
                }
            }
            guard !Task.isCancelled, self.state.withLock({ $0.generation == generation }) else { return }
            if delay > .zero, self.state.withLock({ $0.deltaCount < self.compactionThreshold }) { return }

            self.report(.indexing(indexedCount: 0, progress: nil), generation: generation)
            if let cached {
                self.installSnapshot(cached, policy: policy, generation: generation, cached: true)
                return
            }
            let start = ContinuousClock.now
            var lastUpdate = start
            var history = self.state.withLock { $0 }
            if history.snapshot == nil, !policy.volumes.offline.isEmpty, let url = self.snapshotURL,
               let saved = LocalFileSnapshot(contentsOf: url) {
                history.snapshot = saved
                history.deadBits = Array(repeating: Array(repeating: 0, count: 512), count: (saved.entryCount + 32767) >> 15)
            }
            let budget = IndexWriteBudget(directory: targetURL.deletingLastPathComponent(),
                                          provider: policy.protection.enforceLowDiskSpaceBlock ? self.capacity : nil)
            let estimate = max(4096, (history.snapshot?.entryCount ?? 0) * 64)
            let built = budget.permits(estimate) && LocalFileCrawler.buildSnapshotFile(
                policy: policy, outputURL: targetURL, budget: budget,
                retained: { history.retainedChildren(of: $0, policy: policy) }
            ) { count in
                guard count == 256 || lastUpdate.duration(to: .now) >= .milliseconds(80) else { return }
                lastUpdate = .now
                self.report(.indexing(indexedCount: count, progress: nil), generation: generation)
            }
            defer {
                try? FileManager.default.removeItem(at: targetURL)
            }
            guard built, !Task.isCancelled,
                  let mapped = LocalFileSnapshot(contentsOf: targetURL) else {
                if !Task.isCancelled {
                    self.report(.failed(message: budget.full ? "磁盘空间不足，索引已停止" : "索引重建失败"), generation: generation)
                }
                return
            }
            self.installSnapshot(mapped, policy: policy, generation: generation, staged: targetURL, start: start, budget: budget)
        }
        buildTask = (id, task)
        watcherLock.unlock()
        if snapshot == nil { onBuildStatusChanged?() }
    }

    /// Return the old tables through the critical section so even a large overlay
    /// is released after unlocking. Snapshot identity also guards same-generation rebuilds.
    private func publish(_ next: State, replacing expected: LocalFileSnapshot? = nil) -> Bool {
        let previous = state.withLock { current -> State? in
            guard current.generation == next.generation,
                  expected == nil || current.snapshot === expected else { return nil }
            let old = current
            current = next
            if expected != nil {
                if case .completed(_, let date) = old.buildStatus {
                    current.buildStatus = .completed(indexedCount: next.liveItemCount, completedAt: date)
                } else {
                    current.buildStatus = old.buildStatus
                }
            }
            return old
        }
        return previous != nil
    }

    private func installSnapshot(_ snapshot: LocalFileSnapshot, policy: LocalFileCrawlPolicy,
                                 generation: UInt64, cached: Bool = false, staged: URL? = nil,
                                 start: ContinuousClock.Instant = .now, budget: IndexWriteBudget? = nil) {
        let count = max(0, snapshot.entryCount - snapshot.rootCount)
        var lastUpdate: ContinuousClock.Instant?
        // The complete name table gives a real denominator only after enumeration.
        let pinyin = SnapshotPinyin(snapshot) { fraction in
            if let lastUpdate, lastUpdate.duration(to: .now) < .milliseconds(80) { return }
            if fraction > 0 { lastUpdate = .now }
            report(.indexing(indexedCount: count, progress: fraction), generation: generation)
        }
        guard !Task.isCancelled else { return }
        let completedAt = cached ? snapshot.builtAt : Date()
        let elapsed = start.duration(to: .now).components
        let volumes = policy.volumes.mounted.union(policy.protection.keepFilesFromRemovedVolumes ? policy.volumes.offline : [])
        let manifest = cached ? cacheDirectory.flatMap { IndexManifest.read(in: $0, snapshot: snapshot) }
            : IndexManifest(volumes: volumes, durationMS: Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
        let next = State(
            snapshot: snapshot, pinyin: pinyin, policy: policy,
            deadBits: Array(repeating: Array(repeating: 0, count: 512), count: (snapshot.entryCount + 32767) >> 15),
            status: .ready(itemCount: max(0, snapshot.entryCount - snapshot.rootCount),
                           includesProtectedFolders: snapshot.includesProtectedFolders,
                           builtAt: snapshot.builtAt),
            buildStatus: .completed(indexedCount: count, completedAt: completedAt), completedAt: completedAt, manifest: manifest,
            generation: generation
        )
        let installed = watcherLock.withLock { () -> Bool? in
            guard !Task.isCancelled, state.withLock({ $0.generation == generation }) else { return nil }
            if let staged, let snapshotURL, let cacheDirectory, let manifest {
                guard budget?.permits(0) != false else { return false }
                do {
                    let prior = state.withLock { $0.snapshot?.builtAt } ?? LocalFileSnapshot(contentsOf: snapshotURL)?.builtAt
                    try manifest.save(in: cacheDirectory, stamp: snapshot.builtAt, previous: prior)
                } catch {
                    budget?.failed(error)
                    return false
                }
                guard rename(staged.path, snapshotURL.path) == 0 else {
                    if errno == ENOSPC { budget?.failed(POSIXError(.ENOSPC)) }
                    return false
                }
            }
            return publish(next) ? true : nil
        }
        guard let installed else { return }
        guard installed else {
            report(.failed(message: budget?.full == true ? "磁盘空间不足，索引已停止" : "索引重建失败"), generation: generation)
            return
        }
        onBuildStatusChanged?()

        watcherLock.lock()
        guard state.withLock({ $0.generation == generation }) else {
            watcherLock.unlock()
            return
        }
        lastInstall = .now
        let pending = LocalFileEventBatch(replayingCache: cached)
        watcher = LocalDirectoryWatcher(
            paths: snapshot.roots.filter { !policy.blocked($0) },
            since: snapshot.eventID,
            exclusionPaths: policy.watcherExclusions,
            queue: eventQueue
        ) { [weak self] events in
            guard let self else { return }
            let startWindow = pending.isEmpty
            pending.append(events, policy: policy)
            guard startWindow, !pending.isEmpty else { return }
            // Fixed window: continuous writes must not starve updates. The
            // stream's immutable policy rejects noise before any lock or I/O.
            self.eventQueue.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                self?.handleFSEvents(pending, policy: policy, snapshot: snapshot, generation: generation)
            }
        }
        watcherLock.unlock()

        onChanged?()
    }

    /// Synchronously applies filesystem changes for `directoryPaths` (invoked automatically by `FSEvents`,
    /// and callable directly in deterministic unit tests).
    public func syncDirectories(_ directoryPaths: [String], recursive: Bool = false) {
        let events = directoryPaths.map { path in
            LocalDirectoryWatcher.Event(
                path: path,
                flags: FSEventStreamEventFlags(recursive ? kFSEventStreamEventFlagMustScanSubDirs : 0)
            )
        }
        let (policy, snapshot, generation) = state.withLock { ($0.policy, $0.snapshot, $0.generation) }
        guard let policy, let snapshot else { return }
        if refreshVolumes(policy) { return }
        let batch = LocalFileEventBatch()
        batch.append(events, policy: policy)
        guard !batch.isEmpty else { return }
        let apply = {
            self.handleFSEvents(batch, policy: policy, snapshot: snapshot, generation: generation)
        }
        // A synchronous change observer may request another reconciliation.
        if DispatchQueue.getSpecific(key: eventQueueKey) != nil { apply() }
        else { eventQueue.sync(execute: apply) }
    }

    private func handleFSEvents(_ pending: LocalFileEventBatch, policy: LocalFileCrawlPolicy,
                                snapshot: LocalFileSnapshot, generation: UInt64) {
        func isCurrent() -> Bool {
            state.withLock { $0.generation == generation && $0.snapshot === snapshot }
        }
        // For a broad, old replay, walk once in the background and replay
        // from the crawl's start ID. Never loop on a fresh build's own replay.
        guard let folders = pending.drain(entryCount: snapshot.entryCount) else {
            let next = state.withLock { current -> UInt64? in
                guard current.generation == generation, current.snapshot === snapshot else { return nil }
                current.generation &+= 1
                return current.generation
            }
            if let next { scheduleBuild(policy: policy, generation: next) }
            return
        }
        if (!policy.volumes.mounted.isEmpty || !policy.volumes.offline.isEmpty) && refreshVolumes(policy) { return }
        var canonical: [String: Bool] = [:]
        for (path, recursive) in folders {
            guard isCurrent() else { return }
            guard !policy.blocked(path) else { continue }
            let resolved = LocalFileCrawlPolicy.canonicalPath(path) ?? path
            guard !policy.blocked(resolved), policy.containsInScope(resolved), resolved == path || !policy.excludesEventPath(resolved) else { continue }
            canonical[resolved] = recursive || canonical[resolved] == true
        }
        var working = state.withLock { $0 }
        guard working.snapshot === snapshot, working.generation == generation else { return }
        let batch = GitignoreStack.Batch()
        var visited = Set<String>()
        var changed = false
        for (path, recursive) in LocalFileEventBatch.fold(canonical) where !visited.contains(path) {
            guard isCurrent() else { return }
            if syncSingleFolder(path, recursive: recursive, policy: policy, snapshot: snapshot,
                                batch: batch, state: &working, visited: &visited, isCurrent: isCurrent) {
                changed = true
            }
        }
        guard changed else { return }
        working.revision &+= 1
        working.status = .ready(itemCount: working.liveItemCount,
                                includesProtectedFolders: snapshot.includesProtectedFolders,
                                builtAt: snapshot.builtAt)
        guard publish(working, replacing: snapshot) else { return }
        onBuildStatusChanged?()
        onChanged?()
        if working.deltaCount >= compactionThreshold {
            scheduleBuild(policy: policy, generation: generation, compacting: snapshot)
        }
    }

    private func syncSingleFolder(_ rawPath: String, recursive: Bool, policy: LocalFileCrawlPolicy,
                                  snapshot: LocalFileSnapshot, batch: GitignoreStack.Batch, state s: inout State,
                                  visited: inout Set<String>, isCurrent: () -> Bool) -> Bool {
        var path = rawPath
        var forceWalk = recursive
        var rootRow: Int?
        var inherited: GitignoreStack
        while true {
            if let row = snapshot.findEntryIndex(forPath: path), !s.isDead(row) {
                rootRow = row
            }
            guard let stack = policy.allowedParentStack(for: path, isDirectory: true, batch: batch) else {
                let changed = rootRow != nil || s.overlayEntries[path] != nil || s.overlayChildren[path] != nil
                guard changed else { return false }
                if let rootRow { s.killSnapshotSubtree(rootRow, in: snapshot) }
                s.removeOverlaySubtree(path: path)
                return true
            }
            inherited = stack
            if policy.roots.contains(path) { break }
            // A package is searchable, but even an event inside it must not index its contents.
            if let entry = s.overlayEntries[path] {
                guard entry.isTraverseableDirectory else { return false }
                break
            }
            if let rootRow {
                guard snapshot.isTraverseableDirectory(at: rootRow) else { return false }
                break
            }
            let parent = State.parentPath(of: path)
            guard parent != path, policy.containsInScope(parent) else { return false }
            // Unknown or vanished paths only need a shallow parent diff.
            // Newly discovered branches are already descended below. Never
            // promote this to a recursive rescan of every unchanged sibling.
            path = parent
            forceWalk = false
            if visited.contains(path) { return false }
        }

        // Visit each folder once, passing the snapshot row and ignore rules down
        // the tree. Never diff a partially collected list of descendants.
        typealias Folder = (path: String, row: Int?, depth: Int, ignore: GitignoreStack)
        var pending: [Folder] = [(path, rootRow, Self.depthFromRoot(of: path, roots: policy.roots), inherited)]
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        var changed = false
        while let folder = pending.popLast() {
            guard isCurrent() else { return false }
            guard !policy.blocked(folder.path) else { continue }
            guard visited.insert(folder.path).inserted else { continue }
            guard let listed = LocalFileCrawler.listImmediateChildrenWithIgnoreStack(
                of: folder.path, policy: policy, parentIgnoreStack: folder.ignore, scratchBuffer: buffer, sorted: false
            ) else {
                if let row = folder.row {
                    s.killSnapshotSubtree(row, in: snapshot)
                    changed = true
                }
                if s.overlayEntries[folder.path] != nil || s.overlayChildren[folder.path] != nil {
                    s.removeOverlaySubtree(path: folder.path)
                    changed = true
                }
                continue
            }

            if policy.respectGitignore && folder.path == path {
                batch.stacks[folder.path] = listed.ignoreStack
            }
            var disk = Dictionary(listed.children.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            let depth = folder.depth + 1
            if let row = folder.row {
                for child in snapshot.childrenRange(of: row) where !s.isDead(child) {
                    let name = snapshot.nameString(at: child)
                    if policy.protection.keepFilesFromRemovedVolumes && policy.volumes.isOffline(LocalFileCrawler.joinPath(folder.path, name)) { continue }
                    if let item = disk[name], item.isSymlink == snapshot.isSymlink(at: child), item.isDirectory == snapshot.isDirectory(at: child),
                       item.isTraverseableDirectory == snapshot.isTraverseableDirectory(at: child) {
                        if !item.isTraverseableDirectory && item.mtime != snapshot.mtime[child] {
                            // Existing regular file or package was modified in place: move its fresh mtime to overlay.
                            s.markDeadSingle(child, rootCount: snapshot.rootCount)
                            changed = true
                        } else {
                            disk.removeValue(forKey: name)
                            if forceWalk && item.isTraverseableDirectory {
                                pending.append((LocalFileCrawler.joinPath(folder.path, name), child, depth, listed.ignoreStack))
                            }
                        }
                    } else {
                        s.killSnapshotSubtree(child, in: snapshot)
                        changed = true
                    }
                }
            }
            for name in s.overlayChildren[folder.path] ?? [] where disk[name] == nil {
                if policy.protection.keepFilesFromRemovedVolumes && policy.volumes.isOffline(LocalFileCrawler.joinPath(folder.path, name)) { continue }
                s.removeOverlaySubtree(path: LocalFileCrawler.joinPath(folder.path, name))
                changed = true
            }
            for (name, item) in disk {
                let childPath = LocalFileCrawler.joinPath(folder.path, name)
                let old = s.overlayEntries[childPath]
                if old?.isSymlink != item.isSymlink || old?.isDirectory != item.isDirectory || old?.isTraverseableDirectory != item.isTraverseableDirectory
                    || old?.mtime != item.mtime {
                    if old?.isTraverseableDirectory == true && !item.isTraverseableDirectory {
                        s.removeOverlaySubtree(path: childPath)
                    }
                    s.upsertOverlay(path: childPath, child: item, depth: depth, policy: policy)
                    changed = true
                }
                if item.isTraverseableDirectory && (forceWalk || old?.isTraverseableDirectory != true) {
                    pending.append((childPath, nil, depth, listed.ignoreStack))
                }
            }
        }
        return changed
    }

    private static func depthFromRoot(of path: String, roots: [String]) -> Int {
        guard let root = roots.first(where: { LocalFileCrawlPolicy.isAncestor($0, of: path) }) else { return 0 }
        if path == root { return 0 }
        let suffix = root == "/" ? path.dropFirst() : path.dropFirst(root.count + 1)
        return suffix.split(separator: "/").count
    }

    // MARK: - Sub-millisecond Synchronous Search

    public static func satisfiesRootSearchThreshold(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isDirectPath(trimmed) {
            return true
        }
        // Any non-ASCII character (e.g. Chinese / Japanese / Korean) is specific enough at 1+ character;
        // pure ASCII queries require >= 3 characters in root search just like Tinycast.
        if trimmed.utf8.contains(where: { $0 >= 0x80 }) {
            return true
        }
        return trimmed.count >= rootSearchMinimumASCIILength
    }

    /// Browse without a name query. Only preview paths the index is allowed to read.
    public func recentFiles(scopes: [URL], excluded: [String], allowProtectedFolders: Bool,
                            respectGitignore: Bool = true,
                            limit: Int, timeout: Duration, type: LauncherFileType) async -> [SearchResult] {
        guard limit > 0, !scopes.isEmpty, !Task.isCancelled else { return [] }
        let policy = LocalFileCrawlPolicy(
            scopes: scopes,
            excluded: excluded,
            allowProtectedFolders: allowProtectedFolders,
            respectGitignore: respectGitignore
        )
        guard !policy.roots.isEmpty else { return [] }
        let paths = await LauncherFileMetadataSearch().run(
            text: "", scopes: policy.roots.map { URL(filePath: $0, directoryHint: .isDirectory) },
            timeout: timeout, limit: max(400, limit), type: type, matchMode: .recentlyUsed
        )
        var seen = Set<String>()
        var recent: [SearchResult] = []
        for path in paths {
            guard !Task.isCancelled else { return [] }
            guard policy.isPathAllowed(path), seen.insert(path).inserted,
                  FileManager.default.fileExists(atPath: path) else { continue }
            recent.append(Self.fileResult(path))
            if recent.count == limit { break }
        }
        guard recent.isEmpty, !Task.isCancelled else { return recent }
        return recentlyModified(policy: policy, limit: limit, type: type)
    }

    private static func fileResult(_ path: String) -> SearchResult {
        SearchResult(source: .file, target: TargetRef(kind: "file", identifier: path),
                     title: (path as NSString).lastPathComponent,
                     subtitle: (State.parentPath(of: path) as NSString).abbreviatingWithTildeInPath,
                     actions: [.open, .revealInFinder], score: 1)
    }

    /// Spotlight may be disabled, or have no use dates. Keep only the newest matching entries
    /// from the live index and reconstruct their paths after ranking.
    func recentlyModified(policy: LocalFileCrawlPolicy, limit: Int, type: LauncherFileType) -> [SearchResult] {
        let captured = state.withLock { $0 }
        guard limit > 0, let snapshot = captured.snapshot,
              snapshot.configFingerprint == policy.configFingerprint else { return [] }
        var hits: [(date: UInt32, index: Int?, path: String?)] = []
        var extensions: [String: Bool] = [:]
        func consider(_ date: UInt32, folder: Bool, index: Int?, path: String?, name: @autoclosure () -> String) {
            if hits.count == limit, let last = hits.last, date <= last.date { return }
            if type != .all && !Self.matchesFileType(type, name: name(), isFolder: folder, extensionCache: &extensions) { return }
            let position = hits.firstIndex { $0.date < date } ?? hits.endIndex
            hits.insert((date, index, path), at: position)
            if hits.count > limit { hits.removeLast() }
        }
        for i in snapshot.rootCount..<snapshot.entryCount where !captured.isDead(i) {
            if i.isMultiple(of: 1024), Task.isCancelled { return [] }
            consider(snapshot.mtime[i], folder: snapshot.isTraverseableDirectory(at: i), index: i,
                     path: nil, name: snapshot.nameString(at: i))
        }
        for (path, entry) in captured.overlayEntries.entries {
            consider(entry.mtime, folder: entry.isTraverseableDirectory, index: nil, path: path, name: entry.name)
        }
        return hits.compactMap { hit in
            guard let path = hit.path ?? hit.index.map({ snapshot.fullPath(at: $0) }),
                  policy.isPathAllowed(path), FileManager.default.fileExists(atPath: path) else { return nil }
            return Self.fileResult(path)
        }
    }

    /// Fast, TTL-cached recent regular files for the expanded launcher empty state (zero Spotlight cost).
    /// Returns `nil` when the index snapshot is not yet ready so callers can stay non-blocking.
    public func cachedRecentlyModified(limit: Int, type: LauncherFileType = .file) -> [SearchResult]? {
        guard limit > 0 else { return [] }
        let captured = state.withLock { $0 }
        guard let snapshot = captured.snapshot, let policy = captured.policy else { return nil }

        guard snapshot.configFingerprint == policy.configFingerprint else { return nil }
        let (cached, refresh) = recentCache.withLock { cache -> (RecentCache?, Bool) in
            if cache.values[type]?.fingerprint != policy.configFingerprint { cache.values[type] = nil }
            let value = cache.values[type]
            if let value, value.snapshot == ObjectIdentifier(snapshot), value.generation == captured.generation,
               value.revision == captured.revision, value.limit >= limit,
               value.createdAt.duration(to: .now) < Self.recentCacheTTL {
                return (value, false)
            }
            return (value, cache.refreshing.insert(type).inserted)
        }
        if cached != nil || Thread.isMainThread {
            if refresh {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard let self else { return }
                    let next = Self.scanRecent(captured, snapshot: snapshot, policy: policy,
                                               limit: max(cached?.limit ?? 0, limit), type: type)
                    let changed = self.recentCache.withLock { cache in
                        cache.refreshing.remove(type)
                        guard cache.values[type]?.createdAt == cached?.createdAt else { return false }
                        cache.values[type] = next
                        return cached?.results != next.results
                    }
                    if changed { self.onChanged?() }
                }
            }
            return cached.map { Array($0.results.prefix(limit)) }
        }
        // Off-main callers can populate a cold entry synchronously.
        let initial = Self.scanRecent(captured, snapshot: snapshot, policy: policy, limit: limit, type: type)
        recentCache.withLock {
            $0.values[type] = initial
            if refresh { $0.refreshing.remove(type) }
        }
        return initial.results
    }

    private static func scanRecent(_ captured: State, snapshot: LocalFileSnapshot, policy: LocalFileCrawlPolicy,
                                   limit: Int, type: LauncherFileType) -> RecentCache {
        let scanLimit = max(limit * 3, 12)
        var hits: [(date: UInt32, index: Int?, path: String?)] = []
        hits.reserveCapacity(scanLimit + 1)
        var extensions: [String: Bool] = [:]

        func isNoiseFileName(_ name: String) -> Bool {
            if name.hasPrefix("~$") || name.hasPrefix(".~") { return true }
            let lower = name.lowercased()
            return lower.hasSuffix(".tmp") || lower.hasSuffix(".crdownload") || lower.hasSuffix(".download")
                || lower.hasSuffix(".part") || lower.hasSuffix(".lock") || lower.hasSuffix(".swp")
                || lower.hasSuffix(".ds_store")
        }

        func consider(_ date: UInt32, folder: Bool, index: Int?, path: String?, name: @autoclosure () -> String) {
            if date == 0 { return }
            if hits.count == scanLimit, let last = hits.last, date <= last.date { return }
            if type == .file && folder { return }
            let fileName = name()
            if isNoiseFileName(fileName) { return }
            if type != .all && !Self.matchesFileType(type, name: fileName, isFolder: folder, extensionCache: &extensions) { return }
            let position = hits.firstIndex { $0.date < date } ?? hits.endIndex
            hits.insert((date, index, path), at: position)
            if hits.count > scanLimit { hits.removeLast() }
        }

        for i in snapshot.rootCount..<snapshot.entryCount where !captured.isDead(i) {
            consider(snapshot.mtime[i], folder: snapshot.isTraverseableDirectory(at: i), index: i,
                     path: nil, name: snapshot.nameString(at: i))
        }
        for (path, entry) in captured.overlayEntries.entries {
            consider(entry.mtime, folder: entry.isTraverseableDirectory, index: nil, path: path, name: entry.name)
        }

        var results: [SearchResult] = []
        results.reserveCapacity(limit)
        var seen = Set<String>()
        for hit in hits {
            if results.count >= limit { break }
            guard let path = hit.path ?? hit.index.map({ snapshot.fullPath(at: $0) }),
                  seen.insert(path).inserted,
                  policy.isPathAllowed(path),
                  FileManager.default.fileExists(atPath: path) else { continue }
            results.append(Self.fileResult(path))
        }

        return RecentCache(fingerprint: snapshot.configFingerprint, generation: captured.generation,
                           revision: captured.revision, snapshot: ObjectIdentifier(snapshot),
                           type: type, limit: limit, createdAt: .now, results: results)
    }

    /// Pure in-memory / `mmap` lookup (~0.5–2ms). A cold cache or unindexed direct path needs asynchronous lookup.
    public func searchCached(
        _ rawQuery: String,
        limit: Int,
        type: LauncherFileType = .all,
        requireRootThreshold: Bool = false
    ) -> [SearchResult]? {
        guard limit > 0 else { return [] }
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if requireRootThreshold && !Self.satisfiesRootSearchThreshold(trimmed) {
            return []
        }

        let captured = state.withLock { $0 }
        guard let snapshot = captured.snapshot, let policy = captured.policy else { return nil }

        if Self.isDirectPath(trimmed) {
            let home = policy.homePath
            var path = trimmed.hasPrefix("~") ? home + trimmed.dropFirst() : trimmed
            while path.hasSuffix("/") && path != "/" { path.removeLast() }
            let directory: Bool
            if let entry = captured.overlayEntries[path] {
                directory = entry.isDirectory
            } else if let row = snapshot.findEntryIndex(forPath: path), !captured.isDead(row) {
                directory = snapshot.isDirectory(at: row)
            } else {
                // Even an authoritative snapshot skips mounts, symlinks and out-of-scope paths.
                // nil keeps the asynchronous provider enabled in LauncherModel.
                return nil
            }
            return Self.directResult(path, isDirectory: directory, type: type).map { [$0] } ?? []
        }

        let normalizedQuery = State.normalize(trimmed)
        let terms = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else {
            return []
        }

        // Require min 2 chars in dedicated file filter for pure ASCII unless direct path, matching LauncherFileSearch.
        if !requireRootThreshold
            && !trimmed.utf8.contains(where: { $0 >= 0x80 })
            && normalizedQuery.count < 2 {
            return []
        }

        let queryMask = LocalFileNameMask.compute(terms.joined())
        let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
        let policyMatchesSnapshot = snapshot.configFingerprint == policy.configFingerprint
        // Step 1: Score prepared Pinyin families and direct filename matches.
        // The hot rejection loop only touches masks and integer IDs.
        var extensionMatchCache: [String: Bool] = [:]
        let digitMask = queryMask & LocalFileNameMask.digits
        let table = captured.pinyin
        let familyIDs = table?.familyIDs ?? []
        var familyScores: [Double] = []
        var nameScores: [Int: Double] = [:]
        var hasMatches = false

        func directScore(_ id: Int) -> Double? {
            Self.directScore(foldedName: State.normalize(snapshot.nameString(forNameID: id)),
                             fullQuery: normalizedQuery, terms: terms)
        }

        if let table, digitMask == 0 {
            familyScores.reserveCapacity(table.families.count)
            for family in table.families {
                let id = family.representative
                var score = snapshot.nameMasks[id] & queryMask == queryMask ? directScore(id) : nil
                if score == nil, let pinyinQuery { score = family.pinyin.score(pinyinQuery) }
                familyScores.append(score ?? 0)
                if score != nil { hasMatches = true }
            }
        }
        // Keep scores sparse for ordinary filenames. A miss should not allocate
        // or zero one Double for every name in the home directory.
        for id in 0..<snapshot.uniqueNameCount {
            let mask = snapshot.nameMasks[id]
            let direct = mask & queryMask == queryMask
            guard direct || (digitMask != 0 && mask & digitMask == digitMask && pinyinQuery != nil) else { continue }
            let family = familyIDs.isEmpty ? -1 : Int(familyIDs[id])
            if family >= 0 && digitMask == 0 { continue }
            if direct, let score = directScore(id) {
                nameScores[id] = score
            } else if family >= 0, let table, let pinyinQuery {
                nameScores[id] = table.families[family].pinyin.score(pinyinQuery, variant: table.numbered[id])
            }
        }

        struct CandidateHit {
            let score: Double
            let tier: UInt8
            let isDirectory: Bool
            let mtime: UInt32
            let snapshotIndex: Int?
            let overlayPath: String?
            let overlayName: String?
        }

        func ranksAhead(_ lhs: CandidateHit, _ rhs: CandidateHit) -> Bool {
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.mtime != rhs.mtime { return lhs.mtime > rhs.mtime }
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory && !rhs.isDirectory }
            return (lhs.snapshotIndex ?? Int.max) < (rhs.snapshotIndex ?? Int.max)
        }

        let poolLimit = max(limit, min(max(limit * 4, 32), 64))
        var topHits: [CandidateHit] = []
        topHits.reserveCapacity(min(poolLimit + 1, 256))

        func consider(_ hit: CandidateHit) {
            if topHits.count == poolLimit, let worst = topHits.last, !ranksAhead(hit, worst) {
                return
            }
            var lo = 0
            var hi = topHits.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if ranksAhead(hit, topHits[mid]) {
                    hi = mid
                } else {
                    lo = mid + 1
                }
            }
            if lo < poolLimit {
                topHits.insert(hit, at: lo)
                if topHits.count > poolLimit {
                    topHits.removeLast()
                }
            }
        }

        // Step 2: Scan live snapshot entries whose `nameID` matched.
        if hasMatches || !nameScores.isEmpty {
            for idx in snapshot.rootCount..<snapshot.entryCount {
                let nid = snapshot.nameID(at: idx)
                let family = familyScores.isEmpty ? -1 : Int(familyIDs[nid])
                let score = family >= 0 ? familyScores[family] : (nameScores[nid] ?? 0)
                guard score > 0, !captured.isDead(idx) else { continue }
                let isDir = snapshot.isDirectory(at: idx)
                let isFolder = snapshot.isTraverseableDirectory(at: idx)
                if type == .file && isFolder || type == .folder && !isFolder { continue }
                if type != .all && type != .file && type != .folder {
                    let rawName = snapshot.nameString(forNameID: nid)
                    guard Self.matchesFileType(
                        type,
                        name: rawName,
                        isFolder: isFolder,
                        extensionCache: &extensionMatchCache
                    ) else { continue }
                }
                if !policyMatchesSnapshot {
                    let path = snapshot.fullPath(at: idx)
                    guard policy.isPathAllowed(path) else { continue }
                }
                consider(CandidateHit(
                    score: score,
                    tier: snapshot.tiers[idx],
                    isDirectory: isDir,
                    mtime: snapshot.mtime[idx],
                    snapshotIndex: idx,
                    overlayPath: nil,
                    overlayName: nil
                ))
            }
        }

        // Step 3: Scan live delta overlay entries.
        for (path, entry) in captured.overlayEntries.entries {
            let directPossible = (entry.mask & queryMask) == queryMask
            let direct = directPossible
                ? Self.directScore(foldedName: entry.normalizedName, fullQuery: normalizedQuery, terms: terms) : nil
            guard let score = direct ?? pinyinQuery.flatMap({ entry.pinyin?.score($0) }) else { continue }
            if type != .all {
                guard Self.matchesFileType(
                    type,
                    name: entry.name,
                    isFolder: entry.isTraverseableDirectory,
                    extensionCache: &extensionMatchCache
                ) else { continue }
            }
            if !policyMatchesSnapshot {
                guard policy.isPathAllowed(path) else { continue }
            }
            consider(CandidateHit(
                score: score,
                tier: entry.tier,
                isDirectory: entry.isDirectory,
                mtime: entry.mtime,
                snapshotIndex: nil,
                overlayPath: path,
                overlayName: entry.name
            ))
        }

        // Step 4: Reconstruct paths only for the bounded top-K pool, then re-rank with
        // recency, short-half-life frecency, and same-family version supersede rules.
        var candidates: [FileRankingCandidate] = []
        candidates.reserveCapacity(topHits.count)
        var seenPaths = Set<String>()

        for (order, hit) in topHits.enumerated() {
            let path: String
            let title: String
            if let idx = hit.snapshotIndex {
                path = snapshot.fullPath(at: idx)
                title = snapshot.nameString(at: idx)
            } else if let oPath = hit.overlayPath, let oName = hit.overlayName {
                path = oPath
                title = oName
            } else {
                continue
            }
            guard seenPaths.insert(path).inserted else { continue }
            candidates.append(FileRankingCandidate(
                path: path,
                fileName: title,
                baseScore: hit.score,
                tier: hit.tier,
                isDirectory: hit.isDirectory,
                mtime: TimeInterval(hit.mtime),
                stableOrder: order
            ))
        }

        let ranked = FileResultRanker.rank(
            candidates: candidates,
            query: trimmed,
            usageStore: usageStore,
            limit: limit
        )

        return ranked.map { entry in
            let path = entry.candidate.path
            let parentDir = (State.parentPath(of: path) as NSString).abbreviatingWithTildeInPath
            return SearchResult(
                source: .file,
                target: TargetRef(kind: "file", identifier: path),
                title: entry.candidate.fileName,
                subtitle: parentDir,
                actions: [.open, .revealInFinder],
                score: entry.finalScore
            )
        }
    }

    private static func directScore(foldedName: String, fullQuery: String, terms: [String]) -> Double? {
        if terms.count == 1 {
            let q = terms[0]
            if foldedName == q { return 1.0 }
            if foldedName.hasPrefix(q) { return 0.9 }
            if foldedName.contains(q) {
                let words = foldedName.split(whereSeparator: { " -_.".contains($0) })
                return words.contains(where: { $0.hasPrefix(q) }) ? 0.8 : 0.6
            }
        } else if terms.allSatisfy({ foldedName.contains($0) }) {
            if foldedName == fullQuery { return 1.0 }
            if foldedName.hasPrefix(fullQuery) { return 0.9 }
            if foldedName.hasPrefix(terms[0]) { return 0.85 }
            let words = foldedName.split(whereSeparator: { " -_.".contains($0) })
            if terms.allSatisfy({ term in words.contains(where: { $0.hasPrefix(term) }) }) {
                return 0.8
            }
            return 0.6
        }
        return nil
    }

    private static func matchesFileType(
        _ filter: LauncherFileType,
        name: String,
        isFolder: Bool,
        extensionCache: inout [String: Bool]
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .folder:
            return isFolder
        case .file:
            return !isFolder
        case .image, .video, .audio, .pdf:
            guard !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex else {
                return false
            }
            let ext = name[name.index(after: dot)...].lowercased()
            guard !ext.isEmpty else { return false }
            if let cached = extensionCache[ext] { return cached }
            let target: UTType = switch filter {
            case .image: .image
            case .video: .movie
            case .audio: .audio
            case .pdf: .pdf
            default: .item
            }
            let ok = UTType(filenameExtension: ext)?.conforms(to: target) == true
            extensionCache[ext] = ok
            return ok
        }
    }

    package static func isDirectPath(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/")
    }

    // Keep potentially blocking stat calls off Swift's cooperative executor, too.
    private static let pathQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()

    package static func resolveDirectPathQuery(_ trimmed: String, type: LauncherFileType) async -> SearchResult? {
        guard isDirectPath(trimmed), !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            pathQueue.addOperation {
                let expanded = (trimmed as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) else {
                    continuation.resume(returning: nil)
                    return
                }
                let path = URL(fileURLWithPath: expanded, isDirectory: isDir.boolValue).standardizedFileURL.path
                continuation.resume(returning: directResult(path, isDirectory: isDir.boolValue, type: type))
            }
        }
    }

    private static func directResult(_ path: String, isDirectory: Bool, type: LauncherFileType) -> SearchResult? {
        let title = (path as NSString).lastPathComponent
        var cache: [String: Bool] = [:]
        let isFolder = isDirectory && !LocalFileCrawlPolicy.isPackageName(title)
        guard matchesFileType(type, name: title, isFolder: isFolder, extensionCache: &cache) else { return nil }
        return fileResult(path)
    }
}
