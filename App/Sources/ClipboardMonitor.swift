import AppKit
import CryptoKit
import LocalStore
import Observation
import ToolService

/// Submissions happen on the main actor in pasteboard/event order. Chaining the workers
/// keeps writes serialized even while a thumbnail is being prepared or a guard suspends.
@MainActor
enum ClipboardWrites {
    private static var tail: Task<Void, Never>?
    private(set) static var clearEpoch: UInt64 = 0

    @discardableResult
    static func enqueue(_ operation: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task.detached(priority: .utility) {
            await previous?.value
            await operation()
        }
        tail = task
        return task
    }

    static func finishPending() async { await tail?.value }

    static func clear(_ store: ClipboardStore) async throws {
        clearEpoch &+= 1
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            enqueue {
                continuation.resume(with: Result { ClipboardAccess.removeFiles(try store.clearAll()) })
            }
        }
    }

    // The Settings clear action already performed its synchronous database transaction.
    static func finishExternalClear(_ paths: [String]) {
        clearEpoch &+= 1
        enqueue { ClipboardAccess.removeFiles(paths) }
    }
}

/// Watches `NSPasteboard.changeCount` (cheap integer poll) and records text, images and original file references.
/// Skips concealed or transient content, password managers and user-excluded apps.
@MainActor
final class ClipboardMonitor {
    nonisolated static let maxImageBytes = 20 * 1024 * 1024
    nonisolated static let maxTextBytes = 4 * 1024 * 1024

    private let app: AppModel
    private var timer: Timer?
    private var ocrBackfillTask: Task<Void, Never>?
    private var pendingWrites: [UUID: Task<Void, Never>] = [:]
    private var lastCleanup = Date.distantPast
    private let pasteboard: NSPasteboard
    private var lastChange: Int
    private var lastActivity = Date()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var session: UUID?
    private var recording = false
    enum PauseReason { case lock, display, system }
    private var pauses: Set<PauseReason> = []
    var pollingInterval: TimeInterval? { timer?.timeInterval }

    init(app: AppModel, pasteboard: NSPasteboard = .general) {
        self.app = app
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    isolated deinit { stop() }

    func start() {
        guard session == nil else { return }
        session = UUID()
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        observe(distributed, .init("com.apple.screenIsLocked")) { $0.pause(.lock) }
        observe(distributed, .init("com.apple.screenIsUnlocked")) { $0.resume(.lock) }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.pause(.display) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.resume(.display) }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.pause(.system) }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.resume(.system) }
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.resume() }
        observeRecording()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ action: @escaping @MainActor @Sendable (ClipboardMonitor) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }

    // Settings is a single observable value. Re-arm on every edit, resetting the
    // pasteboard baseline only when recording actually transitions to enabled.
    private func observeRecording() {
        guard let session else { return }
        let enabled = withObservationTracking {
            app.settings.clipboardEnabled
        } onChange: { [weak self] in
            Task { @MainActor in
                guard self?.session == session else { return }
                self?.observeRecording()
            }
        }
        guard enabled != recording else { return }
        recording = enabled
        guard enabled else { disable(); return }
        lastChange = pasteboard.changeCount
        lastActivity = Date()
        if pauses.isEmpty { schedule(idle: false) }
        indexPendingImages()
    }

    func pause(_ reason: PauseReason) {
        pauses.insert(reason)
        invalidateTimer()
    }

    func resume(_ reason: PauseReason? = nil) {
        if let reason { pauses.remove(reason) }
        guard recording, pauses.isEmpty, app.settings.clipboardEnabled else { return }
        lastActivity = Date()
        schedule(idle: false)
        poll(pasteboard: pasteboard)
    }

    private func schedule(idle: Bool) {
        let interval: TimeInterval = idle ? 2 : 0.75
        guard pollingInterval != interval else { return }
        invalidateTimer()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.poll(pasteboard: self.pasteboard)
            }
        }
        t.tolerance = idle ? 0.75 : 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func invalidateTimer() {
        timer?.invalidate()
        timer = nil
    }

    func stop() {
        session = nil
        recording = false
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        pauses.removeAll()
        disable()
    }

    private func disable() {
        invalidateTimer()
        ocrBackfillTask?.cancel()
        ocrBackfillTask = nil
        cancelWrites()
    }

    private func cancelWrites() {
        for task in pendingWrites.values { task.cancel() }
        pendingWrites.removeAll()
    }

    /// Use the running monitor's screening and changeCount baseline. Only the tiny, known
    /// color string may take the synchronous path, never an intervening external copy.
    func copyScreenshotColor(_ value: String) -> Bool {
        guard ClipboardAccess.copyText(value, to: pasteboard) else { return false }
        capture(pasteboard: pasteboard, now: Date(), immediateColor: value)
        return true
    }

    /// Exposed for regression checks that drive one poll against a private pasteboard.
    func poll(pasteboard: NSPasteboard = .general, now: Date = Date()) {
        capture(pasteboard: pasteboard, now: now, immediateColor: nil)
    }

    private func capture(pasteboard: NSPasteboard, now: Date, immediateColor: String?) {
        let settings = app.settings
        guard settings.clipboardEnabled else {
            lastChange = pasteboard.changeCount
            recording = false
            disable()
            return
        }
        guard pauses.isEmpty, session == nil || recording else { return }
        if recording, now.timeIntervalSince(lastCleanup) >= 15 * 60 {
            let store = app.clipboardStore
            let cleanDragFiles = pasteboard.name == .general
            ClipboardWrites.enqueue {
                Self.cleanup(store)
                if cleanDragFiles { ClipboardAccess.cleanExpiredDragFiles(now: now) }
            }
            lastCleanup = now
        }
        guard !ClipboardAccess.isCopyingSelection else { return }
        let changeCount = pasteboard.changeCount
        if changeCount != lastChange { lastActivity = now }
        if recording { schedule(idle: now.timeIntervalSince(lastActivity) >= 30) }
        guard changeCount != lastChange else { return }
        // Screening, reading and recording stay bound to one changeCount. A pasteboard that moves on while
        // probing or reading is discarded and re-screened next round, so a newer version is never recorded
        // against the older screening decision.
        guard let gate = ClipboardAccess.gate(from: pasteboard) else { return }
        lastChange = gate.changeCount
        guard !gate.concealed, !gate.restoredFromHistory else { return }
        if let bid = gate.sourceBundleID, settings.clipboardExcludedApps.contains(bid) { return }
        guard let snapshot = ClipboardAccess.snapshot(from: pasteboard, matching: gate, deferFileRead: true) else { return }
        let sourceApp = snapshot.sourceName
        let sourceBundleID = snapshot.sourceBundleID
        let store = app.clipboardStore
        let dir = app.store.clipboardDirectory

        let files = snapshot.fileURLs
        let sourcePaths = snapshot.sourceFileURLs.map(\.path)
        let image = snapshot.image
        let text = snapshot.text
        // Some color pickers publish a swatch image alongside the color notation.
        // A complete color string is more specific than its preview bitmap, so keep the color as text.
        let colorText = text.flatMap(ClipboardColor.init(text:)) != nil
        if files.isEmpty, image == nil, let text, text.utf8.count <= 4096,
           timer == nil || text == immediateColor {
            guard let item = Self.textItem(text, sourceApp: sourceApp, sourceBundleID: sourceBundleID) else { return }
            if (try? store.insert(item)) != nil { return }
            // Fall through to the serialized writer for a retry on a transient database failure.
        }

        // Date asynchronous work at capture, so older image/file preparation finishing
        // after a synchronous color copy cannot move ahead of it.
        let epoch = ClipboardWrites.clearEpoch
        let id = UUID()
        let canRecord: @MainActor @Sendable () -> Bool = { [weak self] in
            !Task.isCancelled && epoch == ClipboardWrites.clearEpoch && self?.app.settings.clipboardEnabled == true
        }
        pendingWrites[id] = ClipboardWrites.enqueue { [weak self] in
            var indexImages = false
            if await canRecord() {
                let fileImage = await ClipboardAccess.readImageFile(from: files)
                let item: ClipboardItem?
                if !files.isEmpty && fileImage == nil {
                    let paths = files.map(\.path)
                    let data = Data(JSONText.encode(paths).utf8)
                    let names = files.map(\.lastPathComponent).joined(separator: "\n")
                    let reference = ClipboardItem(kind: .file, text: names, filePath: paths.first, filePaths: paths,
                                                  byteSize: data.count, sourceApp: sourceApp, sourceBundleID: sourceBundleID,
                                                  contentHash: "files:" + Self.hash(data), createdAt: now)
                    item = ClipboardAccess.isAvailable(reference) ? reference : nil
                } else if let data = fileImage ?? image, !colorText, data.count <= Self.maxImageBytes {
                    let candidate = ClipboardItem(kind: .image, filePaths: sourcePaths, byteSize: data.count,
                                                  sourceApp: sourceApp, sourceBundleID: sourceBundleID,
                                                  contentHash: Self.hash(data), createdAt: now)
                    item = await canRecord()
                        ? await ClipboardAccess.stageImage(data, candidate: candidate, in: dir, store: store)
                        : nil
                    indexImages = item != nil
                } else {
                    item = Self.textItem(text, sourceApp: sourceApp, sourceBundleID: sourceBundleID, createdAt: now)
                }
                if let item {
                    await Self.commit(item, to: store, canRecord: canRecord)
                }
            }
            await self?.finishedWrite(id, indexImages: indexImages && !Task.isCancelled, epoch: epoch)
        }
    }

    private func finishedWrite(_ id: UUID, indexImages: Bool, epoch: UInt64) {
        pendingWrites[id] = nil
        guard indexImages, epoch == ClipboardWrites.clearEpoch, app.settings.clipboardEnabled else { return }
        indexPendingImages()
    }

    private func indexPendingImages() {
        let store = app.clipboardStore
        ocrBackfillTask?.cancel()
        ocrBackfillTask = Task.detached(priority: .background) {
            await ClipboardAccess.indexPendingImagesOCR(in: store)
        }
    }

    nonisolated private static func textItem(_ text: String?, sourceApp: String?, sourceBundleID: String?,
                                             createdAt: Date = Date()) -> ClipboardItem? {
        guard let text, text.utf8.count <= maxTextBytes,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let data = Data(text.utf8)
        return ClipboardItem(kind: .text, text: text, byteSize: data.count, sourceApp: sourceApp,
                             sourceBundleID: sourceBundleID, contentHash: hash(data), createdAt: createdAt)
    }

    nonisolated private static func commit(_ item: ClipboardItem, to store: ClipboardStore,
                                           canRecord: @MainActor @Sendable () -> Bool) async {
        var unowned = item.kind == .image ? [item.filePath, item.thumbPath].compactMap { $0 } : []
        defer { ClipboardAccess.removeFiles(unowned) }
        guard await canRecord(), let outcome = try? store.insert(item) else { return }
        switch outcome {
        case .inserted:
            unowned = []
            if !(await canRecord()) { ClipboardAccess.removeFiles((try? store.delete(ids: [item.id])) ?? []) }
        case .deduplicated(let existingID):
            guard item.kind == .image, let original = item.filePath, await canRecord(),
                  let adoption = try? store.adoptImageAssets(id: existingID, original: original, thumb: item.thumbPath,
                                                             byteSize: item.byteSize),
                  case .adopted(let file, let thumb, let superseded) = adoption else { return }
            unowned.removeAll { $0 == file || $0 == thumb }
            unowned += superseded
        }
    }

    nonisolated static func hash(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    /// Configured retention and 200 MiB budget for all rows. Removes only owned image assets.
    nonisolated static func cleanup(_ store: ClipboardStore) {
        ClipboardAccess.removeFiles((try? store.cleanup()) ?? [])
    }

    static func removeFiles(_ paths: [String]) {
        ClipboardWrites.finishExternalClear(paths)
    }
}
