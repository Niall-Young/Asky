import AppKit
import SwiftUI
@testable import Asky

private struct TransactionSpy: ViewModifier {
    let onTransaction: @MainActor (Transaction) -> Void

    func body(content: Content) -> some View {
        content.transaction { transaction in
            let copy = transaction
            MainActor.assumeIsolated { onTransaction(copy) }
        }
    }
}

private struct StackSpyView: View {
    let stack: ReminderBannerStack
    let onTransaction: @MainActor (UUID, Bool) -> Void

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(stack.cards) { card in
                Color.clear
                    .frame(width: ReminderBannerCenter.width, height: card.height)
                    .offset(x: card.presented ? 0 : ReminderBannerCenter.width + ReminderBannerCenter.shadowInset * 2,
                            y: stack.y(of: card.id))
                    .zIndex(card.zOrder)
                    .modifier(TransactionSpy { transaction in
                        onTransaction(card.id, transaction.animation != nil)
                    })
            }
        }
    }
}

@main
@MainActor
enum ReminderBannerRegression {
    private static func makeItem(_ title: String) -> ReminderBannerItem {
        ReminderBannerItem(source: "Asky", timeLabel: "现在", title: title, body: "正文", lifetime: nil)
    }

    private static func reset(_ center: ReminderBannerCenter) {
        center.stack.cards.removeAll()
        center.stack.expanded = true
        center.stack.hovering = false
    }

    private static func seed(_ center: ReminderBannerCenter, heights: [CGFloat], expanded: Bool = true) -> [UUID] {
        reset(center)
        center.stack.expanded = expanded
        var ids: [UUID] = []
        for (index, height) in heights.enumerated() {
            let item = makeItem("卡片 \(index)")
            center.stack.append(item)
            if let i = center.stack.cards.firstIndex(where: { $0.id == item.id }) {
                center.stack.cards[i].height = height
                center.stack.cards[i].presented = true
                center.stack.cards[i].settled = true
            }
            ids.append(item.id)
        }
        return ids
    }

    private static func pump(_ seconds: TimeInterval, host: NSView? = nil) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host?.layoutSubtreeIfNeeded()
        }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let center = ReminderBannerCenter.shared
        checkExpandedDismissTop(center)
        checkExpandedDismissBottom(center)
        checkRapidDoubleDismiss(center)
        checkFoldedDismissFront(center)
        checkAnimatedTransactions(center)

        print("ReminderBanner dismissal regression passed")
    }

    private static func checkExpandedDismissTop(_ center: ReminderBannerCenter) {
        let ids = seed(center, heights: [120, 140])
        let topID = ids[0]
        let bottomID = ids[1]
        let expectedBottomY = 120 + ReminderBannerCenter.gap
        let initialTopZ = center.stack.cards[0].zOrder
        let initialBottomZ = center.stack.cards[1].zOrder

        precondition(initialTopZ > initialBottomZ)
        precondition(center.stack.y(of: topID) == 0)
        precondition(center.stack.y(of: bottomID) == expectedBottomY)

        center.dismiss(topID)

        // Phase 1: top card starts sliding out; bottom card stays put until the top card clears.
        let topCard = center.stack.cards.first { $0.id == topID }!
        let bottomCard = center.stack.cards.first { $0.id == bottomID }!
        precondition(topCard.dismissing && !topCard.vacated && !topCard.presented && !topCard.settled)
        precondition(topCard.zOrder == initialTopZ && bottomCard.zOrder == initialBottomZ)
        precondition(center.stack.y(of: topID) == 0)
        precondition(center.stack.y(of: bottomID) == expectedBottomY,
                     "Bottom card must not jump immediately onto the dismissing top card")
        precondition(center.stack.live.map(\.id) == [bottomID])

        // Phase 2: after reflow delay, top vacates and bottom moves smoothly to y = 0.
        pump(ReminderBannerCenter.dismissReflowDelay + 0.04)
        let topMid = center.stack.cards.first { $0.id == topID }
        precondition(topMid == nil || (topMid!.vacated && center.stack.y(of: topID) == 0))
        precondition(center.stack.y(of: bottomID) == 0)
        precondition(center.stack.cards.first { $0.id == bottomID }!.zOrder == initialBottomZ)

        // Phase 3: after removal delay, top is removed and bottom remains clean at y = 0.
        pump(ReminderBannerCenter.dismissRemovalDelay)
        precondition(center.stack.cards.map(\.id) == [bottomID])
        precondition(center.stack.y(of: bottomID) == 0)
        precondition(center.stack.cards[0].zOrder == initialBottomZ)
    }

    private static func checkExpandedDismissBottom(_ center: ReminderBannerCenter) {
        let ids = seed(center, heights: [120, 140])
        let topID = ids[0]
        let bottomID = ids[1]
        let expectedBottomY = 120 + ReminderBannerCenter.gap
        let initialTopZ = center.stack.cards[0].zOrder
        let initialBottomZ = center.stack.cards[1].zOrder

        center.dismiss(bottomID)

        precondition(center.stack.y(of: topID) == 0)
        precondition(center.stack.y(of: bottomID) == expectedBottomY)
        precondition(center.stack.cards.first { $0.id == topID }!.zOrder == initialTopZ)
        precondition(center.stack.cards.first { $0.id == bottomID }!.zOrder == initialBottomZ)

        pump(ReminderBannerCenter.dismissReflowDelay + 0.04)
        precondition(center.stack.y(of: topID) == 0)
        if let bottomMid = center.stack.cards.first(where: { $0.id == bottomID }) {
            precondition(bottomMid.vacated && center.stack.y(of: bottomID) == expectedBottomY)
            precondition(bottomMid.zOrder == initialBottomZ)
        }

        pump(ReminderBannerCenter.dismissRemovalDelay)
        precondition(center.stack.cards.map(\.id) == [topID])
        precondition(center.stack.y(of: topID) == 0)
    }

    private static func checkRapidDoubleDismiss(_ center: ReminderBannerCenter) {
        let ids = seed(center, heights: [120, 140])
        let topID = ids[0]
        let bottomID = ids[1]
        let expectedBottomY = 120 + ReminderBannerCenter.gap

        center.dismiss(topID)
        pump(0.03)
        center.dismiss(bottomID)

        // When top vacates, the already-dismissing bottom card must keep sliding horizontally along its frozen row.
        pump(ReminderBannerCenter.dismissReflowDelay)
        if center.stack.cards.contains(where: { $0.id == bottomID }) {
            precondition(center.stack.y(of: bottomID) == expectedBottomY,
                         "Dismissing bottom card must not drift vertically when top vacates")
        }

        pump(ReminderBannerCenter.dismissRemovalDelay + 0.05)
        precondition(center.stack.cards.isEmpty)
    }

    private static func checkFoldedDismissFront(_ center: ReminderBannerCenter) {
        let ids = seed(center, heights: [120, 140], expanded: false)
        let frontID = ids[0]
        let backID = ids[1]

        precondition(center.stack.y(of: frontID) == 0)
        precondition(center.stack.y(of: backID) == ReminderBannerCenter.peek)

        center.dismiss(frontID)
        precondition(center.stack.y(of: backID) == ReminderBannerCenter.peek)

        pump(ReminderBannerCenter.dismissReflowDelay + 0.04)
        precondition(center.stack.y(of: backID) == 0)

        pump(ReminderBannerCenter.dismissRemovalDelay)
        precondition(center.stack.cards.map(\.id) == [backID])
        precondition(center.stack.y(of: backID) == 0)
    }

    private static func checkAnimatedTransactions(_ center: ReminderBannerCenter) {
        let ids = seed(center, heights: [120, 140])
        let topID = ids[0]
        let bottomID = ids[1]
        var recorded: [(UUID, Bool)] = []
        let host = NSHostingView(rootView: StackSpyView(stack: center.stack) { id, animated in
            recorded.append((id, animated))
        })
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 420)
        host.layoutSubtreeIfNeeded()
        pump(0.03, host: host)
        recorded.removeAll()

        center.dismiss(topID)
        pump(0.05, host: host)

        // Phase 1 must animate the departing top card and never deliver an unanimated jump to the bottom card.
        precondition(recorded.contains { $0.0 == topID && $0.1 },
                     "Departing top card must receive an animated exit transaction")
        precondition(!recorded.contains { $0.0 == bottomID && !$0.1 },
                     "Remaining bottom card must not receive an unanimated transaction during exit")

        recorded.removeAll()
        pump(ReminderBannerCenter.dismissReflowDelay + 0.04, host: host)

        // Phase 2 must animate the remaining bottom card upward.
        precondition(recorded.contains { $0.0 == bottomID && $0.1 },
                     "Remaining bottom card must receive an animated reflow transaction")
        precondition(!recorded.contains { $0.0 == bottomID && !$0.1 },
                     "Remaining bottom card must not snap without animation during reflow")

        pump(ReminderBannerCenter.dismissRemovalDelay, host: host)
        reset(center)
    }
}
