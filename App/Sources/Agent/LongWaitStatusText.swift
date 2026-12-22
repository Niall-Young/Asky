import SwiftUI
import Theme

/// Deterministic frame evaluator for character-by-character replacement of long-wait status copy
/// inside `ChatTypingBubble`: outgoing characters dissolve one by one from trailing end toward
/// the typing dots, followed by a brief beat and a left-to-right per-character reveal of the
/// incoming sentence.
struct LongWaitStatusTransition: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case exiting
        case gap
        case entering
        case settled
    }

    struct GlyphStyle: Equatable, Sendable {
        let opacity: Double
        let blurRadius: CGFloat
        let yOffset: CGFloat

        static let hidden = GlyphStyle(opacity: 0, blurRadius: 1.4, yOffset: 0)
        static let visible = GlyphStyle(opacity: 1, blurRadius: 0, yOffset: 0)
    }

    struct Frame: Equatable, Sendable {
        let status: AgentLongWaitNarration.Status
        let phase: Phase
        let phaseElapsed: TimeInterval
        let phaseDuration: TimeInterval

        static func settled(_ status: AgentLongWaitNarration.Status) -> Frame {
            Frame(status: status, phase: .settled, phaseElapsed: 0, phaseDuration: 0)
        }

        func glyphStyle(at index: Int, total: Int) -> GlyphStyle {
            let count = max(1, total)
            let clampedIndex = max(0, min(count - 1, index))
            switch phase {
            case .settled:
                return .visible
            case .gap:
                return .hidden
            case .exiting:
                let charDuration = LongWaitStatusTransition.exitCharDuration
                let staggerWindow = max(0, phaseDuration - charDuration)
                // Vanish right-to-left so text retracts cleanly back toward the leading dots.
                let order = (count - 1) - clampedIndex
                let charStart = count > 1 ? staggerWindow * Double(order) / Double(count - 1) : 0
                let raw = charDuration > 0 ? (phaseElapsed - charStart) / charDuration : 1
                let local = max(0, min(1, raw))
                let eased = local * local * (3 - 2 * local)
                let opacity = max(0, min(1, 1 - eased))
                return GlyphStyle(
                    opacity: opacity,
                    blurRadius: CGFloat((1 - opacity) * 1.4),
                    yOffset: CGFloat((1 - opacity) * -1.8)
                )
            case .entering:
                let charDuration = LongWaitStatusTransition.enterCharDuration
                let staggerWindow = max(0, phaseDuration - charDuration)
                // Reveal left-to-right outward from the leading dots.
                let order = clampedIndex
                let charStart = count > 1 ? staggerWindow * Double(order) / Double(count - 1) : 0
                let raw = charDuration > 0 ? (phaseElapsed - charStart) / charDuration : 1
                let local = max(0, min(1, raw))
                let eased = 1 - pow(1 - local, 2.2)
                let opacity = max(0, min(1, eased))
                return GlyphStyle(
                    opacity: opacity,
                    blurRadius: CGFloat((1 - opacity) * 1.4),
                    yOffset: CGFloat((1 - opacity) * 2.2)
                )
            }
        }
    }

    static let exitCharDuration: TimeInterval = 0.11
    static let enterCharDuration: TimeInterval = 0.13
    static let handoffGapDuration: TimeInterval = 0.05

    let token: UUID
    let outgoing: AgentLongWaitNarration.Status?
    let incoming: AgentLongWaitNarration.Status
    let startedAt: Date
    let exitDuration: TimeInterval
    let gapDuration: TimeInterval
    let enterDuration: TimeInterval

    init(
        token: UUID = UUID(),
        outgoing: AgentLongWaitNarration.Status?,
        incoming: AgentLongWaitNarration.Status,
        startedAt: Date = Date()
    ) {
        self.token = token
        self.outgoing = outgoing
        self.incoming = incoming
        self.startedAt = startedAt
        if let outgoing {
            self.exitDuration = Self.exitDuration(for: outgoing.text)
            self.gapDuration = Self.handoffGapDuration
        } else {
            self.exitDuration = 0
            self.gapDuration = 0
        }
        self.enterDuration = Self.enterDuration(for: incoming.text)
    }

    private init(
        token: UUID,
        outgoing: AgentLongWaitNarration.Status?,
        incoming: AgentLongWaitNarration.Status,
        startedAt: Date,
        exitDuration: TimeInterval,
        gapDuration: TimeInterval,
        enterDuration: TimeInterval
    ) {
        self.token = token
        self.outgoing = outgoing
        self.incoming = incoming
        self.startedAt = startedAt
        self.exitDuration = exitDuration
        self.gapDuration = gapDuration
        self.enterDuration = enterDuration
    }

    var totalDuration: TimeInterval {
        exitDuration + gapDuration + enterDuration
    }

    static func exitDuration(for text: String) -> TimeInterval {
        let count = text.count
        guard count > 1 else { return exitCharDuration }
        let stagger = min(0.46, max(0.22, Double(count - 1) * 0.024))
        return stagger + exitCharDuration
    }

    static func enterDuration(for text: String) -> TimeInterval {
        let count = text.count
        guard count > 1 else { return enterCharDuration }
        let stagger = min(0.52, max(0.24, Double(count - 1) * 0.026))
        return stagger + enterCharDuration
    }

    func frame(at date: Date) -> Frame {
        frame(elapsed: max(0, date.timeIntervalSince(startedAt)))
    }

    func frame(elapsed: TimeInterval) -> Frame {
        let t = max(0, elapsed)
        if let outgoing, exitDuration > 0, t < exitDuration {
            return Frame(
                status: outgoing,
                phase: .exiting,
                phaseElapsed: t,
                phaseDuration: exitDuration
            )
        }
        let afterExit = t - exitDuration
        if gapDuration > 0, afterExit < gapDuration {
            return Frame(
                status: incoming,
                phase: .gap,
                phaseElapsed: afterExit,
                phaseDuration: gapDuration
            )
        }
        let afterGap = afterExit - gapDuration
        if enterDuration > 0, afterGap < enterDuration {
            return Frame(
                status: incoming,
                phase: .entering,
                phaseElapsed: afterGap,
                phaseDuration: enterDuration
            )
        }
        return .settled(incoming)
    }

    /// Updates the destination status when another status arrives mid-animation.
    /// - If the outgoing sentence is still dissolving, keep its ongoing exit intact and swap the incoming target.
    /// - If already in the empty handoff gap, immediately enter the new target without re-exiting.
    /// - Otherwise dissolve the currently visible incoming text and replace it with the new target.
    func retargeting(to next: AgentLongWaitNarration.Status, at now: Date) -> LongWaitStatusTransition {
        let current = frame(at: now)
        switch current.phase {
        case .exiting:
            return LongWaitStatusTransition(
                token: UUID(),
                outgoing: outgoing,
                incoming: next,
                startedAt: startedAt,
                exitDuration: exitDuration,
                gapDuration: gapDuration,
                enterDuration: Self.enterDuration(for: next.text)
            )
        case .gap:
            return LongWaitStatusTransition(
                outgoing: nil,
                incoming: next,
                startedAt: now
            )
        case .entering, .settled:
            return LongWaitStatusTransition(
                outgoing: incoming,
                incoming: next,
                startedAt: now
            )
        }
    }
}

/// Renders a single frame of `LongWaitStatusTransition`, using native `TextRenderer` on macOS 15+
/// for per-glyph opacity/blur/offset without layout jitter and an `AttributedString` fallback on macOS 14.
struct LongWaitStatusText: View {
    let frame: LongWaitStatusTransition.Frame
    let color: ThemeColor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if frame.phase == .settled {
            Text(verbatim: frame.status.text)
                .textStyle(AgentLayout.message)
                .foregroundStyle(color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } else if #available(macOS 15.0, *) {
            Text(verbatim: frame.status.text)
                .textStyle(AgentLayout.message)
                .foregroundStyle(color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .textRenderer(LongWaitGlyphTextRenderer(frame: frame))
        } else {
            Text(Self.attributedText(for: frame, color: color.color(for: scheme)))
                .textStyle(AgentLayout.message)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func attributedText(
        for frame: LongWaitStatusTransition.Frame,
        color: Color
    ) -> AttributedString {
        let characters = Array(frame.status.text)
        let total = characters.count
        var result = AttributedString()
        for (index, character) in characters.enumerated() {
            let style = frame.glyphStyle(at: index, total: total)
            var part = AttributedString(String(character))
            part.foregroundColor = color.opacity(style.opacity)
            result.append(part)
        }
        return result
    }
}

@available(macOS 15.0, *)
private struct LongWaitGlyphTextRenderer: TextRenderer {
    let frame: LongWaitStatusTransition.Frame

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 4)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var total = 0
        for line in layout {
            for run in line {
                total += run.count
            }
        }
        guard total > 0 else { return }
        var index = 0
        for line in layout {
            for run in line {
                for slice in run {
                    let style = frame.glyphStyle(at: index, total: total)
                    index += 1
                    guard style.opacity > 0.001 else { continue }
                    var copy = context
                    copy.opacity = style.opacity
                    if style.blurRadius > 0.01 {
                        copy.addFilter(.blur(radius: style.blurRadius))
                    }
                    if abs(style.yOffset) > 0.01 {
                        copy.translateBy(x: 0, y: style.yOffset)
                    }
                    copy.draw(slice)
                }
            }
        }
    }
}
