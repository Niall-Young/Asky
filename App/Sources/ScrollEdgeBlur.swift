import AppKit
import QuartzCore
import SwiftUI

/// Pure math for smooth scroll-edge opacity fades and progressive variable blur.
enum ScrollEdgeFadeCurve {
    static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// Half-cosine with zero slope at both ends.
    static func ramp(_ t: CGFloat) -> CGFloat {
        (1 - cos(.pi * t)) / 2
    }

    /// Smooth S-curve opacity ramp from `0` (clear) to `1` (full contrast).
    static func opacity(at t: CGFloat, exponent: CGFloat = 1.35) -> CGFloat {
        let s = smoothstep(t)
        return s <= 0 ? 0 : pow(s, exponent)
    }

    /// Progressive concave blur weight from `1` (at the outer chrome rim) tapering
    /// quickly down to `0` (at the inner viewport edge) so scrolled rows soften gently
    /// instead of smearing into a heavy fog as soon as they enter the header or footer.
    static func blurWeight(atNormalizedDistanceFromChrome t: CGFloat) -> CGFloat {
        let clamped = min(1, max(0, t))
        let remaining = 1 - clamped
        return remaining <= 0 ? 0 : pow(remaining, 1.35)
    }

    /// Generates smooth top-edge mask stops for a pane whose content scrolls behind a fixed header.
    /// - Parameters:
    ///   - height: Total viewport height in points.
    ///   - clearEnd: Distance from top (`y = 0`) that remains fully clear at the window rim.
    ///   - fadeEnd: Distance from top where rows return to full 100% contrast.
    static func topHeaderStops(height: CGFloat, clearEnd: CGFloat, fadeEnd: CGFloat,
                               strength: CGFloat) -> [Gradient.Stop] {
        guard height > 0 else { return [.init(color: .black, location: 0)] }
        let clampedFadeEnd = min(height, max(0, fadeEnd))
        let clampedClearEnd = min(clampedFadeEnd, max(0, clearEnd))
        let span = clampedFadeEnd - clampedClearEnd
        guard span > 0.5 else {
            return [
                .init(color: .clear, location: 0),
                .init(color: .black, location: clampedFadeEnd / height)
            ]
        }

        // The Settings and AI headers keep their original rim and sampled profile.
        let steps = clearEnd > 0 ? 14 : 24
        var stops: [Gradient.Stop] = clearEnd > 0 ? [.init(color: .clear, location: 0)] : []
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let y = clampedClearEnd + span * t
            let alpha = clearEnd > 0 ? opacity(at: t) : 1 - strength * ramp(1 - t)
            stops.append(.init(color: .black.opacity(alpha),
                               location: y / height))
        }
        return stops
    }

    /// Keep the full footer span even near the last row. Only the strength changes.
    static func bottomFooterStops(height: CGFloat, fadeStartY: CGFloat, strength: CGFloat) -> [Gradient.Stop] {
        (0...24).map { step in
            let t = CGFloat(step) / 24
            let alpha = 1 - strength * ramp(t)
            return .init(color: .black.opacity(alpha), location: (fadeStartY + (height - fadeStartY) * t) / height)
        }
    }
}

/// The edge width follows the viewport or its overlapping controls. Scrolling
/// changes mask strength and blur radius without squeezing either ramp.
struct ScrollEdgeFade: Equatable, Sendable {
    /// Keep keyboard selection outside both compact ramps.
    static let menuMargin: CGFloat = {
        let height = LauncherLayout.expandedHeight
        let fade = ScrollEdgeFade(offset: 20, viewport: height, total: height + 40, compact: true)
        return ceil(max(fade.top, fade.bottom)) + 1
    }()

    private(set) var blurSpec = ScrollEdgeBlurSpec()
    private var bottomStrength: CGFloat = 0
    private var topStrength: CGFloat = 1
    private var headerRim: CGFloat = 0
    private(set) var top: CGFloat = 0
    private(set) var bottom: CGFloat = 0

    init(offset: CGFloat = 0, viewport: CGFloat = 0, total: CGFloat = 0,
         header: CGFloat = 0, footer: CGFloat = 0, preserveHeader: Bool = false,
         compact: Bool = false, fadesBottom: Bool = true) {
        guard ScrollIndicatorStyle.isScrollable(viewport: viewport, total: total) else { return }
        let travel = max(0, offset)
        let remaining = total - viewport - travel
        let exposed = min(viewport / 2, compact ? 24 : 28)
        // A half-point divider and native backing-pixel rounding can leave
        // a small residual offset even when a menu is at rest.
        let tolerance: CGFloat = compact ? 1 + SettingsChoiceLayout.dividerHeight : 1
        let lockedHeader = preserveHeader || (!fadesBottom && header > 0)
        let topProgress = lockedHeader ? min(1, travel / 20)
            : ScrollEdgeFadeCurve.smoothstep((travel - (compact ? tolerance : 0)) / 20)
        let bottomProgress = ScrollEdgeFadeCurve.smoothstep((remaining - tolerance) / 20)
        let upper = header > 0 ? header : exposed
        if topProgress > 0 {
            top = upper
            if lockedHeader {
                headerRim = upper * 0.06
                top += min(8, upper * 0.125) * topProgress
            } else {
                topStrength = topProgress
            }
            blurSpec.topFadeEnd = upper
            blurSpec.topMaxRadius = min(2.6, upper * 0.041) * topProgress
        }
        if fadesBottom && bottomProgress > 0 {
            let lower = footer > 0 ? footer : exposed
            bottom = min(lower, max(0, viewport - top))
            bottomStrength = bottomProgress
            blurSpec.bottomFadeHeight = bottom
            blurSpec.bottomMaxRadius = min(1.8, bottom * 0.032) * bottomProgress
        }
    }

    init(frame: CGRect, viewport: CGFloat, header: CGFloat = 0, footer: CGFloat = 0,
         preserveHeader: Bool = false, compact: Bool = false, fadesBottom: Bool = true) {
        self.init(offset: -frame.minY, viewport: viewport, total: frame.height,
                  header: header, footer: footer, preserveHeader: preserveHeader, compact: compact, fadesBottom: fadesBottom)
    }

    func stops(height: CGFloat) -> [Gradient.Stop] {
        let height = max(1, height)
        let start = max(0, height - bottom)
        let end = min(start, top)
        var stops: [Gradient.Stop] = end > 0 ? ScrollEdgeFadeCurve.topHeaderStops(
            height: height, clearEnd: min(end, headerRim), fadeEnd: end, strength: topStrength
        ) : [.init(color: .black, location: 0)]
        if bottom > 0 {
            stops += ScrollEdgeFadeCurve.bottomFooterStops(
                height: height, fadeStartY: start,
                strength: bottomStrength
            )
        } else {
            stops.append(.init(color: .black, location: 1))
        }
        return stops
    }
}

extension View {
    func scrollEdgeFade(_ fade: ScrollEdgeFade, leadingInset: CGFloat = 0) -> some View {
        mask {
            GeometryReader { geometry in
                LinearGradient(stops: fade.stops(height: geometry.size.height),
                               startPoint: .top, endPoint: .bottom)
                    .padding(.leading, leadingInset)
            }
        }
        .overlay {
            if fade.blurSpec.isActive {
                ScrollEdgeBlurOverlay(spec: fade.blurSpec)
                    .allowsHitTesting(false)
                    .padding(.leading, leadingInset)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct ScrollViewportMetrics: Equatable, Sendable {
    var frame: CGRect = .zero
    var fade = ScrollEdgeFade()

    init() {}

    init(_ geometry: GeometryProxy, header: CGFloat = 0, footer: CGFloat = 0,
         compact: Bool = false, fadesBottom: Bool = true) {
        frame = geometry.frame(in: .scrollView)
        fade = ScrollEdgeFade(frame: frame, viewport: geometry.bounds(of: .scrollView)?.height ?? 0,
                              header: header, footer: footer, compact: compact, fadesBottom: fadesBottom)
    }
}

/// Configuration for scoped edge-only progressive blur along the top and/or bottom
/// bands of a scroll view.
struct ScrollEdgeBlurSpec: Equatable, Sendable {
    /// Distance from the top edge (`y = 0`) that receives maximum top blur.
    var topSolidEnd: CGFloat = 0
    /// Distance from the top edge where top blur finishes tapering smoothly to `0`.
    var topFadeEnd: CGFloat = 0
    /// Maximum top blur radius in points (0 disables top blur).
    var topMaxRadius: CGFloat = 0

    /// Distance from the bottom edge where bottom blur finishes tapering smoothly to `0`.
    var bottomFadeHeight: CGFloat = 0
    /// Distance from the bottom edge that receives maximum bottom blur.
    var bottomSolidHeight: CGFloat = 0
    /// Maximum bottom blur radius in points (0 disables bottom blur).
    var bottomMaxRadius: CGFloat = 0

    var isTopActive: Bool { topFadeEnd > 0.5 && topMaxRadius > 0.1 }
    var isBottomActive: Bool { bottomFadeHeight > 0.5 && bottomMaxRadius > 0.1 }
    var isActive: Bool { isTopActive || isBottomActive }
}

/// Renders GPU-accelerated progressive edge blur strictly over the top/bottom chrome
/// bands using isolated in-window `CABackdropLayer` strips with `CAFilter("variableBlur")`.
///
/// Crucially, this NEVER attaches `CALayer.filters` or `layerUsesCoreImageFilters` to the
/// `NSScrollView` itself—which on macOS forces 1x Core Image rasterization of the entire
/// scroll subtree and makes Retina list rows blurry. Leaving the scroll view unfiltered
/// keeps all middle content at native 2x Retina sharpness while softly blurring only
/// content passing beneath pinned header/footer chrome.
struct ScrollEdgeBlurOverlay: NSViewRepresentable {
    let spec: ScrollEdgeBlurSpec

    func makeNSView(context: Context) -> EdgeBlurHostView {
        let view = EdgeBlurHostView()
        view.spec = spec
        return view
    }

    func updateNSView(_ view: EdgeBlurHostView, context: Context) {
        view.spec = spec
        view.sync()
    }

    @MainActor
    final class EdgeBlurHostView: NSView {
        private static let maskResolution = 128
        private static let filterFactorySelector = NSSelectorFromString("filterWithType:")

        private struct EdgeCacheKey: Equatable {
            let radiusTenths: Int
            let solidPermille: Int
            let fromTop: Bool
        }

        var spec = ScrollEdgeBlurSpec()
        private var topBackdrop: CALayer?
        private var bottomBackdrop: CALayer?
        private var topKey: EdgeCacheKey?
        private var bottomKey: EdgeCacheKey?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // Keep standard bottom-up coordinates (`layer.isGeometryFlipped == false`) so
        // `CGImage` row 0 maps directly to visual top, matching AppKit's `NSScrollPocket`.
        override var isFlipped: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sync()
        }

        override func layout() {
            super.layout()
            sync()
        }

        func sync() {
            wantsLayer = true
            guard let hostLayer = layer else { return }
            let size = bounds.size
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            guard size.width > 1, size.height > 1 else {
                deactivate(&topBackdrop, key: &topKey)
                deactivate(&bottomBackdrop, key: &bottomKey)
                return
            }

            let topHeight = spec.isTopActive ? min(size.height, max(0, spec.topFadeEnd)) : 0
            let bottomHeight = spec.isBottomActive ? min(size.height - topHeight, max(0, spec.bottomFadeHeight)) : 0

            if topHeight > 0.5, spec.topMaxRadius > 0.1 {
                let solidFraction = min(0.95, max(0, spec.topSolidEnd / topHeight))
                let frame = CGRect(x: 0, y: size.height - topHeight, width: size.width, height: topHeight)
                configureEdge(
                    backdrop: &topBackdrop,
                    cacheKey: &topKey,
                    in: hostLayer,
                    frame: frame,
                    radius: spec.topMaxRadius,
                    solidFraction: solidFraction,
                    fromTop: true,
                    contentsScale: scale
                )
            } else {
                deactivate(&topBackdrop, key: &topKey)
            }

            if bottomHeight > 0.5, spec.bottomMaxRadius > 0.1 {
                let solidFraction = min(0.95, max(0, spec.bottomSolidHeight / bottomHeight))
                let frame = CGRect(x: 0, y: 0, width: size.width, height: bottomHeight)
                configureEdge(
                    backdrop: &bottomBackdrop,
                    cacheKey: &bottomKey,
                    in: hostLayer,
                    frame: frame,
                    radius: spec.bottomMaxRadius,
                    solidFraction: solidFraction,
                    fromTop: false,
                    contentsScale: scale
                )
            } else {
                deactivate(&bottomBackdrop, key: &bottomKey)
            }
        }

        private func configureEdge(
            backdrop: inout CALayer?,
            cacheKey: inout EdgeCacheKey?,
            in hostLayer: CALayer,
            frame: CGRect,
            radius: CGFloat,
            solidFraction: CGFloat,
            fromTop: Bool,
            contentsScale: CGFloat
        ) {
            let layer: CALayer
            if let existing = backdrop {
                layer = existing
            } else if let created = Self.makeBackdropLayer() {
                hostLayer.addSublayer(created)
                backdrop = created
                layer = created
            } else {
                return
            }

            layer.frame = frame
            layer.contentsScale = contentsScale
            layer.isHidden = false
            Self.setBackdropEnabled(layer, true)

            let key = EdgeCacheKey(
                radiusTenths: Int((radius * 10).rounded()),
                solidPermille: Int((solidFraction * 1000).rounded()),
                fromTop: fromTop
            )
            guard key != cacheKey || (layer.filters ?? []).isEmpty else { return }
            cacheKey = key

            guard let filter = Self.makeVariableBlurFilter(
                radius: CGFloat(key.radiusTenths) / 10,
                solidFraction: CGFloat(key.solidPermille) / 1000,
                fromTop: fromTop
            ) else {
                deactivate(&backdrop, key: &cacheKey)
                return
            }
            layer.filters = [filter]
        }

        private func deactivate(_ backdrop: inout CALayer?, key: inout EdgeCacheKey?) {
            key = nil
            guard let layer = backdrop else { return }
            layer.filters = nil
            Self.setBackdropEnabled(layer, false)
            layer.isHidden = true
        }

        private static func makeBackdropLayer() -> CALayer? {
            guard let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return nil }
            let layer = cls.init()
            layer.masksToBounds = true
            layer.isOpaque = false
            // Capture only in-window layers (matching AppKit's `NSScrollPocket`) so
            // translucent `NSGlassEffectView` panels are never re-blurred or darkened.
            if layer.responds(to: NSSelectorFromString("setWindowServerAware:")) {
                layer.setValue(false, forKey: "windowServerAware")
            }
            if layer.responds(to: NSSelectorFromString("setScale:")) {
                layer.setValue(1.0, forKey: "scale")
            }
            return layer
        }

        private static func setBackdropEnabled(_ layer: CALayer, _ enabled: Bool) {
            if layer.responds(to: NSSelectorFromString("setEnabled:")) {
                layer.setValue(enabled, forKey: "enabled")
            }
        }

        private static func makeVariableBlurFilter(
            radius: CGFloat,
            solidFraction: CGFloat,
            fromTop: Bool
        ) -> NSObject? {
            guard let filterClass = NSClassFromString("CAFilter") as? NSObject.Type,
                  filterClass.responds(to: filterFactorySelector),
                  let filter = filterClass.perform(filterFactorySelector, with: "variableBlur")?
                    .takeUnretainedValue() as? NSObject,
                  let maskImage = makeMaskImage(solidFraction: solidFraction, fromTop: fromTop) else {
                return nil
            }
            filter.setValue(radius, forKey: "inputRadius")
            filter.setValue(maskImage, forKey: "inputMaskImage")
            filter.setValue(true, forKey: "inputNormalizeEdges")
            filter.setValue(true, forKey: "inputDither")
            return filter
        }

        /// Builds a 1x128 vertical RGBA ramp whose alpha (and premultiplied RGB) smoothly
        /// tapers from `1` at the outer chrome rim down to `0` at the inner viewport seam.
        private static func makeMaskImage(solidFraction: CGFloat, fromTop: Bool) -> CGImage? {
            let count = maskResolution
            var bytes = [UInt8](repeating: 0, count: count * 4)
            let denom = CGFloat(max(1, count - 1))
            let clampedSolid = min(0.95, max(0, solidFraction))
            let taperSpan = max(0.05, 1 - clampedSolid)

            for row in 0..<count {
                // In a non-flipped `CALayer`, `CGImage` row 0 is visual top and row `count - 1` is visual bottom.
                let normalizedFromTop = CGFloat(row) / denom
                let distFromEdge = fromTop ? normalizedFromTop : (1 - normalizedFromTop)
                let weight: CGFloat
                if distFromEdge <= clampedSolid {
                    weight = 1
                } else {
                    let t = (distFromEdge - clampedSolid) / taperSpan
                    weight = ScrollEdgeFadeCurve.blurWeight(atNormalizedDistanceFromChrome: t)
                }
                let byte = UInt8(min(255, max(0, Int((weight * 255).rounded()))))
                let offset = row * 4
                bytes[offset + 0] = byte
                bytes[offset + 1] = byte
                bytes[offset + 2] = byte
                bytes[offset + 3] = byte
            }

            let data = Data(bytes)
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(
                width: 1,
                height: count,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        }
    }
}
