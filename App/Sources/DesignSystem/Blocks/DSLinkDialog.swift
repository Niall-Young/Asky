import SwiftUI

struct DSLinkDialog: View {
    let original: String
    let surface: DSDialogSurface
    var busy = false
    let submit: (String) -> Void
    let close: () -> Void
    @State private var draft: String?

    private var normalized: String? {
        let value = (draft ?? original).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return original.isEmpty ? nil : "" }
        return RichTextFormatting.normalizedURL(value)
    }

    var body: some View {
        DSAlertInput(title: L10n.text("插入链接", table: .snippets), surface: surface,
                     primaryTitle: L10n.text("确定"), primaryDisabled: normalized == nil, busy: busy,
                     submit: { if let normalized { submit(normalized) } }, close: close) {
            DSInput(text: Binding(get: { draft ?? original }, set: { draft = $0 }),
                    placeholder: "https://example.com")
                .accessibilityLabel(L10n.text("输入链接地址", table: .snippets)).disabled(busy)
        }
    }
}
