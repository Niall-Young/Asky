import SwiftUI
import ToolService

/// Search changes start a new list. Result batches, refreshes and page cursors do not.
enum LauncherListSearch: Equatable {
    case results(query: String, input: String, filter: LauncherFilter, fileType: LauncherFileType,
                 folder: URL?, tags: Set<String>)
    case plugin(query: String, tags: Set<String>)
    case clipboard(revision: Int)
}

/// Each pane scrolls independently behind its fixed header and optional footer.
/// Scrolled content stays softly visible and progressively blurred beneath the
/// header and footer bands, while the scroll view itself stays unfiltered at
/// native Retina resolution so list rows remain 100% crisp.
struct LauncherScrollView<Content: View>: View {
    var headerHeight = LauncherLayout.inputHeight
    var topInset: CGFloat = 0
    var footerHeight: CGFloat = 0
    var origin: String?
    var search: LauncherListSearch?
    var continuousText = false
    var indicatorTrailingInset: CGFloat = 0
    var fadeLeadingInset: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var metrics = ScrollViewportMetrics()
    @State private var indicatorTarget = ScrollIndicatorTarget()
    @State private var scrollRevision = 0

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
        .id(scrollRevision)
        .scrollIndicators(.never)
        .onChange(of: search) { _, _ in
            // When a scrolled lazy stack shrinks to a few items it can leave every
            // replacement row unrealized even after the clip returns to zero.
            // Reset only a displaced viewport, leaving the field, ordinary typing
            // at the top and later provider batches or page loads untouched.
            let offset = indicatorTarget.scrollView?.contentView.bounds.minY ?? 0
            if abs(metrics.frame.minY) > 0.5 || abs(offset) > 0.5 { scrollRevision &+= 1 }
        }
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
