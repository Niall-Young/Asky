import AppKit
import Observation
import Theme

enum ChatShareLayout {
    static let width = CGFloat(WindowMetrics.agentWidth)
    static let cardWidth = width - 2 * GlassWindowLayout.contentInset
    static let horizontalPadding: CGFloat = 22
    static let verticalPadding: CGFloat = 20
    static let headerHeight = GlassWindowLayout.contentInset + 28 + 18
    static let footerHeight = 22 + 46 + 8 + 16 + GlassWindowLayout.contentInset
    static let chromeHeight = headerHeight + footerHeight

    static func frame(contentHeight: CGFloat = .infinity, visible: NSRect, centeredOn previous: NSRect? = nil) -> NSRect {
        let limit = max(1, min(860, floor(visible.height - 80)))
        let height = min(limit, ceil(contentHeight) + 2 * verticalPadding + chromeHeight)
        let center = previous ?? visible
        let x = min(max(visible.minX, (center.midX - width / 2).rounded()), visible.maxX - width)
        // Keep the same center pixel when switching repeatedly between odd and even heights.
        let y = min(max(visible.minY, floor(center.midY) - floor(height / 2)), visible.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor @Observable
final class ChatSharePreviewState {
    var isPresented: Bool
    var contentHeight: CGFloat = 0

    init(isPresented: Bool) {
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
