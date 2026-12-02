import AppKit
import Foundation

/// Single-snapshot Cocoa↔AX coordinate converter anchored to the primary display.
struct AXDisplayGeometry {
    let anchorHeight: CGFloat

    @MainActor
    init(screens: [NSScreen]) {
        let primary = screens.first { $0.frame.origin == .zero } ?? screens.first
        anchorHeight = primary?.frame.height ?? 0
    }

    init(anchorHeight: CGFloat) {
        self.anchorHeight = anchorHeight
    }

    func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.origin.x, y: anchorHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// All rectangles use Accessibility coordinates: origin at the primary display's top-left, y down.
enum LauncherWindowDisplayLayout {
    static func target(
        for window: CGRect, displays: [CGRect], direction: Int, excluded: Set<Int> = []
    ) -> Int? {
        guard displays.count > 1, direction == -1 || direction == 1 else { return nil }
        let xs = displays.map(\.midX), ys = displays.map(\.midY)
        let horizontal = xs.max()! - xs.min()! >= ys.max()! - ys.min()!
        let order = displays.indices.sorted { a, b in
            let first = horizontal ? displays[a].midX : displays[a].midY
            let second = horizontal ? displays[b].midX : displays[b].midY
            if first != second { return first < second }
            let secondaryA = horizontal ? displays[a].midY : displays[a].midX
            let secondaryB = horizontal ? displays[b].midY : displays[b].midX
            return secondaryA == secondaryB ? a < b : secondaryA < secondaryB
        }
        guard let current = source(for: window, displays: displays),
              let index = order.firstIndex(of: current) else { return nil }
        let count = order.count
        for step in 1..<count {
            let offset = (index + direction * step) % count
            let candidate = order[offset < 0 ? offset + count : offset]
            if !excluded.contains(candidate) { return candidate }
        }
        return nil
    }

    static func coversDisplay(_ bounds: CGRect, display: CGRect, tolerance: CGFloat = 2) -> Bool {
        guard display.width > 0, display.height > 0 else { return false }
        return abs(bounds.minX - display.minX) <= tolerance
            && abs(bounds.minY - display.minY) <= tolerance
            && abs(bounds.width - display.width) <= tolerance
            && abs(bounds.height - display.height) <= tolerance
    }

    /// Matches on-screen bounds (or the per-app union of layer-0 windows on a display) that could belong
    /// to a native fullscreen space, including Chrome's split immersive fullscreen windows, notch/menu-bar
    /// top insets, and Split View tiles. Final confirmation still checks `AXFullScreen == true`.
    static func isFullScreenCandidate(
        _ bounds: CGRect, display: CGRect, maxTopInset: CGFloat = 44, tolerance: CGFloat = 2
    ) -> Bool {
        guard display.width > 0, display.height > 0, !bounds.isNull, !bounds.isEmpty else { return false }
        let touchesBottom = abs(bounds.maxY - display.maxY) <= tolerance
        let topWithinFullScreenRange = bounds.minY >= display.minY - tolerance
            && bounds.minY <= display.minY + maxTopInset + tolerance
        guard touchesBottom && topWithinFullScreenRange else { return false }

        let coversWidth = abs(bounds.minX - display.minX) <= tolerance
            && abs(bounds.maxX - display.maxX) <= tolerance
        if coversWidth { return true }

        let touchesHorizontalEdge = abs(bounds.minX - display.minX) <= tolerance
            || abs(bounds.maxX - display.maxX) <= tolerance
        return touchesHorizontalEdge && bounds.width >= display.width * 0.25
    }

    static func frame(for window: CGRect, source: CGRect, destination: CGRect) -> CGRect {
        let size = CGSize(width: min(window.width, destination.width), height: min(window.height, destination.height))
        let x = (window.minX - source.minX) / max(1, source.width - window.width)
        let y = (window.minY - source.minY) / max(1, source.height - window.height)
        return CGRect(x: destination.minX + min(1, max(0, x)) * (destination.width - size.width),
                      y: destination.minY + min(1, max(0, y)) * (destination.height - size.height),
                      width: size.width, height: size.height)
    }

    /// Maps `window` proportionally from `source` to `destination`, rounded and clamped to `destination`.
    static func proportionalFrame(for window: CGRect, source: CGRect, destination: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else {
            return rounded(clamped(window, into: destination))
        }
        let relativeX = (window.minX - source.minX) / source.width
        let relativeY = (window.minY - source.minY) / source.height
        let scaled = CGRect(
            x: destination.minX + relativeX * destination.width,
            y: destination.minY + relativeY * destination.height,
            width: min(destination.width, window.width / source.width * destination.width),
            height: min(destination.height, window.height / source.height * destination.height)
        )
        return rounded(clamped(scaled, into: destination))
    }

    static func centered(_ size: CGSize, in slot: CGRect) -> CGRect {
        CGRect(
            x: slot.minX + (slot.width - size.width) / 2,
            y: slot.minY + (slot.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }

    static func rounded(_ rect: CGRect) -> CGRect {
        let minX = rect.minX.rounded()
        let minY = rect.minY.rounded()
        let maxX = rect.maxX.rounded()
        let maxY = rect.maxY.rounded()
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    static func clamped(_ frame: CGRect, into box: CGRect) -> CGRect {
        let x = min(max(frame.minX, box.minX), max(box.minX, box.maxX - frame.width))
        let y = min(max(frame.minY, box.minY), max(box.minY, box.maxY - frame.height))
        return CGRect(x: x, y: y, width: frame.width, height: frame.height)
    }

    static func source(for window: CGRect, displays: [CGRect]) -> Int? {
        displays.indices.max { a, b in
            let areaA = area(window.intersection(displays[a]))
            let areaB = area(window.intersection(displays[b]))
            if areaA != areaB { return areaA < areaB }
            return distance(window, displays[a]) > distance(window, displays[b])
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        pow(a.midX - b.midX, 2) + pow(a.midY - b.midY, 2)
    }
}
