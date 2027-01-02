import AppKit
import Contracts
import LocalStore
import SwiftUI

/// Exercise real header hit testing without posting input or activating the app.
@main @MainActor
private enum WindowSnapRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try require(NSApp.activationPolicy() == .prohibited && Keychain().isIsolated, "isolation required")
                try checkDrag()
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    try checkGuideColors(scheme: appearance == .darkAqua ? .dark : .light)
                    for enabled in [true, false] {
                        try await checkHeaders(glass: enabled)
                    }
                }
                try require(Keychain.systemOperationCount == 0 && !NSApp.isActive, "unexpected Keychain access or activation")
                print("PASS: both appearances, Launcher right clicks, expanded home and footer parity, menu seams, 18/9 pt capsules, drag and snap (glass on/off), isActive=false, system Keychain operations=0")
                exit(0)
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
        NSApp.run()
    }

    static func require(_ condition: Bool, _ message: String, line: Int = #line) throws {
        guard condition else {
            throw NSError(domain: "WindowSnapRegression", code: line,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func checkDrag() throws {
        let screen = NSRect(x: -1600, y: -150, width: 1600, height: 1000)
        let size = NSSize(width: 800, height: 600)
        let target = WindowSnapPlacement.launcher.topLeft(in: screen, size: size)
        try require(target == NSPoint(x: -1200, y: 720), "launcher anchor on secondary display")
        try require(WindowSnapPlacement.settings.topLeft(in: screen, size: size) == NSPoint(x: -1200, y: 750),
                    "resized settings anchor")
        let frame = NSRect(x: target.x, y: target.y - size.height, width: size.width, height: size.height)
        var drag = WindowSnapDrag(start: .zero, frame: frame)
        func move(_ x: CGFloat, _ y: CGFloat) -> NSPoint? {
            drag.position(at: NSPoint(x: x, y: y), target: target)
        }
        try require(move(1, 1) == nil, "a click must not begin a drag")
        try require(move(5, 6) == target, "both axes snap")
        try require(move(12, -40) == NSPoint(x: target.x, y: target.y - 40), "slide vertically")
        try require(move(20, -40) == NSPoint(x: target.x + 20, y: target.y - 40), "free movement")
        try require(move(11, 3) == NSPoint(x: target.x + 11, y: target.y), "slide horizontally")
        try require(move(6, 0) == target, "re-enter snap zone")
        try require(move(0, 0) == target, "return to drag start")
        let guides = WindowSnapGuides(owner: LauncherPanel())
        try require(!guides.canBecomeKey && !guides.canBecomeMain && guides.ignoresMouseEvents && !guides.isVisible,
                    "guides must not take focus or intercept the drag")
    }

    static func checkGuideColors(scheme: ColorScheme) throws {
        let original = BrandTheme.shared.color
        defer { BrandTheme.shared.color = original }
        let lines = WindowSnapGuides.Lines(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        lines.anchor = NSRect(x: 20, y: 37, width: 40, height: 0)
        lines.setAligned(x: false, y: false, at: 0)
        func sample() throws -> (top: NSColor, side: NSColor) {
            guard let bitmap = lines.bitmapImageRepForCachingDisplay(in: lines.bounds) else {
                throw CocoaError(.coderValueNotFound)
            }
            lines.cacheDisplay(in: lines.bounds, to: bitmap)
            let scale = bitmap.pixelsWide / 80
            guard let top = bitmap.colorAt(x: 4 * scale, y: 40 * scale)?.usingColorSpace(.sRGB),
                  let side = bitmap.colorAt(x: 18 * scale, y: 76 * scale)?.usingColorSpace(.sRGB) else {
                throw CocoaError(.coderValueNotFound)
            }
            return (top, side)
        }
        func requireColor(_ color: NSColor, matches expected: NSColor, _ message: String) throws {
            try require(abs(color.redComponent - expected.redComponent) < 0.02 &&
                        abs(color.greenComponent - expected.greenComponent) < 0.02 &&
                        abs(color.blueComponent - expected.blueComponent) < 0.02, message)
        }
        let idle = try sample()
        try require(idle.top == idle.side && idle.top.alphaComponent > 0, "neutral guides before snapping")
        for (index, color) in [BrandColor.purple, .green].enumerated() {
            BrandTheme.shared.color = color
            let expected = NSColor(color.color(for: scheme)).usingColorSpace(.sRGB)!
            let start = TimeInterval(index) * 10 + 1

            // Top alignment flashes only the horizontal guide.
            lines.setAligned(x: false, y: true, at: start)
            let topFlashed = try sample()
            try requireColor(topFlashed.top, matches: expected, "top alignment flashes the horizontal guide")
            try require(topFlashed.side == idle.side, "top alignment leaves the vertical guides neutral")
            try require(lines.topFlashAlpha == 1 && lines.sideFlashAlpha == 0, "only the top flash is active")
            lines.advanceFlash(to: start + 0.15)
            let topFading = try sample()
            try require(lines.topFlashAlpha > 0 && lines.topFlashAlpha < 1, "top flash fades after snapping")
            try require(topFading.top != idle.top && topFading.side == idle.side, "fading top guide keeps the tint")
            lines.advanceFlash(to: start + 1)
            let topSettled = try sample()
            try require(lines.topFlashAlpha == 0 && topSettled.top == idle.top && topSettled.side == idle.side,
                        "top highlight goes out after one flash")
            lines.setAligned(x: false, y: true, at: start + 2)
            let topHeld = try sample()
            try require(topHeld.top == idle.top, "staying top-aligned does not re-flash")
            lines.setAligned(x: false, y: false, at: start + 3)

            // Horizontal alignment flashes both vertical guides together.
            lines.setAligned(x: true, y: false, at: start + 4)
            let sideFlashed = try sample()
            try requireColor(sideFlashed.side, matches: expected, "both vertical guides flash in the brand color")
            try require(sideFlashed.top == idle.top, "horizontal alignment leaves the top guide neutral")
            try require(lines.sideFlashAlpha == 1 && lines.topFlashAlpha == 0, "only the side flash is active")
            lines.advanceFlash(to: start + 4.15)
            let sideFading = try sample()
            try require(lines.sideFlashAlpha > 0 && lines.sideFlashAlpha < 1, "side flash fades after snapping")
            try require(sideFading.side != idle.side && sideFading.top == idle.top, "fading side guides keep the tint")
            lines.advanceFlash(to: start + 5)
            let sideSettled = try sample()
            try require(lines.sideFlashAlpha == 0 && sideSettled.top == idle.top && sideSettled.side == idle.side,
                        "side highlight goes out after one flash")
            lines.setAligned(x: true, y: false, at: start + 6)
            let sideHeld = try sample()
            try require(sideHeld.side == idle.side, "staying horizontally aligned does not re-flash")
            lines.setAligned(x: false, y: false, at: start + 7)

            // Snapping on both axes at once flashes all three guides.
            lines.setAligned(x: true, y: true, at: start + 8)
            let bothFlashed = try sample()
            try requireColor(bothFlashed.top, matches: expected, "both-axis snap flashes the horizontal guide")
            try requireColor(bothFlashed.side, matches: expected, "both-axis snap flashes the vertical guides")
            lines.advanceFlash(to: start + 9)
            let bothSettled = try sample()
            try require(lines.topFlashAlpha == 0 && lines.sideFlashAlpha == 0 &&
                        bothSettled.top == idle.top && bothSettled.side == idle.side,
                        "both highlights go out after one flash")
            lines.setAligned(x: false, y: false, at: start + 9)
        }
    }

    static func checkCapsule(scheme: ColorScheme) throws {
        let label = LauncherActionLabel(title: "更多", shortcut: "⌘ K")
        func render(_ view: some View) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme).environment(\.displayScale, 2))
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw CocoaError(.coderValueNotFound) }
            return NSBitmapImageRep(cgImage: image)
        }
        let image = try render(label)
        let title = try render(Text(label.localizedTitle).font(LauncherTypography.actionBarTitle))
        let side = image.pixelsWide
        let trailing = (0..<side).first { (image.colorAt(x: side - $0 - 1, y: 36)?.alphaComponent ?? 0) > 0.04 }
        try require(trailing == 18 && image.pixelsHigh == 72, "36 pt capsule with 9 pt trailing clearance")
        let leading = side - title.pixelsWide - (7 + 44 + 9) * 2
        try require(abs(leading - 36) <= 1, "18 pt leading clearance at 2x, measured \(leading) px")
    }

    static func checkSeam(_ panel: LauncherPanel, menu: CGRect) throws {
        let pixels = try OffscreenWindowRenderer.capture(panel)
        let divider = Int((panel.frame.height - menu.minY - LauncherActionsSearchFooter.totalHeight) * 2)
        // A clear band between titles and shortcuts, on either side of the hairline.
        let x = Int((menu.minX + 235) * 2)
        func luminance(_ dy: Int) throws -> CGFloat {
            var total: CGFloat = 0
            for dx in 0..<32 {
                guard let color = pixels.colorAt(x: x + dx, y: divider + dy)?.usingColorSpace(.sRGB),
                      color.alphaComponent > 0.5 else { throw CocoaError(.coderValueNotFound) }
                total += color.redComponent * 0.2126 + color.greenComponent * 0.7152 + color.blueComponent * 0.0722
            }
            return total / 32
        }
        // Native glass also refracts the underlying primary action further down the footer.
        let offsets = GlassScopeRegression.nativeControls ? [-12, -4, 4, 12] : [-12, -4, 4, 12, 28]
        let samples = try offsets.map(luminance)
        let minimum: CGFloat = NSApp.appearance?.name == .darkAqua ? 0.05 : 0.6
        try require(samples.allSatisfy { $0 > minimum }, "Black menu backing \(menu) \(samples)")
        let delta = samples.max()! - samples.min()!
        try require(delta <= 3 / 255, "Search footer discontinuity \(menu) \(samples)")
        print("Menu seam at \(menu.minX), luminance range=\(delta * 255)/255")
    }

    static func checkHeaders(glass: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        app.preferences.liquidGlass = glass
        try require(SurfaceCompatibility.state.liquidGlassEnabled == glass, "Glass preference")
        GlassScopeRegression.checkPolicy(glass: glass)
        try checkCapsule(scheme: NSApp.appearance?.name == .darkAqua ? .dark : .light)
        // Exercise the production feed, including the async application index.
        app.preferences.fileSearchEnabled = false
        let model = LauncherModel(app: app, chromeBookmarkAccessAllowed: false)
        model.prepareForPresentation()
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        let existing = Set(NSApp.windows)
        let launcher = LauncherController(model: model)
        defer { withExtendedLifetime(launcher) {} }
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && !existing.contains($0) }) as? LauncherPanel
        else { throw CocoaError(.coderValueNotFound) }
        var shellHeight: CGFloat = 0
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: presentation,
            clipboard: launcher.clipboard, onHeightChange: { _, height in shellHeight = height })
            .frame(maxHeight: .infinity, alignment: .top))
        // Match the controller's fixed canvas, clipped to the actual shell height.
        let container = NSView(frame: panel.contentLayoutRect)
        container.clipsToBounds = true
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: container.bounds.height - presentation.maxShellHeight,
                            width: container.bounds.width, height: presentation.maxShellHeight)
        host.autoresizingMask = [.width, .minYMargin]
        container.addSubview(host)
        panel.contentView = WindowSurface.glassContentView(container, cornerRadius: LauncherLayout.shellCornerRadius)

        func check(_ window: NSWindow, at x: CGFloat, belowTop y: CGFloat, drag: Bool = true,
                   editor: Bool = false) async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            guard let content = window.contentView else { throw CocoaError(.coderValueNotFound) }
            content.layoutSubtreeIfNeeded()
            let point = NSPoint(x: x, y: window.frame.height - y)
            let hit = content.superview?.hitTest(point)
            try require(hit != nil && (hit is WindowSnapDragArea.DragView) == drag,
                        "Expected drag=\(drag) at \(point), got \(String(describing: hit))")
            if editor {
                try require(hit is CompletionTextField || hit is NSTextView, "Search must retain text selection")
            }
            try require(!window.isVisible && !NSApp.isActive, "test must stay offscreen")
        }
        try await check(panel, at: 220, belowTop: 8)
        try await check(panel, at: 28, belowTop: 30)
        try await check(panel, at: 220, belowTop: 30, drag: false, editor: true)
        try simulateDrag(panel, placement: .launcher)
        func press(_ point: NSPoint) throws {
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            panel.sendEvent(event)
            try require(!panel.routingSecondaryClick && !panel.isVisible && !NSApp.isActive, "Secondary click leaked")
        }
        func logo() throws { try press(NSPoint(x: 28, y: panel.frame.height - 32)) }
        func settle() async throws {
            for _ in 0..<5 {
                panel.contentView?.superview?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        func targets(_ view: NSView) -> [LauncherSecondaryClick.Target] {
            if let target = view as? LauncherSecondaryClick.Target, target.enclosingScrollView != nil,
               !target.isHiddenOrHasHiddenAncestor, !target.visibleRect.isEmpty { return [target] }
            return view.subviews.flatMap(targets)
        }
        func checkCompactPreference() throws {
            let saved = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)
            try require(app.preferences.launcherWindowMode == .compact && saved?.launcherWindowMode == .compact,
                        "Logo must leave the compact preference intact in memory and on disk")
        }
        try require(shellHeight == 64 && model.results.isEmpty, "Compact shell expected")
        try logo()
        try require(model.isAppMenuPresented && model.isShowingDefaultExpandedResults && !model.results.isEmpty,
                    "Logo must open the menu with an immediate default feed")
        for _ in 0..<60 where !model.results.contains(where: { $0.source == .app }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await settle()
        try require(shellHeight == 480 && !presentation.hasExpanded, "Temporary full-height shell")
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: shellHeight))
        try await settle()
        let menuItems = LauncherAppMenuCatalog.items(actions: .standard(app: app))
        try require(model.appMenuFrame.size == CGSize(width: AppMenuWidth.preferred(for: menuItems), height: 280)
                    && model.appMenuFrame.minX == GlassWindowLayout.edgeInset, "Compact app menu and footer")
        try checkCompactPreference()
        let home = model.results
        let sections = model.defaultExpandedSectionOverrides
        let primary = model.primaryLauncherAction?.id
        let more = model.actionsMenuFrame
        let visibleRows = targets(host).count
        try require(home.first?.source == .app && home.contains { $0.target.kind == "search-command" }
                    && visibleRows > 1 && !sections.isEmpty, "Default apps and commands must render behind the menu")
        try require(primary != nil && more.maxX == panel.frame.width - GlassWindowLayout.edgeInset
                    && more.minY == GlassWindowLayout.edgeInset, "Both footer actions must be mounted at bottom right")
        let image = try OffscreenWindowRenderer.capture(panel)
        // Verify the primary and More labels actually paint above the bottom edge.
        for offset in [0, 110] {
            var samples = [CGFloat]()
            for x in 0..<90 {
                for dy in stride(from: -6, through: 6, by: 2) {
                    let color = image.colorAt(x: image.pixelsWide - (offset + x + 20) * 2,
                                              y: image.pixelsHigh - (26 + dy) * 2)
                    if let value = color?.usingColorSpace(.sRGB)?.brightnessComponent { samples.append(value) }
                }
            }
            try require((samples.max() ?? 0) - (samples.min() ?? 0) > 0.25, "Blank footer at offset \(offset)")
        }
        if WindowSurface.usesNativeGlass {
            if #available(macOS 26, *) { try require(panel.contentView is GlassSurfaceView, "Missing native backdrop") }
        } else {
            try require((panel.contentView as? LegacySurfaceContainerView)?.effectView.blendingMode == .behindWindow,
                        "Legacy window must retain its blur")
        }
        if !WindowSurface.usesNativeGlass { try checkSeam(panel, menu: model.appMenuFrame) }
        try GlassScopeRegression.capture("launcher-logo", panel, controls: host)
        if CommandLine.arguments.contains("--glass-scope"), glass {
            // Replacing the backdrop can dismiss the popover. Reopen it on the same host.
            let originalMenu = model.appMenuFrame
            for enabled in [false, true] {
                app.preferences.liquidGlass = enabled
                try await settle()
                if !model.isAppMenuPresented {
                    try logo()
                    try await settle()
                }
                try require(host.window === panel && model.isAppMenuPresented && model.appMenuFrame == originalMenu,
                            "Changing the backdrop unmounted the app menu")
                try require((panel.contentView is LegacySurfaceContainerView) == (!enabled || !GlassScopeRegression.nativeControls),
                            "Window backdrop did not follow the live preference")
                try GlassScopeRegression.capture("launcher-logo", panel, controls: host)
            }
        }
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53)!
        panel.sendEvent(escape)
        try await settle()
        try require(!model.isAppMenuPresented && shellHeight == 64 && model.results.isEmpty
                    && !model.isShowingDefaultExpandedResults, "Escape must restore compact search")
        try logo()
        try await settle()
        try require(model.isAppMenuPresented && model.results == home, "Repeated logo press restores home")
        launcher.endSearchSession(preservingState: true)
        model.prepareForPresentation()
        try await settle()
        try require(!model.isAppMenuPresented && shellHeight == 64 && model.results.isEmpty,
                    "Hiding with the menu open must not affect the next invocation")
        try checkCompactPreference()

        // Compare with the actual preset on the same warmed index and isolated store.
        app.preferences.launcherWindowMode = .expanded
        model.prepareForPresentation()
        try await settle()
        try require(shellHeight == 480 && presentation.hasExpanded && model.results == home
                    && model.defaultExpandedSectionOverrides == sections && targets(host).count == visibleRows
                    && model.primaryLauncherAction?.id == primary && model.actionsMenuFrame == more,
                    "Logo home must match the expanded preset rows, sections and footer")
        print("Home parity: \(home.count) results, \(visibleRows) visible rows, primary + More, persisted compact")
        app.preferences.launcherWindowMode = .compact
        try await settle()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        model.inputState.replaceRawQuery("orca", keywords: app.keywords, bookmarksEnabled: false)
        model.results = [
            SearchResult(source: .app, target: .init(kind: "app", identifier: "/Applications/Orca.app"),
                         title: "Orca", actions: [.open]),
            SearchResult(source: .file, target: .init(kind: "file", identifier: NSHomeDirectory() + "/orca"),
                         title: "orca", actions: [.open, .revealInFinder]),
            SearchResult(source: .askAI, target: .init(kind: "test", identifier: "orca"),
                         title: "AI", actions: [.askAI(prompt: "orca")])
        ]
        presentation.hasExpanded = true
        try await check(panel, at: 440, belowTop: 54)
        try await check(panel, at: 220, belowTop: 32, drag: false, editor: true)
        try await check(panel, at: 220, belowTop: 110, drag: false)
        try simulateDrag(panel, placement: .launcher)
        try GlassScopeRegression.capture("launcher", panel, controls: host)
        try logo()
        try await settle()
        try require(model.isAppMenuPresented && shellHeight == 480, "Expanded logo")
        // Dispatch locally to the popover monitor. Never post an event to WindowServer.
        NSApp.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 420, y: 410),
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)!)
        try await settle()
        try require(!model.isAppMenuPresented && shellHeight == 480, "Outside click preserves expanded results")
        let rows = targets(host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
        try require(rows.count == 3, "Expected three result targets, got \(rows)")
        for index in [1, 0, 2] {
            try press(NSPoint(x: rows[index].minX + 50, y: rows[index].midY))
            try require(model.selection == index, "Right click must select row \(index)")
            if index == 2 {
                try require(!model.isActionsMenuPresented, "No empty context menu")
                break
            }
            try require(model.actionMenuTarget == model.results[index] && model.isActionsMenuPresented,
                        "More must capture the newly selected result")
            let actions = model.filteredSecondaryActions.map(\.id)
            try await settle()
            if index == 0 {
                if !WindowSurface.usesNativeGlass { try checkSeam(panel, menu: model.actionsMenuFrame) }
                try GlassScopeRegression.capture("launcher-more", panel, controls: host)
            }
            panel.sendEvent(escape)
            try require(!model.isActionsMenuPresented && model.toggleActionsMenu() &&
                        model.filteredSecondaryActions.map(\.id) == actions, "Right click and Command-K must agree")
            model.closeActionsMenu()
            try await settle()
        }
        model.move(-1)
        try require(model.selection == 1, "Arrow navigation after secondary click")
        // A single Copy Link operation normally lives directly on the footer.
        // Switching rows while More is open must replace that payload without running it.
        let urls = ["https://example.org/bookmark", "https://example.org/tab"]
        model.results = [
            SearchResult(source: .bookmark, target: .init(kind: "bookmark", identifier: urls[0]),
                         title: "Bookmark", actions: [.open]),
            SearchResult(source: .chromeTab, target: .init(kind: "chromeTab", identifier: "1:2"),
                         title: "Tab", subtitle: urls[1], actions: [.switchTo])
        ]
        try await settle()
        let webRows = targets(host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
        try require(webRows.count == 2, "Bookmark and tab rows \(webRows) results=\(model.results.map(\.title))")
        for index in webRows.indices {
            let point = NSPoint(x: webRows[index].minX + 60, y: webRows[index].midY)
            try require(!(panel.contentView?.superview?.hitTest(point) is LauncherSecondaryClick.Target),
                        "Primary hit must pass through to SwiftUI")
            try press(point)
            try await settle()
            try require(model.selection == index && model.actionMenuTarget == model.results[index] &&
                        model.filteredSecondaryActions.contains { $0.kind == .result(.copy(urls[index])) },
                        "More must follow the clicked URL")
        }
        model.closeActionsMenu()
        model.filter = .calculatorHistory
        model.results = ["3+4", "6*7"].map {
            SearchResult(source: .calculator, target: .init(kind: "calculator-history", identifier: $0),
                         title: $0, actions: [.open])
        }
        model.selection = 0
        try await settle()
        let split = targets(host).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
        try require(split.count == 2 && split[1].width < 300, "Split result column")
        try press(NSPoint(x: split[1].midX, y: split[1].midY))
        try require(model.selection == 1 && model.actionMenuTarget == model.results[1] &&
                    model.filteredSecondaryActions.contains { $0.kind == .deleteCalculation }, "History actions")
        model.closeActionsMenu()
        model.filter = .all
        presentation.isClipboard = true
        try await check(panel, at: 220, belowTop: 8)
        try await check(panel, at: 28, belowTop: 30, drag: false)
        try await check(panel, at: panel.frame.width - 40, belowTop: 32, drag: false)
        try simulateDrag(panel, placement: .launcher)
        presentation.isClipboard = false
        model.editSnippet(nil)
        try await check(panel, at: 220, belowTop: 26)
        if CommandLine.arguments.contains("--glass-scope") {
            try await GlassScopeRegression.checkWorkspaces(app)
            return
        }
        if CommandLine.arguments.contains("--launcher-only") { return }
        let settings = SettingsWindow.make(app: app)
        try await check(settings, at: 90, belowTop: 27)
        try await check(settings, at: 440, belowTop: 27)
        try simulateDrag(settings, placement: .settings)
        let controller = AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation())
        controller.prewarmIfNeeded()
        guard let agent = controller.window else { throw CocoaError(.coderValueNotFound) }
        try await Task.sleep(for: .milliseconds(100))
        let owners = [settings, agent]
        for window in owners { try checkDisplays(window) }
        let ineligible = owners.filter { window in
            let behavior = window.collectionBehavior
            return !behavior.isSuperset(of: [.moveToActiveSpace, .canJoinAllApplications, .fullScreenAuxiliary]) ||
                !behavior.isDisjoint(with: [.primary, .fullScreenNone, .canJoinAllSpaces, .transient])
        }
        try require(ineligible.isEmpty,
                    "Cannot follow guides into another app’s full-screen Space: \(ineligible.map { type(of: $0) })")
    }

    /// Use an invisible carrier to move a titled window entirely outside the
    /// desktop. AppKit constrains an independent titled window back on screen.
    static func checkDisplays(_ window: NSWindow) throws {
        let desktop = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
        try require(!desktop.isNull && !window.isVisible && window.alphaValue == 1, "initial window")
        let carrier = NSWindow(contentRect: NSRect(x: desktop.minX - 100, y: 0, width: 2, height: 2),
                               styleMask: .borderless, backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        carrier.ignoresMouseEvents = true
        carrier.alphaValue = 0
        window.alphaValue = 0
        carrier.orderBack(nil)
        carrier.addChildWindow(window, ordered: .below)
        defer {
            if window.parent === carrier { carrier.removeChildWindow(window) }
            window.orderOut(nil)
            carrier.orderOut(nil)
        }
        let offset = desktop.minX - 9000
        let start = NSRect(origin: NSPoint(x: 320, y: 180), size: window.frame.size)
        func move(to origin: NSPoint) throws {
            carrier.setFrameOrigin(NSPoint(x: carrier.frame.minX + offset + origin.x - window.frame.minX,
                                           y: carrier.frame.minY + origin.y - window.frame.minY))
            try require(window.frame.maxX < desktop.minX - 100, "must remain outside every real screen")
        }
        try move(to: start.origin)
        window.alphaValue = 1
        let screens: [(NSRect, Int)] = [
            (NSRect(x: 0, y: 0, width: 1512, height: 982), 2),
            (NSRect(x: -1920, y: 0, width: 1920, height: 1080), 1),
            (NSRect(x: 1512, y: -200, width: 2560, height: 1440), 2),
        ]
        let lines = WindowSnapGuides.Lines()
        defer { lines.stopFlash() }
        var drag = WindowSnapDrag(start: .zero, frame: start)
        guard let frameLayer = window.contentView?.superview?.layer else { throw CocoaError(.coderValueNotFound) }
        let initialScale = frameLayer.contentsScale
        defer { frameLayer.contentsScale = initialScale }
        for (screen, scale) in screens {
            // WindowServer owns the read-only backingScaleFactor. Simulate the
            // transition on the frame layer and in the bitmap at the seam.
            if screen.minX != 0 {
                let seam = screen.minX < 0 ? screen.maxX : screen.minX
                try move(to: NSPoint(x: seam - start.width / 2, y: start.minY))
            }
            frameLayer.contentsScale = CGFloat(scale)
            if screen.minX != 0 { try checkPixels(window, scale: scale) }
            let anchor = WindowSnapPlacement.settings.topLeft(in: screen, size: start.size)
            var point = anchor
            if window is SettingsEditingWindow {
                let pointer = NSPoint(x: anchor.x - start.minX + 4, y: anchor.y - start.maxY - 4)
                guard let snapped = drag.position(at: pointer, target: anchor) else { throw CocoaError(.coderValueNotFound) }
                lines.setAligned(x: snapped.x == anchor.x, y: snapped.y == anchor.y)
                try require(lines.topFlashAlpha == 1 && lines.sideFlashAlpha == 1, "both guides flash")
                lines.setAligned(x: false, y: false)
                point = snapped
            }
            // AI uses performDrag; supply the resulting origin without driving the system mouse.
            try move(to: NSPoint(x: point.x, y: point.y - start.height))
            let landed = window.frame.offsetBy(dx: -offset, dy: 0)
            try require(screen.contains(landed) && landed.minX == anchor.x && landed.maxY == anchor.y,
                        "unexpected landing \(landed) on \(screen)")
            try checkPixels(window, scale: scale)
        }
        window.alphaValue = 0
        carrier.removeChildWindow(window)
        try require(window.frame.maxX < desktop.minX - 100, "detached offscreen")
        window.alphaValue = 1
        try require(window.isVisible && window.alphaValue == 1 && !window.hidesOnDeactivate &&
                    !window.isKeyWindow && !NSApp.isActive && window.level == .normal, "standalone owner after release")
        try checkPixels(window, scale: 2)
    }

    static func checkPixels(_ window: NSWindow, scale: Int) throws {
        guard let view = window.contentView?.superview else { throw CocoaError(.coderValueNotFound) }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try require(window.isVisible && window.alphaValue == 1 && !NSApp.isActive && !window.isKeyWindow,
                    "owner disappeared during drag")
        guard let layer = view.layer, layer.masksToBounds, !layer.bounds.isEmpty,
              layer.mask?.bounds.isEmpty != true, layer.bounds.size == window.frame.size,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale,
                                            pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)
        else { throw CocoaError(.coderValueNotFound) }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let alpha = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0
        try require(alpha > 0, "\(type(of: window)) transparent at \(scale)x")
    }

    /// AppKit ignores mouse events sent to unordered windows. Hit-test the installed
    /// header, then deliver the entire sequence to its original mouse-down target.
    static func simulateDrag(_ window: NSWindow, placement: WindowSnapPlacement) throws {
        guard let screen = NSScreen.main, let content = window.contentView else { throw CocoaError(.coderValueNotFound) }
        let anchor = placement.topLeft(in: screen.visibleFrame, size: window.frame.size)
        window.setFrameTopLeftPoint(anchor)
        let start = NSPoint(x: 440, y: window.frame.height - 12)
        guard let view = content.hitTest(start) as? WindowSnapDragArea.DragView else {
            throw CocoaError(.coderValueNotFound)
        }
        let origin = window.convertPoint(toScreen: start)
        func event(_ type: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat) -> NSEvent {
            let pointer = NSPoint(x: origin.x + dx, y: origin.y + dy)
            return NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: pointer),
                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, 0, 0))
        view.mouseDragged(with: event(.leftMouseDragged, 40, -32))
        try require(window.frame.minX == anchor.x + 40 && window.frame.maxY == anchor.y - 32, "free drag")
        view.mouseDragged(with: event(.leftMouseDragged, 7, -32))
        try require(window.frame.minX == anchor.x && window.frame.maxY == anchor.y - 32, "horizontal snap")
        view.mouseDragged(with: event(.leftMouseDragged, 13, -7))
        try require(window.frame.minX == anchor.x && window.frame.maxY == anchor.y, "hold X and snap Y")
        view.mouseDragged(with: event(.leftMouseDragged, 15, -15))
        try require(window.frame.minX == anchor.x + 15 && window.frame.maxY == anchor.y - 15, "release both axes")
        view.mouseDragged(with: event(.leftMouseDragged, 4, -4))
        view.mouseUp(with: event(.leftMouseUp, 4, -4))
        view.mouseDragged(with: event(.leftMouseDragged, 36, -36))
        try require(window.frame.minX == anchor.x && window.frame.maxY == anchor.y && !window.isVisible,
                    "snap back and end drag on mouse up")
    }
}
