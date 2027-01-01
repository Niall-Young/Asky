import SwiftUI

typealias LauncherSingleColumn<Content: View> = DSLauncherFormScaffold<Content>
typealias LauncherField<Content: View> = DSLauncherFieldRow<Content>

struct LauncherFieldInput<Field: Hashable>: View {
    let title: String
    var prompt: String?
    @Binding var text: String
    let focus: FocusState<Field?>.Binding
    let index: Field
    var secure = false

    var body: some View {
        let placeholder = prompt.map { Text(verbatim: $0).foregroundColor(DSColor.Text.quaternary) }
        Group {
            if secure {
                SecureField(title, text: $text, prompt: placeholder)
            } else {
                TextField(title, text: $text, prompt: placeholder)
            }
        }
        .labelsHidden()
        .textFieldStyle(.plain)
        .focused(focus, equals: index)
        .launcherEditorText()
        .launcherFieldSurface(focused: focus.wrappedValue == index)
        .onTapGesture { focus.wrappedValue = index }
        .accessibilityLabel(title)
    }
}

struct LauncherCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: DSSpacing.sm) {
                DSCheckboxGlyph(value: configuration.isOn ? .on : .off, size: DSLauncherSizing.checkbox,
                                fill: DSColor.Surface.controlFill, border: DSColor.Border.strong)
                    .launcherFormProbe("launcher-check")
                configuration.label.launcherText(.form).foregroundStyle(DSColor.Text.formLabel)
                    .launcherFormProbe("launcher-check-title")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}
