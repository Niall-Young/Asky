import AppKit
import Contracts
import DirectActions
import LocalStore
import MetalKit
import ToolService

extension SettingsInteractionRegression {
    private static func onboardingLaunch(_ home: URL) async throws {
        let domain = "app.asky.onboarding-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            defaults.removePersistentDomain(forName: domain)
            SettingsFileSelectionFixture.url = nil
        }
        let key = "hasCompletedOnboarding"
        func pending(_ root: URL, arguments: [String] = []) -> OnboardingLaunch? {
            OnboardingLaunch.pending(root: root, defaults: UserDefaults(suiteName: domain)!,
                                     domain: domain, arguments: arguments, isolated: false)
        }
        guard OnboardingLaunch.pending(root: home, defaults: defaults, domain: domain) == nil,
              pending(home, arguments: ["--offscreen"]) == nil,
              pending(home, arguments: ["--test-clipboard"]) == nil,
              defaults.object(forKey: key) == nil else { throw Failure("Test launch consumed onboarding") }

        let legacy = home.appending(path: "legacy")
        _ = try LocalStore(root: legacy)
        guard pending(legacy) == nil, defaults.bool(forKey: key) else { throw Failure("Existing database") }
        defaults.removePersistentDomain(forName: domain)
        defaults.set("{}", forKey: SettingsPreferences.key)
        guard pending(home) == nil, defaults.bool(forKey: key) else { throw Failure("Existing preferences") }

        for action in ["close", "ready", "native", "raycast"] {
            defaults.removePersistentDomain(forName: domain)
            let folder = home.appending(path: "first-" + action)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let launch = pending(folder) else { throw Failure("Skipped first launch") }
            let app = try AppModel(root: folder)
            guard app.keychain.isIsolated, pending(folder) != nil else { throw Failure("Interrupted onboarding") }
            let launcher = LauncherController(model: LauncherModel(app: app, searchProviders: []))
            let controller = OnboardingWindowController(app: app, launcher: launcher, firstLaunch: launch)
            var finished = false
            controller.onFinish = { window in finished = true; window.close() }
            controller.onPermissionRequest = { _ in .authorized }
            let window = controller.makeWindow()
            defer { controller.close() }
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            switch action {
            case "close":
                try await click("onboarding-close", root)
            case "ready":
                for _ in OnboardingFlow.Step.allCases { try await click("onboarding-next", root) }
            default:
                let file = folder.appending(path: "import.json")
                if action == "native" {
                    let source = try AppModel(root: folder.appending(path: "source"))
                    guard source.keychain.isIsolated else { throw Failure("Backup isolation") }
                    source.upsertSnippet(Snippet(name: "Restore", content: "Imported"))
                    try ConfigurationBackupService.exportToFile(url: file, from: source, sections: [.snippets])
                } else {
                    try Data(#"[{"name":"Restore","text":"Imported"}]"#.utf8).write(to: file)
                }
                SettingsFileSelectionFixture.url = file
                try await click("onboarding-import", root)
                try await wait("First launch import") { element("backup-section-snippets", root) != nil }
                guard let dialog = views(SettingsDialogOverlay.self, root).first,
                      SettingsControlRegression.find("settings-dialog-submit", in: dialog)?.action != nil,
                      !defaults.bool(forKey: key) else { throw Failure("Import preview completed onboarding") }
                SettingsControlRegression.press("settings-dialog-submit", in: dialog)
                try await wait("Imported " + action) { app.snippets.map(\.name) == ["Restore"] && !controller.isOpen }
            }
            guard !window.isVisible, !controller.isOpen, finished == (action == "ready"),
                  defaults.bool(forKey: key), pending(folder) == nil else { throw Failure("Repeat after " + action) }
        }
        print("PASS onboarding isolation, upgrades, interrupted launch, close, finish and successful imports")
    }

    static func onboardingMatrix(_ home: URL) async throws {
        LocalAIProviderRow.installedFixture = [.cursor]
        defer { LocalAIProviderRow.installedFixture = nil }
        try await onboardingLaunch(home)
        let original = SurfaceCompatibility.state.liquidGlassEnabled
        defer {
            SurfaceCompatibility.state.liquidGlassEnabled = original
            SettingsFileSelectionFixture.url = nil
        }
        for glass in [true, false] {
            // Exercise both the connect button and the missing-installation badge on the fifth card.
            LocalAIProviderRow.installedFixture = glass ? [.cursor, .antigravity] : [.cursor]
            for style in ["light", "dark"] {
                let name = style + (glass ? "-glass" : "-material")
                let app = try AppModel(root: home.appending(path: name))
                guard app.keychain.isIsolated, !app.cloudSync.preferences.isEnabled else { throw Failure("Isolation") }
                app.preferences.appearance = style
                app.hotKeyStatus = L10n.text("已注册")
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                let launcher = LauncherController(model: LauncherModel(app: app, searchProviders: []))
                let controller = OnboardingWindowController(app: app, launcher: launcher)
                controller.onPermissionRequest = { _ in .authorized }
                let window = controller.makeWindow()
                defer { controller.close() }
                window.appearance = NSAppearance(named: style == "dark" ? .darkAqua : .aqua)
                let root = window.contentView!
                root.layoutSubtreeIfNeeded()
                for step in OnboardingFlow.Step.allCases {
                    if step != .welcome { try await click("onboarding-next", root) }
                    try await pause(step == .ready ? 1250 : 500)
                    guard controller.flow.step == step, SurfaceCompatibility.state.liquidGlassEnabled == glass,
                          root.bounds.size == CGSize(width: 720, height: 520) else { throw Failure(name) }
                    var controls = ["onboarding-title", "onboarding-detail", "onboarding-close", "onboarding-next",
                                    step == .welcome ? "onboarding-import" : "onboarding-back"]
                    switch step {
                    case .shortcut: controls.append("settings-launch-at-login")
                    case .permissions:
                        try await click("onboarding-accessibility", root)
                        try checkPermissionControls(root)
                        controls += ["onboarding-granted", "onboarding-full-disk"]
                    case .ai: controls.append("onboarding-add-provider")
                    default: break
                    }
                    for id in controls {
                        let frame = try onboardingFrame(id, root)
                        if ["onboarding-import", "onboarding-next", "onboarding-add-provider"].contains(id),
                           frame.height != 24 {
                            throw Failure("Expected 24 pt action \(id), got \(frame.size)")
                        }
                        if id == "onboarding-back", frame.size != CGSize(width: 38, height: 38) {
                            throw Failure("Expected 38 pt onboarding back button, got \(frame.size)")
                        }
                    }
                    try await onboardingCapture(root, name + "-\(step.rawValue + 1)", step: step)
                }
                if glass {
                    for _ in 0..<4 { try await click("onboarding-back", root) }
                    try await pause(500)
                    try await onboardingImport(app, root, name)
                }
                print("PASS onboarding \(name) five steps")
            }
        }
        guard !NSApp.isActive, Keychain.systemOperationCount == 0 else { throw Failure("Onboarding isolation") }
    }

    private static func onboardingFrame(_ id: String, _ root: NSView) throws -> CGRect {
        guard let control = element(id, root) as AnyObject?, let frame = control.accessibilityFrame?(),
              let rect = root.window?.convertFromScreen(frame), !rect.isEmpty, root.bounds.contains(rect)
            else { throw Failure("Missing or clipped " + id) }
        return rect
    }

    private static func checkPermissionControls(_ root: NSView) throws {
        let granted = try onboardingFrame("onboarding-granted", root)
        let action = try onboardingFrame("onboarding-full-disk", root)
        guard abs(granted.maxX - action.maxX) <= 0.5, abs(granted.maxX - 600) <= 0.5,
              abs(granted.width - 56) <= 0.5, abs(action.width - 63) <= 0.5,
              abs(granted.midY - 273.5) <= 0.5, abs(action.midY - 186) <= 0.5,
              granted.height == 20, action.height == 24 else {
            throw Failure("Permission controls \(granted) / \(action)")
        }
        print("PASS permission controls \(granted) / \(action)")
    }

    private static func checkProviderIcons(_ image: NSBitmapImageRep, _ root: NSView) throws {
        let title = try onboardingFrame("onboarding-title", root)
        let add = try onboardingFrame("onboarding-add-provider", root)
        // The page spans y = 90...472 in the window's bottom-up coordinate system.
        guard abs((title.maxY + add.minY) / 2 - 281) <= 1 else {
            throw Failure("AI page off centre: \(title) / \(add)")
        }
        let providers = LocalAIProvider.allCases
        guard providers.count == 5, let installed = LocalAIProviderRow.installedFixture else {
            throw Failure("Expected five local provider cards with isolated installation states")
        }
        // Onboarding pairs the Settings connect button with a DS tag and icon-only refresh action.
        func controlWidth(_ label: String, style: DSTypography.Token, inset: CGFloat) -> CGFloat {
            ceil((label as NSString).size(withAttributes: [.font: style.font]).width) + 2 * inset
        }
        let connectWidth = controlWidth(L10n.text("连接"), style: .button, inset: SettingsMetrics.buttonInset)
        let statusWidth = controlWidth(L10n.text("未安装"), style: .tag, inset: DSSpacing.tagInset)
        let rows = (providers.count + 1) / 2
        for (index, provider) in providers.enumerated() {
            let canConnect = installed.contains(provider)
            let title = try onboardingFrame("onboarding-provider-" + provider.rawValue, root)
            // The 28 pt tile ends 9 pt before the provider title, centred on the same row.
            let tile = CGRect(x: title.minX - 9 - 28, y: title.midY - 14, width: 28, height: 28)
            let action = try onboardingFrame("onboarding-action-" + provider.rawValue, root)
            // Two 309 × 60 cards per row, with 14 pt gutters and 30 pt above the add button.
            let card = CGRect(x: 44 + CGFloat(index % 2) * 323, y: add.maxY + 30 + CGFloat(rows - 1 - index / 2) * 74,
                              width: 309, height: 60)
            guard abs(tile.minX - card.minX - 18) <= 0.5, abs(card.maxX - action.maxX - 18) <= 0.5,
                  abs(tile.minY - card.minY - 16) <= 0.5, abs(action.midY - card.midY) <= 0.5,
                  action.height == (canConnect ? SettingsMetrics.buttonHeight : DSSizing.iconButtonSize) else {
                throw Failure("\(provider.title) card \(card), tile \(tile), action \(action)")
            }
            if canConnect {
                guard abs(action.width - connectWidth) <= 0.5 else { throw Failure("Connect width \(action)") }
            } else {
                let status = try onboardingFrame("onboarding-status-" + provider.rawValue, root)
                guard action.width == DSSizing.iconButtonSize, abs(action.minX - status.maxX - 4) <= 0.5,
                      status.height == DSSizing.tagHeight, abs(status.width - statusWidth) <= 0.5,
                      abs(status.midY - action.midY) <= 0.5 else { throw Failure("Provider status \(status)") }
                print("PASS \(provider.title) status \(status)")
            }
            var low = 255, high = 0, chroma = 0
            for y in Int(tile.minY * 2)..<Int(tile.maxY * 2) {
                for x in Int(tile.minX * 2)..<Int(tile.maxX * 2) {
                    guard let pixel = image.colorAt(x: x, y: image.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB)
                        else { throw Failure("Missing icon pixel") }
                    let r = Int((pixel.redComponent * 255).rounded())
                    let g = Int((pixel.greenComponent * 255).rounded())
                    let b = Int((pixel.blueComponent * 255).rounded())
                    chroma = max(chroma, max(r, g, b) - min(r, g, b))
                    low = min(low, r)
                    high = max(high, r)
                }
            }
            // Stage 3 uses DSColor.Text.primary (#0e0f11 in light, white in dark).
            // Allow one compositing step beyond the token's three-channel spread.
            let dark = root.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            guard chroma <= (dark ? 0 : 4), high - low > 100 else {
                throw Failure("\(provider.title) tile \(tile) chroma \(chroma), range \(low)...\(high)")
            }
            print("PASS \(provider.title) tile \(tile) action \(action) chroma \(chroma)")
        }
    }

    // Sample the composited canvas 8 pt inside each edge, away from rounded
    // corners, controls and the original full-colour artwork in the content.
    private static func checkCanvasEdges(_ image: NSBitmapImageRep, _ name: String) throws {
        let width = image.pixelsWide, height = image.pixelsHigh
        func check(_ x: Int, _ y: Int) throws {
            guard let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                throw Failure("Missing canvas pixel")
            }
            let r = Int((pixel.redComponent * 255).rounded())
            let g = Int((pixel.greenComponent * 255).rounded())
            let b = Int((pixel.blueComponent * 255).rounded())
            guard max(r, g, b) - min(r, g, b) <= 1 else {
                throw Failure("Tinted canvas \(name) at \(x),\(y): \(r),\(g),\(b)")
            }
        }
        for x in stride(from: 64, to: width - 64, by: 17) {
            try check(x, 16)
            try check(x, height - 17)
        }
        for y in stride(from: 64, to: height - 64, by: 17) {
            try check(16, y)
            try check(width - 17, y)
        }
    }

    // Top-down Metal coordinates in the 2x texture. Check both outer flanks
    // independently so a bright spot beside an otherwise blank card cannot pass.
    private static func checkSilk(_ pixels: [UInt32], width: Int, step: OnboardingFlow.Step,
                                  dark: Bool, name: String) throws {
        let hero = step == .welcome
        let canvas = dark ? 13...16 : 253...255
        let fold = dark ? (hero ? 88...138 : 52...82) : (hero ? 186...214 : 208...226)
        let minimumRange = dark ? (hero ? 74 : 38) : (hero ? 41 : 29)
        let height = pixels.count / width
        var low = 255, high = 0
        for y in 0..<height {
            for x in 0..<width {
                let pixel = pixels[y * width + x]
                let r = Int((pixel >> 16) & 255), g = Int((pixel >> 8) & 255), b = Int(pixel & 255)
                let edge = x < 16 || x >= width - 16 || y < 16 || y >= height - 16
                guard max(r, g, b) - min(r, g, b) <= 1,
                      !edge || (canvas.contains(r) && canvas.contains(g) && canvas.contains(b)) else {
                    throw Failure("Metal \(name) at \(x),\(y): \(r),\(g),\(b)")
                }
                low = min(low, r)
                high = max(high, r)
            }
        }
        print("Metal \(name) RGB \(low)...\(high) range \(high - low)")
        guard high - low >= minimumRange, fold.contains(dark ? high : low),
              canvas.contains(dark ? low : high) else { throw Failure("Metal range " + name) }

        let inset: Int, rows: Range<Int>
        switch step {
        case .welcome: return
        case .shortcut: (inset, rows) = (192, 659..<767)
        case .permissions: (inset, rows) = (192, 406..<754)
        case .ai: (inset, rows) = (88, 382..<650)
        case .ready: (inset, rows) = (88, 346..<814)
        }
        for columns in [(inset - 40)..<inset, 560..<880, (width - inset)..<(width - inset + 40)] {
            var peak = dark ? 0 : 255
            for y in rows {
                for x in columns {
                    if step == .ai && ((502..<530).contains(y) || (706..<734).contains(x)) { continue }
                    let r = Int((pixels[y * width + x] >> 16) & 255)
                    peak = dark ? max(peak, r) : min(peak, r)
                }
            }
            guard fold.contains(peak) else { throw Failure("Metal \(name) at \(columns): \(peak)") }
        }
    }

    // cacheDisplay omits CAMetalLayer drawables. Use the mounted surface's
    // production pipeline and uniforms to render the same frame to a 2x texture.
    private static func onboardingCapture(_ root: NSView, _ name: String, step: OnboardingFlow.Step? = nil) async throws {
        guard !NSApp.isActive, root.window?.isVisible == false,
              let surface = views(OnboardingMetalView.Surface.self, root).first,
              let renderer = surface.renderer, surface.bounds.size == root.bounds.size else { throw Failure("Metal surface " + name) }
        let width = Int(root.bounds.width * 2), height = Int(root.bounds.height * 2)
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .shared
        guard let texture = renderer.pipeline.device.makeTexture(descriptor: spec) else { throw Failure("Texture") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].storeAction = .store
        func render(at seconds: Float) async throws -> [UInt32] {
            var parameters = surface.parameters
            parameters.x = seconds
            guard let command = renderer.encode(pass: pass, parameters: parameters) else { throw Failure("Metal encode") }
            await withCheckedContinuation { continuation in
                command.addCompletedHandler { _ in continuation.resume() }
                command.commit()
            }
            guard command.status == .completed else { throw Failure("Metal completion") }
            var pixels = [UInt32](repeating: 0, count: width * height)
            texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return pixels
        }
        let pixels = try await render(at: 0)
        if let step {
            let dark = name.hasPrefix("dark")
            guard surface.parameters.y == (dark ? 1 : 0), surface.parameters.z == (step == .welcome ? 1 : 0),
                  surface.parameters.w == Float(step.rawValue) else { throw Failure("Metal uniforms " + name) }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let start = surface.parameters.x
                try await wait("Metal clock " + name) { surface.parameters.x > start }
            }
            try checkSilk(pixels, width: width, step: step, dark: dark, name: name)
            let later = try await render(at: 2)
            try checkSilk(later, width: width, step: step, dark: dark, name: name + " t=2")
            var moved = 0
            for i in pixels.indices where abs(Int(pixels[i] & 255) - Int(later[i] & 255)) >= 5 { moved += 1 }
            guard moved > pixels.count / 20 else { throw Failure("Static silk " + name) }
            print("PASS silk \(name) moved \(moved) of \(pixels.count) pixels")
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let frame = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: data as CFData)!,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let copy = NSImageView(frame: surface.bounds)
        copy.image = NSImage(cgImage: frame, size: surface.bounds.size)
        surface.addSubview(copy)
        defer { copy.removeFromSuperview() }
        let image = try captureOffscreen(root, in: root.bounds)
        guard image.pixelsWide == width, image.pixelsHigh == height else { throw Failure("Expected 2x image") }
        if let step {
            try checkCanvasEdges(image, name)
            try checkGlassTransmission(image, step: step, name: name)
        }
        if step == .ai { try checkProviderIcons(image, root) }
        if views(SettingsDialogOverlay.self, root).isEmpty {
            for id in ["onboarding-title", "onboarding-detail"] {
                let rect = try onboardingFrame(id, root)
                try checkTextContrast(image, in: rect, name: name + " " + id)
            }
        }
        if let path = ProcessInfo.processInfo.environment["ASKY_ONBOARDING_IMAGES"] {
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: name + ".png"))
        }
    }

    // Empty parts of the cards, excluding text, icons, seams and outlines.
    // A flat, opaque panel must fail even if the underlying Metal frame passes.
    private static func checkGlassTransmission(_ image: NSBitmapImageRep, step: OnboardingFlow.Step, name: String) throws {
        let area: CGRect
        switch step {
        case .welcome: return
        case .shortcut: area = CGRect(x: 220, y: 337, width: 280, height: 39)
        case .permissions: area = CGRect(x: 465, y: 211, width: 51, height: 68)
        case .ai: area = CGRect(x: 202, y: 195, width: 45, height: 52)
        case .ready: area = CGRect(x: 301, y: 186, width: 204, height: 45)
        }
        var samples = [Int]()
        for y in Int(area.minY)..<Int(area.maxY) {
            for x in Int(area.minX)..<Int(area.maxX) {
                guard let color = image.colorAt(x: x * 2, y: y * 2)?.usingColorSpace(.sRGB) else {
                    throw Failure("Missing card pixel " + name)
                }
                samples.append(Int((color.redComponent * 255).rounded()))
            }
        }
        samples.sort()
        let tail = samples.count / 100
        let range = samples[samples.count - tail - 1] - samples[tail]
        guard range >= 12 else { throw Failure("Flat card \(name) range \(range)") }
        print("PASS card \(name) range \(range)")
    }

    // Sample the interior of the actual accessibility frame, with the bitmap's
    // top-left origin. Percentiles ignore isolated antialiasing and grain.
    private static func checkTextContrast(_ image: NSBitmapImageRep, in rect: CGRect, name: String) throws {
        func linear(_ component: CGFloat) -> CGFloat {
            component < 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        var samples = [CGFloat]()
        for y in stride(from: Int(rect.minY * 2), to: Int(rect.maxY * 2), by: 2) {
            for x in stride(from: Int(rect.minX * 2), to: Int(rect.maxX * 2), by: 2) {
                guard let color = image.colorAt(x: x, y: image.pixelsHigh - y - 1)?.usingColorSpace(.sRGB) else { continue }
                samples.append(0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                               + 0.0722 * linear(color.blueComponent))
            }
        }
        guard samples.count > 100 else { throw Failure("Missing text " + name) }
        samples.sort()
        let tail = samples.count / 100
        let ratio = (samples[samples.count - tail - 1] + 0.05) / (samples[tail] + 0.05)
        print("Contrast \(name) \(ratio)")
        guard ratio >= 4.5 else { throw Failure("Contrast \(name) \(ratio) at \(rect)") }
    }

    private static func onboardingImport(_ app: AppModel, _ root: NSView, _ name: String) async throws {
        let folder = app.store.root
        let archive = folder.appending(path: RaycastFixture.fileName)
        try RaycastFixture.archive().write(to: archive)
        let toast = app.settingsToast
        func select(_ url: URL) async throws {
            SettingsFileSelectionFixture.url = url
            try await click("onboarding-import", root)
            try await wait("Onboarding dialog") { !views(SettingsDialogOverlay.self, root).isEmpty }
        }
        func dialog() throws -> SettingsDialogOverlay {
            root.layoutSubtreeIfNeeded()
            guard let overlay = views(SettingsDialogOverlay.self, root).first, overlay.window === root.window
                else { throw Failure("Missing onboarding dialog") }
            guard overlay.bounds.contains(overlay.card.frame) else {
                throw Failure("Onboarding dialog \(overlay.card.frame) outside \(overlay.bounds)")
            }
            return overlay
        }
        func confirm() throws {
            SettingsControlRegression.press("settings-dialog-submit", in: try dialog())
        }
        func cancel() async throws {
            try await click("settings-dialog-close", root)
            try await wait("Cancelled preview") { views(SettingsDialogOverlay.self, root).isEmpty }
        }
        func unlock(_ password: String) async throws {
            try await wait("Password field") { views(NSSecureTextField.self, root).first?.currentEditor() != nil }
            guard let field = views(NSSecureTextField.self, try dialog()).first,
                  let editor = field.currentEditor() as? NSTextView else { throw Failure("Password editor") }
            editor.insertText(password, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await pause(60)
            let count = toast.presentationCount
            try confirm()
            for _ in 0..<600 {
                if password == RaycastFixture.password {
                    if element("backup-section-snippets", root) != nil, views(NSSecureTextField.self, root).isEmpty { return }
                } else if toast.presentationCount > count, toast.current?.kind == .error { return }
                try await pause(50)
            }
            throw Failure("Onboarding unlock timeout")
        }
        func commit() async throws {
            try confirm()
            try await wait("Restore success") {
                views(SettingsDialogOverlay.self, root).isEmpty && toast.current?.kind == .success
            }
            try await pause(350)
            guard let probe = element("settings-status-toast-surface", root) as? NSView,
                  abs(probe.bounds.height - 40) < 0.5 else { throw Failure("40 pt import feedback") }
            toast.dismiss()
        }
        let baseline = app.preferences
        let plain = folder.appending(path: "Unencrypted.rayconfig")
        try RaycastFixture.container(RaycastFixture.gzip(#"{"schemaVersion":3}"#),
                                     body: RaycastFixture.gzip(RaycastFixture.json)).write(to: plain)
        try await select(plain)
        try await wait("Unencrypted preview") { element("backup-section-snippets", root) != nil }
        guard views(NSSecureTextField.self, root).isEmpty, toast.current == nil else { throw Failure("Unexpected unlock") }
        try await cancel()
        try await select(archive)
        try await pause(200)
        try await onboardingCapture(root, name + "-6")
        try await cancel()
        guard toast.current == nil, app.preferences == baseline, app.snippets.isEmpty else { throw Failure("Cancel unlock") }
        try await select(archive)
        try await unlock("incorrect")
        // The presenter mounts its hosting view on the next main-actor turn.
        let passwordDialog = try dialog()
        try await wait("Password feedback above the dialog") {
            root.subviews.last !== passwordDialog && element("settings-status-toast-surface", root) != nil
        }
        guard toast.current?.message == L10n.text("密码错误或文件已损坏"),
              app.preferences == baseline, app.snippets.isEmpty else { throw Failure("Wrong password") }
        try await unlock(RaycastFixture.password)
        try await pause(450)
        try await onboardingCapture(root, name + "-7")
        let review = try dialog()
        for section in ["clipboard", "snippets", "quicklinks", "commands"] {
            guard let item = element("backup-section-" + section, review) as AnyObject?,
                  let frame = item.accessibilityFrame?(), !frame.isEmpty,
                  let rect = root.window?.convertFromScreen(frame), review.card.frame.contains(rect)
            else { throw Failure("Clipped section " + section) }
        }
        try await cancel()
        guard app.preferences == baseline, app.snippets.isEmpty, toast.current == nil else { throw Failure("Cancelled restore") }
        try await select(archive)
        try await unlock(RaycastFixture.password)
        try await click("backup-section-commands", root)
        try await commit()
        guard app.snippets.count == 2, app.preferences.quicklinks.first?.keyword == "rql",
              app.preferences.commandKeywords == baseline.commandKeywords,
              ClipboardStore(app.store).recent(limit: 10).isEmpty else { throw Failure("Selected Raycast sections") }

        let file = folder.appending(path: "Asky.json")
        let source = try AppModel(root: folder.appending(path: "source"))
        guard source.keychain.isIsolated else { throw Failure("Backup source isolation") }
        source.upsertSnippet(Snippet(name: "Native", content: "Imported"))
        try ConfigurationBackupService.exportToFile(url: file, from: source, sections: [.snippets])
        try await select(file)
        try await wait("Native section") { element("backup-section-snippets", root) != nil }
        try await commit()
        guard app.snippets.map(\.name) == ["Native"] else { throw Failure("Native restore") }

        for (section, json) in [
            ("snippets", #"[{"name":"Plain","text":"Standalone"}]"#),
            ("quicklinks", #"[{"name":"Docs","link":"https://example.org/docs"}]"#)
        ] {
            let url = folder.appending(path: section + ".json")
            try Data(json.utf8).write(to: url)
            try await select(url)
            try await wait(section) { element("backup-section-" + section, root) != nil }
            try await commit()
        }
        guard app.snippets.contains(where: { $0.name == "Plain" }),
              app.preferences.quicklinks.contains(where: { $0.name == "Docs" }) else { throw Failure("Standalone JSON") }
        let newer = #"{"schemaVersion":999,"snippets":[{"name":"Invalid","text":"Not a standalone export"}]}"#
        try Data(newer.utf8).write(to: file)
        SettingsFileSelectionFixture.url = file
        try await click("onboarding-import", root)
        try await wait("Reject unsupported backup") { toast.current?.kind == .error }
        guard views(SettingsDialogOverlay.self, root).isEmpty,
              !app.snippets.contains(where: { $0.name == "Invalid" }) else { throw Failure("Backup fallback") }
        toast.dismiss()
        print("PASS onboarding native backup, Raycast retry, cancel, selection, standalone JSON and 40 pt toast")
    }
}
