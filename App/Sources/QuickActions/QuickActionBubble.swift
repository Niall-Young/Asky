import SwiftUI
import Theme
import Contracts

struct QuickActionBubble: View {
    private static let previewWidth = StatusToastLayout.quickWidth
    static let radius = LauncherLayout.shellCornerRadius
    let runner: QuickActionRunner
    let action: QuickAction
    let result: String
    let message: String
    let running: Bool
    let keyboard: QuickActionKeyboard
    var changes: QuickActionDiff?
    var comparing = false
    var focused: LocalShortcutAction?
    var matchesActiveAppearance = false
    @Environment(\.colorScheme) private var scheme

    static func fittingSize<V: View>(of content: V) -> NSSize {
        // Status bubbles size to their localized message and recovery buttons.
        SurfacePanel.fittingSize(of: content, maxWidth: previewWidth)
    }

    static func screen(for anchor: NSRect, in screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        guard anchor.origin.x.isFinite, anchor.origin.y.isFinite,
              anchor.size.width.isFinite, anchor.size.height.isFinite,
              anchor.width >= 0, anchor.height >= 0 else { return nil }
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        if let containing = screens.first(where: { $0.frame.contains(center) }) {
            return containing
        }
        let probe = NSRect(x: anchor.minX, y: anchor.minY,
                           width: max(anchor.width, 1), height: max(anchor.height, 1))
        return screens
            .compactMap { screen -> (NSScreen, CGFloat)? in
                let overlap = screen.frame.intersection(probe)
                guard !overlap.isNull, !overlap.isEmpty else { return nil }
                return (screen, overlap.width * overlap.height)
            }
            .max(by: { $0.1 < $1.1 })?.0
    }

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
                DSLoadingIndicator(ink: StatusToastKind.loading.accent)
                    .frame(width: StatusToastLayout.loadingWidth, height: StatusToastLayout.singleLineHeight)
                    .windowSurfaceBackground(in: DSRadius.Feedback.compact.shape)
            } else if result.isEmpty {
                status
            } else {
                preview.windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.radius, style: .circular))
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(ThemeColor.kText)
        .environment(\.matchesActiveGlassAppearance, matchesActiveAppearance)
        .accessibilityAction(named: Text(L10n.text(running ? "取消" : "关闭"))) { runner.dismiss() }
    }

    static func corners(size: CGSize, result: String) -> (radius: CGFloat, circular: Bool) {
        guard result.isEmpty else { return (radius, true) }
        let shape = DSRadius.Feedback(height: size.height)
        return (shape.radius, shape.circular)
    }

    private var status: some View {
        let actions = keyboard.actions.map { command in
            DSFeedback.Action(title: L10n.text(command.title),
                              shortcut: keyboard.preferences.shortcut(command).label,
                              focused: focused == command) { runner.perform(command) }
        }
        // The first proposal can still be the 60 pt loading panel. Measure independently
        // so the runner can resize its existing nonactivating window to the final card.
        return DSMaxWidthLayout(maxWidth: StatusToastLayout.quickWidth) {
            DSFeedback(message: message, actions: actions, surface: .panel)
        }
        .fixedSize()
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if running {
                    ChatTypingDots()
                } else {
                    LauncherFunctionIcon(kind: .quickAction(action.preset))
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
                    AskyScrollView {
                        text.textSelection(.enabled)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }

            if !message.isEmpty {
                DSFeedback(message: message, kind: .warning)
            }
            if keyboard.actions.contains(.quickCopy) {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    button(.quickCopy)
                    if keyboard.actions.contains(.quickInsert) {
                        button(.quickInsert)
                    }
                }
                .padding(.top, 3)
            }
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
        .padding(.top, 12).padding(.bottom, 14)
        .frame(width: Self.previewWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var displayText: Text {
        if comparing, let changes { return Text(changes.attributed(for: scheme)) }
        return Text(verbatim: result)
    }

    private func icon(_ command: LocalShortcutAction, _ symbol: String, selected: Bool = false) -> some View {
        let label = L10n.text(command.title)
        let shortcut = keyboard.preferences.shortcut(command).label
        return Button { runner.perform(command) } label: {
            Image(mingCute: symbol, size: 14)
                .foregroundStyle(selected ? ThemeColor.kText : ThemeColor.kTextSubtle)
                .frame(width: 26, height: 26)
                .background(ThemeColor.kText.opacity(selected ? 0.12 : 0), in: Capsule())
                .contentShape(Capsule())
                .glassHoverFeedback(in: Capsule())
        }
        .buttonStyle(.pressScale)
        .overlay { focusRing(command) }
        .accessibilityLabel(label).accessibilityValue(shortcut)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(label)  \(shortcut)")
    }

    private func button(_ command: LocalShortcutAction) -> some View {
        let label = L10n.text(command.title)
        let shortcut = keyboard.preferences.shortcut(command).label
        return Button { runner.perform(command) } label: {
            LauncherActionLabel(title: command.title, shortcut: shortcut, tableName: "Localizable")
        }
        .buttonStyle(LauncherActionButtonStyle())
        .overlay { focusRing(command) }
        .accessibilityLabel(label).accessibilityValue(shortcut)
    }

    @ViewBuilder
    private func focusRing(_ command: LocalShortcutAction) -> some View {
        if focused == command {
            Capsule().strokeBorder(ThemeColor.kTextSubtle, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }
}
