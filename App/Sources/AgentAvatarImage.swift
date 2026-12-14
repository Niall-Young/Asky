import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Store only a bounded, re-encoded thumbnail, never a file reference or the original metadata.
struct AgentAvatarImage: Codable, Equatable, Sendable {
    enum ImportError: LocalizedError {
        case format, size, dimensions, background

        var errorDescription: String? {
            switch self {
            case .format: NSLocalizedString("请选择有效的静态 PNG 图片", comment: "")
            case .size: NSLocalizedString("图片大小不能超过 5 MB", comment: "")
            case .dimensions: NSLocalizedString("图片宽和高均须为 128–2048 像素", comment: "")
            case .background: NSLocalizedString("请选择背景透明且主体可见的 PNG 图片", comment: "")
            }
        }
    }

    static let maxBytes = 5 * 1024 * 1024
    static let thumbnailSize = 512
    let image: CGImage
    private let png: Data

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.png == rhs.png }

    static func load(from url: URL) throws -> Self {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true else { throw ImportError.format }
        guard (info.fileSize ?? 0) <= maxBytes else { throw ImportError.size }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try Self(importing: file.read(upToCount: maxBytes + 1) ?? Data())
    }

    init(importing data: Data) throws {
        image = try Self.decode(data, stored: false)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw ImportError.format }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImportError.format }
        png = output as Data
    }

    init(from decoder: Decoder) throws {
        png = try decoder.singleValueContainer().decode(Data.self)
        image = try Self.decode(png, stored: true)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(png)
    }

    private static func decode(_ data: Data, stored: Bool) throws -> CGImage {
        guard data.count <= maxBytes else { throw ImportError.size }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw ImportError.format }
        // A wide or tall image may have a shorter side of 32 px after downsampling.
        let range = stored ? 32...thumbnailSize : 128...2048
        guard range.contains(width), range.contains(height) else { throw ImportError.dimensions }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(thumbnailSize, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw ImportError.format }
        guard hasTransparentBackground(image) else { throw ImportError.background }
        return image
    }

    /// An alpha channel alone also describes fully opaque PNGs and cutouts in an opaque rectangle.
    private static func hasTransparentBackground(_ image: CGImage) -> Bool {
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var clear = 0, visible = 0, clearEdge = 0
        for y in 0..<h {
            for x in 0..<w {
                let alpha = bytes[(y * w + x) * 4 + 3]
                if alpha <= 8 {
                    clear += 1
                    if x == 0 || x == w - 1 || y == 0 || y == h - 1 { clearEdge += 1 }
                } else if alpha >= 64 {
                    visible += 1
                }
            }
        }
        return clear * 100 >= w * h && visible * 100 >= w * h && clearEdge * 10 >= 2 * (w + h) - 4
    }
}
