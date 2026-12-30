import SwiftUI
import Theme

struct DSAISideButton<Icon: View>: View {
    let label: String
    var isActive: Bool = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: DSAISizing.tool, height: DSAISizing.tool)
        }
        .buttonStyle(AgentIconButtonStyle(isActive: isActive))
        .foregroundStyle(isActive ? ThemeColor.kText : ThemeColor("iconSubtlest"))
        .accessibilityLabel(label)
        .help(label)
    }
}

struct DSAITypingDots: View {
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowVisible = true

    var body: some View {
        let shouldAnimate = animated && !reduceMotion && windowVisible
        TimelineView(.animation(minimumInterval: DSAIMotion.frameInterval, paused: !shouldAnimate)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: DSAISizing.typingDot) {
                ForEach(0..<3) { index in
                    let dot = DSAIMotion.typingDot(index, time: shouldAnimate ? elapsed : nil)
                    Ellipse().fill(ThemeColor.kTextSubtlest)
                        .frame(width: DSAISizing.typingDot, height: DSAISizing.typingDot)
                        .scaleEffect(dot.scale)
                        .offset(y: dot.y)
                        .opacity(dot.opacity)
                }
            }
        }
        .background(WindowVisibilityObserver(isVisible: $windowVisible))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NSLocalizedString("思考中…", comment: ""))
    }
}
