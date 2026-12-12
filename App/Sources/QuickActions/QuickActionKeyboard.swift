import AppKit

/// Only visible controls participate in traversal. Escape works in every state.
struct QuickActionKeyboard {
    typealias Action = LocalShortcutAction
    enum Insertion { case unavailable, streaming, ready, failed }
    private let insertion: Insertion
    let actions: [Action]
    let preferences: SettingsPreferences

    init(preferences: SettingsPreferences, compare: Bool, retry: Bool, settings: Bool, copy: Bool, insertion: Insertion) {
        self.insertion = insertion
        self.preferences = preferences
        var items: [Action] = []
        if compare { items.append(.quickCompare) }
        if retry { items.append(.quickRetry) }
        if settings { items.append(.settings) }
        if copy { items.append(.quickCopy) }
        if insertion == .ready { items.append(.quickInsert) }
        actions = items
    }

    enum Intent: Equatable {
        case focus(Action), invoke(Action), insertWhenReady, scroll(UInt16), consume
    }

    static func isNavigationKey(_ shortcut: LauncherActionShortcut) -> Bool {
        (shortcut.modifiers == 0 && [48, 49, 115, 116, 119, 121, 123, 124, 125, 126].contains(shortcut.code))
            || (shortcut.modifiers == 512 && shortcut.code == 48)
    }

    func intent(for event: NSEvent, focused: Action?) -> Intent? {
        guard event.type == .keyDown else { return nil }
        if preferences.shortcut(.quickEscape).matches(event) {
            return event.isARepeat ? .consume : .invoke(.quickEscape)
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.keyCode
        let index = focused.flatMap { actions.firstIndex(of: $0) }
        if (flags.isEmpty && [48, 123, 124].contains(key)) || (flags == .shift && key == 48) {
            guard !actions.isEmpty else { return .consume }
            let backwards = key == 123 || flags == .shift
            let next = (index ?? (backwards ? 0 : -1)) + (backwards ? -1 : 1)
            return .focus(actions[(next + actions.count) % actions.count])
        }
        if flags.isEmpty && [115, 116, 119, 121, 125, 126].contains(key) { return .scroll(key) }
        if flags.isEmpty && [36, 76, 49].contains(key), let index {
            return event.isARepeat ? .consume : .invoke(actions[index])
        }
        if insertion == .streaming, preferences.shortcut(.quickInsert).matches(event) {
            return event.isARepeat ? .consume : .insertWhenReady
        }
        if let hit = actions.first(where: { preferences.shortcut($0).matches(event) }) {
            return event.isARepeat ? .consume : .invoke(hit)
        }
        if flags.isEmpty && [36, 76, 49].contains(key) {
            // After a failed insert, a second Return must not silently copy and close.
            if insertion == .failed { return .consume }
            // A remapped Insert must not leave Return as a second, hidden write shortcut.
            if event.isARepeat || actions.contains(.quickInsert) || key == 49 { return .consume }
            for action: Action in [.quickCopy, .settings, .quickRetry] where actions.contains(action) {
                return .invoke(action)
            }
            return .consume
        }
        return nil
    }
}

/// Only the visible nonactivating panel receives keys. No global event monitor
/// or temporary system shortcut is needed while another app owns the selection.
final class QuickActionPanel: SurfacePanel {
    var handle: (NSEvent) -> Bool = { _ in false }
    var onBlur: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        onBlur()
    }

    func scroll(_ key: UInt16) {
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScroll(child) { return scroll }
            }
            return nil
        }
        guard let contentView, let scroll = findScroll(contentView), let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let end = max(0, document.frame.height - clip.bounds.height)
        let page = max(20, clip.bounds.height - 20)
        let delta: CGFloat = switch key {
        case 115: -end
        case 119: end
        case 116: -page
        case 121: page
        case 126: -20
        default: 20
        }
        let y = clip.bounds.minY + (document.isFlipped ? delta : -delta)
        clip.scroll(to: NSPoint(x: 0, y: min(end, max(0, y))))
        scroll.reflectScrolledClipView(clip)
    }
}
