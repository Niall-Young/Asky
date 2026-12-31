import SwiftUI

/// The presenter owns dismissal, validation and submission. Read-only dialogs
/// can omit the primary action, and completed flows can omit Cancel.
struct DSSettingsDialogTemplate<Content: View>: View {
    let title: String
    let width: CGFloat
    var primaryTitle: String?
    var primaryDisabled = false
    var primaryLoading = false
    var primaryAction: (() -> Void)?
    var cancelTitle: String?
    let close: () -> Void
    var leadingLink: SettingsDialogLink?
    var secondaryAction: DSDialogAction?
    var uniformInset: CGFloat?
    @ViewBuilder var content: () -> Content

    var body: some View {
        DSFormDialog(title: title, width: width,
                     primaryTitle: primaryTitle, primaryDisabled: primaryDisabled, primaryLoading: primaryLoading,
                     primaryAction: primaryAction,
                     cancelTitle: cancelTitle, close: close, leadingLink: leadingLink,
                     secondaryAction: secondaryAction, uniformInset: uniformInset, content: content)
    }
}

struct SettingsDialogBackground: ViewModifier {
    let radius: CGFloat
    init(cornerRadius radius: CGFloat = DSRadius.xxl) { self.radius = radius }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = DSRadius.shape(radius)
        content
            .background {
                shape.fill(SolidWindowPalette.settingsDialogBackground(scheme))
                    .dsElevation(.floatingHUD)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                shape.strokeBorder(SolidWindowPalette.settingsDialogBorder(scheme, contrast: contrast),
                                   lineWidth: DSBorderWidth.regular)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}
