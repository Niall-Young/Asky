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
}
