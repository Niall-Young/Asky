import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

@MainActor @Observable
final class ComposerCompactState {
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

enum ComposerMorphMotion {
    static func animation(isCompact: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.14) }
        return isCompact
            ? .spring(response: 0.25, dampingFraction: 0.64)
            : .spring(response: 0.24, dampingFraction: 0.60)
    }

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)
    }

    static func effortAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.2)
    }

    static func heightAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.90)
    }

    static func expandSettleDelay(reduceMotion: Bool) -> Duration {
        reduceMotion ? .milliseconds(160) : .milliseconds(320)
    }
}

private struct ComposerFrame {
    let height: CGFloat
    let editorHeight: CGFloat
    let insets: EdgeInsets
}

// Use a single animated layout for the glass shell and its editor. A second
// animation can move the editor past the shell's top clip on the first newline.
private struct ComposerReflow<Content: View>: View, Animatable {
    let toolbarChanged: Bool
    nonisolated var progress: CGFloat
    nonisolated var editorHeight: CGFloat
    nonisolated var trailingWidth: CGFloat
    nonisolated var cardsHeight: CGFloat
    @ViewBuilder let content: (ComposerFrame) -> Content
    @Environment(\.displayScale) private var displayScale

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(progress, editorHeight), .init(trailingWidth, cardsHeight)) }
        set {
            (progress, editorHeight) = (newValue.first.first, newValue.first.second)
            (trailingWidth, cardsHeight) = (newValue.second.first, newValue.second.second)
        }
    }

    // Round once before AppKit tiles the scroll view. Independent rounding of
    // its edges can cross the 200 pt overflow threshold twice.
    private func aligned(_ value: CGFloat) -> CGFloat { (value * displayScale).rounded() / displayScale }

    var body: some View {
        let inset = AgentLayout.composerToolbarInset
        // Lift the editor clear of the toolbar before widening it.
        let liftEnd: CGFloat = 0.2
        let lift = toolbarChanged ? min(1, max(0, progress / liftEnd)) : progress
        let spread = toolbarChanged ? min(1, max(0, (progress - liftEnd) / (1 - liftEnd))) : progress
        let leading = inset + AgentLayout.composerButtonSize
        let trailing = inset + trailingWidth
        let expanded = AgentLayout.multilineComposerHorizontalPadding
        let top = aligned(inset + (AgentLayout.multilineComposerTopPadding - inset) * lift)
        let bottom = aligned(inset + (AgentLayout.multilineComposerEditorBottomPadding - inset) * lift)
        let height = aligned(editorHeight)
        content(ComposerFrame(height: top + height + bottom + aligned(cardsHeight), editorHeight: height,
                      insets: EdgeInsets(top: 0, leading: leading + (expanded - leading) * spread,
                                         bottom: bottom, trailing: trailing + (expanded - trailing) * spread)))
    }
}

struct Composer: View {
    let model: any AgentWindowState
    @Binding var showingReasoningMenu: Bool
    let compactState: ComposerCompactState
    @State private var importing = false
    @State private var pendingImportTask: Task<Void, Never>?
    @State private var editorHeight: CGFloat = AgentLayout.multilineComposerMinEditorHeight
    @State private var editorFocused = false
    @State private var hasMarkedText = false
    @State private var composerWidth: CGFloat = DSAISizing.composerWidth
    @State private var trailingControlsWidth: CGFloat = AgentLayout.composerButtonSize
    @State private var singleLineTextWidth: CGFloat = 0
    @State private var hasNewline = false
    @State private var isMultiline = false
    @State private var toolbarReflow = false
    @State private var cachedQuotes: [MessageQuote] = []
    @State private var quoteDismissTask: Task<Void, Never>?
    @State private var mentionSelectionIndex = 0
    @State private var mentionScrollRevision = 0
    @State private var dismissedMentionQuery: String?
    private var capabilityEditor: ComposerCapabilityEditor { model.composerCapabilityEditor }
    @State private var editorSelection = NSRange(location: 0, length: 0)
    @State private var explicitMentionStart: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var hasQueuedFollowUps: Bool { !model.queuedFollowUps.isEmpty }
    private var hasLiveQuotes: Bool { !model.quotes.isEmpty }
    private var hasCapabilityTags: Bool { !model.capabilityTags.isEmpty }
    private var hasMediaCards: Bool { !model.attachments.isEmpty || !model.pastedTexts.isEmpty }
    private var hasCards: Bool { hasQueuedFollowUps || hasLiveQuotes || hasMediaCards }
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
        return (model.runtime?.availableCapabilityOptions ?? []).filter { $0.matches(query: match.query) }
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
            mediaCount: model.attachments.count + model.pastedTexts.count,
            queuedFollowUpCount: model.queuedFollowUps.count
        )
    }

    private var composerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AgentLayout.composerCornerRadius, style: .circular)
    }

    @Environment(\.dsGlassOverride) private var glassOverride
    private var useNativeLiquidGlass: Bool {
        SurfaceCompatibility.usesNativeGlassControl(
            glassOverride: glassOverride, reduceTransparency: reduceTransparency, contrast: contrast
        )
    }

    var body: some View {
        ComposerReflow(toolbarChanged: toolbarReflow, progress: isExpandedLayout ? 1 : 0,
                       editorHeight: activeEditorHeight, trailingWidth: trailingControlsWidth,
                       cardsHeight: cardsExtraHeight) { frame in
            glassShell(frame)
        }
            .background {
                if let voice = model.runtime?.voice, voice.inWindow {
                    ComposerVoiceGlowOverlay(controller: voice, shape: composerShape)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: model.runtime?.voice.inWindow == true) { _, active in
                if active { compactState.expand() }
            }
            .overlay(alignment: .topLeading) {
                let options = filteredMentionOptions
                if !options.isEmpty {
                    let menuHeight = ComposerCapabilityMentionMenu.height(for: options.count)
                    ComposerCapabilityMentionMenu(
                        options: options,
                        selectedIndex: $mentionSelectionIndex,
                        scrollRevision: mentionScrollRevision,
                        onSelect: selectCapabilityOption
                    )
                    .offset(y: -menuHeight - 8)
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
            .animation(ComposerMorphMotion.effortAnimation(reduceMotion: reduceMotion), value: trailingControlsWidth)
            .animation(ComposerMorphMotion.animation(reduceMotion: reduceMotion), value: isExpandedLayout)
            .animation(ComposerMorphMotion.heightAnimation(reduceMotion: reduceMotion), value: activeEditorHeight)
            .animation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion), value: cardsExtraHeight)
            .onAppear {
                cachedQuotes = model.quotes
                compactState.canCollapse = !hasMarkedText && !hasCards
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
            .onChange(of: model.queuedFollowUps) { _, _ in
                updateMultilineState()
            }
            .background {
                if model.isRunning && (model.canSend || hasQueuedFollowUps) {
                    Button("") {
                        compactState.expand()
                        model.runtime?.steerFromShortcut()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .hidden()
                    .accessibilityHidden(true)
                }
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
                case .success(let urls): urls.forEach { model.runtime?.attach(fileURL: $0) }
                case .failure(let error): model.runtime?.reportAttachmentError(error)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard model.runtime != nil else { return false }
                if !urls.isEmpty { compactState.expand() }
                urls.forEach { model.runtime?.attach(fileURL: $0) }
                return !urls.isEmpty
            }
    }

    @ViewBuilder
    private func glassShell(_ frame: ComposerFrame) -> some View {
        if #available(macOS 26, *), useNativeLiquidGlass {
            GlassEffectContainer {
                // Keep one live Liquid Glass surface alive as its bounds morph smoothly
                // between the collapsed bar, single-line bar, and multi-line / card-carrying composer.
                composerShape
                    .fill(.clear)
                    .frame(height: frame.height, alignment: .bottom)
                    .glassEffect(.regular, in: composerShape)
                    .overlay(alignment: .bottom) {
                        composerForeground(frame)
                            .frame(height: frame.height, alignment: .bottom)
                            .clipShape(composerShape)
                    }
                    .glassEffect(.identity)
            }
        } else {
            composerForeground(frame)
                .frame(height: frame.height, alignment: .bottom)
                .clipShape(composerShape)
                .nativeGlassBackground(in: composerShape)
        }
    }

    private func composerForeground(_ frame: ComposerFrame) -> some View {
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
                    if hasQueuedFollowUps {
                        ComposerQueuedFollowUpBanner(
                            items: model.queuedFollowUps,
                            isRunning: model.isRunning,
                            onEdit: { id in
                                compactState.expand()
                                model.runtime?.editQueuedFollowUp(id)
                                editorFocused = true
                            },
                            onSteer: { id in
                                compactState.expand()
                                model.runtime?.steerQueuedFollowUp(id)
                            },
                            onRemove: { id in
                                withAnimation(ComposerCardMotion.heightAnimation(reduceMotion: reduceMotion)) {
                                    model.runtime?.removeQueuedFollowUp(id)
                                }
                            }
                        )
                        .padding(.bottom, (hasLiveQuotes || hasMediaCards) ? ComposerCardMetrics.sectionSpacing : 0)
                        .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.98, anchor: .top)))
                    }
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
                            linkedSources: model.runtime?.linkedAttachmentSources ?? [:],
                            onPreviewImage: { id in
                                (capabilityEditor.editor?.window as? AgentWindow)?.previewImage(id)
                            },
                            hover: model.attachmentHover,
                            onRemoveAttachment: { model.removeAttachment($0) },
                            onRemovePastedText: { model.removePastedText($0) },
                            onExpandPastedText: { model.expandPastedTextToDraft($0) }
                        )
                        .padding(.horizontal, ComposerCardMetrics.mediaTrayExtraInset)
                        .padding(.top, hasQueuedFollowUps || hasLiveQuotes ? 0 : ComposerCardMetrics.mediaTrayExtraInset)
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
                onCapabilityTagsChanged: { model.capabilityTags = $0 },
                pendingTextInsertions: model.pendingTextInsertions,
                consumeTextInsertions: { model.consumeTextInsertions($0) },
                onTextChanged: { if model.draft != $0 { model.syncDraftText($0) } },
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
                    return model.runtime?.pasteAttachments(from: pasteboard) ?? false
                },
                pasteLongText: {
                    let collapsed = model.collapsePastedTextIfNeeded($0)
                    if collapsed { compactState.expand() }
                    return collapsed
                },
                submit: submitDraft,
                shortcuts: model.shortcutPreferences
            )
            .frame(height: frame.editorHeight)
            .padding(frame.insets)

            HStack(spacing: DSSpacing.accessoryGap) {
                SettingsMoreMenu(items: composerAddMenuItems,
                                 triggerIcon: Image(nsImage: MingCute.image("plus", size: DSSizing.glyph, canvas: AgentLayout.composerButtonSize)),
                                 triggerIdentifier: "composer-add-menu", menuRows: AgentMenuLayout.rows,
                                 roundedTrigger: (AgentLayout.composerButtonSize, AgentLayout.composerButtonRadius))
                .actionArrowCursor()
                .accessibilityLabel(NSLocalizedString("添加", comment: ""))

                Spacer(minLength: 0)

                HStack(spacing: DSSpacing.accessoryGap) {
                    ReasoningEffortPicker(
                        model: model,
                        showing: $showingReasoningMenu
                    )

                    ComposerTrailingActionCluster(model: model, hasMarkedText: hasMarkedText,
                                                  toggle: {
                                                      compactState.expand()
                                                      model.runtime?.toggleWindowVoiceInput()
                                                  }, submit: submitDraft)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > 0, abs(trailingControlsWidth - width) > 0.5 {
                        trailingControlsWidth = width
                        updateMultilineState(toolbarChanged: true)
                    }
                }
            }
            .padding(.horizontal, AgentLayout.composerToolbarInset)
            .padding(.bottom, AgentLayout.composerToolbarInset)
        }
    }

    private var composerAddMenuItems: [SettingsMoreMenuItem] {
        var items: [SettingsMoreMenuItem] = [
            .action(NSLocalizedString("上传文件", comment: ""), icon: "attachment", triggerFileImport),
            .action(NSLocalizedString("选择功能", comment: ""), icon: "at", insertCapabilityMention),
        ]
        if model.runtime?.isScreenshotEnabled == true, let targetApp = model.runtime?.linkableExternalApp {
            let appName = targetApp.localizedName ?? L10n.text("应用窗口")
            let appIcon: LauncherActionIcon? = targetApp.icon.map { .appImage($0, drawingSize: 22) }
            items.insert(
                .action(L10n.format("链接 %@", appName), actionIcon: appIcon) {
                    compactState.expand()
                    model.runtime?.linkExternalAppWindow(targetApp)
                },
                at: 0
            )
        }
        return items
    }

    private func updateMultilineState(toolbarChanged: Bool = false) {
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
            toolbarReflow = toolbarChanged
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
        guard capabilityEditor.accept(option.makeTag(), explicitStart: explicitMentionStart) else { return }
        explicitMentionStart = nil
        dismissedMentionQuery = nil
        mentionSelectionIndex = 0
        editorFocused = true
    }

    private func handleMentionKeyEvent(_ event: NSEvent) -> Bool {
        let options = filteredMentionOptions
        guard !options.isEmpty else { return false }
        switch event.keyCode {
        case 125, 126: // Down, Up
            let step = event.keyCode == 125 ? 1 : -1
            let next = min(max(mentionSelectionIndex + step, 0), options.count - 1)
            // Consume repeats at either edge without scrolling or moving the text caret.
            guard next != mentionSelectionIndex else { return true }
            mentionSelectionIndex = next
            mentionScrollRevision &+= 1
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
        guard model.runtime != nil, !importing, pendingImportTask == nil else { return }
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
        guard !capabilityEditor.isComposing, model.pendingTextInsertions.isEmpty else { return }
        compactState.expand()
        if let voice = model.runtime?.voice, voice.inWindow {
            voice.finish(send: true, explicit: true)
            return
        }
        model.send()
        if model.isComposerEmpty {
            singleLineTextWidth = 0
            hasNewline = false
            editorHeight = AgentLayout.multilineComposerMinEditorHeight
            toolbarReflow = false
            isMultiline = false
        }
    }
}

/// PlainButtonStyle dims/flashes its label while pressed on macOS; show unified hover fill
/// and centralized press-down scale without dimming or recoloring on click.
struct ComposerTriggerButtonStyle: ButtonStyle {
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
            .buttonPressScale(configuration.isPressed)
    }
}

struct ComposerSubmitButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = Circle()
        configuration.label
            .contentShape(shape)
            .foregroundStyle(SolidWindowPalette.actionForeground(scheme).opacity(isEnabled ? 1 : 0.85))
            // Fade only the fill so the arrow keeps its contrast when disabled.
            .background(SolidWindowPalette.actionFill(scheme).opacity(isEnabled ? 1 : DSColor.AI.disabledSend), in: shape)
            .glassHoverFeedback(in: shape)
            .buttonPressScale(configuration.isPressed)
    }
}
