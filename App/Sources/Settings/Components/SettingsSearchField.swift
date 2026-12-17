import SwiftUI
import Theme

/// The surrounding menu or window supplies the surface, including while editing.
struct SettingsSearchField: View {
    nonisolated static let height: CGFloat = 44
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let placeholder: String
    let identifier: String
    var accessibilityLabel: String? = nil
    var horizontalInset: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            Image(mingCute: "magnifyingglass", size: 16)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(ThemeColor.kText)
                .focused(focus)
                .accessibilityLabel(accessibilityLabel ?? placeholder)
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button {
                    query = ""
                    focus.wrappedValue = true
                } label: {
                    Image(mingCute: "xmark.circle.fill", size: 14)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(L10n.text("清除搜索"))
                .accessibilityIdentifier(identifier + "-clear")
            }
        }
        .font(.system(size: SettingsMetrics.rowTitleSize))
        .padding(.horizontal, horizontalInset)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { focus.wrappedValue = true }
        }
    }
}

/// Fade only the scrolled content. Search, dividers and the underlying material stay clear.
struct SearchResultsScrollView<Content: View>: View {
    var topFade: CGFloat = 18
    var bottomFade: CGFloat = 0
    @ViewBuilder var content: () -> Content
    @State private var fades = EdgeInsets()

    var body: some View {
        let topLimit = topFade
        let bottomLimit = bottomFade
        ScrollView {
            content()
                .onGeometryChange(for: EdgeInsets.self) { content in
                    guard let viewport = content.bounds(of: .scrollView) else { return EdgeInsets() }
                    return EdgeInsets(
                        top: min(topLimit, max(0, viewport.minY)), leading: 0,
                        bottom: min(bottomLimit, max(0, content.size.height - viewport.maxY)), trailing: 0
                    )
                } action: { fades = $0 }
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black.opacity(0.2), .black.opacity(0.8), .black],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: fades.top)
                Color.black
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.8), location: 0.35),
                    .init(color: .black.opacity(0.2), location: 0.75),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: fades.bottom)
            }
        }
    }
}
