import SwiftUI
import ToolService

struct PluginPreferenceRow: View {
    let field: PluginPage.Field
    @Binding var value: String

    var body: some View {
        let title = L10n.text(field.label, table: .snippets)
        switch field.type {
        case "toggle":
            Toggle(title, isOn: Binding(get: { value == "true" }, set: { value = String($0) }))
        case "select":
            LabeledContent(title) {
                SettingsChoice(selection: $value, options: (field.options ?? []).map { ($0, $0) }, searchable: true)
            }
        default:
            SettingsTextField(title, text: $value)
        }
    }
}
