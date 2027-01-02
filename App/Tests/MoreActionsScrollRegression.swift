import AppKit
import Contracts
import LocalStore
import SwiftUI
import ToolService

@main @MainActor
enum MoreActionsScrollRegression {
    static func main() async throws {
        precondition(NSApplication.shared.setActivationPolicy(.prohibited))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        if CommandLine.arguments.contains("--app-menu-widths") {
            try await checkLocalizedWidths(app)
            return
        }
        try await checkApplicationMenus(app)
        if CommandLine.arguments.contains("--app-menus-only") {
            try await checkOtherMenus(app)
            precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible) && Keychain.systemOperationCount == 0)
            return
        }
        checkEdgeProfiles()
        let wheelDelivery = await syntheticWheelDeliveryAvailable()
        print("synthetic wheel delivery=\(wheelDelivery)")
        for dark in [false, true] { try await checkFocus(app, dark: dark, wheelDelivery: wheelDelivery) }
        try await checkLazyMenus(wheelDelivery: wheelDelivery)
        try await checkPanelWheel(app, wheelDelivery: wheelDelivery)
        try await checkOtherMenus(app)
        try await checkSettingsMenu()
        for count in [6, 14, 5, 8, 15, 20] {
            try await check(app, count, wheelDelivery: wheelDelivery)
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("PASS More actions scroll, system Keychain operations=0")
    }

    static func checkEdgeProfiles() {
        for (compact, footer, span) in [(true, CGFloat(0), CGFloat(24)), (false, 0, 28),
                                        (false, 56, 56), (false, 152, 152), (false, 220, 220)] {
            var previous: CGFloat = 0
            for remaining: CGFloat in [80, 24, 18, 10, 5, 2, 1, 0] {
                let fade = ScrollEdgeFade(offset: 320 - remaining, viewport: 480, total: 800,
                                          footer: footer, compact: compact)
                let stops = fade.stops(height: 480)
                let top = stops.prefix(25).map { NSColor($0.color).alphaComponent }
                precondition(top.first == 0 && top.last == 1)
                precondition(zip(top, top.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 < 0.07 })
                if remaining <= 1 {
                    precondition(fade.bottom == 0 && !fade.blurSpec.isBottomActive)
                    precondition(NSColor(stops.last!.color).alphaComponent == 1)
                    continue
                }
                let lower = stops.suffix(25)
                let alpha = lower.map { NSColor($0.color).alphaComponent }
                precondition(fade.bottom == span && fade.blurSpec.bottomFadeHeight == span)
                precondition(lower.last!.location == 1 && alpha.first == 1)
                for (index, stop) in lower.enumerated() {
                    let distance = (1 - stop.location) * 480
                    precondition(abs(distance - span * CGFloat(24 - index) / 24) < 0.001)
                }
                precondition(zip(alpha, alpha.dropFirst()).allSatisfy { $0 > $1 && $0 - $1 < 0.07 })
                let edge = alpha.last!
                precondition(remaining >= 24 ? edge == 0 : edge > previous && edge < 1)
                previous = edge
            }
        }
    }

    /// A locked display session stops WindowServer from delivering synthetic scrollWheel events.
    /// Probe one control scroll view so unlocked runs still enforce every wheel assertion, while
    /// locked runs keep validating keyboard lookahead, edge blur clearing and passive hover.
    static func syntheticWheelDeliveryAvailable() async -> Bool {
        let panel = LauncherPanel()
        panel.setContentSize(CGSize(width: 160, height: 160))
        let host = NSHostingView(rootView: ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<60, id: \.self) { Text("row \($0)").frame(height: 24) }
            }
        }.frame(width: 160, height: 160))
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        guard let scroll = scrollView(in: host) else { return false }
        let clip = scroll.contentView
        let before = clip.bounds.minY
        for phase in [1, 2, 2, 2, 4] {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: phase == 4 ? 0 : -48, wheel2: 0, wheel3: 0) else { return false }
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
            guard let native = NSEvent(cgEvent: event) else { return false }
            scroll.scrollWheel(with: native)
            try? await Task.sleep(for: .milliseconds(20))
        }
        return clip.bounds.minY != before
    }

    @Observable @MainActor final class MentionState {
        var index = 0
        var revision = 0
    }

    struct MentionFixture: View {
        let options: [AgentCapabilityOption]
        @Bindable var state: MentionState
        var body: some View {
            ComposerCapabilityMentionMenu(options: options, selectedIndex: $state.index,
                                          scrollRevision: state.revision, onSelect: { _ in })
        }
    }

    /// The unordered window renders the production controls. No events are posted to the system.
    static func checkFocus(_ app: AppModel, dark: Bool, wheelDelivery: Bool) async throws {
        let options = AgentCapabilityCatalog.availableOptions(
            enabledSources: Set(AgentCapabilityCatalog.mentionOrder), webSearchEnabled: true, advisorReadsMessages: true)
        let state = MentionState()
        try await exercise("mention", MentionFixture(options: options, state: state), dark: dark, wheelDelivery: wheelDelivery,
            size: CGSize(width: AgentMenuLayout.width, height: ComposerCapabilityMentionMenu.height(for: options.count)),
            count: options.count, index: { state.index }) { delta in
            state.index += delta
            state.revision += 1
        }
        let items = options.enumerated().map { SettingsChoiceOption(id: $0.offset, title: $0.element.title) }
        let choice = SettingsChoiceOverlayModel(options: items, selectedIndex: 0,
            triggerRect: CGRect(x: 40, y: 30, width: 220, height: 32), containerSize: CGSize(width: 360, height: 320),
            topInset: 0, presentation: .anchoredSelect, searchable: true, onSelect: { _ in }, onRequestClose: {})
        choice.keyboardNavigationActive = true
        try await exercise("choice", SettingsChoiceMenuContent(model: choice), dark: dark, wheelDelivery: wheelDelivery,
            size: choice.placement.menuRect.size, count: items.count,
            index: { choice.keyboardNavigationActive ? choice.highlightedIndex : choice.lastHoveredID ?? -1 },
            move: choice.moveHighlight)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        model.results = [SearchResult(source: .keyword, target: TargetRef(kind: "test", identifier: "test"),
            title: "test", actions: [.open] + (0..<12).map { .copy("\($0)") }, score: 1)]
        precondition(model.toggleActionsMenu())
        let height = LauncherMorphingActions.menuHeight(for: model.filteredSecondaryActions, availableHeight: 460)
        let panel = LauncherPanel()
        defer { panel.close() }
        try await exercise("more", LauncherMorphingActions(model: model, menuHeight: height), dark: dark, wheelDelivery: wheelDelivery,
            size: CGSize(width: LauncherLayout.searchableActionsMenuWidth, height: height),
            count: model.filteredSecondaryActions.count, index: { model.actionSelection }) { delta in
            _ = model.handleActionKey(key(panel, down: delta > 0))
        }
    }

    static func checkLazyMenus(wheelDelivery: Bool) async throws {
        let items = (0..<42).map { SettingsChoiceOption(id: $0, title: "Item \($0)") }
        let trigger = CGRect(x: 40, y: 30, width: 220, height: 32)
        let size = CGSize(width: 360, height: 320)
        for searchable in [false, true] {
            let choice = SettingsChoiceOverlayModel(options: items, selectedIndex: 0, triggerRect: trigger,
                containerSize: size, topInset: 0, presentation: .anchoredSelect, searchable: searchable, onSelect: { _ in }, onRequestClose: {})
            choice.keyboardNavigationActive = true
            try await exercise("lazy-\(searchable)", SettingsChoiceMenuContent(model: choice), dark: false,
                wheelDelivery: wheelDelivery, size: choice.placement.menuRect.size, count: items.count,
                index: { choice.keyboardNavigationActive ? choice.highlightedIndex : choice.lastHoveredID ?? -1 },
                move: choice.moveHighlight)
        }
        let names = items.map(\.title)
        let menu = ModelPickerMenu(selected: names, preset: nil, apply: { _ in })
        menu.expanded = true
        menu.move(1)
        let picker = ModelPickerOverlay(menu: menu, triggerRect: trigger, containerSize: size,
                                        topInset: 0, load: { names })
        try await exercise("model", picker, dark: false, wheelDelivery: wheelDelivery, size: size, count: names.count,
                           index: { menu.highlighted.flatMap(names.firstIndex(of:)) ?? -1 }, move: menu.move)
    }

    static func exercise<V: View>(_ name: String, _ view: V, dark: Bool, wheelDelivery: Bool, size: CGSize,
                                  count: Int, index: () -> Int, move: (Int) -> Void) async throws {
        let panel = LauncherPanel()
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.setContentSize(size)
        let host = NSHostingView(rootView: view.environment(\.displayScale, 2).environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: size.width, height: size.height)
            .background(dark ? Color(white: 0.14) : Color(white: 0.985)))
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            precondition(!NSApp.isActive && !panel.isVisible)
        }
        try await settle()
        guard let scroll = scrollView(in: host), let doc = scroll.documentView else { fatalError("Missing menu") }
        let clip = scroll.contentView
        let limit = doc.bounds.height - clip.bounds.height
        precondition(limit > 0)
        func blur(_ view: NSView) -> ScrollEdgeBlurSpec? {
            if let edge = view as? ScrollEdgeBlurOverlay.EdgeBlurHostView { return edge.spec }
            return view.subviews.lazy.compactMap { blur($0) }.first
        }
        precondition(scroll.verticalScrollElasticity == .none)
        func assertEdge(bottom: Bool) {
            guard let spec = blur(host) else { fatalError("Missing opposite edge effect") }
            precondition(abs(clip.bounds.minY - (bottom ? limit : 0)) <= 1,
                         "\(name) edge bottom=\(bottom) y=\(clip.bounds.minY)/\(limit)")
            precondition(bottom ? spec.bottomMaxRadius == 0 && spec.bottomFadeHeight == 0 && spec.isTopActive
                                : spec.topMaxRadius == 0 && spec.topFadeEnd == 0 && spec.isBottomActive,
                         "\(name) edge bottom=\(bottom) y=\(clip.bounds.minY)/\(limit) \(spec)")
        }
        var minimumClearance = CGFloat.infinity
        func assertClear(_ expected: Int) {
            guard let row = trackingViews(doc).first(where: { $0.row?.index == expected }) else {
                fatalError("Missing \(name) row \(expected)")
            }
            let rect = row.convert(row.bounds, to: clip)
            let fade = ScrollEdgeFade(offset: clip.bounds.minY, viewport: clip.bounds.height,
                                      total: doc.bounds.height, compact: true)
            let top = rect.minY - clip.bounds.minY
            let bottom = clip.bounds.maxY - rect.maxY
            precondition(top + 0.5 >= fade.top && bottom + 0.5 >= fade.bottom,
                         "\(name) row \(expected) margins \(top)/\(bottom) fade \(fade.top)/\(fade.bottom)")
            if fade.top > 0 { minimumClearance = min(minimumClearance, top - fade.top) }
            if fade.bottom > 0 { minimumClearance = min(minimumClearance, bottom - fade.bottom) }
            precondition(row.trackingAreas.contains {
                $0.options.contains(.mouseMoved) && !$0.options.contains(.mouseEnteredAndExited)
            })
        }
        func capture(_ phase: String) async throws {
            let spec = blur(host) ?? ScrollEdgeBlurSpec()
            print("\(name) \(phase) row=\(index()) offset=\(clip.bounds.minY)/\(limit) viewport=\(clip.bounds.height) " +
                  "blur=\(spec.topMaxRadius)/\(spec.bottomMaxRadius) elasticity=\(scroll.verticalScrollElasticity.rawValue)")
            guard ["mention", "choice", "more"].contains(name),
                  let folder = ProcessInfo.processInfo.environment["ASKY_MENU_CAPTURES"] else { return }
            try await Task.sleep(for: .milliseconds(200))
            // Re-rasterize drawing layers at 2× even when the attached display is 1×.
            func redraw(_ layer: CALayer) {
                if String(describing: type(of: layer)) == "CGDrawingLayer", layer.contentsScale < 2 {
                    layer.contentsScale = 2
                    layer.setNeedsDisplay()
                    layer.displayIfNeeded()
                }
                layer.sublayers?.forEach { redraw($0) }
            }
            if let layer = host.layer { redraw(layer) }
            CATransaction.flush()
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            precondition(host.bounds.size == size, "host \(host.bounds.size) vs \(size)")
            host.cacheDisplay(in: host.bounds, to: rep)
            precondition(CGFloat(rep.pixelsHigh) == size.height * 2 && CGFloat(rep.pixelsWide) == size.width * 2)
            let file = "\(name)-\(dark ? "dark" : "light")-\(phase).png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: file))
        }
        for delta in [1, -1] {
            for step in 1..<count {
                move(delta)
                try await settle()
                let expected = delta == 1 ? step : count - 1 - step
                precondition(index() == expected)
                assertClear(expected)
                if delta == 1 && step == (name == "mention" ? 6 : 5) { try await capture("near") }
            }
            assertEdge(bottom: delta == 1)
            try await capture(delta == 1 ? "bottom" : "top")
        }
        var samples = 0
        let original = index()
        if wheelDelivery {
            for direction: Int32 in [-1, 1] {
                let steps = Int(limit / 48) + 4
                for step in 0...steps {
                    let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                        wheel1: step == steps ? 0 : 48 * direction, wheel2: 0, wheel3: 0)!
                    event.setIntegerValueField(.scrollWheelEventScrollPhase,
                                               value: step == 0 ? 1 : step == steps ? 4 : 2)
                    scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
                    try await Task.sleep(for: .milliseconds(10))
                    precondition(index() == original)
                    samples += 1
                }
                try await settle()
                assertEdge(bottom: direction < 0)
                precondition(index() == original)
            }
        } else {
            // A locked display session drops synthetic wheel events. Drive the clip view
            // directly so a resting pointer still may never steal the selection while rows
            // move underneath it, and both document edges still clear their blur band.
            for target in [limit, 0] {
                for _ in 0..<8 {
                    var destination = clip.bounds
                    destination.origin.y = target
                    clip.scroll(to: clip.constrainBoundsRect(destination).origin)
                    scroll.reflectScrolledClipView(clip)
                    try await Task.sleep(for: .milliseconds(10))
                    precondition(index() == original)
                    samples += 1
                }
                try await settle()
                assertEdge(bottom: target == limit)
                precondition(index() == original)
            }
        }
        let offset = clip.bounds.minY
        let second = trackingViews(doc).first { $0.row?.index == 1 }!
        let point = second.convert(NSPoint(x: second.bounds.midX, y: second.bounds.midY), to: nil)
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
        second.mouseMoved(with: event)
        try await settle()
        precondition(index() == 1 && clip.bounds.minY == offset)
        print("PASS \(name) steps=\(2 * (count - 1)) clearance=\(minimumClearance) wheel=\(wheelDelivery) samples=\(samples) selectionChanges=0")
    }

    static func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }

    static func scrollView(in view: NSView) -> NSScrollView? {
        scrollViews(in: view).first
    }

    static func trackingViews(_ view: NSView) -> [MoreActionPointer.TrackingView] {
        if let row = view as? MoreActionPointer.TrackingView { return [row] }
        return view.subviews.flatMap { trackingViews($0) }
    }

    /// Exercise the panel's routing before AppKit delivers the event to any scroll view.
    static func checkPanelWheel(_ app: AppModel, wheelDelivery: Bool) async throws {
        guard wheelDelivery else {
            print("SKIP panel wheel routing: synthetic wheel delivery unavailable")
            return
        }
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let windows = Set(NSApp.windows)
        let controller = LauncherController(model: model)
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && !windows.contains($0) }) as? LauncherPanel
        else { fatalError("Missing launcher panel") }
        defer { panel.contentView = nil; panel.close(); precondition(!controller.isVisible) }
        let form = QuicklinkForm(direct: false)
        form.template = "https://example.com/" + String(repeating: "item/", count: 400)
        model.activeForm = .quicklink(form)
        let presentation = LauncherPresentationState()
        // Keep the shorter Quicklink details scrollable alongside the pinned editor.
        presentation.maxShellHeight = 400
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: presentation.maxShellHeight))
        presentation.isPresented = true
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: presentation))
        host.sizingOptions = []
        panel.contentView = host
        func settle(_ milliseconds: Int = 600) async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(milliseconds))
            host.layoutSubtreeIfNeeded()
            precondition(!panel.isVisible && !NSApp.isActive)
        }
        func wheel(_ units: CGScrollEventUnit, at point: NSPoint, down: Bool, toEdge: Bool = false) async throws {
            let step: Int32 = toEdge ? 1200 : (units == .pixel ? 48 : 3)
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                             wheel1: down ? -step : step, wheel2: 0, wheel3: 0)!
            // Unposted CGEvents have no window. Encode the panel-local point directly.
            cg.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
            let event = NSEvent(cgEvent: cg)!
            precondition(event.locationInWindow == point && event.hasPreciseScrollingDeltas == (units == .pixel))
            panel.sendEvent(event)
            try await settle(160)
        }
        func checkMenu(_ name: String, _ menu: NSScrollView, at point: NSPoint, over underlying: [NSScrollView]) async throws {
            precondition(menu.convert(menu.bounds, to: nil).contains(point))
            func blur(in view: NSView) -> ScrollEdgeBlurOverlay.EdgeBlurHostView? {
                if let edge = view as? ScrollEdgeBlurOverlay.EdgeBlurHostView,
                   edge.convert(edge.bounds, to: nil).contains(point),
                   abs(edge.bounds.height - menu.contentSize.height) < 1 { return edge }
                return view.subviews.lazy.compactMap { blur(in: $0) }.first
            }
            let background = underlying.map { Trace($0.contentView) }
            defer { background.forEach { NotificationCenter.default.removeObserver($0) } }
            for units: CGScrollEventUnit in [.line, .pixel] {
                var offsets = [menu.contentView.bounds.minY]
                for down in [true, false] {
                    let before = menu.contentView.bounds.minY
                    try await wheel(units, at: point, down: down)
                    let after = menu.contentView.bounds.minY
                    offsets.append(after)
                    precondition((after - before) * (down ? 1 : -1) > 1, "\(name) stuck: \(offsets)")
                }
                print("\(name) wheel \(units == .line ? "line" : "pixel") \(offsets)")
            }
            for down in [true, false] {
                // Lazy rows can extend the document after the first large wheel event.
                for _ in 0..<2 {
                    try await wheel(.pixel, at: point, down: down, toEdge: true)
                }
                let limit = menu.documentView!.frame.height - menu.contentSize.height
                guard let spec = blur(in: host)?.spec else { fatalError("Missing menu blur") }
                precondition(abs(menu.contentView.bounds.minY - (down ? limit : 0)) <= 1)
                precondition(spec.isTopActive == down && spec.isBottomActive != down, "Menu edge blur: \(spec)")
                try await wheel(.line, at: point, down: down)
            }
            background.forEach { $0.changed() }
            precondition(background.allSatisfy { $0.origins.count == 1 }, "Wheel leaked: \(background.map(\.origins))")
            print("PASS \(name) line/pixel up/down, edge blur, background changes=0")
        }
        try await settle()
        guard panel.editingForm, let page = panel.editorDocumentProbe?.enclosingScrollView,
              let editor = form.editor?.enclosingScrollView else { fatalError("Missing pinned editor") }
        for scroll in [page, editor] {
            precondition(scroll.documentView!.frame.height > scroll.contentSize.height)
            scroll.contentView.scroll(to: .zero)
        }
        model.isAppMenuPresented = true
        try await settle()
        guard let menu = trackingViews(host).first?.enclosingScrollView else { fatalError("Missing app menu") }
        let point = NSPoint(x: model.appMenuFrame.midX, y: model.appMenuFrame.midY)
        precondition(editor.convert(editor.bounds, to: nil).contains(point))
        try await checkMenu("quicklink app menu", menu, at: point, over: [page, editor])
        let footer = NSPoint(x: point.x, y: model.appMenuFrame.minY + 16)
        let origins = [page, editor].map { $0.contentView.bounds.origin }
        try await wheel(.line, at: footer, down: true)
        precondition([page, editor].map { $0.contentView.bounds.origin } == origins, "Search footer leaked wheel")
        precondition(menu.contentView.bounds.minY > 1, "Footer wheel stuck at \(menu.contentView.bounds.minY)")
        model.closeAppMenu()
        try await settle()
        try await wheel(.line, at: point, down: true)
        precondition(editor.contentView.bounds.minY > 0 && page.contentView.bounds.minY == 0)
        let offset = editor.contentView.bounds.minY
        try await wheel(.pixel, at: NSPoint(x: host.bounds.width - 4, y: point.y), down: true)
        precondition(page.contentView.bounds.minY > 0 && editor.contentView.bounds.minY == offset)
        print("PASS search footer, editor and page restored after close")

        // The name field's compact icon picker precedes the full-width application picker.
        func applicationAnchor(_ view: NSView) -> SettingsChoiceAnchorView? {
            if let anchor = view as? SettingsChoiceAnchorView, anchor.canFocus,
               anchor.bounds.width >= SettingsChoiceLayout.searchableMinMenuWidth { return anchor }
            return view.subviews.lazy.compactMap { applicationAnchor($0) }.first
        }
        let picker = SettingsChoicePresenter.shared
        guard let anchor = applicationAnchor(host) else { fatalError("Missing quicklink application picker") }
        for searchable in [true, false] {
            var expanded = false
            picker.present(from: anchor, presentation: .anchoredSelect, fullWidth: true, options: (0..<24).map { SettingsChoiceOption(id: $0, title: "Option \($0)") },
                           selectedIndex: 0, onExpansionChanged: { expanded = $0 }, searchable: searchable,
                           onSelect: { _ in }, onOpenChanged: { _ in })
            try await settle()
            guard expanded, let overlay = picker.activeOverlay, let list = scrollView(in: overlay) else { fatalError("Missing select list") }
            let placement = overlay.model.placement
            let trigger = overlay.model.triggerRect
            precondition(placement.menuRect.width == trigger.width && placement.menuRect.minX == trigger.minX
                         && !placement.menuRect.intersects(trigger), "Select \(trigger) → \(placement.menuRect)")
            let rect = list.convert(list.bounds, to: nil)
            try await checkMenu("select searchable=\(searchable)", list, at: NSPoint(x: rect.midX, y: rect.midY), over: [page, editor])
            picker.dismiss(animated: false)
            precondition(!expanded)
        }

        for preset in [QuickAction.Preset.summarize, .translate] {
            let action = QuickActionForm(app.preferences.quickActions.actions.first { $0.preset == preset }!)
            action.draft.prompt = form.template
            model.activeForm = .quickAction(action)
            try await settle()
            let underlying = scrollViews(in: host)
            precondition(!underlying.isEmpty)
            model.isAppMenuPresented = true
            try await settle()
            guard let menu = trackingViews(host).first?.enclosingScrollView else { fatalError("Missing AI action menu") }
            try await checkMenu("AI \(preset)", menu, at: point, over: underlying)
            model.closeAppMenu()
        }

        model.activeForm = nil
        model.inputState.replaceRawQuery("test", keywords: app.keywords)
        model.results = (0..<20).map { index in
            SearchResult(source: .keyword, target: TargetRef(kind: "test", identifier: "\(index)"),
                         title: "test \(index)", actions: [.open] + (0..<12).map { .copy("\($0)") }, score: 1)
        }
        presentation.hasExpanded = true
        try await settle()
        guard let results = scrollView(in: host) else { fatalError("Missing results") }
        precondition(model.toggleActionsMenu())
        try await settle()
        guard let more = trackingViews(host).first?.enclosingScrollView else { fatalError("Missing More menu") }
        try await checkMenu("More", more, at: NSPoint(x: model.actionsMenuFrame.midX, y: model.actionsMenuFrame.midY), over: [results])
        model.actionSearchQuery = "no-such-operation"
        try await settle()
        precondition(model.filteredSecondaryActions.isEmpty)
        let before = results.contentView.bounds.origin
        try await wheel(.line, at: NSPoint(x: model.actionsMenuFrame.midX, y: model.actionsMenuFrame.midY), down: true)
        precondition(results.contentView.bounds.origin == before)
        model.closeActionsMenu()
    }

    static func key(_ panel: NSWindow, down: Bool, repeated: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeated,
            keyCode: down ? 125 : 126)!
    }

    static func checkSettingsMenu() async throws {
        let panel = LauncherPanel()
        let size = CGSize(width: 540, height: 460)
        panel.setContentSize(size)
        defer { panel.contentView = nil; panel.close() }
        let items = (0..<14).map { index in
            SettingsMoreMenuEntry(id: index, kind: index == 3 ? .divider :
                .action(title: String(index), disabled: index == 4, handler: {}))
        }
        let menu = SettingsMoreMenuOverlayModel(entries: items,
            triggerRect: CGRect(x: 490, y: 410, width: 28, height: 28), containerSize: size,
            topInset: 0, onInvoke: { _ in }, onRequestClose: {})
        menu.isExpanded = true
        let overlay = SettingsMoreMenuOverlay(model: menu)
        panel.contentView = overlay
        overlay.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let rect = menu.placement.menuRect
        precondition(rect.width == AgentMenuLayout.width && rect.height == SettingsChoiceLayout.maxMenuHeight)
        guard let scroll = scrollView(in: overlay), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        precondition(document.frame.height > rect.height && scroll.verticalScrollElasticity == .none)
        for delta in [1, -1] {
            for _ in items {
                menu.moveHighlight(delta: delta)
                precondition(menu.highlightedID != 3 && menu.highlightedID != 4)
            }
            try await Task.sleep(for: .milliseconds(180))
            let offset = scroll.contentView.bounds.minY
            let navigation = menu.navigation
            precondition(abs(offset - (delta == 1 ? document.frame.height - rect.height : 0)) <= 1)
            for _ in 0..<5 { menu.moveHighlight(delta: delta) }
            try await Task.sleep(for: .milliseconds(100))
            precondition(menu.highlightedID == (delta == 1 ? 13 : 0) && menu.navigation == navigation)
            precondition(scroll.contentView.bounds.minY == offset && !panel.isVisible && !NSApp.isActive)
        }
        print("PASS Settings More scroll, disabled rows and dividers skipped, stable at both edges")
    }

    /// Run in a fresh process per language so both Bundle and SwiftUI use the target locale.
    static func checkLocalizedWidths(_ app: AppModel) async throws {
        let language = ProcessInfo.processInfo.environment["ASKY_MENU_LANGUAGE"]!
        precondition(Bundle.main.preferredLocalizations.first == language)
        let actions = LauncherAppMenuActions.standard(app: app)
        let shared = LauncherAppMenuCatalog.items(actions: actions)
        let chat = AgentView(model: AgentModel(app: app)).headerMenuItems
        let notes = app.notepadModel
        let local = notes.windowMenuItems
        precondition(shared.count == 9 && chat.count == 4 && local.count == 11)
        let compact = AppMenuWidth.compact
        let toolbarStart = NotepadWindowController.defaultSize.width - NotepadLayout.headerControlInset - NotepadLayout.actionsWidth
        precondition(toolbarStart - (NotepadLayout.headerControlInset + compact) >= 8)
        precondition(compact == 256 && AppMenuWidth.shortcutGap >= 16 && LauncherLayout.searchableActionsMenuWidth == 350)
        let widths = [shared, chat + shared, local + shared].map { AppMenuWidth.preferred(for: $0) }
        if ["zh-Hans", "zh-Hant", "en", "ja", "ko"].contains(language) {
            precondition(widths.allSatisfy { $0 == compact }, "Uneven menus in \(language): \(widths)")
        }
        for item in shared + chat + local {
            let width = item.id.hasPrefix("note-") ? widths[2] : (item.group == .window ? widths[1] : widths[0])
            let row = NSHostingView(rootView: ActionMenuRows {
                MoreActionRowLabel(icon: item.icon, title: item.title, shortcut: item.shortcut,
                                   minimumGap: item.shortcut?.isEmpty == false ? 16 : 0)
            }.fixedSize())
            let intrinsic = row.fittingSize.width
            let measured = AppMenuWidth.naturalWidth(of: item)
            print("ROW\t\(language)\t\(item.id)\t\(measured)\t\(intrinsic)\t\(item.shortcut ?? "")\t\(item.title)")
            precondition(intrinsic > 56 && intrinsic <= width && measured <= width && width <= 324,
                         "\(language) \(item.title) needs \(intrinsic) in \(width)")
        }

        // The longest row disappears when searching. The actual viewport must keep its full width.
        let panel = LauncherPanel()
        panel.setContentSize(CGSize(width: 340, height: 320))
        notes.openActions()
        let host = NSHostingView(rootView: NotepadView(model: notes, deleteNote: { _ in }, app: app))
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        for query in ["", "community", ""] {
            notes.actionFocus.query = query
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let rows = trackingViews(host).filter { $0.targetID?.base is MoreActionsRowID }
            let actual = rows.first.map { $0.bounds.width + 2 * SettingsChoiceLayout.menuPadding }
            precondition(rows.count == (query.isEmpty ? 20 : 3) && actual == widths[2],
                         "\(language) query \(query) rows \(rows.count) width \(String(describing: actual))")
        }
        precondition(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS \(language) Launcher/AI/Notepad \(widths) isActive=false Keychain.systemOperationCount=0")
    }

    static func checkApplicationMenus(_ app: AppModel) async throws {
        let chat = AgentView(model: AgentModel(app: app), showingAppMenu: true)
        let notes = app.notepadModel
        let blank = notes.windowMenuItems
        let focus = LauncherAppMenuFocus()
        let panel = LauncherPanel()
        defer { panel.close() }
        func press(_ code: UInt16, shift: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        for code: UInt16 in [36, 76, 53, 125, 126, 48] {
            let event = press(code)
            precondition(LauncherAppMenuFocus.keyAction(event, composing: true) == .edit)
            let expected: LauncherAppMenuFocus.KeyAction = code == 53 ? .cancel : ([36, 76].contains(code) ? .activate : .move)
            precondition(LauncherAppMenuFocus.keyAction(event, composing: false) == expected)
        }
        for (event, expected) in [(press(48), 4), (press(48, shift: true), 0), (press(125), 4), (press(126), 0)] {
            focus.moveFocus(event, items: blank)
            precondition(focus.selectedIndex == expected)
        }
        let actions = LauncherAppMenuActions.standard(app: app)
        let shared = LauncherAppMenuCatalog.items(actions: actions)
        let ai = chat.headerMenuItems
        let search = LauncherAppMenuCatalog.filteredItems(query: "model provider", actions: actions, windowItems: ai)
        precondition(search.map(\.id) == ["model"])
        precondition(ActionMenuSearch("moxing peizhi").matches("模型配置"))
        precondition(LauncherAppMenuCatalog.filteredItems(query: "⇧⌘C", actions: actions,
                                                         windowItems: blank).map(\.id) == ["note-copyMarkdown"])
        notes.userDidEditText("# 阅读清单\n\n设计心理学\n看不见的城市")
        defer { notes.closePicker(restoreFocus: false) }
        let launcher = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        for dark in [false, true] {
            try await checkHost("ai", chat, dark: dark, size: CGSize(width: 560, height: 680), count: 13,
                                width: AppMenuWidth.preferred(for: ai + shared))
            notes.openActions()
            try await checkHost("notepad", NotepadView(model: notes, deleteNote: { _ in }, app: app),
                                dark: dark, size: NotepadWindowController.defaultSize, count: 20,
                                width: AppMenuWidth.preferred(for: notes.windowMenuItems + shared))
            launcher.isAppMenuPresented = true
            try await checkHost("launcher", LauncherView(model: launcher, presentation: presentation),
                                dark: dark, size: CGSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight),
                                count: 9, width: AppMenuWidth.preferred(for: shared))
        }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS application menus 13/20/9, IME, disabled navigation, search, isActive=false, Keychain.systemOperationCount=0")
    }

    static func checkHost<V: View>(_ name: String, _ view: V, dark: Bool, size: CGSize, count: Int,
                                    width: CGFloat) async throws {
        let panel = LauncherPanel()
        panel.setContentSize(size)
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(\.displayScale, 2).environment(\.colorScheme, dark ? .dark : .light)
            .background(dark ? Color(white: 0.14) : Color(white: 0.985)))
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(450))
        host.layoutSubtreeIfNeeded()
        let rows = trackingViews(host).filter { $0.targetID?.base is MoreActionsRowID }
        precondition(rows.count == count, "\(name) rows \(rows.count) expected \(count)")
        guard let scroll = rows.first?.enclosingScrollView, let document = scroll.documentView,
              let last = rows.first(where: { $0.row?.index == count - 1 }) else { throw CocoaError(.coderValueNotFound) }
        let rect = scroll.convert(scroll.bounds, to: host)
        let top = host.isFlipped ? rect.minY : size.height - rect.maxY
        precondition(abs(rect.minX - 8) <= 1 && abs(rect.width - width) <= 1 &&
                     abs(top - (name == "launcher" ? size.height - 288 : 8)) <= 1 &&
                     abs(rect.height + LauncherActionsSearchFooter.totalHeight - 280) <= 1, "\(name) list \(rect)")
        func fields(_ root: NSView) -> [NSTextField] {
            if let field = root as? NSTextField { return [field] }
            return root.subviews.flatMap { fields($0) }
        }
        guard let field = fields(host).first(where: { $0.placeholderString == L10n.text("搜索操作…", table: .launcher) })
        else { throw CocoaError(.coderValueNotFound) }
        let footer = field.convert(field.bounds, to: host)
        let center = host.isFlipped ? footer.midY : size.height - footer.midY
        precondition(abs(center - (top + 280 - SettingsSearchField.menuHeight / 2)) <= 1)
        func capture(_ phase: String) async throws {
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            precondition(!NSApp.isActive && !panel.isVisible && Keychain.systemOperationCount == 0)
            guard let directory = ProcessInfo.processInfo.environment["ASKY_APP_MENU_CAPTURES"] else { return }
            let rep = try OffscreenWindowRenderer.capture(panel, surface: host)
            precondition(rep.pixelsWide == Int(size.width * 2) && rep.pixelsHigh == Int(size.height * 2))
            let file = "\(name)-\(dark ? "dark" : "light")-\(phase)@2x.png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: directory).appending(path: file))
        }
        func scrollTo(_ offset: CGFloat) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        precondition(scroll.documentVisibleRect.minY <= 1)
        try await capture("open")
        let end = document.bounds.height - scroll.contentSize.height
        if count > 9 {
            scrollTo(document.bounds.height - 385 - 28)
            try await capture("shared")
        }
        scrollTo(end)
        try await capture("end")
        precondition(last.visibleRect.height >= last.bounds.height - 1 && abs(scroll.documentVisibleRect.minY - end) <= 1)
        precondition(field.convert(field.bounds, to: host) == footer, "Search footer moved during scrolling")
    }

    static func checkOtherMenus(_ app: AppModel) async throws {
        let type = LauncherTypeMenu<LauncherFileType>()
        let choices = LauncherFileType.allCases
        type.open(choices, selected: .all)
        let panel = LauncherPanel()
        defer { panel.close() }
        for down in [true, false] {
            for _ in 1..<choices.count { _ = type.handleKey(key(panel, down: down), apply: { _ in }) }
            let revision = type.scrollRevision
            for i in 0..<5 {
                precondition(type.handleKey(key(panel, down: down, repeated: i > 0), apply: { _ in }))
                precondition(type.highlighted == (down ? choices.last : choices.first) && type.scrollRevision == revision)
            }
        }
        print("PASS file types edgeKeys=10 selection/revisionChanges=0")
        let focus = LauncherAppMenuFocus()
        let items = LauncherAppMenuCatalog.items(actions: .standard(app: app))
        let menu = LauncherMorphingAppMenu(isPresented: .constant(true),
            items: items, menuWidth: AppMenuWidth.preferred(for: items), menuHeight: 280, listHeight: LauncherAppMenuCatalog.listHeight(for: items),
            onWillOpen: {}, focus: focus)
        try await checkEdges("app", menu, items.count, { (focus.selectedIndex, focus.actionNavigation.revision) }) {
            focus.moveFocus($0, items: items)
        }
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        clipboard.items = [ClipboardItem(kind: .text, text: "#112233", byteSize: 7, contentHash: "menu")]
        clipboard.toggleActionsMenu()
        let shell = ClipboardShellContentView(controller: clipboard, automaticallyFocus: false)
        try await checkEdges("clipboard", shell, clipboard.actionKinds.count,
                             { (clipboard.actionSelection, clipboard.actionNavigation.revision) }) {
            precondition(clipboard.handleActionKey($0))
        }
        for origin in [PreviewChromeState.Origin.launcher, .chat] {
            let preview = PreviewChromeState(origin: origin)
            preview.file = .image(URL(filePath: "/tmp/actions.png"))
            preview.zoom.isActive = true
            preview.canCopy = true
            preview.toggleMenu()
            let view = Color.clear.overlay(alignment: .bottom) { PreviewActionBar(state: preview, perform: { _ in }) }
            try await checkEdges("preview-\(origin)", view, preview.filteredMenuActions.count,
                                 { (preview.selection, preview.actionNavigation.revision) }) {
                precondition(preview.handleMenuKey($0, perform: { _ in }))
            }
        }
    }

    static func checkEdges<V: View>(_ name: String, _ view: V, _ count: Int,
                                    _ state: () -> (Int, Int), send: (NSEvent) -> Void) async throws {
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let rows = trackingViews(host)
        precondition(count > 1 && rows.count == count && state().0 == 0, "\(name) rows \(rows.count)/\(count)")
        let scroll = rows.first?.enclosingScrollView
        for down in [true, false] {
            let target = down ? count - 1 : 0
            for _ in 1..<count { send(key(panel, down: down)) }
            try await Task.sleep(for: .milliseconds(100))
            let revision = state().1
            let trace = scroll.map { Trace($0.contentView) }
            defer { if let trace { NotificationCenter.default.removeObserver(trace) } }
            if let scroll, let document = scroll.documentView {
                let expected = down ? document.frame.height - scroll.contentSize.height : 0
                precondition(abs(scroll.contentView.bounds.minY - expected) <= 1, "\(name) edge offset")
            }
            for i in 0..<5 {
                send(key(panel, down: down, repeated: i > 0))
                try await Task.sleep(for: .milliseconds(16))
                host.layoutSubtreeIfNeeded()
                trace?.changed()
                precondition(state() == (target, revision) && (trace?.origins.count ?? 1) == 1, "\(name) repeated arrow")
                precondition(!panel.isVisible && !NSApp.isActive)
            }
        }
        print("PASS \(name) rows=\(count) scroll=\(scroll != nil) edgeKeys=10 selection/revision/originChanges=0")
    }

    static func check(_ app: AppModel, _ count: Int, wheelDelivery: Bool) async throws {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        model.results = [SearchResult(source: .keyword, target: TargetRef(kind: "test", identifier: "test"),
            title: "test", actions: [.open] + (0..<count).map { .copy("\($0)") }, score: 1)]
        precondition(model.toggleActionsMenu())
        let actions = model.filteredSecondaryActions
        precondition(actions.count == count, "\(actions.map(\.title))")
        let ids = LauncherActionsMenu.rows(actions).map(\.id)
        precondition(ids == LauncherActionsMenu.rows(model.filteredSecondaryActions).map(\.id))
        precondition(Set(LauncherActionsMenu.rows(actions + actions).map(\.id)).count == count * 2)
        let height = LauncherMorphingActions.menuHeight(for: actions, availableHeight: 460)
        let panel = LauncherPanel()
        panel.setContentSize(NSSize(width: LauncherLayout.searchableActionsMenuWidth, height: height))
        let host = NSHostingView(rootView: LauncherMorphingActions(model: model, menuHeight: height))
        panel.contentView = host
        panel.onActionKey = model.handleActionKey
        defer { panel.contentView = nil; panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        if count == 5 {
            precondition(scrollView(in: host) == nil)
            for down in [true, false] {
                for _ in 1..<count { panel.sendEvent(key(panel, down: down)) }
                let revision = model.actionNavigation.revision
                for i in 0..<5 {
                    panel.sendEvent(key(panel, down: down, repeated: i > 0))
                    precondition(model.actionSelection == (down ? count - 1 : 0) && model.actionNavigation.revision == revision)
                }
            }
            print("PASS 5 rows fit without scrolling edgeKeys=10 edgeChanges=0")
            return
        }
        guard let scroll = scrollView(in: host), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        let clip = scroll.contentView
        let viewport = clip.bounds.height
        let total = document.frame.height
        let limit = total - viewport
        // Six copy actions form one group, with no section divider.
        precondition(limit > 0 && (count != 6 || abs(limit - 12.5) <= 1), "Unexpected scroll range: \(limit)")
        precondition(scroll.verticalScrollElasticity == .none)
        let trace = Trace(clip)
        defer { NotificationCenter.default.removeObserver(trace) }

        func frame() async throws {
            try await Task.sleep(for: .nanoseconds(8_333_333))
            host.layoutSubtreeIfNeeded()
            precondition(!panel.isVisible && !NSApp.isActive)
            precondition(scroll.documentView === document && scroll.window === panel)
            precondition(clip.bounds.height == viewport && document.frame.height == total)
            trace.sample(model)
        }
        func stationary(_ frames: Int) async throws {
            let changes = trace.origins.count
            let state = trace.states.count
            for _ in 0..<frames { try await frame() }
            precondition(trace.origins.count == changes, "idle offset changed: \(trace.origins)")
            precondition(trace.states.count == state, "idle state changed: \(trace.states)")
        }
        func hoverPartialRow(_ index: Int) async throws {
            let target = trackingViews(document).first { $0.row?.index == index }!
            let visible = target.convert(target.bounds, to: clip).intersection(clip.bounds)
            precondition(visible.height > 0 && visible.height < target.bounds.height, "expected clipped row \(index): \(visible)")
            let point = clip.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            let changes = trace.origins.count
            let revision = model.actionNavigation.revision
            precondition(model.actionSelection != index)
            // Unordered windows receive no WindowServer tracking. Dispatch only to
            // the registered owner at the actual visible portion of this row.
            let area = target.trackingAreas.first { $0.options.contains(.mouseMoved) }!
            (area.owner as! NSView).mouseMoved(with: event)
            precondition(model.actionSelection == index, "pointer did not select \(index)")
            trace.sample(model)
            try await stationary(40)
            precondition(trace.origins.count == changes && model.actionNavigation.revision == revision)
        }
        func wheel(_ delta: Int32, phase: Int64 = 0, momentum: Int64 = 0) async throws {
            let precise = phase != 0 || momentum != 0
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                             wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            let event = NSEvent(cgEvent: cg)!
            precondition(event.hasPreciseScrollingDeltas == precise)
            if phase != 0 { precondition(event.phase == (phase == 1 ? .began : phase == 2 ? .changed : .ended)) }
            if momentum != 0 { precondition(event.momentumPhase == (momentum == 1 ? .began : momentum == 2 ? .changed : .ended)) }
            scroll.scrollWheel(with: event)
            try await frame()
        }
        func swipe(down: Bool) async throws {
            let start = trace.origins.count - 1
            let states = trace.states.count
            if down {
                try await wheel(-8, phase: 1)
                for _ in 0..<Int(limit / 8) + 10 { try await wheel(-8, phase: 2) }
                try await wheel(0, phase: 4)
                try await wheel(-16, momentum: 1)
                for _ in 0..<Int(limit / 16) + 4 { try await wheel(-16, momentum: 2) }
                try await wheel(0, momentum: 3)
            } else {
                for _ in 0..<Int(limit / 20) + 6 { try await wheel(3) }
            }
            try await stationary(40)
            let changes = trace.origins[start...]
            precondition(changes.count > 1 && changes.last == (down ? limit : 0), "incomplete scroll: \(changes)")
            precondition(zip(changes, changes.dropFirst()).allSatisfy { down ? $0 < $1 : $0 > $1 },
                         "nonmonotonic scroll: \(changes)")
            precondition(trace.states.count == states, "wheel changed selection")
        }
        /// Locked display sessions drop synthetic wheel events, so drive the clip view directly.
        func programmaticSwipe(down: Bool) async throws {
            let start = trace.origins.count - 1
            let states = trace.states.count
            for _ in 0..<Int(limit / 8) + 10 {
                var destination = clip.bounds
                destination.origin.y = clip.bounds.minY + (down ? 8 : -8)
                clip.scroll(to: clip.constrainBoundsRect(destination).origin)
                scroll.reflectScrolledClipView(clip)
                try await frame()
            }
            try await stationary(40)
            let changes = trace.origins[start...]
            precondition(changes.count > 1 && changes.last == (down ? limit : 0), "incomplete scroll: \(changes)")
            precondition(zip(changes, changes.dropFirst()).allSatisfy { down ? $0 < $1 : $0 > $1 },
                         "nonmonotonic scroll: \(changes)")
            precondition(trace.states.count == states, "scroll changed selection")
        }
        func arrow(down: Bool) async throws {
            let revision = model.actionNavigation.revision
            let origin = clip.bounds.minY
            panel.sendEvent(key(panel, down: down))
            try await frame()
            precondition(model.actionNavigation.revision == revision + 1)
            let distance = (clip.bounds.minY - origin) * (down ? 1 : -1)
            precondition((0...56).contains(distance), "single arrow moved \(distance) pt")
        }
        func boundary(down: Bool) async throws {
            try await stationary(8)
            let index = down ? count - 1 : 0
            let origin = down ? limit : 0
            let revision = model.actionNavigation.revision
            let changes = trace.origins.count
            for i in 0..<5 {
                panel.sendEvent(key(panel, down: down, repeated: i > 0))
                try await frame()
                precondition(model.actionSelection == index && model.actionNavigation.revision == revision)
                precondition(clip.bounds.minY == origin && trace.origins.count == changes)
            }
            try await stationary(8)
        }

        trace.sample(model)
        try await stationary(30)
        precondition(clip.bounds.minY == 0)
        try await hoverPartialRow(5)
        if wheelDelivery { try await swipe(down: true) } else { try await programmaticSwipe(down: true) }
        try await hoverPartialRow(count - 6)
        if wheelDelivery { try await swipe(down: false) } else { try await programmaticSwipe(down: false) }
        // The wheel intentionally left the old highlight offscreen. Start the
        // single-row displacement check at the first visible row.
        model.actionSelection = 0
        trace.sample(model)
        for _ in 1..<count { try await arrow(down: true) }
        try await boundary(down: true)
        for _ in 1..<count { try await arrow(down: false) }
        try await boundary(down: false)
        for _ in 1..<count { try await arrow(down: true) }
        try await stationary(8)
        precondition(clip.bounds.minY == limit)
        model.actionSearchQuery = " "
        trace.sample(model)
        try await frame()
        try await stationary(8)
        precondition(model.actionSelection == 0 && clip.bounds.minY == 0)
        print("PASS rows=\(count) height=\(total)/\(viewport) range=\(limit) frames=\(trace.frames) " +
              "originChanges=\(trace.origins.count - 1) selectionChanges=\(trace.states.count - 1) " +
              "keyboard=\(model.actionNavigation.revision) idleChanges=0 hoverDelta=0 reversals=0 edgeKeys=10 edgeChanges=0")
    }

    /// Bounds notifications also catch back-and-forth writes between samples.
    @MainActor final class Trace: NSObject {
        var frames = 0
        var origins: [CGFloat]
        var states: [String] = []
        let clip: NSClipView

        init(_ clip: NSClipView) {
            self.clip = clip
            origins = [clip.bounds.minY]
            super.init()
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(changed),
                name: NSView.boundsDidChangeNotification, object: clip)
        }

        @objc func changed() {
            if origins.last != clip.bounds.minY { origins.append(clip.bounds.minY) }
        }

        func sample(_ model: LauncherModel) {
            frames += 1
            changed()
            let state = "\(model.actionSelection)/\(model.actionNavigation.revision)"
            if states.last != state { states.append(state) }
        }
    }
}
