import AppKit
import LocalStore
import SwiftUI
import ToolService

private actor MockQuickBU: QuickBUExecuting {
    var extensionInstalled = false
    var installed = false
    var failure: QuickBUError?
    var installs = 0
    var mounts = 0
    var pending: CheckedContinuation<Void, Never>?
    let root: URL

    init(_ root: URL) { self.root = root }
    func configure(extensionInstalled: Bool, installed: Bool = false, failure: QuickBUError? = nil) {
        self.extensionInstalled = extensionInstalled
        self.installed = installed
        self.failure = failure
    }
    func status() -> QuickBUStatus {
        guard installed else { return .init() }
        return .init(version: "1.2.3", connected: extensionInstalled)
    }
    func installCLI() async throws {
        installs += 1
        if let failure { throw failure }
        await withCheckedContinuation { pending = $0 }
        installed = true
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
        try await unitTests(app)
        for scheme in [ColorScheme.light, .dark] {
            try await render(app, scheme: scheme, output: output)
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: { $0.isVisible }) && Keychain.systemOperationCount == 0)
        print("PASS QuickBU isActive=false Keychain.systemOperationCount=0")
    }

    private static func unitTests(_ app: AppModel) async throws {
        precondition(QuickBUStatus.extensionConnected(#"{"ok":true,"extensionConnected":true,"sessions":[]}"#))
        for invalid in ["", "{}", #"{"extensionConnected":false}"#, #"{"ok":false,"extensionConnected":true}"#,
                        #"{"running":false,"extensionConnected":true}"#, #"{"extensionConnected":"true"}"#] {
            precondition(!QuickBUStatus.extensionConnected(invalid))
        }
        let manager = app.tools.capabilities
        await manager.update(.init(disabledSkills: ["other", "quick-bu"]))
        let mock = MockQuickBU(app.store.root)
        let setup = QuickBUSetup(app: app, executor: mock)
        await setup.refresh()
        precondition(!setup.ready && setup.status == .init())
        await setup.perform(.enable)
        let initialMounts = await mock.mounts
        precondition(initialMounts == 0)
        await mock.configure(extensionInstalled: true, failure: .nodeRequired)
        await setup.refresh()
        precondition(setup.status.version == nil && !setup.status.connected)
        await setup.perform(.install)
        precondition(setup.error == .nodeRequired && setup.operation == nil && !setup.ready)
        await mock.configure(extensionInstalled: true)
        let task = Task { await setup.perform(.install) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await mock.pending == nil {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        precondition(setup.operation == .install && !setup.ready)
        await setup.perform(.install)
        await mock.finish()
        await task.value
        let installed = await manager.settings()
        let attempts = await mock.installs
        precondition(attempts == 2 && setup.ready && setup.error == nil && setup.operation == nil)
        precondition(installed.disabledSkills == ["other"] && installed.skillDirectories.count == 1)
        var disabled = installed
        disabled.disabledSkills.append("quick-bu")
        await manager.update(disabled)
        setup.skillEnabled = false
        await setup.perform(.enable)
        let count = await mock.mounts
        precondition(setup.ready && count == 1)
        await mock.configure(extensionInstalled: false, installed: true)
        await setup.refresh()
        precondition(!setup.ready && setup.skillEnabled && setup.status.version == "1.2.3")
        await manager.update(.init())
        setup.skillEnabled = false
        await mock.configure(extensionInstalled: true, installed: true, failure: .skill)
        await setup.perform(.enable)
        let unchanged = await manager.settings()
        precondition(setup.error == .skill && !setup.ready && unchanged.skillDirectories.isEmpty)
        await mock.configure(extensionInstalled: true, installed: true)
        await setup.refresh()
        await setup.perform(.enable)
        precondition(setup.ready && setup.error == nil)
        print("PASS QuickBU unit tests: health, missing CLI, extension only, install in flight, failure, retry, auto-enable, re-enable, disconnect, skill failure, ready")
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
        DSDialogActionView.isProbing = true
        defer {
            DSDialogActionView.isProbing = false
            DSSettingsMeasurement.record = nil
            window.close()
        }
        let view = AICapabilitiesSettingsView(app: app, quickBU: setup)
            .frame(width: size.width, height: size.height)
            .background(DSColor.Background.canvas)
            .environment(\.colorScheme, scheme).environment(\.displayScale, 2)
            .environment(app.settingsToast).environment(\.dsActionProbe, probe)
        let host = NSHostingView(rootView: view)
        host.wantsLayer = true
        window.contentView = host
        try await AISettingsRegression.settle(host)
        func capture(_ kind: String, surface: NSView? = nil) throws {
            let image = try OffscreenWindowRenderer.capture(window, surface: surface)
            let file = output.appendingPathComponent("quickbu-\(kind)-\(name)@2x.png")
            if kind.hasPrefix("banner"), let banner = frames["quickbu-banner"] {
                // Include the next card to show the shared edges, without temporary directory paths.
                let crop = CGRect(x: 0, y: (banner.minY - 16) * 2, width: size.width * 2,
                                  height: (banner.height + 102) * 2)
                let cropped = NSBitmapImageRep(cgImage: image.cgImage!.cropping(to: crop)!)
                try cropped.representation(using: .png, properties: [:])!.write(to: file)
                return
            }
            try image.representation(using: .png, properties: [:])!.write(to: file)
        }
        let banner = frames["quickbu-banner"]!
        let below = cards.filter { $0.minY > banner.maxY }
        precondition(!below.isEmpty && banner.minX == 16 && size.width - banner.maxX == 16)
        precondition(below.allSatisfy { $0.minX == banner.minX && $0.maxX == banner.maxX })
        try capture("banner")
        cards.removeAll()
        probe.actions["quickbu-open"]!()
        try await AISettingsRegression.settle(host)
        let overlay = AISettingsRegression.views(host).compactMap { $0 as? SettingsDialogOverlay }.first!
        let dialog = overlay.card
        dialog.wantsLayer = true
        let bounds = dialog.bounds
        try capture("dialog", surface: dialog)
        let shell = frames["dialog"]!
        let rows = cards.filter { shell.contains($0) }.suffix(3)
        precondition(bounds.width == 560 && rows.count == 3)
        precondition(rows.allSatisfy { $0.minX - shell.minX == 16 && shell.maxX - $0.maxX == 16 })
        await mock.configure(extensionInstalled: true, failure: .installation)
        probe.actions["quickbu-install"]!()
        try await AISettingsRegression.settle(host)
        precondition(setup.error == .installation && dialog.bounds == bounds)
        try capture("dialog-error", surface: dialog)
        await mock.configure(extensionInstalled: true)
        probe.actions["quickbu-install"]!()
        try await AISettingsRegression.settle(host)
        precondition(setup.operation == .install && dialog.bounds == bounds)
        try capture("dialog-installing", surface: dialog)
        await mock.finish()
        try await AISettingsRegression.settle(host, 720)
        precondition(setup.ready && dialog.bounds == bounds)
        try capture("dialog-ready", surface: dialog)
        let actions = AISettingsRegression.views(dialog).compactMap { $0 as? DSDialogActionView }
        precondition(actions.count == 2 && actions.allSatisfy { $0.bounds.height == 32 })
        var disabled = await manager.settings()
        disabled.disabledSkills.append("quick-bu")
        await manager.update(disabled)
        actions.first { !$0.submit }!.action!()
        try await AISettingsRegression.settle(host)
        precondition(!setup.ready && !setup.skillEnabled && overlay.superview != nil)
        probe.actions["quickbu-enable"]!()
        try await AISettingsRegression.settle(host)
        precondition(setup.ready && dialog.bounds == bounds)
        let current = AISettingsRegression.views(dialog).compactMap { $0 as? DSDialogActionView }
        current.first { $0.submit }!.action!()
        try await AISettingsRegression.settle(host)
        precondition(overlay.superview == nil && frames["quickbu-banner"] == banner)
        try capture("banner-ready")
        print("PASS QuickBU \(name) banner=\(banner) edges=16/16 ΔX=0 dialog=\(bounds) footer=32")
    }
}
