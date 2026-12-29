import AppKit
import Observation
import Theme

enum ChatShareLayout {
    case reply(maxHeight: CGFloat = WindowMetrics.agentInitialSize.height)
    case usage

    static let width = CGFloat(WindowMetrics.agentWidth)
    static let cardWidth = width - 2 * GlassWindowLayout.contentInset
    static let horizontalPadding: CGFloat = 22
    static let verticalPadding: CGFloat = 20
    static let headerHeight = GlassWindowLayout.contentInset + 28 + 18
    static let footerHeight = 22 + 46 + 8 + 16 + GlassWindowLayout.contentInset
    static let chromeHeight = headerHeight + footerHeight

    func frame(contentHeight: CGFloat = .infinity, visible: NSRect, centeredOn anchor: NSRect? = nil) -> NSRect {
        let bounds: NSRect
        let limit: CGFloat
        switch self {
        case .reply(let maxHeight):
            bounds = visible
            limit = max(1, min(maxHeight, visible.height - 16))
        case .usage:
            bounds = visible.insetBy(dx: 16, dy: 24)
            limit = max(1, min(860, floor(visible.height - 80)))
        }
        let center = anchor ?? visible
        // AppKit snaps origins to whole points even on Retina. Match the parity
        // of each span to its anchor, staying within the cap on a full screen.
        func aligned(_ length: CGFloat, around midpoint: CGFloat, limit: CGFloat) -> CGFloat {
            let span = min(length, limit)
            let origin = midpoint - span / 2
            guard origin != origin.rounded() else { return span }
            return min(span + 1, limit)
        }
        let measured = ceil(contentHeight) + 2 * Self.verticalPadding + Self.chromeHeight
        let width = aligned(Self.width, around: center.midX, limit: bounds.width)
        let height = aligned(measured, around: center.midY, limit: limit)
        let x = min(max(bounds.minX, center.midX - width / 2), bounds.maxX - width)
        let y = min(max(bounds.minY, center.midY - height / 2), bounds.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor @Observable
final class ChatSharePreviewState {
    let layout: ChatShareLayout
    var isPresented: Bool
    var contentHeight: CGFloat = 0

    // Keep the requested center even if a tall preview temporarily hits the screen edge.
    var anchor: NSRect

    init(isPresented: Bool, anchor: NSRect, layout: ChatShareLayout) {
        self.layout = layout
        self.anchor = anchor
        self.isPresented = isPresented
    }
}

enum ShareCardScope: String, CaseIterable, Identifiable {
    case fullTurn
    case singleBubble
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullTurn: NSLocalizedString("整轮回复", comment: "")
        case .singleBubble: NSLocalizedString("仅此条", comment: "")
        }
    }
}

enum ShareSubject {
    case reply(String, fullTurn: String?)
    case usage(UsageSnapshot)

    var title: String {
        switch self {
        case .reply: L10n.text("分享回复")
        case .usage: L10n.text("分享使用情况")
        }
    }

    var hasFullTurn: Bool {
        if case .reply(_, .some) = self { return true }
        return false
    }
}
