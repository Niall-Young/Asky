import AppKit
import LocalStore
import SwiftUI
import ToolService
import os

private actor MockQuickBU: QuickBUExecuting {
    var extensionInstalled = false
    var present = false
    var failure: QuickBUError?
    var installs = 0
    var mounts = 0
    var probes = 0
    var starts = [Bool]()
    var delayed: CheckedContinuation<Bool, Never>?
    private var delayNext = false

    func delayProbe() { delayNext = true }
    func resumeProbe() {
        delayed?.resume(returning: false)
        delayed = nil
    }
    var pending: CheckedContinuation<Void, Never>?
    let root: URL

    init(_ root: URL) { self.root = root }
    func configure(connected: Bool = false, installed: Bool = false, failure: QuickBUError? = nil) {
        self.extensionInstalled = connected
        self.present = installed
        self.failure = failure
    }
    func installed() -> Bool { present }
    func connected(allowStart: Bool) async -> Bool {
        probes += 1
        starts.append(allowStart)
        if delayNext {
            delayNext = false
            return await withCheckedContinuation { delayed = $0 }
        }
        return extensionInstalled
    }
    func installCLI() async throws {
        installs += 1
        if let failure { throw failure }
        await withCheckedContinuation { pending = $0 }
        present = true
    }
    func finish() {
        precondition(pending != nil)
        pending?.resume()
        pending = nil
    }
    func installSkill(in folder: URL) throws {
        precondition(folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path)
        mounts += 1
        if let failure { throw failure }
        let skill = folder.appendingPathComponent("quick-bu")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data("---\nname: quick-bu\n---\n".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
    }
}

@MainActor
enum QuickBURegression {
    static func run(_ app: AppModel, output: URL) async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        precondition(app.keychain.isIsolated && app.store.root.path.hasPrefix(home.path + "/"))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await pathTests(home.appendingPathComponent(UUID().uuidString))
        try await skillTests(app)
        for scheme in [ColorScheme.light, .dark] {
            try await render(app, scheme: scheme, output: output)
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: { $0.isVisible }) && Keychain.systemOperationCount == 0)
        print("PASS QuickBU isActive=false Keychain.systemOperationCount=0")
    }

    private static func pathTests(_ home: URL) async throws {
        for invalid in ["", "{}", #"{"ok":true,"extensionConnected":false}"#, #"{"ok":false,"extensionConnected":true}"#,
                        #"{"extensionConnected":true}"#, #"{"ok":true,"extensionConnected":"true"}"#] {
            precondition(!QuickBUCLI.extensionConnected(invalid))
        }
        let fm = FileManager.default
        let node = home.appendingPathComponent(".fnm/node-versions/v22.0.0/installation/bin/node")
        let target = home.appendingPathComponent(".quick-bu/app/bin/quick-bu")
        let link = home.appendingPathComponent(".local/bin/quick-bu")
        for file in [node, target, link] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        for file in [node, target] {
            try Data("#!/usr/bin/env node\n".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let cli = QuickBUCLI(testHome: home.path, inherited: ["/usr/bin", "/bin"]) { path, arguments, env in
            let paths = env["PATH"]!.split(separator: ":").map(String.init)
            precondition(paths.contains(node.deletingLastPathComponent().path))
            precondition(paths.contains("/opt/homebrew/bin") && paths.contains("/usr/local/bin"))
            precondition(paths.contains(home.path + "/.volta/bin") && paths.contains(home.path + "/.asdf/shims"))
            precondition(paths.contains(home.path + "/.local/share/mise/shims"))
            precondition(path == link.path && arguments == ["status", "--json"])
            return (#"{"ok":true,"extensionConnected":true,"sessions":[]}"#, "", 0)
        }
        let noNode = QuickBUCLI(testHome: home.path, inherited: ["/usr/bin", "/bin"]) { path, arguments, env in
            if path == "/bin/bash" {
                precondition(arguments == ["-o", "pipefail", "-c", QuickBUCLI.installCommand])
                precondition(env["QUICK_BU_SKIP_SKILL"] == "1")
                return ("", "Error: Node.js 20 or later required", 1)
            }
            precondition(path == link.path && arguments == ["skill", "install", "--target", home.path])
            return ("", "env: node: No such file or directory", 127)
        }
        do {
            try await noNode.installCLI()
            preconditionFailure("Expected installer error")
        } catch QuickBUError.nodeRequired {}
        do {
            try await noNode.installSkill(in: home)
            preconditionFailure("Expected missing Node when mounting an existing CLI")
        } catch QuickBUError.nodeRequired {}
        let connected = await cli.connected(allowStart: true)
        precondition(connected)
        var samples = [Duration]()
        for _ in 0..<50 {
            let start = ContinuousClock.now
            let found = await cli.installed()
            samples.append(ContinuousClock.now - start)
            precondition(found)
        }
        let median = samples.sorted()[24]
        precondition(median < .milliseconds(2))
        print("PASS GUI PATH, Node, CLI symlink, JSON, file check median=\(median)")
    }

    private static func activityTests(_ app: AppModel, skills: [AISkill]) async throws {
        let mock = MockQuickBU(app.store.root)
        let setup = QuickBUSetup(app: app, executor: mock)
        await mock.configure(connected: true, installed: true)
        await setup.detectCLI()
        setup.sync(skills)
        precondition(setup.enabled)
        await mock.delayProbe()
        let previous = Task { await setup.checkHealth() }
        let deadline = ContinuousClock.now + .seconds(3)
        while await mock.delayed == nil {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        setup.invalidateHealthRequest()
        await setup.pollHealth(active: false, interval: .milliseconds(5))
        let inactive = await mock.probes
        precondition(inactive == 1 && setup.connected == nil)
        let polling = Task { await setup.pollHealth(active: true, interval: .milliseconds(5)) }
        while setup.connected == nil {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        await mock.resumeProbe()
        await previous.value
        try await Task.sleep(for: .milliseconds(40))
        let starts = await mock.starts
        precondition(setup.connected == true && starts == [true, false])
        polling.cancel()
        await polling.value
        await mock.configure(installed: false)
        await setup.detectCLI()
        await setup.pollHealth(active: true)
        precondition(!setup.enabled && setup.connected == nil)
        await mock.configure(installed: true)
        await setup.detectCLI()
        await setup.pollHealth(active: false)
        let after = await mock.probes
        precondition(after == inactive + 1)
        print("PASS QuickBU inactive, immediate resume, stale response, CLI removal and reinstall, start protection")
    }

    private static func skillTests(_ app: AppModel) async throws {
        let manager = app.tools.capabilities
        let mock = MockQuickBU(app.store.root)
        let setup = QuickBUSetup(app: app, executor: mock)
        let fm = FileManager.default
        let root = app.store.root.appendingPathComponent(UUID().uuidString)
        let external = root.appendingPathComponent("source")
        let catalog = root.appendingPathComponent("catalog")
        for folder in [external, catalog] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("---\nname: quick-bu\n---\n".utf8).write(to: external.appendingPathComponent("SKILL.md"))
        try fm.createSymbolicLink(at: catalog.appendingPathComponent("alias"), withDestinationURL: external)
        var settings = AICapabilitySettings(skillDirectories: [catalog.path], disabledSkills: ["other"])
        await manager.update(settings)
        await mock.configure(connected: true, installed: true)
        await setup.detectCLI()
        setup.sync(await manager.skills())
        precondition(setup.enabled)
        try await activityTests(app, skills: await manager.skills())
        await setup.checkHealth()
        await setup.checkHealth()
        let probes = await mock.probes
        precondition(probes == 1 && !setup.showBanner)
        settings.disabledSkills.append("quick-bu")
        await manager.update(settings)
        setup.sync(await manager.skills())
        await setup.checkHealth()
        let disabledProbes = await mock.probes
        precondition(setup.installed && !setup.enabled && setup.showBanner && disabledProbes == probes)
        await mock.configure(connected: true)
        await setup.detectCLI()
        let install = Task { try await setup.install() }
        let deadline = ContinuousClock.now + .seconds(3)
        while await mock.pending == nil {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        try await setup.install()
        await mock.finish()
        try await install.value
        let mounts = await mock.mounts
        let attempts = await mock.installs
        let result = await manager.settings()
        precondition(setup.enabled && mounts == 0 && attempts == 1 && result.disabledSkills == ["other"])
        await manager.update(.init())
        setup.sync([])
        await mock.configure(installed: true, failure: .skill)
        do {
            try await setup.install()
            preconditionFailure("Expected a mount failure")
        } catch QuickBUError.skill {}
        let unchanged = await manager.settings()
        precondition(!setup.enabled && unchanged.skillDirectories.isEmpty)
        print("PASS external symlink, enabled cache, disabled silence, reuse, duplicate install, mount failure")
    }

    private static func render(_ app: AppModel, scheme: ColorScheme, output: URL) async throws {
        let mock = MockQuickBU(app.store.root)
        let setup = QuickBUSetup(app: app, executor: mock)
        let manager = app.tools.capabilities
        await manager.update(.init(skillDirectories: AICapabilityManager.defaultSkillDirectories))
        app.settingsRouter.selectTab(.aiCapabilities)
        let size = CGSize(width: SettingsMetrics.detailMinimumWidth, height: 520)
        let window = SettingsEditingWindow(contentRect: CGRect(origin: .zero, size: size),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let name = scheme == .dark ? "dark" : "light"
        let probe = DSActionProbe()
        var frames = [String: CGRect]()
        var cards = [CGRect]()
        DSSettingsMeasurement.record = { key, rect in
            frames[key] = rect
            if key == "card" { cards.append(rect) }
        }
        defer { DSSettingsMeasurement.record = nil; window.close() }
        let opened = OSAllocatedUnfairLock(initialState: [String]())
        let view = AICapabilitiesSettingsView(app: app, quickBU: setup)
            .frame(width: size.width, height: size.height)
            .background(DSColor.Background.canvas)
            .environment(\.colorScheme, scheme).environment(\.displayScale, 2)
            .environment(app.settingsToast).environment(\.dsActionProbe, probe)
            .environment(\.openURL, OpenURLAction { url in
                opened.withLock { $0.append(url.absoluteString) }
                return .handled
            })
        let host = NSHostingView(rootView: view)
        host.wantsLayer = true
        window.contentView = host
        try await AISettingsRegression.settle(host)
        let banner = frames["quickbu-banner"]!, cell = frames["quickbu-cell"]!
        let image = frames["quickbu-image"]!, subtitle = frames["quickbu-subtitle"]!
        let button = probe.frames["quickbu-learn"]!
        let install = probe.frames["quickbu-install"]!
        precondition(install.minX == button.minX && install.maxX == button.maxX && install.height == 24)
        let below = cards.filter { $0.minY > banner.maxY }
        precondition(!below.isEmpty && banner.minX == 16 && size.width - banner.maxX == 16)
        precondition(below.allSatisfy { $0.minX == banner.minX && $0.maxX == banner.maxX })
        precondition(cell.height == 46 && cell.minY - banner.maxY == 8)
        let logo = frames["quickbu-logo"]!
        precondition(logo == CGRect(x: cell.minX + 16, y: cell.midY - 8, width: 16, height: 16))
        precondition(image.size == CGSize(width: 88, height: 55) && image.minX - banner.minX == 8)
        precondition(image.minY - banner.minY == 8 && banner.maxY - image.maxY == 8)
        precondition(subtitle.height == 20 && button.minX - subtitle.maxX >= 24)
        let text = L10n.text("在真实 Chrome 中静默填表、读网页与执行流程") as NSString
        let fullWidth = text.size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        precondition(subtitle.width + 1 >= fullWidth, "subtitle truncated: \(subtitle.width) < \(fullWidth)")
        precondition(button.height == 32 && DSButton.Style.banner.radius == 8)
        func capture(_ kind: String) throws {
            let image = try OffscreenWindowRenderer.capture(window)
            // The official blue tile fills its slot right up to all four rounded edges.
            let x = Int(logo.minX * 2), y = Int(logo.minY * 2)
            for (dx, dy) in [(1, 16), (30, 16), (16, 1), (16, 30)] {
                let color = image.colorAt(x: x + dx, y: y + dy)!.usingColorSpace(.sRGB)!
                precondition(color.blueComponent - color.redComponent > 0.5)
            }
            let rect = CGRect(x: 0, y: (banner.minY - 10) * 2, width: size.width * 2,
                              height: (cell.maxY - banner.minY + 20) * 2)
            let cropped = NSBitmapImageRep(cgImage: image.cgImage!.cropping(to: rect)!)
            let data = cropped.representation(using: .png, properties: [:])!
            try data.write(to: output.appendingPathComponent("quickbu-v3-\(kind)-\(name)@2x.png"))
            if (scheme == .light && kind == "install") || (scheme == .dark && kind == "fault") {
                try data.write(to: output.appendingPathComponent("quickbu-v3-\(name)@2x.png"))
            }
        }
        try capture("install")
        probe.actions["quickbu-learn"]!()
        let store = "https://chromewebstore.google.com/detail/fantuan-browser-bridge/keidiclohiilohaeagacnfgcaagkdigp"
        precondition(opened.withLock { $0 } == ["https://quickbu.pages.dev/"])
        let toast = app.settingsToast
        for failure in [QuickBUError.nodeRequired, .installation] {
            await mock.configure(failure: failure)
            let count = toast.presentationCount
            probe.actions["quickbu-install"]!()
            try await AISettingsRegression.settle(host)
            precondition(opened.withLock { $0.last } == store && toast.presentationCount == count + 1)
            precondition(!setup.installing && !setup.installed && toast.current?.kind == .error)
            if failure == .nodeRequired { precondition(toast.current!.message.contains("Node.js")) }
            toast.dismiss()
        }
        await mock.configure()
        probe.actions["quickbu-install"]!()
        try await AISettingsRegression.settle(host)
        precondition(setup.installing && frames["quickbu-cell"] == cell && opened.withLock { $0.count } == 4)
        precondition(probe.frames["quickbu-install"] == install && probe.frames["quickbu-learn"] == button)
        try capture("installing")
        await mock.finish()
        try await AISettingsRegression.settle(host, 750)
        let offscreenProbes = await mock.probes
        precondition(offscreenProbes == 0 && setup.connected == nil)
        // Seed display states explicitly. The real offscreen window must never poll.
        await setup.checkHealth()
        try await AISettingsRegression.settle(host)
        let mounts = await mock.mounts
        precondition(mounts == 1 && setup.enabled && setup.connected == false)
        let toggle = "switch:" + L10n.text("QuickBU 浏览器操控")
        precondition(probe.frames[toggle]?.size == CGSize(width: 36, height: 16))
        precondition(frames["quickbu-cell"] == cell && probe.actions["quickbu-fault"] != nil)
        try capture("fault")
        probe.actions["quickbu-fault"]!()
        precondition(opened.withLock { $0.count == 5 && $0.last == store })
        probe.actions[toggle]!()
        try await AISettingsRegression.settle(host)
        let disabled = await manager.settings()
        precondition(!setup.enabled && disabled.disabledSkills.contains("quick-bu") && probe.actions["quickbu-fault"] == nil)
        try capture("disabled")
        await mock.configure(connected: true, installed: true)
        probe.actions[toggle]!()
        try await AISettingsRegression.settle(host, 500)
        await setup.checkHealth()
        try await AISettingsRegression.settle(host)
        let enabled = await manager.settings()
        precondition(enabled.disabledSkills.isEmpty && setup.enabled && setup.connected == true)
        precondition(probe.actions["quickbu-learn"] == nil && probe.actions["quickbu-fault"] == nil)
        precondition(frames["quickbu-cell"]?.minY == banner.minY)
        setup.previewBanner = true
        try await AISettingsRegression.settle(host)
        precondition(probe.actions["quickbu-learn"] != nil && frames["quickbu-cell"] == cell)
        setup.previewBanner = false
        try await AISettingsRegression.settle(host)
        let final = await manager.settings()
        precondition(probe.actions["quickbu-learn"] == nil && final == enabled && toast.current == nil)
        print("PASS \(name) image=\(image) button=\(button) subtitle=\(subtitle) cell=\(cell) ΔX=0 install, Node toast, fault, toggle, hide, preview")
    }
}
