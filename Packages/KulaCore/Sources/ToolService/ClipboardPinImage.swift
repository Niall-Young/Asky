import AppKit
import ImageIO
import UniformTypeIdentifiers

/// One explicit Pin from Clipboard request. Capture the advertised bytes before Launcher
/// resigns focus. Never let a later copy supply a fallback for a different revision.
@MainActor
public struct ClipboardPinImage {
    private let board: NSPasteboard
    private let revision: Int
    private var bitmaps: [Source] = []
    private var alternatives: [Source] = []
    private var canReadObjects = false

    private static let priority = [
        "public.png", "public.tiff", "public.jpeg", "org.webmproject.webp", "public.heic", "public.heif",
        "com.compuserve.gif", "com.microsoft.bmp", "com.adobe.pdf",
    ].map(NSPasteboard.PasteboardType.init(rawValue:))

    public init(from board: NSPasteboard) {
        self.board = board
        revision = board.changeCount
        let items = board.pasteboardItems ?? []
        let types = Set(items.flatMap(\.types) + (board.types ?? []))
        // Transient and auto-generated data must stay out of history, but an explicit
        // request can pin them. Never materialize concealed/password-manager data.
        guard !types.contains(where: { ["org.nspasteboard.ConcealedType", "com.agilebits.onepassword"].contains($0.rawValue) })
        else { return }

        let otherImages = types.filter {
            !Self.priority.contains($0) && UTType($0.rawValue)?.conforms(to: .image) == true
        }
        var remaining = Source.maxBytes
        for type in Self.priority + otherImages.sorted(by: { $0.rawValue < $1.rawValue }) {
            for item in items where item.types.contains(type) {
                guard board.changeCount == revision else { return }
                guard let data = item.data(forType: type), !data.isEmpty, data.count <= remaining else { continue }
                remaining -= data.count
                bitmaps.append(.image(data))
            }
        }
        guard board.changeCount == revision else { return }
        canReadObjects = true
        var files: [URL] = []
        var rich: [Source] = []
        for item in items {
            guard board.changeCount == revision else { return }
            if let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL {
                files.append(url)
            }
            for type in item.types where type == .html || type == .rtfd || type.rawValue == "NSRTFDPboardType"
                || type.rawValue == "NeXT RTFD pasteboard type" {
                guard let data = item.data(forType: type), data.count <= remaining else { continue }
                remaining -= data.count
                rich.append(type == .html ? .html(data) : .rtfd(data))
            }
        }
        let legacy = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if board.changeCount == revision, types.contains(legacy), let paths = board.propertyList(forType: legacy) as? [String] {
            files += paths.filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
        }
        var seen = Set<URL>()
        alternatives = files.filter { seen.insert($0).inserted }.map(Source.file) + rich
    }

    public func resolve() async -> CGImage? {
        if let image = await Source.firstImage(in: bitmaps) { return image }
        guard !Task.isCancelled else { return nil }
        if canReadObjects, board.changeCount == revision,
           let images = board.readObjects(forClasses: [NSImage.self]) as? [NSImage], board.changeCount == revision {
            for image in images where image.isValid {
                guard let rep = image.representations.first, Source.fits(rep.pixelsWide, rep.pixelsHigh) else { continue }
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   Source.fits(cg.width, cg.height) { return cg }
            }
        }
        return await Source.firstImage(in: alternatives)
    }

    public static func decodeHistoryImage(_ data: Data) async -> CGImage? {
        await Source.firstImage(in: [.image(data)])
    }
}

private enum Source: Sendable {
    case image(Data), file(URL), html(Data), rtfd(Data)

    // A 4K TIFF alone can exceed the monitor's 20 MiB history intake limit.
    static let maxBytes = 256 * 1024 * 1024

    static func fits(_ width: Int, _ height: Int) -> Bool {
        width > 0 && height > 0 && width <= 64_000_000 / height
    }

    static func firstImage(in sources: [Source]) async -> CGImage? {
        guard !sources.isEmpty, !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                for source in sources {
                    if let image = autoreleasepool(invoking: { source.decode() }) {
                        continuation.resume(returning: image)
                        return
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private func decode() -> CGImage? {
        switch self {
        case .image(let data):
            guard data.count <= Self.maxBytes else { return nil }
            if data.starts(with: "%PDF-".utf8) { return Self.firstPage(data) }
            return Self.bitmap(CGImageSourceCreateWithData(data as CFData, nil))
        case .file(let url):
            guard url.isFileURL, (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost",
                  let path = (url as NSURL).filePathURL else { return nil }
            let file = path.standardizedFileURL.resolvingSymlinksInPath()
            guard let values = try? file.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .volumeIsLocalKey, .ubiquitousItemDownloadingStatusKey,
            ]), values.isRegularFile == true, values.volumeIsLocal == true,
               values.ubiquitousItemDownloadingStatus != .notDownloaded,
               let size = values.fileSize, (1...Self.maxBytes).contains(size) else { return nil }
            // Identify by content after resolving file-reference URLs and symlinks.
            return Self.bitmap(CGImageSourceCreateWithURL(file as CFURL, nil))
        case .html(let data):
            return Self.htmlImage(data)
        case .rtfd(let data):
            guard let wrapper = FileWrapper(serializedRepresentation: data), wrapper.isDirectory,
                  let attachments = wrapper.fileWrappers else { return nil }
            for (name, attachment) in attachments.sorted(by: { $0.key < $1.key })
                where name.lowercased() != "txt.rtf" && attachment.isRegularFile {
                if let bytes = attachment.regularFileContents, let image = Source.image(bytes).decode() { return image }
            }
            return nil
        }
    }

    private static func bitmap(_ source: CGImageSource?) -> CGImage? {
        guard let source, let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              fits(width, height) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func firstPage(_ data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0, box.width <= 32_000, box.height <= 32_000 else { return nil }
        let rotated = page.rotationAngle % 180 != 0
        let width = Int(ceil(rotated ? box.height : box.width))
        let height = Int(ceil(rotated ? box.width : box.height))
        guard fits(width, height), let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    /// Parse markup without WebKit, script execution or network loads.
    private static func htmlImage(_ data: Data) -> CGImage? {
        guard let document = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let sources = try? document.nodes(forXPath: "//img/@src") else { return nil }
        for node in sources {
            guard let src = node.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            if src.prefix(11).lowercased() == "data:image/", let comma = src.firstIndex(of: ","),
               src[..<comma].lowercased().hasSuffix(";base64") {
                let payload = src[src.index(after: comma)...].utf8
                if let bytes = Data(base64Encoded: Data(payload), options: .ignoreUnknownCharacters),
                   let image = bitmap(CGImageSourceCreateWithData(bytes as CFData, nil)) { return image }
            } else if let url = URL(string: src), url.isFileURL, let image = Source.file(url).decode() {
                return image
            }
        }
        return nil
    }
}
