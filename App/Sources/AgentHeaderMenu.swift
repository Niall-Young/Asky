import AppKit
import SwiftUI
import Theme

/// Shared geometry and typography for in-window glass action menus in the AI chat window
/// (header, composer, approval mode, and chat bubble menus).
enum AgentMenuLayout {
    static let width: CGFloat = 220
    static let cornerRadius: CGFloat = 18
    static let padding: CGFloat = 6
    static let rowHeight: CGFloat = 36
    static let rowSpacing: CGFloat = 2
    static let rowCornerRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 10
    static let iconSize: CGFloat = 16
    static let iconSlotWidth: CGFloat = 20
    static let iconSpacing: CGFloat = 10
    static let rows = MenuRowMetrics(
        minimumWidth: width, height: rowHeight, fontSize: 14,
        iconSlotWidth: iconSlotWidth, iconSpacing: iconSpacing
    )
    static let rowFont = rows.font
}

/// One row of the chat header menu.
struct AgentHeaderMenuItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var destructive = false
    var disabled = false
    let action: () -> Void
}

/// The menu trigger and its list share one top-leading anchor with unified smooth glass motion.
struct AgentHeaderMenu: View {
    let items: [AgentHeaderMenuItem]
    @State private var showing = false
    @State private var focusedIndex: Int?
    @State private var monitor: Any?
    @State private var globalMonitor: Any?
    @State private var menuAnchor = HeaderMenuAnchor()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    static let triggerSize: CGFloat = AgentLayout.headerControlSize
    static let menuWidth: CGFloat = AgentMenuLayout.width
    static let menuPadding: CGFloat = AgentMenuLayout.padding
    static let rowHeight: CGFloat = AgentMenuLayout.rowHeight
    static let rowSpacing: CGFloat = AgentMenuLayout.rowSpacing

    private var menuHeight: CGFloat {
        let count = CGFloat(items.count)
        return Self.menuPadding * 2 + count * Self.rowHeight + max(0, count - 1) * Self.rowSpacing
    }

    /// Pivot at the exact center of the circular trigger so the menu grows out of and
    /// contracts back into the button.
    private var menuPivot: UnitPoint {
        UnitPoint(x: (Self.triggerSize / 2) / Self.menuWidth, y: (Self.triggerSize / 2) / menuHeight)
    }

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return !SurfaceCompatibility.useLegacyMaterial && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private func morphAnimation(isShowing: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return isShowing ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    private var menuTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.72, anchor: menuPivot).combined(with: .opacity),
            removal: .scale(scale: 0.76, anchor: menuPivot).combined(with: .opacity)
        )
    }

    var body: some View {
        let menuShape = RoundedRectangle(cornerRadius: AgentMenuLayout.cornerRadius, style: .continuous)
        let triggerShape = Circle()
        let targetWidth = showing ? Self.menuWidth : Self.triggerSize
        let targetHeight = showing ? menuHeight : Self.triggerSize
        let surfaceShape = RoundedRectangle(
            cornerRadius: showing ? AgentMenuLayout.cornerRadius : Self.triggerSize / 2,
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    // Keep a single live Liquid Glass surface whose bounds morph smoothly
                    // between the circular trigger button and the rounded header menu.
                    surfaceShape
                        .fill(.clear)
                        .frame(width: targetWidth, height: targetHeight)
                        .glassEffect(.regular, in: surfaceShape)
                        .glassHoverFeedback(in: surfaceShape, illumination: !showing)
                        .overlay(alignment: .topLeading) {
                            ZStack(alignment: .topLeading) {
                                if showing {
                                    menu
                                        .actionArrowCursor()
                                        .transition(.opacity)
                                } else {
                                    trigger
                                        .transition(.opacity)
                                }
                            }
                            .frame(width: targetWidth, height: targetHeight, alignment: .topLeading)
                            .clipShape(surfaceShape)
                        }
                        .glassEffect(.identity)
                }
            } else {
                ZStack(alignment: .topLeading) {
                    trigger
                        .nativeGlassBackground(in: triggerShape)
                        .glassHoverFeedback(in: triggerShape, illumination: !showing)
                        .opacity(showing ? 0 : 1)
                        .allowsHitTesting(!showing)
                        .accessibilityHidden(showing)

                    ZStack(alignment: .topLeading) {
                        if showing {
                            menu
                                .actionArrowCursor()
                                .nativeGlassBackground(in: menuShape)
                                .legacyFloatingShadow(radius: 18, y: 8)
                                .transition(menuTransition)
                        }
                    }
                    .allowsHitTesting(showing)
                    .zIndex(1)
                }
            }
        }
        .animation(morphAnimation(isShowing: showing), value: showing)
        .frame(
            width: showing ? Self.menuWidth : Self.triggerSize,
            height: showing ? menuHeight : Self.triggerSize,
            alignment: .topLeading
        )
        .onChange(of: showing) { _, value in value ? startMonitoring() : stopMonitoring() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner { setShowing(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner { setShowing(false) }
        }
        .onDisappear { showing = false; stopMonitoring() }
    }

    private func setShowing(_ value: Bool) {
        if !value { stopMonitoring() }
        guard showing != value else { return }
        withAnimation(morphAnimation(isShowing: value)) {
            showing = value
        }
    }

    private var trigger: some View {
        Button {
            focusedIndex = nil
            setShowing(true)
        } label: {
            Image(mingCute: "line.2.horizontal", size: 20)
                .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
                .frame(width: Self.triggerSize, height: Self.triggerSize)
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .help(NSLocalizedString("菜单", comment: ""))
        .accessibilityLabel(NSLocalizedString("菜单", comment: ""))
        .accessibilityIdentifier("agent-header-menu")
    }

    private var menu: some View {
        VStack(spacing: Self.rowSpacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HeaderMenuRow(item: item, keyboardFocused: focusedIndex == index) {
                    activate(item)
                }
            }
        }
        .padding(Self.menuPadding)
        .frame(width: Self.menuWidth, height: menuHeight, alignment: .top)
        .background(HeaderMenuReader(anchor: menuAnchor).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-header-menu-list")
    }

    private func activate(_ item: AgentHeaderMenuItem) {
        guard !item.disabled else { return }
        setShowing(false)
        // Let the menu start collapsing before the action opens a window or dialog.
        DispatchQueue.main.async { item.action() }
    }

    private func moveFocus(by step: Int) {
        let enabled = items.indices.filter { !items[$0].disabled }
        guard !enabled.isEmpty else { return }
        guard let current = focusedIndex, let position = enabled.firstIndex(of: current) else {
            focusedIndex = step > 0 ? enabled.first : enabled.last
            return
        }
        focusedIndex = enabled[(position + step + enabled.count) % enabled.count]
    }

    private func startMonitoring() {
        stopMonitoring()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            let consumed = MainActor.assumeIsolated {
                if event.type == .keyDown {
                    guard let view = menuAnchor.view, event.window === view.window else {
                        setShowing(false)
                        return false
                    }
                    if event.modifierFlags.contains(.command) {
                        setShowing(false)
                        return false
                    }
                    switch event.keyCode {
                    case 53: setShowing(false); return true
                    case 125: moveFocus(by: 1); return true
                    case 126: moveFocus(by: -1); return true
                    case 48: moveFocus(by: event.modifierFlags.contains(.shift) ? -1 : 1); return true
                    case 36, 76, 49:
                        if let index = focusedIndex, items.indices.contains(index) { activate(items[index]) }
                        return true
                    default: return true
                    }
                }
                if let view = menuAnchor.view, event.window === view.window,
                   view.bounds.contains(view.convert(event.locationInWindow, from: nil)) { return false }
                let sameWindow = event.window != nil && event.window === menuAnchor.view?.window
                setShowing(false)
                return sameWindow
            }
            return consumed ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            Task { @MainActor in setShowing(false) }
        }
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        monitor = nil
        globalMonitor = nil
    }
}

private struct HeaderMenuRow: View {
    let item: AgentHeaderMenuItem
    let keyboardFocused: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    private var foreground: Color {
        if item.destructive {
            return ThemeColor.kTextNegative.color(for: scheme)
        }
        return ThemeColor.kText.color(for: scheme)
    }

    private var highlightFill: Color {
        guard !item.disabled, hovered || keyboardFocused else { return .clear }
        return item.destructive
            ? ThemeColor.kTextNegative.color(for: scheme).opacity(scheme == .dark ? 0.18 : 0.10)
            : ThemeColor.kInteractionHover.color(for: scheme)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AgentMenuLayout.rowCornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: AgentMenuLayout.iconSpacing) {
                Image(mingCute: item.icon, size: AgentMenuLayout.iconSize)
                    .frame(width: AgentMenuLayout.iconSlotWidth, height: AgentMenuLayout.iconSize)
                Text(item.title)
                    .font(AgentMenuLayout.rowFont)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(foreground)
            .opacity(item.disabled ? 0.4 : 1)
            .padding(.horizontal, AgentMenuLayout.rowHorizontalPadding)
            .frame(maxWidth: .infinity, minHeight: AgentHeaderMenu.rowHeight, maxHeight: AgentHeaderMenu.rowHeight)
            .background(highlightFill, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .disabled(item.disabled)
        .onHover { hovered = $0 }
        .accessibilityLabel(item.title)
        .accessibilityIdentifier("agent-header-menu-" + item.id)
    }
}

@MainActor private final class HeaderMenuAnchor {
    weak var view: NSView?
}

private struct HeaderMenuReader: NSViewRepresentable {
    let anchor: HeaderMenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}
