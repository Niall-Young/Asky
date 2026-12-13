import AppKit
import SwiftUI
import Theme

/// Debug previews exercise the pre-26 appearance without changing the host OS.
@MainActor
enum SurfaceCompatibility {
    @MainActor @Observable final class State {
        var liquidGlassEnabled = true {
            didSet {
                guard liquidGlassEnabled != oldValue else { return }
                WindowSurface.reconcileAllWindows()
            }
        }
    }
    static let state = State()

    static var useMacOS14Compatibility: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("--preview-macos14") { return true }
        #endif
        if #available(macOS 15, *) { return false }
        return true
    }

    static var supportsLiquidGlass: Bool {
        if useMacOS14Compatibility { return false }
        #if DEBUG
        if CommandLine.arguments.contains("--preview-legacy-material") { return false }
        #endif
        if #available(macOS 26, *) { return true }
        return false
    }

    /// Pre-26 systems, or Liquid Glass turned off in settings, use blur plus a border.
    static var useLegacyMaterial: Bool {
        !supportsLiquidGlass || !state.liquidGlassEnabled
    }
}

private struct MatchesActiveGlassAppearanceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var matchesActiveGlassAppearance: Bool {
        get { self[MatchesActiveGlassAppearanceKey.self] }
        set { self[MatchesActiveGlassAppearanceKey.self] = newValue }
    }
}

/// Restores the active-window brightness lift on SwiftUI glass controls hosted in a non-key panel.
private struct ActiveGlassFillLift<S: InsettableShape>: View {
    let shape: S
    let clear: Bool
    let glassOpacity: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark {
            shape.fill(Color.white.opacity((clear ? 0.13 : 0.05) * glassOpacity))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            shape.fill(Color.white.opacity((clear ? 0.064 : 0.05) * glassOpacity))
                .blendMode(.plusLighter)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Redraws the active specular rim that SwiftUI omits when the hosting panel avoids taking key focus.
private struct ActiveGlassSpecularRim<S: InsettableShape>: View {
    let shape: S
    let clear: Bool
    let glassOpacity: Double
    @Environment(\.colorScheme) private var scheme

    private func rimGradient(_ alpha: Double) -> LinearGradient {
        let scaled = alpha * glassOpacity
        let stops: [Gradient.Stop] = clear
            ? [
                .init(color: .white.opacity(scaled), location: 0),
                .init(color: .white.opacity(scaled * 0.35), location: 0.22),
                .init(color: .white.opacity(0), location: 0.42),
                .init(color: .white.opacity(0), location: 0.58),
                .init(color: .white.opacity(scaled * 0.35), location: 0.78),
                .init(color: .white.opacity(scaled), location: 1),
              ]
            : [
                .init(color: .white.opacity(scaled), location: 0),
                .init(color: .white.opacity(scaled * 0.45), location: 0.20),
                .init(color: .white.opacity(scaled * 0.10), location: 0.35),
                .init(color: .white.opacity(scaled * 0.10), location: 0.65),
                .init(color: .white.opacity(scaled * 0.45), location: 0.80),
                .init(color: .white.opacity(scaled), location: 1),
              ]
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        let bands: (Double, Double, Double) = switch (scheme == .dark, clear) {
        case (true, true): (0.64, 0.15, 0.05)
        case (false, true): (0.90, 0.24, 0.08)
        case (true, false): (0.24, 0.055, 0.022)
        case (false, false): (0.40, 0.085, 0.035)
        }
        ZStack {
            shape.strokeBorder(rimGradient(bands.0), lineWidth: 1)
            shape.inset(by: 1).strokeBorder(rimGradient(bands.1), lineWidth: 1)
            shape.inset(by: 2).strokeBorder(rimGradient(bands.2), lineWidth: 2.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One system-managed frosted surface, with an opaque accessibility fallback.
private struct NativeGlassBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive: Bool
    var clear: Bool
    var glassOpacity: Double
    var forceOpaque: Bool
    var windowBackdrop: Bool
    var matchesActiveAppearance: Bool
    @Environment(\.matchesActiveGlassAppearance) private var inheritedMatchesActiveAppearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var opaque: Bool { forceOpaque || reduceTransparency || contrast == .increased }
    private var activeCompensation: Bool {
        (matchesActiveAppearance || inheritedMatchesActiveAppearance) && !opaque && WindowSurface.usesNativeGlass
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !SurfaceCompatibility.useLegacyMaterial {
            let glass: Glass = clear ? .clear : .regular
            content
                .background {
                    if opaque {
                        shape.fill(ThemeColor.kBackground.color(for: scheme, opaque: true))
                    } else {
                        if glassOpacity < 1 {
                            shape.fill(.clear)
                                .glassEffect(interactive ? glass.interactive() : glass, in: shape)
                                .opacity(glassOpacity)
                        }
                        if activeCompensation {
                            ActiveGlassFillLift(shape: shape, clear: clear, glassOpacity: glassOpacity)
                        }
                    }
                }
                .glassEffect(opaque || glassOpacity < 1 ? .identity : interactive ? glass.interactive() : glass, in: shape)
                .overlay {
                    if opaque {
                        shape.strokeBorder(ThemeColor.kText.color(for: scheme).opacity(0.55), lineWidth: 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    } else if activeCompensation {
                        ActiveGlassSpecularRim(shape: shape, clear: clear, glassOpacity: glassOpacity)
                    }
                }
        } else {
            content
                .background {
                    Group {
                        if opaque {
                            shape.fill(ThemeColor.kBackground.color(for: scheme, opaque: true))
                        } else if windowBackdrop {
                            ZStack {
                                LegacyBackdropBlur(scheme: scheme)
                                shape.fill(ThemeColor.kBackground.color(for: scheme, opaque: false))
                            }
                            .clipShape(shape)
                        } else {
                            // In-window controls and morphing overlays on macOS < 26 must use pure
                            // SwiftUI Material rather than nested NSVisualEffectView (.behindWindow),
                            // which breaks z-order, clipping, and spring transitions on macOS 14/15.
                            // Keep the material blur opaque so underlying text blurs cleanly instead
                            // of bleeding through unblurred; scale only the semantic tint wash.
                            ZStack {
                                if clear {
                                    shape.fill(.thinMaterial)
                                    shape.fill(ThemeColor.kBackground.color(for: scheme, opaque: false)
                                        .opacity(0.35 * glassOpacity))
                                } else {
                                    shape.fill(.regularMaterial)
                                    shape.fill(ThemeColor.kBackground.color(for: scheme, opaque: false)
                                        .opacity(glassOpacity))
                                }
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlay {
                    shape.strokeBorder(opaque ? ThemeColor.kText.color(for: scheme).opacity(0.55)
                                       : ThemeColor.kBorder.color(for: scheme)
                                           .opacity(clear ? 0.85 : 1), lineWidth: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }
}

/// Subtle elevation shadow for in-window floating menus and dialogs when Liquid Glass is unavailable.
/// Strictly a no-op on macOS 26+ with Liquid Glass enabled.
private struct LegacyFloatingShadow: ViewModifier {
    var radius: CGFloat
    var y: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var needsFallbackShadow: Bool {
        SurfaceCompatibility.useLegacyMaterial || reduceTransparency || contrast == .increased
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if needsFallbackShadow {
            content.shadow(
                color: Color.black.opacity(scheme == .dark ? 0.42 : 0.14),
                radius: radius,
                x: 0,
                y: y
            )
        } else {
            content
        }
    }
}

extension View {
    func nativeGlassBackground<S: InsettableShape>(in shape: S, interactive: Bool = false,
                                                   clear: Bool = false, glassOpacity: Double = 1,
                                                   forceOpaque: Bool = false, windowBackdrop: Bool = false,
                                                   matchesActiveAppearance: Bool = false) -> some View {
        modifier(NativeGlassBackground(shape: shape, interactive: interactive, clear: clear,
                                       glassOpacity: glassOpacity, forceOpaque: forceOpaque,
                                       windowBackdrop: windowBackdrop,
                                       matchesActiveAppearance: matchesActiveAppearance))
    }

    func legacyFloatingShadow(radius: CGFloat = 16, y: CGFloat = 6) -> some View {
        modifier(LegacyFloatingShadow(radius: radius, y: y))
    }
}

/// AppKit blurs the live content behind the window; its public API owns the radius.
struct LegacyBackdropBlur: NSViewRepresentable {
    let scheme: ColorScheme

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        _ = scheme
        view.needsDisplay = true
    }
}

private struct CompatibleGlassButtonStyle: ViewModifier {
    var prominent: Bool
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let tint = BrandTheme.shared.color.color(for: scheme)
        if #available(macOS 26, *), !SurfaceCompatibility.useLegacyMaterial {
            if prominent { content.buttonStyle(.glassProminent).tint(tint) }
            else { content.buttonStyle(.glass) }
        } else {
            if prominent {
                content.buttonStyle(LegacyProminentButtonStyle())
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

/// High-contrast brand capsule button for macOS < 26 and legacy material fallbacks.
/// Works reliably in Dark Mode (avoiding white-on-white borderedProminent) and non-key panels.
private struct LegacyProminentButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let baseFill = BrandTheme.shared.color.color(for: scheme)
        let fillOpacity: Double = !enabled ? 0.35 : hovered ? 0.90 : 1.0
        let labelColor = BrandTheme.shared.color.foreground(for: scheme).opacity(enabled ? 0.98 : 0.65)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(labelColor)
            .padding(.horizontal, 14)
            .frame(minHeight: 28)
            .background(Capsule().fill(baseFill.opacity(fillOpacity)))
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}

/// Shared NSButton subclass that renders natively via Liquid Glass on macOS 26+,
/// and draws crisp full-height high-contrast capsules on macOS < 26 / legacy material
/// while preserving AppKit keyEquivalent, performClick, and accessibility behavior.
@MainActor
final class LegacyCompatibleButton: NSButton {
    enum LegacyRole {
        case none
        case neutral
        case prominent
        case destructive
        case closeCircle
    }

    var legacyRole: LegacyRole = .none {
        didSet {
            if legacyRole != oldValue { needsDisplay = true }
        }
    }
    var legacyScheme: ColorScheme = .light {
        didSet {
            if legacyScheme != oldValue { needsDisplay = true }
        }
    }
    var legacyIcon: NSImage? {
        didSet { needsDisplay = true }
    }

    private var hovered = false
    private var hoverTrackingArea: NSTrackingArea?

    override var isEnabled: Bool {
        didSet { if legacyRole != .none { needsDisplay = true } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if legacyRole != .none {
            hovered = true
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if legacyRole != .none {
            hovered = false
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard legacyRole != .none else {
            super.draw(dirtyRect)
            return
        }
        guard bounds.width > 0, bounds.height > 0 else { return }

        let isDark = legacyScheme == .dark
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)

        let fillColor: NSColor
        let borderColor: NSColor?
        let titleColor: NSColor

        switch legacyRole {
        case .none:
            return
        case .prominent:
            let base = NSColor(BrandTheme.shared.color.color(for: legacyScheme))
            let foreground = NSColor(BrandTheme.shared.color.foreground(for: legacyScheme))
            let alpha: CGFloat = !isEnabled ? 0.35 : hovered ? 0.90 : 1.0
            fillColor = base.withAlphaComponent(alpha)
            borderColor = nil
            titleColor = foreground.withAlphaComponent(isEnabled ? 1 : 0.65)
        case .destructive:
            let base = ThemeColor.kBackgroundNegative.nsColor(for: legacyScheme)
            let alpha: CGFloat = !isEnabled ? 0.35 : hovered ? 0.92 : 1.0
            fillColor = base.withAlphaComponent(alpha)
            borderColor = nil
            titleColor = NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.65)
        case .neutral:
            let alpha: CGFloat = !isEnabled ? 0.04 : hovered ? (isDark ? 0.13 : 0.09) : (isDark ? 0.08 : 0.06)
            fillColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha)
            borderColor = NSColor(ThemeColor.kBorder.color(for: legacyScheme))
            titleColor = NSColor(ThemeColor.kText.color(for: legacyScheme)).withAlphaComponent(isEnabled ? 1 : 0.4)
        case .closeCircle:
            let alpha: CGFloat = hovered ? (isDark ? 0.13 : 0.09) : (isDark ? 0.08 : 0.05)
            fillColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha)
            borderColor = NSColor(ThemeColor.kBorder.color(for: legacyScheme))
            titleColor = NSColor(ThemeColor.kIcon.color(for: legacyScheme))
        }

        fillColor.setFill()
        path.fill()
        if let borderColor {
            borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        if legacyRole == .closeCircle, let icon = legacyIcon ?? image {
            let iconSize = icon.size
            let drawRect = NSRect(
                x: round((bounds.width - iconSize.width) / 2),
                y: round((bounds.height - iconSize.height) / 2),
                width: iconSize.width,
                height: iconSize.height
            )
            let tinted = NSImage(size: iconSize, flipped: false) { rect in
                icon.draw(in: rect)
                titleColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: drawRect)
            return
        }

        let drawFont = font ?? NSFont.systemFont(ofSize: 14, weight: legacyRole == .neutral ? .regular : .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: drawFont,
            .foregroundColor: titleColor,
        ]
        let text = title as NSString
        let size = text.size(withAttributes: attrs)
        let drawPoint = NSPoint(
            x: round((bounds.width - size.width) / 2),
            y: round((bounds.height - size.height) / 2)
        )
        text.draw(at: drawPoint, withAttributes: attrs)
    }
}

extension View {
    func compatibleGlassButtonStyle(prominent: Bool = false) -> some View {
        modifier(CompatibleGlassButtonStyle(prominent: prominent))
    }
}

struct GlassCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .nativeGlassBackground(in: Circle())
            .contentShape(.interaction, Circle())
            .glassHoverFeedback(in: Circle())
    }
}

/// Keeps title-bar gaps draggable on systems before WindowDragGesture.
extension View {
    @ViewBuilder
    func compatibleWindowDrag() -> some View {
        if #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility {
            self.gesture(WindowDragGesture()).allowsWindowActivationEvents()
        } else {
            self.background(WindowDragArea())
        }
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}
