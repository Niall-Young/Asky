import AppKit
import SwiftUI
import Theme

struct SettingsSearchField: View {
    enum Surface {
        case settings
        case menu(horizontalInset: CGFloat)
    }

    nonisolated static let menuHeight: CGFloat = 44
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let placeholder: String
    let identifier: String
    var accessibilityLabel: String? = nil
    let surface: Surface

    var body: some View {
        Group {
            switch surface {
            case .settings:
                field(clearIconSize: 16)
                    .padding(.horizontal, 12)
                    .frame(height: SettingsMetrics.controlHeight)
                    .nativeGlassBackground(in: Capsule())
                    .overlay {
                        if focus.wrappedValue {
                            Capsule().strokeBorder(SettingsPalette.focusBorder(scheme, contrast: contrast))
                                .allowsHitTesting(false)
                        }
                    }
            case .menu(let inset):
                field(clearIconSize: 14)
                    .padding(.horizontal, inset)
                    .frame(height: Self.menuHeight)
            }
        }
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { focus.wrappedValue = true }
        }
    }

    private func field(clearIconSize: CGFloat) -> some View {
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
                    Image(mingCute: "xmark.circle.fill", size: clearIconSize)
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
        .frame(maxWidth: .infinity)
    }
}

/// The page owns its filter. An active filter stays visible while editing a result.
struct SettingsPageSearch: View {
    #if DEBUG
    // Offscreen hosting views don't expose SwiftUI buttons in their accessibility tree.
    static var onSearchButton: ((String, CGRect, @escaping () -> Void) -> Void)?
    #endif

    @Binding var query: String
    let prompt: String
    let identifier: String
    @State private var expanded = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fieldWidth: CGFloat {
        let width = (prompt as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: SettingsMetrics.rowTitleSize)
        ]).width
        return max(SettingsMetrics.searchFieldWidth, ceil(width) + 60)
    }

    private func expand() { expanded = true }

    var body: some View {
        let open = expanded || !query.isEmpty
        let size = SettingsMetrics.controlHeight
        ZStack(alignment: .trailing) {
            if open {
                SettingsSearchField(query: $query, focus: $focused, placeholder: prompt,
                                    identifier: identifier, surface: .settings)
                    .onAppear { focused = true }
                    .onExitCommand {
                        query = ""
                        focused = false
                        expanded = false
                    }
            } else {
                Button(action: expand) {
                    Image(mingCute: "magnifyingglass", size: 16)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .frame(width: size, height: size)
                }
                .buttonStyle(GlassCircleButtonStyle())
                .help(prompt)
                .accessibilityLabel(prompt)
                .accessibilityIdentifier(identifier + "-open")
                #if DEBUG
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    Self.onSearchButton?(identifier, frame, expand)
                }
                #endif
            }
        }
        .frame(width: open ? fieldWidth : size, height: size, alignment: .trailing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: open)
        .onChange(of: query.isEmpty && !focused) { _, idle in
            if idle { expanded = false }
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
        // Cover the entire viewport, including empty space above underlying text fields.
        .actionArrowCursor()
    }
}
