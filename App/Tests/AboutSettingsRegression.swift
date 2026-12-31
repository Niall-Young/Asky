import AppKit
import LocalStore
import SwiftUI
import Theme
import ToolService

@main @MainActor
enum AboutSettingsRegression {
    static func main() async throws {
        precondition(NSApplication.shared.setActivationPolicy(.prohibited))
        precondition(Keychain().isIsolated && !AppUpdater.isSupported)
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        verifyAppearanceResolution()
        UserDefaults.standard.set(true, forKey: "about.starredRepository")
        let model = try AppModel(root: FileManager.default.temporaryDirectory.appending(path: "store"))
        precondition(model.keychain.isIsolated)
        model.preferences.automaticUpdates = false
        let language = Bundle.main.preferredLocalizations[0]
        for scheme in [ColorScheme.light, .dark] {
            if language == "zh-Hans" { try verifyModuleIcons(scheme) }
            try await verify(model, language: language, scheme: scheme)
        }
        if language == "zh-Hans" {
            let updater = AppUpdater()
            let start = ContinuousClock.now
            let demo = updater.previewDownload()
            precondition(updater.status == .checking && updater.startCheck() == nil)
            await demo?.value
            let duration = start.duration(to: .now)
            precondition(duration >= .milliseconds(3500) && updater.status == .idle && !updater.previewing)
            print("Debug preview returned to idle after \(duration)")
        }
        precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
        print("PASS About \(language), system credential operations = 0")
    }

    private static func verifyModuleIcons(_ scheme: ColorScheme) throws {
        let tabs: [SettingsTab] = [.extensions, .backup, .about]
        let headers = HStack(alignment: .top, spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                SettingsModuleHeader(tab: tab, title: tab == .about ? "Asky" : tab.title, subtitle: tab.moduleDescription)
                    .frame(width: 320)
            }
        }
        .environment(\.colorScheme, scheme)
        for scale in [1, 2] {
            let renderer = ImageRenderer(content: headers.environment(\.displayScale, CGFloat(scale)))
            renderer.scale = CGFloat(scale)
            let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
            // Measure the visible tile, including any transparent padding inside its layout frame.
            let size = 56 * scale
            for (index, tab) in tabs.enumerated() {
                let center = (320 * index + 160) * scale
                let width = (center - size..<center + size).filter {
                    image.colorAt(x: $0, y: size / 2)!.alphaComponent > 0.5
                }.count
                let height = (0..<size + 6 * scale).filter {
                    image.colorAt(x: center, y: $0)!.alphaComponent > 0.5
                }.count
                precondition(width == size && height == size, "\(tab) visible icon \(width)×\(height) px")
                print("\(scheme) \(tab) @\(scale)x icon \(width)×\(height) px")
            }
            let directory = URL(filePath: ProcessInfo.processInfo.environment["ASKY_ABOUT_IMAGES"]!)
            try image.representation(using: .png, properties: [:])!.write(
                to: directory.appending(path: "headers-\(scheme)@\(scale)x.png"))
        }
    }

    static func verify(_ app: AppModel, language: String, scheme: ColorScheme) async throws {
        let updater = AppUpdater(checkOperation: {
            try await Task.sleep(for: .milliseconds(720))
            return nil
        }, stageOperation: { _, _ in fatalError("Unexpected download") })
        app.replaceUpdaterForTesting(updater)
        let toast = app.settingsToast
        toast.dismiss()
        let host = NSHostingView(rootView: AboutSettingsView(app: app)
            .toggleStyle(.settingsSwitch)
            .tint(SolidWindowPalette.actionFill(scheme))
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .overlay(alignment: .bottom) { SettingsToastOverlay(model: toast) }
            .environment(toast)
            .environment(\.displayScale, 2)
            .environment(\.colorScheme, scheme)
            .frame(width: SettingsMetrics.detailMinimumWidth, height: SettingsMetrics.windowInitialSize.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()

        func element(_ id: String) -> AnyObject? {
            var seen = Set<ObjectIdentifier>()
            func find(_ node: NSObject) -> NSObject? {
                guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
                func read(_ selector: Selector) -> AnyObject? {
                    guard node.responds(to: selector) else { return nil }
                    return node.perform(selector)?.takeUnretainedValue()
                }
                if read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id { return node }
                let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
                for child in children { if let result = find(child) { return result } }
                if let view = node as? NSView {
                    for child in view.subviews { if let result = find(child) { return result } }
                }
                return nil
            }
            return find(host)
        }

        func frame(_ id: String) -> CGRect {
            guard let rect = element(id)?.accessibilityFrame?() else { fatalError("Missing \(id)") }
            return host.convert(window.convertFromScreen(rect), from: nil)
        }

        func capture(_ name: String) throws {
            precondition(!window.isVisible && !NSApp.isActive)
            host.layoutSubtreeIfNeeded()
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2),
                pixelsHigh: Int(host.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let directory = URL(filePath: ProcessInfo.processInfo.environment["ASKY_ABOUT_IMAGES"]!)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: directory.appending(path: "about-\(language)-\(scheme)-\(name)@2x.png"))
            // The first card starts after the module header. Sample just inside its row inset.
            let inset = Int(2 * (SettingsMetrics.contentHorizontalPadding + SettingsMetrics.rowHorizontalPadding - 1))
            let base = bitmap.colorAt(x: 0, y: 10)!.redComponent
            let top = (0..<bitmap.pixelsHigh).first { abs(bitmap.colorAt(x: inset, y: $0)!.redComponent - base) > 0.015 }!
            let divider = (top..<(top + 160)).first { y in
                abs(bitmap.colorAt(x: bitmap.pixelsWide / 2 - 70, y: y)!.redComponent - bitmap.colorAt(x: inset, y: y)!.redComponent) > 0.02
            }!
            let pitch = Int(DSSizing.cellSingleHeight * 2)
            precondition(divider - top + 1 == pitch, "\(name) row height \(divider - top) px")
            if name == "idle" {
                let bottom = (0..<bitmap.pixelsHigh).last { abs(bitmap.colorAt(x: inset, y: $0)!.redComponent - base) > 0.015 }!
                // Include antialiased edge pixels. The author card has four 46 pt rows with overlaid hairlines.
                func ink(_ row: Int) -> [Int] {
                    let mid = bottom - pitch / 2 - (3 - row) * pitch
                    let end = bitmap.pixelsWide - inset
                    return ((end - 90)..<end).filter { x in
                        ((mid - 21)...(mid + 21)).contains { y in
                            bitmap.colorAt(x: x, y: y)!.redComponent != bitmap.colorAt(x: end, y: y)!.redComponent
                        }
                    }
                }
                let authorEdge = ink(0).last!
                for row in 1...3 {
                    let pixels = ink(row)
                    let edge = pixels.last!
                    // Find the last contiguous ink run independently of the expected arrow size.
                    var start = pixels.count - 1
                    while start > 0 && pixels[start - 1] + 1 == pixels[start] { start -= 1 }
                    let width = edge - pixels[start] + 1
                    let gap = pixels[start] - pixels[start - 1] - 1
                    print("Link \(row) edge=\(edge) author=\(authorEdge) arrow=\(width) px gap=\(gap) px")
                    precondition(edge == authorEdge && (16...18).contains(width) && (14...16).contains(gap),
                                 "Link \(row) edge \(edge) vs \(authorEdge), width \(width) px, gap \(gap) px")
                }
            }
            print("\(language) \(scheme) \(name) row=\(Double(divider - top + 1)/2) pt")
        }

        try capture("idle")
        let check = frame("about-check"), repository = frame("about-repository")
        print("\(language) \(scheme) check=\(check) repo=\(repository) version=\(ToolService.currentAppVersion)")
        precondition(check.height == 24 && repository.height == check.height && check.maxX == repository.maxX)
        precondition(ToolService.currentAppVersion == Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        if language == "zh-Hans" {
            // Include the 14 pt spinner slot even at rest.
            precondition(abs(check.width - 94) <= 0.5 && abs(repository.width - 76) <= 0.5, "check=\(check), repository=\(repository)")
        }
        let shown = toast.presentationCount
        precondition(element("about-check")?.accessibilityPerformPress?() == true)
        try await Task.sleep(for: .milliseconds(200))
        precondition(updater.status == .checking && updater.startCheck() == nil)
        precondition(frame("about-check") == check && element("about-check")?.isAccessibilityEnabled?() == false)
        try capture("loading")
        try await Task.sleep(for: .milliseconds(720))
        precondition(updater.status == .upToDate && toast.current?.kind == .success)
        precondition(toast.current?.message == L10n.text("已是最新版本") && toast.presentationCount == shown + 1)
        precondition(frame("about-check") == check)
        try capture("success")
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let probe = descendants(host).first { $0.accessibilityIdentifier() == "settings-status-toast-surface" }!
        precondition(probe.bounds.height == 40)
        print("toast=\(probe.bounds.size)")
        toast.dismiss()
        if language != "zh-Hans" { return }

        var snapshots = [String]()
        let preview = updater.previewDownload { _ in
            let state: String
            switch updater.status {
            case .downloading(_, .transferring(percent: 28)): state = "28"
            case .downloading(_, .transferring(percent: 76)): state = "76"
            case .downloading(_, .verifying): state = "verify"
            case .previewReady: state = "ready"
            default: return
            }
            try await Task.sleep(for: .milliseconds(state == "ready" ? 740 : 420))
            precondition(element("about-check") == nil && toast.current == nil)
            let control = frame(state == "ready" ? "about-restart" : "about-download")
            precondition(control.height == (state == "ready" ? 24 : 20) && control.midY == check.midY && control.maxX == check.maxX, "\(state) control=\(control), check=\(check)")
            precondition(state == "ready" || control.width == DSSizing.shortcutColumn + DSSpacing.sm + DSSizing.sliderValue, "progress \(control)")
            print("\(state) control=\(control)")
            try capture(state)
            snapshots.append(state)
        }
        await preview?.value
        precondition(snapshots == ["28", "76", "verify", "ready"])
        precondition(updater.status == .idle && toast.presentationCount == shown + 1)
        try await Task.sleep(for: .milliseconds(360))
        precondition(frame("about-check") == check)
        try await verifyFailures(app)
    }

    static func verifyFailures(_ app: AppModel) async throws {
        let toast = app.settingsToast
        let count = toast.presentationCount
        let offline = AppUpdater(checkOperation: { throw URLError(.notConnectedToInternet) },
                                 stageOperation: { _, _ in fatalError("Unexpected download") })
        app.replaceUpdaterForTesting(offline)
        await offline.startCheck(automatic: true)?.value
        try await Task.sleep(for: .milliseconds(60))
        precondition(toast.presentationCount == count)
        await offline.startCheck()?.value
        try await Task.sleep(for: .milliseconds(60))
        precondition(toast.current?.kind == .error && toast.presentationCount == count + 1)
        toast.dismiss()

        let release = AppRelease(version: "9.9.9", name: "Asky", pageURL: ToolService.appRepositoryURL,
                                 archiveURL: ToolService.appRepositoryURL, checksumURL: nil)
        let transfer = AppUpdater(checkOperation: { release }, stageOperation: { _, progress in
            await progress(.transferring(percent: 76))
            await progress(.transferring(percent: 28))
            try await Task.sleep(for: .milliseconds(300))
            throw AppUpdateError.checksumMismatch
        })
        app.replaceUpdaterForTesting(transfer)
        let task = transfer.startCheck()
        try await Task.sleep(for: .milliseconds(210))
        precondition(transfer.status == .downloading("9.9.9", .transferring(percent: 76)) && toast.current == nil)
        await task?.value
        try await Task.sleep(for: .milliseconds(60))
        precondition(toast.current?.kind == .error && toast.presentationCount == count + 2)
        let retry = transfer.startCheck()
        try await Task.sleep(for: .milliseconds(210))
        transfer.cancel()
        await retry?.value
        precondition(transfer.status == .idle && toast.presentationCount == count + 2)
    }

    private static func verifyAppearanceResolution() {
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: false, globalSystemIsDark: false) == nil,
            "Matching light system appearance should keep native nil inheritance"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: true, globalSystemIsDark: true) == nil,
            "Matching dark system appearance should keep native nil inheritance"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: true, globalSystemIsDark: false)?.name == .aqua,
            "Light system preference must override a dark native mismatch back to .aqua"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "system", nativeSystemIsDark: false, globalSystemIsDark: true)?.name == .darkAqua,
            "Dark system preference must override a light native mismatch back to .darkAqua"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "light", nativeSystemIsDark: true, globalSystemIsDark: true)?.name == .aqua,
            "Explicit light preference must resolve to .aqua"
        )
        precondition(
            AppAppearance.resolvedAppAppearance(for: "dark", nativeSystemIsDark: false, globalSystemIsDark: false)?.name == .darkAqua,
            "Explicit dark preference must resolve to .darkAqua"
        )
        precondition(AppAppearance.windowAppearance(for: "system") == nil,
                     "System preference must leave window.appearance nil to inherit NSApp.appearance")
        precondition(AppAppearance.windowAppearance(for: "light")?.name == .aqua,
                     "Light preference must map window.appearance to .aqua")
        precondition(AppAppearance.windowAppearance(for: "dark")?.name == .darkAqua,
                     "Dark preference must map window.appearance to .darkAqua")
    }
}
