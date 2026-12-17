import SwiftUI

/// Each pane scrolls independently behind its fixed header. Only the first row of
/// travel changes the mask, so the resting first result stays at full contrast.
struct LauncherScrollView<Content: View>: View {
    var headerHeight = LauncherLayout.inputHeight
    var topInset: CGFloat = 0
    var footerHeight: CGFloat = 0
    var fadeEnd: CGFloat = 0.35
    var origin: String?
    var continuousText = false
    @ViewBuilder let content: Content
    @State private var contentFrame: CGRect = .zero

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
                let fade = min(bottom, headerHeight + travel) / height
                LinearGradient(stops: [
                    .init(color: .clear, location: fade * 0.20),
                    .init(color: .black.opacity(0.07), location: fade * 0.36),
                    .init(color: .black.opacity(0.20), location: fade * 0.52),
                    .init(color: .black.opacity(0.65), location: fade * 0.75),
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
                    LauncherScrollIndicator(offset: -contentFrame.minY, viewport: height, total: total)
                }
            }
            .padding(.bottom, footerHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct LauncherScrollIndicator: View {
    let offset: CGFloat
    let viewport: CGFloat
    let total: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var visible = false

    var body: some View {
        let track = max(0, viewport - 8)
        // Leave room to show movement even when only a few rows overflow.
        let fraction = min(0.85, viewport / total)
        let length = min(track, max(18, track * fraction))
        let progress = min(1, max(0, offset / (total - viewport)))
        Capsule()
            .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10))
            .frame(width: 4, height: length)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 2)
            .offset(y: 4 + progress * (track - length))
            .opacity(visible ? 1 : 0)
            .onChange(of: offset) { visible = true }
            .task(id: offset) {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                withAnimation(.easeOut(duration: 0.15)) { visible = false }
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
