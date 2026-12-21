import AppKit
import CoreImage
import QuartzCore
import SwiftUI

/// Pure math for smooth scroll-edge opacity fades and progressive variable blur.
enum ScrollEdgeFadeCurve {
    static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// Smooth S-curve opacity ramp from `0` (clear) to `1` (full contrast).
    /// Slightly weighted toward clear near `0` so scrolled rows dim decisively
    /// before touching fixed header/footer chrome while remaining crease-free.
    static func opacity(at t: CGFloat, exponent: CGFloat = 2.0) -> CGFloat {
        let s = smoothstep(t)
        return s <= 0 ? 0 : pow(s, exponent)
    }

    /// Smooth blur weight from `1` (at the chrome edge) down to `0` (in the clear viewport).
    static func blurWeight(atNormalizedDistanceFromChrome t: CGFloat) -> CGFloat {
        1 - smoothstep(t)
    }

    /// Generates smooth top-edge mask stops for a pane whose content scrolls behind a fixed header.
    /// - Parameters:
    ///   - height: Total viewport height in points.
    ///   - clearEnd: Distance from top (`y = 0`) that remains fully clear (above/across header text center).
    ///   - fadeEnd: Distance from top where rows return to full 100% contrast.
    static func topHeaderStops(height: CGFloat, clearEnd: CGFloat, fadeEnd: CGFloat,
                               exponent: CGFloat = 2.0, steps: Int = 12) -> [Gradient.Stop] {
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

        var stops: [Gradient.Stop] = [.init(color: .clear, location: 0)]
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let y = clampedClearEnd + span * t
            stops.append(.init(color: .black.opacity(opacity(at: t, exponent: exponent)),
                               location: y / height))
        }
        return stops
    }

    /// Generates smooth bottom-edge mask stops for a pane whose content scrolls behind a fixed footer.
    /// - Parameters:
    ///   - height: Total viewport height in points.
    ///   - fadeStartY: Y coordinate (from top) where content starts fading toward the footer.
    ///   - clearStartY: Y coordinate (from top) where content becomes completely transparent.
    static func bottomFooterStops(height: CGFloat, fadeStartY: CGFloat, clearStartY: CGFloat,
                                  exponent: CGFloat = 1.35, steps: Int = 10) -> [Gradient.Stop] {
        guard height > 0 else { return [.init(color: .black, location: 1)] }
        let clampedFadeStart = min(height, max(0, fadeStartY))
        let clampedClearStart = min(height, max(clampedFadeStart, clearStartY))
        let span = clampedClearStart - clampedFadeStart
        guard span > 0.5 else {
            return [
                .init(color: .black, location: clampedFadeStart / height),
                .init(color: .clear, location: clampedClearStart / height),
                .init(color: .clear, location: 1)
            ]
        }

        var stops: [Gradient.Stop] = []
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let y = clampedFadeStart + span * t
            stops.append(.init(color: .black.opacity(opacity(at: 1 - t, exponent: exponent)),
                               location: y / height))
        }
        if clampedClearStart < height {
            stops.append(.init(color: .clear, location: 1))
        }
        return stops
    }

    /// Smooth top or bottom edge stops for a short fixed-height fade band (e.g. popup menus).
    static func edgeFadeStops(fadeIn: Bool, exponent: CGFloat = 1.35, steps: Int = 8) -> [Gradient.Stop] {
        (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps)
            let progress = fadeIn ? t : 1 - t
            return .init(color: .black.opacity(opacity(at: progress, exponent: exponent)), location: t)
        }
    }
}

/// Configuration for per-pixel progressive blur along the top and/or bottom edges of a scroll view.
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

    var isActive: Bool {
        (topFadeEnd > 0.5 && topMaxRadius > 0.1) || (bottomFadeHeight > 0.5 && bottomMaxRadius > 0.1)
    }
}

/// Attaches a per-pixel Core Image `CIMaskedVariableBlur` filter to the enclosing `NSScrollView`'s
/// layer so content scrolling beneath pinned chrome blurs progressively without affecting the
/// window's translucent backdrop, resting rows, hit-testing, or AppKit controls.
struct ScrollEdgeBlurProbe: NSViewRepresentable {
    let spec: ScrollEdgeBlurSpec

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.spec = spec
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.spec = spec
        view.sync()
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }

    @MainActor
    final class ProbeView: NSView {
        private static let filterName = "asky.scrollEdgeVariableBlur"

        private struct CacheKey: Equatable {
            let widthPt: Int
            let heightPt: Int
            let flipped: Bool
            let topSolidPt: Int
            let topFadePt: Int
            let topRadiusTenths: Int
            let bottomSolidPt: Int
            let bottomFadePt: Int
            let bottomRadiusTenths: Int
        }

        var spec = ScrollEdgeBlurSpec()
        private weak var observedScrollView: NSScrollView?
        private var lastKey: CacheKey?
        private var installedFilter = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sync()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            sync()
        }

        override func layout() {
            super.layout()
            sync()
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            if let scroll = observedScrollView, installedFilter {
                removeFilter(from: scroll)
            }
            observedScrollView = nil
            lastKey = nil
        }

        @objc private func handleScrollViewGeometryChange(_ notification: Notification) {
            sync()
        }

        func sync() {
            guard let scroll = enclosingScrollView else { return }
            if observedScrollView !== scroll {
                if let previous = observedScrollView, installedFilter {
                    removeFilter(from: previous)
                }
                NotificationCenter.default.removeObserver(self)
                observedScrollView = scroll
                lastKey = nil
                scroll.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleScrollViewGeometryChange(_:)),
                    name: NSView.frameDidChangeNotification,
                    object: scroll
                )
            }

            let bounds = scroll.bounds
            guard spec.isActive, bounds.width > 1, bounds.height > 1 else {
                if installedFilter {
                    removeFilter(from: scroll)
                }
                lastKey = nil
                return
            }

            scroll.wantsLayer = true
            guard let layer = scroll.layer else { return }

            // Core Animation evaluates `CALayer.filters` (`CIMaskedVariableBlur`) in
            // 1x layer point coordinates (`bounds`), even on 2x Retina displays.
            let widthPt = max(1, Int(ceil(bounds.width)))
            let heightPt = max(1, Int(ceil(bounds.height)))

            let topFade = max(0, min(bounds.height, spec.topFadeEnd))
            let topSolid = max(0, min(topFade, spec.topSolidEnd))
            let topRadius = max(0, spec.topMaxRadius)

            let bottomFade = max(0, min(bounds.height, spec.bottomFadeHeight))
            let bottomSolid = max(0, min(bottomFade, spec.bottomSolidHeight))
            let bottomRadius = max(0, spec.bottomMaxRadius)

            let maxRadiusPt = max(topRadius, bottomRadius)
            guard maxRadiusPt > 0.1 else {
                if installedFilter { removeFilter(from: scroll) }
                lastKey = nil
                return
            }

            let key = CacheKey(
                widthPt: widthPt,
                heightPt: heightPt,
                flipped: layer.isGeometryFlipped,
                topSolidPt: Int(topSolid.rounded()),
                topFadePt: Int(topFade.rounded()),
                topRadiusTenths: Int((topRadius * 10).rounded()),
                bottomSolidPt: Int(bottomSolid.rounded()),
                bottomFadePt: Int(bottomFade.rounded()),
                bottomRadiusTenths: Int((bottomRadius * 10).rounded())
            )
            guard key != lastKey || !installedFilter else { return }
            lastKey = key

            guard let maskImage = Self.makeMaskImage(
                widthPt: widthPt,
                heightPt: heightPt,
                topSolidPt: CGFloat(key.topSolidPt),
                topFadePt: CGFloat(key.topFadePt),
                topWeight: topRadius / maxRadiusPt,
                bottomSolidPt: CGFloat(key.bottomSolidPt),
                bottomFadePt: CGFloat(key.bottomFadePt),
                bottomWeight: bottomRadius / maxRadiusPt,
                layerIsGeometryFlipped: layer.isGeometryFlipped
            ),
                  let filter = CIFilter(name: "CIMaskedVariableBlur") else {
                return
            }

            filter.name = Self.filterName
            filter.setValue(maxRadiusPt, forKey: kCIInputRadiusKey)
            filter.setValue(maskImage, forKey: "inputMask")

            if !scroll.layerUsesCoreImageFilters {
                scroll.layerUsesCoreImageFilters = true
            }
            var filters = (layer.filters ?? []).filter { ($0 as? CIFilter)?.name != Self.filterName }
            filters.append(filter)
            layer.filters = filters
            installedFilter = true
        }

        private func removeFilter(from scroll: NSScrollView) {
            installedFilter = false
            guard let layer = scroll.layer else { return }
            let remaining = (layer.filters ?? []).filter { ($0 as? CIFilter)?.name != Self.filterName }
            layer.filters = remaining.isEmpty ? nil : remaining
            if remaining.isEmpty {
                scroll.layerUsesCoreImageFilters = false
            }
        }

        /// Builds a 1-point-wide vertical grayscale mask stretched across `widthPt` so Core Image
        /// evaluates progressive blur per vertical point with negligible memory and CPU cost.
        private static func makeMaskImage(
            widthPt: Int,
            heightPt: Int,
            topSolidPt: CGFloat,
            topFadePt: CGFloat,
            topWeight: CGFloat,
            bottomSolidPt: CGFloat,
            bottomFadePt: CGFloat,
            bottomWeight: CGFloat,
            layerIsGeometryFlipped: Bool
        ) -> CIImage? {
            var bytes = [UInt8](repeating: 0, count: heightPt)
            let heightF = CGFloat(heightPt)

            for row in 0..<heightPt {
                // `CGImage` row 0 maps to `CIImage` top (y = height - 1).
                // On a flipped layer (`isGeometryFlipped == true`), Core Animation maps
                // `CIImage` y = 0 to visual top, so invert the row mapping to keep visual top aligned.
                let visualYFromTop: CGFloat = layerIsGeometryFlipped
                    ? CGFloat(heightPt - 1 - row)
                    : CGFloat(row)
                let visualYFromBottom = heightF - 1 - visualYFromTop

                var weight: CGFloat = 0

                if topWeight > 0, topFadePt > 0.5, visualYFromTop < topFadePt {
                    let span = max(1, topFadePt - topSolidPt)
                    let t = visualYFromTop <= topSolidPt ? 0 : (visualYFromTop - topSolidPt) / span
                    weight = max(weight, topWeight * ScrollEdgeFadeCurve.blurWeight(atNormalizedDistanceFromChrome: t))
                }

                if bottomWeight > 0, bottomFadePt > 0.5, visualYFromBottom < bottomFadePt {
                    let span = max(1, bottomFadePt - bottomSolidPt)
                    let t = visualYFromBottom <= bottomSolidPt ? 0 : (visualYFromBottom - bottomSolidPt) / span
                    weight = max(weight, bottomWeight * ScrollEdgeFadeCurve.blurWeight(atNormalizedDistanceFromChrome: t))
                }

                bytes[row] = UInt8(min(255, max(0, Int((weight * 255).rounded()))))
            }

            let data = Data(bytes)
            guard let provider = CGDataProvider(data: data as CFData),
                  let cgImage = CGImage(
                      width: 1,
                      height: heightPt,
                      bitsPerComponent: 8,
                      bitsPerPixel: 8,
                      bytesPerRow: 1,
                      space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: provider,
                      decode: nil,
                      shouldInterpolate: false,
                      intent: .defaultIntent
                  ) else {
                return nil
            }

            return CIImage(cgImage: cgImage)
                .transformed(by: CGAffineTransform(scaleX: CGFloat(widthPt), y: 1))
        }
    }
}
