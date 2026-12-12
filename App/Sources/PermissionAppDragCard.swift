import AppKit
import SwiftUI
import Theme
import ToolService

/// AppKit reports both drag start and whether the destination accepted the app.
struct PermissionAppDragCard: NSViewRepresentable {
    let onStarted: () -> Void
    let onEnded: (Bool) -> Void
    let instruction: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeNSView(context: Context) -> PermissionCardHostingView {
        PermissionCardHostingView(rootView: card, onStarted: onStarted, onEnded: onEnded)
    }

    func updateNSView(_ view: PermissionCardHostingView, context: Context) {
        view.rootView = card
        view.onStarted = onStarted
        view.onEnded = onEnded
    }

    private var card: PermissionAppCard {
        PermissionAppCard(colorScheme: colorScheme, reduceTransparency: reduceTransparency, instruction: instruction)
    }
}

@MainActor
final class PermissionCardHostingView: NSView, NSDraggingSource {
    private let hosting: NSHostingView<PermissionAppCard>
    var rootView: PermissionAppCard {
        get { hosting.rootView }
        set { hosting.rootView = newValue }
    }
    var onStarted: () -> Void
    var onEnded: (Bool) -> Void
    private var mouseDownPoint: NSPoint?
    private var dragging = false

    init(rootView: PermissionAppCard, onStarted: @escaping () -> Void, onEnded: @escaping (Bool) -> Void) {
        self.onStarted = onStarted
        self.onEnded = onEnded
        hosting = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        wantsLayer = true
    }
    @MainActor required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: PermissionCardLayout.cardHeight)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func layout() {
        super.layout()
        hosting.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = mouseDownPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3,
              SystemPermissions.canDragApp(at: SystemPermissions.appURL),
              let image = cardSnapshot() else { return }
        let item = NSDraggingItem(pasteboardWriter: SystemPermissions.appURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        dragging = true
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func cardSnapshot() -> NSImage? {
        layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) { beginCardDrag() }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishCardDrag(operation: operation)
    }

    // Kept separate so the native callback behavior can be checked without granting TCC access.
    func beginCardDrag() {
        alphaValue = 0
        onStarted()
    }

    func finishCardDrag(operation: NSDragOperation) {
        dragging = false
        mouseDownPoint = nil
        let accepted = !operation.isEmpty
        alphaValue = accepted ? 0 : 1
        onEnded(accepted)
    }
}

enum PermissionCardLayout {
    static let radius: CGFloat = 16
    static let inset: CGFloat = 8
    static let headerHeight: CGFloat = 28
    static let spacing: CGFloat = 4
    static let cardHeight: CGFloat = 60
    static let dockedHeight = headerHeight + spacing + cardHeight + 2 * inset
}

struct PermissionAppCard: View {
    let colorScheme: ColorScheme
    let reduceTransparency: Bool
    let instruction: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PermissionCardLayout.radius - PermissionCardLayout.inset,
                                     style: .continuous)
        HStack(spacing: 10) {
            Image(nsImage: SystemPermissions.appIcon)
                .resizable().frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Asky.app").font(.system(size: 15, weight: .medium))
                Text(instruction)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(mingCute: "hand.draw", size: 18)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .accessibilityHidden(true)
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(ThemeColor.kText)
        .nativeGlassBackground(in: shape, forceOpaque: reduceTransparency)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(NSLocalizedString("Asky 应用授权卡片，拖到系统设置的应用列表", comment: ""))
        .accessibilityHint(instruction)
        .environment(\.colorScheme, colorScheme)
    }
}
