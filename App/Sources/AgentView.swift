import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

final class AgentWindow: NSWindow {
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
        pendingComposerFocus = false
        resetToolbarPointerState()
        super.close()
    }

    override func orderOut(_ sender: Any?) {
        resetToolbarPointerState()
        super.orderOut(sender)
    }

    override func sendEvent(_ event: NSEvent) {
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
final class AgentWindowController {
    static let defaultIdleTeardownDelay: Duration = .seconds(60)

    private(set) var window: AgentWindow?
    private var lastFrame: NSRect?
    private var closeObserver: NSObjectProtocol?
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
    }

    @discardableResult
    private func ensureWindow() -> AgentWindow {
        cancelIdleTeardown()
        if let existing = window {
            WindowSurface.reconcile(existing)
            return existing
        }
        let w = AgentWindow(contentRect: NSRect(x: 0, y: 0, width: WindowMetrics.agentInitialSize.width,
                                             height: WindowMetrics.agentInitialSize.height),
                         styleMask: [.borderless, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: true)
        w.title = "Asky AI"
        w.hasShadow = true
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isOpaque = false
        w.backgroundColor = .clear
        w.animationBehavior = .none
        w.isMovableByWindowBackground = false
        w.level = .normal
        w.collectionBehavior = [.moveToActiveSpace, .primary]
        w.minSize = NSSize(width: WindowMetrics.agentMinSize.width, height: WindowMetrics.agentMinSize.height)
        w.maxSize = w.minSize
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AgentView(model: model, close: { [weak w, weak model] in
            model?.clearToast()
            w?.close()
        },
            setPinned: { [weak w] pinned in w?.level = pinned ? .floating : .normal }))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: w.contentLayoutRect.size)
        w.contentView = WindowSurface.solidContentView(host, cornerRadius: AgentLayout.radius, circular: true)
        if let surface = w.contentView {
            WindowSurface.updateCorners(of: surface, radius: AgentLayout.radius, circular: true)
        }
        if let lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(lastFrame) }) {
            w.setFrame(lastFrame, display: false)
        } else {
            w.center()
        }
        installCloseObserver(for: w)
        window = w
        return w
    }

    private func installCloseObserver(for window: AgentWindow) {
        clearCloseObserver()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let window { self.lastFrame = window.frame }
                self.scheduleIdleTeardown()
            }
        }
    }

    private func clearCloseObserver() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }

    private func cancelIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
    }

    private func scheduleIdleTeardown() {
        cancelIdleTeardown()
        let delay = idleTeardownDelay
        idleTeardownTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.releaseIfIdle()
        }
    }

    /// Releases the hidden AI window and its rendering caches so SwiftUI/MarkdownUI trees
    /// and decoded media bitmaps do not stay resident while the chat window is closed.
    func releaseIfIdle() {
        cancelIdleTeardown()
        guard !model.isRunning,
              window?.isVisible != true,
              window?.isMiniaturized != true else { return }
        model.cancelIdleLinkPrefetch()
        if let existing = window {
            lastFrame = existing.frame
            existing.contentView = nil
        }
        clearCloseObserver()
        window = nil
        ChatMarkdownCaches.purge()
        ChatLinkCard.purgeImageCache()
        ChatEmojiGlyphCache.shared.purge()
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
        if let prompt {
            if model.isRunning {
                model.submitPrompt(prompt)
            } else {
                model.draft = prompt
                model.send()
            }
        }
    }

    var isVisible: Bool { window?.isVisible == true }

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
    }
}

enum AgentLayout {
    // Figma UI page 22:293, new chat 43:1072, conversation 42:761.
    // Concentric shell geometry:
    // - Window outer radius: 36 pt
    // - Header controls: 36 pt circle/capsule (r = 18) + 18 pt inset = 36 pt
    // - Transcript column: shares the 18 pt horizontal inset with header controls
    // - Expanded composer: 28 pt buttons (r = 14) + 10 pt toolbar inset = 24 pt corner radius,
    //   with 12 pt edge inset (horizontal & bottom) -> 24 + 12 = 36 pt concentric with the window
    // - Collapsed empty-state composer: 48 pt true capsule (r = 24), matching the expanded radius
    static let radius: CGFloat = 36
    static let headerControlSize: CGFloat = 36
    static let headerControlInset: CGFloat = radius - headerControlSize / 2
    static let avatarDiameter: CGFloat = 48
    static let avatarTopInset: CGFloat = 10
    static let avatarTagHeight: CGFloat = 26
    static let avatarTagOverlap: CGFloat = 6
    static let message = TextStyle(size: 14, weight: 400, mode: .default)
    static let headerHeight: CGFloat = 86
    static let toastTopInset: CGFloat = headerHeight + 4
    static let contentHorizontalPadding: CGFloat = headerControlInset
    static let contentMaxWidth: CGFloat = 600
    static let defaultContentWidth: CGFloat = WindowMetrics.agentWidth - contentHorizontalPadding * 2
    static let sideActionSpacing: CGFloat = 8
    static let assistantBubbleMaxWidth: CGFloat = defaultContentWidth - AssistantSideActionBar.width - sideActionSpacing
    static let userBubbleMaxWidth: CGFloat = defaultContentWidth - UserSideActionBar.width - sideActionSpacing
    static let messageHorizontalInset: CGFloat = 16
    static let messageVerticalInset: CGFloat = 12
    static let userMessageVerticalInset: CGFloat = 12
    /// Exact half of a single-line text bubble (19 pt optically centered text + 24 pt vertical padding = 43 pt),
    /// so single-line bubbles form a true capsule and multi-line bubbles reuse the same radius.
    static let bubbleCornerRadius: CGFloat = 21.5
    /// Composer keeps concentric corners with both the round buttons inside it
    /// (24 pt outer radius = 10 pt toolbar inset + 14 pt button radius) and the 36 pt window shell
    /// (12 pt edge inset + 24 pt composer radius = 36 pt).
    static let composerButtonSize: CGFloat = 28
    static let composerToolbarInset: CGFloat = 10
    static var composerCornerRadius: CGFloat { composerToolbarInset + composerButtonSize / 2 }
    static var composerEdgeInset: CGFloat { headerControlInset }
    static var composerBottomPadding: CGFloat { composerEdgeInset }
    static let singleLineComposerHeight: CGFloat = 48
    static var singleLineComposerOuterHeight: CGFloat { singleLineComposerHeight + composerBottomPadding }
    /// Collapsed composer keeps full width and forms a true capsule concentric with the round buttons inside it
    /// (24 pt capsule radius = 10 pt content inset + 14 pt button radius).
    static let compactComposerHeight: CGFloat = singleLineComposerHeight
    static let compactComposerContentInset: CGFloat = composerToolbarInset
    static var compactComposerCornerRadius: CGFloat { compactComposerHeight / 2 }
    static var compactComposerOuterHeight: CGFloat { compactComposerHeight + composerBottomPadding }
    static let emptyGreetingHeight: CGFloat = 34
    static let emptyGreetingGap: CGFloat = 24
    static let multilineComposerMinEditorHeight: CGFloat = 28
    static let multilineComposerHorizontalPadding: CGFloat = 8
    static let multilineComposerTopPadding: CGFloat = 12
    static let multilineComposerEditorBottomPadding: CGFloat = 48
    static let linkedBubbleCornerRadius: CGFloat = 4
    static let linkedBubbleSpacing: CGFloat = 4
    static let groupInternalSpacing: CGFloat = 12
    static let turnSpacing: CGFloat = 20
}

enum ChatBubbleSide: Equatable {
    case leading
    case trailing
}

struct ChatBubbleGrouping: Equatable {
    var connectsAbove = false
    var connectsBelow = false

    static let solo = ChatBubbleGrouping()

    func cornerRadii(
        for side: ChatBubbleSide,
        outerRadius: CGFloat = AgentLayout.bubbleCornerRadius,
        linkedRadius: CGFloat = AgentLayout.linkedBubbleCornerRadius
    ) -> RectangleCornerRadii {
        switch side {
        case .leading:
            RectangleCornerRadii(
                topLeading: connectsAbove ? linkedRadius : outerRadius,
                bottomLeading: connectsBelow ? linkedRadius : outerRadius,
                bottomTrailing: outerRadius,
                topTrailing: outerRadius
            )
        case .trailing:
            RectangleCornerRadii(
                topLeading: outerRadius,
                bottomLeading: outerRadius,
                bottomTrailing: connectsBelow ? linkedRadius : outerRadius,
                topTrailing: connectsAbove ? linkedRadius : outerRadius
            )
        }
    }

    func shape(for side: ChatBubbleSide) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(cornerRadii: cornerRadii(for: side), style: .circular)
    }
}

struct ChatGroupBubbleLayout: Equatable {
    var topSpacing: CGFloat
    var itemGroupings: [ChatBubbleGrouping]
    var itemTopSpacings: [CGFloat]
    var typingGrouping: ChatBubbleGrouping
    var typingTopSpacing: CGFloat
}

enum ChatTranscriptBubbleLayout {
    private struct Entry {
        let groupIndex: Int
        let itemIndex: Int?
        let side: ChatBubbleSide?
        let canConnectAbove: Bool
        let canConnectBelow: Bool
        let isUser: Bool
    }

    static func resolve(_ groups: [ChatResponseGroup]) -> [ChatGroupBubbleLayout] {
        var layouts = groups.map { group in
            let count = group.content.count
            return ChatGroupBubbleLayout(
                topSpacing: 0,
                itemGroupings: Array(repeating: .solo, count: count),
                itemTopSpacings: Array(repeating: 0, count: count),
                typingGrouping: .solo,
                typingTopSpacing: 0
            )
        }

        var entries: [Entry] = []
        for (groupIndex, group) in groups.enumerated() {
            for (itemIndex, item) in group.content.enumerated() {
                let entry: Entry
                switch item.kind {
                case .user:
                    let hasLegacyAboveCards = (item.segments ?? []).isEmpty
                        && (!item.attachments.isEmpty || !item.quotes.isEmpty)
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: .trailing,
                        canConnectAbove: !hasLegacyAboveCards,
                        canConnectBelow: item.agentReaction == nil,
                        isUser: true
                    )
                case .assistant, .toolNarration:
                    let hasBottomReaction = item.userReaction != nil || item.reaction(forCard: "link") != nil
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: .leading,
                        canConnectAbove: true,
                        canConnectBelow: !item.needsPermissionSettings && !hasBottomReaction,
                        isUser: false
                    )
                case .tool:
                    let hasCard = item.resultCard != nil || !item.generatedFiles.isEmpty
                    let hasBottomReaction: Bool
                    if let lastFile = item.generatedFiles.last {
                        hasBottomReaction = item.reaction(forCard: "file:\(lastFile.id)") != nil
                    } else if item.resultCard != nil {
                        hasBottomReaction = item.reaction(forCard: "result") != nil
                    } else {
                        hasBottomReaction = false
                    }
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: hasCard ? .leading : nil,
                        canConnectAbove: hasCard,
                        canConnectBelow: hasCard && !hasBottomReaction,
                        isUser: false
                    )
                case .notice, .error:
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: nil,
                        canConnectAbove: false,
                        canConnectBelow: false,
                        isUser: false
                    )
                }
                entries.append(entry)
            }
            if group.showsThinkingIndicator {
                entries.append(Entry(
                    groupIndex: groupIndex,
                    itemIndex: nil,
                    side: .leading,
                    canConnectAbove: true,
                    canConnectBelow: true,
                    isUser: false
                ))
            }
        }

        for index in 1..<entries.count {
            let prev = entries[index - 1]
            let curr = entries[index]
            let linked = prev.side != nil
                && prev.side == curr.side
                && prev.canConnectBelow
                && curr.canConnectAbove

            if linked {
                if let prevItem = prev.itemIndex {
                    layouts[prev.groupIndex].itemGroupings[prevItem].connectsBelow = true
                } else {
                    layouts[prev.groupIndex].typingGrouping.connectsBelow = true
                }
                if let currItem = curr.itemIndex {
                    layouts[curr.groupIndex].itemGroupings[currItem].connectsAbove = true
                } else {
                    layouts[curr.groupIndex].typingGrouping.connectsAbove = true
                }
            }

            let spacing: CGFloat
            if linked {
                spacing = AgentLayout.linkedBubbleSpacing
            } else if prev.groupIndex == curr.groupIndex {
                spacing = AgentLayout.groupInternalSpacing
            } else if prev.isUser || curr.isUser {
                spacing = AgentLayout.turnSpacing
            } else {
                spacing = AgentLayout.groupInternalSpacing
            }

            if prev.groupIndex == curr.groupIndex {
                if let currItem = curr.itemIndex {
                    layouts[curr.groupIndex].itemTopSpacings[currItem] = spacing
                } else {
                    layouts[curr.groupIndex].typingTopSpacing = spacing
                }
            } else {
                layouts[curr.groupIndex].topSpacing = spacing
            }
        }

        return layouts
    }
}

struct AgentView: View {
    @Bindable var model: AgentModel
    var close: () -> Void = {}
    var setPinned: (Bool) -> Void = { _ in }
    @State private var composerHeight: CGFloat = AgentLayout.singleLineComposerOuterHeight
    @State private var stageHeight: CGFloat = WindowMetrics.agentInitialSize.height
    @State private var composerCompact = ComposerCompactState()
    @State private var showingReasoningMenu = false
    @State private var reasoningOverlayMounted = false
    @State private var showingAvatarPicker = false
    @State private var bubblePopover = ChatBubblePopoverController()
    @State private var formPickerOverlay = FormPickerOverlayController()
    @State private var pinned = false
    @State private var toolbarHovered: Int?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular) }
    private var navigationAnimation: Animation { .easeInOut(duration: reduceMotion ? 0.15 : 0.24) }
    private var composerDockAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.44, dampingFraction: 0.86)
    }
    private var conversationTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
    }
    private var isEmptyConversation: Bool { model.items.isEmpty && !model.isRunning }
    private var emptyRevealID: Int {
        model.windowPresentationRevision &* 10_000 &+ model.newConversationRevision
    }
    private var emptyComposerBottomOffset: CGFloat {
        let composerCardHeight = max(AgentLayout.singleLineComposerHeight, composerHeight - AgentLayout.composerBottomPadding)
        let heroHeight = AgentLayout.emptyGreetingHeight + AgentLayout.emptyGreetingGap + composerCardHeight
        let targetBottom = stageHeight * 0.52 - heroHeight * 0.5
        let maxOffset = max(
            0,
            stageHeight - AgentLayout.headerHeight - composerHeight - AgentLayout.emptyGreetingGap - AgentLayout.emptyGreetingHeight
        )
        return min(maxOffset, max(0, targetBottom - AgentLayout.composerBottomPadding))
    }

    private var mainStage: some View {
        ZStack(alignment: .bottom) {
            if isEmptyConversation {
                EmptyComposerDitherBackdrop(
                    composerHeight: composerHeight,
                    composerBottomOffset: emptyComposerBottomOffset,
                    revealID: emptyRevealID
                )
                    .transition(.opacity)
            }
            ZStack {
                if isEmptyConversation {
                    AgentGreeting(revealID: emptyRevealID)
                        .padding(.top, AgentLayout.headerHeight)
                        .padding(.bottom, emptyComposerBottomOffset + composerHeight + AgentLayout.emptyGreetingGap)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .animation(
                            ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion),
                            value: composerHeight
                        )
                        .background(WindowDragArea())
                        .transition(conversationTransition).zIndex(1)
                } else {
                    Transcript(
                        model: model,
                        bottomInset: composerHeight,
                        bubblePopover: bubblePopover,
                        composerCompact: composerCompact
                    )
                        .id("continuous-transcript")
                        .transition(conversationTransition).zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .animation(navigationAnimation, value: isEmptyConversation)
            ComposerBottomBackdrop(expandedHeight: composerHeight, compactState: composerCompact)
                .opacity(isEmptyConversation ? 0 : 1)
                .animation(navigationAnimation, value: isEmptyConversation)
            Composer(model: model,
                     showingReasoningMenu: $showingReasoningMenu,
                     hideReasoningTrigger: showingReasoningMenu || reasoningOverlayMounted,
                     spaceBelow: isEmptyConversation ? emptyComposerBottomOffset : 0,
                     compactState: composerCompact)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    guard !composerCompact.isCompact else { return }
                    if height > 0, abs(composerHeight - height) > 0.5 {
                        composerHeight = height
                    }
                }
                .padding(.bottom, isEmptyConversation ? emptyComposerBottomOffset : 0)
                .animation(composerDockAnimation, value: isEmptyConversation)
                .animation(
                    ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion),
                    value: composerHeight
                )
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if height > 0, abs(stageHeight - height) > 0.5 {
                stageHeight = height
            }
        }
        .animation(navigationAnimation, value: isEmptyConversation)
    }

    var body: some View {
        mainStage
        .overlay(alignment: .top) {
            EdgeFadeBackdrop(
                edge: .top,
                totalHeight: AgentLayout.headerHeight + 12,
                solidBand: 24
            )
        }
        .overlay(alignment: .top) { header }
        .overlay(alignment: .top) {
            AgentHeaderAvatar(
                selection: model.agentAvatar,
                isGenerating: model.isGenerating,
                showingPicker: $showingAvatarPicker
            )
            .padding(.top, AgentLayout.avatarTopInset)
        }
        .overlay(alignment: .topLeading) {
            AgentHeaderMenu(items: headerMenuItems)
                .padding(.leading, AgentLayout.headerControlInset)
                .padding(.top, AgentLayout.headerControlInset)
        }
        .modifier(ReasoningEffortMenuPresentation(
            model: model,
            showing: $showingReasoningMenu,
            isOverlayMounted: $reasoningOverlayMounted
        ))
        .modifier(ChatBubblePopoverPresentation(
            controller: bubblePopover,
            headerHeight: AgentLayout.headerHeight
        ))
        .modifier(FormPickerOverlayPresentation(
            controller: formPickerOverlay,
            topInset: AgentLayout.headerHeight + 4,
            onWillOpen: {
                if showingReasoningMenu { showingReasoningMenu = false }
                if showingAvatarPicker { showingAvatarPicker = false }
                if bubblePopover.target != nil { bubblePopover.dismiss() }
            }
        ))
        .environment(\.formPickerOverlay, formPickerOverlay)
        .environment(\.capabilityPluginIcons, model.capabilityPluginIcons)
        .onChange(of: showingAvatarPicker) { _, shown in
            if shown {
                showingReasoningMenu = false
                bubblePopover.dismiss()
                formPickerOverlay.dismiss()
            }
        }
        .onChange(of: showingReasoningMenu) { _, shown in
            if shown {
                showingAvatarPicker = false
                bubblePopover.dismiss()
                formPickerOverlay.dismiss()
                composerCompact.expand()
            }
        }
        .onChange(of: isEmptyConversation) { _, empty in
            if empty {
                composerCompact.expand()
            }
        }
        .onChange(of: model.conversationID) { _, _ in
            composerCompact.expand()
        }
        .onChange(of: composerCompact.isCompact) { _, compact in
            if compact && showingReasoningMenu {
                showingReasoningMenu = false
            }
        }
        .onChange(of: bubblePopover.target) { _, target in
            if target != nil {
                showingReasoningMenu = false
                showingAvatarPicker = false
                formPickerOverlay.dismiss()
            }
        }
        .modifier(ChatDeleteConfirmPresentation(
            isPresented: model.pendingDeleteMessage != nil,
            confirmDisabled: model.isRunning || model.isCleaningHistory,
            onCancel: { model.cancelPendingDeleteMessage() },
            onConfirm: { model.commitPendingDeleteMessage() }
        ))
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if let toast = model.toast {
                    ClipboardStatusToast(message: toast.message, kind: toast.kind)
                        .background(AgentToastFrameProbe().allowsHitTesting(false))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 12, x: 0, y: 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("agent-status-toast")
                        .padding(.top, AgentLayout.toastTopInset)
                        .padding(.horizontal, 24)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .offset(y: -6)).combined(with: .scale(scale: 0.96, anchor: .top))
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.86),
                value: model.toast
            )
        }
        .onChange(of: model.pendingDeleteMessage != nil) { _, presented in
            if presented {
                showingReasoningMenu = false
                showingAvatarPicker = false
                bubblePopover.dismiss()
            }
        }
        .modifier(AgentAvatarPickerPresentation(
            selection: $model.agentAvatar, isPresented: $showingAvatarPicker, library: model.avatarLibrary
        ))
        .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
        .solidWindowBackground(in: shape)
        .ignoresSafeArea()
        .background {
            Button("") {
                if model.pendingDeleteMessage != nil {
                    model.cancelPendingDeleteMessage()
                } else if showingAvatarPicker {
                    showingAvatarPicker = false
                } else {
                    close()
                }
            }
            .keyboardShortcut(model.shortcutPreferences.shortcut(.agentEscape).keyEquivalent,
                              modifiers: model.shortcutPreferences.shortcut(.agentEscape).eventModifiers)
            .hidden().accessibilityHidden(true)
        }
        .background {
            Button("") { model.openSettings() }
                .keyboardShortcut(model.shortcutPreferences.shortcut(.settings).keyEquivalent,
                                  modifiers: model.shortcutPreferences.shortcut(.settings).eventModifiers).hidden().accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: AgentLayout.headerControlSize, height: AgentLayout.headerControlSize).allowsHitTesting(false)
            Spacer(minLength: 0)
            AgentToolbarControls(
                pinned: pinned,
                onPin: togglePin, onClose: close,
                onHoverChanged: { index, hovered in
                    if hovered {
                        toolbarHovered = index
                    } else if toolbarHovered == index {
                        toolbarHovered = nil
                    }
                },
                onResetPointerState: {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        toolbarHovered = nil
                    }
                })
                .fixedSize()
                .nativeGlassBackground(in: Capsule())
                .overlay {
                    GlassCapsuleIllumination(hoveredIndex: toolbarHovered)
                }
                .glassHoverFeedback(in: Capsule(), illumination: false)
        }
        .padding(.horizontal, AgentLayout.headerControlInset)
        .padding(.top, AgentLayout.headerControlInset)
        .frame(height: AgentLayout.headerHeight, alignment: .top)
        .background(WindowDragArea())
        .actionArrowCursor()
        .background {
            Group {
                Button("", action: close)
                    .keyboardShortcut(model.shortcutPreferences.shortcut(.closeChat).keyEquivalent,
                                      modifiers: model.shortcutPreferences.shortcut(.closeChat).eventModifiers)
            }
            .hidden().accessibilityHidden(true)
        }
    }

    private func togglePin() { pinned.toggle(); setPinned(pinned) }

    private var headerMenuItems: [AgentHeaderMenuItem] {
        [
            AgentHeaderMenuItem(id: "model", title: NSLocalizedString("模型配置", comment: ""), icon: "sparkles") {
                model.openModelSettings()
            },
            AgentHeaderMenuItem(id: "persona", title: NSLocalizedString("查看人设", comment: ""), icon: "person.crop.circle") {
                model.openPersonaSettings()
            },
            AgentHeaderMenuItem(id: "memory", title: NSLocalizedString("查看记忆", comment: ""), icon: "brain") {
                model.openMemorySettings()
            },
            AgentHeaderMenuItem(id: "clear-history", title: NSLocalizedString("清空历史对话", comment: ""), icon: "trash",
                                destructive: true,
                                disabled: model.isRunning || !model.canClearConversationHistory) {
                model.clearConversationHistory()
            }
        ]
    }
}

private struct AgentGreeting: View {
    let revealID: Int
    private let greeting = NSLocalizedString("你说，我在听", comment: "")
    @State private var animationStartDate: Date = .now
    @State private var isAnimating = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var taskKey: String { "\(revealID)-\(reduceMotion)" }

    private var revealStartDelay: Double { 0.04 }
    private var revealDuration: Double {
        min(max(0.42 + Double(greeting.count) * 0.014, 0.48), 0.78)
    }
    private var blinkDuration: Double { 0.92 }
    private var fadeOutDuration: Double { 0.24 }
    private var totalDuration: Double {
        revealStartDelay + revealDuration + blinkDuration + fadeOutDuration
    }

    var body: some View {
        Group {
            if isAnimating && !reduceMotion && !greeting.isEmpty {
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(animationStartDate))
                    let progress = revealProgress(at: elapsed)
                    let cursorAlpha = cursorOpacity(at: elapsed)

                    greetingText
                        .mask {
                            revealMask(progress: progress)
                        }
                        .overlay(alignment: .leading) {
                            if cursorAlpha > 0.004 {
                                GeometryReader { proxy in
                                    let width = proxy.size.width
                                    let feather = min(22.0, max(12.0, width * 0.16))
                                    let maskRight = progress * (width + feather)
                                    let cursorX = min(width, max(0, maskRight - feather * 0.35))

                                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                                        .fill(SolidWindowPalette.actionFill(colorScheme))
                                        .frame(width: 2, height: 22)
                                        .opacity(cursorAlpha)
                                        .position(x: cursorX + 4, y: proxy.size.height * 0.5)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                }
            } else {
                greetingText
            }
        }
        .accessibilityLabel(greeting)
        .task(id: taskKey) {
            guard !reduceMotion, !greeting.isEmpty else {
                isAnimating = false
                return
            }
            animationStartDate = .now
            isAnimating = true
            do {
                try await Task.sleep(for: .seconds(totalDuration + 0.05))
                isAnimating = false
            } catch {
                return
            }
        }
    }

    private var greetingText: some View {
        Text(greeting)
            .textStyle(TextStyle(size: 24, weight: 500, mode: .default))
    }

    private func revealProgress(at elapsed: Double) -> Double {
        let raw = min(max((elapsed - revealStartDelay) / revealDuration, 0), 1)
        guard raw > 0 else { return 0 }
        guard raw < 1 else { return 1 }
        let easeOut = 1.0 - pow(1.0 - raw, 2.0)
        let smooth = raw * raw * (3.0 - 2.0 * raw)
        return 0.35 * smooth + 0.65 * easeOut
    }

    private func cursorOpacity(at elapsed: Double) -> Double {
        let revealEnd = revealStartDelay + revealDuration
        let fadeStart = revealEnd + blinkDuration
        if elapsed < 0.06 {
            return (elapsed / 0.06) * 0.92
        }
        if elapsed < revealEnd {
            return 0.92
        }
        if elapsed < fadeStart {
            let t = elapsed - revealEnd
            let wave = 0.5 + 0.5 * cos(t * .pi * 2.0 / 0.46)
            return 0.14 + 0.78 * wave
        }
        let fadeT = min(max((elapsed - fadeStart) / fadeOutDuration, 0), 1)
        let fadeStartAlpha = 0.14 + 0.78 * (0.5 + 0.5 * cos(blinkDuration * .pi * 2.0 / 0.46))
        return fadeStartAlpha * (1.0 - fadeT)
    }

    @ViewBuilder
    private func revealMask(progress: Double) -> some View {
        if progress <= 0.0001 {
            Color.clear
        } else if progress >= 0.9999 {
            Color.black
        } else {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let feather = min(22.0, max(12.0, width * 0.16))
                let maskRight = progress * (width + feather)
                let maskLeft = maskRight - feather
                let leftAlpha = min(max(maskRight / feather, 0), 1)
                let rightAlpha = min(max((maskRight - width) / feather, 0), 1)
                let startLoc = min(max(maskLeft / width, 0), 1)
                let endLoc = min(max(maskRight / width, startLoc), 1)

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(leftAlpha), location: 0),
                        .init(color: .black.opacity(leftAlpha), location: startLoc),
                        .init(color: .black.opacity(rightAlpha), location: endLoc),
                        .init(color: .black.opacity(rightAlpha), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
    }
}

/// Native image buttons share the composer's subdued glass surface.
private struct AgentToolbarControls: NSViewRepresentable {
    var pinned: Bool
    var onPin: () -> Void
    var onClose: () -> Void
    var onHoverChanged: (Int, Bool) -> Void
    var onResetPointerState: () -> Void

    final class ToolbarStackView: NSStackView {
        var onMoveToWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onMoveToWindow?(window)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ToolbarStackView {
        let stack = ToolbarStackView()
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.alignment = .centerY
        stack.detachesHiddenViews = false
        context.coordinator.stackView = stack
        stack.onMoveToWindow = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        for index in 0..<2 {
            let button = GlassPointerButton(title: "", target: context.coordinator, action: #selector(Coordinator.activate(_:)))
            button.setButtonType(.momentaryPushIn)
            button.bezelStyle = .accessoryBarAction
            button.tag = index
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 48),
                button.heightAnchor.constraint(equalToConstant: AgentLayout.headerControlSize)
            ])
            stack.addArrangedSubview(button)
        }
        updateNSView(stack, context: context)
        return stack
    }

    func updateNSView(_ stack: ToolbarStackView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: stack.window)
        let symbols = [pinned ? "pin.fill" : "pin", "power"]
        let titles = [pinned ? "取消置顶" : "置顶窗口", "关闭对话窗口"]
        for (index, view) in stack.arrangedSubviews.enumerated() {
            guard let button = view as? NSButton else { continue }
            let title = NSLocalizedString(titles[index], comment: "")
            (button as? GlassPointerButton)?.onHoverChanged = { [weak coordinator = context.coordinator] hovered in
                coordinator?.parent.onHoverChanged(index, hovered)
            }
            button.image = MingCute.image(symbols[index], size: 20)
            button.image?.accessibilityDescription = title
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.isEnabled = true
        }
    }

    @MainActor final class Coordinator: NSObject {
        var parent: AgentToolbarControls
        weak var stackView: NSStackView?
        init(_ parent: AgentToolbarControls) { self.parent = parent }

        func attach(to window: NSWindow?) {
            (window as? AgentWindow)?.registerToolbarPointerStateReset { [weak self] in
                self?.resetPointerState()
            }
        }

        func resetPointerState() {
            for view in stackView?.arrangedSubviews ?? [] {
                (view as? GlassPointerButton)?.resetPointerState()
            }
            parent.onResetPointerState()
        }

        @objc func activate(_ sender: NSButton) {
            if sender.tag == 0 { parent.onPin() }
            else if sender.tag == 1 { parent.onClose() }
        }
    }
}

private struct AgentHeaderButtonStyle: ButtonStyle {
    let colorScheme: ColorScheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
            .nativeGlassBackground(in: Circle())
            .contentShape(.interaction, Circle())
            .glassHoverFeedback(in: Circle())
    }
}

struct AgentIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .background {
                if isEnabled && hovering {
                    Circle().fill(ThemeColor.kInteractionHover)
                }
            }
            .onHover { hovering = $0 }
            .glassHoverFeedback(in: Circle(), illumination: false)
    }
}

@MainActor @Observable
private final class TranscriptScrollActivity {
    var isScrolling = false
    @ObservationIgnored private var idleTask: Task<Void, Never>?

    func beginScrolling() {
        idleTask?.cancel()
        idleTask = nil
        if !isScrolling { isScrolling = true }
    }

    func endScrolling(debounceMilliseconds: Int = 140) {
        idleTask?.cancel()
        idleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(debounceMilliseconds)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            if self.isScrolling { self.isScrolling = false }
            self.idleTask = nil
        }
    }

    func reset() {
        idleTask?.cancel()
        idleTask = nil
        if isScrolling { isScrolling = false }
    }
}

private struct TranscriptScrollActivityKey: EnvironmentKey {
    static let defaultValue: TranscriptScrollActivity? = nil
}

private extension EnvironmentValues {
    var transcriptScrollActivity: TranscriptScrollActivity? {
        get { self[TranscriptScrollActivityKey.self] }
        set { self[TranscriptScrollActivityKey.self] = newValue }
    }
}

@MainActor @Observable
private final class TranscriptHistoryLoader {
    var isLoadingOlder = false
    var isLoadingNewer = false
    @ObservationIgnored private var pendingDirection: TranscriptViewport.AutoLoadDirection?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// Minimum deliberate loading beat so reaching the edge feels calm and intentional rather than a sudden hitch.
    static let minimumDurationSeconds: TimeInterval = 0.40
    /// Upper bound while waiting for trackpad momentum to finish settling at the edge.
    static let maxSettleWaitSeconds: TimeInterval = 0.70

    var isLoading: Bool { isLoadingOlder || isLoadingNewer }

    func begin(
        direction: TranscriptViewport.AutoLoadDirection,
        scrollActivity: TranscriptScrollActivity,
        viewport: TranscriptViewport,
        stillNearEdge: @escaping @MainActor () -> Bool,
        perform: @escaping @MainActor () -> Void
    ) {
        guard loadTask == nil else { return }
        pendingDirection = direction
        switch direction {
        case .older: isLoadingOlder = true
        case .newer: isLoadingNewer = true
        }
        let startedAt = ProcessInfo.processInfo.systemUptime
        loadTask = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.isLoadingOlder = false
                    self.isLoadingNewer = false
                    self.pendingDirection = nil
                    self.loadTask = nil
                }
            }
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
                if elapsed >= Self.minimumDurationSeconds {
                    if !scrollActivity.isScrolling || elapsed >= Self.maxSettleWaitSeconds {
                        break
                    }
                }
                do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                guard !Task.isCancelled else { return }
                if !stillNearEdge() {
                    viewport.resetAutoLoadLatch()
                    return
                }
            }
            guard !Task.isCancelled, stillNearEdge() else {
                viewport.resetAutoLoadLatch()
                return
            }
            perform()
        }
    }

    func cancel(resetLatchIn viewport: TranscriptViewport? = nil) {
        loadTask?.cancel()
        loadTask = nil
        pendingDirection = nil
        if isLoadingOlder { isLoadingOlder = false }
        if isLoadingNewer { isLoadingNewer = false }
        viewport?.resetAutoLoadLatch()
    }
}

/// Fixed-height edge slot that displays a subtle loading indicator while waiting to append/prepend history.
/// Keeping the slot height constant prevents any layout shift when the spinner starts or stops.
private struct TranscriptHistoryLoadingRow: View {
    private static let contentHeight: CGFloat = 24
    private static let messageGap: CGFloat = 20
    private static let topOuterGap: CGFloat = 2
    /// Bottom edge always shows the 32 pt return-to-bottom button at `bottomInset + 8` while `hasNewer` is true;
    /// reserve clearance above `Color.clear(bottomInset + 13)` so the indicator sits cleanly above the button.
    private static let bottomOuterGap: CGFloat = 39

    let loader: TranscriptHistoryLoader
    let direction: TranscriptViewport.AutoLoadDirection
    let label: String

    private var isActive: Bool {
        switch direction {
        case .older: loader.isLoadingOlder
        case .newer: loader.isLoadingNewer
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if isActive {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.72)
                    .frame(width: 12, height: 12)
            }
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor("textSubtle"))
                .opacity(isActive ? 0.9 : 0.42)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.contentHeight)
        .padding(.top, direction == .newer ? Self.messageGap : Self.topOuterGap)
        .padding(.bottom, direction == .older ? Self.messageGap : Self.bottomOuterGap)
        .accessibilityElement(children: .combine)
    }
}

@MainActor @Observable
private final class ComposerCompactState {
    private(set) var isCompact = false
    var canCollapse = true

    func collapse() {
        guard canCollapse, !isCompact else { return }
        isCompact = true
    }

    func expand() {
        if isCompact { isCompact = false }
    }
}

private enum ComposerMorphMotion {
    static func animation(isCompact: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.14) }
        return isCompact
            ? .spring(response: 0.25, dampingFraction: 0.64)
            : .spring(response: 0.24, dampingFraction: 0.60)
    }

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.86)
    }

    static func heightAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.90)
    }

    static func expandSettleDelay(reduceMotion: Bool) -> Duration {
        reduceMotion ? .milliseconds(160) : .milliseconds(320)
    }
}

private struct EdgeFadeBackdrop: View {
    enum Edge {
        case top
        case bottom
    }

    let edge: Edge
    let totalHeight: CGFloat
    let solidBand: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private static let fadeCurve: [(progress: CGFloat, opacity: CGFloat)] = [
        (0.00, 1.00),
        (0.18, 0.90),
        (0.38, 0.68),
        (0.58, 0.40),
        (0.76, 0.16),
        (0.90, 0.04),
        (1.00, 0.00),
    ]

    private var stops: [Gradient.Stop] {
        let base = SolidWindowPalette.windowBackground(colorScheme)
        let clampedTotal = max(totalHeight, 1)
        let solidRatio = min(max(solidBand / clampedTotal, 0), 0.92)
        let fadeRatio = 1 - solidRatio
        switch edge {
        case .top:
            var result: [Gradient.Stop] = [.init(color: base, location: 0)]
            for sample in Self.fadeCurve {
                let location = solidRatio + sample.progress * fadeRatio
                result.append(.init(color: base.opacity(sample.opacity), location: location))
            }
            return result
        case .bottom:
            var result: [Gradient.Stop] = []
            for sample in Self.fadeCurve.reversed() {
                let location = (1 - sample.progress) * fadeRatio
                result.append(.init(color: base.opacity(sample.opacity), location: location))
            }
            result.append(.init(color: base, location: 1))
            return result
        }
    }

    var body: some View {
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: totalHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ComposerBottomBackdrop: View {
    let expandedHeight: CGFloat
    let compactState: ComposerCompactState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeHeight: CGFloat {
        compactState.isCompact ? AgentLayout.compactComposerOuterHeight : expandedHeight
    }

    private var totalHeight: CGFloat {
        activeHeight + 8
    }

    private var solidBand: CGFloat {
        let fadeBand = min(40, activeHeight * 0.65)
        return max(totalHeight - fadeBand, 0)
    }

    var body: some View {
        EdgeFadeBackdrop(edge: .bottom, totalHeight: totalHeight, solidBand: solidBand)
            .animation(
                ComposerMorphMotion.animation(isCompact: compactState.isCompact, reduceMotion: reduceMotion),
                value: compactState.isCompact
            )
            .animation(
                ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion),
                value: expandedHeight
            )
    }
}

private struct Transcript: View {
    let model: AgentModel
    let bottomInset: CGFloat
    let bubblePopover: ChatBubblePopoverController
    let composerCompact: ComposerCompactState
    // Value snapshots let an outgoing transcript finish fading after model.open
    // clears/replaces the active conversation. The live model still owns actions.
    private let items: [ChatItem]
    private let hasOlder: Bool
    private let taskID: String?
    private let taskStartedAt: Date?
    private let isRunning: Bool
    private let state: AgentTaskState?

    @State private var viewport = TranscriptViewport()
    @State private var pacer = TranscriptPrependPacer()
    @State private var replyTransition = TranscriptReplyTransition()
    @State private var scrollActivity = TranscriptScrollActivity()
    @State private var historyLoader = TranscriptHistoryLoader()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: AgentModel,
        bottomInset: CGFloat,
        bubblePopover: ChatBubblePopoverController,
        composerCompact: ComposerCompactState
    ) {
        self.model = model
        self.bottomInset = bottomInset
        self.bubblePopover = bubblePopover
        self.composerCompact = composerCompact
        items = model.items
        hasOlder = model.hasOlder
        taskID = model.taskID
        taskStartedAt = model.taskStartedAt
        isRunning = model.isRunning
        state = model.state
    }

    private func triggerAutoLoadOlder() {
        guard !isRunning, model.hasOlder, !pacer.isStaging, !historyLoader.isLoading else { return }
        guard viewport.beginAutoLoadIfAllowed(direction: .older) else { return }
        historyLoader.begin(
            direction: .older,
            scrollActivity: scrollActivity,
            viewport: viewport,
            stillNearEdge: { [viewport] in viewport.isNearAutoLoadEdge(.older, tolerance: 180) },
            perform: {
                guard !model.isRunning, model.hasOlder, !pacer.isStaging else { return }
                let previousFirstID = model.items.first?.id
                viewport.preserveReadingPosition {
                    model.loadOlder(limit: AgentModel.scrollPage)
                    pacer.beginPrepend(previousFirstID: previousFirstID, updatedItems: model.items, viewport: viewport)
                }
            }
        )
    }

    private func triggerAutoLoadNewer() {
        guard !isRunning, model.hasNewer, !pacer.isStaging, !historyLoader.isLoading else { return }
        guard viewport.beginAutoLoadIfAllowed(direction: .newer) else { return }
        historyLoader.begin(
            direction: .newer,
            scrollActivity: scrollActivity,
            viewport: viewport,
            stillNearEdge: { [viewport] in viewport.isNearAutoLoadEdge(.newer, tolerance: 180) },
            perform: {
                guard !model.isRunning, model.hasNewer, !pacer.isStaging else { return }
                viewport.preserveReadingPosition {
                    model.loadNewer(limit: AgentModel.scrollPage)
                }
            }
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let displayedItems = pacer.visibleItems(from: items)
            let allGroups = makeGroups(from: displayedItems)
            let groupLayouts = ChatTranscriptBubbleLayout.resolve(allGroups)
            let thinkingGroupIndex = allGroups.lastIndex(where: \.showsThinkingIndicator)
            let thinkingGroupID = thinkingGroupIndex.map { allGroups[$0].id }
            let _ = replyTransition.syncThinkingStateInBody(
                thinkingGroupID: thinkingGroupID,
                typingGrouping: thinkingGroupIndex.map { groupLayouts[$0].typingGrouping },
                typingTopSpacing: thinkingGroupIndex.map { groupLayouts[$0].typingTopSpacing }
            )
            let latestCompletedReplyID = allGroups.last(where: { $0.content.contains { $0.kind == .assistant } })?
                .content.first(where: { $0.kind == .assistant })?.id
            CompatibleTranscriptScroll(
                submittedMessageID: items.last(where: { $0.kind == .user })?.id,
                isWaiting: isRunning,
                completedReplyID: latestCompletedReplyID,
                viewport: viewport,
                scrollActivity: scrollActivity,
                composerCompact: composerCompact,
                bottomInset: bottomInset,
                replyNavigation: model.replyNavigation,
                hasNewer: model.hasNewer,
                loadLatest: {
                    historyLoader.cancel(resetLatchIn: viewport)
                    pacer.cancel(viewport: viewport)
                    replyTransition.cancel()
                    model.loadLatestMessages()
                },
                onNearTop: { triggerAutoLoadOlder() },
                onNearBottom: { triggerAutoLoadNewer() }
            ) {
                // The model already bounds this window to 120 records. Measure it eagerly:
                // lazy height estimates changed during scrolling and moved native text offscreen.
                VStack(alignment: .leading, spacing: 0) {
                    if hasOlder && !isRunning {
                        TranscriptHistoryLoadingRow(
                            loader: historyLoader,
                            direction: .older,
                            label: NSLocalizedString("加载更早的消息", comment: "")
                        )
                    }
                    let latestIndex = allGroups.count - 1
                    let navigationTarget = model.replyNavigation?.messageID
                    let brandColor = model.brandColor
                    let canDelete = !isRunning && !model.isCleaningHistory
                    ForEach(Array(allGroups.enumerated()), id: \.element.id) { index, group in
                        let layout = groupLayouts[index]
                        let arrivalTransition = replyTransition.activeTransition(
                            for: group,
                            currentThinkingGroupID: thinkingGroupID,
                            isStagingPrepend: pacer.isStaging
                        )
                        let formStates = group.items.compactMap { item -> ResponseGroupView.FormSnapshot? in
                            guard item.kind == .assistant, ChatFormParser.hasForm(in: item.text) else { return nil }
                            return ResponseGroupView.FormSnapshot(
                                id: item.id,
                                answers: model.formAnswers(item.id),
                                active: model.formIsActive(item.id)
                            )
                        }
                        let linkURLs = group.content.compactMap(ChatLinkCardCandidate.firstLink(for:))
                        TranscriptGroupWindow(
                            pinned: index >= latestIndex - 1
                                || (navigationTarget != nil && group.items.contains { $0.id == navigationTarget }),
                            linkURLs: linkURLs
                        ) {
                            ResponseGroupView(
                                group: group,
                                layout: layout,
                                model: model,
                                bubblePopover: bubblePopover,
                                brandColor: brandColor,
                                canDelete: canDelete,
                                formStates: formStates,
                                arrivalTransition: arrivalTransition
                            ).equatable()
                        }
                            .background { TranscriptPositionMarker(prefix: "transcript-group-", id: group.id) }
                            .padding(.top, layout.topSpacing)
                    }
                    if model.hasNewer && !isRunning {
                        TranscriptHistoryLoadingRow(
                            loader: historyLoader,
                            direction: .newer,
                            label: NSLocalizedString("加载更新的消息", comment: "")
                        )
                    }
                    // Scroll content continues behind the floating composer; its tail remains readable.
                    Color.clear.frame(height: bottomInset + 13)
                }
                .frame(maxWidth: AgentLayout.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, AgentLayout.contentHorizontalPadding).padding(.top, 12)
                .padding(.top, AgentLayout.headerHeight)
                // Keep an initially short conversation at the top without padding individual turns,
                // and center the bounded content column inside wider windows.
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
            .environment(\.transcriptScrollActivity, scrollActivity)
            .environment(\.transcriptViewport, viewport)
            .environment(\.transcriptLayoutStabilizer, {
                let vp = viewport
                let activity = scrollActivity
                return TranscriptLayoutStabilizer(
                    placement: { [weak vp] messageID in
                        vp?.placementRelativeToViewport(messageID: messageID) ?? .visible
                    },
                    isScrolling: { [weak activity] in
                        activity?.isScrolling == true
                    },
                    stabilize: { [weak vp] update in
                        if let vp {
                            vp.preserveReadingPositionForAsyncLayoutChange(update)
                        } else {
                            update()
                        }
                    }
                )
            }())
            .onChange(of: thinkingGroupID) { _, newThinkingID in
                replyTransition.commitIfNeeded(
                    currentThinkingGroupID: newThinkingID,
                    groups: allGroups,
                    layouts: groupLayouts,
                    isStagingPrepend: pacer.isStaging,
                    reduceMotion: reduceMotion
                )
            }
            .onChange(of: model.conversationID) { _, _ in
                replyTransition.resetForConversationSwitch(
                    currentThinkingGroupID: thinkingGroupID,
                    groups: allGroups,
                    layouts: groupLayouts
                )
            }
            .onChange(of: model.replyNavigation) { _, request in
                if request != nil {
                    historyLoader.cancel(resetLatchIn: viewport)
                    pacer.cancel(viewport: viewport)
                    replyTransition.cancel()
                }
            }
            .onChange(of: isRunning) { _, running in
                if running {
                    historyLoader.cancel(resetLatchIn: viewport)
                }
            }
            .onDisappear {
                historyLoader.cancel(resetLatchIn: viewport)
                pacer.cancel(viewport: viewport)
                replyTransition.cancel()
                scrollActivity.reset()
            }
        }
    }

    private func makeGroups(from sourceItems: [ChatItem]) -> [ChatResponseGroup] {
        var result: [ChatResponseGroup] = []
        var segmentCounts: [String: Int] = [:]
        var lastBaseID: String?
        for item in sourceItems {
            let baseID = item.responseID ?? item.id
            if lastBaseID == baseID, !result.isEmpty {
                result[result.count - 1].items.append(item)
            } else {
                let occurrence = segmentCounts[baseID, default: 0]
                segmentCounts[baseID] = occurrence + 1
                let groupID = occurrence == 0 ? baseID : "\(baseID)#\(occurrence)"
                result.append(ChatResponseGroup(id: groupID, items: [item]))
                lastBaseID = baseID
            }
        }
        if isRunning, let id = taskID {
            for index in result.indices where result[index].items.first?.responseID == id {
                result[index].isRunning = true
                result[index].suppressThinkingIndicator = true
            }
            if lastBaseID != id {
                let occurrence = segmentCounts[id, default: 0]
                segmentCounts[id] = occurrence + 1
                let groupID = occurrence == 0 ? id : "\(id)#\(occurrence)"
                result.append(ChatResponseGroup(id: groupID, items: []))
            }
            result[result.count - 1].startedAt = taskStartedAt
            result[result.count - 1].isRunning = true
            result[result.count - 1].suppressThinkingIndicator = false
            result[result.count - 1].state = state
        }
        return result.filter { $0.showsThinkingIndicator || !$0.content.isEmpty }
    }

    static func label(_ s: AgentTaskState) -> String {
        switch s {
        case .starting: NSLocalizedString("正在启动…", comment: "")
        case .running: NSLocalizedString("思考中…", comment: "")
        case .compacting: NSLocalizedString("正在压缩上下文…", comment: "")
        case .awaitingInput: NSLocalizedString("等待你的回答", comment: "")
        case .awaitingConfirmation: NSLocalizedString("等待确认", comment: "")
        case .completed: NSLocalizedString("已完成", comment: "")
        case .cancelled: NSLocalizedString("已停止", comment: "")
        case .failed: NSLocalizedString("失败", comment: "")
        case .pendingVerification: NSLocalizedString("待核实", comment: "")
        }
    }
}

/// Resolve the scrolling content's position in the overlay without updating the message tree on every tick.
private struct TranscriptBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct CompatibleTranscriptScroll<Content: View>: View {
    let submittedMessageID: String?
    let isWaiting: Bool
    let completedReplyID: String?
    let viewport: TranscriptViewport
    let scrollActivity: TranscriptScrollActivity
    let composerCompact: ComposerCompactState
    let bottomInset: CGFloat
    var replyNavigation: AgentModel.ReplyNavigation?
    var hasNewer = false
    var loadLatest: () -> Void = {}
    var onNearTop: () -> Void = {}
    var onNearBottom: () -> Void = {}
    @ViewBuilder var content: Content

    @State private var bottomState = TranscriptBottomState()
    @State private var bottomTask: Task<Void, Never>?
    @State private var submissionTask: Task<Void, Never>?
    @State private var replyTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var useModernScroll: Bool {
        if #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility { return true }
        return false
    }

    private func cancelAlignmentTasks() {
        bottomTask?.cancel()
        submissionTask?.cancel()
        replyTask?.cancel()
        viewport.cancelActiveAnimations()
    }

    private func resumeFollowingAtBottomIfWaiting() {
        guard isWaiting, !hasNewer, viewport.isScrollable, !viewport.isLiveScrolling, viewport.isNearBottom else { return }
        viewport.resumeFollowingAtBottom()
    }

    var body: some View {
        ScrollView {
            content.background {
                ZStack {
                    WindowDragArea()
                    TranscriptPosition(viewport: viewport, scrollActivity: scrollActivity,
                                       initialReplyID: isWaiting ? nil : completedReplyID,
                                       detectsScrollWheel: !useModernScroll,
                                       onChange: { [bottomState] atBottom in
                                           bottomState.update(atBottom)
                                       },
                                       onUserScroll: {
                                           cancelAlignmentTasks()
                                           viewport.followsLatestContent = false
                                           viewport.readerMoved = true
                                           if viewport.isScrollable {
                                               composerCompact.collapse()
                                           }
                                       },
                                       onUserScrollEnded: {
                                           resumeFollowingAtBottomIfWaiting()
                                       },
                                       onNearTop: onNearTop,
                                       onNearBottom: onNearBottom)
                }
            }
            .anchorPreference(key: TranscriptBoundsKey.self, value: .bounds) { $0 }
        }
        .coordinateSpace(name: "transcriptScroll")
        .environment(\.transcriptVisibleInsets, EdgeInsets(top: AgentLayout.headerHeight + 8, leading: 0, bottom: bottomInset + 8, trailing: 0))
        .scrollIndicators(.never)
        .overlayPreferenceValue(TranscriptBoundsKey.self) { anchor in
            GeometryReader { geometry in
                if let anchor {
                    let frame = geometry[anchor]
                    let bottom = composerCompact.isCompact ? AgentLayout.compactComposerOuterHeight : bottomInset
                    let covered = AgentLayout.headerHeight + bottom
                    let height = geometry.size.height - covered
                    if height > 0, frame.height > geometry.size.height + 1 {
                        FadingScrollIndicator(offset: -frame.minY, viewport: height, total: frame.height - covered)
                            .offset(y: AgentLayout.headerHeight)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onDisappear { cancelAlignmentTasks(); viewport.followsLatestContent = false; viewport.cancelReadingAnchor(); scrollActivity.reset(); composerCompact.expand() }
        .onChange(of: replyNavigation) { _, request in
            guard let request else { return }
            cancelAlignmentTasks()
            viewport.revealReply(request.targetID, fallbackMessageID: request.messageID, reduceMotion: reduceMotion)
        }
        .onChange(of: isWaiting) { _, waiting in
            if !waiting { submissionTask?.cancel() }
        }
        .onChange(of: completedReplyID) { oldID, newID in
            viewport.followsLatestContent = false
            if let newID, newID != oldID, !viewport.readerMoved {
                cancelAlignmentTasks()
                replyTask = viewport.smoothAlignLatestContent(replyID: newID, reduceMotion: reduceMotion)
            }
        }
        .modifier(TranscriptScrollPlatformModifier(
            useModernScroll: useModernScroll,
            viewport: viewport,
            scrollActivity: scrollActivity,
            composerCompact: composerCompact,
            onCancelTasks: cancelAlignmentTasks,
            onScrollSettled: resumeFollowingAtBottomIfWaiting
        ))
        .onAppear {
            viewport.readerMoved = false
            viewport.followsLatestContent = true
            bottomTask?.cancel()
            bottomTask = alignTranscriptContent(viewport: viewport, replyID: isWaiting ? nil : completedReplyID)
        }
        .overlay(alignment: .bottom) {
            TranscriptReturnToBottomOverlay(bottomState: bottomState, composerCompact: composerCompact, hasNewer: hasNewer, bottomInset: bottomInset) {
                cancelAlignmentTasks()
                loadLatest()
                bottomTask = viewport.returnToBottom(reduceMotion: reduceMotion, resumeFollowing: isWaiting)
            }
        }
        .onChange(of: submittedMessageID) { oldID, newID in
            // A new outgoing message resumes normal bottom-following, even after manual reading.
            viewport.followsLatestContent = false
            if let newID, newID != oldID, isWaiting {
                cancelAlignmentTasks()
                viewport.readerMoved = false
                submissionTask = alignTranscriptContent(viewport: viewport, replyID: nil)
            }
        }
    }
}

private struct TranscriptScrollPlatformModifier: ViewModifier {
    let useModernScroll: Bool
    let viewport: TranscriptViewport
    let scrollActivity: TranscriptScrollActivity
    let composerCompact: ComposerCompactState
    let onCancelTasks: () -> Void
    let onScrollSettled: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15, *), useModernScroll {
            content
                // Open at the latest message; starting at the top made the first frame jump down.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.top, for: .sizeChanges)
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .interacting, .decelerating:
                        scrollActivity.beginScrolling()
                        if phase == .interacting, viewport.isScrollable {
                            composerCompact.collapse()
                        }
                    case .idle:
                        scrollActivity.endScrolling()
                        onScrollSettled()
                    default:
                        break
                    }
                    if phase == .interacting {
                        viewport.handleScrollPhaseChange(isTrackingOnly: false)
                        viewport.followsLatestContent = false
                        onCancelTasks()
                        viewport.readerMoved = true
                    } else if phase == .tracking, viewport.isProgrammaticallyScrolling {
                        // Only let a stationary finger touch interrupt an in-flight programmatic scroll;
                        // resting on the trackpad while waiting must not detach reply following.
                        viewport.handleScrollPhaseChange(isTrackingOnly: true)
                        viewport.followsLatestContent = false
                        onCancelTasks()
                        viewport.readerMoved = true
                    }
                }
        } else {
            content.defaultScrollAnchor(.top)
        }
    }
}

/// Progressively reveals a prepended history page from bottom to top on actual display frames
/// so building native Markdown views never blocks the main thread for hundreds of milliseconds.
@MainActor @Observable
private final class TranscriptPrependPacer {
    private(set) var hiddenLeadingCount = 0
    @ObservationIgnored private var trackedAnchorID: String?
    @ObservationIgnored private var trackedExpectedFirstID: String?
    @ObservationIgnored private var trackedItems: [ChatItem] = []
    @ObservationIgnored private var stageTask: Task<Void, Never>?

    var isStaging: Bool { hiddenLeadingCount > 0 }

    func visibleItems(from items: [ChatItem]) -> [ChatItem] {
        guard hiddenLeadingCount > 0 else { return items }
        guard hiddenLeadingCount < items.count,
              items.first?.id == trackedExpectedFirstID,
              trackedAnchorID == nil || items[hiddenLeadingCount...].contains(where: { $0.id == trackedAnchorID }) else {
            return items
        }
        return Array(items[hiddenLeadingCount...])
    }

    func beginPrepend(previousFirstID: String?, updatedItems: [ChatItem], viewport: TranscriptViewport) {
        stageTask?.cancel()
        stageTask = nil
        guard let previousFirstID,
              let anchorIndex = updatedItems.firstIndex(where: { $0.id == previousFirstID }),
              anchorIndex > 0 else {
            reset(viewport: viewport)
            return
        }
        let initialStart = Self.nextBatchStart(before: anchorIndex, totalPrepended: anchorIndex, in: updatedItems)
        guard initialStart > 0 else {
            reset(viewport: viewport)
            return
        }
        trackedAnchorID = previousFirstID
        trackedExpectedFirstID = updatedItems.first?.id
        trackedItems = updatedItems
        hiddenLeadingCount = initialStart
        viewport.setStagingPrepend(true)
        stageTask = Task { @MainActor [weak self, weak viewport] in
            // Yield until the current run-loop turn's layout/commit finishes plus one display interval,
            // so batches never coalesce into one stall and never stall on inactive windows.
            guard await Self.waitForNextCommit(), !Task.isCancelled else { return }
            while !Task.isCancelled, let self, self.hiddenLeadingCount > 0 {
                viewport?.prepareForStagedBatch()
                let nextStart = Self.nextBatchStart(before: self.hiddenLeadingCount, totalPrepended: anchorIndex, in: self.trackedItems)
                self.hiddenLeadingCount = nextStart
                if nextStart == 0 { break }
                guard await Self.waitForNextCommit() else { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.trackedAnchorID = nil
            self.trackedExpectedFirstID = nil
            self.trackedItems = []
            self.stageTask = nil
            viewport?.setStagingPrepend(false)
        }
    }

    func cancel(viewport: TranscriptViewport? = nil) {
        stageTask?.cancel()
        stageTask = nil
        reset(viewport: viewport)
    }

    private func reset(viewport: TranscriptViewport?) {
        hiddenLeadingCount = 0
        trackedAnchorID = nil
        trackedExpectedFirstID = nil
        trackedItems = []
        viewport?.setStagingPrepend(false)
    }

    private static func estimatedRenderCost(of item: ChatItem) -> Int {
        guard item.kind == .assistant || item.kind == .toolNarration else { return 1 }
        let text = item.text
        var cost = 1 + min(3, text.count / 500)
        if text.contains("```") { cost += 5 }
        if text.contains("\n|") || text.hasPrefix("|") { cost += 6 }
        if text.contains("\n- ") || text.contains("\n1. ") { cost += 3 }
        return cost
    }

    private static func nextBatchStart(before endIndex: Int, totalPrepended: Int, in items: [ChatItem]) -> Int {
        guard endIndex > 6 else { return 0 }
        let remainingCost = items[0..<endIndex].reduce(0) { $0 + estimatedRenderCost(of: $1) }
        if remainingCost <= 36 { return 0 }
        // Split heavy Markdown pages into at most 2–3 quick frames to avoid blocking trackpad scrolling.
        let minItems = max(4, min(8, (totalPrepended + 1) / 2))
        let budget = 40
        var index = endIndex
        var spent = 0
        var count = 0
        while index > 0 && count < 12 {
            let cost = estimatedRenderCost(of: items[index - 1])
            if count >= minItems && spent + cost > budget { break }
            index -= 1
            spent += cost
            count += 1
        }
        return index <= 3 ? 0 : index
    }

    private static func waitForNextCommit() async -> Bool {
        // First hop onto the next main-queue turn (after SwiftUI/AppKit finishes laying out and
        // committing the current batch), then pause one frame interval so presentation & events run.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
        guard !Task.isCancelled else { return false }
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return false }
        return !Task.isCancelled
    }
}

private struct TranscriptViewportKey: EnvironmentKey {
    static let defaultValue: TranscriptViewport? = nil
}

private extension EnvironmentValues {
    var transcriptViewport: TranscriptViewport? {
        get { self[TranscriptViewportKey.self] }
        set { self[TranscriptViewportKey.self] = newValue }
    }
}

private struct ReplyRevealHighlight: Equatable {
    let messageID: String
    let token: UUID
    let triggeredAt: Date
}

@MainActor @Observable
private final class ReplyRevealHighlightState {
    private(set) var current: ReplyRevealHighlight?

    func trigger(messageID: String) {
        current = ReplyRevealHighlight(messageID: messageID, token: UUID(), triggeredAt: Date())
    }

    func clear() {
        current = nil
    }
}

struct ReplyRevealRippleFrame: Equatable {
    let borderOpacity: Double
    let rippleOpacity: Double
    let rippleSpread: CGFloat
    let rippleLineWidth: CGFloat

    static let duration: TimeInterval = 0.80

    static func evaluate(elapsed: TimeInterval, isDark: Bool, reduceMotion: Bool) -> Self {
        let t = max(0, min(1, elapsed / duration))
        let borderEnvelope: Double
        if t < 0.14 {
            borderEnvelope = sin((t / 0.14) * (.pi / 2))
        } else if t < 0.88 {
            let decay = (t - 0.14) / 0.74
            borderEnvelope = (1 - decay) * (1 - decay)
        } else {
            borderEnvelope = 0
        }
        let borderPeak = isDark ? 0.88 : 0.78
        let borderOpacity = borderEnvelope * borderPeak

        guard !reduceMotion else {
            return Self(borderOpacity: borderOpacity, rippleOpacity: 0, rippleSpread: 0, rippleLineWidth: 0)
        }

        let eased = 1 - pow(1 - t, 3)
        let rippleEnvelope: Double
        if t < 0.10 {
            rippleEnvelope = t / 0.10
        } else {
            let decay = (t - 0.10) / 0.90
            rippleEnvelope = pow(1 - decay, 1.8)
        }
        let ripplePeak = isDark ? 0.56 : 0.46
        return Self(
            borderOpacity: borderOpacity,
            rippleOpacity: rippleEnvelope * ripplePeak,
            rippleSpread: CGFloat(eased) * 7,
            rippleLineWidth: CGFloat(1.75 - eased * 1.0)
        )
    }
}

/// Neutral edge flash and concentric ripple ring played once after scrolling to a replied message.
private struct ReplyRevealRippleOverlay: View {
    let messageID: String
    let cornerRadii: RectangleCornerRadii

    @Environment(\.transcriptViewport) private var viewport
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeToken: UUID?
    @State private var activeStartDate: Date?
    @State private var lastPlayedToken: UUID?

    private var matchedHighlight: ReplyRevealHighlight? {
        guard let highlight = viewport?.revealHighlight.current,
              highlight.messageID == messageID else { return nil }
        return highlight
    }

    var body: some View {
        let matched = matchedHighlight
        Group {
            if let startDate = activeStartDate {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: false)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startDate))
                    let frame = ReplyRevealRippleFrame.evaluate(
                        elapsed: elapsed,
                        isDark: scheme == .dark,
                        reduceMotion: reduceMotion
                    )
                    let tint = SolidWindowPalette.actionFill(scheme)
                    ZStack {
                        if frame.rippleOpacity > 0.002 {
                            let expandedRadii = RectangleCornerRadii(
                                topLeading: cornerRadii.topLeading + frame.rippleSpread,
                                bottomLeading: cornerRadii.bottomLeading + frame.rippleSpread,
                                bottomTrailing: cornerRadii.bottomTrailing + frame.rippleSpread,
                                topTrailing: cornerRadii.topTrailing + frame.rippleSpread
                            )
                            UnevenRoundedRectangle(cornerRadii: expandedRadii, style: .circular)
                                .stroke(tint.opacity(frame.rippleOpacity), lineWidth: frame.rippleLineWidth)
                                .padding(-frame.rippleSpread)
                        }
                        if frame.borderOpacity > 0.002 {
                            UnevenRoundedRectangle(cornerRadii: cornerRadii, style: .circular)
                                .strokeBorder(tint.opacity(frame.borderOpacity), lineWidth: 1.5)
                        }
                    }
                    .accessibilityIdentifier("reply-reveal-ripple-" + messageID)
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if let matched, matched.token != lastPlayedToken,
               Date().timeIntervalSince(matched.triggeredAt) < 0.25 {
                startRipple(token: matched.token)
            }
        }
        .onChange(of: matched?.token) { _, newToken in
            guard let newToken, newToken != lastPlayedToken else { return }
            startRipple(token: newToken)
        }
        .task(id: activeToken) {
            guard activeToken != nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(Int((ReplyRevealRippleFrame.duration + 0.05) * 1000)))
            } catch {
                return
            }
            activeStartDate = nil
            activeToken = nil
        }
    }

    private func startRipple(token: UUID) {
        lastPlayedToken = token
        activeStartDate = Date()
        activeToken = token
    }
}

@MainActor
private final class TranscriptViewport {
    let revealHighlight = ReplyRevealHighlightState()
    enum AutoLoadDirection {
        case older
        case newer
    }

    private enum AnchorMode {
        case preservePosition
        case revealReply
    }

    private struct WeakAnchor {
        let id: NSUserInterfaceItemIdentifier
        /// For `.preservePosition`: last observed document Y (delta compensation preserves live scrolling).
        /// For `.revealReply`: desired top inset relative to the clip view.
        var referenceY: CGFloat
        weak var view: NSView?
    }

    private struct WeakView {
        weak var view: NSView?
    }

    private var markerRegistry: [NSUserInterfaceItemIdentifier: WeakView] = [:]

    func registerMarker(_ view: NSView, id: NSUserInterfaceItemIdentifier) {
        markerRegistry[id] = WeakView(view: view)
    }

    func unregisterMarker(_ view: NSView, id: NSUserInterfaceItemIdentifier) {
        if markerRegistry[id]?.view === view {
            markerRegistry.removeValue(forKey: id)
        }
    }

    func marker(for id: NSUserInterfaceItemIdentifier, in document: NSView) -> NSView? {
        if let view = markerRegistry[id]?.view, view.identifier == id, view.isDescendant(of: document) {
            return view
        }
        return nil
    }

    weak var scroll: NSScrollView?
    var readerMoved = true
    var followsLatestContent = false
    var isLiveScrolling = false

    var replyID: String?

    private var anchorMode: AnchorMode = .preservePosition
    private var readingAnchors: [WeakAnchor] = []
    private var anchorTask: Task<Void, Never>?
    private var animatingReply = false
    private var returningToBottom = false
    private var replyAnimationGeneration = 0
    private var returnToBottomGeneration = 0
    private var initialized = false
    private var isAligning = false
    private(set) var isRestoringPosition = false
    private(set) var isStagingPrepend = false
    private var preUpdateDocumentHeight: CGFloat?
    private var scrollGeneration = 0
    private var lastAutoLoadScrollGeneration = -1
    private var lastAutoLoadAt: TimeInterval = 0

    var isAnimatingReply: Bool { animatingReply }
    var isReturningToBottom: Bool { returningToBottom }
    var isRevealingReply: Bool { anchorMode == .revealReply && (!readingAnchors.isEmpty || animatingReply) }
    var isProgrammaticallyScrolling: Bool { animatingReply || returningToBottom || isRevealingReply }

    func cancelActiveAnimations() {
        replyAnimationGeneration &+= 1
        returnToBottomGeneration &+= 1
        animatingReply = false
        returningToBottom = false
    }

    func resumeFollowingAtBottom() {
        readerMoved = false
        followsLatestContent = true
        replyID = nil
    }
    var isScrollable: Bool {
        guard let scroll, let document = scroll.documentView else { return false }
        return document.bounds.height - scroll.contentView.bounds.height > 1
    }

    var shouldSyncPreserveOnBoundsChange: Bool {
        !animatingReply && anchorMode == .preservePosition && !readingAnchors.isEmpty
    }

    var canCheckAutoLoad: Bool {
        readerMoved && !followsLatestContent && !animatingReply && !returningToBottom && !isStagingPrepend
    }

    func noteScrollActivity() {
        scrollGeneration &+= 1
    }

    func beginAutoLoadIfAllowed(direction: AutoLoadDirection) -> Bool {
        guard canCheckAutoLoad else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAutoLoadAt >= 0.25 else { return false }
        // Require a scroll movement since the previous auto-load so tiny pages cannot loop endlessly.
        if lastAutoLoadScrollGeneration == scrollGeneration {
            return false
        }
        lastAutoLoadAt = now
        lastAutoLoadScrollGeneration = scrollGeneration
        return true
    }

    func resetAutoLoadLatch() {
        lastAutoLoadScrollGeneration = -1
        lastAutoLoadAt = 0
    }

    func isNearAutoLoadEdge(_ direction: AutoLoadDirection, tolerance: CGFloat) -> Bool {
        guard let scroll, let document = scroll.documentView else { return false }
        let clipBounds = scroll.contentView.bounds
        let maxY = max(0, document.bounds.height - clipBounds.height)
        guard maxY > 1 else { return false }
        let currentY = clipBounds.minY
        switch direction {
        case .older:
            return currentY <= tolerance
        case .newer:
            return maxY - currentY <= tolerance
        }
    }

    func setStagingPrepend(_ active: Bool) {
        isStagingPrepend = active
        if !active {
            lastAutoLoadAt = ProcessInfo.processInfo.systemUptime
            if followsLatestContent && !readerMoved {
                readingAnchors = []
            }
        }
    }

    func prepareInitialAlignmentIfNeeded(replyID: String?) {
        guard !initialized else { return }
        initialized = true
        readerMoved = false
        followsLatestContent = true
        self.replyID = replyID
    }

    private func captureVisibleAnchors(in scroll: NSScrollView, document: NSView) -> [WeakAnchor] {
        func registered(prefixes: [String]) -> [NSView] {
            var stale: [NSUserInterfaceItemIdentifier] = []
            var matches: [NSView] = []
            for (id, entry) in markerRegistry {
                guard let view = entry.view else { stale.append(id); continue }
                guard view.isDescendant(of: document) else { continue }
                let raw = id.rawValue
                if prefixes.contains(where: { raw.hasPrefix($0) }) {
                    matches.append(view)
                }
            }
            for id in stale { markerRegistry.removeValue(forKey: id) }
            return matches
        }
        func collect(_ view: NSView, prefixes: [String]) -> [NSView] {
            if let raw = view.identifier?.rawValue, prefixes.contains(where: { raw.hasPrefix($0) }) {
                return [view]
            }
            return view.subviews.flatMap { collect($0, prefixes: prefixes) }
        }
        var markers = registered(prefixes: ["transcript-reply-", "transcript-item-"])
        if markers.isEmpty {
            markers = registered(prefixes: ["transcript-group-"])
        }
        if markers.isEmpty {
            markers = collect(document, prefixes: ["transcript-reply-", "transcript-item-"])
        }
        if markers.isEmpty {
            markers = collect(document, prefixes: ["transcript-group-"])
        }
        let clipBounds = scroll.contentView.bounds
        let baselineY = scroll.contentView.constrainBoundsRect(clipBounds).minY
        let visibleTop = baselineY + AgentLayout.headerHeight + 12
        let visibleBottom = baselineY + clipBounds.height
        let sorted: [(id: NSUserInterfaceItemIdentifier, view: NSView, rect: NSRect)] = markers.compactMap { view in
            guard let id = view.identifier else { return nil }
            let rect = scroll.contentView.convert(view.bounds, from: view)
            guard rect.height > 0.5 else { return nil }
            return (id, view, rect)
        }.sorted { lhs, rhs in
            if abs(lhs.rect.minY - rhs.rect.minY) > 0.5 { return lhs.rect.minY < rhs.rect.minY }
            return lhs.rect.maxY < rhs.rect.maxY
        }
        let fullyStarted = sorted.filter { $0.rect.minY >= visibleTop - 4 && $0.rect.minY < visibleBottom }
        var candidates = !fullyStarted.isEmpty
            ? fullyStarted
            : sorted.filter { $0.rect.maxY > visibleTop && $0.rect.minY < visibleBottom }
        if candidates.isEmpty {
            candidates = sorted.filter { $0.rect.intersects(clipBounds) }
        }
        if candidates.isEmpty, let first = sorted.first {
            candidates = [first]
        }
        return candidates.prefix(4).map { WeakAnchor(id: $0.id, referenceY: $0.rect.minY, view: $0.view) }
    }

    private func hasActiveVisiblePreserveAnchor(in scroll: NSScrollView, document: NSView) -> Bool {
        guard anchorMode == .preservePosition,
              !readingAnchors.isEmpty,
              let (_, marker) = resolveAnchorView(in: document) else {
            return false
        }
        let rect = scroll.contentView.convert(marker.bounds, from: marker)
        guard rect.height > 0.5 else { return false }
        let clipBounds = scroll.contentView.bounds
        let baselineY = scroll.contentView.constrainBoundsRect(clipBounds).minY
        let visibleTop = baselineY + AgentLayout.headerHeight + 12
        let visibleBottom = baselineY + clipBounds.height
        return rect.maxY > visibleTop && rect.minY < visibleBottom
    }

    func preserveReadingPosition(_ update: () -> Void) {
        guard let scroll, let document = scroll.documentView else { update(); return }
        followsLatestContent = false
        readerMoved = true
        cancelReadingAnchor()
        anchorMode = .preservePosition
        preUpdateDocumentHeight = document.bounds.height
        readingAnchors = captureVisibleAnchors(in: scroll, document: document)
        update()
        anchorTask = Task { @MainActor [weak self] in
            var lastHeight = self?.scroll?.documentView?.bounds.height ?? 0
            var heightChanged = false
            var settledPasses = 0
            for _ in 0..<80 {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.readingAnchors.isEmpty { return }
                if self.isStagingPrepend {
                    settledPasses = 0
                    continue
                }
                self.restoreReadingPosition(layoutIfNeeded: true)
                let currentHeight = self.scroll?.documentView?.bounds.height ?? lastHeight
                if let pre = self.preUpdateDocumentHeight, abs(currentHeight - pre) > 0.5 {
                    heightChanged = true
                }
                if abs(currentHeight - lastHeight) <= 0.5 {
                    settledPasses += 1
                    if settledPasses >= (heightChanged ? 5 : 10) { break }
                } else {
                    settledPasses = 0
                }
                lastHeight = currentHeight
            }
            if let self, !self.isStagingPrepend {
                self.readingAnchors = []
                self.preUpdateDocumentHeight = nil
            }
        }
    }

    /// Re-captures current visible item coordinates before a staged batch inserts more content above.
    func prepareForStagedBatch() {
        guard let scroll, let document = scroll.documentView else { return }
        anchorMode = .preservePosition
        readingAnchors = captureVisibleAnchors(in: scroll, document: document)
    }

    /// Classifies where a message currently sits relative to the visible scroll viewport in O(1).
    func placementRelativeToViewport(messageID: String?) -> TranscriptCardPlacement {
        guard let messageID, let scroll, let document = scroll.documentView else { return .visible }
        let key = NSUserInterfaceItemIdentifier("transcript-reply-" + messageID)
        guard let view = marker(for: key, in: document) else { return .visible }
        let rect = scroll.contentView.convert(view.bounds, from: view)
        guard rect.height > 0.5 else { return .visible }
        let clipBounds = scroll.contentView.bounds
        let baselineY = scroll.contentView.constrainBoundsRect(clipBounds).minY
        let visibleTop = baselineY + AgentLayout.headerHeight + 12
        let visibleBottom = baselineY + clipBounds.height
        if rect.maxY <= visibleTop + 8 { return .above }
        if rect.minY >= visibleBottom { return .below }
        return .visible
    }

    /// Preserves the reader's current visible bubble across an asynchronous layout change
    /// (such as a link card finishing its fetch or a collapsed offscreen group re-expanding)
    /// without detaching bottom-following or interrupting active programmatic/prepend anchors.
    func preserveReadingPositionForAsyncLayoutChange(_ update: () -> Void) {
        let activelyFollowingBottom = followsLatestContent && !readerMoved && (isNearBottom || replyID != nil)
        guard !activelyFollowingBottom, !isProgrammaticallyScrolling, !isStagingPrepend,
              let scroll, let document = scroll.documentView else {
            update()
            return
        }
        if anchorMode == .preservePosition, !readingAnchors.isEmpty {
            restoreReadingPosition(layoutIfNeeded: true)
        }
        anchorTask?.cancel()
        anchorTask = nil
        anchorMode = .preservePosition
        if preUpdateDocumentHeight == nil {
            preUpdateDocumentHeight = document.bounds.height
        }
        if !hasActiveVisiblePreserveAnchor(in: scroll, document: document) {
            readingAnchors = captureVisibleAnchors(in: scroll, document: document)
        }
        update()
        guard !readingAnchors.isEmpty else {
            preUpdateDocumentHeight = nil
            return
        }
        restoreReadingPosition(layoutIfNeeded: false)
        anchorTask = Task { @MainActor [weak self] in
            var lastHeight = self?.scroll?.documentView?.bounds.height ?? 0
            var heightChanged = false
            var settledPasses = 0
            for _ in 0..<24 {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.readingAnchors.isEmpty || self.isStagingPrepend { return }
                self.restoreReadingPosition(layoutIfNeeded: true)
                let currentHeight = self.scroll?.documentView?.bounds.height ?? lastHeight
                if let pre = self.preUpdateDocumentHeight, abs(currentHeight - pre) > 0.5 {
                    heightChanged = true
                }
                if abs(currentHeight - lastHeight) <= 0.5 {
                    settledPasses += 1
                    if settledPasses >= (heightChanged ? 4 : 10) { break }
                } else {
                    settledPasses = 0
                }
                lastHeight = currentHeight
            }
            if let self, !self.isStagingPrepend, self.anchorMode == .preservePosition {
                self.readingAnchors = []
                self.preUpdateDocumentHeight = nil
            }
        }
    }

    func revealReply(_ targetID: String, fallbackMessageID: String? = nil, reduceMotion: Bool) {
        cancelReadingAnchor()
        revealHighlight.clear()
        followsLatestContent = false
        readerMoved = true
        isLiveScrolling = false
        anchorMode = .revealReply
        // The marker is on the bubble or card, so subtract the bubble inset as well.
        let primaryAnchor = WeakAnchor(
            id: NSUserInterfaceItemIdentifier("transcript-reply-" + targetID),
            referenceY: AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset,
            view: nil
        )
        if let fallbackMessageID, fallbackMessageID != targetID {
            readingAnchors = [
                primaryAnchor,
                WeakAnchor(
                    id: NSUserInterfaceItemIdentifier("transcript-reply-" + fallbackMessageID),
                    referenceY: AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset,
                    view: nil
                )
            ]
        } else {
            readingAnchors = [primaryAnchor]
        }
        animatingReply = !reduceMotion
        anchorTask = Task { @MainActor [weak self] in
            // Let a newly loaded history page settle before measuring the destination.
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if !reduceMotion {
                await self.animateScroll { self.revealOrigin(layoutIfNeeded: true)?.y }
            }
            guard !Task.isCancelled else { return }
            self.animatingReply = false
            self.restoreReadingPosition(layoutIfNeeded: true)
            let highlightID: String
            if let document = self.scroll?.documentView,
               let (index, _) = self.resolveAnchorView(in: document),
               index < self.readingAnchors.count {
                let raw = self.readingAnchors[index].id.rawValue
                highlightID = raw.hasPrefix("transcript-reply-")
                    ? String(raw.dropFirst("transcript-reply-".count))
                    : targetID
            } else {
                highlightID = targetID
            }
            self.revealHighlight.trigger(messageID: highlightID)
            for _ in 0..<30 {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                self.restoreReadingPosition(layoutIfNeeded: true)
            }
            self.readingAnchors = []
        }
    }

    func cancelReadingAnchor() {
        anchorTask?.cancel()
        anchorTask = nil
        readingAnchors = []
        animatingReply = false
        preUpdateDocumentHeight = nil
    }

    /// Cancels reveal animations immediately; delta-based preserve anchors coexist with live scrolling.
    func handleScrollPhaseChange(isTrackingOnly: Bool) {
        if anchorMode == .revealReply {
            cancelReadingAnchor()
        }
    }

    func handleUserLiveScrollBegan() {
        isLiveScrolling = true
        noteScrollActivity()
        if anchorMode == .revealReply {
            cancelReadingAnchor()
        }
    }

    func handleUserLiveScrollEnded() {
        isLiveScrolling = false
    }

    func restoreReadingPosition(layoutIfNeeded: Bool = true) {
        guard !animatingReply, !isRestoringPosition, !readingAnchors.isEmpty, let scroll, let document = scroll.documentView else { return }
        isRestoringPosition = true
        defer { isRestoringPosition = false }
        if layoutIfNeeded { document.layoutSubtreeIfNeeded() }

        switch anchorMode {
        case .revealReply:
            guard let origin = revealOrigin(layoutIfNeeded: false) else { return }
            if abs(scroll.contentView.bounds.minY - origin.y) > 0.5 {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        case .preservePosition:
            guard let (index, marker) = resolveAnchorView(in: document) else { return }
            let newDocumentY = scroll.contentView.convert(marker.bounds, from: marker).minY
            let deltaY = newDocumentY - readingAnchors[index].referenceY
            guard abs(deltaY) > 0.5 else { return }
            for i in readingAnchors.indices {
                if i == index {
                    readingAnchors[i].referenceY = newDocumentY
                } else if let other = readingAnchors[i].view,
                          other.identifier == readingAnchors[i].id,
                          other.isDescendant(of: document) {
                    readingAnchors[i].referenceY = scroll.contentView.convert(other.bounds, from: other).minY
                } else {
                    readingAnchors[i].referenceY += deltaY
                }
            }
            var bounds = scroll.contentView.bounds
            // Absorb top rubber-band overscroll on upward prepends while preserving any live user delta.
            let baseY = deltaY > 0 ? max(0, bounds.minY) : bounds.minY
            bounds.origin.y = baseY + deltaY
            let origin = scroll.contentView.constrainBoundsRect(bounds).origin
            if abs(scroll.contentView.bounds.minY - origin.y) > 0.5 {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }

    private func resolveAnchorView(in document: NSView) -> (Int, NSView)? {
        for (index, anchor) in readingAnchors.enumerated() {
            if let marker = anchor.view, marker.identifier == anchor.id, marker.isDescendant(of: document) {
                return (index, marker)
            }
            if let registered = marker(for: anchor.id, in: document) {
                readingAnchors[index].view = registered
                return (index, registered)
            }
        }
        let targetIDs = Set(readingAnchors.map(\.id))
        var found: [NSUserInterfaceItemIdentifier: NSView] = [:]
        func collect(_ view: NSView) {
            if let id = view.identifier, targetIDs.contains(id) {
                found[id] = view
                if found.count == targetIDs.count { return }
            }
            for child in view.subviews {
                collect(child)
                if found.count == targetIDs.count { return }
            }
        }
        collect(document)
        guard let index = readingAnchors.firstIndex(where: { found[$0.id] != nil }),
              let marker = found[readingAnchors[index].id] else { return nil }
        readingAnchors[index].view = marker
        return (index, marker)
    }

    private func revealOrigin(layoutIfNeeded: Bool) -> NSPoint? {
        guard !readingAnchors.isEmpty, let scroll, let document = scroll.documentView else { return nil }
        if layoutIfNeeded { document.layoutSubtreeIfNeeded() }
        guard let (index, marker) = resolveAnchorView(in: document) else { return nil }
        var bounds = scroll.contentView.bounds
        bounds.origin.y = scroll.contentView.convert(marker.bounds, from: marker).minY - readingAnchors[index].referenceY
        return scroll.contentView.constrainBoundsRect(bounds).origin
    }

    private func latestAlignmentTargetY(layoutIfNeeded: Bool) -> CGFloat? {
        guard let scroll, let document = scroll.documentView else { return nil }
        if layoutIfNeeded { document.layoutSubtreeIfNeeded() }
        guard let bottomY else { return nil }
        var bounds = scroll.contentView.bounds
        bounds.origin.y = bottomY
        if let replyID {
            let replyKey = NSUserInterfaceItemIdentifier("transcript-reply-" + replyID)
            func findReply(_ view: NSView) -> NSView? {
                if view.identifier == replyKey { return view }
                return view.subviews.compactMap(findReply).first
            }
            // Wait for the completed bubble to replace the typing indicator before moving.
            guard let reply = marker(for: replyKey, in: document) ?? findReply(document) else { return nil }
            let rect = scroll.contentView.convert(reply.bounds, from: reply)
            guard rect.height > 0.5 else { return nil }
            let topInset = AgentLayout.headerHeight + 12 + AgentLayout.messageVerticalInset
            let replyStart = document.isFlipped
                ? rect.minY - topInset
                : rect.maxY + topInset - bounds.height
            // Follow ordinary messages to the bottom, but never scroll past an unread reply's start.
            bounds.origin.y = document.isFlipped ? min(bottomY, replyStart) : max(bottomY, replyStart)
        }
        return scroll.contentView.constrainBoundsRect(bounds).origin.y
    }

    func alignLatestContent(layoutIfNeeded: Bool = true) -> Bool {
        guard !isAligning else { return true }
        guard let scroll else { return false }
        isAligning = true
        defer { isAligning = false }
        guard let targetY = latestAlignmentTargetY(layoutIfNeeded: layoutIfNeeded) else { return false }
        let origin = NSPoint(x: scroll.contentView.bounds.minX, y: targetY)
        if abs(scroll.contentView.bounds.minY - origin.y) > 0.5 {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return true
    }

    func smoothAlignLatestContent(replyID: String?, reduceMotion: Bool) -> Task<Void, Never> {
        if reduceMotion {
            return alignTranscriptContent(viewport: self, replyID: replyID)
        }
        cancelReadingAnchor()
        self.replyID = replyID
        followsLatestContent = true
        replyAnimationGeneration &+= 1
        let generation = replyAnimationGeneration
        animatingReply = true
        return Task { @MainActor in
            defer {
                if self.replyAnimationGeneration == generation {
                    self.animatingReply = false
                }
            }
            // Wait for the newly inserted bubble and reply marker to lay out before gliding.
            var resolvedTargetY: CGFloat?
            for _ in 0..<30 {
                guard !Task.isCancelled, !self.readerMoved else { return }
                if let y = self.latestAlignmentTargetY(layoutIfNeeded: true) {
                    resolvedTargetY = y
                    break
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            guard !Task.isCancelled, !self.readerMoved, let scroll = self.scroll, let resolvedTargetY else { return }
            if abs(scroll.contentView.bounds.minY - resolvedTargetY) > 1 {
                await self.animateScroll {
                    self.latestAlignmentTargetY(layoutIfNeeded: false)
                }
            }
            // Settle any trailing native Markdown measurement and spring entrance passes cleanly.
            var lastDocHeight: CGFloat = -1
            var lastClipY: CGFloat = -1
            var settledPasses = 0
            for _ in 0..<24 {
                guard !Task.isCancelled, !self.readerMoved else { return }
                let aligned = self.shouldSyncPreserveOnBoundsChange ? false : self.alignLatestContent()
                if aligned, !self.isStagingPrepend,
                   let doc = scroll.documentView {
                    let h = doc.bounds.height
                    let y = scroll.contentView.bounds.minY
                    if abs(h - lastDocHeight) <= 0.5 && abs(y - lastClipY) <= 0.5 {
                        settledPasses += 1
                        if settledPasses >= 5 { return }
                    } else {
                        settledPasses = 0
                    }
                    lastDocHeight = h
                    lastClipY = y
                } else {
                    settledPasses = 0
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
        }
    }

    private var bottomY: CGFloat? {
        guard let scroll, let document = scroll.documentView else { return nil }
        let bounds = scroll.contentView.convert(document.bounds, from: document)
        return document.isFlipped
            ? max(bounds.minY, bounds.maxY - scroll.contentView.bounds.height)
            : bounds.minY
    }

    var isAtBottom: Bool {
        guard let scroll, let bottomY else { return false }
        return abs(scroll.contentView.bounds.minY - bottomY) <= 1
    }

    var isNearBottom: Bool {
        guard let scroll, let document = scroll.documentView, let bottomY else { return false }
        let currentY = scroll.contentView.bounds.minY
        return document.isFlipped ? (bottomY - currentY <= 4) : (currentY - bottomY <= 4)
    }

    func returnToBottom(reduceMotion: Bool, resumeFollowing: Bool = false) -> Task<Void, Never> {
        cancelReadingAnchor()
        readerMoved = true
        isLiveScrolling = false
        followsLatestContent = false
        returnToBottomGeneration &+= 1
        let generation = returnToBottomGeneration
        returningToBottom = true
        return Task { @MainActor in
            defer {
                if self.returnToBottomGeneration == generation {
                    self.returningToBottom = false
                }
            }
            guard !Task.isCancelled, let scroll else { return }
            scroll.layoutSubtreeIfNeeded()
            scroll.documentView?.layoutSubtreeIfNeeded()
            if !reduceMotion {
                await animateScroll { self.bottomY }
            }
            // A newly loaded page can finish measuring its rich text after the animation.
            var settledPasses = 0
            for _ in 0..<12 {
                guard !Task.isCancelled, let bottomY else { return }
                if !isAtBottom {
                    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: bottomY))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                settledPasses = isAtBottom ? settledPasses + 1 : 0
                if settledPasses >= 3 { break }
            }
            if resumeFollowing, !Task.isCancelled, self.returnToBottomGeneration == generation, isNearBottom {
                resumeFollowingAtBottom()
            }
        }
    }

    private func animateScroll(to destinationY: () -> CGFloat?) async {
        guard let scroll else { return }
        let start = scroll.contentView.bounds.origin
        let startedAt = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled, let targetY = destinationY() {
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - startedAt) / 0.22)
            let eased = 1 - pow(1 - progress, 3)
            let origin = NSPoint(x: start.x, y: start.y + (targetY - start.y) * eased)
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            if progress >= 1 { return }
            do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
        }
    }
}

private struct TranscriptGroupCollapseObserver: View {
    @Environment(\.transcriptScrollActivity) private var scrollActivity
    let hasPendingWork: @MainActor () -> Bool
    let onCollapse: () -> Void

    var body: some View {
        Color.clear
            .task(id: scrollActivity?.isScrolling == true) {
                guard scrollActivity?.isScrolling != true else { return }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                if hasPendingWork() {
                    // Wait briefly for in-flight link cards to finish so the frozen spacer height
                    // includes the card instead of expanding later when scrolled back near the viewport.
                    for _ in 0..<12 {
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        guard scrollActivity?.isScrolling != true else { return }
                        if !hasPendingWork() { break }
                    }
                }
                if scrollActivity?.isScrolling != true {
                    onCollapse()
                }
            }
    }
}

/// Keeps the transcript one SwiftUI tree (so insertions, typing-bubble morphs and height
/// changes animate) while groups far outside the viewport collapse to a spacer of their
/// last measured height. Their native text views, tracking areas and geometry effects
/// then stop participating in every scroll frame. Group position markers stay outside.
private struct TranscriptGroupWindow<Content: View>: View {
    struct Placement: Equatable {
        /// 0: within one viewport of the visible area, 1: within three, 2: farther away.
        var zone: Int
        var width: CGFloat
    }

    let pinned: Bool
    var linkURLs: [URL] = []
    @ViewBuilder let content: Content
    @Environment(\.transcriptViewport) private var viewport
    @State private var placement = Placement(zone: 0, width: 0)
    @State private var near = true
    @State private var measured: CGSize?
    /// Native Markdown settles its height asynchronously; never freeze a provisional height.
    @State private var settled = false

    private var hasPendingLinkCards: Bool {
        !linkURLs.isEmpty && linkURLs.contains { !ChatLinkCard.isLayoutSettled(for: $0) }
    }

    var body: some View {
        Group {
            if !pinned, !near, settled, let measured, abs(measured.width - placement.width) <= 0.5 {
                Color.clear.frame(maxWidth: .infinity).frame(height: measured.height)
            } else {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured = $0; settled = false }
                    .task(id: measured) {
                        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                        while hasPendingLinkCards {
                            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        }
                        settled = true
                    }
            }
        }
        .onGeometryChange(for: Placement.self) { proxy in
            let frame = proxy.frame(in: .local)
            guard let viewport = proxy.bounds(of: .scrollView) else {
                return Placement(zone: 0, width: frame.width)
            }
            // Prefetch generously ahead and keep a wider buffer alive to prevent mid-scroll
            // native text rebuild hitches when scrolling back and forth.
            let prefetchMargin = max(900, viewport.height * 1.5)
            let keepMargin = max(2400, viewport.height * 4)
            let zone = frame.intersects(viewport.insetBy(dx: 0, dy: -prefetchMargin)) ? 0
                : frame.intersects(viewport.insetBy(dx: 0, dy: -keepMargin)) ? 1 : 2
            return Placement(zone: zone, width: frame.width)
        } action: { value in
            placement = value
            if value.zone == 0, !near {
                if let viewport {
                    viewport.preserveReadingPositionForAsyncLayoutChange { near = true }
                } else {
                    near = true
                }
            }
        }
        // Only observe scroll activity for groups that are actually far away and still expanded,
        // so starting/stopping a scroll never invalidates visible or already-collapsed groups.
        .background {
            if !pinned, near, placement.zone == 2 {
                TranscriptGroupCollapseObserver(
                    hasPendingWork: { hasPendingLinkCards },
                    onCollapse: {
                        if placement.zone == 2 { near = false }
                    }
                )
            }
        }
    }
}

private final class TranscriptMarkerNSView: NSView {
    weak var viewport: TranscriptViewport?
    private var registeredID: NSUserInterfaceItemIdentifier?

    func configure(id: NSUserInterfaceItemIdentifier, viewport: TranscriptViewport?) {
        if let old = registeredID, old != id {
            self.viewport?.unregisterMarker(self, id: old)
            registeredID = nil
        }
        identifier = id
        self.viewport = viewport
        if window != nil {
            viewport?.registerMarker(self, id: id)
            registeredID = id
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let id = identifier {
            viewport?.registerMarker(self, id: id)
            registeredID = id
        } else if let old = registeredID {
            viewport?.unregisterMarker(self, id: old)
            registeredID = nil
        }
    }

    deinit {
        if let old = registeredID {
            MainActor.assumeIsolated { viewport?.unregisterMarker(self, id: old) }
        }
    }
}

private struct TranscriptPositionMarker: NSViewRepresentable {
    let prefix: String
    let id: String
    @Environment(\.transcriptViewport) private var viewport
    func makeNSView(context: Context) -> TranscriptMarkerNSView {
        let view = TranscriptMarkerNSView()
        view.configure(id: NSUserInterfaceItemIdentifier(prefix + id), viewport: viewport)
        return view
    }
    func updateNSView(_ view: TranscriptMarkerNSView, context: Context) {
        view.configure(id: NSUserInterfaceItemIdentifier(prefix + id), viewport: viewport)
    }
}

@MainActor
private func alignTranscriptContent(viewport: TranscriptViewport, replyID: String?) -> Task<Void, Never> {
    viewport.cancelReadingAnchor()
    viewport.replyID = replyID
    viewport.followsLatestContent = true
    _ = viewport.alignLatestContent()
    return Task { @MainActor in
        // Let native Markdown and any staged initial batches settle before choosing bottom or reply start.
        var lastDocHeight: CGFloat = -1
        var lastClipY: CGFloat = -1
        var settledPasses = 0
        for _ in 0..<30 {
            guard !Task.isCancelled, !viewport.readerMoved else { return }
            let aligned = viewport.shouldSyncPreserveOnBoundsChange ? false : viewport.alignLatestContent()
            if aligned, !viewport.isStagingPrepend,
               let scroll = viewport.scroll, let doc = scroll.documentView {
                let h = doc.bounds.height
                let y = scroll.contentView.bounds.minY
                if abs(h - lastDocHeight) <= 0.5 && abs(y - lastClipY) <= 0.5 {
                    settledPasses += 1
                    if settledPasses >= 4 { return }
                } else {
                    settledPasses = 0
                }
                lastDocHeight = h
                lastClipY = y
            } else {
                settledPasses = 0
            }
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
    }
}

/// Scroll position changes on every wheel tick; keep it out of the transcript view's state so
/// only the return-to-bottom button re-renders, not the scroll content.
@MainActor @Observable
private final class TranscriptBottomState {
    var isAtBottom = true
    func update(_ value: Bool) { if isAtBottom != value { isAtBottom = value } }
}

private struct TranscriptReturnToBottomOverlay: View {
    let bottomState: TranscriptBottomState
    let composerCompact: ComposerCompactState
    let hasNewer: Bool
    let bottomInset: CGFloat
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visualBottomInset: CGFloat {
        composerCompact.isCompact ? AgentLayout.compactComposerOuterHeight : bottomInset
    }

    var body: some View {
        if !bottomState.isAtBottom || hasNewer {
            Button(action: action) {
                Image(mingCute: "arrow.up", size: 20)
                    .rotationEffect(.degrees(180))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(AgentHeaderButtonStyle(colorScheme: colorScheme))
            .accessibilityLabel(NSLocalizedString("回到底部", comment: ""))
            .help(NSLocalizedString("回到底部", comment: ""))
            .padding(.bottom, visualBottomInset + 8)
            .animation(
                ComposerMorphMotion.animation(isCompact: composerCompact.isCompact, reduceMotion: reduceMotion),
                value: composerCompact.isCompact
            )
            .animation(
                ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion),
                value: bottomInset
            )
        }
    }
}

/// AppKit bounds notifications cover wheel events and programmatic scrolling on all supported systems.
private struct TranscriptPosition: NSViewRepresentable {
    let viewport: TranscriptViewport
    let scrollActivity: TranscriptScrollActivity
    let initialReplyID: String?
    var detectsScrollWheel = false
    var onChange: (Bool) -> Void
    var onUserScroll: () -> Void
    var onUserScrollEnded: () -> Void = {}
    var onNearTop: () -> Void
    var onNearBottom: () -> Void
    func makeNSView(context: Context) -> ObserverView { ObserverView() }
    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
        view.onUserScroll = onUserScroll
        view.onUserScrollEnded = onUserScrollEnded
        view.onNearTop = onNearTop
        view.onNearBottom = onNearBottom
        view.viewport = viewport
        view.scrollActivity = scrollActivity
        view.initialReplyID = initialReplyID
        view.detectsScrollWheel = detectsScrollWheel
        view.attachAndSync(layoutIfNeeded: false)
        view.scheduleUpdate()
    }

    final class ObserverView: NSView {
        private static let autoLoadThreshold: CGFloat = 72
        var onChange: ((Bool) -> Void)?
        var onUserScroll: (() -> Void)?
        var onUserScrollEnded: (() -> Void)?
        var onNearTop: (() -> Void)?
        var onNearBottom: (() -> Void)?
        var viewport: TranscriptViewport?
        var scrollActivity: TranscriptScrollActivity?
        var initialReplyID: String?
        var detectsScrollWheel = false
        private weak var observedScroll: NSScrollView?
        nonisolated(unsafe) private var wheelMonitor: Any?
        private var updateScheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                removeWheelMonitor()
            }
            attachAndSync(layoutIfNeeded: false)
            scheduleUpdate()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachAndSync(layoutIfNeeded: false)
            scheduleUpdate()
        }
        override func layout() {
            super.layout()
            attachAndSync(layoutIfNeeded: false)
            viewport?.restoreReadingPosition(layoutIfNeeded: false)
        }

        /// Coalesces the per-frame bounds notifications of a scroll into one update per run loop turn.
        func scheduleUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.updateScheduled = false
                self?.updatePosition()
            }
        }

        @objc private func boundsChanged(_ notification: Notification) {
            syncAlignmentIfFollowing(layoutIfNeeded: false)
            if viewport?.shouldSyncPreserveOnBoundsChange == true {
                viewport?.restoreReadingPosition(layoutIfNeeded: false)
                if let viewport, !viewport.isRestoringPosition, viewport.readerMoved {
                    viewport.noteScrollActivity()
                }
            } else if let viewport, viewport.readerMoved {
                viewport.noteScrollActivity()
                if !viewport.isAnimatingReply, !viewport.isReturningToBottom, viewport.isScrollable, !viewport.isAtBottom {
                    onUserScroll?()
                }
            }
            scheduleUpdate()
        }
        @objc private func documentFrameChanged(_ notification: Notification) {
            syncAlignmentIfFollowing(layoutIfNeeded: false)
            viewport?.restoreReadingPosition(layoutIfNeeded: false)
            scheduleUpdate()
        }
        @objc private func userScrolled(_ notification: Notification) {
            scrollActivity?.beginScrolling()
            viewport?.handleUserLiveScrollBegan()
            onUserScroll?()
        }
        @objc private func userScrollEnded(_ notification: Notification) {
            scrollActivity?.endScrolling()
            viewport?.handleUserLiveScrollEnded()
            onUserScrollEnded?()
        }

        func attachAndSync(layoutIfNeeded: Bool) {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            viewport?.scroll = scroll
            viewport?.prepareInitialAlignmentIfNeeded(replyID: initialReplyID)
            if observedScroll !== scroll {
                NotificationCenter.default.removeObserver(self)
                observedScroll = scroll
                NotificationCenter.default.addObserver(self, selector: #selector(userScrolled(_:)),
                    name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                NotificationCenter.default.addObserver(self, selector: #selector(userScrollEnded(_:)),
                    name: NSScrollView.didEndLiveScrollNotification, object: scroll)
                scroll.contentView.postsBoundsChangedNotifications = true
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged(_:)),
                    name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                NotificationCenter.default.addObserver(self, selector: #selector(documentFrameChanged(_:)),
                    name: NSView.frameDidChangeNotification, object: document)
            }
            updateWheelMonitor(for: scroll)
            syncAlignmentIfFollowing(layoutIfNeeded: layoutIfNeeded)
        }

        private func updateWheelMonitor(for scroll: NSScrollView) {
            guard detectsScrollWheel, window != nil else {
                removeWheelMonitor()
                return
            }
            guard wheelMonitor == nil else { return }
            // macOS 14 lacks .onScrollPhaseChange and discrete mouse wheels do not post
            // willStartLiveScrollNotification; detect wheel events over this scroll view
            // so upward wheel ticks detach bottom-following instead of snapping back.
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let scroll = self.observedScroll, let win = scroll.window,
                      event.window === win else { return event }
                let point = scroll.convert(event.locationInWindow, from: nil)
                if scroll.bounds.contains(point),
                   abs(event.scrollingDeltaY) > 0.01 || abs(event.deltaY) > 0.01 {
                    self.viewport?.handleUserLiveScrollBegan()
                    self.onUserScroll?()
                }
                return event
            }
        }

        private func removeWheelMonitor() {
            if let wheelMonitor {
                NSEvent.removeMonitor(wheelMonitor)
                self.wheelMonitor = nil
            }
        }

        private func syncAlignmentIfFollowing(layoutIfNeeded: Bool) {
            if let viewport, viewport.followsLatestContent, !viewport.readerMoved, !viewport.shouldSyncPreserveOnBoundsChange, !viewport.isAnimatingReply {
                _ = viewport.alignLatestContent(layoutIfNeeded: layoutIfNeeded)
            }
        }

        private func updatePosition() {
            attachAndSync(layoutIfNeeded: true)
            viewport?.restoreReadingPosition(layoutIfNeeded: true)
            onChange?(viewport?.isAtBottom ?? false)
            guard let viewport, viewport.canCheckAutoLoad,
                  let scroll = observedScroll, let document = scroll.documentView else { return }
            let clipBounds = scroll.contentView.bounds
            let maxY = max(0, document.bounds.height - clipBounds.height)
            guard maxY > 1 else { return }
            let currentY = clipBounds.minY
            if currentY <= Self.autoLoadThreshold {
                onNearTop?()
            } else if maxY - currentY <= Self.autoLoadThreshold {
                onNearBottom?()
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        }
    }
}

struct ChatResponseGroup: Identifiable, Equatable {
    let id: String
    var items: [ChatItem]
    var startedAt: Date?
    var isRunning = false
    var state: AgentTaskState?
    var suppressThinkingIndicator = false

    var tools: [ChatItem] { items.filter { if case .tool = $0.kind { true } else { false } } }
    var steps: [ChatItem] {
        items.filter { if case .tool = $0.kind { return true }; return $0.kind == .toolNarration }
    }
    var content: [ChatItem] {
        var primary: [ChatItem] = []
        var cards: [ChatItem] = []
        for item in items {
            switch item.kind {
            case .tool:
                if !isRunning, item.resultCard != nil || !item.generatedFiles.isEmpty {
                    cards.append(item)
                }
            case .toolNarration:
                if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    primary.append(item)
                }
            case .assistant:
                if !isRunning {
                    primary.append(item)
                }
            default:
                primary.append(item)
            }
        }
        return primary + Self.consolidatingMemoryCards(cards)
    }

    private static func consolidatingMemoryCards(_ cards: [ChatItem]) -> [ChatItem] {
        let memoryIndices = cards.indices.filter {
            cards[$0].resultCard?.kind == .memory && cards[$0].generatedFiles.isEmpty
        }
        guard memoryIndices.count > 1,
              let firstIndex = memoryIndices.first,
              let mergedCard = ToolResultCard.mergingMemoryCards(memoryIndices.compactMap { cards[$0].resultCard }) else {
            return cards
        }
        let droppedIndices = Set(memoryIndices.dropFirst())
        var result: [ChatItem] = []
        result.reserveCapacity(cards.count - droppedIndices.count)
        for (index, item) in cards.enumerated() {
            if droppedIndices.contains(index) { continue }
            if index == firstIndex {
                var mergedItem = item
                mergedItem.resultCard = mergedCard
                result.append(mergedItem)
            } else {
                result.append(item)
            }
        }
        return result
    }
    var workSeconds: Int? { items.compactMap(\.workSeconds).last }
    var showsThinkingIndicator: Bool { isRunning && !suppressThinkingIndicator }
    var activityLabel: String {
        if state == .running || state == .starting || state == nil {
            if let tool = tools.last(where: { $0.kind == .tool(nil) }) {
                return tool.text
            }
            return NSLocalizedString("思考中…", comment: "")
        }
        if let state { return Transcript.label(state) }
        return NSLocalizedString("思考中…", comment: "")
    }
}

/// The exact timestamp remains available while the visible label ages with the clock.
enum ChatCompletionTime {
    static func label(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return NSLocalizedString("刚刚", comment: "") }
        if seconds < 3600 { return String(format: NSLocalizedString("%d 分钟前", comment: ""), seconds / 60) }
        if seconds < 86400 { return String(format: NSLocalizedString("%d 小时前", comment: ""), seconds / 3600) }
        if seconds < 3 * 86400 { return String(format: NSLocalizedString("%d 天前", comment: ""), seconds / 86400) }
        return exact(date)
    }

    private static let exactFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func exact(_ date: Date) -> String {
        exactFormatter.string(from: date)
    }
}

private struct ResponseGroupView: View, Equatable {
    struct FormSnapshot: Equatable {
        let id: String
        let answers: [String: [String]]
        let active: Bool
    }

    let group: ChatResponseGroup
    let layout: ChatGroupBubbleLayout
    let model: AgentModel
    let bubblePopover: ChatBubblePopoverController
    var brandColor: BrandColor
    var canDelete: Bool
    var formStates: [FormSnapshot]
    var arrivalTransition: TranscriptReplyTransition.ActiveTransition?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.group == rhs.group
            && lhs.layout == rhs.layout
            && lhs.brandColor == rhs.brandColor
            && lhs.canDelete == rhs.canDelete
            && lhs.formStates == rhs.formStates
            && lhs.arrivalTransition == rhs.arrivalTransition
    }

    var body: some View {
        let content = group.content
        let fullTurnShareText = ChatShareTurnText.merged(from: content)
        let replyStartIndex = content.firstIndex(where: { $0.kind != .user && $0.kind != .toolNarration }) ?? content.count
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(content.enumerated().prefix(replyStartIndex)), id: \.element.id) { index, item in
                let grouping = index < layout.itemGroupings.count ? layout.itemGroupings[index] : .solo
                let topSpacing = index < layout.itemTopSpacings.count ? layout.itemTopSpacings[index] : 0
                message(item, grouping: grouping, fullTurnShareText: fullTurnShareText)
                    .padding(.top, topSpacing)
            }
            if group.showsThinkingIndicator {
                ChatTypingBubble(grouping: layout.typingGrouping)
                    .padding(.top, layout.typingTopSpacing)
            } else if replyStartIndex < content.count {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(content.enumerated().dropFirst(replyStartIndex)), id: \.element.id) { index, item in
                        let grouping = index < layout.itemGroupings.count ? layout.itemGroupings[index] : .solo
                        let topSpacing = index < layout.itemTopSpacings.count ? layout.itemTopSpacings[index] : 0
                        message(item, grouping: grouping, fullTurnShareText: fullTurnShareText)
                            .padding(.top, topSpacing)
                    }
                }
                .modifier(ReplyArrivalTransitionModifier(transition: arrivalTransition))
            }
        }
    }

    private func message(_ item: ChatItem, grouping: ChatBubbleGrouping, fullTurnShareText: String?) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            ChatBubble(item: item, model: model, bubblePopover: bubblePopover,
                grouping: grouping, fullTurnShareText: fullTurnShareText)
            if item.needsPermissionSettings {
                Button(NSLocalizedString("管理权限…", comment: "")) { model.openSettings(permissions: true) }
                    .buttonStyle(.link)
            }
        }
        .background {
            if item.kind != .user && item.kind != .assistant {
                TranscriptPositionMarker(prefix: "transcript-item-", id: item.id)
            }
        }
    }
}

/// Deterministic, bounce-free frame evaluator for replacing `ChatTypingBubble` with a newly arrived reply.
/// Slides the outgoing typing pill out to the left while keeping it strictly disjoint from the incoming
/// reply, then pushes the real AI message out to the right into its resting alignment without altering
/// `NSTextView` opacity or scale directly.
struct ReplyArrivalTransitionFrame: Equatable, Sendable {
    static let typingExitDuration: TimeInterval = 0.105
    static let replyRevealDuration: TimeInterval = 0.220
    static let fullDuration: TimeInterval = typingExitDuration + replyRevealDuration
    static let reducedMotionDuration: TimeInterval = 0.120
    static let maxTypingExitOffsetX: CGFloat = 22
    static let maxReplyOffsetX: CGFloat = 22

    let typingOpacity: Double
    let typingScale: CGFloat
    let typingOffsetX: CGFloat
    let showsTypingOverlay: Bool
    let veilOpacity: Double
    let replyOffsetX: CGFloat

    static let settled = Self(
        typingOpacity: 0,
        typingScale: 1,
        typingOffsetX: 0,
        showsTypingOverlay: false,
        veilOpacity: 0,
        replyOffsetX: 0
    )

    static func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? reducedMotionDuration : fullDuration
    }

    static func evaluate(elapsed: TimeInterval, reduceMotion: Bool) -> Self {
        let t = max(0, elapsed)
        if reduceMotion {
            guard t < reducedMotionDuration else { return .settled }
            let progress = t / reducedMotionDuration
            let eased = 1 - pow(1 - progress, 2)
            return Self(
                typingOpacity: 0,
                typingScale: 1,
                typingOffsetX: 0,
                showsTypingOverlay: false,
                veilOpacity: max(0, 1 - eased),
                replyOffsetX: 0
            )
        }

        if t < typingExitDuration {
            let p = t / typingExitDuration
            // Immediate initial pull that smoothly accelerates leftward out of the column.
            let eased = 0.25 * p + 0.75 * p * p
            return Self(
                typingOpacity: max(0, 1 - eased),
                typingScale: 1 - CGFloat(0.08 * eased),
                typingOffsetX: -maxTypingExitOffsetX * CGFloat(eased),
                showsTypingOverlay: true,
                veilOpacity: 1,
                replyOffsetX: -maxReplyOffsetX
            )
        }

        let replyElapsed = t - typingExitDuration
        guard replyElapsed < replyRevealDuration else { return .settled }
        let p = replyElapsed / replyRevealDuration
        let moveEased = 1 - pow(1 - p, 3)
        let veilEased = 1 - pow(1 - p, 3.5)
        return Self(
            typingOpacity: 0,
            typingScale: 1,
            typingOffsetX: 0,
            showsTypingOverlay: false,
            veilOpacity: max(0, 1 - veilEased),
            replyOffsetX: -maxReplyOffsetX * CGFloat(1 - moveEased)
        )
    }
}

/// Tracks live thinking-to-reply completion for a single transcript without replaying on history loads,
/// reopen, pagination, or reply navigation.
@MainActor @Observable
final class TranscriptReplyTransition {
    struct ActiveTransition: Equatable, Sendable {
        let groupID: String
        let token: UUID
        let startedAt: Date
        let typingGrouping: ChatBubbleGrouping
        let typingTopSpacing: CGFloat
    }

    private(set) var active: ActiveTransition?
    @ObservationIgnored private var armedGroupID: String?
    @ObservationIgnored private var armedTypingGrouping: ChatBubbleGrouping = .solo
    @ObservationIgnored private var armedTypingTopSpacing: CGFloat = 0
    @ObservationIgnored private var pending: ActiveTransition?
    @ObservationIgnored private var settleTask: Task<Void, Never>?

    func syncThinkingStateInBody(
        thinkingGroupID: String?,
        typingGrouping: ChatBubbleGrouping?,
        typingTopSpacing: CGFloat?
    ) {
        guard let thinkingGroupID else { return }
        // Only arm or refresh while no other completed group is waiting to be committed on Frame 0.
        if armedGroupID == nil || armedGroupID == thinkingGroupID {
            armedGroupID = thinkingGroupID
            if let typingGrouping { armedTypingGrouping = typingGrouping }
            if let typingTopSpacing { armedTypingTopSpacing = typingTopSpacing }
        }
    }

    /// Resolves any active or Frame-0 pending arrival transition synchronously during `body`
    /// so newly revealed bubbles never flash un-veiled before `.onChange` runs.
    func activeTransition(
        for group: ChatResponseGroup,
        currentThinkingGroupID: String?,
        isStagingPrepend: Bool
    ) -> ActiveTransition? {
        if let active, active.groupID == group.id {
            return active
        }
        guard !isStagingPrepend,
              !group.showsThinkingIndicator,
              let armedGroupID,
              armedGroupID == group.id,
              currentThinkingGroupID != armedGroupID,
              Self.hasReplyContent(in: group) else {
            return nil
        }
        if let pending, pending.groupID == group.id {
            return pending
        }
        let next = ActiveTransition(
            groupID: group.id,
            token: UUID(),
            startedAt: Date(),
            typingGrouping: armedTypingGrouping,
            typingTopSpacing: armedTypingTopSpacing
        )
        pending = next
        return next
    }

    func commitIfNeeded(
        currentThinkingGroupID: String?,
        groups: [ChatResponseGroup],
        layouts: [ChatGroupBubbleLayout],
        isStagingPrepend: Bool,
        reduceMotion: Bool
    ) {
        if let pending {
            self.pending = nil
            if armedGroupID == pending.groupID {
                armedGroupID = nil
            }
            if !isStagingPrepend,
               groups.contains(where: { $0.id == pending.groupID && !$0.showsThinkingIndicator && Self.hasReplyContent(in: $0) }) {
                start(pending, reduceMotion: reduceMotion)
            }
        } else if let armedGroupID, armedGroupID != currentThinkingGroupID {
            let savedGrouping = armedTypingGrouping
            let savedTopSpacing = armedTypingTopSpacing
            self.armedGroupID = nil
            if !isStagingPrepend,
               let completed = groups.first(where: { $0.id == armedGroupID && !$0.showsThinkingIndicator && Self.hasReplyContent(in: $0) }) {
                start(
                    ActiveTransition(
                        groupID: completed.id,
                        token: UUID(),
                        startedAt: Date(),
                        typingGrouping: savedGrouping,
                        typingTopSpacing: savedTopSpacing
                    ),
                    reduceMotion: reduceMotion
                )
            }
        }

        if let currentThinkingGroupID,
           let index = groups.lastIndex(where: { $0.id == currentThinkingGroupID && $0.showsThinkingIndicator }) {
            armedGroupID = currentThinkingGroupID
            armedTypingGrouping = layouts[index].typingGrouping
            armedTypingTopSpacing = layouts[index].typingTopSpacing
        }
    }

    func resetForConversationSwitch(
        currentThinkingGroupID: String?,
        groups: [ChatResponseGroup],
        layouts: [ChatGroupBubbleLayout]
    ) {
        cancel()
        if let currentThinkingGroupID,
           let index = groups.lastIndex(where: { $0.id == currentThinkingGroupID && $0.showsThinkingIndicator }) {
            armedGroupID = currentThinkingGroupID
            armedTypingGrouping = layouts[index].typingGrouping
            armedTypingTopSpacing = layouts[index].typingTopSpacing
        }
    }

    func cancel() {
        settleTask?.cancel()
        settleTask = nil
        pending = nil
        armedGroupID = nil
        if active != nil {
            active = nil
        }
    }

    private func start(_ transition: ActiveTransition, reduceMotion: Bool) {
        settleTask?.cancel()
        active = transition
        let duration = ReplyArrivalTransitionFrame.duration(reduceMotion: reduceMotion)
        settleTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int((duration + 0.04) * 1000)))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.active?.token == transition.token else { return }
            self.active = nil
            self.settleTask = nil
        }
    }

    static func hasReplyContent(in group: ChatResponseGroup) -> Bool {
        group.content.contains { $0.kind != .user && $0.kind != .toolNarration }
    }
}

/// Layer-backed AppKit solid window-background veil that composites cleanly in front of sibling
/// `NSViewRepresentable` text views (`ChatInlineNativeText`) both on-screen and in `cacheDisplay`,
/// without modifying `NSTextView` alpha or transform.
private struct ReplyTransitionVeil: NSViewRepresentable {
    let colorScheme: ColorScheme
    let opacity: Double

    func makeNSView(context: Context) -> VeilNSView {
        let view = VeilNSView()
        view.apply(colorScheme: colorScheme, opacity: opacity)
        return view
    }

    func updateNSView(_ view: VeilNSView, context: Context) {
        view.apply(colorScheme: colorScheme, opacity: opacity)
    }

    final class VeilNSView: NSView {
        private var resolvedColor: NSColor = .clear

        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply(colorScheme: ColorScheme, opacity: Double) {
            wantsLayer = true
            clipsToBounds = true
            layer?.masksToBounds = true
            let clamped = CGFloat(max(0, min(1, opacity)))
            let color = SolidWindowPalette.windowBackgroundNSColor(isDark: colorScheme == .dark)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            alphaValue = clamped
            layer?.backgroundColor = color.cgColor
            CATransaction.commit()
            if resolvedColor != color {
                resolvedColor = color
                needsDisplay = true
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let clipped = bounds.intersection(dirtyRect)
            guard !clipped.isEmpty else { return }
            resolvedColor.setFill()
            clipped.fill(using: .copy)
        }
    }
}

private struct ReplyArrivalTransitionModifier: ViewModifier {
    let transition: TranscriptReplyTransition.ActiveTransition?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: transition == nil)) { context in
            let frame: ReplyArrivalTransitionFrame = if let transition {
                ReplyArrivalTransitionFrame.evaluate(
                    elapsed: max(0, context.date.timeIntervalSince(transition.startedAt)),
                    reduceMotion: reduceMotion
                )
            } else {
                .settled
            }
            content
                .offset(x: frame.replyOffsetX)
                .overlay {
                    if frame.veilOpacity > 0.002 {
                        ReplyTransitionVeil(colorScheme: scheme, opacity: frame.veilOpacity)
                            .offset(x: frame.replyOffsetX)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let transition, frame.showsTypingOverlay {
                        ChatTypingBubble(grouping: transition.typingGrouping, animated: false)
                            .padding(.top, transition.typingTopSpacing)
                            .scaleEffect(frame.typingScale, anchor: .leading)
                            .offset(x: frame.typingOffsetX)
                            .opacity(frame.typingOpacity)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
    }
}

/// Only this placeholder is visible until the complete answer is committed.
private struct ChatTypingBubble: View {
    var grouping: ChatBubbleGrouping = .solo
    var animated: Bool = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ChatTypingDots(animated: animated)
            .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, 19)
            .background {
                grouping.shape(for: .leading).fill(SolidWindowPalette.chatBubble(scheme))
            }
    }
}

struct ChatTypingDots: View {
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || !animated)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    let wave = (reduceMotion || !animated) ? 0.5 : (sin(elapsed * 2 * .pi / 1.15 - Double(index) * 0.85) + 1) / 2
                    Circle().fill(ThemeColor.kTextSubtlest)
                        .frame(width: 5, height: 5)
                        .scaleEffect(0.8 + wave * 0.5)
                        .offset(y: (reduceMotion || !animated) ? 0 : -wave * 2)
                        .opacity(0.35 + wave * 0.65)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NSLocalizedString("思考中…", comment: ""))
    }
}

private struct AgentToastFrameProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = PassiveProbeView()
        view.setAccessibilityIdentifier("agent-status-toast-surface")
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class PassiveProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

@MainActor @Observable
private final class UserMessageHoverState {
    var bubbleHovered = false
}

@MainActor private enum ChatSideActionButtonLayout {
    static let iconSize: CGFloat = 16
    static let buttonSize: CGFloat = 28
}

private struct ChatCopyButton: View {
    let text: String
    @Binding var copyFeedbackID: UUID?

    var body: some View {
        Button {
            if MessageClipboard.copy(text) {
                copyFeedbackID = UUID()
            }
        } label: {
            Group {
                if copyFeedbackID != nil {
                    Image(mingCute: "checkmark", size: ChatSideActionButtonLayout.iconSize)
                } else {
                    Image("ChatCopy").resizable().scaledToFit()
                        .frame(width: ChatSideActionButtonLayout.iconSize, height: ChatSideActionButtonLayout.iconSize)
                }
            }
            .frame(width: ChatSideActionButtonLayout.buttonSize, height: ChatSideActionButtonLayout.buttonSize)
        }
        .buttonStyle(AgentIconButtonStyle()).foregroundStyle(ThemeColor("iconSubtlest"))
        .accessibilityLabel(copyFeedbackID != nil ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制消息", comment: ""))
        .task(id: copyFeedbackID) {
            guard let feedbackID = copyFeedbackID else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            if copyFeedbackID == feedbackID {
                copyFeedbackID = nil
            }
        }
    }
}

private struct ChatSideIconButton<Icon: View>: View {
    let label: String
    var isActive: Bool = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: ChatSideActionButtonLayout.buttonSize, height: ChatSideActionButtonLayout.buttonSize)
        }
        .buttonStyle(AgentIconButtonStyle())
        .foregroundStyle(isActive ? ThemeColor.kText : ThemeColor("iconSubtlest"))
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct ChatMoreButton: View {
    let isActive: Bool
    var isHiddenForOverlay: Bool = false
    let action: () -> Void

    var body: some View {
        ChatSideIconButton(label: NSLocalizedString("更多操作", comment: ""), isActive: isActive, action: action) {
            Image(mingCute: "ellipsis.vertical", size: ChatSideActionButtonLayout.iconSize)
                .rotationEffect(.degrees(90))
        }
        .opacity(isHiddenForOverlay ? 0 : 1)
        .allowsHitTesting(!isHiddenForOverlay)
    }
}

private struct TranscriptVisibleInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets(top: AgentLayout.headerHeight + 8, leading: 0, bottom: 102, trailing: 0)
}

private extension EnvironmentValues {
    var transcriptVisibleInsets: EdgeInsets {
        get { self[TranscriptVisibleInsetsKey.self] }
        set { self[TranscriptVisibleInsetsKey.self] = newValue }
    }
}

private func bubbleSideActionCenterY(in proxy: GeometryProxy, barHeight: CGFloat, visibleInsets: EdgeInsets) -> CGFloat {
    let totalHeight = proxy.size.height
    guard totalHeight > barHeight else { return totalHeight / 2 }
    let edgePadding: CGFloat = 12
    let minCenter = min(totalHeight / 2, barHeight / 2 + edgePadding)
    let maxCenter = max(totalHeight / 2, totalHeight - barHeight / 2 - edgePadding)
    guard let viewport = proxy.bounds(of: .named("transcriptScroll")) else {
        return totalHeight / 2
    }
    let visibleTop = max(0, viewport.minY + visibleInsets.top)
    let visibleBottom = min(totalHeight, viewport.maxY - visibleInsets.bottom)
    guard visibleBottom > visibleTop else {
        return totalHeight / 2
    }
    let target = (visibleTop + visibleBottom) / 2
    return min(max(target, minCenter), maxCenter)
}

private struct ChatBubbleSideActionShell<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let forceVisible: Bool
    let hoverState: UserMessageHoverState
    @ViewBuilder let content: () -> Content

    @State private var rowHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptVisibleInsets) private var visibleInsets
    @Environment(\.transcriptScrollActivity) private var scrollActivity

    private var isVisible: Bool {
        if forceVisible { return true }
        guard hoverState.bubbleHovered || rowHovering else { return false }
        return scrollActivity?.isScrolling != true
    }

    var body: some View {
        Group {
            if isVisible {
                GeometryReader { proxy in
                    HStack(spacing: 2, content: content)
                        .frame(width: width, height: height)
                        .onHover { rowHovering = $0 }
                        .position(
                            x: width / 2,
                            y: bubbleSideActionCenterY(in: proxy, barHeight: height, visibleInsets: visibleInsets)
                        )
                }
                .transition(.opacity)
            } else {
                Color.clear.allowsHitTesting(false)
            }
        }
        .frame(width: width)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isVisible)
    }
}

private struct AssistantSideActionBar: View {
    nonisolated static let width: CGFloat = 86
    nonisolated static let height: CGFloat = 28

    let messageID: String
    let timestamp: Date?
    let currentReaction: String?
    let accentColor: Color
    let hoverState: UserMessageHoverState
    let bubblePopover: ChatBubblePopoverController
    let onSelectReaction: (String) -> Void
    let onReply: () -> Void
    let onCopy: () -> Void
    let onShare: () -> Void
    @State private var emojiAnchor = ChatBubbleAnchorBox()
    @State private var moreAnchor = ChatBubbleAnchorBox()
    @FocusState private var actionFocused: Bool

    private var emojiTarget: ChatBubblePopoverTarget { .emojiPicker(messageID: messageID) }
    private var moreTarget: ChatBubblePopoverTarget { .assistantMore(messageID: messageID) }
    private var isEmojiOpen: Bool { bubblePopover.isActive(emojiTarget) }
    private var isMoreOpen: Bool { bubblePopover.isActive(moreTarget) }
    private var isMoreOverlayMounted: Bool { bubblePopover.isMorphOverlayMounted(moreTarget) }

    var body: some View {
        ChatBubbleSideActionShell(
            width: Self.width, height: Self.height,
            forceVisible: isEmojiOpen || isMoreOpen || isMoreOverlayMounted || actionFocused,
            hoverState: hoverState
        ) {
            ChatSideIconButton(label: NSLocalizedString("贴表情", comment: ""), isActive: isEmojiOpen) {
                guard let anchor = emojiAnchor.swiftUIFrameInWindow() else { return }
                bubblePopover.toggle(
                    emojiTarget,
                    anchor: anchor,
                    payload: .emojiPicker(
                        selectedEmoji: currentReaction,
                        accentColor: accentColor,
                        onSelect: onSelectReaction
                    )
                )
            } icon: {
                Image("ChatEmoji").resizable().scaledToFit()
                    .frame(width: ChatSideActionButtonLayout.iconSize, height: ChatSideActionButtonLayout.iconSize)
            }
            .background(ChatBubbleAnchorReader(box: emojiAnchor).allowsHitTesting(false))
            .focused($actionFocused)
            .accessibilityIdentifier("assistant-emoji-trigger-" + messageID)

            ChatSideIconButton(label: NSLocalizedString("回复消息", comment: ""), action: onReply) {
                Image(mingCute: "share_forward", size: ChatSideActionButtonLayout.iconSize)
            }
            .focused($actionFocused)

            ChatMoreButton(isActive: isMoreOpen, isHiddenForOverlay: isMoreOpen || isMoreOverlayMounted) {
                guard !isMoreOverlayMounted, let anchor = moreAnchor.swiftUIFrameInWindow() else { return }
                bubblePopover.toggle(
                    moreTarget,
                    anchor: anchor,
                    payload: .assistantMore(timestamp: timestamp, onCopy: onCopy, onShare: onShare)
                )
            }
            .background(ChatBubbleAnchorReader(box: moreAnchor).allowsHitTesting(false))
            .focused($actionFocused)
            .accessibilityIdentifier("assistant-more-trigger-" + messageID)
        }
    }
}

private struct AssistantInteractiveCardRow<Card: View>: View {
    let targetID: String
    let timestamp: Date?
    let currentReaction: String?
    let accentColor: Color
    let cornerRadii: RectangleCornerRadii
    let bubblePopover: ChatBubblePopoverController
    var showActions: Bool = true
    var topSpacing: CGFloat = 0
    let onSelectReaction: (String) -> Void
    let onClearReaction: () -> Void
    let onReply: () -> Void
    let onCopy: () -> Void
    let onShare: () -> Void
    @ViewBuilder let card: () -> Card

    @State private var hoverState = UserMessageHoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: showActions ? AgentLayout.sideActionSpacing : 0) {
            card()
                .background {
                    if showActions {
                        TranscriptPositionMarker(prefix: "transcript-reply-", id: targetID)
                    }
                }
                .overlay {
                    if showActions {
                        ReplyRevealRippleOverlay(
                            messageID: targetID,
                            cornerRadii: cornerRadii
                        )
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showActions {
                        ChatReactionBadge(
                            emoji: currentReaction,
                            side: .trailing,
                            accentColor: accentColor,
                            accessibilityLabelFormat: NSLocalizedString("已贴表情 %@", comment: ""),
                            helpText: NSLocalizedString("移除表情", comment: ""),
                            accessibilityID: "user-reaction-badge-" + targetID,
                            onTap: onClearReaction
                        )
                    }
                }
            if showActions {
                Color.clear
                    .frame(width: AssistantSideActionBar.width, height: AssistantSideActionBar.height)
                    .layoutPriority(1)
            }
        }
        .overlay(alignment: .trailing) {
            if showActions {
                AssistantSideActionBar(
                    messageID: targetID,
                    timestamp: timestamp,
                    currentReaction: currentReaction,
                    accentColor: accentColor,
                    hoverState: hoverState,
                    bubblePopover: bubblePopover,
                    onSelectReaction: onSelectReaction,
                    onReply: onReply,
                    onCopy: onCopy,
                    onShare: onShare
                )
            }
        }
        .padding(.top, showActions ? topSpacing : 0)
        .padding(.bottom, (showActions && currentReaction != nil) ? ChatReactionBadgeLayout.verticalOverhang : 0)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: currentReaction != nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onHover { hoverState.bubbleHovered = showActions && $0 }
    }
}

private struct UserSideActionBar: View {
    nonisolated static let width: CGFloat = 58
    nonisolated static let height: CGFloat = 28

    let messageID: String
    let text: String
    let timestamp: Date?
    let canDelete: Bool
    let hoverState: UserMessageHoverState
    let bubblePopover: ChatBubblePopoverController
    let onReply: () -> Void
    let onDelete: () -> Void
    @State private var copyFeedbackID: UUID?
    @State private var moreAnchor = ChatBubbleAnchorBox()
    @FocusState private var actionFocused: Bool

    private var moreTarget: ChatBubblePopoverTarget { .userMore(messageID: messageID) }
    private var isMoreOpen: Bool { bubblePopover.isActive(moreTarget) }
    private var isMoreOverlayMounted: Bool { bubblePopover.isMorphOverlayMounted(moreTarget) }

    var body: some View {
        ChatBubbleSideActionShell(
            width: Self.width, height: Self.height,
            forceVisible: isMoreOpen || isMoreOverlayMounted || actionFocused || copyFeedbackID != nil,
            hoverState: hoverState
        ) {
            ChatMoreButton(isActive: isMoreOpen, isHiddenForOverlay: isMoreOpen || isMoreOverlayMounted) {
                guard !isMoreOverlayMounted, let anchor = moreAnchor.swiftUIFrameInWindow() else { return }
                bubblePopover.toggle(
                    moreTarget,
                    anchor: anchor,
                    payload: .userMore(timestamp: timestamp, canDelete: canDelete, onReply: onReply, onDelete: onDelete)
                )
            }
            .background(ChatBubbleAnchorReader(box: moreAnchor).allowsHitTesting(false))
            .focused($actionFocused)
            .accessibilityIdentifier("user-more-trigger-" + messageID)

            ChatCopyButton(text: text, copyFeedbackID: $copyFeedbackID)
                .focused($actionFocused)
        }
    }
}

/// Caps the proposed width to `maxWidth` without expanding compact children to fill it.
private struct MaxWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cappedWidth = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        return subview.sizeThatFits(ProposedViewSize(width: cappedWidth, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let cappedWidth = min(bounds.width, maxWidth)
        subview.place(at: bounds.origin, anchor: .topLeading,
                      proposal: ProposedViewSize(width: cappedWidth, height: bounds.height))
    }
}

private struct ChatBubble: View {
    @Environment(\.colorScheme) private var scheme
    let item: ChatItem
    let model: AgentModel
    let bubblePopover: ChatBubblePopoverController
    var grouping: ChatBubbleGrouping = .solo
    var fullTurnShareText: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverState = UserMessageHoverState()
    @State private var replyUnavailable = false
    @State private var linkCardVisible = false

    private var userPlainBodyText: String {
        if let segments = item.segments, !segments.isEmpty {
            let textOnly = segments.compactMap { segment -> String? in
                if case .text(let value) = segment { return value }
                return nil
            }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return textOnly
        }
        if !item.capabilityTags.isEmpty { return item.text }
        return item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        switch item.kind {
        case .user:
            let bodyText = userPlainBodyText
            let hasQuotes = !item.quotes.isEmpty
            let hasArtifacts = !item.attachments.isEmpty || !item.pastedTexts.isEmpty
            let showsTextBubble = !bodyText.isEmpty || !item.capabilityTags.isEmpty || (!hasQuotes && !hasArtifacts)
            let link = ChatLinkCardCandidate.firstLink(in: bodyText.isEmpty ? item.text : bodyText,
                                                       skippingCitations: false)
            let connectsLinkCard = showsTextBubble && link != nil
                && (linkCardVisible || ChatLinkCard.hasCachedContent(for: link!))
            let textGrouping = ChatBubbleGrouping(connectsAbove: grouping.connectsAbove,
                                                  connectsBelow: grouping.connectsBelow || connectsLinkCard)
            let cardGrouping = ChatBubbleGrouping(connectsAbove: showsTextBubble,
                                                  connectsBelow: grouping.connectsBelow)
            let bubbleShape = textGrouping.shape(for: .trailing)
            VStack(alignment: .trailing, spacing: 8) {
                if hasArtifacts {
                    SentAttachmentDeck(
                        attachments: item.attachments,
                        pastedTexts: item.pastedTexts
                    )
                }
                VStack(alignment: .trailing, spacing: 0) {
                    if hasQuotes {
                        SentQuoteBubbleCard(
                            quotes: item.quotes,
                            overlapsBelow: showsTextBubble,
                            canRevealReply: { sourceID in
                                !(model.isRunning && !model.items.contains { $0.id == sourceID && $0.isReplyRevealable })
                            },
                            onRevealReply: { quote in
                                replyUnavailable = !model.revealReply(quote.sourceMessageID, cardID: quote.sourceCardID)
                            }
                        )
                        .zIndex(0)
                    }
                    if showsTextBubble {
                        HStack(alignment: .center, spacing: AgentLayout.sideActionSpacing) {
                            Color.clear
                                .frame(width: UserSideActionBar.width, height: UserSideActionBar.height)
                                .layoutPriority(1)
                            MaxWidthLayout(maxWidth: AgentLayout.userBubbleMaxWidth) {
                                bubble(text: bodyText.isEmpty ? item.text : bodyText)
                                    .background {
                                        TranscriptPositionMarker(prefix: "transcript-reply-", id: item.id)
                                    }
                                    .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, AgentLayout.userMessageVerticalInset)
                                    .background {
                                        bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
                                            .overlay {
                                                bubbleShape.fill(model.brandColor.userBubbleTint(for: scheme))
                                            }
                                    }
                                    .overlay {
                                        ReplyRevealRippleOverlay(
                                            messageID: item.id,
                                            cornerRadii: textGrouping.cornerRadii(for: .trailing)
                                        )
                                    }
                                    .overlay(alignment: .bottomLeading) {
                                        ChatReactionBadge(
                                            emoji: item.agentReaction,
                                            side: .leading,
                                            accentColor: SolidWindowPalette.actionFill(scheme),
                                            accessibilityLabelFormat: NSLocalizedString("Asky 回应了 %@", comment: "")
                                        )
                                    }
                            }
                        }
                        .overlay(alignment: .leading) {
                            UserSideActionBar(
                                messageID: item.id,
                                text: item.copyableText,
                                timestamp: item.createdAt,
                                canDelete: !model.isRunning && !model.isCleaningHistory,
                                hoverState: hoverState,
                                bubblePopover: bubblePopover,
                                onReply: { model.addQuote(item.copyableText, sourceMessageID: item.id, kind: .reply) },
                                onDelete: { model.confirmAndDeleteUserMessage(item) }
                            )
                        }
                        .padding(.top, hasQuotes ? -12 : 0)
                        .padding(.bottom, item.agentReaction == nil ? 0 : ChatReactionBadgeLayout.verticalOverhang)
                        .zIndex(1)
                    }
                    if let link {
                        ChatLinkCard(
                            url: link,
                            tone: .user(model.brandColor),
                            grouping: cardGrouping,
                            topSpacing: AgentLayout.linkedBubbleSpacing,
                            messageID: item.id,
                            onVisibilityChange: { linkCardVisible = $0 },
                            onCopy: { model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success) },
                            onReply: { model.addQuote(ChatLinkCard.replyQuoteText(for: link), sourceMessageID: item.id, kind: .reply) }
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            // Include the leading side action bar and the gap next to the bubble in
            // hover tracking, so moving to Copy never hides it mid-gesture.
            .contentShape(.rect)
            .onHover { hoverState.bubbleHovered = $0 }
            .appDialog(NSLocalizedString("原回复已不可用", comment: ""), isPresented: $replyUnavailable,
                       message: "", buttons: [NSLocalizedString("确定", comment: "")])
        case .assistant:
            let contextActions = item.id == "streaming" ? nil : assistantContextActions
            let link = item.id == "streaming"
                ? nil
                : ChatLinkCardCandidate.firstLink(in: item.text, skippingCitations: true)
            let connectsLinkCard = link != nil
                && (linkCardVisible || ChatLinkCard.hasCachedContent(for: link!))
            let linkCardReaction = item.reaction(forCard: "link")
            let connectsTextToLink = connectsLinkCard && item.userReaction == nil
            let textGrouping = ChatBubbleGrouping(
                connectsAbove: grouping.connectsAbove,
                connectsBelow: connectsLinkCard
                    ? connectsTextToLink
                    : (grouping.connectsBelow && item.userReaction == nil)
            )
            let cardGrouping = ChatBubbleGrouping(
                connectsAbove: connectsTextToLink,
                connectsBelow: grouping.connectsBelow && linkCardReaction == nil
            )
            let bubbleShape = textGrouping.shape(for: .leading)
            let hasForm = ChatFormParser.hasForm(in: item.text)
            let linkTopSpacing: CGFloat = item.userReaction == nil
                ? AgentLayout.linkedBubbleSpacing
                : AgentLayout.groupInternalSpacing
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: AgentLayout.sideActionSpacing) {
                    MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
                        ChatReplyView(text: item.text, isStreaming: item.id == "streaming",
                            values: hasForm ? Binding(get: { model.formAnswers(item.id) },
                                                      set: { model.setFormAnswers($0, for: item.id) }) : .constant([:]),
                            active: hasForm && model.formIsActive(item.id), submit: { model.submitForm(item.id) })
                            .environment(\.chatQuoteAction, { model.addQuote($0, sourceMessageID: item.id) })
                            .environment(\.chatCopyFeedbackAction, selectionCopyFeedbackAction)
                            .environment(\.chatBubbleContextActions, contextActions)
                            .environment(\.chatMarkdownInBubble, true)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .background {
                                TranscriptPositionMarker(prefix: "transcript-reply-", id: item.id)
                            }
                            .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, AgentLayout.messageVerticalInset)
                            .background {
                                bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
                            }
                            .overlay {
                                ReplyRevealRippleOverlay(
                                    messageID: item.id,
                                    cornerRadii: textGrouping.cornerRadii(for: .leading)
                                )
                            }
                            .overlay(alignment: .bottomTrailing) {
                                userReactionBadge
                            }
                            .contextMenu {
                                if let actions = contextActions {
                                    assistantContextMenuItems(actions)
                                }
                            }
                    }
                    if contextActions != nil {
                        Color.clear
                            .frame(width: AssistantSideActionBar.width, height: AssistantSideActionBar.height)
                            .layoutPriority(1)
                    }
                }
                .overlay(alignment: .trailing) {
                    if let actions = contextActions {
                        AssistantSideActionBar(
                            messageID: item.id,
                            timestamp: item.completedAt ?? item.createdAt,
                            currentReaction: item.userReaction,
                            accentColor: SolidWindowPalette.actionFill(scheme),
                            hoverState: hoverState,
                            bubblePopover: bubblePopover,
                            onSelectReaction: { model.toggleUserReaction($0, for: item.id) },
                            onReply: actions.reply,
                            onCopy: actions.copy,
                            onShare: actions.share
                        )
                    }
                }
                .padding(.bottom, item.userReaction == nil ? 0 : ChatReactionBadgeLayout.verticalOverhang)
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: item.userReaction != nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onHover { hoverState.bubbleHovered = $0 }

                if let link {
                    let linkTargetID = AgentModel.cardTargetID(messageID: item.id, cardID: "link")
                    let linkCopyAction: () -> Void = {
                        if MessageClipboard.copy(link.absoluteString) {
                            model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success)
                        }
                    }
                    let linkReplyAction: () -> Void = {
                        model.addQuote(
                            ChatLinkCard.replyQuoteText(for: link),
                            sourceMessageID: item.id,
                            sourceCardID: "link",
                            kind: .reply
                        )
                    }
                    let linkShareAction: () -> Void = {
                        ChatShareWindowController.shared.show(
                            text: ChatLinkCard.replyQuoteText(for: link),
                            fullTurnText: fullTurnShareText,
                            colorScheme: scheme
                        )
                    }
                    AssistantInteractiveCardRow(
                        targetID: linkTargetID,
                        timestamp: item.completedAt ?? item.createdAt,
                        currentReaction: linkCardReaction,
                        accentColor: SolidWindowPalette.actionFill(scheme),
                        cornerRadii: ChatLinkCard.cardCornerRadii(grouping: cardGrouping, side: .leading),
                        bubblePopover: bubblePopover,
                        showActions: connectsLinkCard,
                        topSpacing: linkTopSpacing,
                        onSelectReaction: { model.toggleCardReaction($0, for: item.id, cardID: "link") },
                        onClearReaction: { model.setCardReaction(nil, for: item.id, cardID: "link") },
                        onReply: linkReplyAction,
                        onCopy: linkCopyAction,
                        onShare: linkShareAction
                    ) {
                        ChatLinkCard(
                            url: link,
                            tone: .assistant,
                            grouping: cardGrouping,
                            topSpacing: 0,
                            allowsCopy: true,
                            messageID: item.id,
                            onVisibilityChange: { linkCardVisible = $0 },
                            onCopy: { model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success) },
                            onReply: linkReplyAction,
                            onShare: linkShareAction
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .toolNarration:
            let contextActions = assistantContextActions
            let bubbleShape = grouping.shape(for: .leading)
            HStack(alignment: .center, spacing: AgentLayout.sideActionSpacing) {
                MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
                    ChatMarkdownView(text: item.text).equatable()
                        .environment(\.chatQuoteAction, { model.addQuote($0, sourceMessageID: item.id) })
                        .environment(\.chatCopyFeedbackAction, selectionCopyFeedbackAction)
                        .environment(\.chatBubbleContextActions, contextActions)
                        .environment(\.chatMarkdownInBubble, true)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background {
                            TranscriptPositionMarker(prefix: "transcript-reply-", id: item.id)
                        }
                        .padding(.horizontal, AgentLayout.messageHorizontalInset)
                        .padding(.vertical, AgentLayout.messageVerticalInset)
                        .background {
                            bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
                        }
                        .overlay {
                            ReplyRevealRippleOverlay(
                                messageID: item.id,
                                cornerRadii: grouping.cornerRadii(for: .leading)
                            )
                        }
                        .overlay(alignment: .bottomTrailing) {
                            userReactionBadge
                        }
                        .contextMenu {
                            assistantContextMenuItems(contextActions)
                        }
                }
                Color.clear
                    .frame(width: AssistantSideActionBar.width, height: AssistantSideActionBar.height)
                    .layoutPriority(1)
            }
            .overlay(alignment: .trailing) {
                AssistantSideActionBar(
                    messageID: item.id,
                    timestamp: item.completedAt ?? item.createdAt,
                    currentReaction: item.userReaction,
                    accentColor: SolidWindowPalette.actionFill(scheme),
                    hoverState: hoverState,
                    bubblePopover: bubblePopover,
                    onSelectReaction: { model.toggleUserReaction($0, for: item.id) },
                    onReply: contextActions.reply,
                    onCopy: contextActions.copy,
                    onShare: contextActions.share
                )
            }
            .padding(.bottom, item.userReaction == nil ? 0 : ChatReactionBadgeLayout.verticalOverhang)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: item.userReaction != nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onHover { hoverState.bubbleHovered = $0 }
        case .tool:
            if item.resultCard != nil || !item.generatedFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let card = item.resultCard {
                        let resultCardID = "result"
                        let resultTargetID = AgentModel.cardTargetID(messageID: item.id, cardID: resultCardID)
                        let resultReaction = item.reaction(forCard: resultCardID)
                        let resultGrouping = ChatBubbleGrouping(
                            connectsAbove: grouping.connectsAbove,
                            connectsBelow: item.generatedFiles.isEmpty && grouping.connectsBelow && resultReaction == nil
                        )
                        let summary = card.summaryText
                        let copyAction: () -> Void = {
                            if MessageClipboard.copy(summary) {
                                model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success)
                            }
                        }
                        let replyAction: () -> Void = {
                            model.addQuote(
                                summary,
                                sourceMessageID: item.id,
                                sourceCardID: resultCardID,
                                kind: .reply
                            )
                        }
                        let shareAction: () -> Void = {
                            ChatShareWindowController.shared.show(
                                text: summary,
                                fullTurnText: fullTurnShareText,
                                colorScheme: scheme
                            )
                        }
                        AssistantInteractiveCardRow(
                            targetID: resultTargetID,
                            timestamp: item.completedAt ?? item.createdAt,
                            currentReaction: resultReaction,
                            accentColor: SolidWindowPalette.actionFill(scheme),
                            cornerRadii: resultGrouping.cornerRadii(for: .leading, outerRadius: ToolResultCardView.cardCornerRadius),
                            bubblePopover: bubblePopover,
                            onSelectReaction: { model.toggleCardReaction($0, for: item.id, cardID: resultCardID) },
                            onClearReaction: { model.setCardReaction(nil, for: item.id, cardID: resultCardID) },
                            onReply: replyAction,
                            onCopy: copyAction,
                            onShare: shareAction
                        ) {
                            ToolResultCardView(
                                card: card,
                                grouping: resultGrouping,
                                onCopy: copyAction,
                                onReply: replyAction,
                                onShare: shareAction
                            ) { action in
                                model.performCardAction(action)
                            }
                        }
                    }
                    if !item.generatedFiles.isEmpty {
                        let baseGrouping = item.resultCard == nil ? grouping : .solo
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(item.generatedFiles.enumerated()), id: \.element.id) { index, file in
                                let fileCardID = "file:\(file.id)"
                                let fileTargetID = AgentModel.cardTargetID(messageID: item.id, cardID: fileCardID)
                                let fileReaction = item.reaction(forCard: fileCardID)
                                let prevHasReaction = index > 0
                                    && item.reaction(forCard: "file:\(item.generatedFiles[index - 1].id)") != nil
                                let fileGrouping = ChatBubbleGrouping(
                                    connectsAbove: index == 0 ? baseGrouping.connectsAbove : !prevHasReaction,
                                    connectsBelow: index == item.generatedFiles.count - 1
                                        ? (baseGrouping.connectsBelow && fileReaction == nil)
                                        : (fileReaction == nil)
                                )
                                let fileTopSpacing: CGFloat = index == 0
                                    ? 0
                                    : (prevHasReaction ? AgentLayout.groupInternalSpacing : 8)
                                let replyAction: () -> Void = {
                                    model.addQuote(
                                        file.replyDisplayText,
                                        sourceMessageID: item.id,
                                        sourceCardID: fileCardID,
                                        contextDetail: file.replyContextDetail,
                                        kind: .reply
                                    )
                                }
                                let copyAction: () -> Void = {
                                    model.copyGeneratedFileForCardAction(file)
                                }
                                let shareAction: () -> Void = {
                                    ChatShareWindowController.shared.show(
                                        text: model.shareTextForGeneratedFile(file),
                                        fullTurnText: fullTurnShareText,
                                        colorScheme: scheme
                                    )
                                }
                                AssistantInteractiveCardRow(
                                    targetID: fileTargetID,
                                    timestamp: item.completedAt ?? item.createdAt,
                                    currentReaction: fileReaction,
                                    accentColor: SolidWindowPalette.actionFill(scheme),
                                    cornerRadii: fileGrouping.cornerRadii(
                                        for: .leading,
                                        outerRadius: ChatGeneratedFileCard.cardCornerRadius,
                                        linkedRadius: ChatGeneratedFileCard.linkedCornerRadius
                                    ),
                                    bubblePopover: bubblePopover,
                                    topSpacing: fileTopSpacing,
                                    onSelectReaction: { model.toggleCardReaction($0, for: item.id, cardID: fileCardID) },
                                    onClearReaction: { model.setCardReaction(nil, for: item.id, cardID: fileCardID) },
                                    onReply: replyAction,
                                    onCopy: copyAction,
                                    onShare: shareAction
                                ) {
                                    ChatGeneratedFileCard(
                                        card: file,
                                        grouping: fileGrouping,
                                        onPreview: { model.previewGeneratedFile(file) },
                                        onSave: { model.saveGeneratedFile(file) },
                                        onCopy: { model.copyGeneratedFileContent(file) },
                                        onOpenExternal: { model.openGeneratedFileExternally(file) },
                                        onRevealInFinder: { model.revealGeneratedFileInFinder(file) },
                                        onReply: replyAction,
                                        onShare: shareAction
                                    )
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                EmptyView()
            }
        case .notice:
            MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
                Text(item.text).textStyle(.secondary).foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, AgentLayout.messageVerticalInset)
                    .background(SolidWindowPalette.chatBubble(scheme), in: .rect(cornerRadius: AgentLayout.bubbleCornerRadius))
            }
        case .error:
            MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
                HStack(alignment: .top, spacing: 8) {
                    Image(mingCute: "warning", size: 16)
                        .padding(.top, 1)
                    Text(item.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textStyle(.secondary)
                .foregroundStyle(ThemeColor.kWarning)
                .padding(.horizontal, AgentLayout.messageHorizontalInset)
                .padding(.vertical, AgentLayout.messageVerticalInset)
                .background(ThemeColor.kBackgroundWarningSubtle, in: .rect(cornerRadius: AgentLayout.bubbleCornerRadius))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var userReactionBadge: some View {
        ChatReactionBadge(
            emoji: item.userReaction,
            side: .trailing,
            accentColor: SolidWindowPalette.actionFill(scheme),
            accessibilityLabelFormat: NSLocalizedString("已贴表情 %@", comment: ""),
            helpText: NSLocalizedString("移除表情", comment: ""),
            accessibilityID: "user-reaction-badge-" + item.id,
            onTap: { model.setUserReaction(nil, for: item.id) }
        )
    }

    private var selectionCopyFeedbackAction: () -> Void {
        { model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success) }
    }

    private var assistantContextActions: ChatBubbleContextActions {
        ChatBubbleContextActions(
            copy: {
                if MessageClipboard.copy(item.text) {
                    model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success)
                }
            },
            reply: { model.addQuote(item.text, sourceMessageID: item.id, kind: .reply) },
            share: { ChatShareWindowController.shared.show(text: item.text, fullTurnText: fullTurnShareText, colorScheme: scheme) }
        )
    }

    @ViewBuilder
    private func assistantContextMenuItems(_ actions: ChatBubbleContextActions) -> some View {
        Button(NSLocalizedString("复制", comment: ""), action: actions.copy)
        Button(NSLocalizedString("回复消息", comment: ""), action: actions.reply)
        Button(NSLocalizedString("分享回复", comment: ""), action: actions.share)
    }

    private func bubble(text: String) -> some View {
        let inline = SentCapabilityText(text: text, tags: item.capabilityTags,
                                        pluginIcons: item.capabilityTags.isEmpty ? [:] : model.capabilityPluginIcons)
        return ChatMarkdownView(text: inline.markdown).equatable()
            .environment(\.sentCapabilities, inline.badges)
            .environment(\.chatQuoteAction, { model.addQuote($0, sourceMessageID: item.id) })
            .environment(\.chatCopyFeedbackAction, selectionCopyFeedbackAction)
            .environment(\.chatMarkdownInBubble, true)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Composer: View {
    @Bindable var model: AgentModel
    @Binding var showingReasoningMenu: Bool
    var hideReasoningTrigger: Bool = false
    let spaceBelow: CGFloat
    let compactState: ComposerCompactState
    @State private var importing = false
    @State private var pendingImportTask: Task<Void, Never>?
    @State private var editorHeight: CGFloat = AgentLayout.multilineComposerMinEditorHeight
    @State private var editorFocused = false
    @State private var hasMarkedText = false
    @State private var composerWidth: CGFloat = AgentLayout.defaultContentWidth
    @State private var trailingControlsWidth: CGFloat = AgentLayout.composerButtonSize
    @State private var singleLineTextWidth: CGFloat = 0
    @State private var hasNewline = false
    @State private var isMultiline = false
    @State private var cachedQuotes: [MessageQuote] = []
    @State private var quoteDismissTask: Task<Void, Never>?
    @State private var mentionSelectionIndex = 0
    @State private var dismissedMentionQuery: String?
    @State private var capabilityEditor = ComposerCapabilityEditor()
    @State private var editorSelection = NSRange(location: 0, length: 0)
    @State private var explicitMentionStart: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var hasLiveQuotes: Bool { !model.quotes.isEmpty }
    private var hasCapabilityTags: Bool { !model.capabilityTags.isEmpty }
    private var hasMediaCards: Bool { !model.attachments.isEmpty || !model.pastedTexts.isEmpty }
    private var hasCards: Bool { hasLiveQuotes || hasMediaCards }
    private var activeQuoteList: [MessageQuote] { hasLiveQuotes ? model.quotes : cachedQuotes }
    private var isCompact: Bool { compactState.isCompact && !hasCards }
    private var showsCardsSlot: Bool { !isCompact && (hasCards || !cachedQuotes.isEmpty) }
    private var isExpandedLayout: Bool { !isCompact && (isMultiline || showsCardsSlot) }

    private var editorText: String {
        hasCapabilityTags ? capabilityEditor.text ?? model.draft : model.draft
    }

    private var mentionMatch: ComposerMentionMatch? {
        guard !hasMarkedText else { return nil }
        return ComposerMentionMatch.detect(in: editorText, selection: editorSelection, explicitStart: explicitMentionStart)
    }

    private var filteredMentionOptions: [AgentCapabilityOption] {
        guard !isCompact, let match = mentionMatch, dismissedMentionQuery != match.query else { return [] }
        return model.availableCapabilityOptions.filter { $0.matches(query: match.query) }
    }

    private var singleLineLeadingInset: CGFloat {
        AgentLayout.composerToolbarInset + AgentLayout.composerButtonSize
    }

    private var singleLineAvailableWidth: CGFloat {
        let leading = singleLineLeadingInset
        let trailing = AgentLayout.composerToolbarInset + trailingControlsWidth
        let editorHorizontalInset: CGFloat = 16
        return max(80, composerWidth - leading - trailing - editorHorizontalInset)
    }

    private var expandedEditorHeight: CGFloat {
        let contentHeight = (model.draft.isEmpty && !hasCapabilityTags && !hasMarkedText) ? AgentLayout.multilineComposerMinEditorHeight : editorHeight
        return max(AgentLayout.multilineComposerMinEditorHeight, contentHeight)
    }

    private var activeEditorHeight: CGFloat {
        isExpandedLayout ? expandedEditorHeight : AgentLayout.multilineComposerMinEditorHeight
    }

    private var baseExpandedHeight: CGFloat {
        expandedEditorHeight + AgentLayout.multilineComposerEditorBottomPadding + AgentLayout.multilineComposerTopPadding
    }

    private var cardsExtraHeight: CGFloat {
        guard showsCardsSlot else { return 0 }
        return ComposerCardMetrics.extraComposerHeight(
            quoteCount: model.quotes.count,
            mediaCount: model.attachments.count + model.pastedTexts.count
        )
    }

    private var targetHeight: CGFloat {
        if isCompact { return AgentLayout.compactComposerHeight }
        return isExpandedLayout ? baseExpandedHeight + cardsExtraHeight : AgentLayout.singleLineComposerHeight
    }

    private var composerShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: isCompact ? AgentLayout.compactComposerCornerRadius : AgentLayout.composerCornerRadius,
            style: .circular
        )
    }

    private var useNativeLiquidGlass: Bool {
        !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
    }

    var body: some View {
        glassShell
            .overlay(alignment: .topLeading) {
                let options = filteredMentionOptions
                if !options.isEmpty {
                    let menuHeight = ComposerCapabilityMentionMenu.height(for: options.count)
                    ComposerCapabilityMentionMenu(
                        options: options,
                        selectedIndex: $mentionSelectionIndex,
                        onSelect: selectCapabilityOption
                    )
                    .offset(y: spaceBelow >= menuHeight + 8 ? targetHeight + 8 : -menuHeight - 8)
                    .transition(.opacity)
                }
            }
            .accessibilityIdentifier("agent-composer-shell")
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width > 0, abs(composerWidth - width) > 0.5 {
                    composerWidth = width
                    updateMultilineState()
                }
            }
            .frame(maxWidth: AgentLayout.contentMaxWidth)
            .padding(.horizontal, AgentLayout.composerEdgeInset)
            .padding(.bottom, AgentLayout.composerBottomPadding)
            .animation(ComposerMorphMotion.animation(isCompact: isCompact, reduceMotion: reduceMotion), value: isCompact)
            .animation(ComposerMorphMotion.animation(reduceMotion: reduceMotion), value: isExpandedLayout)
            .animation(ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion), value: activeEditorHeight)
            .animation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion), value: cardsExtraHeight)
            .onAppear {
                cachedQuotes = model.quotes
                compactState.canCollapse = !hasMarkedText && !hasCards
                model.refreshInstalledAIPlugins()
                updateMultilineState()
            }
            .onChange(of: mentionMatch) { _, match in
                if dismissedMentionQuery != match?.query { dismissedMentionQuery = nil }
                mentionSelectionIndex = 0
            }
            .onChange(of: editorText) { _, draft in
                if let start = explicitMentionStart,
                   Range(NSRange(location: start, length: 1), in: draft).map({ draft[$0] }) != "@" {
                    explicitMentionStart = nil
                }
            }
            .onChange(of: model.capabilityTags) { _, _ in
                updateMultilineState()
            }
            .onChange(of: model.quotes) { _, newQuotes in
                syncCachedQuotes(newQuotes)
                updateMultilineState()
            }
            .onChange(of: editorFocused) { _, focused in
                if focused {
                    compactState.expand()
                }
            }
            .onChange(of: hasCards) { _, present in
                compactState.canCollapse = !hasMarkedText && !present
                if present { compactState.expand() }
                updateMultilineState()
            }
            .onChange(of: hasMarkedText) { _, composing in
                compactState.canCollapse = !composing && !hasCards
                if composing { compactState.expand() }
                updateMultilineState()
            }
            .onChange(of: model.draft.isEmpty && !hasCapabilityTags) { _, isEmpty in
                if isEmpty && !hasMarkedText {
                    singleLineTextWidth = 0
                    hasNewline = false
                    editorHeight = AgentLayout.multilineComposerMinEditorHeight
                }
                updateMultilineState()
            }
            .onChange(of: model.quoteFocusRevision) { _, _ in
                compactState.expand()
                editorFocused = true
            }
            .onChange(of: isCompact) { _, compact in
                if compact {
                    cancelPendingImport()
                    clearDismissingQuotes()
                }
            }
            .onDisappear {
                cancelPendingImport()
                clearDismissingQuotes()
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .image, .text], allowsMultipleSelection: true) { r in
                switch r {
                case .success(let urls): urls.forEach { model.attach(fileURL: $0) }
                case .failure(let error): model.reportAttachmentError(error)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                if !urls.isEmpty { compactState.expand() }
                urls.forEach { model.attach(fileURL: $0) }
                return !urls.isEmpty
            }
    }

    @ViewBuilder
    private var glassShell: some View {
        if #available(macOS 26, *), useNativeLiquidGlass {
            GlassEffectContainer {
                // Keep one live Liquid Glass surface alive as its bounds morph smoothly
                // between the collapsed capsule, single-line bar, and multi-line / card-carrying composer.
                composerShape
                    .fill(.clear)
                    .frame(height: targetHeight)
                    .glassEffect(.regular, in: composerShape)
                    .overlay(alignment: .bottom) {
                        composerForeground
                            .frame(height: targetHeight, alignment: .bottom)
                            .clipShape(composerShape)
                    }
                    .glassEffect(.identity)
            }
        } else {
            composerForeground
                .frame(height: targetHeight, alignment: .bottom)
                .clipShape(composerShape)
                .nativeGlassBackground(in: composerShape)
        }
    }

    private var composerForeground: some View {
        ZStack(alignment: .bottom) {
            if isCompact {
                Color.clear
                    .contentShape(composerShape)
                    .onTapGesture {
                        compactState.expand()
                        editorFocused = true
                    }
            }

            if showsCardsSlot {
                let liveQuoteBannerHeight = ComposerCardMetrics.quoteBannerHeight(count: model.quotes.count)
                let renderedQuoteBannerHeight = ComposerCardMetrics.quoteBannerHeight(count: activeQuoteList.count)
                VStack(alignment: .leading, spacing: 0) {
                    if !activeQuoteList.isEmpty {
                        ComposerQuoteBanner(
                            quotes: activeQuoteList,
                            titleForQuote: { quote, index in
                                model.quoteBannerTitle(for: quote, index: index)
                            },
                            onRemove: { id in
                                withAnimation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion)) {
                                    model.removeQuote(id)
                                }
                            }
                        )
                        .frame(height: renderedQuoteBannerHeight, alignment: .top)
                        .opacity(hasLiveQuotes ? 1 : 0)
                        .animation(ComposerCardMotion.dismissOpacityAnimation(reduceMotion: reduceMotion), value: hasLiveQuotes)
                        .scaleEffect(
                            ComposerCardMotion.dismissScale(isVisible: hasLiveQuotes, reduceMotion: reduceMotion),
                            anchor: .top
                        )
                        .animation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion), value: hasLiveQuotes)
                        .frame(height: liveQuoteBannerHeight, alignment: .top)
                        .clipped()
                        .animation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion), value: liveQuoteBannerHeight)
                        .allowsHitTesting(hasLiveQuotes)
                        .padding(.bottom, (hasLiveQuotes && hasMediaCards) ? ComposerCardMetrics.sectionSpacing : 0)
                        .animation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion), value: hasLiveQuotes)
                    }
                    if hasMediaCards {
                        ComposerMediaTray(
                            attachments: model.attachments,
                            thumbnails: model.attachmentThumbnails,
                            pastedTexts: model.pastedTexts,
                            onRemoveAttachment: { model.removeAttachment($0) },
                            onRemovePastedText: { model.removePastedText($0) },
                            onExpandPastedText: { model.expandPastedTextToDraft($0) }
                        )
                        .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.97, anchor: .top)))
                    }
                }
                .padding(.top, ComposerCardMetrics.outerPadding)
                .padding(.horizontal, ComposerCardMetrics.outerPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .padding(.bottom, baseExpandedHeight)
            }

            ComposerTextEditor(
                height: $editorHeight,
                isFocused: $editorFocused,
                isSingleLine: !isExpandedLayout,
                isCompact: isCompact,
                expandedWidth: composerWidth - 2 * AgentLayout.multilineComposerHorizontalPadding,
                resetRevision: model.composerResetRevision,
                focusRevision: model.quoteFocusRevision,
                capabilityEditor: capabilityEditor,
                capabilityTags: model.capabilityTags,
                pluginIcons: model.capabilityPluginIcons,
                onCapabilityTagsChanged: { model.capabilityTags = $0 },
                pendingTextInsertions: model.pendingTextInsertions,
                consumeTextInsertions: { model.consumeTextInsertions($0) },
                onTextChanged: { model.syncDraftText($0) },
                onSelectionChanged: { editorSelection = $0 },
                onMarkedTextChanged: { hasMarkedText = $0 },
                onLayoutMetricsChanged: { width, containsNewline in
                    singleLineTextWidth = width
                    hasNewline = containsNewline
                    updateMultilineState()
                },
                onUserInteract: { compactState.expand() },
                onProgrammaticFocus: { compactState.expand() },
                handleMentionKey: { handleMentionKeyEvent($0) },
                pasteAttachment: { pasteboard in
                    compactState.expand()
                    return model.pasteAttachments(from: pasteboard)
                },
                pasteLongText: {
                    let collapsed = model.collapsePastedTextIfNeeded($0)
                    if collapsed { compactState.expand() }
                    return collapsed
                },
                submit: submitDraft,
                shortcuts: model.shortcutPreferences
            )
            .frame(height: activeEditorHeight)
            .padding(.leading, isExpandedLayout ? AgentLayout.multilineComposerHorizontalPadding : singleLineLeadingInset)
            .padding(.trailing, isExpandedLayout ? AgentLayout.multilineComposerHorizontalPadding : AgentLayout.composerToolbarInset + trailingControlsWidth)
            .padding(.bottom, isExpandedLayout ? AgentLayout.multilineComposerEditorBottomPadding : AgentLayout.composerToolbarInset)

            HStack(spacing: 6) {
                SettingsMoreMenu(items: [
                    .action(NSLocalizedString("上传文件", comment: ""), icon: "attachment", triggerFileImport),
                    .action(NSLocalizedString("选择功能", comment: ""), icon: "at", insertCapabilityMention)
                ], triggerIcon: Image(nsImage: MingCute.image("plus", size: 14, canvas: AgentLayout.composerButtonSize)),
                   triggerIdentifier: "composer-add-menu", searchable: false, menuRows: AgentMenuLayout.rows)
                .accessibilityLabel(NSLocalizedString("添加", comment: ""))

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    ReasoningEffortPicker(
                        model: model,
                        showing: $showingReasoningMenu,
                        isHiddenForOverlay: hideReasoningTrigger
                    )

                    let primaryAction = model.composerPrimaryAction
                    let showsStop = primaryAction == .stop
                    Button { if showsStop { model.stop() } else { submitDraft() } } label: {
                        Image(mingCute: showsStop ? "stop.fill" : "arrow.up", size: 14)
                            .frame(width: AgentLayout.composerButtonSize, height: AgentLayout.composerButtonSize)
                    }
                    .buttonStyle(ComposerSubmitButtonStyle())
                    .disabled(primaryAction == .send(enabled: false))
                    .accessibilityLabel(showsStop ? NSLocalizedString("停止生成", comment: "") : NSLocalizedString("发送消息", comment: ""))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > 0, abs(trailingControlsWidth - width) > 0.5 {
                        trailingControlsWidth = width
                        updateMultilineState()
                    }
                }
            }
            .padding(.horizontal, AgentLayout.composerToolbarInset)
            .padding(.bottom, AgentLayout.composerToolbarInset)
        }
    }

    private func updateMultilineState() {
        let next: Bool
        if hasCards || hasNewline {
            next = true
        } else if model.draft.isEmpty && !hasCapabilityTags && !hasMarkedText {
            next = false
        } else if isMultiline {
            next = singleLineTextWidth > max(60, singleLineAvailableWidth - 20)
        } else {
            next = singleLineTextWidth > max(80, singleLineAvailableWidth - 8)
        }
        if isMultiline != next {
            isMultiline = next
        }
    }

    private func syncCachedQuotes(_ newQuotes: [MessageQuote]) {
        quoteDismissTask?.cancel()
        quoteDismissTask = nil
        if !newQuotes.isEmpty {
            cachedQuotes = newQuotes
            return
        }
        guard !cachedQuotes.isEmpty else { return }
        let delay = ComposerCardMotion.dismissCleanupDelay(reduceMotion: reduceMotion)
        quoteDismissTask = Task { @MainActor in
            defer { quoteDismissTask = nil }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, model.quotes.isEmpty else { return }
            cachedQuotes = []
        }
    }

    private func clearDismissingQuotes() {
        quoteDismissTask?.cancel()
        quoteDismissTask = nil
        if model.quotes.isEmpty {
            cachedQuotes = []
        }
    }

    private func insertCapabilityMention() {
        compactState.expand()
        dismissedMentionQuery = nil
        explicitMentionStart = editorSelection.location
        mentionSelectionIndex = 0
        model.insertCapabilityMention()
    }

    private func selectCapabilityOption(_ option: AgentCapabilityOption) {
        guard let match = mentionMatch else { return }
        explicitMentionStart = nil
        dismissedMentionQuery = nil
        mentionSelectionIndex = 0
        capabilityEditor.accept(option.makeTag(), match: match)
        editorFocused = true
    }

    private func handleMentionKeyEvent(_ event: NSEvent) -> Bool {
        let options = filteredMentionOptions
        guard !options.isEmpty else { return false }
        switch event.keyCode {
        case 125: // Down arrow
            mentionSelectionIndex = (mentionSelectionIndex + 1) % options.count
            return true
        case 126: // Up arrow
            mentionSelectionIndex = (mentionSelectionIndex - 1 + options.count) % options.count
            return true
        case 36, 76, 48: // Return, Keypad Enter, Tab
            let idx = min(mentionSelectionIndex, options.count - 1)
            selectCapabilityOption(options[idx])
            return true
        case 53: // Escape
            dismissedMentionQuery = mentionMatch?.query
            return true
        default:
            return false
        }
    }

    private func triggerFileImport() {
        guard !importing, pendingImportTask == nil else { return }
        if isCompact && isMultiline {
            compactState.expand()
            let delay = ComposerMorphMotion.expandSettleDelay(reduceMotion: reduceMotion)
            // Defer the modal NSOpenPanel until the expand morph settles so macOS fileImporter
            // does not freeze the composer spring mid-flight.
            pendingImportTask = Task { @MainActor in
                defer { pendingImportTask = nil }
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard !Task.isCancelled, !isCompact else { return }
                importing = true
            }
        } else {
            compactState.expand()
            importing = true
        }
    }

    private func cancelPendingImport() {
        pendingImportTask?.cancel()
        pendingImportTask = nil
    }

    private func submitDraft() {
        compactState.expand()
        model.send()
        if model.isComposerEmpty {
            singleLineTextWidth = 0
            hasNewline = false
            editorHeight = AgentLayout.multilineComposerMinEditorHeight
            isMultiline = false
        }
    }
}

/// PlainButtonStyle dims/flashes its label while pressed on macOS; show unified hover fill
/// without dimming, flashing, or scaling on click.
private struct ComposerTriggerButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 14
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let showsHover = isEnabled && hovering
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(showsHover ? InteractionHighlight.hoverFill(for: colorScheme) : .clear)
            }
            .contentShape(.rect(cornerRadius: cornerRadius))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showsHover)
            .onHover { hovering = $0 }
    }
}

extension ReasoningEffort {
    var localizedTitle: String {
        switch self {
        case .off: NSLocalizedString("不思考", comment: "")
        case .on: NSLocalizedString("思考", comment: "")
        case .low: NSLocalizedString("低", comment: "")
        case .medium: NSLocalizedString("中", comment: "")
        case .high: NSLocalizedString("高", comment: "")
        case .xhigh: NSLocalizedString("极高", comment: "")
        case .max: NSLocalizedString("最高", comment: "")
        }
    }
}

extension ModelProfile {
    var currentEffort: ReasoningEffort? { configuration.resolvedEffort(configuration.reasoningEffort) }

    @MainActor var providerIcon: NSImage {
        let id = configuration.localProvider?.rawValue ?? resolvedProviderID
        guard id != "custom", let image = NSImage(named: "ModelProvider-\(id)") else {
            return MingCute.image("brain")
        }
        return image
    }
}

private struct ComposerModelLabel: View {
    let profile: ModelProfile
    let effort: ReasoningEffort?
    var expanded = false
    var showsChevron = true

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: profile.providerIcon)
                .resizable()
                .scaledToFit()
                .frame(width: AgentMenuLayout.iconSize, height: AgentMenuLayout.iconSize)
                .frame(width: expanded ? AgentMenuLayout.iconSlotWidth : nil)
                .padding(.trailing, expanded ? AgentMenuLayout.iconSpacing - 5 : 0)
                .accessibilityHidden(true)
            if expanded {
                Text(profile.menuTitle)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            if let effort {
                Text(effort.localizedTitle)
                    .fixedSize()
            }
            if showsChevron {
                Image(mingCute: expanded ? "chevron.right" : "chevron.down", size: 11)
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .accessibilityHidden(true)
            }
        }
        .font(expanded ? AgentMenuLayout.rowFont : .system(size: 13))
        .foregroundStyle(expanded ? ThemeColor.kText : ThemeColor.kTextSubtle)
        .lineLimit(1)
        .padding(.horizontal, expanded ? AgentMenuLayout.rowHorizontalPadding : 7)
        .frame(height: expanded ? AgentMenuLayout.rowHeight : 28)
        .contentShape(Rectangle())
    }
}

private struct ComposerModelChoice: View {
    let model: AgentModel
    let catalog: ModelProfileCatalog
    let active: ModelProfile
    let effort: ReasoningEffort?
    var showModels: (() -> Void)?

    var body: some View {
        let canSwitch = catalog.profiles.count > 1 && model.canSwitchModel
        let label = ComposerModelLabel(profile: active, effort: effort, expanded: effort != nil, showsChevron: canSwitch)
        Group {
            if canSwitch, let showModels {
                Button(action: showModels) { label }
                    .buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: false))
                    .accessibilityValue(active.menuDetails)
            } else if canSwitch {
                SettingsChoice(
                    selection: Binding(get: { active.id }, set: { id in
                        Task<Void, Never> { await model.switchModel(to: id) }
                    }),
                    options: catalog.profiles.map { ($0.id, $0.menuTitle) },
                    images: Dictionary(catalog.profiles.map { ($0.id, $0.providerIcon) }, uniquingKeysWith: { first, _ in first }),
                    searchable: true,
                    searchKeywords: Dictionary(catalog.profiles.map { ($0.id, $0.menuDetails) }, uniquingKeysWith: { first, _ in first }),
                    triggerLabel: AnyView(label),
                    menuRows: AgentMenuLayout.rows
                )
            } else {
                label.accessibilityElement(children: .ignore)
                    .accessibilityValue(active.menuDetails)
            }
        }
        .help(active.menuDetails)
        .accessibilityLabel(NSLocalizedString("模型", comment: ""))
    }
}

struct ReasoningEffortPicker: View {
    let model: AgentModel
    @Binding var showing: Bool
    var isHiddenForOverlay: Bool = false

    var body: some View {
        let catalog = model.modelCatalog
        if let active = catalog.activeProfile {
            if let effort = active.currentEffort {
                Button {
                    if !isHiddenForOverlay { showing = true }
                } label: {
                    ComposerModelLabel(profile: active, effort: effort)
                }
                .buttonStyle(ComposerTriggerButtonStyle())
                .actionArrowCursor()
                .opacity(isHiddenForOverlay ? 0 : 1)
                .allowsHitTesting(!isHiddenForOverlay)
                .help(active.menuDetails)
                .accessibilityLabel(NSLocalizedString("思考强度", comment: ""))
                .accessibilityValue(active.menuDetails + " · " + effort.localizedTitle)
                .anchorPreference(key: ReasoningEffortMenuAnchorKey.self, value: .bounds) { $0 }
                .accessibilityIdentifier("reasoning-effort-trigger")
            } else {
                ComposerModelChoice(model: model, catalog: catalog, active: active, effort: nil)
            }
        }
    }
}

private struct ReasoningEffortMenuAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ReasoningEffortMenu: View {
    @Bindable var model: AgentModel
    let catalog: ModelProfileCatalog
    let active: ModelProfile
    let showModels: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragX: CGFloat?
    @State private var previewIndex: Int?
    @State private var hoveredIndex: Int?

    static let horizontalPadding: CGFloat = 12
    static let trackHeight: CGFloat = 28
    static let thumbInset: CGFloat = 3
    static let thumbDiameter: CGFloat = trackHeight - thumbInset * 2
    static let dotDiameter: CGFloat = 5

    static let height = AgentMenuLayout.padding * 2 + AgentMenuLayout.rowHeight * 2 + AgentMenuLayout.rowSpacing
    static let width = AgentMenuLayout.width

    var body: some View {
        let options = active.configuration.availableEfforts
        let current = active.currentEffort
        let currentIndex = current.flatMap { options.firstIndex(of: $0) } ?? 0
        let activeIndex = previewIndex ?? currentIndex
        let activeOption = options.indices.contains(activeIndex) ? options[activeIndex] : current
        let isOff = activeOption == .off
        let isMax = options.count > 1 && activeIndex == options.count - 1
        let menuWidth = Self.width
        let trackWidth = menuWidth - Self.horizontalPadding * 2
        let endCapRadius = Self.trackHeight / 2
        let thumbRadius = Self.thumbDiameter / 2
        let thumbCenterX = dragX ?? Self.centerX(
            for: activeIndex,
            count: options.count,
            trackWidth: trackWidth,
            endCapRadius: endCapRadius
        )
        let activeFillWidth = min(trackWidth, max(Self.trackHeight, thumbCenterX + endCapRadius))
        let trackFill = SolidWindowPalette.reasoningTrackFill(scheme)
        let snapAnimation: Animation? = reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84)

        VStack(spacing: AgentMenuLayout.rowSpacing) {
            ComposerModelChoice(model: model, catalog: catalog, active: active, effort: activeOption,
                                showModels: showModels)

            // Single flush track capsule — active fill shares the exact outer edge with no nested bezel.
            ZStack(alignment: .leading) {
                trackCapsule
                    .frame(width: trackWidth, height: Self.trackHeight)

                // Active colored fill flush with the track capsule.
                Capsule()
                    .fill(trackFill)
                    .overlay {
                        if isMax && !isOff {
                            ReasoningMaxStarlightTrack(
                                trackWidth: trackWidth,
                                trackHeight: Self.trackHeight,
                                thumbDiameter: Self.trackHeight,
                                reduceMotion: reduceMotion
                            )
                            .transition(.opacity)
                        }
                    }
                    .overlay {
                        if !isMax {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(scheme == .dark ? 0.16 : 0.22),
                                            Color.clear,
                                        ],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .clipShape(Capsule())
                    .frame(width: activeFillWidth, height: Self.trackHeight)
                    .opacity(isOff ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isMax)

                // Detent dots along the track.
                ForEach(options.indices, id: \.self) { idx in
                    let dotX = Self.centerX(
                        for: idx,
                        count: options.count,
                        trackWidth: trackWidth,
                        endCapRadius: endCapRadius
                    )
                    let isHovered = dragX == nil && hoveredIndex == idx && idx != activeIndex
                    let isCoveredByFill = dotX < thumbCenterX
                    let dotColor: Color = {
                        if isCoveredByFill {
                            if isMax && !isOff {
                                return .clear
                            }
                            if isOff {
                                return ThemeColor.kTextSubtlest.color(for: scheme).opacity(isHovered ? 0.72 : 0.45)
                            }
                            return Color.white.opacity(isHovered ? 1.0 : 0.78)
                        }
                        return scheme == .dark
                            ? Color.white.opacity(isHovered ? 0.50 : 0.26)
                            : Color.black.opacity(isHovered ? 0.42 : 0.20)
                    }()
                    Circle()
                        .fill(dotColor)
                        .frame(width: Self.dotDiameter, height: Self.dotDiameter)
                        .offset(x: dotX - Self.dotDiameter / 2)
                }

                // Crisp white circular thumb inset inside the track.
                Circle()
                    .fill(Color.white)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                Color.black.opacity(scheme == .dark ? 0.08 : 0.06),
                                lineWidth: 0.5
                            )
                    }
                    .frame(width: Self.thumbDiameter, height: Self.thumbDiameter)
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.16), radius: 3, x: 0, y: 1)
                    .offset(x: thumbCenterX - thumbRadius)
            }
            .frame(width: trackWidth, height: Self.trackHeight, alignment: .leading)
            .contentShape(Capsule())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoveredIndex = Self.index(
                        for: location.x,
                        count: options.count,
                        trackWidth: trackWidth,
                        endCapRadius: endCapRadius
                    )
                case .ended:
                    hoveredIndex = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard !options.isEmpty else { return }
                        let clampedX = min(max(value.location.x, endCapRadius), trackWidth - endCapRadius)
                        let idx = Self.index(
                            for: clampedX,
                            count: options.count,
                            trackWidth: trackWidth,
                            endCapRadius: endCapRadius
                        )
                        if abs(value.translation.width) > 2 || dragX != nil {
                            dragX = clampedX
                            if previewIndex != idx {
                                if previewIndex != nil {
                                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                }
                                previewIndex = idx
                            }
                        }
                    }
                    .onEnded { value in
                        guard !options.isEmpty else { return }
                        let clampedX = min(max(value.location.x, endCapRadius), trackWidth - endCapRadius)
                        let idx = Self.index(
                            for: clampedX,
                            count: options.count,
                            trackWidth: trackWidth,
                            endCapRadius: endCapRadius
                        )
                        let target = options[idx]
                        withAnimation(snapAnimation) {
                            dragX = nil
                            previewIndex = nil
                            model.reasoningEffort = target
                        }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NSLocalizedString("思考强度", comment: ""))
            .accessibilityValue(activeOption?.localizedTitle ?? "")
            .accessibilityAdjustableAction { direction in
                guard !options.isEmpty else { return }
                let next: Int
                switch direction {
                case .increment: next = min(options.count - 1, currentIndex + 1)
                case .decrement: next = max(0, currentIndex - 1)
                @unknown default: return
                }
                withAnimation(snapAnimation) {
                    model.reasoningEffort = options[next]
                }
            }
            .frame(height: AgentMenuLayout.rowHeight)
        }
        .padding(AgentMenuLayout.padding)
        .frame(width: menuWidth, height: Self.height)
        .actionArrowCursor()
        .onDisappear {
            dragX = nil
            previewIndex = nil
            hoveredIndex = nil
        }
        .accessibilityIdentifier("reasoning-effort-menu")
    }

    @ViewBuilder
    private var trackCapsule: some View {
        Capsule()
            .fill(ThemeColor.kInteractionHover.color(for: scheme))
            .overlay {
                Capsule()
                    .strokeBorder(ThemeColor.kBorder.color(for: scheme), lineWidth: 0.75)
            }
            .allowsHitTesting(false)
    }

    private static func centerX(for index: Int, count: Int, trackWidth: CGFloat, endCapRadius: CGFloat) -> CGFloat {
        guard count > 1 else { return trackWidth / 2 }
        let travelWidth = max(0, trackWidth - endCapRadius * 2)
        let fraction = CGFloat(min(max(index, 0), count - 1)) / CGFloat(count - 1)
        return endCapRadius + fraction * travelWidth
    }

    private static func index(for x: CGFloat, count: Int, trackWidth: CGFloat, endCapRadius: CGFloat) -> Int {
        guard count > 1 else { return 0 }
        let travelWidth = max(1, trackWidth - endCapRadius * 2)
        let normalized = min(max((x - endCapRadius) / travelWidth, 0), 1)
        return Int((normalized * CGFloat(count - 1)).rounded())
    }
}

private struct ReasoningMaxStarlightTrack: View {
    let trackWidth: CGFloat
    let trackHeight: CGFloat
    let thumbDiameter: CGFloat
    let reduceMotion: Bool

    private struct BokehSpec {
        let startU: Double      // initial normalized x in 0...1
        let baseY: Double       // normalized y in 0...1
        let radius: CGFloat     // soft out-of-focus orb radius in pt
        let opacity: Double
        let driftSpeed: Double  // slow laminar drift (normalized width / sec)
        let waveAmp: CGFloat    // gentle vertical undulation in pt
        let waveSpeed: Double
        let phase: Double
        let useSecondaryAurora: Bool
    }

    private struct DustSpec {
        let startU: Double
        let baseY: Double
        let radius: CGFloat     // ultra-fine pinpoint radius in pt
        let baseOpacity: Double
        let driftSpeed: Double
        let waveAmp: CGFloat
        let waveSpeed: Double
        let twinkleSpeed: Double
        let phase: Double
    }

    private struct GlintSpec {
        let startU: Double
        let baseY: Double
        let armLength: CGFloat  // max 4-point star ray length in pt
        let driftSpeed: Double
        let waveAmp: CGFloat
        let pulseSpeed: Double
        let phase: Double
    }

    // Far background bokeh motes for atmospheric glass depth.
    private static let bokehMotes: [BokehSpec] = [
        .init(startU: 0.12, baseY: 0.36, radius: 3.4, opacity: 0.18, driftSpeed: 0.018, waveAmp: 1.5, waveSpeed: 0.45, phase: 0.4, useSecondaryAurora: false),
        .init(startU: 0.28, baseY: 0.68, radius: 2.8, opacity: 0.15, driftSpeed: 0.022, waveAmp: 1.8, waveSpeed: 0.38, phase: 1.9, useSecondaryAurora: true),
        .init(startU: 0.46, baseY: 0.30, radius: 3.8, opacity: 0.16, driftSpeed: 0.016, waveAmp: 1.4, waveSpeed: 0.52, phase: 3.1, useSecondaryAurora: true),
        .init(startU: 0.63, baseY: 0.64, radius: 3.1, opacity: 0.19, driftSpeed: 0.024, waveAmp: 1.6, waveSpeed: 0.41, phase: 4.5, useSecondaryAurora: false),
        .init(startU: 0.79, baseY: 0.40, radius: 2.6, opacity: 0.14, driftSpeed: 0.020, waveAmp: 1.3, waveSpeed: 0.48, phase: 2.3, useSecondaryAurora: true),
        .init(startU: 0.92, baseY: 0.58, radius: 3.2, opacity: 0.16, driftSpeed: 0.019, waveAmp: 1.5, waveSpeed: 0.36, phase: 5.4, useSecondaryAurora: false),
    ]

    // Midground ultra-fine micro-stardust pinpoints drifting gently toward the thumb.
    private static let microDust: [DustSpec] = [
        .init(startU: 0.05, baseY: 0.44, radius: 0.42, baseOpacity: 0.34, driftSpeed: 0.032, waveAmp: 1.6, waveSpeed: 0.62, twinkleSpeed: 1.35, phase: 0.3),
        .init(startU: 0.11, baseY: 0.68, radius: 0.54, baseOpacity: 0.42, driftSpeed: 0.038, waveAmp: 1.9, waveSpeed: 0.54, twinkleSpeed: 1.15, phase: 1.7),
        .init(startU: 0.17, baseY: 0.28, radius: 0.38, baseOpacity: 0.28, driftSpeed: 0.029, waveAmp: 1.3, waveSpeed: 0.71, twinkleSpeed: 1.65, phase: 2.9),
        .init(startU: 0.23, baseY: 0.54, radius: 0.48, baseOpacity: 0.38, driftSpeed: 0.042, waveAmp: 1.8, waveSpeed: 0.48, twinkleSpeed: 1.25, phase: 4.1),
        .init(startU: 0.29, baseY: 0.36, radius: 0.58, baseOpacity: 0.46, driftSpeed: 0.035, waveAmp: 2.0, waveSpeed: 0.59, twinkleSpeed: 0.95, phase: 0.9),
        .init(startU: 0.34, baseY: 0.72, radius: 0.40, baseOpacity: 0.30, driftSpeed: 0.045, waveAmp: 1.4, waveSpeed: 0.67, twinkleSpeed: 1.50, phase: 5.2),
        .init(startU: 0.40, baseY: 0.46, radius: 0.52, baseOpacity: 0.40, driftSpeed: 0.031, waveAmp: 1.7, waveSpeed: 0.52, twinkleSpeed: 1.10, phase: 2.2),
        .init(startU: 0.45, baseY: 0.24, radius: 0.44, baseOpacity: 0.32, driftSpeed: 0.039, waveAmp: 1.2, waveSpeed: 0.64, twinkleSpeed: 1.40, phase: 3.6),
        .init(startU: 0.51, baseY: 0.62, radius: 0.60, baseOpacity: 0.45, driftSpeed: 0.034, waveAmp: 2.1, waveSpeed: 0.46, twinkleSpeed: 1.05, phase: 1.1),
        .init(startU: 0.57, baseY: 0.38, radius: 0.42, baseOpacity: 0.34, driftSpeed: 0.044, waveAmp: 1.6, waveSpeed: 0.58, twinkleSpeed: 1.55, phase: 4.8),
        .init(startU: 0.62, baseY: 0.74, radius: 0.46, baseOpacity: 0.36, driftSpeed: 0.030, waveAmp: 1.5, waveSpeed: 0.69, twinkleSpeed: 1.20, phase: 0.6),
        .init(startU: 0.68, baseY: 0.48, radius: 0.56, baseOpacity: 0.44, driftSpeed: 0.037, waveAmp: 1.8, waveSpeed: 0.51, twinkleSpeed: 1.30, phase: 3.0),
        .init(startU: 0.74, baseY: 0.28, radius: 0.38, baseOpacity: 0.28, driftSpeed: 0.046, waveAmp: 1.3, waveSpeed: 0.63, twinkleSpeed: 1.60, phase: 5.7),
        .init(startU: 0.79, baseY: 0.60, radius: 0.50, baseOpacity: 0.40, driftSpeed: 0.033, waveAmp: 1.9, waveSpeed: 0.55, twinkleSpeed: 1.15, phase: 2.4),
        .init(startU: 0.85, baseY: 0.40, radius: 0.44, baseOpacity: 0.34, driftSpeed: 0.040, waveAmp: 1.5, waveSpeed: 0.66, twinkleSpeed: 1.45, phase: 4.3),
        .init(startU: 0.90, baseY: 0.68, radius: 0.52, baseOpacity: 0.38, driftSpeed: 0.036, waveAmp: 1.7, waveSpeed: 0.49, twinkleSpeed: 1.25, phase: 1.5),
        .init(startU: 0.95, baseY: 0.34, radius: 0.40, baseOpacity: 0.30, driftSpeed: 0.041, waveAmp: 1.4, waveSpeed: 0.61, twinkleSpeed: 1.50, phase: 3.8),
        .init(startU: 0.48, baseY: 0.52, radius: 0.36, baseOpacity: 0.26, driftSpeed: 0.048, waveAmp: 1.6, waveSpeed: 0.74, twinkleSpeed: 1.70, phase: 5.0),
    ]

    // Rare hero 4-point diamond glints that bloom momentarily when caught by the sheen.
    private static let heroGlints: [GlintSpec] = [
        .init(startU: 0.18, baseY: 0.42, armLength: 2.4, driftSpeed: 0.025, waveAmp: 1.4, pulseSpeed: 0.72, phase: 0.8),
        .init(startU: 0.44, baseY: 0.58, armLength: 2.8, driftSpeed: 0.029, waveAmp: 1.6, pulseSpeed: 0.64, phase: 2.7),
        .init(startU: 0.69, baseY: 0.36, armLength: 2.6, driftSpeed: 0.023, waveAmp: 1.5, pulseSpeed: 0.78, phase: 4.4),
        .init(startU: 0.88, baseY: 0.52, armLength: 2.2, driftSpeed: 0.027, waveAmp: 1.3, pulseSpeed: 0.68, phase: 1.6),
    ]

    var body: some View {
        Group {
            if reduceMotion {
                Canvas { context, size in
                    drawStarlight(in: &context, size: size, time: 0, animated: false)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, size in
                        drawStarlight(in: &context, size: size, time: time, animated: true)
                    }
                }
            }
        }
        .frame(width: trackWidth, height: trackHeight)
        .allowsHitTesting(false)
    }

    private func drawStarlight(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, animated: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        let palette = SolidWindowPalette.starlightPalette

        // 1. Graphite base gradient with directional energy toward the thumb.
        context.fill(
            Path(bounds),
            with: .linearGradient(
                Gradient(stops: palette.baseStops),
                startPoint: CGPoint(x: 0, y: size.height * 0.32),
                endPoint: CGPoint(x: size.width, y: size.height * 0.68)
            )
        )

        // 2. Slow-breathing volumetric aurora clouds blended additively for inner crystal depth.
        context.drawLayer { auroraLayer in
            auroraLayer.blendMode = .plusLighter

            let aX = animated
                ? size.width * (0.28 + 0.14 * CGFloat(sin(time * 0.41 + 0.3)))
                : size.width * 0.30
            let aY = animated
                ? size.height * (0.28 + 0.20 * CGFloat(cos(time * 0.33 + 1.1)))
                : size.height * 0.28
            let aRadius = max(size.width * 0.40, size.height * 1.9)
            auroraLayer.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.auroraA.opacity(0.28), location: 0.0),
                        .init(color: palette.auroraA.opacity(0.09), location: 0.52),
                        .init(color: palette.auroraA.opacity(0.0), location: 1.0),
                    ]),
                    center: CGPoint(x: aX, y: aY),
                    startRadius: 0,
                    endRadius: aRadius
                )
            )

            let bX = animated
                ? size.width * (0.68 + 0.12 * CGFloat(cos(time * 0.37 + 1.8)))
                : size.width * 0.70
            let bY = animated
                ? size.height * (0.76 + 0.18 * CGFloat(sin(time * 0.29 + 0.6)))
                : size.height * 0.74
            let bRadius = max(size.width * 0.36, size.height * 1.7)
            auroraLayer.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.auroraB.opacity(0.26), location: 0.0),
                        .init(color: palette.auroraB.opacity(0.08), location: 0.55),
                        .init(color: palette.auroraB.opacity(0.0), location: 1.0),
                    ]),
                    center: CGPoint(x: bX, y: bY),
                    startRadius: 0,
                    endRadius: bRadius
                )
            )

            // Soft energy pool behind the white thumb at the max end.
            let thumbGlowCenter = CGPoint(x: size.width - thumbDiameter * 0.52, y: size.height * 0.5)
            auroraLayer.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.sheenTint.opacity(0.20), location: 0.0),
                        .init(color: palette.auroraB.opacity(0.08), location: 0.55),
                        .init(color: palette.auroraB.opacity(0.0), location: 1.0),
                    ]),
                    center: thumbGlowCenter,
                    startRadius: 0,
                    endRadius: thumbDiameter * 1.35
                )
            )
        }

        // 3. Convex crystal shading: whisper-thin top specular + velvety bottom depth.
        context.fill(
            Path(bounds),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.16), location: 0.00),
                    .init(color: Color.white.opacity(0.04), location: 0.14),
                    .init(color: Color.clear, location: 0.30),
                    .init(color: Color.clear, location: 0.68),
                    .init(color: Color.black.opacity(0.24), location: 1.00),
                ]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )

        // 4. Broad, gossamer-soft optical sheen (unhurried glide + calm resting breath).
        let sheenCycle = 5.0
        let sweepFraction = 0.62
        let sheenProgress: Double
        let sheenEnvelope: Double
        if animated {
            let raw = (time / sheenCycle).truncatingRemainder(dividingBy: 1.0)
            let cyclePhase = raw < 0 ? raw + 1.0 : raw
            if cyclePhase < sweepFraction {
                let u = cyclePhase / sweepFraction
                sheenProgress = 0.5 - 0.5 * cos(Double.pi * u)
                sheenEnvelope = sin(Double.pi * u)
            } else {
                sheenProgress = 1.0
                sheenEnvelope = 0.0
            }
        } else {
            sheenProgress = 0.54
            sheenEnvelope = 0.55
        }

        let bloomHalfWidth = size.width * 0.46
        let coreHalfWidth = size.width * 0.24
        let travelStart = -bloomHalfWidth * 1.05
        let travelEnd = size.width + bloomHalfWidth * 1.05
        let sheenCenterX = travelStart + CGFloat(sheenProgress) * (travelEnd - travelStart)

        if sheenEnvelope > 0.005 {
            context.drawLayer { sheenLayer in
                sheenLayer.blendMode = .plusLighter

                // Wide, silky chromatic light veil with smooth bell-curve falloff (no hard diagonal edges).
                sheenLayer.fill(
                    Path(bounds),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: palette.sheenTint.opacity(0.0), location: 0.00),
                            .init(color: palette.sheenTint.opacity(0.025 * sheenEnvelope), location: 0.18),
                            .init(color: palette.sheenTint.opacity(0.085 * sheenEnvelope), location: 0.36),
                            .init(color: palette.sheenTint.opacity(0.145 * sheenEnvelope), location: 0.50),
                            .init(color: palette.sheenTint.opacity(0.085 * sheenEnvelope), location: 0.64),
                            .init(color: palette.sheenTint.opacity(0.025 * sheenEnvelope), location: 0.82),
                            .init(color: palette.sheenTint.opacity(0.0), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: sheenCenterX - bloomHalfWidth, y: size.height * 0.36),
                        endPoint: CGPoint(x: sheenCenterX + bloomHalfWidth, y: size.height * 0.64)
                    )
                )

                // Whisper-light pearlescent inner glow, wide enough to stay completely diffused.
                sheenLayer.fill(
                    Path(bounds),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color.white.opacity(0.0), location: 0.00),
                            .init(color: palette.sheenTint.opacity(0.03 * sheenEnvelope), location: 0.24),
                            .init(color: Color.white.opacity(0.075 * sheenEnvelope), location: 0.50),
                            .init(color: palette.sheenTint.opacity(0.03 * sheenEnvelope), location: 0.76),
                            .init(color: Color.white.opacity(0.0), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: sheenCenterX - coreHalfWidth, y: size.height * 0.34),
                        endPoint: CGPoint(x: sheenCenterX + coreHalfWidth, y: size.height * 0.66)
                    )
                )
            }
        }

        // 5. Three-tier depth-of-field micro-stardust & reactive diamond glints.
        let leftInset: CGFloat = 8
        let rightInset: CGFloat = thumbDiameter + 2
        let usableWidth = max(1, size.width - leftInset - rightInset)
        let verticalInset: CGFloat = 4.0
        let usableHeight = max(1, size.height - verticalInset * 2)

        context.drawLayer { particleLayer in
            particleLayer.blendMode = .plusLighter

            // 5a. Far bokeh motes (soft out-of-focus luminous wisps).
            for mote in Self.bokehMotes {
                let u = Self.wrappedUnit(mote.startU + (animated ? time * mote.driftSpeed : 0))
                let edgeFade = Self.edgeFade(u, margin: 0.16)
                let x = leftInset + CGFloat(u) * usableWidth
                let waveY = animated ? CGFloat(sin(time * mote.waveSpeed + mote.phase)) * mote.waveAmp : 0
                let y = min(max(verticalInset + CGFloat(mote.baseY) * usableHeight + waveY, 3), size.height - 3)

                let alpha = mote.opacity * edgeFade
                guard alpha > 0.01 else { continue }

                let tint = mote.useSecondaryAurora ? palette.auroraB : palette.sparkTint
                let rect = CGRect(x: x - mote.radius, y: y - mote.radius, width: mote.radius * 2, height: mote.radius * 2)
                particleLayer.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: tint.opacity(alpha), location: 0.0),
                            .init(color: tint.opacity(alpha * 0.35), location: 0.5),
                            .init(color: tint.opacity(0.0), location: 1.0),
                        ]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: mote.radius
                    )
                )
            }

            // 5b. Midground fine micro-stardust pinpoints.
            for dust in Self.microDust {
                let u = Self.wrappedUnit(dust.startU + (animated ? time * dust.driftSpeed : 0))
                let edgeFade = Self.edgeFade(u, margin: 0.13)
                let x = leftInset + CGFloat(u) * usableWidth
                let waveY = animated ? CGFloat(sin(time * dust.waveSpeed + dust.phase)) * dust.waveAmp : 0
                let y = min(max(verticalInset + CGFloat(dust.baseY) * usableHeight + waveY, 2.5), size.height - 2.5)

                let twinkle = animated
                    ? (0.48 + 0.52 * (0.5 + 0.5 * sin(time * dust.twinkleSpeed + dust.phase)))
                    : 0.80
                let sheenDist = abs(x - sheenCenterX)
                let sheenCatch = sheenEnvelope * exp(-pow(Double(sheenDist / max(1, bloomHalfWidth * 0.52)), 2))
                let alpha = min(1.0, (dust.baseOpacity * twinkle + 0.52 * sheenCatch) * edgeFade)
                guard alpha > 0.02 else { continue }

                let haloRadius = dust.radius * (3.0 + CGFloat(sheenCatch) * 1.6)
                let haloRect = CGRect(x: x - haloRadius, y: y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                particleLayer.fill(
                    Path(ellipseIn: haloRect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: palette.sparkTint.opacity(0.36 * alpha), location: 0.0),
                            .init(color: palette.sparkTint.opacity(0.0), location: 1.0),
                        ]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: haloRadius
                    )
                )

                let coreRadius = dust.radius * (1.0 + CGFloat(sheenCatch) * 0.25)
                let coreRect = CGRect(x: x - coreRadius, y: y - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
                particleLayer.fill(Path(ellipseIn: coreRect), with: .color(Color.white.opacity(0.90 * alpha)))
            }

            // 5c. Rare 4-point diamond starlight glints that bloom momentarily in the light.
            for (index, glint) in Self.heroGlints.enumerated() {
                let u = Self.wrappedUnit(glint.startU + (animated ? time * glint.driftSpeed : 0))
                let edgeFade = Self.edgeFade(u, margin: 0.14)
                let x = leftInset + CGFloat(u) * usableWidth
                let waveY = animated ? CGFloat(sin(time * 0.52 + glint.phase)) * glint.waveAmp : 0
                let y = min(max(verticalInset + CGFloat(glint.baseY) * usableHeight + waveY, 3.5), size.height - 3.5)

                let sheenDist = abs(x - sheenCenterX)
                let sheenCatch = sheenEnvelope * exp(-pow(Double(sheenDist / max(1, bloomHalfWidth * 0.45)), 2))
                let naturalPulse: Double
                if animated {
                    let wave = max(0.0, sin(time * glint.pulseSpeed + glint.phase))
                    naturalPulse = pow(wave, 5.0) * 0.65
                } else {
                    naturalPulse = index == 1 ? 0.78 : 0.18
                }
                let flare = min(1.0, max(sheenCatch * 0.95, naturalPulse)) * edgeFade
                let restingAlpha = 0.24 * edgeFade

                // Soft bloom around the glint.
                let glowRadius = 1.6 + CGFloat(flare) * glint.armLength * 0.95
                let glowRect = CGRect(x: x - glowRadius, y: y - glowRadius, width: glowRadius * 2, height: glowRadius * 2)
                particleLayer.fill(
                    Path(ellipseIn: glowRect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: palette.sheenTint.opacity((0.18 + 0.34 * flare) * edgeFade), location: 0.0),
                            .init(color: palette.sheenTint.opacity(0.0), location: 1.0),
                        ]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: glowRadius
                    )
                )

                // Tapered 4-point diamond star rays when blooming.
                if flare > 0.14 {
                    let arm = glint.armLength * CGFloat(0.35 + 0.65 * flare)
                    let waist = max(0.20, arm * 0.09)
                    let starPath = Self.fourPointStarPath(center: CGPoint(x: x, y: y), arm: arm, waist: waist)
                    particleLayer.fill(starPath, with: .color(Color.white.opacity(0.68 * flare)))
                }

                // Crisp pinpoint core.
                let coreRadius: CGFloat = 0.46 + CGFloat(flare) * 0.24
                let coreRect = CGRect(x: x - coreRadius, y: y - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
                particleLayer.fill(
                    Path(ellipseIn: coreRect),
                    with: .color(Color.white.opacity(min(1.0, restingAlpha + flare * 0.85)))
                )
            }
        }

        // 6. Inlaid glass bezel rim + traveling specular edge glint synced with the sheen.
        let rimRect = bounds.insetBy(dx: 0.45, dy: 0.45)
        let rimPath = Path(roundedRect: rimRect, cornerRadius: rimRect.height / 2)
        context.stroke(
            rimPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.30), location: 0.00),
                    .init(color: Color.white.opacity(0.05), location: 0.45),
                    .init(color: palette.sheenTint.opacity(0.18), location: 1.00),
                ]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            ),
            lineWidth: 0.85
        )

        if sheenEnvelope > 0.01 {
            let rimGlintHalf = size.width * 0.32
            context.drawLayer { rimLayer in
                rimLayer.blendMode = .plusLighter
                rimLayer.stroke(
                    rimPath,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color.white.opacity(0.0), location: 0.00),
                            .init(color: palette.sheenTint.opacity(0.10 * sheenEnvelope), location: 0.25),
                            .init(color: Color.white.opacity(0.26 * sheenEnvelope), location: 0.50),
                            .init(color: palette.sheenTint.opacity(0.10 * sheenEnvelope), location: 0.75),
                            .init(color: Color.white.opacity(0.0), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: sheenCenterX - rimGlintHalf, y: 0),
                        endPoint: CGPoint(x: sheenCenterX + rimGlintHalf, y: 0)
                    ),
                    lineWidth: 0.85
                )
            }
        }
    }

    private static func wrappedUnit(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 1.0)
        return r < 0 ? r + 1.0 : r
    }

    private static func edgeFade(_ u: Double, margin: Double) -> Double {
        let left = min(1.0, max(0.0, u / margin))
        let right = min(1.0, max(0.0, (1.0 - u) / margin))
        let t = min(left, right)
        return t * t * (3.0 - 2.0 * t)
    }

    private static func fourPointStarPath(center: CGPoint, arm: CGFloat, waist: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - arm))
        path.addQuadCurve(to: CGPoint(x: center.x + arm, y: center.y), control: CGPoint(x: center.x + waist, y: center.y - waist))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y + arm), control: CGPoint(x: center.x + waist, y: center.y + waist))
        path.addQuadCurve(to: CGPoint(x: center.x - arm, y: center.y), control: CGPoint(x: center.x - waist, y: center.y + waist))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y - arm), control: CGPoint(x: center.x - waist, y: center.y - waist))
        path.closeSubpath()
        return path
    }
}

@MainActor @Observable
final class ComposerModelMenu {
    private(set) var choices: SettingsChoiceOverlayModel?

    func open(model: AgentModel, trigger: CGRect, containerSize: CGSize) {
        let catalog = model.modelCatalog
        let profiles = catalog.profiles
        guard model.canSwitchModel, profiles.count > 1,
              let selected = profiles.firstIndex(where: { $0.id == catalog.activeID }) else { return }
        let menuID = UUID()
        let menu = SettingsChoiceOverlayModel(
            id: menuID,
            options: profiles.enumerated().map { index, profile in
                SettingsChoiceOption(id: index, title: profile.menuTitle, image: profile.providerIcon,
                                     searchKeywords: profile.menuDetails)
            },
            selectedIndex: selected, triggerRect: trigger, containerSize: containerSize,
            topInset: 0, searchable: true, menuRows: AgentMenuLayout.rows,
            onSelect: { [weak self] index in
                guard let self, self.choices?.id == menuID, profiles.indices.contains(index) else { return }
                self.close()
                let id = profiles[index].id
                Task { await model.switchModel(to: id) }
            },
            onRequestClose: { [weak self] in self?.close() }
        )
        menu.isExpanded = true
        choices = menu
    }

    func close() {
        choices?.isClosing = true
        choices = nil
    }
}

struct ReasoningEffortMenuPresentation: ViewModifier {
    @Bindable var model: AgentModel
    @Binding var showing: Bool
    @Binding var isOverlayMounted: Bool
    @State var modelMenu = ComposerModelMenu()
    @State private var isExpanded = false
    @State private var isClosing = false
    @State private var sessionID = UUID()
    @State private var dismissMonitor = LocalPopoverDismissMonitor()
    @State private var menuView = AppDialogWeakViewBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isExpanded ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    func body(content: Content) -> some View {
        let effort = model.reasoningEffort

        content
            .overlayPreferenceValue(ReasoningEffortMenuAnchorKey.self) { anchor in
                let catalog = isOverlayMounted ? model.modelCatalog : nil
                if let catalog, let anchor, let effort, let active = catalog.activeProfile {
                    GeometryReader { geometry in
                        let trigger = geometry[anchor]
                        let placement = computePlacement(
                            trigger: trigger,
                            containerSize: geometry.size
                        )
                        let menu = Group {
                            if let choices = modelMenu.choices {
                                SettingsChoiceMenuContent(model: choices)
                                    .transition(.opacity)
                            } else {
                                ReasoningEffortMenu(model: model, catalog: catalog, active: active) {
                                    modelMenu.open(model: model, trigger: trigger, containerSize: geometry.size)
                                }
                                .transition(.opacity)
                            }
                        }
                        let targetWidth = isExpanded ? placement.menuRect.width : trigger.width
                        let targetHeight = isExpanded ? placement.menuRect.height : trigger.height
                        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)

                        ZStack(alignment: .topLeading) {
                            Color.clear.allowsHitTesting(false)
                            Group {
                                if #available(macOS 26, *), useNativeLiquidGlass {
                                    GlassEffectContainer {
                                        // Keep a single live Liquid Glass surface whose bounds morph smoothly
                                        // between the 28 pt pill (radius 14 = capsule) and the 14 pt rounded menu.
                                        shape
                                            .fill(.clear)
                                            .frame(width: targetWidth, height: targetHeight)
                                            .glassEffect(.regular, in: shape)
                                            .overlay(alignment: placement.alignment) {
                                                ZStack(alignment: placement.alignment) {
                                                    if isExpanded {
                                                        menu
                                                            .transition(.opacity)
                                                    } else {
                                                        ComposerModelLabel(profile: active, effort: effort)
                                                            .frame(width: trigger.width, height: trigger.height)
                                                            .transition(.opacity)
                                                    }
                                                }
                                                .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                                                .clipShape(shape)
                                            }
                                            .glassEffect(.identity)
                                    }
                                    .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: placement.alignment)
                                } else {
                                    ZStack(alignment: placement.alignment) {
                                        if isExpanded {
                                            menu
                                                .transition(.opacity)
                                        } else {
                                            ComposerModelLabel(profile: active, effort: effort)
                                                .frame(width: trigger.width, height: trigger.height)
                                                .transition(.opacity)
                                        }
                                    }
                                    .frame(width: targetWidth, height: targetHeight, alignment: placement.alignment)
                                    .clipShape(shape)
                                    .nativeGlassBackground(in: shape)
                                    .legacyFloatingShadow()
                                    .frame(width: placement.menuRect.width, height: placement.menuRect.height, alignment: placement.alignment)
                                }
                            }
                            .background(AppDialogViewReader(box: menuView).allowsHitTesting(false))
                            .position(x: placement.menuRect.midX, y: placement.menuRect.midY)
                            .animation(morphAnimation, value: isExpanded)
                            .animation(morphAnimation, value: modelMenu.choices != nil)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    }
                    .allowsHitTesting(!isClosing)
                }
            }
            .onChange(of: effort == nil) { _, unavailable in
                if unavailable { closeOverlay(animated: false) }
            }
            .onChange(of: showing) { _, shown in
                if shown {
                    openOverlay()
                } else if isOverlayMounted && !isClosing {
                    closeOverlay(animated: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    closeOverlay(animated: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    closeOverlay(animated: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    closeOverlay(animated: false)
                }
            }
            .onDisappear {
                closeOverlay(animated: false)
            }
    }

    private func computePlacement(
        trigger: CGRect,
        containerSize: CGSize
    ) -> (menuRect: CGRect, alignment: Alignment) {
        if let placement = modelMenu.choices?.placement {
            return (placement.menuRect, placement.alignment)
        }
        let margin = SettingsChoiceLayout.edgeMargin
        let menuWidth = max(ReasoningEffortMenu.width, trigger.width)
        let menuHeight = ReasoningEffortMenu.height

        let horizontal: HorizontalAlignment
        let originX: CGFloat
        if trigger.maxX - menuWidth >= margin {
            horizontal = .trailing
            originX = trigger.maxX - menuWidth
        } else if trigger.minX + menuWidth <= containerSize.width - margin {
            horizontal = .leading
            originX = trigger.minX
        } else {
            horizontal = .trailing
            originX = max(margin, min(containerSize.width - margin - menuWidth, trigger.maxX - menuWidth))
        }

        let rawOriginY = trigger.maxY - menuHeight
        let originY = max(margin, min(containerSize.height - margin - menuHeight, rawOriginY))

        return (
            menuRect: CGRect(x: round(originX), y: round(originY), width: ceil(menuWidth), height: ceil(menuHeight)),
            alignment: Alignment(horizontal: horizontal, vertical: .bottom)
        )
    }

    private func openOverlay() {
        modelMenu.close()
        let nextID = UUID()
        sessionID = nextID
        isClosing = false
        isExpanded = false
        isOverlayMounted = true
        startMonitoring()

        if reduceMotion {
            isExpanded = true
        } else {
            // Wait one display frame so Core Animation commits the collapsed glass
            // capsule before GlassEffectContainer morphs it into the menu.
            DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.openFrameDelay) {
                guard sessionID == nextID, showing, !isClosing else { return }
                withAnimation(SettingsChoiceLayout.openAnimation) {
                    isExpanded = true
                }
            }
        }
    }

    private func closeOverlay(animated: Bool) {
        stopMonitoring()
        if showing {
            showing = false
        }
        guard isOverlayMounted else { return }

        let shouldAnimate = animated && !reduceMotion
        if !shouldAnimate {
            sessionID = UUID()
            isExpanded = false
            isClosing = false
            isOverlayMounted = false
            modelMenu.close()
            return
        }
        guard !isClosing else { return }

        let closingID = sessionID
        isClosing = true
        withAnimation(SettingsChoiceLayout.closeAnimation) {
            isExpanded = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.closeTeardownDelay) {
            guard sessionID == closingID, isClosing else { return }
            isClosing = false
            isOverlayMounted = false
            modelMenu.close()
        }
    }

    private func startMonitoring() {
        let box = menuView
        dismissMonitor.start(views: { [box.view] }, dismissOnScroll: true, onScrollDismiss: {
            if modelMenu.choices != nil { closeOverlay(animated: true) }
        }, onKeyDown: { event in
            guard event.window == nil || event.window === box.view?.window else { return false }
            if let choices = modelMenu.choices {
                guard (box.view?.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                switch event.keyCode {
                case 53, 48: choices.onRequestClose()
                case 126: choices.moveHighlight(delta: -1)
                case 125: choices.moveHighlight(delta: 1)
                case 36, 76:
                    if let id = choices.activeSelectionID { choices.onSelect(id) }
                    else { choices.onRequestClose() }
                default: return false
                }
                return true
            }
            guard event.keyCode == 53 else { return false }
            closeOverlay(animated: true)
            return true
        }, dismiss: { closeOverlay(animated: true) })
    }

    private func stopMonitoring() {
        dismissMonitor.stop()
    }
}

private struct ComposerSubmitButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(SolidWindowPalette.actionForeground(scheme).opacity(isEnabled ? 1 : 0.85))
            // Fade only the fill so the arrow keeps its contrast when disabled.
            .background(SolidWindowPalette.actionFill(scheme).opacity(isEnabled ? 1 : 0.35), in: .circle)
            .glassHoverFeedback(in: Circle())
    }
}
