import SwiftUI

/// Reduce the current view tree on every layout, including removals and localized label changes.
private struct FormLabelWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension EnvironmentValues {
    @Entry var isHorizontalForm = false
    @Entry var singleColumnLabelWidth: CGFloat? = nil
}

extension View {
    func alignHorizontalFormLabels(singleColumn: Bool = false, inset: CGFloat = 0) -> some View {
        modifier(HorizontalFormScope(singleColumn: singleColumn, inset: inset))
    }
}

private struct HorizontalFormScope: ViewModifier {
    let singleColumn: Bool
    let inset: CGFloat
    @State private var ideal: CGFloat = 0
    @State private var available: CGFloat = 0

    func body(content: Content) -> some View {
        let width = available > 0 ? min(ideal, available * 0.45) : ideal
        content
            .environment(\.isHorizontalForm, true)
            .environment(\.singleColumnLabelWidth, singleColumn ? width : nil)
            .labeledContentStyle(AlignedLabeledContentStyle(width: width, singleColumn: singleColumn))
            .onGeometryChange(for: CGFloat.self) { max(0, $0.size.width - 2 * inset) } action: { width in
                // `width` feeds the label column below, so a repeated callback must not write again.
                guard available != width else { return }
                available = width
            }
            .onPreferenceChange(FormLabelWidth.self) { ideal = $0 }
            // A nested group (in particular each editor column) owns its measurements.
            .transformPreference(FormLabelWidth.self) { $0 = 0 }
            .animation(nil, value: width)
    }
}

/// A stacked title and input share the same edges as the neighbouring value column.
struct FormValueColumn: ViewModifier {
    @Environment(\.singleColumnLabelWidth) private var labelWidth

    func body(content: Content) -> some View {
        if let labelWidth {
            content
                .frame(minWidth: 0, maxWidth: 362, alignment: .leading)
                .padding(.leading, labelWidth > 0 ? labelWidth + 24 : 0)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}

private struct AlignedLabeledContentStyle: LabeledContentStyle {
    let width: CGFloat
    let singleColumn: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .settingsInput, spacing: singleColumn ? 24 : 12) {
            label(configuration)
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
                .background {
                    // Measure the uncompressed label independently of the assigned column width.
                    label(configuration)
                        .fixedSize()
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: FormLabelWidth.self, value: ceil(proxy.size.width))
                            }
                        }
                        .hidden()
                        .accessibilityHidden(true)
                }
            configuration.content
                .frame(minWidth: 0, maxWidth: singleColumn ? 362 : .infinity, alignment: .leading)
                .modifier(FormInputAlignment())
        }
        .frame(maxWidth: .infinity, alignment: singleColumn ? .center : .leading)
    }

    @ViewBuilder private func label(_ configuration: Configuration) -> some View {
        if singleColumn {
            // LauncherFormLabel already applies its own 14/22 baseline.
            configuration.label
        } else {
            configuration.label.dsTextStyle(.cellTitle, color: DSColor.Text.formLabel)
        }
    }
}
