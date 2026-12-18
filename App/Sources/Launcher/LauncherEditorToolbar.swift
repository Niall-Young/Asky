import SwiftUI
import Theme

/// Hover tooltip showing an editor toolbar action and its keyboard shortcut.
struct LauncherEditorToolbarTooltip: ViewModifier {
    let title: String
    let shortcut: String
    var alignment: Alignment = .top
    @State private var hovered = false
    @State private var visible = false
    @State private var showTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovered = inside
                showTask?.cancel()
                if inside {
                    showTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled, hovered else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                            visible = true
                        }
                    }
                } else {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.1)) {
                        visible = false
                    }
                }
            }
            .overlay(alignment: alignment) {
                if visible {
                    LauncherEditorTooltipBubble(title: title, shortcut: shortcut)
                        .fixedSize()
                        .offset(y: -34)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .onDisappear {
                showTask?.cancel()
                showTask = nil
                visible = false
            }
    }
}

extension View {
    func launcherEditorToolbarTooltip(title: String, shortcut: String, alignment: Alignment = .top) -> some View {
        modifier(LauncherEditorToolbarTooltip(title: title, shortcut: shortcut, alignment: alignment))
    }
}

struct LauncherEditorTooltipBubble: View {
    let title: String
    let shortcut: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
            Text(shortcut)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(SolidWindowPalette.cardBackground(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(SolidWindowPalette.cardBorder(scheme), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}

struct LauncherEditorToolbarButton<Label: View>: View {
    let title: String
    let shortcut: String
    var isActive = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 28, height: 28)
                .foregroundStyle(isActive ? ThemeColor.kText : ThemeColor.kIconSubtle)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.pressless)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ThemeColor.kInteractionHover)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
        .modifier(LauncherEditorToolbarTooltip(title: title, shortcut: shortcut, alignment: .topLeading))
        .accessibilityLabel(title)
        .accessibilityValue(shortcut)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}
