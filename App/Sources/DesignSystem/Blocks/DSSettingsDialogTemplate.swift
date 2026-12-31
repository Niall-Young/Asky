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
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.none) {
            if !title.isEmpty {
                DSLabel(title).dsTextStyle(.dialogTitle, color: DSColor.Text.secondary)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, DSSpacing.xl).padding(.top, DSSpacing.lg)
            }
            VStack(alignment: .leading, spacing: DSSpacing.sectionGap, content: content)
                .environment(\.dsSettingsDialog, true)
                .alignHorizontalFormLabels()
                .padding(.horizontal, DSSpacing.xl)
                .padding(.vertical, DSSpacing.lg)
            Rectangle().fill(DSColor.Border.divider).frame(height: DSBorderWidth.regular)
                .accessibilityHidden(true)
            HStack(spacing: DSSpacing.sm) {
                leadingLink
                Spacer(minLength: DSSpacing.none)
                if let cancelTitle {
                    DSButton(title: cancelTitle, style: .dialogCancel, action: close)
                        .accessibilityIdentifier("settings-dialog-close")
                        .keyboardShortcut(.cancelAction)
                        #if DEBUG
                        .background { DSDialogActionProbe(title: cancelTitle, submit: false, action: close) }
                        #endif
                }
                if let primaryTitle, let primaryAction {
                    DSButton(title: primaryTitle, style: .dialogSubmit, loading: primaryLoading, action: primaryAction)
                        .accessibilityIdentifier("settings-dialog-submit")
                        .keyboardShortcut(.return, modifiers: .command)
                        #if DEBUG
                        .background { DSDialogActionProbe(title: primaryTitle, submit: true, action: primaryAction) }
                        #endif
                        .dsInteractionLocked(primaryLoading).disabled(primaryDisabled && !primaryLoading)
                }
            }
            .padding(.horizontal, DSSpacing.md).padding(.vertical, DSSpacing.md)
        }
        .frame(width: width)
        .dsGeometrySample("dialog")
        .font(Font(DSTypography.Token.body.font))
        .foregroundStyle(DSColor.Text.primary)
        .modifier(SettingsDialogBackground())
        .onExitCommand(perform: close)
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

#if DEBUG
/// Unordered windows can omit SwiftUI buttons from the accessibility tree.
/// Expose the same bounds, enabled state and action only in the regression host.
private struct DSDialogActionProbe: View {
    let title: String
    let submit: Bool
    let action: () -> Void
    var body: some View {
        if DSDialogActionView.isProbing {
            Probe(title: title, submit: submit, action: action).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private struct Probe: NSViewRepresentable {
        let title: String
        let submit: Bool
        let action: () -> Void
        func makeNSView(context: Context) -> DSDialogActionView { DSDialogActionView() }
        func updateNSView(_ view: DSDialogActionView, context: Context) {
            view.title = title
            view.submit = submit
            view.action = context.environment.isEnabled ? action : nil
        }
    }
}

final class DSDialogActionView: NSView {
    static var isProbing = false
    var title = ""
    var submit = false
    var action: (() -> Void)?
}
#endif
