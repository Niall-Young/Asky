import SwiftUI
import Theme

enum ChatCardTokens {
    static let standardMaxWidth: CGFloat = 360
    static let outerCornerRadius: CGFloat = 24
    static let linkedCornerRadius: CGFloat = 6
    static let horizontalPadding: CGFloat = 16
    // Keep the tighter prose and separator spacing inside the 16 pt card boundary.
    static let edgeInset = horizontalPadding
    static let bodyVerticalPadding: CGFloat = 12
    static let footerTopPadding: CGFloat = 16
    static let bottomPadding: CGFloat = 16
    static let dividerHeight: CGFloat = 1
    static let headerIconSize: CGFloat = 24
    static let headerIconTitleSpacing: CGFloat = 12
    static let bodyLineHeight = DSAIType.body.lineHeight
    static let headingLineHeight: CGFloat = 24
    static let previewHeight: CGFloat = 120
    static let previewCornerRadius: CGFloat = 12
    static let buttonHeight: CGFloat = 40
    static let buttonCornerRadius: CGFloat = 12
    static let actionSpacing: CGFloat = 8
    static let pairSpacing: CGFloat = 10
    static let fieldSpacing: CGFloat = 14
    static let detailSpacing: CGFloat = 4
    static let formControlHeight: CGFloat = 34
    static let formControlRadius = DSRadius.AI.field
    static let linkWidth: CGFloat = 320
    static let linkCornerRadius = outerCornerRadius
    static let coverHeight: CGFloat = 168
    static let minCoverHeight: CGFloat = 112
    static let coverInset = edgeInset

    static let listSpacing: CGFloat = 16
    static let entryLimit = 5
    static let entrySpacing: CGFloat = 6
    static let diffWidth: CGFloat = 380
    static let diffMaxHeight: CGFloat = 300
    static let citationNameWidth: CGFloat = 155
    static let sourceWidth: CGFloat = 300
    static let sourceRadius: CGFloat = 18
    static let sourceInset: CGFloat = 6
    static let sourceRowInset = edgeInset - sourceInset
    static let galleryTile: CGFloat = 220
    static let gallerySnapshotRadius = DSRadius.AI.snapshot
    static let richBlockInset: CGFloat = 14
    static let richActionSize: CGFloat = 24
    static let shareCanvasRadius: CGFloat = 28
    static let reminderRadius: CGFloat = 20

    enum Surface { case standard, link }

    static func cornerRadii(for grouping: ChatBubbleGrouping, side: ChatBubbleSide = .leading,
                            surface: Surface = .standard) -> RectangleCornerRadii {
        switch surface {
        case .standard:
            grouping.cornerRadii(for: side, outerRadius: outerCornerRadius, linkedRadius: linkedCornerRadius)
        case .link:
            grouping.cornerRadii(for: side, outerRadius: linkCornerRadius)
        }
    }

    static func bubbleShape(for grouping: ChatBubbleGrouping, side: ChatBubbleSide = .leading,
                            surface: Surface = .standard) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(cornerRadii: cornerRadii(for: grouping, side: side, surface: surface), style: .circular)
    }

    static func coverCornerRadii(for radii: RectangleCornerRadii) -> RectangleCornerRadii {
        func inset(_ radius: CGFloat) -> CGFloat {
            max(AgentLayout.linkedBubbleCornerRadius, radius - coverInset)
        }
        return RectangleCornerRadii(
            topLeading: inset(radii.topLeading), bottomLeading: inset(radii.bottomLeading),
            bottomTrailing: inset(radii.bottomTrailing), topTrailing: inset(radii.topTrailing)
        )
    }

    static func background(_ scheme: ColorScheme) -> Color { DSColor.AI.assistantFill(scheme) }

    static func divider(contrast: ColorSchemeContrast) -> ThemeColor {
        SolidWindowPalette.chatCardDivider(contrast: contrast)
    }
}
