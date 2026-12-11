import SwiftUI
import Theme

struct SettingsSearchField: View {
    static let defaultWidth: CGFloat = SettingsMetrics.searchFieldWidth

    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let placeholder: String
    var placeholderTable: AppStringsTable = .localizable
    let identifier: String
    var width: CGFloat? = SettingsSearchField.defaultWidth
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Image(mingCute: "magnifyingglass")
                .foregroundStyle(ThemeColor.kIconSubtle)
                .accessibilityHidden(true)
            TextField(L10n.text(placeholder, table: placeholderTable), text: $query)
                .textFieldStyle(.plain)
                .focused(focus)
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(mingCute: "xmark.circle.fill")
                        .foregroundStyle(ThemeColor.kIconSubtle)
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("清除搜索", comment: ""))
            }
        }
        .font(.system(size: SettingsMetrics.rowTitleSize))
        .environment(\.settingsInputFill, SolidWindowPalette.settingsSearchBackground(scheme))
        .settingsInputSurface(scheme: scheme, focused: focus.wrappedValue)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
    }
}
