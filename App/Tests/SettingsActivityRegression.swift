import AppKit
import AgentHost
import LocalStore
import SwiftUI
import ToolService

@MainActor
enum SettingsActivityRegression {
    static func timeline() {
        let origin = ContinuousClock.now
        func at(_ ms: Int) -> ContinuousClock.Instant { origin + .milliseconds(ms) }
        for duration in [50, 179, 220, 630, 900] {
            var state = DSAsyncActivityPresentation()
            state.setBusy(true, at: origin)
            precondition(state.isBusy && !state.showsBusyUI && state.deadline == at(180))
            for time in 1...max(duration, 900) {
                if time == duration { state.setBusy(false, at: at(time)) }
                if let deadline = state.deadline { state.fire(deadline, at: at(time)) }
                precondition(state.isBusy == (time < duration))
                precondition(state.showsBusyUI == (duration >= 180 && time >= 180 && time < max(630, duration)))
            }
            precondition(state.deadline == nil)
            print("PASS virtual duration=\(duration) visible=\(duration < 180 ? 0 : max(630, duration) - 180) ms")
        }
        var state = DSAsyncActivityPresentation()
        state.setBusy(true, at: origin)
        state.setBusy(false, at: at(10))
        state.setBusy(true, at: at(20))
        state.fire(at(180), at: at(180))
        precondition(!state.showsBusyUI)
        state.fire(at(200), at: at(200))
        state.setBusy(false, at: at(210))
        state.setBusy(true, at: at(240))
        state.fire(at(650), at: at(650))
        precondition(state.showsBusyUI && state.deadline == nil)
        state.reset()
        state.setBusy(true, at: at(700))
        state.reset()
        state.fire(at(880), at: at(900))
        precondition(!state.showsBusyUI && !state.isBusy && state.deadline == nil)
        print("PASS cancel, re-entry, stale callbacks, disappear")
    }

    static func windowSize(_ app: AppModel) throws {
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let w = SettingsMetrics.windowWidth
        precondition(window.minSize.width == w && window.maxSize.width == w)
        precondition(window.contentMinSize.width == w && window.contentMaxSize.width == w)
        precondition(window.styleMask.contains(.resizable))
        var panes: [CGFloat]?
        for width in [1200, 1400, 480, 800] {
            let h = CGFloat(width == 1400 ? 980 : 900)
            let rect = CGRect(x: 60, y: 80, width: CGFloat(width), height: h)
            window.setFrame(rect, display: false)
            precondition(window.frame.size == CGSize(width: w, height: h), "frame \(window.frame)")
            window.setFrame(rect, display: false, animate: false)
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(window.frame.width == w && window.frame.height == h && window.contentView?.bounds.width == w)
            let split = AISettingsRegression.views(window.contentView!).compactMap { $0 as? NSSplitView }.first!
            let widths = split.arrangedSubviews.map { $0.frame.width }
            precondition(widths.count == 2 && widths.first == SettingsMetrics.sidebarWidth)
            if let panes { precondition(panes == widths) } else { panes = widths }
            precondition(!window.isVisible && !NSApp.isActive)
            print("PASS setFrame proposed=\(rect.size) actual=\(window.frame.size) panes=\(widths) Δwidth=0")
        }
        window.setContentSize(CGSize(width: 1300, height: 760))
        precondition(window.frame.width == w && window.frame.height == 760)
        window.setAccessibilityFrame(CGRect(x: 80, y: 75, width: 1400, height: 870))
        precondition(window.frame.width == w && window.frame.height == 870)
        print("PASS contentSize + accessibilityFrame actual=\(window.frame.size) limits=\(window.minSize) ... \(window.maxSize)")
    }

    private struct Geometry: Equatable {
        var row, card, next, action: CGRect
        var time: CGRect?
    }

    static func geometry(_ app: AppModel, scheme: ColorScheme, states: [LocalFileIndex.BuildStatus]) async throws -> NSBitmapImageRep {
        let size = CGSize(width: SettingsMetrics.detailMinimumWidth, height: 138)
        let window = SettingsEditingWindow(contentRect: CGRect(origin: .zero, size: size),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        let original = app.settingsLoginItem
        defer { window.close(); DSSettingsMeasurement.record = nil; app.settingsLoginItem = original }
        let syncDate = Date()
        var reference = [String: Geometry]()
        var pictures = [CGImage]()
        func measure(_ key: String, _ phase: String, _ role: String, _ row: some View, save: Bool = false) async throws {
            var frames = [String: CGRect]()
            DSSettingsMeasurement.record = { name, rect in frames[name] = rect }
            let body = VStack(spacing: DSSpacing.sm) {
                DSSectionCard { row.dsGeometrySample("subject") }.dsGeometrySample("subjectCard")
                DSSectionCard { DSCell(title: L10n.text("搜索范围")) { EmptyView() } }.dsGeometrySample("following")
            }
            .padding(.horizontal, SettingsMetrics.contentHorizontalPadding).padding(.top, DSSpacing.md)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(DSColor.Background.grouped)
            .environment(\.colorScheme, scheme).environment(\.displayScale, 2).environment(app.settingsToast)
            let host = NSHostingView(rootView: body)
            host.wantsLayer = true
            window.contentView = host
            try await AISettingsRegression.settle(host, 390)
            guard let row = frames["subject"], let card = frames["subjectCard"], let next = frames["following"],
                  let action = frames[role] else { fatalError("Missing \(key) \(role) in \(frames)") }
            let actual = Geometry(row: row, card: card, next: next, action: action, time: frames["syncTime"])
            if key == "cloud" {
                guard let time = actual.time else { fatalError("Missing last sync time") }
                precondition(time.midY == row.midY)
                print("SYNC TIME \(scheme) \(phase) midY=\(time.midY) rowMidY=\(row.midY)")
            }
            let expected = reference[key] ?? actual
            reference[key] = expected
            print("GEOMETRY \(scheme) \(key) \(phase) row=\(row.height) card=\(card.height) nextY=\(next.minY) width=\(action.width) trailing=\(action.maxX)")
            precondition(actual == expected && row.height == 46 && card.height == 46, "\(key) \(actual) vs \(expected)")
            if save {
                let image = try OffscreenWindowRenderer.capture(window)
                let crop = CGRect(x: 0, y: 0, width: size.width * 2, height: (card.maxY + 4) * 2)
                pictures.append(image.cgImage!.cropping(to: crop)!)
            }
        }
        let samples: [LocalFileIndex.BuildStatus] = [.idle] + states + [.failed(message: "索引重建失败"), .idle]
        for (i, status) in samples.enumerated() {
            try await measure("file", ["idle", "scan", "names", "done", "failure", "cancel"][i], "button",
                              FileIndexStatusRow(status: status, rebuild: {}), save: i < 4)
        }
        let permission = PermissionSettingsModel(readState: { _ in .denied })
        permission.states[.calendar] = .denied
        for key in ["cli", "about", "cloud", "permissions", "login"] {
            for phase in ["idle", "busy", "done"] {
                let busy = phase == "busy"
                switch key {
                case "cli":
                    try await measure(key, phase, "providerRefresh", LocalAIProviderRow(
                        app: app, provider: .cursor, result: .constant(nil)).settingsRow(installed: false, detecting: busy),
                        save: phase != "done")
                case "about":
                    let updater = AppUpdater(checkOperation: {
                        try await Task.sleep(for: .milliseconds(busy ? 900 : 30))
                        return nil
                    }, stageOperation: { _, _ in fatalError("Unexpected download") })
                    if phase != "idle" { _ = updater.startCheck() }
                    try await measure(key, phase, "button", AboutUpdateRow(updater: updater, toast: app.settingsToast),
                                      save: phase != "done")
                    updater.cancel()
                case "cloud":
                    let state = iCloudSyncViewState(isEnabled: true, syncNotepad: true, syncSnippets: true,
                        syncMemory: false, syncSettings: true, displayState: busy ? .syncing : .idle,
                        backendKind: .iCloudDrive, canEnable: true, lastSyncedAt: syncDate)
                    try await measure(key, phase, "syncNow", iCloudSyncSettingsView(state: state,
                        actions: app.cloudSync.viewActions, router: app.settingsRouter).operationsRow, save: phase != "done")
                case "permissions":
                    try await measure(key, phase, "button", PermissionOverviewRow(permission: .calendar,
                        model: permission, toast: app.settingsToast, refreshing: busy))
                default:
                    let login = LaunchAtLoginModel(query: { .enabled }, write: { _ in
                        Thread.sleep(forTimeInterval: 0.8)
                        return .enabled
                    })
                    app.settingsLoginItem = login
                    if busy { login.setEnabled(true) { _, _ in } }
                    try await measure(key, phase, "switch", LaunchAtLoginRow(app: app, inCard: true))
                }
            }
        }
        let width = pictures[0].width, height = pictures.reduce(0) { $0 + $1.height }
        let canvas = context(width, height)
        var y = height
        for picture in pictures {
            y -= picture.height
            canvas.draw(picture, in: CGRect(x: 0, y: y, width: width, height: picture.height))
        }
        return NSBitmapImageRep(cgImage: canvas.makeImage()!)
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func toggleFrames(_ app: AppModel, scheme: ColorScheme) async throws {
        let size = CGSize(width: SettingsMetrics.detailMinimumWidth, height: 1380)
        let window = SettingsEditingWindow(contentRect: CGRect(origin: .zero, size: size),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        let original = app.settingsLoginItem
        defer {
            window.close()
            app.settingsLoginItem = original
            app.onBrowserCommandChange = nil
        }
        app.settingsLoginItem = LaunchAtLoginModel(query: { .enabled }, write: { _ in .enabled })
        app.preferences.browserSearchEnabled = true
        app.settings.enabledSources.insert(.chrome)
        app.browserSearch.enabled = [.chrome]
        app.browserSearch.tabsEnabled = [.chrome]
        app.preferences.systemActionsEnabled = true
        app.preferences.fileSearchEnabled = true
        let launcher = LauncherModel(app: app, searchProviders: [])
        var commandChanges = 0
        app.onBrowserCommandChange = {
            commandChanges += 1
            launcher.chromeConfigurationChanged(commandsOnly: true)
        }
        let tabs = "check:" + L10n.text(AppModel.searchCommands.first { $0.0 == "tabs" }!.1)
        func audit(_ key: String, _ tab: SettingsTab, _ target: String, prepare: [String] = []) async throws {
            app.settingsRouter.selectTab(tab)
            let page = SettingsView(app: app)
            let probe = DSActionProbe()
            let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height)
                .environment(app.settingsToast).environment(\.dsActionProbe, probe)
                .environment(\.colorScheme, scheme).environment(\.displayScale, 2))
            host.wantsLayer = true
            window.contentView = host
            try await AISettingsRegression.settle(host, 450)
            func press(_ id: String) {
                guard let action = probe.actions[id] else { fatalError("Missing \(id) in \(probe.actions.keys)") }
                action()
            }
            for id in prepare {
                press(id)
                try await AISettingsRegression.settle(host, 390)
            }
            // Command group tri-state selection intentionally follows its children.
            let aggregate = Set(prepare.map { "check:" + $0 })
            let frames = probe.frames.filter { name, rect in
                (name.hasPrefix("check:") || name.hasPrefix("switch:")) && !aggregate.contains(name)
                    && probe.actions[name] != nil && host.bounds.contains(rect) && !rect.isEmpty
            }
            precondition(frames[target] != nil && frames.count > 1, "\(key) \(target) \(probe.frames)")
            let mounts = probe.mounts
            func capture() throws -> [String: Data] {
                host.layoutSubtreeIfNeeded()
                // The Metal compositor dithers antialiased edges by one channel
                // value even on a static window. Compare the backing raster itself.
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                    pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
                bitmap.size = size
                host.displayIfNeeded()
                CATransaction.flush()
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = bitmap.cgImage!
                return frames.mapValues { frame in
                    let rect = frame.applying(CGAffineTransform(scaleX: 2, y: 2)).integral
                    let crop = image.cropping(to: rect)!
                    let buffer = context(crop.width, crop.height)
                    buffer.draw(crop, in: CGRect(origin: .zero, size: rect.size))
                    return Data(bytes: buffer.data!, count: buffer.bytesPerRow * crop.height)
                }
            }
            for pass in 1...2 {
                let before = try capture()
                press(target)
                let refresh = Task {
                    try await Task.sleep(for: .milliseconds(60))
                    await app.permissionSettings.refresh([.automation])
                }
                var changedFrames = 0
                var changedTarget = false
                for n in 1...20 {
                    if n > 1 { try await Task.sleep(for: .milliseconds(16)) }
                    let after = try capture()
                    let changed = frames.keys.filter { name in
                        name != target && (before[name] != after[name] || probe.frames[name] != frames[name]
                            || probe.mounts[name] != mounts[name] || probe.actions[name] == nil)
                    }
                    if !changed.isEmpty {
                        changedFrames += 1
                        for name in changed {
                            let delta = zip(before[name]!, after[name]!).map { abs(Int($0) - Int($1)) }
                            print("CHANGED \(key) \(n) \(name) bytes=\(delta.filter { $0 > 0 }.count) max=\(delta.max()!) frame=\(frames[name]!) mounts=\(probe.mounts[name]!)")
                        }
                    }
                    changedTarget = before[target] != after[target]
                    precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
                }
                try await refresh.value
                print("FRAMES \(scheme) \(key) pass=\(pass) peers=\(frames.count - 1) changedFrames=\(changedFrames)/20 targetChanged=\(changedTarget)")
                precondition(changedFrames == 0 && changedTarget)
            }
        }
        try await audit("st", .chrome, tabs)
        precondition(commandChanges == 2)
        try await audit("browser", .chrome, "switch:" + SearchBrowser.dia.name)
        try await audit("shortcuts", .shortcuts, tabs,
                        prepare: [ShortcutCategory.commands.title, SettingsTab.chrome.title])
        try await audit("system", .systemActions, "switch:" + L10n.text("正在播放小组件", table: .systemActions))
        try await audit("general", .general, "switch:" + L10n.text("显示菜单栏图标"))
        try await audit("agent", .agent, "check:" + L10n.text("询问 AI"))
        try await audit("files", .search, "switch:" + L10n.text("在主搜索中显示文件结果"))
        try await audit("clipboard", .clipboard, "switch:" + L10n.text("记录剪贴板历史"))
    }

    static func run(_ app: AppModel, path: String) async throws {
        timeline()
        try windowSize(app)
        let states = try await AISettingsRegression.indexStates()
        var pair = [NSBitmapImageRep]()
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            pair.append(try await geometry(app, scheme: scheme, states: states))
        }
        let w = pair[0].pixelsWide, h = pair[0].pixelsHigh
        let canvas = context(w * 2, h)
        for (i, image) in pair.enumerated() {
            canvas.draw(image.cgImage!, in: CGRect(x: i * w, y: 0, width: w, height: h))
        }
        let split = NSBitmapImageRep(cgImage: canvas.makeImage()!)
        split.size = CGSize(width: w, height: h / 2)
        try split.representation(using: .png, properties: [:])!.write(
            to: URL(filePath: path).appending(path: "01-async-zero-jitter-split@2x.png"))
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            try await toggleFrames(app, scheme: scheme)
        }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS isActive=false Keychain.systemOperationCount=0")
    }
}
