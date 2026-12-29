import AppKit
import SwiftUI
import Carbon.HIToolbox

extension SettingsInteractionRegression {
    private struct MorphChoice: View {
        @State private var value = 0

        var body: some View {
            SettingsChoice(selection: $value, options: [(0, "短"), (1, "较长的菜单选项")])
        }
    }

    static func menuMorph() async throws {
        let probe = MenuMorphRegression()
        probe.observe()
        defer { probe.stop() }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func mount(_ view: some View) async throws -> NSView {
            let host = NSHostingView(rootView: view.padding(32).frame(width: 480, height: 320, alignment: .topTrailing))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await pause(100)
            return host
        }
        func exercise(_ host: NSView, name: String, open: () -> Void, mounted: () -> Bool) async throws {
            for useEscape in [true, false] {
                open()
                try await pause(450)
                try await probe.close(name + (useEscape ? " Escape" : " outside"), in: host, mounted: mounted) {
                    if useEscape { MenuMorphRegression.escape(window) }
                    else { MenuMorphRegression.outside(window) }
                }
            }
            open()
            try await pause(450)
            MenuMorphRegression.escape(window)
            try await pause(24)
            open()
            try await pause(450)
            try await probe.close(name + " reopen", in: host, mounted: mounted) { MenuMorphRegression.escape(window) }
        }
        let choiceHost = try await mount(MorphChoice())
        let choice = views(SettingsChoiceAnchorView.self, choiceHost).first!
        let picker = SettingsChoicePresenter.shared
        for index in [1, 0] {
            let oldWidth = choice.bounds.width
            choice.openMenu()
            try await pause(450)
            try await probe.close("Select \(index)", in: choiceHost, mounted: { picker.activeOverlay != nil }) {
                picker.activeOverlay!.model.onSelect(index)
            }
            precondition(choice.selectedIndex == index && !choice.showsKeyboardFocusRing)
            precondition(index == 1 ? choice.bounds.width > oldWidth : choice.bounds.width < oldWidth)
        }
        try await exercise(choiceHost, name: "Select", open: choice.openMenu, mounted: { picker.activeOverlay != nil })
        let moreHost = try await mount(SettingsMoreMenu(items: [.action("复制", {}), .action("编辑", {})])
            .environment(\.settingsMoreMenuMotion, .quick))
        let more = views(SettingsMoreMenuAnchorView.self, moreHost).first!
        let presenter = SettingsMoreMenuPresenter.shared
        try await exercise(moreHost, name: "More", open: more.openMenu, mounted: { presenter.activeOverlay != nil })
        more.openMenu()
        try await pause(450)
        try await probe.close("More action", in: moreHost, mounted: { presenter.activeOverlay != nil }) {
            presenter.activeOverlay!.model.onInvoke(0)
        }
        more.openMenu()
        try await pause(300)
        more.closeMenu()
        window.close()
        precondition(presenter.activeOverlay == nil, "Window close must interrupt contraction")
    }

    /// Dispatch only to the hidden Settings window. NSApp also runs the real menu monitors.
    static func selectFocus(_ app: AppModel) async throws {
        let original = app.preferences
        let originalAppearance = NSApp.appearance
        defer {
            app.preferences = original
            NSApp.appearance = originalAppearance
        }
        app.settingsRouter.selectTab(.general)
        var rows = [[NSBitmapImageRep]](repeating: [], count: 3)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            app.preferences.appearance = "system"
            app.brandColor = .purple
            let window = SettingsWindow.make(app: app)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            NSApp.appearance = NSAppearance(named: appearance)
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            try await pause(350)
            guard let choice = views(SettingsChoiceAnchorView.self, root).first(where: {
                $0.itemTitles == ["跟随系统", "浅色", "深色"] && !$0.isHiddenOrHasHiddenAncestor
            }) else { throw Failure("Missing General appearance choice") }
            choice.scrollToVisible(choice.bounds.insetBy(dx: 0, dy: -85))
            try await pause(220)

            let menu = SettingsChoicePresenter.shared
            func frame() -> CGRect { choice.convert(choice.bounds, to: nil) }
            let originalFrame = frame()
            let blank = NSPoint(x: originalFrame.minX - 80, y: originalFrame.midY)
            func check(_ focused: Bool, _ step: String) async throws {
                try await wait("menu teardown " + step) {
                    root.layoutSubtreeIfNeeded()
                    return menu.activeOverlay == nil && !choice.isMenuOpen
                }
                guard (window.firstResponder === choice) == focused, choice.showsKeyboardFocusRing == focused,
                      choice.window === window else {
                    throw Failure("Select focus at \(step), responder=\(String(describing: window.firstResponder)), ring=\(choice.showsKeyboardFocusRing)")
                }
            }
            // Install before the menu's local monitor. A consumed mouseDown must never
            // reach this probe or cause the accessibility action below.
            var delivered = false
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                if event.window === window { delivered = true }
                return event
            }
            defer { if let monitor { NSEvent.removeMonitor(monitor) } }
            func click(_ point: NSPoint, button id: String? = nil) async throws {
                guard !window.isVisible, !NSApp.isActive else { throw Failure("Requires hidden window") }
                delivered = false
                let target = id.flatMap { element($0, root, at: window.convertPoint(toScreen: point)) }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                    NSApp.sendEvent(event)
                    if type == .leftMouseDown, choice.showsKeyboardFocusRing {
                        throw Failure("Mouse down retained the keyboard ring")
                    }
                }
                guard delivered else { throw Failure("Swallowed mouseDown at \(point)") }
                // Unordered windows route local events but AppKit skips SwiftUI gesture
                // tracking. Press the real button at the same coordinates in-process.
                if let id {
                    let press = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
                    guard let target, target.responds(to: press) else { throw Failure("Missing \(id) at \(point)") }
                    _ = target.perform(press)
                }
                try await pause(420)
            }
            func key(_ code: Int, backwards: Bool = false, settle: Bool = true) async throws {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: backwards ? .shift : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
                if menu.activeOverlay != nil { NSApp.sendEvent(event) } else { window.sendEvent(event) }
                if settle { try await pause(menu.activeOverlay == nil ? 90 : 350) }
            }
            func tabIn() async throws {
                let controls = FormKeyLoop.controls(in: root)
                guard let index = controls.firstIndex(of: choice), index > 0,
                      window.makeFirstResponder(controls[index - 1]) else { throw Failure("Missing Tab predecessor") }
                try await key(kVK_Tab)
                try await check(true, "Tab")
            }
            func select(_ index: Int) async throws {
                guard let overlay = menu.activeOverlay else { throw Failure("Menu did not open") }
                let rect = overlay.model.placement.menuRect
                guard overlay.model.menuRows == AgentMenuLayout.rows,
                      rect.size == CGSize(width: AgentMenuLayout.width, height: 124) else {
                    throw Failure("Appearance menu must match the three-row chat menu, got \(rect)")
                }
                let y = rect.minY + SettingsChoiceLayout.menuPadding + SettingsChoiceLayout.rowHeight / 2
                    + CGFloat(index) * (SettingsChoiceLayout.rowHeight + SettingsChoiceLayout.rowSpacing)
                let local = NSPoint(x: rect.midX, y: overlay.isFlipped ? y : overlay.bounds.height - y)
                try await click(overlay.convert(local, to: nil), button: "settings-choice-option-\(index)")
                try await check(false, "pointer selection")
                guard choice.selectedIndex == index else { throw Failure("Wrong mouse selection") }
            }
            let above: CGFloat = 36
            let below: CGFloat = 85
            func snapshot() throws -> NSBitmapImageRep {
                root.layoutSubtreeIfNeeded()
                guard frame() == originalFrame, window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance
                else { throw Failure("Focus changed trigger geometry or appearance") }
                let crop = root.convert(CGRect(x: SettingsMetrics.sidebarWidth + 1, y: originalFrame.midY - below,
                                               width: root.bounds.width - SettingsMetrics.sidebarWidth - 1, height: above + below), from: nil)
                let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(crop.width * 2),
                    pixelsHigh: Int(crop.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                image.size = crop.size
                window.effectiveAppearance.performAsCurrentDrawingAppearance { root.cacheDisplay(in: crop, to: image) }
                return image
            }
            let baseline = try snapshot()
            for index in [1, 0] {
                try await click(NSPoint(x: frame().midX, y: frame().midY), button: "settings-choice-trigger")
                guard !choice.showsKeyboardFocusRing else { throw Failure("Mouse open showed ring") }
                try await select(index)
            }
            // Selecting System clears the application override. Restore the simulated
            // system appearance in this isolated test process before comparing pixels.
            NSApp.appearance = NSAppearance(named: appearance)
            try await pause(300)
            let mouse = try snapshot()
            try await tabIn()
            let keyboard = try snapshot()
            guard let blue = (element("brand-color-blue", root)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else {
                throw Failure("Missing brand swatch")
            }
            let swatch = window.convertFromScreen(blue)
            try await click(NSPoint(x: swatch.midX, y: swatch.midY), button: "brand-color-blue")
            try await check(false, "swatch")
            guard app.brandColor == .blue else { throw Failure("Swatch click swallowed") }
            let blurred = try snapshot()
            // Sample both horizontal strokes, excluding rounded corners, glyphs and the chevron.
            let center = Int((originalFrame.midX - SettingsMetrics.sidebarWidth - 1) * 2)
            let centerY = Int(above * 2)
            let halfHeight = Int(originalFrame.height)
            func contrast(_ image: NSBitmapImageRep) -> Int {
                var peak = 0
                for y in [centerY - halfHeight, centerY + halfHeight] {
                    for row in (y - 2)...(y + 2) {
                        for x in (center - 30)...(center + 30) {
                            let offset = row * image.bytesPerRow + x * 4
                            peak = max(peak, abs(Int(image.bitmapData![offset]) - Int(baseline.bitmapData![offset])))
                        }
                    }
                }
                return peak
            }
            let delta = [mouse, keyboard, blurred].map(contrast)
            print("Select @2x \(appearance.rawValue) border delta \(delta)")
            guard delta[0] <= 2, delta[1] > 30, delta[2] <= 2 else { throw Failure("Focus pixels \(delta)") }
            rows[0].append(mouse)
            rows[1].append(keyboard)
            rows[2].append(blurred)

            try await tabIn()
            try await click(blank)
            try await check(false, "blank")
            try await tabIn()
            try await key(kVK_Space)
            try await key(kVK_UpArrow)
            guard menu.activeOverlay?.model.highlightedIndex == 0 else { throw Failure("Up wrapped") }
            try await key(kVK_DownArrow)
            try await key(kVK_Return)
            try await check(true, "keyboard confirmation")
            guard app.preferences.appearance == "light" else { throw Failure("Keyboard selection") }
            try await key(kVK_Tab)
            guard window.firstResponder !== choice, !choice.showsKeyboardFocusRing else { throw Failure("Tab out") }
            try await key(kVK_Tab, backwards: true)
            try await check(true, "Shift-Tab")
            try await key(kVK_Return)
            try await key(kVK_Escape)
            try await check(true, "Escape")
            try await key(kVK_DownArrow)
            try await key(kVK_Escape, settle: false)
            guard choice.showsKeyboardFocusRing else { throw Failure("Escape did not immediately restore focus") }
            try await click(blank)
            try await check(false, "click during close animation")
            try await tabIn()
            try await key(kVK_DownArrow)
            try await select(0)
            try await tabIn()
            try await key(kVK_Space)
            guard menu.activeOverlay != nil else { throw Failure("Missing open menu") }
            let before = app.brandColor
            guard let purple = (element("brand-color-purple", root)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else {
                throw Failure("Missing purple swatch")
            }
            let next = window.convertFromScreen(purple)
            // The wider menu covers the center of the first swatch. Click its exposed left edge.
            let outside = NSPoint(x: next.minX + 3, y: next.midY)
            guard menu.activeOverlay?.containsWindowPoint(outside) == false else {
                throw Failure("Expected a visible swatch outside the menu at \(outside)")
            }
            try await click(outside, button: "brand-color-purple")
            try await check(false, "outside dismissal")
            guard before == .blue && app.brandColor == .purple else { throw Failure("Dismissal swallowed swatch click") }

            guard let field = views(NSTextField.self, root).first(where: { $0.isEditable && isDisplayed($0) }),
                  window.makeFirstResponder(field), let editor = field.currentEditor() else {
                throw Failure("Missing Settings field editor")
            }
            let input = field.convert(field.bounds, to: nil)
            let inside = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: input.midX, y: input.midY),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
            window.endEditingIfOutsideClick(inside)
            guard window.firstResponder === editor else { throw Failure("Interrupted text selection") }
            try await click(blank)
            guard window.firstResponder !== editor else { throw Failure("Text editor retained focus") }
        }
        if let path = ProcessInfo.processInfo.environment["ASKY_SELECT_IMAGES"] {
            let size = rows[0][0].size
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 4),
                pixelsHigh: Int(size.height * 6), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            image.size = NSSize(width: size.width * 2, height: size.height * 3)
            let context = NSGraphicsContext(bitmapImageRep: image)!.cgContext
            for (i, row) in rows.enumerated() {
                for (j, item) in row.enumerated() {
                    context.draw(item.cgImage!, in: CGRect(x: CGFloat(j) * size.width, y: CGFloat(2 - i) * size.height,
                                                           width: size.width, height: size.height))
                }
            }
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(filePath: path).appending(path: "select-focus-states-light-dark@2x.png"))
        }
    }
}
