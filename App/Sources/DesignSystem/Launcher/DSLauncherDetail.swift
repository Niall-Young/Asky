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
        .padding(DSSpacing.md)
    }
}
