import AppKit
import Carbon.HIToolbox

/// Pin the original WeChat editor across generation. Use its own menu commands
/// without activating the application or posting global keystrokes.
@MainActor
struct WeChatSelection {
    private(set) static var copying = false
    private let application: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let focus: AXUIElement?
    private let range: NSRange?

    init?(application: NSRunningApplication, focus: AXUIElement?, range: NSRange?) {
        guard application.bundleIdentifier == "com.tencent.xinWeChat" else { return nil }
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
        await Self.read(from: .general, range: range, valid: isCurrent, performCopy: { press("c") })
    }

    func replace(_ original: String, with result: String) async -> Bool {
        await Self.replace(original, with: result, on: .general, range: range, valid: isCurrent,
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
