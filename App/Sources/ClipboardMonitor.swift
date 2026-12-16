import AppKit
import CryptoKit
import LocalStore
import Resources
import ToolService

/// Watches `NSPasteboard.changeCount` (cheap integer poll) and records text, images and original file references.
/// Skips concealed or transient content, password managers and user-excluded apps.
@MainActor
final class ClipboardMonitor {
    static let maxImageBytes = 20 * 1024 * 1024
    static let maxTextBytes = 4 * 1024 * 1024

    private let app: AppModel
    private var timer: Timer?
    private var ocrBackfillTask: Task<Void, Never>?
    private var lastCleanup = Date.distantPast
    private var lastChange = ClipboardAccess.changeCount

    init(app: AppModel) { self.app = app }

    func start() {
        guard timer == nil else { return }
        lastChange = ClipboardAccess.changeCount
        let t = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if app.settings.clipboardEnabled {
            let store = app.clipboardStore
            ocrBackfillTask = Task.detached(priority: .background) {
                await ClipboardAccess.indexPendingImagesOCR(in: store)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        ocrBackfillTask?.cancel()
        ocrBackfillTask = nil
    }

    /// Exposed for regression checks that drive one poll against a private pasteboard.
    func poll(pasteboard: NSPasteboard = .general) {
        let now = Date()
        if now.timeIntervalSince(lastCleanup) >= 60 {
            Self.cleanup(app.clipboardStore)
            ClipboardAccess.cleanExpiredDragFiles(now: now)
            lastCleanup = now
        }
        guard !ClipboardAccess.isCopyingSelection else { return }
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChange else { return }
        // Decide with cheap metadata first: recording-off, concealed, history restores and excluded sources
        // must never pay for reading image data or file contents on the main thread. Every skipped change is
        // consumed here, so re-enabling recording or editing exclusions never backfills skipped content.
        let settings = app.settings
        guard settings.clipboardEnabled else { lastChange = changeCount; return }
        // Screening, reading and recording stay bound to one changeCount. A pasteboard that moves on while
        // probing or reading is discarded and re-screened next round, so a newer version is never recorded
        // against the older screening decision.
        guard let gate = ClipboardAccess.gate(from: pasteboard) else { return }
        lastChange = gate.changeCount
        guard !gate.concealed, !gate.restoredFromHistory else { return }
        if let bid = gate.sourceBundleID, settings.clipboardExcludedApps.contains(bid) { return }
        guard let snapshot = ClipboardAccess.snapshot(from: pasteboard, matching: gate) else { return }
        let sourceApp = snapshot.sourceName
        let sourceBundleID = snapshot.sourceBundleID
        let store = app.clipboardStore
        let dir = app.store.clipboardDirectory

        if !snapshot.fileURLs.isEmpty {
            let paths = snapshot.fileURLs.map(\.path)
            let data = Data(JSONText.encode(paths).utf8)
            let names = snapshot.fileURLs.map(\.lastPathComponent).joined(separator: "\n")
            let item = ClipboardItem(kind: .file, text: names, filePath: paths.first, filePaths: paths,
                                            byteSize: data.count, sourceApp: sourceApp, sourceBundleID: sourceBundleID,
                                            contentHash: "files:" + Self.hash(data))
            guard ClipboardAccess.isAvailable(item) else { return }
            try? store.insert(item)
        } else if snapshot.image == nil, let text = snapshot.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard text.utf8.count <= Self.maxTextBytes else { return }
            let data = Data(text.utf8)
            try? store.insert(ClipboardItem(kind: .text, text: text, byteSize: data.count, sourceApp: sourceApp,
                                            sourceBundleID: sourceBundleID, contentHash: Self.hash(data)))
        } else if let data = snapshot.image, data.count <= Self.maxImageBytes {
            // Disk I/O and thumbnailing off the main thread.
            let sourceFilePaths = snapshot.sourceFileURLs.map(\.path)
            Task.detached(priority: .utility) {
                ClipboardAccess.storeImage(data, in: dir, store: store, sourceApp: sourceApp,
                    sourceBundleID: sourceBundleID, contentHash: Self.hash(data),
                    sourceFilePaths: sourceFilePaths)
                await ClipboardAccess.indexPendingImagesOCR(in: store)
            }
        }
    }

    nonisolated static func hash(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    /// Configured retention and 200 MiB budget for all rows. Removes only owned image assets.
    static func cleanup(_ store: ClipboardStore) {
        removeFiles((try? store.cleanup()) ?? [])
    }

    static func removeFiles(_ paths: [String]) {
        ClipboardAccess.removeFiles(paths)
    }
}
