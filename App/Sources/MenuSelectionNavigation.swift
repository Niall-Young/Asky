import Foundation

/// Shared keyboard selection movement for scrollable menus and pickers.
/// Arrow navigation always clamps at the first and last item without wrapping around.
enum MenuSelectionNavigation {
    /// Moves a 0-based index by `delta` and clamps to `0 ..< count`.
    /// When `current` is `nil`, moving forward (`delta >= 0`) selects `0`, and moving backward selects `count - 1`.
    static func clampedIndex(current: Int?, count: Int, delta: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return delta >= 0 ? 0 : count - 1 }
        let (next, overflow) = current.addingReportingOverflow(delta)
        if overflow { return delta < 0 ? 0 : count - 1 }
        return min(max(next, 0), count - 1)
    }

    /// Moves selection within `items` by `delta`, clamping at both ends without wrapping.
    static func clampedElement<T: Equatable>(in items: [T], current: T?, delta: Int) -> T? {
        let currentIndex = current.flatMap(items.firstIndex(of:))
        guard let nextIndex = clampedIndex(current: currentIndex, count: items.count, delta: delta) else {
            return nil
        }
        return items[nextIndex]
    }

    /// Moves selection within `items` matched by an `id` key path, clamping at both ends without wrapping.
    static func clampedID<T, ID: Equatable>(in items: [T], id: KeyPath<T, ID>, current: ID?, delta: Int) -> ID? {
        let currentIndex = current.flatMap { target in items.firstIndex { $0[keyPath: id] == target } }
        guard let nextIndex = clampedIndex(current: currentIndex, count: items.count, delta: delta) else {
            return nil
        }
        return items[nextIndex][keyPath: id]
    }
}
