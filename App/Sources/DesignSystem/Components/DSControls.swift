import SwiftUI

struct DSButton: View {
    enum Style: CaseIterable { case secondary, primaryAccent, destructive, iconOnly, liquidGlassCircle }
    let title: String
    var style: Style = .secondary
    var icon: String?
    var loading = false
    let action: () -> Void
    @State private var hovered = false
    @State private var pressed = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    private var iconOnly: Bool { style == .iconOnly || style == .liquidGlassCircle }
    private var ink: Color {
        switch style {
        case .primaryAccent: DSColor.Surface.onBrand(scheme)
        case .destructive: DSColor.Text.danger
        default: DSColor.Text.primary
        }
    }

    private var fill: Color {
        switch style {
        case .primaryAccent: DSColor.Surface.brand(scheme)
        case .destructive: DSColor.Surface.tagDanger
        case .secondary where pressed: DSColor.Interaction.controlPressedFill
        default: hovered && enabled ? DSColor.Interaction.controlHoverFill : DSColor.Surface.controlFill
        }
    }

    var body: some View {
        Button(action: action) {
            let label = HStack(alignment: .center, spacing: DSSpacing.buttonGap) {
                if loading {
                    DSLoadingIndicator(ink: ink).frame(width: DSSizing.glyph, height: DSSizing.glyph)
                } else if let icon {
                    Image(mingCute: icon, size: DSSizing.glyph)
                        .frame(width: DSSizing.glyph, height: DSSizing.glyph, alignment: .center)
                        .foregroundStyle(ink)
                }
                if !iconOnly { DSLabel(title).dsTextStyle(.button, color: ink).lineLimit(1) }
            }

            if style == .liquidGlassCircle {
                label.frame(width: DSSizing.headerButton, height: DSSizing.headerButton)
                    .dsBackdropBlur(.liquidGlassControl, in: Circle()).contentShape(Circle())
            } else {
                let shape = DSRadius.shape(DSRadius.sm)
                let leading = icon == nil && !loading ? DSSpacing.buttonInset : DSSpacing.buttonIconInset
                label.padding(.leading, iconOnly ? DSSpacing.none : leading)
                    .padding(.trailing, iconOnly ? DSSpacing.none : DSSpacing.buttonInset)
                    .frame(width: iconOnly ? DSSizing.iconButtonSize : nil, height: DSSizing.buttonHeight)
                    .background(fill, in: shape)
                    .overlay {
                        if loading { DSLoadingSheen().clipShape(shape) }
                        if !loading && hovered && enabled && (style == .primaryAccent || style == .destructive) {
                            shape.fill(DSColor.Interaction.hover)
                        }
                    }
                    .contentShape(shape)
            }
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed))
        .buttonPressScale(pressed)
        .dsControlFocus()
        .onHover { hovered = $0 }
        .disabled(loading)
        .opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
        .accessibilityLabel(title).help(title)
        .dsMetrics()
    }
}

struct DSSwitch: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var pressed = false

    var body: some View {
        let toggle = { isOn.toggle() }
        Button(action: toggle) {
            DSRadius.pill.fill(isOn ? DSColor.Surface.brand(scheme) : DSColor.Surface.track)
                .overlay { if hovered && enabled { DSRadius.pill.fill(DSColor.Interaction.hover) } }
                .overlay(alignment: isOn ? .trailing : .leading) {
                    DSRadius.pill.fill(DSColor.Surface.thumb)
                        .frame(width: DSSizing.thumbWidth + (pressed ? DSSpacing.xxs : 0), height: DSSizing.thumbHeight)
                        .dsElevation(.subtle)
                        .padding(.horizontal, DSSizing.thumbInset)
                }
                .frame(width: DSSizing.switchWidth, height: DSSizing.switchHeight)
                .animation(reduceMotion ? nil : DSSizing.spring, value: isOn)
                .animation(reduceMotion ? nil : DSSizing.feedback, value: pressed)
                .contentShape(Rectangle().inset(by: -DSSpacing.xs))
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $pressed)).dsControlFocus(in: DSRadius.pill)
        .onHover { hovered = $0 }
        .opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
        .dsActionProbe("switch:" + title, action: toggle)
        .dsMetrics()
    }
}

struct DSTag: View {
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
            .background(tone.colors.fill, in: DSRadius.shape(DSRadius.sm)).dsMetrics()
    }
}

private struct DSSegmentBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

struct DSSegmentedControl<Value: Hashable>: View {
    enum Style { case text, square }
    @Binding var selection: Value
    let options: [(Value, String)]
    var style: Style = .text
    @Environment(\.isEnabled) private var enabled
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
                    shape.fill(DSColor.Surface.segment).dsElevation(.subtle)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .animation(reduceMotion ? nil : DSSizing.slide, value: rect)
                }
            }.allowsHitTesting(false)
        }
        .background(DSColor.Surface.controlFill, in: DSRadius.shape(DSRadius.md))
        .opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
        .dsMetrics()
    }
}

#if DEBUG
/// Hidden NSHostingViews may not vend SwiftUI accessibility children.
/// Allow offscreen regressions to invoke the exact actions attached to buttons.
@MainActor final class DSActionProbe {
    var actions: [String: () -> Void] = [:]
}

extension EnvironmentValues {
    @Entry var dsActionProbe: DSActionProbe? = nil
}

private struct DSProbeModifier: ViewModifier {
    @Environment(\.dsActionProbe) private var probe
    let name: String
    let action: () -> Void
    func body(content: Content) -> some View {
        content.onAppear { probe?.actions[name] = action }
            .onDisappear { probe?.actions.removeValue(forKey: name) }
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
