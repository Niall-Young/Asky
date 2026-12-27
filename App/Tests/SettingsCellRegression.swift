import AppKit
import SwiftUI
import Theme
import ToolService

@main @MainActor
enum SettingsCellRegression {
    /// Keep native controls and fields in the snapshot without ordering a window on screen.
    private static func snapshot(_ name: String, _ scheme: ColorScheme, _ content: some View) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content
            .frame(maxHeight: .infinity)
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.displayScale, 2)
            .environment(\.colorScheme, scheme))
        let size = NSSize(width: ceil(host.fittingSize.width), height: ceil(host.fittingSize.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2),
            pixelsHigh: Int(host.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: URL(filePath: "build/settings-\(name)-\(scheme)@2x.png"))

        return bitmap
    }

    private static func assertHeights(_ app: AppModel, _ scheme: ColorScheme) async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let permissions = PermissionSettingsModel()
        permissions.states[.accessibility] = .authorized
        let page = SettingsForm {
            Section {
                Toggle(L10n.text("启用窗口分屏", table: .windowManagement), isOn: .constant(true))
            }
            Section(L10n.text("系统权限")) {
                PermissionSettingsRow(permission: .accessibility, model: permissions, toast: app.settingsToast)
            }
            Section(L10n.text("指令与快捷键")) {
                PanelShortcutRow(app: app, panel: .windowManagement)
                LauncherSearchCommandRow(app: app, commandID: "windows")
            }
            Section {
                LabeledContent(L10n.text("快捷键预设", table: .windowManagement)) {
                    HStack(spacing: 8) {
                        SettingsChoice(selection: .constant(""), options: [("", L10n.text("选择预设…", table: .windowManagement))])
                        SettingsButton(L10n.text("套用", table: .windowManagement)) {}
                    }
                }
            }
        }
        .toggleStyle(.settingsSwitch)
        .frame(width: SettingsMetrics.detailMinimumWidth, height: 440)
        let bitmap = try await snapshot("row-heights", scheme, page)

        // Scan inside the left card inset, then between the icon and title for the one-pixel divider.
        let inset = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding - 1) * 2)
        let canvas = bitmap.colorAt(x: 0, y: 10)!.redComponent
        var cards: [Range<Int>] = []
        var top: Int?
        for y in 0..<bitmap.pixelsHigh {
            if abs(bitmap.colorAt(x: inset, y: y)!.redComponent - canvas) > 0.015 {
                if top == nil { top = y }
            } else if let start = top {
                cards.append(start..<y)
                top = nil
            }
        }
        precondition(cards.count == 4, "Expected four Settings cards: \(cards)")
        let commands = cards[2]
        let gap = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding
            + SettingsMetrics.listIconSize + SettingsMetrics.listIconSpacing / 2) * 2)
        let divider = commands.filter { y in
            abs(bitmap.colorAt(x: gap, y: y)!.redComponent - bitmap.colorAt(x: inset, y: y)!.redComponent) > 0.02
        }
        precondition(divider.count == 1, "Expected a single physical divider pixel: \(divider)")
        let heights = [cards[0].count, cards[1].count, divider[0] - commands.lowerBound,
                       commands.upperBound - divider[0] - 1, cards[3].count]
        print("\(scheme) switch, status, panel, command, picker + button: \(heights) px")
        precondition(heights.allSatisfy { $0 == Int(SettingsMetrics.singleLineRowHeight * 2) }, "Unexpected row heights: \(heights)")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let width = SettingsMetrics.detailMinimumWidth - 2 * SettingsMetrics.contentHorizontalPadding
        let room = WindowRoom(name: "工作空间", items: [
            WindowRoomItem(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", placement: .preset(.leftHalf)),
            WindowRoomItem(bundleIdentifier: "com.apple.Notes", applicationName: "备忘录", placement: .preset(.rightHalf))
        ])
        for scheme in [ColorScheme.light, .dark] {
            try await assertHeights(app, scheme)
            func capture(_ name: String, _ row: some View, iconSize: CGFloat = SettingsMetrics.listIconSize,
                         rowWidth: CGFloat = width) async throws {
                let bitmap = try await snapshot("icon-\(name)", scheme, row
                    .font(.system(size: SettingsMetrics.rowTitleSize))
                    .foregroundStyle(ThemeColor.kText)
                    .toggleStyle(.settingsSwitch)
                    .settingsCardRow()
                    .settingsCardSurface()
                    .frame(width: rowWidth)
                    .padding(12))
                // Compare the visible artwork against the first band of title ink, independent of SwiftUI guides.
                let start = Int((12 + SettingsMetrics.rowHorizontalPadding) * 2)
                let title = start + Int((iconSize + SettingsMetrics.listIconSpacing) * 2)
                let background = bitmap.colorAt(x: start - 8, y: bitmap.pixelsHigh / 2)!
                func inkRows(_ range: Range<Int>) -> [Int] {
                    (32..<(bitmap.pixelsHigh - 32)).filter { y in
                        range.contains { x in
                            let pixel = bitmap.colorAt(x: x, y: y)!
                            return abs(pixel.redComponent - background.redComponent) > 0.2
                                || abs(pixel.greenComponent - background.greenComponent) > 0.2
                                || abs(pixel.blueComponent - background.blueComponent) > 0.2
                        }
                    }
                }
                let icon = inkRows(start..<(start + Int(iconSize * 2)))
                let text = inkRows(title..<(title + 120))
                guard let top = icon.first, let bottom = icon.last, let first = text.first else {
                    fatalError("Missing artwork or title in \(name)")
                }
                let last = zip(text, text.dropFirst()).first { $1 - $0 > 5 }?.0 ?? text.last!
                let delta = CGFloat(top + bottom - first - last) / 4
                print("\(name) \(scheme) icon offset: \(delta) pt")
                precondition(abs(delta) <= 1, "\(name) \(scheme) icon off first line by \(delta) pt")
                if name == "wrapped" { precondition(text.last! > last + 20, "Title must wrap") }
            }
            try await capture("now-playing", SystemActionsNowPlayingToggle(isOn: .constant(true)))
            try await capture("backup", BackupToggle(section: .commands, selection: .constant([.commands]),
                detail: L10n.format("自定义关键词 %d 项 · 别名 %d 项", 12, 3)), iconSize: 20)
            try await capture("window-room", WindowRoomSettingsRow(app: app, room: room, enabled: true,
                shortcutWidth: 0, onRestore: {}, onEdit: {}, onDelete: {}))
            try await capture("single", SettingsNavigationRow(L10n.text("多窗口场景"), value: L10n.format("%d 项", 1),
                action: {}) { LauncherFunctionIcon(kind: .windowRoom()).settingsListIcon() })
            try await capture("wrapped", SettingsIconLabel {
                LauncherFunctionIcon(kind: .nowPlaying).settingsListIcon()
                SettingsRowLabel(title: L10n.text("在系统动作面板与媒体搜索顶部显示当前播放曲目及控制按钮", table: .systemActions))
            }, rowWidth: 222)
        }
        print("Settings row icons align with the first title line in both appearances")
    }
}
