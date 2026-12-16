import CoreServices
import Foundation

/// Real-time macOS `FSEvents` directory tree observer with `NoDefer` instant first-event delivery
/// and historical replay support (`since: eventID`) so zero filesystem changes are missed across crawls.
public final class LocalDirectoryWatcher: @unchecked Sendable {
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

    public init?(
        paths: [String],
        since eventID: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        latency: CFTimeInterval = 0.15,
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
            | kFSEventStreamCreateFlagNoDefer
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
