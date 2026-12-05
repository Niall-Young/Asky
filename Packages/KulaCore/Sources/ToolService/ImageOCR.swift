import Foundation
import LocalStore
import Vision

/// On-device text recognition powered by Apple Vision (offline, zero external cost).
public enum ImageOCR {
    public nonisolated static func recognizeText(at url: URL) -> String? {
        performRecognition(using: VNImageRequestHandler(url: url, options: [:]))
    }

    public nonisolated static func recognizeText(in data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        return performRecognition(using: VNImageRequestHandler(data: data, options: [:]))
    }

    private nonisolated static func performRecognition(using handler: VNImageRequestHandler) -> String? {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            do {
                try handler.perform([request])
            } catch {
                return nil
            }
            let lines = (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return lines.joined(separator: "\n")
        }
    }
}

private actor ClipboardOCRIndexer {
    static let shared = ClipboardOCRIndexer()

    func indexPending(in store: ClipboardStore, batchLimit: Int) async -> Int {
        var indexedCount = 0
        var attemptedIDs: Set<String> = []
        while !Task.isCancelled {
            let pending = store.imagesNeedingOCR(limit: batchLimit).filter { !attemptedIDs.contains($0.id) }
            if pending.isEmpty { break }
            for item in pending {
                guard !Task.isCancelled else { return indexedCount }
                attemptedIDs.insert(item.id)
                guard let path = item.filePath, ClipboardAccess.isAvailable(item) else { continue }
                if let text = ImageOCR.recognizeText(at: URL(filePath: path)) {
                    try? store.updateOCRText(text, for: item.id)
                    indexedCount += 1
                }
            }
        }
        return indexedCount
    }
}

extension ClipboardAccess {
    /// Recognizes text for any non-expired clipboard images that have not been indexed yet.
    /// Serialized across callers to avoid running concurrent Vision requests.
    @discardableResult
    public nonisolated static func indexPendingImagesOCR(in store: ClipboardStore, batchLimit: Int = 50) async -> Int {
        await ClipboardOCRIndexer.shared.indexPending(in: store, batchLimit: batchLimit)
    }
}
