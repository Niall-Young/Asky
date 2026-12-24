import CoreGraphics
import Foundation

/// Interactive resize handles around a screenshot selection rectangle.
public enum ScreenshotResizeHandle: String, CaseIterable, Sendable {
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight
}

/// Pure geometric calculations for multi-display coordinate conversion, selection editing,
/// window hit-testing, and overlay toolbar/loupe placement.
public enum ScreenshotCropGeometry {
    /// Stack inward from a corner in AppKit coordinates. Reduce padding on tight screens
    /// before shrinking a card that is larger than the entire visible frame.
    public static func previewCardFrame(
        index: Int,
        position: ScreenshotPreviewPosition,
        cardSize: CGSize,
        within visibleFrame: CGRect,
        margin: CGFloat = 18,
        spacing: CGFloat = 10
    ) -> CGRect? {
        guard position.isEnabled, index >= 0 else { return nil }
        let width = min(cardSize.width, visibleFrame.width)
        let height = min(cardSize.height, visibleFrame.height)
        let insetX = min(max(0, margin), (visibleFrame.width - width) / 2)
        let insetY = min(max(0, margin), (visibleFrame.height - height) / 2)
        let right = position == .topRight || position == .bottomRight
        let top = position == .topLeft || position == .topRight
        let x = right ? visibleFrame.maxX - insetX - width : visibleFrame.minX + insetX
        let bottomY = visibleFrame.minY + insetY
        let topY = visibleFrame.maxY - insetY - height
        let offset = CGFloat(index) * (height + spacing)
        let y = top ? topY - offset : bottomY + offset
        return CGRect(x: x, y: min(max(y, bottomY), topY), width: width, height: height)
    }

    /// Converts a Quartz/CGWindowList rect (origin at top-left of primary screen)
    /// into AppKit global screen coordinates (origin at bottom-left of primary screen).
    public static func cgToAppKitRect(_ cgRect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryScreenMaxY - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// Converts an AppKit selection rect (in global screen coordinates) into pixel coordinates
    /// inside a captured `CGImage` (origin at top-left of the image) for the given display frame.
    public static func pixelCropRect(
        selectionInScreen: CGRect,
        screenFrame: CGRect,
        imagePixelSize: CGSize
    ) -> CGRect? {
        guard screenFrame.width > 0, screenFrame.height > 0,
              imagePixelSize.width > 0, imagePixelSize.height > 0 else { return nil }
        let clipped = selectionInScreen.standardized.intersection(screenFrame)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }

        let scaleX = imagePixelSize.width / screenFrame.width
        let scaleY = imagePixelSize.height / screenFrame.height

        let localX = clipped.minX - screenFrame.minX
        // AppKit Y increases upward; CGImage pixel Y increases downward from the top of the display.
        let localTopY = screenFrame.maxY - clipped.maxY

        let pixelRect = CGRect(
            x: (localX * scaleX).rounded(.down),
            y: (localTopY * scaleY).rounded(.down),
            width: max(1, (clipped.width * scaleX).rounded()),
            height: max(1, (clipped.height * scaleY).rounded())
        )
        let imageBounds = CGRect(origin: .zero, size: imagePixelSize)
        let clamped = pixelRect.intersection(imageBounds)
        guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else { return nil }
        return clamped
    }

    /// Converts an AppKit point on a screen to a pixel coordinate in the captured `CGImage`.
    public static func pixelPoint(
        for pointInScreen: CGPoint,
        screenFrame: CGRect,
        imagePixelSize: CGSize
    ) -> (x: Int, y: Int)? {
        guard screenFrame.width > 0, screenFrame.height > 0,
              imagePixelSize.width > 0, imagePixelSize.height > 0 else { return nil }
        let nx = (pointInScreen.x - screenFrame.minX) / screenFrame.width
        let ny = (screenFrame.maxY - pointInScreen.y) / screenFrame.height
        guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return nil }
        let px = min(max(0, Int((nx * imagePixelSize.width).rounded(.down))), Int(imagePixelSize.width) - 1)
        let py = min(max(0, Int((ny * imagePixelSize.height).rounded(.down))), Int(imagePixelSize.height) - 1)
        return (px, py)
    }

    /// Resizes a selection rectangle by dragging one of the 8 anchors, clamped within `bounds`.
    public static func resizedRect(
        from initial: CGRect,
        handle: ScreenshotResizeHandle,
        delta: CGSize,
        bounds: CGRect,
        minimumSize: CGFloat = 12
    ) -> CGRect {
        let base = initial.standardized
        var minX = base.minX
        var maxX = base.maxX
        var minY = base.minY
        var maxY = base.maxY

        switch handle {
        case .left, .topLeft, .bottomLeft:
            minX = min(max(bounds.minX, base.minX + delta.width), maxX - minimumSize)
        case .right, .topRight, .bottomRight:
            maxX = max(min(bounds.maxX, base.maxX + delta.width), minX + minimumSize)
        case .top, .bottom:
            break
        }

        // AppKit coordinates: top == maxY, bottom == minY.
        switch handle {
        case .top, .topLeft, .topRight:
            maxY = max(min(bounds.maxY, base.maxY + delta.height), minY + minimumSize)
        case .bottom, .bottomLeft, .bottomRight:
            minY = min(max(bounds.minY, base.minY + delta.height), maxY - minimumSize)
        case .left, .right:
            break
        }

        return CGRect(x: minX, y: minY, width: max(minimumSize, maxX - minX), height: max(minimumSize, maxY - minY))
    }

    /// Moves a selection rectangle by `delta` while keeping its full size inside `bounds`.
    public static func movedRect(from initial: CGRect, delta: CGSize, bounds: CGRect) -> CGRect {
        let base = initial.standardized
        let width = min(base.width, bounds.width)
        let height = min(base.height, bounds.height)
        let clampedX = min(max(bounds.minX, base.minX + delta.width), bounds.maxX - width)
        let clampedY = min(max(bounds.minY, base.minY + delta.height), bounds.maxY - height)
        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
    }

    /// Nudges a selection rectangle by integer points (arrow keys) inside `bounds`.
    public static func nudgedRect(from initial: CGRect, dx: CGFloat, dy: CGFloat, bounds: CGRect) -> CGRect {
        movedRect(from: initial, delta: CGSize(width: dx, height: dy), bounds: bounds)
    }

    /// Highest CGWindowLayer eligible for smart window snapping (covers normal, floating,
    /// modal, status, and pop-up menu overlays such as Launcher, Spotlight, and popovers).
    public static let maxSelectableWindowLayer = 101
    private static let nonSelectableSystemLayers: Set<Int> = [20, 24]

    public static func isSelectableWindowLayer(_ layer: Int) -> Bool {
        layer >= 0 && layer <= maxSelectableWindowLayer && !nonSelectableSystemLayers.contains(layer)
    }

    /// A partial or resized selection must keep the frozen display crop.
    public static func canCaptureWindow(_ candidate: ScreenshotWindowCandidate, selection: CGRect) -> Bool {
        isSelectableWindowLayer(candidate.layer) && selection == candidate.frame
    }

    /// Returns `true` when `candidate` sits completely within `screenFrame` and no higher-z window
    /// in front-to-back `candidates` overlaps its frame. In that state the frozen display crop holds
    /// the exact on-screen appearance of translucent (`NSGlassEffectView` / `NSVisualEffectView`)
    /// backdrops without any occluding window stamped on top.
    public static func isWindowUnobstructed(
        _ candidate: ScreenshotWindowCandidate,
        in candidates: [ScreenshotWindowCandidate],
        screenFrame: CGRect
    ) -> Bool {
        guard screenFrame.insetBy(dx: -1, dy: -1).contains(candidate.frame) else {
            return false
        }
        for other in candidates {
            if other.windowID == candidate.windowID {
                return true
            }
            if other.frame.intersects(candidate.frame) {
                return false
            }
        }
        return false
    }

    /// Returns the frontmost selectable window (normal or floating overlay) containing `point`
    /// in AppKit global coordinates. `candidates` must be ordered front-to-back.
    public static func bestWindow(
        at point: CGPoint,
        candidates: [ScreenshotWindowCandidate],
        excludingWindowIDs: Set<UInt32> = [],
        excludingPIDs: Set<Int32> = []
    ) -> ScreenshotWindowCandidate? {
        candidates.first { candidate in
            guard !excludingWindowIDs.contains(candidate.windowID),
                  !excludingPIDs.contains(candidate.ownerPID),
                  isSelectableWindowLayer(candidate.layer),
                  candidate.alpha > 0.01,
                  candidate.frame.width >= 40,
                  candidate.frame.height >= 40,
                  candidate.frame.contains(point) else {
                return false
            }
            return true
        }
    }

    /// Places the selection action toolbar below the selection (preferring right-aligned with the selection),
    /// flipping above or inside the selection if the bottom edge of the screen doesn't have enough room.
    /// Coordinates are in AppKit space (Y increases upward).
    public static func toolbarOrigin(
        for selection: CGRect,
        toolbarSize: CGSize,
        within bounds: CGRect,
        margin: CGFloat = 12,
        gap: CGFloat = 10
    ) -> CGPoint {
        let s = selection.standardized
        let preferredX = s.maxX - toolbarSize.width
        let x = min(max(bounds.minX + margin, preferredX), bounds.maxX - margin - toolbarSize.width)

        let belowY = s.minY - gap - toolbarSize.height
        if belowY >= bounds.minY + margin {
            return CGPoint(x: x, y: belowY)
        }
        let aboveY = s.maxY + gap
        if aboveY + toolbarSize.height <= bounds.maxY - margin {
            return CGPoint(x: x, y: aboveY)
        }
        let insideY = min(max(bounds.minY + margin, s.minY + margin), bounds.maxY - margin - toolbarSize.height)
        return CGPoint(x: x, y: insideY)
    }

    /// Places the pixel magnifier loupe near the pointer without clipping outside `bounds`.
    /// Coordinates are in AppKit space (Y increases upward).
    public static func loupeOrigin(
        for pointer: CGPoint,
        loupeSize: CGSize,
        within bounds: CGRect,
        offset: CGSize = CGSize(width: 22, height: 22),
        margin: CGFloat = 12
    ) -> CGPoint {
        var x = pointer.x + offset.width
        if x + loupeSize.width > bounds.maxX - margin {
            x = pointer.x - offset.width - loupeSize.width
        }
        x = min(max(bounds.minX + margin, x), bounds.maxX - margin - loupeSize.width)

        var y = pointer.y - offset.height - loupeSize.height
        if y < bounds.minY + margin {
            y = pointer.y + offset.height
        }
        y = min(max(bounds.minY + margin, y), bounds.maxY - margin - loupeSize.height)

        return CGPoint(x: x, y: y)
    }
}
