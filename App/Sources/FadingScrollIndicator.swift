import AppKit
import Combine
import SwiftUI

/// Shared geometry and colors for the app's custom, interactive scroll indicator.
enum ScrollIndicatorStyle {
    static let thickness: CGFloat = 4
    static let edgeInset: CGFloat = 2
    static let trackPadding: CGFloat = 4
    static let minimumThumb: CGFloat = 18
    static let maximumThumbFraction: CGFloat = 0.85
    /// Width of the transparent strip around the thumb that responds to hover/drag.
    static let hitWidth: CGFloat = 12
    static let fadeDelay: Duration = .milliseconds(450)
    static let fadeDuration: Double = 0.15

    struct Metrics {
        let track: CGFloat
        let length: CGFloat
        let progress: CGFloat
        let travel: CGFloat
        var offset: CGFloat { trackPadding + progress * travel }
    }

    static func isScrollable(viewport: CGFloat, total: CGFloat) -> Bool {
        viewport > 0 && total > viewport + 0.5
    }

    static func metrics(offset: CGFloat, viewport: CGFloat, total: CGFloat) -> Metrics {
        let track = max(0, viewport - trackPadding * 2)
        let fraction = total > 0 ? min(maximumThumbFraction, viewport / total) : 1
        let length = min(track, max(minimumThumb, track * fraction))
        let range = max(total - viewport, 0)
        let progress = range > 0 ? min(1, max(0, offset / range)) : 0
        return Metrics(track: track, length: length, progress: progress, travel: max(0, track - length))
    }

    static func fill(scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
    }

    static func fillColor(dark: Bool) -> NSColor {
        dark ? .white : .black
    }

    static func fillOpacity(dark: Bool) -> CGFloat {
        dark ? 0.14 : 0.10
    }
}

/// Weak bridge from a SwiftUI scroll indicator overlay to its backing NSScrollView.
@MainActor
final class ScrollIndicatorTarget {
    private(set) weak var scrollView: NSScrollView?

    func attach(_ scroll: NSScrollView?) {
        guard let scroll, scrollView !== scroll else { return }
        scrollView = scroll
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView?.postsFrameChangedNotifications = true
    }

    func scroll(toProgress progress: CGFloat, axis: Axis) {
        guard let scroll = scrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let visible = clip.bounds
        let documentSize = document.frame.size
        let value = min(1, max(0, progress))
        var origin = visible.origin
        if axis == .vertical {
            let maxY = max(0, documentSize.height - visible.height)
            let target = value * maxY
            origin.y = document.isFlipped ? target : maxY - target
        } else {
            let maxX = max(0, documentSize.width - visible.width)
            origin.x = value * maxX
        }
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: visible.size))
        clip.scroll(to: constrained.origin)
        scroll.reflectScrolledClipView(clip)
    }

    func beginLiveScroll() {
        guard let scroll = scrollView else { return }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    }

    func endLiveScroll() {
        guard let scroll = scrollView else { return }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }
}

/// Placed inside a ScrollView's content so it can find the enclosing NSScrollView.
struct ScrollIndicatorProbe: NSViewRepresentable {
    let target: ScrollIndicatorTarget

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.target = target
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.target = target
        view.attach()
    }

    final class ProbeView: NSView {
        weak var target: ScrollIndicatorTarget?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attach()
        }
        override func layout() {
            super.layout()
            attach()
        }

        func attach() {
            guard let scroll = enclosingScrollView else { return }
            target?.attach(scroll)
        }
    }
}

/// Unified scroll indicator for scrollable panes. It fades out after scrolling idles,
/// appears while hovered, and supports click-to-jump and thumb dragging.
struct FadingScrollIndicator: View {
    let offset: CGFloat
    let viewport: CGFloat
    let total: CGFloat
    var axis: Axis
    var target: ScrollIndicatorTarget?

    @Environment(\.colorScheme) private var scheme
    @State private var visible = false
    @State private var hovering = false
    @State private var dragging = false
    @State private var dragGrab: CGFloat?
    @State private var dragProgress: CGFloat?
    @State private var hideToken = 0

    init(offset: CGFloat, viewport: CGFloat, total: CGFloat, axis: Axis = .vertical,
         target: ScrollIndicatorTarget? = nil) {
        self.offset = offset
        self.viewport = viewport
        self.total = total
        self.axis = axis
        self.target = target
    }

    private var scrollable: Bool {
        ScrollIndicatorStyle.isScrollable(viewport: viewport, total: total)
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = ScrollIndicatorStyle.metrics(offset: offset, viewport: viewport, total: total)
            let progress = dragging ? (dragProgress ?? metrics.progress) : metrics.progress
            let thumbOffset = ScrollIndicatorStyle.trackPadding + progress * metrics.travel
            let alignment: Alignment = axis == .vertical ? .topTrailing : .bottomLeading
            ZStack(alignment: alignment) {
                if scrollable {
                    Color.clear
                        .frame(width: axis == .vertical ? ScrollIndicatorStyle.hitWidth : nil,
                               height: axis == .horizontal ? ScrollIndicatorStyle.hitWidth : nil)
                        .contentShape(Rectangle())
                        .gesture(dragGesture(metrics: metrics))
                        .onHover { inside in
                            hovering = inside
                            if inside {
                                visible = true
                                hideToken &+= 1
                            } else if !dragging {
                                hideToken &+= 1
                            }
                        }
                }
                Capsule()
                    .fill(ScrollIndicatorStyle.fill(scheme: scheme))
                    .frame(width: axis == .vertical ? ScrollIndicatorStyle.thickness : metrics.length,
                           height: axis == .vertical ? metrics.length : ScrollIndicatorStyle.thickness)
                    .padding(axis == .vertical ? .trailing : .bottom, ScrollIndicatorStyle.edgeInset)
                    .offset(x: axis == .horizontal ? thumbOffset : 0,
                            y: axis == .vertical ? thumbOffset : 0)
                    .opacity(visible && scrollable ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: alignment)
        }
        .accessibilityHidden(true)
        .onChange(of: offset) { _, _ in
            guard scrollable else { return }
            if !dragging { dragProgress = nil }
            visible = true
            hideToken &+= 1
        }
        .onChange(of: scrollable) { _, active in
            if !active {
                visible = false
                hovering = false
                dragging = false
                dragGrab = nil
                dragProgress = nil
            }
        }
        .task(id: hideToken) {
            guard hideToken > 0 else { return }
            do { try await Task.sleep(for: ScrollIndicatorStyle.fadeDelay) } catch { return }
            guard !dragging, !hovering else { return }
            withAnimation(.easeOut(duration: ScrollIndicatorStyle.fadeDuration)) { visible = false }
        }
    }

    private func dragGesture(metrics: ScrollIndicatorStyle.Metrics) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard scrollable else { return }
                if !dragging {
                    dragging = true
                    dragProgress = nil
                    dragGrab = nil
                    target?.beginLiveScroll()
                }
                let alongStart = axis == .vertical ? value.startLocation.y : value.startLocation.x
                let alongNow = axis == .vertical ? value.location.y : value.location.x
                if dragGrab == nil {
                    let thumbStart = ScrollIndicatorStyle.trackPadding + metrics.progress * metrics.travel
                    let onThumb = alongStart >= thumbStart && alongStart <= thumbStart + metrics.length
                    dragGrab = onThumb ? alongStart - thumbStart : metrics.length / 2
                }
                let grab = dragGrab ?? metrics.length / 2
                let travel = max(1, metrics.travel)
                let progress = min(1, max(0,
                    (alongNow - grab - ScrollIndicatorStyle.trackPadding) / travel))
                dragProgress = progress
                visible = true
                hideToken &+= 1
                target?.scroll(toProgress: progress, axis: axis)
            }
            .onEnded { _ in
                guard dragging else { return }
                dragging = false
                dragGrab = nil
                target?.endLiveScroll()
                visible = true
                hideToken &+= 1
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(32))
                    if !dragging { dragProgress = nil }
                }
            }
    }
}

/// Track the clip view independently of the document, which also resizes as text wraps.
struct EditorScrollIndicator: View {
    let editor: NSTextView
    let clip: NSClipView
    @State private var bounds = CGRect.zero
    @State private var total: CGFloat = 0
    @State private var target = ScrollIndicatorTarget()

    var body: some View {
        let center = NotificationCenter.default
        GeometryReader { geometry in
            if bounds.height > 0, total > bounds.height + 0.5 {
                FadingScrollIndicator(offset: bounds.minY, viewport: bounds.height, total: total,
                                      axis: .vertical, target: target)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .accessibilityHidden(true)
        .onAppear(perform: measure)
        .onReceive(center.publisher(for: NSView.boundsDidChangeNotification, object: clip)
            .merge(with: center.publisher(for: NSView.frameDidChangeNotification, object: editor))
            .receive(on: DispatchQueue.main)) { _ in measure() }
    }

    private func measure() {
        bounds = clip.bounds
        total = editor.frame.height
        target.attach(editor.enclosingScrollView)
    }
}

/// Standard scrollable container using the unified indicator. Apply layout modifiers
/// (frame, background, mask on the container itself, etc.) outside as needed.
struct AskyScrollView<Content: View>: View {
    var axis: Axis
    @ViewBuilder var content: () -> Content
    @State private var target = ScrollIndicatorTarget()
    @State private var contentFrame: CGRect = .zero

    init(_ axis: Axis = .vertical, @ViewBuilder content: @escaping () -> Content) {
        self.axis = axis
        self.content = content
    }

    var body: some View {
        let scrollAxes: Axis.Set = axis == .vertical ? .vertical : .horizontal
        ScrollView(scrollAxes) {
            content()
                .background(ScrollIndicatorProbe(target: target))
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .scrollView)
                } action: { contentFrame = $0 }
        }
        .scrollIndicators(.never)
        .overlay {
            GeometryReader { viewport in
                let size = viewport.size
                let vertical = axis == .vertical
                let extent = vertical ? size.height : size.width
                let total = vertical ? contentFrame.height : contentFrame.width
                let offset = vertical ? -contentFrame.minY : -contentFrame.minX
                if ScrollIndicatorStyle.isScrollable(viewport: extent, total: total) {
                    FadingScrollIndicator(offset: offset, viewport: extent, total: total,
                                          axis: axis, target: target)
                        .frame(width: size.width, height: size.height)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
