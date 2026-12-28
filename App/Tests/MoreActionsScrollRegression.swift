import AppKit
import Contracts
import LocalStore
import SwiftUI

@main @MainActor
enum MoreActionsScrollRegression {
    static func main() async throws {
        precondition(NSApplication.shared.setActivationPolicy(.prohibited))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        for count in [6, 14, 5, 8, 15, 20] {
            try await check(app, count)
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("PASS More actions scroll, system Keychain operations=0")
    }

    static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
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
        defer { panel.contentView = nil; panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        if count == 5 {
            precondition(scrollView(in: host) == nil)
            print("PASS 5 rows fit without scrolling")
            return
        }
        guard let scroll = scrollView(in: host), let document = scroll.documentView else {
            throw CocoaError(.coderValueNotFound)
        }
        let clip = scroll.contentView
        let viewport = clip.bounds.height
        let total = document.frame.height
        let limit = total - viewport
        precondition(limit > 0 && (count != 6 || abs(limit - 23) <= 1))
        precondition(scroll.verticalScrollElasticity == .none)
        panel.onActionKey = model.handleActionKey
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
        func trackingViews(_ view: NSView) -> [MoreActionPointer.TrackingView] {
            if let row = view as? MoreActionPointer.TrackingView { return [row] }
            return view.subviews.flatMap { trackingViews($0) }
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
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: down ? 125 : 126)!
            let revision = model.actionNavigation.revision
            panel.sendEvent(event)
            try await frame()
            precondition(model.actionNavigation.revision == revision + 1)
        }

        trace.sample(model)
        try await stationary(30)
        precondition(clip.bounds.minY == 0)
        try await hoverPartialRow(5)
        try await swipe(down: true)
        try await hoverPartialRow(count - 6)
        try await swipe(down: false)
        for _ in model.actionSelection..<(count - 1) { try await arrow(down: true) }
        try await stationary(8)
        precondition(model.actionSelection == count - 1 && clip.bounds.minY == limit)
        try await arrow(down: true)
        try await stationary(8)
        precondition(model.actionSelection == 0 && clip.bounds.minY == 0)
        try await arrow(down: false)
        try await stationary(8)
        precondition(model.actionSelection == count - 1 && clip.bounds.minY == limit)
        model.actionSearchQuery = " "
        trace.sample(model)
        try await frame()
        try await stationary(8)
        precondition(model.actionSelection == 0 && clip.bounds.minY == 0)
        print("PASS rows=\(count) height=\(total)/\(viewport) range=\(limit) frames=\(trace.frames) " +
              "originChanges=\(trace.origins.count - 1) selectionChanges=\(trace.states.count - 1) " +
              "keyboard=\(model.actionNavigation.revision) idleChanges=0 hoverDelta=0 reversals=0")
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
