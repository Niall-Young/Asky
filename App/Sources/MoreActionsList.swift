import AppKit
import SwiftUI

/// Snapshot the keyboard target at the key event. A pointer move before the next
/// render must never redirect a pending keyboard request to the hovered row.
struct MoreActionsNavigation: Equatable {
    private(set) var row = 0
    private(set) var revision = 0

    mutating func revealFromKeyboard(_ index: Int) {
        row = index
        revision &+= 1
    }
}

/// Track actual motion, not tracking-area entry. AppKit sends enter/exit events
/// when scrolling rows under a stationary pointer, even during momentum.
struct MoreActionPointer: NSViewRepresentable {
    let index: Int
    @Binding var selection: Int

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .inVisibleRect],
                                          owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.row = self
    }

    final class TrackingView: NSView {
        var row: MoreActionPointer?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard event.type == .mouseMoved, bounds.contains(point), visibleRect.contains(point),
                  let row, row.selection != row.index else { return }
            row.selection = row.index
        }
    }
}

/// The viewport depends only on the action layout and the available height.
/// Neither the edge treatment nor the indicator participates in sizing.
struct MoreActionsList<Rows: View>: View {
    let viewport: CGFloat
    let listHeight: CGFloat
    let navigation: MoreActionsNavigation
    let lastID: Int?
    var query = ""
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        Group {
            if listHeight <= viewport {
                rows()
            } else {
                ScrollViewReader { proxy in
                    SearchResultsScrollView(bottomFade: 18, boundsVerticalScroll: true) {
                        rows().frame(height: listHeight, alignment: .top)
                    }
                    .focusable(false)
                    .onChange(of: navigation) { _, request in
                        guard let lastID, (0...lastID).contains(request.row) else { return }
                        let atEdge = request.row == 0 || request.row == lastID
                        proxy.scrollTo(MoreActionsRowID(request.row), anchor: atEdge ? .center : nil)
                    }
                    .onChange(of: query) { _, _ in
                        if lastID != nil { proxy.scrollTo(MoreActionsRowID(0), anchor: .center) }
                    }
                }
            }
        }
        .frame(height: viewport)
    }
}
