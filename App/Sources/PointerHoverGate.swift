import AppKit

/// Tells real pointer movement apart from content sliding under a resting pointer.
///
/// Menu rows highlight the row under the cursor. While a list scrolls, every row that passes under
/// a pointer that never moved fires a hover, so the highlight churns and each change used to ask
/// the list to scroll back, which made a menu look like it could never settle.
@MainActor
final class PointerHoverGate {
    private let location: () -> NSPoint
    private var lastLocation: NSPoint?

    init(location: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        self.location = location
    }

    /// True only when the pointer moved since the previous hover.
    func allowsHover() -> Bool {
        let current = location()
        defer { lastLocation = current }
        return current != lastLocation
    }

    /// Content appeared or moved under the pointer (menu opened, list filtered), so the next hover
    /// describes that content instead of a pointer movement.
    func reset() {
        lastLocation = location()
    }
}
