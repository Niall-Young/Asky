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

    public static func samplePixel(in image: CGImage, x: Int, y: Int) -> SampledRGB? {
        guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
        guard let oneByOne = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var rgba: [UInt8] = [0, 0, 0, 0]
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &rgba,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.draw(oneByOne, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return SampledRGB(red: rgba[0], green: rgba[1], blue: rgba[2])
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
}
