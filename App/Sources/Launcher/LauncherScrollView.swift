import SwiftUI

/// Each pane scrolls independently behind its fixed header. Content stays faintly
/// visible beneath the header band while fading in smoothly as it leaves the
/// header; rows below the header always keep full contrast.
struct LauncherScrollView<Content: View>: View {
    var headerHeight = LauncherLayout.inputHeight
    var topInset: CGFloat = 0
    var footerHeight: CGFloat = 0
    var fadeEnd: CGFloat = 0.35
    var origin: String?
    var continuousText = false
    @ViewBuilder let content: Content
    @State private var contentFrame: CGRect = .zero
    @State private var indicatorTarget = ScrollIndicatorTarget()

    private var travel: CGFloat {
        min(LauncherLayout.rowHeight, max(0, -contentFrame.minY))
    }

    /// Slow ramp under the search text, accelerating smoothly to full contrast
    /// exactly at the header's lower edge so rows never snap opaque as they leave.
    private func headerFadeStops(fade: CGFloat) -> [Gradient.Stop] {
        (0...10).map { step in
            let t = CGFloat(step) / 10
            let ramp = max(0, (t - 0.5) / 0.5)
            let opacity = 0.2 * t + 0.8 * ramp * ramp
            return .init(color: .black.opacity(opacity), location: fade * t)
        }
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
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .scrollView)
                } action: { contentFrame = $0 }
        }
        .scrollIndicators(.never)
        .overlay(alignment: .top) {
            // Keep selectable text in one native view. Blur only the area behind the
            // header instead of blurring the entire paragraph as it scrolls.
            if continuousText {
                Rectangle().fill(.ultraThinMaterial)
                    .frame(height: headerHeight)
                    .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    .opacity(min(1, travel / 12))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .mask {
            GeometryReader { geometry in
                let height = max(1, geometry.size.height)
                let bottomInset = footerHeight > 0 ? footerHeight + max(0, height - overlap) * 0.06 : 0
                let bottom = max(0, height - bottomInset)
                let fade = min(bottom, headerHeight) / height
                LinearGradient(stops: headerFadeStops(fade: fade) + [
                    .init(color: .black, location: bottom / height),
                    .init(color: footerHeight > 0 ? .clear : .black,
                          location: max(0, 1 - footerHeight * fadeEnd / height))
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        // Keep the covered band outside the scroll view's interactive bounds.
        .padding(.top, -overlap)
        .contentShape(Rectangle())
        .overlay {
            // Exclude the fixed chrome from both the content and its visible portion.
            GeometryReader { viewport in
                let height = viewport.size.height
                let total = contentFrame.height - overlap - footerHeight
                if height > 0, total > height {
                    FadingScrollIndicator(offset: -contentFrame.minY, viewport: height, total: total,
                                          axis: .vertical, target: indicatorTarget)
                        .frame(width: viewport.size.width, height: height)
                }
            }
            .padding(.bottom, footerHeight)
            .accessibilityHidden(true)
        }
    }
}
