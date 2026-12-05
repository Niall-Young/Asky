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

/// One system-managed frosted surface, with an opaque accessibility fallback.
private struct NativeGlassBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive: Bool
    var clear: Bool
    var glassOpacity: Double
    var forceOpaque: Bool
    var windowBackdrop: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var opaque: Bool { forceOpaque || reduceTransparency || contrast == .increased }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !SurfaceCompatibility.useLegacyMaterial {
            let glass: Glass = clear ? .clear : .regular
            content
                .background {
                    if opaque {
                        shape.fill(ThemeColor.kBackground.color(for: scheme, opaque: true))
                    } else if glassOpacity < 1 {
                        shape.fill(.clear)
                            .glassEffect(interactive ? glass.interactive() : glass, in: shape)
                            .opacity(glassOpacity)
                    }
                }
                .glassEffect(opaque || glassOpacity < 1 ? .identity : interactive ? glass.interactive() : glass, in: shape)
                .overlay {
                    if opaque {
                        shape.strokeBorder(ThemeColor.kText.color(for: scheme).opacity(0.55), lineWidth: 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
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
                                                   forceOpaque: Bool = false, windowBackdrop: Bool = false) -> some View {
        modifier(NativeGlassBackground(shape: shape, interactive: interactive, clear: clear,
                                       glassOpacity: glassOpacity, forceOpaque: forceOpaque,
                                       windowBackdrop: windowBackdrop))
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
        let tint = SettingsPalette.monochromeTint(scheme)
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

/// High-contrast monochrome capsule button for macOS < 26 and legacy material fallbacks.
/// Works reliably in Dark Mode (avoiding white-on-white borderedProminent) and non-key panels.
private struct LegacyProminentButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isDark = scheme == .dark
        let baseFill = SettingsPalette.monochromeTint(scheme)
        let fillOpacity: Double = !enabled ? 0.35 : configuration.isPressed ? 0.80 : hovered ? 0.90 : 1.0
        let labelColor: Color = isDark
            ? Color(.sRGB, white: 0.08, opacity: enabled ? 0.96 : 0.55)
            : Color(.sRGB, white: 1.0, opacity: enabled ? 0.98 : 0.65)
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
    override var isHighlighted: Bool {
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
            let base = isDark
                ? NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1)
                : NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1)
            if !isEnabled {
                fillColor = isDark
                    ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22)
                    : NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 0.24)
                borderColor = nil
                titleColor = isDark
                    ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55)
                    : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85)
            } else {
                let alpha: CGFloat = isHighlighted ? 0.82 : hovered ? 0.90 : 1.0
                fillColor = base.withAlphaComponent(alpha)
                borderColor = nil
                titleColor = isDark
                    ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)
                    : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            }
        case .destructive:
            let base = NSColor(ThemeColor.kBackgroundNegative.color(for: legacyScheme))
            let alpha: CGFloat = !isEnabled ? 0.35 : isHighlighted ? 0.82 : hovered ? 0.92 : 1.0
            fillColor = base.withAlphaComponent(alpha)
            borderColor = nil
            titleColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isEnabled ? 1 : 0.65)
        case .neutral:
            let alpha: CGFloat = !isEnabled ? 0.04 : isHighlighted ? (isDark ? 0.18 : 0.12) : hovered ? (isDark ? 0.13 : 0.09) : (isDark ? 0.08 : 0.06)
            fillColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha)
            borderColor = NSColor(ThemeColor.kBorder.color(for: legacyScheme))
            titleColor = NSColor(ThemeColor.kText.color(for: legacyScheme)).withAlphaComponent(isEnabled ? 1 : 0.4)
        case .closeCircle:
            let alpha: CGFloat = isHighlighted ? (isDark ? 0.18 : 0.12) : hovered ? (isDark ? 0.13 : 0.09) : (isDark ? 0.08 : 0.05)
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

private struct SettingsVersionBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !SurfaceCompatibility.useLegacyMaterial {
            content
        } else {
            content
                .scrollContentBackground(.hidden)
                .nativeGlassBackground(in: Rectangle(), windowBackdrop: true)
        }
    }
}

extension View {
    func settingsVersionBackground() -> some View {
        modifier(SettingsVersionBackground())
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
