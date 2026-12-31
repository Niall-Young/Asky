import SwiftUI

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

enum DSDialogSurface { case settings, glass, window }

enum DSDialogShortcut {
    case none, enter, commandReturn
    var keys: String? {
        switch self {
        case .none: nil
        case .enter: "↩"
        case .commandReturn: "⌘ ↩"
        }
    }

    func matches(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .none: false
        case .enter: modifiers.isEmpty
        case .commandReturn: modifiers == .command
        }
    }
}

struct DSDialogAction {
    let title: String
    let identifier: String
    var shortcut: DSDialogShortcut = .none
    var disabled = false
    var loading = false
    var isDestructive = false
    let perform: () -> Void

    func invoke() {
        if !disabled && !loading { perform() }
    }
}

struct DSDialogShell<Fields: View>: View {
    let title: String
    let width: CGFloat
    var surface: DSDialogSurface = .settings
    var cancel: DSDialogAction?
    var primary: DSDialogAction?
    let close: () -> Void
    var leading: AnyView?
    var uniformInset: CGFloat?
    var bodyLimit: CGFloat = SettingsMetrics.windowInitialSize.height
    @ViewBuilder var content: () -> Fields

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.none) {
            if !title.isEmpty {
                DSLabel(title).dsTextStyle(.dialogTitle, color: DSColor.Text.secondary)
                    .lineLimit(3).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, uniformInset ?? DSSpacing.xl).padding(.top, DSSpacing.lg)
                    .layoutPriority(1)
            }
            ViewThatFits(in: .vertical) {
                fields.fixedSize(horizontal: false, vertical: true)
                AskyScrollView { fields }.frame(idealHeight: bodyLimit)
            }
            .frame(maxHeight: bodyLimit)
            Rectangle().fill(DSColor.Border.divider).frame(height: DSBorderWidth.regular)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DSSpacing.sm) {
                    leading
                    Spacer(minLength: DSSpacing.none)
                    actions
                }
                VStack(alignment: .trailing, spacing: DSSpacing.sm) {
                    leading
                    actions
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(uniformInset ?? DSSpacing.md).layoutPriority(1)
        }
        .frame(width: width)
        .dsGeometrySample("dialog")
        .font(Font(DSTypography.Token.body.font))
        .foregroundStyle(DSColor.Text.primary)
        .modifier(DSDialogMaterial(surface: surface))
        .background(DSDialogKeyboard(primary: primary, close: close))
        .accessibilityElement(children: .contain)
    }

    private var fields: some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, uniformInset ?? DSSpacing.xl).padding(.vertical, DSSpacing.lg)
    }

    @ViewBuilder private var actions: some View {
        if let cancel {
            DSButton(title: cancel.title, style: .dialogCancel, action: cancel.invoke)
                .dialogAction(cancel, submit: false)
        }
        if let primary {
            DSButton(title: primary.title, style: .dialogSubmit, loading: primary.loading,
                     dialogShortcut: primary.shortcut, destructiveSubmit: primary.isDestructive, action: primary.invoke)
                .dialogAction(primary, submit: true)
        }
    }
}

struct DSDialogMaterial: ViewModifier {
    let surface: DSDialogSurface
    @ViewBuilder func body(content: Content) -> some View {
        switch surface {
        case .settings: content.modifier(SettingsDialogBackground())
        case .glass:
            content.nativeGlassBackground(in: DSRadius.shape(DSRadius.xxl), followsLiquidGlassSetting: true)
                .dsElevation(.floatingHUD)
        case .window: content
        }
    }
}

extension View {
    func dialogAction(_ action: DSDialogAction, submit: Bool, expands: Bool = false) -> some View {
        fixedSize(horizontal: !expands, vertical: true)
            .accessibilityIdentifier(action.identifier)
            .background(FormButtonAnchor(identifier: action.identifier, action: action.invoke))
            #if DEBUG
            .background { DSDialogActionProbe(title: action.title, submit: submit, action: action.invoke) }
            #endif
            .dsInteractionLocked(action.loading)
            .disabled(action.disabled || action.loading)
    }
}
