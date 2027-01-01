import AppKit
import Contracts
import ScreenshotCore
import SwiftUI
import ToolService

struct WindowDisplayCaption: View {
    let screen: WindowRoomScreen

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            DSLabel(screen.localizedName).dsTextStyle(.caption, color: DSColor.Text.secondary).lineLimit(1)
            DSLabel("\(Int(screen.frame.width)) × \(Int(screen.frame.height))")
                .dsTextStyle(.caption, color: DSColor.Text.secondary).fixedSize()
        }
    }
}

/// Place windows in AX coordinates, preserving the reserved menu bar and Dock regions.
struct WindowLayoutPreview: View {
    let screen: WindowRoomScreen
    let screens: [WindowRoomScreen]
    let items: [WindowRoomItem]
    var selected: UUID?
    let options: WindowTilingOptions
    var command: WindowTilingCommandID?
    var select: ((UUID) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / max(1, screen.frame.width), proxy.size.height / max(1, screen.frame.height))
            let width = screen.frame.width * scale
            let height = screen.frame.height * scale
            let shape = DSRadius.shape(DSRadius.md)
            ZStack(alignment: .topLeading) {
                wallpaper
                desktopChrome(width: width, height: height, scale: scale)
                if let command {
                    commandPreview(command, scale: scale)
                }
                // The capture service returns the frontmost app first.
                ForEach(items.reversed()) { item in
                    if let result = WindowRoomEngine.resolvePlacement(for: item, screens: screens,
                        gap: CGFloat(options.gap), screenGap: CGFloat(options.screenGap)), result.screen.id == screen.id {
                        let frame = projected(result.frame, scale: scale)
                        let active = item.id == selected
                        Group {
                            if let select {
                                let choose = { select(item.id) }
                                Button(action: choose) {
                                    window(item, size: frame.size, active: active)
                                }.buttonStyle(.pressless).dsControlFocus().accessibilityLabel(item.applicationName)
                                    .accessibilityAddTraits(active ? .isSelected : [])
                                    .dsActionProbe("sceneWindow-" + item.id.uuidString, action: choose)
                            } else {
                                window(item, size: frame.size, active: false)
                            }
                        }
                        .dsGeometrySample("sceneWindow-" + item.id.uuidString)
                        .offset(x: frame.minX, y: frame.minY)
                        .zIndex(active ? 1 : 0)
                    }
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipShape(shape)
            .overlay { shape.strokeBorder(DSColor.Border.default, lineWidth: DSBorderWidth.regular).allowsHitTesting(false) }
            .animation(reduceMotion ? nil : DSSizing.feedback, value: selected)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func projected(_ frame: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: (frame.minX - screen.frame.minX) * scale, y: (frame.minY - screen.frame.minY) * scale,
               width: frame.width * scale, height: frame.height * scale)
    }

    @State private var radialWallpaper: CGImage?

    private var wallpaper: some View {
        Color.clear
            .overlay {
                if let radialWallpaper {
                    Image(decorative: radialWallpaper, scale: 1)
                        .resizable().scaledToFill().grayscale(1)
                } else {
                    Canvas(opaque: true) { context, size in
                        context.withCGContext { ctx in
                            ctx.translateBy(x: 0, y: size.height)
                            ctx.scaleBy(x: 1, y: -1)
                            ScreenshotBeautifyRenderer.drawArtisticWallpaper(
                                .studioMono, in: ctx, rect: CGRect(origin: .zero, size: size))
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .task {
                radialWallpaper = await ScreenshotBackdropStore.shared.image(
                    for: .systemWallpaper(path: "/System/Library/Desktop Pictures/Radial Sky Blue.heic"),
                    screen: nil, preview: true)
            }
    }

    private func desktopChrome(width: CGFloat, height: CGFloat, scale: CGFloat) -> some View {
        let unit = min(width / 404, height / 260)
        let bar = max(8 * unit, (screen.visibleFrame.minY - screen.frame.minY) * scale)
        return VStack(spacing: 0) {
            HStack(spacing: 5 * unit) {
                ForEach([5, 19, 14, 10, 16], id: \.self) { length in
                    DSRadius.shape(DSRadius.xs).fill(DSColor.Border.glassRim).frame(width: CGFloat(length) * unit, height: 3 * unit)
                }
                Spacer()
                ForEach([4, 6, 12], id: \.self) { length in
                    DSRadius.shape(DSRadius.xs).fill(DSColor.Border.glassRim).frame(width: CGFloat(length) * unit, height: 3 * unit)
                }
            }
            .padding(.horizontal, 8 * unit).frame(height: bar)
            .background(DSColor.Border.glassRim.opacity(0.36))
            Spacer()
            HStack(spacing: 3 * unit) {
                ForEach(0..<11, id: \.self) { index in
                    let tones = [DSColor.Surface.desktopSky, DSColor.Border.glassRim, DSColor.Surface.desktopRidge]
                    DSRadius.shape(DSRadius.xs).fill(tones[index % tones.count])
                        .frame(width: 11 * unit, height: 11 * unit)
                }
            }
            .padding(3 * unit).background(DSColor.Border.glassRim.opacity(0.42), in: DSRadius.shape(DSRadius.sm))
            .padding(.bottom, 3 * unit)
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    private func window(_ item: WindowRoomItem?, size: CGSize, active: Bool) -> some View {
        let shape = DSRadius.shape(DSRadius.sm)
        let iconSize = min(32, min(size.width, size.height) * 0.46)
        let selectedWindow = active && item != nil
        let blue = Color(nsColor: .systemBlue)
        return shape.fill(selectedWindow ? blue.opacity(0.46) : DSColor.Surface.cardElevated.opacity(active ? 0.96 : 0.72))
            .overlay(alignment: .top) {
                if size.height > 34 {
                    DSColor.Border.subtle.frame(height: 10)
                        .overlay(alignment: .leading) {
                            HStack(spacing: DSSpacing.xxs) {
                                ForEach(0..<3, id: \.self) { _ in
                                    Circle().fill(DSColor.Border.strong).frame(width: 3, height: 3)
                                }
                            }.padding(.leading, DSSpacing.xs)
                        }
                }
            }
            .overlay {
                if let item, iconSize >= 12 {
                    WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath, size: iconSize)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(selectedWindow ? blue : (active ? DSColor.Border.focus : DSColor.Border.glassRim),
                                   lineWidth: active ? DSBorderWidth.focus : DSBorderWidth.regular)
            }
            .frame(width: size.width, height: size.height)
            .dsElevation(.card)
    }

    @ViewBuilder private func commandPreview(_ id: WindowTilingCommandID, scale: CGFloat) -> some View {
        let seed = screen.visibleFrame.insetBy(dx: screen.visibleFrame.width * 0.22, dy: screen.visibleFrame.height * 0.2)
        let input = WindowTilingEngine.Input(command: id, windowFrame: seed, screens: screens.map(\.tilingScreen),
                                              gap: CGFloat(options.gap), screenGap: CGFloat(options.screenGap))
        if let placement = WindowTilingEngine.placement(for: input), placement.screenID == screen.id {
            let frame = projected(placement.frame, scale: scale)
            window(nil, size: frame.size, active: true).offset(x: frame.minX, y: frame.minY)
        } else {
            LauncherFunctionIcon(kind: .windowTiling(WindowTilingCatalog.command(id)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The dedicated browser shares its geometry and preview artwork with the editor.
struct WindowManagementDetail: View {
    let model: LauncherModel
    let result: SearchResult
    @State private var screens: [WindowRoomScreen] = []

    private var room: WindowRoom? {
        guard result.target.kind == "window-room", let id = UUID(uuidString: result.target.identifier) else { return nil }
        return model.app.preferences.enabledWindowRoom(id: id)
    }
    private var command: WindowTilingCommand? {
        WindowTilingCatalog.command(rawValue: result.target.identifier)
    }

    private var displays: [WindowRoomScreen] {
        let ids = Set((room?.items ?? []).compactMap { WindowRoomEngine.resolveScreen(for: $0.display, in: screens)?.screen.id })
        return screens.filter { ids.isEmpty ? $0.isPrimary : ids.contains($0.id) }
    }

    var body: some View {
        PreviewDetailPane {
            HStack(spacing: DSSpacing.sm) {
                ForEach(displays, id: \.id) { display in
                    WindowLayoutPreview(screen: display, screens: screens, items: room?.items ?? [],
                                        options: model.app.preferences.windowTilingOptions, command: command?.id)
                }
            }.padding(.horizontal, GlassWindowLayout.contentInset)
        } metadata: {
            PreviewInformation(rows: rows)
        }
        .onAppear { screens = ToolService.connectedWindowRoomScreens() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = ToolService.connectedWindowRoomScreens()
        }
    }

    private var rows: [PreviewInformation.Row] {
        var rows: [PreviewInformation.Row] = []
        func info(_ title: String, _ value: String) {
            guard !value.isEmpty else { return }
            rows.append(.init(title) {
                DSLabel(value).dsTextStyle(.body).fileNameLineLimit(1).help(value)
            })
        }
        info(L10n.text("名称"), result.title)
        if let room {
            info(L10n.text("窗口"), L10n.format("%d 个窗口", room.items.count))
            info(L10n.text("应用"), room.uniqueApplicationNames.joined(separator: L10n.text("、", table: .windowManagement)))
        } else if let command {
            info(L10n.text("指令"), L10n.text(command.group.titleKey, table: .windowManagement))
        } else {
            info(L10n.text("窗口"), result.subtitle)
        }
        if let alias = model.keyword(for: result) { info(L10n.text("别名"), alias) }
        if let shortcut = model.windowCommandShortcutLabel(for: result), !shortcut.isEmpty {
            rows.append(.init(L10n.text("快捷键")) { DSKeycaps(shortcut: shortcut) })
        }
        for screen in displays {
            info(screen.localizedName, "\(Int(screen.frame.width)) × \(Int(screen.frame.height))")
        }
        return rows
    }
}
