import SwiftUI
import ToolService

/// The action order is visual. Response indices stay attached to their original callbacks.
struct DSAlertDialog<Accessory: View>: View {
    let title: String
    var subtitle = ""
    var message = ""
    var isError = false
    var details: [String] = []
    var artwork: LauncherArtworkRequest?
    @State private var icon: NSImage?
    var width = DSSizing.alertWidth
    var surface: DSDialogSurface = .glass
    var bodyLimit = AppDialogLayout.maxBodyHeight
    var cancel: DSDialogAction?
    var alternatives: [DSDialogAction] = []
    var primary: DSDialogAction?
    let close: () -> Void
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            Image(nsImage: icon ?? NSApp.applicationIconImage)
                .resizable().interpolation(.high).scaledToFit()
                .task(id: artwork) {
                    icon = nil
                    guard let artwork else { return }
                    let result = await ToolService.loadAlertArtwork(for: artwork)
                    if !Task.isCancelled { icon = result?.icon }
                }
                .frame(width: DSSizing.alertIcon, height: DSSizing.alertIcon)
                .accessibilityHidden(true)
                .padding(.bottom, DSSpacing.md)

            ViewThatFits(in: .vertical) {
                explanation(.natural).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    // Let short hosts shrink only the card, keeping the heading and actions fixed.
                    if !details.isEmpty { explanation(.compact) }
                    // Even the heading can exceed the available height. Avoid nested scroll views.
                    AskyScrollView { explanation(.inline) }
                }
                .frame(height: bodyLimit)
            }
            .frame(maxHeight: bodyLimit)
            accessory()
            if primary != nil || cancel != nil || !alternatives.isEmpty {
                actions.padding(.top, DSSpacing.lg).layoutPriority(1)
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.top, DSSpacing.xl).padding(.bottom, DSSpacing.lg)
        .frame(width: width)
        .foregroundStyle(DSColor.Text.primary)
        .modifier(DSDialogMaterial(surface: surface))
        .background(DSDialogKeyboard(primary: primary, close: close))
        .accessibilityElement(children: .contain)
    }

    private enum DetailLayout { case natural, compact, inline }

    private func explanation(_ layout: DetailLayout) -> some View {
        VStack(spacing: DSSpacing.md) {
            VStack(spacing: subtitle.isEmpty ? DSSpacing.accessoryGap : DSSpacing.md) {
                VStack(spacing: DSSpacing.xxs) {
                    if !title.isEmpty {
                        DSLabel(title).dsTextStyle(.alertTitle, alignment: .center)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !subtitle.isEmpty {
                        DSLabel(subtitle).dsTextStyle(.caption, color: DSColor.Text.tertiary, alignment: .center)
                    }
                }
                if isError {
                    DSFeedback(message: message)
                } else if !message.isEmpty {
                    DSLabel(message).dsTextStyle(.alertBody, color: DSColor.Text.secondary, alignment: .center)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !details.isEmpty {
                let shape = DSRadius.shape(DSRadius.md)
                Group {
                    switch layout {
                    case .natural:
                        ViewThatFits(in: .vertical) {
                            detailRows.fixedSize(horizontal: false, vertical: true)
                            detailScroll
                        }
                        .frame(maxHeight: DSSizing.alertDetailLimit)
                    case .compact:
                        detailScroll.frame(idealHeight: DSSizing.cellSingleHeight, maxHeight: DSSizing.alertDetailLimit)
                    case .inline:
                        detailRows
                    }
                }
                .background(DSColor.Surface.alertDetail, in: shape)
                .clipShape(shape)
                .accessibilityIdentifier("app-dialog-details")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var detailScroll: some View {
        AskyScrollView { detailRows }.frame(idealHeight: DSSizing.alertDetailLimit)
    }

    private var detailRows: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            ForEach(details.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle().fill(DSColor.Border.subtle).frame(height: DSBorderWidth.regular)
                        .accessibilityHidden(true)
                }
                DSLabel(details[index])
                    .dsTextStyle(.alertBody, color: index == 0 ? DSColor.Text.primary : DSColor.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DSSpacing.md)
    }

    @ViewBuilder private var actions: some View {
        if alternatives.isEmpty {
            HStack(spacing: DSSpacing.sm) {
                if let cancel { button(cancel) }
                if let primary { button(primary, prominent: true) }
            }
        } else {
            VStack(spacing: DSSpacing.sm) {
                if let primary { button(primary, prominent: true) }
                ForEach(alternatives, id: \.identifier) { button($0) }
                if let cancel { button(cancel) }
            }
        }
    }

    private func button(_ action: DSDialogAction, prominent: Bool = false) -> some View {
        let destructivePrimary = action.isDestructive
        let style: DSButton.Style = prominent ? (destructivePrimary ? .alertDestructive : .alertPrimary) : .alertSecondary
        return DSButton(title: action.title, style: style,
                        loading: action.loading, action: action.invoke)
            .dialogAction(action, submit: prominent, expands: true)
    }
}

/// Single-line editors occupy the entire content width without form row or card chrome.
struct DSAlertInput<Field: View>: View {
    let title: String
    var surface: DSDialogSurface = .settings
    let primaryTitle: String
    var primaryDisabled = false
    var busy = false
    let submit: () -> Void
    let close: () -> Void
    @ViewBuilder var field: () -> Field

    var body: some View {
        DSAlertDialog(title: title, width: DSSizing.inputAlertWidth, surface: surface,
                      cancel: DSDialogAction(title: L10n.text("取消"), identifier: "settings-dialog-close", perform: close),
                      primary: DSDialogAction(title: primaryTitle, identifier: "settings-dialog-submit",
                          shortcut: .enter, disabled: primaryDisabled, loading: busy, perform: submit),
                      close: close) {
            field().frame(maxWidth: .infinity).padding(.top, DSSpacing.md)
        }
    }
}
