import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

final class AgentWindow: NSWindow {
    weak var model: AgentModel?
    private weak var composerTextView: NSTextView?
    private var onComposerFocusApplied: () -> Void = {}
    private var onResetToolbarPointerState: () -> Void = {}
    private var pendingComposerFocus = false

    override var canBecomeKey: Bool { WindowPresentation.allowsAutomaticKeyPromotion(for: self) }
    override var canBecomeMain: Bool { WindowPresentation.allowsAutomaticKeyPromotion(for: self) }

    func registerComposerTextView(_ textView: NSTextView, onFocusApplied: @escaping () -> Void = {}) {
        composerTextView = textView
        onComposerFocusApplied = onFocusApplied
        initialFirstResponder = textView
        if pendingComposerFocus {
            applyComposerFocus()
        }
    }

    func requestComposerFocus() {
        pendingComposerFocus = true
        applyComposerFocus()
    }

    override func becomeKey() {
        super.becomeKey()
        if pendingComposerFocus {
            applyComposerFocus()
        }
    }

    func registerToolbarPointerStateReset(_ action: @escaping () -> Void) {
        onResetToolbarPointerState = action
    }

    func resetToolbarPointerState() {
        onResetToolbarPointerState()
    }

    override func close() {
        ContentPreviewWindow.quick.dismiss(from: self)
        pendingComposerFocus = false
        resetToolbarPointerState()
        super.close()
    }

    override func orderOut(_ sender: Any?) {
        if let id = model?.attachmentHover.id { model?.attachmentHover.update(id, inside: false) }
        ContentPreviewWindow.quick.dismiss(from: self)
        resetToolbarPointerState()
        model?.setReplyPresentationVisible(false)
        super.orderOut(sender)
    }

    func previewImage(_ id: String) {
        guard let model, let editor = composerTextView, editor.window === self,
              attachedSheet == nil, !editor.hasMarkedText() else { return }
        let images = model.attachments.filter { $0.kind == .image }
        guard let index = images.firstIndex(where: { $0.id == id }) else { return }
        let items = AttachmentPreviewOpener.galleryItems(images) { ref in
            model.attachmentThumbnails[ref.id].flatMap(NSImage.init(data:))
        }
        ContentPreviewWindow.quick.show(gallery: items, initialIndex: index, from: editor,
                                        shortcut: LocalShortcutAction.launcherPreview.defaultShortcut)
    }

    // AppKit may try a key equivalent first or deliver the key straight to the text view.
    private func handleComposerShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let model,
              (firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let shortcuts = model.shortcutPreferences
        if shortcuts.shortcut(.increaseReasoningEffort).matches(event) {
            model.stepReasoningEffort(by: 1)
        } else if shortcuts.shortcut(.decreaseReasoningEffort).matches(event) {
            model.stepReasoningEffort(by: -1)
        } else {
            return false
        }
        // Consume even at an endpoint or on a model without adjustable effort.
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleComposerShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if handleComposerShortcut(event) { return }
        endEditingIfOutsideClick(event)
        super.sendEvent(event)
    }

    private func applyComposerFocus() {
        guard let editor = composerTextView, editor.window === self else { return }
        let focused = firstResponder === editor || makeFirstResponder(editor)
        if focused {
            onComposerFocusApplied()
        }
        if focused && isKeyWindow {
            pendingComposerFocus = false
        }
    }
}

@MainActor
final class AgentWindowController: NSObject {
    static let defaultIdleTeardownDelay: Duration = .seconds(60)

    private(set) var window: AgentWindow?
    private var lastFrame: NSRect?
    private var pendingTeardown: UUID?
    private var idleTeardownTask: Task<Void, Never>?
    private let idleTeardownDelay: Duration
    private let presentation: WindowPresentation
    private var restoreAuthenticationWindow = false
    let model: AgentModel

    var hasLoadedWindow: Bool { window != nil }

    init(model: AgentModel, presentation: WindowPresentation,
         idleTeardownDelay: Duration = AgentWindowController.defaultIdleTeardownDelay) {
        self.model = model
        self.presentation = presentation
        self.idleTeardownDelay = idleTeardownDelay
        super.init()
        model.setReplyPresentationVisible(false)
    }

    static func makeWindow(model: any AgentWindowState) -> AgentWindow {
        let w = AgentWindow(contentRect: NSRect(x: 0, y: 0, width: WindowMetrics.agentInitialSize.width,
                                             height: WindowMetrics.agentInitialSize.height),
                         styleMask: [.borderless, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: true)
        w.model = model.runtime
        w.title = "Asky AI"
        w.hasShadow = true
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isOpaque = false
        w.backgroundColor = .clear
        w.animationBehavior = .none
        w.isMovableByWindowBackground = false
        w.level = .normal
        w.collectionBehavior = WindowPresentation.crossDisplayBehavior
        w.minSize = NSSize(width: WindowMetrics.agentMinSize.width, height: WindowMetrics.agentMinSize.height)
        w.maxSize = w.minSize
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AgentView(model: model, close: { [weak w, weak model] in
            model?.runtime?.clearToast()
            w?.close()
        },
            setPinned: { [weak w] pinned in w?.level = pinned ? .floating : .normal }))
        FrostedWindowChrome.install(host, in: w)
        return w
    }

    static func makeSurface<Content: View>(_ host: NSHostingView<Content>, size: NSSize) -> NSView {
        FrostedWindowChrome.makeSurface(host, size: size)
    }

    @discardableResult
    private func ensureWindow() -> AgentWindow {
        cancelIdleTeardown()
        if let existing = window {
            WindowSurface.reconcile(existing)
            return existing
        }
        let w = Self.makeWindow(model: model)
        if let lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(lastFrame) }) {
            w.setFrame(lastFrame, display: false)
        } else {
            w.center()
        }
        observeVisibility(of: w)
        window = w
        return w
    }

    private func observeVisibility(of window: AgentWindow) {
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
        }
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: NSApp)
        }
    }

    @objc private func visibilityChanged(_ notification: Notification) {
        guard let window else { return }
        switch notification.name {
        case NSWindow.willCloseNotification:
            lastFrame = window.frame
            model.setReplyPresentationVisible(false)
            model.voice.cancelIfInWindow()
            scheduleIdleTeardown()
        case NSWindow.willMiniaturizeNotification, NSApplication.didHideNotification:
            model.setReplyPresentationVisible(false)
        default:
            if window.isVisible && !window.isMiniaturized && !NSApp.isHidden { windowDidPresent() }
        }
    }

    func windowDidPresent() {
        cancelIdleTeardown()
        model.setReplyPresentationVisible(true)
    }

    private func cancelIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        pendingTeardown = nil
    }

    private func scheduleIdleTeardown() {
        cancelIdleTeardown()
        let delay = idleTeardownDelay
        idleTeardownTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.releaseIfIdle()
        }
    }

    private var isTeardownProtected: Bool {
        model.isRunning || !model.draft.isEmpty || !model.pendingTextInsertions.isEmpty
    }

    /// Releases the hidden AI window and its rendering caches so SwiftUI/MarkdownUI trees
    /// and decoded media bitmaps do not stay resident while the chat window is closed.
    func releaseIfIdle() {
        // A memory pressure event can arrive while an earlier check is already armed.
        guard pendingTeardown == nil || !isTeardownProtected else { return }
        cancelIdleTeardown()
        let token = UUID()
        pendingTeardown = token
        releaseWhenIdle(token)
    }

    private func releaseWhenIdle(_ token: UUID) {
        guard pendingTeardown == token else { return }
        guard window?.isVisible != true, window?.isMiniaturized != true else {
            cancelIdleTeardown()
            return
        }
        // Register only while blocked. A successful purge must leave no observer behind.
        if isTeardownProtected {
            // Observation fires before the mutation. Recheck after queued follow-ups
            // and delayed composer insertions have settled on the main actor.
            _ = withObservationTracking { isTeardownProtected } onChange: { [weak self] in
                Task { @MainActor [weak self] in self?.releaseWhenIdle(token) }
            }
            return
        }
        pendingTeardown = nil
        model.cancelIdleLinkPrefetch()
        if let existing = window {
            lastFrame = existing.frame
            existing.contentView = nil
        }
        NotificationCenter.default.removeObserver(self)
        window = nil
        ChatMarkdownCaches.purge()
        ChatLinkCard.purgeImageCache()
        ChatEmojiGlyphCache.shared.purge()
        ShareCardBackdropCache.shared.purge()
        ChatMathRenderer.purgeCache()
        GeneratedFilePreviewCache.shared.purge()
    }

    /// Pre-creates the offscreen window and initial SwiftUI hierarchy without ordering it front,
    /// keeping `isVisible == false`. Retained for regression tests and explicit callers.
    func prewarmIfNeeded() {
        cancelIdleTeardown()
        guard window == nil else { return }
        if !model.isRunning && model.items.isEmpty {
            model.reloadConversations()
            model.resumeTimeline()
        }
        let w = ensureWindow()
        w.contentView?.layoutSubtreeIfNeeded()
    }

    func showAndSubmitVoicePrompt(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // The direct path must never submit a preexisting draft, its quotes or attachments.
        show(prompt: text)
    }

    func show(prompt: String? = nil) {
        cancelIdleTeardown()
        let wasVisible = window?.isVisible == true
        // Restore history before the hosting view's first layout, rather than
        // animating from an empty greeting after the window is already visible.
        // An already visible window keeps the conversation it is showing, so re-invoking it
        // never throws away the view the user is working in or an unsubmitted form draft.
        model.reloadConversations()
        if !wasVisible {
            model.resumeTimeline()
        }
        if !wasVisible {
            model.clearToast()
        }
        let w = ensureWindow()
        if !wasVisible {
            w.resetToolbarPointerState()
            model.markWindowPresented()
        }
        if model.pendingDeleteMessage == nil {
            window?.requestComposerFocus()
        }
        bringToFront()
        if let prompt { model.submitPrompt(prompt) }
    }

    var isVisible: Bool { window?.isVisible == true }
    var isFocused: Bool {
        guard let window else { return false }
        return NSApp.isActive && window.isKeyWindow && window.isVisible && !window.isMiniaturized
    }

    func showNewConversation() {
        let wasVisible = window?.isVisible == true
        show()
        if wasVisible {
            model.resumeTimeline()
        }
    }

    /// Opens the chat window and optionally prefills the composer input without auto-sending.
    /// Used by external `asky://chat` links so untrusted callers can never trigger model/tool runs.
    func showPrefilling(prompt: String? = nil, startNewConversation: Bool = false) {
        let wasVisible = window?.isVisible == true
        show()
        if startNewConversation, wasVisible, !model.isRunning {
            model.resumeTimeline()
        }
        if let prompt {
            model.prefillDraft(prompt)
        } else if startNewConversation, !model.isRunning {
            model.prefillDraft("")
        }
    }

    /// Opens the chat window carrying `@` capability tags (and optional draft prompt/item context) from Launcher.
    func show(handoff: AgentDraftHandoff) {
        show()
        model.applyLauncherHandoff(handoff)
        if model.pendingDeleteMessage == nil {
            window?.requestComposerFocus()
        }
    }

    func prepareForAuthentication() {
        restoreAuthenticationWindow = window?.isVisible == true && window?.isMiniaturized == false
        presentation.yieldToAuthentication()
    }

    func restoreAfterAuthentication() {
        defer { restoreAuthenticationWindow = false }
        guard restoreAuthenticationWindow, let window, window.isVisible, !window.isMiniaturized else { return }
        if model.pendingDeleteMessage == nil {
            window.requestComposerFocus()
        }
        bringToFront()
    }

    private func bringToFront() {
        guard let window else { return }
        presentation.show(window, level: window.level)
        if window.isVisible && !window.isMiniaturized && !NSApp.isHidden { windowDidPresent() }
    }
}
