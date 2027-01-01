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
