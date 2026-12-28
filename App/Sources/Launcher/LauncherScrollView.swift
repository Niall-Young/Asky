import SwiftUI

private struct LauncherScrollMetrics: Equatable, Sendable {
    var contentFrame: CGRect = .zero
    var viewportHeight: CGFloat = 0
}

enum LauncherScrollDefaults {
    static let fadeEnd: CGFloat = 0.16
}

/// Each pane scrolls independently behind its fixed header and optional footer.
/// Scrolled content stays softly visible and progressively blurred beneath the
/// header and footer bands, while the scroll view itself stays unfiltered at
/// native Retina resolution so list rows remain 100% crisp.
struct LauncherScrollView<Content: View>: View {
    var headerHeight = LauncherLayout.inputHeight
    var topInset: CGFloat = 0
    var footerHeight: CGFloat = 0
    var fadeEnd: CGFloat = LauncherScrollDefaults.fadeEnd
    var origin: String?
    var continuousText = false
    var indicatorTrailingInset: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var metrics = LauncherScrollMetrics()
    @State private var indicatorTarget = ScrollIndicatorTarget()

    private var topProgress: CGFloat {
        min(1, max(0, -metrics.contentFrame.minY) / 20)
    }

    private var bottomProgress: CGFloat {
        guard footerHeight > 0, metrics.viewportHeight > 0 else { return 0 }
        return min(1, max(0, metrics.contentFrame.maxY - metrics.viewportHeight) / 20)
    }

    private var topClearEnd: CGFloat {
        headerHeight * 0.06
    }

    private var topFadeEnd: CGFloat {
        headerHeight + min(8, headerHeight * 0.125) * topProgress
    }

    private var bottomFadeSpan: CGFloat {
        guard footerHeight > 0 else { return 0 }
        return footerHeight + min(10, footerHeight * 0.18) * bottomProgress
    }

    private var blurSpec: ScrollEdgeBlurSpec {
        // Match macOS native scroll-pocket restraint (~2.2-2.6 pt max at the rim) with
        // zero flat plateau and blur strictly bounded inside the header/footer chrome so
        // icons and text soften gently rather than smearing into a heavy fog.
        let topMaxRadius = min(2.6, headerHeight * 0.041) * topProgress
        let bottomMaxRadius = footerHeight > 0 ? min(1.8, footerHeight * 0.032) * bottomProgress : 0
        return ScrollEdgeBlurSpec(
            topSolidEnd: 0,
            topFadeEnd: headerHeight,
            topMaxRadius: topMaxRadius,
            bottomFadeHeight: footerHeight,
            bottomSolidHeight: 0,
            bottomMaxRadius: bottomMaxRadius
        )
    }

    private func maskStops(for height: CGFloat) -> [Gradient.Stop] {
        let edges = ScrollEdgeFade(frame: metrics.contentFrame, viewport: height, pinnedTop: true)
        let bottomStart = max(0, height - (footerHeight > 0 ? bottomFadeSpan : edges.bottom))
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
            // A preview without a footer still has an exposed lower edge.
            stops += edges.stops(height: height).dropFirst()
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
                .background(ScrollIndicatorProbe(target: indicatorTarget))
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
        .overlay {
            ScrollEdgeBlurOverlay(spec: blurSpec)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
            .padding(.trailing, indicatorTrailingInset)
            .accessibilityHidden(true)
        }
    }
}
