import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

@MainActor
enum ClipboardDetailCache {
    private final class Entry {
        let value: ClipboardInformationModel
        let created = ContinuousClock.now
        init(_ value: ClipboardInformationModel) { self.value = value }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 64
        return cache
    }()

    static func clear() { cache.removeAllObjects() }

    static func load(_ item: ClipboardItem, store: ClipboardStore?) async -> ClipboardInformationModel? {
        let key = ClipboardDetailImageState.loadKey(for: item) as NSString
        if let entry = cache.object(forKey: key),
           item.kind != .file || entry.created.duration(to: .now) < .seconds(5) {
            return entry.value
        }
        let value: ClipboardInformationModel? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let original = item.isTextPreview ? store.flatMap { item.original(in: $0) } : item
                continuation.resume(returning: original.map(ClipboardInformationModel.init(item:)))
            }
        }
        guard let value, !Task.isCancelled else { return nil }
        cache.setObject(Entry(value), forKey: key)
        return value
    }
}

struct ClipboardListDetail: View {
    @State private var loadedInformation: (key: String, value: ClipboardInformationModel)?
    private var information: ClipboardInformationModel? {
        loadedInformation?.key == imageLoadKey ? loadedInformation?.value : nil
    }
    @State private var fileIcon: NSImage?
    @State private var loadedKey: String?
    @State private var loadedState: ClipboardDetailImageState?
    let item: ClipboardItem
    var store: ClipboardStore?

    private var imageLoadKey: String { ClipboardDetailImageState.loadKey(for: item) }
    private var imageState: ClipboardDetailImageState {
        let cached = item.kind == .image
            ? item.filePath.flatMap { ClipboardAccess.cachedThumbnail(at: $0, maxPixelSize: 1600) }
            : nil
        return ClipboardDetailImageState.resolve(item: item, loadedKey: loadedKey, loadedState: loadedState, cachedImage: cached)
    }

    var body: some View {
        let color = ClipboardColor(item: item)
        PreviewDetailPane {
            Group {
                if item.kind == .image {
                    switch imageState {
                    case .loaded(let image):
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .padding(.horizontal, GlassWindowLayout.contentInset)
                    case .loading:
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .unavailable:
                        LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
                            Text(verbatim: ClipboardTextPreview.bounded(item.text ?? NSLocalizedString("原始图片已不可用", comment: "")))
                                .textStyle(.resultPrimary).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .padding(.horizontal, GlassWindowLayout.contentInset)
                        }
                    }
                } else if let url = information?.videoURL {
                    NativeVideoPreview(url: url).id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                } else if let color {
                    ColorPreviewCard(color: color.color, text: color.text)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                } else if item.kind == .file {
                    VStack(spacing: 10) {
                        if let fileIcon {
                            Image(nsImage: fileIcon).resizable().scaledToFit()
                                .frame(width: 112, height: 112)
                        }
                        Text(verbatim: information?.fileNames ?? "")
                            .textStyle(.resultPrimary).textSelection(.enabled)
                            .multilineTextAlignment(.center)
                            .fileNameLineLimit(2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
                } else {
                    PreviewWrappedText(text: ClipboardTextPreview.bounded(item.text ?? ""), clipboardID: item.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } metadata: {
            if let information {
                ClipboardInformation(item: item, model: information)
            }
        }
        .task(id: imageLoadKey) {
            guard let value = await ClipboardDetailCache.load(item, store: store), !Task.isCancelled else { return }
            loadedInformation = (imageLoadKey, value)
            if item.kind == .file, value.videoURL == nil {
                let image = await ClipboardAccess.fileIcon(for: item)
                if !Task.isCancelled { fileIcon = image }
            }
        }
        .task(id: imageLoadKey) {
            guard item.kind == .image else { return }
            let key = imageLoadKey
            guard let path = item.filePath else {
                loadedKey = key
                loadedState = .unavailable
                return
            }
            if let cached = ClipboardAccess.cachedThumbnail(at: path, maxPixelSize: 1600) {
                loadedKey = key
                loadedState = .loaded(cached)
                return
            }
            let thumbnail = await ClipboardAccess.thumbnail(at: path, maxPixelSize: 1600)
            guard !Task.isCancelled else { return }
            loadedKey = key
            loadedState = thumbnail.map(ClipboardDetailImageState.loaded) ?? .unavailable
        }
    }
}

/// Type-specific metadata rows for the clipboard detail panel.
/// Storage stays flat (text/image/file); only relevant fields are surfaced per item.
struct ClipboardInformationModel: Equatable, Sendable {
    let videoURL: URL?
    let fileNames: String?
    let isColor: Bool
    let isLink: Bool
    let typeName: String?
    let linkURLText: String?
    let colorHex: String?
    let characterCount: Int?
    let dimensionsText: String?
    let showsSizeRow: Bool
    let byteSize: Int?

    init(item: ClipboardItem) {
        videoURL = ClipboardAccess.videoPreviewURL(for: item)
        fileNames = item.kind == .file
            ? ClipboardTextPreview.bounded(item.filePaths.map { URL(filePath: $0).lastPathComponent }.joined(separator: "\n"))
            : nil
        let info = ClipboardAccess.information(for: item)
        let color = ClipboardColor(item: item)
        let linkURL = color == nil && (item.text?.utf8.count ?? 0) <= ClipboardTextPreview.byteLimit ? ClipboardAccess.linkURL(for: item) : nil
        isColor = color != nil
        isLink = linkURL != nil
        typeName = info.typeName
        linkURLText = linkURL == nil ? nil : item.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        colorHex = color?.hex
        characterCount = color == nil && linkURL == nil && item.kind == .text ? (item.text?.count ?? 0) : nil
        dimensionsText = item.kind == .image ? (info.pixelDimensions ?? "—") : nil
        showsSizeRow = item.kind == .image || item.kind == .file
        byteSize = info.byteSize
    }
}

struct ClipboardInformation: View {
    let item: ClipboardItem
    let model: ClipboardInformationModel
    @State private var sourceIcon: NSImage?
    private func label(_ key: String) -> String { NSLocalizedString(key, tableName: "Clipboard", comment: "") }

    var body: some View {
        PreviewInformation(rows: rows(model))
            .task(id: "\(item.sourceBundleID ?? "")|\(item.sourceApp ?? "")") {
                sourceIcon = nil
                let icon = await ClipboardAccess.sourceIcon(bundleID: item.sourceBundleID, name: item.sourceApp)
                if !Task.isCancelled { sourceIcon = icon }
            }
    }

    private func rows(_ model: ClipboardInformationModel) -> [PreviewInformation.Row] {
        var rows: [PreviewInformation.Row] = [
            .init(label("来源")) {
                HStack(spacing: 6) {
                    if let icon = sourceIcon {
                        Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                    }
                    Text(item.sourceApp ?? NSLocalizedString("未知来源", comment: ""))
                }
            },
            .init(label("类型")) {
                if model.isColor {
                    Text(label("颜色"))
                } else if model.isLink {
                    Text(label("链接"))
                } else {
                    Text(model.typeName ?? label(item.kind == .image ? "图片" : item.kind == .file ? "文件" : "文本"))
                }
            }
        ]
        if let text = model.linkURLText {
            rows.append(.init(label("URL")) {
                Text(text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(text)
            })
        } else if let hex = model.colorHex {
            rows.append(.init(label("HEX")) {
                Text(hex).textSelection(.enabled)
            })
        } else if let count = model.characterCount {
            rows.append(.init(label("字数")) {
                Text("\(count)").monospacedDigit()
            })
        }
        if let dimensions = model.dimensionsText {
            rows.append(.init(label("尺寸")) { Text(dimensions) })
        }
        if model.showsSizeRow {
            rows.append(.init(label("大小")) {
                Text(model.byteSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
            })
        }
        rows.append(.init(label("复制时间")) {
            Text(item.createdAt, format: .dateTime.year().month().day().hour().minute())
        })
        return rows
    }
}
