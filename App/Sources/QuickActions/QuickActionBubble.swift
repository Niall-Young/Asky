import SwiftUI
import Theme
import Contracts

struct QuickActionBubble: View {
    static let radius: CGFloat = 20
    let runner: QuickActionRunner
    let action: QuickAction
    let result: String
    let message: String
    let running: Bool
    let keyboard: QuickActionKeyboard
    var changes: QuickActionDiff?
    var comparing = false
    var focused: LocalShortcutAction?
    @Environment(\.colorScheme) private var scheme

    static func frame(size: NSSize, anchor: NSRect, visible: NSRect) -> NSRect {
        let limits = visible.insetBy(dx: 8, dy: 8)
        let width = min(ceil(size.width), limits.width)
        let height = min(ceil(size.height), limits.height)
        let x = min(max(anchor.midX - width / 2, limits.minX), limits.maxX - width)
        let above = anchor.maxY + 10
        let below = anchor.minY - 10 - height
        let y = above + height <= limits.maxY ? above : below
        return NSRect(x: x.rounded(), y: min(max(y, limits.minY), limits.maxY - height).rounded(),
                      width: width, height: height)
    }

    var body: some View {
        Group {
            if running && result.isEmpty {
                ChatTypingDots()
                    .frame(width: 60, height: 40)
                    .accessibilityAction(named: Text(L10n.text("取消"))) { runner.dismiss() }
            } else if result.isEmpty {
                status
            } else {
                preview
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .circular))
    }

    private var status: some View {
        HStack(spacing: 6) {
            Image(mingCute: "warning", size: 16).foregroundStyle(ThemeColor.kTextNegative)
            Text(message).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 218, alignment: .leading)
            if keyboard.actions.contains(.quickRetry) { icon(.quickRetry, "arrow.clockwise") }
            if keyboard.actions.contains(.settings) { button(.settings, prominent: true) }
            icon(.quickEscape, "xmark")
        }
        .frame(minHeight: 28)
        .padding(.leading, 8).padding(6)
        .fixedSize()
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if running {
                    ChatTypingDots()
                } else {
                    Image(mingCute: LauncherFunctionIcon.Kind.quickAction(action.preset).symbol, size: 16)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                }
                Text(verbatim: action.title).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 6)
                if keyboard.actions.contains(.quickCompare) {
                    icon(.quickCompare, "arrow.left.arrow.right", selected: comparing)
                }
                if keyboard.actions.contains(.quickRetry) { icon(.quickRetry, "arrow.clockwise") }
            }
            .frame(height: 26)

            let text = displayText.font(.system(size: 14)).lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            text.lineLimit(9).fixedSize(horizontal: false, vertical: true).hidden()
                .overlay {
                    ScrollView {
                        text.textSelection(.enabled)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }

            if !message.isEmpty {
                Text(message).foregroundStyle(ThemeColor.kTextSubtle)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                button(.quickEscape)
                if keyboard.actions.contains(.quickCopy) {
                    button(.quickCopy, prominent: !keyboard.actions.contains(.quickInsert))
                }
                if keyboard.actions.contains(.quickInsert) {
                    button(.quickInsert, prominent: true)
                }
            }
            .padding(.top, 3)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12).padding(.bottom, 14)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var displayText: Text {
        if comparing, let changes { return Text(changes.attributed(for: scheme)) }
        return Text(verbatim: result)
    }

    private func title(_ command: LocalShortcutAction) -> String {
        if command == .quickEscape && running { return L10n.text("取消") }
        return L10n.text(command.title)
    }

    private func icon(_ command: LocalShortcutAction, _ symbol: String, selected: Bool = false) -> some View {
        let label = title(command)
        let shortcut = keyboard.preferences.shortcut(command).label
        return Button { runner.perform(command) } label: {
            HStack(spacing: 5) {
                Image(mingCute: symbol, size: 14)
                Text(verbatim: shortcut).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(selected ? ThemeColor.kTextLink : ThemeColor.kTextSubtle)
            .padding(.horizontal, 8).frame(height: 26)
            .background(ThemeColor.kTextLink.opacity(selected ? 0.12 : 0), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: Capsule())
        .overlay { focusRing(command) }
        .accessibilityLabel(label).accessibilityValue(shortcut)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }

    private func button(_ command: LocalShortcutAction, prominent: Bool = false) -> some View {
        let label = title(command)
        let shortcut = keyboard.preferences.shortcut(command).label
        return Button { runner.perform(command) } label: {
            HStack(spacing: 7) {
                Text(label).fontWeight(.medium)
                Text(verbatim: shortcut).font(.system(size: 11, weight: .medium)).opacity(0.8)
            }
            .foregroundStyle(prominent ? ThemeColor.kTextLink : ThemeColor.kText)
            .padding(.horizontal, 12).frame(height: 32)
            .background(prominent ? ThemeColor.kTextLink.opacity(0.15) : ThemeColor.kText.opacity(0.065), in: Capsule())
            .nativeGlassBackground(in: Capsule(), clear: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: Capsule())
        .overlay { focusRing(command) }
        .accessibilityLabel(label).accessibilityValue(shortcut)
    }

    @ViewBuilder
    private func focusRing(_ command: LocalShortcutAction) -> some View {
        if focused == command {
            RoundedRectangle(cornerRadius: 16).strokeBorder(ThemeColor.kTextLink, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }
}
