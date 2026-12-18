import SwiftUI

/// Each pane scrolls independently behind its fixed header. Content stays faintly
/// visible and blurred beneath the header band while fading in smoothly as it
/// leaves the header; rows below the header always keep full contrast.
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
                // Keep content almost hidden beneath the header band, matching the
                // settings sidebar fade so rows do not ghost through the search field.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.12), location: fade * 0.30),
                    .init(color: .black.opacity(0.22), location: fade * 0.80),
                    .init(color: .black.opacity(0.32), location: fade * 0.90),
                    .init(color: .black, location: fade),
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

extension View {
    func launcherSearchBlur(headerHeight: CGFloat = LauncherLayout.inputHeight) -> some View {
        visualEffect { content, geometry in
            let center = geometry.frame(in: .scrollView).midY
            let depth = min(1, max(0, 1 - center / headerHeight))
            return content.blur(radius: 5 * depth)
        }
    }
}
