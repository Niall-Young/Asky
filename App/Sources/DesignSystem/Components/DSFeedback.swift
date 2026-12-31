import SwiftUI
import Observation

enum StatusToastKind: Equatable {
    case neutral
    case success
    case warning
    case error
    case loading

    var symbol: String? {
        switch self {
        case .neutral: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .error: "xmark.circle.fill"
        case .loading: nil
        }
    }

    var accent: Color {
        switch self {
        case .neutral, .loading: DSColor.Icon.secondary
        case .success: DSColor.Icon.success
        case .warning: DSColor.Icon.warning
        case .error: DSColor.Icon.danger
        }
    }
}

@MainActor @Observable
final class ToastActionPointer {
    var inside = false
}

extension View {
    /// Keep one-line feedback stable as actions appear.
    func statusToastLayout(hasAction: Bool = false) -> some View {
        frame(minHeight: StatusToastLayout.contentHeight)
            .padding(.leading, StatusToastLayout.horizontalPadding)
            .padding(.trailing, hasAction ? StatusToastLayout.inset : StatusToastLayout.horizontalPadding)
            .padding(.vertical, StatusToastLayout.inset)
    }
}

/// A floating HUD owns glass only when it is embedded in another window.
/// Inline messages leave the existing form, card or dialog surface intact.
struct DSFeedback: View {
    enum Surface { case inline, overlay, panel }
    struct Action {
        let title: String
        var shortcut = ""
        var focused = false
        let perform: () -> Void
    }

    let message: String
    var kind: StatusToastKind = .error
    var actions: [Action] = []
    var surface: Surface = .inline
    var messageStyle: DSTypography.Token?
    var pointer: ToastActionPointer?
    var fittedShape: DSRadius.Feedback?
    @Environment(\.locale) private var locale

    static func displayMessage(_ message: String, locale: Locale) -> String {
        guard locale.language.languageCode?.identifier == "zh" else { return message }
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("。") { text.removeLast() }
        return text
    }

    var body: some View {
        if surface == .inline {
            if actions.isEmpty {
                label
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DSSpacing.md) {
                        label
                        controls
                    }.fixedSize()
                    stack
                }
            }
        } else if let fittedShape {
            floating(fittedShape)
        } else if actions.count > 1 || message.contains(where: \.isNewline) {
            floating(.expanded)
        } else {
            ViewThatFits(in: .horizontal) {
                floating(.compact).fixedSize()
                floating(.expanded)
            }
        }
    }

    @ViewBuilder private func floating(_ shape: DSRadius.Feedback) -> some View {
        let content = Group {
            if shape.circular {
                let hasAction = !actions.isEmpty
                HStack(spacing: StatusToastLayout.gap) {
                    label.lineLimit(1)
                        .frame(maxWidth: fittedShape == nil ? nil : .infinity, alignment: .leading)
                    if let action = actions.first {
                        ToastActionButton(item: action, pointer: pointer)
                    }
                }
                .statusToastLayout(hasAction: hasAction)
            } else {
                stack.padding(StatusToastLayout.cardInset)
            }
        }
        if surface == .panel {
            content.windowSurfaceBackground(in: shape.shape)
        } else {
            content.dsBackdropBlur(.liquidGlassFloating, in: shape.shape)
        }
    }

    private var stack: some View {
        VStack(alignment: .trailing, spacing: DSSpacing.sm) {
            label.frame(maxWidth: actions.isEmpty ? nil : .infinity, alignment: .leading)
            if !actions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DSSpacing.accessoryGap) { controls }.fixedSize()
                    VStack(alignment: .trailing, spacing: DSSpacing.accessoryGap) { controls }
                }
            }
        }
    }

    private var label: some View {
        let style = messageStyle ?? (surface == .inline ? .body : .feedback)
        return HStack(alignment: .top, spacing: DSSpacing.sm) {
            Group {
                if let symbol = kind.symbol {
                    Image(systemName: symbol).resizable().scaledToFit()
                        .frame(width: DSSizing.compactIcon, height: DSSizing.compactIcon)
                        .foregroundStyle(kind.accent)
                } else {
                    DSLoadingIndicator(ink: kind.accent)
                }
            }
            .frame(width: StatusToastLayout.icon, height: style.lineHeight)
            .accessibilityHidden(true)
            DSLabel(Self.displayMessage(message, locale: locale))
                .dsTextStyle(style)
                .fixedSize(horizontal: false, vertical: true)
                #if DEBUG
                .background(SettingsToastFrameProbe(identifier: "settings-toast-message-text"))
                #endif
        }
    }

    private var controls: some View {
        ForEach(actions.indices, id: \.self) { index in
            let item = actions[index]
            let button = DSButton(title: item.title, action: item.perform)
                .fixedSize()
                .overlay {
                    if item.focused {
                        DSRadius.shape(DSRadius.sm)
                            .strokeBorder(DSColor.Interaction.focusRing, lineWidth: DSBorderWidth.focus)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityValue(item.shortcut)
                .pointingHandCursor()
            if surface == .inline {
                button
            } else {
                button.accessibilityIdentifier(actions.count == 1 ? "settings-toast-action" : "feedback-action-\(index)")
                    .background(SettingsToastFrameProbe(identifier: "settings-toast-action-frame"))
            }
        }
    }
}

struct ToastActionButton: View {
    let item: DSFeedback.Action
    let pointer: ToastActionPointer?
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = pointer?.inside ?? hovered
        let shape = DSRadius.Feedback.action
        return Button(action: item.perform) {
            DSLabel(item.title).dsTextStyle(.feedbackAction)
                .fixedSize()
                #if DEBUG
                .background(SettingsToastFrameProbe(identifier: "settings-toast-action-text"))
                #endif
                .padding(.horizontal, DSSpacing.md)
                .frame(height: StatusToastLayout.contentHeight)
                .background(active ? DSColor.Interaction.actionHover : DSColor.Surface.action, in: shape)
                .overlay {
                    shape.strokeBorder(item.focused ? DSColor.Interaction.focusRing : DSColor.Border.subtle,
                                       lineWidth: DSBorderWidth.hairline)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .dsControlFocus(in: shape)
        .accessibilityValue(item.shortcut)
        .accessibilityIdentifier("settings-toast-action")
        .background(SettingsToastFrameProbe(identifier: "settings-toast-action-frame"))
        .pointingHandCursor()
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : DSSizing.feedback, value: active)
    }
}
