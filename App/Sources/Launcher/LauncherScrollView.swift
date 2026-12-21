import SwiftUI

private struct LauncherScrollMetrics: Equatable, Sendable {
    var contentFrame: CGRect = .zero
    var viewportHeight: CGFloat = 0
}

/// Each pane scrolls independently behind its fixed header and optional footer.
/// Scrolled content progressively softens and fades before reaching fixed chrome
/// text so rows never visually clash with the search bar or bottom actions,
/// while resting content remains 100% crisp.
struct LauncherScrollView<Content: View>: View {
    var headerHeight = LauncherLayout.inputHeight
    var topInset: CGFloat = 0
    var footerHeight: CGFloat = 0
    var fadeEnd: CGFloat = 0.35
    var origin: String?
    var continuousText = false
    @ViewBuilder let content: Content
    @State private var metrics = LauncherScrollMetrics()
    @State private var indicatorTarget = ScrollIndicatorTarget()

    private var topProgress: CGFloat {
        min(1, max(0, -metrics.contentFrame.minY) / 16)
    }

    private var bottomProgress: CGFloat {
        guard footerHeight > 0, metrics.viewportHeight > 0 else { return 0 }
        return min(1, max(0, metrics.contentFrame.maxY - metrics.viewportHeight) / 16)
    }

    private var topClearEnd: CGFloat {
        headerHeight * 0.44
    }

    private var topFadeEnd: CGFloat {
        headerHeight + min(8, headerHeight * 0.125) * topProgress
    }

    private var bottomFadeSpan: CGFloat {
        guard footerHeight > 0 else { return 0 }
        return footerHeight + min(14, footerHeight * 0.22) * bottomProgress
    }

    private var blurSpec: ScrollEdgeBlurSpec {
        let topMaxRadius = min(7.0, headerHeight * 0.11) * topProgress
        let bottomMaxRadius = footerHeight > 0 ? min(5.5, footerHeight * 0.10) * bottomProgress : 0
        return ScrollEdgeBlurSpec(
            topSolidEnd: topClearEnd,
            topFadeEnd: topFadeEnd,
            topMaxRadius: topMaxRadius,
            bottomFadeHeight: bottomFadeSpan,
            bottomSolidHeight: footerHeight > 0 ? footerHeight * fadeEnd : 0,
            bottomMaxRadius: bottomMaxRadius
        )
    }

    private func maskStops(for height: CGFloat) -> [Gradient.Stop] {
        let bottomStart = footerHeight > 0 ? max(0, height - bottomFadeSpan) : height
        let effectiveTopFadeEnd = min(bottomStart, topFadeEnd)
        var stops = ScrollEdgeFadeCurve.topHeaderStops(
            height: height,
            clearEnd: min(effectiveTopFadeEnd, topClearEnd),
            fadeEnd: effectiveTopFadeEnd
        )
        if footerHeight > 0 {
            let clearStartY = max(bottomStart, height - footerHeight * fadeEnd)
            stops += ScrollEdgeFadeCurve.bottomFooterStops(
                height: height,
                fadeStartY: bottomStart,
                clearStartY: clearStartY
            )
        } else {
            stops.append(.init(color: .black, location: 1))
        }
        return stops
    }

    var body: some View {
        let overlap = headerHeight + topInset
        ScrollView {
            content
                .padding(.top, overlap)
                .overlay(alignment: .top) {
                    if let origin { Color.clear.frame(height: 0).id(origin) }
                }
                .background {
                    ScrollIndicatorProbe(target: indicatorTarget)
                    ScrollEdgeBlurProbe(spec: blurSpec)
                }
                .onGeometryChange(for: LauncherScrollMetrics.self) { geometry in
                    LauncherScrollMetrics(
                        contentFrame: geometry.frame(in: .scrollView),
                        viewportHeight: geometry.bounds(of: .scrollView)?.height ?? 0
                    )
                } action: { metrics = $0 }
        }
        .scrollIndicators(.never)
        .mask {
            GeometryReader { geometry in
                let height = max(1, geometry.size.height)
                LinearGradient(stops: maskStops(for: height), startPoint: .top, endPoint: .bottom)
            }
        }
        // Keep the covered band outside the scroll view's interactive bounds.
        .padding(.top, -overlap)
        .contentShape(Rectangle())
        .overlay {
            // Exclude the fixed chrome from both the content and its visible portion.
            GeometryReader { viewport in
                let height = viewport.size.height
                let total = metrics.contentFrame.height - overlap - footerHeight
                if height > 0, total > height {
                    FadingScrollIndicator(offset: -metrics.contentFrame.minY, viewport: height, total: total,
                                          axis: .vertical, target: indicatorTarget)
                        .frame(width: viewport.size.width, height: height)
                }
            }
            .padding(.bottom, footerHeight)
            .accessibilityHidden(true)
        }
    }
}
