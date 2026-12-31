import AgentHost
import Contracts
import NaturalLanguage
import SwiftUI
import ToolService
import Translation

@MainActor
protocol QuickActionSelection {
    var text: String { get }
    var keepFocused: NSRunningApplication? { get }
    var canReplace: Bool { get }
    func replace(with result: String) async -> Bool
}

extension ClipboardPasteTarget.Selection: QuickActionSelection {}

@MainActor @Observable
final class QuickActionRunner {
    private var task: Task<Void, Never>?
    private var panel: QuickActionPanel?
    private let outsideClick = OutsideClickDismissal()
    private var anchor = NSRect.zero
    private weak var app: AppModel?
    private var selection: (any QuickActionSelection)?
    #if DEBUG
    // Exercise the normal generation, keyboard and dismissal paths without
    // reading the system selection or installing a global keyboard tap.
    @ObservationIgnored private var replay: (NativeModelClient, (QuickActionPanel) -> Void)?

    func runOffscreen(_ action: QuickAction, selection: any QuickActionSelection, app: AppModel,
                      client: NativeModelClient, mounted: @escaping (QuickActionPanel) -> Void) {
        dismiss()
        self.app = app
        self.action = action
        self.selection = selection
        replay = (client, mounted)
        generate(replace: action.replacesSelection)
    }
    #endif
    private(set) var action = QuickAction()
    private(set) var result = ""
    private(set) var message = ""
    private(set) var running = false
    var isActive: Bool { running || panel != nil }
    private(set) var recovery: SettingsTab?
    private var insertWhenReady = false
    private var insertion: QuickActionKeyboard.Insertion {
        guard !result.isEmpty, action.preset != .summarize, selection?.canReplace == true else { return .unavailable }
        if !message.isEmpty { return .failed }
        return running ? .streaming : .ready
    }
    private(set) var changes: QuickActionDiff?
    private(set) var comparing = false
    private(set) var focused: LocalShortcutAction?
    private(set) var matchesActiveAppearance = false
    var keyboard: QuickActionKeyboard {
        QuickActionKeyboard(preferences: app?.preferences ?? SettingsPreferences(),
                            compare: changes != nil && !running, retry: selection != nil && !running,
                            settings: recovery != nil, copy: !running && !result.isEmpty, insertion: insertion)
    }

    func perform(_ command: LocalShortcutAction) {
        guard command == .quickEscape || keyboard.actions.contains(command) else { return }
        switch command {
        case .quickEscape: dismiss()
        case .quickInsert: replaceSelection()
        case .quickCopy: copy()
        case .quickRetry: generate()
        case .quickCompare: comparing.toggle()
        case .settings: openSettings()
        default: break
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let intent = keyboard.intent(for: event, focused: focused) else { return false }
        switch intent {
        case .invoke(let command): perform(command)
        case .insertWhenReady: insertWhenReady = true
        case .focus(let command): focused = command
        case .scroll(let key): panel?.scroll(key)
        case .consume: break
        }
        return true
    }

    func run(_ action: QuickAction, target: ClipboardPasteTarget, app: AppModel) {
        dismiss()
        self.app = app
        self.action = action
        anchor = NSRect(origin: target.capturedPointerLocation ?? NSEvent.mouseLocation, size: .zero)
        task = Task {
            guard !Task.isCancelled else { return }
            do {
                let snapshot = try await target.captureSelection()
                guard !Task.isCancelled else { return }
                if let bounds = snapshot.screenBounds,
                   QuickActionBubble.screen(for: bounds) != nil {
                    anchor = bounds
                }
                guard snapshot.text.utf8.count <= 32_768 else {
                    return fail(L10n.text("选中文本超过 32 KB，请缩短后重试", table: .quickActions))
                }
                guard !snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return fail(L10n.text("未读取到选中文本", table: .quickActions))
                }
                selection = snapshot
                generate(replace: action.replacesSelection)
            } catch {
                guard !Task.isCancelled else { return }
                if case ClipboardPasteTarget.SelectionError.accessibilityRequired = error {
                    return fail(L10n.text("需要辅助功能权限"), recovery: .permissions)
                }
                if case ClipboardPasteTarget.SelectionError.weChatSelectionUnavailable = error {
                    if let shortcut = action.shortcut, app.quickActionHotKeyErrors[action.id] == nil {
                        return fail(L10n.format("请在微信中选中文字后直接按 %@", table: .quickActions, shortcut.label))
                    }
                    return fail(L10n.text("请为此操作设置全局快捷键，在微信中直接使用", table: .quickActions), recovery: .quickActions)
                }
                fail(L10n.text("未读取到选中文本", table: .quickActions))
            }
        }
    }

    func presentationOutcome() async -> OpenRouteOutcome {
        guard let starting = task else { return .notFound }
        await starting.value
        guard !starting.isCancelled else { return .cancelled }
        if recovery == .permissions { return .permissionDenied("accessibility") }
        if !message.isEmpty { return .failed(message) }
        return panel?.isVisible == true ? .opened : .pending
    }

    func generate(replace: Bool = false) {
        guard !running, let app, let selection else { return }
        let settings = app.preferences.quickActions
        let action = action
        focused = nil
        changes = nil
        comparing = false
        running = true
        message = ""
        recovery = nil
        result = ""
        insertWhenReady = replace
        present()
        task = Task {
            guard !Task.isCancelled else { return }
            do {
                let output: String
                if action.preset == .translate, settings.useAppleTranslation {
                    guard #available(macOS 26, *) else {
                        return fail(L10n.text("请检查 Apple 翻译的语言包或切换到 AI 模型", table: .quickActions), recovery: .quickActions)
                    }
                    do {
                        output = try await Self.translate(selection.text, to: settings.targetLanguage)
                    } catch {
                        guard !Task.isCancelled else { return }
                        return fail(L10n.text("请检查 Apple 翻译的语言包或切换到 AI 模型", table: .quickActions), recovery: .quickActions)
                    }
                } else {
                    guard let (client, config) = try await model(for: action, settings: settings, app: app) else { return }
                    try Task.checkCancellation()
                    let prompt = action.preset == .translate
                        ? "Translate the text to \(settings.targetLanguage). Preserve formatting and line breaks."
                        : action.instructions
                    let (stream, continuation) = AsyncStream<String>.makeStream()
                    let tag = AgentReplyTag.sourceTag(for: selection.text)
                    let preview = Task { @MainActor in
                        var snapshot = ""
                        for await delta in stream {
                            guard !Task.isCancelled else { break }
                            snapshot += delta
                            self.result = AgentReplyProtocol.transformed(snapshot, tag: tag, streaming: true)
                        }
                    }
                    defer { continuation.finish(); preview.cancel() }
                    output = try await withTaskCancellationHandler {
                        try await client.transform(config: config, instructions: prompt, selection: selection.text) {
                            continuation.yield($0)
                        }
                    } onCancel: { continuation.finish(); preview.cancel() }
                }
                try Task.checkCancellation()
                guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NativeModelError.failure(.emptyResponse)
                }
                result = output
                focused = nil
                running = false
                if insertWhenReady && insertion == .ready {
                    replaceSelection()
                } else if action.preset == .grammar || action.preset == .rewrite {
                    changes = QuickActionDiff(before: selection.text, after: output)
                    comparing = changes?.inlineByDefault == true
                }
            } catch {
                guard !Task.isCancelled else { return }
                fail(NativeModelError.userMessage(for: error), recovery: .model)
            }
        }
    }

    private func model(for action: QuickAction, settings: QuickActionSettings, app: AppModel) async throws
        -> (NativeModelClient, RuntimeLaunchConfig)? {
        #if DEBUG
        if let replay {
            return (replay.0, RuntimeLaunchConfig(baseURL: "https://example.test/v1", model: "mock", apiKey: "mock"))
        }
        #endif
        let choice = settings.modelChoice(for: action)
        if let profile = app.modelProfileCatalog.profiles.first(where: { $0.id == choice.profileID }),
           let provider = profile.configuration.localProvider,
           let name = choice.modelName, name != profile.configuration.modelName {
            await app.loadLocalModels(for: provider)
            try Task.checkCancellation()
        }
        guard let cfg = app.configuration(for: choice) else {
            fail(L10n.text("尚未配置模型"), recovery: choice.profileID.isEmpty ? .model : .quickActions)
            return nil
        }
        let config = try await app.launchConfiguration(for: cfg,
            effort: action.profileID.isEmpty ? settings.effort : nil)
        return (NativeModelClient(), config)
    }

    func replaceSelection() {
        guard insertion == .ready, let selection else { return }
        running = true
        let output = result
        // Release the nonactivating panel's key focus before rechecking the
        // original editor. It must own the selection during the actual write.
        hidePanel()
        task = Task {
            guard !Task.isCancelled else { return }
            let inserted = await selection.replace(with: output)
            guard !Task.isCancelled else { return }
            if inserted {
                dismiss()
            } else {
                running = false
                message = L10n.text("无法替换原选区，请复制结果", table: .quickActions)
                present()
            }
        }
    }

    func copy() {
        if ToolService.copyPluginText(result) { dismiss() }
    }

    func openSettings() {
        guard let recovery, let app else { return }
        dismiss()
        app.settingsRouter.navigate(to: .tab(recovery))
        app.openSettings()
    }

    private func hidePanel() {
        outsideClick.hide()
        panel?.onBlur = {}
        panel?.onActiveAppearanceChange = { _ in }
        panel?.remove()
        panel = nil
        focused = nil
        matchesActiveAppearance = false
    }

    func dismiss() {
        task?.cancel()
        task = nil
        hidePanel()
        comparing = false
        changes = nil
        selection = nil
        #if DEBUG
        replay = nil
        #endif
        action = QuickAction()
        running = false
        insertWhenReady = false
        result = ""
        message = ""
        recovery = nil
    }

    private func fail(_ message: String, recovery: SettingsTab? = nil) {
        self.message = message
        self.recovery = recovery
        running = false
        result = ""
        present()
    }

    private func present() {
        guard panel == nil else { return }
        let panel = QuickActionPanel()
        panel.handle = { [weak self] event in self?.handle(event) ?? false }
        panel.onBlur = { [weak self] in
            guard let self, !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
            self.dismiss()
        }
        panel.onActiveAppearanceChange = { [weak self] active in self?.matchesActiveAppearance = active }
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        let wantsActiveCompensation = selection?.keepFocused != nil
        matchesActiveAppearance = wantsActiveCompensation
        let content = QuickActionContent(runner: self)
        let size = QuickActionBubble.fittingSize(of: content)
        let corners = QuickActionBubble.corners(size: size, result: result)
        panel.setSurface(content, size: size, cornerRadius: corners.radius, circular: corners.circular)
        panel.matchesActiveAppearance = wantsActiveCompensation
        self.panel = panel
        resize(to: size)
        panel.contentView?.layoutSubtreeIfNeeded()
        #if DEBUG
        if let replay { replay.1(panel); return }
        #endif
        panel.displayIfNeeded()
        panel.show(keepingFocusOn: selection?.keepFocused)
        guard self.panel === panel else { return }
        outsideClick.show(contains: { [weak panel] point in
            panel?.frame.contains(point) == true
        }, dismiss: { [weak self] in self?.dismiss() })
    }

    fileprivate func resize(to size: NSSize) {
        guard let panel, let screen = QuickActionBubble.screen(for: anchor) ?? NSScreen.main,
              size.width > 0, size.height > 0 else { return }
        let frame = QuickActionBubble.frame(size: size, anchor: anchor, visible: screen.visibleFrame)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if let surface = panel.contentView {
            let corners = QuickActionBubble.corners(size: frame.size, result: result)
            WindowSurface.updateCorners(of: surface, radius: corners.radius, circular: corners.circular)
        }
        panel.invalidateShadow()
    }

    @available(macOS 26, *)
    private nonisolated static func translate(_ text: String, to language: String) async throws -> String {
        guard let code = NLLanguageRecognizer.dominantLanguage(for: text) else { throw SelectionFailure.language }
        let source = Locale.Language(identifier: code.rawValue)
        let target = Locale.Language(identifier: language)
        if source.minimalIdentifier == target.minimalIdentifier { return text }
        guard await LanguageAvailability().status(from: source, to: target) == .installed else {
            throw SelectionFailure.language
        }
        return try await TranslationSession(installedSource: source, target: target).translate(text).targetText
    }

    private enum SelectionFailure: Error { case language }
}

private struct QuickActionContent: View {
    let runner: QuickActionRunner

    var body: some View {
        QuickActionBubble(runner: runner, action: runner.action, result: runner.result, message: runner.message,
                          running: runner.running, keyboard: runner.keyboard, changes: runner.changes,
                          comparing: runner.comparing, focused: runner.focused,
                          matchesActiveAppearance: runner.matchesActiveAppearance)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { runner.resize(to: $0) }
    }
}
