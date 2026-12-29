import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

@main @MainActor
enum SettingsCellRegression {
    /// Keep native controls and fields in the snapshot without ordering a window on screen.
    private static func snapshot(_ name: String?, _ scheme: ColorScheme, _ content: some View) async throws -> NSBitmapImageRep {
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
        if let name {
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/settings-\(name)-\(scheme)@2x.png"))
        }

        return bitmap
    }

    private static func assertHeights(_ app: AppModel, _ scheme: ColorScheme) async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let permissions = PermissionSettingsModel()
        permissions.states[.accessibility] = .authorized
        permissions.states[.calendar] = .notDetermined
        let page = SettingsForm {
            Section {
                Toggle(L10n.text("启用窗口分屏", table: .windowManagement), isOn: .constant(true))
            }
            SettingsSection(L10n.text("系统权限")) {
                PermissionSettingsRow(permission: .accessibility, model: permissions, toast: app.settingsToast)
            }
            Section {
                PermissionOverviewRow(permission: .accessibility, model: permissions, toast: app.settingsToast)
            }
            Section {
                PermissionOverviewRow(permission: .calendar, model: permissions, toast: app.settingsToast)
            }
            SettingsSection(L10n.text("指令与快捷键"), rowsEnabled: false) {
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
        .frame(width: SettingsMetrics.detailMinimumWidth, height: 600)
        let bitmap = try await snapshot("row-heights", scheme, page)

        // Scan inside the left card inset, then between the icon and title for the one-pixel divider.
        let inset = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding - 1) * 2)
        let cards = cardSpans(bitmap, x: inset)
        precondition(cards.count == 6, "Expected six Settings cards: \(cards)")
        let commands = cards[4]
        let gap = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding
            + SettingsMetrics.listIconSize + SettingsMetrics.listIconSpacing / 2) * 2)
        let divider = commands.filter { y in
            abs(bitmap.colorAt(x: gap, y: y)!.redComponent - bitmap.colorAt(x: inset, y: y)!.redComponent) > 0.02
        }
        precondition(divider.count == 1, "Expected a single physical divider pixel: \(divider)")
        let heights = [cards[0].count, cards[1].count, cards[2].count, cards[3].count,
                       divider[0] - commands.lowerBound,
                       commands.upperBound - divider[0] - 1, cards[5].count]
        print("\(scheme) switch, feature, status, grant, panel, command, picker + button: \(heights) px")
        let row = Int(SettingsMetrics.singleLineRowHeight * 2)
        precondition(heights.allSatisfy { $0 == row }, "Unexpected row heights: \(heights)")

        // Measure the production toggle and the heading immediately below it.
        let quick = try await snapshot("quick-actions", scheme, QuickActionsSettingsView(app: app)
            .toggleStyle(.settingsSwitch)
            .frame(width: SettingsMetrics.detailMinimumWidth, height: 520))
        let canvasRed = quick.colorAt(x: 0, y: 10)!.redComponent
        let edges = (0..<quick.pixelsHigh).filter {
            abs(quick.colorAt(x: inset, y: $0)!.redComponent - canvasRed) > 0.015
        }
        guard let start = edges.first, edges.count > row else { fatalError("Missing Quick Actions cards") }
        precondition(edges[row - 1] == start + row - 1 && edges[row] > start + row,
                     "Enable Quick Actions must occupy one 56 pt row")
        func headingInk(_ image: NSBitmapImageRep, _ range: Range<Int>) -> CGFloat {
            range.map { y in
                ((inset + 2)..<(inset + 202)).map { x in
                    abs(image.colorAt(x: x, y: y)!.redComponent - canvasRed)
                }.max()!
            }.max()!
        }
        let headerInk = headingInk(quick, (start + row)..<edges[row])
        let disabledInk = headingInk(bitmap, cards[3].upperBound..<commands.lowerBound)
        let expected = (scheme == .dark ? 1 - canvasRed : canvasRed) * (scheme == .dark ? 0.42 : 0.40)
        precondition(abs(headerInk - expected) < 0.05, "Unexpected section header contrast \(headerInk)")
        precondition(abs(headerInk - disabledInk) < 0.02, "Disabled rows dimmed the heading")
        print("\(scheme) Enable Quick Actions \(row) px, heading ink \(headerInk)")

        let export = try await snapshot("backup-export", scheme, BackupExportHeader(
            selection: .constant(BackupSection.all), export: {})
            .settingsCardRow().frame(width: SettingsMetrics.detailMinimumWidth))
        precondition(export.pixelsHigh == row, "Export must remain a single-line row")
        let imports = try await snapshot("backup-imports", scheme, SettingsForm {
            Section {
                BackupImportRow(app: app, raycastOnly: false)
                BackupImportRow(app: app, raycastOnly: true)
            }
        }.frame(width: SettingsMetrics.detailMinimumWidth, height: 180))
        let base = imports.colorAt(x: 0, y: 10)!.redComponent
        let pixels = (0..<imports.pixelsHigh).filter {
            abs(imports.colorAt(x: inset, y: $0)!.redComponent - base) > 0.015
        }
        precondition(pixels.count == 2 * row + 1,
                     "Expected two single-line import rows and one divider: \(pixels.count) px")
        let middle = pixels[row]
        precondition(abs(imports.colorAt(x: gap, y: middle)!.redComponent
                         - imports.colorAt(x: inset, y: middle)!.redComponent) > 0.02,
                     "Asky and Raycast import rows must be equally tall")
        precondition(SettingsMetrics.listIconSize == 20 && SettingsMetrics.listIconSpacing == 12)
        for top in [pixels[0], middle + 1] {
            let left = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding) * 2)
            let center = top + row / 2
            let background = imports.colorAt(x: gap, y: center)!
            let ink = ((left - 4)..<gap).filter { x in
                ((center - 8)...(center + 8)).contains { y in
                    let color = imports.colorAt(x: x, y: y)!
                    return abs(color.redComponent - background.redComponent) > 0.05
                        || abs(color.greenComponent - background.greenComponent) > 0.05
                        || abs(color.blueComponent - background.blueComponent) > 0.05
                }
            }
            precondition(ink.first == left && ink.last == left + 39, "Expected 40 px logo at \(left), got \(ink)")
        }
        print("\(scheme) Asky and Raycast imports: two \(row) px rows at 2x")

        let shortcuts = SettingsForm {
            ShortcutsSettingsView(app: app).localSection(.chat)
        }
        .environment(\.isShortcutsSettingsPage, true)
        .frame(width: SettingsMetrics.detailMinimumWidth, height: 240)
        let chat = try await snapshot("chat-shortcuts", scheme, shortcuts)
        let background = chat.colorAt(x: 0, y: 10)!.redComponent
        let card = (0..<chat.pixelsHigh).filter {
            abs(chat.colorAt(x: inset, y: $0)!.redComponent - background) > 0.015
        }
        precondition(card.count == 3 * row + 2, "Unexpected chat shortcuts height: \(card.count) px")
        for offset in [row, 2 * row + 1] {
            let y = card[offset]
            precondition(abs(chat.colorAt(x: gap, y: y)!.redComponent - chat.colorAt(x: inset, y: y)!.redComponent) > 0.02)
        }
        print("\(scheme) chat shortcuts: three \(row) px rows")
    }

    private static func cardSpans(_ bitmap: NSBitmapImageRep, x: Int) -> [Range<Int>] {
        let canvas = bitmap.colorAt(x: 0, y: 10)!.redComponent
        var spans: [Range<Int>] = []
        var start: Int?
        for y in 0..<bitmap.pixelsHigh {
            if abs(bitmap.colorAt(x: x, y: y)!.redComponent - canvas) > 0.015 {
                if start == nil { start = y }
            } else if let first = start {
                spans.append(first..<y)
                start = nil
            }
        }
        return spans
    }

    /// Each folder list has one picker row, followed immediately by the saved entries.
    private static func assertSearchLists(_ app: AppModel, _ scheme: ColorScheme) async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let lists: [(SettingsExtensionRoute, String, Int)] = [
            (.searchIncludedFolders, "included", app.settings.fileScopes.count),
            (.searchExcludedDirectories, "ignored", app.settings.excludedDirectories.count)
        ]
        for (route, name, count) in lists {
            let page = SearchExtensionDescriptor().makeSubpageView(for: route, app: app, onBack: {})!
            let rows = 1 + max(1, count)
            let rowPixels = 112
            let stride = rowPixels + 1
            let listHeight = rows * stride - 1
            let image = try await snapshot("search-\(name)", scheme, page
                .toggleStyle(.settingsSwitch)
                .frame(width: SettingsMetrics.detailMinimumWidth, height: ceil(CGFloat(listHeight) / 2) + 220))
            let edge = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding) * 2)
            // The ignore page also has a separate gitignore switch above the list.
            let card = cardSpans(image, x: edge - 1).last!
            precondition(card.count == listHeight, "Unexpected \(name) list height: \(card.count)")
            for index in 1..<rows {
                let y = card.lowerBound + index * stride - 1
                for x in [edge, image.pixelsWide - edge] {
                    precondition(abs(image.colorAt(x: x - 1, y: y)!.redComponent
                        - image.colorAt(x: x, y: y)!.redComponent) > 0.02, "Misaligned \(name) divider at \(x), \(y)")
                }
            }
            print("\(scheme) search \(name): \(rows) × 112 px, \(rows - 1) inset dividers")
        }
    }

    /// Measure card edges independently of the SwiftUI layout constants.
    private static func assertFeedbackLayout(_ app: AppModel, _ scheme: ColorScheme) async throws {
        guard #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility else { return }
        let toast = app.settingsToast
        let permission = PermissionSettingsModel()
        let failure = L10n.text("组合键已被占用，请换一个")
        let actions = app.cloudSync.viewActions
        let normal = iCloudSyncDisplayState.idle
        var baseline: [Range<Int>]?
        for state in [normal, .syncing, .error("offline"), .permissionDenied("fixture"),
                      .accountUnavailable("fixture"), .entitlementUnavailable] {
            let failed = state != normal
            let available = state == normal || state == .syncing || state == .error("offline")
            app.hotKeyStatus = failed ? failure : ""
            app.windowSearchHotKeyStatus = app.hotKeyStatus
            app.panelHotKeyStatuses[.windowManagement] = app.hotKeyStatus
            permission.states[.accessibility] = failed ? .denied : .authorized
            let sync = iCloudSyncViewState(isEnabled: true, syncNotepad: false, syncSnippets: false,
                syncMemory: false, syncSettings: false, displayState: state, backendKind: .iCloudDrive,
                canEnable: available, lastSyncedAt: nil, pendingCount: failed ? 3 : 0)
            let page = SettingsForm {
                Section {
                    GlobalShortcutRow(app: app, slot: .launcher)
                    GlobalShortcutRow(app: app, slot: .windowSearch)
                    PanelShortcutRow(app: app, panel: .windowManagement)
                    PermissionSettingsRow(permission: .accessibility, model: permission, toast: toast)
                    ExternalMCPToolsSection(app: app, state: MCPServerState(status: failed ? .failed("offline") : .disconnected),
                                            id: "offline")
                }
                iCloudSyncSettingsView(state: sync, actions: actions, router: app.settingsRouter)
            }
            .environment(toast)
            .toggleStyle(.settingsSwitch)
            .frame(width: SettingsMetrics.detailMinimumWidth, height: 800)
            let bitmap = try await snapshot(nil, scheme, page)
            precondition(toast.current == nil, "Passive state changes must be silent")
            let inset = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding - 1) * 2)
            let spans = cardSpans(bitmap, x: inset)
            precondition(spans.map(\.count) == [564, 225, 451], "Unexpected card spans: \(spans)")
            for (span, rows) in zip(spans, [5, 2, 4]) {
                for index in 1..<rows {
                    let y = span.lowerBound + index * 113 - 1
                    precondition(abs(bitmap.colorAt(x: inset + 5, y: y)!.redComponent
                        - bitmap.colorAt(x: inset, y: y)!.redComponent) > 0.02, "Missing divider at \(y)")
                }
            }
            if let baseline { precondition(spans == baseline, "Shift: \(spans)") }
            else { baseline = spans }
            state.reportFailure(to: toast, actions: actions)
            switch state {
            case .permissionDenied, .accountUnavailable:
                precondition(toast.current?.kind == .warning && toast.current?.actionTitle != nil)
            case .error, .entitlementUnavailable: precondition(toast.current?.kind == .error)
            default: precondition(toast.current == nil)
            }
            toast.dismiss()
            print("\(scheme) \(state) 11 rows × 112 px, cards \(spans), delta 0.0 pt")
        }
        app.hotKeyStatus = ""
        app.windowSearchHotKeyStatus = ""
        app.panelHotKeyStatuses.removeValue(forKey: .windowManagement)
    }

    /// Compose native rows without starting a provider probe or opening a folder.
    private static func buttonSamples(_ app: AppModel, scheme: ColorScheme, compact: Bool) -> some View {
        func provider(_ id: LocalAIProvider, installed: Bool) -> some View {
            LocalAIProviderRow(app: app, provider: id, result: .constant(nil))
                .settingsRow(installed: installed).settingsCardRow()
        }
        return VStack(spacing: SettingsMetrics.sectionSpacing) {
            HStack {
                Text(L10n.text("已保存笔记", table: .notepad))
                Spacer()
                SettingsButton(L10n.text("清空")) {}
            }.settingsCardRow().settingsCardSurface()
            VStack(spacing: 0) {
                provider(.codex, installed: true)
                SettingsCardDivider()
                provider(.claude, installed: true)
                SettingsCardDivider()
                provider(.cursor, installed: false)
                SettingsCardDivider()
                provider(.opencode, installed: false)
            }.settingsCardSurface()
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.text("保存位置"))
                    Spacer()
                    SettingsOutputDirectoryPicker(title: L10n.text("保存位置"), directory: .downloadsDirectory,
                                                  defaultDirectory: .downloadsDirectory, save: { _ in })
                }.settingsCardRow()
                SettingsCardDivider()
                SettingsNavigationRow("GitHub", value: "@Niall-Young", isExternalLink: true, action: {}) {
                    SettingsListGlyph(asset: "GitHubMark")
                }.settingsCardRow()
                if !compact {
                    SettingsCardDivider()
                    SettingsNavigationRow("Asky MCP", value: mcpEnabledSummary(false), statusTone: .neutral) {}
                        .settingsCardRow()
                }
            }.settingsCardSurface()
            SettingsLinkButton(title: L10n.text("阅读插件开发指南", table: .plugins)) {}
        }
        .font(.system(size: SettingsMetrics.rowTitleSize))
        .foregroundStyle(ThemeColor.kText)
        .padding(compact ? 16 : SettingsMetrics.contentHorizontalPadding)
        .frame(width: compact ? 400 : SettingsMetrics.detailMinimumWidth)
        .background(SolidWindowPalette.settingsWindowBackground(scheme))
        .environment(\.colorScheme, scheme)
    }

    private static func assertButtons(_ app: AppModel) async throws {
        for scheme in [ColorScheme.light, .dark] {
            for title in ["清空", "连接", "去授权"] {
                let button = SettingsButton(L10n.text(title), isLoading: false, loadingTitle: L10n.text("检查中…")) {}
                let size = NSHostingView(rootView: button.environment(\.colorScheme, scheme)).fittingSize
                let expected = NSHostingView(rootView: Text(L10n.text(title)).font(.system(size: 14))).fittingSize
                precondition(size.width == expected.width + 24 && size.height == 32, "\(title): \(size)")
                print("\(scheme) \(title) \(size)")
            }
            let badge = SettingsStatusBadge(title: L10n.text("未安装"))
            let size = NSHostingView(rootView: badge.environment(\.colorScheme, scheme)).fittingSize
            precondition(size.height == 26)
            let row = LocalAIProviderRow(app: app, provider: .cursor, result: .constant(nil))
                .settingsRow(installed: false).settingsCardRow().settingsCardSurface().frame(width: 344)
            let image = try await snapshot(nil, scheme, row)
            let mid = image.pixelsHigh / 2
            let refreshLeft = image.pixelsWide - Int(2 * (SettingsMetrics.rowHorizontalPadding +
                (SettingsMetrics.rowActionSize + SettingsMetrics.rowActionGlyphSize) / 2))
            let base = image.colorAt(x: refreshLeft, y: mid)!.redComponent
            let right = (0..<refreshLeft).last { abs(image.colorAt(x: $0, y: mid)!.redComponent - base) > 0.025 }!
            let edges = (0..<image.pixelsHigh).filter {
                abs(image.colorAt(x: right - 1, y: $0)!.redComponent - base) > 0.025
            }
            // Measure the gap to the button hit area, and compare both painted centers.
            let refreshInk = (0..<image.pixelsHigh).filter { y in
                (refreshLeft..<(refreshLeft + Int(SettingsMetrics.rowActionSize * 2))).contains { x in
                    abs(image.colorAt(x: x, y: y)!.redComponent - base) > 0.1
                }
            }
            let gap = CGFloat(refreshLeft - right - 1) / 2
            let offset = CGFloat(edges.first! + edges.last! - refreshInk.first! - refreshInk.last!) / 4
            print("\(scheme) badge \(size) gap \(gap) pt, midY delta \(offset) pt")
            precondition(gap == SettingsMetrics.listIconSpacing && offset == 0)
        }
        for compact in [true, false] {
            let name = compact ? "buttons-closeup-1to1" : "clear-and-link-buttons-light-dark"
            let image = try await snapshot(nil, .light, HStack(spacing: 0) {
                buttonSamples(app, scheme: .light, compact: compact)
                buttonSamples(app, scheme: .dark, compact: compact)
            })
            precondition(image.pixelsHigh <= 1400)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: "build/\(name)@2x.png"))
        }
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        app.settings.fileScopes = ["/Users/Asky"]
        app.settings.excludedDirectories.append("~/Downloads/Archive")
        try await assertButtons(app)
        let width = SettingsMetrics.detailMinimumWidth - 2 * SettingsMetrics.contentHorizontalPadding
        let room = WindowRoom(name: "工作空间", items: [
            WindowRoomItem(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", placement: .preset(.leftHalf)),
            WindowRoomItem(bundleIdentifier: "com.apple.Notes", applicationName: "备忘录", placement: .preset(.rightHalf))
        ])
        for scheme in [ColorScheme.light, .dark] {
            try await assertHeights(app, scheme)
            try await assertSearchLists(app, scheme)
            try await assertFeedbackLayout(app, scheme)
            var folderPixels: [NSColor]?
            func capture(_ name: String, title label: String, _ row: some View,
                         rowWidth: CGFloat = width) async throws {
                let bitmap = try await snapshot("icon-\(name)", scheme, row
                    .font(.system(size: SettingsMetrics.rowTitleSize))
                    .foregroundStyle(ThemeColor.kText)
                    .toggleStyle(.settingsSwitch)
                    .settingsCardRow()
                    .settingsCardSurface()
                    .frame(width: rowWidth)
                    .padding(12))
                // Descenders shift the ink center relative to the line box. Measure the same title
                // centered on its own, independent of the alignment guide under test.
                let reference = try await snapshot(nil, scheme, Text(label)
                    .font(.system(size: SettingsMetrics.rowTitleSize))
                    .foregroundStyle(ThemeColor.kText)
                    .fixedSize()
                    .frame(width: 120, height: 60, alignment: .leading)
                    .padding(.horizontal, 12))
                let start = Int((12 + SettingsMetrics.rowHorizontalPadding) * 2)
                let iconEnd = start + Int(SettingsMetrics.listIconSize * 2)
                let title = start + Int(SettingsMetrics.listTextInset * 2)
                func inkRows(_ bitmap: NSBitmapImageRep, _ range: Range<Int>) -> [Int] {
                    let background = bitmap.colorAt(x: bitmap === reference ? 16 : start - 8, y: bitmap.pixelsHigh / 2)!
                    return (32..<(bitmap.pixelsHigh - 32)).filter { y in
                        range.contains { x in
                            let pixel = bitmap.colorAt(x: x, y: y)!
                            return abs(pixel.redComponent - background.redComponent) > 0.2
                                || abs(pixel.greenComponent - background.greenComponent) > 0.2
                                || abs(pixel.blueComponent - background.blueComponent) > 0.2
                        }
                    }
                }
                let icon = inkRows(bitmap, start..<iconEnd)
                if ["add", "folder", "deleted"].contains(name) {
                    precondition(bitmap.pixelsHigh == Int((SettingsMetrics.singleLineRowHeight + 24) * 2))
                    precondition(!inkRows(bitmap, start..<(start + 8)).isEmpty, "Icon inset changed")
                    precondition(inkRows(bitmap, iconEnd..<title).isEmpty, "Icon extends into the title gap")
                    precondition(!inkRows(bitmap, title..<(title + 8)).isEmpty, "Title inset changed")
                }
                if name == "folder" || name == "deleted" {
                    let pixels = (0..<bitmap.pixelsHigh).flatMap { y in
                        (start..<iconEnd).map { x in bitmap.colorAt(x: x, y: y)! }
                    }
                    if name == "folder" { folderPixels = pixels }
                    else { precondition(pixels == folderPixels, "Notes folders must share one glyph") }
                }
                let text = inkRows(bitmap, title..<(title + 120))
                let referenceInk = inkRows(reference, 24..<144)
                guard let top = icon.first, let bottom = icon.last, let first = text.first,
                      let referenceTop = referenceInk.first, let referenceBottom = referenceInk.last else {
                    fatalError("Missing artwork or title in \(name)")
                }
                let firstLineCenter = CGFloat(reference.pixelsHigh - 1) / 2 + CGFloat(first - referenceTop)
                let iconCenter = CGFloat(top + bottom) / 2
                let delta = (iconCenter - firstLineCenter) / 2
                print("\(name) \(scheme) icon offset: \(delta) pt")
                precondition(abs(delta) <= 1, "\(name) \(scheme) icon off first line by \(delta) pt")
                if name == "wrapped" {
                    precondition(text.last! - first > referenceBottom - referenceTop + 20, "Title must wrap")
                }
            }
            let add = L10n.text("添加")
            try await capture("add", title: add, SettingsListAddRow(add) {})
            for (kind, name) in [("folder", "Notes"), ("deleted", "Recently Deleted"), ("deleted", "最近删除")] {
                let row = Toggle(isOn: .constant(true)) { SettingsFolderLabel(title: name) }
                try await capture(kind, title: name, row)
            }
            let directory = SettingsFolderLabel(title: String(repeating: "Long folder name / ", count: 20))
            let directoryImage = try await snapshot(nil, scheme, directory.settingsCardRow().frame(width: 260))
            precondition(directoryImage.pixelsHigh == 112, "Folder paths must stay on a single 56 pt row")
            // A plain setting starts at the card inset, with no reserved artwork column.
            let playing = try await snapshot("now-playing", scheme, SystemActionsNowPlayingToggle(isOn: .constant(true))
                .toggleStyle(.settingsSwitch).settingsCardRow().settingsCardSurface()
                .frame(width: width).padding(12))
            let start = Int((12 + SettingsMetrics.rowHorizontalPadding) * 2)
            let background = playing.colorAt(x: start - 8, y: playing.pixelsHigh / 2)!
            for half in [32..<(playing.pixelsHigh / 2), (playing.pixelsHigh / 2)..<(playing.pixelsHigh - 32)] {
                let leading = (start..<(start + 60)).first { x in
                    half.contains { y in
                        let pixel = playing.colorAt(x: x, y: y)!
                        return abs(pixel.greenComponent - background.greenComponent) > 0.2
                            && abs(pixel.blueComponent - pixel.redComponent) < 0.08
                    }
                }
                precondition((leading ?? Int.max) <= start + 5, "Now Playing label must align to the card inset")
            }
            try await capture("backup", title: BackupSection.commands.title,
                BackupToggle(section: .commands, selection: .constant([.commands]),
                    detail: L10n.format("自定义指令 %d 项\n别名 %d 项", 12, 3)))
            try await capture("window-room", title: room.name, WindowRoomSettingsRow(app: app, room: room, enabled: true,
                shortcutWidth: 0, onRestore: {}, onEdit: {}, onDelete: {}))
            let singleTitle = L10n.text("多窗口场景")
            try await capture("single", title: singleTitle, SettingsNavigationRow(singleTitle, value: L10n.format("%d 项", 1),
                action: {}) { LauncherFunctionIcon(kind: .windowRoom()).settingsListIcon() })
            let longTitle = L10n.text("在系统动作面板与媒体搜索顶部显示当前播放曲目及控制按钮", table: .systemActions)
            try await capture("wrapped", title: longTitle, SettingsIconLabel {
                LauncherFunctionIcon(kind: .nowPlaying).settingsListIcon()
                SettingsRowLabel(title: longTitle)
            }, rowWidth: 222)
        }
        precondition(Keychain.systemOperationCount == 0)
        print("PASS system credential operations = 0")
        print("Settings row icons align with the first title line in both appearances")
    }
}
