import AppKit
import SwiftUI
import Theme

enum ChatBubblePopoverTarget: Hashable {
    case emojiPicker(messageID: String)
    case assistantMore(messageID: String)
    case userMore(messageID: String)

    var messageID: String {
        switch self {
        case .emojiPicker(let id), .assistantMore(let id), .userMore(let id): id
        }
    }

    var isMoreMenu: Bool {
        switch self {
        case .assistantMore, .userMore: true
        case .emojiPicker: false
        }
    }
}

enum ChatBubblePopoverPayload {
    case emojiPicker(selectedEmoji: String?, accentColor: Color, onSelect: (String) -> Void)
    case assistantMore(timestamp: Date?, onCopy: () -> Void, onCopyFullTurn: (() -> Void)? = nil, onShare: () -> Void)
    case userMore(timestamp: Date?, canDelete: Bool, onReply: () -> Void, onDelete: () -> Void)

    var moreMenuHeight: CGFloat {
        moreMenuHeight(extraAssistantRows: 0)
    }

    func moreMenuHeight(extraAssistantRows: Int) -> CGFloat {
        switch self {
        case .assistantMore(let timestamp, _, let copyFullTurn, _):
            ChatBubbleMoreMenuLayout.menuHeight(
                hasTimestamp: timestamp != nil,
                rowCount: (copyFullTurn == nil ? 2 : 3) + max(0, extraAssistantRows)
            )
        case .userMore(let timestamp, _, _, _):
            ChatBubbleMoreMenuLayout.menuHeight(hasTimestamp: timestamp != nil, rowCount: 2)
        case .emojiPicker: 0
        }
    }
}

@MainActor @Observable
final class ChatBubblePopoverController {
    private(set) var target: ChatBubblePopoverTarget?
    private(set) var anchorRect: CGRect?
    @ObservationIgnored private(set) var payload: ChatBubblePopoverPayload?
    /// Tracks a morphing "more" menu while mounted (including its close contraction)
    /// so the underlying trigger stays hidden until teardown completes.
    private(set) var mountedMoreTarget: ChatBubblePopoverTarget?

    func toggle(_ target: ChatBubblePopoverTarget, anchor: CGRect, payload: ChatBubblePopoverPayload) {
        if self.target == target {
            dismiss()
        } else {
            self.payload = payload
            self.anchorRect = anchor
            self.target = target
        }
    }

    func dismiss() {
        target = nil
        anchorRect = nil
        payload = nil
    }

    func setMorphOverlayMounted(_ target: ChatBubblePopoverTarget?) {
        mountedMoreTarget = target
    }

    func isActive(_ target: ChatBubblePopoverTarget) -> Bool {
        self.target == target
    }

    func isMorphOverlayMounted(_ target: ChatBubblePopoverTarget) -> Bool {
        mountedMoreTarget == target
    }

    func isActive(for messageID: String) -> Bool {
        target?.messageID == messageID || mountedMoreTarget?.messageID == messageID
    }
}

/// Captures a trigger button's AppKit view so its exact window-space frame can be resolved
/// at click time without relying on SwiftUI preferences crossing an NSScrollView boundary.
@MainActor
final class ChatBubbleAnchorBox {
    weak var view: NSView?

    func swiftUIFrameInWindow() -> CGRect? {
        guard let view, let window = view.window, let content = window.contentView else { return nil }
        let rect = view.convert(view.bounds, to: nil)
        let height = content.bounds.height
        return CGRect(
            x: rect.minX,
            y: height - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

struct ChatBubbleAnchorReader: NSViewRepresentable {
    let box: ChatBubbleAnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = PassiveAnchorView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        box.view = view
    }

    private final class PassiveAnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct ChatBubblePopoverPresentation: ViewModifier {
    var controller: ChatBubblePopoverController
    var headerHeight: CGFloat
    var model: AgentModel? = nil
    @State private var dismissMonitor = LocalPopoverDismissMonitor()
    @State private var menuView = AppDialogWeakViewBox()
    @State private var expandedPanelView = AppDialogWeakViewBox()
    @State private var measuredSize: CGSize = .zero
    @State private var emojiPickerExpanded = false
    @State private var morphTarget: ChatBubblePopoverTarget?
    @State private var morphAnchor: CGRect?
    @State private var morphPayload: ChatBubblePopoverPayload?
    @State private var isMorphExpanded = false
    @State private var isMorphClosing = false
    @State private var morphSessionID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return SurfaceCompatibility.supportsLiquidGlass && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isMorphExpanded ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    private var isEmojiTargetActive: Bool {
        if case .emojiPicker = controller.target { return true }
        return false
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        AnchoredOverlayLayout {
                            if let target = controller.target,
                               !target.isMoreMenu,
                               let payload = controller.payload,
                               let trigger = controller.anchorRect {
                                let menuSize = effectiveSize(for: target)
                                let placement = menuPlacement(
                                    for: target,
                                    trigger: trigger,
                                    menuSize: menuSize,
                                    container: geometry.size
                                )
                                let anchorPoint = AnchoredPopoverMotion.anchor(
                                    for: trigger,
                                    menuOrigin: placement.origin,
                                    menuSize: menuSize,
                                    placedAbove: placement.placedAbove
                                )

                                if case .emojiPicker(let selectedEmoji, let accentColor, let onSelect) = payload,
                                   emojiPickerExpanded {
                                    let panelLayout = expandedEmojiPanelLayout(
                                        quickBarOrigin: placement.origin,
                                        quickBarSize: menuSize,
                                        container: geometry.size
                                    )
                                    let panelAnchor = AnchoredPopoverMotion.anchor(
                                        for: CGRect(origin: placement.origin, size: menuSize),
                                        menuOrigin: panelLayout.origin,
                                        menuSize: panelLayout.size,
                                        placedAbove: panelLayout.placedAbove
                                    )
                                    ChatEmojiFullPickerView(
                                        selectedEmoji: selectedEmoji,
                                        accentColor: accentColor,
                                        panelHeight: panelLayout.size.height,
                                        onSelect: { emoji in
                                            controller.dismiss()
                                            onSelect(emoji)
                                        }
                                    )
                                    .nativeGlassBackground(in: RoundedRectangle(cornerRadius: 18))
                                    .legacyFloatingShadow()
                                    .background(AppDialogViewReader(box: expandedPanelView).allowsHitTesting(false))
                                    .fixedSize()
                                    .anchoredOverlayOrigin(panelLayout.origin)
                                    .transition(
                                        AnchoredPopoverMotion.transition(
                                            anchor: panelAnchor,
                                            placedAbove: panelLayout.placedAbove,
                                            reduceMotion: reduceMotion
                                        )
                                    )
                                    .zIndex(1)
                                }

                                popoverContent(for: payload)
                                    .background(AppDialogViewReader(box: menuView).allowsHitTesting(false))
                                    .fixedSize()
                                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measuredSize = $0 }
                                    .anchoredOverlayOrigin(placement.origin)
                                    .transition(
                                        AnchoredPopoverMotion.transition(
                                            anchor: anchorPoint,
                                            placedAbove: placement.placedAbove,
                                            reduceMotion: reduceMotion
                                        )
                                    )
                                    .id(target)
                                    .zIndex(2)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                        .animation(
                            AnchoredPopoverMotion.animation(
                                isPresented: isEmojiTargetActive,
                                reduceMotion: reduceMotion
                            ),
                            value: isEmojiTargetActive
                        )
                        .animation(
                            AnchoredPopoverMotion.animation(
                                isPresented: emojiPickerExpanded,
                                reduceMotion: reduceMotion
                            ),
                            value: emojiPickerExpanded
                        )

                        if let target = morphTarget,
                           let payload = morphPayload,
                           let trigger = morphAnchor {
                            morphingMoreMenuOverlay(
                                target: target,
                                payload: payload,
                                trigger: trigger,
                                containerSize: geometry.size
                            )
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                }
                .allowsHitTesting(isEmojiTargetActive || (morphTarget != nil && !isMorphClosing))
            }
            .onChange(of: controller.target) { _, newTarget in
                measuredSize = .zero
                emojiPickerExpanded = false
                if let newTarget {
                    if newTarget.isMoreMenu,
                       let anchor = controller.anchorRect,
                       let payload = controller.payload {
                        openMorphMenu(target: newTarget, anchor: anchor, payload: payload)
                    } else {
                        teardownMorphMenuImmediately()
                        startEmojiMonitoring()
                    }
                } else {
                    if morphTarget != nil {
                        dismissMorphMenu(animated: true)
                    } else {
                        stopMonitoring()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                guard !ScreenshotSelectionOverlaySession.isOverlayVisible else { return }
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    dismissImmediately()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    dismissImmediately()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { event in
                if let owner = menuView.view?.window, event.object as? NSWindow === owner {
                    dismissImmediately()
                }
            }
            .onDisappear {
                dismissImmediately()
            }
    }

    @ViewBuilder
    private func morphingMoreMenuOverlay(
        target: ChatBubblePopoverTarget,
        payload: ChatBubblePopoverPayload,
        trigger: CGRect,
        containerSize: CGSize
    ) -> some View {
        let placement = morphMoreMenuPlacement(
            for: target,
            payload: payload,
            trigger: trigger,
            containerSize: containerSize
        )
        let targetWidth = isMorphExpanded ? placement.menuRect.width : trigger.width
        let targetHeight = isMorphExpanded ? placement.menuRect.height : trigger.height
        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)

        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    // Keep a single live Liquid Glass surface whose bounds morph smoothly
                    // between the circular trigger and the rounded menu.
                    shape
                        .fill(.clear)
                        .frame(width: targetWidth, height: targetHeight)
                        .glassEffect(.regular, in: shape)
                        .overlay(alignment: placement.alignment) {
                            ZStack(alignment: placement.alignment) {
                                if isMorphExpanded {
                                    morphMoreMenuContent(for: target, payload: payload, size: placement.menuRect.size)
                                        .transition(.opacity)
                                } else {
                                    collapsedMoreTrigger(size: trigger.size)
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
                    if isMorphExpanded {
                        morphMoreMenuContent(for: target, payload: payload, size: placement.menuRect.size)
                            .transition(.opacity)
                    } else {
                        collapsedMoreTrigger(size: trigger.size)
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
        .animation(morphAnimation, value: isMorphExpanded)
    }

    private func collapsedMoreTrigger(size: CGSize) -> some View {
        Image(mingCute: "ellipsis.vertical", size: AgentMenuLayout.iconSize)
            .rotationEffect(.degrees(90))
            .foregroundStyle(ThemeColor("iconSubtlest"))
            .frame(width: size.width, height: size.height)
    }

    private func extraAssistantRowCount(for target: ChatBubblePopoverTarget) -> Int {
        guard case .assistantMore(let messageID) = target,
              let model,
              AgentWorkflowActions.canRunWorkflowActions(forMessageID: messageID, in: model) else {
            return 0
        }
        return 2
    }

    @ViewBuilder
    private func morphMoreMenuContent(
        for target: ChatBubblePopoverTarget,
        payload: ChatBubblePopoverPayload,
        size: CGSize
    ) -> some View {
        switch payload {
        case .assistantMore(let timestamp, let onCopy, let onCopyFullTurn, let onShare):
            let messageID = target.messageID
            let showsWorkflowActions = extraAssistantRowCount(for: target) > 0
            ChatBubbleMoreMenuView(timestamp: timestamp) {
                ChatBubbleMoreRow(title: NSLocalizedString("复制", comment: "")) {
                    dismissMorphMenu(animated: true)
                    onCopy()
                } icon: {
                    Image("ChatCopy").resizable().scaledToFit()
                        .frame(width: AgentMenuLayout.iconSize, height: AgentMenuLayout.iconSize)
                }
                .accessibilityIdentifier("bubble-more-copy")

                if let onCopyFullTurn {
                    ChatBubbleMoreRow(title: NSLocalizedString("复制整轮回复", comment: "")) {
                        dismissMorphMenu(animated: true)
                        onCopyFullTurn()
                    } icon: {
                        Image(mingCute: "copy", size: AgentMenuLayout.iconSize)
                    }
                    .accessibilityIdentifier("bubble-more-copy-turn")
                }

                ChatBubbleMoreRow(title: NSLocalizedString("分享", comment: "")) {
                    dismissMorphMenu(animated: true)
                    onShare()
                } icon: {
                    Image("ChatShare").resizable().scaledToFit()
                        .frame(width: AgentMenuLayout.iconSize, height: AgentMenuLayout.iconSize)
                }
                .accessibilityIdentifier("bubble-more-share")

                if showsWorkflowActions, let model {
                    ChatBubbleMoreRow(title: NSLocalizedString("保存为技能", comment: "")) {
                        dismissMorphMenu(animated: true)
                        DispatchQueue.main.async {
                            AgentWorkflowActions.saveAsSkill(messageID: messageID, in: model)
                        }
                    } icon: {
                        Image(mingCute: "book", size: AgentMenuLayout.iconSize)
                    }
                    .accessibilityIdentifier("bubble-more-save-skill")

                    ChatBubbleMoreRow(title: NSLocalizedString("移交编程助手", comment: "")) {
                        dismissMorphMenu(animated: true)
                        DispatchQueue.main.async {
                            AgentWorkflowActions.handoffToCodingAssistant(messageID: messageID, in: model)
                        }
                    } icon: {
                        Image(mingCute: "terminal", size: AgentMenuLayout.iconSize)
                    }
                    .accessibilityIdentifier("bubble-more-handoff-coding")
                }
            }
            .frame(width: size.width, height: size.height)
        case .userMore(let timestamp, let canDelete, let onReply, let onDelete):
            ChatBubbleMoreMenuView(timestamp: timestamp) {
                ChatBubbleMoreRow(title: NSLocalizedString("回复", comment: "")) {
                    dismissMorphMenu(animated: true)
                    onReply()
                } icon: {
                    Image(mingCute: "share_forward", size: AgentMenuLayout.iconSize)
                }
                .accessibilityIdentifier("bubble-more-reply")

                ChatBubbleMoreRow(title: NSLocalizedString("删除", comment: ""), destructive: true, disabled: !canDelete) {
                    dismissMorphMenu(animated: true)
                    onDelete()
                } icon: {
                    Image(mingCute: "trash", size: AgentMenuLayout.iconSize)
                }
                .accessibilityIdentifier("bubble-more-delete")
            }
            .frame(width: size.width, height: size.height)
        case .emojiPicker:
            EmptyView()
        }
    }

    @ViewBuilder
    private func popoverContent(for payload: ChatBubblePopoverPayload) -> some View {
        switch payload {
        case .emojiPicker(let selectedEmoji, let accentColor, let onSelect):
            ChatEmojiReactionPickerView(
                selectedEmoji: selectedEmoji,
                accentColor: accentColor,
                isExpanded: emojiPickerExpanded,
                onSelect: { emoji in
                    controller.dismiss()
                    onSelect(emoji)
                },
                onToggleExpand: {
                    if reduceMotion {
                        emojiPickerExpanded.toggle()
                    } else {
                        let opening = !emojiPickerExpanded
                        withAnimation(AnchoredPopoverMotion.animation(isPresented: opening, reduceMotion: false)) {
                            emojiPickerExpanded.toggle()
                        }
                    }
                }
            )
            .nativeGlassBackground(in: Capsule())
            .legacyFloatingShadow()
        case .assistantMore, .userMore:
            EmptyView()
        }
    }

    private func effectiveSize(for target: ChatBubblePopoverTarget) -> CGSize {
        if measuredSize.width > 0, measuredSize.height > 0 { return measuredSize }
        switch target {
        case .emojiPicker:
            return CGSize(width: 244, height: 40)
        case .assistantMore, .userMore:
            return CGSize(width: AgentMenuLayout.width, height: controller.payload?.moreMenuHeight ?? 0)
        }
    }

    private func morphMoreMenuPlacement(
        for target: ChatBubblePopoverTarget,
        payload: ChatBubblePopoverPayload,
        trigger: CGRect,
        containerSize: CGSize
    ) -> (menuRect: CGRect, alignment: Alignment) {
        let margin = SettingsChoiceLayout.edgeMargin
        let menuWidth = max(AgentMenuLayout.width, trigger.width)
        let extraRows = extraAssistantRowCount(for: target)
        let menuHeight = max(trigger.height, payload.moreMenuHeight(extraAssistantRows: extraRows))

        let horizontal: HorizontalAlignment
        let originX: CGFloat
        if case .assistantMore = target {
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
        } else {
            if trigger.minX + menuWidth <= containerSize.width - margin {
                horizontal = .leading
                originX = trigger.minX
            } else if trigger.maxX - menuWidth >= margin {
                horizontal = .trailing
                originX = trigger.maxX - menuWidth
            } else {
                horizontal = .leading
                originX = max(margin, min(containerSize.width - margin - menuWidth, trigger.minX))
            }
        }

        let topLimit = max(margin, headerHeight + 4)
        let bottomLimit = containerSize.height - margin
        let spaceBelow = max(trigger.height, bottomLimit - trigger.minY)
        let spaceAbove = max(trigger.height, trigger.maxY - topLimit)
        let expandsUpward = !(menuHeight <= spaceBelow || spaceBelow >= spaceAbove)
        let vertical: VerticalAlignment = expandsUpward ? .bottom : .top
        let rawOriginY = expandsUpward ? (trigger.maxY - menuHeight) : trigger.minY
        let originY = max(topLimit, min(bottomLimit - menuHeight, rawOriginY))

        return (
            menuRect: CGRect(x: round(originX), y: round(originY), width: ceil(menuWidth), height: ceil(menuHeight)),
            alignment: Alignment(horizontal: horizontal, vertical: vertical)
        )
    }

    private func openMorphMenu(target: ChatBubblePopoverTarget, anchor: CGRect, payload: ChatBubblePopoverPayload) {
        let nextID = UUID()
        morphSessionID = nextID
        isMorphClosing = false
        isMorphExpanded = false
        morphTarget = target
        morphAnchor = anchor
        morphPayload = payload
        controller.setMorphOverlayMounted(target)
        startMorphMonitoring()

        if reduceMotion {
            isMorphExpanded = true
        } else {
            // Wait one display frame so Core Animation commits the collapsed glass
            // circle before GlassEffectContainer morphs it into the menu.
            DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.openFrameDelay) {
                guard morphSessionID == nextID, !isMorphClosing, morphTarget == target else { return }
                withAnimation(SettingsChoiceLayout.openAnimation) {
                    isMorphExpanded = true
                }
            }
        }
    }

    private func dismissMorphMenu(animated: Bool) {
        stopMonitoring()
        if controller.target != nil {
            controller.dismiss()
        }
        guard morphTarget != nil else { return }

        let shouldAnimate = animated && !reduceMotion
        if !shouldAnimate {
            teardownMorphMenuImmediately()
            return
        }
        guard !isMorphClosing else { return }

        let closingID = morphSessionID
        isMorphClosing = true
        withAnimation(SettingsChoiceLayout.closeAnimation) {
            isMorphExpanded = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SettingsChoiceLayout.closeTeardownDelay) {
            guard morphSessionID == closingID, isMorphClosing else { return }
            isMorphClosing = false
            morphTarget = nil
            morphAnchor = nil
            morphPayload = nil
            controller.setMorphOverlayMounted(nil)
        }
    }

    private func teardownMorphMenuImmediately() {
        morphSessionID = UUID()
        isMorphExpanded = false
        isMorphClosing = false
        morphTarget = nil
        morphAnchor = nil
        morphPayload = nil
        controller.setMorphOverlayMounted(nil)
    }

    private func dismissImmediately() {
        stopMonitoring()
        if controller.target != nil {
            controller.dismiss()
        }
        teardownMorphMenuImmediately()
    }

    private struct ExpandedEmojiPanelLayout {
        let origin: CGPoint
        let size: CGSize
        let placedAbove: Bool
    }

    private func expandedEmojiPanelLayout(
        quickBarOrigin: CGPoint,
        quickBarSize: CGSize,
        container: CGSize
    ) -> ExpandedEmojiPanelLayout {
        let edgeMargin: CGFloat = 12
        let topLimit = headerHeight + 4
        let bottomLimit = container.height - edgeMargin
        let gap: CGFloat = 8
        let width = min(ChatEmojiFullPickerLayout.width, max(240, container.width - edgeMargin * 2))
        let preferredHeight = ChatEmojiFullPickerLayout.preferredHeight

        let spaceAbove = max(0, quickBarOrigin.y - gap - topLimit)
        let spaceBelow = max(0, bottomLimit - (quickBarOrigin.y + quickBarSize.height + gap))

        let placedAbove: Bool
        let height: CGFloat
        let y: CGFloat
        if spaceAbove >= preferredHeight {
            placedAbove = true
            height = preferredHeight
            y = quickBarOrigin.y - gap - height
        } else if spaceBelow >= preferredHeight {
            placedAbove = false
            height = preferredHeight
            y = quickBarOrigin.y + quickBarSize.height + gap
        } else if spaceAbove >= spaceBelow {
            placedAbove = true
            height = max(180, spaceAbove)
            y = max(topLimit, quickBarOrigin.y - gap - height)
        } else {
            placedAbove = false
            height = max(180, spaceBelow)
            y = min(quickBarOrigin.y + quickBarSize.height + gap, max(topLimit, bottomLimit - height))
        }

        let preferredX = quickBarOrigin.x + quickBarSize.width / 2 - width / 2
        let x = min(max(edgeMargin, preferredX), max(edgeMargin, container.width - edgeMargin - width))
        return ExpandedEmojiPanelLayout(
            origin: CGPoint(x: x, y: y),
            size: CGSize(width: width, height: height),
            placedAbove: placedAbove
        )
    }

    private struct BubbleMenuPlacement {
        let origin: CGPoint
        let placedAbove: Bool
    }

    private func menuPlacement(for target: ChatBubblePopoverTarget, trigger: CGRect, menuSize: CGSize, container: CGSize) -> BubbleMenuPlacement {
        let edgeMargin: CGFloat = 12
        let topLimit = headerHeight + 4
        let bottomLimit = container.height - edgeMargin
        let gap: CGFloat = 6

        let x: CGFloat
        let y: CGFloat
        let placedAbove: Bool
        switch target {
        case .emojiPicker:
            let preferredX = trigger.midX - menuSize.width / 2
            x = min(max(edgeMargin, preferredX), max(edgeMargin, container.width - edgeMargin - menuSize.width))
            let aboveY = trigger.minY - gap - menuSize.height
            let belowY = trigger.maxY + gap
            if aboveY >= topLimit {
                y = aboveY
                placedAbove = true
            } else if belowY + menuSize.height <= bottomLimit {
                y = belowY
                placedAbove = false
            } else {
                y = min(max(topLimit, aboveY), max(topLimit, bottomLimit - menuSize.height))
                placedAbove = true
            }
        case .assistantMore, .userMore:
            let preferredX: CGFloat
            if case .assistantMore = target {
                preferredX = trigger.maxX - menuSize.width
            } else {
                preferredX = trigger.minX
            }
            x = min(max(edgeMargin, preferredX), max(edgeMargin, container.width - edgeMargin - menuSize.width))
            let belowY = trigger.maxY + gap
            let aboveY = trigger.minY - gap - menuSize.height
            if belowY + menuSize.height <= bottomLimit {
                y = belowY
                placedAbove = false
            } else if aboveY >= topLimit {
                y = aboveY
                placedAbove = true
            } else {
                y = min(max(topLimit, belowY), max(topLimit, bottomLimit - menuSize.height))
                placedAbove = false
            }
        }
        return BubbleMenuPlacement(origin: CGPoint(x: x, y: y), placedAbove: placedAbove)
    }

    private func startEmojiMonitoring() {
        let box = menuView
        let panelBox = expandedPanelView
        let controller = self.controller
        dismissMonitor.start(
            views: { [box.view, panelBox.view] },
            dismissOnScroll: true,
            dismiss: { controller.dismiss() }
        )
    }

    private func startMorphMonitoring() {
        let box = menuView
        dismissMonitor.start(
            views: { [box.view] },
            dismissOnScroll: true,
            onScrollDismiss: { dismissMorphMenu(animated: false) },
            dismiss: { dismissMorphMenu(animated: true) }
        )
    }

    private func stopMonitoring() {
        dismissMonitor.stop()
    }
}

private struct ChatEmojiReactionPickerView: View {
    let selectedEmoji: String?
    let accentColor: Color
    let isExpanded: Bool
    let onSelect: (String) -> Void
    let onToggleExpand: () -> Void

    private var hasCustomSelectedEmoji: Bool {
        guard let selectedEmoji else { return false }
        return !ChatUserReactionCatalog.quickEmojis.contains(selectedEmoji)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ChatUserReactionCatalog.quickEmojis, id: \.self) { emoji in
                ChatEmojiOptionButton(
                    emoji: emoji,
                    selected: selectedEmoji == emoji,
                    accentColor: accentColor
                ) {
                    onSelect(emoji)
                }
            }

            ChatEmojiExpandButton(
                isExpanded: isExpanded,
                hasCustomSelection: hasCustomSelectedEmoji,
                accentColor: accentColor,
                action: onToggleExpand
            )
        }
        .padding(4)
        .actionArrowCursor()
        .onAppear {
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            ChatEmojiGlyphCache.shared.prewarmCatalog(scale: scale)
        }
        .accessibilityIdentifier("bubble-emoji-picker")
    }
}

private struct ChatEmojiExpandButton: View {
    let isExpanded: Bool
    let hasCustomSelection: Bool
    let accentColor: Color
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stateTint: Color {
        if hasCustomSelection && !isExpanded {
            return accentColor.opacity(hovered ? 0.24 : 0.18)
        }
        if isExpanded {
            return scheme == .dark
                ? .white.opacity(hovered ? 0.16 : 0.10)
                : .black.opacity(hovered ? 0.08 : 0.05)
        }
        return .clear
    }

    var body: some View {
        Button(action: action) {
            Image(mingCute: "plus", size: 14)
                .foregroundStyle(ThemeColor.kText.color(for: scheme).opacity(isExpanded || hovered ? 0.95 : 0.78))
                .frame(width: 28, height: 28)
                .background {
                    Circle().fill(stateTint)
                }
                .overlay {
                    if hasCustomSelection && !isExpanded {
                        Circle()
                            .strokeBorder(accentColor.opacity(0.45), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    Circle()
                        .fill(hovered ? InteractionHighlight.hoverFill(for: scheme) : .clear)
                        .allowsHitTesting(false)
                }
                .nativeGlassBackground(in: Circle(), clear: true)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isExpanded)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .help(isExpanded ? NSLocalizedString("收起全部表情", comment: "") : NSLocalizedString("展开全部表情", comment: ""))
        .accessibilityLabel(isExpanded ? NSLocalizedString("收起全部表情", comment: "") : NSLocalizedString("展开全部表情", comment: ""))
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
        .accessibilityIdentifier("bubble-emoji-expand")
    }
}

private struct ChatEmojiFullPickerView: View {
    let selectedEmoji: String?
    let accentColor: Color
    let panelHeight: CGFloat
    let onSelect: (String) -> Void

    private let initialCategoryID: String
    @State private var scrollState: ChatEmojiPickerScrollState
    @Environment(\.colorScheme) private var scheme

    init(
        selectedEmoji: String?,
        accentColor: Color,
        panelHeight: CGFloat,
        onSelect: @escaping (String) -> Void
    ) {
        self.selectedEmoji = selectedEmoji
        self.accentColor = accentColor
        self.panelHeight = panelHeight
        self.onSelect = onSelect
        let shouldJumpToSelected = selectedEmoji.map { !ChatUserReactionCatalog.quickEmojis.contains($0) } ?? false
        let initialCategory = (shouldJumpToSelected ? selectedEmoji.flatMap(ChatUserReactionCatalog.categoryID(containing:)) : nil)
            ?? ChatUserReactionCatalog.categories.first?.id
            ?? "smileys"
        self.initialCategoryID = initialCategory
        _scrollState = State(initialValue: ChatEmojiPickerScrollState(initialCategoryID: initialCategory))
    }

    var body: some View {
        VStack(spacing: 0) {
            ChatEmojiCategoryTabBar(scrollState: scrollState)

            Rectangle()
                .fill(ThemeColor.kBorder.color(for: scheme))
                .frame(height: 1)

            ChatEmojiGridScrollView(
                selectedEmoji: selectedEmoji,
                accentColor: accentColor,
                initialCategoryID: initialCategoryID,
                scrollState: scrollState,
                onSelect: onSelect
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: ChatEmojiFullPickerLayout.width, height: panelHeight)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .actionArrowCursor()
        .accessibilityIdentifier("bubble-emoji-full-picker")
    }
}

private struct ChatEmojiCategoryTabBar: View {
    let scrollState: ChatEmojiPickerScrollState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: ChatEmojiFullPickerLayout.columnSpacing) {
            ForEach(ChatUserReactionCatalog.categories) { category in
                ChatEmojiCategoryTabButton(
                    category: category,
                    selected: scrollState.activeCategoryID == category.id
                ) {
                    scrollState.selectCategory(category.id, animated: !reduceMotion)
                }
            }
        }
        .padding(.horizontal, ChatEmojiFullPickerLayout.horizontalPadding)
        .frame(height: 44)
    }
}

private struct ChatEmojiCategoryTabButton: View {
    let category: ChatEmojiCategory
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pillFill: Color {
        if selected {
            return scheme == .dark ? .white.opacity(0.18) : .black.opacity(0.09)
        }
        if hovered {
            return InteractionHighlight.hoverFill(for: scheme)
        }
        return .clear
    }

    var body: some View {
        Button(action: action) {
            Text(category.icon)
                .font(.system(size: 16))
                .frame(width: 30, height: 30)
                .background(Circle().fill(pillFill))
                .frame(width: ChatEmojiFullPickerLayout.cellSize, height: 32)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .help(category.title)
        .accessibilityLabel(category.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("bubble-emoji-category-" + category.id)
    }
}

private struct ChatEmojiOptionButton: View {
    let emoji: String
    let selected: Bool
    let accentColor: Color
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(emoji)
                .font(.system(size: 18))
                .frame(width: 32, height: 32)
                .scaleEffect(!reduceMotion && hovered ? 1.16 : 1)
                .background {
                    if selected {
                        Circle()
                            .fill(accentColor.opacity(0.22))
                            .overlay(Circle().strokeBorder(accentColor.opacity(0.45), lineWidth: 1))
                    }
                }
                .overlay {
                    Circle()
                        .fill(hovered ? InteractionHighlight.hoverFill(for: scheme) : .clear)
                        .allowsHitTesting(false)
                }
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .accessibilityLabel(emoji)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("bubble-emoji-option-" + emoji)
    }
}

private struct BubbleTimestampSchedule: TimelineSchedule {
    let timestamp: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(timestamp: timestamp, cursor: startDate, emittedStart: false)
    }

    struct Entries: Sequence, IteratorProtocol {
        let timestamp: Date
        var cursor: Date
        var emittedStart: Bool

        mutating func next() -> Date? {
            if !emittedStart {
                emittedStart = true
                return cursor
            }
            let elapsed = Swift.max(0, cursor.timeIntervalSince(timestamp))
            let nextOffset: TimeInterval
            if elapsed < 60 {
                nextOffset = 60
            } else if elapsed < 3600 {
                nextOffset = floor(elapsed / 60 + 1) * 60
            } else if elapsed < 86400 {
                nextOffset = floor(elapsed / 3600 + 1) * 3600
            } else if elapsed < 3 * 86400 {
                nextOffset = floor(elapsed / 86400 + 1) * 86400
            } else {
                return nil
            }
            let nextDate = timestamp.addingTimeInterval(nextOffset)
            cursor = nextDate
            return nextDate
        }
    }
}

private enum ChatBubbleMoreMenuLayout {
    static let timestampHeight: CGFloat = 28
    static let dividerHeight: CGFloat = 1
    static let dividerVerticalPadding: CGFloat = 3
    static var dividerTotalHeight: CGFloat { dividerHeight + dividerVerticalPadding * 2 }

    static func menuHeight(hasTimestamp: Bool, rowCount: Int) -> CGFloat {
        let rows = CGFloat(rowCount)
        let rowsHeight = rows * AgentMenuLayout.rowHeight + max(0, rows - 1) * AgentMenuLayout.rowSpacing
        let headerHeight: CGFloat = hasTimestamp
            ? (timestampHeight + dividerTotalHeight + AgentMenuLayout.rowSpacing * 2)
            : 0
        return AgentMenuLayout.padding * 2 + headerHeight + rowsHeight
    }
}

private struct ChatBubbleMoreMenuView<Actions: View>: View {
    let timestamp: Date?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: AgentMenuLayout.rowSpacing) {
            if let timestamp {
                TimelineView(BubbleTimestampSchedule(timestamp: timestamp)) { context in
                    Text(ChatCompletionTime.label(timestamp, now: context.date))
                        .font(.system(size: 12, weight: .regular))
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .accessibilityIdentifier("bubble-more-timestamp")
                }
                .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding)
                .frame(
                    maxWidth: .infinity,
                    minHeight: ChatBubbleMoreMenuLayout.timestampHeight,
                    maxHeight: ChatBubbleMoreMenuLayout.timestampHeight,
                    alignment: .leading
                )
                .contentShape(Rectangle())
                .help(ChatCompletionTime.exact(timestamp))

                Rectangle()
                    .fill(ThemeColor.kBorder)
                    .frame(height: ChatBubbleMoreMenuLayout.dividerHeight)
                    .padding(.horizontal, 8)
                    .padding(.vertical, ChatBubbleMoreMenuLayout.dividerVerticalPadding)
            }
            actions()
        }
        .padding(AgentMenuLayout.padding)
        .frame(width: AgentMenuLayout.width)
        .actionArrowCursor()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bubble-more-menu")
    }
}

private struct ChatBubbleMoreRow<Icon: View>: View {
    let title: String
    var destructive = false
    var disabled = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            HStack(spacing: AgentMenuLayout.iconSpacing) {
                icon()
                    .frame(width: AgentMenuLayout.iconSlotWidth, height: AgentMenuLayout.iconSize)
                Text(title)
                    .font(AgentMenuLayout.rowFont)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .foregroundStyle(destructive ? ThemeColor.kTextNegative : ThemeColor.kText)
            .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding)
            .frame(height: AgentMenuLayout.rowHeight)
        }
        .buttonStyle(SettingsChoiceRowButtonStyle(
            keyboardHighlighted: false,
            cornerRadius: SettingsChoiceLayout.rowCornerRadius
        ))
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1)
    }
}
