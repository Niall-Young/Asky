import AppKit
import SwiftUI
import Theme

#if DEBUG
@MainActor
enum WindowChromeMeasurement {
    static var record: ((String, CGRect) -> Void)?
}
#endif

extension View {
    @ViewBuilder func measureWindowChrome(_ part: String) -> some View {
        #if DEBUG
        if let record = WindowChromeMeasurement.record {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                record(part, $0)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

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

    /// Pre-26 systems, or Liquid Glass turned off in settings, use frosted blur on window
    /// backdrop surfaces. In-window glass controls check `supportsLiquidGlass` directly so
    /// turning the setting off only changes the backdrop layer.
    static var useLegacyMaterial: Bool {
        !supportsLiquidGlass || !state.liquidGlassEnabled
    }

    /// Single source of truth for whether an in-window control renders native macOS 26
    /// Liquid Glass (as opposed to legacy material or opaque accessibility fallback).
    static func usesNativeGlassControl(
        followsLiquidGlassSetting: Bool = false,
        glassOverride: Bool? = nil,
        forceOpaque: Bool = false,
        reduceTransparency: Bool,
        contrast: ColorSchemeContrast
    ) -> Bool {
        guard #available(macOS 26, *) else { return false }
        if forceOpaque || reduceTransparency || contrast == .increased { return false }
        if let glassOverride { return glassOverride && supportsLiquidGlass }
        return followsLiquidGlassSetting ? !useLegacyMaterial : supportsLiquidGlass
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
    var followsLiquidGlassSetting: Bool
    var matchesActiveAppearance: Bool
    var fallbackBorderWidth: CGFloat
    @Environment(\.matchesActiveGlassAppearance) private var inheritedMatchesActiveAppearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var opaque: Bool { forceOpaque || reduceTransparency || contrast == .increased }
    @Environment(\.dsGlassOverride) private var glassOverride
    private var usesLegacyMaterial: Bool {
        if let glassOverride { return !glassOverride || !SurfaceCompatibility.supportsLiquidGlass }
        return (windowBackdrop || followsLiquidGlassSetting)
            ? SurfaceCompatibility.useLegacyMaterial
            : !SurfaceCompatibility.supportsLiquidGlass
    }
    private var activeCompensation: Bool {
        (matchesActiveAppearance || inheritedMatchesActiveAppearance) && !opaque && !usesLegacyMaterial
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !usesLegacyMaterial {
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
                        shape.strokeBorder(ThemeColor.kText.color(for: scheme).opacity(0.55), lineWidth: fallbackBorderWidth)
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
                            shape.fill(SolidWindowPalette.windowBackground(scheme))
                        } else if windowBackdrop {
                            ZStack {
                                LegacyBackdropBlur(scheme: scheme)
                                shape.fill(SolidWindowPalette.frostedWindowWash(scheme))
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
                                    shape.fill(SolidWindowPalette.frostedWindowWash(scheme)
                                        .opacity(0.45 * glassOpacity))
                                } else {
                                    shape.fill(.regularMaterial)
                                    shape.fill(SolidWindowPalette.frostedWindowWash(scheme)
                                        .opacity(glassOpacity))
                                }
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlay {
                    shape.strokeBorder(
                        SolidWindowPalette.frostedWindowBorder(scheme, contrast: opaque ? .increased : contrast)
                            .opacity(opaque ? 1 : (clear ? 0.85 : 1)),
                        lineWidth: fallbackBorderWidth
                    )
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
    var followsLiquidGlassSetting: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var needsFallbackShadow: Bool {
        !SurfaceCompatibility.usesNativeGlassControl(
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            reduceTransparency: reduceTransparency, contrast: contrast
        )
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
                                                   followsLiquidGlassSetting: Bool = false,
                                                   matchesActiveAppearance: Bool = false,
                                                   fallbackBorderWidth: CGFloat = 1) -> some View {
        modifier(NativeGlassBackground(shape: shape, interactive: interactive, clear: clear,
                                       glassOpacity: glassOpacity, forceOpaque: forceOpaque,
                                       windowBackdrop: windowBackdrop,
                                       followsLiquidGlassSetting: followsLiquidGlassSetting,
                                       matchesActiveAppearance: matchesActiveAppearance,
                                       fallbackBorderWidth: fallbackBorderWidth))
    }

    func legacyFloatingShadow(radius: CGFloat = 16, y: CGFloat = 6, followsLiquidGlassSetting: Bool = false) -> some View {
        modifier(LegacyFloatingShadow(radius: radius, y: y, followsLiquidGlassSetting: followsLiquidGlassSetting))
    }

    /// Unified interactive glass control surface:
    /// - macOS 26+ native Liquid Glass: uses `.glassEffect(.interactive())` with no stacked flat hover wash.
    /// - Legacy / opaque fallback: renders material or solid fallback + flat `kInteractionHover` overlay.
    /// Always installs `ActionArrowCursor()`.
    func interactiveGlassSurface<S: InsettableShape>(
        in shape: S,
        clear: Bool = false,
        glassOpacity: Double = 1,
        forceOpaque: Bool = false,
        followsLiquidGlassSetting: Bool = false,
        matchesActiveAppearance: Bool = false,
        illumination: Bool = true
    ) -> some View {
        self
            .nativeGlassBackground(
                in: shape,
                interactive: true,
                clear: clear,
                glassOpacity: glassOpacity,
                forceOpaque: forceOpaque,
                followsLiquidGlassSetting: followsLiquidGlassSetting,
                matchesActiveAppearance: matchesActiveAppearance
            )
            .contentShape(.interaction, shape)
            .glassHoverFeedback(
                in: shape,
                illumination: illumination,
                legacyOnly: true,
                followsLiquidGlassSetting: followsLiquidGlassSetting,
                forceOpaque: forceOpaque
            )
    }
}

/// AppKit blurs the live content behind the window; its public API owns the radius.
struct LegacyBackdropBlur: NSViewRepresentable {
    let scheme: ColorScheme
    var material: NSVisualEffectView.Material = SolidWindowPalette.frostedBackdropMaterial

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        _ = scheme
        if view.material != material { view.material = material }
        view.needsDisplay = true
    }
}

/// Common push-button appearance. Callers keep their own label layout and height.
struct SolidActionButtonStyle: ButtonStyle {
    static let cornerRadius: CGFloat = 8
    var prominent = false
    var settings = false
    var loading = false
    var radius = Self.cornerRadius
    var horizontalPadding: CGFloat = 0
    var minHeight: CGFloat? = nil
    @Environment(\.settingsControlSurface) private var surface
    @Environment(\.isFocused) private var focused
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    private var foreground: Color {
        if prominent {
            return SolidWindowPalette.actionForeground(scheme).opacity(enabled ? 1 : 0.65)
        }
        return enabled ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme)
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let showHover = hovered && enabled
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .foregroundStyle(foreground)
            .background {
                if prominent {
                    shape.fill(SolidWindowPalette.actionFill(scheme).opacity(enabled ? (showHover ? 0.90 : 1) : 0.45))
                } else if settings, let surface {
                    SettingsControlBezel(surface: surface, role: .iconButton, radius: radius, hovered: showHover,
                                         focused: focused, loading: loading)
                } else if settings {
                    shape.fill(scheme == .dark ? Color.white.opacity(showHover ? 0.11 : 0.07) : .white)
                        .shadow(color: .black.opacity(scheme == .light ? 0.014 : 0), radius: 2, y: 1)
                        .overlay {
                            shape.strokeBorder(
                                SolidWindowPalette.settingsCellBorder(scheme, contrast: contrast, hovered: showHover),
                                lineWidth: SolidWindowPalette.settingsButtonBorderWidth
                            )
                        }
                } else {
                    shape.fill(SolidWindowPalette.settingsButtonBackground(scheme, hovered: showHover))
                        .overlay {
                            shape.strokeBorder(
                                SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast),
                                lineWidth: SolidWindowPalette.settingsButtonBorderWidth
                            )
                        }
                }
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showHover)
            .onHover { hovered = $0 }
            .buttonPressScale(configuration.isPressed)
    }
}

struct GlassToolbarCapsule: ViewModifier {
    var horizontalPadding: CGFloat = 0
    var verticalPadding: CGFloat = 0
    var hoveredIndex: Int? = nil
    var itemCount: Int = 0
    var followsLiquidGlassSetting: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    init(inset: CGFloat = 0, hoveredIndex: Int? = nil, itemCount: Int = 0,
         followsLiquidGlassSetting: Bool = false) {
        self.horizontalPadding = inset
        self.verticalPadding = inset
        self.hoveredIndex = hoveredIndex
        self.itemCount = itemCount
        self.followsLiquidGlassSetting = followsLiquidGlassSetting
    }

    init(horizontalPadding: CGFloat = 0, verticalPadding: CGFloat = 0,
         hoveredIndex: Int? = nil, itemCount: Int = 0,
         followsLiquidGlassSetting: Bool = false) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.hoveredIndex = hoveredIndex
        self.itemCount = itemCount
        self.followsLiquidGlassSetting = followsLiquidGlassSetting
    }

    private var usesNativeGlass: Bool {
        SurfaceCompatibility.usesNativeGlassControl(
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            reduceTransparency: reduceTransparency,
            contrast: contrast
        )
    }

    func body(content: Content) -> some View {
        let shape = DSRadius.floatingToolbar
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .interactiveGlassSurface(
                in: shape,
                followsLiquidGlassSetting: followsLiquidGlassSetting,
                illumination: itemCount == 0
            )
            .overlay {
                if itemCount > 0, !usesNativeGlass {
                    GeometryReader { geometry in
                        let count = max(1, itemCount)
                        let insetWidth = max(0, geometry.size.width - horizontalPadding * 2)
                        let slotWidth = insetWidth / CGFloat(count)
                        if let index = hoveredIndex, (0..<count).contains(index) {
                            Capsule()
                                .fill(InteractionHighlight.hoverFill(for: scheme))
                                .frame(
                                    width: slotWidth,
                                    height: max(0, geometry.size.height - verticalPadding * 2)
                                )
                                .offset(x: horizontalPadding + CGFloat(index) * slotWidth, y: verticalPadding)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredIndex)
                }
            }
    }
}

/// Unified interactive glass button style for capsules, rounded rectangles, and custom shapes:
/// native macOS 26 Liquid Glass `.interactive()` (no stacked flat hover wash), flat `kInteractionHover`
/// on legacy/opaque fallbacks, and centralized `0.97` press-down scale.
struct InteractiveGlassButtonStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    var clear: Bool = false
    var glassOpacity: Double = 1
    var forceOpaque: Bool = false
    var followsLiquidGlassSetting: Bool = false
    var matchesActiveAppearance: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .interactiveGlassSurface(
                in: shape,
                clear: clear,
                glassOpacity: glassOpacity,
                forceOpaque: forceOpaque,
                followsLiquidGlassSetting: followsLiquidGlassSetting,
                matchesActiveAppearance: matchesActiveAppearance
            )
            .buttonPressScale(configuration.isPressed)
    }
}

struct GlassCircleButtonStyle: ButtonStyle {
    var clear: Bool = false
    var followsLiquidGlassSetting: Bool = false
    var matchesActiveAppearance: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        InteractiveGlassButtonStyle(
            shape: Circle(),
            clear: clear,
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            matchesActiveAppearance: matchesActiveAppearance
        ).makeBody(configuration: configuration)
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
