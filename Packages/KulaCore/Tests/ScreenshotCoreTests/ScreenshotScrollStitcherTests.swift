import CoreGraphics
import Foundation
import Testing
@testable import ScreenshotCore

@Suite("ScreenshotScrollStitcher")
struct ScreenshotScrollStitcherTests {
    @Test func hardHeightLimitAndConsumingExport() {
        #expect(ScreenshotScrollStitchConfig().maxTotalPixelHeight == 16_000)
        let stitcher = ScreenshotScrollStitcher(config: .init(maxTotalPixelHeight: 30_000))
        let oversized = Self.makeSyntheticDocument(width: 100, height: 16_001)
        #expect(stitcher.append(image: oversized) == .reachedHeightLimit(totalPixelSize: CGSize(width: 100, height: 16_000)))
        let result = stitcher.takeStitchedImage()
        #expect(result?.height == 16_000)
        #expect(stitcher.isEmpty && stitcher.totalHeight == 0 && stitcher.makePreviewImage() == nil)
    }

    // MARK: - Synthetic Document Helpers

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

    /// Renders a deterministic, richly textured tall document image (simulated cards, text bars, dividers).
    private static func makeSyntheticDocument(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 245, count: width * height * 4)
        for y in 0..<height {
            let band = y / 24
            let inBand = y % 24
            let rowHash = UInt64((band &* 2654435761) &+ 1013904223)
            let accentR = UInt8(40 + (rowHash % 180))
            let accentG = UInt8(40 + ((rowHash >> 8) % 180))
            let accentB = UInt8(40 + ((rowHash >> 16) % 180))
            let barWidth = Int(40 + (rowHash >> 24) % UInt64(max(20, width - 90)))

            for x in 0..<width {
                let off = (y * width + x) * 4
                var r: UInt8 = 248
                var g: UInt8 = 248
                var b: UInt8 = 250

                if inBand == 0 {
                    // Subtle separator line.
                    r = 215; g = 218; b = 224
                } else if inBand >= 5 && inBand <= 18 {
                    if x >= 16 && x < 28 {
                        // Colored avatar/dot.
                        r = accentR; g = accentG; b = accentB
                    } else if x >= 36 && x < 36 + barWidth {
                        // Simulated varied text stroke pattern.
                        let wordHash = ((x / 7) ^ (band * 31) ^ (inBand * 13)) & 7
                        if wordHash != 0 {
                            r = UInt8(30 + (band * 17) % 60)
                            g = UInt8(35 + (band * 23) % 60)
                            b = UInt8(45 + (band * 29) % 60)
                        }
                    }
                }
                bytes[off] = b
                bytes[off + 1] = g
                bytes[off + 2] = r
                bytes[off + 3] = 255
            }
        }
        return makeImage(fromBGRA: bytes, width: width, height: height)
    }

    private static func cropViewport(
        from document: CGImage,
        scrollY: Int,
        viewportHeight: Int,
        stickyHeaderHeight: Int = 0,
        stickyFooterHeight: Int = 0,
        scrollbarThumbY: Int? = nil
    ) -> CGImage {
        let w = document.width
        let totalH = viewportHeight
        var out = [UInt8](repeating: 255, count: w * totalH * 4)

        let docData = extractBGRA(document)
        let rowBytes = w * 4

        // Fill middle scrolling region.
        let bodyStart = stickyHeaderHeight
        let bodyEnd = totalH - stickyFooterHeight
        for y in bodyStart..<bodyEnd {
            let srcY = min(document.height - 1, max(0, scrollY + (y - bodyStart)))
            let dstOff = y * rowBytes
            let srcOff = srcY * rowBytes
            out.replaceSubrange(dstOff..<(dstOff + rowBytes), with: docData[srcOff..<(srcOff + rowBytes)])
        }

        // Paint sticky header chrome (fixed dark bar with distinctive stripe).
        for y in 0..<stickyHeaderHeight {
            for x in 0..<w {
                let off = y * rowBytes + x * 4
                let isBadge = (x >= 20 && x < 90 && y >= 10 && y < stickyHeaderHeight - 10)
                out[off] = isBadge ? 220 : 52
                out[off + 1] = isBadge ? 140 : 42
                out[off + 2] = isBadge ? 70 : 38
                out[off + 3] = 255
            }
        }

        // Paint sticky footer chrome.
        for y in (totalH - stickyFooterHeight)..<totalH {
            for x in 0..<w {
                let off = y * rowBytes + x * 4
                let isButton = (x >= w - 100 && x < w - 24 && y >= totalH - stickyFooterHeight + 6 && y < totalH - 6)
                out[off] = isButton ? 240 : 44
                out[off + 1] = isButton ? 180 : 46
                out[off + 2] = isButton ? 60 : 50
                out[off + 3] = 255
            }
        }

        // Optional moving overlay scrollbar on the rightmost 10 px.
        if let thumbY = scrollbarThumbY {
            let thumbH = 44
            for y in max(0, thumbY)..<min(totalH, thumbY + thumbH) {
                for x in max(0, w - 10)..<(w - 2) {
                    let off = y * rowBytes + x * 4
                    out[off] = 120; out[off + 1] = 120; out[off + 2] = 120; out[off + 3] = 255
                }
            }
        }

        return makeImage(fromBGRA: out, width: w, height: totalH)
    }

    private static func extractBGRA(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private static func makeImage(fromBGRA bytes: [UInt8], width: Int, height: Int) -> CGImage {
        let data = Data(bytes)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    // MARK: - Tests

    @Test("Plain vertical scrolling stitches pixel-accurately across multiple frames")
    func plainVerticalStitching() {
        let doc = Self.makeSyntheticDocument(width: 320, height: 900)
        let stitcher = ScreenshotScrollStitcher()

        let offsets = [0, 75, 160, 260, 340, 460]
        let viewportH = 300

        for (index, scrollY) in offsets.enumerated() {
            let frame = Self.cropViewport(from: doc, scrollY: scrollY, viewportHeight: viewportH)
            let outcome = stitcher.append(image: frame)
            if index == 0 {
                #expect(outcome == .initial(pixelSize: CGSize(width: 320, height: 300)))
            } else {
                let expectedAdded = scrollY - offsets[index - 1]
                let expectedTotal = viewportH + scrollY
                #expect(outcome == .stitched(addedPixels: expectedAdded, totalPixelSize: CGSize(width: 320, height: expectedTotal)))
            }
        }

        let stitched = stitcher.makeStitchedImage()
        #expect(stitched != nil)
        #expect(stitched?.width == 320)
        #expect(stitched?.height == 760)
        #expect(stitcher.frameCount == offsets.count)

        // Verify exact pixel match against ground truth document[0..<760].
        let expectedBytes = Array(Self.extractBGRA(doc).prefix(320 * 760 * 4))
        let actualBytes = Self.extractBGRA(stitched!)
        #expect(actualBytes == expectedBytes)
    }

    @Test("Duplicate frames and upward scrolls are ignored until scrolling resumes downward")
    func ignoresStaticAndUpwardFrames() {
        let doc = Self.makeSyntheticDocument(width: 300, height: 800)
        let stitcher = ScreenshotScrollStitcher()

        let f0 = Self.cropViewport(from: doc, scrollY: 0, viewportHeight: 280)
        let f1 = Self.cropViewport(from: doc, scrollY: 80, viewportHeight: 280)
        let fUp = Self.cropViewport(from: doc, scrollY: 40, viewportHeight: 280)
        let f2 = Self.cropViewport(from: doc, scrollY: 160, viewportHeight: 280)

        #expect(stitcher.append(image: f0) == .initial(pixelSize: CGSize(width: 300, height: 280)))
        #expect(stitcher.append(image: f0) == .unchanged)
        #expect(stitcher.append(image: f1) == .stitched(addedPixels: 80, totalPixelSize: CGSize(width: 300, height: 360)))
        #expect(stitcher.append(image: f1) == .unchanged)
        #expect(stitcher.append(image: fUp) == .unchanged)
        #expect(stitcher.append(image: f2) == .stitched(addedPixels: 80, totalPixelSize: CGSize(width: 300, height: 440)))
        #expect(stitcher.totalHeight == 440)
    }

    @Test("Sticky header and sticky footer are kept once while interior scrolls cleanly")
    func stickyHeaderAndFooterStitching() {
        let doc = Self.makeSyntheticDocument(width: 340, height: 900)
        let stitcher = ScreenshotScrollStitcher()

        let headerH = 40
        let footerH = 30
        let viewportH = 320
        let offsets = [0, 70, 150, 220]

        for (index, scrollY) in offsets.enumerated() {
            let frame = Self.cropViewport(
                from: doc,
                scrollY: scrollY,
                viewportHeight: viewportH,
                stickyHeaderHeight: headerH,
                stickyFooterHeight: footerH
            )
            let outcome = stitcher.append(image: frame)
            if index == 0 {
                #expect(outcome == .initial(pixelSize: CGSize(width: 340, height: viewportH)))
            } else {
                let expectedAdded = scrollY - offsets[index - 1]
                let expectedTotal = viewportH + scrollY
                #expect(outcome == .stitched(addedPixels: expectedAdded, totalPixelSize: CGSize(width: 340, height: expectedTotal)))
            }
        }

        let stitched = stitcher.makeStitchedImage()
        #expect(stitched?.width == 340)
        #expect(stitched?.height == viewportH + 220)
    }

    @Test("Moving right-edge overlay scrollbar does not disrupt overlap matching")
    func ignoresMovingOverlayScrollbar() {
        let doc = Self.makeSyntheticDocument(width: 360, height: 900)
        let stitcher = ScreenshotScrollStitcher()

        let f0 = Self.cropViewport(from: doc, scrollY: 0, viewportHeight: 300, scrollbarThumbY: 10)
        let f1 = Self.cropViewport(from: doc, scrollY: 90, viewportHeight: 300, scrollbarThumbY: 60)
        let f2 = Self.cropViewport(from: doc, scrollY: 185, viewportHeight: 300, scrollbarThumbY: 115)

        #expect(stitcher.append(image: f0) == .initial(pixelSize: CGSize(width: 360, height: 300)))
        #expect(stitcher.append(image: f1) == .stitched(addedPixels: 90, totalPixelSize: CGSize(width: 360, height: 390)))
        #expect(stitcher.append(image: f2) == .stitched(addedPixels: 95, totalPixelSize: CGSize(width: 360, height: 485)))
    }

    @Test("Too-fast scroll reports scrollTooFast and recovers cleanly on next overlapping frame")
    func tooFastJumpAndRecovery() {
        let doc = Self.makeSyntheticDocument(width: 300, height: 1200)
        let stitcher = ScreenshotScrollStitcher()

        let f0 = Self.cropViewport(from: doc, scrollY: 0, viewportHeight: 260)
        let fJump = Self.cropViewport(from: doc, scrollY: 500, viewportHeight: 260)
        let fRecover = Self.cropViewport(from: doc, scrollY: 100, viewportHeight: 260)

        #expect(stitcher.append(image: f0) == .initial(pixelSize: CGSize(width: 300, height: 260)))
        #expect(stitcher.append(image: fJump) == .scrollTooFast)
        #expect(stitcher.totalHeight == 260)
        #expect(stitcher.append(image: fRecover) == .stitched(addedPixels: 100, totalPixelSize: CGSize(width: 300, height: 360)))
    }

    @Test("Height limit cap, preview image generation, and reset")
    func heightLimitPreviewAndReset() {
        let doc = Self.makeSyntheticDocument(width: 300, height: 900)
        let config = ScreenshotScrollStitchConfig(maxTotalPixelHeight: 400)
        let stitcher = ScreenshotScrollStitcher(config: config)

        let f0 = Self.cropViewport(from: doc, scrollY: 0, viewportHeight: 260)
        let f1 = Self.cropViewport(from: doc, scrollY: 100, viewportHeight: 260)
        let f2 = Self.cropViewport(from: doc, scrollY: 200, viewportHeight: 260)

        #expect(stitcher.append(image: f0) == .initial(pixelSize: CGSize(width: 300, height: 260)))
        #expect(stitcher.append(image: f1) == .stitched(addedPixels: 100, totalPixelSize: CGSize(width: 300, height: 360)))
        #expect(stitcher.append(image: f2) == .reachedHeightLimit(totalPixelSize: CGSize(width: 300, height: 400)))

        let preview = stitcher.makePreviewImage(maxWidth: 150, maxHeight: 1000)
        #expect(preview != nil)
        #expect(preview?.width == 150)
        #expect(preview?.height == 200)

        stitcher.reset()
        #expect(stitcher.isEmpty)
        #expect(stitcher.totalHeight == 0)
        #expect(stitcher.makeStitchedImage() == nil)
    }
}
