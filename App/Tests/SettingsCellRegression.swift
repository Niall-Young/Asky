import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

@main @MainActor
enum SettingsCellRegression {
    /// Keep native controls and fields in the snapshot without ordering a window on screen.
    private static func snapshot(_ name: String?, _ scheme: ColorScheme, _ content: some View,
                                 scrollToEnd: Bool = false) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content
            .frame(maxHeight: .infinity)
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.settingsControlSurface, .page)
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
        if scrollToEnd {
            func findScroll(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                return view.subviews.lazy.compactMap { findScroll($0) }.first
            }
            let scroll = findScroll(host)!
            let document = scroll.documentView!
            let travel = document.bounds.height - scroll.contentView.bounds.height
            precondition(travel > 0)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? travel : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
        }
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

    @MainActor
    private final class FakeAXWindow: WindowDragSnapWindow {
        let initialFrame = CGRect(x: 120, y: 100, width: 400, height: 300)
        var preSnapFrame: CGRect?
        var screens: [WindowDragSnap.Screen] {
            let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
            return [.init(id: 1, frame: bounds, visibleFrame: bounds)]
        }
        lazy var current = initialFrame
        var reads = 0
        var writes: [CGRect] = []

        func frame() async -> CGRect? {
            reads += 1
            return current
        }

        func restore(_ frame: CGRect) async -> Bool {
            writes.append(frame)
            current = frame
            return true
        }

        func commit(_ placement: WindowDragSnap.Placement, expected: CGSize, gap: CGFloat) async {
            precondition(expected == current.size && gap == 10)
            writes.append(placement.frame)
        }
    }

    private static func assertDragSession() async {
        let start = CGPoint(x: 320, y: 120)
        let edge = CGPoint(x: 1, y: 350)
        let window = FakeAXWindow()
        let preview = WindowDragSnapPreviewController { panel in precondition(!panel.isVisible) }
        func session() -> WindowDragSnapMonitor.Drag {
            .init(target: window, start: start, gap: 10, preview: preview, mouseDown: { true })
        }
        let selection = session()
        selection.onCancel = { [weak selection] in selection?.cancel() }
        selection.track(CGPoint(x: 345, y: 120), at: 1)
        await selection.sampling?.value
        selection.track(edge, at: 2)
        await selection.sampling?.value
        precondition(window.reads == 1 && preview.displayed == nil && window.writes.isEmpty)
        selection.cancel()

        window.current = window.initialFrame.offsetBy(dx: 60, dy: 0)
        let interrupted = session()
        interrupted.track(edge, at: 3)
        await interrupted.sampling?.value
        precondition(preview.displayed?.tile == .leftHalf)
        interrupted.cancel()
        precondition(interrupted.release(edge, at: 4) == nil && preview.displayed == nil && window.writes.isEmpty)

        window.preSnapFrame = CGRect(x: 80, y: 40, width: 560, height: 420)
        let drag = session()
        drag.track(CGPoint(x: 380, y: 120), at: 5)
        await drag.sampling?.value
        precondition(window.writes == [CGRect(x: 100, y: 100, width: 560, height: 420)])
        drag.track(edge, at: 6)
        await drag.sampling?.value
        let locked = preview.displayed!
        let write = drag.release(edge, at: 7)
        precondition(preview.displayed == nil && !preview.panel.isVisible)
        await write?.value
        precondition(window.writes.count == 2 && window.writes.last == locked.frame)
        precondition(drag.release(edge, at: 8) == nil && !NSApp.isActive)
        print("PASS fake AX selection short circuit, cancellation, drag-out and single release write")
    }

    private struct Overlay: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    /// Use the production panel and its hosted views, replacing only the
    /// order-front operation. The synthetic screen uses AX points at 2×.
    private static func dragSnapScene(_ command: WindowTilingCommandID, scheme: ColorScheme) -> some View {
        let bounds = CGRect(x: 0, y: 0, width: 519, height: 264)
        let screen = WindowTilingEngine.Screen(id: 1, frame: bounds, visibleFrame: bounds)
        let placement = WindowTilingEngine.placement(for: .init(
            command: command, windowFrame: bounds, screens: [screen], gap: 10))!
        var presented = false
        let preview = WindowDragSnapPreviewController { _ in presented = true }
        let panel = preview.panel
        precondition(panel.styleMask.contains(.nonactivatingPanel) && panel.ignoresMouseEvents)
        precondition(!panel.canBecomeKey && !panel.canBecomeMain)
        precondition(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]))
        preview.show(placement, primaryHeight: bounds.height)
        let target = placement.frame
        precondition(presented && !panel.isVisible && !NSApp.isActive)
        precondition(panel.frame.size == target.size && panel.frame.minX == target.minX
                     && panel.frame.maxY == bounds.height - target.minY)
        let view = panel.contentView!
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        panel.contentView = nil
        preview.hide()
        precondition(preview.displayed == nil && !panel.isVisible)
        return RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(LinearGradient(colors: scheme == .dark
                ? [Color(red: 0.10, green: 0.17, blue: 0.25), Color(red: 0.23, green: 0.18, blue: 0.30)]
                : [Color(red: 0.83, green: 0.90, blue: 0.98), Color(red: 0.95, green: 0.89, blue: 0.96)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: bounds.width, height: bounds.height)
            .overlay(alignment: .topLeading) {
                Overlay(view: view)
                    .frame(width: target.width, height: target.height)
                    .offset(x: target.minX, y: target.minY)
            }
    }

    private static func assertWindowDragSnap(_ app: AppModel) async throws {
        let previous = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = previous }
        app.preferences.windowManagementEnabled = true
        let width = SettingsMetrics.detailMinimumWidth
        var columns: [NSBitmapImageRep] = []
        for scheme in [ColorScheme.light, .dark] {
            SurfaceCompatibility.state.liquidGlassEnabled = scheme == .light
            let column = VStack(spacing: 0) {
                SettingsForm {
                    Section { WindowManagementSwitches(app: app) }
                }.frame(width: width, height: 201)
                VStack(spacing: 14) {
                    dragSnapScene(.leftHalf, scheme: scheme)
                    dragSnapScene(.topRightQuarter, scheme: scheme)
                    dragSnapScene(.firstTwoThirds, scheme: scheme)
                }.padding(.bottom, 16)
            }
            let image = try await snapshot(nil, scheme, column)
            let edge = Int((SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding) * 2)
            let card = cardSpans(image, x: edge - 1).first!
            precondition(card.count == 338, "Window switches expected three 112 px rows and two separators, got \(card)")
            columns.append(image)
        }
        let first = columns[0]
        let result = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: first.pixelsWide * 2, pixelsHigh: first.pixelsHigh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        result.size = NSSize(width: width * 2, height: first.size.height)
        for (i, image) in columns.enumerated() {
            precondition(image.size == first.size && image.bitsPerPixel == 32)
            for y in 0..<image.pixelsHigh {
                let row = result.bitmapData! + y * result.bytesPerRow + i * image.pixelsWide * 4
                row.update(from: image.bitmapData! + y * image.bytesPerRow, count: image.pixelsWide * 4)
            }
        }
        try result.representation(using: .png, properties: [:])!.write(to: URL(filePath: "build/window-drag-snap-1to1@2x.png"))
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS drag snap, both appearances, 56 pt rows, isActive=false, system Keychain operations=0")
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
                SettingsCardDivider()
                provider(.antigravity, installed: true)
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
                    AskyMCPRow {}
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

    private static func assertMCPNavigation(_ scheme: ColorScheme) async throws {
        // The space immediately before the chevron must stay empty unless there is a diagnostic.
        func check(_ row: some View, diagnostic: Bool = false) async throws {
            let image = try await snapshot(nil, scheme, row.settingsCardRow().settingsCardSurface().frame(width: 420))
            let end = image.pixelsWide - Int(2 * SettingsMetrics.rowHorizontalPadding)
            let mid = image.pixelsHigh / 2
            let background = image.colorAt(x: end - 220, y: mid)!.redComponent
            func ink(_ range: Range<Int>) -> Bool {
                range.contains { x in
                    ((mid - 18)...(mid + 18)).contains { y in
                        abs(image.colorAt(x: x, y: y)!.redComponent - background) > 0.06
                    }
                }
            }
            precondition(ink((end - 32)..<end), "Missing navigation chevron")
            precondition(ink((end - 192)..<(end - 40)) == diagnostic, "Unexpected MCP navigation badge")
        }
        try await check(AskyMCPRow {})
        for enabled in [false, true] {
            let server = ExternalMCPServerConfig(name: "Figma Desktop", enabled: enabled, kind: .remote)
            for status in [ExternalMCPServerStatus.disconnected, .connected(tools: [], connectedAt: Date()), .disabled, .failed("offline")] {
                let summary = mcpServerSummary(enabled: enabled, status: status, authorizing: false)
                try await check(ExternalMCPRow(server: server, summary: summary) {},
                                diagnostic: enabled && status == .failed("offline"))
            }
        }
    }

    private static func assertButtons(_ app: AppModel) async throws {
        for scheme in [ColorScheme.light, .dark] {
            for title in ["清空", "连接", "去授权"] {
                let button = SettingsButton(L10n.text(title), isLoading: false, loadingTitle: L10n.text("检查中…")) {}
                let size = NSHostingView(rootView: button.environment(\.colorScheme, scheme)).fittingSize
                let expected = NSHostingView(rootView: Text(L10n.text(title)).font(.system(size: 14))).fittingSize
                precondition(size.width == expected.width + 24 && size.height == 24, "\(title): \(size)")
                print("\(scheme) \(title) \(size)")
            }
            let badge = SettingsStatusBadge(title: L10n.text("未安装"))
            let size = NSHostingView(rootView: badge.environment(\.colorScheme, scheme)).fittingSize
            let label = Text(L10n.text("未安装")).font(.system(size: 12, weight: .medium))
            precondition(size.height == 20 && size.width == NSHostingView(rootView: label).fittingSize.width + 17)
            for tone in SettingsStatusBadge.Tone.allCases {
                let tag = SettingsStatusBadge(title: L10n.text("已连接"), tone: tone)
                let renderer = ImageRenderer(content: tag.environment(\.colorScheme, scheme))
                renderer.scale = 2
                let pixels = NSBitmapImageRep(cgImage: renderer.cgImage!)
                precondition(pixels.pixelsHigh == 40 && pixels.colorAt(x: 3, y: 3)!.alphaComponent < 0.01)
                let midY = pixels.pixelsHigh / 2
                let fill = pixels.colorAt(x: 9, y: midY)!.alphaComponent
                let alpha: CGFloat = tone == .neutral ? (scheme == .dark ? 0.08 : 0.055)
                                                     : (scheme == .dark ? 0.16 : 0.11)
                precondition(abs(fill - alpha) < 0.01)
                for x in 0...8 {
                    precondition(abs(pixels.colorAt(x: x, y: midY)!.alphaComponent - fill) < 0.01,
                                 "Unexpected rim on \(tone) in \(scheme)")
                }
            }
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

    private static func assertSettingsPages(_ root: URL) async throws {
        let permissions = PermissionSettingsModel(readState: { permission in
            switch permission {
            case .fullDiskAccess: .denied
            case .automation: .perTarget
            default: .authorized
            }
        })
        let app = try AppModel(root: root, permissionSettings: permissions)
        precondition(app.keychain.isIsolated)
        await permissions.refresh()
        LocalAIProviderRow.installedFixture = Set(LocalAIProvider.allCases.prefix(2))
        defer { LocalAIProviderRow.installedFixture = nil }
        app.preferences.systemSettingsEnabled = true
        app.preferences.windowManagementEnabled = true
        let width = SettingsMetrics.detailMinimumWidth
        for scheme in [ColorScheme.light, .dark] {
            let shortcuts = ShortcutsSettingsView(app: app).frame(width: width, height: 720)
            _ = try await snapshot("shortcuts-top", scheme, shortcuts)
            let bottom = try await snapshot("shortcuts-bottom", scheme, shortcuts, scrollToEnd: true)
            let cards = cardSpans(bottom, x: Int((SettingsMetrics.contentHorizontalPadding + 14) * 2))
            // Three single-line destinations and two physical separator pixels in one final card.
            precondition(cards.last?.count == 338, "Expected one three-row navigation card: \(cards)")
            _ = try await snapshot("backup", scheme, BackupSettingsView(app: app).frame(width: width, height: 900))
            _ = try await snapshot("local-ai", scheme, ModelSettingsView(app: app).frame(width: width, height: 720))
            _ = try await snapshot("permissions", scheme, PermissionSettingsView(app: app).frame(width: width, height: 900))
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
        try await assertSettingsPages(root.appending(path: "pages"))
        await assertDragSession()
        try await assertWindowDragSnap(app)
        try await assertButtons(app)
        for query in ["Antigravity", "agy", "反重力"] {
            precondition(SettingsSearchIndex.search(query, app: app).contains {
                $0.destination == .tab(.model, highlightID: "model-local")
            })
        }
        for scheme in [ColorScheme.light, .dark] {
            let page = SettingsForm {
                SettingsSection(L10n.text("本机 AI")) {
                    ForEach(LocalAIProvider.allCases, id: \.self) { provider in
                        LocalAIProviderRow(app: app, provider: provider, result: .constant(nil))
                            .settingsRow(installed: provider != .cursor && provider != .opencode)
                    }
                }
            }.frame(width: 580, height: 370)
            let image = try await snapshot("local-ai-rows", scheme, page)
            precondition(image.pixelsHigh == 740 && LocalAIProvider.allCases.count == 5)
        }
        let width = SettingsMetrics.detailMinimumWidth - 2 * SettingsMetrics.contentHorizontalPadding
        let room = WindowRoom(name: "工作空间", items: [
            WindowRoomItem(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", placement: .preset(.leftHalf)),
            WindowRoomItem(bundleIdentifier: "com.apple.Notes", applicationName: "备忘录", placement: .preset(.rightHalf))
        ])
        for scheme in [ColorScheme.light, .dark] {
            try await assertMCPNavigation(scheme)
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
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS system credential operations = 0")
        print("Settings row icons align with the first title line in both appearances")
    }
}
