import SwiftUI

enum DSAIBubbleShape {
    static func radii(side: ChatBubbleSide, above connectsAbove: Bool, below connectsBelow: Bool,
                      outerRadius: CGFloat, linkedRadius: CGFloat) -> RectangleCornerRadii {
        switch side {
        case .leading:
            RectangleCornerRadii(
                topLeading: connectsAbove ? linkedRadius : outerRadius,
                bottomLeading: connectsBelow ? linkedRadius : outerRadius,
                bottomTrailing: outerRadius,
                topTrailing: outerRadius
            )
        case .trailing:
            RectangleCornerRadii(
                topLeading: outerRadius,
                bottomLeading: outerRadius,
                bottomTrailing: connectsBelow ? linkedRadius : outerRadius,
                topTrailing: connectsAbove ? linkedRadius : outerRadius
            )
        }
    }
}
