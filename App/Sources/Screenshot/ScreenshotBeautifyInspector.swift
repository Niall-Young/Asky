import AppKit
import ScreenshotCore
import SwiftUI
import Theme

struct ScreenshotBeautifyInspector: View {
    @Bindable var beauty: ScreenshotBeautifySession
    let canvas: ScreenshotAnnotationCanvasView
    @State private var group: Group = .gradients
    @State private var controlsReady = false
    @State private var hovered: ScreenshotBackdropStyle?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 5)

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
                Text(L10n.text("美化")).font(.system(size: 13, weight: .semibold))
                Spacer()
                InspectorButton(title: L10n.text("重置"), symbol: "arrow.counterclockwise") {
                    beauty.reset()
                    group = .gradients
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            Divider()
            if controlsReady {
                controls
            } else {
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(ThemeColor.kText)
        .font(.system(size: 12))
        .onAppear { syncGroup() }
        .task {
            // Submit the stage and panel frame before mounting the swatches,
            // tooltips and sliders during the panel's entrance transition.
            await Task.yield()
            guard !Task.isCancelled else { return }
            controlsReady = true
        }
        .task(id: group) {
            if group == .wallpapers { await beauty.store.refreshSystemWallpapers() }
        }
        .onChange(of: beauty.backdrop) { syncGroup() }
    }

    private var controls: some View {
        AskyScrollView {
            VStack(alignment: .leading, spacing: 9) {
                segments(Group.allCases, selection: $group) { $0.title }
                library
                Divider()
                Text(L10n.text("画布比例")).fontWeight(.medium)
                segments(ScreenshotCanvasAspectRatio.allCases, selection: $beauty.settings.aspectRatio) {
                    $0 == .auto ? L10n.text("自动") : $0.rawValue
                }
                BeautifyPositionPicker(selection: $beauty.settings.position)
                Divider()
                VStack(spacing: 6) {
                    BeautifySlider(L10n.text("内边距"), $beauty.settings.padding, 160)
                    BeautifySlider(L10n.text("内圆角"), $beauty.settings.cornerRadius, 48)
                    BeautifySlider(L10n.text("阴影强度"), $beauty.settings.shadowIntensity, 1, step: 0.01)
                    BeautifySlider(L10n.text("阴影模糊"), $beauty.settings.shadowBlur, 80)
                    if beauty.backdrop.supportsBlur {
                        BeautifySlider(L10n.text("背景柔焦"), blur, 30)
                    }
                }
            }
            .padding(14)
        }
    }

    private func syncGroup() {
        switch beauty.backdrop {
        case .gradient, .none: group = .gradients
        case .desktopWallpaper, .bundledWallpaper, .systemWallpaper, .artisticWallpaper: group = .wallpapers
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
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(ScreenshotGradientPreset.allCases, id: \.self) { preset in
                    swatch(.gradient(preset), title: preset.title) {
                        artwork { ScreenshotBeautifyRenderer.drawGradient(preset.colors, in: $0, rect: $1) }
                    }
                }
            }
        case .wallpapers:
            sectionTitle(L10n.text("桌面与系统壁纸"))
            LazyVGrid(columns: columns, spacing: 3) {
                photo(.desktopWallpaper(blurred: false), title: L10n.text("桌面壁纸"))
                photo(.desktopWallpaper(blurred: true), title: L10n.text("柔焦桌面壁纸"))
                ForEach(beauty.store.systemWallpapers) { wallpaper in
                    photo(.systemWallpaper(path: wallpaper.path), title: wallpaper.title)
                }
            }
            sectionTitle(L10n.text("内置精选"))
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(ScreenshotBackdropStore.bundled, id: \.self) { id in
                    photo(.bundledWallpaper(id: id), title: wallpaperTitle(id))
                }
                ForEach(ScreenshotArtisticWallpaper.allCases, id: \.self) { preset in
                    swatch(.artisticWallpaper(preset), title: preset.title) {
                        artwork { ScreenshotBeautifyRenderer.drawArtisticWallpaper(preset, in: $0, rect: $1) }
                    }
                }
            }
        case .colors:
            LazyVGrid(columns: columns, spacing: 3) {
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
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(beauty.store.ids, id: \.self) { id in
                    photo(.customImage(id: id), title: L10n.text("图片"))
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(ThemeColor.kTextSubtle)
    }

    private var blur: Binding<Double> {
        Binding {
            beauty.settings.wallpaperBlur
        } set: { value in
            var settings = beauty.settings
            settings.wallpaperBlur = value
            if case .desktopWallpaper = settings.backdrop {
                settings.backdrop = .desktopWallpaper(blurred: value > 0)
            }
            beauty.settings = settings
        }
    }

    private var customColor: Binding<Color> {
        Binding {
            if case .solid(let rgb) = beauty.backdrop { return Color(cgColor: rgb.cgColor) }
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
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { result in
            guard result == .OK else { return }
            Task { @MainActor [urls = panel.urls] in
                var selected = false
                var failed = false
                for url in urls {
                    do {
                        let id = try await beauty.store.importImage(url)
                        if !selected {
                            beauty.settings.backdrop = .customImage(id: id)
                            selected = true
                        }
                    } catch { failed = true }
                }
                if failed { WindowRoomHUD.shared.show(L10n.text("导入背景图片失败"), kind: .error) }
            }
        }
    }

    private func artwork(_ draw: @escaping (CGContext, CGRect) -> Void) -> some View {
        Canvas(opaque: true, rendersAsynchronously: true) { context, size in
            context.withCGContext { ctx in
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                draw(ctx, CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1))
            }
        }
    }

    private func photo(_ style: ScreenshotBackdropStyle, title: String) -> some View {
        let revision: Int = if case .desktopWallpaper = style { beauty.desktopRevision } else { 0 }
        return swatch(style, title: title) {
            WallpaperThumbnail(style: style, screen: canvas.window?.screen, revision: revision)
        }
    }

    private func swatch<Content: View>(_ style: ScreenshotBackdropStyle, title: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        let selected = beauty.backdrop == style
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            var settings = beauty.settings
            settings.backdrop = style
            if case .desktopWallpaper(let blurred) = style { settings.wallpaperBlur = blurred ? 18 : 0 }
            beauty.settings = settings
        } label: {
            content()
                .frame(maxWidth: .infinity)
                .frame(height: 30)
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
                        .interactiveGlassSurface(in: Circle(), followsLiquidGlassSetting: true)
                }
                .buttonStyle(.pressScale)
                .screenshotTooltip(L10n.text("删除"))
            }
        }
        .onHover { hovered = $0 ? style : nil }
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

private extension ScreenshotBeautifyPosition {
    var title: String {
        switch self {
        case .topLeft: L10n.text("左上")
        case .topCenter: L10n.text("上中")
        case .topRight: L10n.text("右上")
        case .middleLeft: L10n.text("左中")
        case .center: L10n.text("居中")
        case .middleRight: L10n.text("右中")
        case .bottomLeft: L10n.text("左下")
        case .bottomCenter: L10n.text("下中")
        case .bottomRight: L10n.text("右下")
        }
    }

    var anchor: Alignment {
        Alignment(horizontal: touchesLeft ? .leading : touchesRight ? .trailing : .center,
                  vertical: touchesTop ? .top : touchesBottom ? .bottom : .center)
    }
}

private struct BeautifyPositionPicker: View {
    @Binding var selection: ScreenshotBeautifyPosition
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: ScreenshotBeautifyPosition?
    private let columns = Array(repeating: GridItem(.fixed(32), spacing: 2), count: 3)

    var body: some View {
        let selectionFill = ThemeColor.kBackgroundTagSelected.color(for: scheme)
        let neutral = ThemeColor.kText.color(for: scheme)
        HStack(alignment: .top) {
            Text(L10n.text("位置")).fontWeight(.medium)
                .padding(.top, 4)
            Spacer()
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(ScreenshotBeautifyPosition.allCases, id: \.self) { position in
                    let selected = selection == position
                    Button {
                        selection = position
                    } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(selected ? neutral : neutral.opacity(0.55))
                            .frame(width: 11, height: 7)
                            .frame(width: 22, height: 13, alignment: position.anchor)
                            .frame(width: 32, height: 20)
                            .background(RoundedRectangle(cornerRadius: 5).fill(
                                selected ? selectionFill : neutral.opacity(hovered == position ? 0.1 : 0.035)
                            ))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .onHover { hovered = $0 ? position : nil }
                    .screenshotTooltip(position.title)
                    .accessibilityLabel(position.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .frame(width: 100)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 9).fill(ThemeColor.kInteractionHover.opacity(0.45)))
        }
    }
}

private struct BeautifySlider: View {
    let title: String
    @Binding var value: Double
    let maximum: Double
    let step: Double
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    private let diameter: CGFloat = 13

    init(_ title: String, _ value: Binding<Double>, _ maximum: Double, step: Double = 1) {
        self.title = title
        self._value = value
        self.maximum = maximum
        self.step = step
    }

    private var displayValue: String {
        step == 1 ? String(Int(value.rounded())) : value.formatted(.percent.precision(.fractionLength(0...1)))
    }

    private func update(_ proposed: Double) {
        guard isEnabled else { return }
        let snapped = min(maximum, max(0, (proposed / step).rounded() * step))
        if snapped != value { value = snapped }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text(displayValue).monospacedDigit().foregroundStyle(ThemeColor.kTextSubtle)
            }
            GeometryReader { proxy in
                let travel = max(1, proxy.size.width - diameter)
                let offset = travel * min(1, max(0, value / maximum))
                ZStack(alignment: .leading) {
                    Capsule().fill(ThemeColor.kBorder).frame(height: 4)
                    Capsule().fill(ThemeColor.kText.opacity(0.85))
                        .frame(width: offset + diameter / 2, height: 4)
                    Circle()
                        .fill(.white)
                        .overlay(Circle().strokeBorder(ThemeColor.kBorder, lineWidth: 1))
                        .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                        .frame(width: diameter, height: diameter)
                        .overlay(Circle().inset(by: -1.5).stroke(ThemeColor.kText.opacity(hovered ? 0.15 : 0), lineWidth: 2))
                        .offset(x: offset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onHover { hovered = $0 && isEnabled }
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    update((drag.location.x - diameter / 2) / travel * maximum)
                })
            }
            .frame(height: 18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(displayValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: update(value + step)
            case .decrement: update(value - step)
            @unknown default: break
            }
        }
    }
}

private struct WallpaperThumbnail: View {
    let style: ScreenshotBackdropStyle
    let screen: NSScreen?
    let revision: Int
    @State private var image: CGImage?

    private struct Request: Equatable {
        let style: ScreenshotBackdropStyle
        let revision: Int
    }

    var body: some View {
        GeometryReader { proxy in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blur(radius: style == .desktopWallpaper(blurred: true) ? 4 : 0, opaque: true)
            }
        }
        .task(id: Request(style: style, revision: revision)) {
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
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let showHover = hovered && enabled
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(mingCute: symbol, size: 13) }
                Text(title).lineLimit(1).minimumScaleFactor(0.75)
            }
            .font(.system(size: symbol == nil ? 11 : 12, weight: .medium))
            .padding(.horizontal, symbol == nil ? 1 : 6)
            .frame(maxWidth: expands ? .infinity : nil)
            .frame(height: symbol == nil ? 23 : 28)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? ThemeColor.kBackgroundTagSelected : ThemeColor.kInteractionHover)
                    .opacity(selected || showHover ? 1 : symbol != nil ? 0.75 : 0)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showHover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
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
        case .cobalt: L10n.text("钴蓝")
        case .coral: L10n.text("珊瑚")
        case .emerald: L10n.text("翡翠")
        case .flamingo: L10n.text("火烈鸟")
        case .indigo: L10n.text("靛蓝")
        case .meadow: L10n.text("草甸")
        case .obsidian: L10n.text("黑曜石")
        case .peach: L10n.text("蜜桃")
        case .sage: L10n.text("鼠尾草")
        case .twilight: L10n.text("薄暮")
        }
    }
}

private extension ScreenshotArtisticWallpaper {
    var title: String {
        switch self {
        case .silkViolet: L10n.text("紫罗兰丝绸")
        case .silkSunset: L10n.text("落日绸缎")
        case .prismFrost: L10n.text("冰霜棱镜")
        case .auroraMist: L10n.text("极光薄雾")
        case .oceanWave: L10n.text("海浪")
        case .sandDunes: L10n.text("沙丘")
        case .cosmicNight: L10n.text("星夜")
        case .roseQuartz: L10n.text("粉晶")
        case .emeraldFlow: L10n.text("翠绿流光")
        case .studioMono: L10n.text("黑白光影")
        }
    }
}
