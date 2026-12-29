import AppKit
import SwiftUI
import Theme

extension ScriptCommandsRegression {
    static func hotKeyRecorderChecks(_ app: AppModel) async throws {
        NSApp.finishLaunching()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let language = Bundle.main.preferredLocalizations[0]
        let coordinator = app.shortcutCoordinator
        let onboarding = NSHostingView(rootView: OnboardingShortcutRecorder(app: app))
        onboarding.frame.size = onboarding.fittingSize
        onboarding.layoutSubtreeIfNeeded()
        let launcher = descendants(HotKeyRecorderField.self, in: onboarding).first!
        precondition(launcher.label == app.preferences.launcherHotKey.label)
        launcher.onClear?()
        let actions: [LocalShortcutAction] = [.reveal, .copyPath, .settings, .closeChat, .copyFile]
        for action in actions { coordinator.clearLocal(action) }
        let saved = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(app.preferences))
        try ConfigurationBackupCodec.validateShortcutPreferences(saved)
        precondition(saved.launcherHotKey == .unassignedGlobal && HotKeyManager.bindings(in: saved)[.global(.launcher)] == nil)
        precondition(actions.allSatisfy { saved.shortcut($0) == .unassignedGlobal && saved.shortcut($0).keyboardShortcut == nil })
        precondition(coordinator.resetGlobal(.launcher) == .accepted)
        for action in actions { precondition(coordinator.resetLocal(action) == .accepted) }

        let originalGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = originalGlass }
        SurfaceCompatibility.state.liquidGlassEnabled = false
        let legacy = WindowSurface.glassContentView(NSView(), cornerRadius: 12) as? LegacySurfaceContainerView
        precondition(legacy?.effectView.blendingMode == .behindWindow)
        var rows = Array(repeating: [NSBitmapImageRep](), count: 4)
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            SurfaceCompatibility.state.liquidGlassEnabled = scheme == .light
            let owner = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 120, height: 32),
                                 styleMask: .borderless, backing: .buffered, defer: false)
            let pop = NSWindow(contentRect: CGRect(origin: .zero, size: HotKeyRecorderPopoverView.size),
                               styleMask: .borderless, backing: .buffered, defer: false)
            owner.isReleasedWhenClosed = false
            pop.isReleasedWhenClosed = false
            defer { pop.close(); owner.close() }
            var cleared = 0
            var recording: [Bool] = []
            var focused = false
            var applied: [UInt32] = []
            let binding = LauncherActionShortcut(code: 1, modifiers: 4096, label: "⌃ S")
            GlobalHotKeySlot.launcher.write(binding, into: &app.preferences)
            let field = HotKeyRecorderField(label: binding.label, allowsPlainKey: false, onClear: {
                coordinator.clearGlobal(.launcher)
                cleared += 1
            },
                onRecordingChange: { recording.append($0) }, onVisualStateChange: { focused = $0 || $1 }) {
                    code, _, _ in
                    applied.append(code)
                    return .accepted
                }
            owner.contentView = field

            func mouseDown(_ window: NSWindow, _ point: CGPoint = .zero) -> NSEvent {
                NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func key(_ code: UInt16, flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) -> NSEvent {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: owner.windowNumber,
                                 context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            }
            func open() -> HotKeyRecorderPopoverView {
                recording.removeAll()
                field.mouseDown(with: mouseDown(owner))
                precondition(field.recording && focused && owner.firstResponder === field && !owner.isVisible)
                field.flagsChanged(with: key(59, type: .flagsChanged))
                let controller = field.popover!.contentViewController as! NSHostingController<HotKeyRecorderPopoverView>
                pop.contentView = controller.view
                controller.view.layoutSubtreeIfNeeded()
                return controller.rootView
            }
            func closed(_ count: Int) {
                precondition(cleared == count && recording == [true, false] && !focused && !field.recording,
                             "Expected \(count), got \(cleared), transitions \(recording), focused \(focused)")
                precondition(field.popover == nil && owner.firstResponder !== field)
            }
            func frame(_ id: String) -> CGRect? {
                guard let node = element(id, in: pop.contentView!),
                      let rect = (node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
                return pop.convertFromScreen(rect)
            }
            func capture(_ view: HotKeyRecorderPopoverView, row: Int) async throws {
                guard language == "zh-Hans" else { return }
                // NSPopover's window-server backdrop is unavailable in an unordered window.
                let sample = view.environment(\.simulateGlassHover, row == 1)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
                    .padding(.horizontal, 18).padding(.vertical, 15)
                rows[row].append(try await render(sample, scheme))
            }

            let bound = open()
            _ = try await snapshot(pop)
            let esc = frame("hotkey-cancel")!
            let clear = frame("hotkey-clear")!
            let gap = clear.minX - esc.maxX
            print(language, scheme, L10n.text("清除"), "Esc", esc, "Clear", clear, "gap", gap)
            precondition(esc.minX == 12 && 260 - clear.maxX == 12 && 138 - esc.maxY == 10)
            precondition(esc.midY == clear.midY && esc.height == 20 && clear.height == 20 && gap >= 32)
            let german = NSHostingView(rootView: KeycapBadge(token: .text("Leeren"), size: .standard, leadingIcon: "delete.left"))
            let germanGap = 260 - 12 - german.fittingSize.width - esc.maxX
            precondition(germanGap >= 32)
            if language == "zh-Hans" { print("Leeren", scheme, "gap", germanGap) }
            try await capture(bound, row: 0)
            try await capture(bound, row: 1)
            field.flagsChanged(with: key(55, flags: [.control, .command], type: .flagsChanged))
            precondition(bound.state.liveModifiers == ["⌃", "⌘"] && bound.state.canClear)
            try await capture(bound, row: 2)
            let point = CGPoint(x: clear.midX, y: clear.midY)
            // Unordered windows discard pointer dispatch. Hit-test and press the actual SwiftUI button locally.
            let down = mouseDown(pop, point)
            precondition(pop.contentView!.hitTest(down.locationInWindow) != nil)
            let screen = pop.convertPoint(toScreen: down.locationInWindow)
            let hit = pop.contentView!.accessibilityHitTest(screen) as! NSObject
            precondition(hit === element("hotkey-clear", in: pop.contentView!), "Unexpected hit \(hit)")
            _ = hit.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            try await Task.sleep(for: .milliseconds(100))
            closed(1)
            precondition(field.label.isEmpty && applied.isEmpty && app.preferences.launcherHotKey == .unassignedGlobal)

            let empty = open()
            _ = try await snapshot(pop)
            precondition(frame("hotkey-cancel") == esc && frame("hotkey-clear") == nil && !empty.state.canClear)
            try await capture(empty, row: 3)
            try await click("hotkey-cancel", in: pop.contentView!)
            closed(1)
            for (index, code) in [UInt16(51), 117].enumerated() {
                GlobalHotKeySlot.launcher.write(binding, into: &app.preferences)
                field.label = binding.label
                _ = open()
                field.keyDown(with: key(code, flags: code == 117 ? .function : []))
                closed(index + 2)
                precondition(field.label.isEmpty && applied.isEmpty && app.preferences.launcherHotKey == .unassignedGlobal)
            }
            GlobalHotKeySlot.launcher.write(binding, into: &app.preferences)
            field.label = binding.label
            _ = open()
            field.keyDown(with: key(53))
            closed(3)
            precondition(field.label == binding.label && app.preferences.launcherHotKey == binding)
            _ = open()
            field.keyDown(with: key(51, flags: .command))
            closed(3)
            precondition(applied == [51] && !field.label.isEmpty)
        }
        if language == "zh-Hans" {
            let output = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!)
            try save(rows, to: output.appending(path: "hotkey-recorder-clear-1to1@2x.png"))
        }
    }
}
