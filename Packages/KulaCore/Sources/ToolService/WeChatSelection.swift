import AppKit
import Carbon.HIToolbox

/// Only an explicit Quick Action may use the frontmost WeChat window's Copy command.
/// Never send global keystrokes, activate the app or reuse existing clipboard text.
@MainActor
enum WeChatSelection {
    private(set) static var copying = false

    static func read(in application: NSRunningApplication, focus: AXUIElement?, range: NSRange?) async -> String? {
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = ClipboardPasteTarget.attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID(),
              let copy = copyCommand(in: app) else { return nil }
        return await read(from: .general, range: range, valid: {
            guard application.isActive, !application.isTerminated, AXIsProcessTrusted(),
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
        }, performCopy: {
            AXUIElementPerformAction(copy, kAXPressAction as CFString) == .success
        })
    }

    private static func copyCommand(in app: AXUIElement) -> AXUIElement? {
        func children(_ item: AXUIElement) -> [AXUIElement] {
            ClipboardPasteTarget.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard let bar = ClipboardPasteTarget.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in children(bar as! AXUIElement) {
            guard let menu = children(top).first else { continue }
            for item in children(menu) {
                guard (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == "c",
                      ClipboardPasteTarget.attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0,
                      ClipboardPasteTarget.attribute(item, kAXEnabledAttribute) as? Bool == true else { continue }
                AXUIElementSetMessagingTimeout(item, 0.25)
                return item
            }
        }
        return nil
    }

    static func read(from board: NSPasteboard, range: NSRange?,
                     valid: () -> Bool, performCopy: () -> Bool) async -> String? {
        guard !copying, !Task.isCancelled, valid(),
              let previous = ClipboardAccess.gate(from: board), !previous.concealed else { return nil }
        copying = true
        defer { copying = false }
        let snapshot = ClipboardAccess.capturePasteboardSnapshot(from: board)
        guard ClipboardAccess.isComplete(snapshot, on: board),
              valid(), board.changeCount == previous.changeCount, performCopy() else { return nil }

        // Native menu actions can return before the editor publishes its selection.
        for _ in 0..<15 {
            if board.changeCount != previous.changeCount { break }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        // An intervening copy belongs to the user. Neither consume nor overwrite it.
        guard let fresh = ClipboardAccess.gate(from: board), fresh.changeCount == previous.changeCount &+ 1,
              !fresh.concealed, !fresh.restoredFromHistory, valid(),
              board.pasteboardItems?.count == 1, board.availableType(from: [.fileURL]) == nil,
              let text = board.string(forType: .string), !text.isEmpty,
              board.changeCount == fresh.changeCount else { return nil }
        if let range, range.length > 0, text.utf16.count != range.length { return nil }
        _ = ClipboardAccess.restorePasteboardSnapshot(snapshot, to: board)
        return Task.isCancelled ? nil : text
    }
}
