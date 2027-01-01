import os
import AppKit
import SwiftUI
import LocalStore
import ToolService

@main @MainActor
enum AppStress {
    static func main() {
        guard NSApplication.shared.setActivationPolicy(.prohibited) else { exit(1) }
        Task { @MainActor in
            do {
                try await execute()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Stress error: \(error)\n".utf8))
                exit(1)
            }
        }
        NSApp.run()
    }

    static func execute() async throws {
        let run = try StressRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        guard Keychain().isIsolated else { throw StressFailure("Stress requires isolated credentials") }
        let app = try AppModel(root: run.root)
        guard app.keychain.isIsolated else { throw StressFailure("Live credentials in stress store") }
        #if DEBUG
        defer { precondition(Keychain.systemOperationCount == 0, "Stress reached Security") }
        #endif
        if run.suite == "interaction" {
            try await run.interaction(app)
            #if DEBUG
            if ProcessInfo.processInfo.environment["ASKY_VISUAL_STRESS"] == "1" {
                try await VisualToolsStress.run(app)
            }
            #endif
            try run.export()
            return
        }
        #if DEBUG
        try await runDebugSuites(run, app)
        #else
        throw StressFailure("Release only supports the interaction workload")
        #endif
    }
}

#if DEBUG
extension AppStress {
    static func runDebugSuites(_ run: StressRun, _ app: AppModel) async throws {
        let full = run.full
        let db = app.store
        if run.suite == "soak" || run.suite == "mixed" {
            try await run.soak(app)
            try run.export()
            return
        }
        var conversation = ""
        if run.suite == "clipboard" {
            try await Task.detached { try StressFixtures.clipboard(db, full: full) }.value
        } else if run.suite == "transcript" {
            conversation = try await Task.detached { try StressFixtures.conversation(db, full: full) }.value
        }
        let providers = run.suite == "launcher" ? StressProvider.sources.map(StressProvider.init) : []
        if ["voice", "parallel", "table", "ask", "scripts"].contains(run.suite) {
            switch run.suite {
            case "scripts": try await run.scripts(app)
            case "voice": try await run.voice()
            case "parallel": try await run.parallel(app, chunks: full ? 600 : 120, measure: true)
            case "table": try await run.tablePreview()
            default: try await run.screenshotAsk(app)
            }
            guard !NSApp.isActive, !NSApp.windows.contains(where: \.isVisible) else { throw StressFailure("Visible panel") }
            try run.export()
            return
        }
        let lifetime = StressProbe(ping: true)
        let close: Double
        switch run.suite {
        case "clipboard": close = try await run.clipboard(app)
        case "launcher": close = try await run.launcher(app, providers)
        case "stream": close = try await run.stream()
        case "emoji": close = try await run.emoji()
        case "transcript": close = try await run.transcript(app, conversation)
        default: throw StressFailure("Unknown App workload")
        }
        let immediate = footprint()
        try await Task.sleep(for: .milliseconds(500))
        run.rows.append(try await lifetime.finish("close", [close], ["immediateMB": immediate, "settleMs": 500]))
        guard !NSApp.windows.contains(where: \.isVisible) else { throw StressFailure("Unexpected visible window") }
        try run.export()
    }
}

// No window is ever ordered on screen. Draw the viewport into an in-memory bitmap.
@MainActor
func draw(_ panel: NSPanel) throws {
    guard !panel.isVisible, let view = panel.contentView else { throw StressFailure("Invalid panel") }
    try autoreleasepool {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw StressFailure("Offscreen rendering unavailable")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
    }
}

@MainActor
func panel<V: View>(_ view: V, width: CGFloat = 760, height: CGFloat = 560) -> NSPanel {
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    host.frame = rect
    panel.contentView = host
    return panel
}

@MainActor
func teardown(_ window: NSPanel) -> Double {
    let start = Tick.now
    window.contentView = nil
    window.close()
    return elapsed(start)
}

@MainActor
private func scrollView(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView, let doc = scroll.documentView,
       doc.frame.height > scroll.contentView.bounds.height { return scroll }
    for child in view.subviews {
        if let scroll = scrollView(child) { return scroll }
    }
    return nil
}

@MainActor
func scroll(_ window: NSPanel, step: Int) throws {
    guard let view = window.contentView, let scroll = scrollView(view), let doc = scroll.documentView else {
        throw StressFailure("Scrollable document missing")
    }
    let maxY = doc.frame.height - scroll.contentView.bounds.height
    scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat((step * 7 + 1) % 31) * maxY / 30))
    scroll.reflectScrolledClipView(scroll.contentView)
    try draw(window)
}

extension StressRun {
    func sample(_ name: String, count: Int, interval: Int = 0,
                        settle: Bool = false, action: (Int) async throws -> Void) async throws {
        let probe = StressProbe(ping: true)
        var values: [Double] = []
        let epoch = Tick.now
        // A background producer keeps offering chunks even if drawing stalls the main queue.
        let arrivals = AsyncStream<(Int, Tick)> { continuation in
            let queue = DispatchQueue(label: "stress.input", qos: .userInitiated)
            let origin = DispatchTime.now()
            for i in 0..<count {
                queue.asyncAfter(deadline: origin + .milliseconds(interval * i)) {
                    continuation.yield((i, .now))
                    if i == count - 1 { continuation.finish() }
                }
            }
        }
        var queueDelay = [Double]()
        for await (i, arrival) in arrivals {
            queueDelay.append(elapsed(arrival))
            let start = Tick.now
            try await action(i)
            values.append(elapsed(start))
            await Task.yield()
        }
        guard values.count == count else { throw StressFailure("Dropped input") }
        let wall = elapsed(epoch)
        var details = ["wallMs": wall, "wallOpsPerSec": 1000 * Double(count) / wall,
                       "targetIntervalMs": Double(interval)]
        if interval > 0 { details["queueDelayP95Ms"] = StressMetrics(queueDelay).p95Ms }
        if settle {
            details["immediateMB"] = footprint()
            details["settleMs"] = 500
            try await Task.sleep(for: .milliseconds(500))
        }
        rows.append(try await probe.finish(name, values, details))
    }

    private func loaded(_ controller: ClipboardController) async throws {
        let deadline = Tick.now + .seconds(30)
        while controller.isLoading {
            if Tick.now > deadline { throw StressFailure("Clipboard load timeout") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func clipboard(_ app: AppModel) async throws -> Double {
        let controller = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        var window: NSPanel!
        try await sample("open", count: 1) { _ in
            window = controller.preparePanel()
            try await loaded(controller)
            try draw(window)
        }
        let count = full ? 10000 : 2500
        for (rank, name) in [(2, "log4MB"), (3, "line4MB"), (4, "png")] {
            guard let item = controller.items.first(where: { $0.id == "clip-\(count - rank)" }) else {
                throw StressFailure("Missing preview fixture")
            }
            try await sample(name, count: full ? 12 : 2) { _ in
                controller.select(controller.items[0])
                try draw(window)
                controller.select(item)
                if let path = item.filePath {
                    guard await ClipboardAccess.thumbnail(at: path, maxPixelSize: 1600) != nil else {
                        throw StressFailure("PNG preview failed")
                    }
                }
                try draw(window)
            }
        }
        try await sample("page", count: full ? 12 : 3) { _ in
            let n = controller.items.count
            controller.selection = n - 1
            controller.loadMore()
            try await loaded(controller)
            guard controller.items.count > n else { throw StressFailure("Pagination made no progress") }
            try draw(window)
        }
        let keys = ["p", "pr", "pro", "proj", "pro", "p", "cq", "chongqing", "rareprobe"]
        try await sample("key", count: keys.count * (full ? 5 : 1), interval: 50) { i in
            controller.query = keys[i % keys.count]
            try draw(window)
        }
        try await loaded(controller)
        guard controller.items.count == (count - 1) / 997 + 1,
              controller.items.allSatisfy({ $0.text?.contains("rareprobe") == true })
        else { throw StressFailure("Stale clipboard search") }
        let start = Tick.now
        controller.hide()
        window.close()
        return elapsed(start)
    }

    func launcher(_ app: AppModel, _ providers: [StressProvider]) async throws -> Double {
        let model = LauncherModel(app: app, searchProviders: providers,
                                  chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.hasExpanded = true
        let window = panel(LauncherView(model: model, presentation: state))
        try draw(window)
        let keys = StressFixtures.keys
        var setters: [Double] = []
        try await sample("key", count: keys.count * (full ? 6 : 1), interval: 50) { i in
            let start = Tick.now
            model.query = keys[i % keys.count]
            setters.append(elapsed(start))
            try draw(window)
        }
        if let key = rows.last {
            rows.append(StressRow(name: "setter", latency: StressMetrics(setters), startMB: key.startMB,
                                  peakMB: key.peakMB, endMB: key.endMB, deltaMB: key.deltaMB,
                                  hitch: key.hitch, details: [:]))
        }
        let deadline = Tick.now + .seconds(5)
        while model.isSearching && Tick.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        guard !model.isSearching, !model.results.isEmpty else { throw StressFailure("Launcher did not settle") }
        try await sample("filter", count: full ? 40 : 8) { i in
            model.setFilter(i.isMultiple(of: 2) ? .applications : .all, query: "project")
            try draw(window)
        }
        try await sample("feed", count: full ? 30 : 6) { i in
            app.preferences.launcherWindowMode = i.isMultiple(of: 2) ? .expanded : .compact
            model.query = ""
            try draw(window)
        }
        model.coordinator.cancel()
        return teardown(window)
    }

    func stream() async throws -> Double {
        let stream = ReplyBubbleStream()
        let window = panel(ChatMarkdownView(text: "", isStreaming: true))
        guard let host = window.contentView as? NSHostingView<ChatMarkdownView> else {
            throw StressFailure("Missing Markdown host")
        }
        let block = StressFixtures.markdown + "\n" + String(repeating: "Analysis and evidence. ", count: 45) + "\n\n"
        let source = String(repeating: block, count: 30720 / block.utf8.count + 1)
        let chunks = full ? 240 : 80
        let parts = (1...chunks).map { String(source.prefix(source.count * $0 / chunks)) }
        try await sample("chunk", count: chunks, interval: full ? 10 : 15) { i in
            stream.receive(parts[i], responseID: "reply")
            // Force every prefix through the renderer, independently of typewriter coalescing.
            host.rootView = ChatMarkdownView(text: parts[i], isStreaming: true)
            try draw(window)
        }
        try await sample("final", count: 1) { _ in
            stream.finish([ChatItem(id: "reply", kind: .assistant, text: source)])
            host.rootView = ChatMarkdownView(text: source)
            try draw(window)
        }
        stream.reset()
        return teardown(window)
    }

    func emoji() async throws -> Double {
        var window: NSPanel!
        var state: ChatEmojiPickerScrollState!
        try await sample("open", count: 1) { _ in
            let initial = ChatUserReactionCatalog.categories[0].id
            state = ChatEmojiPickerScrollState(initialCategoryID: initial)
            window = panel(ChatEmojiGridScrollView(selectedEmoji: nil, accentColor: .blue,
                initialCategoryID: initial, scrollState: state, onSelect: { _ in }), width: 340, height: 360)
            try draw(window)
        }
        let categories = ChatUserReactionCatalog.categories
        guard state.scrollToCategoryHandler != nil else { throw StressFailure("Unbound emoji grid") }
        try await sample("category", count: categories.count * (full ? 6 : 1)) { i in
            state.selectCategory(categories[(i + 1) % categories.count].id, animated: false)
            try draw(window)
        }
        try await sample("scroll", count: full ? 180 : 30) { try scroll(window, step: $0) }
        return teardown(window)
    }

    func transcript(_ app: AppModel, _ conversation: String) async throws -> Double {
        let model = AgentModel(app: app)
        let popover = ChatBubblePopoverController()
        let composer = ComposerCompactState()
        func view() -> Transcript {
            Transcript(model: model, bottomInset: 0, bubblePopover: popover, composerCompact: composer)
        }
        var window: NSPanel!
        try await sample("open", count: 1) { _ in
            await model.open(conversation)
            window = panel(view())
            try draw(window)
        }
        guard let host = window.contentView as? NSHostingView<Transcript> else {
            throw StressFailure("Missing transcript host")
        }
        try await sample("history", count: full ? 12 : 3) { _ in
            await model.loadOlder()
            host.rootView = view()
            try draw(window)
        }
        guard model.items.count == AgentModel.window else { throw StressFailure("Transcript window not full") }
        try await sample("scroll", count: full ? 60 : 10) { try scroll(window, step: $0) }
        await model.open(nil)
        return teardown(window)
    }
}

extension StressRun {
    func soak(_ app: AppModel) async throws {
        let db = app.store
        let conversation = try await Task.detached {
            try StressFixtures.clipboard(db, full: false)
            return try StressFixtures.conversation(db, full: false)
        }.value
        let providers = StressProvider.sources.map(StressProvider.init)
        let probe = StressProbe(ping: true)
        var times = [Double]()
        var samples = [Double]()
        var details = [String: Double]()
        for cycle in 1...(full ? 20 : 6) {
            let start = Tick.now
            try await cycleWindows(app, providers, conversation, cycle)
            if suite == "mixed" {
                try await parallel(app, chunks: 48, measure: false)
                let path = root.appending(path: "forms-\(cycle)")
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async { @Sendable in
                        done.resume(with: Result { _ = try formCycle(root: path, count: 3) })
                    }
                }
                if cycle.isMultiple(of: 2) {
                    try previewCycle()
                } else {
                    try await voiceSession(.dedicated, mode: cycle % 3)
                    try await glow(cycle)
                }
            }
            times.append(elapsed(start))
            try await Task.sleep(for: .milliseconds(250))
            guard !NSApp.windows.contains(where: \.isVisible) else { throw StressFailure("Visible panel") }
            samples.append(footprint())
            details[String(format: "cycle%02dMB", cycle)] = samples.last
        }
        let center = Double(samples.count - 1) / 2
        let x = samples.indices.map { Double($0) - center }
        details["slopeMBPerCycle"] = zip(x, samples).map(*).reduce(0, +) / x.map { $0 * $0 }.reduce(0, +)
        rows.append(try await probe.finish("cycle", times, details))

        try await idle()
    }

    func idle() async throws {
        // No sampling timer or scheduled pings during the idle measurement.
        try await Task.sleep(for: .milliseconds(500))
        let wakes = OSAllocatedUnfairLock(initialState: 0)
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue,
                                                         true, 0) { _, _ in wakes.withLock { $0 += 1 } }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let start = SuspendingClock.now
        let before = footprint()
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try await Task.sleep(for: .seconds(full ? 5 : 3))
        let cpuMs = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
        let duration = start.duration(to: .now).components
        let ms = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
        let end = footprint()
        rows.append(StressRow(name: "idle", latency: StressMetrics([ms]), startMB: before,
                              peakMB: max(before, end), endMB: end, deltaMB: end - before, hitch: nil,
                              details: ["mainWakesPerSec": Double(wakes.withLock { $0 }) * 1000 / ms,
                                        "cpuPercent": cpuMs * 100 / ms]))
    }

    private func cycleWindows(_ app: AppModel, _ providers: [StressProvider],
                              _ conversation: String, _ cycle: Int) async throws {
        let clipboard = ClipboardController(app: app, pasteTargetProvider: { .unavailable })
        let clips = clipboard.preparePanel()
        try await loaded(clipboard)
        try draw(clips)
        guard let item = clipboard.items.last else { throw StressFailure("Missing clipboard items") }
        clipboard.select(item)
        try draw(clips)
        clipboard.hide()
        clips.close()

        let launcher = LauncherModel(app: app, searchProviders: providers,
                                     chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.hasExpanded = true
        let search = panel(LauncherView(model: launcher, presentation: state))
        try draw(search)
        launcher.query = "project"
        try await Task.sleep(for: .milliseconds(100))
        try draw(search)
        launcher.coordinator.cancel()
        _ = teardown(search)

        let agent = AgentModel(app: app)
        await agent.open(conversation)
        let chat = panel(Transcript(model: agent, bottomInset: 0, bubblePopover: ChatBubblePopoverController(),
                                    composerCompact: ComposerCompactState()))
        try draw(chat)
        try scroll(chat, step: cycle)
        await agent.open(nil)
        _ = teardown(chat)

        let notes = NotepadModel(store: app.store)
        let note = panel(NotepadView(model: notes, deleteNote: { _ in }))
        try draw(note)
        notes.userDidEditText("# Project \(cycle)\n\n测试 · cycle \(cycle)")
        try draw(note)
        notes.flushPendingSave()
        _ = teardown(note)
    }
}
#endif
