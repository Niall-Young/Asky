import AppKit
import Carbon.HIToolbox

/// Only an explicit Quick Action can borrow the clipboard. Keep the request
/// scoped to the original process, window and control.
@MainActor
struct SelectionCopyTarget {
    private(set) static var copying = false
    private let application: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let focus: AXUIElement?
    private let range: NSRange?
    var supportsMenuReplacement: Bool { application.bundleIdentifier == "com.tencent.xinWeChat" }

    init?(application: NSRunningApplication, focus: AXUIElement?, range: NSRange?) {
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = ClipboardPasteTarget.attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        self.application = application
        self.app = app
        self.window = window as! AXUIElement
        self.focus = focus
        self.range = range
    }

    private func isCurrent() -> Bool {
        guard application.isActive, !application.isTerminated, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
              !IsSecureEventInputEnabled(),
              let current = ClipboardPasteTarget.attribute(app, kAXFocusedWindowAttribute),
              CFEqual(window, current) else { return false }
        guard let currentFocus = ClipboardPasteTarget.attribute(app, kAXFocusedUIElementAttribute) else {
            return focus == nil
        }
        guard let focus, CFEqual(focus, currentFocus),
              ClipboardPasteTarget.attribute(focus, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole
        else { return false }
        return ClipboardPasteTarget.selectionRange(focus) == range
    }

    func read() async -> String? {
        if supportsMenuReplacement {
            return await Self.read(from: .general, range: range, valid: isCurrent, performCopy: { press("c") })
        }
        let role = focus.flatMap { ClipboardPasteTarget.attribute($0, kAXRoleAttribute) as? String }
        guard Self.allowsCopy(role: role, range: range) else { return nil }
        return await Self.read(from: .general, range: range, valid: isCurrent, performCopy: requestCopy)
    }

    static func allowsCopy(role: String?, range: NSRange?) -> Bool {
        // A web area can report a zero-length integer range for a DOM selection.
        // In a native editor the same value is a caret and Copy may grab the whole line.
        role == "AXWebArea" || range?.length != 0
    }

    private func requestCopy() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
            event.postToPid(application.processIdentifier)
        }
        return true
    }

    func replace(_ original: String, with result: String) async -> Bool {
        guard supportsMenuReplacement else { return false }
        return await Self.replace(original, with: result, on: .general, range: range, valid: isCurrent,
                                  performCopy: { press("c") }, performPaste: { press("v") })
    }

    private func press(_ key: String) -> Bool {
        let expectedChange = NSPasteboard.general.changeCount
        func children(_ item: AXUIElement) -> [AXUIElement] {
            ClipboardPasteTarget.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard let bar = ClipboardPasteTarget.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        for top in children(bar as! AXUIElement) {
            guard let menu = children(top).first else { continue }
            for item in children(menu) {
                guard (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == key,
                      ClipboardPasteTarget.attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0,
                      ClipboardPasteTarget.attribute(item, kAXEnabledAttribute) as? Bool == true else { continue }
                AXUIElementSetMessagingTimeout(item, 0.25)
                guard isCurrent(), !Task.isCancelled, NSPasteboard.general.changeCount == expectedChange else { return false }
                return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    // An editor without AXSelectedText must prove it still has the same selection
    // by producing a fresh copy immediately before the paste.
    static func replace(_ original: String, with result: String, on board: NSPasteboard,
                        range: NSRange?, valid: () -> Bool,
                        performCopy: () -> Bool, performPaste: () -> Bool) async -> Bool {
        guard let current = await read(from: board, range: range, valid: valid, performCopy: performCopy),
              original.utf8.elementsEqual(current.utf8), !Task.isCancelled, valid(),
              let previous = ClipboardAccess.gate(from: board), !previous.concealed else { return false }
        let snapshot = ClipboardAccess.capturePasteboardSnapshot(from: board)
        guard ClipboardAccess.isComplete(snapshot, on: board), valid(),
              board.changeCount == previous.changeCount, ClipboardAccess.copyTransient(result, to: board)
        else { return false }
        let temporary = board.changeCount
        defer {
            if board.changeCount == temporary {
                ClipboardAccess.restorePasteboardSnapshot(snapshot, to: board)
            }
        }
        guard !Task.isCancelled, valid(), board.changeCount == temporary, performPaste() else { return false }
        // WeChat can consume the pasteboard after AXPress returns.
        try? await Task.sleep(for: .milliseconds(180))
        return true
    }

    static func read(from board: NSPasteboard, range: NSRange?,
                     valid: () -> Bool, performCopy: () -> Bool) async -> String? {
        guard !copying, !Task.isCancelled, valid(),
              let previous = ClipboardAccess.gate(from: board), !previous.concealed else { return nil }
        copying = true
        defer { copying = false }
        let snapshot = ClipboardAccess.capturePasteboardSnapshot(from: board)
        guard ClipboardAccess.isComplete(snapshot, on: board),
              !Task.isCancelled, valid(), board.changeCount == previous.changeCount, performCopy() else { return nil }

        // Editors can clear the board before publishing the text on a later run loop.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
        let expected = previous.changeCount &+ 1
        while ContinuousClock.now < deadline {
            let count = board.changeCount
            if count != previous.changeCount {
                guard count == expected else { return nil }
                if board.availableType(from: [.string]) != nil { break }
            }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { break }
        }
        // An intervening copy belongs to the user. Neither consume nor overwrite it.
        guard let fresh = ClipboardAccess.gate(from: board), fresh.changeCount == expected,
              !fresh.concealed, !fresh.restoredFromHistory, valid(),
              board.pasteboardItems?.count == 1, board.availableType(from: [.fileURL]) == nil,
              let text = board.string(forType: .string), !text.isEmpty,
              board.changeCount == fresh.changeCount else { return nil }
        if let range, range.length > 0, text.utf16.count != range.length { return nil }
        _ = ClipboardAccess.restorePasteboardSnapshot(snapshot, to: board)
        return Task.isCancelled ? nil : text
    }
}
