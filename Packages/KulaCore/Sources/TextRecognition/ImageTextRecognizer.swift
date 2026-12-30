import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// On-device text recognition powered by Apple Vision (offline, zero external cost).
///
/// Vision keeps its recognition networks resident in whichever process runs them, so the app
/// prefers to call this through the short-lived `asky-ocr` helper (see `OCRHelperProtocol`).
public enum ImageTextRecognizer {
    public nonisolated static func recognizeText(at url: URL) -> String? {
        recognizeText(at: url, fast: false)
    }

    fileprivate nonisolated static func recognizeText(at url: URL, fast: Bool) -> String? {
        performRecognition(using: VNImageRequestHandler(url: url, options: [:]), fast: fast)
    }

    public nonisolated static func recognizeText(in data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        return performRecognition(using: VNImageRequestHandler(data: data, options: [:]))
    }

    private nonisolated static func performRecognition(using handler: VNImageRequestHandler, fast: Bool = false) -> String? {
        observations(using: handler, fast: fast)?.compactMap { candidate(in: $0) }.joined(separator: "\n")
    }

    public nonisolated static func recognizeBlocks(at url: URL) -> [OCRHelperProtocol.TextBlock]? {
        recognizeBlocks(using: VNImageRequestHandler(url: url, options: [:]))
    }

    public nonisolated static func recognizeBlocks(in image: CGImage) -> [OCRHelperProtocol.TextBlock]? {
        recognizeBlocks(using: VNImageRequestHandler(cgImage: image, options: [:]))
    }

    private nonisolated static func recognizeBlocks(using handler: VNImageRequestHandler) -> [OCRHelperProtocol.TextBlock]? {
        guard let observations = observations(using: handler, fast: false) else { return nil }
        return OCRHelperProtocol.sortBlocksReadingOrder(observations.compactMap { observation in
            guard let text = candidate(in: observation) else { return nil }
            let box = observation.boundingBox
            return .init(text: text, x: box.minX, y: box.minY, width: box.width, height: box.height)
        })
    }

    private nonisolated static func candidate(in observation: VNRecognizedTextObservation) -> String? {
        guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    private nonisolated static func observations(using handler: VNImageRequestHandler, fast: Bool) -> [VNRecognizedTextObservation]? {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = fast ? .fast : .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = !fast
            request.recognitionLanguages = fast ? ["en-US"] : ["zh-Hans", "zh-Hant", "en-US"]
            do {
                try handler.perform([request])
            } catch {
                return nil
            }
            return request.results ?? []
        }
    }

    /// Locates the normalized Vision bounding box (origin bottom-left, 0...1) of `text` inside an image.
    /// Prefers matches whose inner background contrasts with surrounding pixels (selection highlight).
    public nonisolated static func locateSelection(
        at url: URL,
        text: String,
        pointer: CGPoint? = nil
    ) -> OCRHelperProtocol.LocateResult? {
        autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                return nil
            }
            return locateSelection(in: image, text: text, pointer: pointer)
        }
    }

    public nonisolated static func locateSelection(
        in image: CGImage,
        text: String,
        pointer: CGPoint? = nil
    ) -> OCRHelperProtocol.LocateResult? {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstLine = lines.first else { return nil }
        let firstQuery = String(firstLine.prefix(48))
        let lastQuery: String? = lines.count > 1 ? String(lines.last!.suffix(48)) : nil

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        let observations = request.results ?? []
        guard !observations.isEmpty else { return nil }

        let sampler = PixelSampler(image: image)
        struct Match {
            let box: CGRect
            let quality: Int // 3 = exact, 2 = normalized whitespace, 1 = fuzzy
            let highlightDelta: Int
            let pointerDistance: Double
            var highlighted: Bool { highlightDelta >= 22 }
        }

        func findMatches(for query: String) -> [Match] {
            var matches: [Match] = []
            for obs in observations {
                var bestForObs: Match?
                for candidate in obs.topCandidates(3) {
                    guard let (range, quality) = matchRange(of: query, in: candidate.string) else { continue }
                    let box = (try? candidate.boundingBox(for: range)?.boundingBox) ?? obs.boundingBox
                    guard box.width > 0, box.height > 0 else { continue }
                    let delta = sampler?.highlightDelta(for: box) ?? 0
                    let dist: Double
                    if let pointer {
                        let dx = Double(box.midX - pointer.x)
                        let dy = Double(box.midY - pointer.y)
                        dist = hypot(dx, dy)
                    } else {
                        dist = 0
                    }
                    let item = Match(box: box, quality: quality, highlightDelta: delta, pointerDistance: dist)
                    if let existing = bestForObs {
                        if item.quality > existing.quality
                            || (item.quality == existing.quality && item.highlightDelta > existing.highlightDelta) {
                            bestForObs = item
                        }
                    } else {
                        bestForObs = item
                    }
                }
                if let bestForObs { matches.append(bestForObs) }
            }
            return matches.sorted { lhs, rhs in
                if lhs.highlighted != rhs.highlighted { return lhs.highlighted && !rhs.highlighted }
                if lhs.highlighted && rhs.highlighted && abs(lhs.highlightDelta - rhs.highlightDelta) >= 24 {
                    return lhs.highlightDelta > rhs.highlightDelta
                }
                if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
                if pointer != nil && abs(lhs.pointerDistance - rhs.pointerDistance) > 0.02 {
                    return lhs.pointerDistance < rhs.pointerDistance
                }
                return lhs.highlightDelta > rhs.highlightDelta
            }
        }

        guard let bestFirst = findMatches(for: firstQuery).first else { return nil }
        var combined = bestFirst.box
        var highlighted = bestFirst.highlighted
        if let lastQuery, lastQuery != firstQuery {
            let lastMatches = findMatches(for: lastQuery)
            if let bestLast = lastMatches.first(where: { $0.box.midY <= bestFirst.box.maxY + 0.02 }) {
                combined = combined.union(bestLast.box)
                highlighted = highlighted || bestLast.highlighted
            }
        }
        return OCRHelperProtocol.LocateResult(
            x: Double(combined.minX),
            y: Double(combined.minY),
            width: Double(combined.width),
            height: Double(combined.height),
            highlighted: highlighted
        )
    }

    /// Matches `query` inside an OCR `line`, returning the matched range and quality score (3 exact, 2 whitespace-folded, 1 fuzzy).
    public nonisolated static func matchRange(of query: String, in line: String) -> (Range<String.Index>, Int)? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, !line.isEmpty else { return nil }
        if let exact = line.range(of: trimmedQuery, options: [.caseInsensitive, .widthInsensitive]) {
            return (exact, 3)
        }

        // Collapse whitespace and keep index mapping back into `line`.
        var compactLine = ""
        var indexMap: [String.Index] = []
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if !ch.isWhitespace {
                compactLine.append(ch)
                indexMap.append(idx)
            }
            idx = line.index(after: idx)
        }
        let compactQuery = String(trimmedQuery.filter { !$0.isWhitespace })
        guard !compactQuery.isEmpty, !compactLine.isEmpty else { return nil }

        if let hit = compactLine.range(of: compactQuery, options: [.caseInsensitive, .widthInsensitive]) {
            let startOffset = compactLine.distance(from: compactLine.startIndex, to: hit.lowerBound)
            let endOffset = compactLine.distance(from: compactLine.startIndex, to: hit.upperBound) - 1
            if startOffset >= 0, endOffset >= startOffset, endOffset < indexMap.count {
                let lower = indexMap[startOffset]
                let upper = line.index(after: indexMap[endOffset])
                return (lower..<upper, 2)
            }
        }

        // Tolerate occasional single-character OCR drop/substitution on longer queries (>= 4 chars).
        let qChars = Array(compactQuery.lowercased())
        let lChars = Array(compactLine.lowercased())
        guard qChars.count >= 4, lChars.count >= 3 else { return nil }
        let minMatched = max(3, Int(ceil(Double(qChars.count) * 0.65)))
        var best: (start: Int, end: Int, count: Int)?
        for start in 0..<lChars.count {
            var qi = 0
            var li = start
            var matched = 0
            var firstHit = -1
            var lastHit = -1
            let maxSpan = qChars.count + max(2, qChars.count / 3)
            while qi < qChars.count && li < lChars.count && (li - start) < maxSpan {
                if qChars[qi] == lChars[li] {
                    if firstHit == -1 { firstHit = li }
                    lastHit = li
                    matched += 1
                    qi += 1
                    li += 1
                } else if qi + 1 < qChars.count && qChars[qi + 1] == lChars[li] {
                    qi += 1
                } else {
                    li += 1
                }
            }
            if matched >= minMatched, firstHit >= 0, lastHit >= firstHit {
                if let current = best {
                    if matched > current.count || (matched == current.count && (lastHit - firstHit) < (current.end - current.start)) {
                        best = (firstHit, lastHit, matched)
                    }
                } else {
                    best = (firstHit, lastHit, matched)
                }
            }
        }
        if let best, best.end < indexMap.count {
            return (indexMap[best.start]..<line.index(after: indexMap[best.end]), 1)
        }
        return nil
    }

    private struct PixelSampler {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let pixels: [UInt8]

        init?(image: CGImage) {
            let w = image.width
            let h = image.height
            guard w > 0, h > 0 else { return nil }
            let bpr = w * 4
            var buf = [UInt8](repeating: 0, count: h * bpr)
            guard let ctx = CGContext(
                data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            self.width = w
            self.height = h
            self.bytesPerRow = bpr
            self.pixels = buf
        }

        private func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int)? {
            guard x >= 0, x < width, y >= 0, y < height else { return nil }
            let i = y * bytesPerRow + x * 4
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }

        private func medianRGB(_ samples: [(Int, Int, Int)]) -> (Int, Int, Int)? {
            guard !samples.isEmpty else { return nil }
            let rs = samples.map(\.0).sorted()
            let gs = samples.map(\.1).sorted()
            let bs = samples.map(\.2).sorted()
            let mid = samples.count / 2
            return (rs[mid], gs[mid], bs[mid])
        }

        /// Compares median RGB inside a Vision normalized box (bottom-left origin) against its immediate perimeter.
        func highlightDelta(for box: CGRect) -> Int {
            let x0 = max(0, min(width - 1, Int((box.minX * Double(width)).rounded())))
            let x1 = max(x0 + 1, min(width, Int((box.maxX * Double(width)).rounded())))
            let y0 = max(0, min(height - 1, Int(((1.0 - box.maxY) * Double(height)).rounded())))
            let y1 = max(y0 + 1, min(height, Int(((1.0 - box.minY) * Double(height)).rounded())))
            let stepX = max(1, (x1 - x0) / 16)
            let stepY = max(1, (y1 - y0) / 8)
            var inner: [(Int, Int, Int)] = []
            for y in stride(from: y0, to: y1, by: stepY) {
                for x in stride(from: x0, to: x1, by: stepX) {
                    if let c = rgb(x, y) { inner.append(c) }
                }
            }
            let pad = max(4, min(14, (y1 - y0) / 2))
            var outer: [(Int, Int, Int)] = []
            for x in stride(from: max(0, x0 - pad), to: min(width, x1 + pad), by: max(1, stepX)) {
                for dy in [-pad, -max(2, pad / 2), max(2, pad / 2), pad] {
                    let y = dy < 0 ? y0 + dy : y1 + dy
                    if let c = rgb(x, y) { outer.append(c) }
                }
            }
            for y in stride(from: y0, to: y1, by: stepY) {
                for dx in [-pad, -max(2, pad / 2), max(2, pad / 2), pad] {
                    let x = dx < 0 ? x0 + dx : x1 + dx
                    if let c = rgb(x, y) { outer.append(c) }
                }
            }
            guard let ib = medianRGB(inner), let ob = medianRGB(outer) else { return 0 }
            return abs(ib.0 - ob.0) + abs(ib.1 - ob.1) + abs(ib.2 - ob.2)
        }
    }
}

/// Wire format between the app and the `asky-ocr` helper.
///
/// The app launches `asky-ocr <image-path>...` for OCR (one JSON object per line to stdout)
/// optionally with `--fast` for English-only recognition,
/// `asky-ocr --thumbnail <source> <dest> <max-pixel-size>` to write a downsampled PNG,
/// or `asky-ocr --locate <image-path>` (with a JSON `LocateRequest` on stdin) to locate selected text,
/// then exits so Vision and ImageIO allocations return to the system immediately.
/// `text == nil` means recognition failed; an empty string means the image has no text.
public enum OCRHelperProtocol {
    public static let executableName = "asky-ocr"
    package static let fastFlag = "--fast"
    public static let thumbnailFlag = "--thumbnail"
    public static let imageInputFlag = "--image-stdin"
    public static let blocksFlag = "--blocks"
    public static let locateFlag = "--locate"

    public struct TextBlock: Codable, Equatable, Sendable {
        public var text: String
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(text: String, x: Double, y: Double, width: Double, height: Double) {
            self.text = text
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        /// Vision reports the lower-left corner. The screenshot overlay uses top-left coordinates.
        public var topLeftRect: CGRect {
            CGRect(x: x, y: 1 - y - height, width: width, height: height)
        }
    }

    public static func sortBlocksReadingOrder(_ blocks: [TextBlock]) -> [TextBlock] {
        ScreenshotOCRSelection(blocks).lines.flatMap { $0.map { blocks[$0] } }
    }

    public static func encodeBlocksLine(_ blocks: [TextBlock]) -> Data {
        var data = (try? JSONEncoder().encode(blocks)) ?? Data()
        data.append(0x0A)
        return data
    }

    public static func decodeBlocks(_ output: Data) -> [TextBlock]? {
        try? JSONDecoder().decode([TextBlock].self, from: output)
    }

    public struct Result: Codable, Equatable, Sendable {
        public var path: String
        public var text: String?

        public init(path: String, text: String?) {
            self.path = path
            self.text = text
        }
    }

    public struct LocateRequest: Codable, Equatable, Sendable {
        public var text: String
        public var pointerX: Double?
        public var pointerY: Double?

        public init(text: String, pointerX: Double? = nil, pointerY: Double? = nil) {
            self.text = text
            self.pointerX = pointerX
            self.pointerY = pointerY
        }
    }

    public struct LocateResult: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var highlighted: Bool

        public init(x: Double, y: Double, width: Double, height: Double, highlighted: Bool) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.highlighted = highlighted
        }
    }

    public static func encodeLine(_ result: Result) -> Data {
        var data = (try? JSONEncoder().encode(result)) ?? Data()
        data.append(0x0A)
        return data
    }

    public static func encodeLocateLine(_ result: LocateResult) -> Data {
        var data = (try? JSONEncoder().encode(result)) ?? Data()
        data.append(0x0A)
        return data
    }

    /// Decodes every complete, well-formed line; malformed or truncated lines are skipped.
    public static func decode(_ output: Data) -> [Result] {
        output.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(Result.self, from: Data($0)) }
    }

    public static func decodeLocate(_ output: Data) -> LocateResult? {
        for line in output.split(separator: 0x0A) {
            if let decoded = try? JSONDecoder().decode(LocateResult.self, from: Data(line)) {
                return decoded
            }
        }
        return nil
    }

    /// Entry point of the helper executable. Returns the process exit status.
    public static func runHelper(
        paths: [String],
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) -> Int32 {
        guard !paths.isEmpty else { return 64 }
        if paths == [imageInputFlag] {
            guard let bytes = try? input.readToEnd(), !bytes.isEmpty,
                  let text = ImageTextRecognizer.recognizeText(in: bytes) else { return 1 }
            output.write(encodeLine(Result(path: "-", text: text)))
            return 0
        }
        if paths.first == blocksFlag {
            guard paths.count == 2 else { return 64 }
            guard let blocks = ImageTextRecognizer.recognizeBlocks(at: URL(filePath: paths[1])) else { return 1 }
            output.write(encodeBlocksLine(blocks))
            return 0
        }
        if paths.first == thumbnailFlag {
            guard paths.count == 4, let maxPixelSize = Int(paths[3]), maxPixelSize > 0 else { return 64 }
            return writeThumbnail(from: URL(filePath: paths[1]), to: URL(filePath: paths[2]), maxPixelSize: maxPixelSize) ? 0 : 1
        }
        if paths.first == locateFlag {
            guard paths.count == 2 else { return 64 }
            let payload = (try? input.readToEnd()) ?? Data()
            guard let request = try? JSONDecoder().decode(LocateRequest.self, from: payload) else { return 65 }
            let pointer: CGPoint? = if let px = request.pointerX, let py = request.pointerY {
                CGPoint(x: px, y: py)
            } else {
                nil
            }
            if let located = ImageTextRecognizer.locateSelection(at: URL(filePath: paths[1]),
                                                                 text: request.text,
                                                                 pointer: pointer) {
                output.write(encodeLocateLine(located))
                return 0
            }
            return 1
        }
        let fast = paths.first == fastFlag
        let images = paths.dropFirst(fast ? 1 : 0)
        guard !images.isEmpty else { return 64 }
        for path in images {
            let text = ImageTextRecognizer.recognizeText(at: URL(filePath: path), fast: fast)
            output.write(encodeLine(Result(path: path, text: text)))
        }
        return 0
    }

    private static func writeThumbnail(from source: URL, to dest: URL, maxPixelSize: Int) -> Bool {
        autoreleasepool {
            let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(source as CFURL, srcOpts) else { return false }
            let opts = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ] as CFDictionary
            guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts),
                  let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(destination, img, nil)
            return CGImageDestinationFinalize(destination)
        }
    }
}
