import AppKit
import SwiftUI
import Theme

struct SettingsLabelStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .settingsInput, spacing: 24) {
            configuration.label
            Spacer(minLength: 24)
            configuration.content.modifier(FormInputAlignment())
        }
    }
}

/// Align the label with the first input line, keeping shorter controls centered.
struct FormInputAlignment: ViewModifier {
    @Environment(\.settingsInputHeight) private var inputHeight

    func body(content: Content) -> some View {
        content.alignmentGuide(.settingsInput) { [inputHeight] dimensions in
            min(dimensions.height, inputHeight) / 2
        }
    }
}

extension VerticalAlignment {
    /// Centers trailing controls on a labeled input's field rather than on the label + field stack.
    private enum SettingsInput: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    static let settingsInput = VerticalAlignment(SettingsInput.self)
}

/// Single-line fields scroll to keep the caret visible when text overflows.
private struct SettingsFieldRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control
    @Environment(\.isHorizontalForm) private var aligned

    var body: some View {
        if aligned {
            LabeledContent(title) { control }
        } else {
            HStack(alignment: .settingsInput, spacing: 24) {
                Text(title)
                Spacer(minLength: 24)
                control.frame(width: SettingsMetrics.standardInputWidth)
            }
        }
    }
}

struct SettingsTextField: View {
    let title: String
    @Binding var text: String
    var prompt: Text? = nil
    init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title; _text = text; self.prompt = prompt
    }
    var body: some View {
        SettingsFieldRow(title: title) {
            SettingsInputField(title, text: $text, prompt: prompt)
        }
    }
}

/// The actual Settings input, reusable without its labeled-row layout or fixed column width.
struct SettingsInputField: View {
    let title: String
    @Binding var text: String
    var prompt: Text?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title; _text = text; self.prompt = prompt
    }
    var body: some View {
        TextField(title, text: $text,
                  prompt: prompt ?? Text(title).foregroundStyle(ThemeColor.kTextSubtlest)).labelsHidden()
            .textFieldStyle(.plain).focused($focused)
            .singleLineInputOpticalCenter()
            .settingsInputSurface(scheme: scheme, focused: focused)
            .accessibilityLabel(title)
    }
}

struct SettingsSecureField: View {
    let title: String
    @Binding var text: String
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    var prompt: Text? = nil
    init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title; _text = text; self.prompt = prompt
    }
    var body: some View {
        SettingsFieldRow(title: title) {
            SecureField(title, text: $text, prompt: prompt).labelsHidden()
                .textFieldStyle(.plain).focused($focused)
                .singleLineInputOpticalCenter()
                .settingsInputSurface(scheme: scheme, focused: focused)
        }
    }
}

enum SingleLineInputOpticalMetrics {
    /// System font line metrics reserve descender room below the baseline, so PingFang SC
    /// CJK glyphs sit ~0.5 pt (@2x) to ~1.0 pt (@1x) below the container and icon midpoint.
    nonisolated static let verticalOffset: CGFloat = -0.5
}

extension View {
    func singleLineInputOpticalCenter() -> some View {
        offset(y: SingleLineInputOpticalMetrics.verticalOffset)
    }

    func settingsInputSurface(scheme: ColorScheme, focused: Bool,
                              horizontalPadding: CGFloat = SettingsMetrics.inputHorizontalPadding,
                              hoverEnabled: Bool = true) -> some View {
        modifier(SettingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: horizontalPadding,
                                      hoverEnabled: hoverEnabled))
    }

    /// Solid or translucent field fill with a focus ring, shared by fields of any height.
    func settingsInputChrome(scheme: ColorScheme, focused: Bool, error: Bool = false,
                             cornerRadius: CGFloat = 10, borderWidth: CGFloat = 1,
                             hoverEnabled: Bool = true) -> some View {
        modifier(SettingsInputChrome(scheme: scheme, focused: focused, error: error,
                                     cornerRadius: cornerRadius, borderWidth: borderWidth, hoverEnabled: hoverEnabled))
    }
}

private struct SettingsInputSurface: ViewModifier {
    let scheme: ColorScheme
    let focused: Bool
    let horizontalPadding: CGFloat
    let hoverEnabled: Bool
    @Environment(\.settingsInputHeight) private var height
    @Environment(\.settingsInputCornerRadius) private var cornerRadius
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    private var borderWidth: CGFloat {
        // Capsule Settings fields use a 1px hairline border so their 28pt bright interior
        // matches NSSegmentedControl (.large) while their 29pt outer edge matches NSButton (.glass, .large).
        let isCapsule = cornerRadius >= height / 2 - 0.5
        guard isCapsule, contrast != .increased else { return 1 }
        return max(0.5, 1 / displayScale)
    }

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .settingsInputChrome(scheme: scheme, focused: focused, cornerRadius: cornerRadius,
                                 borderWidth: borderWidth, hoverEnabled: hoverEnabled)
            .alignmentGuide(.settingsInput) { $0[VerticalAlignment.center] }
    }
}

enum TranslucentInputPalette {
    static func fill(_ scheme: ColorScheme) -> Color {
        ThemeColor.kText.color(for: scheme).opacity(0.015)
    }

    static func border(_ scheme: ColorScheme, focused: Bool, contrast: ColorSchemeContrast) -> Color {
        let opacity = contrast == .increased ? 0.65 : focused ? 0.36 : 0.22
        return ThemeColor.kText.color(for: scheme).opacity(opacity)
    }
}

enum SettingsInputStyle {
    case glass
    case solid
    case translucent
    case borderlessSolid
    case inline
}

private struct SettingsInputStyleKey: EnvironmentKey {
    static let defaultValue: SettingsInputStyle = .solid
}

private struct SettingsInputFillKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

private struct SettingsInputHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 32
}

private struct SettingsInputCornerRadiusKey: EnvironmentKey {
    static let defaultValue: CGFloat = 10
}

extension EnvironmentValues {
    var settingsInputStyle: SettingsInputStyle {
        get { self[SettingsInputStyleKey.self] }
        set { self[SettingsInputStyleKey.self] = newValue }
    }
    var settingsInputFill: Color? {
        get { self[SettingsInputFillKey.self] }
        set { self[SettingsInputFillKey.self] = newValue }
    }
    var settingsInputHeight: CGFloat {
        get { self[SettingsInputHeightKey.self] }
        set { self[SettingsInputHeightKey.self] = newValue }
    }
    var settingsInputCornerRadius: CGFloat {
        get { self[SettingsInputCornerRadiusKey.self] }
        set { self[SettingsInputCornerRadiusKey.self] = newValue }
    }
}

private struct SettingsInputChrome: ViewModifier {
    let scheme: ColorScheme
    let focused: Bool
    let error: Bool
    let cornerRadius: CGFloat
    let borderWidth: CGFloat
    let hoverEnabled: Bool
    @Environment(\.settingsControlSurface) private var surface
    @State private var hovered = false
    @Environment(\.settingsInputStyle) private var style
    @Environment(\.settingsInputFill) private var fill
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if let surface, style == .solid || style == .inline {
            content
                .background {
                    SettingsControlBezel(surface: surface, role: style == .inline ? .inline : .input,
                                         radius: cornerRadius, hovered: hovered && hoverEnabled,
                                         focused: focused, error: error, fill: fill)
                }
                .onHover { hovered = $0 }
        } else {
            originalChrome(content)
        }
    }

    @ViewBuilder private func originalChrome(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let activeBorder = error
            ? ThemeColor.kTextNegative.color(for: scheme)
            : SettingsPalette.focusBorder(scheme, contrast: contrast)
        switch style {
        case .glass:
            content
                .nativeGlassBackground(in: shape)
                .overlay {
                    if focused || error {
                        shape.strokeBorder(activeBorder, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        case .translucent:
            let border = TranslucentInputPalette.border(scheme, focused: focused, contrast: contrast)
            content.background(fill ?? TranslucentInputPalette.fill(scheme), in: shape)
                .overlay {
                    shape.strokeBorder(error ? activeBorder : border, lineWidth: borderWidth)
                        .allowsHitTesting(false)
                }
        case .solid:
            let border = SolidWindowPalette.inputBorder(scheme, contrast: contrast)
            content.background(fill ?? SolidWindowPalette.settingsInputBackground(scheme), in: shape)
                .overlay {
                    shape.strokeBorder(focused || error ? activeBorder : border,
                                       lineWidth: focused || error ? 1 : borderWidth)
                        .allowsHitTesting(false)
                }
        case .borderlessSolid, .inline:
            let background = fill ?? SolidWindowPalette.settingsInputBackground(scheme)
            content.background(style == .inline && !focused && !error ? Color.clear : background, in: shape)
                .overlay {
                    shape.strokeBorder(activeBorder, lineWidth: 1)
                        .opacity(focused || error ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
    }
}

/// Shared card surface for settings sections and dialogs on top of solid or glass backdrops.
private struct SettingsCardSurface: ViewModifier {
    var cornerRadius: CGFloat
    var style: RoundedCornerStyle
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: style)
        content
            .transformEnvironment(\.settingsControlSurface) { if $0 != nil { $0 = .card } }
            .background(SolidWindowPalette.cardBackground(scheme), in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func settingsCardSurface(cornerRadius: CGFloat = SettingsMetrics.cardCornerRadius, style: RoundedCornerStyle = .continuous) -> some View {
        modifier(SettingsCardSurface(cornerRadius: cornerRadius, style: style))
    }
}
