import CoreGraphics
import Foundation

/// Anchor used to re-seat a window when an application enforces a minimum or maximum size.
public struct WindowTilingAnchor: Equatable, Sendable {
    /// `.min` is left / top in AX coordinate space (+Y points downward).
    public enum Axis: Equatable, Sendable { case min, center, max }

    public var horizontal: Axis
    public var vertical: Axis

    public init(horizontal: Axis, vertical: Axis) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public static let topLeading = Self(horizontal: .min, vertical: .min)
    public static let centered = Self(horizontal: .center, vertical: .center)

    func fitted(_ size: CGSize, in slot: CGRect, bounds: CGRect) -> CGRect {
        if size == slot.size { return slot }
        return WindowTilingEngine.rounded(WindowTilingEngine.clamped(place(size, in: slot), into: bounds))
    }

    public func place(_ size: CGSize, in slot: CGRect) -> CGRect {
        func axisOrigin(_ axis: Axis, minEdge: CGFloat, slotLength: CGFloat, length: CGFloat) -> CGFloat {
            switch axis {
            case .min: minEdge
            case .center: minEdge + (slotLength - length) / 2
            case .max: minEdge + slotLength - length
            }
        }
        return CGRect(
            x: axisOrigin(horizontal, minEdge: slot.minX, slotLength: slot.width, length: size.width),
            y: axisOrigin(vertical, minEdge: slot.minY, slotLength: slot.height, length: size.height),
            width: size.width,
            height: size.height
        )
    }
}

/// Pure geometry engine operating exclusively in Accessibility coordinate space
/// (origin at primary display's top-left, +Y downward, units in points).
public enum WindowTilingEngine {
    public struct Screen: Equatable, Sendable {
        public let id: Int
        public let frame: CGRect
        public let visibleFrame: CGRect

        public init(id: Int, frame: CGRect, visibleFrame: CGRect) {
            self.id = id
            self.frame = frame
            self.visibleFrame = visibleFrame
        }
    }

    public struct Input: Equatable, Sendable {
        public var command: WindowTilingCommandID
        public var windowFrame: CGRect
        public var screens: [Screen]
        public var gap: CGFloat
        public var screenGap: CGFloat
        public var step: Int
        public var cycle: WindowCycleMode
        public var originScreenID: Int?
        public var restoreFrame: CGRect?
        public var lastTileCommand: WindowTilingCommandID?
        public var wrapsDisplays: Bool
        public var keepsProportions: Bool
        public var excludedDisplayIDs: Set<Int>

        public init(
            command: WindowTilingCommandID,
            windowFrame: CGRect,
            screens: [Screen],
            gap: CGFloat = 0,
            screenGap: CGFloat? = nil,
            step: Int = 0,
            cycle: WindowCycleMode = .off,
            originScreenID: Int? = nil,
            restoreFrame: CGRect? = nil,
            lastTileCommand: WindowTilingCommandID? = nil,
            wrapsDisplays: Bool = true,
            keepsProportions: Bool = true,
            excludedDisplayIDs: Set<Int> = []
        ) {
            self.command = command
            self.windowFrame = windowFrame
            self.screens = screens
            self.gap = gap
            self.screenGap = screenGap ?? gap
            self.step = step
            self.cycle = cycle
            self.originScreenID = originScreenID
            self.restoreFrame = restoreFrame
            self.lastTileCommand = lastTileCommand
            self.wrapsDisplays = wrapsDisplays
            self.keepsProportions = keepsProportions
            self.excludedDisplayIDs = excludedDisplayIDs
        }
    }

    public struct Placement: Equatable, Sendable {
        public var frame: CGRect
        public var screenID: Int
        public var anchor: WindowTilingAnchor
        public var resizes: Bool
        /// Fractional grid tile the window now occupies, so display moves can re-derive it cleanly.
        public var tile: WindowTilingCommandID?

        /// Maximize fills the usable display even when tiles have screen margins.
        fileprivate static func maximized(on screen: Screen) -> Self {
            Self(frame: screen.visibleFrame, screenID: screen.id, anchor: .centered, resizes: true, tile: .maximize)
        }

        public init(
            frame: CGRect,
            screenID: Int,
            anchor: WindowTilingAnchor,
            resizes: Bool,
            tile: WindowTilingCommandID? = nil
        ) {
            self.frame = frame
            self.screenID = screenID
            self.anchor = anchor
            self.resizes = resizes
            self.tile = tile
        }
    }

    public static let gapRange = 0...64
    private static let stepFraction: CGFloat = 0.05
    private static let almostMaximizeFraction: CGFloat = 0.9
    private static let reasonableSizeFraction: CGFloat = 0.6
    private static let reasonableSizeMax = CGSize(width: 1025, height: 900)

    /// Number of cycle steps for `command` under `cycle` and `screens`.
    public static func cycleLength(
        for command: WindowTilingCommandID,
        cycle: WindowCycleMode,
        screenCount: Int
    ) -> Int {
        guard WindowTilingCatalog.cyclingCommandIDs.contains(command) else { return 1 }
        switch cycle {
        case .off: return 1
        case .largerFirst, .sizes: return 3
        case .displays: return max(1, screenCount * 2)
        }
    }

    /// Computes the target placement in AX space, or `nil` when no geometry write should occur.
    public static func placement(for input: Input) -> Placement? {
        guard !input.screens.isEmpty,
              input.windowFrame.origin.x.isFinite, input.windowFrame.origin.y.isFinite,
              input.windowFrame.width.isFinite, input.windowFrame.height.isFinite,
              let host = screen(containing: input.windowFrame, in: input.screens) else {
            return nil
        }

        let command = input.command
        if command == .toggleFullscreen { return nil }

        if command == .restore {
            guard let saved = input.restoreFrame,
                  saved.origin.x.isFinite, saved.origin.y.isFinite,
                  saved.width > 0, saved.height > 0 else { return nil }
            let targetScreen = screen(containing: saved, in: input.screens) ?? host
            let clampedFrame = rounded(clamped(
                CGRect(
                    origin: saved.origin,
                    size: CGSize(
                        width: min(saved.width, targetScreen.visibleFrame.width),
                        height: min(saved.height, targetScreen.visibleFrame.height)
                    )
                ),
                into: targetScreen.visibleFrame
            ))
            return Placement(
                frame: clampedFrame,
                screenID: targetScreen.id,
                anchor: .centered,
                resizes: true,
                tile: nil
            )
        }

        // Half-screen and corner cycling commands
        if WindowTilingCatalog.cyclingCommandIDs.contains(command) {
            return cyclingPlacement(for: input, host: host)
        }

        // Static fractional grid tiles (quarters, fourths, thirds, centerHalf, centerTwoThirds)
        if let spec = tileSpec(for: command) {
            let safeGap = sanitizedGap(input.gap, in: host.visibleFrame)
            let rect = tile(host.visibleFrame, x0: spec.x0, x1: spec.x1, y0: spec.y0, y1: spec.y1, gap: safeGap, screenGap: input.screenGap)
            return Placement(frame: rect, screenID: host.id, anchor: spec.anchor, resizes: true, tile: command)
        }

        let safeGap = sanitizedGap(input.screenGap, in: host.visibleFrame)
        let box = canvas(host.visibleFrame, gap: safeGap)
        guard box.width > 0, box.height > 0 else { return nil }

        switch command {
        case .maximize:
            return .maximized(on: host)

        case .almostMaximize:
            let size = CGSize(width: box.width * almostMaximizeFraction, height: box.height * almostMaximizeFraction)
            let rect = rounded(WindowTilingAnchor.centered.place(size, in: box))
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: true, tile: nil)

        case .reasonableSize:
            let size = CGSize(
                width: min(box.width, min(reasonableSizeMax.width, box.width * reasonableSizeFraction)),
                height: min(box.height, min(reasonableSizeMax.height, box.height * reasonableSizeFraction))
            )
            let rect = rounded(WindowTilingAnchor.centered.place(size, in: box))
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: true, tile: nil)

        case .maximizeHeight:
            let width = min(max(1, input.windowFrame.width), box.width)
            let x = min(max(input.windowFrame.minX, box.minX), max(box.minX, box.maxX - width))
            let rect = rounded(CGRect(x: x, y: box.minY, width: width, height: box.height))
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: true, tile: nil)

        case .maximizeWidth:
            let height = min(max(1, input.windowFrame.height), box.height)
            let y = min(max(input.windowFrame.minY, box.minY), max(box.minY, box.maxY - height))
            let rect = rounded(CGRect(x: box.minX, y: y, width: box.width, height: height))
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: true, tile: nil)

        case .center:
            let rect = rounded(clamped(WindowTilingAnchor.centered.place(input.windowFrame.size, in: box), into: box))
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: false, tile: nil)

        case .makeLarger:
            let rect = resized(input.windowFrame, in: box, larger: true)
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: true, tile: nil)

        case .makeSmaller:
            let rect = resized(input.windowFrame, in: box, larger: false)
            return Placement(frame: rect, screenID: host.id, anchor: .centered, resizes: true, tile: nil)

        case .moveLeft, .moveRight, .moveUp, .moveDown,
             .moveToLeftEdge, .moveToRightEdge, .moveToTopEdge, .moveToBottomEdge:
            let rect = shifted(input.windowFrame, in: box, command: command)
            return Placement(frame: rect, screenID: host.id, anchor: edgeAnchor(for: command), resizes: false, tile: nil)

        case .previousDisplay, .nextDisplay:
            return displayMovePlacement(for: input, host: host, direction: command == .previousDisplay ? -1 : 1)

        default:
            return nil
        }
    }

    // MARK: - Cycling & Display Moves

    private static func cornerSixth(_ command: WindowTilingCommandID) -> WindowTilingCommandID? {
        switch command {
        case .topLeftQuarter: .topLeftSixth
        case .topRightQuarter: .topRightSixth
        case .bottomLeftQuarter: .bottomLeftSixth
        case .bottomRightQuarter: .bottomRightSixth
        default: nil
        }
    }

    private static func cyclingPlacement(for input: Input, host: Screen) -> Placement? {
        let command = input.command
        switch input.cycle {
        case .off:
            guard let spec = tileSpec(for: command) else { return nil }
            let safeGap = sanitizedGap(input.gap, in: host.visibleFrame)
            let rect = tile(host.visibleFrame, x0: spec.x0, x1: spec.x1, y0: spec.y0, y1: spec.y1, gap: safeGap, screenGap: input.screenGap)
            return Placement(frame: rect, screenID: host.id, anchor: spec.anchor, resizes: true, tile: command)

        case .largerFirst, .sizes:
            let step = wrapped(input.step, into: 3)
            let index = input.cycle == .largerFirst ? [0, 2, 1][step] : step
            let safeGap = sanitizedGap(input.gap, in: host.visibleFrame)
            let spec: TileSpec
            let resultingTile: WindowTilingCommandID?
            switch command {
            case .leftHalf:
                let sequence: [WindowTilingCommandID] = [.leftHalf, .firstThird, .firstTwoThirds]
                let picked = sequence[index]
                spec = tileSpec(for: picked)!
                resultingTile = picked
            case .rightHalf:
                let sequence: [WindowTilingCommandID] = [.rightHalf, .lastThird, .lastTwoThirds]
                let picked = sequence[index]
                spec = tileSpec(for: picked)!
                resultingTile = picked
            case .topHalf:
                let fractions: [CGFloat] = [1.0 / 2.0, 1.0 / 3.0, 2.0 / 3.0]
                spec = TileSpec(x0: 0, x1: 1, y0: 0, y1: fractions[index], anchor: WindowTilingAnchor(horizontal: .center, vertical: .min))
                resultingTile = index == 0 ? .topHalf : nil
            case .bottomHalf:
                let origins: [CGFloat] = [1.0 / 2.0, 2.0 / 3.0, 1.0 / 3.0]
                spec = TileSpec(x0: 0, x1: 1, y0: origins[index], y1: 1, anchor: WindowTilingAnchor(horizontal: .center, vertical: .max))
                resultingTile = index == 0 ? .bottomHalf : nil
            case .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter:
                // Keep the row and corner fixed while cycling the column width.
                guard let corner = tileSpec(for: command) else { return nil }
                let width: CGFloat = [0.5, 1.0 / 3.0, 2.0 / 3.0][index]
                let left = corner.x0 == 0
                spec = TileSpec(x0: left ? 0 : 1 - width, x1: left ? width : 1,
                                y0: corner.y0, y1: corner.y1, anchor: corner.anchor)
                resultingTile = index == 0 ? command : (index == 1 ? cornerSixth(command) : nil)
            default:
                return nil
            }
            let rect = tile(host.visibleFrame, x0: spec.x0, x1: spec.x1, y0: spec.y0, y1: spec.y1, gap: safeGap, screenGap: input.screenGap)
            return Placement(frame: rect, screenID: host.id, anchor: spec.anchor, resizes: true, tile: resultingTile)

        case .displays:
            let ordered = orderedScreens(input.screens)
            guard !ordered.isEmpty else { return nil }
            let pair: (WindowTilingCommandID, WindowTilingCommandID) = switch command {
            case .leftHalf: (.leftHalf, .rightHalf)
            case .rightHalf: (.rightHalf, .leftHalf)
            case .topHalf: (.topHalf, .bottomHalf)
            case .bottomHalf: (.bottomHalf, .topHalf)
            case .topLeftQuarter: (.topLeftQuarter, .topRightQuarter)
            case .topRightQuarter: (.topRightQuarter, .topLeftQuarter)
            case .bottomLeftQuarter: (.bottomLeftQuarter, .bottomRightQuarter)
            case .bottomRightQuarter: (.bottomRightQuarter, .bottomLeftQuarter)
            default: (.leftHalf, .rightHalf)
            }
            let originID = input.originScreenID.flatMap { id in ordered.contains(where: { $0.id == id }) ? id : nil } ?? host.id
            let originIndex = ordered.firstIndex(where: { $0.id == originID }) ?? 0
            let direction = [.leftHalf, .topHalf, .topLeftQuarter, .bottomLeftQuarter].contains(command) ? -1 : 1

            // Build the strip of half-slots starting at (originIndex, pair.0) and walking across displays.
            var strip: [(Screen, WindowTilingCommandID)] = []
            for screenOffset in 0..<ordered.count {
                let idx = wrapped(originIndex + direction * screenOffset, into: ordered.count)
                let screen = ordered[idx]
                if screenOffset == 0 {
                    strip.append((screen, pair.0))
                } else {
                    strip.append((screen, pair.1))
                    strip.append((screen, pair.0))
                }
            }
            strip.append((ordered[originIndex], pair.1))

            // Filter out fullscreen-occupied destination displays while keeping the origin display reachable.
            let availableStrip = strip.filter { $0.0.id == host.id || !input.excludedDisplayIDs.contains($0.0.id) }
            guard !availableStrip.isEmpty else { return nil }
            let slotIndex = wrapped(input.step, into: availableStrip.count)
            let (targetScreen, slotCommand) = availableStrip[slotIndex]
            let spec = tileSpec(for: slotCommand)!
            let safeGap = sanitizedGap(input.gap, in: targetScreen.visibleFrame)
            let rect = tile(targetScreen.visibleFrame, x0: spec.x0, x1: spec.x1, y0: spec.y0, y1: spec.y1, gap: safeGap, screenGap: input.screenGap)
            return Placement(frame: rect, screenID: targetScreen.id, anchor: spec.anchor, resizes: true, tile: slotCommand)
        }
    }

    private static func displayMovePlacement(for input: Input, host: Screen, direction: Int) -> Placement? {
        let ordered = orderedScreens(input.screens)
        guard ordered.count > 1, let currentIndex = ordered.firstIndex(where: { $0.id == host.id }) else {
            return nil
        }

        let targetScreen: Screen? = {
            if input.wrapsDisplays {
                for step in 1..<ordered.count {
                    let candidate = ordered[wrapped(currentIndex + direction * step, into: ordered.count)]
                    if !input.excludedDisplayIDs.contains(candidate.id) { return candidate }
                }
                return nil
            } else {
                var idx = currentIndex + direction
                while ordered.indices.contains(idx) {
                    let candidate = ordered[idx]
                    if !input.excludedDisplayIDs.contains(candidate.id) { return candidate }
                    idx += direction
                }
                return nil
            }
        }()

        guard let destination = targetScreen else { return nil }
        let destGap = sanitizedGap(input.screenGap, in: destination.visibleFrame)
        let destCanvas = canvas(destination.visibleFrame, gap: destGap)

        // Re-derive the last fractional tile cleanly on the destination display when keeping proportions.
        if input.keepsProportions, let lastTile = input.lastTileCommand {
            if lastTile == .maximize {
                return .maximized(on: destination)
            }
            if let spec = tileSpec(for: lastTile) {
                let rect = tile(destination.visibleFrame, x0: spec.x0, x1: spec.x1, y0: spec.y0, y1: spec.y1,
                                gap: sanitizedGap(input.gap, in: destination.visibleFrame), screenGap: destGap)
                return Placement(frame: rect, screenID: destination.id, anchor: spec.anchor, resizes: true, tile: lastTile)
            }
        }

        if input.keepsProportions {
            let sourceGap = sanitizedGap(input.screenGap, in: host.visibleFrame)
            let sourceCanvas = canvas(host.visibleFrame, gap: sourceGap)
            let mapped = LauncherWindowDisplayLayout.proportionalFrame(
                for: input.windowFrame,
                source: sourceCanvas.isEmpty ? host.visibleFrame : sourceCanvas,
                destination: destCanvas.isEmpty ? destination.visibleFrame : destCanvas
            )
            return Placement(frame: mapped, screenID: destination.id, anchor: .centered, resizes: true, tile: nil)
        } else {
            // Keep physical point size when moving across displays; clamp to destination if larger.
            let targetBox = destCanvas.isEmpty ? destination.visibleFrame : destCanvas
            let size = CGSize(
                width: min(input.windowFrame.width, targetBox.width),
                height: min(input.windowFrame.height, targetBox.height)
            )
            let relX: CGFloat = {
                let slack = max(1, host.visibleFrame.width - input.windowFrame.width)
                return min(1, max(0, (input.windowFrame.minX - host.visibleFrame.minX) / slack))
            }()
            let relY: CGFloat = {
                let slack = max(1, host.visibleFrame.height - input.windowFrame.height)
                return min(1, max(0, (input.windowFrame.minY - host.visibleFrame.minY) / slack))
            }()
            let rect = rounded(clamped(
                CGRect(
                    x: targetBox.minX + relX * max(0, targetBox.width - size.width),
                    y: targetBox.minY + relY * max(0, targetBox.height - size.height),
                    width: size.width,
                    height: size.height
                ),
                into: targetBox
            ))
            let needsShrink = input.windowFrame.width > targetBox.width || input.windowFrame.height > targetBox.height
            return Placement(frame: rect, screenID: destination.id, anchor: .centered, resizes: needsShrink, tile: nil)
        }
    }

    // MARK: - Fractional Tiles

    private struct TileSpec {
        let x0: CGFloat
        let x1: CGFloat
        let y0: CGFloat
        let y1: CGFloat
        let anchor: WindowTilingAnchor
    }

    public static func isTileCommand(_ command: WindowTilingCommandID) -> Bool {
        command == .maximize || tileSpec(for: command) != nil
    }

    private static func tileSpec(for command: WindowTilingCommandID) -> TileSpec? {
        switch command {
        case .leftHalf:
            TileSpec(x0: 0, x1: 0.5, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .center))
        case .rightHalf:
            TileSpec(x0: 0.5, x1: 1, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .center))
        case .topHalf:
            TileSpec(x0: 0, x1: 1, y0: 0, y1: 0.5, anchor: WindowTilingAnchor(horizontal: .center, vertical: .min))
        case .bottomHalf:
            TileSpec(x0: 0, x1: 1, y0: 0.5, y1: 1, anchor: WindowTilingAnchor(horizontal: .center, vertical: .max))
        case .topLeftQuarter:
            TileSpec(x0: 0, x1: 0.5, y0: 0, y1: 0.5, anchor: WindowTilingAnchor(horizontal: .min, vertical: .min))
        case .topRightQuarter:
            TileSpec(x0: 0.5, x1: 1, y0: 0, y1: 0.5, anchor: WindowTilingAnchor(horizontal: .max, vertical: .min))
        case .bottomLeftQuarter:
            TileSpec(x0: 0, x1: 0.5, y0: 0.5, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .max))
        case .bottomRightQuarter:
            TileSpec(x0: 0.5, x1: 1, y0: 0.5, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .max))
        case .topLeftSixth:
            TileSpec(x0: 0, x1: 1.0 / 3.0, y0: 0, y1: 1.0 / 2.0, anchor: WindowTilingAnchor(horizontal: .min, vertical: .min))
        case .topCenterSixth:
            TileSpec(x0: 1.0 / 3.0, x1: 2.0 / 3.0, y0: 0, y1: 1.0 / 2.0, anchor: WindowTilingAnchor(horizontal: .center, vertical: .min))
        case .topRightSixth:
            TileSpec(x0: 2.0 / 3.0, x1: 1, y0: 0, y1: 1.0 / 2.0, anchor: WindowTilingAnchor(horizontal: .max, vertical: .min))
        case .bottomLeftSixth:
            TileSpec(x0: 0, x1: 1.0 / 3.0, y0: 1.0 / 2.0, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .max))
        case .bottomCenterSixth:
            TileSpec(x0: 1.0 / 3.0, x1: 2.0 / 3.0, y0: 1.0 / 2.0, y1: 1, anchor: WindowTilingAnchor(horizontal: .center, vertical: .max))
        case .bottomRightSixth:
            TileSpec(x0: 2.0 / 3.0, x1: 1, y0: 1.0 / 2.0, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .max))
        case .firstFourth:
            TileSpec(x0: 0, x1: 1.0 / 4.0, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .center))
        case .secondFourth:
            TileSpec(x0: 1.0 / 4.0, x1: 2.0 / 4.0, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .center, vertical: .center))
        case .thirdFourth:
            TileSpec(x0: 2.0 / 4.0, x1: 3.0 / 4.0, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .center, vertical: .center))
        case .lastFourth:
            TileSpec(x0: 3.0 / 4.0, x1: 1, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .center))
        case .centerThreeFourths:
            TileSpec(x0: 1.0 / 8.0, x1: 7.0 / 8.0, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .center, vertical: .center))
        case .firstThreeFourths:
            TileSpec(x0: 0, x1: 0.75, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .center))
        case .lastThreeFourths:
            TileSpec(x0: 0.25, x1: 1, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .center))
        case .firstThird:
            TileSpec(x0: 0, x1: 1.0 / 3.0, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .center))
        case .centerThird:
            TileSpec(x0: 1.0 / 3.0, x1: 2.0 / 3.0, y0: 0, y1: 1, anchor: .centered)
        case .lastThird:
            TileSpec(x0: 2.0 / 3.0, x1: 1, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .center))
        case .firstTwoThirds:
            TileSpec(x0: 0, x1: 2.0 / 3.0, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .min, vertical: .center))
        case .lastTwoThirds:
            TileSpec(x0: 1.0 / 3.0, x1: 1, y0: 0, y1: 1, anchor: WindowTilingAnchor(horizontal: .max, vertical: .center))
        case .centerHalf:
            TileSpec(x0: 0.25, x1: 0.75, y0: 0, y1: 1, anchor: .centered)
        case .centerTwoThirds:
            TileSpec(x0: 1.0 / 6.0, x1: 5.0 / 6.0, y0: 0, y1: 1, anchor: .centered)
        default:
            nil
        }
    }

    public static func tile(
        _ visible: CGRect,
        x0: CGFloat, x1: CGFloat,
        y0: CGFloat, y1: CGFloat,
        gap: CGFloat, screenGap: CGFloat? = nil
    ) -> CGRect {
        let edge = sanitizedGap(screenGap ?? gap, in: visible)
        let left = visible.minX + x0 * visible.width + (x0 == 0 ? edge : gap / 2)
        let right = visible.minX + x1 * visible.width - (x1 == 1 ? edge : gap / 2)
        let top = visible.minY + y0 * visible.height + (y0 == 0 ? edge : gap / 2)
        let bottom = visible.minY + y1 * visible.height - (y1 == 1 ? edge : gap / 2)
        return rounded(CGRect(x: left, y: top, width: max(1, right - left), height: max(1, bottom - top)))
    }

    public static func canvas(_ visible: CGRect, gap: CGFloat) -> CGRect {
        // Preserve exact visible edges, including fractional points on scaled displays.
        gap == 0 ? visible : rounded(visible.insetBy(dx: gap, dy: gap))
    }

    public static func sanitizedGap(_ gap: CGFloat, in visible: CGRect) -> CGFloat {
        guard gap.isFinite, gap > 0, visible.width > 0, visible.height > 0 else { return 0 }
        let clampedToRange = min(gap, CGFloat(gapRange.upperBound))
        return min(clampedToRange, min(visible.width, visible.height) / 10)
    }

    // MARK: - Resizing & Nudging

    private static func minimumSize(in box: CGRect) -> CGSize {
        CGSize(
            width: min(box.width, max(200, box.width * 0.15)),
            height: min(box.height, max(150, box.height * 0.15))
        )
    }

    private static func evenStep(_ length: CGFloat) -> CGFloat {
        max(2, (length * stepFraction / 2).rounded() * 2)
    }

    private static func resized(_ frame: CGRect, in box: CGRect, larger: Bool) -> CGRect {
        let sign: CGFloat = larger ? 1 : -1
        let floor = minimumSize(in: box)
        let width = min(box.width, max(floor.width, frame.width + sign * evenStep(box.width)))
        let height = min(box.height, max(floor.height, frame.height + sign * evenStep(box.height)))
        let centered = CGRect(
            x: frame.minX - (width - frame.width) / 2,
            y: frame.minY - (height - frame.height) / 2,
            width: width,
            height: height
        )
        return rounded(clamped(centered, into: box))
    }

    private static func shifted(_ frame: CGRect, in box: CGRect, command: WindowTilingCommandID) -> CGRect {
        let dx = (box.width * stepFraction).rounded()
        let dy = (box.height * stepFraction).rounded()
        var moved = frame
        switch command {
        case .moveLeft: moved.origin.x -= dx
        case .moveRight: moved.origin.x += dx
        case .moveUp: moved.origin.y -= dy
        case .moveDown: moved.origin.y += dy
        case .moveToLeftEdge: moved.origin.x = box.minX
        case .moveToRightEdge: moved.origin.x = box.maxX - frame.width
        case .moveToTopEdge: moved.origin.y = box.minY
        case .moveToBottomEdge: moved.origin.y = box.maxY - frame.height
        default: break
        }
        return rounded(clamped(moved, into: box))
    }

    private static func edgeAnchor(for command: WindowTilingCommandID) -> WindowTilingAnchor {
        switch command {
        case .moveToLeftEdge: WindowTilingAnchor(horizontal: .min, vertical: .center)
        case .moveToRightEdge: WindowTilingAnchor(horizontal: .max, vertical: .center)
        case .moveToTopEdge: WindowTilingAnchor(horizontal: .center, vertical: .min)
        case .moveToBottomEdge: WindowTilingAnchor(horizontal: .center, vertical: .max)
        default: .centered
        }
    }

    // MARK: - Display Ordering & Primitives

    public static func screen(containing window: CGRect, in screens: [Screen]) -> Screen? {
        guard !screens.isEmpty else { return nil }
        let frames = screens.map(\.frame)
        guard let index = LauncherWindowDisplayLayout.source(for: window, displays: frames) else { return screens.first }
        return screens[index]
    }

    public static func orderedScreens(_ screens: [Screen]) -> [Screen] {
        guard screens.count > 1 else { return screens }
        let xs = screens.map(\.frame.midX)
        let ys = screens.map(\.frame.midY)
        let horizontal = (xs.max()! - xs.min()!) >= (ys.max()! - ys.min()!)
        return screens.sorted { a, b in
            let primaryA = horizontal ? a.frame.midX : a.frame.midY
            let primaryB = horizontal ? b.frame.midX : b.frame.midY
            if primaryA != primaryB { return primaryA < primaryB }
            let secondaryA = horizontal ? a.frame.midY : a.frame.midX
            let secondaryB = horizontal ? b.frame.midY : b.frame.midX
            if secondaryA != secondaryB { return secondaryA < secondaryB }
            return a.id < b.id
        }
    }

    public static func rounded(_ rect: CGRect) -> CGRect {
        LauncherWindowDisplayLayout.rounded(rect)
    }

    public static func clamped(_ frame: CGRect, into box: CGRect) -> CGRect {
        LauncherWindowDisplayLayout.clamped(frame, into: box)
    }

    private static func wrapped(_ value: Int, into length: Int) -> Int {
        ((value % length) + length) % length
    }
}

/// Bounded per-window memory tracking restore frames, active cycle positions, and last tile identity.
public struct WindowActionMemory<Key: Hashable> {
    public struct Record: Equatable, Sendable {
        public var restoreFrame: CGRect
        public var restoresFullScreen: Bool
        public var appliedFrame: CGRect
        public var appliedFullScreen: Bool
        public var command: WindowTilingCommandID?
        public var tile: WindowTilingCommandID?
        public var step: Int
        public var screenID: Int
        public var originScreenID: Int
        public var at: Date
    }

    public struct Decision: Equatable, Sendable {
        public var step: Int
        public var originScreenID: Int
        public var restoreFrame: CGRect
        public var restoresFullScreen: Bool
        public var canRestore: Bool
        public var lastTileCommand: WindowTilingCommandID?
    }

    public static var tolerance: CGFloat { 2 }

    public var capacity: Int
    public var cycleTimeout: TimeInterval?

    private var records: [Key: Record] = [:]
    private var order: [Key] = []

    public init(capacity: Int = 64, cycleTimeout: TimeInterval? = nil) {
        self.capacity = max(1, capacity)
        self.cycleTimeout = cycleTimeout
    }

    public var count: Int { records.count }

    public func record(for key: Key) -> Record? { records[key] }

    func preSnapFrame(key: Key, matching frame: CGRect) -> CGRect? {
        guard let record = records[key], record.tile != nil, !record.appliedFullScreen,
              !record.restoresFullScreen, approximatelyEqual(record.appliedFrame, frame) else { return nil }
        return record.restoreFrame
    }

    public func decide(
        key: Key,
        command: WindowTilingCommandID?,
        currentFrame: CGRect,
        currentScreenID: Int,
        cycleLength: Int,
        now: Date,
        isFullScreen: Bool = false
    ) -> Decision {
        guard let record = records[key] else {
            return Decision(
                step: 0,
                originScreenID: currentScreenID,
                restoreFrame: currentFrame,
                restoresFullScreen: isFullScreen,
                canRestore: false,
                lastTileCommand: nil
            )
        }

        let untouched = isFullScreen
            ? record.appliedFullScreen
            : approximatelyEqual(currentFrame, record.appliedFrame)
        guard untouched else {
            if command == .restore {
                return Decision(
                    step: 0,
                    originScreenID: currentScreenID,
                    restoreFrame: record.restoreFrame,
                    restoresFullScreen: record.restoresFullScreen,
                    canRestore: true,
                    lastTileCommand: nil
                )
            }
            // The user moved or resized the window manually: reset cycle and remember the new pre-tile frame.
            return Decision(
                step: 0,
                originScreenID: currentScreenID,
                restoreFrame: currentFrame,
                restoresFullScreen: isFullScreen,
                canRestore: true,
                lastTileCommand: nil
            )
        }

        let expired = cycleTimeout.map { now.timeIntervalSince(record.at) > $0 } ?? false
        let continues = cycleLength > 1
            && command == record.command
            && currentScreenID == record.screenID
            && !expired
        return Decision(
            step: continues ? (record.step + 1) % cycleLength : 0,
            originScreenID: continues ? record.originScreenID : currentScreenID,
            restoreFrame: record.restoreFrame,
            restoresFullScreen: record.restoresFullScreen,
            canRestore: true,
            lastTileCommand: record.tile
        )
    }

    public mutating func commit(
        key: Key,
        command: WindowTilingCommandID?,
        tile: WindowTilingCommandID?,
        decision: Decision,
        appliedFrame: CGRect,
        screenID: Int,
        now: Date,
        appliedFullScreen: Bool = false
    ) {
        records[key] = Record(
            restoreFrame: decision.restoreFrame,
            restoresFullScreen: decision.restoresFullScreen,
            appliedFrame: appliedFrame,
            appliedFullScreen: appliedFullScreen,
            command: command,
            tile: tile,
            step: decision.step,
            screenID: screenID,
            originScreenID: decision.originScreenID,
            at: now
        )
        touch(key)
    }

    public mutating func forgetCycle(key: Key, isFullScreen: Bool) {
        guard var record = records[key] else { return }
        record.step = 0
        record.originScreenID = record.screenID
        record.appliedFullScreen = isFullScreen
        records[key] = record
    }

    public mutating func forget(key: Key) {
        guard records.removeValue(forKey: key) != nil else { return }
        order.removeAll { $0 == key }
    }

    public mutating func forget(where predicate: (Key) -> Bool) {
        let doomed = Set(records.keys.filter(predicate))
        guard !doomed.isEmpty else { return }
        for key in doomed { records.removeValue(forKey: key) }
        order.removeAll { doomed.contains($0) }
    }

    private mutating func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > capacity, let oldest = order.first {
            order.removeFirst()
            records.removeValue(forKey: oldest)
        }
    }

    private func approximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        let tol = Self.tolerance
        return abs(a.minX - b.minX) <= tol
            && abs(a.minY - b.minY) <= tol
            && abs(a.width - b.width) <= tol
            && abs(a.height - b.height) <= tol
    }
}
