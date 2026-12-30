import AppKit
import LocalStore

/// Exercise the real delegate without activating an app or sending a window to the Dock.
@main @MainActor
enum DockReopenRegression {
    private final class MinimizedWindow: SettingsEditingWindow {
        override var isMiniaturized: Bool { true }
    }

    static func main() throws {
        let application = NSApplication.shared
        precondition(application.setActivationPolicy(.prohibited) && !application.isActive)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(root: root)
        precondition(model.keychain.isIsolated)
        let launcher = LauncherController(model: LauncherModel(app: model, searchProviders: []))
        let settingsController = SettingsWindowController(app: model)
        settingsController.prewarmIfNeeded()
        let delegate = AppDelegate()
        delegate.configureReopenTest(model: model, launcher: launcher, settings: settingsController)

        // .prohibited blocks the actual key/activation and search panel operations.
        // Record each presentation request so a spurious Launcher call still fails the test.
        var requests: [NSWindow?] = []
        delegate.onReopenRequest = { requests.append($0) }
        func reopen(_ expected: NSWindow?, flag: Bool) {
            requests.removeAll()
            precondition(!delegate.applicationShouldHandleReopen(application, hasVisibleWindows: flag))
            precondition(requests.count == 1 && requests[0] === expected, "Unexpected reopen target")
            precondition(!launcher.isVisible && !application.isActive && application.keyWindow == nil)
        }

        let frame = NSRect(x: -10_000, y: -10_000, width: 320, height: 240)
        func placeBehind(_ window: NSWindow) {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
            precondition(window.isVisible && !window.isKeyWindow)
        }
        let agent = AgentWindow(contentRect: frame, styleMask: [.borderless, .miniaturizable],
                                backing: .buffered, defer: false)
        guard let settings = settingsController.window,
              let panel = application.windows.first(where: { $0 is LauncherPanel }) else {
            preconditionFailure("Missing prewarmed windows")
        }
        defer { agent.close(); settings.close() }
        reopen(nil, flag: false) // Prewarmed but unordered windows.
        #if DEBUG
        UserDefaults.standard.set(true, forKey: StorybookWindow.key)
        StorybookWindow.shared.restore()
        guard let gallery = StorybookWindow.shared.window else { preconditionFailure("Missing gallery") }
        reopen(nil, flag: false)
        placeBehind(gallery)
        reopen(gallery, flag: true)
        gallery.close()
        reopen(nil, flag: false)
        #endif
        placeBehind(agent)
        reopen(agent, flag: false)
        placeBehind(panel)
        precondition(launcher.isVisible)
        reopen(agent, flag: true)
        agent.orderOut(nil)
        placeBehind(settings)
        reopen(settings, flag: true)

        placeBehind(agent)
        // No key history yet. The backmost window was just added behind Settings.
        reopen(settings, flag: true)
        for recent in [agent, settings, agent] {
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: recent)
            reopen(recent, flag: true)
        }
        agent.orderOut(nil)
        settings.orderOut(nil)
        reopen(nil, flag: false)
        let pin = ScreenshotPinPanel(contentRect: frame)
        let hud = WindowRoomHUD.shared.toastWindow
        placeBehind(pin)
        placeBehind(hud)
        defer { pin.orderOut(nil); hud.orderOut(nil) }
        reopen(nil, flag: true)

        let minimized = MinimizedWindow(contentRect: frame, styleMask: [.titled, .miniaturizable],
                                        backing: .buffered, defer: false)
        defer { minimized.close() }
        reopen(minimized, flag: false)
        placeBehind(agent)
        agent.level = .floating
        reopen(agent, flag: true)
        precondition(agent.level == .floating && Keychain.systemOperationCount == 0)
        print("PASS Dock reopen: AI, Settings, Z order, recent key, Launcher dismissal, hidden caches, pin/HUD, minimized fallback, pinned AI, system Keychain operations=0")
    }
}
