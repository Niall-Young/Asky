import Foundation
import LocalStore
import TextRecognition

/// Runs OCR in the short-lived `asky-ocr` helper process.
///
/// Vision loads tens of megabytes of neural-network weights and Metal caches into whichever
/// process performs recognition and never unloads them. Running it in a child process that exits
/// after each batch returns that memory to the system instead of growing the menu-bar app.
public enum OCRHelperClient {
    /// Scope the recognition mode to the calling task. Concurrent batches retain Vision's default.
    @TaskLocal static var fastEnglishOCR = false

    /// The helper bundled next to the app executable (`Asky.app/Contents/MacOS/asky-ocr`), if present.
    public nonisolated static var bundledExecutableURL: URL? {
        guard let directory = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let url = directory.appending(path: OCRHelperProtocol.executableName)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func terminateWithEscalation(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    /// Recognizes every image with one helper launch. Returns nil when the helper cannot be launched.
    /// Images missing from the result failed (or the helper crashed or timed out before reaching them).
    public nonisolated static func recognize(paths: [String], executable: URL) async -> [String: String]? {
        guard !paths.isEmpty else { return [:] }
        let arguments = fastEnglishOCR ? [OCRHelperProtocol.fastFlag] + paths : paths
        guard let output = await run(executable, arguments: arguments, imageCount: paths.count) else { return nil }
        // Preserve complete earlier results even when a later image crashed the helper.
        let results = OCRHelperProtocol.decode(output.data)
        var texts: [String: String] = [:]
        for result in results {
            if let text = result.text, texts[result.path] == nil { texts[result.path] = text }
        }
        return texts
    }

    public nonisolated static func recognizeBlocks(at url: URL) async -> [OCRHelperProtocol.TextBlock]? {
        guard let helper = bundledExecutableURL else {
            return await Task.detached(priority: .userInitiated) {
                ImageTextRecognizer.recognizeBlocks(at: url)
            }.value
        }
        return await recognizeBlocks(at: url, executable: helper)
    }

    static func recognizeBlocks(at url: URL, executable: URL) async -> [OCRHelperProtocol.TextBlock]? {
        guard let output = await run(executable, arguments: [OCRHelperProtocol.blocksFlag, url.path], imageCount: 1),
              output.status == 0 else { return nil }
        return OCRHelperProtocol.decodeBlocks(output.data)
    }

    private static func run(_ executable: URL, arguments: [String], imageCount: Int) async -> (data: Data, status: Int32)? {
        let process = Process(), output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        // A no-op once the helper has exited; otherwise stops a hung recognition batch.
        let deadline = DispatchWorkItem { [weak process] in
            if let process { terminateWithEscalation(process) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds(for: imageCount), execute: deadline)
        defer { deadline.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<(data: Data, status: Int32), Never>) in
                DispatchQueue.global(qos: .utility).async {
                    let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
                    process.waitUntilExit()
                    continuation.resume(returning: (data, process.terminationStatus))
                }
            }
        } onCancel: {
            terminateWithEscalation(process)
        }
    }

    /// Locates selected text inside a window snapshot using the short-lived `asky-ocr` helper,
    /// passing the selection text via stdin so it never appears in process arguments.
    public nonisolated static func locateSelection(
        in imagePath: String,
        text: String,
        pointer: CGPoint? = nil,
        timeout: TimeInterval = 1.8,
        executable: URL? = bundledExecutableURL
    ) async -> OCRHelperProtocol.LocateResult? {
        guard let executable, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let request = OCRHelperProtocol.LocateRequest(
            text: text,
            pointerX: pointer.map { Double($0.x) },
            pointerY: pointer.map { Double($0.y) }
        )
        guard let payload = try? JSONEncoder().encode(request) else { return nil }
        let process = Process(), stdinPipe = Pipe(), stdoutPipe = Pipe()
        process.executableURL = executable
        process.arguments = [OCRHelperProtocol.locateFlag, imagePath]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let deadline = DispatchWorkItem { terminateWithEscalation(process) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<OCRHelperProtocol.LocateResult?, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    try? stdinPipe.fileHandleForWriting.write(contentsOf: payload)
                    try? stdinPipe.fileHandleForWriting.close()
                    let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: OCRHelperProtocol.decodeLocate(data))
                }
            }
        } onCancel: {
            terminateWithEscalation(process)
        }
    }

    /// Generates a downsampled PNG thumbnail inside the short-lived helper process so
    /// full-size image decodes never retain dirty malloc pages in the main app.
    public nonisolated static func writeThumbnail(from source: URL, to dest: URL, maxPixelSize: Int,
                                                  executable: URL? = bundledExecutableURL) -> Bool {
        guard let executable else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = [OCRHelperProtocol.thumbnailFlag, source.path, dest.path, String(maxPixelSize)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let deadline = DispatchWorkItem { terminateWithEscalation(process) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: deadline)
        defer { deadline.cancel() }
        process.waitUntilExit()
        return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: dest.path)
    }

    /// Hang protection only, deliberately generous. The first run of a new or updated helper binary
    /// waits for the system to compile Vision's networks for the Neural Engine (measured 10–30 s on
    /// Apple silicon, longer under load). The compile cache is keyed per executable, and compilations
    /// still in flight when the helper is killed are discarded, so a tight timeout would make every
    /// launch restart the compile and never index anything.
    static func timeoutSeconds(for imageCount: Int) -> TimeInterval {
        180 + 15 * TimeInterval(imageCount)
    }

    /// Recognizes text from a single image file, preferring the short-lived `asky-ocr` helper.
    public nonisolated static func recognizeSingle(at url: URL) async -> String? {
        if let helper = bundledExecutableURL,
           let map = await recognize(paths: [url.path], executable: helper) {
            return map[url.path]
        }
        return await Task.detached(priority: .userInitiated) {
            ImageTextRecognizer.recognizeText(at: url)
        }.value
    }
}

private actor ClipboardOCRIndexer {
    static let shared = ClipboardOCRIndexer()

    func indexPending(in store: ClipboardStore, batchLimit: Int, helper: URL?) async -> Int {
        var indexedCount = 0
        var attemptedIDs: Set<String> = []
        while !Task.isCancelled {
            let pending = store.imagesNeedingOCR(limit: batchLimit).filter { !attemptedIDs.contains($0.id) }
            if pending.isEmpty { break }
            var jobs: [(id: String, path: String)] = []
            for item in pending {
                attemptedIDs.insert(item.id)
                guard let path = item.filePath, ClipboardAccess.isAvailable(item) else { continue }
                jobs.append((item.id, path))
            }
            guard !jobs.isEmpty else { continue }
            let texts = await recognize(paths: jobs.map(\.path), helper: helper)
            for job in jobs {
                guard let text = texts[job.path] else { continue }
                try? store.updateOCRText(text, for: job.id)
                indexedCount += 1
            }
        }
        return indexedCount
    }

    private func recognize(paths: [String], helper: URL?) async -> [String: String] {
        if let helper, let texts = await OCRHelperClient.recognize(paths: paths, executable: helper) {
            return texts
        }
        // No bundled helper (e.g. package tests or a helper that failed to launch): recognize in-process.
        var texts: [String: String] = [:]
        for path in paths {
            guard !Task.isCancelled else { break }
            if let text = ImageTextRecognizer.recognizeText(at: URL(filePath: path)) { texts[path] = text }
        }
        return texts
    }
}

extension ClipboardAccess {
    /// Recognizes text for any non-expired clipboard images that have not been indexed yet.
    /// Serialized across callers to avoid running concurrent OCR batches. Uses the bundled
    /// `asky-ocr` helper process when available so Vision's memory is released after each batch.
    @discardableResult
    public nonisolated static func indexPendingImagesOCR(in store: ClipboardStore, batchLimit: Int = 50,
                                                         helper: URL? = OCRHelperClient.bundledExecutableURL) async -> Int {
        await ClipboardOCRIndexer.shared.indexPending(in: store, batchLimit: batchLimit, helper: helper)
    }
}
