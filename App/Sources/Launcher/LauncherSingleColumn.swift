import SwiftUI
import Theme

/// Keep labels and controls centered as a group across all rows.
struct LauncherSingleColumn<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let footer = LauncherLayout.actionBarHeight
        LauncherScrollView(headerHeight: LauncherLayout.secondaryHeaderHeight, footerHeight: footer) {
            VStack(spacing: 22) { content }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, GlassWindowLayout.contentInset)
                .padding(.top, 12)
                .padding(.bottom, footer + 28)
        }
        // Scroll behind the fixed form actions, keeping the last field above the fade at rest.
        .padding(.bottom, -footer)
        .contentShape(Rectangle())
        .font(.system(size: 13))
        .environment(\.settingsInputStyle, .translucent)
        .environment(\.settingsInputHeight, 34)
        .environment(\.settingsInputCornerRadius, 13)
        .toggleStyle(LauncherCheckboxStyle())
        .labeledContentStyle(LauncherFieldStyle())
    }
}

private struct LauncherFieldStyle: LabeledContentStyle {
    private let labelGap: CGFloat = 24
    private let standardLabelWidth: CGFloat = 48

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .settingsInput, spacing: labelGap) {
            configuration.label
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            configuration.content
                .frame(width: 362, alignment: .leading)
                .modifier(FormInputAlignment())
            Spacer(minLength: 0).frame(maxWidth: .infinity)
        }
        // Balance a four-character label and its gap, including on rows without a label.
        .padding(.leading, standardLabelWidth + labelGap)
    }
}

struct LauncherField<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        LabeledContent { content } label: { Text(title) }
    }
}

struct LauncherFieldInput<Field: Hashable>: View {
    let title: String
    var prompt: String?
    @Binding var text: String
    let focus: FocusState<Field?>.Binding
    let index: Field
    var secure = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let placeholder = prompt.map { Text(verbatim: $0).foregroundColor(ThemeColor.kText.color(for: scheme).opacity(0.55)) }
        Group {
            if secure {
                SecureField(title, text: $text, prompt: placeholder)
            } else {
                TextField(title, text: $text, prompt: placeholder)
            }
        }
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .focused(focus, equals: index)
        .modifier(LauncherInputSurface(focused: focus.wrappedValue == index))
        .onTapGesture { focus.wrappedValue = index }
        .accessibilityLabel(title)
    }
}

struct LauncherInputSurface: ViewModifier {
    let focused: Bool
    @Environment(\.settingsInputHeight) private var height
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        content
            .padding(.horizontal, 13)
            .frame(height: height)
            .background(TranslucentInputPalette.fill(scheme), in: shape)
            .overlay {
                let border = TranslucentInputPalette.border(scheme, focused: focused, contrast: contrast)
                shape.stroke(border, lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
    }
}

struct LauncherCheckboxStyle: ToggleStyle {
    var usesTranslucentBorder = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let border = usesTranslucentBorder
            ? TranslucentInputPalette.border(scheme, focused: false, contrast: contrast)
            : SolidWindowPalette.inputBorder(scheme, contrast: contrast)
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
                    .frame(width: 16, height: 16)
                    .overlay {
                        if configuration.isOn {
                            Image(mingCute: "checkmark", size: 12).foregroundStyle(ThemeColor.kText)
                        }
                    }
                configuration.label
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }
            .frame(minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}
