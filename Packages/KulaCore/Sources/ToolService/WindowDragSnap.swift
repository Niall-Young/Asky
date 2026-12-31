import CoreGraphics
import Foundation

/// A single gesture, entirely in AX points (top left origin). Pointer samples
/// preserve the path even when a slower AX client coalesces frame reads.
public struct WindowDragSnap: Sendable {
    public typealias Screen = WindowTilingEngine.Screen
    public typealias Placement = WindowTilingEngine.Placement

    public let initialFrame: CGRect
    public private(set) var expectedSize: CGSize
    public private(set) var preview: Placement?
    public private(set) var cancelled = false
    public private(set) var dwellDeadline: TimeInterval?

    private let start: CGPoint
    private let screens: [Screen]
    private let gap: CGFloat
    private let screenGap: CGFloat
    private var pointer: CGPoint
    private var distance: CGFloat = 0
    private var preSnapSize: CGSize?
    private var screenID: Int?
    private var outsideBands = false
    private var seam: Edge?
    private var bottomEntry: WindowTilingCommandID?
    private var candidate: Placement?

    public init(start: CGPoint, initialFrame: CGRect, preSnapSize: CGSize? = nil,
                screens: [Screen], gap: CGFloat, screenGap: CGFloat? = nil) {
        self.start = start
        self.initialFrame = initialFrame
        self.preSnapSize = preSnapSize
        self.screens = screens
        self.gap = gap
        self.screenGap = screenGap ?? gap
        pointer = start
        expectedSize = initialFrame.size
    }

    public mutating func cancel() {
        cancelled = true
        preview = nil
        dwellDeadline = nil
    }

    /// Only a frame observation may arm a new target. A change of screen
    /// or a departure from a hot region disarms the old preview immediately.
    public mutating func track(_ point: CGPoint, at time: TimeInterval) {
        guard !cancelled else { return }
        distance += hypot(point.x - pointer.x, point.y - pointer.y)
        pointer = point
        candidate = placement(at: time)
        if preview != candidate { preview = nil }
    }

    /// Returns a drag-out write, at most once. The caller stops sampling as
    /// soon as cancelled, including on a failed read or external resize.
    public mutating func observe(frame: CGRect?) -> CGRect? {
        guard !cancelled, let frame, matchesSize(frame) else {
            cancel()
            return nil
        }
        let movement = hypot(frame.minX - initialFrame.minX, frame.minY - initialFrame.minY)
        guard movement >= 2 else {
            preview = nil
            if distance > 24 { cancel() }
            return nil
        }
        preview = candidate
        guard let size = preSnapSize, movement >= 16, outsideBands,
              initialFrame.width > 0 else { return nil }
        preSnapSize = nil
        let ratio = min(1, max(0, (start.x - initialFrame.minX) / initialFrame.width))
        let origin = CGPoint(x: pointer.x - ratio * size.width, y: pointer.y - (start.y - initialFrame.minY))
        expectedSize = size
        return CGRect(origin: origin, size: size)
    }

    private func matchesSize(_ frame: CGRect) -> Bool {
        abs(frame.width - expectedSize.width) <= 2 && abs(frame.height - expectedSize.height) <= 2
    }

    public mutating func release(at point: CGPoint, time: TimeInterval) -> Placement? {
        track(point, at: time)
        defer { cancel() }
        return preview
    }

    private enum Edge { case left, right, top, bottom }

    private mutating func placement(at time: TimeInterval) -> Placement? {
        let screen = screens.first { $0.frame.contains(pointer) }
        if screen?.id != screenID {
            screenID = screen?.id
            seam = nil
            dwellDeadline = nil
            bottomEntry = nil
        }
        outsideBands = false
        guard let screen else { return nil }
        let frame = screen.frame
        let left = pointer.x - frame.minX, right = frame.maxX - pointer.x
        let top = pointer.y - frame.minY, bottom = frame.maxY - pointer.y
        let horizontal = min(left, right), vertical = min(top, bottom)
        let side: Edge = left < right ? .left : .right
        let end: Edge = top < bottom ? .top : .bottom
        let band: CGFloat = 12
        let corner = min(44, min(frame.width, frame.height) / 8)
        outsideBands = min(horizontal, vertical) > band

        // Test the actual overlapping segment, including either edge of a
        // corner. Visible frames only affect placements, never adjacency.
        let shared: Edge?
        if horizontal <= band && isShared(side, frame) {
            shared = side
        } else if vertical <= band && isShared(end, frame) {
            shared = end
        } else {
            shared = nil
        }
        let inBand = shared.map { ($0 == side ? horizontal : vertical) <= 6 } ?? false
        let activeSeam = inBand ? shared : nil
        if seam != activeSeam {
            seam = activeSeam
            dwellDeadline = seam == nil ? nil : time + 0.220
            bottomEntry = nil
        }
        if let deadline = dwellDeadline, time >= deadline { dwellDeadline = nil }
        guard shared == nil || (inBand && dwellDeadline == nil) else {
            bottomEntry = nil
            return nil
        }

        let command: WindowTilingCommandID
        let inCorner = horizontal <= corner && vertical <= corner && min(horizontal, vertical) <= band
        if bottom > band || inCorner { bottomEntry = nil }
        if inCorner {
            if top < bottom {
                command = left < right ? .topLeftQuarter : .topRightQuarter
            } else {
                command = left < right ? .bottomLeftQuarter : .bottomRightQuarter
            }
        } else if horizontal <= band {
            if top < frame.height / 4 { command = .topHalf }
            else if bottom < frame.height / 4 { command = .bottomHalf }
            else { command = left < right ? .leftHalf : .rightHalf }
        } else if top <= band {
            command = .maximize
        } else if bottom <= band {
            if left < frame.width / 3 {
                bottomEntry = .firstThird
                command = .firstThird
            } else if right <= frame.width / 3 {
                bottomEntry = .lastThird
                command = .lastThird
            } else {
                switch bottomEntry {
                case .firstThird: command = .firstTwoThirds
                case .lastThird: command = .lastTwoThirds
                default: command = .centerThird
                }
            }
        } else {
            return nil
        }

        // The cursor selects the display, even when most of the window is
        // still on the previous one. Do not cycle a repeated drag.
        return WindowTilingEngine.placement(for: .init(
            command: command, windowFrame: frame, screens: [screen], gap: gap, screenGap: screenGap
        ))
    }

    private func isShared(_ edge: Edge, _ frame: CGRect) -> Bool {
        screens.contains { other in
            guard other.id != screenID else { return false }
            let adjacent = other.frame
            let overlapsY = pointer.y >= adjacent.minY && pointer.y < adjacent.maxY
            let overlapsX = pointer.x >= adjacent.minX && pointer.x < adjacent.maxX
            switch edge {
            case .left: return overlapsY && adjacent.maxX == frame.minX
            case .right: return overlapsY && adjacent.minX == frame.maxX
            case .top: return overlapsX && adjacent.maxY == frame.minY
            case .bottom: return overlapsX && adjacent.minY == frame.maxY
            }
        }
    }
}
