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
                    TooltipBubble(text: title, shortcut: shortcut)
                        .fixedSize()
                        .offset(y: -34)
                        .transition(.opacity)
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

struct LauncherEditorToolbarButton: View {
    let title: String
    let shortcut: String
    let icon: String
    let isActive: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(mingCute: icon, size: 16)
                .frame(width: 28, height: 28)
                .foregroundStyle(isActive ? ThemeColor.kText : ThemeColor.kIconSubtle)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? ThemeColor.kBackgroundSelected : ThemeColor.kInteractionHover)
                        .opacity(isActive || hovered ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.pressScale)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .onHover { hovered = $0 }
        .modifier(LauncherEditorToolbarTooltip(title: title, shortcut: shortcut, alignment: .topLeading))
        .accessibilityLabel(title)
        .accessibilityValue(shortcut)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

struct LauncherEditorTokenButton: View {
    let tokens: [PluginFields.Token]
    let searchPlaceholder: String
    @Binding var focused: Bool
    let editor: () -> NSTextView?
    @State private var tokenAnchor = SettingsChoiceAnchorBox()

    private var tokenMenuTitle: String { L10n.text("插入占位符", table: .snippets) }

    var body: some View {
        SettingsChoice(actionTitle: tokenMenuTitle,
            options: tokens.map { ($0.text, $0.title) },
            searchPlaceholder: searchPlaceholder,
            searchKeywords: Dictionary(tokens.map { ($0.text, $0.keywords) }, uniquingKeysWith: { a, _ in a }),
            triggerLabel: AnyView(
                Image(mingCute: "text.token", size: 16)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: 28, height: 28)
            ),
            anchorBox: tokenAnchor,
            preferUpward: true,
            onSelect: { token in
                guard let editor = editor() else { return }
                focused = true
                editor.insertText(token, replacementRange: editor.selectedRange())
            },
            onDismiss: {
                if focused, let editor = editor(), let window = editor.window, window.isKeyWindow {
                    window.makeFirstResponder(editor)
                }
            })
            .launcherEditorToolbarTooltip(title: tokenMenuTitle, shortcut: LauncherTokenMenu.shortcut.label, alignment: .topTrailing)
            .accessibilityLabel(tokenMenuTitle)
            .onReceive(NotificationCenter.default.publisher(for: LauncherTokenMenu.openNotification)) { _ in
                guard let editor = editor(), focused || editor.window?.firstResponder === editor else { return }
                tokenAnchor.view?.openMenu()
            }
    }
}
