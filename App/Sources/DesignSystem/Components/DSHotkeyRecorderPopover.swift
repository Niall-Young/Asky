import SwiftUI

/// A child panel keeps keyboard events in the original SettingsEditingWindow.
final class DSHotkeyRecorderPopover: NSPanel {
    struct Destination {
        let title: String
        let icon: LauncherFunctionIcon.Kind
        let scheme: ColorScheme
        let showsClear: Bool
        let glassOverride: Bool?

        // AppKit can hit the transparent recorder under the SwiftUI button.
        func hitsClear(at point: CGPoint, in bounds: CGRect) -> Bool {
            let target = CGRect(x: bounds.maxX - DSSpacing.xs - DSSizing.keycap, y: DSSpacing.xs,
                                width: DSSizing.keycap, height: DSSizing.keycap)
            return showsClear && target.contains(point)
        }
    }

    static let width: CGFloat = 312, stage: CGFloat = 88, footer: CGFloat = 38
    nonisolated static let arrow: CGFloat = 7, margin: CGFloat = 32
    static let escape = "Esc"
    let destination: Destination
    let state: HotKeyRecorderPopoverState
    let above: Bool
    let tipX: CGFloat
    private weak var anchor: HotKeyRecorderField?
    private var dismissing = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(anchor: HotKeyRecorderField, window: NSWindow, destination: Destination,
         state: HotKeyRecorderPopoverState) {
        self.anchor = anchor
        self.destination = destination
        self.state = state
        let slot = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? window.frame
        let height = Self.stage + Self.footer + Self.arrow
        let x = min(max(screen.minX + DSSpacing.sm, slot.midX - Self.width / 2),
                    screen.maxX - DSSpacing.sm - Self.width)
        above = slot.maxY + DSSpacing.xs + height <= screen.maxY
        tipX = min(max(24, slot.midX - x), Self.width - 24)
        let y = above ? slot.maxY + DSSpacing.xs : slot.minY - DSSpacing.xs - height
        let rect = CGRect(x: x, y: y, width: Self.width, height: height)
            .insetBy(dx: -Self.margin, dy: -Self.margin)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        animationBehavior = .none
        let bubble = RecorderBubble(destination: destination, state: state, above: above, tipX: tipX,
                                    cancel: { [weak self] in self?.cancel() })
        let host = NSHostingView(rootView: bubble
            .environment(\.colorScheme, destination.scheme)
            .environment(\.dsGlassOverride, destination.glassOverride))
        host.sizingOptions = []
        contentView = host
        for notification in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                             NSWindow.didResizeNotification, NSWindow.willMiniaturizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: notification, object: window)
        }
        if let clip = anchor.enclosingScrollView?.contentView {
            NotificationCenter.default.addObserver(self, selector: #selector(cancel),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    func present(in window: NSWindow) {
        guard !dismissing, anchor?.window === window, window.isVisible else { return }
        window.addChildWindow(self, ordered: .above)
    }

    @objc private func cancel() { anchor?.cancelRecording() }

    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
           !frame.insetBy(dx: Self.margin, dy: Self.margin).contains(convertPoint(toScreen: event.locationInWindow)) {
            // The transparent shadow can overlap the shortcut's clear action.
            if event.type == .leftMouseDown, let anchor, let owner = anchor.window {
                let point = owner.convertPoint(fromScreen: convertPoint(toScreen: event.locationInWindow))
                if anchor.clearIfNeeded(at: point) {
                    return
                }
            }
            cancel()
            return
        }
        super.sendEvent(event)
    }

    func dismiss(accepted: String? = nil) {
        guard !dismissing else { return }
        dismissing = true
        NotificationCenter.default.removeObserver(self)
        anchor = nil
        guard let accepted, isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishDismissal()
            return
        }
        ignoresMouseEvents = true
        state.liveModifiers = HotKeyRecorderField.keyCaps(for: accepted)
        state.errorMessage = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            DispatchQueue.main.async {
                self?.finishDismissal()
            }
        }
    }

    private func finishDismissal() {
        parent?.removeChildWindow(self)
        contentView = nil
        close()
    }
}

private struct BubbleShape: InsettableShape {
    let tipX: CGFloat
    let above: Bool
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        Self(tipX: tipX, above: above, inset: inset + amount)
    }

    func path(in bounds: CGRect) -> Path {
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let tipX = bounds.minX + self.tipX
        let y = rect.maxY - DSHotkeyRecorderPopover.arrow
        var arrow = Path()
        arrow.move(to: CGPoint(x: tipX - 9, y: y))
        arrow.addCurve(to: CGPoint(x: tipX, y: rect.maxY),
                       control1: CGPoint(x: tipX - 6, y: y), control2: CGPoint(x: tipX - 3, y: rect.maxY))
        arrow.addCurve(to: CGPoint(x: tipX + 9, y: y),
                       control1: CGPoint(x: tipX + 3, y: rect.maxY), control2: CGPoint(x: tipX + 6, y: y))
        arrow.closeSubpath()
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: y - rect.minY)
        let shape = DSRadius.shape(DSRadius.popover - inset).path(in: body).union(arrow)
        return above ? shape : shape.applying(CGAffineTransform(translationX: 0, y: 2 * bounds.midY)
            .scaledBy(x: 1, y: -1))
    }
}

private struct RecorderBubble: View {
    typealias Panel = DSHotkeyRecorderPopover
    let destination: Panel.Destination
    let state: HotKeyRecorderPopoverState
    let above: Bool
    let tipX: CGFloat
    let cancel: () -> Void
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder private var surface: some View {
        let shape = BubbleShape(tipX: tipX, above: above)
        let enabled = destination.glassOverride ?? SurfaceCompatibility.state.liquidGlassEnabled
        if enabled && !reduceTransparency && contrast != .increased {
            shape.fill(.clear)
                .nativeGlassBackground(in: shape, windowBackdrop: true, followsLiquidGlassSetting: true,
                                       fallbackBorderWidth: DSBorderWidth.thin)
                .overlay {
                    if SurfaceCompatibility.supportsLiquidGlass {
                        shape.strokeBorder(DSColor.Border.glassRim, lineWidth: DSBorderWidth.thin)
                    }
                }
                .dsElevation(.popover)
        } else {
            shape.fill(DSColor.Surface.cardElevated)
                .overlay { shape.strokeBorder(DSColor.Border.default, lineWidth: DSBorderWidth.thin) }
                .dsElevation(.popover)
        }
    }

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            VStack(spacing: DSSpacing.accessoryGap) {
                if let error = state.errorMessage {
                    DSKeycaps(shortcut: state.rejectedTokens.joined(), recording: true)
                    DSLabel(error).dsTextStyle(.subheadline, color: DSColor.Text.danger, alignment: .center)
                        .lineLimit(2).help(error)
                } else if state.liveModifiers.isEmpty {
                    DSLabel(L10n.text("按下快捷键")).dsTextStyle(.body, color: DSColor.Text.tertiary)
                } else {
                    DSKeycaps(shortcut: state.liveModifiers.joined(), recording: true)
                }
            }
            .padding(.horizontal, DSSpacing.md)
            .frame(width: Panel.width, height: Panel.stage)
            HStack(spacing: DSSpacing.sm) {
                LauncherFunctionIcon(kind: destination.icon)
                    .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                DSLabel(destination.title).dsTextStyle(.control).lineLimit(1).help(destination.title)
                Spacer(minLength: DSSpacing.sm)
                Button(action: cancel) {
                    HStack(spacing: DSSpacing.accessoryGap) {
                        DSLabel(L10n.text("关闭")).dsTextStyle(.subheadline, color: DSColor.Text.secondary)
                        DSKeycaps(shortcut: Panel.escape)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.pressScale).focusable(false).focusEffectDisabled().fixedSize()
                .accessibilityIdentifier("hotkey-cancel")
            }
            .padding(.horizontal, DSSizing.glyph)
            .frame(width: Panel.width, height: Panel.footer)
            .overlay(alignment: .top) { DSColor.Border.subtle.frame(height: 1 / scale) }
        }
        .padding(above ? .bottom : .top, Panel.arrow)
        .background { surface }
        .padding(Panel.margin)
    }
}
