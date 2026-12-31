import SwiftUI

struct DSLauncherListDetail<ListContent: View, Detail: View>: View {
    var footerHeight = DSLauncherSizing.footer
    @ViewBuilder let list: ListContent
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            list.frame(width: DSLauncherSizing.list).dsMetrics()
            DSColor.Launcher.divider.frame(width: DSBorderWidth.regular)
                .padding(.top, DSSpacing.md).padding(.bottom, footerHeight + DSSpacing.md)
            detail
        }
    }
}

// Keep the existing fixed stage and independently scrolling metadata viewport.
typealias DSLauncherPreviewStage<Preview: View, Metadata: View> = PreviewDetailPane<Preview, Metadata>
typealias DSLauncherMetadataTable = PreviewInformation

struct DSLauncherGrid<Content: View>: View {
    var columns = 4
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.sm),
                                 count: max(1, columns)), spacing: DSSpacing.none) { content }
    }
}

struct DSLauncherIconPicker: View {
    let symbols: [String]
    let selected: String
    var inset = DSSpacing.md
    let select: (String) -> Void

    var body: some View {
        let cell = DSLauncherSizing.pickerCell
        let gap = DSLauncherSizing.pickerGap
        let count = DSLauncherSizing.pickerColumns
        let shape = DSRadius.shape(DSRadius.md)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: gap), count: count), spacing: gap) {
            ForEach(symbols, id: \.self) { choice in
                Button { select(choice) } label: {
                    Image(mingCute: choice, size: DSSizing.compactIcon)
                        .frame(width: cell, height: cell)
                        .background(choice == selected ? DSColor.Launcher.selected : Color.clear, in: shape)
                        .contentShape(shape).glassHoverFeedback(in: shape)
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("quicklink-icon-" + choice)
                .accessibilityLabel(choice)
                .accessibilityAddTraits(choice == selected ? .isSelected : [])
            }
        }
        .foregroundStyle(DSColor.Text.primary)
        .frame(width: CGFloat(count) * (cell + gap) - gap)
        .padding(inset)
    }
}

/// Reuse the form panel’s glass/fallback hosting and dismissal with the anchored menu metrics.
struct DSAnchoredMenu: View {
    let title: String
    let symbols: [String]
    @Binding var selection: String
    var variant: DSFieldVariant = .settings
    @State private var anchor = ChatBubbleAnchorBox()
    @Environment(\.formPickerOverlay) private var picker
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glassOverride

    var body: some View {
        let symbol = MingCute.resolvedSymbol(selection, fallback: symbols.first ?? "rectangle")
        DSFieldButton(title: title, icon: symbol, variant: variant) {
            guard let view = anchor.view, let picker else { return }
            let inset = SettingsChoiceLayout.menuPadding
            let rows = ceil(CGFloat(symbols.count) / CGFloat(DSLauncherSizing.pickerColumns))
            let height = rows * (DSLauncherSizing.pickerCell + DSLauncherSizing.pickerGap)
                - DSLauncherSizing.pickerGap + 2 * inset
            let binding = $selection
            picker.togglePicker(id: title, anchor: view, scheme: scheme, glassOverride: glassOverride,
                                preferredSize: CGSize(width: 0, height: height),
                                cornerRadius: DSRadius.popover,
                                content: DSLauncherIconPicker(symbols: symbols, selected: symbol, inset: inset) { [weak picker] value in
                binding.wrappedValue = value
                picker?.dismiss()
            })
        }
        .background(ChatBubbleAnchorReader(box: anchor).allowsHitTesting(false))
    }
}
