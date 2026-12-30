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
    let move: () -> Void

    init(index: Int, selection: Binding<Int>) {
        self.index = index
        move = {
            if selection.wrappedValue != index { selection.wrappedValue = index }
        }
    }

    init(index: Int, move: @escaping () -> Void) {
        self.index = index
        self.move = move
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .inVisibleRect],
                                          owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.row = self
        view.targetID = context.environment.menuTargetID
        context.environment.menuTargets?.rows.add(view)
    }

    final class TrackingView: NSView {
        var row: MoreActionPointer?
        var targetID: AnyHashable?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard event.type == .mouseMoved, bounds.contains(point), visibleRect.contains(point),
                  let row else { return }
            row.move()
        }
    }
}

private extension EnvironmentValues {
    @Entry var menuTargets: MenuTargets? = nil
    @Entry var menuTargetID: AnyHashable? = nil
}

/// Reuse the row's tracking view as a geometry probe. Lazy stacks may recycle or
/// discard views, so keep only weak references within this particular menu.
@MainActor private final class MenuTargets {
    let rows = NSHashTable<MoreActionPointer.TrackingView>.weakObjects()
}

struct MenuScrollReader<Content: View>: View {
    @State private var targets = MenuTargets()
    @ViewBuilder let content: (MenuScrollProxy) -> Content

    var body: some View {
        ScrollViewReader { proxy in
            content(MenuScrollProxy(targets: targets, fallback: proxy))
                .environment(\.menuTargets, targets)
        }
    }
}

@MainActor struct MenuScrollProxy {
    fileprivate let targets: MenuTargets
    let fallback: ScrollViewProxy

    func scrollTo<ID: Hashable>(_ id: ID, first: ID?, last: ID?) {
        // A lazy stack may not have built the destination yet. A centered
        // jump reveals the whole row and clamps at the outer document edges.
        guard let row = targets.rows.allObjects.first(where: { $0.targetID == AnyHashable(id) && $0.window != nil }),
              let scroll = row.enclosingScrollView, row.bounds.height > 0 else {
            fallback.scrollTo(id, anchor: .center)
            return
        }
        let clip = scroll.contentView
        let visible = clip.bounds
        let rect = row.convert(row.bounds, to: clip)
        let margin = min(ScrollEdgeFade.menuMargin, max(0, (visible.height - rect.height) / 2))
        // Use the whole document (including row padding), not just the button.
        // constrainBoundsRect accounts for clipping, insets and backing pixels.
        let y: CGFloat
        if id == first {
            y = clip.documentRect.minY - scroll.contentInsets.top
        } else if id == last {
            y = clip.documentRect.maxY + scroll.contentInsets.bottom - visible.height
        } else {
            y = min(max(visible.minY, rect.maxY + margin - visible.height), rect.minY - margin)
        }
        guard y != visible.minY else { return }
        var destination = visible
        destination.origin.y = y
        let origin = clip.constrainBoundsRect(destination).origin
        guard origin != visible.origin else { return }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }
}

extension View {
    func menuScrollTarget<ID: Hashable>(_ id: ID) -> some View {
        environment(\.menuTargetID, AnyHashable(id)).id(id)
    }

    func onMenuPointerMove(index: Int, perform: @escaping () -> Void) -> some View {
        background(MoreActionPointer(index: index, move: perform))
    }
}

/// The viewport depends only on the action layout and the available height.
/// Neither the edge treatment nor the indicator participates in sizing.
struct MoreActionsList<Rows: View>: View {
    let viewport: CGFloat
    let listHeight: CGFloat
    let navigation: MoreActionsNavigation
    var firstID = 0
    let lastID: Int?
    var query = ""
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        Group {
            if listHeight <= viewport {
                rows()
            } else {
                MenuScrollReader { proxy in
                    SearchResultsScrollView(boundsVerticalScroll: true) {
                        rows().frame(height: listHeight, alignment: .top)
                    }
                    .focusable(false)
                    .onChange(of: navigation) { _, request in
                        guard let lastID, (0...lastID).contains(request.row) else { return }
                        proxy.scrollTo(MoreActionsRowID(request.row),
                                       first: MoreActionsRowID(firstID), last: MoreActionsRowID(lastID))
                    }
                    .onChange(of: query) { _, _ in
                        if lastID != nil { proxy.scrollTo(MoreActionsRowID(0), first: MoreActionsRowID(0), last: nil) }
                    }
                }
            }
        }
        .frame(height: viewport)
    }
}
