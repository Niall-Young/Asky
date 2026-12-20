import SwiftUI
import Theme

/// Two-column information below a preview.
struct PreviewInformation: View {
    struct Row {
        let label: String
        let value: AnyView

        init(_ label: String, @ViewBuilder value: () -> some View) {
            self.label = label
            self.value = AnyView(value())
        }
    }

    private let rows: [Row]
    private let labelWidth: CGFloat?

    init(rows: [Row], labelWidth: CGFloat? = nil) {
        self.rows = rows
        self.labelWidth = labelWidth
    }

    init(_ rows: Row?...) {
        self.init(rows: rows.compactMap { $0 })
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                HStack(spacing: 24) {
                    if let labelWidth {
                        Text(row.label).lineLimit(1).frame(width: labelWidth, alignment: .leading).help(row.label)
                    } else {
                        Text(row.label).fixedSize(horizontal: true, vertical: false)
                    }
                    row.value
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .background {
                    if !index.isMultiple(of: 2) {
                        // Extend into the gaps without moving the text or resizing the preview.
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(ThemeColor.kBackgroundNeutral.opacity(0.65))
                            .padding(.horizontal, -LauncherLayout.rowHorizontalPadding)
                            .padding(.vertical, -6)
                    }
                }
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kTextSubtlest)
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }
}
