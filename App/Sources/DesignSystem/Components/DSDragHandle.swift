import SwiftUI

struct DSDragHandle: View {
    var dragging: Bool
    var body: some View {
        Canvas { context, size in
            let dot = DSSizing.dot
            for row in -1...1 {
                for column in [-1, 1] {
                    let center = CGPoint(x: size.width / 2 + CGFloat(column) * dot,
                                         y: size.height / 2 + CGFloat(row) * dot * 2)
                    let rect = CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot)
                    context.fill(Path(ellipseIn: rect), with: .color(DSColor.Icon.secondary))
                }
            }
        }
        .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
        .background(ActionArrowCursor(cursor: dragging ? .closedHand : .openHand))
        .accessibilityHidden(true)
    }
}
