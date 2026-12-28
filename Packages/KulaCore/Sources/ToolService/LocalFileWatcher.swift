import CoreServices
import Foundation

/// Coalesced macOS directory tree observer with stream-level exclusions
/// and historical replay support (`since: eventID`) so zero filesystem changes are missed across crawls.
public final class LocalDirectoryWatcher: @unchecked Sendable {
    static let exclusionLimit = 8

    public struct Event: Sendable {
        public let path: String
        public let flags: FSEventStreamEventFlags

        @inline(__always)
        public func has(_ flag: Int) -> Bool {
            (flags & FSEventStreamEventFlags(flag)) != 0
        }
    }

    private final class CallbackBox: Sendable {
        let handler: @Sendable ([Event]) -> Void
        init(_ handler: @escaping @Sendable ([Event]) -> Void) {
            self.handler = handler
        }
    }

    private let stream: FSEventStreamRef
    let appliedExclusions: [String]

    public convenience init?(
        paths: [String],
        since eventID: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        latency: CFTimeInterval = 1.5,
        fileEvents: Bool = false,
        queue: DispatchQueue,
        handler: @escaping @Sendable ([Event]) -> Void
    ) {
        self.init(paths: paths, since: eventID, latency: latency, exclusionPaths: [],
                  fileEvents: fileEvents, queue: queue, handler: handler)
    }

    init?(
        paths: [String],
        since eventID: FSEventStreamEventId,
        latency: CFTimeInterval = 1.5,
        exclusionPaths: [String],
        fileEvents: Bool = false,
        queue: DispatchQueue,
        handler: @escaping @Sendable ([Event]) -> Void
    ) {
        let validPaths = paths.filter { !$0.isEmpty }
        guard !validPaths.isEmpty else { return nil }

        let retainedBox = Unmanaged.passRetained(CallbackBox(handler))
        var context = FSEventStreamContext(
            version: 0,
            info: retainedBox.toOpaque(),
            retain: nil,
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<CallbackBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        var createFlags =
            kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagWatchRoot
        if fileEvents {
            createFlags |= kFSEventStreamCreateFlagFileEvents
        }

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info,
                  let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] else {
                return
            }
            let count = min(numEvents, cfPaths.count)
            guard count > 0 else { return }
            var batch: [Event] = []
            batch.reserveCapacity(count)
            for idx in 0..<count {
                batch.append(Event(path: cfPaths[idx], flags: eventFlags[idx]))
            }
            Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue().handler(batch)
        }

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            validPaths as CFArray,
            eventID,
            latency,
            FSEventStreamCreateFlags(createFlags)
        ) else {
            retainedBox.release()
            return nil
        }

        self.stream = created
        // Exclusions are best effort. The index also checks every delivered path.
        let paths = Array(exclusionPaths.prefix(Self.exclusionLimit))
        if !paths.isEmpty, FSEventStreamSetExclusionPaths(created, paths as CFArray) {
            appliedExclusions = paths
        } else {
            appliedExclusions = []
        }
        FSEventStreamSetDispatchQueue(created, queue)
        if !FSEventStreamStart(created) {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// A watcher owns one accumulator, confined to its serial delivery queue.
/// A replaced stream can never contribute work to its successor's batch.
final class LocalFileEventBatch: @unchecked Sendable {
    private var folders: [String: Bool] = [:]
    private let installed = ContinuousClock.now
    private var replayingCache: Bool
    private var includesHistory = false
    private var needsRebuild = false
    var isEmpty: Bool { folders.isEmpty && !needsRebuild }

    init(replayingCache: Bool = false) {
        self.replayingCache = replayingCache
    }

    func append(_ events: [LocalDirectoryWatcher.Event], policy: LocalFileCrawlPolicy) {
        guard !needsRebuild else { return }
        for event in events {
            if event.has(kFSEventStreamEventFlagHistoryDone) {
                replayingCache = false
                continue
            }
            guard !policy.excludesEventPath(event.path) else { continue }
            if replayingCache { includesHistory = true }
            if event.has(kFSEventStreamEventFlagRootChanged) || event.has(kFSEventStreamEventFlagEventIdsWrapped) {
                needsRebuild = true
                return
            }
            var path = event.path
            while path != "/" && path.hasSuffix("/") { path.removeLast() }
            if folders[path] != true {
                folders[path] = event.has(kFSEventStreamEventFlagMustScanSubDirs)
                    || event.has(kFSEventStreamEventFlagKernelDropped)
                    || event.has(kFSEventStreamEventFlagUserDropped)
            }
        }
    }

    /// nil requests a fresh snapshot. Estimate breadth only after pruning.
    /// Give new builds a cooldown so their own replay cannot trigger a loop.
    func drain(entryCount: Int) -> [(path: String, recursive: Bool)]? {
        defer {
            folders.removeAll()
            needsRebuild = false
            includesHistory = false
        }
        guard !needsRebuild else { return nil }
        let plan = Self.fold(folders)
        if (includesHistory || installed.duration(to: .now) >= .seconds(300)),
           plan.count > max(512, entryCount / 64) { return nil }
        return plan
    }

    /// Sort with a trailing separator so "a-backup" cannot split "a" from "a/b".
    /// Only recursive entries cover existing children of the same directory.
    static func fold(_ folders: [String: Bool]) -> [(path: String, recursive: Bool)] {
        var result: [(String, Bool)] = []
        var covered: String?
        let ordered = folders.keys.map { $0 == "/" ? "/" : $0 + "/" }.sorted()
        for prefix in ordered {
            if let covered, prefix.hasPrefix(covered) { continue }
            let path = prefix == "/" ? prefix : String(prefix.dropLast())
            let recursive = folders[path] == true
            result.append((path, recursive))
            if recursive { covered = prefix }
        }
        return result
    }
}
