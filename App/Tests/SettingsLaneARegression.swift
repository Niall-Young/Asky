import AppKit
import Carbon.HIToolbox
import CloudSync
import LocalStore
import SwiftUI
import ToolService

/// Link with OffscreenWindowRenderer and the Debug app objects. Never order the window.
@main @MainActor
enum SettingsLaneARegression {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        precondition(environment["ASKY_ISOLATED_CREDENTIALS"] == "1" && Keychain().isIsolated)
        precondition(home.lastPathComponent.hasPrefix("asky-lane-a-"))
        precondition(NSApplication.shared.setActivationPolicy(.prohibited))
        precondition(ICloudDriveSyncBackend.defaultCloudDocsURL.path.hasPrefix(home.path + "/"))
        NSApp.finishLaunching()
        let output = URL(filePath: environment["ASKY_LANE_IMAGES"]!)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ICloudDriveSyncBackend.defaultCloudDocsURL, withIntermediateDirectories: true)
        let store = try LocalStore(root: home.appending(path: "store"))
        store.setCodableSetting(CloudSyncPreferences.storageKey, CloudSyncPreferences(isEnabled: true, syncMemory: false))
        let permissions = PermissionSettingsModel(readState: {
            switch $0 {
            case .accessibility, .screenRecording, .contacts, .microphone: .authorized
            case .automation: .perTarget
            default: .notDetermined
            }
        }, requestAccess: { _ in preconditionFailure("Unexpected authorization") })
        let app = try AppModel(root: store.root, permissionSettings: permissions)
        precondition(app.keychain.isIsolated)
        app.settingsLoginItem = LaunchAtLoginModel(query: { .enabled }, write: { _ in preconditionFailure() })
        app.commandLinkGrants.allow("launcher", title: "Asky")
        app.commandLinkGrants.allow("editor", title: "TextEdit")
        GlobalHotKeySlot.launcher.write(.init(code: UInt32(kVK_Space), modifiers: UInt32(cmdKey), label: "⌘ Space"),
                                        into: &app.preferences)
        app.preferences.voiceInputHotKey = SettingsPreferences.defaultVoiceInputHotKey
        app.preferences.menuSearchHotKey = .init(code: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey),
                                                 label: "⌥⇧ Space")
        app.preferences.disabledSearchCommands.insert("menuItems")
        let panels = ShortcutsSettingsView.panels.map(\.id)
        precondition(Set(panels).count == panels.count)
        for id in ["windowPreviousDisplay", "windowNextDisplay", "link", "ai"] {
            precondition(panels.contains(id))
            _ = CommandShortcut.launcher(app, commandID: id)
        }
        app.preferences.liquidGlass = true
        app.preferences.automaticUpdates = false
        let usage = UsageStore(store.db)
        let calendar = Calendar.current
        for day in 0..<148 where day % 5 != 0 {
            let date = calendar.date(byAdding: .day, value: -day, to: Date())!
            for _ in 0...((day * 13) % 36) { try usage.recordLauncherOpen(at: date) }
        }
        let snapshot = UsageSnapshot(records: try usage.days(), period: .all, page: 0)
        precondition(snapshot.days.count == 140 && snapshot.canGoBack)
        for style in ShareCardAppearance.allCases {
            let data = ChatShareCardRenderer.renderPNG(usage: snapshot, appearance: style)!
            precondition(NSBitmapImageRep(data: data)?.pixelsWide == 1200)
            try data.write(to: output.appending(path: "share-\(style.rawValue).png"))
        }
        for appearance in ["light", "dark"] {
            NSApp.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
            app.preferences.appearance = appearance
            var launcherX: CGFloat?
            let tabs: [(String, SettingsTab)] = [("01-general", .general), ("02-shortcuts", .shortcuts),
                ("03-permissions", .permissions), ("04-icloud", .iCloudSync), ("32-usage", .usage),
                ("33-backup", .backup), ("34-about", .about)]
            for (name, tab) in tabs {
                app.settingsRouter.selectTab(tab)
                let window = SettingsWindow.make(app: app)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.appearance = NSApp.appearance
                window.setContentSize(SettingsWindow.initialSize)
                let root = window.contentView!
                root.layoutSubtreeIfNeeded()
                try await settle(window)
                precondition(app.settingsRouter.selectedTab == tab)
                let split = window.contentViewController!.children.first as! NSSplitViewController
                let detail = split.splitViewItems.last!.viewController.view
                let scroll = views(detail).compactMap { $0 as? NSScrollView }
                    .filter { isDisplayed($0) }.max(by: { $0.bounds.height < $1.bounds.height })!
                precondition(abs(detail.bounds.width - SettingsMetrics.detailMinimumWidth) <= 1)
                try capture(window, output, "\(name)-\(appearance)")
                if tab == .general || tab == .shortcuts {
                    let fields = views(scroll).compactMap { $0 as? HotKeyRecorderField }
                    for label in tab == .general ? ["⌘ Space"] : ["⌘ Space", "⌃⇧ Space"] {
                        let recorder = fields.first { $0.label == label }!
                        let frame = recorder.convert(recorder.bounds, to: detail)
                        if launcherX == nil { launcherX = frame.minX }
                        let offset = tab == .shortcuts ? SettingsMetrics.contentHorizontalPadding - DSSpacing.lg : 0
                        precondition(frame.minX == launcherX! + offset && frame.width == DSSizing.standaloneShortcutColumn)
                        print(name, label, "recorder", frame)
                    }
                    if tab == .shortcuts {
                        let menu = fields.first { $0.label == "⌥⇧ Space" }!
                        precondition(menu.bounds.width >= DSKeycaps.width(for: menu.label) + DSSizing.shortcutAccessory)
                        precondition(!views(scroll).contains { $0 is SettingsMoreMenuAnchorView })
                    }
                }
                let limit = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
                if tab == .shortcuts {
                    verifyRecordingAndFocus(app, window, scroll)
                }
                if limit > 1 {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: limit))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await settle(window)
                    print("scroll", name, scroll.contentView.bounds.minY, limit)
                    try capture(window, output, "\(name)-bottom-\(appearance)")
                }
                if tab == .shortcuts {
                    let recorders = views(scroll).compactMap { $0 as? HotKeyRecorderField }
                    precondition(!recorders.isEmpty && recorders.allSatisfy {
                        $0.destination != nil && !$0.allowsPlainKey && $0.allowsDoubleTapModifier
                    })
                    let target = "hotkey-local-" + LocalShortcutAction.settings.rawValue
                    var mounted = false
                    app.settingsRouter.didMountHighlight = { id, _ in if id == target { mounted = true } }
                    app.settingsRouter.navigate(to: .tab(.shortcuts, highlightID: target))
                    try await settle(window)
                    precondition(mounted && app.settingsRouter.selectedTab == .shortcuts)
                    app.settingsRouter.didMountHighlight = nil
                    app.settingsRouter.triggerHighlight(nil)
                    try await settle(window)
                    try capture(window, output, "02-shortcuts-local-\(appearance)")
                }
            }
        }
        precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("PASS 7×2, system Keychain operations=0, isActive=false")
    }

    private static func verifyRecordingAndFocus(_ app: AppModel, _ window: NSWindow, _ scroll: NSScrollView) {
        let fields = FormKeyLoop.controls(in: scroll).compactMap { $0 as? NSTextField }
        precondition(fields.count > 2)
        precondition(window.makeFirstResponder(fields[0]))
        for backwards in [false, true] {
            precondition(FormKeyLoop.move(in: window, controls: fields, backwards: backwards))
            precondition(fields[backwards ? 0 : 1].currentEditor() === window.firstResponder)
        }
        let recorder = views(scroll).compactMap { $0 as? HotKeyRecorderField }.first!
        var suspended: [Bool] = []
        let previous = app.onHotKeyRecordingChange
        defer { app.onHotKeyRecordingChange = previous }
        app.onHotKeyRecordingChange = { suspended.append($0) }
        precondition(recorder.accessibilityPerformPress() && recorder.recording && recorder.anchoredPopover != nil)
        recorder.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!)
        precondition(recorder.rejectedMessage != nil && recorder.recording)
        recorder.cancelRecording()
        precondition(suspended == [true, false] && !recorder.recording)
        print("PASS alias focus in both directions, anchored recorder, rejection, cancellation and resumption")
    }

    // A prepared page can still have a non-empty visibleRect behind the selected one.
    private static func isDisplayed(_ view: NSView) -> Bool {
        var ancestor: NSView? = view
        while let current = ancestor {
            if current.isHidden || current.alphaValue == 0 { return false }
            ancestor = current.superview
        }
        return !view.visibleRect.isEmpty
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func settle(_ window: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(540))
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
    }

    private static func capture(_ window: NSWindow, _ output: URL, _ name: String) throws {
        let image = try OffscreenWindowRenderer.capture(window)
        precondition(image.pixelsWide == 1600 && image.pixelsHigh == 1440)
        precondition(image.colorAt(x: 1500, y: 800)!.alphaComponent > 0.99)
        // Native traffic lights are titlebar siblings of the rendered content.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = window.standardWindowButton(type)!
            let icon = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
            button.cacheDisplay(in: button.bounds, to: icon)
            NSGraphicsContext.current!.cgContext.draw(icon.cgImage!, in: button.convert(button.bounds, to: nil))
        }
        try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: name + "@2x.png"))
        print(name, image.pixelsWide, image.pixelsHigh)
    }
}
