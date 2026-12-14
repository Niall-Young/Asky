import CryptoKit
import Foundation
import ImageIO
import LocalStore
import Observation
import UniformTypeIdentifiers

/// Store only a bounded, re-encoded thumbnail, never a file reference or the original metadata.
struct AgentAvatarImage: Codable, Equatable, Sendable {
    enum ImportError: LocalizedError {
        case format, size, dimensions, background, emptyCrop

        var errorDescription: String? {
            switch self {
            case .format: NSLocalizedString("请选择有效的静态 PNG 图片", comment: "")
            case .size: NSLocalizedString("图片大小不能超过 5 MB", comment: "")
            case .dimensions: NSLocalizedString("图片宽和高均须为 128–2048 像素", comment: "")
            case .emptyCrop: NSLocalizedString("请将伙伴移入裁剪框", comment: "")
            case .background: NSLocalizedString("请选择背景透明且主体可见的 PNG 图片", comment: "")
            }
        }
    }

    static let maxBytes = 5 * 1024 * 1024
    static let thumbnailSize = 512
    let image: CGImage
    private let png: Data
    let id: String

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.png == rhs.png }

    init(importing data: Data) throws {
        try self.init(thumbnail: Self.decode(data, stored: false))
    }

    static func source(at url: URL) throws -> CGImage {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try decode(file.read(upToCount: maxBytes + 1) ?? Data(), stored: false, limit: 2048)
    }

    init(cropping source: CGImage, to rect: CGRect) throws {
        guard rect.width == rect.height, rect.width.isFinite, rect.width >= 32 else { throw ImportError.dimensions }
        let visible = rect.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !visible.isEmpty, let crop = source.cropping(to: visible) else { throw ImportError.emptyCrop }
        let side = Int(min(rect.width, CGFloat(Self.thumbnailSize)))
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ImportError.format }
        context.interpolationQuality = .high
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        context.addEllipse(in: bounds)
        context.clip()
        // Preserve transparent margins. The crop uses top-left coordinates, Quartz uses bottom-left.
        let scale = bounds.width / rect.width
        context.draw(crop, in: CGRect(x: (visible.minX - rect.minX) * scale,
                                      y: (rect.maxY - visible.maxY) * scale,
                                      width: visible.width * scale, height: visible.height * scale))
        guard let image = context.makeImage(), Self.hasSubject(image, requireBackground: false)
        else { throw ImportError.emptyCrop }
        try self.init(thumbnail: image)
    }

    private init(thumbnail: CGImage) throws {
        image = thumbnail
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw ImportError.format }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImportError.format }
        png = output as Data
        id = Self.identifier(png)
    }

    init(from decoder: Decoder) throws {
        png = try decoder.singleValueContainer().decode(Data.self)
        image = try Self.decode(png, stored: true)
        id = Self.identifier(png)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(png)
    }

    private static func identifier(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private static func decode(_ data: Data, stored: Bool, limit: Int = thumbnailSize) throws -> CGImage {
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
            kCGImageSourceThumbnailMaxPixelSize: min(limit, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw ImportError.format }
        guard hasSubject(image, requireBackground: !stored) else { throw ImportError.background }
        return image
    }

    /// An alpha channel alone also describes fully opaque PNGs and cutouts in an opaque rectangle.
    private static func hasSubject(_ image: CGImage, requireBackground: Bool) -> Bool {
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
        // A close-up can fill its whole square even when the original has a transparent background.
        return visible * 100 >= w * h && (!requireBackground || (clear * 100 >= w * h && clearEdge * 10 >= 2 * (w + h) - 4))
    }
}

/// Keep the gallery out of general preferences so changing an unrelated setting never
/// re-encodes every PNG. Only the selected upload travels with the existing AI backup.
@MainActor @Observable
final class AgentAvatarLibrary {
    private nonisolated let store: LocalStore
    private nonisolated static let indexKey = "agent.avatarLibrary"
    private nonisolated func key(_ id: String) -> String { Self.indexKey + "." + id }
    private var storedIDs: [String]

    init(store: LocalStore) {
        self.store = store
        storedIDs = store.codableSetting(Self.indexKey, as: [String].self) ?? []
    }

    func ids(including previous: AgentAvatarImage?) -> [String] {
        var ids = storedIDs
        if let previous, !ids.contains(previous.id) { ids.append(previous.id) }
        return ids
    }

    nonisolated func image(id: String) -> AgentAvatarImage? {
        store.codableSetting(key(id), as: AgentAvatarImage.self)
    }

    func remove(_ image: AgentAvatarImage) throws {
        let encoder = JSONEncoder()
        var updates: [(key: String, value: String?)] = [(key(image.id), nil)]
        if let index = store.setting(Self.indexKey) {
            let ids = try JSONDecoder().decode([String].self, from: Data(index.utf8))
            let remaining = ids.filter { $0 != image.id }
            updates.append((Self.indexKey, String(decoding: try encoder.encode(remaining), as: UTF8.self)))
        }
        // A restored upload may exist only in preferences. Clear both copies atomically.
        if var preferences = store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self),
           preferences.customAgentAvatar?.id == image.id {
            preferences.customAgentAvatar = nil
            if preferences.agentAvatar == AgentAvatarSelection.customID {
                preferences.agentAvatar = AgentAvatar.moonstoneBear.rawValue
            }
            updates.append((SettingsPreferences.key, String(decoding: try encoder.encode(preferences), as: UTF8.self)))
        }
        try store.replaceSettings(updates)
        storedIDs.removeAll { $0 == image.id }
    }

    func add(_ image: AgentAvatarImage, preserving previous: AgentAvatarImage?) throws -> [String] {
        var ids = storedIDs
        var updates: [(key: String, value: String?)] = []
        let encoder = JSONEncoder()
        for entry in [previous, image].compactMap({ $0 }) where !ids.contains(entry.id) {
            updates.append((key(entry.id), String(decoding: try encoder.encode(entry), as: UTF8.self)))
            ids.append(entry.id)
        }
        if !updates.isEmpty {
            updates.append((Self.indexKey, String(decoding: try encoder.encode(ids), as: UTF8.self)))
            try store.replaceSettings(updates)
            storedIDs = ids
        }
        return ids
    }
}
