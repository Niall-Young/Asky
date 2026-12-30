import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

enum AgentLayout {
    // Figma UI page 22:293, new chat 43:1072, conversation 42:761.
    // Concentric shell geometry:
    // - Window outer radius: 36 pt
    // - Header controls: 36 pt circle/capsule (r = 18) + 18 pt inset = 36 pt
    // - Transcript column: shares the 18 pt horizontal inset with header controls
    // - Expanded composer: 28 pt buttons (r = 14) + 10 pt toolbar inset = 24 pt corner radius,
    //   with the same 18 pt edge inset as the header and transcript.
    // - Collapsed empty-state composer: 48 pt true capsule (r = 24), matching the expanded radius
    static let radius = DSRadius.AI.window
    static let headerControlSize = DSAISizing.headerControl
    static let headerControlInset = DSAISizing.inset
    static let avatarDiameter = DSAISizing.avatar
    static let avatarTopInset: CGFloat = 10
    static let avatarTagHeight = DSAISizing.nameplate
    static let avatarTagOverlap: CGFloat = 6
    static let message = TextStyle(size: DSAIType.body.rawValue, weight: 400, mode: .default)
    static let headerHeight = DSAISizing.header
    static let toastTopInset: CGFloat = headerHeight + 4
    static let contentHorizontalPadding: CGFloat = headerControlInset
    static let contentMaxWidth: CGFloat = 600
    static let defaultContentWidth: CGFloat = WindowMetrics.agentWidth - contentHorizontalPadding * 2
    static let sideActionSpacing = DSSpacing.sm
    static let assistantBubbleMaxWidth: CGFloat = defaultContentWidth - AssistantSideActionBar.width - sideActionSpacing
    static let userBubbleMaxWidth: CGFloat = defaultContentWidth - UserSideActionBar.width - sideActionSpacing
    static let messageHorizontalInset = ChatCardTokens.horizontalPadding
    static let messageVerticalInset = ChatCardTokens.bodyVerticalPadding
    static let userMessageVerticalInset: CGFloat = 12
    /// Exact half of a single-line text bubble (19 pt optically centered text + 24 pt vertical padding = 43 pt),
    /// so single-line bubbles form a true capsule and multi-line bubbles reuse the same radius.
    static let bubbleCornerRadius = DSRadius.AI.bubble
    /// The toolbar is concentric with its buttons. The outer inset follows the header.
    static let composerButtonSize = DSAISizing.tool
    static let composerToolbarInset = DSAISizing.toolbarInset
    static var composerCornerRadius: CGFloat { composerToolbarInset + composerButtonSize / 2 }
    static var composerEdgeInset: CGFloat { headerControlInset }
    static var composerBottomPadding: CGFloat { composerEdgeInset }
    static let singleLineComposerHeight = DSAISizing.composer
    static var singleLineComposerOuterHeight: CGFloat { singleLineComposerHeight + composerBottomPadding }
    /// Collapsed composer keeps full width and forms a true capsule concentric with the round buttons inside it
    /// (24 pt capsule radius = 10 pt content inset + 14 pt button radius).
    static let compactComposerHeight: CGFloat = singleLineComposerHeight
    static let compactComposerContentInset: CGFloat = composerToolbarInset
    static var compactComposerCornerRadius: CGFloat { compactComposerHeight / 2 }
    static var compactComposerOuterHeight: CGFloat { compactComposerHeight + composerBottomPadding }
    static let emptyGreetingHeight = DSAISizing.greeting
    static let emptyGreetingGap: CGFloat = 24
    static let multilineComposerMinEditorHeight: CGFloat = 28
    static let multilineComposerHorizontalPadding: CGFloat = 8
    static let multilineComposerTopPadding: CGFloat = 12
    static let multilineComposerEditorBottomPadding: CGFloat = 48
    static let linkedBubbleCornerRadius = DSRadius.AI.joined
    static let linkedBubbleSpacing = DSSpacing.xs
    static let groupInternalSpacing = DSSpacing.md
    static let turnSpacing = DSSpacing.xl
}

enum ChatBubbleSide: Equatable {
    case leading
    case trailing
}

struct ChatBubbleGrouping: Equatable {
    var connectsAbove = false
    var connectsBelow = false

    static let solo = ChatBubbleGrouping()

    func cornerRadii(
        for side: ChatBubbleSide,
        outerRadius: CGFloat = AgentLayout.bubbleCornerRadius,
        linkedRadius: CGFloat = AgentLayout.linkedBubbleCornerRadius
    ) -> RectangleCornerRadii {
        DSAIBubbleShape.radii(side: side, above: connectsAbove, below: connectsBelow,
                              outerRadius: outerRadius, linkedRadius: linkedRadius)
    }

    func shape(for side: ChatBubbleSide) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(cornerRadii: cornerRadii(for: side), style: .circular)
    }
}

struct ChatGroupBubbleLayout: Equatable {
    var topSpacing: CGFloat
    var itemGroupings: [ChatBubbleGrouping]
    var itemTopSpacings: [CGFloat]
    var typingGrouping: ChatBubbleGrouping
    var typingTopSpacing: CGFloat
}

enum ChatTranscriptBubbleLayout {
    private struct Entry {
        let groupIndex: Int
        let itemIndex: Int?
        let side: ChatBubbleSide?
        let canConnectAbove: Bool
        let canConnectBelow: Bool
        let isUser: Bool
    }

    static func resolve(_ groups: [ChatResponseGroup]) -> [ChatGroupBubbleLayout] {
        var layouts = groups.map { group in
            let count = group.content.count
            return ChatGroupBubbleLayout(
                topSpacing: 0,
                itemGroupings: Array(repeating: .solo, count: count),
                itemTopSpacings: Array(repeating: 0, count: count),
                typingGrouping: .solo,
                typingTopSpacing: 0
            )
        }

        var entries: [Entry] = []
        for (groupIndex, group) in groups.enumerated() {
            for (itemIndex, item) in group.content.enumerated() {
                let entry: Entry
                switch item.kind {
                case .user:
                    let hasLegacyAboveCards = (item.segments ?? []).isEmpty
                        && (!item.attachments.isEmpty || !item.quotes.isEmpty)
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: .trailing,
                        canConnectAbove: !hasLegacyAboveCards,
                        canConnectBelow: item.agentReaction == nil,
                        isUser: true
                    )
                case .assistant, .toolNarration, .notice, .error:
                    let hasBottomReaction = item.userReaction != nil || item.reaction(forCard: "link") != nil
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: .leading,
                        canConnectAbove: true,
                        canConnectBelow: !item.needsPermissionSettings && !hasBottomReaction,
                        isUser: false
                    )
                case .tool:
                    let hasCard = item.resultCard != nil || !item.generatedFiles.isEmpty
                    let hasBottomReaction: Bool
                    if let lastFile = item.generatedFiles.last {
                        hasBottomReaction = item.reaction(forCard: "file:\(lastFile.id)") != nil
                    } else if item.resultCard != nil {
                        hasBottomReaction = item.reaction(forCard: "result") != nil
                    } else {
                        hasBottomReaction = false
                    }
                    entry = Entry(
                        groupIndex: groupIndex,
                        itemIndex: itemIndex,
                        side: hasCard ? .leading : nil,
                        canConnectAbove: hasCard,
                        canConnectBelow: hasCard && !hasBottomReaction,
                        isUser: false
                    )
                }
                entries.append(entry)
            }
            if group.showsThinkingIndicator {
                entries.append(Entry(
                    groupIndex: groupIndex,
                    itemIndex: nil,
                    side: .leading,
                    canConnectAbove: true,
                    canConnectBelow: true,
                    isUser: false
                ))
            }
        }

        for index in 1..<entries.count {
            let prev = entries[index - 1]
            let curr = entries[index]
            let linked = prev.side != nil
                && prev.side == curr.side
                && prev.canConnectBelow
                && curr.canConnectAbove

            if linked {
                if let prevItem = prev.itemIndex {
                    layouts[prev.groupIndex].itemGroupings[prevItem].connectsBelow = true
                } else {
                    layouts[prev.groupIndex].typingGrouping.connectsBelow = true
                }
                if let currItem = curr.itemIndex {
                    layouts[curr.groupIndex].itemGroupings[currItem].connectsAbove = true
                } else {
                    layouts[curr.groupIndex].typingGrouping.connectsAbove = true
                }
            }

            let spacing: CGFloat
            if linked {
                spacing = AgentLayout.linkedBubbleSpacing
            } else if prev.groupIndex == curr.groupIndex {
                spacing = AgentLayout.groupInternalSpacing
            } else if prev.isUser || curr.isUser {
                spacing = AgentLayout.turnSpacing
            } else {
                spacing = AgentLayout.groupInternalSpacing
            }

            if prev.groupIndex == curr.groupIndex {
                if let currItem = curr.itemIndex {
                    layouts[curr.groupIndex].itemTopSpacings[currItem] = spacing
                } else {
                    layouts[curr.groupIndex].typingTopSpacing = spacing
                }
            } else {
                layouts[curr.groupIndex].topSpacing = spacing
            }
        }

        return layouts
    }
}
