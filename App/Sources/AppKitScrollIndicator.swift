import AppKit
import QuartzCore
import SwiftUI

/// Native overlay indicator for AppKit-backed scroll views (text editors, emoji grid, previews).
/// It renders the same fading capsule as `FadingScrollIndicator` and supports hover reveal,
/// click-to-jump, and thumb dragging.
@MainActor
final class AppKitScrollIndicatorView: NSView {
    private weak var scrollView: NSScrollView?
    private(set) var axes: Axis.Set
    private weak var observedClip: NSClipView?
    private weak var observedDocument: NSView?
    private var trackingArea: NSTrackingArea?
    private var edgeMask: CAGradientLayer?
    private var edgeBlur: ScrollEdgeBlurOverlay.EdgeBlurHostView?
    private var pinnedHeader: CGFloat = 0
    private var fadesBottom = true
    private var insets: NSEdgeInsets { scrollView?.contentInsets ?? NSEdgeInsets() }
    private var trackTop: CGFloat { max(pinnedHeader, insets.top) }
    private var previousFade: ScrollEdgeFade?

    private var lastVerticalOffset: CGFloat?
    private var lastHorizontalOffset: CGFloat?
    private var alpha: CGFloat = 0 {
        didSet { if alpha != oldValue { needsDisplay = true } }
    }
    private var hovering = false
    private var dragging = false
    private var dragAxis: Axis?
    private var dragGrab: CGFloat?
    private var dragProgress: CGFloat?
    private var hideTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(axes: Axis.Set) {
        self.axes = axes
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @discardableResult
    static func install(on scrollView: NSScrollView, axes: Axis.Set = .vertical) -> AppKitScrollIndicatorView {
        if let existing = scrollView.subviews.compactMap({ $0 as? AppKitScrollIndicatorView }).first {
            existing.attach(to: scrollView, axes: axes)
            return existing
        }
        let view = AppKitScrollIndicatorView(axes: axes)
        scrollView.addSubview(view, positioned: .above, relativeTo: nil)
        view.frame = scrollView.bounds
        view.attach(to: scrollView, axes: axes)
        return view
    }

    private func attach(to scroll: NSScrollView, axes newAxes: Axis.Set) {
        axes.formUnion(newAxes)
        if scrollView !== scroll {
            scrollView = scroll
            lastVerticalOffset = nil
            lastHorizontalOffset = nil
            scroll.postsFrameChangedNotifications = true
        }
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        syncFrame()
        observeIfNeeded()
        updateTrackingAreas()
        baselineOffsets()
        refreshMetricsAndReveal()
        window?.invalidateCursorRects(for: self)
    }

    private func syncFrame() {
        guard let scrollView else { return }
        if frame != scrollView.bounds {
            frame = scrollView.bounds
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private func observeIfNeeded() {
        guard let scrollView else { return }
        let clip = scrollView.contentView
        let document = scrollView.documentView
        guard observedClip !== clip || observedDocument !== document else { return }
        NotificationCenter.default.removeObserver(self)
        observedClip = clip
        observedDocument = document
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        document?.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleChange(_:)),
                           name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(handleChange(_:)),
                           name: NSView.frameDidChangeNotification, object: clip)
        if let document {
            center.addObserver(self, selector: #selector(handleChange(_:)),
                               name: NSView.frameDidChangeNotification, object: document)
        }
        center.addObserver(self, selector: #selector(handleScrollViewFrameChange(_:)),
                           name: NSView.frameDidChangeNotification, object: scrollView)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeIfNeeded()
        syncFrame()
        refreshMetricsAndReveal()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        syncFrame()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        observeIfNeeded()
        syncFrame()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        let rect = hitStripRect
        if !rect.isEmpty { addCursorRect(rect, cursor: .arrow) }
    }

    @objc private func handleScrollViewFrameChange(_ notification: Notification) {
        syncFrame()
        observeIfNeeded()
        refreshMetricsAndReveal()
    }

    @objc private func handleChange(_ notification: Notification) {
        observeIfNeeded()
        refreshMetricsAndReveal()
    }

    private struct AxisMetrics {
        let offset: CGFloat
        let viewport: CGFloat
        let total: CGFloat
        let isScrollable: Bool
        let metrics: ScrollIndicatorStyle.Metrics
    }

    private func rawMetrics(for axis: Axis) -> (offset: CGFloat, viewport: CGFloat, total: CGFloat)? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let visible = scrollView.contentView.bounds
        let size = document.frame.size
        if axis == .vertical {
            let height = size.height + insets.top + insets.bottom
            let maxY = max(0, height - visible.height)
            let offset = document.isFlipped ? visible.minY + insets.top : maxY - visible.minY - insets.bottom
            return (offset, visible.height, height)
        } else {
            return (visible.minX, visible.width, size.width)
        }
    }

    private func metrics(for axis: Axis) -> AxisMetrics? {
        guard let raw = rawMetrics(for: axis) else { return nil }
        let scrollable = ScrollIndicatorStyle.isScrollable(viewport: raw.viewport, total: raw.total)
        let covered = axis == .vertical ? trackTop + insets.bottom : 0
        let resolved = ScrollIndicatorStyle.metrics(offset: raw.offset, viewport: raw.viewport - covered, total: raw.total - covered)
        return AxisMetrics(offset: raw.offset, viewport: raw.viewport, total: raw.total,
                           isScrollable: scrollable, metrics: resolved)
    }

    private var containsVertical: Bool { axes.contains(.vertical) }
    private var containsHorizontal: Bool { axes.contains(.horizontal) }

    private var isScrollableAny: Bool {
        (containsVertical && metrics(for: .vertical)?.isScrollable == true)
            || (containsHorizontal && metrics(for: .horizontal)?.isScrollable == true)
    }

    private func isScrollable(_ axis: Axis) -> Bool {
        let present = axis == .vertical ? containsVertical : containsHorizontal
        guard present else { return false }
        return metrics(for: axis)?.isScrollable == true
    }

    private func baselineOffsets() {
        if containsVertical { lastVerticalOffset = metrics(for: .vertical)?.offset }
        if containsHorizontal { lastHorizontalOffset = metrics(for: .horizontal)?.offset }
    }

    /// Keep the native thumb and the outer frame outside the document clip mask.
    fileprivate func enableEdgeFade(header: CGFloat, fadesBottom: Bool) {
        guard let clip = scrollView?.contentView else { return }
        pinnedHeader = header
        self.fadesBottom = fadesBottom
        clip.wantsLayer = true
        if edgeMask == nil { edgeMask = CAGradientLayer() }
        refreshMetricsAndReveal()
    }

    private func updateEdgeFade(_ current: AxisMetrics) {
        guard let mask = edgeMask, let clip = observedClip, let layer = clip.layer else { return }
        let fade = ScrollEdgeFade(offset: current.offset, viewport: current.viewport, total: current.total,
                                  header: trackTop, footer: insets.bottom, fadesBottom: fadesBottom)
        if fade.blurSpec.isActive, edgeBlur == nil, let scrollView {
            let host = ScrollEdgeBlurOverlay.EdgeBlurHostView()
            scrollView.addSubview(host, positioned: .below, relativeTo: self)
            edgeBlur = host
        }
        if let host = edgeBlur, host.spec != fade.blurSpec || host.frame != clip.frame {
            host.spec = fade.blurSpec
            host.frame = clip.frame
            host.sync()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if fade.top == 0, fade.bottom == 0 {
            if layer.mask === mask { layer.mask = nil }
            return
        }
        if previousFade != fade || mask.bounds.height != clip.bounds.height {
            let stops = fade.stops(height: clip.bounds.height)
            mask.colors = stops.map { NSColor($0.color).cgColor }
            mask.locations = stops.map { NSNumber(value: Double($0.location)) }
            mask.startPoint = CGPoint(x: 0.5, y: clip.isFlipped ? 0 : 1)
            mask.endPoint = CGPoint(x: 0.5, y: clip.isFlipped ? 1 : 0)
            previousFade = fade
        }
        mask.frame = layer.bounds
        if layer.mask !== mask { layer.mask = mask }
    }

    private func refreshMetricsAndReveal() {
        var anyScrollable = false
        var scrolled = false
        if containsVertical, let current = metrics(for: .vertical) {
            updateEdgeFade(current)
            if current.isScrollable {
                anyScrollable = true
                if let previous = lastVerticalOffset, abs(current.offset - previous) > 0.05 {
                    scrolled = true
                }
            }
            lastVerticalOffset = current.offset
        }
        if containsHorizontal, let current = metrics(for: .horizontal) {
            if current.isScrollable {
                anyScrollable = true
                if let previous = lastHorizontalOffset, abs(current.offset - previous) > 0.05 {
                    scrolled = true
                }
            }
            lastHorizontalOffset = current.offset
        }
        if scrolled {
            reveal()
            if !dragging { scheduleHide() }
        }
        if !anyScrollable {
            hideTask?.cancel()
            hideTask = nil
            fadeTask?.cancel()
            fadeTask = nil
            dragging = false
            dragAxis = nil
            dragGrab = nil
            dragProgress = nil
            alpha = 0
        }
        needsDisplay = true
    }

    private func reveal() {
        hideTask?.cancel()
        hideTask = nil
        fadeTask?.cancel()
        fadeTask = nil
        alpha = 1
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: ScrollIndicatorStyle.fadeDelay) } catch { return }
            guard let self, !self.hovering, !self.dragging else { return }
            self.fadeOut()
        }
    }

    private func fadeOut() {
        fadeTask?.cancel()
        let startAlpha = alpha
        guard startAlpha > 0 else { return }
        let start = CACurrentMediaTime()
        fadeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let progress = min(1, (CACurrentMediaTime() - start) / ScrollIndicatorStyle.fadeDuration)
                let eased = 1 - pow(1 - progress, 3)
                self.alpha = startAlpha * (1 - eased)
                self.needsDisplay = true
                if progress >= 1 {
                    self.alpha = 0
                    self.needsDisplay = true
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func flash() {
        guard isScrollableAny else { return }
        reveal()
        scheduleHide()
    }

    private var hitStripRect: NSRect {
        var rect = NSRect.zero
        if containsVertical, isScrollable(.vertical) {
            rect = rect.union(NSRect(x: max(0, bounds.maxX - ScrollIndicatorStyle.hitWidth), y: trackTop,
                                     width: min(ScrollIndicatorStyle.hitWidth, bounds.width),
                                     height: max(0, bounds.height - trackTop - insets.bottom)))
        }
        if containsHorizontal, isScrollable(.horizontal) {
            rect = rect.union(NSRect(x: 0, y: max(0, bounds.maxY - ScrollIndicatorStyle.hitWidth),
                                     width: bounds.width,
                                     height: min(ScrollIndicatorStyle.hitWidth, bounds.height)))
        }
        return rect
    }

    private func axis(at point: NSPoint) -> Axis? {
        guard bounds.contains(point) else { return nil }
        let inVertical = containsVertical && isScrollable(.vertical)
            && point.y >= trackTop && point.y <= bounds.maxY - insets.bottom
            && bounds.maxX - point.x <= ScrollIndicatorStyle.hitWidth
        if inVertical { return .vertical }
        let inHorizontal = containsHorizontal && isScrollable(.horizontal)
            && bounds.maxY - point.y <= ScrollIndicatorStyle.hitWidth
        return inHorizontal ? .horizontal : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard window != nil, alpha > 0.01 else { return nil }
        let local = convert(point, from: superview)
        return axis(at: local) == nil ? nil : self
    }

    private func updateHover(at point: NSPoint?) {
        let inside = point.map { axis(at: $0) != nil } ?? false
        guard inside != hovering else { return }
        hovering = inside
        if inside {
            reveal()
        } else if !dragging {
            scheduleHide()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        updateHover(at: local)
    }

    override func mouseExited(with event: NSEvent) {
        guard hovering else { return }
        hovering = false
        if !dragging { scheduleHide() }
    }

    override func scrollWheel(with event: NSEvent) {
        if let scrollView {
            scrollView.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let picked = axis(at: local), let current = metrics(for: picked) else { return }
        reveal()
        dragging = true
        dragAxis = picked
        dragGrab = nil
        dragProgress = nil
        if let scrollView {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        }
        let resolved = current.metrics
        let along = picked == .vertical ? local.y - trackTop : local.x
        let thumbStart = ScrollIndicatorStyle.trackPadding + resolved.offset
        let onThumb = along >= thumbStart && along <= thumbStart + resolved.length
        dragGrab = onThumb ? along - thumbStart : resolved.length / 2
        applyDrag(at: local)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        applyDrag(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        let local = convert(event.locationInWindow, from: nil)
        let endedAxis = dragAxis
        dragAxis = nil
        dragGrab = nil
        if let scrollView, endedAxis != nil {
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        }
        updateHover(at: local)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(32))
            guard let self, !self.dragging else { return }
            self.dragProgress = nil
            self.needsDisplay = true
        }
        if hovering { reveal() } else { scheduleHide() }
    }

    private func applyDrag(at point: NSPoint) {
        guard let picked = dragAxis, let current = metrics(for: picked) else { return }
        let resolved = current.metrics
        let along = picked == .vertical ? point.y - trackTop : point.x
        let grab = dragGrab ?? resolved.length / 2
        let travel = max(1, resolved.travel)
        let progress = min(1, max(0,
            (along - grab - ScrollIndicatorStyle.trackPadding) / travel))
        dragProgress = progress
        needsDisplay = true
        scroll(toProgress: progress, axis: picked)
    }

    private func scroll(toProgress progress: CGFloat, axis: Axis) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let visible = clip.bounds
        let size = document.frame.size
        var origin = visible.origin
        if axis == .vertical {
            let maxY = max(0, size.height + insets.top + insets.bottom - visible.height)
            let target = progress * maxY
            origin.y = document.isFlipped ? target - insets.top : maxY - target - insets.bottom
        } else {
            let maxX = max(0, size.width - visible.width)
            origin.x = progress * maxX
        }
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: visible.size))
        clip.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clip)
    }

    private func displayedProgress(for axis: Axis, fallback: CGFloat) -> CGFloat {
        if dragging, dragAxis == axis, let dragProgress { return dragProgress }
        return fallback
    }

    override func draw(_ dirtyRect: NSRect) {
        guard alpha > 0.001 else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let color = ScrollIndicatorStyle.fillColor(dark: dark)
            .withAlphaComponent(ScrollIndicatorStyle.fillOpacity(dark: dark) * alpha)
        color.setFill()
        for axis in [Axis.vertical, Axis.horizontal]
        where (axis == .vertical ? containsVertical : containsHorizontal) {
            guard let current = metrics(for: axis), current.isScrollable else { continue }
            let resolved = current.metrics
            let progress = displayedProgress(for: axis, fallback: resolved.progress)
            let thumbOffset = ScrollIndicatorStyle.trackPadding + progress * resolved.travel
            let rect: NSRect
            if axis == .vertical {
                rect = NSRect(x: bounds.maxX - ScrollIndicatorStyle.edgeInset - ScrollIndicatorStyle.thickness,
                              y: thumbOffset + trackTop,
                              width: ScrollIndicatorStyle.thickness,
                              height: resolved.length)
            } else {
                rect = NSRect(x: thumbOffset,
                              y: bounds.maxY - ScrollIndicatorStyle.edgeInset - ScrollIndicatorStyle.thickness,
                              width: resolved.length,
                              height: ScrollIndicatorStyle.thickness)
            }
            NSBezierPath(roundedRect: rect, xRadius: ScrollIndicatorStyle.thickness / 2,
                         yRadius: ScrollIndicatorStyle.thickness / 2).fill()
        }
    }
}

extension NSScrollView {
    func installAskyFadingViewport(axes: Axis.Set = .vertical, header: CGFloat = 0, fadesBottom: Bool = true) {
        installAskyScrollIndicator(axes: axes).enableEdgeFade(header: header, fadesBottom: fadesBottom)
    }

    @discardableResult
    func installAskyScrollIndicator(axes: Axis.Set = .vertical) -> AppKitScrollIndicatorView {
        AppKitScrollIndicatorView.install(on: self, axes: axes)
    }

    func flashAskyScrollIndicator() {
        for indicator in subviews.compactMap({ $0 as? AppKitScrollIndicatorView }) {
            indicator.flash()
        }
    }
}
