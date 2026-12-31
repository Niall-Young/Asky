import SwiftUI

enum DSCheckboxValue: CaseIterable {
    case off, on, mixed

    var toggled: Self { self == .on ? .off : .on }

    static func aggregate(_ values: [Bool]) -> Self {
        guard let first = values.first else { return .off }
        return values.contains(!first) ? .mixed : first ? .on : .off
    }
}

struct DSCheckbox: View {
    enum Style { case neutral, accent }
    let title: String
    @Binding var value: DSCheckboxValue
    var style: Style = .neutral
    var isDisabled = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsCommandDimmed) private var rowDimmed
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dsInteractionLocked) private var interactionLocked
    @Environment(\.displayScale) private var scale
    @State private var hover = false
    @FocusState private var focused: Bool

    // Expose the native checkbox semantics, including a mixed selection.
    private var sources: [Binding<Bool>] {
        [value != .off, value == .on].map { checked in
            Binding(get: { checked }, set: { value = $0 ? .on : .off })
        }
    }

    var body: some View {
        let size = (DSSizing.checkbox * scale).rounded() / scale
        let active = enabled && !isDisabled
        let tinted = style == .accent && value != .off
        let border = value != .off || (hover && active) ? DSColor.Border.strong : DSColor.Border.default
        let toggle = { value = value.toggled }
        Button(action: toggle) {
            DSCheckboxGlyph(value: value, size: size, fill: tinted ? DSColor.Surface.brand(scheme) : DSColor.Surface.input,
                            border: border, tinted: tinted)
                .equatable().transaction { $0.animation = nil }
                .overlay {
                    if focused {
                        DSRadius.shape(DSRadius.sm).strokeBorder(DSColor.Interaction.focusRing,
                                                                 lineWidth: DSBorderWidth.focus).padding(-DSSpacing.xxs)
                    }
                }
                .dsGeometrySample("check")
                .frame(width: DSSizing.iconButtonSize, height: DSSizing.iconButtonSize)
                .contentShape(Rectangle())
        }
        .dsActionProbe("check:" + title, action: toggle)
        .buttonStyle(.pressless).focused($focused).focusEffectDisabled()
        .onHover { hover = $0 }
        .accessibilityRepresentation { Toggle(title, sources: sources, isOn: \.self).toggleStyle(.checkbox) }
        .disabled(isDisabled).opacity(active || rowDimmed || interactionLocked ? 1 : DSColor.Interaction.disabledOpacity)
        .dsMetrics()
    }
}

struct DSCheckboxGlyph: View, Equatable {
    let value: DSCheckboxValue
    let size: CGFloat
    let fill: Color
    let border: Color
    var tinted = false

    var body: some View {
        let shape = DSRadius.shape(DSRadius.xs)
        shape.fill(fill)
            .overlay {
                if !tinted { shape.strokeBorder(border, lineWidth: DSBorderWidth.regular) }
                if value != .off {
                    DSCheckMark(mixed: value == .mixed)
                        .stroke(tinted ? DSColor.Surface.thumb : DSColor.Icon.primary,
                                style: StrokeStyle(lineWidth: DSBorderWidth.focus, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: size, height: size)
    }
}

private struct DSCheckMark: Shape {
    let mixed: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let unit = rect.width / DSSizing.checkbox
        if mixed {
            path.move(to: CGPoint(x: 3.5 * unit, y: rect.midY))
            path.addLine(to: CGPoint(x: 10.5 * unit, y: rect.midY))
        } else {
            path.move(to: CGPoint(x: 3.5 * unit, y: 7 * unit))
            path.addLine(to: CGPoint(x: 6.25 * unit, y: 9.75 * unit))
            path.addLine(to: CGPoint(x: 10.5 * unit, y: 4.25 * unit))
        }
        return path
    }
}
