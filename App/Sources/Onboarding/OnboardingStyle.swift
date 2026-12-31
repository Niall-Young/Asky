import SwiftUI

struct OnboardingTitle: View {
    let title: String
    let detail: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .modifier(OnboardingHeading())
                .foregroundStyle(SolidWindowPalette.onboardingTitle(scheme, contrast: contrast))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding-title")
            DSLabel(detail)
                .dsTextStyle(.dialogTitle, color: SolidWindowPalette.onboardingDetail(scheme, contrast: contrast))
                .accessibilityIdentifier("onboarding-detail")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct OnboardingHeading: ViewModifier {
    @Environment(\.displayScale) private var scale
    func body(content: Content) -> some View {
        let font = NSFont.systemFont(ofSize: 28, weight: .semibold)
        let line = font.pointSize + 8
        let text = content.font(Font(font))
        if #available(macOS 26, *) {
            let adjustment = ceil(font.ascender) - (line + font.capHeight) / 2
            text.lineHeight(.exact(points: line)).baselineOffset((adjustment * scale).rounded() / scale)
        } else {
            let extra = max(0, line - (font.ascender - font.descender + font.leading))
            text.lineSpacing(extra).padding(.vertical, extra / 2)
        }
    }
}

private struct OnboardingCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = DSRadius.shape(DSRadius.xxl)
        let dark = scheme == .dark
        content.background {
            if opaque || contrast == .increased {
                shape.fill(SolidWindowPalette.cardBackground(scheme))
            } else {
                shape.fill(.ultraThinMaterial).opacity(0.25)
                shape.fill(SolidWindowPalette.onboardingPanel(scheme))
                    .shadow(color: .black.opacity(dark ? 0.20 : 0.09), radius: 26, y: 8)
            }
            shape.strokeBorder(.white.opacity(dark ? 0.11 : 1), lineWidth: 1)
        }
    }
}

extension View {
    func onboardingCard() -> some View { modifier(OnboardingCard()) }
}

struct OnboardingAction: View {
    let title: String
    var prominent = false
    var showsReturn = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let shape = DSRadius.shape(DSRadius.xl)
        let ink = prominent ? (scheme == .dark ? Color.black : .white) : DSColor.Text.primary
        Button(action: action) {
            HStack(spacing: 8) {
                DSLabel(title).dsTextStyle(.dialogTitle, color: ink)
                if showsReturn {
                    DSKeycaps(shortcut: "↩")
                        .environment(\.colorScheme, prominent ? (scheme == .dark ? .light : .dark) : scheme)
                        .opacity(0.72)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize()
            .padding(.leading, 19)
            .padding(.trailing, showsReturn ? 11 : 19)
            .frame(height: 44)
            .background {
                OnboardingGlass(shape: shape)
                if prominent {
                    shape.fill(LinearGradient(colors: scheme == .dark ? [.white, .white.opacity(0.86)]
                                             : [.black.opacity(0.94), .black.opacity(0.85)],
                                             startPoint: .top, endPoint: .bottom))
                }
                if hovered { shape.fill(ink.opacity(0.06)) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
    }
}

/// AppKit supplies the active/inactive artwork and native hover glyphs.
struct OnboardingWindowButtons: NSViewRepresentable {
    let close: () -> Void

    final class Coordinator: NSObject {
        var close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        @objc func performClose() { close() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(close: close) }

    func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 9
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = NSWindow.standardWindowButton(type, for: [.titled, .closable]) else { continue }
            button.isEnabled = type == .closeButton
            if type == .closeButton {
                button.target = context.coordinator
                button.action = #selector(Coordinator.performClose)
                button.setAccessibilityIdentifier("onboarding-close")
            }
            stack.addArrangedSubview(button)
        }
        return stack
    }

    func updateNSView(_ nsView: NSStackView, context: Context) {
        context.coordinator.close = close
    }
}

/// Compact grant and connection actions share a neutral and a verified state.
struct OnboardingStatusAction: View {
    let title: String
    let positive: Bool
    var busy = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = DSRadius.shape(DSRadius.md)
        Button(action: action) {
            DSLabel(title)
                .dsTextStyle(.button, color: positive ? DSColor.Text.success : DSColor.Text.primary)
                .lineLimit(1).minimumScaleFactor(12.0 / 14)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .opacity(busy ? 0 : 1)
                .overlay { if busy { SettingsActivityIndicator() } }
                .background {
                    if positive {
                        shape.fill(DSColor.Text.success.opacity(scheme == .dark ? 0.16 : 0.11))
                    } else {
                        shape.fill(SettingsActionPhase(pressed: false, hovered: hovered)
                            .fill(scheme, surface: .card, opaque: false))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .disabled(busy)
    }
}
