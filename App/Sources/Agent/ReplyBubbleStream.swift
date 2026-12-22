import AppKit
import Contracts

/// Transient presentation of one live reply. History and notifications always use the
/// complete saved messages, even while a batched completion is still being revealed.
@MainActor @Observable
final class ReplyBubbleStream {
    private static let textIntervalMS = 38
    private(set) var visible: [ChatItem] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pending: (source: String, responseID: String)?
    @ObservationIgnored private var target: [(item: ChatItem, markdown: ReplyStreamMarkdown)] = []
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var stride = 1

    func reset() {
        task?.cancel()
        task = nil
        pending = nil
        target = []
        finished = false
        if !visible.isEmpty { visible = [] }
    }

    func receive(_ source: String, responseID: String) {
        // Coalesce provider callbacks and let a following tool call consume its narration.
        pending = (source, responseID)
        if task == nil { schedule(after: visible.isEmpty ? 32 : Self.textIntervalMS) }
    }

    func bubbleID(at index: Int) -> String {
        visible.indices.contains(index) ? visible[index].id : UUID().uuidString
    }

    func finish(_ bubbles: [ChatItem]) {
        task?.cancel()
        task = nil
        pending = nil
        // Form JSON is never a displayable prefix. Publish the complete interactive card.
        if bubbles.contains(where: { ChatReplyContent.resolve($0.text).form != nil }) {
            reset()
            return
        }
        finished = true
        setTarget(bubbles)
        advance()
    }

    private func schedule(after milliseconds: Int) {
        task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.advance()
        }
    }

    private func setTarget(_ bubbles: [ChatItem]) {
        // Plan once per update, never on the animation timer. Only the last bubble
        // can still be waiting for the end of a Markdown token.
        target = bubbles.enumerated().compactMap { index, bubble in
            let plan = ReplyStreamMarkdown(bubble.text, streaming: !finished && index == bubbles.count - 1)
            guard plan.count > 0 else { return nil }
            var item = bubble
            if plan.count < bubble.text.count { item.text = String(bubble.text.prefix(plan.count)) }
            return (item, plan)
        }
        // Hidden URL characters should neither delay the link nor speed up the prose.
        stride = max(1, (target.reduce(0) { $0 + $1.markdown.steps } + 44) / 45)
    }

    private func advance() {
        task = nil
        if let pending {
            self.pending = nil
            let parts = Self.previewParts(pending.source)
            setTarget(parts.enumerated().map { index, text in
                ChatItem(id: bubbleID(at: index), kind: .assistant, text: text, responseID: pending.responseID)
            })
        }
        guard !target.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if finished { reset() }
            else { visible = target.map { $0.item.streamingCopy() } }
            return
        }

        // A final split can rebalance prose or correct the provider's draft. Never
        // replay text the reader has already seen, or keep stale draft characters.
        var next: [ChatItem] = []
        var remaining = visible.reduce(0) { $0 + $1.text.count }
        for (item, plan) in target {
            let count = plan.count
            if remaining >= count {
                next.append(item.streamingCopy())
                remaining -= count
                continue
            }
            let steps = plan.steps
            let step = finished ? stride : max(2, stride, (plan.steps(after: remaining) + 4) / 5)
            // Start a short bubble with visible text, even after a much longer bubble.
            let increment = remaining == 0 && steps > 2 ? min(step, max(1, steps / 3)) : step
            let length = plan.end(from: remaining, advancing: increment)
            var partial = item.streamingCopy()
            partial.text = String(item.text.prefix(length))
            next.append(partial)
            break
        }

        let caughtUp = next.count == target.count && next.last?.text == target.last?.item.text
        if caughtUp && finished {
            reset()
            return
        }
        let firstFrame = visible.isEmpty
        visible = next
        if !caughtUp {
            let betweenBubbles = next.last?.text == target[next.count - 1].item.text
            schedule(after: firstFrame ? 125 : (betweenBubbles ? 85 : Self.textIntervalMS))
        }
    }

    static func previewParts(_ source: String) -> [String] {
        var body = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("<asky-reaction>") {
            let reply = AgentReactionReply(body)
            guard reply.emoji != nil else { return [] }
            body = reply.text
        }
        // Never flash half a protocol delimiter, or raw fields from a pending form.
        for opener in ["<asky-form", "```asky-form"] {
            if let range = body.range(of: opener) { body = String(body[..<range.lowerBound]) }
        }
        for token in [AgentMessageSplit.marker, "<asky-reaction>", "<asky-form", "```asky-form"] {
            if let length = (1..<token.count).reversed().first(where: { body.hasSuffix(token.prefix($0)) }) {
                body.removeLast(length)
                break
            }
        }
        return AgentMessageSplit.split(body, autoSplitLongProse: false)
    }
}

private extension ChatItem {
    func streamingCopy() -> ChatItem {
        var copy = self
        copy.isStreaming = true
        return copy
    }
}
