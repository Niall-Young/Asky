import SwiftUI

struct DSButton: View {
    enum Style: CaseIterable {
        case secondary, banner, primaryAccent, destructive, iconOnly, liquidGlassCircle, dialogCancel, dialogSubmit
        case alertSecondary, alertPrimary, alertDestructive

        var isAlert: Bool { self == .alertSecondary || self == .alertPrimary || self == .alertDestructive }

        private var isDialogAction: Bool { self == .dialogSubmit || self == .dialogCancel }
        var height: CGFloat { isDialogAction || isAlert || self == .banner ? DSSizing.formInputHeight : DSSizing.buttonHeight }
        var radius: CGFloat { DSRadius.button(height: height) }
    }

    /// Measure a companion action in the same layout pass, including its loading state.
    struct WidthReference {
        let title: String
        var style: Style = .secondary
        var busyTitle: String?
    }

    let title: String
    var style: Style = .secondary
    var raisedBanner = false
    var icon: String?
    // nil leaves synchronous buttons content-sized. An async button measures
    // both labels even at rest, without running a hidden animation.
    var loading: Bool?
    var busyTitle: String?
    var alternateTitle: String?
    var matchWidth: WidthReference?
    // A row with multiple indicators drives all of them from one timeline.
    var activityVisible: Bool?
    var locked = false
    var dialogShortcut: DSDialogShortcut = .commandReturn
    var destructiveSubmit = false
    let action: () -> Void
    @State private var hovered = false
    @State private var pressed = false
    @Environment(\.dsCommandDimmed) private var rowDimmed
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dsInteractionLocked) private var interactionLocked
    @Environment(\.colorScheme) private var scheme

    private var iconOnly: Bool { style == .iconOnly || style == .liquidGlassCircle }
    private var iconSize: CGFloat {
        return icon == "arrow.counterclockwise" ? DSSizing.shortcutHeight : DSSizing.iconButtonSize
    }
    private var radius: CGFloat { style.radius }
    static func infoInk(hovered: Bool) -> Color {
        hovered ? DSColor.Icon.secondary : DSColor.Icon.tertiary
    }

    // Overwrite keeps the form button’s sizing and shortcut while sharing the alert palette.
    private var colorStyle: Style {
        style == .dialogSubmit && destructiveSubmit ? .alertDestructive : style
    }

    private var ink: Color {
        if icon == "info.circle" { return Self.infoInk(hovered: enabled && hovered) }
        return switch colorStyle {
        case .alertPrimary: DSColor.Text.inverse
        case .alertDestructive: DSColor.Text.alertDestructive
        case .primaryAccent: DSColor.Surface.onBrand(scheme)
        case .destructive: DSColor.Text.danger
        default: DSColor.Text.primary
        }
    }

    private var fill: Color {
        if icon == "info.circle" { return .clear }
        return switch colorStyle {
        case .primaryAccent: DSColor.Surface.brand(scheme)
        case .destructive: DSColor.Surface.tagDanger
        case .alertDestructive:
            hovered && enabled ? DSColor.Surface.alertDestructiveHover : DSColor.Surface.alertDestructive
        case .alertPrimary: hovered && enabled ? DSColor.Surface.alertPrimaryHover : DSColor.Surface.alertPrimary
        case .dialogCancel: hovered && enabled ? DSColor.Interaction.hover : .clear
        case .dialogSubmit where pressed: DSColor.Interaction.controlPressedFill
        case .dialogSubmit: hovered && enabled ? DSColor.Surface.controlFill : DSColor.Surface.dialogAction
        case .iconOnly: hovered && enabled ? DSColor.Interaction.controlHoverFill : DSColor.Surface.action
        case .secondary where pressed: DSColor.Interaction.controlPressedFill
        default: hovered && enabled ? DSColor.Interaction.controlHoverFill : DSColor.Surface.controlFill
        }
    }

    private var shortcutKeys: String? { style == .dialogSubmit ? dialogShortcut.keys : nil }

    private func labelInsets(spinner: Bool, style: Style) -> EdgeInsets {
        if iconOnly { return EdgeInsets() }
        if shortcutKeys != nil { return DSSpacing.shortcutInsets(height: style.height, capsule: false) }
        let inset = style == .banner ? DSSpacing.lg : DSSpacing.buttonInset
        return EdgeInsets(top: 0, leading: spinner ? DSSpacing.buttonIconInset : inset,
                          bottom: 0, trailing: inset)
    }

    private func label(_ text: String, spinner: Bool, visible: Bool = false, insetStyle: Style? = nil) -> some View {
        HStack(spacing: DSSpacing.buttonGap) {
            if spinner && shortcutKeys == nil {
                DSColor.Border.none.frame(width: DSSizing.glyph, height: DSSizing.glyph)
            } else if iconOnly, let icon {
                let size = DSSizing.glyph
                Image(mingCute: icon, size: size)
                    .frame(width: size, height: size)
                    .foregroundStyle(ink)
                    .animation(icon == "info.circle" ? DSSizing.feedback : nil, value: hovered)
            }
            if style.isAlert {
                DSLabel(text).dsTextStyle(.alertBody, color: ink, alignment: .center)
                    .lineLimit(1).minimumScaleFactor(12.0 / 13.0)
            } else if !iconOnly {
                DSLabel(text).dsTextStyle(.button, color: ink).lineLimit(1)
            }
            if let keys = shortcutKeys {
                // Reuse the shortcut slot while busy, without widening the idle button.
                DSKeycaps(shortcut: keys)
                    .opacity(spinner ? 0 : 1)
                    .overlay { if spinner && visible { DSLoadingIndicator(ink: ink) } }
                    .padding(.leading, DSSpacing.xs).accessibilityHidden(true)
            }
        }
        .padding(labelInsets(spinner: spinner, style: insetStyle ?? style))
    }

    private func face(_ visible: Bool) -> some View {
        let shape = DSRadius.shape(radius)
        let labels = ZStack {
            label(title, spinner: false).opacity(visible ? 0 : 1)
            if let alternateTitle { label(alternateTitle, spinner: false).hidden() }
            if let matchWidth {
                label(matchWidth.title, spinner: false, insetStyle: matchWidth.style).hidden()
                if let busy = matchWidth.busyTitle {
                    label(busy, spinner: true, insetStyle: matchWidth.style).hidden()
                }
            }
            if loading != nil {
                label(busyTitle ?? title, spinner: true, visible: visible)
                    .overlay(alignment: .leading) {
                        if visible && shortcutKeys == nil {
                            DSLoadingIndicator(ink: ink).frame(width: DSSizing.glyph, height: DSSizing.glyph)
                                .padding(.leading, iconOnly ? DSSpacing.none : DSSpacing.buttonIconInset)
                        }
                    }
                    .opacity(visible ? 1 : 0).accessibilityHidden(true)
            }
        }
        return Group {
            if style == .liquidGlassCircle {
                labels.frame(width: DSSizing.headerButton, height: DSSizing.headerButton)
                    .dsBackdropBlur(.liquidGlassControl, in: Circle()).contentShape(Circle())
            } else {
                labels.frame(width: iconOnly ? iconSize : nil, height: iconOnly ? iconSize : style.height)
                    .frame(minWidth: style.isAlert ? 0 : nil, maxWidth: style.isAlert ? .infinity : nil)
                    .dsGeometrySample("button")
                    .background {
                        if style == .banner && raisedBanner {
                            shape.fill(DSColor.Surface.bannerAction)
                                .dsElevation(.subtle)
                                .overlay(shape.fill(hovered && enabled ? DSColor.Interaction.hover : DSColor.Border.none))
                                .overlay(shape.strokeBorder(DSColor.Border.subtle, lineWidth: DSBorderWidth.hairline))
                                .overlay(shape.inset(by: DSBorderWidth.hairline).strokeBorder(
                                    LinearGradient(colors: [DSColor.Surface.bannerHighlight, DSColor.Border.none],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: DSBorderWidth.hairline))
                                .animation(DSSizing.feedback, value: hovered)
                        } else if style == .banner {
                            shape.fill(DSColor.Surface.bannerAction)
                        } else {
                            shape.fill(fill).dsElevation(style == .dialogSubmit ? .subtle : .none)
                        }
                    }
                    .overlay {
                        if visible { DSLoadingSheen().clipShape(shape) }
                        if !visible && hovered && enabled && (style == .primaryAccent || style == .destructive || (style == .banner && !raisedBanner)) {
                            shape.fill(DSColor.Interaction.hover)
                        }
                    }
                    .contentShape(shape)
            }
        }
        .dsActivityFade(visible)
    }

    var body: some View {
        let shape = DSRadius.shape(radius)
        Button(action: action) {
            if let activityVisible {
                face(activityVisible)
            } else if let loading {
                DSAsyncActivity(busy: loading) { visible in face(visible) }
            } else {
                face(false)
            }
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed))
        .buttonPressScale(pressed)
        .dsControlFocus(in: shape)
        .onHover { hovered = $0 }
        .disabled(loading == true || locked)
        .opacity(enabled || rowDimmed || interactionLocked ? 1 : DSColor.Interaction.disabledOpacity)
        .accessibilityLabel(title).help(title)
        .dsMetrics()
    }
}

struct DSResetButton: View {
    let action: () -> Void

    var body: some View {
        DSButton(title: L10n.text("恢复默认"), style: .iconOnly, icon: "arrow.counterclockwise", action: action)
            .help(L10n.text("恢复默认"))
    }
}

struct DSSwitch: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dsInteractionLocked) private var interactionLocked
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var pressed = false

    var body: some View {
        let toggle = { isOn.toggle() }
        Button(action: toggle) {
            DSSwitchGlyph(isOn: isOn, hovered: hovered && enabled, pressed: pressed,
                          tint: DSColor.Surface.brand(scheme), reduceMotion: reduceMotion)
                .equatable()
                .transaction { $0.animation = nil }
                .dsGeometrySample("switch")
                .contentShape(Rectangle().inset(by: -DSSpacing.xs))
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed)).dsControlFocus(in: DSRadius.pill)
        .onHover { hovered = $0 }
        .opacity(enabled || interactionLocked ? 1 : DSColor.Interaction.disabledOpacity)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
        .dsActionProbe("switch:" + title, action: toggle)
        .dsMetrics()
    }

    /// Keep bindings and actions live. Only compare the immutable drawing inputs,
    /// so an unrelated preference write cannot restart the knob animation.
    private struct DSSwitchGlyph: View, Equatable {
        let isOn: Bool
        let hovered: Bool
        let pressed: Bool
        let tint: Color
        let reduceMotion: Bool

        var body: some View {
            DSRadius.pill.fill(isOn ? tint : DSColor.Surface.track)
                .overlay { if hovered { DSRadius.pill.fill(DSColor.Interaction.hover) } }
                .overlay(alignment: isOn ? .trailing : .leading) {
                    DSRadius.pill.fill(DSColor.Surface.thumb)
                        .frame(width: DSSizing.thumbWidth + (pressed ? DSSpacing.xxs : 0), height: DSSizing.thumbHeight)
                        .dsElevation(.subtle)
                        .padding(.horizontal, DSSizing.thumbInset)
                }
                .frame(width: DSSizing.switchWidth, height: DSSizing.switchHeight)
                .animation(reduceMotion ? nil : DSSizing.spring, value: isOn)
                .animation(reduceMotion ? nil : DSSizing.feedback, value: pressed)
        }
    }
}

struct DSTag: View {
    @Environment(\.dsFieldTagRadius) private var radius
    enum Tone: String, CaseIterable {
        case neutral, success, warning, danger, accent
        var colors: (ink: Color, fill: Color) {
            switch self {
            case .neutral: (DSColor.Text.secondary, DSColor.Surface.tagNeutral)
            case .success: (DSColor.Text.success, DSColor.Surface.tagSuccess)
            case .warning: (DSColor.Text.warning, DSColor.Surface.tagWarning)
            case .danger: (DSColor.Text.danger, DSColor.Surface.tagDanger)
            case .accent: (DSColor.Text.accent, DSColor.Surface.tagAccent)
            }
        }
    }
    let title: String
    var tone: Tone = .neutral
    var body: some View {
        DSLabel(title).dsTextStyle(.tag, color: tone.colors.ink).lineLimit(1)
            .padding(.horizontal, DSSpacing.tagInset).frame(height: DSSizing.tagHeight)
            .dsGeometrySample("tag")
            .background(tone.colors.fill, in: DSRadius.shape(radius)).dsMetrics()
    }
}

private struct DSSegmentBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

struct DSSegmentedControl<Value: Hashable>: View {
    enum Style { case text, square, compact }
    @Binding var selection: Value
    let options: [(Value, String)]
    var style: Style = .text
    var trackFill = DSColor.Surface.controlFill
    var selectionFill = DSColor.Surface.segment
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dsInteractionLocked) private var interactionLocked
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Value?

    var body: some View {
        let inset = DSSpacing.xxs
        let shape = DSRadius.shape(DSRadius.sm)
        let square = style == .square
        HStack(spacing: DSSpacing.none) {
            ForEach(options, id: \.0) { value, title in
                let selected = value == selection
                let ink = selected ? DSColor.Text.primary : DSColor.Text.secondary
                let select = { selection = value }
                Button(action: select) {
                    Group {
                        if square {
                            DSLabel(title).font(DSTypography.specimen(options.firstIndex { $0.0 == value } ?? 0))
                                .foregroundStyle(ink)
                        } else if style == .compact {
                            DSLabel(title).dsTextStyle(.caption, color: ink).lineLimit(1).fixedSize()
                                .padding(.horizontal, DSSpacing.xs)
                                .frame(maxWidth: .infinity)
                        } else {
                            DSLabel(title).dsTextStyle(.control, color: ink).lineLimit(1)
                                .padding(.horizontal, DSSpacing.md)
                        }
                    }
                    .frame(width: square ? DSSizing.formInputHeight : nil,
                           height: square ? DSSizing.formInputHeight : DSSizing.segmentHeight)
                    .background {
                        if hovered == value && !selected && enabled {
                            shape.fill(DSColor.Interaction.hover).padding(inset)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless).dsControlFocus(inset: DSSpacing.xxs)
                .dsActionProbe(title, action: select)
                .anchorPreference(key: DSSegmentBounds.self, value: .bounds) { selected ? $0 : nil }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onHover { hovered = $0 ? value : nil }
                .dsMetrics()
            }
        }
        .backgroundPreferenceValue(DSSegmentBounds.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let rect = proxy[anchor].insetBy(dx: inset, dy: inset)
                    shape.fill(selectionFill).dsElevation(.subtle)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .animation(reduceMotion ? nil : DSSizing.slide, value: rect)
                }
            }.allowsHitTesting(false)
        }
        .background(trackFill, in: DSRadius.shape(DSRadius.md))
        .opacity(enabled || interactionLocked ? 1 : DSColor.Interaction.disabledOpacity)
        .dsMetrics()
    }
}

#if DEBUG
/// Hidden NSHostingViews may not vend SwiftUI accessibility children.
/// Allow offscreen regressions to invoke the exact actions attached to buttons.
@MainActor final class DSActionProbe {
    var actions: [String: () -> Void] = [:]
    var frames: [String: CGRect] = [:]
    var mounts: [String: Int] = [:]
}

extension EnvironmentValues {
    @Entry var dsActionProbe: DSActionProbe? = nil
}

private struct DSProbeModifier: ViewModifier {
    @Environment(\.dsActionProbe) private var probe
    @State private var mount = 0
    let name: String
    let action: () -> Void
    func body(content: Content) -> some View {
        if let probe {
            content.onAppear {
                probe.actions[name] = action
                probe.mounts[name, default: 0] += 1
                mount = probe.mounts[name, default: 0]
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.frames[name] = $0 }
            .onDisappear {
                // A replacement inspector can register the same action before the old one disappears.
                if probe.mounts[name] == mount { probe.actions.removeValue(forKey: name) }
            }
        } else {
            content
        }
    }
}
#endif

extension View {
    func dsActionProbe(_ name: String, action: @escaping () -> Void) -> some View {
        #if DEBUG
        modifier(DSProbeModifier(name: name, action: action))
        #else
        self
        #endif
    }
}

/// Shared 3 × 3 position picker, in reading order from top left to bottom right.
struct DSPositionGrid: View {
    let selectedIndex: Int?
    let title: (Int) -> String
    var probe: ((Int) -> String)?
    var overlayTooltips = false
    var verticalSpacing = DSSpacing.sm
    let choose: (Int) -> Void
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let icons = [
        "Position-top-left", "Position-top", "Position-top-right",
        "Position-left", "Position-center", "Position-right",
        "Position-bottom-left", "Position-bottom", "Position-bottom-right"
    ]

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: DSSpacing.sm), count: 3)
        VStack(alignment: .leading, spacing: verticalSpacing) {
            DSFormLabel(L10n.text("位置"))
            LazyVGrid(columns: columns, spacing: verticalSpacing) {
                ForEach(Self.icons.indices, id: \.self) { position in
                    let selected = selectedIndex == position
                    let select = { choose(position) }
                    let label = title(position)
                    let button = Button(action: select) {
                        Image(Self.icons[position])
                            .resizable()
                            .frame(width: 20, height: 20)
                            .foregroundStyle(selected ? DSColor.Text.primary : DSColor.Icon.tertiary)
                            .frame(maxWidth: .infinity)
                            .frame(height: DSSizing.formInputHeight)
                            .background(
                                selected ? DSColor.Interaction.selected :
                                    hovered == position ? DSColor.Interaction.hover : .clear,
                                in: DSRadius.shape(DSRadius.sm)
                            )
                            .animation(reduceMotion ? nil : DSSizing.feedback, value: hovered == position)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .onHover { over in
                        if over { hovered = position }
                        else if hovered == position { hovered = nil }
                    }
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .dsActionProbe(probe?(position) ?? label, action: select)
                    if overlayTooltips { button.screenshotTooltip(label) }
                    else { button.help(label) }
                }
            }
            .dsGeometrySample("positionGrid")
        }
    }
}
