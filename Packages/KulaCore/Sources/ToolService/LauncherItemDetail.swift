import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Immutable display snapshot for the right-hand preview and metadata pane in split launcher views.
public struct LauncherFileDetail: @unchecked Sendable {
    public let name: String
    public let parentDisplayPath: String
    public let kindDescription: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let byteSize: Int64?
    public let pixelDimensions: String?
    public let appVersion: String?
    public let createdAt: Date?
    public let modifiedAt: Date?
    public let largeIcon: NSImage?
    public let imageThumbnail: CGImage?
    public let textExcerpt: String?
    public let isMonospacedExcerpt: Bool
}

private final class LauncherFileDetailEntry {
    let value: LauncherFileDetail
    let created = ContinuousClock.now
    init(_ value: LauncherFileDetail) { self.value = value }
}

private final class LauncherFileDetailCache: @unchecked Sendable {
    static let shared = LauncherFileDetailCache()
    let entries: NSCache<NSString, LauncherFileDetailEntry> = {
        let cache = NSCache<NSString, LauncherFileDetailEntry>()
        cache.countLimit = 48
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    func value(for path: String) -> LauncherFileDetail? {
        guard let entry = entries.object(forKey: path as NSString) else { return nil }
        let ttl: Duration = path.lowercased().hasSuffix(".app") ? .seconds(300) : .seconds(5)
        guard entry.created.duration(to: .now) < ttl else { return nil }
        return entry.value
    }
}

private actor LauncherFileDetailWorker {
    static let shared = LauncherFileDetailWorker()

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "mdown", "json", "jsonl", "yaml", "yml", "toml",
        "xml", "plist", "csv", "tsv", "log", "ini", "cfg", "conf", "env",
        "sh", "bash", "zsh", "fish", "py", "rb", "js", "mjs", "cjs", "ts", "tsx", "jsx",
        "swift", "c", "h", "cpp", "hpp", "m", "mm", "rs", "go", "java", "kt", "kts",
        "sql", "css", "scss", "less", "html", "htm", "vue", "svelte", "graphql",
    ]

    private static let codeExtensions: Set<String> = [
        "json", "jsonl", "yaml", "yml", "toml", "xml", "plist", "ini", "cfg", "conf", "env",
        "sh", "bash", "zsh", "fish", "py", "rb", "js", "mjs", "cjs", "ts", "tsx", "jsx",
        "swift", "c", "h", "cpp", "hpp", "m", "mm", "rs", "go", "java", "kt", "kts",
        "sql", "css", "scss", "less", "html", "htm", "vue", "svelte", "graphql",
    ]

    func load(path: String) async -> LauncherFileDetail? {
        guard !Task.isCancelled else { return nil }
        if let warm = LauncherFileDetailCache.shared.value(for: path) { return warm }
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [
            .localizedTypeDescriptionKey,
            .contentTypeKey,
            .isDirectoryKey,
            .isPackageKey,
            .isRegularFileKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey,
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let isDirectory = values?.isDirectory == true
        let isPackage = values?.isPackage == true
        let isRegularFile = values?.isRegularFile == true
        let contentType = values?.contentType
        let ext = url.pathExtension.lowercased()

        let parentDisplayPath = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let kindDescription: String = {
            if let localized = values?.localizedTypeDescription, !localized.isEmpty {
                return localized
            }
            if isDirectory && !isPackage {
                return (contentType ?? .folder).localizedDescription ?? "Folder"
            }
            if let desc = contentType?.localizedDescription, !desc.isEmpty {
                return desc
            }
            return ext.isEmpty ? "File" : ext.uppercased()
        }()

        let byteSize: Int64? = {
            if isRegularFile, let size = values?.fileSize {
                return Int64(size)
            }
            if isDirectory && !isPackage,
               let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                return size.int64Value
            }
            return nil
        }()

        let appVersion: String? = {
            guard isPackage, ext == "app", let bundle = Bundle(url: url) else { return nil }
            let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let short, !short.isEmpty { return short }
            let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (build?.isEmpty == false) ? build : nil
        }()

        let largeIcon = autoreleasepool {
            ToolService.rasterizedIcon(NSWorkspace.shared.icon(forFile: path), pixelSize: 288)
        }

        var imageThumbnail: CGImage?
        var pixelDimensions: String?
        var textExcerpt: String?
        var isMonospacedExcerpt = false

        if isRegularFile, contentType?.conforms(to: .image) == true {
            pixelDimensions = Self.readImageDimensions(at: url)
            imageThumbnail = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 1200)
        } else if isRegularFile, Self.isReadableTextType(contentType: contentType, ext: ext) {
            textExcerpt = Self.readTextExcerpt(at: url)
            isMonospacedExcerpt = contentType?.conforms(to: .sourceCode) == true
                || Self.codeExtensions.contains(ext)
        }

        guard !Task.isCancelled else { return nil }
        let detail = LauncherFileDetail(
            name: url.lastPathComponent,
            parentDisplayPath: parentDisplayPath,
            kindDescription: kindDescription,
            isDirectory: isDirectory,
            isPackage: isPackage,
            byteSize: byteSize,
            pixelDimensions: pixelDimensions,
            appVersion: appVersion,
            createdAt: values?.creationDate,
            modifiedAt: values?.contentModificationDate,
            largeIcon: largeIcon,
            imageThumbnail: imageThumbnail,
            textExcerpt: textExcerpt,
            isMonospacedExcerpt: isMonospacedExcerpt
        )
        let imageBytes = (imageThumbnail.map { $0.width * $0.height * 4 } ?? 0) + 288 * 288 * 4
        LauncherFileDetailCache.shared.entries.setObject(
            LauncherFileDetailEntry(detail),
            forKey: path as NSString,
            cost: max(1024, imageBytes)
        )
        return detail
    }

    private static func isReadableTextType(contentType: UTType?, ext: String) -> Bool {
        if textExtensions.contains(ext) { return true }
        guard let contentType else { return false }
        if contentType.conforms(to: .pdf) || contentType.conforms(to: .archive) || contentType.conforms(to: .audio) || contentType.conforms(to: .movie) {
            return false
        }
        return contentType.conforms(to: .plainText)
            || contentType.conforms(to: .sourceCode)
            || contentType.conforms(to: .json)
            || contentType.conforms(to: .xml)
            || contentType.conforms(to: .yaml)
            || contentType.conforms(to: .propertyList)
    }

    private static func readImageDimensions(at url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let swapped = (5...8).contains(orientation)
        return swapped ? "\(h) × \(w) px" : "\(w) × \(h) px"
    }

    private static func readTextExcerpt(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let raw = try? handle.read(upToCount: 8192), !raw.isEmpty else { return nil }
        // Reject binary files that happen to share a text-like extension.
        if raw.contains(0) { return nil }
        var slice = raw
        var decoded: String?
        for drop in 0...3 where slice.count >= drop {
            if let text = String(data: slice.dropLast(drop), encoding: .utf8) {
                decoded = text
                break
            }
        }
        guard let text = decoded?.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(60)
        let joined = lines.joined(separator: "\n")
        return joined.count > 2400 ? String(joined.prefix(2400)) : joined
    }
}

private final class LauncherLargeIconCache: @unchecked Sendable {
    static let shared = LauncherLargeIconCache()
    let entries: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 32
        return cache
    }()
}

extension ToolService {
    public static func cachedLauncherFileDetail(at path: String) -> LauncherFileDetail? {
        LauncherFileDetailCache.shared.value(for: path)
    }

    public static func loadLauncherFileDetail(at path: String) async -> LauncherFileDetail? {
        await LauncherFileDetailWorker.shared.load(path: path)
    }

    public static func cachedLauncherLargeIcon(for request: LauncherArtworkRequest) -> NSImage? {
        LauncherLargeIconCache.shared.entries.object(forKey: Self.largeIconKey(for: request))
    }

    public static func loadLauncherLargeIcon(for request: LauncherArtworkRequest) async -> NSImage? {
        let key = Self.largeIconKey(for: request)
        if let warm = LauncherLargeIconCache.shared.entries.object(forKey: key) { return warm }
        return await Task.detached(priority: .userInitiated) {
            let path: String? = switch request {
            case .file(let filePath, _):
                FileManager.default.fileExists(atPath: filePath) ? filePath : nil
            case .application(let bundleID):
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
            case .browser(let url):
                NSWorkspace.shared.urlForApplication(toOpen: url)?.path
            }
            guard let path else { return nil }
            let icon = autoreleasepool {
                ToolService.rasterizedIcon(NSWorkspace.shared.icon(forFile: path), pixelSize: 256)
            }
            LauncherLargeIconCache.shared.entries.setObject(icon, forKey: key)
            return icon
        }.value
    }

    private static func largeIconKey(for request: LauncherArtworkRequest) -> NSString {
        switch request {
        case .file(let path, _): "large-file:\(path)" as NSString
        case .application(let bundleID): "large-app:\(bundleID)" as NSString
        case .browser(let url): "large-browser:\(url.scheme ?? "")" as NSString
        }
    }

    public static func purgeLauncherFileDetailCache() {
        LauncherFileDetailCache.shared.entries.removeAllObjects()
        LauncherLargeIconCache.shared.entries.removeAllObjects()
    }
}
