import CoreGraphics
import Foundation

/// Configuration parameters for vertical scrolling screenshot stitching.
public struct ScreenshotScrollStitchConfig: Equatable, Sendable {
    /// Safety cap on the final stitched image height in physical pixels.
    public var maxTotalPixelHeight: Int
    /// Minimum vertical scroll displacement (in pixels) required to accept a frame.
    public var minShiftPixels: Int
    /// Maximum vertical displacement as a fraction of active scrollable frame height.
    public var maxShiftFraction: Double
    /// Fraction of right-edge width excluded from matching to ignore macOS overlay scrollbars.
    public var rightScrollbarIgnoreFraction: Double
    /// Maximum right-edge scrollbar exclusion width in pixels.
    public var maxRightScrollbarIgnorePixels: Int
    /// Maximum allowed mean absolute RGB difference (0...255) for an accepted overlap match.
    public var maxMeanAbsoluteDiff: Double
    /// Minimum Pearson normalized cross-correlation (0...1) required for an accepted overlap match.
    public var minNormalizedCorrelation: Double

    public init(
        maxTotalPixelHeight: Int = 16_000,
        minShiftPixels: Int = 4,
        maxShiftFraction: Double = 0.85,
        rightScrollbarIgnoreFraction: Double = 0.06,
        maxRightScrollbarIgnorePixels: Int = 36,
        maxMeanAbsoluteDiff: Double = 10.0,
        minNormalizedCorrelation: Double = 0.82
    ) {
        self.maxTotalPixelHeight = min(16_000, max(1, maxTotalPixelHeight))
        self.minShiftPixels = minShiftPixels
        self.maxShiftFraction = maxShiftFraction
        self.rightScrollbarIgnoreFraction = rightScrollbarIgnoreFraction
        self.maxRightScrollbarIgnorePixels = maxRightScrollbarIgnorePixels
        self.maxMeanAbsoluteDiff = maxMeanAbsoluteDiff
        self.minNormalizedCorrelation = minNormalizedCorrelation
    }
}

/// Result produced after feeding a captured frame into `ScreenshotScrollStitcher`.
public enum ScreenshotScrollFrameOutcome: Equatable, Sendable {
    case initial(pixelSize: CGSize)
    case stitched(addedPixels: Int, totalPixelSize: CGSize)
    case unchanged
    case scrollTooFast
    case reachedHeightLimit(totalPixelSize: CGSize)
    case dimensionMismatch
}

/// High-accuracy, pure-CoreGraphics vertical stitcher for scrolling long screenshots.
///
/// Features:
/// - Exhaustive 1 px 8-band row-profile pre-filter + 2D RGB MAD & Pearson NCC verification
/// - Automatic sticky header and sticky footer detection (keeps chrome once at top/bottom)
/// - Right-edge scrollbar exclusion so moving overlay scrollbars never corrupt alignment
/// - Compact raw BGRA strip storage (zero retained IOSurface / full-frame CGImage bloat)
public final class ScreenshotScrollStitcher: @unchecked Sendable {
    public let config: ScreenshotScrollStitchConfig

    private static let bandCount = 8

    private struct Strip {
        let height: Int
        var bgra: Data
    }

    private struct AnalyzedFrame {
        let width: Int
        let height: Int
        let bgra: Data
        let sampleCols: [Int]
        /// Flat row-major luminance matrix: `height * sampleCols.count`.
        let luma: [UInt8]
        /// Flat row-major 8-band horizontal luminance averages: `height * 8` for fast 1 px shift pre-filtering.
        let bandProfile: [Float]
        /// Per-row horizontal + vertical edge energy used to detect texture and sticky chrome.
        let rowEnergy: [Float]
        /// Per-row mean luminance.
        let rowMean: [Float]
    }

    private struct MatchCandidate {
        let shift: Int
        let topMargin: Int
        let bottomMargin: Int
        let rgbMAD: Double
        let ncc: Double
        let overlapHeight: Int
    }

    private var width: Int = 0
    private var frameHeight: Int = 0
    private var colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var bodyStrips: [Strip] = []
    private var bodyHeight: Int = 0
    private var footerStrip: Strip?
    private var committedFooterHeight: Int = 0
    private var lockedStickyTop: Int = 0
    private var lastCommitted: AnalyzedFrame?
    private var acceptedFrameCount: Int = 0

    public init(config: ScreenshotScrollStitchConfig = .init()) {
        var bounded = config
        bounded.maxTotalPixelHeight = min(16_000, max(1, config.maxTotalPixelHeight))
        self.config = bounded
    }

    public var pixelSize: CGSize {
        CGSize(width: width, height: totalHeight)
    }

    public var totalHeight: Int {
        bodyHeight + (footerStrip?.height ?? 0)
    }

    public var frameCount: Int {
        acceptedFrameCount
    }

    public var isEmpty: Bool {
        lastCommitted == nil
    }

    public func reset() {
        width = 0
        frameHeight = 0
        bodyStrips.removeAll(keepingCapacity: false)
        bodyHeight = 0
        footerStrip = nil
        committedFooterHeight = 0
        lockedStickyTop = 0
        lastCommitted = nil
        acceptedFrameCount = 0
    }

    /// Feeds a `CGImage` frame into the stitcher.
    @discardableResult
    public func append(image: CGImage) -> ScreenshotScrollFrameOutcome {
        guard image.width > 0, image.height > 0 else { return .dimensionMismatch }
        let cs = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let bgra = Self.extractTightBGRA(from: image, colorSpace: cs) else {
            return .dimensionMismatch
        }
        return appendTightBGRA(bgra, width: image.width, height: image.height, colorSpace: cs)
    }

    /// Feeds a raw 32-bit BGRA pixel buffer (e.g. directly from `CVPixelBuffer`) into the stitcher.
    @discardableResult
    public func appendBGRA(
        baseAddress: UnsafeRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        colorSpace: CGColorSpace?
    ) -> ScreenshotScrollFrameOutcome {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return .dimensionMismatch }
        let tightRowBytes = width * 4
        var tight = Data(count: tightRowBytes * height)
        tight.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            if bytesPerRow == tightRowBytes {
                memcpy(dstBase, baseAddress, tightRowBytes * height)
            } else {
                for row in 0..<height {
                    memcpy(
                        dstBase.advanced(by: row * tightRowBytes),
                        baseAddress.advanced(by: row * bytesPerRow),
                        tightRowBytes
                    )
                }
            }
        }
        let cs = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return appendTightBGRA(tight, width: width, height: height, colorSpace: cs)
    }

    /// Renders the complete lossless stitched image at full native resolution.
    public func makeStitchedImage() -> CGImage? {
        let finalHeight = totalHeight
        guard width > 0, finalHeight > 0 else { return nil }
        let rowBytes = width * 4
        var combined = Data(capacity: finalHeight * rowBytes)
        for strip in bodyStrips {
            combined.append(strip.bgra)
        }
        if let footerStrip {
            combined.append(footerStrip.bgra)
        }
        guard combined.count == finalHeight * rowBytes else { return nil }
        return Self.makeCGImage(fromBGRA: combined, width: width, height: finalHeight, colorSpace: colorSpace)
    }

    /// Final export consumes the strips and the previous analysis frame.
    public func takeStitchedImage() -> CGImage? {
        defer { reset() }
        return makeStitchedImage()
    }

    /// Renders a lightweight downscaled preview image for real-time scrolling feedback.
    public func makePreviewImage(maxWidth: Int = 280, maxHeight: Int = 2400) -> CGImage? {
        let finalHeight = totalHeight
        guard width > 0, finalHeight > 0, maxWidth > 0, maxHeight > 0 else { return nil }
        let widthScale = min(1.0, Double(maxWidth) / Double(width))
        let heightScale = min(1.0, Double(maxHeight) / Double(finalHeight))
        let scale = min(widthScale, heightScale)
        let outW = max(1, Int((Double(width) * scale).rounded()))
        let outH = max(1, Int((Double(finalHeight) * scale).rounded()))
        let outRowBytes = outW * 4

        var outData = Data(count: outH * outRowBytes)
        let strips = footerStrip.map { bodyStrips + [$0] } ?? bodyStrips

        var stripStarts: [Int] = []
        stripStarts.reserveCapacity(strips.count)
        var cursor = 0
        for s in strips {
            stripStarts.append(cursor)
            cursor += s.height
        }

        let srcRowBytes = width * 4
        var xMap = [Int](repeating: 0, count: outW)
        for ox in 0..<outW {
            xMap[ox] = min(width - 1, Int((Double(ox) + 0.5) / scale)) * 4
        }

        var stripIndex = 0
        outData.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
            for oy in 0..<outH {
                let sy = min(finalHeight - 1, Int((Double(oy) + 0.5) / scale))
                while stripIndex + 1 < strips.count && stripStarts[stripIndex + 1] <= sy {
                    stripIndex += 1
                }
                let localY = sy - stripStarts[stripIndex]
                let dstRow = dstBase.advanced(by: oy * outRowBytes)
                strips[stripIndex].bgra.withUnsafeBytes { srcRaw in
                    guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                    let srcRow = srcBase.advanced(by: localY * srcRowBytes)
                    for ox in 0..<outW {
                        let sOff = xMap[ox]
                        let dOff = ox * 4
                        dstRow[dOff] = srcRow[sOff]
                        dstRow[dOff + 1] = srcRow[sOff + 1]
                        dstRow[dOff + 2] = srcRow[sOff + 2]
                        dstRow[dOff + 3] = srcRow[sOff + 3]
                    }
                }
            }
        }
        return Self.makeCGImage(fromBGRA: outData, width: outW, height: outH, colorSpace: colorSpace)
    }

    // MARK: - Core Stitching Pipeline

    private func appendTightBGRA(
        _ bgra: Data,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> ScreenshotScrollFrameOutcome {
        if lastCommitted == nil, height > config.maxTotalPixelHeight {
            let rows = config.maxTotalPixelHeight
            return appendTightBGRA(bgra.prefix(rows * width * 4), width: width, height: rows, colorSpace: colorSpace)
        }
        if totalHeight >= config.maxTotalPixelHeight {
            return .reachedHeightLimit(totalPixelSize: pixelSize)
        }
        let frame = analyzeFrame(bgra: bgra, width: width, height: height)

        guard let prev = lastCommitted else {
            self.width = width
            self.frameHeight = height
            self.colorSpace = colorSpace
            self.bodyStrips = [Strip(height: height, bgra: bgra)]
            self.bodyHeight = height
            self.footerStrip = nil
            self.committedFooterHeight = 0
            self.lockedStickyTop = 0
            self.lastCommitted = frame
            self.acceptedFrameCount = 1
            if height == config.maxTotalPixelHeight { return .reachedHeightLimit(totalPixelSize: pixelSize) }
            return .initial(pixelSize: pixelSize)
        }

        guard width == self.width, height == self.frameHeight else {
            return .dimensionMismatch
        }

        // Fast check: did the frame actually move?
        let sameRowDiffs = computeSameRowDiffs(prev: prev, curr: frame)
        let overallDiff = sameRowDiffs.reduce(0.0, +) / Double(max(1, sameRowDiffs.count))
        if overallDiff < 1.2 {
            return .unchanged
        }

        let downMatch = findBestMatch(prev: prev, curr: frame, sameRowDiffs: sameRowDiffs)
        let upMatch = findBestMatch(prev: frame, curr: prev, sameRowDiffs: sameRowDiffs)

        if let upMatch {
            guard let downMatch else {
                return .unchanged
            }
            // If the upward match is clearly cleaner or has substantially larger overlap at comparable error,
            // the user scrolled upward rather than jumping far downward onto a visually similar section.
            let upCleaner = upMatch.rgbMAD < downMatch.rgbMAD - 0.5
            let upBetterOverlap = upMatch.rgbMAD <= downMatch.rgbMAD + 0.5 && upMatch.overlapHeight > downMatch.overlapHeight
            if upCleaner || upBetterOverlap {
                return .unchanged
            }
        }

        guard let match = downMatch else {
            return .scrollTooFast
        }

        // Adjust body tail if a sticky footer grew relative to previously committed footer height.
        let prevFooter = committedFooterHeight
        let newFooter = match.bottomMargin
        if newFooter > prevFooter {
            trimBodyTail(rows: newFooter - prevFooter)
        }

        let prevCut = frameHeight - max(prevFooter, newFooter)
        let newCut = frameHeight - newFooter
        let appendStart = max(0, prevCut - match.shift)
        let appendEnd = min(frameHeight, newCut)
        let rawAppendHeight = appendEnd - appendStart
        guard rawAppendHeight > 0 else {
            return .unchanged
        }

        let remainingCapacity = max(0, config.maxTotalPixelHeight - bodyHeight - newFooter)
        if remainingCapacity < config.minShiftPixels {
            return .reachedHeightLimit(totalPixelSize: pixelSize)
        }

        let clampedAppendHeight = min(rawAppendHeight, remainingCapacity)
        let clampedEnd = appendStart + clampedAppendHeight
        let slice = sliceRows(from: bgra, width: width, startRow: appendStart, endRow: clampedEnd)
        bodyStrips.append(Strip(height: clampedAppendHeight, bgra: slice))
        bodyHeight += clampedAppendHeight

        if newFooter > 0 {
            let footerData = sliceRows(from: bgra, width: width, startRow: frameHeight - newFooter, endRow: frameHeight)
            footerStrip = Strip(height: newFooter, bgra: footerData)
        } else {
            footerStrip = nil
        }
        committedFooterHeight = newFooter
        if match.topMargin > 0 {
            lockedStickyTop = max(lockedStickyTop, match.topMargin)
        }
        lastCommitted = frame
        acceptedFrameCount += 1

        if totalHeight >= config.maxTotalPixelHeight {
            return .reachedHeightLimit(totalPixelSize: pixelSize)
        }
        return .stitched(addedPixels: clampedAppendHeight, totalPixelSize: pixelSize)
    }

    private func trimBodyTail(rows: Int) {
        var remaining = min(rows, bodyHeight)
        guard remaining > 0 else { return }
        let rowBytes = width * 4
        while remaining > 0, var last = bodyStrips.popLast() {
            if last.height <= remaining {
                remaining -= last.height
                bodyHeight -= last.height
            } else {
                let keepHeight = last.height - remaining
                last.bgra = last.bgra.prefix(keepHeight * rowBytes)
                bodyStrips.append(Strip(height: keepHeight, bgra: last.bgra))
                bodyHeight -= remaining
                remaining = 0
            }
        }
    }

    private func sliceRows(from bgra: Data, width: Int, startRow: Int, endRow: Int) -> Data {
        let rowBytes = width * 4
        let byteStart = startRow * rowBytes
        let byteEnd = endRow * rowBytes
        return Data(bgra[byteStart..<byteEnd])
    }

    // MARK: - Frame Analysis & Overlap Matching

    private func analyzeFrame(bgra: Data, width: Int, height: Int) -> AnalyzedFrame {
        let leftPad = min(4, width / 16)
        let rightPad = min(
            config.maxRightScrollbarIgnorePixels,
            max(4, Int((Double(width) * config.rightScrollbarIgnoreFraction).rounded()))
        )
        let activeLeft = leftPad
        let activeRight = max(activeLeft + 1, width - rightPad)
        let activeWidth = activeRight - activeLeft
        let colCount = min(96, max(16, activeWidth))

        var sampleCols = [Int](repeating: 0, count: colCount)
        if colCount == 1 {
            sampleCols[0] = activeLeft
        } else {
            let span = Double(activeWidth - 1)
            for i in 0..<colCount {
                sampleCols[i] = activeLeft + Int((span * Double(i) / Double(colCount - 1)).rounded())
            }
        }

        let bands = Self.bandCount
        var luma = [UInt8](repeating: 0, count: height * colCount)
        var bandProfile = [Float](repeating: 0, count: height * bands)
        var rowEnergy = [Float](repeating: 0, count: height)
        var rowMean = [Float](repeating: 0, count: height)
        let rowBytes = width * 4

        var bandCounts = [Float](repeating: 0, count: bands)
        var colToBand = [Int](repeating: 0, count: colCount)
        for c in 0..<colCount {
            let bIdx = min(bands - 1, (c * bands) / colCount)
            colToBand[c] = bIdx
            bandCounts[bIdx] += 1
        }

        bgra.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<height {
                let srcRow = base.advanced(by: y * rowBytes)
                let dstRowOffset = y * colCount
                let bandOffset = y * bands
                var sumLuma = 0
                var sumEdge = 0
                var prevL = 0
                for c in 0..<colCount {
                    let px = sampleCols[c] * 4
                    let b = Int(srcRow[px])
                    let g = Int(srcRow[px + 1])
                    let r = Int(srcRow[px + 2])
                    let l = (77 * r + 150 * g + 29 * b) >> 8
                    luma[dstRowOffset + c] = UInt8(clamping: l)
                    bandProfile[bandOffset + colToBand[c]] += Float(l)
                    sumLuma += l
                    if c > 0 {
                        sumEdge += abs(l - prevL)
                    }
                    prevL = l
                }
                for bIdx in 0..<bands where bandCounts[bIdx] > 0 {
                    bandProfile[bandOffset + bIdx] /= bandCounts[bIdx]
                }
                rowMean[y] = Float(sumLuma) / Float(colCount)
                rowEnergy[y] = Float(sumEdge) / Float(max(1, colCount - 1))
            }
        }

        for y in 1..<height {
            rowEnergy[y] += abs(rowMean[y] - rowMean[y - 1])
        }

        return AnalyzedFrame(
            width: width,
            height: height,
            bgra: bgra,
            sampleCols: sampleCols,
            luma: luma,
            bandProfile: bandProfile,
            rowEnergy: rowEnergy,
            rowMean: rowMean
        )
    }

    private func computeSameRowDiffs(prev: AnalyzedFrame, curr: AnalyzedFrame) -> [Double] {
        let h = prev.height
        let cols = prev.sampleCols.count
        var diffs = [Double](repeating: 0, count: h)
        let invCols = 1.0 / Double(max(1, cols))
        prev.luma.withUnsafeBufferPointer { pBuf in
            curr.luma.withUnsafeBufferPointer { cBuf in
                for y in 0..<h {
                    let off = y * cols
                    var sum = 0
                    for c in 0..<cols {
                        sum += abs(Int(pBuf[off + c]) - Int(cBuf[off + c]))
                    }
                    diffs[y] = Double(sum) * invCols
                }
            }
        }
        return diffs
    }

    private func detectStickyBands(sameRowDiffs: [Double], frame: AnalyzedFrame) -> (top: Int, bottom: Int) {
        let h = sameRowDiffs.count
        let maxTop = Int(Double(h) * 0.35)
        let maxBottom = Int(Double(h) * 0.25)

        var top = 0
        while top < maxTop && sameRowDiffs[top] <= 2.5 {
            top += 1
        }
        if top < 6 || !hasTexture(in: frame, rows: 0..<top) {
            top = 0
        }

        var bottom = 0
        while bottom < maxBottom && sameRowDiffs[h - 1 - bottom] <= 2.5 {
            bottom += 1
        }
        if bottom < 6 || !hasTexture(in: frame, rows: (h - bottom)..<h) {
            bottom = 0
        }

        return (top, bottom)
    }

    private func hasTexture(in frame: AnalyzedFrame, rows: Range<Int>) -> Bool {
        guard !rows.isEmpty else { return false }
        var maxEnergy: Float = 0
        var minMean: Float = 255
        var maxMean: Float = 0
        for y in rows {
            if frame.rowEnergy[y] > maxEnergy { maxEnergy = frame.rowEnergy[y] }
            if frame.rowMean[y] < minMean { minMean = frame.rowMean[y] }
            if frame.rowMean[y] > maxMean { maxMean = frame.rowMean[y] }
        }
        return maxEnergy >= 2.0 || (maxMean - minMean) >= 4.0
    }

    private func findBestMatch(
        prev: AnalyzedFrame,
        curr: AnalyzedFrame,
        sameRowDiffs: [Double]
    ) -> MatchCandidate? {
        let detected = detectStickyBands(sameRowDiffs: sameRowDiffs, frame: curr)

        // Hypothesis 1: Plain scroll with no sticky header/footer (prefer when clean and exact).
        let plainMatch = searchOverlap(prev: prev, curr: curr, topMargin: 0, bottomMargin: 0)
        if let plainMatch, plainMatch.rgbMAD <= 2.2, plainMatch.ncc >= 0.96, committedFooterHeight == 0, lockedStickyTop == 0 {
            return plainMatch
        }

        // Build deduplicated margin hypotheses.
        var hypotheses: [(Int, Int)] = []
        func addHypothesis(_ t: Int, _ b: Int) {
            if !hypotheses.contains(where: { $0.0 == t && $0.1 == b }) {
                hypotheses.append((t, b))
            }
        }
        if lockedStickyTop > 0 || committedFooterHeight > 0 {
            addHypothesis(lockedStickyTop, committedFooterHeight)
        }
        if detected.top > 0 || detected.bottom > 0 {
            addHypothesis(detected.top, detected.bottom)
            if detected.top > 0 && detected.bottom > 0 {
                addHypothesis(detected.top, 0)
                addHypothesis(0, detected.bottom)
            }
            if lockedStickyTop > 0 || committedFooterHeight > 0 {
                addHypothesis(max(lockedStickyTop, detected.top), max(committedFooterHeight, detected.bottom))
            }
        }

        var best = plainMatch
        for (top, bottom) in hypotheses {
            guard let candidate = searchOverlap(prev: prev, curr: curr, topMargin: top, bottomMargin: bottom) else {
                continue
            }
            if let currentBest = best {
                let isLockedMatch = (top == lockedStickyTop && bottom == committedFooterHeight)
                let marginGain = currentBest.rgbMAD - candidate.rgbMAD
                let nccGain = candidate.ncc - currentBest.ncc
                if (isLockedMatch && candidate.rgbMAD <= currentBest.rgbMAD + 0.5)
                    || marginGain > 1.5
                    || (nccGain > 0.05 && candidate.rgbMAD <= currentBest.rgbMAD + 0.5) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    private func searchOverlap(
        prev: AnalyzedFrame,
        curr: AnalyzedFrame,
        topMargin: Int,
        bottomMargin: Int
    ) -> MatchCandidate? {
        let h = prev.height
        let activeTop = topMargin
        let activeBottom = h - bottomMargin
        let activeHeight = activeBottom - activeTop
        guard activeHeight >= max(48, h / 3) else { return nil }

        let minShift = config.minShiftPixels
        let minOverlap = max(32, activeHeight / 6)
        let maxShift = min(activeHeight - minOverlap, Int(Double(activeHeight) * config.maxShiftFraction))
        guard maxShift >= minShift else { return nil }

        // Stage 1: Exhaustive 1 px pre-filter using 8-band horizontal luminance profiles.
        // Never misses any exact integer pixel shift regardless of sharp text/lines.
        let maxCandidates = 8
        var topCandidates: [(shift: Int, score: Float)] = []
        topCandidates.reserveCapacity(maxCandidates + 1)

        let bands = Self.bandCount
        prev.bandProfile.withUnsafeBufferPointer { pProf in
            curr.bandProfile.withUnsafeBufferPointer { cProf in
                for dy in minShift...maxShift {
                    let overlap = activeHeight - dy
                    let rowStep = max(1, overlap / 32)
                    var diffSum: Float = 0
                    var rowCount = 0
                    var i = 0
                    while i < overlap {
                        let cOff = (activeTop + i) * bands
                        let pOff = (activeTop + i + dy) * bands
                        diffSum += abs(pProf[pOff] - cProf[cOff])
                            + abs(pProf[pOff + 1] - cProf[cOff + 1])
                            + abs(pProf[pOff + 2] - cProf[cOff + 2])
                            + abs(pProf[pOff + 3] - cProf[cOff + 3])
                            + abs(pProf[pOff + 4] - cProf[cOff + 4])
                            + abs(pProf[pOff + 5] - cProf[cOff + 5])
                            + abs(pProf[pOff + 6] - cProf[cOff + 6])
                            + abs(pProf[pOff + 7] - cProf[cOff + 7])
                        rowCount += 1
                        i += rowStep
                    }
                    let score = diffSum / Float(max(1, rowCount * bands))
                    if topCandidates.count < maxCandidates {
                        topCandidates.append((dy, score))
                        topCandidates.sort { $0.score < $1.score }
                    } else if score < topCandidates[maxCandidates - 1].score {
                        topCandidates[maxCandidates - 1] = (dy, score)
                        topCandidates.sort { $0.score < $1.score }
                    }
                }
            }
        }

        guard !topCandidates.isEmpty else { return nil }

        // Stage 2: Exact 2D luminance MAD + Pearson NCC verification on top candidates (and ±1 px neighbors).
        var tested = Set<Int>()
        var bestMatch: (shift: Int, mad: Double, ncc: Double)?

        for cand in topCandidates {
            let lo = max(minShift, cand.shift - 1)
            let hi = min(maxShift, cand.shift + 1)
            for s in lo...hi where tested.insert(s).inserted {
                let metrics = lumaOverlapMetrics(
                    prev: prev,
                    curr: curr,
                    top: activeTop,
                    bottom: activeBottom,
                    shift: s,
                    maxSampleRows: 64
                )
                guard metrics.hasVariation,
                      metrics.mad <= config.maxMeanAbsoluteDiff,
                      metrics.ncc >= config.minNormalizedCorrelation else {
                    continue
                }
                if let current = bestMatch {
                    // Prefer clearly better match; on near-ties (e.g. repeating list rows), prefer smaller shift.
                    let betterMAD = metrics.mad < current.mad - 0.25
                    let similarMAD = abs(metrics.mad - current.mad) <= 0.25
                    if betterMAD || (similarMAD && (metrics.ncc > current.ncc + 0.01 || (abs(metrics.ncc - current.ncc) <= 0.01 && s < current.shift))) {
                        bestMatch = (s, metrics.mad, metrics.ncc)
                    }
                } else {
                    bestMatch = (s, metrics.mad, metrics.ncc)
                }
            }
        }

        guard let verified = bestMatch else { return nil }

        // Stage 3: Full RGB MAD verification (catches isoluminant color shifts).
        let rgbMAD = rgbOverlapMAD(
            prev: prev,
            curr: curr,
            top: activeTop,
            bottom: activeBottom,
            shift: verified.shift,
            maxSampleRows: 48
        )
        guard rgbMAD <= config.maxMeanAbsoluteDiff else {
            return nil
        }

        return MatchCandidate(
            shift: verified.shift,
            topMargin: topMargin,
            bottomMargin: bottomMargin,
            rgbMAD: rgbMAD,
            ncc: verified.ncc,
            overlapHeight: activeHeight - verified.shift
        )
    }

    /// Computes 2D luminance MAD, Pearson normalized cross-correlation (NCC), and vertical variation guard.
    private func lumaOverlapMetrics(
        prev: AnalyzedFrame,
        curr: AnalyzedFrame,
        top: Int,
        bottom: Int,
        shift: Int,
        maxSampleRows: Int
    ) -> (mad: Double, ncc: Double, hasVariation: Bool) {
        let overlap = bottom - top - shift
        guard overlap > 0 else { return (Double.greatestFiniteMagnitude, -1, false) }

        let cols = prev.sampleCols.count
        let rowStep = max(1, overlap / maxSampleRows)

        var sumAbsDiff = 0.0
        var sumP = 0.0
        var sumC = 0.0
        var sumPP = 0.0
        var sumCC = 0.0
        var sumPC = 0.0
        var count = 0

        // Track vertical variation across sampled rows to reject flat solid-color overlaps.
        var verticalChangeCount = 0
        var lastRowMean = -1.0

        prev.luma.withUnsafeBufferPointer { pBuf in
            curr.luma.withUnsafeBufferPointer { cBuf in
                var i = 0
                while i < overlap {
                    let cy = top + i
                    let py = cy + shift
                    let pOff = py * cols
                    let cOff = cy * cols
                    var rowCSum = 0
                    for c in 0..<cols {
                        let pVal = Double(pBuf[pOff + c])
                        let cVal = Double(cBuf[cOff + c])
                        sumAbsDiff += abs(pVal - cVal)
                        sumP += pVal
                        sumC += cVal
                        sumPP += pVal * pVal
                        sumCC += cVal * cVal
                        sumPC += pVal * cVal
                        rowCSum += Int(cBuf[cOff + c])
                    }
                    count += cols
                    let rMean = Double(rowCSum) / Double(max(1, cols))
                    if lastRowMean >= 0 && abs(rMean - lastRowMean) >= 1.0 {
                        verticalChangeCount += 1
                    }
                    lastRowMean = rMean
                    i += rowStep
                }
            }
        }

        guard count > 0 else { return (Double.greatestFiniteMagnitude, -1, false) }
        let n = Double(count)
        let mad = sumAbsDiff / n
        let varP = sumPP - (sumP * sumP) / n
        let varC = sumCC - (sumC * sumC) / n
        let denom = sqrt(max(0.0, varP * varC))
        let hasSpatialVariance = varP > n * 4.0 && varC > n * 4.0
        let ncc = denom > 1e-6 ? (sumPC - (sumP * sumC) / n) / denom : 0.0
        let hasVariation = hasSpatialVariance && (verticalChangeCount >= 1 || overlapHasVerticalRowDiff(curr: curr, rows: top..<(bottom - shift)))
        return (mad, ncc, hasVariation)
    }

    private func overlapHasVerticalRowDiff(curr: AnalyzedFrame, rows: Range<Int>) -> Bool {
        guard rows.count >= 4 else { return false }
        let cols = curr.sampleCols.count
        let step = max(1, rows.count / 24)
        var changes = 0
        var prevY = rows.lowerBound
        curr.luma.withUnsafeBufferPointer { buf in
            var y = rows.lowerBound + step
            while y < rows.upperBound {
                var diff = 0
                let a = prevY * cols
                let b = y * cols
                for c in 0..<cols {
                    diff += abs(Int(buf[a + c]) - Int(buf[b + c]))
                }
                if Double(diff) / Double(max(1, cols)) >= 1.5 {
                    changes += 1
                    if changes >= 2 { return }
                }
                prevY = y
                y += step
            }
        }
        return changes >= 2
    }

    private func rgbOverlapMAD(
        prev: AnalyzedFrame,
        curr: AnalyzedFrame,
        top: Int,
        bottom: Int,
        shift: Int,
        maxSampleRows: Int
    ) -> Double {
        let overlap = bottom - top - shift
        guard overlap > 0 else { return Double.greatestFiniteMagnitude }
        let rowStep = max(1, overlap / maxSampleRows)
        let rowBytes = prev.width * 4
        let cols = prev.sampleCols

        var totalDiff = 0.0
        var sampleCount = 0

        prev.bgra.withUnsafeBytes { pRaw in
            curr.bgra.withUnsafeBytes { cRaw in
                guard let pBase = pRaw.bindMemory(to: UInt8.self).baseAddress,
                      let cBase = cRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                var i = 0
                while i < overlap {
                    let cy = top + i
                    let py = cy + shift
                    let pRow = pBase.advanced(by: py * rowBytes)
                    let cRow = cBase.advanced(by: cy * rowBytes)
                    for x in cols {
                        let px = x * 4
                        totalDiff += Double(abs(Int(pRow[px]) - Int(cRow[px])))
                        totalDiff += Double(abs(Int(pRow[px + 1]) - Int(cRow[px + 1])))
                        totalDiff += Double(abs(Int(pRow[px + 2]) - Int(cRow[px + 2])))
                        sampleCount += 3
                    }
                    i += rowStep
                }
            }
        }
        return sampleCount > 0 ? totalDiff / Double(sampleCount) : Double.greatestFiniteMagnitude
    }

    // MARK: - CoreGraphics Conversion Helpers

    private static let bgraBitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

    private static func extractTightBGRA(from image: CGImage, colorSpace: CGColorSpace) -> Data? {
        let width = image.width
        let height = image.height
        let rowBytes = width * 4
        var data = Data(count: rowBytes * height)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: rowBytes,
                    space: colorSpace,
                    bitmapInfo: bgraBitmapInfo.rawValue
                  ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? data : nil
    }

    private static func makeCGImage(fromBGRA data: Data, width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bgraBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
