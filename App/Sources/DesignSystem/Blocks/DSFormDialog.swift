import SwiftUI

/// The presenter owns dismissal, validation and submission. Read-only dialogs
/// can omit the primary action, and completed flows can omit Cancel.
struct DSFormDialog<Content: View>: View {
    let title: String
    let width: CGFloat
    var primaryTitle: String?
    var primaryDisabled = false
    var primaryLoading = false
    var destructivePrimary = false
    var primaryAction: (() -> Void)?
    var cancelTitle: String?
    let close: () -> Void
    var leadingLink: SettingsDialogLink?
    var secondaryAction: DSDialogAction?
    var uniformInset: CGFloat?

    @ViewBuilder var content: () -> Content

    var body: some View {
        let cancel = cancelTitle.map { DSDialogAction(title: $0, identifier: "settings-dialog-close", perform: close) }
        DSDialogShell(title: title, width: width, cancel: secondaryAction ?? cancel, primary: primary,
                      close: close, leading: leadingLink.map { AnyView($0) }, uniformInset: uniformInset) {
            VStack(alignment: .leading, spacing: DSSpacing.sectionGap, content: content)
                .environment(\.dsSettingsDialog, true)
                .alignHorizontalFormLabels()
        }
    }

    private var primary: DSDialogAction? {
        guard let primaryTitle, let primaryAction else { return nil }
        return DSDialogAction(title: primaryTitle, identifier: "settings-dialog-submit",
                              shortcut: .commandReturn, disabled: primaryDisabled,
                              loading: primaryLoading, isDestructive: destructivePrimary, perform: primaryAction)
    }
}
