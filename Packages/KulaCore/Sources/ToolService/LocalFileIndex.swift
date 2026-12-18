import Contracts
import CoreServices
import Foundation
import os
import UniformTypeIdentifiers

/// Memory-mapped local file index with live `FSEvents` delta overlay for sub-millisecond synchronous search.
public final class LocalFileIndex: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case idle
        case indexing
        case ready(itemCount: Int, includesProtectedFolders: Bool, builtAt: Date)
    }

    private struct OverlayEntry: Sendable {
        let name: String
        let normalizedName: String
        let mask: UInt64
        let mtime: UInt32
        let tier: UInt8
        let isDirectory: Bool
        let isTraverseableDirectory: Bool
    }

    private struct State: Sendable {
        var snapshot: LocalFileSnapshot?
        var policy: LocalFileCrawlPolicy?
        var deadBits: [UInt64] = []
        var deadCount: Int = 0
        var overlayEntries: [String: OverlayEntry] = [:]
        var overlayChildren: [String: Set<String>] = [:]
        var status: Status = .idle
        var generation: UInt64 = 0

        @inline(__always)
        func isDead(_ index: Int) -> Bool {
            let word = index >> 6
            guard word < deadBits.count else { return true }
            return (deadBits[word] & (1 << UInt64(index & 63))) != 0
        }

        mutating func markDeadSingle(_ index: Int, rootCount: Int) {
            let word = index >> 6
            guard word < deadBits.count else { return }
            let bit: UInt64 = 1 << UInt64(index & 63)
            if (deadBits[word] & bit) == 0 {
                deadBits[word] |= bit
                if index >= rootCount { deadCount += 1 }
            }
        }

        mutating func killSnapshotSubtree(_ rootIndex: Int, in snapshot: LocalFileSnapshot) {
            var stack = [rootIndex]
            while let current = stack.popLast() {
                markDeadSingle(current, rootCount: snapshot.rootCount)
                if snapshot.isTraverseableDirectory(at: current) {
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
                mask: LocalFileNameMask.compute(child.name),
                mtime: child.mtime,
                tier: policy.priorityTier(for: path, depth: depth),
                isDirectory: child.isDirectory,
                isTraverseableDirectory: child.isTraverseableDirectory
            )
            overlayEntries[path] = entry
            let parent = Self.parentPath(of: path)
            overlayChildren[parent, default: []].insert(child.name)
        }

        mutating func removeOverlaySubtree(path: String) {
            if let removed = overlayEntries.removeValue(forKey: path) {
                let parent = Self.parentPath(of: path)
                overlayChildren[parent]?.remove(removed.name)
                if overlayChildren[parent]?.isEmpty == true {
                    overlayChildren.removeValue(forKey: parent)
                }
            }
            let prefix = path == "/" ? "/" : path + "/"
            let descendantKeys = overlayEntries.keys.filter { $0.hasPrefix(prefix) }
            for key in descendantKeys {
                overlayEntries.removeValue(forKey: key)
            }
            let childMapKeys = overlayChildren.keys.filter { $0 == path || $0.hasPrefix(prefix) }
            for key in childMapKeys {
                overlayChildren.removeValue(forKey: key)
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

    private static let compactionThreshold = 25_000
    public static let rootSearchMinimumASCIILength = 3

    private let cacheDirectory: URL?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let watcherLock = NSLock()
    private var watcher: LocalDirectoryWatcher?
    private var buildTask: Task<Void, Never>?
    private var compactionScheduled = false
    private let eventQueue = DispatchQueue(label: "com.asky.local-file-index.events", qos: .userInitiated)
    private let changeHandler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    public var onChanged: (@Sendable () -> Void)? {
        get { changeHandler.withLock { $0 } }
        set { changeHandler.withLock { $0 = newValue } }
    }

    public init(cacheDirectory: URL?) {
        self.cacheDirectory = cacheDirectory
    }

    deinit {
        buildTask?.cancel()
    }

    private var snapshotURL: URL? {
        cacheDirectory?.appendingPathComponent(LocalFileSnapshot.fileName)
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
                          respectGitignore: Bool = true) {
        let newPolicy = LocalFileCrawlPolicy(
            scopes: scopes,
            excluded: excluded,
            allowProtectedFolders: allowProtectedFolders,
            respectGitignore: respectGitignore
        )
        let shouldStart: (needed: Bool, generation: UInt64, tryDiskCache: Bool) = state.withLock { s in
            if s.policy == newPolicy, (s.snapshot != nil || s.status == .indexing) {
                return (false, s.generation, false)
            }
            s.generation &+= 1
            let rootsChanged = s.policy?.roots != newPolicy.roots
            s.policy = newPolicy
            if newPolicy.roots.isEmpty {
                s.snapshot = nil
                s.deadBits = []
                s.deadCount = 0
                s.overlayEntries = [:]
                s.overlayChildren = [:]
                s.status = .ready(itemCount: 0, includesProtectedFolders: allowProtectedFolders, builtAt: Date())
                return (false, s.generation, false)
            }
            if rootsChanged {
                s.snapshot = nil
                s.deadBits = []
                s.deadCount = 0
                s.overlayEntries = [:]
                s.overlayChildren = [:]
            }
            return (true, s.generation, s.snapshot == nil)
        }

        if newPolicy.roots.isEmpty {
            stopWatcherAndBuild()
            onChanged?()
            return
        }
        guard shouldStart.needed else { return }

        // Fast startup path: map existing disk snapshot in < 1ms if its configuration fingerprint matches,
        // then replay FSEvents from snapshot.eventID so anything modified while Asky was closed lands immediately.
        if shouldStart.tryDiskCache,
           let url = snapshotURL,
           let cached = LocalFileSnapshot(contentsOf: url),
           cached.configFingerprint == newPolicy.configFingerprint {
            installSnapshot(cached, policy: newPolicy, generation: shouldStart.generation)
            return
        }

        scheduleBuild(policy: newPolicy, generation: shouldStart.generation, delay: .zero)
    }

    /// Forces an immediate full crawl and atomic snapshot swap while keeping the existing snapshot searchable.
    public func rebuild() {
        let info: (policy: LocalFileCrawlPolicy, generation: UInt64)? = state.withLock { s in
            guard let policy = s.policy, !policy.roots.isEmpty else { return nil }
            s.generation &+= 1
            return (policy, s.generation)
        }
        guard let info else { return }
        scheduleBuild(policy: info.policy, generation: info.generation, delay: .zero)
    }

    private func stopWatcherAndBuild() {
        watcherLock.lock()
        watcher = nil
        buildTask?.cancel()
        buildTask = nil
        compactionScheduled = false
        watcherLock.unlock()
    }

    private func scheduleBuild(policy: LocalFileCrawlPolicy, generation: UInt64, delay: Duration) {
        watcherLock.lock()
        buildTask?.cancel()
        state.withLock { s in
            if s.generation == generation, s.snapshot == nil {
                s.status = .indexing
            }
        }
        let targetURL = snapshotURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("asky-ephemeral-\(UUID().uuidString).bin")
        let isEphemeral = snapshotURL == nil

        buildTask = Task.detached(priority: .utility) { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard let self, !Task.isCancelled else { return }
            let stillCurrent = self.state.withLock { $0.generation == generation }
            guard stillCurrent else { return }

            let built = LocalFileCrawler.buildSnapshotFile(policy: policy, outputURL: targetURL)
            defer {
                if isEphemeral { try? FileManager.default.removeItem(at: targetURL) }
            }
            guard built, !Task.isCancelled,
                  let mapped = LocalFileSnapshot(contentsOf: targetURL) else {
                return
            }
            self.installSnapshot(mapped, policy: policy, generation: generation)
        }
        watcherLock.unlock()
    }

    private func installSnapshot(_ snapshot: LocalFileSnapshot, policy: LocalFileCrawlPolicy, generation: UInt64) {
        let installed = state.withLock { s -> Bool in
            guard s.generation == generation else { return false }
            let words = (snapshot.entryCount + 63) / 64
            s.snapshot = snapshot
            s.policy = policy
            s.deadBits = [UInt64](repeating: 0, count: words)
            s.deadCount = 0
            s.overlayEntries = [:]
            s.overlayChildren = [:]
            s.status = .ready(
                itemCount: max(0, snapshot.entryCount - snapshot.rootCount),
                includesProtectedFolders: snapshot.includesProtectedFolders,
                builtAt: snapshot.builtAt
            )
            return true
        }
        guard installed else { return }

        watcherLock.lock()
        guard state.withLock({ $0.generation == generation }) else {
            watcherLock.unlock()
            return
        }
        compactionScheduled = false
        watcher = LocalDirectoryWatcher(
            paths: snapshot.roots,
            since: snapshot.eventID,
            latency: 0.15,
            queue: eventQueue
        ) { [weak self] events in
            self?.handleFSEvents(events)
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
        handleFSEvents(events)
    }

    private func handleFSEvents(_ events: [LocalDirectoryWatcher.Event]) {
        let context: (snapshot: LocalFileSnapshot, policy: LocalFileCrawlPolicy, generation: UInt64)? = state.withLock { s in
            guard let snap = s.snapshot, let pol = s.policy else { return nil }
            return (snap, pol, s.generation)
        }
        guard let context else { return }

        var foldersToSync: [String: Bool] = [:]
        for ev in events where !ev.has(kFSEventStreamEventFlagHistoryDone) {
            if ev.has(kFSEventStreamEventFlagRootChanged) || ev.has(kFSEventStreamEventFlagEventIdsWrapped) {
                rebuild()
                return
            }
            var cleaned = ev.path
            if cleaned.count > 1 && cleaned.hasSuffix("/") {
                cleaned.removeLast()
            }
            if let canonical = LocalFileCrawlPolicy.canonicalPath(cleaned) {
                cleaned = canonical
            }
            let recursive = ev.has(kFSEventStreamEventFlagMustScanSubDirs)
            foldersToSync[cleaned] = (foldersToSync[cleaned] ?? false) || recursive
        }
        guard !foldersToSync.isEmpty else { return }

        // Process shallower paths first so newly created parent folders land before child notifications.
        let sortedFolders = foldersToSync.sorted { lhs, rhs in
            let lDepth = lhs.key.utf8.filter { $0 == 0x2F }.count
            let rDepth = rhs.key.utf8.filter { $0 == 0x2F }.count
            if lDepth != rDepth { return lDepth < rDepth }
            return lhs.key < rhs.key
        }

        var didMutate = false
        var shouldCompact = false

        for (folderPath, isRecursive) in sortedFolders {
            if syncSingleFolder(folderPath, recursive: isRecursive, policy: context.policy) {
                didMutate = true
            }
        }

        if didMutate {
            shouldCompact = state.withLock { s -> Bool in
                if let snap = s.snapshot {
                    s.status = .ready(
                        itemCount: s.liveItemCount,
                        includesProtectedFolders: snap.includesProtectedFolders,
                        builtAt: snap.builtAt
                    )
                }
                return s.deltaCount >= Self.compactionThreshold
            }
            onChanged?()
        }

        if shouldCompact {
            watcherLock.lock()
            let alreadyScheduled = compactionScheduled
            if !alreadyScheduled { compactionScheduled = true }
            watcherLock.unlock()
            if !alreadyScheduled {
                scheduleBuild(policy: context.policy, generation: context.generation, delay: .seconds(2))
            }
        }
    }

    private func syncSingleFolder(_ rawPath: String, recursive: Bool, policy: LocalFileCrawlPolicy) -> Bool {
        guard policy.containsInScope(rawPath) else { return false }

        // If this path itself is excluded (e.g. a newly created `node_modules` or `.git`), purge any live entries under it.
        if !policy.isPathAllowed(rawPath) {
            return state.withLock { s in
                guard let snapshot = s.snapshot else { return false }
                var changed = false
                if let idx = snapshot.findDirectoryIndex(forPath: rawPath), !s.isDead(idx) {
                    s.killSnapshotSubtree(idx, in: snapshot)
                    changed = true
                }
                if s.overlayEntries[rawPath] != nil || s.overlayChildren[rawPath] != nil {
                    s.removeOverlaySubtree(path: rawPath)
                    changed = true
                }
                return changed
            }
        }

        // Walk up to the nearest already-known ancestor if an intermediate folder was just created in the same burst.
        var candidatePath = rawPath
        var needsRecursiveWalk = recursive
        while true {
            let probePath = candidatePath
            // A package is searchable as a directory but its contents must never enter
            // the overlay, even when FSEvents reports an internal folder directly.
            let traversable = state.withLock { s -> Bool? in
                guard let snapshot = s.snapshot else { return false }
                if policy.roots.contains(probePath) { return true }
                if let over = s.overlayEntries[probePath] { return over.isTraverseableDirectory }
                if let idx = snapshot.findDirectoryIndex(forPath: probePath), !s.isDead(idx) {
                    return snapshot.isTraverseableDirectory(at: idx)
                }
                return nil
            }
            if let traversable {
                guard traversable else { return false }
                break
            }
            let parent = State.parentPath(of: probePath)
            if parent == probePath || !policy.containsInScope(parent) { break }
            candidatePath = parent
            needsRecursiveWalk = true
        }
        let targetPath = candidatePath
        let forceSubtreeWalk = needsRecursiveWalk

        let diskChildren = LocalFileCrawler.listImmediateChildren(of: targetPath, policy: policy)
        let targetDepth = Self.depthFromRoot(of: targetPath, roots: policy.roots)

        // Folder vanished or became unreadable: kill it and its entire subtree.
        guard let diskChildren else {
            return state.withLock { s in
                guard let snapshot = s.snapshot else { return false }
                var changed = false
                if let idx = snapshot.findDirectoryIndex(forPath: targetPath), !s.isDead(idx) {
                    s.killSnapshotSubtree(idx, in: snapshot)
                    changed = true
                }
                if s.overlayEntries[targetPath] != nil || s.overlayChildren[targetPath] != nil {
                    s.removeOverlaySubtree(path: targetPath)
                    changed = true
                }
                return changed
            }
        }

        // Compute new subfolders to walk outside the lock so disk I/O never holds `state` lock.
        let diskByName = Dictionary(uniqueKeysWithValues: diskChildren.map { ($0.name, $0) })

        let (changedImmediate, foldersToWalk) = state.withLock { s -> (Bool, [String]) in
            guard let snapshot = s.snapshot else { return (false, []) }
            var mutated = false
            var pendingFolders: [String] = []

            let baseDirIdx: Int? = {
                guard s.overlayEntries[targetPath] == nil,
                      let idx = snapshot.findDirectoryIndex(forPath: targetPath),
                      !s.isDead(idx) else { return nil }
                return idx
            }()

            var aliveSnapshotNames = Set<String>()
            if let baseDirIdx {
                for row in snapshot.childrenRange(of: baseDirIdx) where !s.isDead(row) {
                    let rowName = snapshot.nameString(at: row)
                    if let onDisk = diskByName[rowName],
                       onDisk.isDirectory == snapshot.isDirectory(at: row),
                       onDisk.isTraverseableDirectory == snapshot.isTraverseableDirectory(at: row) {
                        aliveSnapshotNames.insert(rowName)
                        if forceSubtreeWalk && onDisk.isTraverseableDirectory {
                            pendingFolders.append(LocalFileCrawler.joinPath(targetPath, rowName))
                        }
                    } else {
                        // Deleted or replaced with a different file/folder kind.
                        s.killSnapshotSubtree(row, in: snapshot)
                        s.removeOverlaySubtree(path: LocalFileCrawler.joinPath(targetPath, rowName))
                        mutated = true
                    }
                }
            }

            let existingOverlayNames = s.overlayChildren[targetPath] ?? []
            for oldName in existingOverlayNames where diskByName[oldName] == nil {
                s.removeOverlaySubtree(path: LocalFileCrawler.joinPath(targetPath, oldName))
                mutated = true
            }

            for child in diskChildren where !aliveSnapshotNames.contains(child.name) {
                let childPath = LocalFileCrawler.joinPath(targetPath, child.name)
                let previous = s.overlayEntries[childPath]
                if let previous {
                    if previous.isDirectory != child.isDirectory
                        || previous.isTraverseableDirectory != child.isTraverseableDirectory
                        || previous.mtime != child.mtime {
                        if previous.isDirectory && !child.isDirectory {
                            s.removeOverlaySubtree(path: childPath)
                        }
                        s.upsertOverlay(path: childPath, child: child, depth: targetDepth + 1, policy: policy)
                        mutated = true
                    }
                    if forceSubtreeWalk && child.isTraverseableDirectory {
                        pendingFolders.append(childPath)
                    }
                } else {
                    s.upsertOverlay(path: childPath, child: child, depth: targetDepth + 1, policy: policy)
                    mutated = true
                    if child.isTraverseableDirectory {
                        pendingFolders.append(childPath)
                    }
                }
            }
            return (mutated, pendingFolders)
        }

        var walkedChanged = false
        for subfolder in foldersToWalk {
            let subDepth = Self.depthFromRoot(of: subfolder, roots: policy.roots)
            let descendants = LocalFileCrawler.walkSubtree(under: subfolder, startingDepth: subDepth, policy: policy)
            if forceSubtreeWalk {
                // On a forced recursive rescan, reconcile overlay entries beneath `subfolder`.
                let foundPaths = Set(descendants.map(\.path))
                let prefix = subfolder == "/" ? "/" : subfolder + "/"
                let purged = state.withLock { s -> Bool in
                    var localChanged = false
                    if let snapshot = s.snapshot,
                       let subIdx = snapshot.findDirectoryIndex(forPath: subfolder),
                       !s.isDead(subIdx) {
                        for row in snapshot.childrenRange(of: subIdx) where !s.isDead(row) {
                            let rowPath = snapshot.fullPath(at: row)
                            if !foundPaths.contains(rowPath) {
                                s.killSnapshotSubtree(row, in: snapshot)
                                localChanged = true
                            }
                        }
                    }
                    let staleKeys = s.overlayEntries.keys.filter { $0.hasPrefix(prefix) && !foundPaths.contains($0) }
                    for k in staleKeys {
                        s.removeOverlaySubtree(path: k)
                        localChanged = true
                    }
                    return localChanged
                }
                if purged { walkedChanged = true }
            }
            if !descendants.isEmpty {
                let inserted = state.withLock { s -> Bool in
                    var localChanged = false
                    for item in descendants {
                        if let snapshot = s.snapshot,
                           let parentIdx = snapshot.findDirectoryIndex(forPath: State.parentPath(of: item.path)),
                           !s.isDead(parentIdx) {
                            let alreadyInSnapshot = snapshot.childrenRange(of: parentIdx).contains { row in
                                !s.isDead(row)
                                    && snapshot.nameString(at: row) == item.child.name
                                    && snapshot.isDirectory(at: row) == item.child.isDirectory
                            }
                            if alreadyInSnapshot { continue }
                        }
                        if s.overlayEntries[item.path]?.mtime != item.child.mtime
                            || s.overlayEntries[item.path]?.isDirectory != item.child.isDirectory {
                            s.upsertOverlay(path: item.path, child: item.child, depth: item.depth, policy: policy)
                            localChanged = true
                        }
                    }
                    return localChanged
                }
                if inserted { walkedChanged = true }
            }
        }

        return changedImmediate || walkedChanged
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
        if trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/") {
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
            recent.append(Self.recentResult(path))
            if recent.count == limit { break }
        }
        guard recent.isEmpty, !Task.isCancelled else { return recent }
        return recentlyModified(policy: policy, limit: limit, type: type)
    }

    private static func recentResult(_ path: String) -> SearchResult {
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
        for (path, entry) in captured.overlayEntries {
            consider(entry.mtime, folder: entry.isTraverseableDirectory, index: nil, path: path, name: entry.name)
        }
        return hits.compactMap { hit in
            guard let path = hit.path ?? hit.index.map({ snapshot.fullPath(at: $0) }),
                  policy.isPathAllowed(path), FileManager.default.fileExists(atPath: path) else { return nil }
            return Self.recentResult(path)
        }
    }

    /// Pure in-memory / `mmap` lookup (~0.5–2ms). Returns `nil` only before the first snapshot is ready.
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

        // Direct path navigation (`~/orca` or `/Users/...`).
        if let directHit = Self.resolveDirectPathQuery(trimmed, type: type) {
            let snapshotReady = state.withLock { $0.snapshot != nil }
            if !snapshotReady { return [directHit] }
        }

        let captured = state.withLock { s -> (
            snapshot: LocalFileSnapshot,
            policy: LocalFileCrawlPolicy,
            deadBits: [UInt64],
            overlayEntries: [String: OverlayEntry]
        )? in
            guard let snap = s.snapshot, let pol = s.policy else { return nil }
            return (snap, pol, s.deadBits, s.overlayEntries)
        }
        guard let captured else { return nil }

        let directHit = Self.resolveDirectPathQuery(trimmed, type: type)
        let normalizedQuery = State.normalize(trimmed)
        let terms = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else {
            return directHit.map { [$0] } ?? []
        }

        // Require min 2 chars in dedicated file filter for pure ASCII unless direct path, matching LauncherFileSearch.
        if !requireRootThreshold
            && directHit == nil
            && !trimmed.utf8.contains(where: { $0 >= 0x80 })
            && normalizedQuery.count < 2 {
            return []
        }

        let queryMask = LocalFileNameMask.compute(terms.joined())
        let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)
        let snapshot = captured.snapshot
        let policyMatchesSnapshot = snapshot.configFingerprint == captured.policy.configFingerprint
        let deadBits = captured.deadBits

        @inline(__always)
        func isDead(_ index: Int) -> Bool {
            let word = index >> 6
            guard word < deadBits.count else { return true }
            return (deadBits[word] & (1 << UInt64(index & 63))) != 0
        }

        // Step 1: Score unique filenames once (~20k-40k deduplicated names, bitmask skips >98% in 1 cycle).
        var matchedNameScores: [Int: Double] = [:]
        matchedNameScores.reserveCapacity(128)
        var extensionMatchCache: [String: Bool] = [:]

        for nid in 0..<snapshot.uniqueNameCount {
            let mask = snapshot.nameMasks[nid]
            let directPossible = (mask & queryMask) == queryMask
            let pinyinPossible = pinyinQuery != nil && (mask & LocalFileNameMask.nonASCIIBit) != 0
            guard directPossible || pinyinPossible else { continue }

            let rawName = snapshot.nameString(forNameID: nid)
            let foldedName = State.normalize(rawName)
            if let s = Self.scoreName(
                rawName: rawName,
                foldedName: foldedName,
                fullQuery: normalizedQuery,
                terms: terms,
                directPossible: directPossible,
                pinyinQuery: pinyinPossible ? pinyinQuery : nil
            ) {
                matchedNameScores[nid] = s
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
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory && !rhs.isDirectory }
            if lhs.mtime != rhs.mtime { return lhs.mtime > rhs.mtime }
            return (lhs.snapshotIndex ?? Int.max) < (rhs.snapshotIndex ?? Int.max)
        }

        var topHits: [CandidateHit] = []
        topHits.reserveCapacity(min(limit + 1, 256))

        func consider(_ hit: CandidateHit) {
            if topHits.count == limit, let worst = topHits.last, !ranksAhead(hit, worst) {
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
            if lo < limit {
                topHits.insert(hit, at: lo)
                if topHits.count > limit {
                    topHits.removeLast()
                }
            }
        }

        // Step 2: Scan live snapshot entries whose `nameID` matched.
        if !matchedNameScores.isEmpty {
            for idx in snapshot.rootCount..<snapshot.entryCount {
                let nid = snapshot.nameID(at: idx)
                guard let score = matchedNameScores[nid], !isDead(idx) else { continue }
                let isDir = snapshot.isDirectory(at: idx)
                let isFolder = snapshot.isTraverseableDirectory(at: idx)
                if type != .all {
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
                    guard captured.policy.isPathAllowed(path) else { continue }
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
        for (path, entry) in captured.overlayEntries {
            let directPossible = (entry.mask & queryMask) == queryMask
            let pinyinPossible = pinyinQuery != nil && (entry.mask & LocalFileNameMask.nonASCIIBit) != 0
            guard directPossible || pinyinPossible else { continue }
            if type != .all {
                guard Self.matchesFileType(
                    type,
                    name: entry.name,
                    isFolder: entry.isTraverseableDirectory,
                    extensionCache: &extensionMatchCache
                ) else { continue }
            }
            guard let score = Self.scoreName(
                rawName: entry.name,
                foldedName: entry.normalizedName,
                fullQuery: normalizedQuery,
                terms: terms,
                directPossible: directPossible,
                pinyinQuery: pinyinPossible ? pinyinQuery : nil
            ) else { continue }
            if !policyMatchesSnapshot {
                guard captured.policy.isPathAllowed(path) else { continue }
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

        // Step 4: Reconstruct paths only for the winning `limit` hits.
        var results: [SearchResult] = []
        results.reserveCapacity(topHits.count + 1)
        var seenPaths = Set<String>()

        if let directHit {
            seenPaths.insert(directHit.target.identifier)
            results.append(directHit)
        }

        for hit in topHits {
            if results.count >= limit { break }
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
            let parentDir = (State.parentPath(of: path) as NSString).abbreviatingWithTildeInPath
            results.append(SearchResult(
                source: .file,
                target: TargetRef(kind: "file", identifier: path),
                title: title,
                subtitle: parentDir,
                actions: [.open, .revealInFinder],
                score: hit.score
            ))
        }

        return results
    }

    private static func scoreName(
        rawName: String,
        foldedName: String,
        fullQuery: String,
        terms: [String],
        directPossible: Bool,
        pinyinQuery: [UInt8]?
    ) -> Double? {
        if directPossible {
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
        }
        if let pinyinQuery, let candidate = PinyinCandidate(rawName),
           let pScore = PinyinMatcher.score(queryBytes: pinyinQuery, in: candidate) {
            return min(0.88, pScore * 0.9)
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

    private static func resolveDirectPathQuery(_ trimmed: String, type: LauncherFileType) -> SearchResult? {
        guard trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/") else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) else { return nil }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        var cache: [String: Bool] = [:]
        let isFolder = isDir.boolValue && !LocalFileCrawlPolicy.isPackageName(url.lastPathComponent)
        guard matchesFileType(type, name: url.lastPathComponent, isFolder: isFolder, extensionCache: &cache) else {
            return nil
        }
        let title = url.path == "/" ? "/" : url.lastPathComponent
        let subtitle = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return SearchResult(
            source: .file,
            target: TargetRef(kind: "file", identifier: url.path),
            title: title,
            subtitle: subtitle,
            actions: [.open, .revealInFinder],
            score: 1.0
        )
    }
}
