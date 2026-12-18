import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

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
