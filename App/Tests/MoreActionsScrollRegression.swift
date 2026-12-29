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
        try await checkPanelWheel(app)
        try await checkOtherMenus(app)
        try await checkSettingsMenu()
        for count in [6, 14, 5, 8, 15, 20] {
            try await check(app, count)
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("PASS More actions scroll, system Keychain operations=0")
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
    static func checkPanelWheel(_ app: AppModel) async throws {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let windows = Set(NSApp.windows)
        let controller = LauncherController(model: model)
        guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && !windows.contains($0) }) as? LauncherPanel
        else { fatalError("Missing launcher panel") }
        defer { panel.contentView = nil; panel.close(); precondition(!controller.isVisible) }
        let form = ScriptForm(app: app, direct: false)
        form.draft.script = String(repeating: "echo ok\n", count: 100)
        model.activeForm = .script(form)
        let presentation = LauncherPresentationState()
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
                try await wheel(.pixel, at: point, down: down, toEdge: true)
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
        try await checkMenu("script app menu", menu, at: point, over: [page, editor])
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

        func firstAnchor(_ view: NSView) -> SettingsChoiceAnchorView? {
            if let anchor = view as? SettingsChoiceAnchorView, anchor.canFocus { return anchor }
            return view.subviews.lazy.compactMap { firstAnchor($0) }.first
        }
        let picker = SettingsChoicePresenter.shared
        guard let anchor = firstAnchor(host) else { fatalError("Missing script picker") }
        for searchable in [true, false] {
            var expanded = false
            picker.present(from: anchor, options: (0..<24).map { SettingsChoiceOption(id: $0, title: "Option \($0)") },
                           selectedIndex: 0, onExpansionChanged: { expanded = $0 }, searchable: searchable,
                           onSelect: { _ in }, onOpenChanged: { _ in })
            try await settle()
            guard expanded, let overlay = picker.activeOverlay, let list = scrollView(in: overlay) else { fatalError("Missing select list") }
            let rect = list.convert(list.bounds, to: nil)
            try await checkMenu("select searchable=\(searchable)", list, at: NSPoint(x: rect.midX, y: rect.midY), over: [page, editor])
            picker.dismiss(animated: false)
            precondition(!expanded)
        }

        for preset in [QuickAction.Preset.summarize, .translate] {
            let action = QuickActionForm(app.preferences.quickActions.actions.first { $0.preset == preset }!)
            action.draft.prompt = form.draft.script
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
        let overlay = SettingsMoreMenuOverlay(model: menu, triggerIcon: Image(mingCute: "ellipsis.vertical", size: 16))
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
        let menu = LauncherMorphingAppMenu(isPresented: .constant(true), searchQuery: .constant(""),
            items: items, menuWidth: 350, menuHeight: 280, listHeight: LauncherAppMenuCatalog.listHeight(for: items),
            onWillOpen: {}, focus: focus)
        try await checkEdges("app", menu, items.count, { (focus.selectedIndex, focus.actionNavigation.revision) }) {
            focus.moveFocus($0, count: items.count)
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

    static func check(_ app: AppModel, _ count: Int) async throws {
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        if count == 6 {
            let script = ScriptCommand(title: "解析网址", script: "echo")
            try app.scriptStore.upsert(script)
            app.reloadScriptCommands()
            model.enterLauncherFilter(.scriptHistory, directly: true)
            model.scriptHistoryRecords = (0..<8).map { i in
                ScriptRunRecord(command: script, argument: nil, exitCode: 0, errorMessage: nil,
                                durationMs: 10, startedAt: Date(), output: "output \(i)")
            }
            model.searchScriptHistory()
        } else {
            model.results = [SearchResult(source: .keyword, target: TargetRef(kind: "test", identifier: "test"),
                title: "test", actions: [.open] + (0..<count).map { .copy("\($0)") }, score: 1)]
        }
        precondition(model.toggleActionsMenu())
        let actions = model.filteredSecondaryActions
        precondition(actions.count == count, "\(actions.map(\.title))")
        if count == 6 {
            precondition(actions.map(\.title) == ["重新运行", "编辑脚本", "复制输出", "删除记录", "清空运行历史", "复制深层链接"])
            precondition(model.selectedCommandLinkURL?.absoluteString == "asky://command/script-history")
        }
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
        precondition(limit > 0 && (count != 6 || abs(limit - 21) <= 1), "Unexpected scroll range: \(limit)")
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
        try await swipe(down: true)
        try await hoverPartialRow(count - 6)
        try await swipe(down: false)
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
