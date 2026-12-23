import AppKit
import ScreenshotCore
import SwiftUI
import Theme

struct ScreenshotBeautifyInspector: View {
    @Bindable var beauty: ScreenshotBeautifySession
    let canvas: ScreenshotAnnotationCanvasView
    @State private var group: Group = .gradients
    @State private var hovered: ScreenshotBackdropStyle?
    @State private var adaptive: [ScreenshotRGBColor] = []
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    private enum Group: CaseIterable {
        case gradients, wallpapers, colors, custom

        var title: String {
            switch self {
            case .gradients: L10n.text("渐变")
            case .wallpapers: L10n.text("壁纸")
            case .colors: L10n.text("纯色与网格")
            case .custom: L10n.text("自定义")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle(L10n.text("启用美化"), isOn: $beauty.settings.isEnabled)
                    .toggleStyle(.settingsSwitch)
                InspectorButton(title: L10n.text("重置"), symbol: "arrow.counterclockwise") {
                    beauty.settings = .init(isEnabled: true)
                    group = .gradients
                }
            }
            .padding(14)
            Divider()
            AskyScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    segments(Group.allCases, selection: $group) { $0.title }
                    library
                    Divider()
                    Text(L10n.text("画布比例")).fontWeight(.medium)
                    segments(ScreenshotCanvasAspectRatio.allCases, selection: $beauty.settings.aspectRatio) {
                        $0 == .auto ? L10n.text("自动") : $0.rawValue
                    }
                    slider(L10n.text("内边距"), $beauty.settings.padding, 160)
                    slider(L10n.text("圆角"), $beauty.settings.cornerRadius, 36)
                    slider(L10n.text("阴影强度"), $beauty.settings.shadowIntensity, 1, step: 0.01)
                    slider(L10n.text("内衬边距"), $beauty.settings.inset, 32)
                    if beauty.settings.backdrop.usesImage {
                        slider(L10n.text("背景柔焦"), blur, 30)
                    }
                    if beauty.settings.backdrop.supportsGrain {
                        slider(L10n.text("颗粒"), $beauty.settings.noiseAmount, 0.08, step: 0.005)
                    }
                }
                .padding(14)
                .disabled(!beauty.settings.isEnabled)
                .opacity(beauty.settings.isEnabled ? 1 : 0.5)
            }
        }
        .foregroundStyle(ThemeColor.kText)
        .font(.system(size: 12))
        .onAppear { syncGroup() }
        .onChange(of: beauty.settings.backdrop) { syncGroup() }
        .task { adaptive = ScreenshotBeautifyRenderer.adaptiveColors(from: beauty.image) }
    }

    private func syncGroup() {
        switch beauty.settings.backdrop {
        case .adaptive, .gradient, .none: group = .gradients
        case .desktopWallpaper, .bundledWallpaper: group = .wallpapers
        case .solid, .grid: group = .colors
        case .customImage: group = .custom
        }
    }

    private func segments<T: Hashable>(_ values: [T], selection: Binding<T>, title: @escaping (T) -> String) -> some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                InspectorButton(title: title(value), selected: selection.wrappedValue == value, expands: true) {
                    selection.wrappedValue = value
                }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(ThemeColor.kInteractionHover).opacity(0.45))
    }

    @ViewBuilder private var library: some View {
        switch group {
        case .gradients:
            LazyVGrid(columns: columns, spacing: 8) {
                swatch(.adaptive, title: L10n.text("自适应主色")) {
                    gradient(adaptive).overlay {
                        Image(mingCute: "sparkles", size: 17).foregroundStyle(ThemeColor.kText)
                    }
                }
                ForEach(ScreenshotGradientPreset.allCases, id: \.self) { preset in
                    swatch(.gradient(preset), title: preset.title) { gradient(preset.colors) }
                }
            }
        case .wallpapers:
            LazyVGrid(columns: columns, spacing: 8) {
                photo(.desktopWallpaper(blurred: false), title: L10n.text("桌面壁纸"))
                photo(.desktopWallpaper(blurred: true), title: L10n.text("柔焦桌面壁纸"))
                ForEach(ScreenshotBackdropStore.bundled, id: \.self) { id in
                    photo(.bundledWallpaper(id: id), title: wallpaperTitle(id))
                }
            }
        case .colors:
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach([0xffffff, 0xf2f3f5, 0xd7dbe4, 0x22242c, 0xf8d9cc, 0xffedbb, 0xc9eadd, 0xc9e4ff, 0xdcd4ff, 0xf7d1e3], id: \.self) { hex in
                    let color = ScreenshotRGBColor(hex: hex)
                    swatch(.solid(color), title: color.hexString) { Color(cgColor: color.cgColor) }
                }
                ForEach([false, true], id: \.self) { dark in
                    swatch(.grid(dark: dark), title: dark ? L10n.text("深色网格") : L10n.text("浅色网格")) {
                        Canvas { context, size in
                            let base = ScreenshotRGBColor(hex: dark ? 0x1c1e24 : 0xf4f5f8)
                            let dot = ScreenshotRGBColor(hex: dark ? 0x686b75 : 0xa5a9b3)
                            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: base.cgColor)))
                            for x in stride(from: 4, to: size.width, by: 8) {
                                for y in stride(from: 4, to: size.height, by: 8) {
                                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                                                 with: .color(Color(cgColor: dot.cgColor)))
                                }
                            }
                        }
                    }
                }
            }
            ColorPicker(L10n.text("自定义颜色"), selection: customColor, supportsOpacity: false)
        case .custom:
            InspectorButton(title: L10n.text("上传图片"), symbol: "plus", expands: true, action: chooseImage)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(beauty.store.ids, id: \.self) { id in
                    photo(.customImage(id: id), title: L10n.text("图片"))
                }
            }
        }
    }

    private var blur: Binding<Double> {
        Binding {
            beauty.settings.wallpaperBlur
        } set: { value in
            beauty.settings.wallpaperBlur = value
            if case .desktopWallpaper = beauty.settings.backdrop {
                beauty.settings.backdrop = .desktopWallpaper(blurred: value > 0)
            }
        }
    }

    private var customColor: Binding<Color> {
        Binding {
            if case .solid(let rgb) = beauty.settings.backdrop { return Color(cgColor: rgb.cgColor) }
            return Color(cgColor: ScreenshotRGBColor(hex: 0xffffff).cgColor)
        } set: { value in
            guard let c = NSColor(value).usingColorSpace(.sRGB) else { return }
            func byte(_ x: CGFloat) -> UInt8 { UInt8(clamping: Int((x * 255).rounded())) }
            beauty.settings.backdrop = .solid(.init(red: byte(c.redComponent), green: byte(c.greenComponent), blue: byte(c.blueComponent)))
        }
    }

    private func chooseImage() {
        guard let window = canvas.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ScreenshotBackdropStore.formats
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    let id = try await beauty.store.importImage(url)
                    beauty.settings.backdrop = .customImage(id: id)
                } catch {
                    WindowRoomHUD.shared.show(L10n.text("导入背景图片失败"), kind: .error)
                }
            }
        }
    }

    private func gradient(_ colors: [ScreenshotRGBColor]) -> some View {
        Canvas { context, size in
            context.withCGContext { ctx in
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                ScreenshotBeautifyRenderer.drawGradient(colors, in: ctx, rect: CGRect(origin: .zero, size: size))
            }
        }
    }

    private func photo(_ style: ScreenshotBackdropStyle, title: String) -> some View {
        swatch(style, title: title) {
            WallpaperThumbnail(style: style, screen: canvas.window?.screen)
                .id(beauty.desktopRevision)
        }
    }

    private func swatch<Content: View>(_ style: ScreenshotBackdropStyle, title: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        let selected = beauty.settings.backdrop == style
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            beauty.settings.backdrop = style
            if case .desktopWallpaper(let blurred) = style { beauty.settings.wallpaperBlur = blurred ? 18 : 0 }
        } label: {
            content()
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .clipShape(shape)
                .overlay(shape.strokeBorder(ThemeColor.kBorder))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(ThemeColor.kText, lineWidth: 1.5)
                    .opacity(selected ? 1 : hovered == style ? 0.5 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .accessibilityLabel(title)
        .screenshotTooltip(title)
        .overlay(alignment: .topTrailing) {
            if case .customImage(let id) = style, hovered == style {
                Button {
                    do { try beauty.store.remove(id) }
                    catch { WindowRoomHUD.shared.show(L10n.text("删除背景图片失败"), kind: .error) }
                } label: {
                    Image(mingCute: "xmark", size: 10)
                        .frame(width: 20, height: 20)
                        .nativeGlassBackground(in: Circle(), followsLiquidGlassSetting: true)
                }
                .buttonStyle(.pressless)
                .screenshotTooltip(L10n.text("删除"))
            }
        }
        .onHover { hovered = $0 ? style : nil }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ maximum: Double, step: Double = 1) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                let percent = value.wrappedValue.formatted(.percent.precision(.fractionLength(0...1)))
                Text(step == 1 ? String(Int(value.wrappedValue)) : percent)
                    .monospacedDigit().foregroundStyle(ThemeColor.kTextSubtle)
            }
            Slider(value: value, in: 0...maximum, step: step)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
    }

    private func wallpaperTitle(_ id: String) -> String {
        switch id {
        case "ShareCardBackdropLight": L10n.text("浅色")
        case "ShareCardBackdropDark": L10n.text("深色")
        case "ScreenshotIris": L10n.text("鸢尾")
        case "ScreenshotEmber": L10n.text("余晖")
        case "ScreenshotTide": L10n.text("潮汐")
        default: L10n.text("珍珠")
        }
    }
}

private struct WallpaperThumbnail: View {
    let style: ScreenshotBackdropStyle
    let screen: NSScreen?
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { proxy in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blur(radius: style == .desktopWallpaper(blurred: true) ? 4 : 0, opaque: true)
            }
        }
        .task(id: style) {
            image = await ScreenshotBackdropStore.shared.image(for: style, screen: screen, thumbnail: true)
        }
    }
}

private struct InspectorButton: View {
    let title: String
    var symbol: String?
    var selected = false
    var expands = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(mingCute: symbol, size: 13) }
                Text(title).lineLimit(1).minimumScaleFactor(0.75)
            }
            .font(.system(size: symbol == nil ? 11 : 12, weight: .medium))
            .padding(.horizontal, symbol == nil ? 1 : 6)
            .frame(maxWidth: expands ? .infinity : nil)
            .frame(height: symbol == nil ? 26 : 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(ThemeColor.kInteractionHover)
                .opacity(hovered ? 1 : selected || symbol != nil ? 0.75 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .screenshotTooltip(title)
    }
}

private extension ScreenshotGradientPreset {
    var title: String {
        switch self {
        case .aurora: L10n.text("极光")
        case .sunset: L10n.text("日落")
        case .ocean: L10n.text("深海")
        case .mint: L10n.text("薄荷")
        case .blossom: L10n.text("樱粉")
        case .clay: L10n.text("暖灰")
        case .midnight: L10n.text("深空")
        case .amber: L10n.text("琥珀")
        case .lilac: L10n.text("丁香")
        case .glacier: L10n.text("冰川")
        case .berry: L10n.text("莓果")
        case .citrus: L10n.text("柑橘")
        case .lagoon: L10n.text("潟湖")
        case .dusk: L10n.text("暮色")
        case .graphite: L10n.text("石墨")
        }
    }
}
