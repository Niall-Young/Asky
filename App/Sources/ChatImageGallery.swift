import AppKit
import SwiftUI
import Theme
import ToolService

struct ChatImageGallery: View {
    let images: [ChatGalleryImage]
    var snapshot: ChatGallerySnapshot? = nil
    @Namespace private var scrollSpace
    @State private var contentOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let tileSize = ChatCardTokens.galleryTile
    private let spacing = ChatCardTokens.actionSpacing

    var body: some View {
        if let snapshot {
            snapshot.grid(images)
        } else {
            scrollingGallery
        }
    }

    private var scrollingGallery: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                AskyScrollView(.horizontal) {
                    HStack(spacing: spacing) {
                        ForEach(Array(images.enumerated()), id: \.offset) { index, photo in
                            ChatImageTile(photo: photo).frame(width: tileSize, height: tileSize).id(index)
                        }
                    }
                    .background {
                        GeometryReader { content in
                            Color.clear.preference(key: ChatGalleryOffsetKey.self,
                                value: content.frame(in: .named(scrollSpace)).minX)
                        }
                    }
                }
                .onPreferenceChange(ChatGalleryOffsetKey.self) { offset in
                    if SurfaceCompatibility.useMacOS14Compatibility, abs(contentOffset - offset) > 0.5 {
                        contentOffset = offset
                    }
                }
                .modifier(ChatGalleryScrollOffset(offset: $contentOffset))
                .overlay(alignment: .leading) {
                    if contentOffset < -1 {
                        navigationButton("chevron.left", label: "上一张图片") {
                            move(to: max(0, Int(ceil(-contentOffset / (tileSize + spacing))) - 1), proxy: proxy)
                        }.padding(.leading, 8)
                    }
                }
                .overlay(alignment: .trailing) {
                    let contentWidth = CGFloat(images.count) * (tileSize + spacing) - spacing
                    if contentWidth + contentOffset > viewport.size.width + 1 {
                        navigationButton("chevron.right", label: "下一张图片") {
                            move(to: min(images.count - 1, Int(floor(-contentOffset / (tileSize + spacing))) + 1), proxy: proxy)
                        }.padding(.trailing, 8)
                    }
                }
            }
        }
        .coordinateSpace(name: scrollSpace)
        .frame(height: tileSize)
    }

    @ViewBuilder private func navigationButton(_ icon: String, label: LocalizedStringKey,
                                  action: @escaping () -> Void) -> some View {
        let button = Button(action: action) { ChatImageActionIcon(name: icon).contentShape(Rectangle()) }
            .help(label).accessibilityLabel(label)
        if icon == "chevron.left" { button.buttonStyle(.pressScale) }
        else { button.buttonStyle(ChatImageActionButtonStyle()) }
    }

    private func move(to index: Int, proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            proxy.scrollTo(index, anchor: .leading)
        }
    }
}

/// A static gallery uses preloaded images and expands into rows instead of scrolling.
struct ChatGallerySnapshot {
    let images: [URL: CGImage]
    let isLoading: Bool
    let borderColor: Color
    let placeholderColor: Color

    @ViewBuilder
    func singleImage(_ url: URL?, maxHeight: CGFloat, cornerRadius: CGFloat, placeholderHeight: CGFloat) -> some View {
        if let url, let cgImage = images[url] {
            let width = CGFloat(max(1, cgImage.width))
            let height = CGFloat(max(1, cgImage.height))
            let aspect = width / height
            let maxWidth = min(width, maxHeight * aspect)
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .aspectRatio(aspect, contentMode: .fit)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(borderColor, lineWidth: 0.5)
                }
                .frame(maxWidth: maxWidth, alignment: .leading)
        } else if isLoading {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape.fill(placeholderColor)
                .frame(maxWidth: .infinity)
                .frame(height: placeholderHeight)
                .overlay { ProgressView().controlSize(.small) }
                .overlay { shape.strokeBorder(borderColor, lineWidth: 0.5) }
        }
    }

    @MainActor @ViewBuilder
    fileprivate func grid(_ photos: [ChatGalleryImage]) -> some View {
        if photos.count == 1, let photo = photos.first {
            singleImage(photo.url, maxHeight: 360, cornerRadius: ChatCardTokens.previewCornerRadius, placeholderHeight: ChatCardTokens.coverHeight)
        } else if photos.count >= 2 {
            let columns = (photos.count == 2 || photos.count == 4) ? 2 : 3
            let rows = stride(from: 0, to: photos.count, by: columns).map {
                Array(photos[$0..<min($0 + columns, photos.count)])
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, photo in
                            tile(for: photo)
                        }
                        if row.count < columns {
                            ForEach(0..<(columns - row.count), id: \.self) { _ in
                                Color.clear.aspectRatio(1, contentMode: .fit)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @MainActor @ViewBuilder
    private func tile(for photo: ChatGalleryImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: ChatCardTokens.gallerySnapshotRadius, style: .continuous)
        ChatGalleryTile {
            if let cgImage = images[photo.url] {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .scaledToFill()
            } else if isLoading {
                shape
                    .fill(placeholderColor)
                    .overlay { ProgressView().controlSize(.small) }
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(borderColor, lineWidth: 0.5)
        }
    }
}

private struct ChatGalleryTile<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit).overlay(content: content)
    }
}

private struct ChatGalleryScrollOffset: ViewModifier {
    @Binding var offset: CGFloat
    func body(content: Content) -> some View {
        if #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility {
            content.onScrollGeometryChange(for: CGFloat.self) {
                -($0.contentOffset.x + $0.contentInsets.leading)
            } action: { _, value in offset = value }
        } else { content }
    }
}

private struct ChatGalleryOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ChatImageTile: View {
    let photo: ChatGalleryImage
    @Environment(\.colorScheme) private var scheme
    @State private var image: NSImage?
    @State private var failed = false
    @State private var retry = 0
    @State private var sourceError = false

    var body: some View {
        ChatGalleryTile {
            if let image {
                GeometryReader { geometry in
                    Button {
                        ContentPreviewWindow.shared.show(image: image, label: photo.label)
                    } label: {
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped().contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .accessibilityLabel(photo.label.isEmpty ? NSLocalizedString("预览图片", comment: "") : photo.label)
                    .help("预览图片")
                }
            } else {
                VStack(spacing: 8) {
                    if failed {
                        Image(mingCute: "photo", size: 24)
                        Text("图片加载失败").font(.system(size: 12))
                        Button("重试") { retry += 1 }.buttonStyle(.pressless).underline()
                    } else { ProgressView().controlSize(.small) }
                }
                .foregroundStyle(ThemeColor.kTextSubtle)
            }
        }
        .chatCardBody(.mediaStage)
        .overlay(alignment: .bottomTrailing) {
            if let source = photo.sourceURL {
                Button {
                    sourceError = !ToolService.openLauncherURL(source)
                } label: { ChatImageActionIcon(name: "link") }
                    .buttonStyle(ChatImageActionButtonStyle())
                    .help("图片来源")
                    .accessibilityLabel("图片来源")
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if image != nil { ChatImageDownloadButton(url: photo.url).padding(8) }
        }
        .appDialog(NSLocalizedString("无法打开链接", comment: ""), isPresented: $sourceError,
                   message: NSLocalizedString("无法打开链接，请检查网址或默认浏览器。", comment: ""),
                   buttons: [NSLocalizedString("好", comment: "")])
        .task(id: "\(photo.url.absoluteString)-\(retry)") {
            image = nil
            failed = false
            do {
                let data = try await ChatImageService.shared.imageData(from: photo.url)
                try Task.checkCancellation()
                guard let decoded = NSImage(data: data) else { throw URLError(.cannotDecodeContentData) }
                image = decoded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct ChatImageActionIcon: View {
    var name: String
    var loading = false
    var body: some View {
        Group {
            if loading { ProgressView().controlSize(.small) }
            else { Image(mingCute: name, size: 16) }
        }
        .frame(width: 16, height: 16)
        .foregroundStyle(ThemeColor.kIcon)
        .frame(width: 32, height: 32)
    }
}

/// Interactive Liquid Glass circle button (legacy flat hover fallback) with centralized press-down scale.
private struct ChatImageActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .interactiveGlassSurface(in: Circle())
            .buttonPressScale(configuration.isPressed)
    }
}

private struct ChatImageDownloadButton: View {
    let url: URL
    @State private var downloading = false
    @State private var downloaded = false
    @State private var downloadError: String?

    var body: some View {
        Button {
            downloaded = false
            downloading = true
            Task {
                defer { downloading = false }
                do {
                    _ = try await ChatImageService.shared.download(from: url)
                    downloaded = true
                } catch { downloadError = error.localizedDescription }
            }
        } label: {
            ChatImageActionIcon(name: downloaded ? "checkmark" : "arrow.down.to.line", loading: downloading)
        }
        .buttonStyle(ChatImageActionButtonStyle())
        .disabled(downloading)
        .help(downloaded ? LocalizedStringKey("已保存到下载文件夹") : LocalizedStringKey("下载图片"))
        .accessibilityLabel(downloaded ? LocalizedStringKey("已保存到下载文件夹") : LocalizedStringKey("下载图片"))
        .appDialog(NSLocalizedString("图片下载失败", comment: ""), isPresented: Binding(
            get: { downloadError != nil }, set: { if !$0 { downloadError = nil } }),
                   message: downloadError ?? "", buttons: [NSLocalizedString("好", comment: "")])
        .task(id: downloaded) {
            guard downloaded else { return }
            do {
                try await Task.sleep(for: .milliseconds(1200))
                downloaded = false
            } catch {}
        }
    }
}
