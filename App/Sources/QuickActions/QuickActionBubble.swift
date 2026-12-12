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
    let retry: Bool
    let settings: Bool
    let replace: Bool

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
            } else {
                content
            }
        }
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .circular))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if running {
                    ChatTypingDots()
                } else if result.isEmpty {
                    Image(mingCute: "warning", size: 16).foregroundStyle(ThemeColor.kTextNegative)
                } else {
                    Image(mingCute: LauncherFunctionIcon.Kind.quickAction(action.preset).symbol, size: 16)
                }
                if result.isEmpty && !message.isEmpty {
                    Text(message).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 210, alignment: .leading)
                } else {
                    Text(verbatim: action.title).fontWeight(.medium).lineLimit(1)
                        .frame(maxWidth: 185, alignment: .leading)
                }
                if !result.isEmpty { Spacer(minLength: 0) }
                if retry {
                    icon("arrow.clockwise", label: L10n.text("重试")) { runner.generate() }
                }
                if settings {
                    button(L10n.text("打开设置"), prominent: true) { runner.openSettings() }
                }
                if !running && !result.isEmpty {
                    button(L10n.text("复制"), prominent: !replace) { runner.copy() }
                    if replace {
                        button(L10n.text("置入", table: .quickActions), prominent: true) { runner.replaceSelection() }
                    }
                }
                icon("xmark", label: L10n.text(running ? "取消" : "关闭")) { runner.dismiss() }
            }
            .padding(.leading, 8)
            .padding(.trailing, 1)
            .frame(minHeight: 28)

            if !result.isEmpty {
                let text = Text(verbatim: result).font(.system(size: 14)).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Measure at most nine lines. Keep a single scroll view as streamed text grows.
                text.lineLimit(9).fixedSize(horizontal: false, vertical: true).hidden()
                    .overlay {
                        ScrollView {
                            text.textSelection(.enabled)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .padding(.horizontal, 9)
                    .padding(.bottom, 8)
                if !message.isEmpty {
                    Text(message).foregroundStyle(ThemeColor.kTextSubtle)
                        .padding(.horizontal, 9).padding(.bottom, 6)
                }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)
        .padding(6)
        .frame(width: result.isEmpty ? nil : 360)
        .fixedSize(horizontal: result.isEmpty, vertical: true)
    }

    private func icon(_ name: String, label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(mingCute: name, size: 13)
                .frame(width: 26, height: 26).contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: Circle())
        .accessibilityLabel(label).help(label)
    }

    private func button(_ title: String, prominent: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).fontWeight(.medium).fixedSize()
                .padding(.horizontal, 10).frame(height: 26)
                .background(ThemeColor.kText.opacity(prominent ? 0.10 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .glassHoverFeedback(in: Capsule())
    }
}
