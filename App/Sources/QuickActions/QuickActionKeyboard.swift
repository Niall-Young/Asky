import AppKit
import ToolService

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

/// WeChat and Feishu can discard a selection even when a nonactivating panel
/// becomes key. Route shortcuts only for the original process while its bubble is open.
final class QuickActionPanel: SurfacePanel {
    var handle: (NSEvent) -> Bool = { _ in false }
    var onBlur: () -> Void = {}
    var onActiveAppearanceChange: (Bool) -> Void = { _ in }

    private var shortcutTap: CFMachPort?
    private var shortcutSource: CFRunLoopSource?
    private var activationObserver: NSObjectProtocol?
    private var editor: NSRunningApplication?
    private var pendingReturn: NSEvent?
    override var canBecomeKey: Bool { editor == nil }

    func show(keepingFocusOn target: NSRunningApplication?) {
        stopRouting()
        guard WindowPresentation.prepareForPresentation() else {
            // Preserve the inactive editor's appearance for offscreen rendering without a key tap.
            syncActiveAppearance(true)
            return
        }
        guard let target else { showAsKey(); return }
        guard !target.isTerminated else { onBlur(); return }
        guard target.isActive else { showAsKey(); return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreateForPid(pid: target.processIdentifier, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                if event.getIntegerValueField(.eventSourceUserData) == ClipboardPasteTarget.syntheticEventUserData {
                    return Unmanaged.passUnretained(event)
                }
                let panel = Unmanaged<QuickActionPanel>.fromOpaque(context).takeUnretainedValue()
                let handled = MainActor.assumeIsolated {
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        panel.onBlur()
                        return false
                    }
                    guard panel.isVisible, panel.editor?.isActive == true,
                          let key = NSEvent(cgEvent: event) else { return false }
                    return panel.routeEditorKey(key)
                }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            // Never let Return reach the chat while displaying an Insert shortcut.
            showAsKey()
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
            showAsKey()
            return
        }
        editor = target
        shortcutTap = port
        shortcutSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let editor = self.editor, !editor.isActive else { return }
                self.onBlur()
            }
        }
        syncActiveAppearance(true)
        displayIfNeeded()
        orderFrontRegardless()
    }

    private func showAsKey() {
        syncActiveAppearance(false)
        makeKeyAndOrderFront(nil)
        if !isKeyWindow {
            syncActiveAppearance(true)
            displayIfNeeded()
        }
    }

    private func syncActiveAppearance(_ active: Bool) {
        if matchesActiveAppearance != active {
            matchesActiveAppearance = active
        }
        onActiveAppearanceChange(active)
        contentView?.layoutSubtreeIfNeeded()
    }

    func routeEditorKey(_ event: NSEvent) -> Bool {
        // Consume both halves and all repeats before a Return can close the
        // bubble. A held key must never turn into Send in the underlying chat.
        if event.type == .keyUp {
            guard let pendingReturn, pendingReturn.keyCode == event.keyCode else { return false }
            self.pendingReturn = nil
            if !handle(pendingReturn) { onBlur() }
            return true
        }
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if [36, 76].contains(event.keyCode), modifiers.isEmpty {
            if !event.isARepeat { pendingReturn = event }
            return true
        }
        if handle(event) { return true }
        pendingReturn = nil
        onBlur()
        return false
    }

    override func remove() {
        stopRouting()
        syncActiveAppearance(false)
        super.remove()
    }

    private func stopRouting() {
        if let shortcutTap { CGEvent.tapEnable(tap: shortcutTap, enable: false) }
        if let shortcutSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), shortcutSource, .commonModes)
            self.shortcutSource = nil
        }
        if let shortcutTap { CFMachPortInvalidate(shortcutTap) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        shortcutTap = nil
        pendingReturn = nil
        editor = nil
    }

    isolated deinit { stopRouting() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    override func becomeKey() {
        super.becomeKey()
        syncActiveAppearance(false)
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
