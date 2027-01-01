import AppKit
import SwiftUI
import ToolService
import Carbon.HIToolbox

extension SettingsInteractionRegression {
    private struct InlineChoice: View {
        @State private var value = 0

        var body: some View {
            SettingsChoice(selection: $value, options: [(0, "短"), (1, "较长的菜单选项")])
        }
    }

    static func anchoredSelect() async throws {
        for scale in [CGFloat(1), 2] {
            let bounds = SelectBounds(size: CGSize(width: 500, height: 720), topInset: 32, scale: scale)
            for x in [CGFloat(20), 380] {
                for y in [CGFloat(50), 360, 620] {
                    let trigger = CGRect(x: x, y: y, width: 100, height: 32)
                    let placed = SettingsMenuGeometry.resolveSelect(trigger: trigger, bounds: bounds, width: .inline(preferred: 220), height: 700)
                    let rect = placed.menuRect
                    precondition(bounds.rect.contains(rect) && placed.isScrollable && !rect.intersects(trigger))
                    precondition(placed.expandsUpward == (y >= 360))
                    precondition(x == 20 ? rect.minX == x : rect.maxX == trigger.maxX)
                    precondition(placed.expandsUpward ? rect.maxY == y - 6 : rect.minY == trigger.maxY + 6)
                }
            }
            for width in [CGFloat(144), 220, 260, 403.25] {
                let field = CGRect(x: 32.25, y: 640, width: width, height: 32)
                let menu = SettingsMenuGeometry.resolveSelect(trigger: field, bounds: bounds,
                    width: .field(minimum: 220), height: 180).menuRect
                precondition(menu.minX == field.minX && menu.width == max(width, 220) && menu.maxY == field.minY - 6)
            }
            let small = SelectBounds(size: CGSize(width: 170, height: 200), topInset: 0, scale: scale)
            let cramped = SettingsMenuGeometry.resolveSelect(trigger: CGRect(x: 48, y: 80, width: 80, height: 32),
                                                            bounds: small, width: .inline(preferred: 320), height: 410)
            precondition(cramped.menuRect.width == 146 && cramped.menuRect.height == 70 && cramped.isScrollable)
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: InlineChoice().padding(32).frame(width: 480, height: 320, alignment: .topTrailing))
        let picker = SettingsChoicePresenter.shared
        var frames: [UUID: [(Double, CGFloat)]] = [:]
        var removals: [UUID: [Double]] = [:]
        var angles: [Double] = []
        var trigger: SettingsChoiceAnchorView?
        func verifyTrigger() {
            guard let trigger else { return }
            precondition(!trigger.isHiddenOrHasHiddenAncestor && trigger.window === window)
            var view: NSView? = trigger
            while let current = view {
                precondition(current.alphaValue == 1 && (current.layer?.presentation()?.opacity ?? 1) == 1)
                view = current.superview
            }
        }
        SelectTransition.sampleAngle = { angles.append($0) }
        SelectTransition.sample = { id, alpha, offset in
            verifyTrigger()
            frames[id, default: []].append((alpha, offset))
        }
        SelectTransition.willUnmount = { id in
            verifyTrigger()
            removals[id, default: []].append(frames[id]?.last?.0 ?? -1)
        }
        defer {
            SelectTransition.sample = nil
            SelectTransition.sampleAngle = nil
            SelectTransition.willUnmount = nil
            window.close()
        }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await pause(100)
        let anchors = views(SettingsChoiceAnchorView.self, host)
        precondition(anchors.count == 1 && !NSApp.isActive && !window.isVisible)
        let choice = anchors[0]
        trigger = choice
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for step in ["long", "short", "outside", "toggle", "escape", "reopen"] {
            let oldWidth = choice.bounds.width
            choice.openMenu()
            try await pause(350)
            if step == "reopen" {
                let old = picker.activeOverlay!.model.id
                MenuMorphRegression.escape(window)
                try await pause(24)
                choice.openMenu()
                try await pause(350)
                precondition(picker.activeOverlay?.model.id != old && views(SettingsChoiceOverlay.self, host).count == 1)
            }
            guard let model = picker.activeOverlay?.model else { throw Failure("Missing anchored select") }
            let id = model.id, rect = model.placement.menuRect
            verifyTrigger()
            precondition(model.presentation == .anchoredSelect && !rect.intersects(model.triggerRect))
            precondition(rect.minY == model.triggerRect.maxY + 6 && rect.maxX == model.triggerRect.maxX)
            precondition(angles.last == 180 && frames[id]?.last?.0 == 1 && frames[id]?.last?.1 == 0)
            let intermediate: ((Double, CGFloat)) -> Bool = { $0.0 > 0 && $0.0 < 1 && $0.1 > -6 && $0.1 < 0 }
            if animated {
                precondition(frames[id]!.contains(where: intermediate) && angles.contains { $0 > 0 && $0 < 180 })
            }
            frames[id] = []
            switch step {
            case "short", "long": model.onSelect(step == "long" ? 1 : 0)
            case "outside": MenuMorphRegression.outside(window)
            case "toggle":
                let frame = choice.convert(choice.bounds, to: nil)
                let point = NSPoint(x: frame.midX, y: frame.midY)
                NSApp.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                precondition(model.isClosing || picker.activeOverlay == nil)
            default: MenuMorphRegression.escape(window)
            }
            try await wait("Select \(step) unmount") {
                host.layoutSubtreeIfNeeded()
                precondition(model.placement.menuRect == rect)
                return picker.activeOverlay == nil && !choice.isMenuOpen
            }
            try await pause(60)
            if animated {
                precondition(frames[id]!.contains(where: intermediate) && removals[id] == [0], "Select \(step) \(frames[id]!)")
            }
            verifyTrigger()
            precondition(!NSApp.isActive && !window.isVisible && angles.last == 0 && picker.activeOverlay == nil)
            if step == "short" || step == "long" {
                precondition(choice.selectedIndex == (step == "long" ? 1 : 0) && !choice.showsKeyboardFocusRing)
                precondition(step == "long" ? choice.bounds.width > oldWidth : choice.bounds.width < oldWidth)
            }
            print("PASS anchored Select \(step), gap=6 trigger=1 angle=180→0, removal=\(removals[id] ?? [])")
        }
    }

    static func windowRoomSelect(_ app: AppModel) async throws {
        let previousGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = previousGlass }
        let room = WindowRoom(name: "Design", items: [
            WindowRoomItem(bundleIdentifier: "com.stablyai.orca", applicationName: "Orca"),
            WindowRoomItem(bundleIdentifier: "com.google.Chrome", applicationName: "Google Chrome",
                           windowTitleHint: "Docs", placement: .preset(.rightHalf)),
            WindowRoomItem(bundleIdentifier: "com.figma.Desktop", applicationName: "Figma",
                           windowTitleHint: "Asky", placement: .preset(.topRightQuarter))
        ])
        for scheme in [ColorScheme.light, .dark] {
            for glass in [true, false] {
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                let form = WindowRoomCaptureForm(app: app, initial: room)
                let menu = form.windowMenu
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 708),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                var samples = [String: CGRect]()
                DSSettingsMeasurement.record = { samples[$0] = $1 }
                defer {
                    DSSettingsMeasurement.record = nil
                    menu.dismiss()
                    window.close()
                }
                let host = NSHostingView(rootView: WindowRoomEditorDialog(app: app, form: form, onSave: { _ in }, close: {})
                    .frame(width: 800, height: 708).background(SolidWindowPalette.settingsWindowBackground(scheme))
                    .environment(\.displayScale, 2).environment(\.colorScheme, scheme))
                // Match Settings: the form and overlay are siblings in an AppKit container.
                let root = window.contentView!
                root.wantsLayer = true
                host.frame = root.bounds
                root.addSubview(host)
                root.layoutSubtreeIfNeeded()
                try await pause(240)
                guard let anchor = menu.anchor.view, let before = anchor.resolveWindowPlacement()?.rect else {
                    throw Failure("Missing Window Room field")
                }
                anchor.openMenu()
                try await pause(400)
                let rect = menu.rect
                guard menu.expanded, window.firstResponder is NSTextView,
                      before == anchor.resolveWindowPlacement()?.rect, rect.minY == before.maxY + 6,
                      rect.minX == before.minX, rect.width == before.width, rect.maxX == before.maxX,
                      samples["listSearch"]?.width == rect.width, samples["listResults"]?.width == rect.width else {
                    throw Failure("Window Room trigger \(before), menu \(rect), header \(String(describing: samples["listSearch"]))")
                }
                let name = "window-room-select-\(scheme == .dark ? "dark" : "light")-\(glass ? "on" : "off")"
                if let path = ProcessInfo.processInfo.environment["ASKY_SELECT_IMAGES"] {
                    let image = try OffscreenWindowRenderer.capture(window)
                    try image.representation(using: .png, properties: [:])!.write(
                        to: URL(filePath: path).appending(path: name + "@2x.png"))
                }
                func key(_ code: UInt16) {
                    precondition(!window.isVisible && !NSApp.isActive)
                    MenuMorphRegression.key(code, in: window)
                }
                key(126)
                precondition(menu.highlighted == menu.items.first?.id)
                key(125)
                key(125)
                let revision = menu.revision
                key(125)
                precondition(menu.highlighted == menu.items.last?.id && menu.revision == revision)
                key(36)
                try await wait("Window Room selection") { SettingsListMenu.activeOverlay(in: window) == nil }
                precondition(form.selectedID == room.items.last?.id && anchor.showsKeyboardFocusRing)
                anchor.openMenu()
                try await pause(320)
                key(53)
                try await wait("Window Room Escape") { SettingsListMenu.activeOverlay(in: window) == nil }
                precondition(form.room == room && anchor.showsKeyboardFocusRing)
                print("PASS \(name) \(before) \(rect) Δx=0 Δwidth=0")
            }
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
            // Check delivery for the non-consumed menu and outside clicks below.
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
                let anchor = overlay.model.triggerRect
                guard rect.minY == anchor.maxY + 6, !rect.intersects(anchor),
                      overlay.model.menuRows == AgentMenuLayout.rows,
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
            try await click(NSPoint(x: frame().midX, y: frame().midY), button: "settings-choice-trigger")
            // AppKit does not promise an ordering between two local monitors.
            // Observe the production monitor's decision for this exact session.
            guard let opened = menu.activeOverlay?.model, opened.isExpanded else {
                throw Failure("Missing menu before second trigger click")
            }
            var consumed = false
            SelectTransition.sampleDismissal = { id, result in
                if opened.id == id { consumed = result }
            }
            defer { SelectTransition.sampleDismissal = nil }
            let point = NSPoint(x: frame().midX, y: frame().midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            SelectTransition.sampleDismissal = nil
            guard consumed else { throw Failure("Trigger click leaked through dismissal") }
            try await check(false, "second click")
            try await pause(80)
            guard menu.activeOverlay == nil else { throw Failure("Trigger reopened") }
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
            let candidates = [next.midX, next.minX + 3, next.maxX - 3].flatMap { x in
                [next.midY, next.minY + 3, next.maxY - 3].map { NSPoint(x: x, y: $0) }
            }
            guard let outside = candidates.first(where: { menu.activeOverlay?.containsWindowPoint($0) == false }) else {
                throw Failure("Swatch completely covered by menu")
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
