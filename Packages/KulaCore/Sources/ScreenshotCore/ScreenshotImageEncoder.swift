import CoreGraphics
import Foundation
import ImageIO

public enum ScreenshotImageEncoderError: Error, LocalizedError, Sendable {
    case destinationCreationFailed(ScreenshotExportFormat)
    case finalizationFailed(ScreenshotExportFormat)

    public var errorDescription: String? {
        switch self {
        case .destinationCreationFailed(let format):
            return "无法创建 \(format.displayName) 图像编码器"
        case .finalizationFailed(let format):
            return "无法写入 \(format.displayName) 图像数据"
        }
    }
}

/// Native ImageIO encoder, cropper, and pixel sampler for captured `CGImage` frames.
public enum ScreenshotImageEncoder {
    public static func encode(
        _ image: CGImage,
        format: ScreenshotExportFormat,
        quality: Double = 0.92,
        dpi: Double = 144.0
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            format.utTypeIdentifier as CFString,
            1,
            nil
        ) else {
            throw ScreenshotImageEncoderError.destinationCreationFailed(format)
        }

        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0.1), 1.0)
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenshotImageEncoderError.finalizationFailed(format)
        }
        return data as Data
    }

    public static func crop(
        _ image: CGImage,
        selectionInScreen: CGRect,
        screenFrame: CGRect
    ) -> CGImage? {
        let pixelSize = CGSize(width: image.width, height: image.height)
        guard let cropRect = ScreenshotCropGeometry.pixelCropRect(
            selectionInScreen: selectionInScreen,
            screenFrame: screenFrame,
            imagePixelSize: pixelSize
        ) else {
            return nil
        }
        return image.cropping(to: cropRect)
    }

    /// Samples a single pixel's sRGB color at `pointInScreen` from a frozen display `CGImage`.
    public static func sampleColor(
        in image: CGImage,
        at pointInScreen: CGPoint,
        screenFrame: CGRect
    ) -> SampledRGB? {
        let pixelSize = CGSize(width: image.width, height: image.height)
        guard let pixel = ScreenshotCropGeometry.pixelPoint(
            for: pointInScreen,
            screenFrame: screenFrame,
            imagePixelSize: pixelSize
        ) else {
            return nil
        }
        return samplePixel(in: image, x: pixel.x, y: pixel.y)
    }

    // One clipped sRGB context shared by the loupe and other sampling callers.
    // Serialize drawing and reading so no pointers outlive their backing storage.
    private final class PixelSampler: @unchecked Sendable {
        private let lock = NSLock()
        private let context = CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                      space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }

        func sample(_ image: CGImage, x: Int, y: Int) -> SampledRGB? {
            lock.lock()
            defer { lock.unlock() }
            guard let context, let rgba = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            // CGImage pixel indices start at top left, bitmap contexts at bottom left.
            context.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
            return SampledRGB(red: rgba[0], green: rgba[1], blue: rgba[2])
        }
    }

    private static let sampler = PixelSampler()

    public static func samplePixel(in image: CGImage, x: Int, y: Int) -> SampledRGB? {
        guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
        return sampler.sample(image, x: x, y: y)
    }

    public static func thumbnail(_ image: CGImage, maxEdge: Int = 600) -> CGImage? {
        guard image.width > 0, image.height > 0, maxEdge > 0 else { return nil }
        let scale = CGFloat(maxEdge) / CGFloat(max(image.width, image.height))
        guard scale < 1 else { return image }
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Trims outer transparent or low-alpha shadow padding (e.g. from ScreenCaptureKit single-window captures)
    /// so floating Pin windows wrap tightly around the visible window body without a hollow margin frame.
    public static func trimmingTransparentPadding(_ image: CGImage, alphaThreshold: UInt8 = 24) -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 2, height > 2 else { return image }

        let alphaInfo = image.alphaInfo
        let hasAlpha = alphaInfo != .none && alphaInfo != .noneSkipFirst && alphaInfo != .noneSkipLast
        guard hasAlpha else { return image }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        for y in 0..<height {
            let rowOffset = y * bytesPerRow
            for x in 0..<width {
                let alpha = buffer[rowOffset + x * 4 + 3]
                if alpha >= alphaThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else { return image }
        let trimmedWidth = maxX - minX + 1
        let trimmedHeight = maxY - minY + 1
        // Skip cropping when already tight (no meaningful transparent border).
        if minX == 0, minY == 0, trimmedWidth == width, trimmedHeight == height {
            return image
        }
        guard trimmedWidth >= 16, trimmedHeight >= 16 else { return image }
        let cropRect = CGRect(x: minX, y: minY, width: trimmedWidth, height: trimmedHeight)
        return image.cropping(to: cropRect) ?? image
    }

    /// Trims the trailing empty right/bottom slack from an oversized `scalesToFit = false` single-window
    /// shadow capture while keeping the window's horizontal shadow padding strictly left/right symmetric
    /// (`leftMargin == rightMargin`) and preserving every visible shadow pixel.
    public static func croppingPaddedShadowCapture(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 2, height > 2 else { return image }

        let alphaInfo = image.alphaInfo
        let hasAlpha = alphaInfo != .none && alphaInfo != .noneSkipFirst && alphaInfo != .noneSkipLast
        guard hasAlpha else { return image }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var anyMinX = width
        var anyMinY = height
        var anyMaxX = -1
        var anyMaxY = -1
        var bodyMinX = width
        var bodyMaxX = -1

        for y in 0..<height {
            let rowOffset = y * bytesPerRow
            for x in 0..<width {
                let alpha = buffer[rowOffset + x * 4 + 3]
                if alpha >= 1 {
                    if x < anyMinX { anyMinX = x }
                    if x > anyMaxX { anyMaxX = x }
                    if y < anyMinY { anyMinY = y }
                    if y > anyMaxY { anyMaxY = y }
                    if alpha >= 240 {
                        if x < bodyMinX { bodyMinX = x }
                        if x > bodyMaxX { bodyMaxX = x }
                    }
                }
            }
        }

        guard anyMaxX >= anyMinX, anyMaxY >= anyMinY else { return image }

        let fallbackWidth = min(width, anyMaxX + 1 + anyMinX)
        let cropWidth: Int
        if bodyMaxX >= bodyMinX, (bodyMaxX - bodyMinX + 1) >= 16 {
            let leftMargin = bodyMinX
            let symmetricWidth = bodyMaxX + 1 + leftMargin
            if symmetricWidth - 1 >= anyMaxX {
                cropWidth = min(width, symmetricWidth)
            } else {
                cropWidth = fallbackWidth
            }
        } else {
            cropWidth = fallbackWidth
        }

        let cropHeight = min(height, anyMaxY + 1 + anyMinY)
        if cropWidth == width, cropHeight == height {
            return image
        }
        guard cropWidth >= 16, cropHeight >= 16 else { return image }
        let cropRect = CGRect(x: 0, y: 0, width: cropWidth, height: cropHeight)
        return image.cropping(to: cropRect) ?? image
    }

    /// Preserves the real on-screen appearance of translucent (`NSGlassEffectView` / `NSVisualEffectView`)
    /// windows while keeping the exact rounded-corner alpha silhouette (and optional outer drop shadow)
    /// from ScreenCaptureKit's isolated single-window capture.
    ///
    /// Isolated `desktopIndependentWindow` captures render `behindWindow` backdrop materials against an
    /// empty black buffer, producing an opaque dark-gray interior. When the window is unobstructed on
    /// screen, substituting `displayCrop` inside the opaque silhouette of `windowMask` restores the true
    /// translucent/glass look without losing transparent rounded corners or native drop shadows.
    ///
    /// Pure alpha-only transparent windows (whose interior alpha is genuinely semi-transparent rather than
    /// opaque backdrop-baked) are returned unchanged from `shadowedWindow ?? windowMask`.
    public static func compositingDisplayWindowBackdrop(
        displayCrop: CGImage,
        windowMask: CGImage,
        shadowedWindow: CGImage?
    ) -> CGImage {
        let fallback = shadowedWindow ?? windowMask
        let cleanW = windowMask.width
        let cleanH = windowMask.height
        guard cleanW >= 4, cleanH >= 4,
              abs(displayCrop.width - cleanW) <= 4,
              abs(displayCrop.height - cleanH) <= 4 else {
            return fallback
        }

        let space = displayCrop.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let cleanBuf = renderPremultipliedRGBA(windowMask, width: cleanW, height: cleanH, space: space) else {
            return fallback
        }

        // Measure the opaque body silhouette of `windowMask`. Only windows whose interior is opaque
        // (standard windows and `CABackdropLayer`/Liquid Glass/`NSVisualEffectView` windows) should
        // substitute `displayCrop`; pure alpha-only transparent windows already keep true alpha.
        let opaqueThreshold: UInt8 = 245
        var visibleCount = 0
        var opaqueCount = 0
        var cleanMinX = cleanW
        var cleanMinY = cleanH
        var cleanMaxX = -1
        var cleanMaxY = -1
        let cleanBytesPerRow = cleanW * 4
        for y in 0..<cleanH {
            let row = y * cleanBytesPerRow
            for x in 0..<cleanW {
                let a = cleanBuf[row + x * 4 + 3]
                if a >= 8 {
                    visibleCount += 1
                    if a >= opaqueThreshold {
                        opaqueCount += 1
                        if x < cleanMinX { cleanMinX = x }
                        if x > cleanMaxX { cleanMaxX = x }
                        if y < cleanMinY { cleanMinY = y }
                        if y > cleanMaxY { cleanMaxY = y }
                    }
                }
            }
        }
        guard visibleCount > 0,
              opaqueCount * 10 >= visibleCount * 7,
              cleanMaxX >= cleanMinX,
              cleanMaxY >= cleanMinY else {
            return fallback
        }

        guard let cropBuf = renderPremultipliedRGBA(displayCrop, width: cleanW, height: cleanH, space: space) else {
            return fallback
        }

        let outW: Int
        let outH: Int
        let offsetX: Int
        let offsetY: Int
        var outBuf: [UInt8]
        let hasShadow: Bool

        if let shadowedWindow {
            outW = shadowedWindow.width
            outH = shadowedWindow.height
            guard outW >= cleanW, outH >= cleanH,
                  let framedBuf = renderPremultipliedRGBA(shadowedWindow, width: outW, height: outH, space: space) else {
                return fallback
            }
            var framedMinX = outW
            var framedMinY = outH
            var framedMaxX = -1
            var framedMaxY = -1
            let framedBytesPerRow = outW * 4
            for y in 0..<outH {
                let row = y * framedBytesPerRow
                for x in 0..<outW {
                    if framedBuf[row + x * 4 + 3] >= opaqueThreshold {
                        if x < framedMinX { framedMinX = x }
                        if x > framedMaxX { framedMaxX = x }
                        if y < framedMinY { framedMinY = y }
                        if y > framedMaxY { framedMaxY = y }
                    }
                }
            }
            guard framedMaxX >= framedMinX, framedMaxY >= framedMinY else {
                return fallback
            }
            let cleanBodyW = cleanMaxX - cleanMinX + 1
            let cleanBodyH = cleanMaxY - cleanMinY + 1
            let framedBodyW = framedMaxX - framedMinX + 1
            let framedBodyH = framedMaxY - framedMinY + 1
            guard abs(framedBodyW - cleanBodyW) <= 4, abs(framedBodyH - cleanBodyH) <= 4 else {
                return fallback
            }
            let rawOffsetX = framedMinX - cleanMinX + (framedBodyW - cleanBodyW) / 2
            let rawOffsetY = framedMinY - cleanMinY + (framedBodyH - cleanBodyH) / 2
            offsetX = min(max(0, rawOffsetX), outW - cleanW)
            offsetY = min(max(0, rawOffsetY), outH - cleanH)
            outBuf = framedBuf
            hasShadow = true
        } else {
            outW = cleanW
            outH = cleanH
            offsetX = 0
            offsetY = 0
            outBuf = [UInt8](repeating: 0, count: outW * outH * 4)
            hasShadow = false
        }

        let outBytesPerRow = outW * 4
        for cy in 0..<cleanH {
            let cRow = cy * cleanBytesPerRow
            let oRow = (cy + offsetY) * outBytesPerRow
            for cx in 0..<cleanW {
                let cOff = cRow + cx * 4
                let aClean = cleanBuf[cOff + 3]
                if aClean == 0 { continue }

                let oOff = oRow + (cx + offsetX) * 4
                let cropR = cropBuf[cOff]
                let cropG = cropBuf[cOff + 1]
                let cropB = cropBuf[cOff + 2]

                if aClean == 255 {
                    outBuf[oOff] = cropR
                    outBuf[oOff + 1] = cropG
                    outBuf[oOff + 2] = cropB
                    outBuf[oOff + 3] = 255
                } else {
                    let a = Int(aClean)
                    let fgR = (Int(cropR) * a + 127) / 255
                    let fgG = (Int(cropG) * a + 127) / 255
                    let fgB = (Int(cropB) * a + 127) / 255
                    if hasShadow {
                        let maxRemA = 255 - a
                        let remA = min(maxRemA, max(0, Int(outBuf[oOff + 3]) - a))
                        let remR = min(remA, max(0, Int(outBuf[oOff]) - Int(cleanBuf[cOff])))
                        let remG = min(remA, max(0, Int(outBuf[oOff + 1]) - Int(cleanBuf[cOff + 1])))
                        let remB = min(remA, max(0, Int(outBuf[oOff + 2]) - Int(cleanBuf[cOff + 2])))
                        let outA = min(255, a + remA)
                        outBuf[oOff] = UInt8(min(outA, fgR + remR))
                        outBuf[oOff + 1] = UInt8(min(outA, fgG + remG))
                        outBuf[oOff + 2] = UInt8(min(outA, fgB + remB))
                        outBuf[oOff + 3] = UInt8(outA)
                    } else {
                        outBuf[oOff] = UInt8(fgR)
                        outBuf[oOff + 1] = UInt8(fgG)
                        outBuf[oOff + 2] = UInt8(fgB)
                        outBuf[oOff + 3] = aClean
                    }
                }
            }
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let result: CGImage? = outBuf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: outW,
                    height: outH,
                    bitsPerComponent: 8,
                    bytesPerRow: outBytesPerRow,
                    space: space,
                    bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }
            return ctx.makeImage()
        }
        return result ?? fallback
    }

    private static func renderPremultipliedRGBA(
        _ image: CGImage,
        width: Int,
        height: Int,
        space: CGColorSpace
    ) -> [UInt8]? {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let ok: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }
}
