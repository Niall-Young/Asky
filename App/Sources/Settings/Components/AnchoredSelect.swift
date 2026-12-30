import AppKit
import SwiftUI

enum ChoicePresentation {
    case anchoredSelect, morph
}

/// Window coordinates with SwiftUI's downward Y axis. Keep the visible shell and
/// screen clipping separate from the menu's own edge margins.
struct SelectBounds {
    let rect: CGRect
    let scale: CGFloat
    private init(display: CGRect, scale: CGFloat) {
        rect = display
        self.scale = scale
    }

    init(size: CGSize, topInset: CGFloat, scale: CGFloat = 1, visible: CGRect? = nil) {
        let margin = SettingsChoiceLayout.edgeMargin
        let top = max(margin, topInset + 8)
        let safe = CGRect(x: margin, y: top, width: max(0, size.width - 2 * margin),
                          height: max(0, size.height - top - margin))
        self.rect = visible.map { safe.intersection($0) } ?? safe
        self.scale = max(1, scale)
    }

    @MainActor
    init(content: NSView, trigger: CGRect, topInset: CGFloat, form: NSView? = nil) {
        let size = content.bounds.size
        let insets = content.safeAreaInsets
        var visible = CGRect(x: insets.left, y: insets.top,
                             width: size.width - insets.left - insets.right,
                             height: size.height - insets.top - insets.bottom)
        if form != nil, let window = content.window {
            // Express the display in the same downward-pointing coordinates as the trigger.
            let frame = window.convertToScreen(content.convert(content.bounds, to: nil))
            let center = CGPoint(x: frame.minX + trigger.midX, y: frame.maxY - trigger.midY)
            let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? window.screen ?? NSScreen.main
            let area = screen?.visibleFrame ?? frame
            self.init(display: CGRect(x: area.minX - frame.minX, y: frame.maxY - area.maxY,
                                      width: area.width, height: area.height), scale: window.backingScaleFactor)
            return
        }
        if let window = content.window, window.isVisible {
            func local(_ screen: NSScreen) -> CGRect {
                var frame = content.convert(window.convertFromScreen(screen.visibleFrame), from: nil)
                if !content.isFlipped { frame.origin.y = size.height - frame.maxY }
                return frame
            }
            let center = CGPoint(x: trigger.midX, y: trigger.midY)
            let screens = NSScreen.screens.map(local)
            if let screen = screens.first(where: { $0.contains(center) })
                ?? screens.filter({ $0.intersects(trigger) }).max(by: { a, b in
                    let left = a.intersection(trigger), right = b.intersection(trigger)
                    return left.width * left.height < right.width * right.height
                }) {
                visible = visible.intersection(screen)
            }
        }
        self.init(size: size, topInset: topInset, scale: content.window?.backingScaleFactor ?? 1, visible: visible)
    }
}

extension SettingsMenuGeometry {
    static func resolveSelect(trigger: CGRect, bounds: SelectBounds, width: CGFloat,
                              height: CGFloat, cap: CGFloat = SettingsChoiceLayout.maxMenuHeight) -> Self {
        let area = bounds.rect
        let gap: CGFloat = 6
        let scale = bounds.scale
        func floorPixel(_ n: CGFloat) -> CGFloat { floor(n * scale) / scale }
        func ceilPixel(_ n: CGFloat) -> CGFloat { ceil(n * scale) / scale }
        guard !area.isEmpty, !trigger.isEmpty, area.intersects(trigger) else {
            return Self(menuRect: .zero, alignment: .topLeading, expandsUpward: false, isScrollable: false)
        }
        let below = max(0, area.maxY - trigger.maxY - gap)
        let above = max(0, trigger.minY - gap - area.minY)
        let desired = min(ceilPixel(height), cap)
        let up = desired > below && above > below
        let h = min(desired, floorPixel(up ? above : below))
        let w = min(ceilPixel(width), floorPixel(area.width))
        let trailing = trigger.minX + w > area.maxX
        let x = trailing ? trigger.maxX - w : trigger.minX
        let y = up ? trigger.minY - gap - h : trigger.maxY + gap
        let rect = CGRect(x: min(max(area.minX, (x * scale).rounded() / scale), area.maxX - w),
                          y: y, width: w, height: h)
        return Self(menuRect: rect, alignment: Alignment(horizontal: trailing ? .trailing : .leading,
                                                         vertical: up ? .bottom : .top),
                    expandsUpward: up, isScrollable: height > h + 0.5)
    }
}

struct SelectChevron: View {
    let expanded: Bool
    var size: CGFloat = 14
    var slot: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(mingCute: "chevron.down", size: size)
            .modifier(Rotation(animatableData: expanded ? 180 : 0))
            .animation(reduceMotion ? nil : .easeInOut(duration: expanded ? 0.12 : 0.10), value: expanded)
            .frame(width: slot, height: slot)
            .accessibilityHidden(true)
    }

    private struct Rotation: ViewModifier, Animatable {
        nonisolated var animatableData: Double

        func body(content: Content) -> some View {
            #if DEBUG
            let _ = SelectTransition.sampleAngle?(animatableData)
            #endif
            content.rotationEffect(.degrees(animatableData))
        }
    }
}

struct SelectTransition: ViewModifier, Animatable {
    let id: UUID
    let anchor: UnitPoint
    nonisolated var animatableData: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if DEBUG
    static var sample: ((UUID, Double, Double) -> Void)?
    static var sampleAngle: ((Double) -> Void)?
    static var willUnmount: ((UUID) -> Void)?
    static var sampleDismissal: ((UUID, Bool) -> Void)?
    #endif

    func body(content: Content) -> some View {
        let progress = min(1, max(0, animatableData))
        let scale = reduceMotion ? 1 : 0.96 + 0.04 * progress
        #if DEBUG
        let _ = Self.sample?(id, progress, scale)
        #endif
        content.scaleEffect(scale, anchor: anchor).opacity(progress)
    }
}

struct AnchoredSelectSurface<Menu: View>: View {
    let id: UUID
    let expanded: Bool
    let trigger: CGRect
    let rect: CGRect
    @ViewBuilder let menu: () -> Menu

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)
        let anchor = AnchoredPopoverMotion.anchor(for: trigger, menuOrigin: rect.origin, menuSize: rect.size,
                                                  placedAbove: rect.maxY <= trigger.minY)
        menu()
            .frame(width: rect.width, height: rect.height, alignment: .top)
            .clipShape(shape)
            .nativeGlassBackground(in: shape, followsLiquidGlassSetting: true)
            .legacyFloatingShadow()
            .modifier(SelectTransition(id: id, anchor: anchor, animatableData: expanded ? 1 : 0))
    }
}

/// A model multi-picker, regular choice and editable form picker can live in
/// separate hosting views. Opening any of them retires the previous window session.
@MainActor
enum SelectSessions {
    static let willOpen = Notification.Name("AskySelectWillOpen")
    static func begin(in window: NSWindow) {
        NotificationCenter.default.post(name: willOpen, object: window)
    }
}
