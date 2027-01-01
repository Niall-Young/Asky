import SwiftUI

/// Each pane scrolls independently behind its fixed header and optional footer.
/// Scrolled content stays softly visible and progressively blurred beneath the
/// header and footer bands, while the scroll view itself stays unfiltered at
/// native Retina resolution so list rows remain 100% crisp.
struct LauncherScrollView<Content: View>: View {
    var headerHeight = LauncherLayout.inputHeight
    var topInset: CGFloat = 0
    var footerHeight: CGFloat = 0
    var origin: String?
    var continuousText = false
    var indicatorTrailingInset: CGFloat = 0
    var fadeLeadingInset: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var metrics = ScrollViewportMetrics()
    @State private var indicatorTarget = ScrollIndicatorTarget()

    var body: some View {
        let overlap = headerHeight + topInset
        // PreviewDetailPane reserves a divider inset outside the stage. Scroll
        // through it, keeping the same spacing only at the end of the document.
        let dividerInset = continuousText && footerHeight == 0 ? topInset : 0
        ScrollView {
            content
                .padding(.top, overlap)
                .padding(.bottom, dividerInset)
                .overlay(alignment: .top) {
                    if let origin { Color.clear.frame(height: 0).id(origin) }
                }
                .background(ScrollIndicatorProbe(target: indicatorTarget))
                .onGeometryChange(for: ScrollViewportMetrics.self) { [headerHeight, footerHeight] geometry in
                    ScrollViewportMetrics(geometry, header: headerHeight, footer: footerHeight)
                } action: { metrics = $0 }
        }
        .scrollIndicators(.never)
        .scrollEdgeFade(metrics.fade, leadingInset: fadeLeadingInset)
        // Keep the covered band outside the scroll view's interactive bounds.
        .padding(.top, -overlap)
        .padding(.bottom, -dividerInset)
        .contentShape(Rectangle())
        .overlay {
            // Exclude the fixed chrome from both the content and its visible portion.
            GeometryReader { viewport in
                let height = viewport.size.height
                let total = metrics.frame.height - overlap - footerHeight
                if height > 0, total > height {
                    FadingScrollIndicator(offset: -metrics.frame.minY, viewport: height, total: total,
                                          axis: .vertical, target: indicatorTarget)
                        .frame(width: viewport.size.width, height: height)
                }
            }
            .padding(.bottom, footerHeight)
            .padding(.trailing, indicatorTrailingInset)
            .accessibilityHidden(true)
        }
    }
}
