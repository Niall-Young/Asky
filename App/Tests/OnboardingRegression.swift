import AppKit
import SwiftUI
import Contracts
import DirectActions
import LocalStore
@testable import AgentHost
import ToolService
import Theme

extension SettingsInteractionRegression {
    private static func onboardingLaunch(_ home: URL) async throws {
        let domain = "app.asky.onboarding-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            defaults.removePersistentDomain(forName: domain)
            SettingsFileSelectionFixture.url = nil
        }
        let key = "hasCompletedOnboarding"
        func pending(_ root: URL, arguments: [String] = []) -> OnboardingLaunch? {
            OnboardingLaunch.pending(root: root, defaults: UserDefaults(suiteName: domain)!,
                                     domain: domain, arguments: arguments, isolated: false)
        }
        guard OnboardingLaunch.pending(root: home, defaults: defaults, domain: domain) == nil,
              pending(home, arguments: ["--offscreen"]) == nil,
              pending(home, arguments: ["--test-clipboard"]) == nil,
              defaults.object(forKey: key) == nil else { throw Failure("Test launch consumed onboarding") }

        let legacy = home.appending(path: "legacy")
        _ = try LocalStore(root: legacy)
        guard pending(legacy) == nil, defaults.bool(forKey: key) else { throw Failure("Existing database") }
        defaults.removePersistentDomain(forName: domain)
        defaults.set("{}", forKey: SettingsPreferences.key)
        guard pending(home) == nil, defaults.bool(forKey: key) else { throw Failure("Existing preferences") }

        for action in ["close", "ready", "native", "raycast"] {
            defaults.removePersistentDomain(forName: domain)
            let folder = home.appending(path: "first-" + action)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let launch = pending(folder) else { throw Failure("Skipped first launch") }
            let app = try AppModel(root: folder)
            guard app.keychain.isIsolated, pending(folder) != nil else { throw Failure("Interrupted onboarding") }
            let launcher = LauncherController(model: LauncherModel(app: app, searchProviders: []))
            let controller = OnboardingWindowController(app: app, launcher: launcher, firstLaunch: launch)
            var finished = false
            controller.onFinish = { window in finished = true; window.close() }
            controller.onPermissionRequest = { _ in .authorized }
            let window = controller.makeWindow()
            defer { controller.close() }
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            switch action {
            case "close":
                try await click("onboarding-close", root)
            case "ready":
                for _ in OnboardingFlow.Step.allCases { try await click("onboarding-next", root) }
            default:
                let file = folder.appending(path: "import.json")
                if action == "native" {
                    let source = try AppModel(root: folder.appending(path: "source"))
                    guard source.keychain.isIsolated else { throw Failure("Backup isolation") }
                    source.upsertSnippet(Snippet(name: "Restore", content: "Imported"))
                    try ConfigurationBackupService.exportToFile(url: file, from: source, sections: [.snippets])
                } else {
                    try Data(#"[{"name":"Restore","text":"Imported"}]"#.utf8).write(to: file)
                }
                SettingsFileSelectionFixture.url = file
                try await click("onboarding-import", root)
                try await wait("First launch import") { element("backup-section-snippets", root) != nil }
                guard let dialog = views(SettingsDialogOverlay.self, root).first,
                      SettingsControlRegression.find("settings-dialog-submit", in: dialog)?.action != nil,
                      !defaults.bool(forKey: key) else { throw Failure("Import preview completed onboarding") }
                SettingsControlRegression.press("settings-dialog-submit", in: dialog)
                try await wait("Imported " + action) { app.snippets.map(\.name) == ["Restore"] && !controller.isOpen }
            }
            guard !window.isVisible, !controller.isOpen, finished == (action == "ready"),
                  defaults.bool(forKey: key), pending(folder) == nil else { throw Failure("Repeat after " + action) }
        }
        print("PASS onboarding isolation, upgrades, interrupted launch, close, finish and successful imports")
    }

    static func onboardingMatrix(_ home: URL, layoutOnly: Bool = false) async throws {
        LocalAIProviderRow.installedFixture = [.cursor]
        defer { LocalAIProviderRow.installedFixture = nil }
        try onboardingContracts()
        if !layoutOnly { try await onboardingLaunch(home) }
        let original = SurfaceCompatibility.state.liquidGlassEnabled
        defer {
            SurfaceCompatibility.state.liquidGlassEnabled = original
            SettingsFileSelectionFixture.url = nil
        }
        for glass in layoutOnly ? [true] : [true, false] {
            LocalAIProviderRow.installedFixture = glass ? [.codex, .claude] : [.cursor, .antigravity]
            for style in ["light", "dark"] {
                let name = style + (glass ? "-glass" : "-material")
                let app = try AppModel(root: home.appending(path: name))
                guard app.keychain.isIsolated, !app.cloudSync.preferences.isEnabled else { throw Failure("Isolation") }
                if glass {
                    let model = LocalAIModel("offline")
                    app.upsertModelProfile(.local(.codex, model: model))
                    app.localCatalogs[.codex] = try LocalAICatalog([model])
                }
                app.preferences.appearance = style
                app.hotKeyStatus = L10n.text("已注册")
                SurfaceCompatibility.state.liquidGlassEnabled = glass
                let launcher = LauncherController(model: LauncherModel(app: app, searchProviders: []))
                let controller = OnboardingWindowController(app: app, launcher: launcher)
                var requests = [SystemPermission]()
                controller.onPermissionRequest = { requests.append($0); return .authorized }
                let window = controller.makeWindow()
                defer { controller.close() }
                window.appearance = NSAppearance(named: style == "dark" ? .darkAqua : .aqua)
                let root = window.contentView!
                root.layoutSubtreeIfNeeded()
                try checkNavigationKeys(window, flow: controller.flow)
                if glass && style == "light" && !layoutOnly {
                    try await checkSlideIsolation(root, controller.flow)
                }
                let previous = DSSettingsMeasurement.record
                var geometry = [String: CGRect]()
                DSSettingsMeasurement.record = { geometry[$0] = $1 }
                defer { DSSettingsMeasurement.record = previous }
                for step in OnboardingFlow.Step.allCases {
                    if step != .welcome { try await click("onboarding-next", root) }
                    controller.flow.visit.previewFrame = .still(for: step)
                    try await pause(400)
                    if step == .shortcut {
                        // A busy offscreen host can start the 340 ms slide a run loop late.
                        // Measure the recorder only after the departing Launcher is gone.
                        try await wait("Launcher slide completion") { views(CompletionTextField.self, root).count == 1 }
                        try await pause(80)
                    }
                    if step == .ready {
                        guard DSTypography.Token.dialogTitle.fontSize == 16 else { throw Failure("Link title size") }
                        for link in OnboardingLink.allCases {
                            guard let icon = geometry["onboarding-icon-" + link.rawValue],
                                  let label = geometry["onboarding-label-" + link.rawValue],
                                  icon.size == CGSize(width: 28, height: 28), abs(icon.midY - label.midY) <= 0.5,
                                  abs(label.minX - icon.maxX - 12) <= 0.5 else { throw Failure("Link geometry \(link)") }
                            print("PASS \(link) icon=\(icon) gap=\(label.minX - icon.maxX)")
                        }
                    }
                    guard controller.flow.step == step, SurfaceCompatibility.state.liquidGlassEnabled == glass,
                          GlassScope.control.allowsGlass() == SurfaceCompatibility.supportsLiquidGlass,
                          root.bounds.size == OnboardingLayout.size else { throw Failure(name) }
                    if step == .permissions && glass {
                        if !layoutOnly { try await onboardingCapture(root, "permissions-denied-\(style)@2x") }
                        try await click("onboarding-full-disk", root)
                        try await pause(120)
                    }
                    let suffix = glass ? "" : "-off"
                    try await onboardingCapture(root, "onboarding-step\(step.rawValue + 1)-\(style)\(suffix)@2x", step: step)
                    if glass && step == .shortcut { try await checkShortcutPopover(app, root, style) }
                    if glass && !layoutOnly {
                        try await checkTransparentScene(step, app: app, style: style)
                        if style == "light" {
                            if step == .shortcut {
                                try checkScripts(app)
                                try await checkScenePlayback(app)
                                try await checkChatPlayback(app)
                            }
                            try await captureCues(step, root, controller.flow)
                        }
                        if step == .welcome { try await checkOpening(window, flow: controller.flow, style: style) }
                    }
                    if step == .permissions {
                        try await click("onboarding-accessibility", root)
                        if !glass { try await click("onboarding-full-disk", root) }
                        let order: [SystemPermission] = glass ? [.fullDiskAccess, .accessibility] : [.accessibility, .fullDiskAccess]
                        guard requests == order else { throw Failure("Permission routing") }
                        if glass && !layoutOnly {
                            try await pause(120)
                            try await onboardingCapture(root, "permissions-granted-\(style)@2x")
                        }
                    }
                }
                if glass && !layoutOnly {
                    for _ in 0..<4 { try await click("onboarding-back", root) }
                    try await pause(500)
                    try await onboardingImport(app, root, name)
                }
                print("PASS onboarding \(name) five steps")
            }
        }
        guard !NSApp.isActive, Keychain.systemOperationCount == 0 else { throw Failure("Onboarding isolation") }
    }

    private static func onboardingFrame(_ id: String, _ root: NSView) throws -> CGRect {
        guard let control = element(id, root) as AnyObject?, let frame = control.accessibilityFrame?(),
              let rect = root.window?.convertFromScreen(frame), !rect.isEmpty, root.bounds.contains(rect)
            else { throw Failure("Missing or clipped " + id) }
        return rect
    }

    private static func onboardingContracts() throws {
        let destinations = OnboardingLink.allCases.map { $0.url.absoluteString }
        guard destinations == ["https://asky.work/docs", "https://github.com/Niall-Young/Asky",
                               "https://github.com/Niall-Young"] else { throw Failure("Links \(destinations)") }
        for link in OnboardingLink.allCases {
            guard let image = NSImage(named: link.artwork), !image.isTemplate, image.size == CGSize(width: 28, height: 28)
            else { throw Failure("Missing original link artwork for \(link)") }
        }
        typealias State = OnboardingProviderCard.State
        guard State.resolve(installed: false, saved: false, verified: false) == .refresh,
              State.resolve(installed: true, saved: false, verified: false) == .connect,
              State.resolve(installed: true, saved: true, verified: false) == .refresh,
              State.resolve(installed: true, saved: true, verified: true) == .connected,
              State.resolve(installed: false, saved: true, verified: true) == .refresh else {
            throw Failure("Local AI installation, connection or refresh state")
        }
        guard NSImage(named: "OnboardingAmbience") != nil else { throw Failure("Missing ambience") }
        print("PASS three destinations and provider states")
    }

    private static func checkShortcutPopover(_ app: AppModel, _ root: NSView, _ style: String) async throws {
        let initial = app.preferences.launcherHotKey
        let handler = app.onHotKeyChange
        defer { app.onHotKeyChange = handler }
        app.onHotKeyChange = { _, _ in false }
        let login = try onboardingFrame("settings-launch-at-login", root)
        guard let window = root.window, let field = views(HotKeyRecorderField.self, root).first,
              field.anchoredPopover == nil, field.popover == nil else { throw Failure("Initial recorder state") }
        let slot = field.convert(field.bounds, to: nil)
        let point = CGPoint(x: slot.midX, y: slot.midY)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        window.sendEvent(click)
        guard let panel = field.anchoredPopover, panel.destination.title == GlobalHotKeySlot.launcher.localizedTitle,
              field.recording, window.firstResponder === field, field.popover == nil,
              panel.destination.scheme == (style == "dark" ? .dark : .light), !panel.canBecomeKey,
              !panel.isVisible, !window.isVisible, let bubble = panel.contentView,
              abs(panel.frame.minX + DSHotkeyRecorderPopover.margin + panel.tipX - window.convertPoint(toScreen: point).x) < 1
        else { throw Failure("Keycap click did not open the anchored Settings recorder") }

        // Like the design-system regression, render the actual panel host at its
        // screen offset. Unordered child windows have no WindowServer backdrop.
        func capture(_ name: String) async throws {
            let frame = root.convert(window.convertFromScreen(panel.frame), from: nil)
            panel.contentView = nil
            root.addSubview(bubble, positioned: .above, relativeTo: nil)
            bubble.frame = frame
            defer {
                bubble.removeFromSuperview()
                panel.contentView = bubble
            }
            try await pause(150)
            let currentSlot = field.convert(field.bounds, to: nil)
            let currentLogin = try onboardingFrame("settings-launch-at-login", root)
            guard field.anchoredPopover === panel, bubble.frame == frame,
                  currentSlot == slot, currentLogin == login else {
                throw Failure("Recorder layout \(name) slot \(slot) → \(currentSlot), login \(login) → \(currentLogin), panel \(frame) → \(bubble.frame)")
            }
            try await onboardingCapture(root, "onboarding-step2-\(name)-\(style)@2x")
        }
        func send(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ type: NSEvent.EventType = .keyDown) {
            window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        }
        try await capture("new-recorder")
        send(58, [.option, .control], .flagsChanged)
        guard panel.state.liveModifiers == ["⌃", "⌥"], field.label == initial.label else { throw Failure("Live chord") }
        try await capture("modifiers")
        send(0)
        guard panel.state.errorMessage != nil, field.recording else { throw Failure("Plain letter accepted") }
        send(111, [.option, .control])
        guard field.recording, field.rejectedMessage != nil, panel.state.errorMessage == field.rejectedMessage,
              panel.state.rejectedTokens.last == "F12", field.popover == nil, field.anchoredPopover === panel,
              app.preferences.launcherHotKey == initial else { throw Failure("Settings recorder conflict") }
        try await capture("conflict")
        send(53)
        guard !field.recording, field.anchoredPopover == nil, panel.contentView == nil,
              app.preferences.launcherHotKey == initial else { throw Failure("Escape did not cancel recording") }
        print("PASS keycap click, DSHotkeyRecorderPopover, modifiers, conflict and Esc " + style)
    }

    private static func checkSlideIsolation(_ root: NSView, _ flow: OnboardingFlow) async throws {
        let slide = OnboardingSlide(flow: flow)
        let query = L10n.text("搜索", table: .onboarding)
        try await pause(400)
        try await click("onboarding-next", root)
        let outgoing = flow.visit
        outgoing.previewFrame = .home(4, query)
        try await pause(400)
        guard let field = views(CompletionTextField.self, root).first, field.stringValue == query else {
            throw Failure("Missing outgoing search")
        }
        try await click("onboarding-step-5", root)
        guard flow.step == .ready, flow.visit !== outgoing, !outgoing.isCurrent,
              slide.offset(.willAppear) > 0, slide.offset(.didDisappear) < 0,
              flow.visit.cue.frame == .home(0), flow.visit.previewFrame == nil else { throw Failure("Forward slide") }
        try await pause(55)
        let fields = views(CompletionTextField.self, root)
        guard field.stringValue == query, fields.contains(where: { $0 !== field && $0.stringValue.isEmpty }),
              outgoing.previewFrame == .home(4, query) else { throw Failure("Reused outgoing search") }
        try await pause(350)
        try await click("onboarding-step-2", root)
        guard flow.step == .shortcut, flow.visit !== outgoing, flow.visit.cue.frame == .home(0),
              slide.offset(.willAppear) < 0, slide.offset(.didDisappear) > 0 else { throw Failure("Reverse slide") }
        try await pause(400)
        guard let fresh = views(CompletionTextField.self, root).first, fresh !== field, fresh.stringValue.isEmpty else {
            throw Failure("Reused previous visit")
        }
        try await click("onboarding-back", root)
        try await pause(400)
        guard flow.step == .welcome else { throw Failure("Back slide") }
        print("PASS independent forward, reverse and repeated visits with frozen outgoing search")
    }

    private static func checkListTransactions(_ app: AppModel) throws {
        let flow = OnboardingFlow()
        var visits = [OnboardingVisit]()
        var sessions = [OnboardingLauncherPreview.Session]()
        for step in OnboardingFlow.Step.allCases {
            if step != .welcome { _ = flow.handle(.next) }
            let visit = flow.visit
            guard visit.step == step, visit.cursor == 0, visit.isCurrent,
                  visits.allSatisfy({ $0 !== visit && !$0.isCurrent }) else { throw Failure("Shared visit") }
            visits.append(visit)
            if step == .ai { continue }
            var session = OnboardingLauncherPreview.Session(app: app, step: step, frame: visit.cue.frame)
            sessions.append(session)
            for _ in visit.cues.indices {
                let previous = visit.cue.frame
                let priorList = session.listID
                let priorSelection = session.model.selection
                visit.advance()
                let next = visit.cue.frame
                let reset = visit.cursor == 0
                let transaction = OnboardingLauncherPreview.listTransaction(from: previous, to: next, playing: true, restarting: reset)
                let refreshed: Bool
                if case .home(_, let before) = previous, case .home(_, let after) = next {
                    refreshed = reset || before != after
                } else {
                    refreshed = reset || previous.page != next.page
                }
                guard (transaction.animation == nil) == refreshed, transaction.disablesAnimations == refreshed else {
                    throw Failure("Unexpected list motion \(previous) → \(next)")
                }
                if previous.page != next.page {
                    let incoming = OnboardingLauncherPreview.Session(app: app, step: step, frame: next)
                    guard incoming.model.selection == 0, session.model.selection == priorSelection,
                          incoming.clipboard?.selection ?? 0 == 0 else { throw Failure("Subpage reset") }
                    session = incoming
                    sessions.append(incoming)
                } else {
                    session.update(from: previous, to: next, playing: true, restarting: reset)
                    guard (session.listID != priorList) == refreshed,
                          !refreshed || session.model.selection == 0 else { throw Failure("Selection carried over") }
                }
            }
            visit.advance()
        }
        for visit in visits.dropLast() {
            let position = visit.cursor
            visit.advance()
            guard visit.cursor == position else { throw Failure("Retired timeline advanced") }
        }
        guard Set(sessions.map { ObjectIdentifier($0.model) }).count == sessions.count else { throw Failure("Shared Launcher") }
        print("PASS independent visits and Launcher models, fresh list IDs on search, subpage and loop reset")
    }

    private static func checkScenePlayback(_ app: AppModel) async throws {
        let frame = NSRect(origin: .zero, size: OnboardingLayout.size)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let visit = OnboardingVisit(.shortcut)
        let scene = OnboardingScene(app: app, visit: visit, playing: true)
        let host = NSHostingView(rootView: scene.frame(width: DSLauncherSizing.width))
        host.sizingOptions = [.intrinsicContentSize]
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        try await pause(90)
        let initial = host.intrinsicContentSize
        guard let field = views(CompletionTextField.self, host).first, field.stringValue.isEmpty,
              initial.height == DSLauncherSizing.expanded else { throw Failure("Initial search layout \(initial)") }
        let target = L10n.text("搜索", table: .onboarding)
        host.rootView = OnboardingScene(app: app, visit: visit, playing: false).frame(width: DSLauncherSizing.width)
        try await pause(390)
        guard field.stringValue.isEmpty, host.intrinsicContentSize == initial else {
            throw Failure("Inactive playback continued typing")
        }
        host.rootView = scene.frame(width: DSLauncherSizing.width)
        try await wait("Search results") { field.stringValue == target }
        try await pause(450)
        guard field.window === window, host.intrinsicContentSize == initial else { throw Failure("Search shell changed") }
        print("PASS fixed-height Launcher search and paused playback")
    }

    private static func checkChatPlayback(_ app: AppModel) async throws {
        let size = WindowMetrics.agentInitialSize
        let frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scene = OnboardingScene(app: app, visit: OnboardingVisit(.ai), playing: true)
        let start = ProcessInfo.processInfo.systemUptime
        let host = NSHostingView(rootView: scene.frame(width: frame.width, height: frame.height))
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        var times = [String: Double]()
        var reply: TranscriptMarkerNSView?
        var anchor: NSPoint?
        var samples = 0
        while ProcessInfo.processInfo.systemUptime - start < 9 {
            try await pause(40)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let markers = views(TranscriptMarkerNSView.self, host)
            func marker(_ id: String) -> TranscriptMarkerNSView? { markers.first { $0.identifier?.rawValue == id } }
            guard !window.isVisible, !NSApp.isActive, Keychain.systemOperationCount == 0,
                  views(ComposerTextView.self, host).allSatisfy({ $0.string.isEmpty }) else { throw Failure("Chat isolation") }
            if marker("transcript-reply-prompt") != nil && times["sent"] == nil { times["sent"] = elapsed }
            if marker("transcript-item-schedule") != nil {
                if times["card"] == nil { times["card"] = elapsed }
            } else if marker("transcript-group-schedule") != nil && times["loading"] == nil {
                times["loading"] = elapsed
            }
            guard let current = marker("transcript-reply-reply") else {
                if reply != nil { times["reset"] = elapsed; break }
                continue
            }
            let rect = current.convert(current.bounds, to: host)
            let point = NSPoint(x: rect.minX, y: host.isFlipped ? rect.minY : rect.maxY)
            if reply == nil {
                reply = current
                anchor = point
                times["stream"] = elapsed
            }
            let width = ChatCardTokens.standardMaxWidth - 2 * ChatCardTokens.horizontalPadding
            guard reply === current, let anchor, abs(point.x - anchor.x) <= 1, abs(point.y - anchor.y) <= 1,
                  abs(rect.width - width) <= 1, frame.contains(rect) else {
                throw Failure("Reply moved at \(elapsed) anchor=\(String(describing: anchor)) rect=\(rect) same=\(reply === current)")
            }
            samples += 1
        }
        guard let sent = times["sent"], let loading = times["loading"], let card = times["card"],
              let stream = times["stream"], let reset = times["reset"], sent <= 0.3, sent < loading,
              loading < card, card < stream, reset > 7, samples > 45 else { throw Failure("Chat playback \(times)") }
        print("PASS live chat \(times), stable reply marker and bounds across \(samples) samples")
    }

    private static func checkScripts(_ app: AppModel) throws {
        try checkListTransactions(app)
        typealias Session = OnboardingLauncherPreview.Session
        let welcome = OnboardingCue.script(for: .welcome).map(\.frame)
        var pages = [OnboardingFrame.Page]()
        for frame in welcome + welcome.prefix(1) where pages.last != frame.page { pages.append(frame.page) }
        for step in [OnboardingFlow.Step.welcome, .shortcut, .permissions, .ready] {
            let hold = OnboardingCue.script(for: step)[0].hold
            guard (.milliseconds(250)...Duration.milliseconds(400)).contains(hold) else { throw Failure("Late start") }
        }
        guard pages == [.launcher, .clipboard, .launcher, .actions, .launcher],
              welcome.starts(with: [.home(0), .clipboard(0), .clipboard(1), .clipboard(2)]),
              welcome.suffix(4) == [.home(1), .actions(0), .actions(1), .actions(2)] else {
            throw Failure("Welcome loop")
        }
        let home = Session(app: app, step: .welcome, frame: .home(1))
        let clipboard = Session(app: app, step: .welcome, frame: .clipboard(1))
        let actions = Session(app: app, step: .welcome, frame: .actions(2))
        guard home.model.results[home.model.selection].target.identifier == "systemActions",
              home.model.results.first?.target.identifier == "clipboard",
              clipboard.clipboard?.selection == 1, clipboard.clipboard?.items.count == 6,
              clipboard.clipboard?.items[2].kind == .image, clipboard.clipboard?.hasMore == false,
              actions.model.filter == .systemActions, actions.model.selection == 2,
              actions.model.results.count >= 3, actions.model.results.allSatisfy({ $0.target.kind == "system-action" })
        else { throw Failure("Welcome destinations") }

        let shortcut = Session(app: app, step: .shortcut, frame: .home(0))
        var answers = [String]()
        for cue in OnboardingCue.script(for: .shortcut) {
            shortcut.display(cue.frame)
            guard !shortcut.model.results.isEmpty else { throw Failure("Empty search frame") }
            if let calculation = shortcut.model.calculation { answers.append(calculation.result.replacingOccurrences(of: ",", with: "")) }
        }
        guard answers.suffix(2) == ["384", "4096"] else { throw Failure("Calculator \(answers)") }

        let windows = Session(app: app, step: .permissions, frame: .window(.leftHalf))
        var commands = [WindowTilingCommandID]()
        for cue in OnboardingCue.script(for: .permissions) {
            windows.display(cue.frame)
            guard case .window(let id) = cue.frame,
                  windows.model.selectedSplitResult?.target.identifier == id.rawValue else { throw Failure("Tiling selection") }
            commands.append(id)
        }
        guard commands.starts(with: [.leftHalf, .rightHalf, .topHalf, .topLeftQuarter]) else { throw Failure("Tiling sequence") }

        let chat = OnboardingConversation()
        let script = OnboardingCue.script(for: .ai)
        var prior = ""
        let duration = script.reduce(Duration.zero) { $0 + $1.hold }
        let stream = script.dropFirst(3).dropLast().reduce(Duration.zero) { $0 + $1.hold }
        guard chat.items == [chat.prompt], chat.draft.isEmpty,
              script.prefix(3).map(\.frame) == [.chat(.sent), .chat(.loading), .chat(.schedule)],
              script.last?.frame == .chat(.complete), script[0].hold <= .milliseconds(200),
              (.milliseconds(800)...Duration.milliseconds(1200)).contains(script[1].hold),
              (.milliseconds(2500)...Duration.milliseconds(3500)).contains(stream),
              (.seconds(7)...Duration.seconds(8)).contains(duration) else { throw Failure("Chat timing \(duration), \(stream)") }
        for cue in script {
            guard case .chat(let phase) = cue.frame else { throw Failure("AI timeline") }
            chat.display(phase)
            let groups = Transcript.makeGroups(from: chat.items, model: chat)
            guard chat.draft.isEmpty, chat.items.first == chat.prompt else { throw Failure("Chat opening") }
            switch phase {
            case .sent:
                guard chat.items.count == 1, chat.waitingTurn == nil else { throw Failure("Send") }
            case .loading:
                guard chat.waitingTurn?.taskID == chat.schedule.id, groups.last?.id == chat.schedule.id,
                      groups.last?.showsThinkingIndicator == true, groups.last?.content.isEmpty == true,
                      groups.last?.tools.first?.toolName == chat.schedule.toolName else { throw Failure("Thinking dots") }
            case .schedule:
                guard chat.items == [chat.prompt, chat.schedule], chat.schedule.resultCard?.kind == .calendarSchedule,
                      chat.schedule.resultCard?.rows.count == 2, chat.waitingTurn == nil,
                      groups.last?.content == [chat.schedule] else { throw Failure("Schedule") }
            case .reply(let text):
                guard chat.isGenerating, chat.items.last?.id == "reply", text.hasPrefix(prior),
                      text.count > prior.count, chat.items.last?.text == text, groups.last?.hasStreamingReply == true,
                      ChatTranscriptBubbleLayout.resolve(groups).last?.itemGroupings.first?.connectsAbove == true,
                      text.components(separatedBy: "**").count % 2 == 1, !text.hasSuffix("• ") else { throw Failure("Stream") }
                prior = text
            case .complete:
                guard !chat.isGenerating, prior.contains("10:30"), prior.contains("13:30"),
                      chat.items.last?.text == prior, chat.items.last?.id == "reply",
                      groups.last?.hasStreamingReply == false else { throw Failure("Reply completion") }
            }
        }
        chat.display(.sent)
        guard chat.items == [chat.prompt], chat.draft.isEmpty, chat.waitingTurn == nil else { throw Failure("Chat reset") }
        let ready = Session(app: app, step: .ready, frame: .home(0))
        let ids = ready.model.results.prefix(6).map { $0.target.identifier }
        guard ids == ["clipboard", "ai", "notepad", "windows", "files", "calculator"],
              ready.clipboard == nil, !ready.presentation.isClipboard,
              OnboardingCue.script(for: .ready).allSatisfy({ $0.frame.page == .launcher }) else {
            throw Failure("Ready \(ids)")
        }
        print("PASS all five scripts, nested pages, calculator, quarters, sent to reply and ready commands, loop \(duration), stream \(stream)")
    }

    private static func captureCues(_ step: OnboardingFlow.Step, _ root: NSView, _ flow: OnboardingFlow) async throws {
        let frames: [(String, OnboardingFrame)]
        switch step {
        case .welcome: frames = [("subpage", .clipboard(1)), ("clipboard", .clipboard(2)), ("actions", .actions(1))]
        case .shortcut: frames = [("calculation", .home(0, "128*32"))]
        case .permissions: frames = [("quarter", .window(.topLeftQuarter))]
        case .ai:
            let stream = OnboardingCue.script(for: .ai).dropFirst(3).dropLast()
            frames = [("sent", .chat(.sent)), ("loading", .chat(.loading)), ("schedule", .chat(.schedule)),
                      ("streaming-mid", stream[stream.startIndex + stream.count / 2].frame), ("streaming-done", .chat(.complete))]
        case .ready: return
        }
        defer { flow.visit.previewFrame = .still(for: step) }
        let script = OnboardingCue.script(for: step)
        for (name, frame) in frames {
            guard script.contains(where: { $0.frame == frame }) else { throw Failure("Unreachable cue " + name) }
            flow.visit.previewFrame = frame
            try await pause(400)
            if frame.page == .clipboard && views(ClipboardCardMouseView.self, root).isEmpty { throw Failure("Clipboard rows") }
            try await onboardingCapture(root, "onboarding-step\(step.rawValue + 1)-\(name)-light@2x", step: step)
        }
    }

    private static func checkNavigationKeys(_ window: NSWindow, flow: OnboardingFlow) throws {
        for (key, step) in [(36, OnboardingFlow.Step.shortcut), (53, .welcome)] {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: "",
                                             charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key))
            else { throw Failure("Navigation key") }
            window.sendEvent(event)
            guard flow.step == step else { throw Failure("Navigation key \(key)") }
        }
    }

    /// Exercise the real particle artwork and aperture at fixed times without ordering a desktop panel.
    private static func checkOpening(_ window: NSWindow, flow: OnboardingFlow, style: String) async throws {
        guard let root = window.contentView, let layer = root.layer,
              var art = OnboardingLaunchArt(screen: root.bounds, window: root.bounds) else {
            throw Failure("Missing particle artwork")
        }
        let host = NSHostingView(rootView: art)
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.frame = root.bounds
        root.addSubview(host)
        let aperture = CALayer()
        aperture.backgroundColor = NSColor.black.cgColor
        aperture.cornerCurve = .continuous
        guard let surface = root.subviews.first, surface !== host, let content = surface.layer else {
            throw Failure("Missing opening surface")
        }
        let mask = content.mask
        let originalBackground = layer.backgroundColor
        layer.backgroundColor = nil
        defer {
            host.removeFromSuperview()
            content.mask = mask
            layer.backgroundColor = originalBackground
            flow.contentOpacity = 1
        }
        let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        for (phase, time) in [("intake", 0.29), ("logo", 0.82), ("expand", 0.94),
                              ("land", OnboardingLaunchFrame.duration)] {
            let frame = OnboardingLaunchFrame(elapsed: time)
            flow.contentOpacity = frame.content
            art.frame = frame
            host.rootView = art
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            aperture.frame = frame.opening(in: content.bounds, from: center)
            aperture.cornerRadius = frame.radius
            aperture.opacity = Float(frame.background)
            content.mask = aperture
            CATransaction.commit()
            try await pause(110)
            try await onboardingCapture(root, "intro-" + phase + "-" + style + "@2x")
        }
        print("PASS offscreen particle intake, logo, expansion and landing " + style)
    }

    private static func glassSizes(_ layer: CALayer) -> [CGSize] {
        let kind = String(describing: Swift.type(of: layer))
        if kind.contains("Glass") || kind.contains("SDF") { return [layer.bounds.size] }
        return (layer.sublayers ?? []).flatMap { glassSizes($0) }
    }

    private static func checkTransparentScene(_ step: OnboardingFlow.Step, app: AppModel, style: String) async throws {
        let frame = NSRect(origin: .zero, size: OnboardingLayout.size)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: style == "dark" ? .darkAqua : .aqua)
        defer { window.close() }
        let previous = DSSettingsMeasurement.record
        var scene = CGRect.zero
        DSSettingsMeasurement.record = { role, rect in
            if role == "onboardingScene" { scene = rect }
        }
        defer { DSSettingsMeasurement.record = previous }
        let visit = OnboardingVisit(step)
        visit.previewFrame = .still(for: step)
        let host = NSHostingView(rootView: OnboardingHeroStageView(app: app, visit: visit))
        host.sizingOptions = []
        host.frame = frame
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await pause(240)
        let image = try OffscreenWindowRenderer.capture(window)
        if let path = ProcessInfo.processInfo.environment["ASKY_ONBOARDING_IMAGES"] {
            let file = "scene-step\(step.rawValue + 1)-\(style)@2x.png"
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: file))
        }
        guard let layer = host.layer, glassSizes(layer).isEmpty else {
            throw Failure("Unexpected Liquid Glass in frosted scene \(step)")
        }
        // Measure the actual product view in global points, before the viewport
        // mask. A compressed layout or scale transform must fail even if it bleeds.
        let native = step == .ai
            ? CGSize(width: WindowMetrics.agentInitialSize.width, height: WindowMetrics.agentInitialSize.height)
            : CGSize(width: WindowMetrics.launcherWidth, height: LauncherLayout.expandedHeight)
        let anchor = CGPoint(x: step == .welcome ? 494 : (step == .ai ? 664 : 592), y: step == .ai ? 60 : 84)
        let expected = step == .ai ? CGSize(width: 560, height: 680) : CGSize(width: 750, height: 480)
        guard native == expected, scene.size == native, scene.width / expected.width == 1, scene.origin == anchor, scene.maxX >= frame.maxX + DSRadius.window,
              (image.colorAt(x: image.pixelsWide - 1, y: 480)?.alphaComponent ?? 0) > 0.1 else {
            throw Failure("Expected native \(step) \(native) at \(anchor) bleeding past the right edge, got \(scene)")
        }
        print("PASS \(step) \(style) frame=\(scene) scale=\(scene.width / native.width) bleed=\(scene.maxX - frame.maxX)")
        if step != .ai {
            guard let field = views(CompletionTextField.self, host).first, !field.isEditable,
                  field.font?.pointSize == LauncherLayout.inputFontSize,
                  field.convert(field.bounds, to: host).size == field.bounds.size else {
                throw Failure("Scaled or interactive launcher input in \(step)")
            }
            var current = field.layer
            while let layer = current {
                guard !layer.shouldRasterize || layer.rasterizationScale >= window.backingScaleFactor else {
                    throw Failure("Low resolution rasterization in \(step)")
                }
                current = layer.superlayer
            }
            if step == .ready {
                guard field.stringValue.isEmpty, views(ClipboardCardMouseView.self, host).isEmpty else {
                    throw Failure("Expected the expanded Launcher home")
                }
            }
            print("PASS native input \(step) scale=1 backing=\(window.backingScaleFactor) font=\(LauncherLayout.inputFontSize)")
        }
        // The scene spans the canvas but leaves the entire left column transparent.
        for x in [10, 800, image.pixelsWide - 10] {
            for y in [10, image.pixelsHigh - 10] {
                guard let alpha = image.colorAt(x: x, y: y)?.alphaComponent, alpha < 0.06 else {
                    throw Failure("Opaque stage background \(step) \(style)")
                }
            }
        }
        guard (image.colorAt(x: 800, y: 480)?.alphaComponent ?? 1) < 0.02,
              (image.colorAt(x: 1400, y: 480)?.alphaComponent ?? 0) > 0.1,
              (image.colorAt(x: 1400, y: 1250)?.alphaComponent ?? 1) < 0.2 else {
            throw Failure("Scene margin or fade \(step)")
        }
        guard !window.isVisible, !NSApp.isActive else { throw Failure("Visible scene") }
        print("PASS transparent scene \(step) \(style)")
    }

    private static func checkPage(_ step: OnboardingFlow.Step, root: NSView) throws {
        let title = try onboardingFrame("onboarding-title", root)
        let detail = try onboardingFrame("onboarding-detail", root)
        let next = try onboardingFrame("onboarding-next", root)
        _ = try onboardingFrame("onboarding-close", root)
        guard let close = element("onboarding-close", root) as? NSButton,
              let stack = close.superview as? NSStackView,
              stack.arrangedSubviews.compactMap({ ($0 as? NSButton)?.isEnabled }) == [true, false, false],
              root.window?.styleMask.contains(.miniaturizable) == false,
              root.window?.styleMask.contains(.resizable) == false,
              !(root.window?.firstResponder is NSTextView) else { throw Failure("Window buttons or focus") }
        guard abs(title.minX - 64) <= 1, abs(detail.minX - 64) <= 1, detail.maxX <= 545,
              title.maxX <= 545, title.minY >= detail.maxY, next.height == 44 else {
            throw Failure("Column or navigation \(step) \(title) \(detail) \(next)")
        }
        let sizes = root.layer.map { glassSizes($0) } ?? []
        let native = WindowSurface.usesNativeGlass(for: .control)
        guard sizes.contains(next.size) == native,
              step == .welcome || sizes.contains(CGSize(width: 40, height: 40)) == native else {
            throw Failure("Glass controls \(step) expected native=\(native) \(next.size) found \(sizes)")
        }
        if step == .welcome {
            let secondary = try onboardingFrame("onboarding-import", root)
            guard next.minX == 66, secondary.height == 44, abs(secondary.minX - next.maxX - 12) <= 1,
                  secondary.maxX <= 545 else { throw Failure("Welcome actions \(secondary) / \(next)") }
        } else {
            let back = try onboardingFrame("onboarding-back", root)
            guard back.size == CGSize(width: 40, height: 40), abs(back.midY - next.midY) <= 0.5,
                  next.maxX == 1180 else { throw Failure("Footer \(back) / \(next)") }
        }
        switch step {
        case .shortcut:
            _ = try onboardingFrame("settings-launch-at-login", root)
        case .permissions:
            let first = try onboardingFrame("onboarding-accessibility", root)
            let last = try onboardingFrame("onboarding-full-disk", root)
            guard first.maxX == last.maxX, first.height == 28, last.height == 28, abs(first.midY - last.midY - 68) <= 0.5 else {
                throw Failure("Permission actions \(first) and \(last)")
            }
        case .ai:
            let ids = LocalAIProvider.allCases.map { "onboarding-action-" + $0.rawValue } + ["onboarding-add-provider"]
            let first = try onboardingFrame(ids[0], root)
            for (index, id) in ids.enumerated() {
                let frame = try onboardingFrame(id, root)
                let right = CGFloat(282 + index % 2 * 246)
                guard frame.height == 28, abs(frame.maxX - right) <= 1,
                      abs(first.midY - CGFloat(index / 2 * 70) - frame.midY) <= 1 else {
                    throw Failure("Provider action \(id) \(frame)")
                }
            }
        case .ready:
            for link in OnboardingLink.allCases {
                let row = try onboardingFrame("onboarding-link-" + link.rawValue, root)
                guard row.width == 480, row.minY > 76 else { throw Failure("Link \(link) \(row)") }
            }
        case .welcome: break
        }
    }

    private static func onboardingCapture(_ root: NSView, _ name: String, step: OnboardingFlow.Step? = nil) async throws {
        guard let window = root.window, !window.isVisible, !NSApp.isActive else { throw Failure("Offscreen window") }
        let image = try OffscreenWindowRenderer.capture(window)
        guard image.pixelsWide == 2400, image.pixelsHigh == 1360,
              !NSApp.isActive, Keychain.systemOperationCount == 0 else { throw Failure("Capture \(name)") }
        if let path = ProcessInfo.processInfo.environment["ASKY_ONBOARDING_IMAGES"] {
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: name + ".png"))
        }
        guard let step else { return }
        try checkPage(step, root: root)
        for id in ["onboarding-title", "onboarding-detail"] {
            try checkTextContrast(image, in: onboardingFrame(id, root), name: name + " " + id)
        }
        var levels: [CGFloat] = []
        for y in stride(from: 240, through: 980, by: 10) {
            for x in stride(from: 1310, through: 2200, by: 10) {
                if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    levels.append(color.greenComponent)
                }
            }
        }
        guard let low = levels.min(), let high = levels.max(), high - low > 0.18,
              (levels.reduce(0, +) / CGFloat(levels.count) < 0.5) == name.contains("dark") else {
            throw Failure("Missing UI or wrong scene appearance \(name)")
        }
    }

    private static func checkTextContrast(_ image: NSBitmapImageRep, in rect: CGRect, name: String) throws {
        func linear(_ component: CGFloat) -> CGFloat {
            component < 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        var samples = [CGFloat]()
        for y in stride(from: Int(rect.minY * 2), to: Int(rect.maxY * 2), by: 2) {
            for x in stride(from: Int(rect.minX * 2), to: Int(rect.maxX * 2), by: 2) {
                guard let color = image.colorAt(x: x, y: image.pixelsHigh - y - 1)?.usingColorSpace(.sRGB) else { continue }
                samples.append(0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                               + 0.0722 * linear(color.blueComponent))
            }
        }
        guard samples.count > 100 else { throw Failure("Missing text " + name) }
        samples.sort()
        let tail = samples.count / 100
        let ratio = (samples[samples.count - tail - 1] + 0.05) / (samples[tail] + 0.05)
        print("Contrast \(name) \(ratio)")
        guard ratio >= 4.5 else { throw Failure("Contrast \(name) \(ratio) at \(rect)") }
    }

    private static func onboardingImport(_ app: AppModel, _ root: NSView, _ name: String) async throws {
        let folder = app.store.root
        let archive = folder.appending(path: RaycastFixture.fileName)
        try RaycastFixture.archive().write(to: archive)
        let toast = app.settingsToast
        func select(_ url: URL) async throws {
            SettingsFileSelectionFixture.url = url
            try await click("onboarding-import", root)
            try await wait("Onboarding dialog") { !views(SettingsDialogOverlay.self, root).isEmpty }
        }
        func dialog() throws -> SettingsDialogOverlay {
            root.layoutSubtreeIfNeeded()
            guard let overlay = views(SettingsDialogOverlay.self, root).first, overlay.window === root.window
                else { throw Failure("Missing onboarding dialog") }
            guard overlay.bounds.contains(overlay.card.frame) else {
                throw Failure("Onboarding dialog \(overlay.card.frame) outside \(overlay.bounds)")
            }
            return overlay
        }
        func confirm() throws {
            SettingsControlRegression.press("settings-dialog-submit", in: try dialog())
        }
        func cancel() async throws {
            try await click("settings-dialog-close", root)
            try await wait("Cancelled preview") { views(SettingsDialogOverlay.self, root).isEmpty }
        }
        func unlock(_ password: String) async throws {
            try await wait("Password field") { views(NSSecureTextField.self, root).first?.currentEditor() != nil }
            guard let field = views(NSSecureTextField.self, try dialog()).first,
                  let editor = field.currentEditor() as? NSTextView else { throw Failure("Password editor") }
            editor.insertText(password, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await pause(60)
            let count = toast.presentationCount
            try confirm()
            for _ in 0..<600 {
                if password == RaycastFixture.password {
                    if element("backup-section-snippets", root) != nil, views(NSSecureTextField.self, root).isEmpty { return }
                } else if toast.presentationCount > count, toast.current?.kind == .error { return }
                try await pause(50)
            }
            throw Failure("Onboarding unlock timeout")
        }
        func commit() async throws {
            try confirm()
            try await wait("Restore success") {
                views(SettingsDialogOverlay.self, root).isEmpty && toast.current?.kind == .success
            }
            try await pause(350)
            guard let probe = element("settings-status-toast-surface", root) as? NSView,
                  abs(probe.bounds.height - 40) < 0.5 else { throw Failure("40 pt import feedback") }
            toast.dismiss()
        }
        let baseline = app.preferences
        let plain = folder.appending(path: "Unencrypted.rayconfig")
        try RaycastFixture.container(RaycastFixture.gzip(#"{"schemaVersion":3}"#),
                                     body: RaycastFixture.gzip(RaycastFixture.json)).write(to: plain)
        try await select(plain)
        try await wait("Unencrypted preview") { element("backup-section-snippets", root) != nil }
        guard views(NSSecureTextField.self, root).isEmpty, toast.current == nil else { throw Failure("Unexpected unlock") }
        try await cancel()
        try await select(archive)
        try await pause(200)
        try await onboardingCapture(root, name + "-6")
        try await cancel()
        guard toast.current == nil, app.preferences == baseline, app.snippets.isEmpty else { throw Failure("Cancel unlock") }
        try await select(archive)
        try await unlock("incorrect")
        // The presenter mounts its hosting view on the next main-actor turn.
        let passwordDialog = try dialog()
        try await wait("Password feedback above the dialog") {
            root.subviews.last !== passwordDialog && element("settings-status-toast-surface", root) != nil
        }
        guard toast.current?.message == L10n.text("密码错误或文件已损坏"),
              app.preferences == baseline, app.snippets.isEmpty else { throw Failure("Wrong password") }
        try await unlock(RaycastFixture.password)
        try await pause(450)
        try await onboardingCapture(root, name + "-7")
        let review = try dialog()
        for section in ["clipboard", "snippets", "quicklinks", "commands"] {
            guard let item = element("backup-section-" + section, review) as AnyObject?,
                  let frame = item.accessibilityFrame?(), !frame.isEmpty,
                  let rect = root.window?.convertFromScreen(frame), review.card.frame.contains(rect)
            else { throw Failure("Clipped section " + section) }
        }
        try await cancel()
        guard app.preferences == baseline, app.snippets.isEmpty, toast.current == nil else { throw Failure("Cancelled restore") }
        try await select(archive)
        try await unlock(RaycastFixture.password)
        try await click("backup-section-commands", root)
        try await commit()
        guard app.snippets.count == 2, app.preferences.quicklinks.first?.keyword == "rql",
              app.preferences.commandKeywords == baseline.commandKeywords,
              ClipboardStore(app.store).recent(limit: 10).isEmpty else { throw Failure("Selected Raycast sections") }

        let file = folder.appending(path: "Asky.json")
        let source = try AppModel(root: folder.appending(path: "source"))
        guard source.keychain.isIsolated else { throw Failure("Backup source isolation") }
        source.upsertSnippet(Snippet(name: "Native", content: "Imported"))
        try ConfigurationBackupService.exportToFile(url: file, from: source, sections: [.snippets])
        try await select(file)
        try await wait("Native section") { element("backup-section-snippets", root) != nil }
        try await commit()
        guard app.snippets.map(\.name) == ["Native"] else { throw Failure("Native restore") }

        for (section, json) in [
            ("snippets", #"[{"name":"Plain","text":"Standalone"}]"#),
            ("quicklinks", #"[{"name":"Docs","link":"https://example.org/docs"}]"#)
        ] {
            let url = folder.appending(path: section + ".json")
            try Data(json.utf8).write(to: url)
            try await select(url)
            try await wait(section) { element("backup-section-" + section, root) != nil }
            try await commit()
        }
        guard app.snippets.contains(where: { $0.name == "Plain" }),
              app.preferences.quicklinks.contains(where: { $0.name == "Docs" }) else { throw Failure("Standalone JSON") }
        let newer = #"{"schemaVersion":999,"snippets":[{"name":"Invalid","text":"Not a standalone export"}]}"#
        try Data(newer.utf8).write(to: file)
        SettingsFileSelectionFixture.url = file
        try await click("onboarding-import", root)
        try await wait("Reject unsupported backup") { toast.current?.kind == .error }
        guard views(SettingsDialogOverlay.self, root).isEmpty,
              !app.snippets.contains(where: { $0.name == "Invalid" }) else { throw Failure("Backup fallback") }
        toast.dismiss()
        print("PASS onboarding native backup, Raycast retry, cancel, selection, standalone JSON and 40 pt toast")
    }
}
